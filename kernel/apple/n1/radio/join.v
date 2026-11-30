// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Joining and leaving a network. The firmware does all of it: authentication, SAE and
// the four way handshake included. For WPA2-Personal it wants the pairwise master key,
// which is made of the passphrase here; for WPA3-Personal the passphrase itself. What it
// puts into the association request is the RSN element the driver gives it, so that is
// made here too, as wpa_supplicant would.
//
// The connect command names an access point, so the driver picks one of what the last
// scan heard, scanning first if it has none fresh. If that one does not answer, or
// cannot be joined at 6 GHz, the next one is tried: what wpa_supplicant does on Linux.
//
// After n1-centauri_wifi.c of the Linux driver.
module radio

import wpapsk

const tx_profile = [u8(0x54), 1, 10, 0, 0, 8, 0, 0, 0xff, 0xff, 0xff, 0xff, 1, 1]!
const connect_timeouts = [u32(260), 6000, 2000, 15000, 300]!
const mld_defaults = [u8(1), 0, 1, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 3, 0, 0]!

const auth_open = u8(0)
const auth_sae = u8(3)
const key_psk = u8(4)
const key_sae = u8(8)

const connect_fixed = u32(130)
const join_limit = u64(15000000)
const leave_limit = u64(5000000)
const join_rest = u64(300000)
const join_tries_max = u32(4)
// A network heard this long ago is scanned for again before it is joined.
const join_age = u64(30000000)

// Of the firmware's statuses (its own table of them is AciWifiErrorCodeEnum in the
// "_wcl" section of its image): 1 to 99 are reasons of a deauthentication, 100 to 299
// the network's status codes plus 100, and 300 and up its own.
fn no_answer(status u16) bool {
	// A probe, the authentication or the association that timed out, or was given up
	// for a poor link.
	return status in [u16(305), 306, 308, 352, 353, 355]!
}

fn wrong_key(status u16) bool {
	// Reasons 2, 14 and 15, the network's status 15, a security failure or timeout, the
	// handshake's timeout and MIC, SAE's confirm.
	return status in [u16(2), 14, 15, 115, 311, 316, 362, 365, 386]!
}

// The key management a BSS is joined with, or 0 if it cannot be.
fn key_for(flags u32, band u8) u8 {
	if flags & rsn_pairwise == 0 || flags & rsn_group == 0 {
		return 0
	}
	protected := flags & rsn_capable != 0 && flags & rsn_bip != 0
	if flags & rsn_sae != 0 && protected {
		return key_sae
	}
	// 6 GHz has WPA3 only.
	if flags & rsn_psk != 0 && band != band_6 && (protected || flags & rsn_required == 0) {
		return key_psk
	}
	return 0
}

// Starts joining a network: 104 bytes, see kernel/c/brcm_m1.h. 0 says that it has begun;
// how it ends is seen in the state and, at byte 216, in status(). A network that is
// joined already is left first.
pub fn (mut r Radio) join(request &u8) i32 {
	if request == unsafe { nil } || !r.alive() || !r.radio_on {
		return err_invalid
	}
	name_size := get32(request, 0)
	size := get32(request, 4)
	// An open network is not joined, as with the M1's chip.
	if name_size == 0 || name_size > 32 || size < 8 || size > 63 {
		return err_invalid
	}
	for i in u32(0) .. size {
		c := unsafe { request[40 + i] }
		if c < 32 || c > 126 {
			return err_invalid
		}
	}
	if r.scanning || r.joining || r.leave_pending || r.task != .idle || r.command_busy {
		return err_again
	}
	if r.phase == state_link {
		result := r.leave(3)
		// If it would not, there was nothing to leave.
		if r.phase == state_fault || r.leave_pending {
			return result
		}
	}
	r.ssid_size = name_size
	r.passphrase_size = size
	unsafe {
		C.memcpy(voidptr(&r.ssid[0]), voidptr(request + 8), name_size)
		C.memcpy(voidptr(&r.passphrase[0]), voidptr(request + 40), size)
	}
	// Some 30 ms, so not in poll(), where it is known whether it is needed.
	wpapsk.derive_pmk(unsafe { &r.passphrase[0] }, size, unsafe { &r.ssid[0] }, name_size, unsafe {
		&r.pmk[0]
	})
	r.joining = true
	r.join_result = join_running
	r.join_status = 0
	r.join_tries = 0
	r.join_no_six = false
	r.join_fresh = false
	r.failure = 0
	r.phase = state_joining
	for i in u32(0) .. r.bss_count {
		r.bss[i].tried = false
	}
	r.next_candidate()
	// What the firmware refuses at once is worth an error.
	mut turns := 4 * (command_limit / 500 + 100)
	for r.task == .setup_reply || r.task == .connect_reply {
		if !r.service() {
			return r.failure
		}
		r.advance()
		if r.task != .setup_reply && r.task != .connect_reply {
			break
		}
		if turns == 0 {
			r.unanswered()
			break
		}
		turns--
		r.pause(500)
	}
	return if r.joining || r.phase == state_link { i32(0) } else { r.failure }
}

