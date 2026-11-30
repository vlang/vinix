// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Scanning, and the list of networks.
module main

import chip
import rig

fn test_every_channel_is_scanned() {
	mut t := rig.booted()
	assert t.radio.scan() == 0
	assert t.status(164) == 1
	// One at a time.
	assert t.radio.scan() == -2
	assert t.join('net', 'password') == -2
	assert t.wait_scan(20000000)
	assert t.good()
	assert t.status(172) == 0
	assert t.chip.scans.len == 2
	first := t.chip.scans[0]
	assert !first.directed && first.ssid == ''
	assert first.channels.filter(it.band == 0).map(it.number) == [1, 2, 3, 4, 5, 6, 7, 8, 9, 10,
		11, 12, 13]
	assert first.channels.filter(it.band == 1).map(it.number) == [36, 40, 44, 48, 52, 56, 60, 64,
		100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144, 149, 153, 157, 161, 165]
	assert first.channels.filter(it.band == 2).len == 0
	assert first.channels.filter(it.flags == 0x50).len == 16
	assert first.channels.filter(it.flags == 0x10).map(it.number) == [12, 13]
	// Of 6 GHz, the preferred scanning channels that may be used.
	second := t.chip.scans[1]
	assert second.channels.map(it.number) == [5, 21, 37, 53, 69, 85]
	assert second.channels.all(it.band == 2 && it.flags == 0x10)
	// It is listened to for 110 ms: wifi-ctl gives it 16 s.
	assert t.waited < 8000000
	assert t.networks().len == 0
	t.free()
}

fn test_no_six_without_he() {
	mut t := rig.new()
	t.chip.capability = [u8(45), 0, 28, 0]
	t.chip.capability << []u8{len: 28}
	assert t.boot() == 0
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.good()
	assert t.chip.scans.len == 1
	t.free()
}

// The capabilities end where the answer does, whatever the one before it left.
fn test_capabilities_that_are_cut_off() {
	for size in [4, 5, 10, 29, 30, 31] {
		mut t := rig.new()
		mut whole := t.chip.capability.clone()
		// What the list of channels leaves: an element of HE, and channel 5 of 6 GHz.
		mut element := [u8(255), 0, 27, 0, 255, 25, 35]
		element << []u8{len: 24, init: 1}
		t.chip.channels = [u8(20)]
		t.chip.channels << [u8(0), 0, 0] // the place of the element's own header
		t.chip.channels << element[4..]
		for t.chip.channels.len < 1 + 4 * 19 {
			t.chip.channels << 0
		}
		t.chip.channels << [u8(5), 2, 0, 0]
		whole = element[..size].clone()
		t.chip.capability = whole
		assert t.boot() == 0
		t.chip.strict = false
		assert t.radio.scan() == if size < 31 { -6 } else { 0 }
		t.free()
	}
}

fn test_without_a_list_the_lower_bands_are_listened_to() {
	mut t := rig.new()
	t.chip.refuse[19] = 334
	assert t.boot() == 0
	t.chip.channels = []
	assert t.status(212) == 42
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.good()
	assert t.chip.scans.len == 1
	assert t.chip.scans[0].channels.len == 42
	assert t.chip.scans[0].channels.all(it.flags == 0x10)
	assert t.chip.scans[0].channels.filter(it.band == 1).map(it.number).last() == 177
	t.free()
}

fn test_a_list_with_nothing_in_it() {
	for list in [[u8(0)], [u8(1), 15, 0, 0, 0], [u8(1), 6, 4, 0, 0], [u8(1), 6, 3, 0, 0]] {
		mut t := rig.new()
		t.chip.channels = list
		assert t.boot() == 0
		assert t.status(212) == 0
		assert t.radio.scan() == -6
		assert t.status(164) == 0 && int(i32(t.status(172))) == -6
		assert t.good()
		t.free()
	}
}

// The count of a list is not to be believed.
fn test_a_list_that_is_shorter_than_it_says() {
	mut t := rig.new()
	t.chip.channels = [u8(255), 1, 0, 0, 0, 6, 0, 0, 0, 11, 0]
	assert t.boot() == 0
	assert t.status(212) == 2
	t.free()
}

fn test_country() {
	mut t := rig.booted()
	t.chip.by_country['FI'] = [u8(2), 1, 0, 0, 0, 36, 1, 0, 0]
	assert t.radio.country(c'FI') == 0
	assert t.chip.country == 'FI'
	assert t.status(212) == 2
	assert t.radio.country(c'fi') == -1
	assert t.radio.country(c'F1') == -1
	assert t.chip.commands.filter(it == 9).len == 1
	t.chip.refuse[9] = 313
	assert t.radio.country(c'SE') == -3
	assert t.status(212) == 2
	assert t.radio.scan() == 0
	assert t.radio.country(c'SE') == -2
	assert t.wait_scan(20000000)
	assert t.chip.scans.last().channels.len == 2
	assert t.good()
	t.free()
}

