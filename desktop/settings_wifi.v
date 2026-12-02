// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// Wi-Fi Settings pane over the bounded /dev/wlan0 ioctl interface.
module main

import sync.stdatomic
import ui2

const settings_wifi_toggle = 'settings.wifi.toggle'
const settings_wifi_scan = 'settings.wifi.scan'
const settings_wifi_refresh = 'settings.wifi.refresh'
const settings_wifi_previous = 'settings.wifi.previous'
const settings_wifi_next = 'settings.wifi.next'
const settings_wifi_join_prefix = 'settings.wifi.join.'
const settings_wifi_submit = 'settings.wifi.submit'
const settings_wifi_cancel = 'settings.wifi.cancel'
const settings_wifi_password = 'settings.wifi.password'
const settings_wifi_password_mask = '************************'
// Move one row at a time so resized panes with a different row capacity never
// skip an entry between pages.
const settings_wifi_page_size = 1

fn wifi_same_network(a &WifiNetwork, b &WifiNetwork) bool {
	return a.channel == b.channel && a.rssi == b.rssi && wifi_same_ssid(a, b)
}

fn wifi_same_state(a &WifiState, b &WifiState) bool {
	if a.driver_state != b.driver_state || a.driver_error != b.driver_error
		|| a.adapter != b.adapter || a.station_failed != b.station_failed
		|| a.radio_on != b.radio_on || a.scanning != b.scanning
		|| a.scan_error != b.scan_error || a.writable != b.writable || a.count != b.count {
		return false
	}
	for i in 0 .. a.count {
		if !wifi_same_network(&a.networks[i], &b.networks[i]) {
			return false
		}
	}
	return true
}

fn wifi_network_name(network &WifiNetwork) string {
	if network.ssid_len == 0 {
		return tr('settings.wifi.hidden_network').clone()
	}
	mut printable := [32]u8{}
	for i in 0 .. network.ssid_len {
		byte := network.ssid[i]
		printable[i] = if byte >= 32 && byte <= 126 { byte } else { `?` }
	}
	return unsafe { tos(&printable[0], network.ssid_len).clone() }
}

// The detail is three separate facts rather than a sentence, so each is worded
// by the language and the separators between them are the desktop's own.
fn wifi_network_detail(network &WifiNetwork) string {
	security := if network.secure { tr('settings.wifi.secured') } else { tr('settings.wifi.open') }
	channel := settings_fill_numbers(tr('settings.wifi.channel'), network.channel, 0, 0)
	signal := settings_fill_numbers(tr('settings.wifi.signal'), network.rssi, 0, 0)
	detail := '${security}  |  ${channel}  |  ${signal}'
	unsafe {
		channel.free()
		signal.free()
	}
	return detail
}

fn sort_wifi_networks(mut state WifiState) {
	// Strongest first makes a rescan stable and useful even when access points
	// report in a different order.
	for i in 0 .. state.count {
		for j in i + 1 .. state.count {
			if state.networks[j].rssi > state.networks[i].rssi {
				tmp := state.networks[i]
				state.networks[i] = state.networks[j]
				state.networks[j] = tmp
			}
		}
	}
}

// replace_wifi_labels makes the cached labels of the networks last read, in
// the desktop's language. The slots must hold no labels when it is called.
fn (mut a SettingsApp) replace_wifi_labels() {
	a.wifi_labels_language = desktop_language
	if a.wifi_read_result != .ok {
		return
	}
	for i in 0 .. a.wifi_state.count {
		a.wifi_names[i] = wifi_network_name(&a.wifi_state.networks[i])
		a.wifi_details[i] = wifi_network_detail(&a.wifi_state.networks[i])
		a.wifi_join_actions[i] = wifi_join_action(&a.wifi_state.networks[i])
	}
}

