// SPDX-License-Identifier: GPL-2.0-or-later
module main

import alpinecore
import crypto.sha256
import os

const codex_version = '0.172.0'
// From codex-package_SHA256SUMS in the pinned upstream release.
const release_sha256 = {
	'aarch64': 'faf17b8071927f33346a805dc8cb45de4e08c0d75cf0e5e68cecddca28b8861e'
	'x86_64':  '63e3b00065ed7f62166d0522e17f663cb866a31d80d03e63365482ed34a1d991'
}

fn run(program string, args []string) ! {
	mut process := os.new_process(program)
	defer { process.close() }
	process.set_args(args)
	process.run()
	process.wait()
	if process.code != 0 {
		return error('${program} ${args.join(' ')} failed (${process.code})')
	}
}

fn sha256_file(path string) !string {
	mut file := os.open(path)!
	defer { file.close() }
	mut digest := sha256.new()
	mut buffer := []u8{len: 1024 * 1024}
	for {
		count := file.read(mut buffer) or {
			if err is os.Eof { break }
			return err
		}
		if count == 0 { break }
		digest.write(buffer[..count])!
	}
	return digest.sum([]u8{}).hex()
}

fn download(url string, path string, scratch string, expected string) ! {
	if os.is_file(path) && (expected == '' || sha256_file(path)! == expected) { return }
	part := '${scratch}/download'
	run('curl', ['-fLsS', '--retry', '3', '--connect-timeout', '15', '--max-time', '600', '-o',
		part, url])!
	if expected != '' && sha256_file(part)! != expected {
		return error('Codex archive checksum mismatch: ${url}')
	}
	os.rename(part, path)!
}

fn env_or(name string, fallback string) string {
	value := os.getenv(name)
	return if value == '' { fallback } else { value }
}

fn stage_alpine(arch string, cache string, scratch string, alpine string) ! {
	base := env_or('ALPINE_MIRROR', 'https://dl-cdn.alpinelinux.org/alpine')
	branch := env_or('ALPINE_BRANCH', 'v3.21')
	mirror := if base.trim_right('/').ends_with('/${branch}') {
		base.trim_right('/')
	} else {
		'${base.trim_right('/')}/${branch}'
	}
	// Keep indexes and APKs from different branches or mirrors apart.
	repo_cache := '${cache}/${sha256.hexhash(mirror)}/${arch}'
	os.mkdir_all(repo_cache)!
	os.mkdir_all(alpine)!
	mut packages := []alpinecore.Package{}
	for repository in ['main', 'community'] {
		index := '${repo_cache}/${repository}-APKINDEX.tar.gz'
		download('${mirror}/${repository}/${arch}/APKINDEX.tar.gz', index, scratch, '')!
		run('tar', ['-xzf', index, '-C', scratch, 'APKINDEX'])!
		packages << alpinecore.parse_index('${scratch}/APKINDEX', repository)!
	}
	for package in alpinecore.resolve(packages, ['ripgrep', 'ca-certificates-bundle'])! {
		// The image supplies its own musl loader and libc.
		if package.name == 'musl' { continue }
		filename := '${package.name}-${package.version}.apk'
		archive := '${repo_cache}/${filename}'
		download('${mirror}/${package.repository}/${arch}/${filename}', archive, scratch, '')!
		run('tar', ['-xzf', archive, '-C', alpine])!
	}
}

fn copy_apk_file(alpine string, root string, path string) ! {
	destination := '${root}/${path}'
	if os.is_file(destination) && !os.is_link(destination) { return }
	mut source := os.real_path('${alpine}/${path}')
	if os.is_link(destination) {
		// Keep the already staged version when a library was installed as a
		// link. Vinix's loader needs a regular file at the SONAME path.
		target := os.readlink(destination)!
		resolved := os.real_path(if target.starts_with('/') {
			root + target
		} else {
			os.join_path(os.dir(destination), target)
		})
		if resolved.starts_with(os.real_path(root) + '/') && os.is_file(resolved) {
			source = resolved
		}
		os.rm(destination)!
	}
	os.mkdir_all(os.dir(destination))!
	os.cp(source, destination)!
}

fn launcher(path string, contents string) ! {
	if os.is_link(path) { os.rm(path)! }
	os.write_file(path, contents)!
	os.chmod(path, 0o755)!
}

