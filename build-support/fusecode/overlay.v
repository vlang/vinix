// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import vinixsokol

fn patch_fusecode(source string, modules string) ! {
	vinixsokol.install(@VEXEROOT, modules)!
	platform := os.dir(@FILE) + '/platform'
	for name in os.ls(platform)!.filter(it.ends_with('.v')) {
		os.cp(platform + '/' + name, source + '/vinix_' + name)!
	}

	// The existing non-Cocoa adapter includes the native ABI, app menu
	// dispatch, and settings handlers. Replace its host services on Vinix.
	for name in ['native', 'native_exports', 'menus', 'account_login',
		'instruction_library', 'provider_profiles', 'provider_report_csv', 'session_export',
		'settings_transfer', 'skill_library', 'tag_images'] {
		path := source + '/${name}_windows.v'
		mut data := os.read_file(path)!
		if name == 'native' {
			data = data.split_into_lines().filter(!it.starts_with('#flag windows')
				&& !it.starts_with('#include "@VMODROOT/native_windows.h"')).join('\n') + '\n'
		}
		os.write_file(source + '/vinix_adapter_${name}.v', data)!
	}
	vinixsokol.replace_in(source + '/ui2_app.v', 'fn ui2_run() {\n\t$if windows {',
		'fn ui2_run() {\n\t$if vinix ? {\n\t\tvinix_run()\n\t\treturn\n\t}\n\t$if windows {')!
	vinixsokol.replace_in(source + '/main.v', 'fn main() {\n', "fn main() {\n\tif os.args.len == 2 && os.args[1] == '--vinix-dialog' {\n\t\tvinix_dialog_main()\n\t\treturn\n\t}\n")!

	adapter := source + '/vinix_adapter_native.v'
	data := os.read_file(adapter)!
	start := data.index('fn open_windows_terminal() {') or { return error('missing terminal action') }
	end := data.index_after('\nfn show_uncommitted_changes_alert()', start) or {
		return error('missing terminal action boundary')
	}
	os.write_file(adapter, data[..start] + "fn open_windows_terminal() {\n\ttoggle_terminal_panel(g_app.window)\n}\n" + data[end..])!
	vinixsokol.replace_in(source + '/vinix_adapter_menus.v',
		'Executable or npm .cmd shim; empty uses PATH.', 'Executable path. Leave empty to use PATH.')!
	vinixsokol.replace_in(source + '/vinix_adapter_instruction_library.v',
		"return prompt_dialog_text(title, '', initial, action, false)",
		"return vinix_dialog_run(VinixDialog{kind: 'multiline', title: localized_ui_text(title), initial: initial, action: localized_ui_text(action), cancel: localized_ui_text('Cancel')})")!
	exports := source + '/vinix_adapter_native_exports.v'
	// Exported out-parameters retain the C ABI on 64-bit targets.
	data_exports := os.read_file(exports)!
	mut lines := data_exports.split_into_lines()
	for i, line in lines {
		if line.starts_with('fn windows_') {
			lines[i] = line.replace(' &int', ' &i32')
		}
	}
	os.write_file(exports, lines.join('\n') + '\n')!
	vinixsokol.replace_in(exports, "C.fc_open(c'taskmgr.exe')",
		"repository_workflow_alert('Process Diagnostics', 'Open Activity Monitor from the Vinix desktop.')")!
}
