// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

fn replace_in(path string, original string, replacement string) ! {
	text := os.read_file(path)!
	if !text.contains(original) {
		return error('Vendetta backend: expected integration point in ${path}: ${original}')
	}
	os.write_file(path, text.replace(original, replacement))!
}

fn install_vinix_backend(vroot string, modules string, source string, support string) ! {
	// Keep the host's V and ui2 checkouts intact. The staged compiler modules
	// use the same Sokol renderer and callbacks with a different window loop.
	for name in ['sokol', 'gg'] {
		run(['cp', '-R', '${vroot}/vlib/${name}', '${modules}/${name}'])!
	}
	for name in os.ls(modules + '/sokol/sapp')! {
		if name.ends_with('_linux.v') || name.ends_with('_linux.c.v') {
			os.rm(modules + '/sokol/sapp/' + name)!
		}
	}
	for name in ['vinix_sapp.c.v', 'vinix_input.v'] {
		os.cp(support + '/' + name, modules + '/sokol/sapp/' + name)!
	}
	declarations := modules + '/sokol/c/declaration.c.v'
	replace_in(declarations, '#flag linux -lX11 -lXi -lXcursor -lEGL -lGL -lpthread -lm -ldl',
		'#flag linux -DSOKOL_VINIX -lEGL -lGL -lpthread -lm -ldl')!
	header := modules + '/sokol/c/sokol_app.h'
	os.cp('${vroot}/thirdparty/sokol/sokol_app.h', header)!
	replace_in(declarations, '#include "sokol_app.h"', '#include "@DIR/sokol_app.h"')!
	replace_in(header, '#elif defined(__linux__) || defined(__unix__)\n// Linux',
		'#elif defined(SOKOL_VINIX)\n#define _SAPP_VINIX (1)\n#define GL_GLEXT_PROTOTYPES\n#include <GL/gl.h>\n#include <time.h>\n#elif defined(__linux__) || defined(__unix__)\n// Linux')!
	replace_in(header, 'static _sapp_t _sapp;', 'static _sapp_t _sapp;\nstatic double (*_sapp_vinix_deadline)(void);\nextern void vinix_sapp_run(sapp_desc *);\nextern void vinix_sapp_wake(void);\nextern void vinix_sapp_title(char *);\nextern void vinix_sapp_maximize(bool);')!
	replace_in(header, '  _sapp_linux_run(desc);\n#else\n#error "sapp_run()',
		'  _sapp_linux_run(desc);\n#elif defined(_SAPP_VINIX)\n  sapp_desc vinix_desc = *desc;\n  vinix_sapp_run(&vinix_desc);\n#else\n#error "sapp_run()')!
	replace_in(header, '#if defined(_SAPP_LINUX) && defined(_SAPP_X11) && !defined(SOKOL_WGPU) && !defined(SOKOL_VULKAN)\n  _sapp.present_on_demand',
		'#if defined(_SAPP_VINIX)\n  _sapp.present_on_demand = enabled;\n  return true;\n#elif defined(_SAPP_LINUX) && defined(_SAPP_X11) && !defined(SOKOL_WGPU) && !defined(SOKOL_VULKAN)\n  _sapp.present_on_demand')!
	replace_in(header, '  _sapp.x11.frame_deadline_cb = cb;\n#else',
		'  _sapp.x11.frame_deadline_cb = cb;\n#elif defined(_SAPP_VINIX)\n  _sapp_vinix_deadline = cb;\n#else')!
	replace_in(header, 'void sapp_wake(void) {\n#if defined(_SAPP_LINUX)',
		'void sapp_wake(void) {\n#if defined(_SAPP_VINIX)\n  vinix_sapp_wake();\n#elif defined(_SAPP_LINUX)')!
	replace_in(header, '  _sapp_strcpy(title, _sapp.window_title, sizeof(_sapp.window_title));\n#if defined(_SAPP_MACOS)',
		'  _sapp_strcpy(title, _sapp.window_title, sizeof(_sapp.window_title));\n#if defined(_SAPP_VINIX)\n  vinix_sapp_title(_sapp.window_title);\n#elif defined(_SAPP_MACOS)')!
	replace_in(header, 'void sapp_toggle_fullscreen(void) {\n#if defined(_SAPP_MACOS)',
		'void sapp_toggle_fullscreen(void) {\n#if defined(_SAPP_VINIX)\n  _sapp.fullscreen = !_sapp.fullscreen;\n  vinix_sapp_maximize(_sapp.fullscreen);\n#elif defined(_SAPP_MACOS)')!
	gg := modules + '/gg/gg.c.v'
	replace_in(gg, '$if linux {\n\t#flag -lXrandr', '$if linux && !vinix ? {\n\t#flag -lXrandr')!
	replace_in(gg, '$else $if linux && !sokol_wayland ? {\n\t\tdisplay := sapp.x11_get_display()',
		'$else $if linux && !sokol_wayland ? && !vinix ? {\n\t\tdisplay := sapp.x11_get_display()')!
	replace_in(gg, '$if linux {\n\t\tdisplay := C.XOpenDisplay(0)',
		'$if linux && !vinix ? {\n\t\tdisplay := C.XOpenDisplay(0)')!
	replace_in(gg, '$else $if linux {\n\t\tsapp.set_resizable(false)',
		'$else $if linux && !vinix ? {\n\t\tsapp.set_resizable(false)')!
	monitor := modules + '/ui2/ui/monitor_nix.v'
	replace_in(monitor, '&& !ui2_headless ? {', '&& !ui2_headless ? && !vinix ? {')!
	replace_in(monitor, '&& ui2_headless ? {', '&& (ui2_headless ? || vinix ?) {')!
	replace_in(modules + '/ui2/ui/gl_load.v', '$if linux {', '$if linux && !vinix ? {')!
	os.write_file(modules + '/ui2/linux/embedded_host_linux.v', "module ui2\nimport sokol.sapp\npub fn embedded_host_action(action string) {\n\tmatch action {\n\t\t'close' { sapp.request_quit() }\n\t\t'zoom' { sapp.toggle_fullscreen() }\n\t\telse {}\n\t}\n}\n")!
	class := source + '/src/window_class.v'
	os.write_file(class, 'fn set_window_class() {}\n')!
	draw := source + '/libvendetta/draw.v'
	replace_in(draw, '\t\t$if linux || freebsd || openbsd || netbsd || dragonfly || solaris {',
		'\t\t$if vinix ? {\n\t\t\tp.render_ctx = mpv.render_context_create_gl_advanced(p.mpv_ctx, unsafe { nil }, render_advanced_control())\n\t\t} $else $if linux || freebsd || openbsd || netbsd || dragonfly || solaris {')!
	// EGL is the current context's GL procedure resolver. Avoid even looking
	// up GLX in this build of the mpv binding.
	mpv := source + '/libvendetta/mpv/mpv.v'
	replace_in(mpv, 'fn C.mpv_render_context_create(&voidptr, voidptr, voidptr) i32',
		'@[typedef]\nstruct C.mpv_render_context {}\nfn C.mpv_render_context_create(&&C.mpv_render_context, voidptr, voidptr) i32')!
	replace_in(mpv, 'mut render := voidptr(unsafe { nil })',
		'mut render := &C.mpv_render_context(unsafe { nil })')!
	replace_in(mpv, '\treturn render\n', '\treturn voidptr(render)\n')!
	replace_in(mpv, 'fn gl_get_proc_address(_ voidptr, name &char) voidptr {',
		'fn C.eglGetProcAddress(&char) voidptr\n\nfn gl_get_proc_address(_ voidptr, name &char) voidptr {\n\t$if vinix ? { return C.eglGetProcAddress(name) }')!
	install_vinix_picker(source, support)!
}

