// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os
import time

#include <fcntl.h>
#include <grp.h>
#include <mqueue.h>
#include <signal.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>
fn C.mount(&char, &char, &char, usize, voidptr) int
fn C.sethostname(&char, usize) int
fn C.gethostname(&char, usize) int
fn C.getpid() int
fn C.setgroups(usize, voidptr) int
fn C.setuid(u32) int
fn C.setgid(u32) int
fn C.getuid() u32
fn C.geteuid() u32
fn C.getgid() int
fn C.getegid() int
fn C.chown(&char, int, int) int
fn C.WIFSIGNALED(int) int
fn C.WTERMSIG(int) int
fn C.socket(int, int, int) int
fn C.bind(int, voidptr, u32) int
fn C.sendto(int, voidptr, u64, int, voidptr, u32) i64
fn C.mq_open(&char, int, ...) int
fn C.mq_close(int) int
fn C.mq_unlink(&char) int
fn C.mq_send(int, &char, u64, u32) int
fn C.mq_receive(int, &char, u64, voidptr) i64

struct C.sockaddr_un {
mut:
	sun_family u16
	sun_path [108]char
}

struct C.mq_attr {
	mq_maxmsg i64
	mq_msgsize i64
}

struct State {
	status string
	pid    int
}

const limit_group = '/sys/fs/cgroup/vinix-oci-limit'
const mib = u64(1024 * 1024)
const memory_limit = 64 * mib
const cpu_quota = ['16000', '80000']
const socket_name = 'vinix-oci-net'
const socket_address_size = u32(sizeof(u16)) + 1 + u32(socket_name.len)
const queue_payload_size = 32
const queue_name = '/vinix-oci-ipc'

fn wait_child(pid int) ! {
	mut status := i32(0)
	if C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('could not reap the limit probe child')
	}
}

fn verify_pid_limit() ! {
	mut channel := [2]i32{}
	if unsafe { C.pipe(&channel[0]) } != 0 { return error('limit probe pipe failed') }
	child := C.fork()
	if child == 0 {
		C.close(channel[1])
		mut byte := u8(0)
		n := C.read(channel[0], &byte, 1)
		C._exit(if n == 0 { 0 } else { 1 })
	}
	C.close(channel[0])
	if child < 0 {
		C.close(channel[1])
		return error('first container fork failed')
	}
	blocked := C.fork()
	denied := blocked < 0 && C.errno == C.EAGAIN
	if blocked == 0 { C._exit(0) }
	C.close(channel[1])
	wait_child(child)!
	if blocked > 0 { wait_child(blocked)! }
	if !denied { return error('fork at the container PID ceiling did not return EAGAIN') }
	after_exit := C.fork()
	if after_exit == 0 { C._exit(0) }
	if after_exit < 0 { return error('fork after child exit failed') }
	wait_child(after_exit)!
	println('OCI PIDS PASS first=fork ceiling=EAGAIN after_exit=fork')
}

fn memory_amount(file string) !u64 {
	return os.read_file(limit_group + '/' + file)!.trim_space().parse_uint(10, 64)
}

fn group_counters(file string) !map[string]u64 {
	contents := os.read_file(limit_group + '/' + file)!
	mut counters := map[string]u64{}
	for line in contents.split_into_lines() {
		fields := line.fields()
		if fields.len != 2 { return error('invalid ${file} line: ${line}') }
		counters[fields[0]] = fields[1].parse_uint(10, 64)!
	}
	return counters
}

fn touch_anonymous(bytes u64) !voidptr {
	area := unsafe { C.mmap(nil, bytes, C.PROT_READ | C.PROT_WRITE,
		C.MAP_PRIVATE | C.MAP_ANONYMOUS, -1, 0) }
	if area == voidptr(-1) { return error('mmap failed: errno ${C.errno}') }
	unsafe { C.memset(area, 0x5a, bytes) }
	return area
}