// An action identifies the SSID and security the driver can join. Its identity
// stays valid as signal readings change or the sorted rows move.
fn wifi_join_action(network &WifiNetwork) string {
	if network.ssid_len == 0 {
		return ''
	}
	ssid := unsafe { (&network.ssid[0]).vbytes(network.ssid_len) }
	encoded := ssid.hex()
	security := if network.secure { 'secured.' } else { 'open.' }
	id := '${settings_wifi_join_prefix}${security}${encoded}'
	unsafe { encoded.free() }
	return id
}

// free_wifi_labels releases the cached labels of the networks last read and
// clears their slots.
fn (mut a SettingsApp) free_wifi_labels() {
	if !a.wifi_initialized {
		return
	}
	for i in 0 .. a.wifi_state.count {
		unsafe {
			a.wifi_names[i].free()
			a.wifi_details[i].free()
			if a.wifi_join_actions[i].len > 0 { a.wifi_join_actions[i].free() }
		}
		a.wifi_names[i] = ''
		a.wifi_details[i] = ''
		a.wifi_join_actions[i] = ''
	}
}

fn (mut a SettingsApp) refresh_wifi() bool {
	if a.wifi_job != unsafe { nil } {
		return false
	}
	mut next := WifiState{}
	result := a.wifi_read(mut next)
	if result == .ok {
		sort_wifi_networks(mut next)
	}
	a.wifi_last_poll_ms = desktop_monotonic_ms()
	join_finished := a.wifi_join_pending && (result != .ok || next.driver_state != 4)
	if join_finished {
		a.wifi_join_pending = false
		if result == .ok && next.driver_state != 5 && next.radio_on {
			a.wifi_action_result = .connect_failed
		}
	}
	if a.wifi_initialized && result == a.wifi_read_result && wifi_same_state(&a.wifi_state, &next)
		&& a.wifi_labels_language == desktop_language {
		return join_finished
	}
	a.free_wifi_labels()
	a.wifi_initialized = true
	a.wifi_read_result = result
	a.wifi_state = next
	if a.wifi_offset >= a.wifi_state.count {
		a.wifi_offset = if a.wifi_state.count > 0 { a.wifi_state.count - 1 } else { 0 }
	}
	a.replace_wifi_labels()
	return true
}

fn (mut a SettingsApp) poll_wifi(now u64) bool {
	if a.wifi_job != unsafe { nil } {
		if !a.wifi_job.done.load() {
			return false
		}
		a.wifi_join_thread.wait()
		a.wifi_action_result = a.wifi_job.result
		unsafe { free(a.wifi_job) }
		a.wifi_job = unsafe { nil }
		a.wifi_join_pending = a.wifi_action_result == .ok
		a.refresh_wifi()
		return true
	}
	if !a.wifi_initialized || (now != ~u64(0) && (now < a.wifi_last_poll_ms
		|| now - a.wifi_last_poll_ms >= 1000)) {
		return a.refresh_wifi()
	}
	return false
}

// follow_wifi_language remakes the cached network labels when the language
// has changed since they were made. The pane draws through an immutable
// receiver, and build polls the device only once a second, so without this a
// language chosen elsewhere would leave the list in the old one until the next
// readback. It changes nothing but this application's own label cache.
fn (a &SettingsApp) follow_wifi_language() {
	if !a.wifi_initialized || a.wifi_labels_language == desktop_language {
		return
	}
	mut app := unsafe { &SettingsApp(a) }
	app.free_wifi_labels()
	app.replace_wifi_labels()
}

fn wifi_result_text(result WifiResult) string {
	return match result {
		.unavailable { tr('settings.wifi.error.unavailable') }
		.permission { tr('settings.wifi.error.permission') }
		.not_ready { tr('settings.wifi.error.not_ready') }
		.disabled { tr('settings.wifi.error.disabled') }
		.invalid { tr('settings.wifi.error.invalid') }
		.io { tr('settings.wifi.error.io') }
		.network_gone { tr('settings.wifi.join.gone') }
		.connect_failed { tr('settings.wifi.join.failed') }
		.unsupported { tr('settings.wifi.join.unsupported') }
		.save_failed { tr('settings.wifi.join.save_failed') }
		else { '' }
	}
}

