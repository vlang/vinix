// SPDX-License-Identifier: GPL-2.0-only
module stagehost

import json2
import os

const subdirs_pattern = '\\bsubdirs\\s*:\\s*\\[([^]]*)\\]'
const entries_pattern = '[\'"]([^\'"]+)[\'"]'

pub fn staged_source(name string, source string) !json2.Any {
	if name == 'stylesheet_query.v' {
		// Vinix owns the framebuffer; there is no native host-window safe area.
		return json2.Any(read(source, '')!.replace('native_safe_insets()', 'none').bytes().hex())
	}
	if name == 'control_state.c.v' {
		// Its macOS branch asks AppKit views, which a headless build on a Mac
		// (the desktop's host tests) does not have. Answer as every other
		// headless platform does.
		return json2.Any(read(source, '')!.replace('} \$else \$if macos {', '} \$else \$if macos && !ui2_headless ? {').bytes().hex())
	}
	if name == 'key_modifiers_default.c.v' {
		// There is no Sokol input state in a Vinix headless client.
		return json2.Any(read(source, '')!.replace('return g_key_modifiers', 'return KeyModifiers{}').bytes().hex())
	}
	if name == 'ui_font.v' && os.getenv('SOURCE_DATE_EPOCH') != '' {
		// Guest builds may ship the ui2 assets with the editable source tree.
		// A release binary must look there instead of its host checkout.
		text := read(source, '')!.replace("os.join_path(@VMODROOT, 'assets', 'fonts')",
			"'/usr/share/vinix/desktop-dev/vmodules/ui2/assets/fonts'")
		return json2.Any(text.bytes().hex())
	}
	if name in ['monitor_linux.v', 'monitor_nix.v'] {
		// The compositor has fbdev outputs, not an X11 connection. ui2 uses
		// zero for an unknown refresh rate, including its other headless ports.
		return json2.Any('module ui2\n$if linux || freebsd || openbsd || netbsd || dragonfly || solaris {\nfn native_monitor_refresh_rate() f64 { return 0 }\n}\n'.bytes().hex())
	}
	if name in ['file_dialog_linux.v', 'message_box_linux.v', 'file_dialog_nix.v', 'message_box_nix.v'] {
		return json2.Any(read(source, '')!.replace('os.execute(command)', "os.exec(['/bin/sh', '-c', command])").bytes().hex())
	}
	if name != 'vml_embed.v' { return json2.Null{} }
	mut text := read(source, '')!
	text = text.replace('(mut app VmlApp[T])', '(mut vml_app VmlApp[T])').replace('(app &VmlApp[T])', '(vml_app &VmlApp[T])')
	for member in ['control_text', 'control_value', 'events', 'model', 'template', 'text_of', 'value_of'] {
		text = text.replace('app.' + member, 'vml_app.' + member)
	}
	return json2.Any(text.bytes().hex())
}

pub fn symlink_entries(source string, destination string) ! {
	mkdir(destination, true)!
	mut files := names(source)!
	files.sort()
	for name in files {
		if name.ends_with('_tmp.v') { continue }
		upstream := path('abspath', [join([source, name])!])!
		staged := staged_source(name, upstream)!
		target := join([destination, name])!
		if staged is json2.Null {
			primitive('symlink', [upstream, target])!
		} else {
			write(target, decode(staged.str())!, '')!
		}
	}
}

pub fn module_subdirs(text string) ![]string {
	rows := regex(subdirs_pattern, text, 16)!
	if rows.len == 0 { return []string{} }
	body := decode(rows[0].as_map()['groups']!.as_array()[0].str())!
	return regex(entries_pattern, body, 0)!.map(decode(it.as_map()['groups']!.as_array()[0].str())!)
}

pub fn filter_manifest_subdirs(text string) !string {
	rows := regex(subdirs_pattern, text, 16)!
	if rows.len == 0 { return text }
	// The native Linux embedded host imports sokol/X11 even in headless builds.
	// Vinix owns its windows and framebuffer; retain only declarative UI code.
	kept := module_subdirs(text)!.filter(it !in ['appkit', 'linux'])
	span := rows[0].as_map()['spans']!.as_array()[0].as_array()
	return text[..span[0].int()] + kept.map("'" + it + "'").join(', ') + text[span[1].int()..]
}

pub fn ui_main(arguments []string) ! {
	if arguments.len != 3 {
		return failure('stage_ui2.py <output-ui2-dir> <source-ui2-dir> <bridge.v>')
	}
	output, source, bridge := path('abspath', [arguments[0]])!, path('abspath', [arguments[1]])!, path('abspath', [arguments[2]])!
	manifest := join([source, 'v.mod'])!
	if !test('isfile', manifest)! { return failure(source + ': ui2 v.mod not found') }
	manifest_text := read(manifest, '')!
	if test('isdir', output)! { primitive('rmtree', [output])! }
	mkdir(output, false)!
	// open(w) happens before the transformation in the original expression.
	target := join([output, 'v.mod'])!
	write_after_open(target, 'filter_manifest', [manifest_text])!
	assets := join([source, 'assets'])!
	if test('exists', assets)! { primitive('symlink', [assets, join([output, 'assets'])!])! }
	for subdir in module_subdirs(manifest_text)! {
		if subdir in ['appkit', 'linux'] { continue }
		upstream, staged := join([source, subdir])!, join([output, subdir])!
		if subdir == 'ui' {
			symlink_entries(upstream, staged)!
			bridge_name := if bridge.ends_with('.c.v') {
				'vinix_headless_backend.c.v'
			} else {
				'vinix_headless_backend.v'
			}
			primitive('copy', [bridge, join([staged, bridge_name])!])!
		} else {
			primitive('symlink', [upstream, staged])!
		}
	}
}