fn verify_memory_limit() ! {
	if memory_amount('memory.max')! != memory_limit {
		return error('container memory.max readback mismatch')
	}
	before := memory_amount('memory.current')!
	probe_bytes := 8 * mib
	min_delta := 6 * mib
	area := touch_anonymous(probe_bytes)!
	touched := memory_amount('memory.current')!
	if unsafe { C.munmap(area, probe_bytes) } != 0 { return error('munmap failed: errno ${C.errno}') }
	released := memory_amount('memory.current')!
	if touched < before + min_delta || touched >= memory_limit || touched < released + min_delta {
		return error('memory charge mismatch: before=${before} touched=${touched} released=${released}')
	}
	println('OCI MEMORY ACCOUNTING before=${before} touched=${touched} released=${released}')
	old_events := group_counters('memory.events')!
	child := C.fork()
	if child == 0 {
		touch_anonymous(128 * mib) or {
			C._exit(125)
			return err
		}
		C._exit(124)
	}
	if child < 0 { return error('memory limit probe fork failed') }
	mut status := 0
	if C.waitpid(child, &status, 0) != child || C.WIFSIGNALED(status) == 0 || C.WTERMSIG(status) != C.SIGKILL {
		return error('allocation above memory.max did not kill the child: wait status=${status}')
	}
	events := group_counters('memory.events')!
	for name in ['max', 'oom', 'oom_kill'] {
		if name !in old_events || name !in events || events[name] <= old_events[name] {
			return error('memory.events ${name} did not increase: before=${old_events} after=${events}')
		}
	}
	println('OCI MEMORY PASS limit=${memory_limit} child=SIGKILL max=${events['max']} oom=${events['oom']} oom_kill=${events['oom_kill']}')
}

fn verify_cpu_limit() ! {
	if os.read_file(limit_group + '/cpu.max')!.fields() != cpu_quota {
		return error('container cpu.max readback mismatch')
	}
	before := group_counters('cpu.stat')!
	start := time.sys_mono_now()
	mut checksum := u64(1)
	for time.sys_mono_now() - start < u64(750 * time.millisecond) {
		for _ in 0 .. 4096 {
			checksum ^= checksum << 13
			checksum ^= checksum >> 7
			checksum ^= checksum << 17
		}
	}
	wall_usec := (time.sys_mono_now() - start) / 1000
	after := group_counters('cpu.stat')!
	mut deltas := []u64{cap: 4}
	for field in ['usage_usec', 'nr_periods', 'nr_throttled', 'throttled_usec'] {
		if field !in before || field !in after || after[field] <= before[field] {
			return error('cpu.stat ${field} did not increase: before=${before} after=${after}')
		}
		deltas << after[field] - before[field]
	}
	usage, periods, throttles, throttled_usec := deltas[0], deltas[1], deltas[2], deltas[3]
	if usage > wall_usec / 2 || periods < 3 || throttles < 3 || throttled_usec < 100000 {
		return error('CPU quota mismatch: wall_usec=${wall_usec} usage_usec=${usage} periods=${periods} throttles=${throttles} throttled_usec=${throttled_usec}')
	}
	println('OCI CPU PASS wall_usec=${wall_usec} usage_usec=${usage} periods=${periods} throttles=${throttles} throttled_usec=${throttled_usec} checksum=${checksum}')
}

fn make_namespace_socket() !int {
	fd := C.socket(C.AF_UNIX, C.SOCK_DGRAM | C.SOCK_CLOEXEC | C.SOCK_NONBLOCK, 0)
	if fd < 0 { return error('abstract socket creation failed: errno ${C.errno}') }
	return fd
}

fn namespace_address() C.sockaddr_un {
	mut address := C.sockaddr_un{sun_family: u16(C.AF_UNIX)}
	unsafe { C.memcpy(&address.sun_path[1], socket_name.str, socket_name.len) }
	return address
}

fn bind_namespace_socket(fd int) ! {
	address := namespace_address()
	if unsafe { C.bind(fd, voidptr(&address), socket_address_size) } != 0 {
		return error('abstract socket bind failed: errno ${C.errno}')
	}
}

fn send_namespace_datagram(fd int, message string) i64 {
	address := namespace_address()
	return unsafe { C.sendto(fd, voidptr(message.str), u64(message.len), 0,
		voidptr(&address), socket_address_size) }
}

fn exchange_namespace_datagram(sender int, receiver int, message string) ! {
	if send_namespace_datagram(sender, message) != i64(message.len) {
		return error('abstract socket send failed: errno ${C.errno}')
	}
	mut buffer := [32]u8{}
	length := unsafe { C.read(receiver, &buffer[0], buffer.len) }
	if length != i64(message.len) || unsafe { C.memcmp(&buffer[0], message.str, message.len) } != 0 {
		return error('abstract socket datagram mismatch')
	}
}

