// SPDX-License-Identifier: GPL-2.0-or-later
module main

import alpinecore
import os

const vendetta_revision = 'd81505db14fa82ca3fd312aab073a648c7b38fbc'
const ui2_revision = '74dff021511f871411a47dc37a778c7aa93e681a'
const alpine = 'https://dl-cdn.alpinelinux.org/alpine/v3.21'
const guest_runtime = '/usr/libexec/vinix-vendetta'

fn run(args []string) ! {
	result := os.exec(args)
	if result.exit_code != 0 {
		return error('${args[0]} failed (${result.exit_code})\n${result.output}')
	}
	if result.output != '' {
		print(result.output)
	}
}

fn checkout(url string, revision string, directory string, cache string) ! {
	if !os.is_dir(cache) {
		fetched := directory + '.git'
		run(['git', '-c', 'http.lowSpeedLimit=128', '-c', 'http.lowSpeedTime=30', 'clone', '-q',
			'--bare', url, fetched])!
		run(['git', '-C', fetched, 'cat-file', '-e', revision + '^{commit}'])!
		os.mv(fetched, cache) or {
			if !os.is_dir(cache) { return err }
		}
	}
	run(['git', 'clone', '-q', '--shared', cache, directory])!
	run(['git', '-C', directory, 'checkout', '-q', '--detach', revision])!
}

fn download_packages(urls map[string]string) ! {
	mut args := ['curl', '--parallel', '--parallel-max', '12', '--fail-early', '-fLsS', '--retry',
		'3', '--connect-timeout', '15', '--max-time', '180']
	mut paths := []string{}
	for path, url in urls {
		if os.is_file(path) { continue }
		paths << path
		args << ['-o', '${path}.${os.getpid()}.partial', url]
	}
	if paths.len == 0 { return }
	defer {
		for path in paths { os.rm('${path}.${os.getpid()}.partial') or {} }
	}
	run(args)!
	for path in paths { os.mv('${path}.${os.getpid()}.partial', path)! }
}

fn unpack_packages(arch string, cache string, dependencies string, sysroot string) ! {
	mut packages := []alpinecore.Package{}
	for repository in ['main', 'community'] {
		downloads := os.join_path(cache, repository)
		os.mkdir_all(downloads)!
		index := downloads + '/APKINDEX.tar.gz'
		download_packages({
			index: '${alpine}/${repository}/${arch}/APKINDEX.tar.gz'
		})!
		index_text := os.exec(['tar', '-xOzf', index, 'APKINDEX'])
		if index_text.exit_code != 0 {
			return error('Cannot read ${index}: ${index_text.output}')
		}
		packages << alpinecore.parse_text(index_text.output, repository)!
	}
	resolved := alpinecore.resolve(packages, ['mpv-libs', 'mesa-gl', 'mesa-dri-gallium'])!
	dev := packages.filter(it.name in ['mpv-dev', 'mesa-dev'])
	if dev.len != 2 { return error('missing Vendetta development packages for ${arch}') }
	mut urls := map[string]string{}
	for package in [...resolved, ...dev] {
		// Use Vinix's patched musl from the guest's base userland.
		if package.name == 'musl' { continue }
		name := '${package.name}-${package.version}.apk'
		urls['${cache}/${package.repository}/${name}'] = '${alpine}/${package.repository}/${arch}/${name}'
	}
	println('==> Staging Alpine Vendetta dependencies for ${arch}')
	download_packages(urls)!
	for path, _ in urls {
		root := if dev.any(os.file_name(path) == '${it.name}-${it.version}.apk') {
			sysroot
		} else {
			dependencies
		}
		run(['tar', '--ignore-zeros', '-xzf', path, '-C', root])!
	}
}

// V handles its own generated C, native companion objects and link flags.
// An explicit compiler name selects this Alpine sysroot on every host.
fn cross_compile() ! {
	arch := os.getenv('VINIX_VENDETTA_ARCH')
	dependencies := os.getenv('VINIX_VENDETTA_DEPENDENCIES')
	dev := os.getenv('VINIX_VENDETTA_DEV')
	sysroot := os.getenv('VINIX_VENDETTA_SYSROOT')
	args := [os.getenv('VINIX_VENDETTA_CLANG'), '--target=${arch}-linux-musl', '--sysroot=${sysroot}',
		'--gcc-install-dir=${os.getenv('VINIX_VENDETTA_GCC')}', '-fuse-ld=lld', '-I${dev}/usr/include',
		'-L${dev}/usr/lib', '-L${dependencies}/usr/lib', '-L${dependencies}/lib',
		'-Wl,-rpath-link,${dependencies}/usr/lib:${dependencies}/lib']
	run([...args, ...os.args[1..]])!
}

