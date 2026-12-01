// SPDX-License-Identifier: GPL-2.0-or-later
module main

import alpinecore
import crypto.sha256
import os
import time
import voxruntime

#include <signal.h>

fn C.kill(i32, i32) i32

fn execute(args []string, reply chan os.Result) { reply <- os.exec(args) }

fn guarded(args []string) !os.Result {
	reply := chan os.Result{cap: 1}
	spawn execute(args, reply)
	mut peak := i64(0)
	for {
		select {
			result := <-reply {
				println('Peak process tree RSS: ${peak / 1024} MiB')
				return result
			}
			250 * time.millisecond {
			}
		}
		rows := os.exec(['ps', '-axo', 'pid=,ppid=,rss=']).output.split_into_lines()
		mut parents := map[int]int{}
		mut sizes := map[int]i64{}
		for row in rows {
			fields := row.fields()
			if fields.len != 3 { continue }
			parents[fields[0].int()] = fields[1].int()
			sizes[fields[0].int()] = fields[2].i64()
		}
		mut owned := {
			os.getpid(): true
		}
		for _ in 0 .. parents.len {
			mut changed := false
			for pid, parent in parents {
				if parent in owned && pid !in owned {
					owned[pid] = true
					changed = true
				}
			}
			if !changed { break }
		}
		mut rss := i64(0)
		for pid, _ in owned { rss += sizes[pid] }
		if rss > peak { peak = rss }
		if rss > 12 * 1024 * 1024 {
			for pid, _ in owned { if pid != os.getpid() { C.kill(i32(pid), 9) } }
			return error('12 GiB process tree memory limit exceeded')
		}
	}
	return error('memory guard ended without a child status')
}

fn run(args []string) !string {
	result := if os.file_name(args[0]) in ['v', 'clang', 'clang++', 'rustc'] {
		guarded(args)!
	} else {
		os.exec(args)
	}
	if result.exit_code != 0 { return error('${args}\n${result.output}') }
	return result.output
}

fn main() {
	if os.args.len > 2 && os.args[1] == 'guard' {
		result := guarded(os.args[2..]) or {
			eprintln(err)
			exit(1)
		}
		print(result.output)
		exit(result.exit_code)
	}
	build() or {
		eprintln(err)
		exit(1)
	}
}

fn run_in(directory string, args []string) !string {
	previous := os.getwd()
	os.chdir(directory)!
	defer { os.chdir(previous) or {} }
	return run(args)
}

