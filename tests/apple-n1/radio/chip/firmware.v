// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// What Alpha's firmware does with the commands, and the networks in the air.
module chip

import crypto.pbkdf2
import crypto.sha1

// An access point.
pub struct Ap {
pub mut:
	ssid     string
	bssid    []u8
	band     int
	channel  int
	rssi     int = -50
	rsn      []u8   // the body of the element; none: an open network
	key      string // what it wants to be given: 'psk' or 'sae'
	password string
	wmm      bool
	hidden   bool
	extra    []u8 // elements more
	probe    bool // answers probes only
	gone     bool // heard, but does not answer
	mute     bool // neither does the firmware
	deny     u16
	leaving  bool // a disconnect event instead
}

pub struct ScanChannel {
pub:
	band   int
	number int
	flags  u8
}

pub struct ScanRequest {
pub mut:
	channels []ScanChannel
	ssid     string
	directed bool
}

pub struct Join {
pub mut:
	payload []u8
	bssid   []u8
	channel int
	band    int
	auth    int
	akm     int
	tlvs    map[int][]u8
}

// CCMP, CCMP, the key managements, and the capabilities.
pub fn rsn(akms []int, capabilities int) []u8 {
	mut b := [u8(1), 0, 0, 0x0f, 0xac, 4, 1, 0, 0, 0x0f, 0xac, 4, u8(akms.len), 0]
	for akm in akms {
		b << [u8(0), 0x0f, 0xac, u8(akm)]
	}
	b << [u8(capabilities), u8(capabilities >> 8)]
	return b
}

pub fn wpa2(ssid string, password string, last u8, band int, channel int) Ap {
	return Ap{
		ssid:     ssid
		bssid:    [u8(0x20), 0xaa, 0xbb, 0xcc, u8(band), last]
		band:     band
		channel:  channel
		rsn:      rsn([
			2,
		], 0x0c)
		key:      'psk'
		password: password
		wmm:      true
	}
}

pub fn wpa3(ssid string, password string, last u8, band int, channel int) Ap {
	return Ap{
		ssid:     ssid
		bssid:    [u8(0x20), 0xaa, 0xbb, 0xcc, u8(band), last]
		band:     band
		channel:  channel
		rsn:      rsn([
			8,
		], 0xcc)
		key:      'sae'
		password: password
		wmm:      true
	}
}

// The list of channels: every one of 2.4 GHz, the radar channels of 5 GHz to be listened
// to, 6 GHz to be listened to, and entries of the wider channels, which are not channels.
fn default_channels() []u8 {
	mut list := []u8{}
	for n in 1 .. 14 {
		list << [u8(n), if n > 11 { u8(0x10) } else { u8(0) }, 0xff, 0]
	}
	for n := 36; n <= 64; n += 4 {
		list << [u8(n), if n >= 52 { u8(0x51) } else { u8(1) }, 0xff, 0]
	}
	for n := 100; n <= 144; n += 4 {
		list << [u8(n), 0x51, 0xff, 0]
	}
	for n := 149; n <= 165; n += 4 {
		list << [u8(n), 1, 0xff, 0]
	}
	list << [u8(42), 1 | 2 << 2, 0, 0, 155, 1 | 2 << 2, 0, 0, 38, 1 | 1 << 2, 0, 0, 169, 1 | 1 << 2,
		0, 0]
	for n := 1; n <= 93; n += 4 {
		list << [u8(n), 0x12, 0xff, 3]
	}
	mut out := [u8(list.len / 4)]
	out << list
	return out
}

fn tlv(tag int, value []u8) []u8 {
	mut b := [u8(tag), u8(tag >> 8), u8(value.len), u8(value.len >> 8)]
	b << value
	return b
}

fn default_capabilities() []u8 {
	mut he := [u8(255), 0, 35]
	he << []u8{len: 6 + 11 + 4 + 2, init: 0x11}
	he[1] = u8(he.len - 2)
	mut b := tlv(45, []u8{len: 28, init: 1})
	b << tlv(0xbf, []u8{len: 14, init: 0xbf})
	b << tlv(255, he)
	return b
}

fn (mut c Chip) reply(id u32, status u16, pending bool, payload []u8) {
	c.packet(300, c.reply_ring, id | if pending { u32(0x40000000) } else { u32(0) }, status, c.sequence,
		payload)
}

fn (mut c Chip) want(id u32, payload []u8, wanted []u8) {
	if payload != wanted {
		c.fail('command ${id:x} is given ${payload.hex()}')
	}
}

