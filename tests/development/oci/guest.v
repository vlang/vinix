// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os
import time

#include <fcntl.h>
#include <grp.h>
#include <sys/mount.h>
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

struct State {
	status string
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
	println('OCI PROBE PASS pid=1 hostname=${name} host_file=absent root=EROFS')
}

fn crun(root string, arguments []string) !os.Result {
	argv := ['/usr/bin/crun', '--debug', '--root', root,
		'--cgroup-manager=disabled', ...arguments]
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
	os.setenv('LD_LIBRARY_PATH', '/usr/lib:/lib', true)
	os.write_file('/host-artifact', 'host')!
	if C.sethostname(c'vinix-oci-host', 'vinix-oci-host'.len) != 0 {
		return error('could not name the outer test guest, errno ${C.errno}')
	}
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
	if state.exit_code != 0 || json2.decode[State](state.output)!.status != 'created' {
		return error('crun create did not publish created state')
	}
	if crun(root, ['delete', '--force', 'vinix-create'])!.exit_code != 0
		|| os.exists(root + '/vinix-create') {
		return error('crun delete did not retire created state')
	}
	result := crun(root, ['run', '--bundle', '/oci/bundle', 'vinix-run'])!
	if result.exit_code != 0 || !result.output.contains('OCI PROBE PASS') {
		return error('crun run did not pass the isolation probe')
	}
	if crun(root, ['state', 'vinix-run'])!.exit_code == 0 || os.exists(root + '/vinix-run') {
		return error('crun run left container state')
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