fn build() ! {
	repo := os.real_path(@DIR + '/../..')
	vox := os.real_path(os.getenv_opt('VINIX_VOX_SOURCE') or { os.home_dir() + '/code/vox' })
	arch := os.getenv_opt('VINIX_VOX_ARCH') or { 'aarch64' }
	if arch !in ['aarch64', 'x86_64'] { return error('VINIX_VOX_ARCH must be aarch64 or x86_64') }
	varch := if arch == 'aarch64' { 'arm64' } else { 'amd64' }
	state := if arch == 'aarch64' { 'vinix-vox' } else { 'vinix-vox-amd64' }
	work := os.getenv_opt('VINIX_VOX_STATE') or { os.home_dir() + '/.local/state/' + state }
	v := os.getenv_opt('V_BIN') or { os.find_abs_path_of_executable('v')! }
	sysroot := work + '/sysroot'
	sdk_name := if arch == 'aarch64' { 'aarch64' } else { 'amd64' }
	sdk := os.getenv_opt('VINIX_VOX_SYSROOT') or { repo + '/build-${sdk_name}-userland/staging' }
	apk_base := 'https://dl-cdn.alpinelinux.org/alpine/v3.22'
	for path in [work, sysroot, work + '/downloads', work + '/modules'] { os.mkdir_all(path)! }
	if os.args.len > 1 && os.args[1] == 'prepare' {
		mut indexes := []alpinecore.Index{}
		for repository in ['main', 'community'] {
			index := work + '/downloads/' + repository + '_APKINDEX'
			if !os.is_file(index) {
				archive := index + '.tar.gz'
				run(['curl', '-fL', '--retry', '3', '-o', archive,
					'${apk_base}/${repository}/${arch}/APKINDEX.tar.gz'])!
				os.write_file(index, run(['tar', 'xOf', archive, 'APKINDEX'])!)!
			}
			indexes << alpinecore.Index{ repository: repository, path: index }
		}
		manifest := alpinecore.manifest(indexes, ['glib-dev', 'harfbuzz-dev', 'icu-dev', 'freetype-dev',
			'fontconfig-dev', 'brotli-dev', 'openssl-dev'])!
		os.write_file(work + '/packages.tsv', manifest)!
		for line in manifest.split_into_lines() {
			fields := line.split('\t')
			archive := work + '/downloads/' + fields[1]
			if !os.is_file(archive) {
				println('Downloading ' + fields[1])
				run(['curl', '-fL', '--retry', '3', '-o', archive,
					'${apk_base}/${fields[0]}/${arch}/${fields[1]}'])!
			}
			run(['tar', '-xzf', archive, '-C', sysroot]) or {
				// APKs have concatenated signature, control and data streams.
				if !os.is_file(sysroot + '/.PKGINFO') { return err }
				''
			}
		}
		println('Dependencies: ' + sysroot)
		return
	}
	if os.args.len > 1 && os.args[1] == 'javascriptcore' {
		packages := alpinecore.parse_index(work + '/downloads/community_APKINDEX', 'community')!
		for package in packages.filter(it.name in ['webkit2gtk-4.1', 'webkit2gtk-4.1-dev']) {
			name := '${package.name}-${package.version}.apk'
			archive := work + '/downloads/' + name
			if !os.is_file(archive) {
				run(['curl', '-fL', '--retry', '3', '-o', archive,
					'${apk_base}/community/${arch}/${name}'])!
			}
			run(['tar', '-xzf', archive, '-C', sysroot]) or { '' }
		}
		return
	}
	if os.args.len > 1 && os.args[1] == 'runtime' {
		indexes := ['main', 'community'].map(alpinecore.Index{ repository: it, path: work + '/downloads/' + it + '_APKINDEX' })
		manifest := alpinecore.manifest(indexes, ['curl-dev', 'libjpeg-turbo-dev', 'libwebp-dev'])!
		os.write_file(work + '/runtime-packages.tsv', manifest)!
		for line in manifest.split_into_lines() {
			fields := line.split('\t')
			archive := work + '/downloads/' + fields[1]
			if !os.is_file(archive) {
				run(['curl', '-fL', '--retry', '3', '-o', archive,
					'${apk_base}/${fields[0]}/${arch}/${fields[1]}'])!
			}
			run(['tar', '-xzf', archive, '-C', sysroot]) or { '' }
		}
		return
	}
	if os.args.len > 1 && os.args[1] == 'glvnd' {
		build_glvnd(work, sdk, arch)!
		return
	}
	if os.args.len > 1 && os.args[1] == 'native' {
		generation := os.read_file(work + '/vox.c.source-revision') or { '' }
		if os.exists(work + '/vox.source-revision') { os.rm(work + '/vox.source-revision')! }
		native(repo, work, sysroot, sdk, arch, varch, v)!
		if generation != '' && generation == source_revision(vox)! {
			os.write_file(work + '/vox.source-revision', generation)!
		}
		return
	}
	if os.args.len > 1 && os.args[1] == 'package' {
		publish_package(repo, vox, work, sdk, arch)!
		return
	}
	if os.args.len > 1 && os.args[1] == 'finish-source' {
		if os.exists(work + '/vox.c.source-revision') { os.rm(work + '/vox.c.source-revision')! }
		finish_browser_source(vox, work + '/browser-source', work)!
		return
	}
	if os.args.len > 1 && os.args[1] in ['extras', 'checks'] {
		extras(repo, vox, work, sysroot, v, sdk, arch, varch)!
		return
	}
	if os.args.len > 1 && os.args[1] == 'trace' {
		llvm := llvm_bin()
		flags := ['--target=${arch}-linux-musl', '--sysroot=' + sdk,
			'--gcc-install-dir=' + gcc_dir(sdk, arch)!,
			'-fPIC', '-O0', '-D_GNU_SOURCE', '-I' + work + '/include']
		run([v, '-memory-limit', '10G', '-os', 'linux', '-arch', varch, '-shared', '-gc', 'none',
			'-d', 'no_segfault_handler', '-d', 'no_backtrace', '-o', work + '/trace.c',
			repo + '/tests/vox/trace.v'])!
		run([llvm + '/clang', ...flags, '-c', work + '/desktop/execinfo.c', '-o',
			work + '/trace-execinfo.o'])!
		run([llvm + '/clang', ...flags, '-shared', '-Wl,-Bsymbolic', '-fuse-ld=lld', work + '/trace.c',
			work + '/trace-execinfo.o', '-lgcc_s', '-o', work + '/libvox-trace.so'])!
		run([v, '-memory-limit', '10G', '-os', 'linux', '-arch', varch, '-gc', 'none', '-d',
			'no_segfault_handler', '-d', 'no_backtrace', '-o', work + '/trace-launch.c',
			repo + '/tests/vox/trace-launch.v'])!
		run([llvm + '/clang', ...flags, '-static', '-fuse-ld=lld', work + '/trace-launch.c', '-lm',
			'-lpthread', '-o', work + '/trace-launcher'])!
		return
	}
	modules := work + '/modules'
	run([repo + '/desktop/tools/stage_ui2', modules + '/ui2', repo + '/../ui2',
		repo + '/desktop/tools/ui2_vinix_backend.v'])!
	backend := modules + '/ui2/ui/vinix_headless_backend.v'
	os.write_file(backend, os.read_file(repo + '/desktop/tools/ui2_vinix_backend.v')!
		.replace('usize', 'uint').replace('&data.data[done]', '&data[done]'))!
	control := modules + '/ui2/ui/control_state.c.v'
	control_text := os.read_file(repo + '/../ui2/ui/control_state.c.v')!
	if os.is_link(control) { os.rm(control)! }
	os.write_file(control, control_text.replace('$else $if macos {', '$else $if macos && !ui2_headless ? {')
		.replace('$else $if windows {', '$else $if windows && !ui2_headless ? {'))!
	stage_native_host(repo, vox, work, v)!
	if os.args.len > 1 && os.args[1] == 'stage' { return }
	compiler := stage_prealloc(v, vox, work)!
	os.write_file(work + '/runtime-path.txt', os.dir(compiler))!
	if os.args.len > 1 && os.args[1] == 'host-checks' {
		println(run_in(os.dir(compiler), [compiler, '-memory-limit', '10G', '-prealloc', '-gc',
			'none', '-enable-globals', '-d', 'ui2_headless', '-d', 'ui2_custom_rendering', '-path',
			modules + '|@vlib|@vmodules', 'test', repo + '/tests/vox/host/host_test.v'])!)
		return
	}
	entry := stage_browser_source(vox, work)!
	if os.exists(work + '/vox.c.source-revision') { os.rm(work + '/vox.c.source-revision')! }
	revision := source_revision(vox)!
	os.setenv('V_MACOS_V3_NO_FALLBACK', '1', true)
	// The C compiler checks instantiated code. Avoid V's second, concurrent
	// copy of the browser graph so both stages fit the process-tree limit.
	os.setenv('V_CHECK_INSTANCES_IN_BUILD', '0', true)
	if os.getenv('VJOBS') == '' { os.setenv('VJOBS', '2', true) }
	println(run_in(os.dir(compiler), [compiler, '-b', 'c', '-memory-limit', '10G',
		'-enable-globals', '-os', 'linux', '-arch', varch, '-gc', 'none', '-prealloc', '-w',
		'-d', 'vox_packaged_adblock_assets', '-d', 'vox_packaged_intl_data',
		'-n', '-nocache', '-prod', '-d', 'ui2_headless', '-d', 'no_backtrace', '-d',
		'no_segfault_handler', '-d', 'use_openssl', '-exclude', '@vlib/time/zoneinfo.native.v',
		'-path', entry + '|' + vox + '|' + modules + '|@vlib|@vmodules', '-o', work + '/vox.c', entry])!)
	finish_browser_source(vox, entry, work)!
	if source_revision(vox)! != revision { return error('Vox source revision changed during the build') }
	os.write_file(work + '/vox.c.source-revision', revision)!
}

