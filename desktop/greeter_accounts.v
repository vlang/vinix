// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore

const greeter_avatar_colors = [u32(0x3f639b), 0x694f99, 0x2a746e, 0x965b49, 0x8b4b78, 0x39758a]!

struct GreeterAccount {
	name     string
	label    string
	initials string
	action   string
	color    u32
}

fn (mut state GreeterState) load_accounts(store accountcore.Store) {
	// A public snapshot is enough for the picker. The session manager checks
	// the selected name against the current account database at sign-in.
	mut db := store.load_public() or {
		unsafe { err.free() }
		return
	}
	defer { db.close() }
	state.accounts = []GreeterAccount{cap: db.users.len}
	for user in db.users {
		if !accountcore.is_person(user) { continue }
		account := greeter_account(user)
		// Transfer the owned strings into the greeter's snapshot.
		state.accounts << GreeterAccount{ ...account }
	}
	if state.accounts.len > 0 { state.select_account(0) }
}

fn greeter_account(user accountcore.User) GreeterAccount {
	mut label := user.gecos.trim_space()
	if label.len == 0 {
		unsafe { label.free() }
		label = user.name.clone()
	}
	return GreeterAccount{
		name:     user.name.clone()
		label:    label
		initials: greeter_initials(label)
		action:   'greeter.account.' + user.name
		color:    greeter_avatar_colors[int(user.uid % u32(greeter_avatar_colors.len))]
	}
}

fn greeter_initials(label string) string {
	letters := label.runes()
	defer { unsafe { letters.free() } }
	mut last_word := 0
	for i in 1 .. letters.len {
		if letters[i - 1] == ` ` && letters[i] != ` ` { last_word = i }
	}
	first := letters[0].to_upper().str()
	if last_word == 0 { return first }
	last := letters[last_word].to_upper().str()
	defer { unsafe {
		first.free()
		last.free()
	}
	 }
	return first + last
}

fn (mut state GreeterState) select_account(index int) {
	if index != state.selected {
		state.selected = index
		state.name.clear()
		if index >= 0 {
			for ch in state.accounts[index].name { state.name << ch }
		}
		state.clear_password()
		state.message = ''
	}
	state.password_focus = index >= 0
	state.display()
}
