// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import alpinecore
import crypto.sha256

const alpine = 'https://dl-cdn.alpinelinux.org/alpine/v3.21'
const runtime = '/usr/libexec/vinix-fusecode'
const ui2_revision = 'ce3579e70bd97d1b05e8df3231d7a88a98a22364'

fn run(args []string) ! {
	result := os.exec(args)
	if result.exit_code != 0 {
		return error('${args[0]} failed (${result.exit_code})\n${result.output}')
	}
	if result.output.len > 0 { print(result.output) }
}

fn main() {
	if os.file_name(os.args[0]) == 'vinix-fusecode-cc' {
		cross_compile() or {
			eprintln(err)
			exit(1)
		}
		return
	}
	if os.args.len == 2 && os.args[1] == '--source' {
		source := find_source() or {
			eprintln(err)
			exit(1)
		}
		println(source)
		return
	}
	if os.args.len != 8 || os.args[1] !in ['aarch64', 'x86_64'] {
		eprintln('Usage: fusecode ARCH V CLANG SYSROOT UI2 CACHE STAGING')
		exit(2)
	}
	stage() or {
		eprintln(err)
		exit(1)
	}
}

fn stage() ! {
	staging := os.abs_path(os.args[7])
	os.mkdir_all(staging)!
	old_launcher := staging + '/usr/bin/vinix-fusecode'
	if os.exists(old_launcher) || os.is_link(old_launcher) { os.rm(old_launcher)! }
	source := find_source()!
	if source == '' {
		println('==> Skipping FuseCode because its source checkout is absent')
		for file in ['/usr/bin/fusecode', '/usr/bin/assets/fusecode.png'] {
			path := staging + file
			if os.exists(path) || os.is_link(path) { os.rm(path)! }
		}
		for dir in [runtime, '/usr/share/licenses/fusecode'] {
			path := staging + dir
			if os.is_dir(path) { os.rmdir_all(path)! }
		}
		return
	}
	build(os.args[1], os.real_path(os.args[2]), os.real_path(os.args[3]),
		os.real_path(os.args[4]), source, os.real_path(os.args[5]),
		os.abs_path(os.args[6]), staging)!
}

fn find_source() !string {
	configured := os.getenv('VINIX_FUSECODE_SOURCE')
	if configured != '' {
		if !os.is_file(configured + '/ui2_app.v') {
			return error('VINIX_FUSECODE_SOURCE does not contain the FuseCode desktop source')
		}
		return os.real_path(configured)
	}
	for path in [os.dir(@FILE) + '/../../../fusecode', os.home_dir() + '/code/fusecode'] {
		if os.is_file(path + '/ui2_app.v') { return os.real_path(path) }
	}
	return ''
}

fn downloads(urls map[string]string) ! {
	mut args := ['curl', '--parallel', '--parallel-max', '12', '--fail-early',
		'-fLsS', '--retry', '2', '--connect-timeout', '15', '--max-time', '180']
	mut paths := []string{}
	for path, url in urls {
		if os.is_file(path) { continue }
		paths << path
		args << ['-o', '${path}.${os.getpid()}.partial', url]
	}
	if paths.len == 0 { return }
	defer { for path in paths { os.rm('${path}.${os.getpid()}.partial') or {} } }
	run(args)!
	for path in paths { os.mv('${path}.${os.getpid()}.partial', path)! }
}

fn unpack(arch string, cache string, lib string, dev string) ! {
	mut catalog := []alpinecore.Package{}
	for repo in ['main', 'community'] {
		dir := os.join_path(cache, arch, repo)
		os.mkdir_all(dir)!
		index := dir + '/APKINDEX.tar.gz'
		downloads({index: '${alpine}/${repo}/${arch}/APKINDEX.tar.gz'})!
		result := os.exec(['tar', '-xOzf', index, 'APKINDEX'])
		if result.exit_code != 0 { return error('Cannot read ${index}: ${result.output}') }
		catalog << alpinecore.parse_text(result.output, repo)!
	}
	dev_names := ['mesa-dev', 'sqlite-dev', 'openssl-dev']
	build_deps := catalog.filter(it.name in dev_names)
	if build_deps.len != dev_names.len { return error('FuseCode development packages are missing for ${arch}') }
	runtime_deps := alpinecore.resolve(catalog, ['mesa-gl', 'mesa-egl', 'mesa-dri-gallium', 'sqlite-libs',
		'libssl3', 'libcrypto3'])!
	mut urls := map[string]string{}
	for package in [...build_deps, ...runtime_deps] {
		if package.name == 'musl' { continue }
		name := '${package.name}-${package.version}.apk'
		urls['${cache}/${arch}/${package.repository}/${name}'] = '${alpine}/${package.repository}/${arch}/${name}'
	}
	downloads(urls)!
	for path, _ in urls {
		destination := if build_deps.any(os.file_name(path) == '${it.name}-${it.version}.apk') {
			dev
		} else {
			lib
		}
		run(['tar', '--ignore-zeros', '-xzf', path, '-C', destination])!
	}
}

