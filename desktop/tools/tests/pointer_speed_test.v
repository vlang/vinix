// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// Pointer speed: what is saved, what crosses the application wire, what is
// asked of /dev/pointer, and Settings' Mouse & trackpad pane, against a kernel
// these tests stand in for.
@[has_globals]
module main

import ui2

__global (
	pointer_test_kernel  int
	pointer_test_present bool
	pointer_test_refuse  bool
	pointer_test_writes  []int
	pointer_test_opens   int
	pointer_test_closes  int
)

const pointer_pane_action = '${settings_action_category}${settings_categories.index(SettingsCategory.pointer)}'

fn pointer_test_reset(speed int) {
	pointer_test_kernel = speed
	pointer_test_present = true
	pointer_test_refuse = false
	pointer_test_writes = []int{}
	pointer_test_opens = 0
	pointer_test_closes = 0
}

fn pointer_test_open(path string) int {
	assert path == '/dev/pointer'
	if !pointer_test_present {
		return -1
	}
	pointer_test_opens++
	return 7
}

// The kernel answers as dev.pointerdev does: the speed for a get, and 0 or -1
// for a set, taking only what it accepts.
fn pointer_test_ioctl(fd int, request u64, argument voidptr) int {
	assert fd == 7
	if request == pointer_ioctl_get_speed {
		return pointer_test_kernel
	}
	if request == pointer_ioctl_set_speed {
		percent := int(uint(argument))
		pointer_test_writes << percent
		if pointer_test_refuse || percent < 25 || percent > 400 {
			return -1
		}
		pointer_test_kernel = percent
		return 0
	}
	return -1
}

fn pointer_test_close(fd int) int {
	assert fd == 7
	pointer_test_closes++
	return 0
}

fn pointer_test_io() PointerSpeedIO {
	return PointerSpeedIO{
		open:  pointer_test_open
		ioctl: pointer_test_ioctl
		close: pointer_test_close
	}
}

fn pointer_test_read() ?int {
	return read_pointer_speed_with(pointer_test_io())
}

fn pointer_test_set(percent int) bool {
	return set_pointer_speed_with(pointer_test_io(), percent)
}

fn pointer_test_find(root ui2.Element, id string) ?ui2.Element {
	if root.id == id {
		return root
	}
	for child in root.children {
		if found := pointer_test_find(child, id) {
			return found
		}
	}
	return none
}

fn pointer_test_has_text(root ui2.Element, text string) bool {
	if root.text == text {
		return true
	}
	for child in root.children {
		if pointer_test_has_text(child, text) {
			return true
		}
	}
	return false
}

fn pointer_test_build(mut app SettingsApp) ui2.Element {
	return app.build(ui2.rect(0, 0, 620, 376)) or { panic(err) }
}

fn pointer_test_open_pane(mut app SettingsApp) {
	app.pointer_read = pointer_test_read
	app.pointer_set = pointer_test_set
	app.handle(pointer_pane_action) or { panic(err) }
}

fn test_pointer_speed_defaults_and_is_saved() {
	assert Settings{}.pointer_speed == 100
	assert pointer_speed_offered(100) && pointer_speed_offered(50) && pointer_speed_offered(400)
	assert !pointer_speed_offered(0) && !pointer_speed_offered(99) && !pointer_speed_offered(500)
	for speed in pointer_speed_choices {
		p := DesktopPreferences{
			settings: Settings{
				pointer_speed: speed
			}
		}
		record := desktop_encode_preferences(p)?
		assert record.ends_with('pointer_speed=${speed}\nrenderer=auto\n')
		assert desktop_parse_preferences(record)? == p
	}
	// A record from before the speed was saved keeps the default.
	assert desktop_parse_preferences('version=1\ntheme=macos\n')?.settings.pointer_speed == 100
	// A speed Settings does not offer is not rounded to one it does.
	for bad in ['version=1\npointer_speed=99', 'version=1\npointer_speed=0',
		'version=1\npointer_speed=', 'version=1\npointer_speed=-1', 'version=1\npointer_speed=fast',
		'version=1\npointer_speed=100\npointer_speed=200'] {
		if _ := desktop_parse_preferences(bad) {
			assert false, bad
		}
	}
}

fn test_pointer_speed_shares_the_power_profile_wire_field() {
	for profile in power_profiles {
		for speed in pointer_speed_choices {
			state := AppWireState{
				settings:        Settings{
					power_profile: profile
					pointer_speed: speed
				}
				requested_scale: desktop_scale_100
			}
			mut encoded := []u8{}
			wire_put_state(mut encoded, state)
			mut reader := WireReader{
				data: encoded
			}
			decoded := wire_take_state(mut reader) or { panic(err) }
			assert reader.index == encoded.len
			assert decoded.settings.power_profile == profile
			assert decoded.settings.pointer_speed == speed
		}
	}
	// What a peer built before the speed sends is the profile alone, and still
	// reads as that profile; the speed it did not say is the default.
	assert wire_power_valid(int(PowerProfile.power_saver))
	assert wire_power_valid(int(PowerProfile.balanced) | (150 << 8))
	assert !wire_power_valid(4) && !wire_power_valid(-1) && !wire_power_valid(99 << 8)
}