fn llvm_bin() string {
	return os.getenv_opt('VINIX_VOX_LLVM_BIN') or { '/opt/homebrew/opt/llvm/bin' }
}

fn gcc_dir(sdk string, arch string) !string {
	directory := '${sdk}/usr/lib/gcc/${arch}-alpine-linux-musl'
	mut versions := os.ls(directory)!
	versions.sort()
	if versions.len == 0 { return error('missing GCC runtime in ${directory}') }
	return directory + '/' + versions.last()
}

fn source_revision(vox string) !string {
	return run(['git', '-C', vox, 'rev-parse', '--verify', 'HEAD'])!.trim_space()
}

fn publish_package(repo string, vox string, work string, sdk string, arch string) ! {
	revision := source_revision(vox)!
	if (os.read_file(work + '/vox.source-revision') or { '' }) != revision {
		return error('run the full and native Vox builds before packaging ${revision}')
	}
	package := os.exec(['mktemp', '-d', work + '/package.XXXXXXXX'])
	if package.exit_code != 0 { return error(package.output) }
	staging := package.output.trim_space()
	link := staging + '.link'
	mut published := false
	defer {
		if !published { os.rmdir_all(staging) or {} }
		if os.is_link(link) { os.rm(link) or {} }
	}
	voxruntime.package(repo, vox, work, sdk, arch, staging)!
	os.write_file(staging + '/usr/libexec/vinix-vox/source-revision', revision + '\n')!
	digest := sha256.sum(os.read_bytes(staging + '/usr/libexec/vinix-vox/root/usr/bin/vox')!).hex()
	os.write_file(staging + '/usr/libexec/vinix-vox/browser-sha256', digest + '\n')!
	if (os.read_file(work + '/vox.source-revision') or { '' }) != revision
		|| source_revision(vox)! != revision {
		return error('Vox build changed during packaging')
	}
	os.symlink(os.file_name(staging), link)!
	os.rename_dir(link, work + '/preinstall')!
	published = true
	println('Native Vox package ${revision} (${arch}): ${work}/preinstall')
}

// Also usable after a separately recorded successful compiler invocation.
// Keep the same allocator and ABI-header checks as the normal full build.
fn finish_browser_source(vox string, entry string, work string) ! {
	path := work + '/vox.c'
	generated := os.read_file(path)!
	if !generated.trim_space().ends_with('// THE END.') {
		return error('incomplete generated browser source')
	}
	if !generated.contains('CUSTOM_DEFINE_prealloc') || !generated.contains('prealloc_realloc_copy_size') || !generated.contains('closure_metadata_enter') {
		return error('cross-generated browser is missing its arena allocator')
	}
	mut result := generated
	if !generated.contains('layout__vinix_native_button(') || !generated.contains('gg__Context__draw_native_button(') {
		return error('cross-generated browser is missing native document controls')
	}
	for base in [vox, entry] {
		result = result.replace('#include "' + base + '/native/include/native_browser_tab_process_linux.h"',
			'#include "' + work + '/include/native-tabs.h"')
			.replace('#include "' + base + '/native/include/native_window_identity_linux.h"',
				'#include "' + work + '/include/native-tabs.h"')
			.replace('#include "' + base + '/browserjs/worker_process.h"',
				'#include "' + work + '/include/worker_process.h"')
	}
	os.write_file(path, result)!
	println('Generated ' + work + '/vox.c')
}

