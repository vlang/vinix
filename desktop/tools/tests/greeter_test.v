// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import authproto
import loginchannel
import os
import ui2

fn test_greeter_keeps_bounded_password_out_of_display_and_erases_removed_bytes() {
	mut state := new_greeter_state()
	defer { state.close() }
	state.key_input('person\tprivate phrase', 0)
	assert state.name.bytestr() == 'person'
	assert state.password.bytestr() == 'private phrase'
	assert state.mask.bytestr() == '**************|'
	assert state.password.cap == loginchannel.max_password
	storage := state.password.data
	state.key_input('\x7f', 0)
	assert state.password.len == 13
	assert unsafe { (&u8(storage))[13] } == 0
	state.clear_password()
	assert state.password.len == 0
	for i in 0 .. 14 { assert unsafe { (&u8(storage))[i] } == 0 }
	state.key_input('x'.repeat(200), 0)
	assert state.password.len == loginchannel.max_password && state.password.data == storage
	state.key_input('\x1brest must be discarded', 0)
	assert state.password.len == 0
}

fn test_greeter_authentication_status_is_bounded_and_does_not_echo_service_fields() {
	mut state := new_greeter_state()
	defer { state.close() }
	mut denied := authproto.text_frame(authproto.status_denied, 'PRIVATE SERVICE DIAGNOSTIC')
	state.answer(denied, 100)
	denied.close()
	assert state.message == 'Login incorrect. Please try again.'
	mut waiting := authproto.text_frame(authproto.status_wait, '30')
	state.answer(waiting, 100)
	waiting.close()
	assert state.retry_at == 30_100
	state.key_input('ignored secret', 200)
	assert state.password.len == 0
	assert state.tick(30_100) && state.retry_at == 0
	for text in ['', '0', '3601', '1x', '99999', '-1'] {
		mut malformed := authproto.text_frame(authproto.status_wait, text)
		state.answer(malformed, 100)
		malformed.close()
		assert state.failed && !state.accepted
		state.failed = false
	}
	mut malformed_ok := authproto.text_frame(authproto.status_ok, 'unexpected identity')
	state.answer(malformed_ok, 100)
	malformed_ok.close()
	assert state.failed && !state.accepted
}

fn test_greeter_scenes_contain_only_masked_secret_and_fit_small_displays() {
	mut state := new_greeter_state()
	defer { state.close() }
	state.key_input('person\tDO-NOT-RENDER', 0)
	for size in [[320, 240], [640, 480], [1024, 768]] {
		desktop := Desktop{ canvas: Canvas{width: size[0], height: size[1], scale: 1} }
		begin_frame_elements()
		tree := state.element(&desktop)
		assert_greeter_tree(tree, f64(size[0]), f64(size[1]))
		free_tree(tree)
	}
}

fn greeter_test_accounts() !GreeterState {
	path := os.join_path(os.temp_dir(), 'vinix-greeter-accounts-${os.getpid()}')
	os.mkdir(path, mode: 0o700)!
	defer { os.rmdir_all(path) or {} }
	mut passwd := 'root:x:0:0:root:/root:/bin/sh\ngreeter:x:101:101::/run/vinix/greeter:/bin/sh\n'
	passwd += 'alice:x:1000:100:Алиса Волкова:/home/alice:/bin/sh\n'
	passwd += 'sam:x:1001:100::/home/sam:/bin/sh\n'
	for i in 2 .. 7 {
		passwd += 'user${i}:x:${1000 + i}:100:Person ${i}:/home/user${i}:/bin/sh\n'
	}
	os.write_file(path + '/passwd', passwd)!
	os.write_file(path + '/group', 'root:x:0:\ngreeter:x:101:\nusers:x:100:\n')!
	mut state := new_greeter_state()
	state.load_accounts(accountcore.Store{ etc: path, owned: false })
	return state
}

