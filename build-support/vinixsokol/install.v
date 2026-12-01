// SPDX-License-Identifier: GPL-2.0-or-later
module vinixsokol

import os

pub fn replace_in(path string, original string, replacement string) ! {
	text := os.read_file(path)!
	if !text.contains(original) {
		return error('Vinix Sokol backend: expected integration point in ${path}: ${original}')
	}
	os.write_file(path, text.replace(original, replacement))!
}

pub fn install(vroot string, modules string) ! {
	// Keep the host's V and ui2 checkouts intact. The staged compiler modules
	// use the same Sokol renderer and callbacks with a different window loop.
	for name in ['sokol', 'gg'] {
		os.cp_all('${vroot}/vlib/${name}', '${modules}/${name}', true)!
	}
	for name in os.ls(modules + '/sokol/sapp')! {
		if name.ends_with('_linux.v') || name.ends_with('_linux.c.v') {
			os.rm(modules + '/sokol/sapp/' + name)!
		}
	}
	support := os.dir(@FILE) + '/backend'
	for name in ['vinix_sapp.c.v', 'vinix_input.v'] {
		os.cp(support + '/' + name, modules + '/sokol/sapp/' + name)!
	}
	declarations := modules + '/sokol/c/declaration.c.v'
	replace_in(declarations, '#flag linux -lX11 -lXi -lXcursor -lEGL -lGL -lpthread -lm -ldl',
		'#flag linux -DSOKOL_VINIX -DGL_GLEXT_PROTOTYPES -lEGL -lGL -lpthread -lm -ldl')!
	header := modules + '/sokol/c/sokol_app.h'
	os.cp('${vroot}/thirdparty/sokol/sokol_app.h', header)!
	replace_in(declarations, '#include "sokol_app.h"', '#include "@DIR/sokol_app.h"')!
	replace_in(header, '#elif defined(__linux__) || defined(__unix__)\n// Linux',
		'#elif defined(SOKOL_VINIX)\n#define _SAPP_VINIX (1)\n#include <GL/gl.h>\n#include <time.h>\n#elif defined(__linux__) || defined(__unix__)\n// Linux')!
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
	os.write_file(monitor, 'module ui2\n\nfn native_monitor_refresh_rate() f64 { return 0 }\n')!
	gl_load := modules + '/ui2/ui/gl_load.v'
	gl_source := os.read_file(gl_load)!
	os.write_file(gl_load, gl_source.replace('$if linux', '$if linux && !vinix ?'))!
	gl_probe := modules + '/ui2/ui/gl_load_linux.c.v'
	if os.is_file(gl_probe) {
		replace_in(gl_probe, '$if !ui2_headless ? {', '$if !ui2_headless ? && !vinix ? {')!
	}
	os.write_file(modules + '/ui2/linux/embedded_host_linux.v', "module ui2\nimport sokol.sapp\npub fn embedded_host_action(action string) {\n\tmatch action {\n\t\t'close' { sapp.request_quit() }\n\t\t'zoom' { sapp.toggle_fullscreen() }\n\t\telse {}\n\t}\n}\n")!
}
