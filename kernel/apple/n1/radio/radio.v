// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The Wi-Fi of Apple's N1 ("Centauri"), the radio of the M5 machines: a PCIe device of
// three functions whose firmware runs from the host's memory. Control (function 0) is
// the boot loader and owner of the chip, Alpha (function 1) is Wi-Fi, Beta (function 2)
// is Bluetooth, which is left alone.
//
// The module knows the chip only through apple.n1.bus, so that the build machine can run
// it against a model of the chip (tests/apple-n1/radio). It follows the Linux driver of
// Aurora and Omarchy for the T6050: n1-centauri_pci.c and n1-centauri_ipc.c for the boot
// (boot.v), n1-centauri_wifi.c for the rest (rings.v, command.v, scan.v, join.v, data.v).
//
// All methods are called by one thread. Interrupts are not used: poll() looks at every
// ring, and whatever waits for an answer keeps looking at them while it does. Nothing is
// allocated after new() but the DMA memory boot() asks the bus for, which the chip keeps
// for as long as the machine is on.
//
// The device is not trusted: its indices and lengths are checked before they are used,
// and what it can make the driver do in one call is bounded.
module radio

import apple.n1.bus
import wpapsk

// The states of the /dev/wlan0 interface (kernel/c/brcm_m1.h), which the desktop and
// wifi-ctl know from the M1's Broadcom chip.
pub const state_chip = u32(1)
pub const state_booting = u32(2)
pub const state_ready = u32(3)
pub const state_joining = u32(4)
pub const state_link = u32(5)
pub const state_fault = u32(6)

// Its results.
pub const err_invalid = i32(-1)
pub const err_again = i32(-2)
pub const err_io = i32(-3)
pub const err_timeout = i32(-4)
pub const err_protocol = i32(-5)
pub const err_unsupported = i32(-6)
pub const err_no_link = i32(-7)

// How the last join ended, at byte 216 of the status.
pub const join_none = u32(0)
pub const join_running = u32(1)
pub const join_up = u32(2)
pub const join_not_found = u32(3)
pub const join_unsupported = u32(4)
pub const join_refused = u32(5) // the firmware would not take a command of it
pub const join_wrong_key = u32(6)
pub const join_failed = u32(7) // the network or the firmware ended it
pub const join_silent = u32(8) // the network, or the firmware, did not answer
pub const join_lost = u32(9) // it was up
pub const join_cancelled = u32(10)

pub const status_size = u32(256)
pub const networks_size = u32(1552)
pub const join_size = u32(104)
pub const frame_max = u32(1514)
pub const frame_min = u32(14)

const network_max = u32(32)
const bss_max = u32(96)
// Events the driver does nothing with are told of this many times.
const unknown_events = u32(32)

// What the thread is in the middle of: the next thing to happen is the answer to a
// command, an event, or the end of a wait.
enum Task {
	idle
	scan_reply
	scan_wait
	scan_stop
	setup_reply
	connect_reply
	connect_wait
	join_pause
	leave_reply
	leave_wait
}

pub struct Radio {
pub mut:
	// Given a format with up to three numbers, as "%u" or "%x". May be left out.
	log fn (&char, u32, u32, u32) = unsafe { nil }
	// Point the functions' message signalled interrupts at a page of memory nobody looks
	// at, instead of leaving them off. See message_page() in boot.v.
	message_pages bool
mut:
	hw  bus.Bus
	mac [6]u8

	phase     u32 = state_chip
	failure   i32
	attempted bool
	stopped   bool
	radio_on  bool
	// Whether a function reaches memory by now.
	mastered [3]bool
	// The boot stage reached, and what was seen there.
	stage       u32
	details     [3]u32
	device_id   u32
	alpha_stage u32

	// Memory of the chip.
	firmware   bus.Memory
	descriptor bus.Memory
	secondary  bus.Memory
	control    Context
	alpha      Context
	hello_rx   bus.Memory
	hello_tx   bus.Memory
	debug_rx   bus.Memory
	window     bus.Memory
	pages      [3]bus.Memory

	// The command and event rings (rings.v). Ring 0 is the one of the messages.
	rings_up  bool
	data_open u32
	data_head u16 // of the receive completions, as the device last said
	rx_next   [5]u16
	rx_head   [5]u16
	packet    [2048]u8 // the event or answer being looked at
	message   [512]u8  // the message or command being made
	entry     [32]u8   // the completion being looked at
	unknown   u32

	// The command in flight, of which there is one at most (command.v).
	command_head     u16
	command_sequence u16
	command_id       u32
	command_busy     bool
	command_deadline u64
	reply_status     u16
	reply_more       bool
	reply_size       u32
	reply            [2024]u8
	last_command     u32 // that did not succeed
	last_status      u32
	// Slot of the command that carries a key, until it is erased.
	secret_slot u16
	secret_held bool

	task          Task
	task_deadline u64

	// What the firmware told of itself at start.
	six_ghz       bool
	channel_count u32
	channel_flags [101]u8 // by the band plan, scan.v