fn (a &SettingsApp) wifi_status_text() string {
	if a.wifi_read_result != .ok {
		return wifi_result_text(a.wifi_read_result)
	}
	if a.wifi_job != unsafe { nil } || a.wifi_state.driver_state == 4 {
		return tr('settings.wifi.state.connecting')
	}
	if a.wifi_action_result == .connect_failed && a.wifi_state.driver_state == 6
		&& !a.wifi_state.station_failed {
		return tr('settings.wifi.list.driver_error')
	}
	if a.wifi_action_result != .ok {
		return wifi_result_text(a.wifi_action_result)
	}
	if a.wifi_state.driver_state >= 3 && !a.wifi_state.writable {
		return tr('settings.wifi.read_only')
	}
	if a.wifi_state.station_failed {
		return tr('settings.wifi.join.failed')
	}
	if a.wifi_state.scan_error != 0 {
		return settings_fill_numbers(tr('settings.wifi.scan_failed'), a.wifi_state.scan_error,
			0, 0)
	}
	return match a.wifi_state.driver_state {
		0 { tr('settings.wifi.state.hardware_off') }
		1 { tr('settings.wifi.state.detected') }
		2 { tr('settings.wifi.state.starting') }
		3 {
			if a.wifi_state.radio_on {
				tr('settings.wifi.state.on')
			} else {
				tr('settings.wifi.state.off')
			}
		}
		5 { tr('settings.wifi.state.authenticated') }
		else { settings_fill_numbers(tr('settings.wifi.state.driver_error'), a.wifi_state.driver_error,
				0, 0) }
	}
}

fn (a &SettingsApp) wifi_can_toggle() bool {
	return a.wifi_read_result == .ok && a.wifi_job == unsafe { nil } && a.wifi_state.can_control()
}

fn (a &SettingsApp) wifi_can_scan() bool {
	return a.wifi_can_toggle() && a.wifi_state.can_scan()
}

fn (a &SettingsApp) wifi_can_join() bool {
	return a.wifi_can_toggle() && a.wifi_state.can_join()
}

