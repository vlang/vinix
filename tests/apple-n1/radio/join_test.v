// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Joining and leaving networks, and what is left of a passphrase afterwards.
module main

import apple.n1.radio
import chip
import encoding.hex
import rig

// Whether a run of bytes is in the driver's own memory.
fn driver_holds(mut t rig.Rig, bytes []u8) bool {
	p := unsafe { &u8(voidptr(t.radio)) }
	for i in 0 .. int(sizeof(radio.Radio)) - bytes.len {
		unsafe {
			if p[i] == bytes[0] && C.memcmp(voidptr(p + i), voidptr(bytes.data), uint(bytes.len)) == 0 {
				return true
			}
		}
	}
	return false
}

// Nothing is left of the credentials of a join that is over.
fn forgotten(mut t rig.Rig, ssid string, password string) bool {
	key := chip.pmk_of(password, ssid)
	return !driver_holds(mut t, password.bytes()) && !driver_holds(mut t, key)
		&& !driver_holds(mut t, key[..16]) && !t.chip.holds(password.bytes()) && !t.chip.holds(key)
}

// The network has been heard, and is joined.
fn joined(mut t rig.Rig, ap chip.Ap) {
	t.up(ap)
	assert t.good()
	assert t.radio.state() == 5
	assert t.status(216) == 2 && t.status(4) == 0
	assert t.chip.associated
}

// One that has been heard, cannot be joined, and why.
fn not_joined(mut t rig.Rig, ssid string, password string, result u32, code int, us u64) {
	if t.join(ssid, password) == 0 {
		assert t.radio.state() == 4 || t.radio.state() == 3
		assert t.wait(3, us), 'state ${t.radio.state()}'
	}
	assert t.radio.state() == 3
	assert t.status(216) == result, 'result ${t.status(216)}'
	assert int(i32(t.status(4))) == code, 'error ${int(i32(t.status(4)))}'
	assert !t.chip.associated
	assert forgotten(mut t, ssid, password)
	assert t.good()
}

fn heard(aps []chip.Ap) &rig.Rig {
	mut t := rig.booted()
	t.chip.aps = aps
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	return t
}

const fixed = '3001010005' + '13f9140004010000' + '70170000d0070000983a00002c010000'
const tail = '3c01010000' + '78010e00010001ffffffffffffffff030000'

fn test_wpa2() {
	mut t := rig.booted()
	ap := chip.wpa2('Home', 'correct horse', 9, 0, 6)
	joined(mut t, ap)
	assert t.chip.joins.len == 1
	key := hex.encode(chip.pmk_of('correct horse', 'Home'))
	// To be sure that it is the key.
	assert hex.encode(chip.pmk_of('password', 'IEEE')) == 'f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e'
	assert t.chip.joins[0].payload.hex() == '0120aabbcc00090600' + '00'.repeat(0x46 - 9) + '0004' + '0400' +
		'2000' + key + '00'.repeat(130 - 0x6c) + fixed + '56010700' + '010404' + '486f6d65' +
		'30001400' + '0100000fac040100000fac040100000fac020c00' + tail
	// Before it, once: awake, the lifetimes, the profile.
	assert t.chip.awake == 1 && t.chip.lifetimes == 1 && t.chip.profiles == 1
	assert t.chip.commands[t.chip.commands.len - 4..] == [u32(6), 43, 52, 0x20000]
	assert t.status(236) == 6 && t.status_bytes()[240..246] == ap.bssid
	assert forgotten(mut t, 'Home', 'correct horse')
	// The buffer of the command is all zero.
	mut empty := true
	for slot in 0 .. 64 {
		p := t.chip.bytes(1, t.chip.window + 0x600000 + u64(slot) * 2048, 2048)
		if chip.le(p, 20, 4) == 0x20000 {
			empty = false
		}
	}
	assert empty
	t.free()
}

