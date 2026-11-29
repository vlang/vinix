// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// The pointer speed the kernel applies to relative motion: an Apple
// touchpad, a PS/2 touchpad or mouse, a USB mouse. The kernel keeps it only
// while it runs, so the desktop puts the saved one back when it starts, and
// Settings sets it the moment it is chosen. A tablet, which is what a virtual
// machine usually gives, says where it is and is not changed.
module main

const pointer_device_path = '/dev/pointer'
// dev.pointerdev and dev.mouse: the argument is the percentage itself.
const pointer_ioctl_set_speed = u64(0x56500001)
const pointer_ioctl_get_speed = u64(0x56500002)

// PointerSpeedIO is the device behind the speed, replaceable by tests.
struct PointerSpeedIO {
	open  fn (string) int = desktop_open_ro_nonblock
	ioctl fn (int, u64, voidptr) int = desktop_ioctl
	close fn (int) int = desktop_close
}

// read_pointer_speed_with is the kernel's current speed, or none from a kernel
// that cannot change it.
fn read_pointer_speed_with(io PointerSpeedIO) ?int {
	fd := io.open(pointer_device_path)
	if fd < 0 {
		return none
	}
	speed := io.ioctl(fd, pointer_ioctl_get_speed, unsafe { nil })
	io.close(fd)
	if speed <= 0 {
		return none
	}
	return speed
}

fn set_pointer_speed_with(io PointerSpeedIO, percent int) bool {
	if !pointer_speed_offered(percent) {
		return false
	}
	fd := io.open(pointer_device_path)
	if fd < 0 {
		return false
	}
	result := io.ioctl(fd, pointer_ioctl_set_speed, voidptr(uint(percent)))
	io.close(fd)
	return result == 0
}

fn read_pointer_speed() ?int {
	return read_pointer_speed_with(PointerSpeedIO{})
}

fn set_pointer_speed(percent int) bool {
	return set_pointer_speed_with(PointerSpeedIO{}, percent)
}

// apply_pointer_speed puts the saved speed back. A kernel that already has
// it, or cannot take it, is left alone.
fn apply_pointer_speed_with(io PointerSpeedIO, settings &Settings) {
	current := read_pointer_speed_with(io) or { return }
	if current != settings.pointer_speed {
		set_pointer_speed_with(io, settings.pointer_speed)
	}
}

fn apply_pointer_speed(settings &Settings) {
	apply_pointer_speed_with(PointerSpeedIO{}, settings)
}
