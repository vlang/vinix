// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import networkinterfaces
import os
import time

#include <fcntl.h>
#include <sys/reboot.h>
#include <unistd.h>

fn C.reboot(int) int
fn C.geteuid() u32
fn C.setgid(u32) int
fn C.setuid(u32) int

const console = $if arm64 { c'/dev/console' } $else { c'/dev/com1' }

fn report(fd int, line string) {
	message := line + '\n'
	C.write(fd, message.str, uint(message.len))
}

fn run(command string, args []string) os.Result {
	mut child := os.new_process(command)
	defer { child.close() }
	child.set_args(args)
	child.set_redirect_stdio()
	child.run()
	output := child.stdout_slurp() + child.stderr_slurp()
	child.wait()
	return os.Result{ exit_code: child.code, output: output }
}

fn verify_routes(name string, interfaces networkinterfaces.Inventory) !string {
	result := run('/usr/bin/vinix-admin', ['network', 'routes'])
	if result.exit_code != 0 { return error('route inventory failed. ${result.output}') }
	inventory := json2.decode[networkinterfaces.RouteInventory](result.output)!
	if inventory.version != 1 || inventory.interfaces.len != interfaces.interfaces.len {
		return error('unexpected interface route inventory. ${result.output}')
	}
	for i, link in inventory.interfaces {
		if link.index != interfaces.interfaces[i].index || link.name != interfaces.interfaces[i].name {
			return error('route inventory changed the interface identity. ${result.output}')
		}
		if name == 'configured' && link.name == 'eth0' {
			connected := networkinterfaces.Route{'ipv4', '10.0.2.0', 28, '', '10.0.2.6', 254, 2,
				253, 0}
			default := networkinterfaces.Route{'ipv4', '0.0.0.0', 0, '10.0.2.3', '', 254, 4, 0, 0}
			if link.routes.len != 2 || connected !in link.routes || default !in link.routes {
				return error('missing static connected or default route. ${result.output}')
			}
		} else if link.routes.len != 0 {
			return error('interface without published routes reports one. ${result.output}')
		}
	}
	return result.output.trim_space()
}

fn ordinary(name string) !(string, string) {
	if C.setgid(1000) != 0 || C.setuid(1000) != 0 || C.geteuid() != 1000 {
		return error('could not switch to the ordinary caller')
	}
	result := run('/usr/bin/vinix-admin', ['network', 'interfaces'])
	if result.exit_code != 0 {
		return error('vinix-admin exited ${result.exit_code}. ${result.output}')
	}
	inventory := json2.decode[networkinterfaces.Inventory](result.output)!
	if inventory.version != 1 || inventory.interfaces.len != if name == 'loopback' { 1 } else { 2 } {
		return error('unexpected network inventory. ${result.output}')
	}
	lo := inventory.interfaces[0]
	if lo.index != 1 || lo.name != 'lo' || lo.link_type != 772 || !lo.admin_up || lo.mtu != 65536
		|| lo.operstate != 'unknown' || lo.hardware_address != ''
		|| !lo.addresses.any(it.family == 'ipv4' && it.address == '127.0.0.1' && it.prefix == 8 && it.scope == 254)
		|| !lo.addresses.any(it.family == 'ipv6' && it.address == '::1' && it.prefix == 128 && it.scope == 254) {
		return error('missing loopback identities or addresses. ${result.output}')
	}
	if name != 'loopback' {
		eth := inventory.interfaces[1]
		if eth.index != 2 || eth.name != 'eth0' || eth.link_type != 1 || !eth.admin_up || !eth.lower_up
			|| eth.operstate != 'up' || eth.mtu != 1500 || eth.hardware_address != '52:54:00:18:14:26'
			|| !eth.addresses.any(it.family == 'ipv6' && it.address.starts_with('fe80:') && it.prefix == 64 && it.scope == 253) {
			return error('missing attached Ethernet identity or link-local address. ${result.output}')
		}
		ipv4 := eth.addresses.filter(it.family == 'ipv4')
		if name == 'configured' {
			if ipv4.len != 1 || ipv4[0].address != '10.0.2.6' || ipv4[0].prefix != 28
				|| ipv4[0].flags & 0x80 == 0 {
				return error('missing the configured IPv4 address and prefix. ${result.output}')
			}
		} else if ipv4.len != 0 {
			return error('unconfigured Ethernet reports an IPv4 address. ${result.output}')
		}
	}
	routes := verify_routes(name, inventory)!
	for verb in ['interfaces', 'routes'] {
		invalid := run('/usr/bin/vinix-admin', ['network', verb, 'unexpected'])
		if invalid.exit_code == 0 || !invalid.output.contains('vinix-admin network ${verb}') {
			return error('vinix-admin accepted an extra argument. ${invalid.output}')
		}
	}
	return result.output.trim_space(), routes
}

fn main() {
	if os.args.len == 3 && os.args[1] == '--ordinary' {
		links, routes := ordinary(os.args[2]) or {
			eprintln(err)
			exit(1)
		}
		println(links)
		println(routes)
		return
	}
	fd := C.open(console, C.O_WRONLY | C.O_CLOEXEC, 0)
	serial := if fd >= 0 { fd } else { 1 }
	name := (os.read_file('/etc/hwtest-scenario') or { '' }).trim_space()
	report(serial, 'HWTEST START ${name}')
	result := run('/sbin/init', ['--ordinary', name])
	lines := result.output.trim_space().split_into_lines()
	if result.exit_code != 0 || lines.len != 2 {
		report(serial, 'HWTEST FAIL ${name}. ${result.output}')
	} else {
		report(serial, 'HWTEST NETWORK uid=1000 ${lines[0]}')
		report(serial, 'HWTEST ROUTES uid=1000 ${lines[1]}')
		report(serial, 'HWTEST PASS ${name}')
	}
	C.reboot(0x4321fedc)
	for { time.sleep(time.second) }
}
