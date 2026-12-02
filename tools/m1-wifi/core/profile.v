// SPDX-License-Identifier: ISC
@[translated]
module wificli

import wpapsk

#include "wifi_v.h"

fn C.getenv(&char) &char
fn C.mkstemp(&char) i32
fn C.unlink(&char) i32
fn C.rename(&char, &char) i32
fn C.write(i32, voidptr, usize) isize
fn C.fsync(i32) i32
fn C.geteuid() u32

// "VWP1", SSID length, 32 SSID bytes, and the derived 32-byte WPA2 key.
const profile_size = 69

fn profile_path(out &char, size usize, name &char) bool {
	unsafe {
		home := C.getenv(c'HOME')
		if home == nil || home[0] != `/` {
			return false
		}
		n := C.snprintf(out, size, c'%s/%s', home, name)
		return n >= 0 && usize(n) < size
	}
}

fn read_exact(fd i32, out &u8, size usize) bool {
	unsafe {
		mut received := usize(0)
		for received < size {
			n := C.read(fd, out + received, size - received)
			if n < 0 && C.vkw_errno() == C.EINTR { continue }
			if n <= 0 { return false }
			received += usize(n)
		}
		return true
	}
}

fn sync_file(fd i32) bool {
	for {
		if C.fsync(fd) == 0 { return true }
		if C.vkw_errno() != C.EINTR { return false }
	}
	return false
}

fn derive_profile(request &u8, profile &u8) bool {
	unsafe {
		C.memcpy(profile, c'VWP1', 4)
		ssid_size := le32(request)
		profile[4] = u8(ssid_size)
		C.memcpy(profile + 5, request + 8, ssid_size)
		return wpapsk.derive_pmk(request + 40, le32(request + 4), request + 8, ssid_size,
			profile + 37)
	}
}

fn save_profile(profile &u8) bool {
	unsafe {
		mut path := [4096]char{}
		mut temporary := [4096]char{}
		if !profile_path(&path[0], sizeof(path), c'.vinix-wifi')
			|| !profile_path(&temporary[0], sizeof(temporary), c'.vinix-wifi.XXXXXX') {
			return false
		}
		dir := C.open(C.getenv(c'HOME'), C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC)
		if dir < 0 { return false }
		defer { C.close(dir) }
		fd := C.mkstemp(&temporary[0])
		if fd < 0 { return false }
		defer { C.close(fd) }
		mut sent := usize(0)
		for sent < profile_size {
			n := C.write(fd, profile + sent, profile_size - sent)
			if n < 0 && C.vkw_errno() == C.EINTR { continue }
			if n <= 0 { break }
			sent += usize(n)
		}
		if sent != profile_size || !sync_file(fd) || C.rename(&temporary[0], &path[0]) != 0 {
			C.unlink(&temporary[0])
			return false
		}
		// Some Vinix filesystems accept fsync only on files. Sync again after
		// rename to drain the device's metadata writes there.
		return sync_file(dir) || (C.vkw_errno() == C.EINVAL && sync_file(fd))
	}
}

// A missing profile is normal on a new account. A malformed or exposed
// profile is an error and must never cause a join.
fn read_profile(request &u8) i32 {
	unsafe {
		mut path := [4096]char{}
		if !profile_path(&path[0], sizeof(path), c'.vinix-wifi') { return 0 }
		fd := C.open(&path[0], C.O_RDONLY | C.O_NONBLOCK | C.O_NOFOLLOW | C.O_CLOEXEC)
		if fd < 0 { return if C.vkw_errno() == C.ENOENT { 0 } else { -1 } }
		defer { C.close(fd) }
		mut profile := [profile_size]u8{}
		defer { wipe(&profile[0], sizeof(profile)) }
		if !private_profile(fd, sizeof(profile)) || !read_exact(fd, &profile[0], sizeof(profile))
			|| C.memcmp(&profile[0], c'VWP1', 4) != 0 || profile[4] == 0 || profile[4] > 32 {
			return -1
		}
		put32(request, u32(profile[4]))
		put32(request + 4, 64)
		C.memcpy(request + 8, &profile[5], profile[4])
		hex := c'0123456789abcdef'
		for i in 0 .. 32 {
			request[40 + 2 * i] = u8(hex[profile[37 + i] >> 4])
			request[41 + 2 * i] = u8(hex[profile[37 + i] & 15])
		}
		return 1
	}
}

fn forget_profile() i32 {
	unsafe {
		mut path := [4096]char{}
		if !profile_path(&path[0], sizeof(path), c'.vinix-wifi') { return 1 }
		if C.unlink(&path[0]) == 0 || C.vkw_errno() == C.ENOENT { return 0 }
		die(c'forget saved Wi-Fi network')
		return 1
	}
}