fn networks() []chip.Ap {
	mut far := chip.wpa2('Far', 'password', 1, 0, 1)
	far.rssi = -88
	mut near := chip.wpa2('Near', 'password', 2, 0, 6)
	near.rssi = -31
	mut five := chip.wpa2('Near', 'password', 3, 1, 44)
	five.rssi = -60
	mut open := chip.Ap{ ssid: 'Open', bssid: [u8(0x20), 1, 2, 3, 4, 5], band: 1, channel: 149 }
	open.rssi = -70
	mut radar := chip.wpa3('Radar', 'password', 4, 1, 100)
	radar.rssi = -75
	mut six := chip.wpa3('Six', 'password', 5, 2, 37)
	six.rssi = -77
	mut secret := chip.wpa2('Hidden', 'password', 6, 0, 11)
	secret.hidden = true
	secret.rssi = -55
	mut loud := chip.wpa2('32 bytes of a name, and no more.', 'password', 7, 1, 165)
	loud.rssi = 3 // not a strength
	return [far, near, five, open, radar, six, secret, loud]
}

fn test_networks() {
	mut t := rig.booted()
	t.chip.aps = networks()
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.good()
	list := t.networks()
	assert list.len == 7
	assert t.status(168) == 7 && t.status(208) == 8
	far := list.filter(it.ssid == 'Far')[0]
	assert far.channel == 1 && far.rssi == -88 && far.secure
	assert far.bssid == [u8(0x20), 0xaa, 0xbb, 0xcc, 0, 1]
	// A network is shown once, by the BSS that is heard best.
	near := list.filter(it.ssid == 'Near')
	assert near.len == 1 && near[0].channel == 6 && near[0].rssi == -31
	open := list.filter(it.ssid == 'Open')[0]
	assert !open.secure && open.channel == 149
	assert list.filter(it.ssid == 'Radar')[0].channel == 100
	assert list.filter(it.ssid == 'Six')[0].channel == 37
	assert list.filter(it.ssid == '')[0].channel == 11
	assert list.filter(it.ssid.len == 32)[0].rssi == -95
	// The next scan begins with none.
	t.chip.aps = []
	assert t.radio.scan() == 0
	assert t.networks().len == 0
	assert t.wait_scan(20000000)
	assert t.networks().len == 0
	t.free()
}

fn test_neighbours_are_asked_for() {
	mut t := rig.booted()
	mut ap := chip.wpa3('Six', 'password', 1, 1, 36)
	// Two neighbours with a report of their own each: channel 29, 13 bytes of it, at two
	// BSSes, then channel 45 of 80 MHz with one, then one of 5 GHz and one that is
	// not a channel.
	ap.extra = [u8(201), 4 + 26 + 4 + 5 + 4 + 1 + 4 + 1, 0x10, 13, 131, 29]
	ap.extra << []u8{len: 26, init: 3}
	ap.extra << [u8(0), 5, 133, 45, 1, 2, 3, 4, 5]
	ap.extra << [u8(0), 1, 115, 33, 9]
	ap.extra << [u8(0), 1, 134, 34, 9]
	t.chip.aps << ap
	mut there := chip.wpa3('Six', 'password', 2, 2, 29)
	there.rssi = -40
	t.chip.aps << there
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.good()
	assert t.chip.scans[1].channels.map(it.number) == [5, 21, 29, 37, 45, 53, 69, 85]
	assert t.networks()[0].channel == 29
	t.free()
}

fn test_the_strongest_are_kept() {
	mut t := rig.booted()
	for i in 0 .. 130 {
		mut ap := chip.wpa2('Net ${i}', 'password', u8(i), 0, 1 + i % 11)
		ap.bssid[3] = u8(i)
		ap.rssi = -30 - (i * 37) % 90
		t.chip.aps << ap
	}
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.good()
	assert t.status(208) == 96 && t.status(168) == 32
	assert t.networks().len == 32
	// The strongest of all of them, in this order.
	mut strengths := t.chip.aps.map(it.rssi)
	strengths.sort(a > b)
	assert t.networks().map(it.rssi) == strengths[..32]
	t.free()
}

