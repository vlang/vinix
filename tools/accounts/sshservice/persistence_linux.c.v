// SPDX-License-Identifier: GPL-2.0-or-later
module sshservice

import crypto.rand
import desktop.diagnosticlog
import json2
import os

#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

fn C.openat(int, &char, int, ...int) int
fn C.unlinkat(int, &char, int) int
fn C.renameat(int, &char, int, &char) int
fn C.fsync(int) int
fn C.fchmod(int, u32) int

const profile_name = '.vinix-ssh.json'
const profile_limit = 256 * 1024
const ssh_file_limit = 32 * 1024
const config_dir = '/etc/ssh'
const dropin_dir = 'sshd_config.d'
const boot_stamp = 'ssh-enabled-boot'
const host_key_names = ['ssh_host_rsa_key', 'ssh_host_ecdsa_key', 'ssh_host_ed25519_key']

struct BootProfile {
	version int               @[required]
	files   map[string]string @[required]
}

fn durable_root(mounts string) bool {
	// /root may be a mount of its own, or part of an installed disk root.
	mut filesystem := ''
	mut root_filesystem := ''
	for line in mounts.split_into_lines() {
		fields := line.fields()
		if fields.len < 4 { continue }
		if fields[1] == '/' { root_filesystem = fields[2] }
		if fields[1] == '/root' { filesystem = fields[2] }
	}
	return (if filesystem == '' { root_filesystem } else { filesystem }) in [
		'ans-persist',
		'ext2',
		'ext4',
		'btrfs',
	]
}