fn test_wpa3() {
	mut t := rig.booted()
	mut ap := chip.wpa3('Home', 'correct horse', 9, 1, 44)
	ap.wmm = false
	joined(mut t, ap)
	assert t.chip.joins[0].payload.hex() == '0120aabbcc01092c01' + '00'.repeat(0x46 - 9) + '0308' + '0400' +
		'0000' + '00'.repeat(130 - 0x4c) + fixed + '56010700' + '010404' + '486f6d65' + '30001a00' +
		'0100000fac040100000fac040100000fac0880000000000fac06' + '39010f00' + '0d00' +
		'correct horse'.bytes().hex() + tail
	assert t.status(236) == (44 | 1 << 16)
	assert forgotten(mut t, 'Home', 'correct horse')
	t.free()
}

// Which key management and RSN element a network is joined with.
fn element(akms []int, capabilities int, more []u8, wmm bool, wanted string) {
	mut ap := chip.wpa2('Net', 'password', 1, 1, 36)
	ap.rsn = chip.rsn(akms, capabilities)
	ap.rsn << more
	ap.wmm = wmm
	ap.key = if wanted.contains('000fac08') { 'sae' } else { 'psk' }
	mut t := rig.booted()
	joined(mut t, ap)
	assert t.chip.joins[0].tlvs[48].hex() == wanted
	assert t.chip.joins[0].tlvs[313].len == if ap.key == 'sae' { 10 } else { 0 }
	t.free()
}

fn test_elements() {
	both := '0100000fac040100000fac040100'
	element([2], 0, [], false, both + '000fac020000')
	element([2], 0x0c, [], true, both + '000fac020c00')
	// Management frames may be protected, or have to be.
	element([2], 0x80, [], true, both + '000fac028c000000000fac06')
	element([2], 0xc0, [], false, both + '000fac0280000000000fac06')
	// A network of both kinds is joined as one of WPA3, if it protects these frames, which
	// the network also may say what with.
	element([2, 8], 0x80, [], false, both + '000fac0880000000000fac06')
	element([8, 2], 0x80, [u8(0), 0, 0, 0x0f, 0xac, 6], false, both + '000fac0880000000000fac06')
	element([2, 8], 0x80, [u8(1), 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 0,
		0x0f, 0xac, 6], false, both + '000fac0880000000000fac06')
	element([2, 8], 0, [], false, both + '000fac020000')
	element([6, 2], 0, [], false, both + '000fac020000')
	// With a cipher for these frames that cannot be named here, they are not protected.
	element([2, 8], 0x80, [u8(0), 0, 0, 0x0f, 0xac, 11], false, both + '000fac020000')
	// And one that has a PMKID list with nothing after it says nothing of the cipher.
	element([2], 0x80, [u8(0), 0], false, both + '000fac0280000000000fac06')
}

fn unusable(body []u8, band int) {
	mut ap := chip.wpa2('Net', 'password', 1, band, 5)
	ap.rsn = body
	if band == 1 {
		ap.channel = 36
	}
	mut t := heard([ap])
	not_joined(mut t, 'Net', 'password', 4, -6, 30000000)
	assert t.chip.joins.len == 0
	t.free()
}

fn test_networks_that_cannot_be_joined() {
	unusable([], 1)
	unusable(chip.rsn([1], 0), 1)
	unusable(chip.rsn([6], 0x80), 1)
	unusable(chip.rsn([8], 0), 1) // SAE without protection
	unusable(chip.rsn([], 0), 1)
	// Group and pairwise ciphers.
	mut tkip := chip.rsn([2], 0)
	tkip[5] = 2
	unusable(tkip, 1)
	tkip = chip.rsn([2], 0)
	tkip[11] = 2
	unusable(tkip, 1)
	// Protection with what cannot be named, and it is required.
	mut other := chip.rsn([2], 0xc0)
	other << [u8(0), 0, 0, 0x0f, 0xac, 12]
	unusable(other, 1)
	// A version there is none of, and elements cut short.
	other = chip.rsn([2], 0)
	other[0] = 2
	unusable(other, 1)
	whole := chip.rsn([2], 0)
	for size in [2, 6, 7, 8, 11, 12, 13, 14, 17] {
		unusable(whole[..size].clone(), 1)
	}
	for at in [6, 12] {
		other = whole.clone()
		other[at] = 0xff
		unusable(other, 1)
		other[at + 1] = 0xff
		unusable(other, 1)
	}
	// 6 GHz has WPA3 only.
	unusable(chip.rsn([2], 0x80), 2)
}

