// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import json2
import muslnative.muslprovenance
import os
import tarcore

struct Image {
	musl ?muslprovenance.Layer
}

struct Manifest {
	image Image
}

struct Fixture {
	architecture string
	loader       []u8
	copyright    []u8
	link         string
	receipt      string
}

fn command(executable string, args []string) os.Result {
	mut child := os.new_process(executable)
	defer { child.close() }
	child.set_args(args)
	child.set_redirect_stdio_merged()
	child.run()
	output := child.stdout_slurp()
	child.wait()
	return os.Result{ exit_code: child.code, output: output }
}

fn checked(executable string, args []string) !string {
	result := command(executable, args)
	if result.exit_code != 0 { return error('${os.file_name(executable)} failed\n${result.output}') }
	return result.output
}

fn (fixture Fixture) archive(path string, variant string) ! {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	mut loader := fixture.loader.clone()
	if variant == 'changed-loader' { loader << u8(0) }
	copyright := if variant == 'changed-notice' { 'replaced notice'.bytes() } else { fixture.copyright }
	loader_path := muslprovenance.loader_path(fixture.architecture)
	alias_path := muslprovenance.alias_path(fixture.architecture)
	archive.add(tarcore.Member{ name: loader_path[1..], size: loader.len, mode: 0o755 }, loader)!
	archive.add(tarcore.Member{
		name: alias_path[1..]
		kind: `2`
		linkname: if variant == 'changed-alias' { '/bin/false' } else { fixture.link }
	}, []u8{})!
	archive.add(tarcore.Member{
		name: muslprovenance.copyright_path[1..]
		size: copyright.len
	}, copyright)!
	if variant != 'legacy' {
		archive.add(tarcore.Member{
			name: muslprovenance.receipt_path[1..]
			size: fixture.receipt.len
		}, fixture.receipt.bytes())!
	}
	archive.finish()!
	archive.close_checked()!
}

fn qualify(tool string, architecture string, staging string, state string, commit string) ! {
	os.mkdir(state)!
	loader := muslprovenance.loader_path(architecture)
	alias := muslprovenance.alias_path(architecture)
	fixture := Fixture{
		architecture: architecture
		loader: os.read_bytes(staging + loader)!
		copyright: os.read_bytes(staging + muslprovenance.copyright_path)!
		link: os.readlink(staging + alias)!
		receipt: os.read_file(staging + muslprovenance.receipt_path)!
	}
	staged := muslprovenance.match_image(fixture.receipt, architecture, {
		loader: sha256.sum(fixture.loader).hex()
		muslprovenance.copyright_path: sha256.sum(fixture.copyright).hex()
	}, {alias: fixture.link})!
	git := os.find_abs_path_of_executable('git')!
	checkout := checked(git, ['rev-parse', '--show-toplevel'])!.trim_space()
	v_compiler := os.find_abs_path_of_executable('v')!
	xorriso := os.find_abs_path_of_executable('xorriso')!
	for variant in ['rebuilt', 'legacy', 'changed-loader', 'changed-notice', 'changed-alias'] {
		root := os.join_path(state, variant + '-root')
		os.mkdir_all(os.join_path(root, 'boot'))!
		fixture.archive(os.join_path(root, 'boot', 'initramfs.tar.gz'), variant)!
		iso := os.join_path(state, variant + '.iso')
		os.write_file(os.join_path(state, variant + '-assembly.log'),
			checked(xorriso, ['-as', 'mkisofs', '-o', iso, root])!)!
		args := ['record', iso, architecture, 'iso-preview-musl-qualification', 'preview',
			'https://github.com/vlang/vinix', checkout, commit, checkout + '/third_party/ui2', v_compiler]
		if variant.starts_with('changed-') {
			result := command(tool, args)
			os.write_file(os.join_path(state, variant + '-refused.log'), result.output)!
			component := match variant {
				'changed-loader' { 'loader' }
				'changed-notice' { 'copyright notice' }
				else { 'loader alias' }
			}
			if result.exit_code == 0 || !result.output.contains('musl ${component} differs from its provenance receipt') {
				return error('expected the image recorder to refuse a changed musl ${component}')
			}
			continue
		}
		content := checked(tool, args)!
		if content != checked(tool, args)! { return error('image manifest changed on repeat capture') }
		found := json2.decode[Manifest](content)!.image.musl
		if variant == 'legacy' {
			if found != none { return error('receipt-free image gained musl provenance') }
		} else {
			layer := found or { return error('missing musl provenance') }
			if layer != staged { return error('ISO musl provenance differs from staging') }
		}
		manifest_path := os.join_path(state, variant + '-manifest.json')
		os.write_file(manifest_path, content)!
		print(checked(tool, ['verify', iso, manifest_path])!)
	}
	println('${architecture} musl ${staged.receipt.source.version} receipt verified and changed loader, notice, and alias refused')
}

fn main() {
	if os.args.len != 6 {
		eprintln('Usage: iso-musl-provenance IMAGE_MANIFEST ARCH MUSL_STAGING NEW_STATE_DIR SOURCE_COMMIT')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3], os.args[4], os.args[5]) or {
		eprintln(err)
		exit(1)
	}
}
