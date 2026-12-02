// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// Native userspace client for the fixed-size /dev/wlan0 control ABI.
module main

const wifi_path = '/dev/wlan0'
const wifi_ioctl_status = u64(0x5700)
const wifi_ioctl_join = u64(0x5703)
const wifi_ioctl_radio = u64(0x5705)
const wifi_ioctl_scan = u64(0x5706)
const wifi_ioctl_networks = u64(0x5707)
const wifi_status_size = 256
const wifi_join_size = 104
const wifi_password_max = 63
const wifi_network_max = 32
const wifi_network_entry_size = 48
const wifi_networks_size = 16 + wifi_network_max * wifi_network_entry_size
const wifi_retries = 4

enum WifiResult {
	ok
	unavailable
	permission
	not_ready
	disabled
	invalid
	io
	network_gone
	connect_failed
	unsupported
	save_failed
}

enum WifiAdapter {
	bcm4378
	qca9377
	n1
}

struct WifiNetwork {
mut:
	ssid_len int
	ssid     [32]u8
	bssid    [6]u8
	secure   bool
	channel  int
	rssi     int
}

struct WifiState {
mut:
	driver_state int
	driver_error int
	adapter      WifiAdapter
	station_failed bool
	radio_on     bool
	scanning     bool
	scan_error   int
	writable     bool
	count        int
	networks     [32]WifiNetwork
}

fn wifi_le16(bytes []u8, offset int) u16 {
	return u16(bytes[offset]) | (u16(bytes[offset + 1]) << 8)
}

fn wifi_le32(bytes []u8, offset int) u32 {
	return u32(bytes[offset]) | (u32(bytes[offset + 1]) << 8) | (u32(bytes[offset + 2]) << 16) | (u32(bytes[offset + 3]) << 24)
}

fn wifi_put32(mut bytes []u8, offset int, value u32) {
	for i in 0 .. 4 {
		bytes[offset + i] = u8(value >> (i * 8))
	}
}

fn wifi_device_result(result DeviceError) WifiResult {
	return match result {
		.unavailable { .unavailable }
		.permission { .permission }
		else { .io }
	}
}

fn parse_wifi_status(bytes []u8, writable bool) ?WifiState {
	if bytes.len != wifi_status_size {
		return none
	}
	driver_state := int(wifi_le32(bytes, 0))
	radio := wifi_le32(bytes, 160)
	scanning := wifi_le32(bytes, 164)
	count := int(wifi_le32(bytes, 168))
	if driver_state < 0 || driver_state > 6 || radio > 1 || scanning > 1 || count < 0
		|| count > wifi_network_max {
		return none
	}
	// QCA9377 puts the chip ID in the revision field. N1 uses the module field.
	adapter := if wifi_le32(bytes, 8) == 0x9377 {
		WifiAdapter.qca9377
	} else if bytes[40] == `N` && bytes[41] == `1` && bytes[42] == 0 {
		WifiAdapter.n1
	} else {
		WifiAdapter.bcm4378
	}
	return WifiState{
		driver_state: driver_state
		driver_error: int(i32(wifi_le32(bytes, 4)))
		adapter: adapter
		// The QCA9377's private station phase 8 can be retried while its
		// hardware is still up. A transport error replaces the station error.
		station_failed: adapter == .qca9377 && driver_state == 6 && wifi_le32(bytes, 176) == 8
			&& wifi_le32(bytes, 4) == wifi_le32(bytes, 200)
		radio_on: radio != 0
		scanning: scanning != 0
		scan_error: int(i32(wifi_le32(bytes, 172)))
		writable: writable
		count: count
	}
}

fn parse_wifi_networks(bytes []u8, mut state WifiState) bool {
	if bytes.len != wifi_networks_size || wifi_le32(bytes, 0) != 1 {
		return false
	}
	count := int(wifi_le32(bytes, 4))
	scanning := wifi_le32(bytes, 8)
	if count < 0 || count > wifi_network_max || scanning > 1 {
		return false
	}
	state.count = count
	state.scanning = scanning != 0
	state.scan_error = int(i32(wifi_le32(bytes, 12)))
	for i in 0 .. count {
		offset := 16 + i * wifi_network_entry_size
		ssid_len := int(bytes[offset])
		secure := bytes[offset + 1]
		channel := int(wifi_le16(bytes, offset + 2))
		rssi := int(i16(wifi_le16(bytes, offset + 4)))
		if ssid_len < 0 || ssid_len > 32 || secure > 1 || channel < 1 || channel > 233
			|| rssi < -127 || rssi > 0 {
			return false
		}
		mut network := WifiNetwork{
			ssid_len: ssid_len
			secure: secure != 0
			channel: channel
			rssi: rssi
		}
		for j in 0 .. 6 {
			network.bssid[j] = bytes[offset + 8 + j]
		}
		for j in 0 .. ssid_len {
			network.ssid[j] = bytes[offset + 16 + j]
		}
		state.networks[i] = network
	}
	return true
}