fn (a &SettingsApp) wifi_pane(width int, height int) []ui2.Element {
	x := settings_padding
	inner := width - 2 * settings_padding
	if inner < 300 || height < 266 {
		mut narrow := frame_elements(1)
		narrow << settings_label(tr('settings.wifi.enlarge'), x, settings_padding, if inner > 0 {
			inner
		} else {
			1
		}, body_text)
		return narrow
	}
	a.follow_wifi_language()
	mut out := frame_elements(12 + a.wifi_state.count * 4)
	out << ui2.label('', tr('settings.category.wifi'), ui2.rect(f64(x), 16, f64(inner), 28), ui2.TextStyle{
		color: body_heading
		size: 20
		bold: true
	})
	adapter := match a.wifi_state.adapter {
		.qca9377 { 'Qualcomm QCA9377' }
		.n1 { 'Apple N1' }
		.bcm4378 { tr('settings.wifi.subtitle') }
	}
	out << settings_label(adapter, x, 46, inner, body_muted)
	out << ui2.view('', ui2.rect(f64(x), 76, f64(inner), 1), ui2.BoxStyle{
		bg: body_rule
	}, [])
	if a.wifi_target_name.len > 0 {
		a.wifi_password_pane(mut out, x, inner)
		return out
	}
	out << settings_label(tr('settings.wifi.radio'), x, 92, inner - 100, body_heading)
	out << settings_button(settings_wifi_toggle, if a.wifi_state.radio_on {
		tr('settings.wifi.turn_off')
	} else {
		tr('settings.wifi.turn_on')
	}, ui2.rect(f64(x + inner - 86), 86, 86, 30), a.wifi_can_toggle())
	status := a.wifi_status_text()
	status_color := if a.wifi_read_result != .ok || a.wifi_action_result != .ok
		|| a.wifi_state.station_failed || a.wifi_state.scan_error != 0 { files_error } else { body_muted }
	out << ui2.label('', status, ui2.rect(f64(x), 121, f64(inner), 35), ui2.TextStyle{
		color: status_color
		size: 13
		lines: 2
	})
	out << settings_label(tr('settings.wifi.available'), x, 164, inner - 180, body_heading)
	out << settings_button(settings_wifi_refresh, tr('settings.wifi.refresh_button'),
		ui2.rect(f64(x + inner - 158), 158, 72, 30), a.wifi_job == unsafe { nil })
	out << settings_button(settings_wifi_scan, if a.wifi_state.scanning {
		tr('settings.wifi.scanning_button')
	} else {
		tr('settings.wifi.scan_button')
	}, ui2.rect(f64(x + inner - 80), 158, 80, 30), a.wifi_can_scan())
	if a.wifi_read_result != .ok || a.wifi_state.count == 0 {
		message := if a.wifi_read_result != .ok {
			tr('settings.wifi.list.no_device')
		} else if a.wifi_state.driver_state < 3 {
			tr('settings.wifi.list.no_firmware')
		} else if a.wifi_state.driver_state > 5 && !a.wifi_state.station_failed {
			tr('settings.wifi.list.driver_error')
		} else if a.wifi_state.scanning {
			tr('settings.wifi.list.searching')
		} else if !a.wifi_state.radio_on {
			tr('settings.wifi.list.turn_on')
		} else {
			tr('settings.wifi.list.none_found')
		}
		out << settings_label(message, x, 204, inner, body_muted)
		return out
	}
	mut row_capacity := (height - 204) / 28
	if row_capacity < 0 {
		row_capacity = 0
	}
	paged := a.wifi_state.count > row_capacity
	if paged {
		row_capacity = (height - 238) / 28
		if row_capacity < 1 {
			row_capacity = 1
		}
	}
	mut offset := a.wifi_offset
	max_offset := if a.wifi_state.count > row_capacity {
		a.wifi_state.count - row_capacity
	} else {
		0
	}
	if offset > max_offset {
		offset = max_offset
	}
	mut shown := row_capacity
	if shown > a.wifi_state.count - offset {
		shown = a.wifi_state.count - offset
	}
	for i in 0 .. shown {
		y := 202 + i * 28
		index := offset + i
		network := &a.wifi_state.networks[index]
		out << ui2.view('', ui2.rect(f64(x), f64(y), f64(inner), 1), ui2.BoxStyle{ bg: body_rule }, [])
		out << ui2.Element{
			...ui2.label('settings.wifi.network.${index}', a.wifi_names[index],
				ui2.rect(f64(x), f64(y + 1), f64(inner - 106), 14),
				ui2.TextStyle{ color: body_text, size: 13 })
			key: workflow_owned_id_key
		}
		out << ui2.Element{
			...ui2.label('settings.wifi.detail.${index}', a.wifi_details[index],
				ui2.rect(f64(x), f64(y + 15), f64(inner - 106), 13),
				ui2.TextStyle{ color: body_muted, size: 11 })
			key: workflow_owned_id_key
		}
		if network.ssid_len > 0 {
			button_frame := ui2.rect(f64(x + inner - 100), f64(y + 2), 100, 25)
			if network.secure || a.wifi_state.adapter == .qca9377 {
				out << settings_button(a.wifi_join_actions[index], tr('settings.wifi.join.button'),
					button_frame, a.wifi_can_join())
			} else {
				out << ui2.label('', tr('settings.wifi.join.unsupported_short'), button_frame,
					ui2.TextStyle{ color: body_muted, size: 11, align: .center })
			}
		}
	}
	if paged {
		footer_y := height - 30
		out << settings_button(settings_wifi_previous, tr('settings.wifi.previous_button'), ui2.rect(f64(x), f64(footer_y), 80, 28), offset > 0)
		out << settings_label(settings_fill_numbers(tr('settings.wifi.page'), offset + 1, offset + shown, a.wifi_state.count), x + 88, footer_y + 3, inner - 176, body_muted)
		out << settings_button(settings_wifi_next, tr('settings.wifi.next_button'), ui2.rect(f64(x + inner - 80), f64(footer_y), 80, 28), offset < max_offset)
	}
	return out
}