fn test_pointer_speed_is_kept_from_peers_that_cannot_read_it() {
	state := AppWireState{
		settings:        Settings{
			power_profile: .balanced
			pointer_speed: 200
		}
		requested_scale: desktop_scale_100
	}
	assert app_state_for_peer(state, app_features, app_extended) == state
	assert app_state_from_peer(state, app_features, app_extended, Settings{}) == state
	old := app_extended & ~app_extended_pointer_speed
	told := app_state_for_peer(state, app_features, old)
	// The profile field carries nothing an older peer would reject.
	assert wire_power(told.settings) == int(PowerProfile.balanced)
	assert told.settings.power_profile == .balanced
	// Its answer, which says nothing about the speed, does not undo it.
	answered := app_state_from_peer(AppWireState{
		...told
		settings: Settings{
			...told.settings
			pointer_speed: 100
		}
	}, app_features, old, state.settings)
	assert answered.settings.pointer_speed == 200
}

fn test_pointer_client_reads_sets_and_closes() {
	pointer_test_reset(100)
	assert read_pointer_speed_with(pointer_test_io())? == 100
	assert set_pointer_speed_with(pointer_test_io(), 300)
	assert pointer_test_kernel == 300
	// Only an offered speed is sent.
	assert !set_pointer_speed_with(pointer_test_io(), 99)
	assert pointer_test_writes == [300]
	assert pointer_test_opens == pointer_test_closes
	// A kernel that has no speed, or no /dev/pointer, says so.
	pointer_test_kernel = -1
	if _ := read_pointer_speed_with(pointer_test_io()) {
		assert false
	}
	pointer_test_present = false
	if _ := read_pointer_speed_with(pointer_test_io()) {
		assert false
	}
	assert !set_pointer_speed_with(pointer_test_io(), 200)
}

fn test_desktop_puts_the_saved_speed_back_only_when_it_differs() {
	pointer_test_reset(100)
	apply_pointer_speed_with(pointer_test_io(), &Settings{})
	assert pointer_test_writes.len == 0
	apply_pointer_speed_with(pointer_test_io(), &Settings{ pointer_speed: 150 })
	assert pointer_test_writes == [150] && pointer_test_kernel == 150
	pointer_test_present = false
	apply_pointer_speed_with(pointer_test_io(), &Settings{ pointer_speed: 200 })
	assert pointer_test_writes == [150]
}

fn test_pointer_pane_sets_the_kernel_and_the_desktop() {
	pointer_test_reset(100)
	mut desktop := Desktop{}
	mut app := &SettingsApp{
		desktop: &desktop
	}
	pointer_test_open_pane(mut app)
	assert app.category == .pointer
	assert app.pointer_known && app.pointer_speed == 100
	root := pointer_test_build(mut app)
	assert pointer_test_has_text(root, tr('settings.pointer.speed'))
	for index, action in settings_pointer_speed_actions {
		choice := pointer_test_find(root, action) or { panic('missing ${action}') }
		assert choice.enabled
		assert choice.checked == (pointer_speed_choices[index] == 100)
		assert choice.text == settings_pointer_speed_labels[index]
	}
	app.handle(settings_pointer_speed_actions[4]) or { panic(err) }
	assert pointer_test_writes == [200]
	assert pointer_test_kernel == 200 && app.pointer_speed == 200
	assert desktop.settings.pointer_speed == 200
	after := pointer_test_build(mut app)
	chosen := pointer_test_find(after, settings_pointer_speed_actions[4]) or { panic('missing') }
	assert chosen.checked
}

fn test_pointer_pane_keeps_what_the_kernel_refused() {
	pointer_test_reset(150)
	mut desktop := Desktop{}
	desktop.settings.pointer_speed = 150
	mut app := &SettingsApp{
		desktop: &desktop
	}
	pointer_test_open_pane(mut app)
	pointer_test_refuse = true
	app.handle(settings_pointer_speed_actions[0]) or { panic(err) }
	assert pointer_test_writes == [50]
	assert app.pointer_failed && app.pointer_speed == 150
	assert desktop.settings.pointer_speed == 150
	assert pointer_test_has_text(pointer_test_build(mut app), tr('settings.pointer.failed'))
}

fn test_pointer_pane_without_a_kernel_speed_offers_nothing() {
	pointer_test_reset(100)
	pointer_test_present = false
	mut desktop := Desktop{}
	mut app := &SettingsApp{
		desktop: &desktop
	}
	pointer_test_open_pane(mut app)
	assert !app.pointer_known
	root := pointer_test_build(mut app)
	assert pointer_test_has_text(root, tr('settings.pointer.unavailable'))
	for action in settings_pointer_speed_actions {
		choice := pointer_test_find(root, action) or { panic('missing ${action}') }
		assert !choice.enabled && !choice.checked
	}
	app.handle(settings_pointer_speed_actions[6]) or { panic(err) }
	assert pointer_test_writes.len == 0 && desktop.settings.pointer_speed == 100
}

fn test_pointer_pane_under_an_older_desktop_changes_nothing() {
	pointer_test_reset(100)
	saved := app_compositor_extended
	defer {
		app_compositor_extended = saved
	}
	app_compositor_extended = app_extended & ~app_extended_pointer_speed
	mut desktop := Desktop{}
	mut app := &SettingsApp{
		desktop: &desktop
	}
	pointer_test_open_pane(mut app)
	assert pointer_test_has_text(pointer_test_build(mut app), tr('settings.pointer.restart'))
	app.handle(settings_pointer_speed_actions[5]) or { panic(err) }
	assert pointer_test_writes.len == 0
}

fn test_pointer_speed_is_found_by_search() {
	mut found := false
	for entry in settings_search_entries {
		if entry.category == .pointer && entry.title == 'settings.pointer.speed' {
			found = true
		}
	}
	assert found
	assert settings_search_entries.len <= settings_search_capacity
	assert settings_sidebar_categories.index(SettingsCategory.pointer) == settings_sidebar_categories.index(SettingsCategory.keyboard) + 1
	assert settings_category_actions.len == settings_categories.len
}