// The best of the BSSes the join could try next, or bss_max.
fn (r &Radio) candidate() u32 {
	mut best := bss_max
	mut best_score := i32(-1000)
	now := r.now()
	for i in u32(0) .. r.bss_count {
		b := unsafe { &r.bss[i] }
		if b.tried || b.ssid_size != r.ssid_size
			|| !same(unsafe { &b.ssid[0] }, unsafe { &r.ssid[0] }, r.ssid_size)
			|| key_for(b.flags, b.band) == 0 {
			continue
		}
		if b.band == band_6 && (r.join_no_six || !r.six_ghz) {
			continue
		}
		if r.join_fresh && b.round != r.scan_round {
			continue
		}
		if !r.join_fresh && now - b.seen > join_age {
			continue
		}
		// The bands with room are worth some of the signal.
		score := i32(b.rssi) + if b.band == band_5 {
			i32(10)
		} else if b.band == band_6 {
			i32(5)
		} else {
			i32(0)
		}
		if score > best_score {
			best = i
			best_score = score
		}
	}
	return best
}

// Tries the next BSS of the network, scans for it, or gives up.
fn (mut r Radio) next_candidate() {
	place := r.candidate()
	if place < bss_max && r.join_tries < join_tries_max {
		r.join_tries++
		r.bss[place].tried = true
		r.join_bssid = r.bss[place].bssid
		r.join_channel = r.bss[place].channel
		r.join_band = r.bss[place].band
		r.join_flags = r.bss[place].flags
		r.setup_step = 0
		r.set_up()
		return
	}
	if r.join_tries != 0 {
		r.end_join(r.attempt_result, r.attempt_error)
		return
	}
	if !r.join_fresh {
		result := r.start_scan(true)
		if result != 0 {
			r.end_join(if result == err_refused { join_refused } else { join_failed }, r.public(result))
		}
		return
	}
	// The name may be there, but not for us.
	for i in u32(0) .. r.bss_count {
		if r.bss[i].round == r.scan_round && r.bss[i].ssid_size == r.ssid_size
			&& same(unsafe { &r.bss[i].ssid[0] }, unsafe { &r.ssid[0] }, r.ssid_size) {
			r.end_join(join_unsupported, err_unsupported)
			return
		}
	}
	r.end_join(join_not_found, err_no_link)
}