fn install_vinix_picker(source string, support string) ! {
	entry := source + '/src/main.v'
	replace_in(entry, '\tmigrate_legacy_config()', '\tconfigure_vinix_runtime()\n\tmigrate_legacy_config()')!
	replace_in(entry, '\tif !ui2.file_dialog_supported() {\n\t\tnotice := file_dialog_notice()\n\t\tif notice.len > 0 {\n\t\t\tplayer.notify(notice)\n\t\t}\n\t}\n', '')!
	replace_in(entry, '\tui2.run_window_with_options(ui2.WindowOptions{',
		'\tregister_vinix_cleanup(mut player)\n\tui2.run_window_with_options(ui2.WindowOptions{')!
	replace_in(entry, '\t\tplayer.destroy()\n', '')!
	player := source + '/src/player.v'
	replace_in(player, 'struct Player {\n\tlibvendetta.Player\nmut:',
		'struct Player {\n\tlibvendetta.Player\nmut:\n\tvinix_picker ui2.FilePicker')!
	replace_in(player, 'fn (mut p Player) handle(event string) {',
		'fn (mut p Player) handle(event string) {\n\tif p.handle_vinix_picker(event) { return }')!
	replace_in(player, 'fn (mut p Player) handle_key(key string) {',
		'fn (mut p Player) handle_key(key string) {\n\tif p.handle_vinix_picker_key(key) { return }')!
	replace_in(source + '/src/view.v', '\treturn ui2.screen(p.theme.bg_surface, children)',
		'\tp.draw_vinix_picker(b, mut children)\n\treturn ui2.screen(p.theme.bg_surface, children)')!
	media := source + '/src/media.v'
	replace_in(media, 'fn (mut p Player) open_dialog() {', 'fn (mut p Player) open_platform_dialog() {')!
	os.cp(support + '/vinix_player.v', source + '/src/vinix_player.v')!
}