fn stage_browser_source(vox string, work string) !string {
	entry := work + '/browser-source'
	if os.exists(entry) { os.rmdir_all(entry)! }
	os.mkdir_all(entry + '/browserapp')!
	for name in os.ls(vox)! {
		if name in ['browserapp', 'native', 'layout', 'paint', 'processmetrics', 'main.v', '.git'] { continue }
		os.symlink(vox + '/' + name, entry + '/' + name)!
	}
	os.symlink(work + '/modules/processmetrics', entry + '/processmetrics')!
	os.mkdir_all(entry + '/layout')!
	for name in os.ls(vox + '/layout')! {
		if name != 'paint_transport.v' {
			os.symlink(vox + '/layout/' + name, entry + '/layout/' + name)!
		}
	}
	transport := os.read_file(vox + '/layout/paint_transport.v')!
	native_control := '\t\t\tchromium_native_text_control(box)'
	unselected := "\t\t\tkind: 'draw_text'\n\t\t\tx: run_left\n\t\t\ty: first.y"
	selected := "\t\tkind: 'draw_text'\n\t\tx: fragment.x\n\t\ty: fragment.y"
	for marker in [native_control, unselected, selected] {
		if transport.count(marker) != 1 { return error('unsupported native document paint transport: ' + marker) }
	}
	os.write_file(entry + '/layout/paint_transport.v', transport
		.replace(native_control, "\t\t\tif native := vinix_native_button(box) { native } else { chromium_native_text_control(box) }")
		.replace(unselected, unselected + '\n\t\t\tglyph_translation_y: text_fragment_paint_top(first) + first.baseline')
		.replace(selected, selected + '\n\t\tglyph_translation_y: text_fragment_paint_top(fragment) + fragment.baseline'))!
	os.cp(os.dir(@FILE) + '/layout/native_controls.v', entry + '/layout/vinix_native_controls.v')!
	controls := os.read_file(vox + '/layout/chromium_native_text_controls.v')!
	control_marker := '\tsnapped := pixel_snapped_layout_rect(rect)\n\tinset := scale / 2'
	if controls.count(control_marker) != 1 { return error('unsupported native control painting') }
	os.rm(entry + '/layout/chromium_native_text_controls.v')!
	os.write_file(entry + '/layout/chromium_native_text_controls.v', controls.replace(control_marker,
		"\tif kind.starts_with('vinix_button') {\n\t\tcommands << PaintCommand{kind: kind, x: rect.x, y: rect.y, width: rect.width, height: rect.height, opacity: opacity}\n\t\treturn\n\t}\n" + control_marker))!
	os.mkdir_all(entry + '/native')!
	for name in os.ls(vox + '/native')! {
		if name != 'replay_scratch.v' {
			os.symlink(vox + '/native/' + name, entry + '/native/' + name)!
		}
	}
	// The existing replay arena covers paint commands only. Timers and document
	// preparation remain outside it; persistent portable image slots keep their
	// own lifetime, just as the native renderer's caches do.
	replay := os.read_file(vox + '/native/replay_scratch.v')!
	if replay.count('$if macos {') != 1 { return error('unsupported replay arena') }
	os.write_file(entry + '/native/replay_scratch.v', replay.replace('$if macos {', '$if macos || ui2_headless ? {')
		.replace('&& app.ctx.native_rendering', '&& (app.ctx.native_rendering || ui2.native_chrome_ready())')
		.replace('import platform', 'import platform\nimport ui2'))!
	main_source := os.read_file(vox + '/main.v')!
	if main_source.count('import gg\n') != 1 || main_source.count("\t\tprintln('Ladybird V smoke check passed')") != 1 {
		return error('unsupported browser native checks entrypoint')
	}
	text_raster := '\t\t\t\t\t\t\t$if linux {\n\t\t\t\t\t\t\t\tapp.draw_portable_shadow'
	text_top := '\t\t\t\ttext_y := $if macos { native_text_draw_y(y, h) } $else { y }'
	if main_source.count(text_top) != 2 || main_source.count("\t\t'draw_text' {\n\t\t\t{") != 1 {
		return error('unsupported native text baseline replay')
	}
	if main_source.count(text_raster) != 1 { return error('unsupported portable text replay') }
	// Native labels are painted by the compositor's Roboto coverage atlas.
	os.write_file(entry + '/main.v', main_source
		.replace('import gg\n', 'import gg\nimport ui2\n')
		.replace("\t\tprintln('Ladybird V smoke check passed')", "\t\tvinix_document_checks()\n\t\tprintln('Ladybird V smoke check passed')")
		.replace("\t\t'draw_text' {\n\t\t\t{", "\t\t'vinix_button', 'vinix_button_disabled' {\n\t\t\tapp.ctx.draw_native_button(x, y, w, h, command.kind == 'vinix_button')\n\t\t}\n\t\t'draw_text' {\n\t\t\t{")
		.replace(text_top, text_top.replace('text_y :=', 'mut text_y :=') + '\n\t\t\t\t$if ui2_headless ? {\n\t\t\t\t\t_, baseline_y := paint_screen_point(*command, command.glyph_translation_x, command.glyph_translation_y, page_x, page_y, scroll_y)\n\t\t\t\t\ttext_y = baseline_y - f32(ui2.native_text_ascent(font_size, command.bold, command.mono))\n\t\t\t\t}')
		.replace(text_raster, text_raster.replace('$if linux {', '$if linux && !ui2_headless ? {')))!
	for name in os.ls(vox + '/browserapp')! {
		if name == 'browser_chrome_portable.v' { continue }
		os.symlink(vox + '/browserapp/' + name, entry + '/browserapp/' + name)!
	}
	source := os.read_file(vox + '/browserapp/browser_chrome_portable.v')!
	os.cp(os.dir(@FILE) + '/../../tests/vox/document_checks.v', entry + '/browserapp/vinix_document_checks.v')!
	marker := '\t\t\tapp.browser_chrome = chrome'
	if source.count(marker) != 1 { return error('unsupported portable browser chrome') }
	patched := source.replace(marker,
		'\t\t\tchanged := browser_chrome_requires_update(app.browser_chrome, chrome)\n' + marker)
		.replace('\t\t\tapp.sync_browser_tab_loading_animation(chrome)',
			'\t\t\tapp.sync_browser_tab_loading_animation(chrome)\n\t\t\tif !changed && ui2.native_chrome_ready() { return }')
	os.write_file(entry + '/browserapp/browser_chrome_portable.v', patched)!
	stage_paint(vox, entry)!
	return entry
}

fn stage_paint(vox string, entry string) ! {
	directory := entry + '/paint'
	os.mkdir_all(directory)!
	for name in os.ls(vox + '/paint')! {
		if name in ['portable_affine_image.v', 'portable_image_sampler.v', 'portable_rounded_image.v'] { continue }
		os.symlink(vox + '/paint/' + name, directory + '/' + name)!
	}
	os.cp(@DIR + '/paint/portable_affine_image.v', directory + '/portable_affine_image.v')!
	os.write_file(directory + '/portable_image_sampler.v', 'module main\nfn release_portable_nearest_sampler() {}\n')!
	rounded := os.read_file(vox + '/paint/portable_rounded_image.v')!
	marker := 'fn (mut app BrowserApp) draw_portable_image_clip_spans('
	if !rounded.contains(marker) { return error('unsupported rounded image painting') }
	os.write_file(directory + '/portable_rounded_image.v', rounded.all_before(marker).replace('import math\n', '') +
		'fn (mut app BrowserApp) draw_portable_image_clip_spans(_ gg.DrawImageConfig, _ painting.IntRect, _ cpuraster.RoundedClipGeometry, _ ?PortableBitmapStream, _ bool) bool { return false }\n')!
}

