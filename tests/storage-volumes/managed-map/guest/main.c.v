// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import time

#include <fcntl.h>
#include <unistd.h>
#include <sys/wait.h>
#include <errno.h>

fn C.fork() int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.waitpid(int, &i32, int) int
fn C.pause() int
fn C.dup2(int, int) int
fn C.ioctl(int, u64, ...voidptr) int

const admin = '/usr/bin/vinix-admin'
const volume = '/usr/sbin/vinix-volume'
const change_ioctl = u64(0x56560007)

fn capture(argv []string) os.Result {
	mut command := os.new_process(argv[0])
	defer { command.close() }
	command.set_args(argv[1..])
	command.set_redirect_stdio_merged()
	command.set_stdin_path('/dev/null')
	command.run()
	output := command.stdout_slurp()
	command.wait()
	return os.Result{ exit_code: command.code, output: output }
}

fn checked(argv []string) !string {
	result := capture(argv)
	if result.exit_code != 0 { return error('${argv[0]} failed: ${result.output}') }
	return result.output
}

fn denied(args []string, expected string) ! {
	result := capture(args)
	if result.exit_code == 0 || !result.output.contains(expected) {
		return error('expected refusal ${expected}: ${result.output}')
	}
}

fn find_disk() !string {
	for candidate in ['/dev/vda', '/dev/sd0', '/dev/sda', '/dev/hd0'] {
		if os.exists(candidate) { return candidate }
	}
	return error('fixture disk is absent')
}

fn denied_ordinary(args []string) ! {
	child := C.fork()
	if child == 0 {
		if C.setgid(1000) != 0 || C.setuid(1000) != 0 { exit(2) }
		denied(args, 'not permitted') or {
			eprintln(err)
			exit(1)
		}
		exit(0)
	}
	mut status := i32(0)
	if child < 0 || C.waitpid(child, &status, 0) != child || status != 0 {
		return error('ordinary account reached the mapping action')
	}
}

fn check_record(device string, slot string, offset string, mode string) ! {
	args := [device, slot, offset, '4096', mode]
	review := checked([admin, 'storage', 'review-map', ...args])!
	if !review.contains('identity=mbr:12345678') || !review.contains('mode=${mode}') {
		return error('unexpected review: ${review}')
	}
	fingerprint := review.all_after('fingerprint=').trim_space()
	if fingerprint.len != 64 { return error('missing review fingerprint') }
	path := '/dev/mapper/vinix' + slot
	apply := [admin, 'storage', 'apply-map', ...args, fingerprint]
	if mode == 'ro' {
		denied_ordinary(apply)!
		denied([admin, 'storage', 'apply-map', device, slot, offset, '8192', mode, fingerprint],
			'mapping differs from the review')!
	}
	if os.exists(path) { return error('review or refusal created a mapping') }
	result := checked(apply)!
	if result.trim_space() != path { return error('apply returned ${result}') }
	status := checked([admin, 'storage', 'status', path])!
	expected_readonly := if mode == 'ro' { '1' } else { '0' }
	if !status.contains('bytes=4096 sector=512 readonly=${expected_readonly}')
		|| !status.contains('offset=${offset} slot=${slot}') {
		return error('unexpected mapping status: ${status}')
	}
	if capture(apply).exit_code == 0 { return error('occupied slot was replaced') }
	if checked([admin, 'storage', 'status', path])! != status {
		return error('occupied slot changed')
	}
}

fn check_review(verb string, args []string, fields []string) !string {
	review := checked([admin, 'storage', 'review-' + verb, ...args])!
	for field in fields {
		if !review.contains(field) { return error('missing ${field} in ${review}') }
	}
	fingerprint := review.all_after('fingerprint=').trim_space()
	if fingerprint.len != 64 { return error('missing review fingerprint') }
	return fingerprint
}

