// SPDX-License-Identifier: GPL-2.0-only
// Linux ABI PID 1: actual socket traffic through the unchanged e1000e driver.
module e1000efixture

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
	// Every fixed-array access below has an explicit local range bound.
	unsafe {
		mut sent := [4096]u8{}
		mut received := [4096]u8{}
		for i in 0 .. 4096 { sent[i] = u8((round * 17 + i * 31 + 0xa5) & 255) }
		mut offset := isize(0)
		for offset < 4096 {
			count := syscall3(1, fd, isize(&sent[offset]), 4096 - offset)
			if count == -11 {
				if !ready(fd, 4) { return false }
				continue
			}
			if count <= 0 || count > 4096 - offset { return false }
			offset += count
		}
		offset = 0
		for offset < 4096 {
			count := syscall3(0, fd, isize(&received[offset]), 4096 - offset)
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
}

// Exercise native sysfs controls so successful cleanup is verified through
// the same path a user invokes, including a fresh original Linux probe.
fn find_bound_device(name &u8) bool {
	// Every fixed-array access below has an explicit local range bound.
	unsafe {
		fd := syscall3(2, isize(c'/sys/bus/pci/drivers/e1000e-linux'), 0x10000, 0)
		if fd < 0 { return false }
		mut entries := [1024]u8{}
		mut found := false
		mut valid := true
		for {
			count := syscall3(217, fd, isize(&entries[0]), 1024)
			if count < 0 || count > 1024 { valid = false; break }
			if count == 0 { break }
			mut offset := isize(0)
			for offset < count {
				if count - offset < 20 { valid = false; break }
				length := isize(entries[offset + 16]) | (isize(entries[offset + 17]) << 8)
				if length < 20 || length > count - offset { valid = false; break }
				if length >= 32 && entries[offset + 19 + 12] == 0
					&& entries[offset + 19 + 4] == u8(58)
					&& entries[offset + 19 + 7] == u8(58)
					&& entries[offset + 19 + 10] == u8(46) {
					// This single-port test must not accidentally choose another NIC.
					if found { valid = false; break }
					for i in 0 .. 12 { name[i] = entries[offset + 19 + i] }
					found = true
				}
				offset += length
			}
			if !valid { break }
		}
		syscall3(3, fd, 0, 0)
		return valid && found
	}
}

fn check_device_attribute(name &u8, suffix &char, expected &char) bool {
	// Every fixed-array access below has an explicit local range bound.
	unsafe {
		mut path := [128]u8{}
		prefix := c'/sys/bus/pci/devices/'
		mut offset := 0
		for prefix[offset] != 0 { path[offset] = u8(prefix[offset]); offset++ }
		for i in 0 .. 12 { path[offset] = name[i]; offset++ }
		path[offset] = u8(47)
		offset++
		mut i := 0
		for suffix[i] != 0 {
			if offset >= 127 { return false }
			path[offset] = u8(suffix[i]); offset++; i++
		}
		fd := syscall3(2, isize(&path[0]), 0, 0)
		if fd < 0 { return false }
		mut value := [64]u8{}
		count := syscall3(0, fd, isize(&value[0]), 64)
		syscall3(3, fd, 0, 0)
		if count < 0 || count >= 64 { return false }
		mut expected_length := isize(0)
		for expected[expected_length] != 0 {
			if expected_length >= count || value[expected_length] != u8(expected[expected_length]) { return false }
			expected_length++
		}
		return count == expected_length
	}
}

fn write_device_control(path &char, name &u8) bool {
	fd := syscall3(2, isize(path), 1, 0)
	if fd < 0 { return false }
	count := syscall3(1, fd, isize(name), 12)
	syscall3(3, fd, 0, 0)
	return count == 12
}

fn rebind_device(serial isize) bool {
	// Every fixed-array access below has an explicit local range bound.
	unsafe {
		mut name := [13]u8{}
		if !find_bound_device(&name[0])
			|| !check_device_attribute(&name[0], c'vendor', c'0x8086\n')
			|| !check_device_attribute(&name[0], c'device', c'0x10d3\n')
			|| !check_device_attribute(&name[0], c'state', c'bound\n') {
			emit(serial, c'E1000E REBIND: failed to identify the bound test device\n')
			return false
		}
		if !write_device_control(c'/sys/bus/pci/drivers/e1000e-linux/unbind', &name[0]) {
			emit(serial, c'E1000E REBIND: checked unbind control failed\n')
			return false
		}
		if !check_device_attribute(&name[0], c'state', c'unbound\n')
			|| !check_device_attribute(&name[0], c'dma', c'domain: none\n') {
			emit(serial, c'E1000E REBIND: unbound state or DMA release was not established\n')
			return false
		}
		if !write_device_control(c'/sys/bus/pci/drivers/e1000e-linux/bind', &name[0])
			|| !check_device_attribute(&name[0], c'state', c'bound\n') {
			emit(serial, c'E1000E REBIND: fresh bind failed\n')
			return false
		}
		emit(serial, c'E1000E REBIND: PASS checked unbind, DMA domain release and fresh probe\n')
		return true
	}
}

fn traffic(serial isize) bool {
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
		if cycle == 0 {
			emit(serial, c'E1000E TCP: first connection verified 1048576 bytes each direction\n')
			if !rebind_device(serial) { return false }
		}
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
		if traffic(serial) {
			emit(serial, c'E1000E TCP: PASS 2097152 bytes each direction across 2 connections\n')
			emit(serial, c'LINUXKPI GUEST: PASS\n')
		} else {
			emit(serial, c'e1000e self-test failed: TCP payload, connection or checked driver rebind\n')
		}
		for { pause() }
	}
}