fn wrap_runtime(source string, signature string, before string, after string) !string {
	marker := signature + ' {'
	start := source.index(marker) or { return error('unsupported closure runtime: ' + signature) }
	body := start + marker.len
	end := body + (source[body..].index('\n}') or { return error('missing closure function end') })
	return source[..body] + '\n' + before + source[body..end] + '\n' + after + source[end..]
}

// V replacement for Vox's prepare_prealloc_runtime.py. Keep its bounded
// realloc and persistent closure metadata protections without changing V.
fn stage_prealloc(v string, vox string, work string) !string {
	vroot := os.dir(os.real_path(v))
	builtin := vroot + '/vlib/builtin'
	mut files := map[string]string{}
	for name in os.ls(builtin)! {
		if os.is_file(builtin + '/' + name) { files[name] = os.read_file(builtin + '/' + name)! }
	}
	for name in os.ls(builtin + '/closure')! {
		if os.is_file(builtin + '/closure/' + name) {
			files['closure/' + name] = os.read_file(builtin + '/closure/' + name)!
		}
	}
	if !files['allocation.c.v'].contains('prealloc_realloc_copy_size(') {
		old := 'new_ptr = malloc(n)\n\t\t\tC.memcpy(new_ptr, b, n)'
		if files['allocation.c.v'].count(old) != 1 {
			return error('unsupported prealloc realloc implementation')
		}
		files['allocation.c.v'] = files['allocation.c.v'].replace(old,
			'copy_size := prealloc_realloc_copy_size(b, n)\n\t\t\tnew_ptr = malloc(n)\n\t\t\tif copy_size > 0 { C.memcpy(new_ptr, b, copy_size) }')
		files['prealloc.c.v'] += '\n' + os.read_file(vox + '/tools/prealloc_runtime/bounded_realloc.c.v')!.all_after('module builtin\n')
	}
	if !files['prealloc.c.v'].contains('fn prealloc_realloc_copy_size(') {
		return error('bounded prealloc realloc helper is missing')
	}
	files['closure/closure_prealloc_metadata.c.v'] = os.read_file(vox + '/tools/prealloc_runtime/closure_prealloc_metadata.c.v')!
	files['closure/closure.c.v'] = wrap_runtime(files['closure/closure.c.v'], 'fn closure_init_body()',
		'\tclosure_metadata_enter()\n', '\tclosure_metadata_leave()\n')!
	for name in ['closure/closure_nix.c.v', 'closure/closure_windows.c.v'] {
		files[name] = wrap_runtime(files[name], 'fn closure_mtx_lock_platform()', '', '\tclosure_metadata_enter()\n')!
		files[name] = wrap_runtime(files[name], 'fn closure_mtx_unlock_platform()', '\tclosure_metadata_leave()\n', '')!
	}
	files['c_headers_compat_nix.c.v'] += '\n#include "@VEXEROOT/vlib/os/execute_capture_legacy.h"\n'
	compiler_hash := sha256.sum(os.read_bytes(v)!).hex()
	mut names := files.keys()
	names.sort()
	mut inventory := compiler_hash + '\tcompiler\n'
	for name in names { inventory += sha256.sum(files[name].bytes()).hex() + '\t' + name + '\n' }
	target := work + '/prealloc-' + sha256.sum(inventory.bytes()).hex()
	if os.is_file(target + '/receipt.tsv') {
		if os.read_file(target + '/receipt.tsv')! != inventory || sha256.sum(os.read_bytes(target + '/v')!).hex() != compiler_hash {
			return error('modified staged prealloc runtime: ' + target)
		}
		for name in names {
			if os.read_file(target + '/vlib/builtin/' + name)! != files[name] {
				return error('modified prealloc file: ' + name)
			}
		}
		return target + '/v'
	}
	if os.exists(target) { return error('incomplete staged prealloc runtime: ' + target) }
	os.mkdir_all(target + '/vlib/builtin/closure')!
	for name in names { os.write_file(target + '/vlib/builtin/' + name, files[name])! }
	for name in os.ls(builtin)! {
		if os.is_dir(builtin + '/' + name) && name != 'closure' {
			os.symlink(builtin + '/' + name, target + '/vlib/builtin/' + name)!
		}
	}
	for name in os.ls(vroot + '/vlib')! {
		if name != 'builtin' { os.symlink(vroot + '/vlib/' + name, target + '/vlib/' + name)! }
	}
	for name in ['thirdparty', 'cmd', 'v.mod'] {
		os.symlink(vroot + '/' + name, target + '/' + name)!
	}
	os.cp(v, target + '/v')!
	os.chmod(target + '/v', 0o755)!
	os.write_file(target + '/receipt.tsv', inventory)!
	println('Prepared bounded arena runtime: ' + target)
	return target + '/v'
}