fn (mut a SettingsApp) handle_wifi(event_id string) {
	if a.wifi_target_name.len > 0 {
		match event_id {
			settings_wifi_submit { a.submit_wifi_join() }
			settings_wifi_cancel { a.clear_wifi_prompt() }
			else {}
		}
		return
	}
	if event_id.starts_with(settings_wifi_join_prefix) && a.wifi_can_join() {
		for i in 0 .. a.wifi_state.count {
			if event_id == a.wifi_join_actions[i] {
				a.begin_wifi_join(&a.wifi_state.networks[i])
				return
			}
		}
		a.wifi_action_result = .network_gone
		return
	}
	if event_id == settings_wifi_previous {
		a.wifi_offset = if a.wifi_offset > settings_wifi_page_size {
			a.wifi_offset - settings_wifi_page_size
		} else {
			0
		}
		return
	}
	if event_id == settings_wifi_next {
		if a.wifi_offset + 1 < a.wifi_state.count {
			a.wifi_offset += settings_wifi_page_size
			if a.wifi_offset >= a.wifi_state.count {
				a.wifi_offset = a.wifi_state.count - 1
			}
		}
		return
	}
	if event_id == settings_wifi_refresh {
		if a.wifi_job != unsafe { nil } { return }
		a.wifi_action_result = WifiResult.ok
		a.refresh_wifi()
		return
	}
	if event_id != settings_wifi_toggle && event_id != settings_wifi_scan {
		return
	}
	// Revalidate on the device before every write, including stale targets from
	// a frame drawn before the radio or device state changed.
	a.refresh_wifi()
	if event_id == settings_wifi_toggle {
		if !a.wifi_can_toggle() {
			return
		}
		a.wifi_action_result = a.wifi_radio(!a.wifi_state.radio_on)
	} else {
		if !a.wifi_can_scan() {
			return
		}
		a.wifi_offset = 0
		a.wifi_action_result = a.wifi_scan()
	}
	a.refresh_wifi()
}

struct WifiJoinJob {
mut:
	network  WifiNetwork
	password [wifi_password_max]u8
	length   int
	result   WifiResult
	done     stdatomic.AtomicVal[bool]
}

fn run_wifi_join(mut job WifiJoinJob, join fn (&WifiNetwork, []u8) WifiResult) {
	password := unsafe { (&job.password[0]).vbytes(job.length) }
	job.result = join(&job.network, password)
	wifi_wipe(&job.password[0], job.password.len)
	job.done.store(true)
}

fn (mut a SettingsApp) begin_wifi_join(network &WifiNetwork) {
	if network.secure {
		a.wifi_target = *network
		a.wifi_target_name = wifi_network_name(network)
		a.service_edit = false
	} else if a.wifi_state.adapter == .qca9377 {
		a.start_wifi_join(network)
	} else {
		a.wifi_action_result = .unsupported
	}
}

fn (mut a SettingsApp) clear_wifi_prompt() {
	if a.wifi_target_name.len == 0 { return }
	wifi_wipe(&a.wifi_password[0], a.wifi_password.len)
	a.wifi_password_len = 0
	a.wifi_select_all = false
	unsafe { a.wifi_target_name.free() }
	a.wifi_target_name = ''
}

fn (mut a SettingsApp) submit_wifi_join() {
	if a.wifi_password_len < 8 || !a.wifi_can_join() { return }
	a.start_wifi_join(&a.wifi_target)
}

fn (mut a SettingsApp) start_wifi_join(network &WifiNetwork) {
	mut job := &WifiJoinJob{
		network: *network
		length: a.wifi_password_len
	}
	for i in 0 .. job.length {
		job.password[i] = a.wifi_password[i]
	}
	a.clear_wifi_prompt()
	a.wifi_action_result = .ok
	a.wifi_job = job
	// The ioctl may wait for firmware commands before authentication starts.
	a.wifi_join_thread = spawn run_wifi_join(mut job, a.wifi_join)
}