fn make_namespace_queue() !int {
	attr := C.mq_attr{mq_maxmsg: 2, mq_msgsize: queue_payload_size}
	fd := unsafe { C.mq_open(queue_name.str, C.O_CREAT | C.O_EXCL | C.O_RDWR | C.O_CLOEXEC | C.O_NONBLOCK,
		0o600, &attr) }
	if fd < 0 { return error('message queue creation failed: errno ${C.errno}') }
	return fd
}

fn send_namespace_message(fd int, message string) ! {
	if C.mq_send(fd, message.str, u64(message.len), 0) != 0 {
		return error('message queue send failed: errno ${C.errno}')
	}
}

fn expect_only_namespace_message(fd int, message string) ! {
	mut buffer := [queue_payload_size]char{}
	length := unsafe { C.mq_receive(fd, &buffer[0], buffer.len, nil) }
	if length != i64(message.len) || unsafe { C.memcmp(&buffer[0], message.str, message.len) } != 0 {
		return error('message queue contents mismatch')
	}
	if unsafe { C.mq_receive(fd, &buffer[0], buffer.len, nil) } >= 0 || C.errno != C.EAGAIN {
		return error('message queue did not contain exactly one message')
	}
}

fn verify_namespaces() ! {
	sender := make_namespace_socket()!
	defer { C.close(sender) }
	if send_namespace_datagram(sender, 'cross-netns') >= 0 {
		return error('outer abstract socket accepted a datagram from the container')
	}
	if C.errno != C.ECONNREFUSED {
		return error('outer abstract socket did not return ECONNREFUSED: errno ${C.errno}')
	}
	receiver := make_namespace_socket()!
	defer { C.close(receiver) }
	bind_namespace_socket(receiver)!
	exchange_namespace_datagram(sender, receiver, 'container-datagram')!
	println('OCI NETWORK NAMESPACE PASS outer=ECONNREFUSED local=roundtrip')

	outer := C.mq_open(queue_name.str, C.O_RDONLY | C.O_CLOEXEC | C.O_NONBLOCK)
	if outer >= 0 {
		C.mq_close(outer)
		return error('outer message queue is visible in the container')
	}
	if C.errno != C.ENOENT { return error('outer queue did not return ENOENT: errno ${C.errno}') }
	queue := make_namespace_queue()!
	defer { C.mq_close(queue) }
	send_namespace_message(queue, 'container-message')!
	expect_only_namespace_message(queue, 'container-message')!
	if C.mq_unlink(queue_name.str) != 0 { return error('container message queue unlink failed') }
	println('OCI IPC NAMESPACE PASS outer=ENOENT local=roundtrip unlink=success')
}

fn run_with_namespace_controls() ! {
	receiver := make_namespace_socket()!
	defer { C.close(receiver) }
	bind_namespace_socket(receiver)!
	sender := make_namespace_socket()!
	defer { C.close(sender) }
	exchange_namespace_datagram(sender, receiver, 'outer-before')!
	queue := make_namespace_queue()!
	defer {
		C.mq_unlink(queue_name.str)
		C.mq_close(queue)
	}
	send_namespace_message(queue, 'outer-message')!

	container_lifecycle()!

	exchange_namespace_datagram(sender, receiver, 'outer-after')!
	retained := C.mq_open(queue_name.str, C.O_RDONLY | C.O_CLOEXEC | C.O_NONBLOCK)
	if retained < 0 { return error('the outer queue name disappeared after container exit') }
	defer { C.mq_close(retained) }
	expect_only_namespace_message(retained, 'outer-message')!
	println('OCI NAMESPACES OUTER PASS abstract_socket=retained queue=unchanged')
}

fn verify_namespace() ! {
	mut hostname := [64]char{}
	if unsafe { C.gethostname(&hostname[0], hostname.len) } != 0 {
		return error('container hostname read failed')
	}
	name := unsafe { cstring_to_vstring(&hostname[0]) }
	if name != 'vinix-oci' || C.getpid() != 1 || os.exists('/host-artifact') {
		return error('PID, UTS or mount namespace isolation failed')
	}
	fd := C.open(c'/check-read-only', C.O_WRONLY | C.O_CREAT | C.O_EXCL, 0o600)
	if fd >= 0 {
		C.close(fd)
		return error('container root unexpectedly writable')
	}
	if C.errno != C.EROFS { return error('container root write failed with errno ${C.errno}') }
	$if oci_rootless ? {
		if C.getuid() != 0 || C.geteuid() != 0 || C.getgid() != 0 || C.getegid() != 0 {
			return error('container root IDs did not map to zero')
		}
		for mapping in ['uid_map', 'gid_map'] {
			contents := os.read_file('/proc/self/' + mapping)!
			if contents.fields() != ['0', '1000', '1'] {
				return error('unexpected container ${mapping}: ${contents}')
			}
		}
		println('OCI ROOTLESS MAPS PASS uid=0 gid=0 host_ids=1000 count=1')
	}
	$if oci_pids ? { verify_pid_limit()! }
	$if oci_memory ? { verify_memory_limit()! }
	$if oci_cpu ? { verify_cpu_limit()! }
	$if oci_namespaces ? { verify_namespaces()! }
	println('OCI PROBE PASS pid=1 hostname=${name} host_file=absent root=EROFS')
}