fn check_growth() ! {
	path := '/dev/mapper/vinix4'
	device := [path, '8192']
	grow := check_review('grow', device, ['format=VINIXCHG1', 'operation=grow', 'slot=4', 'bytes=4096',
		'target_bytes=8192', 'mode=rw'])!
	remove := check_review('remove', [path], ['operation=remove', 'slot=4', 'bytes=4096'])!
	denied_ordinary([admin, 'storage', 'apply-grow', ...device, grow])!
	denied([admin, 'storage', 'apply-grow', path, '9216', grow], 'mapping change differs from the review')!
	denied([admin, 'storage', 'apply-grow', ...device, remove], 'mapping change differs from the review')!
	denied([admin, 'storage', 'review-grow', path, '4097'], 'invalid mapping or requested growth')!
	denied([admin, 'storage', 'review-remove', '/dev/mapper/vinix04'], 'canonical')!
	fd := C.open(path.str, C.O_RDONLY | C.O_CLOEXEC)
	if fd < 0 { return error('cannot pin test mapping') }
	defer { C.close(fd) }
	mut snapshot := [12]u64{}
	snapshot[0] = 1
	if C.ioctl(fd, change_ioctl, unsafe { &snapshot[0] }) != 0 || snapshot[7] != 4096 {
		return error('guarded ioctl returned incorrect initial state')
	}
	mut alternate_boot := snapshot
	alternate_boot[1] = 1
	alternate_boot[2] = 8192
	alternate_boot[3] ^= 1
	if C.ioctl(fd, change_ioctl, unsafe { &alternate_boot[0] }) == 0 || C.errno != C.ESTALE {
		return error('guarded ioctl accepted another boot')
	}
	checked([volume, 'grow', path, '6144'])!
	snapshot[1] = 1
	snapshot[2] = 8192
	if C.ioctl(fd, change_ioctl, unsafe { &snapshot[0] }) == 0 || C.errno != C.ESTALE {
		return error('guarded ioctl accepted stale geometry on the same descriptor')
	}
	denied([admin, 'storage', 'apply-grow', ...device, grow], 'mapping change differs from the review')!
	denied([admin, 'storage', 'apply-remove', path, remove], 'mapping change differs from the review')!
	updated := check_review('grow', device, ['bytes=6144', 'target_bytes=8192'])!
	checked([admin, 'storage', 'apply-grow', ...device, updated])!
	status := checked([admin, 'storage', 'status', path])!
	if !status.contains('bytes=8192 sector=512 readonly=0')
		|| !status.contains('generation=${snapshot[11]}') {
		return error('new mapping geometry or generation differs: ${status}')
	}
}

fn check_removal(disk string) ! {
	path := '/dev/mapper/vinix3'
	remove := check_review('remove', [path], ['operation=remove', 'bytes=4096', 'mode=ro'])!
	denied_ordinary([admin, 'storage', 'apply-remove', path, remove])!
	fd := C.open(path.str, C.O_RDONLY | C.O_CLOEXEC)
	if fd < 0 { return error('cannot pin mapping before removal') }
	defer { C.close(fd) }
	mut snapshot := [12]u64{}
	snapshot[0] = 1
	if C.ioctl(fd, change_ioctl, unsafe { &snapshot[0] }) != 0 { return error('cannot snapshot mapping') }
	checked([admin, 'storage', 'apply-remove', path, remove])!
	if os.exists(path) { return error('removed mapping kept its node') }
	check_record(disk, '3', '1048576', 'ro')!
	denied([admin, 'storage', 'apply-remove', path, remove], 'mapping change differs from the review')!
	snapshot[1] = 2
	if C.ioctl(fd, change_ioctl, unsafe { &snapshot[0] }) == 0 || C.errno != C.ENODEV {
		return error('old descriptor reached the replacement mapping')
	}
	replacement := check_review('remove', [path], ['bytes=4096', 'mode=ro'])!
	checked([admin, 'storage', 'apply-remove', path, replacement])!
	if os.exists(path) { return error('replacement mapping kept its node after removal') }
}

fn exercise() ! {
	os.chmod('/root', 0o700)!
	checked(['/usr/sbin/vinix-account', 'init'])!
	checked(['/usr/sbin/vinix-account', 'add', 'map-viewer'])!
	mut authd := os.new_process('/usr/sbin/vinix-authd')
	authd.run()
	defer {
		authd.signal_term()
		authd.wait()
	}
	for _ in 0 .. 100 {
		if os.exists('/run/vinix/auth.sock') { break }
		time.sleep(30 * time.millisecond)
	}
	disk := find_disk()!
	denied([admin, 'storage', 'review-map', '/dev/null', '3', '1048576', '4096', 'ro'], 'block device')!
	denied([admin, 'storage', 'review-map', disk, '3', '3', '4096', 'ro'], 'mapping geometry')!
	check_record(disk, '3', '1048576', 'ro')!
	check_record(disk, '4', '2097152', 'rw')!
	check_growth()!
	check_removal(disk)!
	audit := os.read_file('/var/log/vinix/auth.log')!
	for action in ['storage-map-apply', 'storage-grow-apply', 'storage-remove-apply'] {
		if !audit.contains('uid=0 run ${action} as root: exit 0')
			|| !audit.contains('uid=0 run ${action} as root: exit 1') {
			return error('missing ${action} outcome in audit: ${audit}')
		}
	}
}

fn main() {
	$if amd64 {
		fd := C.open(c'/dev/com1', C.O_WRONLY)
		if fd >= 0 {
			C.dup2(fd, 1)
			C.dup2(fd, 2)
			C.close(fd)
		}
	}
	println('HWTEST START managed-map')
	flush_stdout()
	exercise() or {
		println('HWTEST FAIL managed-map: ${err}')
		exit(1)
	}
	println('HWTEST PASS managed-map')
	flush_stdout()
	for { C.pause() }
}