fn stage(arch string, root string, build string) ! {
	default_sha := release_sha256[arch] or { return error('unsupported Codex architecture: ${arch}') }
	custom := os.getenv('VINIX_CODEX_STAGING')
	if arch == 'aarch64' && custom != '' {
		if !os.is_executable('${custom}/usr/bin/codex') {
			return error('custom Codex staging lacks an executable usr/bin/codex: ${custom}')
		}
		run('rsync', ['-a', '${custom}/', '${root}/'])!
		return
	}
	version := env_or('CODEX_VERSION', codex_version)
	if !version.bytes().all(it.is_digit() || it == `.` || it == `-`
		|| it.is_letter()) || version.starts_with('.') {
		return error('invalid Codex release version: ${version}')
	}
	expected := env_or('CODEX_SHA256', if version == codex_version { default_sha } else { '' })
	if expected == '' {
		return error('set CODEX_SHA256 for Codex ${version}/${arch}')
	}
	name := 'codex-package-${arch}-unknown-linux-musl.tar.gz'
	url := env_or('CODEX_URL', 'https://github.com/openai/codex/releases/download/rust-v${version}/${name}')
	cache := os.abs_path('${build}/downloads')
	os.mkdir_all(cache)!
	work := os.exec(['mktemp', '-d', '${cache}/.codex.XXXXXX'])
	if work.exit_code != 0 { return error(work.output) }
	scratch := work.output.trim_space()
	defer { os.rmdir_all(scratch) or {} }
	archive := '${cache}/codex-package-${version}-${arch}-unknown-linux-musl.tar.gz'
	println('==> Staging Codex CLI ${version} for ${arch}...')
	download(url, archive, scratch, expected)!
	extracted := '${scratch}/codex'
	os.mkdir_all(extracted)!
	run('tar', ['-xzf', archive, '-C', extracted])!
	npm_package := '${extracted}/package/vendor/${arch}-unknown-linux-musl'
	package := if os.is_dir(npm_package) { npm_package } else { extracted }
	for path in ['bin/codex', 'bin/codex-code-mode-host'] {
		if !os.is_executable('${package}/${path}') {
			return error('Codex package is missing ${path}')
		}
	}
	if !os.is_file('${package}/codex-package.json') {
		return error('Codex package metadata is missing')
	}
	// The upstream Linux voice host and its private libraries require glibc.
	voice := '${package}/codex-resources/voice'
	if os.is_dir(voice) { os.rmdir_all(voice)! }

	alpine := '${scratch}/alpine'
	stage_alpine(arch, cache, scratch, alpine)!
	// The bundled Linux helpers may be linked against glibc. Use ripgrep from
	// Alpine and the image's existing Alpine zsh at the upstream helper paths.
	for path in ['codex-path/rg', 'codex-resources/zsh/bin/zsh'] {
		os.mkdir_all(os.dir('${package}/${path}'))!
		if os.exists('${package}/${path}') || os.is_link('${package}/${path}') {
			os.rm('${package}/${path}')!
		}
	}
	os.symlink('/usr/bin/rg', '${package}/codex-path/rg')!
	os.symlink('/bin/zsh', '${package}/codex-resources/zsh/bin/zsh')!
	for path in ['usr/bin/rg', 'usr/lib/libgcc_s.so.1', 'usr/lib/libpcre2-8.so.0',
		'etc/ssl/certs/ca-certificates.crt'] {
		copy_apk_file(alpine, root, path)!
	}
	install := '${root}/usr/lib/codex'
	os.mkdir_all(os.dir(install))!
	if os.is_link(install) {
		os.rm(install)!
	} else if os.is_dir(install) {
		os.rmdir_all(install)!
	}
	os.rename(package, install) or { run('cp', ['-a', package, install])! }
	os.mkdir_all('${root}/usr/bin')!
	launcher('${root}/usr/bin/codex', '#!/bin/sh\n# Vinix does not provide the Linux process details used by shell snapshots.\nexec /usr/lib/codex/bin/codex -c \'features.shell_snapshot=false\' -c \'analytics.enabled=false\' "$@"\n')!
	launcher('${root}/usr/bin/codex-code-mode-host', '#!/bin/sh\nexec /usr/lib/codex/bin/codex-code-mode-host "$@"\n')!
}

fn main() {
	if os.args.len != 4 {
		eprintln('usage: stage-codex ARCH STAGING BUILD_DIR')
		exit(2)
	}
	stage(os.args[1], os.abs_path(os.args[2]), os.args[3]) or {
		eprintln('Codex staging failed: ${err}')
		exit(1)
	}
}