fn test_an_element_without_capabilities_is_enough() {
	element([2], 0, [], false, '0100000fac040100000fac040100000fac020000')
	mut ap := chip.wpa2('Net', 'password', 1, 1, 36)
	ap.rsn = chip.rsn([2], 0)[..18].clone()
	mut t := rig.booted()
	joined(mut t, ap)
	t.free()
}

fn test_six_ghz() {
	mut t := rig.booted()
	joined(mut t, chip.wpa3('Six', 'password', 1, 2, 37))
	assert t.chip.joins[0].band == 2 && t.chip.joins[0].channel == 37
	assert t.status(236) == (37 | 2 << 16)
	t.free()
}

fn test_wrong_password() {
	mut t := heard([chip.wpa2('Two', 'password', 1, 0, 6), chip.wpa3('Three', 'password', 2, 1, 36)])
	not_joined(mut t, 'Two', 'passwort', 6, -7, 10000000)
	assert t.status(220) == 362
	not_joined(mut t, 'Three', 'passwort', 6, -7, 10000000)
	assert t.status(220) == 386
	// The right one, then.
	assert t.join('Two', 'password') == 0
	assert t.wait(5, 10000000)
	assert t.chip.joins.len == 3
	// What is told once is told once.
	assert t.chip.awake == 1 && t.chip.lifetimes == 1 && t.chip.profiles == 1
	assert t.good()
	t.free()
}

fn test_statuses() {
	for status, result in {
		u16(15): u32(6)
		2:       6
		14:      6
		115:     6
		311:     6
		316:     6
		365:     6
		1:       7
		101:     7
		130:     7
		313:     7
		305:     8
		306:     8
		308:     8
		352:     8
		353:     8
		355:     8
	} {
		mut ap := chip.wpa2('Net', 'password', 1, 1, 36)
		ap.deny = status
		mut t := heard([ap])
		not_joined(mut t, 'Net', 'password', result, if result == 8 { -4 } else { -7 }, 10000000)
		assert t.status(220) == status && t.chip.joins.len == 1
		t.free()
	}
}

fn test_no_network() {
	mut t := heard([chip.wpa2('Net', 'password', 1, 0, 6)])
	scans := t.chip.scans.len
	// It is looked for by its name.
	assert t.join('Nett', 'password') == 0
	assert t.radio.state() == 4 && t.status(164) == 1 && t.status(216) == 1
	assert t.radio.scan() == -2 && t.join('Net', 'password') == -2
	not_joined_after(mut t, 'Nett', 3, -7)
	assert t.chip.scans.len == scans + 2
	assert t.chip.scans[scans].directed && t.chip.scans[scans].ssid == 'Nett'
	assert t.chip.scans[scans + 1].ssid == 'Nett'
	assert t.chip.joins.len == 0
	// The list of networks has kept what it had.
	assert t.networks().len == 1
	t.free()
}

fn not_joined_after(mut t rig.Rig, ssid string, result u32, code int) {
	assert t.wait(3, 30000000)
	assert t.status(216) == result
	assert int(i32(t.status(4))) == code
	assert forgotten(mut t, ssid, 'password')
	assert t.good()
}

fn test_a_network_not_heard_yet() {
	mut t := rig.booted()
	t.chip.aps << chip.wpa2('Net', 'password', 1, 1, 100)
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.good()
	assert t.chip.scans.len == 2
	t.free()
}