// One that is weaker than all of a full list does not take the place of one that is not.
fn test_the_weakest_is_not_kept() {
	mut t := rig.booted()
	for i in 0 .. 96 {
		mut ap := chip.wpa2(if i == 50 { 'Rare' } else { 'Many' }, 'password', u8(i), 0, 1)
		ap.rssi = if i == 50 { -50 } else { -40 }
		t.chip.aps << ap
	}
	mut weak := chip.wpa2('Weak', 'password', 100, 0, 11)
	weak.rssi = -90
	t.chip.aps << weak
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.networks().map(it.ssid) == ['Many', 'Rare']
	assert t.good()
	t.free()
	// But a stronger one takes the place of the weakest.
	t = rig.booted()
	for i in 0 .. 97 {
		mut ap := chip.wpa2(if i == 50 {
			'Rare'
		} else if i == 96 {
			'Strong'
		} else {
			'Many'
		}, 'password', u8(i), 0, if i == 96 { 11 } else { 1 })
		ap.rssi = if i == 50 { -50 } else { -40 }
		t.chip.aps << ap
	}
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.networks().map(it.ssid) == ['Many', 'Strong']
	t.free()
}

fn test_refusals() {
	mut t := rig.booted()
	t.chip.refuse[0x1000f] = 331
	assert t.radio.scan() == -3
	assert t.status(164) == 0 && int(i32(t.status(172))) == -3
	assert t.status(196) == 0x1000f && t.status(200) == 331
	assert t.radio.state() == 3
	t.chip.refuse.delete(u32(0x1000f))
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.status(172) == 0
	assert t.good()
	t.free()
}

fn test_a_scan_that_ends_badly_still_counts() {
	mut t := rig.booted()
	t.chip.aps = networks()
	t.chip.scan_status = 332
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.status(172) == 0 && t.status(204) == 332
	assert t.networks().len == 7
	t.free()
}

fn test_a_scan_that_does_not_end() {
	mut t := rig.booted()
	t.chip.scan_silent = true
	assert t.radio.scan() == 0
	assert t.wait_scan(30000000)
	// 38 channels of 220 ms and two seconds.
	assert t.waited > 10000000 && t.waited < 10500000
	assert int(i32(t.status(172))) == -4
	assert t.chip.scan_stops == 1
	assert t.radio.state() == 3
	t.chip.scan_silent = false
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.status(172) == 0
	assert t.good()
	t.free()
}

fn test_a_scan_that_is_not_answered_is_the_end() {
	mut t := rig.booted()
	t.chip.silent[0x1000f] = true
	begin := t.chip.time
	assert t.radio.scan() == -4
	assert t.chip.time - begin < 1600000
	assert t.radio.state() == 6
	assert t.status(164) == 0 && int(i32(t.status(172))) == -4
	assert t.status(196) == 0x1000f && t.status(200) == 0
	assert t.good()
	t.free()
}

fn test_the_second_command_is_refused() {
	mut t := rig.booted()
	assert t.radio.scan() == 0
	t.chip.refuse[0x1000f] = 331
	assert t.wait_scan(20000000)
	assert int(i32(t.status(172))) == -3
	assert t.radio.state() == 3
	assert t.good()
	t.free()
}

fn test_scans_go_on_for_ever() {
	mut t := rig.booted()
	t.chip.aps = networks()
	// The number in the command is five bits, the ring of them 64.
	for _ in 0 .. 70 {
		assert t.radio.scan() == 0
		assert t.wait_scan(20000000)
		assert t.status(172) == 0 && t.networks().len == 7
	}
	assert t.good()
	assert t.chip.scans.len == 140
	assert t.chip.overruns == 0
	t.free()
}

fn test_off() {
	mut t := rig.booted()
	assert t.switch_radio(2) == -1
	assert t.switch_radio(1) == 0
	assert t.chip.interface
	assert t.switch_radio(0) == 0
	assert !t.chip.interface && t.status(160) == 0 && t.radio.state() == 3
	assert t.radio.scan() == -1
	assert t.join('net', 'password') == -1
	assert t.switch_radio(0) == 0
	assert t.switch_radio(1) == 0
	assert t.chip.interface && t.status(160) == 1
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.good()
	t.free()
}

fn test_off_during_a_scan() {
	// At the command, in the midst of the first group, and of the second.
	for after in [u64(0), 100, 1000000, 3300000] {
		mut t := rig.booted()
		assert t.radio.scan() == 0
		t.run(after)
		assert t.status(164) == 1
		assert t.switch_radio(0) == 0
		assert t.status(164) == 0 && t.status(172) == 0
		assert t.chip.scan_stops == 1 && !t.chip.interface
		assert t.switch_radio(1) == 0
		assert t.radio.scan() == 0
		assert t.wait_scan(20000000)
		assert t.status(172) == 0
		assert t.good()
		t.free()
	}
}

