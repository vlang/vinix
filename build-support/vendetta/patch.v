// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import vinixsokol

fn install_vinix_backend(vroot string, modules string, source string, support string) ! {
	vinixsokol.install(vroot, modules)!
	class := source + '/src/window_class.v'
	os.write_file(class, 'fn set_window_class() {}\n')!
	draw := source + '/libvendetta/draw.v'
	vinixsokol.replace_in(draw, '\t\t$if linux || freebsd || openbsd || netbsd || dragonfly || solaris {',
		'\t\t$if vinix ? {\n\t\t\tp.render_ctx = mpv.render_context_create_gl_advanced(p.mpv_ctx, unsafe { nil }, render_advanced_control())\n\t\t} $else $if linux || freebsd || openbsd || netbsd || dragonfly || solaris {')!
	// EGL is the current context's GL procedure resolver. Avoid even looking
	// up GLX in this build of the mpv binding.
	mpv := source + '/libvendetta/mpv/mpv.v'
	vinixsokol.replace_in(mpv, 'fn C.mpv_render_context_create(&voidptr, voidptr, voidptr) i32',
		'@[typedef]\nstruct C.mpv_render_context {}\nfn C.mpv_render_context_create(&&C.mpv_render_context, voidptr, voidptr) i32')!
	vinixsokol.replace_in(mpv, 'mut render := voidptr(unsafe { nil })',
		'mut render := &C.mpv_render_context(unsafe { nil })')!
	vinixsokol.replace_in(mpv, '\treturn render\n', '\treturn voidptr(render)\n')!
	vinixsokol.replace_in(mpv, 'fn gl_get_proc_address(_ voidptr, name &char) voidptr {',
		'fn C.eglGetProcAddress(&char) voidptr\n\nfn gl_get_proc_address(_ voidptr, name &char) voidptr {\n\t$if vinix ? { return C.eglGetProcAddress(name) }')!
	install_vinix_picker(source, support)!
}

fn install_vinix_picker(source string, support string) ! {
	entry := source + '/src/main.v'
	vinixsokol.replace_in(entry, '\tmigrate_legacy_config()', '\tconfigure_vinix_runtime()\n\tmigrate_legacy_config()')!
	vinixsokol.replace_in(entry, '\tif !ui2.file_dialog_supported() {\n\t\tnotice := file_dialog_notice()\n\t\tif notice.len > 0 {\n\t\t\tplayer.notify(notice)\n\t\t}\n\t}\n', '')!
	vinixsokol.replace_in(entry, '\tui2.run_window_with_options(ui2.WindowOptions{',
		'\tregister_vinix_cleanup(mut player)\n\tui2.run_window_with_options(ui2.WindowOptions{')!
	vinixsokol.replace_in(entry, '\t\tplayer.destroy()\n', '')!
	player := source + '/src/player.v'
	vinixsokol.replace_in(player, 'struct Player {\n\tlibvendetta.Player\nmut:',
		'struct Player {\n\tlibvendetta.Player\nmut:\n\tvinix_picker ui2.FilePicker')!
	vinixsokol.replace_in(player, 'fn (mut p Player) handle(event string) {',
		'fn (mut p Player) handle(event string) {\n\tif p.handle_vinix_picker(event) { return }')!
	vinixsokol.replace_in(player, 'fn (mut p Player) handle_key(key string) {',
		'fn (mut p Player) handle_key(key string) {\n\tif p.handle_vinix_picker_key(key) { return }')!
	vinixsokol.replace_in(source + '/src/view.v', '\treturn ui2.screen(p.theme.bg_surface, children)',
		'\tp.draw_vinix_picker(b, mut children)\n\treturn ui2.screen(p.theme.bg_surface, children)')!
	media := source + '/src/media.v'
	vinixsokol.replace_in(media, 'fn (mut p Player) open_dialog() {', 'fn (mut p Player) open_platform_dialog() {')!
	os.cp(support + '/vinix_player.v', source + '/src/vinix_player.v')!
}
