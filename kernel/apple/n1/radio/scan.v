// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Channels, scanning, and the networks heard. The firmware has the list of channels the
// machine may use and how, and is the only one to have it: a channel it leaves out is
// not scanned, and one it marks is only listened to.
//
// A scan is a command per group of channels, each ended by an event; what is heard
// meanwhile comes as beacons and probe responses on ring 4. The 2.4 and 5 GHz channels
// go first; of the 6 GHz ones, the preferred scanning channels and those the access
// points heard by then say they have neighbours on.
//
// After n1-centauri_wifi.c of the Linux driver, whose 6 GHz channels are picked for it
// by cfg80211 in the same way.
module radio

const band_2 = u8(0)
const band_5 = u8(1)
const band_6 = u8(2)

// The flags of the firmware's list, of a channel of a scan, and of channel_flags.
const channel_passive = u8(0x10)
const channel_radar = u8(0x40)
const channel_usable = u8(0x80)

// The band plan is 14 channels of 2.4 GHz, 28 of 5 GHz and 59 of 6 GHz, in this order.
const plan_5 = u32(14)
const plan_6 = u32(42)
const plan_size = u32(101)

const scan_channels_max = u32(59)
const dwell_active = u16(40)
const dwell_listen = u16(110)
// What the firmware writes before a frame it heard.
const beacon_prefix = u32(0x60)
const beacon_fixed = u32(36)

const cipher_ccmp = u32(0x000fac04)
const cipher_bip = u32(0x000fac06)
const suite_psk = u32(0x000fac02)
const suite_sae = u32(0x000fac08)

// What a network's RSN element says, as far as it matters.
const rsn_psk = u32(1)
const rsn_sae = u32(2)
const rsn_pairwise = u32(4) // CCMP is among the pairwise ciphers
const rsn_group = u32(8) // and is the group cipher
const rsn_capable = u32(16) // of management frame protection
const rsn_required = u32(32) // which a station must use
const rsn_bip = u32(64) // with the cipher the driver can name
const bss_wmm = u32(128)

struct Bss {
mut:
	bssid     [6]u8
	ssid      [32]u8
	ssid_size u32
	channel   u8
	band      u8
	rssi      i8
	secure    bool
	flags     u32
	round     u32 // of the scan it was last heard in
	seen      u64
	tried     bool // by the join under way
}

// The place in the band plan, or plan_size.
fn plan_index(band u8, number u32) u32 {
	match band {
		band_2 {
			if number >= 1 && number <= 14 {
				return number - 1
			}
		}
		band_5 {
			if number >= 36 && number <= 64 && number % 4 == 0 {
				return plan_5 + (number - 36) / 4
			}
			if number >= 100 && number <= 144 && number % 4 == 0 {
				return plan_5 + 8 + (number - 100) / 4
			}
			if number >= 149 && number <= 177 && number % 4 == 1 {
				return plan_5 + 20 + (number - 149) / 4
			}
		}
		band_6 {
			if number >= 1 && number <= 233 && number % 4 == 1 {
				return plan_6 + (number - 1) / 4
			}
		}
		else {}
	}
	return plan_size
}

fn plan_channel(index u32) (u8, u8) {
	if index < plan_5 {
		return band_2, u8(index + 1)
	}
	if index < plan_5 + 8 {
		return band_5, u8(36 + (index - plan_5) * 4)
	}
	if index < plan_5 + 20 {
		return band_5, u8(100 + (index - plan_5 - 8) * 4)
	}
	if index < plan_6 {
		return band_5, u8(149 + (index - plan_5 - 20) * 4)
	}
	return band_6, u8(1 + (index - plan_6) * 4)
}

// The channels and the capabilities, once the interface is there. A firmware that will
// not say leaves the 2.4 and 5 GHz channels to be listened to.
fn (mut r Radio) read_reports() i32 {
	mut result := r.command(command_channels, 0)
	if result != 0 && result != err_refused {
		return result
	}
	r.take_channels(if result == 0 { r.reply_size } else { u32(0) })
	result = r.command(command_capabilities, 0)
	if result != 0 && result != err_refused {
		return result
	}
	r.six_ghz = result == 0 && high_efficiency(unsafe { &r.reply[0] }, r.reply_size)
	mut six := u32(0)
	for i in plan_6 .. plan_size {
		if r.channel_flags[i] & channel_usable != 0 {
			six++
		}
	}
	r.say(c'n1: %u channels, %u of them at 6 GHz (%u: may be used)\n', r.channel_count, six, if r.six_ghz {
		u32(1)
	} else {
		u32(0)
	})
	return 0
}

