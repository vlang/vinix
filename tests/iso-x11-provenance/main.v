// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore

const xauth_path = '/usr/bin/xauth'
const xclock_path = '/usr/bin/xclock'
const gl_path = '/usr/lib/libGL.so.1.2.0'

struct ProvenanceImage {
	alpine_x11            apkprovenance.Layer
	alpine_x11_legacy_glx apkprovenance.Layer
}

struct ProvenanceManifest {
	image ProvenanceImage
}

fn command(executable string, args []string) !string {
	mut child := os.new_process(executable)
	defer { child.close() }
	child.set_args(args)
	child.set_redirect_stdio_merged()
	child.run()
	output := child.stdout_slurp()
	child.wait()
	if child.code != 0 { return error('${os.file_name(executable)} failed: ${output}') }
	return output
}

fn fixture_archive(path string, staging string) ! {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	for name in [xauth_path, gl_path, apkprovenance.x11_receipt_path,
		apkprovenance.x11_legacy_glx_receipt_path] {
		bytes := os.read_bytes(staging + name)!
		archive.add(tarcore.Member{ name: name[1..], size: bytes.len }, bytes)!
	}
	replacement := 'fixture replacement for xclock'.bytes()
	archive.add(tarcore.Member{ name: xclock_path[1..], size: replacement.len }, replacement)!
	archive.finish()!
	archive.close_checked()!
}

fn verify_layer(layer apkprovenance.Layer, receipt string, mirror string, matches map[string][]string) ! {
	if layer.receipt_sha256 != sha256.hexhash(receipt) || layer.mirror != mirror {
		return error('wrong receipt bytes or mirror for ${mirror}')
	}
	mut seen := 0
	for item in layer.packages {
		if wanted := matches[item.package.name] {
			if item.matching_files != wanted || item.package.license == '' {
				return error('unexpected package matches or license for ${item.package.name}')
			}
			seen++
		}
	}
	if seen != matches.len { return error('missing package in ${mirror} provenance') }
}

fn qualify(manifest_tool string, architecture string, staging string, state string) ! {
	if architecture !in ['aarch64', 'x86_64'] || os.exists(state) {
		return error('expected a supported architecture and a new state directory')
	}
	xorriso := os.find_abs_path_of_executable('xorriso')!
	git := os.find_abs_path_of_executable('git')!
	compiler := os.find_abs_path_of_executable('v')!
	root := command(git, ['rev-parse', '--show-toplevel'])!.trim_space()
	commit := command(git, ['rev-parse', 'HEAD'])!.trim_space()
	iso_root := os.join_path(state, 'iso-root')
	os.mkdir_all(os.join_path(iso_root, 'boot'))!
	fixture_archive(os.join_path(iso_root, 'boot', 'initramfs.tar.gz'), staging)!
	iso := os.join_path(state, 'x11-provenance.iso')
	assembly_log := command(xorriso, ['-as', 'mkisofs', '-o', iso, iso_root])!
	os.write_file(os.join_path(state, 'assembly.log'), assembly_log)!
	args := ['record', iso, architecture, 'iso-preview-2026-12-01', 'preview',
		'https://github.com/vlang/vinix', root, commit, root + '/third_party/ui2', compiler]
	text := command(manifest_tool, args)!
	if text != command(manifest_tool, args)! {
		return error('image manifest changed on repeat capture')
	}
	manifest_path := os.join_path(state, 'manifest.json')
	os.write_file(manifest_path, text)!
	compiled := json2.decode[ProvenanceManifest](text)!.image
	verify_layer(compiled.alpine_x11, os.read_file(staging + apkprovenance.x11_receipt_path)!,
		'https://dl-cdn.alpinelinux.org/alpine/v3.21', {
			'xauth':   [xauth_path]
			'xclock':  []string{}
			'mesa-gl': []string{}
		})!
	verify_layer(compiled.alpine_x11_legacy_glx,
		os.read_file(staging + apkprovenance.x11_legacy_glx_receipt_path)!,
		'https://dl-cdn.alpinelinux.org/alpine/v3.20', {
			'mesa-gl': [gl_path]
		})!
	print(command(manifest_tool, ['verify', iso, manifest_path])!)
	println('${architecture}: ${compiled.alpine_x11.packages.len} X11 APKs and ${compiled.alpine_x11_legacy_glx.packages.len} legacy GLX APKs')
}

fn main() {
	if os.args.len != 5 {
		eprintln('Usage: iso-x11-provenance IMAGE_MANIFEST ARCH X11_STAGING NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3], os.args[4]) or {
		eprintln(err)
		exit(1)
	}
}