fn build_glvnd(work string, sdk string, arch string) ! {
	archive := work + '/downloads/libglvnd-1.7.0-release.tar.gz'
	if !os.is_file(archive) {
		run(['curl', '-fL', '--retry', '3', '-o', archive,
			'https://gitlab.freedesktop.org/glvnd/libglvnd/uploads/c24806c283070dc70700234ca8ffacf8/libglvnd-1.7.0.tar.gz']) or {
			run(['curl', '-fL', '--retry', '3', '-o', archive,
				'https://distcache.FreeBSD.org/ports-distfiles/libglvnd-1.7.0.tar.gz'])!
		}
	}
	if sha256.sum(os.read_bytes(archive)!).hex() != '13ae5bb99a5a2869fbe00aadb49b21fd9c13dfbf59844b0f88d521098094d44a' {
		return error('libglvnd release SHA-256 mismatch')
	}
	source := work + '/glvnd-source'
	if !os.is_file(source + '/configure') {
		os.mkdir_all(source)!
		run(['tar', '-xzf', archive, '-C', source, '--strip-components=1'])!
	}
	llvm := llvm_bin()
	gcc := gcc_dir(sdk, arch)!
	old := os.getwd()
	os.chdir(source)!
	defer { os.chdir(old) or {} }
	if !os.is_file(source + '/Makefile') {
		println(run(['env',
			'CC=${llvm}/clang --target=${arch}-linux-musl --sysroot=${sdk} --gcc-install-dir=${gcc} -fuse-ld=lld',
			'CXX=${llvm}/clang++ --target=${arch}-linux-musl --sysroot=${sdk} --gcc-install-dir=${gcc} -fuse-ld=lld',
			'AR=' + llvm + '/llvm-ar', 'RANLIB=' + llvm + '/llvm-ranlib', 'NM=' + llvm + '/llvm-nm',
			'CFLAGS=-O2 -fPIC', 'PYTHON=:', './configure', '--build=aarch64-apple-darwin',
			'--host=${arch}-linux-musl', '--prefix=/usr', '--libdir=/usr/lib', '--disable-x11',
			'--disable-glx', '--disable-gles1', '--enable-gles2', '--enable-egl', '--disable-opengl',
			'--disable-asm'])!)
	}
	result := guarded(['make', '-j4'])!
	print(result.output)
	if result.exit_code != 0 { return error('libglvnd build failed') }
	println(run(['make', 'DESTDIR=' + work + '/glvnd', 'install'])!)
}

fn stage_native_host(repo string, vox string, work string, v string) ! {
	modules := work + '/modules'
	metrics := modules + '/processmetrics'
	if os.exists(metrics) { os.rmdir_all(metrics)! }
	os.mkdir_all(metrics)!
	for name in os.ls(vox + '/processmetrics')! {
		if name.ends_with('_test.v') || name == 'memory_linux.v' { continue }
		os.symlink(vox + '/processmetrics/' + name, metrics + '/' + name)!
	}
	os.cp(repo + '/build-support/vox/processmetrics/memory.v', metrics + '/vinix_memory.v')!
	vroot := os.dir(os.real_path(v))
	for name in ['gg', 'sokol/sapp', 'sokol/gfx'] { os.mkdir_all(modules + '/' + name)! }
	for name in ['gg.v', 'enums.v', 'color.v', 'image.v'] {
		os.cp(vroot + '/vlib/gg/' + name, modules + '/gg/' + name)!
	}
	image_source := modules + '/gg/image.v'
	os.write_file(image_source, os.read_file(image_source)!.replace('pub fn (mut ctx Context) cache_image(img Image) int {',
		'pub fn (mut ctx Context) cache_image(img Image) int {\n\tprevious := ctx.native_cache_enter()\n\tdefer { ctx.native_cache_leave(previous) }'))!
	os.cp(repo + '/build-support/vox/gg/backend.v', modules + '/gg/backend.v')!
	for name in ['sapp', 'gfx'] {
		os.cp(repo + '/build-support/vox/' + name + '/backend.v', modules + '/sokol/' + name + '/backend.v')!
	}
	mut enums := os.read_file(vroot + '/vlib/sokol/sapp/enums.c.v')!
	for index, name in ['DEFAULT', 'ARROW', 'IBEAM', 'CROSSHAIR', 'POINTING_HAND', 'RESIZE_EW',
		'RESIZE_NS', 'RESIZE_NWSE', 'RESIZE_NESW', 'RESIZE_ALL', 'NOT_ALLOWED'] {
		enums = enums.replace('C.SAPP_MOUSECURSOR_' + name, index.str())
	}
	os.write_file(modules + '/sokol/sapp/enums.v', enums)!
	os.cp(repo + '/build-support/vox/ui2/embed.v', modules + '/ui2/ui/vox_native_embed.v')!
	stage_font_metrics(repo, modules + '/ui2/ui/vox_native_font_metrics.v')!
	backend := modules + '/ui2/ui/vinix_headless_backend.v'
	text := os.read_file(backend)!
		.replace('import math.bits', 'import gg\nimport math.bits')
		.replace('\t\t\t\tvinix_targets = map[string]VinixTarget{}', '')
		.replace('\t\t\t\tvinix_hit_targets = []VinixTarget{}', '')
		.replace('\t\t\t\tvinix_scroll_targets = []VinixScrollTarget{}', '')
		.replace('fn vinix_runtime_element(element Element, off_x f64, off_y f64) Element {',
			'fn vinix_runtime_element(element Element, off_x f64, off_y f64) Element {\n\tstate_previous := gg.native_state_enter()')
		.replace('\tabsolute_frame := Rect{', '\tgg.native_state_leave(state_previous)\n\tabsolute_frame := Rect{')
		.replace('vinix_text_values[element.id] = element.text.clone()', 'if element.id !in vinix_text_values || vinix_text_values[element.id] != element.text { vinix_text_values[element.id] = element.text.clone() }')
		.replace('vinix_scroll_values[element.id] = offset', 'native_scroll_state(element.id, offset)')
		.replace('for vinix_running {', 'for vinix_running {\n\t\tmessage_scope := native_message_begin()')
		.replace('\t\tmatch command {', '\t\tnative_message_leave(message_scope)\n\t\tmatch command {')
		.replace('\n\t}\n\tos.fd_close(request_fd)', '\n\t\tnative_message_finish(message_scope)\n\t}\n\tos.fd_close(request_fd)')
		.replace('\t\t\t\tmut encoded := []u8{cap: 16 * 1024}\n\t\t\t\tvinix_encode_element(root, mut encoded)\n\t\t\t\tvinix_send_response(response_fd, true, state, encoded)\n\t\t\t\tunsafe { encoded.free() }', '\t\t\t\tnative_send_tree(response_fd, state, root)')
		.replace('\t\t\t\tnative_send_tree(response_fd, state, root)', '\t\t\t\tnative_send_tree(response_fd, state, root)\n\t\t\t\tgg.native_runtime_end()')
		.replace('\t\t\t.poll {', '\t\t\t.poll {\n\t\t\t\tvinix_refresh_requested = true')
		.replace('fn vinix_handle_key(input string) {', 'fn vinix_handle_key(input string) {\n\tif native_key_input(input) { return }')
		.replace('\t\t\t\t\tvinix_handle_pointer(vinix_take_i32(payload, 0),', '\t\t\t\t\tnative_pointer(vinix_take_i32(payload,0),vinix_take_i32(payload,4),vinix_take_i32(payload,8),vinix_pointer_x,vinix_pointer_y)\n\t\t\t\t\tvinix_handle_pointer(vinix_take_i32(payload, 0),')
	os.write_file(backend, text)!
	os.mkdir_all(work + '/include')!
	os.write_file(work + '/include/native-tabs.h', '#pragma once\nvoid vox_tab_x11_frame(void*, unsigned long, double*);\nvoid vox_tab_x11_show(void*, unsigned long, int, double, double, double, double);\nstatic inline int vox_tab_x11_focus(void *display, unsigned long window) { return 0; }\nstatic inline void vox_x11_set_window_process(void *display, unsigned long window) {}\n')!
	os.write_file(work + '/include/worker_process.h',
		'#include <spawn.h>\nint vox_native_worker_close_actions(void *, int);\n' +
			os.read_file(vox + '/browserjs/worker_process.h')!
				.replace('posix_spawn_file_actions_addclosefrom_np', 'vox_native_worker_close_actions'))!
}