// The list in r.reply: a count, then four bytes per channel and width: the number, the
// band in bits 0 and 1, the width in bits 2 and 3 (0: 20 MHz) and flags in bits 4 to 7.
fn (mut r Radio) take_channels(size u32) {
	r.channel_count = 0
	for i in u32(0) .. plan_size {
		r.channel_flags[i] = 0
		if size == 0 && i < plan_6 {
			r.channel_flags[i] = channel_usable | channel_passive
			r.channel_count++
		}
	}
	if size == 0 {
		return
	}
	mut count := u32(r.reply[0])
	if 1 + 4 * count > size {
		count = (size - 1) / 4
	}
	for i in u32(0) .. count {
		at := 1 + 4 * i
		what := r.reply[at + 1]
		if (what >> 2) & 3 != 0 {
			continue
		}
		place := plan_index(what & 3, r.reply[at])
		if place >= plan_size || r.channel_flags[place] != 0 {
			continue
		}
		r.channel_flags[place] = channel_usable | (what & (channel_passive | channel_radar))
		r.channel_count++
	}
}

// 6 GHz needs HE: whether the capabilities have the element of it.
fn high_efficiency(report &u8, size u32) bool {
	mut at := u32(0)
	mut found := false
	for at + 4 <= size {
		tag := get16(report, at)
		length := u32(get16(report, at + 2))
		if length > size - at - 4 {
			break
		}
		value := unsafe { report + at + 4 }
		if tag == 255 && length >= 3 + 6 + 11 + 4 && unsafe { value[0] } == 255
			&& u32(unsafe { value[1] }) == length - 2 && unsafe { value[2] } == 35 {
			found = true
		}
		at += 4 + length
	}
	return found
}

// Where the machine is, two letters: the firmware's list of channels is made of it. The
// radio has to be on.
pub fn (mut r Radio) country(code &u8) i32 {
	if code == unsafe { nil } || !r.alive() || !r.radio_on {
		return err_invalid
	}
	for i in 0 .. 2 {
		letter := unsafe { code[i] }
		if letter < `A` || letter > `Z` {
			return err_invalid
		}
	}
	if r.task != .idle || r.command_busy {
		return err_again
	}
	unsafe {
		r.message[0] = code[0]
		r.message[1] = code[1]
	}
	r.message[2] = 1
	mut result := r.command(command_country, 3)
	if result == 0 {
		result = r.command(command_channels, 0)
		if result == 0 {
			r.take_channels(r.reply_size)
		}
	}
	return r.public(result)
}

// Starts a scan of every channel. What it finds is in networks(), and scanning ends
// there and in status(), when poll() has seen to the end of it.
pub fn (mut r Radio) scan() i32 {
	if !r.alive() || !r.radio_on {
		return err_invalid
	}
	if r.task != .idle || r.scanning || r.joining || r.leave_pending || r.command_busy {
		return err_again
	}
	r.bss_count = 0
	r.networks_shown = 0
	result := r.start_scan(false)
	if result != 0 {
		return r.public(result)
	}
	// The refusal of the first command is worth an error.
	mut turns := command_limit / 500 + 100
	for r.task == .scan_reply {
		if !r.service() {
			return r.failure
		}
		r.advance()
		if r.task != .scan_reply {
			break
		}
		if turns == 0 {
			r.unanswered()
			break
		}
		turns--
		r.pause(500)
	}
	return if r.phase == state_fault {
		r.failure
	} else if !r.scanning && r.scan_error != 0 {
		r.public(r.scan_error)
	} else {
		i32(0)
	}
}

fn (mut r Radio) start_scan(for_join bool) i32 {
	r.scan_round++
	r.scan_error = 0
	r.scan_status = 0
	r.scan_for_join = for_join
	r.scan_phase = 0
	for i in 0 .. 59 {
		r.reported[i] = false
	}
	r.scanning = true
	result := r.scan_group()
	if result != 0 {
		r.scanning = false
		r.scan_error = result
	}
	return result
}