fn test_a_hidden_network() {
	mut ap := chip.wpa2('Net', 'password', 1, 0, 11)
	ap.hidden = true
	mut t := heard([ap])
	assert t.networks()[0].ssid == ''
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.networks().len == 1 && t.networks()[0].ssid == 'Net'
	assert t.good()
	t.free()
}

fn test_long_names_and_passwords() {
	mut t := rig.booted()
	name := '\x00\xff 32 bytes, some of no letters.'
	assert name.len == 32
	password := '~'.repeat(63)
	joined(mut t, chip.wpa3(name, password, 1, 1, 36))
	assert t.chip.joins[0].payload.len == 130 + 5 + 24 + 4 + 35 + 4 + 26 + 4 + 65 + 5 + 18
	t.free()
	t = rig.booted()
	joined(mut t, chip.wpa2(name, password, 1, 1, 36))
	t.free()
}

fn test_requests() {
	mut t := heard([chip.wpa2('Net', 'password', 1, 1, 36)])
	assert t.join('', 'password') == -1
	assert t.join('a'.repeat(33), 'password') == -1
	// An open network is not joined.
	assert t.join('Net', '') == -1
	assert t.join('Net', 'passwor') == -1
	assert t.join('Net', 'p'.repeat(64)) == -1
	assert t.join('Net', 'passwor\x1f') == -1
	assert t.join('Net', 'passwor\x7f') == -1
	mut b := rig.request('Net', 'password')
	chip.set(mut b, 0, 4, 0x100000003)
	chip.set(mut b, 0, 4, 0xffffffff)
	assert t.radio.join(b.data) == -1
	b = rig.request('Net', 'password')
	chip.set(mut b, 4, 4, 0x80000008)
	assert t.radio.join(b.data) == -1
	assert t.chip.joins.len == 0 && t.radio.state() == 3
	assert t.good()
	t.free()
}

fn test_what_was_heard_long_ago_is_scanned_for_again() {
	mut t := heard([chip.wpa2('Net', 'password', 1, 0, 6)])
	t.run(31000000)
	t.chip.aps[0].channel = 11
	scans := t.chip.scans.len
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.chip.scans.len == scans + 2
	assert t.chip.joins[0].channel == 11
	assert t.good()
	t.free()
}

fn test_the_best_is_chosen() {
	mut a := chip.wpa2('Net', 'password', 1, 0, 6)
	mut b := chip.wpa2('Net', 'password', 2, 1, 36)
	mut c := chip.wpa2('Net', 'password', 3, 1, 149)
	a.rssi, b.rssi, c.rssi = -50, -59, -70
	mut t := heard([a, b, c])
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.chip.joins[0].channel == 36
	t.free()
	b.rssi = -61
	t = heard([a, b, c])
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.chip.joins[0].channel == 6
	assert t.good()
	t.free()
	// An open network of the same name is not it.
	mut open := chip.Ap{ ssid: 'Net', bssid: [u8(0x20), 1, 2, 3, 4, 5], band: 1, channel: 44, rssi: -20 }
	t = heard([a, open])
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.chip.joins[0].channel == 6
	assert t.good()
	t.free()
}

fn test_those_that_do_not_answer_are_passed_over() {
	mut a := chip.wpa2('Net', 'password', 1, 1, 36)
	mut b := chip.wpa2('Net', 'password', 2, 1, 44)
	mut c := chip.wpa2('Net', 'password', 3, 1, 149)
	a.rssi, b.rssi, c.rssi = -40, -50, -60
	a.gone = true
	b.deny = 353
	mut t := heard([a, b, c])
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.chip.joins.map(it.channel) == [36, 44, 149]
	assert t.good()
	assert forgotten(mut t, 'Net', 'password')
	t.free()
	// But one that says no has said it for all of them.
	b.deny = 101
	t = heard([a, b, c])
	not_joined(mut t, 'Net', 'password', 7, -7, 20000000)
	assert t.chip.joins.map(it.channel) == [36, 44]
	t.free()
	// There are four tries.
	mut many := []chip.Ap{}
	for i in 0 .. 9 {
		many << chip.wpa2('Net', 'password', u8(i), 0, 1 + i)
		many[i].gone = true
	}
	t = heard(many)
	not_joined(mut t, 'Net', 'password', 8, -4, 20000000)
	assert t.chip.joins.len == 4
	mut tried := t.chip.joins.map(it.channel)
	tried.sort()
	for i in 1 .. 4 {
		assert tried[i] != tried[i - 1]
	}
	t.free()
}