fn test_greeter_loads_public_accounts_and_clears_password_when_switching() ! {
	mut state := greeter_test_accounts()!
	defer { state.close() }
	assert state.accounts.len == 7
	assert state.accounts[0].label == 'Алиса Волкова'
	assert state.accounts[0].initials == 'АВ'
	assert state.accounts[1].label == 'sam'
	assert state.accounts[1].initials == 'S'
	assert state.name.bytestr() == 'alice' && state.password_focus
	state.key_input('private', 0)
	state.key_input('\x1b[Cnew', 0)
	assert state.selected == 1 && state.name.bytestr() == 'sam'
	assert state.password.bytestr() == 'new'
	assert unsafe { (&u8(state.password.data))[3] } == 0
	state.action(action_greeter_next, 0, 2)
	assert state.selected == 2 && state.password.len == 0
	state.action(action_greeter_previous, 0, 2)
	assert state.selected == 1
	state.key_input('\t\rtyped\tprivate', 0)
	assert state.selected == -1 && state.name.bytestr() == 'typed'
	state.key_input('\x1b', 0)
	assert state.selected == 0 && state.name.bytestr() == 'alice' && state.password.len == 0
}

fn test_greeter_picker_renders_and_pages_on_small_displays() ! {
	mut state := greeter_test_accounts()!
	defer { state.close() }
	for size in [[320, 200], [320, 240], [640, 320], [1024, 768]] {
		mut d := Desktop{
			canvas: new_canvas(size[0], size[1])
			fonts: load_fonts()
		}
		defer {
			d.clear_hit_targets()
			free_fonts(mut d.fonts)
			unsafe { free(d.canvas.pixels); d.targets.free() }
		}
		begin_frame_elements()
		tree := state.element(&d)
		defer { free_tree(tree) }
		assert_greeter_tree(tree, f64(size[0]), f64(size[1]))
		panel := tree.children[0]
		tile := panel.children[1]
		assert tile.id == state.accounts[0].action
		assert tile.children[0].id == 'greeter.avatar'
		assert tile.children[1].text == 'Алиса Волкова'
		assert tile.children[2].text == 'alice'
		d.render(tree)
		assert d.canvas.logical_pixel(100, 0) == greeter_backdrop_top
		assert d.hit_action(int(panel.frame.x + tile.frame.x) + 5,
			int(panel.frame.y + tile.frame.y) + 5) == state.accounts[0].action
		assert panel.children.any(it.id == action_greeter_next)
		password := panel.children.filter(it.id == action_greeter_password)[0]
		assert tile.frame.y + tile.frame.height <= password.frame.y
	}
}

fn test_greeter_uses_neutral_progress_and_reserves_error_color_for_failures() {
	mut state := new_greeter_state()
	defer { state.close() }
	desktop := Desktop{ canvas: Canvas{ width: 640, height: 480 } }
	state.busy = true
	state.message = 'Signing in…'
	begin_frame_elements()
	in_progress := state.element(&desktop)
	assert in_progress.children[0].children.any(it.text == 'Signing in…' && it.text_style.color == greeter_muted)
	assert in_progress.children[0].children.any(it.id == action_greeter_login && !it.enabled)
	free_tree(in_progress)
	mut denied := authproto.text_frame(authproto.status_denied)
	state.answer(denied, 0)
	denied.close()
	begin_frame_elements()
	refusal := state.element(&desktop)
	assert refusal.children[0].children.any(it.text == 'Login incorrect. Please try again.' && it.text_style.color == greeter_error)
	free_tree(refusal)
}

fn assert_greeter_tree(tree ui2.Element, width f64, height f64) {
	assert !tree.text.contains('DO-NOT-RENDER')
	assert tree.frame.x >= 0 && tree.frame.y >= 0
	if tree.id == 'greeter.window' {
		assert tree.frame.x + tree.frame.width <= width && tree.frame.y + tree.frame.height <= height
		for child in tree.children {
			assert child.frame.x + child.frame.width <= tree.frame.width
			assert child.frame.y + child.frame.height <= tree.frame.height
		}
	}
	for child in tree.children { assert_greeter_tree(child, width, height) }
}