fn trusted_directory(path string) !int {
	fd := C.open(path.str, C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 { return error('cannot open ${path}') }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_uid != 0 || info.st_mode & 0o022 != 0 {
		C.close(fd)
		return error('${path} must be controlled by root')
	}
	return fd
}

// Bind reads to a checked directory and refuse aliases, special files and
// oversize input before reading any bytes.
fn open_ssh_file_at(directory int, name string, mode u32, limit int) !int {
	fd := C.openat(directory, name.str, C.O_RDONLY | C.O_NONBLOCK | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 {
		if C.errno == C.ENOENT { return -1 }
		return error('cannot open SSH file ${name}')
	}
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_uid != 0 || info.st_nlink != 1
		|| info.st_mode & 0o177777 != 0o100000 | mode || info.st_size <= 0 || info.st_size > limit {
		C.close(fd)
		return error('SSH file ${name} has unsafe ownership, permissions or size')
	}
	return fd
}

fn read_at(directory int, name string, mode u32, limit int) !string {
	fd := open_ssh_file_at(directory, name, mode, limit)!
	if fd < 0 { return '' }
	defer { C.close(fd) }
	mut bytes := []u8{len: limit + 1}
	mut used := 0
	for used < bytes.len {
		got := C.read(fd, unsafe { &bytes[used] }, uint(bytes.len - used))
		if got < 0 && C.errno == C.EINTR { continue }
		if got < 0 { return error('cannot read SSH file ${name}') }
		if got == 0 && used > 0 { return bytes[..used].bytestr() }
		if got == 0 { return error('SSH file ${name} was truncated during read') }
		used += got
	}
	return error('SSH file ${name} is too large')
}

fn boot_profile_present() !bool {
	root := trusted_directory('/root')!
	defer { C.close(root) }
	fd := open_ssh_file_at(root, profile_name, 0o600, profile_limit)!
	if fd < 0 { return false }
	C.close(fd)
	return true
}

fn replace_at(directory int, name string, text string, mode u32) ! {
	temporary := '.vinix-ssh-' + rand.bytes(12)!.hex()
	fd := C.openat(directory, temporary.str, C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_NOFOLLOW | C.O_CLOEXEC, 0o600)
	if fd < 0 { return error('cannot create temporary SSH file') }
	defer {
		C.close(fd)
		C.unlinkat(directory, temporary.str, 0)
	}
	mut written := 0
	for written < text.len {
		put := C.write(fd, unsafe { text.str + written }, uint(text.len - written))
		if put < 0 && C.errno == C.EINTR { continue }
		if put <= 0 { return error('cannot write SSH file ${name}') }
		written += put
	}
	if C.fchmod(fd, mode) != 0 || C.fsync(fd) != 0 {
		return error('cannot sync SSH file ${name}')
	}
	if C.renameat(directory, temporary.str, directory, name.str) != 0 || C.fsync(directory) != 0 {
		return error('cannot publish and sync SSH file ${name}')
	}
}

fn valid_dropin(name string) bool {
	if !name.ends_with('.conf') || name.starts_with('.') || name.len > 128 { return false }
	for ch in name {
		if !(ch >= `a` && ch <= `z`) && !(ch >= `A` && ch <= `Z`)
			&& !(ch >= `0` && ch <= `9`) && ch !in [`-`, `_`, `.`]! {
			return false
		}
	}
	return true
}

fn validate_profile(profile BootProfile) ! {
	if profile.version != 1 || profile.files.len > 40 || 'sshd_config' !in profile.files {
		return error('unsupported saved SSH configuration')
	}
	mut private_keys := 0
	for name, text in profile.files {
		if text.len == 0 || text.len > ssh_file_limit || text.contains('\x00') {
			return error('invalid saved SSH file ${name}')
		}
		if name in host_key_names {
			private_keys++
			continue
		}
		if name.ends_with('.pub') && name.all_before_last('.pub') in host_key_names { continue }
		if name != 'sshd_config' && (!name.starts_with(dropin_dir + '/')
			|| !valid_dropin(name.all_after('/'))) {
			return error('unsupported saved SSH file name')
		}
		for line in text.split_into_lines() {
			fields := line.all_before('#').replace('=', ' ').fields()
			if fields.len == 0 || fields[0].trim('"').to_lower() != 'include' { continue }
			if name != 'sshd_config' || fields.len != 2
				|| fields[1].trim('"') != '/etc/ssh/sshd_config.d/*.conf' {
				return error('persistent SSH supports only the packaged sshd_config.d include')
			}
		}
	}
	if private_keys == 0 { return error('generate SSH host keys with ssh-keygen -A first') }
}

fn acquire_profile_lock(root int) !int {
	fd := C.openat(root, c'.vinix-ssh.lock', C.O_RDWR | C.O_CREAT | C.O_NOFOLLOW | C.O_CLOEXEC | C.O_NONBLOCK, 0o600)
	if fd < 0 { return error('cannot open persistent SSH lock') }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_uid != 0 || info.st_nlink != 1
		|| info.st_mode & 0o177777 != 0o100600 || C.flock(fd, C.LOCK_EX | C.LOCK_NB) != 0 {
		C.close(fd)
		return error('cannot lock persistent SSH settings')
	}
	return fd
}

fn capture_profile() !BootProfile {
	check_directory('/etc')!
	main := trusted_directory(config_dir)!
	defer { C.close(main) }
	dropins := trusted_directory(config_dir + '/' + dropin_dir)!
	defer { C.close(dropins) }
	mut files := map[string]string{}
	config := read_at(main, 'sshd_config', 0o644, ssh_file_limit)!
	if config == '' { return error('missing /etc/ssh/sshd_config') }
	files['sshd_config'] = config
	for name in os.ls(config_dir + '/' + dropin_dir)! {
		if !name.ends_with('.conf') || name.starts_with('.') { continue }
		if !valid_dropin(name) || files.len >= 32 {
			return error('too many or invalid SSH drop-ins')
		}
		content := read_at(dropins, name, 0o644, ssh_file_limit)!
		if content == '' { return error('SSH drop-in changed during save') }
		files[dropin_dir + '/' + name] = content
	}
	for key in host_key_names {
		private := read_at(main, key, 0o600, ssh_file_limit)!
		if private == '' { continue }
		files[key] = private
		public := read_at(main, key + '.pub', 0o644, ssh_file_limit)!
		if public != '' { files[key + '.pub'] = public }
	}
	profile := BootProfile{ version: 1, files: files }
	validate_profile(profile)!
	return profile
}

fn restore_profile(profile BootProfile) ! {
	validate_profile(profile)!
	check_directory('/etc')!
	main := trusted_directory(config_dir)!
	defer { C.close(main) }
	dropins := trusted_directory(config_dir + '/' + dropin_dir)!
	defer { C.close(dropins) }
	// An added drop-in can override the reviewed authentication settings.
	for name in os.ls(config_dir + '/' + dropin_dir)! {
		if name.ends_with('.conf') && !name.starts_with('.') && dropin_dir + '/' + name !in profile.files {
			return error('Review the new SSH drop-in ${name} and run ssh-enable again')
		}
	}
	for key in host_key_names {
		if key !in profile.files && read_at(main, key, 0o600, ssh_file_limit)! != '' {
			return error('Review the new SSH host key ${key} and run ssh-enable again')
		}
	}
	for name, text in profile.files {
		if name.starts_with(dropin_dir + '/') {
			replace_at(dropins, name.all_after('/'), text, 0o644)!
		} else {
			replace_at(main, name, text, if name in host_key_names {
				u32(0o600)
			} else {
				u32(0o644)
			})!
		}
	}
}

fn save_autostart() ! {
	if !durable_root(os.read_file('/proc/mounts')!) {
		return error('SSH autostart requires a persistent /root or installed system disk')
	}
	root := trusted_directory('/root')!
	defer { C.close(root) }
	held := acquire_profile_lock(root)!
	defer { C.close(held) }
	profile := capture_profile()!
	verify_configuration(false)!
	encoded := json2.encode(profile)
	if encoded.len > profile_limit { return error('saved SSH configuration is too large') }
	replace_at(root, profile_name, encoded, 0o600)!
}

fn disable_autostart() ! {
	root := trusted_directory('/root')!
	defer { C.close(root) }
	held := acquire_profile_lock(root)!
	defer { C.close(held) }
	if C.unlinkat(root, profile_name.str, 0) != 0 {
		if C.errno == C.ENOENT { return }
		return error('cannot remove the saved SSH configuration')
	}
	if C.fsync(root) != 0 { return error('cannot sync removal of the saved SSH configuration') }
}

fn restore_autostart() !bool {
	root := trusted_directory('/root')!
	defer { C.close(root) }
	held := acquire_profile_lock(root)!
	defer { C.close(held) }
	encoded := read_at(root, profile_name, 0o600, profile_limit)!
	if encoded == '' { return false }
	runtime := trusted_directory(service_dir)!
	defer { C.close(runtime) }
	boot_id := diagnosticlog.current_boot_id()!
	if read_at(runtime, boot_stamp, 0o600, 36)! == boot_id { return false }
	profile := json2.decode[BootProfile](encoded) or { return error('invalid saved SSH profile') }
	restore_profile(profile)!
	// Record the attempt before starting so a desktop restart in this boot
	// cannot override the administrator's explicit ssh-stop.
	replace_at(runtime, boot_stamp, boot_id, 0o600)!
	return true
}