fn (mut c Chip) command(id u32, payload []u8) {
	c.commands << id
	if id == 0x1000f {
		c.scan_number++
	}
	if c.silent[id] {
		return
	}
	if id in c.refuse {
		c.reply(id, c.refuse[id], false, [])
		return
	}
	if id != 0 && !c.started {
		c.fail('command ${id:x} before the firmware was started')
	}
	if id >= 6 && !c.interface && id != 9 {
		c.fail('command ${id:x} without an interface')
	}
	match id {
		0 {
			c.want(id, payload, [])
			c.started = true
			c.reply(id, 0, false, [])
		}
		1 {
			c.want(id, payload, c.mac)
			c.addressed = true
			c.reply(id, 0, false, [])
		}
		2 {
			c.want(id, payload, [u8(0), 0x0b, 0, 0, 0])
			if !c.addressed || c.interface {
				c.fail('the interface is started at the wrong time')
			}
			c.interface = true
			c.reply(id, 0, false, [])
		}
		3 {
			c.want(id, payload, []u8{len: 5})
			if c.associated || c.scanning {
				c.fail('the interface is stopped while it is used')
			}
			c.interface = false
			c.addressed = false
			c.reply(id, 0, false, [])
		}
		6 {
			c.want(id, payload, [u8(0), 0, 0])
			c.awake++
			c.reply(id, 0, false, [])
		}
		7 {
			c.want(id, payload, [u8(0)])
			c.power = payload
			c.reply(id, 0, false, [])
		}
		8 {
			c.want(id, payload, [])
			c.reply(id, 0, false, c.capability)
		}
		9 {
			if payload.len != 3 || payload[2] != 1 {
				c.fail('the country is ${payload.hex()}')
			}
			c.country = payload[..2].bytestr()
			if c.country in c.by_country {
				c.channels = c.by_country[c.country]
			}
			c.reply(id, 0, false, [])
		}
		19 {
			c.want(id, payload, [])
			c.reply(id, 0, false, c.channels)
		}
		43 {
			mut wanted := []u8{len: 4}
			for _ in 0 .. 4 {
				wanted << [u8(0x80), 0x84, 0x1e, 0]
			}
			c.want(id, payload, wanted)
			c.lifetimes++
			c.reply(id, 0, false, [])
		}
		52 {
			c.want(id, payload, [u8(0x54), 1, 10, 0, 0, 8, 0, 0, 0xff, 0xff, 0xff, 0xff, 1, 1])
			c.profiles++
			c.reply(id, 0, false, [])
		}
		0x1000f {
			c.scan(payload)
		}
		0x10001 {
			c.want(id, payload, [])
			c.scan_stops++
			if c.scanning {
				c.scanning = false
				c.reply(id, 0, false, [])
				if !c.scan_silent {
					c.event(2000, 0x80000005, 387)
				}
			} else {
				c.reply(id, 342, false, [])
			}
		}
		0x20000 {
			c.connect(payload)
		}
		0x20001 {
			c.leaves++
			c.want(id, payload, [u8(3), 0, 0, 0, 0, 0, 0, 0, 0x48, 1, 4, 0, 10, 0, 0, 0])
			if !c.associated && c.bss < 0 {
				c.reply(id, 326, false, [])
				return
			}
			c.associated = false
			c.bss = -1
			c.reading = 0
			c.reply(id, 0, true, [])
			if !c.leave_silent {
				c.event(20000, 0x80000004, 302)
			}
		}
		else {
			c.fail('command ${id:x}, which there is none of')
			c.reply(id, 334, false, [])
		}
	}
}

// The flags a channel may be scanned with, as the list has them.
fn (c &Chip) listed(band int, number int) (bool, u8) {
	if c.channels.len == 0 {
		return false, 0
	}
	for i in 0 .. int(c.channels[0]) {
		e := c.channels[1 + 4 * i..5 + 4 * i]
		if int(e[0]) == number && int(e[1] & 3) == band && e[1] & 12 == 0 {
			return true, e[1] & 0xf0
		}
	}
	return false, 0
}