fn wifi_ioctl_with(mut io DeviceIO, fd int, request u64, mut buffer []u8) DeviceError {
	for _ in 0 .. wifi_retries {
		result := io.ioctl(fd, request, mut buffer)
		if result != .interrupted {
			return result
		}
	}
	return .io
}

fn open_wifi(mut io DeviceIO, writable_required bool) (int, bool, WifiResult) {
	mut writable := true
	mut fd, mut open_error := io.open(wifi_path, true)
	if fd < 0 && open_error == .permission && !writable_required {
		writable = false
		fd, open_error = io.open(wifi_path, false)
	}
	if fd < 0 {
		return -1, false, wifi_device_result(open_error)
	}
	character, stat_error := io.is_character(fd)
	if stat_error != .none || !character {
		io.close(fd)
		return -1, false, if stat_error == .none { WifiResult.invalid } else { WifiResult.io }
	}
	return fd, writable, WifiResult.ok
}

fn read_wifi_with(mut io DeviceIO, mut out WifiState) WifiResult {
	fd, writable, result := open_wifi(mut io, false)
	if result != .ok {
		return result
	}
	defer { io.close(fd) }
	return read_wifi_fd(mut io, fd, writable, mut out)
}

fn read_wifi_status(mut io DeviceIO, fd int, writable bool, mut out WifiState) WifiResult {
	mut status_storage := [wifi_status_size]u8{}
	mut status := unsafe { (&status_storage[0]).vbytes(status_storage.len) }
	status_error := wifi_ioctl_with(mut io, fd, wifi_ioctl_status, mut status)
	if status_error != .none {
		return wifi_device_result(status_error)
	}
	out = parse_wifi_status(status, writable) or { return .invalid }
	return .ok
}

fn read_wifi_fd(mut io DeviceIO, fd int, writable bool, mut out WifiState) WifiResult {
	mut next := WifiState{}
	result := read_wifi_status(mut io, fd, writable, mut next)
	if result != .ok {
		return result
	}
	mut network_storage := [wifi_networks_size]u8{}
	mut networks := unsafe { (&network_storage[0]).vbytes(network_storage.len) }
	network_error := wifi_ioctl_with(mut io, fd, wifi_ioctl_networks, mut networks)
	if network_error != .none {
		return wifi_device_result(network_error)
	}
	if !parse_wifi_networks(networks, mut next) {
		return .invalid
	}
	out = next
	return .ok
}

enum WifiAction {
	radio_off
	radio_on
	scan
}

fn wifi_action_with(mut io DeviceIO, action WifiAction) WifiResult {
	fd, _, result := open_wifi(mut io, true)
	if result != .ok {
		return result
	}
	defer { io.close(fd) }
	mut status := WifiState{}
	status_result := read_wifi_status(mut io, fd, true, mut status)
	if status_result != .ok {
		return status_result
	}
	if !status.can_control() {
		return .not_ready
	}
	match action {
		.radio_off, .radio_on {
			enabled := action == .radio_on
			if status.radio_on == enabled {
				return .ok
			}
			mut storage := [4]u8{}
			mut request := unsafe { (&storage[0]).vbytes(storage.len) }
			wifi_put32(mut request, 0, if enabled { u32(1) } else { u32(0) })
			radio_error := wifi_ioctl_with(mut io, fd, wifi_ioctl_radio, mut request)
			if radio_error != .none {
				return wifi_device_result(radio_error)
			}
		}
		.scan {
			if !status.radio_on {
				return .disabled
			}
			if status.scanning {
				return .ok
			}
			if !status.can_scan() {
				return .not_ready
			}
			mut empty := []u8{}
			scan_error := wifi_ioctl_with(mut io, fd, wifi_ioctl_scan, mut empty)
			if scan_error != .none {
				return wifi_device_result(scan_error)
			}
		}
	}
	return .ok
}

fn (s &WifiState) can_control() bool {
	return s.writable && ((s.driver_state >= 3 && s.driver_state <= 5) || s.station_failed)
}

