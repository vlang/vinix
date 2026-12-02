// SPDX-License-Identifier: GPL-2.0-or-later
// An exclusive, unprivileged client of the root session manager. Account lookup,
// password checking and session selection remain entirely with the manager.
module main

import accountcore
import authproto
import loginchannel

const action_greeter_name = 'greeter.name'
const action_greeter_password = 'greeter.password'
const action_greeter_login = 'greeter.login'
const action_greeter_manual = 'greeter.manual'
const action_greeter_accounts = 'greeter.accounts'
const action_greeter_previous = 'greeter.previous'
const action_greeter_next = 'greeter.next'

struct GreeterState {
mut:
	accounts []GreeterAccount
	selected int = -1
	name []u8
	password []u8
	name_display []u8
	mask []u8
	password_focus bool
	busy bool
	accepted bool
	failed bool
	deadline i64
	retry_at i64
	message string
}

fn new_greeter_state() GreeterState {
	mut state := GreeterState{
		name: []u8{cap: loginchannel.max_name}
		password: []u8{cap: loginchannel.max_password}
		name_display: []u8{cap: loginchannel.max_name + 1}
		mask: []u8{cap: loginchannel.max_password + 1}
	}
	unsafe {
		state.name.flags |= .noslices
		state.password.flags |= .noslices
		state.name_display.flags |= .noslices
		state.mask.flags |= .noslices
	}
	state.display()
	return state
}

fn (mut state GreeterState) close() {
	for account in state.accounts {
		unsafe { account.name.free(); account.label.free(); account.initials.free(); account.action.free() }
	}
	unsafe { state.accounts.free() }
	wipe_login_input(unsafe { tos(state.password.data, state.password.len) })
	registration_zero_and_free(mut state.name)
	registration_zero_and_free(mut state.password)
	registration_zero_and_free(mut state.name_display)
	registration_zero_and_free(mut state.mask)
}

fn (mut state GreeterState) clear_password() {
	// Wipe the whole live secret before reducing its length. Backspace also
	// erases its removed byte; no discarded characters remain in the buffer.
	wipe_login_input(unsafe { tos(state.password.data, state.password.len) })
	state.password.clear()
	state.display()
}

fn (mut state GreeterState) display() {
	state.name_display.clear()
	state.name_display << state.name
	state.mask.clear()
	for _ in 0 .. state.password.len { state.mask << `*` }
	if !state.busy && !state.accepted && !state.failed {
		if state.password_focus && state.mask.len > 0 { state.mask << `|` }
		if !state.password_focus && state.selected < 0 && state.name_display.len > 0 {
			state.name_display << `|`
		}
	}
}

fn (state &GreeterState) input_enabled(now i64) bool {
	return !state.busy && !state.accepted && !state.failed && now >= state.retry_at
}

fn (mut state GreeterState) submit(now i64) {
	if !state.input_enabled(now) { return }
	if state.name.len == 0 || state.password.len == 0 {
		state.message = if state.selected >= 0 { 'Enter your password.' } else { 'Enter your login name and password.' }
		return
	}
	// login() wipes the borrowed password on success and every refusal. Never
	// convert this buffer to a V string, log it or put it in an argv/environment.
	loginchannel.login(state.name, state.password) or {
		unsafe { err.free() }
		state.clear_password()
		state.message = 'Sign-in is unavailable. Please try again.'
		state.failed = true
		return
	}
	state.clear_password()
	state.busy = true
	state.deadline = now + 180_000
	state.message = 'Signing in…'
	state.display()
}

fn (mut state GreeterState) answer(answer authproto.Frame, now i64) {
	state.busy = false
	state.clear_password()
	match answer.code {
		authproto.status_ok {
			if answer.fields.len != 0 {
				state.failed = true
				state.message = 'Sign-in is unavailable. Please try again.'
			} else {
				state.accepted = true
				state.message = 'Starting your session…'
			}
		}
		authproto.status_wait {
			mut seconds := 0
			if answer.fields.len == 1 && answer.fields[0].len > 0 && answer.fields[0].len <= 4 {
				for ch in answer.fields[0] {
					if ch < `0` || ch > `9` { seconds = 0; break }
					seconds = seconds * 10 + int(ch - `0`)
				}
			}
			if seconds < 1 || seconds > 3600 {
				state.failed = true
				state.message = 'Sign-in is unavailable. Please try again.'
			} else {
				state.retry_at = now + i64(seconds) * 1000
				state.message = 'Too many attempts. Please wait before trying again.'
			}
		}
		authproto.status_denied {
			state.message = 'Login incorrect. Please try again.'
		}
		else {
			// Service diagnostics are never rendered as markup or disclosed to
			// another account at the login screen.
			state.message = 'Sign-in is unavailable. Please try again.'
		}
	}
	state.password_focus = true
	state.display()
}