fn test_the_interface_will_not_go_or_come() {
	mut t := rig.booted()
	t.chip.refuse[3] = 327
	assert t.switch_radio(0) == -3
	assert t.status(160) == 1 && t.radio.state() == 3
	t.chip.refuse.delete(u32(3))
	assert t.switch_radio(0) == 0
	t.chip.refuse[2] = 324
	assert t.switch_radio(1) == -3
	assert t.status(160) == 0 && t.radio.state() == 3
	t.chip.refuse.delete(u32(2))
	assert t.switch_radio(1) == 0
	t.chip.silent[3] = true
	assert t.switch_radio(0) == -4
	assert t.radio.state() == 6
	assert t.good()
	t.free()
}

fn test_beacons_that_are_not() {
	mut t := rig.booted()
	assert t.radio.scan() == 0
	good := chip.beacon(chip.wpa2('Net', 'password', 1, 0, 6), 0x80, true)
	// Cut off anywhere.
	for size in 0 .. 0x60 + 36 {
		t.chip.packet(u64(size), 4, 0x80000070, 0, 0, good[..size].clone())
	}
	// Not a beacon: another frame, a channel there is none of, a group's address.
	mut other := good.clone()
	other[0x60] = 0x40
	t.chip.packet(1000, 4, 0x80000070, 0, 0, other)
	for channel in [0, 15, 35, 200] {
		t.chip.packet(1000, 4, 0x80000070, 0, 0, chip.beacon(chip.wpa2('Net', 'password', 1, 0, channel),
			0x80, true))
	}
	other = good.clone()
	other[0x60 + 16] = 1
	t.chip.packet(1000, 4, 0x80000070, 0, 0, other)
	t.run(100000)
	assert t.networks().len == 0
	// An element that is longer than the frame ends it, but not what came before.
	mut cut := good.clone()
	cut << [u8(221), 200, 1, 2, 3]
	t.chip.packet(0, 4, 0x80000070, 0, 0, cut)
	t.run(10000)
	assert t.networks().len == 1 && t.networks()[0].ssid == 'Net'
	// A name of 33 bytes is none.
	mut long := chip.wpa2('Net', 'password', 2, 0, 6)
	long.ssid = 'a'.repeat(33)
	t.chip.packet(0, 4, 0x80000070, 0, 0, chip.beacon(long, 0x80, true))
	t.run(10000)
	assert t.networks().len == 2 && t.networks().filter(it.ssid == '').len == 1
	assert t.good()
	t.free()
}

// What the event before this one left in the driver's copy is not taken for its own.
fn test_elements_that_are_cut_off() {
	mut t := rig.booted()
	assert t.radio.scan() == 0
	mut whole := chip.wpa2('a name that should not be seen', 'password', 1, 0, 6)
	whole.extra = [u8(48), 20]
	whole.extra << chip.rsn([2], 0)
	long := chip.beacon(whole, 0x80, true)
	for size in 0 .. 30 {
		t.chip.packet(0, 4, 0x80000070, 0, 0, long)
		mut cut := long[..0x60 + 36].clone()
		cut[0x60 + 21] = u8(100 + size)
		cut << [u8(3), 1, 6]
		cut << [u8(0), 30]
		cut << []u8{len: size, init: `x`}
		t.chip.packet(0, 4, 0x80000070, 0, 0, cut)
	}
	t.run(20000)
	assert t.networks().len == 31
	assert t.networks().filter(it.ssid == '').len == 30
	t.free()
}

fn test_a_beacon_outside_a_scan_adds_nothing() {
	mut t := rig.booted()
	mut ap := chip.wpa2('Net', 'password', 1, 0, 6)
	mut other := ap
	other.ssid = '\xff'.repeat(32)
	before := t.status_bytes()
	t.chip.packet(0, 4, 0x80000070, 0, 0, chip.beacon(other, 0x80, true))
	t.run(10000)
	assert t.networks().len == 0
	assert t.status_bytes() == before
	t.chip.aps << ap
	assert t.radio.scan() == 0
	assert t.wait_scan(20000000)
	assert t.networks()[0].rssi == -50
	// But says how strong the one that is there is now.
	mut weaker := ap
	weaker.rssi = -71
	t.chip.packet(0, 4, 0x80000070, 0, 0, chip.beacon(weaker, 0x80, true))
	t.run(10000)
	assert t.networks()[0].rssi == -71
	assert t.good()
	t.free()
}

fn test_the_interface_of_the_device_is_kept_to() {
	mut t := rig.booted()
	assert t.radio.status(unsafe { nil }) == -1
	assert t.radio.networks(unsafe { nil }) == -1
	assert t.radio.radio(unsafe { nil }) == -1
	assert t.radio.join(unsafe { nil }) == -1
	assert t.radio.read(unsafe { nil }, 100) == -1
	assert t.radio.send(unsafe { nil }, 100) == -1
	assert t.good()
	t.free()
}
