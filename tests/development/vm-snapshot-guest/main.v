// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import json2
import os

#include <grp.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.fork() int
fn C.waitpid(int, &int, int) int
fn C._exit(int)
fn C.setgroups(u64, voidptr) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.reboot(int) int
fn C.sync()

const prefix = 'VINIX INSTALLED DEVELOPMENT:'
const home = '/home/developer'
const state = home + '/snapshot-vm'
const manager = '/usr/bin/vinix-vm'
const image_tool = '/usr/bin/qemu-img'

struct FirmwarePin {
	sha256 string
}

struct Config {
	firmware_vars FirmwarePin
}

struct DiskSnapshot {
	name string
}

struct DiskInfo {
	snapshots []DiskSnapshot
}

fn restored_firmware(expected string) ! {
	if sha256.hexhash(os.read_file(state + '/vars.fd')!) != expected
		|| os.exists(state + '/snapshot.pending.json') || os.exists(state + '/vars.restore') {
		return error('snapshot firmware hash or operation state differs')
	}
}

fn disk_snapshots() ![]DiskSnapshot {
	info := os.exec_opt([image_tool, 'info', '-f', 'qcow2', '--output=json', state + '/disk.qcow2'])!
	return json2.decode[DiskInfo](info.output)!.snapshots
}

fn workload(verify bool) ! {
	if unsafe { C.setgroups(0, nil) } != 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0
		|| os.getuid() != 1000 || os.getgid() != 1000 || os.geteuid() != 1000 || os.getegid() != 1000 {
		return error('expected UID/GID 1000')
	}
	println('NATIVE OFFLINE SNAPSHOT: UID/GID 1000')
	os.setenv('HOME', home, true)
	os.setenv('PATH', '/usr/bin:/bin', true)
	config_path := '/opt/vm.json'
	config := json2.decode[Config](os.read_file(config_path)!)!
	expected := config.firmware_vars.sha256
	if !verify {
		version := os.exec_opt([image_tool, '--version'])!
		println(version.output.trim_space())
		os.exec_opt([manager, 'init', config_path, state])!
		os.exec_opt([manager, 'snapshot-create', state, 'paired'])!
		mut vars := os.open_file(state + '/vars.fd', 'r+')!
		vars.seek(4096, .start)!
		vars.write_string('snapshot fixture')!
		vars.close()
		if sha256.hexhash(os.read_file(state + '/vars.fd')!) == expected {
			return error('fixture did not change the live firmware variables')
		}
		os.exec_opt([manager, 'snapshot-restore', state, 'paired'])!
	}
	restored_firmware(expected)!
	snapshots := disk_snapshots()!
	if snapshots.len != 1 || snapshots[0].name != 'paired' {
		return error('missing paired qcow2 snapshot')
	}
	if verify {
		os.exec_opt([manager, 'snapshot-delete', state, 'paired'])!
		if disk_snapshots()!.len != 0 || (os.ls(state + '/snapshots')!).len != 0 {
			return error('snapshot deletion left backend or firmware metadata')
		}
		restored_firmware(expected)!
	}
	os.exec_opt([image_tool, 'check', '-f', 'qcow2', state + '/disk.qcow2'])!
	println('NATIVE OFFLINE SNAPSHOT: ${if verify { 'cold readback and delete' } else { 'create and restore' }} passed')
}

fn run() !string {
	mounts := os.read_lines('/proc/mounts')!
	installed := mounts.filter(it.starts_with('/dev/root / ext2 '))
	if installed.len == 0 { return 'REFUSED LIVE ROOT' }
	println('${prefix} MOUNT ${installed[0]}')
	device := (os.stat('/')!).dev
	for path in [manager, image_tool] {
		info := os.stat(path)!
		if info.dev != device || info.uid != 0 || info.mode & 0o022 != 0 {
			return error('unexpected installed input device, owner or mode: ${path}')
		}
	}
	if !os.exists(home) {
		os.mkdir_all(home)!
		os.chown(home, 1000, 1000)!
		os.chmod(home, 0o700)!
		return 'INSTALLED ROOT'
	}
	verify := os.exists(state)
	pid := C.fork()
	if pid < 0 { return error('cannot start ordinary account') }
	if pid == 0 {
		workload(verify) or {
			eprintln('${prefix} FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	mut status := 0
	if C.waitpid(pid, &status, 0) != pid || status != 0 {
		return error('ordinary snapshot checks failed with status ${status}')
	}
	return if verify { 'PASS' } else { 'BUILT' }
}

fn main() {
	message := run() or {
		eprintln('${prefix} FAIL ${err}')
		return
	}
	C.sync()
	println('${prefix} ${message}')
	if C.reboot(C.RB_POWER_OFF) != 0 { eprintln('${prefix} FAIL power off') }
}