fn (mut state GreeterState) tick(now i64) bool {
	if state.retry_at != 0 && now >= state.retry_at {
		state.retry_at = 0
		state.message = ''
		return true
	}
	if !state.busy { return false }
	if loginchannel.ready() {
		mut answer := loginchannel.reply() or {
			unsafe { err.free() }
			state.busy = false
			state.failed = true
			state.message = 'Sign-in is unavailable. Please try again.'
			state.display()
			return true
		}
		defer { answer.close() }
		state.answer(answer, now)
		return true
	}
	if now >= state.deadline {
		state.busy = false
		state.failed = true
		state.message = 'Sign-in timed out. Please try again.'
		state.display()
		return true
	}
	return false
}

fn (mut state GreeterState) key_input(keys string, now i64) {
	if !state.input_enabled(now) { return }
	for i := 0; i < keys.len; i++ {
		ch := keys[i]
		match ch {
			0x1b {
				if state.selected >= 0 && i + 2 < keys.len && keys[i + 1] == `[`
					&& keys[i + 2] in [u8(`C`), `D`]! {
					step := if keys[i + 2] == `C` { 1 } else { -1 }
					next := state.selected + step
					if next >= 0 && next < state.accounts.len { state.select_account(next) }
					i += 2
					continue
				}
				if state.selected < 0 && state.accounts.len > 0 && i + 1 == keys.len {
					state.select_account(0)
				} else {
					state.clear_password()
				}
				return
			}
			9 { state.password_focus = !state.password_focus }
			8, 127 {
				if state.password_focus && state.password.len > 0 {
					state.password[state.password.len - 1] = 0
					state.password.delete_last()
				} else if !state.password_focus && state.selected < 0 && state.name.len > 0 {
					state.name.delete_last()
				}
			}
			`\n`, `\r` {
				if state.password_focus { state.submit(now); return }
				if state.selected >= 0 { state.select_account(-1); continue }
				state.password_focus = true
			}
			else {
				if ch >= 0x20 && ch < 0x7f {
					if state.password_focus && state.password.len < loginchannel.max_password { state.password << ch }
					else if !state.password_focus && state.selected < 0 && state.name.len < loginchannel.max_name { state.name << ch }
				}
			}
		}
		state.message = ''
		state.display()
	}
}

fn (mut state GreeterState) action(action string, now i64, slots int) {
	if !state.input_enabled(now) { return }
	match action {
		action_greeter_name {
			if state.selected < 0 { state.password_focus = false; state.display() }
		}
		action_greeter_password { state.password_focus = true; state.display() }
		action_greeter_login { state.submit(now) }
		action_greeter_manual { state.select_account(-1) }
		action_greeter_accounts {
			if state.accounts.len > 0 { state.select_account(0) }
		}
		action_greeter_previous, action_greeter_next {
			if state.selected < 0 { return }
			start := state.selected / slots * slots
			next := if action == action_greeter_previous { start - 1 } else { start + slots }
			if next >= 0 && next < state.accounts.len { state.select_account(next) }
		}
		else {
			for i, account in state.accounts {
				if action == account.action { state.select_account(i); break }
			}
		}
	}
}

fn (mut d Desktop) run_greeter(mut fb Framebuffer, mut pointer PointerDevice, mut keyboard Keyboard, frame_interval i64) {
	mut state := new_greeter_state()
	defer { state.close() }
	state.load_accounts(accountcore.Store{})
	mut dirty := true
	for {
		if !dirty { desktop_wait_for_input(pointer.fd, keyboard.fd, 100) }
		now := monotonic_millis()
		if d.refresh_display_outputs(mut fb, fb.identity.str(), now) { dirty = true }
		if state.tick(now) { dirty = true }
		if desktop_pending_power_action() != .keep_running { return }
		if packet := pointer.poll() {
			d.pointer_present = true
			if packet.max_x > 0 && packet.max_y > 0 {
				d.pointer_x = int(i64(packet.x) * i64(d.canvas.width - 1) / i64(packet.max_x))
				d.pointer_y = int(i64(packet.y) * i64(d.canvas.height - 1) / i64(packet.max_y))
			} else {
				d.pointer_x = terminal_clamp(d.pointer_x + packet.x, 0, d.canvas.width - 1)
				d.pointer_y = terminal_clamp(d.pointer_y + packet.y, 0, d.canvas.height - 1)
			}
			d.buttons = packet.buttons
			d.set_hover(d.hit_action(d.pointer_x, d.pointer_y))
			if packet.pressed & button_left != 0 {
				state.action(d.hover, now, greeter_layout(d.canvas.width, d.canvas.height).slots)
			}
			dirty = true
		}
		keys := keyboard.poll_secret_text()
		if keys.len > 0 {
			state.key_input(keys, now)
			// Keyboard polling owns this buffer; erase the input copy as soon
			// as the exclusive screen has consumed it.
			wipe_login_input(keys)
			unsafe { keys.free() }
			dirty = true
		}
		if !dirty { continue }
		started := monotonic_millis()
		begin_frame_elements()
		tree := state.element(d)
		d.render(tree)
		fb.present(&d.canvas, desktop_current_scale())
		free_tree(tree)
		dirty = false
		if state.failed { desktop_sleep_ms(1500); return }
		sleep_to_next_frame(started, frame_interval)
	}
}
