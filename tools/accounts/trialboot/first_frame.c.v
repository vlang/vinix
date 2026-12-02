// SPDX-License-Identifier: GPL-2.0-or-later
module trialboot

import desktop.diagnosticlog

#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.openat(int, &char, int, ...int) int
fn C.mkdirat(int, &char, u32) int
fn C.fstat(int, &C.stat) int
fn C.fstatat(int, &char, &C.stat, int) int
fn C.flock(int, int) int
fn C.fchmod(int, u32) int
fn C.renameat(int, &char, int, &char) int
fn C.unlinkat(int, &char, int) int

pub const first_frame_pending_exit = 75
const first_frame_name = 'vinix-installed-ready'
const first_frame_temporary = '.vinix-installed-ready.pending'
const first_frame_lock = '.vinix-installed-ready.lock'
const first_frame_bytes = 37
const first_frame_directory_flags = C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC

struct FirstFrameDirectory {
	root  int
	fd    int
	owner u32
}

fn first_frame_pending() IError {
	return error_with_code('the current boot has no published desktop first frame', first_frame_pending_exit)
}

fn protected_directory(info C.stat, owner u32) bool {
	return info.st_uid == owner && u32(info.st_mode) & (u32(C.S_IFMT) | 0o022) == u32(C.S_IFDIR)
}

fn open_first_frame_directory(path string, owner u32, create bool) !FirstFrameDirectory {
	root := C.open(path.str, first_frame_directory_flags, 0)
	if root < 0 { return error('cannot open the first-frame root directory') }
	mut opened := false
	defer { if !opened { C.close(root) } }
	mut info := C.stat{}
	if C.fstat(root, unsafe { &info }) != 0 || !protected_directory(info, owner) {
		return error('first-frame root directory has unsafe ownership or permissions')
	}
	if create && C.mkdirat(root, c'run', 0o755) != 0 && C.errno != C.EEXIST {
		return error('cannot create the first-frame runtime directory')
	}
	fd := C.openat(root, c'run', first_frame_directory_flags)
	if fd < 0 {
		if C.errno == C.ENOENT { return first_frame_pending() }
		return error('cannot open the first-frame runtime directory')
	}
	directory := FirstFrameDirectory{root, fd, owner}
	directory.check() or {
		C.close(fd)
		return err
	}
	opened = true
	return directory
}

fn (directory FirstFrameDirectory) close() {
	C.close(directory.fd)
	C.close(directory.root)
}

fn (directory FirstFrameDirectory) check() ! {
	mut named := C.stat{}
	mut opened := C.stat{}
	if C.fstat(directory.root, unsafe { &opened }) != 0 || !protected_directory(opened, directory.owner)
		|| C.fstat(directory.fd, unsafe { &opened }) != 0
		|| C.fstatat(directory.root, c'run', unsafe { &named }, C.AT_SYMLINK_NOFOLLOW) != 0
		|| !protected_directory(named, directory.owner) || !protected_directory(opened, directory.owner)
		|| named.st_dev != opened.st_dev || named.st_ino != opened.st_ino {
		return error('first-frame runtime directory changed or has unsafe ownership or permissions')
	}
}

fn valid_stamp_file(info C.stat, owner u32) bool {
	return info.st_uid == owner && info.st_nlink == 1 && info.st_size == first_frame_bytes
		&& u32(info.st_mode) & (u32(C.S_IFMT) | 0o7777) == u32(C.S_IFREG) | 0o444
}

fn (directory FirstFrameDirectory) read() !string {
	fd := C.openat(directory.fd, first_frame_name.str,
		C.O_RDONLY | C.O_NOFOLLOW | C.O_NONBLOCK | C.O_CLOEXEC)
	if fd < 0 {
		if C.errno == C.ENOENT {
			directory.check()!
			return first_frame_pending()
		}
		return error('cannot open the first-frame stamp')
	}
	defer { C.close(fd) }
	mut info := C.stat{}
	if C.fstat(fd, unsafe { &info }) != 0 || !valid_stamp_file(info, directory.owner) {
		return error('first-frame stamp has unsafe ownership, mode, links or size')
	}
	mut bytes := [first_frame_bytes + 1]u8{}
	mut total := 0
	for total < bytes.len {
		count := C.read(fd, unsafe { &bytes[total] }, u32(bytes.len - total))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return error('cannot read the first-frame stamp') }
		if count == 0 { break }
		total += int(count)
	}
	directory.check()!
	mut named := C.stat{}
	if C.fstatat(directory.fd, first_frame_name.str, unsafe { &named }, C.AT_SYMLINK_NOFOLLOW) != 0
		|| !valid_stamp_file(named, directory.owner) || named.st_dev != info.st_dev || named.st_ino != info.st_ino {
		return error('first-frame stamp changed while reading')
	}
	boot_id := unsafe { tos(&bytes[0], first_frame_bytes - 1) }
	if total != first_frame_bytes || bytes[first_frame_bytes - 1] != `\n`
		|| !diagnosticlog.valid_boot_id(boot_id) {
		return error('invalid first-frame stamp contents')
	}
	return boot_id.clone()
}