fn crun(root string, arguments []string) !os.Result {
	manager := $if oci_pids ?|| oci_memory ?|| oci_cpu ? { 'cgroupfs' } $else { 'disabled' }
	argv := ['/usr/bin/crun', '--debug', '--root', root,
		'--cgroup-manager=' + manager, ...arguments]
	println('OCI COMMAND ${argv.join(' ')}')
	mut process := os.new_process(argv[0])
	defer { process.close() }
	process.set_args(argv[1..])
	process.set_redirect_stdio()
	process.run()
	if process.pid <= 0 { return error('crun launch failed: ${process.err}') }
	mut output := ''
	// The created container keeps its descriptors open after the CLI exits.
	// Drain available bytes while watching the CLI PID for completion.
	for {
		alive := process.is_alive()
		chunk := process.stdout_read()
		details := process.stderr_read()
		print(chunk)
		print(details)
		output += chunk
		if !alive && chunk == '' && details == '' { break }
		time.sleep(20 * time.millisecond)
	}
	process.wait()
	println('OCI EXIT ${process.code}')
	return os.Result{output: output, exit_code: process.code}
}

fn become_developer() ! {
	for path in ['/oci', '/oci/state', '/oci/bundle', '/oci/bundle/config.json',
		'/oci/bundle/rootfs', '/oci/bundle/rootfs/proc', '/oci/bundle/rootfs/dev', '/oci/bundle/rootfs/probe'] {
		if C.chown(path.str, 1000, 1000) != 0 {
			return error('cannot assign ${path} to developer account: errno ${C.errno}')
		}
	}
	os.chmod('/oci', 0o700)!
	os.chmod('/oci/state', 0o700)!
	os.setenv('HOME', '/oci', true)
	os.setenv('XDG_RUNTIME_DIR', '/oci/state', true)
	if unsafe { C.setgroups(0, nil) } != 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0 {
		return error('could not become ordinary UID/GID 1000: errno ${C.errno}')
	}
	if C.getuid() != 1000 || C.geteuid() != 1000 || C.getgid() != 1000 || C.getegid() != 1000 {
		return error('rootless crun did not start as the ordinary guest account')
	}
	println('OCI ROOTLESS HOST uid=1000 euid=1000 gid=1000 egid=1000')
}

fn launch() ! {
	if !os.exists('/proc/self/status') && unsafe { C.mount(c'proc', c'/proc', c'proc', 0, nil) } != 0 {
		return error('guest procfs mount returned errno ${C.errno}')
	}
	if !os.exists('/sys/class') && unsafe { C.mount(c'sysfs', c'/sys', c'sysfs', 0, nil) } != 0 {
		return error('guest sysfs mount returned errno ${C.errno}')
	}
	if !os.exists('/sys/fs/cgroup/cgroup.controllers')
		&& unsafe { C.mount(c'cgroup2', c'/sys/fs/cgroup', c'cgroup2', 0, nil) } != 0 {
		return error('guest cgroup2 mount returned errno ${C.errno}')
	}
	println('OCI HOST cgroup2 mounted')
	$if oci_memory ? {
		os.write_file('/sys/fs/cgroup/cgroup.subtree_control', '+memory')!
	}
	$if oci_cpu ? {
		os.write_file('/sys/fs/cgroup/cgroup.subtree_control', '+cpu')!
	}
	os.setenv('LD_LIBRARY_PATH', '/usr/lib:/lib', true)
	os.write_file('/host-artifact', 'host')!
	if C.sethostname(c'vinix-oci-host', 'vinix-oci-host'.len) != 0 {
		return error('could not name the outer test guest, errno ${C.errno}')
	}
	$if oci_namespaces ? {
		run_with_namespace_controls()!
	} $else {
		container_lifecycle()!
	}
}

