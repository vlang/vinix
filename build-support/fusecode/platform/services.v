// SPDX-License-Identifier: MIT
module main

import os
import gg
import sokol.sapp
import ui2

#include <sys/resource.h>

fn C.getrlimit(i32, &C.rlimit) i32
fn C.setrlimit(i32, &C.rlimit) i32

fn vinix_string(text &char) string {
	return if text == unsafe { nil } { '' } else { unsafe { cstring_to_vstring(text) } }
}

@[export: 'fc_strdup']
fn vinix_duplicate_text(text &char) &char {
	return C.strdup(text)
}

fn vinix_dialog_text(dialog VinixDialog) &char {
	result := vinix_dialog_run(dialog) or { return unsafe { nil } }
	return C.strdup(result.str)
}

@[export: 'fc_alert']
fn vinix_alert(title &char, detail &char) {
	_ := vinix_dialog_run(VinixDialog{
		title: vinix_string(title)
		detail: vinix_string(detail)
		cancel: ''
	})
}

@[export: 'fc_confirm']
fn vinix_confirm(title &char, detail &char) int {
	return vinix_confirm_action(title, detail, c'Continue', c'Cancel')
}

@[export: 'fc_confirm_delete']
fn vinix_confirm_delete(title &char, detail &char) int {
	return vinix_confirm_action(title, detail, c'Delete', c'Cancel')
}

@[export: 'fc_confirm_multiline']
fn vinix_confirm_action(title &char, detail &char, action &char, cancel &char) int {
	_ := vinix_dialog_run(VinixDialog{
		title: vinix_string(title)
		detail: vinix_string(detail)
		action: vinix_string(action)
		cancel: vinix_string(cancel)
	}) or { return 0 }
	return 1
}

@[export: 'fc_prompt_with_action']
fn vinix_prompt(title &char, detail &char, initial &char, action &char, cancel &char, secure int) &char {
	return vinix_dialog_text(VinixDialog{
		kind: 'text'
		title: vinix_string(title)
		detail: vinix_string(detail)
		initial: vinix_string(initial)
		action: vinix_string(action)
		cancel: vinix_string(cancel)
		secure: secure != 0
	})
}

@[export: 'fc_choose']
fn vinix_choose(title &char, choices &&char, count int, _ &char, _ &char, cancel &char) int {
	mut options := []string{cap: count}
	for i in 0 .. count {
		options << vinix_string(unsafe { choices[i] })
	}
	answer := vinix_dialog_run(VinixDialog{
		title: vinix_string(title)
		options: options
		cancel: vinix_string(cancel)
	}) or { return -1 }
	return answer.int()
}

fn vinix_choose_path(title string, label string, initial string) ?string {
	path := vinix_dialog_run(VinixDialog{
		kind: 'text'
		title: title
		detail: label
		initial: initial
	}) or { return none }
	if path.trim_space() == '' { return none }
	return os.abs_path(os.expand_tilde_to_home(path))
}

@[export: 'fc_choose_directory']
fn vinix_choose_directory(title &char) &char {
	path := vinix_choose_path(vinix_string(title), 'Enter a directory path.', os.home_dir()) or {
		return unsafe { nil }
	}
	if !os.is_dir(path) {
		repository_workflow_alert('Open directory', 'Directory does not exist: ${path}')
		return unsafe { nil }
	}
	return C.strdup(path.str)
}

@[export: 'fc_choose_file']
fn vinix_choose_file() &char {
	path := vinix_choose_path('Open File', 'Enter a file path.', os.home_dir() + '/') or {
		return unsafe { nil }
	}
	if !os.is_file(path) {
		repository_workflow_alert('Open file', 'File does not exist: ${path}')
		return unsafe { nil }
	}
	return C.strdup(path.str)
}

fn vinix_save_path(filename &char) &char {
	path := vinix_choose_path('Save File', 'Enter the destination path.',
		os.join_path(os.home_dir(), os.file_name(vinix_string(filename)))) or { return unsafe { nil } }
	if os.exists(path) && vinix_confirm(c'Replace existing file?', path.str) == 0 {
		return unsafe { nil }
	}
	return C.strdup(path.str)
}

@[export: 'fc_save_markdown']
fn vinix_save_markdown(filename &char) &char { return vinix_save_path(filename) }

@[export: 'fc_save_csv']
fn vinix_save_csv(filename &char) &char { return vinix_save_path(filename) }

@[export: 'fc_save_settings']
fn vinix_save_settings(filename &char, _ int) &char { return vinix_save_path(filename) }

@[export: 'fc_text']
fn vinix_read_editor(_ voidptr) &char { return C.strdup(ui2.text(vinix_composer_id).str) }