fn (s &WifiState) can_scan() bool {
	return s.can_control() && s.radio_on && !s.scanning && s.driver_state != 4
		&& !(s.adapter == .qca9377 && s.driver_state == 5)
}

fn (s &WifiState) can_join() bool {
	return s.can_control() && s.radio_on && !s.scanning
		&& (s.driver_state == 3 || s.station_failed || (s.driver_state == 5 && s.adapter != .bcm4378))
}

fn wifi_same_ssid(a &WifiNetwork, b &WifiNetwork) bool {
	if a.ssid_len != b.ssid_len || a.secure != b.secure {
		return false
	}
	for i in 0 .. a.ssid_len {
		if a.ssid[i] != b.ssid[i] {
			return false
		}
	}
	return true
}

fn wifi_password_printable(password []u8) bool {
	for byte in password {
		if byte < 32 || byte > 126 {
			return false
		}
	}
	return true
}

// A volatile wipe also covers the join packet on compilers that remove dead stores.
struct WifiSecretByte {
mut:
	volatile value u8
}

@[noinline]
fn wifi_wipe(data &u8, length int) {
	for i in 0 .. length {
		unsafe { (&WifiSecretByte(data + i)).value = 0 }
	}
}

fn join_wifi_with(mut io DeviceIO, network &WifiNetwork, password []u8) WifiResult {
	return join_wifi_request(mut io, network, password, false)
}

fn join_wifi_request(mut io DeviceIO, network &WifiNetwork, password []u8, remember bool) WifiResult {
	if network.ssid_len < 1 || network.ssid_len > 32 || password.len > wifi_password_max
		|| (network.secure && password.len < 8) || (!network.secure && password.len != 0)
		|| !wifi_password_printable(password) {
		return .invalid
	}
	fd, _, result := open_wifi(mut io, true)
	if result != .ok {
		return result
	}
	defer { io.close(fd) }
	mut state := WifiState{}
	read_result := read_wifi_fd(mut io, fd, true, mut state)
	if read_result != .ok {
		return read_result
	}
	if !state.can_join() {
		return if !state.radio_on { WifiResult.disabled } else { WifiResult.connect_failed }
	}
	if !network.secure && state.adapter != .qca9377 {
		return .unsupported
	}
	for i in 0 .. state.count {
		if wifi_same_ssid(network, &state.networks[i]) {
			mut storage := [wifi_join_size]u8{}
			defer { wifi_wipe(&storage[0], storage.len) }
			mut request := unsafe { (&storage[0]).vbytes(storage.len) }
			wifi_put32(mut request, 0, u32(network.ssid_len))
			wifi_put32(mut request, 4, u32(password.len))
			for j in 0 .. network.ssid_len {
				request[8 + j] = network.ssid[j]
			}
			for j, byte in password {
				request[40 + j] = byte
			}
			if remember && state.adapter == .bcm4378 && desktop_wifi_ctl_available() {
				match desktop_run_wifi_ctl(c'join-request', request) {
					0 { return .ok }
					3 << 8 { return .save_failed }
					// An older wifi-ctl can still be present after a live
					// Settings update. Its unknown-command exit permits the ioctl.
					2 << 8, 127 << 8 {}
					else { return .connect_failed }
				}
			}
			join_error := wifi_ioctl_with(mut io, fd, wifi_ioctl_join, mut request)
			return match join_error {
				.none { .ok }
				.permission, .unavailable { wifi_device_result(join_error) }
				else { .connect_failed }
			}
		}
	}
	return .network_gone
}

fn join_wifi(network &WifiNetwork, password []u8) WifiResult {
	mut io := PosixDeviceIO{}
	return join_wifi_request(mut io, network, password, true)
}

fn reconnect_saved_wifi() {
	if desktop_run_wifi_ctl(c'reconnect', []) != 0 {
		eprintln('vinix-desktop: could not reconnect to the saved Wi-Fi network')
	}
}

fn read_wifi(mut out WifiState) WifiResult {
	mut io := PosixDeviceIO{}
	return read_wifi_with(mut io, mut out)
}

fn set_wifi_radio(enabled bool) WifiResult {
	mut io := PosixDeviceIO{}
	return wifi_action_with(mut io, if enabled { WifiAction.radio_on } else { WifiAction.radio_off })
}

fn scan_wifi() WifiResult {
	mut io := PosixDeviceIO{}
	return wifi_action_with(mut io, WifiAction.scan)
}
