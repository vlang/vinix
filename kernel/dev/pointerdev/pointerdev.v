// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
@[has_globals]
module pointerdev

import resource
import fs
import stat
import klock
import katomic
import errno
import file
import event
import event.eventstruct
import aarch64.virtio_input
import apple.spi_keyboard

// PointerPacket is the whole of what /dev/pointer reports, and a read always
// answers with the current state rather than replaying a queue: a compositor
// redraws from the latest position anyway, and a queue it drains too slowly
// would only make the cursor lag behind the hardware.
//
// `x`/`y` are raw device coordinates in 0..max_x/0..max_y. The reader scales
// them to its own surface, so a display resize needs nothing from the driver.
//
// `buttons` is the level: bit 0 left, bit 1 right, bit 2 middle. `pressed` and
// `released` are the edges seen since the previous read, so a click that both
// starts and ends between two reads is still reported. `scroll` is the wheel
// delta accumulated over the same interval. The optional trailing `scroll_x`
// reports horizontal wheel motion (positive to the right).
pub struct PointerPacket {
pub mut:
	// /dev/pointer is a userspace ABI. Fixed-width fields keep it stable across
	// the kernel's legacy V compiler and userspace's v3 compiler.
	x        i32
	y        i32
	max_x    i32
	max_y    i32
	buttons  u32
	pressed  u32
	released u32
	scroll   i32
	scroll_x i32
}

struct Pointer {
pub mut:
	stat     stat.Stat
	refcount int
	l        klock.Lock
	event    eventstruct.Event
	status   int
	can_mmap bool
}

__global (
	pointer_res = &Pointer(unsafe { nil })
)

fn (mut this Pointer) mmap(_handle voidptr, _page u64, _flags int) voidptr {
	return unsafe { nil }
}

fn (mut this Pointer) read(_handle voidptr, buf voidptr, _loc u64, count u64) ?i64 {
	// Retain the original 32-byte read for existing compositors.
	if count < 32 {
		errno.set(errno.einval)
		return none
	}

	this.l.acquire()

	mut apple := [9]i32{}
	mut packet := PointerPacket{}
	if spi_keyboard.read_pointer(&apple[0]) {
		packet = PointerPacket{
			x: i32(apple[0])
			y: i32(apple[1])
			max_x: i32(apple[2])
			max_y: i32(apple[3])
			buttons: u32(apple[4])
			pressed: u32(apple[5])
			released: u32(apple[6])
			scroll: i32(apple[7])
			scroll_x: i32(apple[8])
		}
	} else {
		// No verified Apple report: preserve the existing QEMU/VirtIO source.
		packet = PointerPacket{
			x: i32(vi_ptr_x)
			y: i32(vi_ptr_y)
			max_x: i32(vi_ptr_max_x)
			max_y: i32(vi_ptr_max_y)
			buttons: vi_ptr_buttons
			pressed: vi_ptr_pressed
			released: vi_ptr_released
			scroll: i32(vi_ptr_scroll)
			scroll_x: i32(vi_ptr_scroll_x)
		}
		vi_ptr_pressed = 0
		vi_ptr_released = 0
		vi_ptr_scroll = 0
		vi_ptr_scroll_x = 0
	}
	this.status &= ~file.pollin

	this.l.release()

	length := if count >= sizeof(PointerPacket) { sizeof(PointerPacket) } else { u32(32) }
	unsafe {
		C.memcpy(buf, &packet, length)
	}

	return i64(length)
}

fn pointer_changed() {
	if pointer_res == unsafe { nil } {
		return
	}
	mut notify := false
	pointer_res.l.acquire()
	if pointer_res.status & file.pollin == 0 {
		pointer_res.status |= file.pollin
		notify = true
	}
	pointer_res.l.release()
	if notify {
		event.trigger(mut pointer_res.event, false)
	}
}

fn (mut this Pointer) write(_handle voidptr, _buf voidptr, _loc u64, count u64) ?i64 {
	return i64(count)
}

// Pointer speed: how far relative motion (a trackpad, a mouse) moves the
// position, as a percentage of what the drivers do by default. The argument
// is the percentage itself, not a pointer to it, as for KDSETMODE. Absolute
// devices, such as the tablet a virtual machine gives, are not changed: their
// position is the host's. The speed is the machine's, not the opener's,
// and outlives the descriptor.
pub const pointer_set_speed = u64(0x56500001)
pub const pointer_get_speed = u64(0x56500002)
pub const pointer_speed_min = 25
pub const pointer_speed_max = 400

__global pointer_speed = int(0)

fn (mut this Pointer) ioctl(handle voidptr, request u64, argp voidptr) ?int {
	match request {
		pointer_set_speed {
			percent := u64(argp)
			if percent < u64(pointer_speed_min) || percent > u64(pointer_speed_max) {
				errno.set(errno.einval)
				return none
			}
			this.l.acquire()
			pointer_speed = int(percent)
			virtio_input.set_relative_speed(pointer_speed)
			spi_keyboard.set_speed(pointer_speed)
			this.l.release()
			return 0
		}
		pointer_get_speed {
			return if pointer_speed == 0 { 100 } else { pointer_speed }
		}
		else {
			return resource.default_ioctl(handle, request, argp)
		}
	}
}

fn (mut this Pointer) unref(_handle voidptr) ? {
	katomic.dec(mut &this.refcount)
}

fn (mut this Pointer) link(_handle voidptr) ? {
	katomic.inc(mut &this.stat.nlink)
}

fn (mut this Pointer) unlink(_handle voidptr) ? {
	katomic.dec(mut &this.stat.nlink)
}

fn (mut this Pointer) grow(_handle voidptr, _new_size u64) ? {
	return none
}

// initialise publishes /dev/pointer. It is created even with no pointer
// hardware present, so a reader can tell "no pointer" (max_x == 0) from
// "kernel too old for this device" (open fails) instead of guessing.
pub fn initialise() {
	mut res := &Pointer{}

	res.stat.size = u64(sizeof(PointerPacket))
	res.stat.blocks = 0
	res.stat.blksize = u64(sizeof(PointerPacket))
	res.stat.rdev = resource.create_dev_id()
	res.stat.mode = 0o666 | stat.ifchr

	// Reads still return the current snapshot immediately. POLLIN now means a
	// fresh input report arrived, allowing compositors to sleep between events.
	res.status |= file.pollout

	pointer_res = res
	virtio_input.set_pointer_event_callback(voidptr(pointer_changed))
	spi_keyboard.set_pointer_event_callback(voidptr(pointer_changed))

	fs.devtmpfs_add_device(res, 'pointer')
}