@[export: 'fc_set_text']
fn vinix_set_editor(_ voidptr, text &char) { ui2.set_text(vinix_composer_id, vinix_string(text)) }

@[export: 'fc_composer']
fn vinix_composer_handle() voidptr { return voidptr(1) }

@[export: 'fc_stop_button']
fn vinix_stop_handle() voidptr { return voidptr(2) }

@[export: 'fc_focus']
fn vinix_focus_editor(_ voidptr) { vinix_composer_focused = true }

@[export: 'fc_focus_main']
fn vinix_focus_canvas() {
	vinix_composer_focused = false
	ui2.blur_embedded_textbox()
}

@[export: 'fc_focused']
fn vinix_editor_focused(_ voidptr) int { return int(ui2.focused_id() == vinix_composer_id) }

@[export: 'fc_main_focused']
fn vinix_window_focused() int { return int(vinix_focused) }

@[export: 'fc_shift']
fn vinix_shift_down() int { return int(vinix_modifiers & 1 != 0) }

@[export: 'fc_title']
fn vinix_title(title &char) { gg.set_window_title(vinix_string(title)) }

@[export: 'fc_enable']
fn vinix_enable(_ voidptr, _ int) {}

@[export: 'fc_show']
fn vinix_show(handle voidptr, visible int) {
	if handle == vinix_stop_handle() {
		vinix_stop_visible = visible != 0
	}
}

@[export: 'fc_frame']
fn vinix_native_frame(_ voidptr, _ int, _ int, _ int, _ int) {}

@[export: 'fc_composer_frame']
fn vinix_native_composer_frame(_ int, _ int, _ int, _ int, _ int) {}

@[export: 'fc_cursor']
fn vinix_cursor(_ int) {}

@[export: 'fc_copy']
fn vinix_copy(text &char) { sapp.set_clipboard_string(vinix_string(text).str) }

@[export: 'fc_open']
fn vinix_open(path &char) {
	value := vinix_string(path)
	programs := if value.starts_with('https://') || value.starts_with('http://') {
		['xdg-open', 'vox']
	} else {
		['xdg-open', 'vinix-files']
	}
	for name in programs {
		program := os.find_abs_path_of_executable(name) or { continue }
		mut process := os.new_process(program)
		process.set_args([value])
		process.run()
		if process.pid > 0 {
			spawn vinix_wait_process(mut process)
			return
		}
		process.close()
	}
	repository_workflow_alert('Open', 'No application is available to open ${value}.')
}

fn vinix_wait_process(mut process os.Process) {
	process.wait()
	process.close()
}

@[export: 'fc_clipboard_pixels']
fn vinix_clipboard_pixels(_ &i32, _ &i32) &u8 { return unsafe { nil } }

@[export: 'fc_copy_pixels']
fn vinix_copy_pixels(_ &u8, _ int, _ int) {
	repository_workflow_alert('Copy Image', 'Image clipboard is unavailable in this window.')
}

@[export: 'MessageBeep']
fn vinix_beep(_ u32) int { return 0 }

@[export: 'fuse_system_dark_theme']
fn vinix_system_dark_theme() int { return 1 }

@[export: 'fusecode_raise_fd_limit']
fn vinix_raise_fd_limit() {
	mut limit := C.rlimit{}
	if C.getrlimit(C.RLIMIT_NOFILE, &limit) == 0 && limit.rlim_cur < limit.rlim_max {
		limit.rlim_cur = limit.rlim_max
		C.setrlimit(C.RLIMIT_NOFILE, &limit)
	}
}

struct C.rlimit {
mut:
	rlim_cur u64
	rlim_max u64
}

@[export: 'fuse_add_status_menu_item']
fn vinix_status_menu_item(_ voidptr, _ &char, _ &char, _ int, _ int) {}

@[export: 'fuse_show_from_status_menu']
fn vinix_show_from_status() { request_ui_refresh() }

@[export: 'fuse_choose_provider_order']
fn vinix_provider_order(names &&char, count int, order &i32, title &char, _ &char, _ &char, _ &char) int {
	mut remaining := []int{len: count, init: index}
	mut sequence := []int{cap: count}
	for remaining.len > 0 {
		options := remaining.map(vinix_string(unsafe { names[it] }))
		selected := windows_choose(vinix_string(title), options) or { return 0 }
		if selected < 0 || selected >= remaining.len { return 0 }
		sequence << remaining[selected]
		remaining.delete(selected)
	}
	for i, value in sequence {
		unsafe { order[i] = i32(value) }
	}
	return 1
}

@[export: 'fuse_login_item_status']
fn vinix_login_status() int { return -1 }

@[export: 'fuse_set_login_item_enabled']
fn vinix_login_set(_ int) int { return 0 }

@[export: 'fuse_open_login_item_settings']
fn vinix_login_settings() {}
