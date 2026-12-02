// SPDX-License-Identifier: GPL-2.0-or-later
module releaseversion

import strconv
import time

pub struct Version {
pub:
	channel string
	date    string
	serial  u64
}

fn decimal(text string) bool {
	return text.len > 0 && text.bytes().all(it >= `0` && it <= `9`)
}

pub fn parse(tag string) !Version {
	channel, rest := if tag.starts_with('iso-preview-') {
		'preview', tag['iso-preview-'.len..]
	} else if tag.starts_with('iso-') {
		'stable', tag['iso-'.len..]
	} else {
		return error('expected a dated stable or preview ISO release tag')
	}
	if rest.len < 10 || rest.len > 21 || rest[4] != `-` || rest[7] != `-`
		|| !decimal(rest[..4]) || !decimal(rest[5..7]) || !decimal(rest[8..10]) {
		return error('expected a dated stable or preview ISO release tag')
	}
	year := rest[..4].int()
	month := rest[5..7].int()
	day := rest[8..10].int()
	last_day := time.days_in_month(month, year) or { return error('invalid release date') }
	if year == 0 || day < 1 || day > last_day { return error('invalid release date') }
	mut serial := u64(1)
	if rest.len > 10 {
		if rest.len == 11 || rest[10] != `-` || rest[11] == `0` || !decimal(rest[11..]) {
			return error('invalid same-day release number')
		}
		serial = strconv.parse_uint(rest[11..], 10, 32) or { return error('invalid same-day release number') }
		if serial < 2 { return error('invalid same-day release number') }
	}
	return Version{channel, rest[..10], serial}
}

pub fn (version Version) newer_than(other Version) bool {
	return version.channel == other.channel
		&& (version.date > other.date || (version.date == other.date && version.serial > other.serial))
}