fn (mut c Chip) scan(p []u8) {
	if c.scanning {
		c.fail('a scan during a scan')
	}
	mut request := ScanRequest{}
	mut wanted := [u8(c.scan_number) & 0x1f, 0, 0, 0x80, 0, 2, 0, 0x10, 40, 0, 110, 0, 110, 0]
	if p.len < 14 {
		c.fail('a scan of ${p.len} bytes')
		return
	}
	request.directed = p[2] == 1
	wanted[2] = p[2] & 1
	if p[..14] != wanted {
		c.fail('a scan begins with ${p[..14].hex()}')
	}
	mut at := 14
	mut tags := []int{}
	for at + 4 <= p.len {
		tag := int(le(p, at, 2))
		size := int(le(p, at + 2, 2))
		if at + 4 + size > p.len {
			break
		}
		v := p[at + 4..at + 4 + size]
		tags << tag
		match tag {
			260 {
				if v.len == 0 || v.len != 1 + 4 * int(v[0]) || v[0] == 0 || v[0] > 59 {
					c.fail('the channels of a scan are ${v.hex()}')
					return
				}
				for i in 0 .. int(v[0]) {
					e := v[1 + 4 * i..5 + 4 * i]
					channel := ScanChannel{ band: int(e[1] & 3), number: int(e[0]), flags: e[1] & 0xf0 }
					may, flags := c.listed(channel.band, channel.number)
					listen := if flags & 0x50 != 0 { u8(0x10) | (flags & 0x40) } else { u8(0) }
					if c.channels.len > 0 && (!may || channel.flags != listen || e[2] != 0 || e[3] != 0) {
						c.fail('channel ${channel.number} of band ${channel.band} is scanned with ${e.hex()}')
					}
					request.channels << channel
				}
			}
			357 {
				if v != [u8(0), 0, 1, 0, 0] {
					c.fail('the options of a scan are ${v.hex()}')
				}
			}
			258 {
				if v.len < 2 || int(v[1]) != v.len - 2 || v[0] != (if v.len > 2 {
					u8(5)
				} else {
					u8(4)
				})
					|| request.directed != (v.len > 2) {
					c.fail('the name of a scan is ${v.hex()}')
					return
				}
				request.ssid = v[2..].bytestr()
			}
			else {}
		}
		at += 4 + size
	}
	if at != p.len || tags != [260, 357, 258] {
		c.fail('a scan has the parts ${tags} and ${p.len - at} bytes more')
	}
	c.scans << request
	c.reply(0x1000f, 0, true, [])
	if c.scan_silent {
		c.scanning = true
		return
	}
	c.scanning = true
	mut time := u64(1000)
	for channel in request.channels {
		for ap in c.aps {
			if ap.band == channel.band && ap.channel == channel.number && !c.scan_deaf {
				if !ap.probe {
					c.packet(time, 4, 0x80000070, 0, 0, beacon(ap, 0x80, !ap.hidden))
				}
				if channel.flags == 0 && (!ap.hidden || ap.ssid == request.ssid) {
					c.packet(time + 500, 4, 0x80000070, 0, 0, beacon(ap, 0x50, true))
				}
			}
		}
		time += if channel.flags == 0 { u64(60000) } else { u64(110000) }
		c.event(time, 0x80000030, 0)
	}
	c.event(time + 100, 0x80000005, c.scan_status)
}

// A beacon or a probe response as the firmware hands it on: 96 bytes of its own, the
// header of the frame, what is fixed in it, and the elements.
pub fn beacon(ap Ap, kind u8, named bool) []u8 {
	mut b := []u8{len: 0x60, init: 0x33}
	b[0x16] = u8(i8(ap.rssi - 3))
	b[0x17] = u8(i8(ap.rssi))
	b << [kind, 0, 0, 0]
	b << []u8{len: 6, init: 0xff}
	b << ap.bssid
	b << ap.bssid
	b << [u8(0), 0]
	b << []u8{len: 8, init: 0x42} // when
	b << [u8(100), 0, if ap.rsn.len > 0 { u8(0x11) } else { u8(1) }, 0]
	name := if named {
		ap.ssid.bytes()
	} else {
		[]u8{len: if ap.ssid.len % 2 == 0 { ap.ssid.len } else { 0 }}
	}
	b << [u8(0), u8(name.len)]
	b << name
	b << [u8(1), 4, 0x8c, 0x98, 0xb0, 0xec]
	if ap.band == 0 {
		b << [u8(3), 1, u8(ap.channel)]
	}
	if ap.band < 2 {
		b << [u8(61), 22, u8(ap.channel)]
		b << []u8{len: 21}
	} else {
		// HE operation: parameters, the MCS set, and what is there by the parameters.
		b << [u8(255), 12 + 3, 36, 0, 0x40, 2, 0, 0xfc, 0xff, 9, 9, 9, u8(ap.channel), 0, 0, 0,
			6]
	}
	if ap.rsn.len > 0 {
		b << [u8(48), u8(ap.rsn.len)]
		b << ap.rsn
	}
	if ap.wmm {
		b << [u8(221), 7, 0, 0x50, 0xf2, 2, 1, 1, 0]
	}
	b << ap.extra
	return b
}

struct Keys {
mut:
	known map[string][]u8
}

const keys = &Keys{}

// By V's own library, which the driver does not use. Each takes a while.
pub fn pmk_of(password string, ssid string) []u8 {
	mut all := unsafe { keys }
	name := '${password}\n${ssid}'
	if name !in all.known {
		all.known[name] = pbkdf2.key(password.bytes(), ssid.bytes(), 4096, 32, sha1.new()) or {
			panic(err)
		}
	}
	return all.known[name]
}