fn cross_compile() ! {
	arch := os.getenv('VINIX_FUSECODE_ARCH')
	lib := os.getenv('VINIX_FUSECODE_LIB')
	dev := os.getenv('VINIX_FUSECODE_DEV')
	args := [os.getenv('VINIX_FUSECODE_CLANG'), '--target=${arch}-linux-musl',
		'--sysroot=${os.getenv('VINIX_FUSECODE_SYSROOT')}',
		'--gcc-install-dir=${os.getenv('VINIX_FUSECODE_GCC')}', '-fuse-ld=lld', '-ferror-limit=0',
		'-I${dev}/usr/include', '-L${lib}/usr/lib', '-L${lib}/lib',
		'-Wl,-rpath-link,${lib}/usr/lib:${lib}/lib', '-L${dev}/usr/lib']
	run([...args, ...os.args[1..]])!
}

fn snapshot(checkout string, revision string, dst string, archive string) ! {
	os.mkdir_all(dst)!
	run(['git', '-C', checkout, 'archive', '-o', archive, revision])!
	defer { os.rm(archive) or {} }
	run(['tar', '-xf', archive, '-C', dst])!
}

fn source_revision(checkout string) !string {
	result := os.exec(['git', '-C', checkout, 'rev-parse', '--verify', 'HEAD'])
	if result.exit_code != 0 { return error('FuseCode requires a Git checkout at ${checkout}: ${result.output}') }
	return result.output.trim_space()
}

fn bundle_key(arch string, revision string, compiler string, clang string, sysroot string) !string {
	support := os.dir(@FILE)
	mut inputs := [compiler, clang, '${sysroot}/lib/ld-musl-${arch}.so.1']
	inputs << os.walk_ext(support, '.v')
	inputs << os.walk_ext(support + '/../vinixsokol', '.v')
	inputs.sort()
	mut hashes := [arch, revision, ui2_revision, source_revision(@VEXEROOT) or { '' }]
	for path in inputs {
		hashes << sha256.hexhash(os.read_file(path)!)
	}
	return sha256.hexhash(hashes.join('\n'))
}

fn install_bundle(bundle string, key string, staging string) ! {
	target := staging + runtime
	marker := target + '/build-key'
	if os.read_file(marker) or { '' } == key && os.is_file(target + '/fusecode') {
		for dir in ['bin', 'share'] {
			os.mkdir_all(staging + '/usr/' + dir)!
			run(['cp', '-a', bundle + '/usr/' + dir + '/.', staging + '/usr/' + dir + '/'])!
		}
		return
	}
	if os.is_dir(target) { os.rmdir_all(target)! }
	run(['cp', '-a', bundle + '/.', staging + '/'])!
	os.write_file(marker, key)!
}