// The commands before the first join since the firmware started, one at a time, and then
// the join's own. The firmware may refuse the former. Without the first of them it takes
// the host to be asleep, powers its PHYs down and crashes after a while.
fn (mut r Radio) set_up() {
	m := unsafe { &r.message[0] }
	for r.setup_step < 3 {
		r.clear_message()
		mut id := command_host_power
		mut size := u32(3)
		if r.setup_step == 0 {
			if r.host_awake {
				r.setup_step++
				continue
			}
		} else {
			if r.tx_defaults & r.setup_step != 0 {
				r.setup_step++
				continue
			}
			if r.setup_step == 1 {
				// How long a packet of each kind may wait, in microseconds.
				id = command_lifetime
				size = 20
				for i in u32(0) .. 4 {
					put32(m, 4 + 4 * i, 2000000)
				}
			} else {
				id = command_tx_profile
				size = 14
				for i in 0 .. 14 {
					r.message[i] = tx_profile[i]
				}
			}
		}
		result := r.submit(id, m, size)
		if result != 0 {
			r.end_join(join_refused, r.public(result))
			return
		}
		r.task = .setup_reply
		return
	}
	size := r.make_connect()
	r.connect_event = false
	r.connect_status = 0
	r.lost_event = false
	r.lost_status = 0
	r.secret_slot = r.command_head
	r.secret_held = true
	result := r.submit(command_connect, m, size)
	wpapsk.erase(m, 512)
	if result != 0 {
		r.end_join(join_refused, r.public(result))
		return
	}
	r.say(c'n1: joining on channel %u of band %u, RSN flags 0x%x\n', r.join_channel, r.join_band, r.join_flags)
	r.task = .connect_reply
}

fn (mut r Radio) tlv(at u32, tag u16, size u32) u32 {
	m := unsafe { &r.message[0] }
	put16(m, at, tag)
	put16(m, at + 2, u16(size))
	return at + 4
}

// The connect command, in r.message. Its first 130 bytes are in place, the rest TLVs.
fn (mut r Radio) make_connect() u32 {
	m := unsafe { &r.message[0] }
	key := key_for(r.join_flags, r.join_band)
	protected := r.join_flags & rsn_capable != 0 && r.join_flags & rsn_bip != 0
	r.clear_message()
	r.message[0] = 1
	unsafe { C.memcpy(voidptr(m + 1), voidptr(&r.join_bssid[0]), 6) }
	r.message[7] = r.join_channel
	r.message[8] = r.join_band
	r.message[0x46] = if key == key_sae { auth_sae } else { auth_open }
	r.message[0x47] = key
	put16(m, 0x48, 4) // CCMP
	if key == key_psk {
		put16(m, 0x4a, 32)
		unsafe { C.memcpy(voidptr(m + 0x4c), voidptr(&r.pmk[0]), 32) }
	}
	// The join mode.
	mut at := r.tlv(connect_fixed, 304, 1)
	r.message[at] = 5
	at++
	// Timeouts of the connection in milliseconds. Those that are not given are taken as
	// zero, and the handshake's timer then ends it before it begins.
	at = r.tlv(at, 63763, 20)
	for i in u32(0) .. 5 {
		put32(m, at + 4 * i, connect_timeouts[i])
	}
	at += 20
	at = r.tlv(at, 342, 3 + r.ssid_size)
	r.message[at] = 1
	r.message[at + 1] = 4
	r.message[at + 2] = u8(r.ssid_size)
	unsafe { C.memcpy(voidptr(m + at + 3), voidptr(&r.ssid[0]), r.ssid_size) }
	at += 3 + r.ssid_size
	// The RSN element of the association request: version 1, CCMP, CCMP, the key
	// management, and, where management frames are protected, what with.
	element := if protected { u32(26) } else { u32(20) }
	at = r.tlv(at, 48, element)
	put16(m, at, 1)
	put32_big(m, at + 2, cipher_ccmp)
	put16(m, at + 6, 1)
	put32_big(m, at + 8, cipher_ccmp)
	put16(m, at + 12, 1)
	put32_big(m, at + 14, if key == key_sae { suite_sae } else { suite_psk })
	put16(m, at + 18, (if r.join_flags & bss_wmm != 0 { u16(0xc) } else { u16(0) }) | (if protected {
		u16(0x80)
	} else {
		u16(0)
	}))
	if protected {
		put16(m, at + 20, 0) // no PMKID
		put32_big(m, at + 22, cipher_bip)
	}
	at += element
	if key == key_sae {
		at = r.tlv(at, 313, 2 + r.passphrase_size)
		put16(m, at, u16(r.passphrase_size))
		unsafe { C.memcpy(voidptr(m + at + 2), voidptr(&r.passphrase[0]), r.passphrase_size) }
		at += 2 + r.passphrase_size
	}
	// No security roaming groups.
	at = r.tlv(at, 316, 1)
	at++
	// One link, as the interface's defaults have it.
	at = r.tlv(at, 376, 14)
	for i in u32(0) .. 14 {
		r.message[at + i] = mld_defaults[i]
	}
	return at + 14
}

