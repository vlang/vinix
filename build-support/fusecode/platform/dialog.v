// SPDX-License-Identifier: MIT
module main

import io
import json2
import os
import desktop.windowfb
import processspawn
import sokol.sapp
import ui2

struct VinixDialog {
	kind     string
	title    string
	detail   string
	initial  string
	action   string = 'OK'
	cancel   string = 'Cancel'
	options  []string
	secure   bool
}

__global vinix_dialog = VinixDialog{}
__global vinix_dialog_result = ?string(none)

// Give synchronous application prompts their own native window. The editor
// contents and result travel over private pipes, including password prompts.
fn vinix_dialog_run(dialog VinixDialog) ?string {
	if !os.exists(windowfb.socket_path()) {
		eprintln('${dialog.title}: ${dialog.detail}')
		return none
	}
	result := processspawn.execute_captured_env_input(os.executable(), ['--vinix-dialog'],
		'', map[string]string{}, json2.encode(dialog)) or {
		eprintln('${dialog.title}: ${err}')
		return none
	}
	if result.exit_code != 0 {
		eprintln('${dialog.title}: ${result.stderr}')
		return none
	}
	for line in result.output.split_into_lines().reverse() {
		if line.starts_with('FUSECODE_DIALOG ') {
			return json2.decode[string](line.all_after('FUSECODE_DIALOG ')) or { none }
		}
	}
	return none
}

fn vinix_dialog_main() {
	mut input := os.stdin()
	data := io.read_all(reader: input) or {
		eprintln(err)
		exit(1)
	}
	vinix_dialog = json2.decode[VinixDialog](data.bytestr()) or {
		eprintln(err)
		exit(1)
	}
	ui2.on_key(vinix_dialog_key)
	ui2.run_window_with_options(ui2.WindowOptions{
		title: vinix_dialog.title
		width: 660
		height: if vinix_dialog.options.len > 0 { 500 } else { 260 }
		sample_count: 1
	}, vinix_dialog_screen, vinix_dialog_action)
	if answer := vinix_dialog_result {
		println('FUSECODE_DIALOG ' + json2.encode(answer))
	}
}

fn vinix_dialog_finish(answer string) {
	vinix_dialog_result = answer
	sapp.request_quit()
}

fn vinix_dialog_key(key string) {
	if key == 'escape' {
		ui2.consume_key()
		sapp.request_quit()
	}
}

fn vinix_dialog_action(action string) {
	if action == 'cancel' {
		sapp.request_quit()
	} else if action == 'accept' {
		vinix_dialog_finish(if vinix_dialog.kind in ['text', 'multiline'] { ui2.text('answer') } else { '1' })
	} else if action.starts_with('choice:') {
		vinix_dialog_finish(action.all_after('choice:'))
	}
}

fn vinix_dialog_button(id string, title string, frame ui2.Rect) ui2.Element {
	return ui2.button(id, title, frame, ui2.BoxStyle{bg: 0x344660, radius: 4},
		ui2.TextStyle{color: 0xffffff, size: 14, align: .center})
}

fn vinix_dialog_screen() ui2.Element {
	b := ui2.bounds()
	w := b.width - 32
	style := ui2.TextStyle{color: 0xe2e8f0, size: 14}
	mut children := []ui2.Element{}
	if vinix_dialog.options.len > 0 {
		mut rows := []ui2.Element{cap: vinix_dialog.options.len}
		for i, label in vinix_dialog.options {
			rows << vinix_dialog_button('choice:${i}', label, ui2.rect(0, i * 34, w - 14, 30))
		}
		children << ui2.scroll('choices', ui2.rect(16, 16, w, b.height - 74),
			0x171d29, rows)
	} else {
		children << ui2.scroll('detail', ui2.rect(16, 16, w, b.height - 116), 0x171d29, [
			ui2.label('detail-text', vinix_dialog.detail, ui2.rect(4, 0, w - 24, b.height - 116), style),
		])
		if vinix_dialog.kind == 'multiline' {
			children << ui2.text_area('answer', vinix_dialog.initial,
				ui2.rect(16, b.height - 106, w, 46), ui2.BoxStyle{bg: 0x293245}, style)
		} else if vinix_dialog.kind == 'text' {
			field := ui2.text_field_with_submit('answer', 'accept', '', vinix_dialog.initial,
				ui2.rect(16, b.height - 100, w, 34), ui2.BoxStyle{bg: 0x293245}, style, 0)
			children << ui2.Element{...field, secure: vinix_dialog.secure}
		}
		children << vinix_dialog_button('accept', vinix_dialog.action,
			ui2.rect(b.width - 122, b.height - 44, 106, 30))
	}
	if vinix_dialog.cancel != '' {
		children << vinix_dialog_button('cancel', vinix_dialog.cancel,
			ui2.rect(16, b.height - 44, 106, 30))
	}
	return ui2.screen(0x171d29, children)
}
