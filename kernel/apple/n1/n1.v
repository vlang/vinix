// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Wi-Fi on the M5: Apple's N1.
//
// One thread owns the chip. It finds the port (board), gives the chip its firmware
// (/lib/firmware/apple/centauri/<model>-ftab.bin, which tools/apple-n1/firmware makes
// from the macOS of the same Mac) and then does everything the protocol (radio) does:
// nothing of it has a lock. Others ask the thread for what they want. What they read --
// the state, the networks -- it has published; what they send it takes from a queue.
//
// /dev/wlan0 is that of the M1's chip (apple/wifi), with the same calls.
@[has_globals]
module n1

import apple.n1.board
import apple.n1.radio
import devcore
import devicetree
import errno
import event
import fwload
import katomic
import klock
import memory
import sched
import socket.inet
import time

pub const status_bytes = 256
pub const networks_bytes = 1552
const request_bytes = 128

const op_join = u32(1)
const op_radio = u32(2)
const op_scan = u32(3)
const op_boot = u32(4)
const op_stop = u32(5)
const op_park = u32(6)

const asked_nothing = u32(0)
const asked = u32(1)
const taken = u32(2)
const answered = u32(3)
const given_up = u32(4)

// Longer than any of them takes, the start of the firmware with its two times twenty
// seconds and the link's way down and up again included.
const answer_wait_ms = u64(60000)
// How long a restart waits for the thread to take the chip off the bus.
const park_wait_ms = u64(5000)

const frame_bytes = 1514
const queue_frames = 128

// How long the thread waits with nothing to do: while frames come and go, and else.
const busy_wait_ns = i64(1000000)
const idle_wait_ns = i64(20000000)
const publish_every_us = u64(100000)

const state_fault = u32(6)
const state_link = u32(5)

struct Frame {
mut:
	length u32
	data   [1516]u8
}

__global (
	n1_lock     klock.Lock
	n1_started  = false
	n1_timer    = &time.Timer(unsafe { nil })
	n1_radio    = &radio.Radio(unsafe { nil })
	n1_mac      [6]u8
	n1_attached = false
	n1_stopped  = false
	// What others read.
	n1_status   [status_bytes]u8
	n1_networks [networks_bytes]u8
	// What somebody asked for.
	n1_busy    = u32(0)
	n1_step    = u32(0)
	n1_op      = u32(0)
	n1_answer  = i32(0)
	n1_request [request_bytes]u8
	// Frames on their way out, oldest at n1_first.
	n1_queue   = &Frame(unsafe { nil })
	n1_first   = u32(0)
	n1_waiting = u32(0)
	n1_dropped = u64(0)
	// What the thread copies a frame through.
	n1_frame [1516]u8
)

// Whether this is a machine whose Wi-Fi is the N1.
pub fn present() bool {
	return devicetree.is_apple_adt() && devicetree.adt_chip_id() == 0x6050
}

// Called once, with the console, for a machine where Wi-Fi was asked for. Nothing but
// the thread touches the chip, and it may take its time.
pub fn initialise() bool {
	if n1_started {
		return true
	}
	bridge := devicetree.find_node('/arm-io/apcie0/pci-bridge0') or {
		println('n1: no port for an N1 in the Apple device tree')
		return false
	}
	if !find_address(bridge) {
		println('n1: the Apple device tree gives the N1 no address')
		return false
	}
	// Made once and kept.
	n1_queue = unsafe { &Frame(memory.calloc(u64(queue_frames), sizeof(Frame))) }
	if n1_queue == unsafe { nil } {
		return false
	}
	n1_timer = time.new_timer(time.TimeSpec{ tv_nsec: idle_wait_ns })
	unsafe { C.memcpy(&n1_status[32], &n1_mac[0], 6) }
	n1_started = true
	spawn service()
	register()
	return true
}