// The buffer of the connect command has a key in it. It is erased when the attempt is
// over and the firmware has taken the command out of the ring. That it has is not enough:
// the device may read a buffer after it is done with the descriptor.
fn (mut r Radio) release_secret() {
	tail := r.alpha.read(transfer_tails, 1)
	if tail >= ring_slots[1] {
		return
	}
	untaken := (r.command_head + ring_slots[1] - tail) % ring_slots[1]
	age := (r.command_head + ring_slots[1] - r.secret_slot) % ring_slots[1]
	if untaken < age {
		r.barrier()
		r.erase_secret()
	}
}

fn (mut r Radio) erase_secret() {
	if !r.secret_held {
		return
	}
	r.secret_held = false
	wpapsk.erase(r.window_at(command_buffers + u32(r.secret_slot) * buffer_size), buffer_size)
}

// One access point would not have us. Another one may.
fn (mut r Radio) attempt_failed(result u32, code i32, again bool) {
	r.attempt_result = result
	r.attempt_error = code
	mut more := again
	if r.join_band == band_6 {
		// Those at 6 GHz often do not hear a station as well as it hears them.
		r.join_no_six = true
		more = true
	}
	if more && !r.leave_pending && r.join_tries < join_tries_max && r.candidate() < bss_max {
		r.task = .join_pause
		r.task_deadline = r.now() + join_rest
		return
	}
	r.end_join(result, code)
}

fn (mut r Radio) end_join(result u32, code i32) {
	r.joining = false
	r.join_result = result
	r.forget_key()
	if r.phase == state_fault {
		return
	}
	if result == join_up {
		r.failure = 0
		r.phase = state_link
	} else {
		r.failure = code
		r.phase = state_ready
		r.say(c'n1: the join ended with result %u, firmware status %u\n', result, r.join_status, 0)
	}
	r.task = .idle
}

// Takes what is under way as far as it can go now.
fn (mut r Radio) advance() {
	r.step()
	if r.secret_held && r.task != .connect_reply && r.task != .connect_wait {
		r.release_secret()
	}
}

fn (mut r Radio) step() {
	if !r.in_time() {
		return
	}
	if r.phase == state_link && r.lost_event {
		r.lost_event = false
		r.phase = state_ready
		r.failure = err_no_link
		r.join_result = join_lost
		r.frame_known = false
		r.say(c'n1: the network is lost, firmware status %u\n', r.lost_status, 0, 0)
	}
	match r.task {
		.idle {}
		.scan_reply, .scan_wait, .scan_stop {
			r.advance_scan()
		}
		.setup_reply {
			if r.command_busy {
				return
			}
			if r.reply_status == 0 {
				if r.setup_step == 0 {
					r.host_awake = true
				} else {
					r.tx_defaults |= r.setup_step
				}
			}
			r.setup_step++
			r.set_up()
		}
		.connect_reply {
			if r.command_busy {
				return
			}
			r.join_status = r.reply_status
			if r.reply_status != 0 {
				r.end_join(join_refused, err_io)
				return
			}
			r.task = .connect_wait
			r.task_deadline = r.now() + join_limit
			r.connecting()
		}
		.connect_wait {
			r.connecting()
		}
		.join_pause {
			if r.now() >= r.task_deadline {
				r.next_candidate()
			}
		}
		.leave_reply {
			if r.command_busy {
				return
			}
			if r.reply_status == 0 && r.reply_more && r.leave_pending {
				r.task = .leave_wait
				r.task_deadline = r.now() + leave_limit
				return
			}
			r.leave_pending = false
			done := r.reply_status == 0 || r.reply_status == status_idle
			r.left(if done { i32(0) } else { err_refused })
		}
		.leave_wait {
			if !r.leave_pending {
				r.left(0)
			} else if r.now() >= r.task_deadline {
				r.left(err_timeout)
			}
		}
	}
}

