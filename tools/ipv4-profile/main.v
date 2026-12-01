// SPDX-License-Identifier: GPL-2.0-only
module main

import ipv4profile
import os

fn dotted(address u32) string {
	return '${address >> 24}.${(address >> 16) & 255}.${(address >> 8) & 255}.${address & 255}'
}

fn main() {
	if os.args.len != 2 {
		eprintln('usage: ipv4-profile dhcp | ADDRESS/PREFIX,GATEWAY')
		exit(2)
	}
	value := os.args[1]
	profile := ipv4profile.parse(value) or {
		eprintln('ipv4-profile: expected dhcp or a usable address and on-link gateway in a /1–/30 subnet outside loopback')
		exit(1)
	}
	println('boot-option=${ipv4profile.option}${value}')
	if profile.mode == .dhcp {
		println('mode=dhcp')
		return
	}
	println('mode=static')
	println('address=${dotted(profile.address)}/${profile.prefix}')
	println('connected-route=${dotted(profile.address & profile.mask())}/${profile.prefix}')
	println('default-gateway=${dotted(profile.gateway)}')
}
