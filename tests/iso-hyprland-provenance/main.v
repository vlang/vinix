// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore

const compositor = '/usr/bin/Hyprland'
const terminal = '/usr/bin/foot'
const backend = '/usr/lib/libaquamarine.so.0.12.0'

struct ManifestMember {
	path   string
	sha256 string
}

struct Image {
	alpine_hyprland ?apkprovenance.Layer
	members         []ManifestMember
}

struct Manifest {
	image Image
}

fn command(args []string) !string {
	result := os.exec(args)
	if result.exit_code != 0 { return error('${args[0]} failed: ${result.output}') }
	return result.output
}

fn qualify(manifest_tool string, staging string, state string) ! {
	if os.exists(state) || os.is_link(state) { return error('expected a fresh state directory') }
	receipt := os.read_file(staging + apkprovenance.hyprland_receipt_path)!
	root := os.join_path(state, 'root')
	os.mkdir_all(os.join_path(root, 'boot'))!
	mut archive := tarcore.create_gzip(os.join_path(root, 'boot', 'initramfs.tar.gz'))!
	defer { archive.close() }
	mut digests := map[string]string{}
	for path in [compositor, terminal, backend] {
		data := os.read_bytes(staging + path)!
		if data.len < 20 || data[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
			|| data[18] != 183 || data[19] != 0 {
			return error('staged payload is not an AArch64 ELF: ${path}')
		}
		digests[path] = sha256.sum(data).hex()
		archive.add(tarcore.Member{ name: path[1..], size: data.len, mode: 0o755 }, data)!
	}
	archive.add(tarcore.Member{
		name: apkprovenance.hyprland_receipt_path[1..]
		size: receipt.len
	}, receipt.bytes())!
	archive.finish()!
	archive.close_checked()!
	staged := apkprovenance.match_image(receipt, 'aarch64', digests)!
	for package, path in {
		'hyprland': compositor
		'foot':     terminal
	} {
		if !staged.packages.any(it.package.name == package && it.package.license != ''
			&& it.matching_files == [path]) {
			return error('staged file does not match the licensed ${package} APK')
		}
	}
	if !staged.packages.any(it.package.name == 'aquamarine' && it.package.license != '')
		|| staged.packages.any(backend in it.matching_files) {
		return error('expected the Alpine Aquamarine input and the separately rebuilt backend')
	}
	git := os.find_abs_path_of_executable('git')!
	checkout := command([git, 'rev-parse', '--show-toplevel'])!.trim_space()
	commit := command([git, 'rev-parse', 'HEAD'])!.trim_space()
	compiler := os.find_abs_path_of_executable('v')!
	xorriso := os.find_abs_path_of_executable('xorriso')!
	iso := os.join_path(state, 'hyprland.iso')
	os.write_file(os.join_path(state, 'assembly.log'), command([xorriso, '-as', 'mkisofs', '-o',
		iso, root])!)!
	args := [manifest_tool, 'record', iso, 'aarch64', 'iso-preview-2026-12-02', 'preview',
		'https://github.com/vlang/vinix', checkout, commit, checkout + '/third_party/ui2', compiler]
	content := command(args)!
	if content != command(args)! { return error('image inventory changed on repeat capture') }
	image := json2.decode[Manifest](content)!.image
	layer := image.alpine_hyprland or { return error('missing Hyprland receipt in the image manifest') }
	if layer != staged || !image.members.any(it.path == backend && it.sha256 == digests[backend]) {
		return error('wrong Hyprland receipt, package matches or rebuilt backend digest')
	}
	manifest := os.join_path(state, 'image.json')
	os.write_file(manifest, content)!
	print(command([manifest_tool, 'verify', iso, manifest])!)
	println('AArch64 Hyprland and foot matched their APKs. The rebuilt Aquamarine backend has a separate image digest. The closure contains ${layer.packages.len} APKs.')
}

fn main() {
	if os.args.len != 4 {
		eprintln('Usage: iso-hyprland-provenance IMAGE_MANIFEST HYPRLAND_STAGING NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3]) or {
		eprintln(err)
		exit(1)
	}
}