fn test_six_ghz_is_left_for_the_other_bands() {
	mut six := chip.wpa3('Net', 'password', 1, 2, 5)
	mut more := chip.wpa3('Net', 'password', 2, 2, 21)
	mut five := chip.wpa3('Net', 'password', 3, 1, 36)
	six.rssi, more.rssi, five.rssi = -30, -31, -80
	// Whatever its failure was.
	for status in [u16(305), 101, 386] {
		six.deny = status
		mut t := heard([six, more, five])
		assert t.join('Net', 'password') == 0
		assert t.wait(5, 20000000)
		assert t.chip.joins.map(it.channel) == [5, 36]
		assert t.good()
		t.free()
	}
	// Where there is no other, it is over.
	mut t := heard([six, more])
	not_joined(mut t, 'Net', 'password', 6, -7, 20000000)
	assert t.chip.joins.len == 1
	t.free()
}

fn test_a_join_that_never_ends() {
	mut ap := chip.wpa2('Net', 'password', 1, 1, 36)
	ap.mute = true
	mut t := heard([ap])
	assert t.join('Net', 'password') == 0
	t.run(14000000)
	assert t.radio.state() == 4
	// The firmware is told to leave it.
	not_joined_after(mut t, 'Net', 8, -4)
	assert t.waited < 2000000
	assert t.chip.leaves == 1
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	// What it says after all is of no interest any more.
	t.chip.event(0, 0x80000000, 0)
	t.run(10000)
	assert t.radio.state() == 3
	assert t.good()
	t.free()
	// Another one is tried then.
	mut other := chip.wpa2('Net', 'password', 2, 0, 6)
	other.rssi = -80
	t = heard([ap, other])
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 30000000)
	assert t.chip.joins.map(it.channel) == [36, 6]
	assert t.good()
	t.free()
}

fn test_a_leaving_that_never_ends() {
	mut ap := chip.wpa2('Net', 'password', 1, 1, 36)
	ap.mute = true
	mut other := chip.wpa2('Net', 'password', 2, 0, 6)
	mut t := heard([ap, other])
	t.chip.leave_silent = true
	assert t.join('Net', 'password') == 0
	t.run(16000000)
	assert t.radio.state() == 4
	not_joined_after(mut t, 'Net', 8, -4)
	assert t.chip.joins.len == 1
	// The firmware is not done.
	assert t.radio.scan() == -2 && t.join('Net', 'password') == -2
	t.run(60000000)
	assert t.radio.scan() == -2
	// Until it is, or is made to begin anew.
	assert t.switch_radio(0) == 0 && t.switch_radio(1) == 0
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.good()
	t.free()
}

fn test_the_command_is_refused() {
	mut t := heard([chip.wpa2('Net', 'password', 1, 1, 36)])
	t.chip.refuse[0x20000] = 327
	not_joined(mut t, 'Net', 'password', 5, -3, 10000000)
	assert t.status(220) == 327 && t.status(196) == 0x20000
	t.chip.refuse.delete(u32(0x20000))
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.good()
	t.free()
}

fn test_the_command_is_not_answered() {
	for id in [u32(6), 43, 52, 0x20000] {
		mut t := heard([chip.wpa2('Net', 'password', 1, 1, 36)])
		t.chip.silent[id] = true
		begin := t.chip.time
		assert t.join('Net', 'password') == -4
		assert t.chip.time - begin < 2000000
		assert t.radio.state() == 6 && t.status(216) == 8
		assert t.status(196) == id
		assert forgotten(mut t, 'Net', 'password')
		assert t.good()
		t.free()
	}
}