fn (directory FirstFrameDirectory) require_current(boot_id string) ! {
	stamped := directory.read()!
	defer { unsafe { stamped.free() } }
	if stamped != boot_id { return error('first-frame stamp belongs to a previous boot') }
}

fn (directory FirstFrameDirectory) lock_writer() !int {
	directory.check()!
	// An ordinary reader can lock a public directory or stamp. Serialize
	// publishers using a separate root-only lock inode.
	fd := C.openat(directory.fd, first_frame_lock.str,
		C.O_WRONLY | C.O_CREAT | C.O_NOFOLLOW | C.O_NONBLOCK | C.O_CLOEXEC, 0o600)
	if fd < 0 { return error('cannot open the first-frame writer lock') }
	mut info := C.stat{}
	if C.fstat(fd, unsafe { &info }) != 0 || info.st_uid != directory.owner || info.st_nlink != 1
		|| u32(info.st_mode) & (u32(C.S_IFMT) | 0o7777) != u32(C.S_IFREG) | 0o600
		|| C.flock(fd, C.LOCK_EX | C.LOCK_NB) != 0 {
		C.close(fd)
		return error('first-frame writer lock is unsafe or busy')
	}
	return fd
}

fn (directory FirstFrameDirectory) remove_previous(boot_id string) ! {
	held := directory.lock_writer()!
	defer { C.close(held) }
	previous := directory.read() or {
		if err.code() == first_frame_pending_exit {
			unsafe { err.free() }
			return
		}
		return err
	}
	defer { unsafe { previous.free() } }
	if previous != boot_id && C.unlinkat(directory.fd, first_frame_name.str, 0) != 0 {
		return error('cannot remove the previous first-frame stamp')
	}
}

fn (directory FirstFrameDirectory) publish(boot_id string) ! {
	if !diagnosticlog.valid_boot_id(boot_id) { return error('invalid boot identifier for first-frame stamp') }
	held := directory.lock_writer()!
	defer { C.close(held) }
	if C.unlinkat(directory.fd, first_frame_temporary.str, 0) != 0 && C.errno != C.ENOENT {
		return error('cannot remove the pending first-frame stamp')
	}
	fd := C.openat(directory.fd, first_frame_temporary.str,
		C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_NOFOLLOW | C.O_CLOEXEC, 0o600)
	if fd < 0 { return error('cannot create the pending first-frame stamp') }
	mut published := false
	defer {
		C.close(fd)
		if !published { C.unlinkat(directory.fd, first_frame_temporary.str, 0) }
	}
	mut data := [first_frame_bytes]u8{}
	for index, byte in boot_id { data[index] = byte }
	data[first_frame_bytes - 1] = `\n`
	if C.write(fd, unsafe { &data[0] }, data.len) != data.len || C.fchmod(fd, 0o444) != 0 {
		return error('cannot write the first-frame stamp')
	}
	directory.check()!
	if C.renameat(directory.fd, first_frame_temporary.str, directory.fd, first_frame_name.str) != 0 {
		return error('cannot publish the first-frame stamp')
	}
	published = true
}

fn first_frame_writer() !FirstFrameDirectory {
	if C.getuid() != 0 || C.geteuid() != 0 { return error('publishing first-frame evidence requires root') }
	return open_first_frame_directory('/', 0, true)
}

// Prepare the protected, possibly persistent runtime on each boot.
pub fn prepare_first_frame() ! {
	boot_id := diagnosticlog.current_boot_id()!
	defer { unsafe { boot_id.free() } }
	directory := first_frame_writer()!
	defer { directory.close() }
	directory.remove_previous(boot_id)!
}

// Only call this after the diagnostics boot probe observes the first frame.
pub fn publish_first_frame() ! {
	boot_id := diagnosticlog.current_boot_id()!
	defer { unsafe { boot_id.free() } }
	directory := first_frame_writer()!
	defer { directory.close() }
	directory.publish(boot_id)!
}

pub fn collect_published_installed_ready(challenge string) !InstalledReadyReceipt {
	if !diagnosticlog.valid_health_challenge(challenge) {
		return error('expected a 64-digit lowercase hexadecimal trial challenge')
	}
	// Keep invalid installed boots terminal even before the first frame.
	installed := collect_installed(challenge)!
	boot_id := diagnosticlog.current_boot_id()!
	directory := open_first_frame_directory('/', 0, false)!
	defer { directory.close() }
	directory.require_current(boot_id)!
	return InstalledReadyReceipt{1, installed, boot_id, desktop_ready_condition}
}