// Use exactly the compositor's face-selection metrics for label line boxes;
// coverage stays in the desktop, rather than duplicating its atlases in Vox.
fn stage_font_metrics(repo string, output string) ! {
	source := os.read_file(repo + '/desktop/font_data.v')!
	mut entries := []string{}
	for section in source.split('const face_')[1..] {
		mut fields := map[string]string{}
		for line in section.all_before('metrics:').split_into_lines() {
			parts := line.trim_space().split(':')
			if parts.len == 2 { fields[parts[0]] = parts[1].trim_space() }
		}
		if fields['raster_scale'] != '1' { continue }
		entries << 'NativeFontMetrics{size: ${fields['size']}, bold: ${fields['bold']}, mono: ${fields['mono']}, ascent: ${fields['ascent']}, height: ${fields['ascent'].int() + fields['descent'].int()}}'
	}
	if entries.len == 0 { return error('desktop font metrics are missing') }
	os.write_file(output, 'module ui2\nstruct NativeFontMetrics { size int\n bold bool\n mono bool\n ascent int\n height int }\n' +
		'const native_font_metrics = [\n' + entries.join(',\n') + '\n]\n' +
		'fn native_text_metrics(size int, bold bool, mono bool) NativeFontMetrics {\nmut selected := NativeFontMetrics{}\nmut best := 1 << 30\nfor face in native_font_metrics {\nmut score := if face.size > size { face.size - size } else { size - face.size }\nif face.mono != mono { score += 100000 }\nif face.bold != bold { score += 1000 }\nif score < best { best = score\nselected = face }\n}\nreturn selected\n}\n' +
		'fn native_text_line_height(size int, bold bool, mono bool) int { return native_text_metrics(size, bold, mono).height }\n' +
		'pub fn native_text_ascent(size int, bold bool, mono bool) int { return native_text_metrics(size, bold, mono).ascent }\n')!
}

fn extras(repo string, vox string, work string, sysroot string, v string, sdk string, arch string, varch string) ! {
	llvm := llvm_bin()
	vroot := os.dir(os.real_path(v))
	process_runtime := vroot + '/vlib/os/execute_capture_nix.c'
	base := ['--target=${arch}-linux-musl', '--sysroot=' + sdk, '--gcc-install-dir=' + gcc_dir(sdk, arch)!,
		'-I' + sysroot + '/usr/include', '-I' + vroot + '/thirdparty/stb_image',
		'-I' + vroot + '/thirdparty/fontstash', '-D_GNU_SOURCE',
		'-D__vinix__', '-ffunction-sections', '-fdata-sections', '-w']
	run([llvm + '/clang', ...base, '-O1', '-c', vroot + '/thirdparty/stb_image/stbi.c', '-o',
		work + '/stbi.o'])!
	run([v, '-memory-limit', '10G', '-os', 'linux', '-arch', varch, '-gc', 'none', '-d',
		'no_backtrace', '-d', 'no_segfault_handler', '-o', work + '/guest.c',
		repo + '/tests/vox/guest.v'])!
	run([llvm + '/clang', ...base, '-static', '-fuse-ld=lld', '-O1', work + '/guest.c', process_runtime, '-lm',
		'-lpthread', '-o', work + '/init'])!
	run([v, '-memory-limit', '10G', '-os', 'linux', '-arch', varch, '-gc', 'none', '-d',
		'no_backtrace', '-d', 'no_segfault_handler', '-o', work + '/launcher.c',
		repo + '/build-support/vox/run.v'])!
	run([llvm + '/clang', ...base, '-static', '-fuse-ld=lld', '-O1', work + '/launcher.c', process_runtime, '-lm',
		'-lpthread', '-o', work + '/launcher'])!
	if os.args.len > 1 && os.args[1] == 'checks' {
		compiler := stage_prealloc(v, vox, work)!
		run_in(os.dir(compiler), [compiler, '-memory-limit', '10G', '-os', 'linux', '-arch', varch,
			'-gc', 'none', '-prealloc', '-enable-globals', '-d', 'ui2_headless', '-d',
			'ui2_custom_rendering', '-d', 'no_backtrace', '-d', 'no_segfault_handler', '-path',
			work + '/modules|@vlib|@vmodules', '-o', work + '/native-tests.c',
			repo + '/tests/vox/host/host_test.v'])!
		run([llvm + '/clang', ...base, '-static', '-fuse-ld=lld', '-O1', work + '/native-tests.c',
			work + '/stbi.o', process_runtime, vroot + '/vlib/fontstash/fontstash_impl.c',
			'-lm', '-lpthread', '-o', work + '/native-tests'])!
	}
}