// On the device list, so that it is told of a restart: one with the link alive may not
// come back (Linux, apple_pcie_shutdown).
fn register() {
	mut driver := devcore.register_driver(devcore.Driver{
		name:     'apple-n1'
		bus:      .platform
		shutdown: before_restart
	}) or { return }
	mut device := devcore.new_device(.platform, 'apple-n1')
	device.compatible = 'pci106b,1901'
	if devcore.add(mut device) {
		devcore.claim(mut device, mut driver)
	}
}

fn before_restart(mut _ devcore.Device) {
	ask(op_park, unsafe { nil }, 0, park_wait_ms)
}

// iBoot puts the address into the node of the function that is the radio.
fn find_address(bridge &devicetree.DTNode) bool {
	for child in bridge.children {
		value := devicetree.get_property(child, 'local-mac-address') or { continue }
		kinds := devicetree.get_string_prop(child, 'name') or { '' }
		if value.len != 6 || kinds != 'centauri-alpha' {
			continue
		}
		bytes := unsafe { &u8(value.data) }
		mut any := u8(0)
		for i in 0 .. 6 {
			unsafe {
				n1_mac[i] = bytes[i]
				any |= bytes[i]
			}
		}
		return any != 0 && n1_mac[0] & 1 == 0
	}
	return false
}

// What the chip is told it is in: the board and the SoC.
fn platform_id() ?u32 {
	chosen := devicetree.find_node('/chosen') or { return none }
	id := devicetree.get_le_u32(chosen, 'board-id') or { return none }
	return id << 16 | devicetree.adt_chip_id()
}

// The name of the firmware file, from the Mac's model: J716cAP is j716c. The caller
// frees it.
fn firmware_name() ?string {
	root := devicetree.find_node('/') or { return none }
	kinds := devicetree.get_string_list(root, 'compatible') or { return none }
	defer { unsafe { kinds.free() } }
	for kind in kinds {
		if kind.len < 4 || kind.len > 10 || !kind.ends_with('AP') {
			continue
		}
		mut name := unsafe { memory.calloc(64, 1) }
		mut length := 0
		out := unsafe { &u8(name) }
		for c in 'apple/centauri/' {
			unsafe { out[length] = c }
			length++
		}
		for i in 0 .. kind.len - 2 {
			c := kind[i]
			unsafe { out[length] = if c >= `A` && c <= `Z` { c + 32 } else { c } }
			length++
		}
		for c in '-ftab.bin' {
			unsafe { out[length] = c }
			length++
		}
		return unsafe { tos(out, length) }
	}
	return none
}

fn start_chip() i32 {
	if n1_radio == unsafe { nil } {
		bus := board.open() or {
			println('n1: the port did not come up; no Wi-Fi')
			return -5
		}
		n1_radio = radio.new(*bus, &n1_mac[0])
		n1_radio.log = say
		publish()
	}
	platform := platform_id() or { return -5 }
	name := firmware_name() or { return -5 }
	defer { unsafe { memory.free(voidptr(name.str)) } }
	image := fwload.request(name) or {
		C.kprintf(c'n1: no firmware at /lib/firmware/%.*s (error %llu); make it with tools/apple-n1/firmware\n',
			i32(name.len), name.str, u64(errno.get()))
		return -5
	}
	C.kprintf(c'n1: starting the firmware, %llu bytes\n', u64(image.size))
	result := n1_radio.boot(image.data, image.size, platform)
	fwload.release(image)
	publish()
	if result != 0 {
		C.kprintf(c'n1: the firmware did not start: error %d\n', result)
		report()
		return result
	}
	println('n1: firmware running')
	// So that the first boots on a machine without a keyboard show whether it hears.
	if n1_radio.scan() != 0 {
		println('n1: the first scan was refused')
	}
	return 0
}

// The radio's own lines.
fn say(text &char, a u32, b u32, c u32) {
	C.kprintf(text, a, b, c)
}

