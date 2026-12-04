// SPDX-License-Identifier: GPL-2.0-only
// Preserve the maintained four-CPU LinuxKPI supervisor and its assertions,
// while replacing only PID 1 with a real bidirectional Ethernet workload.
module main

import agxhost
import encoding.hex
import hosttest
import json2
import net
import os
import strconv
import time

const traffic_marker = 'E1000E TCP: PASS 2097152 bytes each direction across 2 connections'
const rebind_marker = 'E1000E REBIND: PASS checked unbind, DMA domain release and fresh probe'
const echo_marker = 'E1000E HOST: PASS 2097152 verified bytes echoed'

fn echo_server() ! {
	mut listener := net.listen_tcp(.ip, '127.0.0.1:18080')!
	defer { listener.close() or {} }
	listener.set_accept_timeout(400 * time.second)
	println('E1000E HOST: READY')
	flush_stdout()
	mut buffer := [8192]u8{}
	for cycle in 0 .. 2 {
		mut connection := listener.accept()!
		connection.set_read_timeout(20 * time.second)
		connection.set_write_timeout(20 * time.second)
		mut total := 0
		for total < 1048576 {
			count := connection.read_ptr(unsafe { &buffer[0] }, buffer.len)!
			if count <= 0 || count > 1048576 - total {
				connection.close() or {}
				return error('Unexpected TCP payload length')
			}
			for i in 0 .. count {
				position := total + i
				round := cycle * 256 + position / 4096
				expected := u8((round * 17 + (position % 4096) * 31 + 0xa5) & 255)
				if buffer[i] != expected {
					connection.close() or {}
					return error('Guest-to-host TCP payload mismatch')
				}
			}
			// A successful stream write may be short. Preserve and echo the
			// verified bytes until this whole read has been returned.
			mut written := 0
			for written < count {
				output := connection.write_ptr(unsafe { &buffer[written] }, count - written)!
				if output <= 0 || output > count - written {
					connection.close() or {}
					return error('Invalid TCP echo write length')
				}
				written += output
			}
			total += count
		}
		connection.close()!
	}
	println(echo_marker)
}

fn network_fixture(source string, output string, arch string, defines []string, context voidptr) !bool {
	if source != os.join_path(hosttest.root(), 'tests/linuxkpi/initfixture') {
		return error('Unexpected native guest fixture')
	}
	hosttest.generate_module(os.join_path(hosttest.root(), 'tests/linuxkpi/e1000efixture'),
		output, arch, defines)!
	return true
}

fn run_guest() ! {
	mut options := []hosttest.Option{}
	for name in ['--kernel', '--state-dir', '--firmware', '--qemu', '--cc', '--limine-dir', '--cpu', '--timeout'] {
		options << hosttest.Option{name: name, value: true}
	}
	parsed := hosttest.parse_arguments(os.args[1..], options, 0,
		'Usage: e1000e_vm.v --kernel ELF --state-dir FRESH [--firmware OVMF]',
		'Require all native LinuxKPI assertions and real e1000e TCP traffic.')!
	for name in ['--kernel', '--state-dir'] {
		if name !in parsed.options { return error('Required argument: ' + name) }
	}
	timeout := parsed.options['--timeout'] or { '360' }
	seconds := strconv.parse_int(timeout, 10, 64)!
	if seconds <= 0 || seconds > 390 { return error('Timeout must be in 1..390 seconds') }
	state := hosttest.resolve_path(parsed.options['--state-dir'])!
	if os.exists(state) { return error('State directory must be new: ' + state) }
	mut environment := []string{}
	for key, value in os.environ() { environment << key + '=' + value }
	mut row := {
		'root': json2.Any(hex.encode(hosttest.root().bytes()))
		'kernel': json2.Any(hex.encode(parsed.options['--kernel'].bytes()))
		'state_dir': json2.Any(hex.encode(state.bytes()))
		'firmware': json2.Any(json2.Null{})
		'limine_dir': json2.Any(json2.Null{})
		'environment': json2.Any(hex.encode(environment.join('\x00').bytes()))
		'timeout_text': json2.Any(timeout)
		'qemu': json2.Any(parsed.options['--qemu'] or { 'qemu-system-x86_64' })
		'cc': json2.Any(parsed.options['--cc'] or { 'clang' })
		'cpu': json2.Any(parsed.options['--cpu'] or { 'max' })
		'no_linuxkpi': json2.Any(false)
		'mmap_lease_test': json2.Any(false)
		'pci_topology_test': json2.Any(false)
	}
	for name in ['firmware', 'limine_dir'] {
		option := '--' + name.replace('_', '-')
		if option in parsed.options {
			row[name] = json2.Any(hex.encode(parsed.options[option].bytes()))
		}
	}
	mut server := os.new_process(os.executable())
	server.set_args(['--echo'])
	server.set_redirect_stdio()
	server.run()
	mut server_log := ''
	defer {
		// Own and reap the exact child on every guest/build/error path.
		if server.pid > 0 {
			if server.is_alive() { server.signal_kill() }
			server.wait()
		}
		server_log += server.stdout_read()
		server_log += server.stderr_read()
		server.close()
		if os.is_dir(state) { os.write_file(state + '/echo.log', server_log) or {} }
	}
	deadline := time.now().add(5 * time.second)
	for !server_log.contains('E1000E HOST: READY') {
		server_log += server.stdout_read()
		if !server.is_alive() || time.now() >= deadline {
			return error('Local TCP test server did not start: ' + server_log)
		}
		time.sleep(10 * time.millisecond)
	}
	result := agxhost.linux_guest_native_with_hooks(row,
		agxhost.LinuxGuestNativeHooks{
			generate: network_fixture
			qemu_nic: 'user,model=e1000e'
			qemu_traces: os.getenv('VINIX_E1000E_QEMU_TRACE').split(',').filter(it != '')
		})!
	if result != 0 { return error('Native LinuxKPI guest failed') }
	serial := os.read_file(state + '/serial.log')!
	if !serial.contains(traffic_marker) || !serial.contains(rebind_marker) {
		return error('Missing bidirectional TCP or checked driver rebind verification')
	}
	if serial.count('linuxkpi: unchanged e1000e bound 8086:10d3') != 2 {
		return error('QEMU NIC must complete exactly two unchanged Linux e1000e probes')
	}
	if serial.contains('e1000: ready') {
		return error('Native e1000 must not substitute for the Linux driver')
	}
	finish := time.now().add(5 * time.second)
	for server.is_alive() && time.now() < finish {
		server_log += server.stdout_read()
		time.sleep(10 * time.millisecond)
	}
	if server.is_alive() { return error('TCP test server did not finish') }
	server.wait()
	server_log += server.stdout_read()
	server_log += server.stderr_read()
	if server.code != 0 || !server_log.contains(echo_marker) {
		return error('Host TCP payload verification failed: ' + server_log)
	}
	println('Unchanged Linux e1000e QEMU traffic: PASS (2 MiB each direction, checked unbind and fresh probe)')
	println('Physical I219 hardware is not emulated or qualified by this test')
}

fn main() {
	if os.args.len == 2 && os.args[1] == '--echo' {
		echo_server() or { eprintln(err.msg()); exit(1) }
		return
	}
	run_guest() or { eprintln(err.msg()); exit(1) }
}
