// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import sokol.sapp
import ui2

const vinix_player_root = '/usr/libexec/vinix-vendetta'

fn configure_vinix_runtime() {
	os.setenv('EGL_PLATFORM', 'surfaceless', true)
	os.setenv('LIBGL_DRIVERS_PATH', '${vinix_player_root}/usr/lib/dri', true)
	os.setenv('LIBGL_ALWAYS_SOFTWARE', '1', true)
	os.setenv('UI2_FONT', '${vinix_player_root}/assets/fonts/Roboto-Regular.ttf', false)
	os.setenv('UI2_FONT_BOLD', '${vinix_player_root}/assets/fonts/Roboto-Bold.ttf', false)
	os.setenv('UI2_FONT_SYMBOLS', '${vinix_player_root}/assets/fonts/MaterialIcons-Regular.ttf', false)
	os.setenv('FONTCONFIG_FILE', '${vinix_player_root}/fonts.conf', false)
	os.setenv('ALSA_CONFIG_DIR', '${vinix_player_root}/usr/share/alsa', false)
	os.setenv('SPA_PLUGIN_DIR', '${vinix_player_root}/usr/lib/spa-0.2', false)
	os.setenv('PIPEWIRE_MODULE_DIR', '${vinix_player_root}/usr/lib/pipewire-0.3', false)
}

fn register_vinix_cleanup(mut player Player) {
	sapp.vinix_before_close(fn [mut player] () {
		player.destroy()
	})
}

fn (mut p Player) open_dialog() {
	start := dialog_directory()
	p.vinix_picker = ui2.new_file_picker(ui2.FilePickerConfig{
		id:     'vendetta_vinix_picker'
		dialog: ui2.FileDialogConfig{
			title:     'Open media'
			directory: if os.is_dir(start) { start } else { os.home_dir() }
			multiple:  true
		}
	}) or {
		p.notify(err.msg())
		return
	}
	p.vinix_picker.open() or {
		p.notify(err.msg())
		return
	}
	ui2.request_refresh()
}

fn (mut p Player) handle_vinix_picker(event string) bool {
	if !p.vinix_picker.visible { return false }
	result := p.vinix_picker.handle(event, ui2.text(event))
	if result.done && result.paths.len > 0 { p.load_or_prompt(result.paths) }
	return true
}

fn (mut p Player) handle_vinix_picker_key(key string) bool {
	if !p.vinix_picker.visible { return false }
	if key == 'escape' {
		p.vinix_picker.visible = false
		ui2.request_refresh()
	}
	return true
}

fn (p &Player) draw_vinix_picker(bounds ui2.Rect, mut children []ui2.Element) {
	if p.vinix_picker.visible { children << p.vinix_picker.render(bounds) }
}