// What is known of a failure, for a photograph of the screen.
fn report() {
	C.kprintf(c'n1: at stage %u (%s): 0x%x 0x%x 0x%x\n', n1_radio.boot_stage(),
		radio.stage_name(n1_radio.boot_stage()), n1_radio.detail(0), n1_radio.detail(1), n1_radio.detail(2))
	if n1_radio.failed_command() != 0 {
		C.kprintf(c'n1: command 0x%x, status %u\n', n1_radio.failed_command(), n1_radio.failed_status())
	}
	board.report()
}

fn publish() {
	n1_lock.acquire()
	defer { n1_lock.release() }
	if n1_radio == unsafe { nil } {
		return
	}
	n1_radio.status(&n1_status[0])
	n1_radio.networks(&n1_networks[0])
}

fn status_word(at int) u32 {
	return u32(n1_status[at]) | u32(n1_status[at + 1]) << 8 | u32(n1_status[at + 2]) << 16 | u32(n1_status[
		at + 3]) << 24
}

fn service() {
	start_chip()
	mut published := u64(0)
	mut told_networks := false
	for !n1_stopped {
		if katomic.cas(mut &n1_step, asked, taken) {
			n1_answer = serve(n1_op)
			unsafe { C.memset(&n1_request[0], 0, request_bytes) }
			publish()
			if !katomic.cas(mut &n1_step, taken, answered) {
				// Nobody waits for it any more.
				katomic.store(mut &n1_step, asked_nothing)
				katomic.store(mut &n1_busy, u32(0))
			}
		}
		mut busy := false
		if n1_radio != unsafe { nil } {
			more := n1_radio.poll()
			now := devcore.now_ns() / 1000
			if now - published >= publish_every_us {
				published = now
				publish()
				follow_link()
				if !told_networks && status_word(164) == 0 && status_word(0) == 3 {
					told_networks = true
					C.kprintf(c'n1: the first scan found %u networks (error %d)\n', status_word(168),
						i32(status_word(172)))
				}
			}
			if n1_attached {
				busy = exchange(more > 0)
			}
		}
		n1_timer.when = time.TimeSpec{
			tv_nsec: if busy { busy_wait_ns } else if n1_attached { 4 * busy_wait_ns } else { idle_wait_ns }
		}
		n1_timer.arm()
		event.await_one(mut n1_timer.event, true) or {}
		n1_timer.disarm()
	}
	sched.dequeue_and_die()
}

fn serve(op u32) i32 {
	if op == op_boot {
		return start_chip()
	}
	if n1_radio == unsafe { nil } {
		return -5
	}
	match op {
		op_join {
			return n1_radio.join(&n1_request[0])
		}
		op_radio {
			return n1_radio.radio(&n1_request[0])
		}
		op_scan {
			return n1_radio.scan()
		}
		op_stop {
			n1_radio.stop()
			return 0
		}
		op_park {
			n1_radio.stop()
			board.park()
			return 0
		}
		else {
			return -1
		}
	}
}

// The IP stack gets the link when it is authenticated and loses it with it.
fn follow_link() {
	state := status_word(0)
	if state == state_link && !n1_attached {
		// Before: the stack asks for an address as soon as it has the link.
		n1_attached = true
		if !inet.attach(&n1_mac, inet.driver_apple_wifi) {
			n1_attached = false
		}
		if n1_attached {
			println('n1: authenticated link attached to the IP stack; DHCP requested')
		}
	} else if state != state_link && n1_attached {
		n1_lock.acquire()
		n1_attached = false
		n1_waiting = 0
		n1_lock.release()
		inet.detach_owned(inet.driver_apple_wifi)
		C.kprintf(c'n1: link lost, error %d\n', i32(status_word(4)))
	}
}

// Frames in and out, a few of either at a time, so that the answers of the IP stack to
// the ones that came have room in the queue.
fn exchange(there bool) bool {
	mut more := there
	mut busy := there
	for _ in 0 .. 8 {
		for taken_in := 0; more && taken_in < queue_frames / 4; taken_in++ {
			got := n1_radio.read(&n1_frame[0], u32(frame_bytes))
			if got <= 0 {
				more = false
				break
			}
			inet.receive_owned(inet.driver_apple_wifi, &n1_frame[0], u64(got))
		}
		busy = transmit() || busy
		if !more {
			break
		}
	}
	return busy
}