fn native(repo string, work string, sysroot string, sdk string, arch string, varch string, v string) ! {
	llvm := llvm_bin()
	gcc := gcc_dir(sdk, arch)!
	vroot := os.dir(os.real_path(v))
	os.mkdir_all(work + '/include')!
	os.write_file(work + '/include/execinfo.h', '#pragma once\nint backtrace(void **, int);\nchar **backtrace_symbols(void *const *, int);\nvoid backtrace_symbols_fd(void *const *, int, int);\n')!
	common := ['--target=${arch}-linux-musl', '--sysroot=' + sdk, '--gcc-install-dir=' + gcc,
		'-I' + work + '/include', '-I' + sysroot + '/usr/include',
		'-I' + sysroot + '/usr/include/harfbuzz', '-I' + sysroot + '/usr/include/freetype2',
		'-I' + sysroot + '/usr/include/glib-2.0', '-I' + sysroot + '/usr/lib/glib-2.0/include',
		'-I' + sysroot + '/usr/include/webkitgtk-4.1', '-I' + work + '/glvnd/usr/include',
		'-DEGL_NO_PLATFORM_SPECIFIC_TYPES', '-I' + vroot + '/thirdparty/stb_image',
		'-I' + vroot + '/thirdparty/fontstash',
		'-D_GNU_SOURCE', '-D__vinix__',
		// Native YUV painting needs the GPU renderer; this host provides CPU RGBA.
		'-Dnative_webp_yuv_paint_supported=gfx__is_valid', '-ffunction-sections', '-fdata-sections',
		'-w']
	println('Compiling Vox for native Vinix')
	stamp := work + '/vox.o.sha256'
	fingerprint := sha256.sum(os.read_bytes(work + '/vox.c')!).hex()
	mut browser_flags := common.clone()
	// This compiler retains vlib's Brotli helper but emits its V name despite
	// the export attribute. Bind the C spelling to that exact retained helper.
	// MSan's __msan_unpoison selection remains owned by vlib's preprocessor.
	generated := os.read_file(work + '/vox.c')!
	if generated.contains('void compress__brotli__unpoison_noop(')
		&& !generated.contains('void v_brotli_unpoison_noop(') {
		browser_flags << '-Dv_brotli_unpoison_noop=compress__brotli__unpoison_noop'
	}
	// The amd64 SDK's musl predates roundeven. Use Vox's V rounding fallback
	// when Clang would otherwise lower its builtin to that libc symbol.
	if arch == 'x86_64' && generated.contains('double math__round_to_even(') {
		browser_flags << '-D__builtin_roundeven=math__round_to_even'
	}
	flags_stamp := work + '/vox.o.flags'
	if !os.is_file(work + '/vox.o') || (os.read_file(stamp) or { '' }) != fingerprint || (os.read_file(flags_stamp) or { '' }) != browser_flags.join('\n') {
		run([llvm + '/clang', ...browser_flags, '-O0', '-c', work + '/vox.c', '-o', work + '/vox.o'])!
		os.write_file(stamp, fingerprint)!
		os.write_file(flags_stamp, browser_flags.join('\n'))!
	}
	run(['env', 'V=' + v, repo + '/build-support/compile-v-module', repo + '/desktop/execinfocore',
		work + '/execinfo.c', '--arch', varch])!
	run([llvm + '/clang', ...common, '-O1', '-c', work + '/execinfo.c', '-o',
		work + '/execinfo.o'])!
	run([llvm + '/clang', ...common, '-O1', '-c', vroot + '/vlib/os/execute_capture_nix.c',
		'-o', work + '/execute_capture.o'])!
	println('Linking Vox')
	graphics := work + '/glvnd/usr/lib'
	mut runtime_sources := [vroot + '/vlib/fontstash/fontstash_impl.c']
	brotli_msan := vroot + '/vlib/compress/brotli/brotli_msan.c'
	if os.is_file(brotli_msan) { runtime_sources << brotli_msan }
	println(run([llvm + '/clang', ...common, '-fuse-ld=lld', '-Wl,--gc-sections',
		'-Wl,--error-limit=0', '-Wl,-rpath-link,' + sysroot + '/usr/lib',
		'-Wl,-rpath-link,' + sysroot + '/lib', work + '/vox.o', work + '/execinfo.o',
		work + '/execute_capture.o', work + '/stbi.o', ...runtime_sources,
		'-L' + graphics, '-Wl,-rpath-link,' + graphics, '-lEGL', '-lGLESv2',
		'-L' + sysroot + '/usr/lib', '-L' + sysroot + '/lib', '-lharfbuzz', '-lfontconfig', '-lfreetype',
		'-licuuc', '-licui18n', '-lglib-2.0', '-lgobject-2.0', '-ljavascriptcoregtk-4.1',
		'-lbrotlidec', '-lbrotlicommon', '-lssl', '-lcrypto', '-lcurl', '-lwebp',
		'-lwebpdemux', '-ljpeg', '-lz', '-lpthread', '-lm', '-o', work + '/vox'])!)
}