	// The scan.
	scanning      bool
	scan_error    i32
	scan_phase    u32
	scan_sequence u8
	scan_done     bool
	scan_status   u16
	scan_channels u32
	scan_for_join bool
	scan_round    u32
	reported      [59]bool // 6 GHz channels the APs of the other bands tell of
	bss           [96]Bss
	bss_count     u32
	// Of them, as networks() has it: status() is asked for often.
	networks_shown u32
	bss_shown      [96]bool
	recount        bool

	// The join.
	joining         bool
	join_result     u32
	join_status     u32
	attempt_result  u32
	attempt_error   i32
	join_band       u8
	join_flags      u32 // the RSN flags of the BSS
	join_bssid      [6]u8
	join_channel    u8
	join_tries      u32
	join_no_six     bool
	join_fresh      bool // only what the last scan heard counts
	ssid            [32]u8
	ssid_size       u32
	passphrase      [64]u8
	passphrase_size u32
	pmk             [32]u8
	connect_event   bool
	connect_status  u16
	lost_event      bool
	lost_status     u16
	leave_pending   bool
	leave_result    i32
	host_awake      bool
	tx_defaults     u32
	setup_step      u32

	// The data rings (data.v).
	received_tail u16
	received_post u16
	received_due  u32 // taken since the device was last told
	received_lost u32
	frame_at      u32
	frame_size    u32
	frame_cookie  u16
	frame_known   bool
	sent_tail     u16
	sent_post     u16
	busy          [2048]bool // transmit buffers the device has
	rx_frames     u64
	tx_frames     u64
	tx_failed     u32
	drops         u64
	rx_bad        u32
}

// The one allocation. `mac` is six bytes.
pub fn new(hw bus.Bus, mac &u8) &Radio {
	// Not &Radio{}: V makes that on the stack first.
	mut r := unsafe { &Radio(vcalloc(int(sizeof(Radio)))) }
	r.hw = hw
	r.phase = state_chip
	unsafe { C.memcpy(voidptr(&r.mac[0]), voidptr(mac), 6) }
	return r
}

// For the glue's own lines.

pub fn (r &Radio) state() u32 {
	return r.phase
}

pub fn (r &Radio) last_error() i32 {
	return r.failure
}

// The stage boot() reached (see stage_name) and up to three values seen there.
pub fn (r &Radio) boot_stage() u32 {
	return r.stage
}

pub fn (r &Radio) detail(i u32) u32 {
	return if i < 3 { r.details[i] } else { u32(0) }
}

// The last command that did not succeed, and the firmware's status of it (0: no answer).
pub fn (r &Radio) failed_command() u32 {
	return r.last_command
}

pub fn (r &Radio) failed_status() u32 {
	return r.last_status
}

fn (r &Radio) say(text &char, a u32, b u32, c u32) {
	if voidptr(r.log) != unsafe { nil } {
		r.log(text, a, b, c)
	}
}

// The end of it: the chip stays as it is and nothing more is asked of it. What the first
// failure was is kept.
fn (mut r Radio) fault(result i32) {
	if r.phase == state_fault {
		return
	}
	r.phase = state_fault
	r.failure = result
	r.radio_on = false
	r.command_busy = false
	r.task = .idle
	if r.scanning {
		r.scanning = false
		r.scan_error = result
	}
	r.leave_pending = false
	if r.joining {
		r.joining = false
		r.join_result = join_silent
	}
	r.forget_key()
	// The firmware may not have read the command, but it answers for nothing any more.
	r.erase_secret()
	r.say(c'n1: stopped: error -%u at stage %u, Alpha stage 0x%x\n', u32(-result), r.stage, r.alpha_stage)
}

// The credentials of a join that is over.
fn (mut r Radio) forget_key() {
	wpapsk.erase(unsafe { &r.passphrase[0] }, 64)
	wpapsk.erase(unsafe { &r.pmk[0] }, 32)
	r.passphrase_size = 0
}

// Whether commands can be given at all.
fn (r &Radio) alive() bool {
	return !r.stopped && r.phase >= state_ready && r.phase != state_fault
}

// Services every ring and event and takes the scan, the join or the leaving a step
// further. Never waits. 1 if received frames wait to be read.
pub fn (mut r Radio) poll() i32 {
	if !r.alive() {
		return 0
	}
	if !r.service() {
		return 0
	}
	r.advance()
	if r.phase != state_link {
		return 0
	}
	r.publish_received()
	return if r.frames_wait() { i32(1) } else { i32(0) }
}

// Takes the chip away from memory. What it was given stays given. Nothing is read from
// or written to it or to its memory afterwards.
pub fn (mut r Radio) stop() {
	if r.stopped {
		return
	}
	mut fenced := true
	for i in 0 .. 3 {
		if r.mastered[i] {
			if !r.hw.master(r.hw.context, i, false) {
				fenced = false
			}
			r.mastered[i] = false
		}
	}
	r.phase = state_fault
	r.failure = if fenced { err_no_link } else { err_io }
	r.radio_on = false
	r.command_busy = false
	r.task = .idle
	r.scanning = false
	r.joining = false
	r.leave_pending = false
	r.forget_key()
	r.erase_secret()
	r.stopped = true
}