fn build(arch string, compiler string, clang string, sysroot string, cache string, staging string) ! {
	work := os.exec(['mktemp', '-d', os.join_path(cache, 'build.XXXXXX')])
	if work.exit_code != 0 { return error(work.output) }
	directory := work.output.trim_space()
	defer { os.rmdir_all(directory) or {} }
	source := os.join_path(directory, 'vendetta')
	modules := os.join_path(directory, 'modules')
	dependencies := os.join_path(directory, 'dependencies')
	dev := os.join_path(directory, 'dev')
	os.mkdir_all(modules)!
	os.mkdir_all(dependencies)!
	os.mkdir_all(dev)!
	unpack_packages(arch, cache, dependencies, dev)!
	checkout('https://gitly.divio.city/me/vendetta', vendetta_revision, source,
		cache + '/vendetta-' + vendetta_revision + '.git')!
	checkout('https://github.com/vlang/ui2.git', ui2_revision, os.join_path(modules, 'ui2'),
		cache + '/ui2-' + ui2_revision + '.git')!
	support := os.dir(@FILE) + '/backend'
	install_vinix_backend(@VEXEROOT, modules, source, support)!
	for library in ['libmpv.so.2', 'libEGL.so.1', 'libGL.so.1'] {
		name := library.all_before_last('.')
		os.rm('${dev}/usr/lib/${name}')!
		os.symlink('${dependencies}/usr/lib/${library}', '${dev}/usr/lib/${name}')!
	}

	gcc_root := '${sysroot}/usr/lib/gcc/${arch}-alpine-linux-musl'
	mut versions := os.ls(gcc_root)!.filter(os.is_file(os.join_path(gcc_root, it, 'libgcc.a')))
	versions.sort()
	if versions.len == 0 { return error('Alpine GCC runtime is missing in ${gcc_root}') }
	cc := os.join_path(directory, 'vinix-vendetta-cc')
	os.symlink(os.executable(), cc)!
	os.setenv('VINIX_VENDETTA_ARCH', arch, true)
	os.setenv('VINIX_VENDETTA_DEPENDENCIES', dependencies, true)
	os.setenv('VINIX_VENDETTA_DEV', dev, true)
	os.setenv('VINIX_VENDETTA_SYSROOT', sysroot, true)
	os.setenv('VINIX_VENDETTA_CLANG', clang, true)
	os.setenv('VINIX_VENDETTA_GCC', os.join_path(gcc_root, versions.last()), true)
	os.setenv('VMODULES', modules, true)
	os.setenv('VFLAGS', '', true)

	println('==> Building Vendetta ${vendetta_revision} for Vinix ${arch}')
	repo := os.real_path('${support}/../../..')
	os.chdir(source)!
	arch_flag := if arch == 'aarch64' { 'arm64' } else { 'amd64' }
	binary := os.join_path(directory, 'player')
	launcher := os.join_path(directory, 'launcher')
	run([compiler, '-nocache', '-os', 'linux', '-arch', arch_flag, '-cc', cc, '-gc', 'none', '-d',
		'no_backtrace', '-d', 'no_segfault_handler', '-ldflags', '-static', '-o', launcher,
		os.dir(support) + '/launcher'])!
	run([compiler, '-nocache', '-os', 'linux', '-arch', arch_flag, '-cc', cc, '-prod', '-gc', 'vgc',
		'-d', 'musl', '-d', 'vinix', '-path', '${modules}|@vlib|${repo}', '-d', 'ui2_custom_rendering',
		'-ldflags', '-Wl,-rpath,${guest_runtime}/usr/lib:${guest_runtime}/lib', '-o', binary, './src'])!

	runtime := staging + guest_runtime
	if os.is_dir(runtime) { os.rmdir_all(runtime)! }
	os.mkdir_all(runtime)!
	run(['install', '-m755', binary, runtime + '/vendetta'])!
	run(['cp', '-a', source + '/assets', runtime + '/assets'])!
	os.write_file(runtime + '/fonts.conf', '<?xml version="1.0"?>\n<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">\n<fontconfig>\n  <dir>${guest_runtime}/assets/fonts</dir>\n  <dir>/usr/share/fonts</dir>\n  <cachedir prefix="xdg">fontconfig</cachedir>\n</fontconfig>\n')!
	os.mkdir_all(runtime + '/usr/share')!
	run(['cp', '-a', dependencies + '/usr/share/alsa', runtime + '/usr/share/alsa'])!
	for lib_dir in ['usr/lib', 'lib'] {
		if os.is_dir('${dependencies}/${lib_dir}') {
			os.mkdir_all(os.dir('${runtime}/${lib_dir}'))!
			run(['cp', '-a', '${dependencies}/${lib_dir}', '${runtime}/${lib_dir}'])!
		}
	}
	// Alpine's system loader path includes /usr/lib/pulseaudio. Publish
	// libpulse's private SONAME under the main library path in this bundle.
	for name in os.ls(runtime + '/usr/lib/pulseaudio')! {
		if name.starts_with('libpulsecommon-') && name.ends_with('.so') {
			os.symlink('pulseaudio/' + name, runtime + '/usr/lib/' + name)!
		}
	}
	// Retain only the software DRI entry point from Mesa's driver directory.
	dri := runtime + '/usr/lib/dri'
	os.mkdir_all(dri)!
	os.cp(os.real_path(runtime + '/usr/lib/xorg/modules/dri/swrast_dri.so'), dri + '/swrast_dri.so')!
	os.rmdir_all(runtime + '/usr/lib/xorg')!
	os.mkdir_all(staging + '/usr/bin')!
	command := staging + '/usr/bin/vendetta'
	if os.exists(command) || os.is_link(command) { os.rm(command)! }
	run(['install', '-m755', launcher, command])!
}

fn main() {
	if os.file_name(os.args[0]) == 'vinix-vendetta-cc' {
		cross_compile() or {
			eprintln(err)
			exit(1)
		}
		return
	}
	if os.args.len != 7 || os.args[1] !in ['aarch64', 'x86_64'] {
		eprintln('Usage: vendetta ARCH V CLANG USERLAND_SYSROOT CACHE STAGING')
		exit(2)
	}
	cache := os.abs_path(os.args[5])
	staging := os.abs_path(os.args[6])
	os.mkdir_all(cache) or { panic(err) }
	build(os.args[1], os.real_path(os.args[2]), os.real_path(os.args[3]), os.real_path(os.args[4]),
		cache, staging) or {
		eprintln(err)
		exit(1)
	}
}