fn (mut a SettingsApp) wifi_password_key(input string) bool {
	if a.wifi_target_name.len == 0 { return false }
	mut at := 0
	for at < input.len {
		byte := input[at]
		at++
		match byte {
			0x06 {
				a.clear_wifi_prompt()
				a.key_input(unsafe { tos(&input.str[at - 1], input.len - at + 1) })
				return true
			}
			0x1b {
				if at < input.len && input[at] in [`[`, `O`] {
					// Ignore navigation keys sent as terminal escape sequences.
					at++
					for at < input.len {
						end := input[at]
						at++
						if end >= 0x40 && end <= 0x7e { break }
					}
					continue
				}
				a.clear_wifi_prompt()
				return true
			}
			`\r`, `\n` {
				a.submit_wifi_join()
				return true
			}
			0x01 { a.wifi_select_all = true }
			0x08, 0x7f {
				length := if a.wifi_select_all { 0 } else if a.wifi_password_len > 0 {
					a.wifi_password_len - 1
				} else { 0 }
				if length < a.wifi_password_len {
					wifi_wipe(&a.wifi_password[length], a.wifi_password_len - length)
				}
				a.wifi_password_len = length
				a.wifi_select_all = false
			}
			else {
				if byte >= 32 && byte <= 126 {
					a.wifi_password_input(unsafe { tos(&input.str[at - 1], 1) })
				}
			}
		}
	}
	return true
}

fn (mut a SettingsApp) wifi_password_input(input string) {
	if input.len == 0 { return }
	start := if a.wifi_select_all { 0 } else { a.wifi_password_len }
	if input.len > wifi_password_max - start
		|| !wifi_password_printable(unsafe { input.str.vbytes(input.len) }) {
		return
	}
	if a.wifi_select_all {
		wifi_wipe(&a.wifi_password[0], a.wifi_password_len)
		a.wifi_select_all = false
	}
	for i, byte in input {
		a.wifi_password[start + i] = byte
	}
	a.wifi_password_len = start + input.len
}

fn (a &SettingsApp) wifi_password_pane(mut out []ui2.Element, x int, inner int) {
	out << ui2.label('', a.wifi_target_name, ui2.rect(f64(x), 91, f64(inner), 24),
		ui2.TextStyle{ color: body_heading, size: 16, bold: true })
	prompt := tr('settings.wifi.join.password')
	mask_len := if a.wifi_password_len < settings_wifi_password_mask.len {
		a.wifi_password_len
	} else {
		settings_wifi_password_mask.len
	}
	mask := unsafe { tos(settings_wifi_password_mask.str, mask_len) }
	field := ui2.text_field(settings_wifi_password, prompt, if mask_len > 0 { mask } else { prompt },
		ui2.rect(f64(x), 122, f64(inner), 36), ui2.BoxStyle{
			bg: body_panel
			radius: 5
			border_color: app_accent
			border_top: 1
			border_bottom: 1
			border_left: 1
			border_right: 1
		}, ui2.TextStyle{ color: if mask_len > 0 { body_text } else { body_muted }, size: 13 },
		ui2.keyboard_default)
	out << ui2.Element{ ...field, focused: true, accessibility_label: prompt }
	out << ui2.label('', if a.wifi_can_join() { tr('settings.wifi.join.password_hint') }
		else { tr('settings.wifi.join.unavailable') }, ui2.rect(f64(x), 163, f64(inner), 40),
		ui2.TextStyle{ color: body_muted, size: 13, lines: 2 })
	out << settings_button(settings_wifi_cancel, tr('settings.wifi.join.cancel'), ui2.rect(f64(x), 208, 100, 30), true)
	out << control_button(settings_wifi_submit, tr('settings.wifi.join.button'), ui2.rect(f64(x + inner - 100), 208, 100, 30), .primary, a.wifi_can_join() && a.wifi_password_len >= 8)
}