fn container_lifecycle() ! {
	$if oci_rootless ? { become_developer()! }
	root := '/oci/state'
	version := crun(root, ['--version'])!
	$if !oci_rootless ? {
		if version.exit_code != 0 { return error('crun version failed') }
	}
	if crun(root, ['create', '--bundle', '/oci/bundle', 'vinix-create'])!.exit_code != 0 {
		return error('crun create failed')
	}
	$if oci_rootless ? {
		if version.exit_code != 0 { return error('crun version failed') }
	}
	state := crun(root, ['state', 'vinix-create'])!
	if state.exit_code != 0 { return error('crun state did not report the created container') }
	created := json2.decode[State](state.output)!
	if created.status != 'created' {
		return error('crun create did not publish created state')
	}
	$if oci_pids ? {
		if created.pid <= 0 || os.read_file(limit_group + '/pids.max')!.trim_space() != '2'
			|| os.read_file(limit_group + '/pids.current')!.trim_space() != '1'
			|| os.read_file(limit_group + '/cgroup.procs')!.fields() != [created.pid.str()] {
			return error('runtime did not assign the created process and PID limit')
		}
		println('OCI PIDS CREATED PASS pids.max=2 pids.current=1 member=container')
	}
	$if oci_memory ? {
		if created.pid <= 0 || memory_amount('memory.max')! != memory_limit
			|| os.read_file(limit_group + '/cgroup.procs')!.fields() != [created.pid.str()] {
			return error('runtime did not assign the created process and memory limit')
		}
		println('OCI MEMORY CREATED PASS memory.max=${memory_limit} member=container')
	}
	$if oci_cpu ? {
		if os.read_file(limit_group + '/cpu.max')!.fields() != cpu_quota
			|| created.pid <= 0
			|| os.read_file(limit_group + '/cgroup.procs')!.fields() != [created.pid.str()] {
			return error('runtime did not assign the created process and CPU limit')
		}
		println('OCI CPU CREATED PASS cpu.max=${cpu_quota.join(' ')} member=container')
	}
	if crun(root, ['delete', '--force', 'vinix-create'])!.exit_code != 0
		|| os.exists(root + '/vinix-create') {
		return error('crun delete did not retire created state')
	}
	$if oci_pids ? {
		if os.exists(limit_group) { return error('crun left its PID cgroup after delete') }
	}
	$if oci_memory ? {
		if os.exists(limit_group) { return error('crun left its memory cgroup after delete') }
	}
	$if oci_cpu ? {
		if os.exists(limit_group) { return error('crun left its CPU cgroup after delete') }
	}
	result := crun(root, ['run', '--bundle', '/oci/bundle', 'vinix-run'])!
	if result.exit_code != 0 || !result.output.contains('OCI PROBE PASS') {
		return error('crun run did not pass the isolation probe')
	}
	if crun(root, ['state', 'vinix-run'])!.exit_code == 0 || os.exists(root + '/vinix-run') {
		return error('crun run left container state')
	}
	$if oci_pids ? {
		if os.exists(limit_group) { return error('crun left its PID cgroup after run') }
		println('OCI PIDS CLEANUP PASS delete=absent run=absent')
	}
	$if oci_memory ? {
		if os.exists(limit_group) { return error('crun left its memory cgroup after run') }
		println('OCI MEMORY CLEANUP PASS delete=absent run=absent')
	}
	$if oci_cpu ? {
		if os.exists(limit_group) { return error('crun left its CPU cgroup after run') }
		println('OCI CPU CLEANUP PASS delete=absent run=absent')
	}
	println('OCI LIFECYCLE PASS create state delete run')
}

fn main() {
	if os.args.len == 2 && os.args[1] == 'probe' {
		verify_namespace() or { eprintln('OCI PROBE FAIL ${err}'); exit(1) }
		return
	}
	$if amd64 {
		fd := C.open(c'/dev/com1', C.O_WRONLY)
		if fd >= 0 {
			C.dup2(fd, 1)
			C.dup2(fd, 2)
			if fd > 2 { C.close(fd) }
		}
	}
	println('HWTEST START oci-crun')
	launch() or { println('OCI LIFECYCLE FAIL ${err}') }
	println('HWTEST END oci-crun')
	for { time.sleep(time.second) }
}