fn test_the_preparations_may_be_refused() {
	mut t := heard([chip.wpa2('Net', 'password', 1, 1, 36)])
	for id in [u32(6), 43, 52] {
		t.chip.refuse[id] = 334
	}
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.switch_radio(0) == 0 && t.switch_radio(1) == 0
	// They are tried again then.
	for id in [u32(6), 43, 52] {
		t.chip.refuse.delete(id)
	}
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.chip.awake == 1 && t.chip.lifetimes == 1 && t.chip.profiles == 1
	assert t.good()
	t.free()
}

fn test_thrown_out_while_joining() {
	mut ap := chip.wpa2('Net', 'password', 1, 1, 36)
	ap.leaving = true
	mut t := heard([ap])
	not_joined(mut t, 'Net', 'password', 6, -7, 10000000)
	assert t.status(220) == 15
	t.free()
}

fn test_thrown_out() {
	ap := chip.wpa2('Net', 'password', 1, 1, 36)
	mut t := rig.booted()
	joined(mut t, ap)
	t.chip.lose(1000, 301)
	t.run(10000)
	assert t.radio.state() == 3
	assert int(i32(t.status(4))) == -7 && t.status(216) == 9 && t.status(224) == 301
	assert t.status(236) == 0
	assert t.status(160) == 1
	// Nothing is told to the firmware that knows.
	assert t.chip.leaves == 0
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.status(4) == 0
	assert t.good()
	t.free()
}

fn test_thrown_out_during_a_scan() {
	mut t := rig.booted()
	joined(mut t, chip.wpa2('Net', 'password', 1, 1, 36))
	assert t.radio.scan() == 0
	t.chip.lose(1000, 301)
	t.run(100000)
	assert t.radio.state() == 3 && t.status(164) == 1
	assert t.wait_scan(20000000)
	assert t.networks().len == 1
	assert t.good()
	t.free()
}

fn test_a_scan_while_joined() {
	mut t := rig.booted()
	joined(mut t, chip.wpa2('Net', 'password', 1, 1, 36))
	assert t.radio.scan() == 0
	assert t.radio.state() == 5
	assert t.wait_scan(20000000)
	assert t.radio.state() == 5 && t.networks().len == 1
	assert t.good()
	t.free()
}

fn test_another_network_while_joined() {
	mut t := rig.booted()
	t.chip.aps << chip.wpa3('Other', 'password', 2, 1, 44)
	joined(mut t, chip.wpa2('Net', 'password', 1, 1, 36))
	assert t.join('Other', 'password') == 0
	assert t.chip.leaves == 1
	assert t.wait(5, 20000000)
	assert t.chip.joins.map(it.channel) == [36, 44]
	assert t.good()
	t.free()
}