fn transmit() bool {
	mut any := false
	for _ in 0 .. queue_frames {
		n1_lock.acquire()
		if n1_waiting == 0 {
			n1_lock.release()
			break
		}
		frame := unsafe { &n1_queue[n1_first] }
		length := frame.length
		unsafe { C.memcpy(&n1_frame[0], &frame.data[0], length) }
		n1_lock.release()
		// Nobody else takes frames out, so it is still the first.
		result := n1_radio.send(&n1_frame[0], length)
		if result == -2 {
			return true
		}
		n1_lock.acquire()
		if n1_waiting > 0 {
			n1_first = (n1_first + 1) % u32(queue_frames)
			n1_waiting--
		}
		if result != 0 {
			n1_dropped++
		}
		n1_lock.release()
		any = true
	}
	return any
}

// A frame of the IP stack's, which holds its lock: it is only queued here.
pub fn send(frame voidptr, length u64) int {
	if frame == unsafe { nil } || length < 14 || length > frame_bytes {
		return -1
	}
	n1_lock.acquire()
	if !n1_attached || n1_waiting == u32(queue_frames) {
		n1_dropped++
		n1_lock.release()
		return -1
	}
	at := (n1_first + n1_waiting) % u32(queue_frames)
	mut slot := unsafe { &n1_queue[at] }
	slot.length = u32(length)
	unsafe { C.memcpy(&slot.data[0], frame, length) }
	n1_waiting++
	n1_lock.release()
	event.trigger(mut n1_timer.event, false)
	return 0
}

// Ask the thread and wait for its answer, so long at most. `request` is copied and may
// be nil.
fn ask(op u32, request &u8, bytes int, limit_ms u64) i32 {
	if !n1_started || !katomic.cas(mut &n1_busy, u32(0), u32(1)) {
		return -2
	}
	if bytes > 0 {
		unsafe { C.memcpy(&n1_request[0], request, bytes) }
	}
	n1_op = op
	katomic.store(mut &n1_step, asked)
	event.trigger(mut n1_timer.event, false)
	mut waited := u64(0)
	for katomic.load(&n1_step) != answered && waited < limit_ms {
		devcore.sleep_ms(2)
		waited += 2
	}
	if katomic.load(&n1_step) != answered {
		// Not begun, it is taken back. Begun, the thread opens the way again when it
		// is done, so that its answer is not taken for another's.
		if katomic.cas(mut &n1_step, asked, asked_nothing) {
			unsafe { C.memset(&n1_request[0], 0, request_bytes) }
			katomic.store(mut &n1_busy, u32(0))
			return -4
		}
		if katomic.cas(mut &n1_step, taken, given_up) {
			return -4
		}
	}
	result := n1_answer
	katomic.store(mut &n1_step, asked_nothing)
	katomic.store(mut &n1_busy, u32(0))
	return result
}

pub fn status(output &u8) {
	n1_lock.acquire()
	unsafe { C.memcpy(output, &n1_status[0], status_bytes) }
	n1_lock.release()
}

pub fn networks(output &u8) {
	n1_lock.acquire()
	unsafe { C.memcpy(output, &n1_networks[0], networks_bytes) }
	n1_lock.release()
}

pub fn join(request &u8) i32 {
	return ask(op_join, request, 104, answer_wait_ms)
}

pub fn set_radio(request &u8) i32 {
	return ask(op_radio, request, 4, answer_wait_ms)
}

pub fn scan() i32 {
	return ask(op_scan, unsafe { nil }, 0, answer_wait_ms)
}

pub fn boot() i32 {
	return ask(op_boot, unsafe { nil }, 0, answer_wait_ms)
}

pub fn stop() i32 {
	return ask(op_stop, unsafe { nil }, 0, answer_wait_ms)
}