// Whether a channel of the band plan is in the group of this phase of the scan.
fn (r &Radio) in_group(i u32) bool {
	if r.channel_flags[i] & channel_usable == 0 {
		return false
	}
	if r.scan_phase == 0 {
		return i < plan_6
	}
	return i >= plan_6 && r.six_ghz && ((i - plan_6) % 4 == 1 || r.reported[i - plan_6])
}

// The command of the next group of channels that is not empty.
fn (mut r Radio) scan_group() i32 {
	for r.scan_phase < 2 {
		m := unsafe { &r.message[0] }
		r.clear_message()
		mut count := u32(0)
		for i in u32(0) .. plan_size {
			if count < scan_channels_max && r.in_group(i) {
				band, number := plan_channel(i)
				flags := r.channel_flags[i]
				at := 19 + 4 * count
				r.message[at] = number
				r.message[at + 1] = band
				if flags & (channel_passive | channel_radar) != 0 {
					r.message[at + 1] |= channel_passive | (flags & channel_radar)
				}
				count++
			}
		}
		if count == 0 {
			r.scan_phase++
			continue
		}
		r.scan_sequence++
		r.message[0] = r.scan_sequence & 0x1f
		r.message[2] = if r.scan_for_join { u8(1) } else { u8(0) }
		r.message[3] = 0x80
		r.message[5] = 2
		r.message[7] = 0x10
		// An access point that does not answer a probe is heard by its beacon only, one
		// in 102.4 ms with most.
		put16(m, 8, dwell_active)
		put16(m, 10, dwell_listen)
		put16(m, 12, dwell_listen)
		put16(m, 14, 260)
		put16(m, 16, u16(1 + 4 * count))
		r.message[18] = u8(count)
		mut size := 19 + 4 * count
		put16(m, size, 357)
		put16(m, size + 2, 5)
		r.message[size + 6] = 1
		size += 9
		// The name asked for, or any.
		named := if r.scan_for_join { r.ssid_size } else { u32(0) }
		put16(m, size, 258)
		put16(m, size + 2, u16(2 + named))
		r.message[size + 4] = if named != 0 { u8(5) } else { u8(4) }
		r.message[size + 5] = u8(named)
		if named != 0 {
			unsafe { C.memcpy(voidptr(m + size + 6), voidptr(&r.ssid[0]), named) }
		}
		size += 6 + named
		r.scan_done = false
		r.scan_channels = count
		result := r.submit(command_scan, m, size)
		if result == 0 {
			r.task = .scan_reply
		}
		return result
	}
	return err_unsupported
}

// The scan, as far as its command, its event or its end has come.
fn (mut r Radio) advance_scan() {
	match r.task {
		.scan_reply {
			if r.command_busy {
				return
			}
			if r.reply_status != 0 {
				r.end_scan(err_refused)
				return
			}
			r.task = .scan_wait
			limit := r.scan_channels * 220 + 2000
			r.task_deadline = r.now() + u64(if limit > 8000 { limit } else { u32(8000) }) * 1000
			r.advance_scan()
		}
		.scan_wait {
			if r.scan_done {
				if r.scan_status != 0 {
					r.say(c'n1: a scan of %u channels ended with firmware status %u\n', r.scan_channels,
						r.scan_status, 0)
				}
				r.scan_phase++
				if r.scan_phase > 1 || !r.any_in_group() {
					r.end_scan(0)
					return
				}
				result := r.scan_group()
				if result != 0 {
					r.end_scan(result)
				}
				return
			}
			if r.now() < r.task_deadline {
				return
			}
			r.say(c'n1: a scan of %u channels does not end\n', r.scan_channels, 0, 0)
			if r.submit(command_scan_stop, unsafe { nil }, 0) != 0 {
				r.end_scan(err_timeout)
				return
			}
			r.task = .scan_stop
		}
		.scan_stop {
			// Whatever the firmware says to it.
			if !r.command_busy {
				r.end_scan(err_timeout)
			}
		}
		else {}
	}
}

fn (r &Radio) any_in_group() bool {
	for i in u32(0) .. plan_size {
		if r.in_group(i) {
			return true
		}
	}
	return false
}