// The connect command was taken: how it ends is an event.
fn (mut r Radio) connecting() {
	if r.lost_event {
		r.lost_event = false
		r.join_status = r.lost_status
		r.attempt_failed(if wrong_key(r.lost_status) { join_wrong_key } else { join_failed }, err_no_link,
			false)
	} else if r.connect_event {
		status := r.connect_status
		r.join_status = status
		if status == 0 {
			r.frame_known = false
			r.end_join(join_up, 0)
			r.say(c'n1: joined on channel %u of band %u\n', r.join_channel, r.join_band, 0)
		} else if no_answer(status) {
			r.attempt_failed(join_silent, err_timeout, true)
		} else {
			r.attempt_failed(if wrong_key(status) { join_wrong_key } else { join_failed }, err_no_link,
				false)
		}
	} else if r.now() >= r.task_deadline {
		// It may still be at it.
		result := r.start_leave(3)
		if result != 0 {
			r.end_join(join_silent, err_timeout)
		}
	}
}

fn (mut r Radio) start_leave(reason u16) i32 {
	m := unsafe { &r.message[0] }
	r.clear_message()
	put16(m, 0, reason)
	put16(m, 8, 328)
	put16(m, 10, 4)
	put32(m, 12, 10)
	r.leave_result = 0
	result := r.submit(command_disconnect, m, 16)
	if result != 0 {
		return result
	}
	r.leave_pending = true
	r.task = .leave_reply
	return 0
}

// The leaving is over, or has been waited for long enough.
fn (mut r Radio) left(result i32) {
	r.leave_result = result
	r.task = .idle
	if r.joining {
		r.attempt_failed(join_silent, err_timeout, true)
	}
}

// Leaves the network, or stops joining one, and waits for the firmware to have done so.
fn (mut r Radio) leave(reason u16) i32 {
	if r.phase == state_link {
		r.phase = state_ready
		r.frame_known = false
	}
	result := r.start_leave(reason)
	if result != 0 {
		return result
	}
	code := r.settle()
	return if code != 0 { code } else { r.public(r.leave_result) }
}

// Waits for what is under way to end, each step of which has its own limit.
fn (mut r Radio) settle() i32 {
	mut turns := u32(20000)
	for r.task != .idle {
		if !r.service() {
			return r.failure
		}
		r.advance()
		if r.task == .idle || r.phase == state_fault {
			break
		}
		if turns == 0 {
			r.fault(err_timeout)
			break
		}
		turns--
		r.pause(500)
	}
	return if r.phase == state_fault { r.failure } else { i32(0) }
}

// Switches the radio on or off: 4 bytes, 1 or 0. Off leaves the network and ends what is
// under way; the firmware keeps running without an interface.
pub fn (mut r Radio) radio(request &u8) i32 {
	if request == unsafe { nil } || !r.alive() {
		return err_invalid
	}
	wanted := get32(request, 0)
	if wanted > 1 {
		return err_invalid
	}
	if r.radio_on == (wanted == 1) {
		return 0
	}
	if wanted == 1 {
		result := r.configure()
		if result == 0 {
			r.radio_on = true
			r.failure = 0
		}
		return r.public(result)
	}
	mut result := r.cancel_scan()
	if result != 0 {
		return result
	}
	was_joining := r.joining
	if was_joining {
		// The scan of it is cancelled, and what comes after is not wanted.
		r.joining = false
		r.forget_key()
		if r.command_busy {
			result = r.answered()
			if result != 0 && result != err_refused {
				return result
			}
		}
		r.end_join(join_cancelled, 0)
	} else {
		result = r.settle()
		if result != 0 {
			return result
		}
	}
	if was_joining || r.phase == state_link {
		result = r.leave(3)
		if r.phase == state_fault {
			return result
		}
	}
	r.clear_message()
	result = r.command(command_interface_stop, 5)
	if result == 0 {
		r.radio_on = false
		r.leave_pending = false
		r.failure = 0
	}
	return r.public(result)
}