fn build(arch string, compiler string, clang string, sysroot string, fusecode string,
	ui2 string, cache string, staging string) ! {
	os.mkdir_all(cache)!
	revision := source_revision(fusecode)!
	key := bundle_key(arch, revision, compiler, clang, sysroot)!
	cached_bundle := cache + '/bundle-' + key
	if os.is_dir(cached_bundle) {
		install_bundle(cached_bundle, key, staging)!
		return
	}
	work := os.exec(['mktemp', '-d', os.join_path(cache, 'build.XXXXXX')])
	if work.exit_code != 0 { return error(work.output) }
	root := work.output.trim_space()
	defer { if os.getenv('VINIX_FUSECODE_KEEP_BUILD') != '1' { os.rmdir_all(root) or {} } }
	println('==> Building native FuseCode ${revision} for ${arch} in ${root}')
	source := root + '/source'
	modules := root + '/modules'
	lib := root + '/lib'
	dev := root + '/dev'
	os.mkdir_all(lib)!
	os.mkdir_all(dev)!
	snapshot(fusecode, revision, source, root + '/source.tar')!
	snapshot(ui2, ui2_revision, modules + '/ui2', root + '/ui2.tar')!
	patch_fusecode(source, modules)!
	unpack(arch, cache, lib, dev)!

	for file in ['libEGL.so.1', 'libGL.so.1', 'libsqlite3.so.0', 'libssl.so.3', 'libcrypto.so.3'] {
		link := dev + '/usr/lib/' + file.all_before('.so') + '.so'
		if os.is_link(link) { os.rm(link)! }
		os.symlink(lib + '/usr/lib/' + file, link)!
	}
	gcc_root := '${sysroot}/usr/lib/gcc/${arch}-alpine-linux-musl'
	mut versions := os.ls(gcc_root)!.filter(os.is_file(os.join_path(gcc_root, it, 'libgcc.a')))
	versions.sort()
	if versions.len == 0 { return error('Alpine GCC runtime is missing in ${gcc_root}') }
	cc := root + '/vinix-fusecode-cc'
	os.symlink(os.executable(), cc)!
	os.setenv('VINIX_FUSECODE_ARCH', arch, true)
	os.setenv('VINIX_FUSECODE_LIB', lib, true)
	os.setenv('VINIX_FUSECODE_DEV', dev, true)
	os.setenv('VINIX_FUSECODE_SYSROOT', sysroot, true)
	os.setenv('VINIX_FUSECODE_CLANG', clang, true)
	os.setenv('VINIX_FUSECODE_GCC', os.join_path(gcc_root, versions.last()), true)
	os.setenv('VMODULES', modules, true)
	os.setenv('VFLAGS', '', true)
	os.setenv('PKG_CONFIG_LIBDIR', dev + '/usr/lib/pkgconfig', true)
	os.setenv('PKG_CONFIG_SYSROOT_DIR', dev, true)
	repo := os.real_path(os.dir(@FILE) + '/../..')
	os.chdir(source)!
	arch_flag := if arch == 'aarch64' { 'arm64' } else { 'amd64' }
	binary := root + '/fusecode'
	run([compiler, '-nocache', '-os', 'linux', '-arch', arch_flag, '-cc', cc, '-gc', 'vgc',
		'-enable-globals', '-d', 'vinix', '-d', 'musl', '-d', 'ui2_custom_rendering',
		'-d', 'no_backtrace', '-d', 'no_segfault_handler', '-d', 'use_openssl',
		'-path', '${modules}|@vlib|${repo}', '-o', binary, '.'])!
	launcher := root + '/launcher'
	run([compiler, '-nocache', '-os', 'linux', '-arch', arch_flag, '-cc', cc, '-gc', 'none',
		'-d', 'no_backtrace', '-d', 'no_segfault_handler', '-ldflags', '-static', '-o',
		launcher, os.dir(@FILE) + '/launcher'])!

	bundle := root + '/bundle'
	target := bundle + runtime
	os.mkdir_all(target)!
	os.write_file(target + '/source-revision', revision + '\n')!
	run(['install', '-m755', binary, target + '/fusecode'])!
	run(['cp', '-a', modules + '/ui2/assets/fonts', target + '/fonts'])!
	run(['cp', '-a', lib + '/usr/lib', target + '/lib'])!
	if os.is_dir(lib + '/lib') { run(['cp', '-a', lib + '/lib/.', target + '/lib'])! }
	os.mkdir_all(target + '/dri')!
	os.cp(os.real_path(target + '/lib/xorg/modules/dri/swrast_dri.so'), target + '/dri/swrast_dri.so')!
	os.rmdir_all(target + '/lib/xorg')!
	os.mkdir_all(bundle + '/usr/bin/assets')!
	run(['install', '-m755', launcher, bundle + '/usr/bin/fusecode'])!
	run(['install', '-m644', source + '/packaging/AppIcon.png', bundle + '/usr/bin/assets/fusecode.png'])!
	license := if os.is_file(source + '/LICENSE') { 'LICENSE' } else { 'v.mod' }
	os.mkdir_all(bundle + '/usr/share/licenses/fusecode')!
	run(['install', '-m644', source + '/' + license, bundle + '/usr/share/licenses/fusecode/' + license])!
	if !os.is_dir(cached_bundle) {
		os.mv(bundle, cached_bundle) or { if !os.is_dir(cached_bundle) { return err } }
	}
	install_bundle(cached_bundle, key, staging)!
}