fn (mut r Radio) end_scan(result i32) {
	r.task = .idle
	r.scanning = false
	r.scan_error = r.public(result)
	if r.scan_for_join && r.joining {
		r.scan_for_join = false
		if result != 0 {
			r.end_join(if result == err_refused { join_refused } else { join_silent }, r.public(result))
			return
		}
		r.join_fresh = true
		r.next_candidate()
	}
}

// Ends a scan under way, for the radio is to be switched off.
fn (mut r Radio) cancel_scan() i32 {
	if !r.scanning {
		return 0
	}
	r.scan_for_join = false
	if r.command_busy {
		result := r.answered()
		if result != 0 && result != err_refused {
			return result
		}
	}
	if r.task == .scan_reply || r.task == .scan_wait {
		mut result := r.command(command_scan_stop, 0)
		if result != 0 && result != err_refused {
			return result
		}
		// Its event is of use to nobody, but is not to be taken for a later scan's.
		end := r.now() + 1000000
		mut turns := u32(1100)
		for result == 0 && !r.scan_done && r.now() < end && turns > 0 {
			if !r.service() {
				return r.failure
			}
			turns--
			r.pause(1000)
		}
	}
	r.task = .idle
	r.scanning = false
	r.scan_error = 0
	return 0
}

// A suite of an RSN element, and whether it is there.
fn rsn_word(body &u8, size u32, at u32) (u32, bool) {
	if size < 4 || at > size - 4 {
		return 0, false
	}
	return get32_big(body, at), true
}

fn rsn_half(body &u8, size u32, at u32) (u32, bool) {
	if size < 2 || at > size - 2 {
		return 0, false
	}
	return u32(get16(body, at)), true
}

// The flags of an RSN element's body. One that ends early has said nothing of the rest;
// without key suites it is of no use here, so what 802.11 has as their default is not
// needed.
fn rsn_flags(body &u8, size u32) u32 {
	version, _ := rsn_half(body, size, 0)
	if version != 1 {
		return 0
	}
	group, _ := rsn_word(body, size, 2)
	mut flags := if group == cipher_ccmp { rsn_group } else { u32(0) }
	pairwise, known := rsn_half(body, size, 6)
	if !known || 8 + 4 * pairwise > size {
		return 0
	}
	for i in u32(0) .. pairwise {
		suite, _ := rsn_word(body, size, 8 + 4 * i)
		if suite == cipher_ccmp {
			flags |= rsn_pairwise
		}
	}
	mut at := 8 + 4 * pairwise
	keys, there := rsn_half(body, size, at)
	if !there || at + 2 + 4 * keys > size {
		return 0
	}
	for i in u32(0) .. keys {
		suite, _ := rsn_word(body, size, at + 2 + 4 * i)
		if suite == suite_psk {
			flags |= rsn_psk
		} else if suite == suite_sae {
			flags |= rsn_sae
		}
	}
	at += 2 + 4 * keys
	capabilities, _ := rsn_half(body, size, at)
	if capabilities & 0x80 != 0 {
		flags |= rsn_capable
	}
	if capabilities & 0x40 != 0 {
		flags |= rsn_required
	}
	at += 2
	names, named := rsn_half(body, size, at)
	if !named || at + 2 + 16 * names + 4 > size {
		// The one 802.11 has for who does not say.
		return flags | rsn_bip
	}
	management, _ := rsn_word(body, size, at + 2 + 16 * names)
	return if management == cipher_bip { flags | rsn_bip } else { flags }
}

// The primary channel an HE operation element names at 6 GHz, or 0. `body` is after the
// byte that says what the element is.
fn he_channel(body &u8, size u32) u8 {
	if size < 6 {
		return 0
	}
	parameters := get32(body, 0)
	if parameters & 0x20000 == 0 {
		return 0
	}
	mut at := u32(6)
	if parameters & 0x4000 != 0 {
		at += 3
	}
	if parameters & 0x8000 != 0 {
		at++
	}
	return if at + 5 <= size { unsafe { body[at] } } else { u8(0) }
}