// The /dev/wlan0 status, 256 bytes; its fields are in kernel/c/brcm_m1.h. From byte 176
// it is this driver's own:
//
//	176 boot stage            180 three details of it
//	192 Alpha's stage         196 last command that failed   200 its status
//	204 status of the scan    208 BSSes heard                212 channels usable
//	216 how the join ended    220 its status                 224 status of the loss
//	228 frames not sent       232 receive completions refused
//	236 the network's channel and band (16 bits each)        240 its BSSID
pub fn (r &Radio) status(out &u8) i32 {
	if out == unsafe { nil } {
		return err_invalid
	}
	unsafe { C.memset(voidptr(out), 0, status_size) }
	put32(out, 0, r.phase)
	put32(out, 4, u32(r.failure))
	put32(out, 8, r.device_id)
	put64(out, 16, r.rx_frames)
	put64(out, 24, r.tx_frames)
	unsafe {
		C.memcpy(voidptr(out + 32), voidptr(&r.mac[0]), 6)
		C.memcpy(voidptr(out + 40), voidptr(c'N1'), 2)
		C.memcpy(voidptr(out + 56), voidptr(c'Apple'), 5)
		C.memcpy(voidptr(out + 120), voidptr(c'apple,centauri'), 14)
	}
	put64(out, 152, r.drops)
	put32(out, 160, if r.radio_on { u32(1) } else { u32(0) })
	put32(out, 164, if r.scanning { u32(1) } else { u32(0) })
	put32(out, 168, r.networks_shown)
	put32(out, 172, u32(r.scan_error))
	put32(out, 176, r.stage)
	put32(out, 180, r.details[0])
	put32(out, 184, r.details[1])
	put32(out, 188, r.details[2])
	put32(out, 192, r.alpha_stage)
	put32(out, 196, r.last_command)
	put32(out, 200, r.last_status)
	put32(out, 204, r.scan_status)
	put32(out, 208, r.bss_count)
	put32(out, 212, r.channel_count)
	put32(out, 216, r.join_result)
	put32(out, 220, r.join_status)
	put32(out, 224, r.lost_status)
	put32(out, 228, r.tx_failed)
	put32(out, 232, r.rx_bad)
	if r.phase == state_link {
		put16(out, 236, r.join_channel)
		put16(out, 238, r.join_band)
		unsafe { C.memcpy(voidptr(out + 240), voidptr(&r.join_bssid[0]), 6) }
	}
	return 0
}

// Whether BSS `i` is the one its network is shown by: the strongest of the same name and
// privacy. A network that hides its name is every BSS of it by itself.
fn (r &Radio) shown(i u32) bool {
	for j in u32(0) .. r.bss_count {
		if j == i || r.bss[j].secure != r.bss[i].secure || r.bss[j].ssid_size != r.bss[i].ssid_size {
			continue
		}
		if r.bss[i].ssid_size == 0
			|| !same(unsafe { &r.bss[j].ssid[0] }, unsafe { &r.bss[i].ssid[0] }, r.bss[i].ssid_size) {
			continue
		}
		if r.bss[j].rssi > r.bss[i].rssi || (r.bss[j].rssi == r.bss[i].rssi && j < i) {
			return false
		}
	}
	return true
}

fn (mut r Radio) count_networks() {
	r.recount = false
	r.networks_shown = 0
	for i in u32(0) .. r.bss_count {
		r.bss_shown[i] = r.shown(i)
		if r.bss_shown[i] && r.networks_shown < network_max {
			r.networks_shown++
		}
	}
}

// The networks heard, the strongest first, 1552 bytes: see kernel/c/brcm_m1.h.
pub fn (r &Radio) networks(out &u8) i32 {
	if out == unsafe { nil } {
		return err_invalid
	}
	unsafe { C.memset(voidptr(out), 0, networks_size) }
	put32(out, 0, 1)
	put32(out, 4, r.networks_shown)
	put32(out, 8, if r.scanning { u32(1) } else { u32(0) })
	put32(out, 12, u32(r.scan_error))
	mut last := bss_max
	for count in u32(0) .. r.networks_shown {
		// The next one after the last: weaker, or as strong and later in the list.
		mut best := bss_max
		for i in u32(0) .. r.bss_count {
			if !r.bss_shown[i] || (last < bss_max && (r.bss[i].rssi > r.bss[last].rssi
				|| (r.bss[i].rssi == r.bss[last].rssi && i <= last))) {
				continue
			}
			if best == bss_max || r.bss[i].rssi > r.bss[best].rssi {
				best = i
			}
		}
		if best == bss_max {
			break
		}
		last = best
		unsafe {
			at := 16 + count * 48
			out[at] = u8(r.bss[best].ssid_size)
			out[at + 1] = if r.bss[best].secure { u8(1) } else { u8(0) }
			put16(out, at + 2, r.bss[best].channel)
			put16(out, at + 4, u16(i16(r.bss[best].rssi)))
			C.memcpy(voidptr(out + at + 8), voidptr(&r.bss[best].bssid[0]), 6)
			C.memcpy(voidptr(out + at + 16), voidptr(&r.bss[best].ssid[0]), r.bss[best].ssid_size)
		}
	}
	return 0
}