fn test_a_network_that_cannot_be_left() {
	mut t := rig.booted()
	t.chip.aps << chip.wpa3('Other', 'password', 2, 1, 44)
	joined(mut t, chip.wpa2('Net', 'password', 1, 1, 36))
	t.chip.associated = false
	t.chip.refuse[0x20001] = 329
	assert t.join('Other', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.good()
	t.free()
	// Or that is not left in time.
	t = rig.booted()
	joined(mut t, chip.wpa2('Net', 'password', 1, 1, 36))
	t.chip.leave_silent = true
	assert t.join('Net', 'password') == -4
	assert t.radio.state() == 3
	assert t.join('Net', 'password') == -2
	t.chip.event(0, 0x80000004, 302)
	t.run(5000)
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.good()
	t.free()
}

fn test_off_while_joined() {
	mut t := rig.booted()
	joined(mut t, chip.wpa2('Net', 'password', 1, 1, 36))
	assert t.switch_radio(0) == 0
	assert t.chip.leaves == 1 && !t.chip.interface
	assert t.radio.state() == 3 && t.status(160) == 0 && t.status(4) == 0
	assert t.switch_radio(1) == 0
	assert t.join('Net', 'password') == 0
	assert t.wait(5, 20000000)
	assert t.good()
	t.free()
}

fn test_off_while_joined_to_a_firmware_that_does_not_leave() {
	mut t := rig.booted()
	joined(mut t, chip.wpa2('Net', 'password', 1, 1, 36))
	t.chip.leave_silent = true
	begin := t.chip.time
	assert t.switch_radio(0) == 0
	assert t.chip.time - begin > 5000000 && t.chip.time - begin < 5200000
	assert t.switch_radio(1) == 0
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.good()
	t.free()
}

fn test_off_at_any_time_of_a_join() {
	mut whole := heard([chip.wpa2('Net', 'password', 1, 1, 36)])
	for after := u64(0); after < 140000; after += 7000 {
		mut t := heard([chip.wpa2('Net', 'password', 1, 1, 36)])
		assert t.join('Net', 'password') == 0
		t.run(after)
		was := t.radio.state()
		assert t.switch_radio(0) == 0
		assert t.radio.state() == 3 && t.status(160) == 0
		if was == 4 {
			assert t.status(216) == 10
		}
		assert !t.chip.associated && !t.chip.interface
		assert forgotten(mut t, 'Net', 'password')
		assert t.switch_radio(1) == 0
		t.run(1000000)
		assert t.radio.state() == 3
		assert t.join('Net', 'password') == 0
		assert t.wait(5, 20000000)
		assert t.good()
		t.free()
	}
	whole.free()
}

fn test_off_while_a_join_scans() {
	mut t := rig.booted()
	assert t.join('Net', 'password') == 0
	t.run(500000)
	assert t.switch_radio(0) == 0
	assert t.radio.state() == 3 && t.status(164) == 0 && t.status(216) == 10
	assert forgotten(mut t, 'Net', 'password')
	assert t.chip.scan_stops == 1
	assert t.switch_radio(1) == 0
	t.run(20000000)
	assert t.radio.state() == 3 && t.chip.joins.len == 0
	assert t.good()
	t.free()
}

fn test_off_while_the_firmware_is_told_to_leave() {
	mut ap := chip.wpa2('Net', 'password', 1, 1, 36)
	ap.mute = true
	mut t := heard([ap])
	t.chip.leave_silent = true
	assert t.join('Net', 'password') == 0
	t.run(15500000)
	assert t.radio.state() == 4 && t.chip.leaves == 1
	assert t.switch_radio(0) == 0
	assert t.radio.state() == 3
	assert t.switch_radio(1) == 0
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.good()
	t.free()
}

fn test_the_scan_of_a_join_fails() {
	mut t := rig.booted()
	t.chip.refuse[0x1000f] = 331
	assert t.join('Net', 'password') == 0
	not_joined_after(mut t, 'Net', 5, -3)
	t.free()
	t = rig.booted()
	t.chip.scan_silent = true
	assert t.join('Net', 'password') == 0
	not_joined_after(mut t, 'Net', 8, -4)
	t.free()
	t = rig.new()
	t.chip.channels = [u8(0)]
	assert t.boot() == 0
	assert t.join('Net', 'password') == -6
	assert t.radio.state() == 3 && t.status(216) == 7
	assert forgotten(mut t, 'Net', 'password')
	t.free()
}

fn test_over_and_over() {
	mut t := heard([chip.wpa2('Two', 'password', 1, 0, 6), chip.wpa3('Three', 'password', 2, 1, 36)])
	// More joins than the command ring has places.
	for i in 0 .. 70 {
		assert t.join(if i % 2 == 0 { 'Two' } else { 'Three' }, 'password') == 0
		assert t.wait(5, 20000000)
	}
	assert t.good()
	assert t.chip.joins.len == 70 && t.chip.leaves == 69
	assert forgotten(mut t, 'Two', 'password')
	assert t.chip.overruns == 0
	t.free()
}
