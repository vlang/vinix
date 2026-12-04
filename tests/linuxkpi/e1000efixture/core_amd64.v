// SPDX-License-Identifier: GPL-2.0-only
// Linux ABI PID 1: actual socket traffic through the unchanged e1000e driver.
module initfixture

struct Delay {
	seconds isize
	nanoseconds isize
}

struct PollFd {
mut:
	fd i32
	events i16
	revents i16
}

@[inline]
fn syscall3(number isize, a isize, b isize, c isize) isize {
	mut result := isize(0)
	asm volatile amd64 {
		syscall
		; =a (result)
		; a (number)
		  D (a)
		  S (b)
		  d (c)
		; rcx
		  r11
		  memory
	}
	return result
}

fn emit(fd isize, message &char) {
	if fd < 0 { return }
	mut count := isize(0)
	unsafe {
		for message[count] != 0 { count++ }
		syscall3(1, fd, isize(message), count)
	}
}

fn pause() {
	mut delay := Delay{0, 500000000}
	syscall3(35, isize(unsafe { &delay }), 0, 0)
}

fn ready(fd isize, events i16) bool {
	mut poll := PollFd{i32(fd), events, 0}
	result := syscall3(7, isize(unsafe { &poll }), 1, 5000)
	return result == 1 && (poll.revents & events) != 0
}

fn connection() isize {
	// q35's default user network reaches the host loopback through 10.0.2.2.
	// Port 18080, sockaddr_in's original Linux x86-64 byte layout.
	address := [u8(2), 0, 0x46, 0xa0, 10, 0, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0]!
	for _ in 0 .. 30 {
		fd := syscall3(41, 2, 1 | 0x800, 0)
		if fd < 0 { return -1 }
		status := syscall3(42, fd, isize(unsafe { &address[0] }), 16)
		if status == 0 || (status == -115 && ready(fd, 4)) {
			mut peer := [16]u8{}
			mut length := u32(16)
			if syscall3(52, fd, isize(unsafe { &peer[0] }), isize(unsafe { &length })) == 0
				&& length == 16 && peer[2] == 0x46 && peer[3] == 0xa0
				&& peer[4] == 10 && peer[5] == 0 && peer[6] == 2 && peer[7] == 2 {
				return fd
			}
		}
		syscall3(3, fd, 0, 0)
		pause()
	}
	return -1
}

fn transfer(fd isize, round int) bool {
	mut sent := [4096]u8{}
	mut received := [4096]u8{}
	for i in 0 .. 4096 { sent[i] = u8((round * 17 + i * 31 + 0xa5) & 255) }
	mut offset := isize(0)
	for offset < 4096 {
		count := syscall3(1, fd, isize(unsafe { &sent[offset] }), 4096 - offset)
		if count == -11 {
			if !ready(fd, 4) { return false }
			continue
		}
		if count <= 0 || count > 4096 - offset { return false }
		offset += count
	}
	offset = 0
	for offset < 4096 {
		count := syscall3(0, fd, isize(unsafe { &received[offset] }), 4096 - offset)
		if count == -11 {
			if !ready(fd, 1) { return false }
			continue
		}
		if count <= 0 || count > 4096 - offset { return false }
		offset += count
	}
	for i in 0 .. 4096 {
		if sent[i] != received[i] { return false }
	}
	return true
}

fn traffic() bool {
	// Two connections, 2 MiB in each direction: rings and packet backing
	// must be recycled many times, including frames split across TCP reads.
	for cycle in 0 .. 2 {
		fd := connection()
		if fd < 0 { return false }
		mut good := true
		for round in 0 .. 256 {
			if !transfer(fd, cycle * 256 + round) { good = false; break }
		}
		syscall3(3, fd, 0, 0)
		if !good { return false }
	}
	return true
}

@[export: 'vinix_linuxkpi_guest_start'; noreturn]
pub fn start() {
	unsafe {
		// Preserve the standard guest's real CPL3 APIC interrupt workload.
		for _ in 0 .. 8 {
			mut volatile spin := isize(0)
			for spin < 2000000 {
				asm volatile amd64 { ; ; ; memory }
				spin++
			}
			syscall3(39, 0, 0, 0)
		}
		serial := syscall3(2, isize(c'/dev/com1'), 1, 0)
		if traffic() {
			emit(serial, c'E1000E TCP: PASS 2097152 bytes each direction across 2 connections\n')
			emit(serial, c'LINUXKPI GUEST: PASS\n')
		} else {
			emit(serial, c'e1000e self-test failed: bidirectional TCP payload or connection\n')
		}
		for { pause() }
	}
}