// The 6 GHz channels an access point says others of its network are on: a reduced
// neighbour report is a list of channels with a table of what is there for each.
fn (mut r Radio) neighbours(body &u8, size u32) {
	mut at := u32(0)
	for at + 4 <= size {
		header := u32(get16(body, at))
		class := unsafe { body[at + 2] }
		number := unsafe { body[at + 3] }
		if class >= 131 && class <= 137 {
			place := plan_index(band_6, number)
			if place < plan_size {
				r.reported[place - plan_6] = true
			}
		}
		at += 4 + ((header >> 4 & 15) + 1) * (header >> 8)
	}
}

// A beacon or probe response, after the header of the event.
fn (mut r Radio) beacon(payload &u8, size u32) {
	if size < beacon_prefix + beacon_fixed {
		return
	}
	frame := unsafe { payload + beacon_prefix }
	length := size - beacon_prefix
	kind := get16(frame, 0) & 0xfc
	if kind != 0x80 && kind != 0x50 {
		return
	}
	mut name := u32(0)
	mut name_size := u32(0)
	mut named := false
	mut number := u8(0)
	mut band := band_2
	mut flags := u32(0)
	mut at := beacon_fixed
	for at + 2 <= length {
		id := unsafe { frame[at] }
		part := u32(unsafe { frame[at + 1] })
		if part > length - at - 2 {
			break
		}
		body := unsafe { frame + at + 2 }
		match id {
			0 {
				if !named && part <= 32 {
					named = true
					name = at + 2
					name_size = part
				}
			}
			3, 61 {
				if part != 0 {
					number = unsafe { body[0] }
					band = if number <= 14 { band_2 } else { band_5 }
				}
			}
			48 {
				flags |= rsn_flags(body, part)
			}
			201 {
				r.neighbours(body, part)
			}
			221 {
				if part >= 4 && get32_big(body, 0) == 0x0050f202 {
					flags |= bss_wmm
				}
			}
			255 {
				if part > 1 && unsafe { body[0] } == 36 && number == 0 {
					number = he_channel(unsafe { body + 1 }, part - 1)
					if number != 0 {
						band = band_6
					}
				}
			}
			else {}
		}
		at += 2 + part
	}
	if plan_index(band, number) >= plan_size {
		return
	}
	// A name of zeros is one that is not told.
	mut hidden := true
	for i in u32(0) .. name_size {
		if unsafe { frame[name + i] } != 0 {
			hidden = false
		}
	}
	if hidden {
		name_size = 0
	}
	bssid := unsafe { frame + 16 }
	if unsafe { bssid[0] } & 1 != 0 {
		return
	}
	mut signal := unsafe { i8(payload[0x16]) }
	other := unsafe { i8(payload[0x17]) }
	if other > signal {
		signal = other
	}
	if signal >= 0 || signal < -127 {
		signal = -95
	}
	place := r.place_of(bssid, band, signal)
	if place >= bss_max {
		return
	}
	mut b := unsafe { &r.bss[place] }
	if name_size != 0 || b.ssid_size == 0 {
		b.ssid_size = name_size
		unsafe {
			C.memset(voidptr(&b.ssid[0]), 0, 32)
			C.memcpy(voidptr(&b.ssid[0]), voidptr(frame + name), name_size)
		}
	}
	b.channel = number
	b.rssi = signal
	b.secure = get16(frame, 34) & 0x10 != 0
	b.flags = flags
	b.round = r.scan_round
	b.seen = r.now()
	r.recount = true
}

// Where a BSS is kept: where it was, a new place, or that of the weakest one. Only a
// scan adds to the list.
fn (mut r Radio) place_of(bssid &u8, band u8, signal i8) u32 {
	mut weakest := u32(0)
	for i in u32(0) .. r.bss_count {
		if r.bss[i].band == band && same(unsafe { &r.bss[i].bssid[0] }, bssid, 6) {
			return i
		}
		if r.bss[i].rssi < r.bss[weakest].rssi {
			weakest = i
		}
	}
	if !r.scanning {
		return bss_max
	}
	mut place := r.bss_count
	if place < bss_max {
		r.bss_count++
	} else if r.bss[weakest].rssi < signal {
		place = weakest
	} else {
		return bss_max
	}
	unsafe {
		C.memset(voidptr(&r.bss[place]), 0, sizeof(Bss))
		C.memcpy(voidptr(&r.bss[place].bssid[0]), voidptr(bssid), 6)
	}
	r.bss[place].band = band
	return place
}