fn (mut c Chip) connect(p []u8) {
	mut j := Join{ payload: p }
	if p.len < 130 || c.associated {
		c.fail('a join of ${p.len} bytes, associated ${c.associated}')
		return
	}
	if c.awake == 0 && 6 !in c.refuse {
		c.fail('a join while the host is asleep')
	}
	j.bssid = p[1..7]
	j.channel = int(p[7])
	j.band = int(p[8])
	j.auth = int(p[0x46])
	j.akm = int(p[0x47])
	if p[0] != 1 || p[9..0x46].any(it != 0) || le(p, 0x48, 2) != 4 || p[0x6c..130].any(it != 0) {
		c.fail('a join begins with ${p[..130].hex()}')
	}
	mut at := 130
	mut tags := []int{}
	for at + 4 <= p.len {
		tag := int(le(p, at, 2))
		size := int(le(p, at + 2, 2))
		if at + 4 + size > p.len {
			break
		}
		tags << tag
		j.tlvs[tag] = p[at + 4..at + 4 + size]
		at += 4 + size
	}
	sae := j.akm == 8
	wanted := if sae {
		[304, 63763, 342, 48, 313, 316, 376]
	} else {
		[304, 63763, 342, 48, 316, 376]
	}
	if at != p.len || tags != wanted {
		c.fail('a join has the parts ${tags} and ${p.len - at} bytes more')
	}
	if j.tlvs[304] != [u8(5)] || j.tlvs[316] != [u8(0)]
		|| j.tlvs[63763].hex() != '0401000070170000d0070000983a00002c010000'
		|| j.tlvs[376].hex() != '010001ffffffffffffffff030000' {
		c.fail('a join has ${j.tlvs}')
	}
	c.joins << j
	// It reads the command again later, up to the last that is heard of it.
	slot := (int(c.ring(1).cursor) + 63) % 64
	for after in [u64(150), 49000, 89000, 119000] {
		c.later(after, .reread, slot, p.clone(), u32(c.joins.len))
	}
	c.reply(0x20000, 0, true, [])
	for i, ap in c.aps {
		if ap.bssid != j.bssid {
			continue
		}
		if ap.mute {
			c.bss = i
			return
		}
		if ap.gone {
			c.event(400000, 0x80000000, 305)
			return
		}
		if ap.channel != j.channel || ap.band != j.band {
			c.fail('a join of channel ${j.channel}, band ${j.band}')
		}
		name := j.tlvs[342]
		if name.len != 3 + ap.ssid.len || name[..3] != [u8(1), 4, u8(ap.ssid.len)] || name[3..].bytestr() != ap.ssid {
			c.fail('a join of ${name.hex()}')
		}
		if ap.deny != 0 {
			c.event(50000, 0x80000001, ap.deny)
			c.event(51000, 0x80000000, ap.deny)
			return
		}
		if ap.leaving {
			c.event(60000, 0x80000003, 15)
			return
		}
		c.handshake(i, j)
		return
	}
	// Nobody there.
	c.event(400000, 0x80000000, 305)
}

fn (mut c Chip) handshake(i int, j Join) {
	ap := c.aps[i]
	sae := ap.key == 'sae'
	if j.auth != (if sae { 3 } else { 0 }) || j.akm != (if sae { 8 } else { 4 }) {
		c.fail('a join with authentication ${j.auth} and key management ${j.akm}')
	}
	mut right := false
	if sae {
		if le(j.payload, 0x4a, 2) != 0 || j.payload[0x4c..0x6c].any(it != 0) {
			c.fail('a join by SAE has a key')
		}
		v := j.tlvs[313]
		if v.len < 2 || int(le(v, 0, 2)) != v.len - 2 {
			c.fail('the password of a join is ${v.hex()}')
			return
		}
		right = v[2..].bytestr() == ap.password
	} else {
		if le(j.payload, 0x4a, 2) != 32 {
			c.fail('a join has a key of ${le(j.payload, 0x4a, 2)} bytes')
		}
		right = j.payload[0x4c..0x6c] == pmk_of(ap.password, ap.ssid)
	}
	if !right {
		c.event(90000, 0x80000001, if sae { u16(386) } else { u16(0) })
		c.event(if sae { u64(91000) } else { u64(2100000) }, 0x80000000, if sae {
			u16(386)
		} else {
			u16(362)
		})
		return
	}
	c.associated = true
	c.bss = i
	c.reading = c.joins.len
	c.event(90000, 0x80000001, 0)
	c.packet(110000, 3, 0x80000050, 0, 0, []u8{len: 40})
	c.event(120000, 0x80000000, 0)
}

// The network throws the station out.
pub fn (mut c Chip) lose(after u64, status u16) {
	c.associated = false
	c.bss = -1
	c.event(after, 0x80000003, status)
}
