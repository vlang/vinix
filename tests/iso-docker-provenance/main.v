// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import os
import tarcore
import tarstream

const engine_programs = {
	'/usr/bin/dockerd':                  'docker-engine'
	'/usr/bin/docker':                   'docker-cli'
	'/usr/bin/containerd':               'containerd'
	'/usr/bin/containerd-shim-runc-v2':   'containerd'
	'/usr/bin/runc':                     'runc'
}
const offline_image = '/usr/share/vinix-docker/busybox-rootfs.tar'
const launcher = '/usr/bin/vinix-dockerd'

struct ManifestMember {
	path   string
	sha256 string
}

struct Image {
	alpine_docker ?apkprovenance.Layer
	members       []ManifestMember
}

struct Manifest {
	image Image
}

fn command(args []string) !string {
	result := os.exec(args)
	if result.exit_code != 0 { return error('${args[0]} failed: ${result.output}') }
	return result.output
}

fn offline_busybox_digest(path string) !string {
	mut archive := tarstream.open_plain(path)!
	defer { archive.close() }
	mut digest := ''
	for {
		member := archive.next() or {
			if err is tarstream.End { break }
			return err
		}
		if member.name != 'bin/busybox' { continue }
		if !member.regular() || digest != '' { return error('invalid offline BusyBox member') }
		digest = archive.digest()!
	}
	if digest == '' { return error('offline image is missing BusyBox') }
	return digest
}

fn fixture_archive(path string, staging string, receipt string) !map[string]string {
	mut archive := tarcore.create_gzip(path)!
	defer { archive.close() }
	mut digests := map[string]string{}
	mut programs := engine_programs.keys()
	programs.sort()
	for member in [...programs, launcher, offline_image] {
		data := os.read_bytes(staging + member)!
		if member in engine_programs && (data.len < 20 || data[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
			|| data[18] != 183 || data[19] != 0) {
			return error('staged Docker program is not an AArch64 ELF: ${member}')
		}
		digests[member] = sha256.sum(data).hex()
		mode := if member == offline_image { 0o644 } else { 0o755 }
		archive.add(tarcore.Member{ name: member[1..], size: data.len, mode: mode }, data)!
	}
	archive.add(tarcore.Member{ name: apkprovenance.docker_receipt_path[1..], size: receipt.len },
		receipt.bytes())!
	archive.finish()!
	archive.close_checked()!
	return digests
}

fn qualify(manifest_tool string, staging string, state string) ! {
	if os.exists(state) || os.is_link(state) { return error('expected a fresh state directory') }
	receipt := os.read_file(staging + apkprovenance.docker_receipt_path)!
	busybox_path := '/bin/busybox.static'
	nested_busybox := apkprovenance.match_image(receipt, 'aarch64', {
		busybox_path: offline_busybox_digest(staging + offline_image)!
	})!
	if !nested_busybox.packages.any(it.package.name == 'busybox-static' && it.matching_files == [busybox_path]) {
		return error('offline BusyBox executable differs from the recorded APK')
	}
	root := os.join_path(state, 'root')
	os.mkdir_all(os.join_path(root, 'boot'))!
	digests := fixture_archive(os.join_path(root, 'boot', 'initramfs.tar.gz'), staging, receipt)!
	expected := apkprovenance.match_image(receipt, 'aarch64', digests)!
	for path, package in engine_programs {
		if !expected.packages.any(it.package.name == package && path in it.matching_files) {
			return error('staged Docker program does not match the licensed ${package} APK: ${path}')
		}
	}
	if expected.packages.any(launcher in it.matching_files || offline_image in it.matching_files) {
		return error('generated Docker payload was attributed to an Alpine APK')
	}
	git := os.find_abs_path_of_executable('git')!
	checkout := command([git, 'rev-parse', '--show-toplevel'])!.trim_space()
	commit := command([git, 'rev-parse', 'HEAD'])!.trim_space()
	compiler := os.find_abs_path_of_executable('v')!
	xorriso := os.find_abs_path_of_executable('xorriso')!
	iso := os.join_path(state, 'docker.iso')
	os.write_file(os.join_path(state, 'assembly.log'), command([xorriso, '-as', 'mkisofs', '-o',
		iso, root])!)!
	args := [manifest_tool, 'record', iso, 'aarch64', 'iso-preview-2026-12-02', 'preview',
		'https://github.com/vlang/vinix', checkout, commit, checkout + '/third_party/ui2', compiler]
	content := command(args)!
	if content != command(args)! { return error('image inventory changed on repeat capture') }
	image := json2.decode[Manifest](content)!.image
	layer := image.alpine_docker or { return error('missing Docker receipt in the image manifest') }
	if layer != expected { return error('wrong Docker receipt, package inventory or matches') }
	for path in [launcher, offline_image] {
		if !image.members.any(it.path == path && it.sha256 == digests[path]) {
			return error('missing generated Docker payload digest: ${path}')
		}
	}
	manifest := os.join_path(state, 'image.json')
	os.write_file(manifest, content)!
	print(command([manifest_tool, 'verify', iso, manifest])!)
	println('AArch64 Docker engine, CLI, containerd and runc matched their APKs. The offline image matched its nested BusyBox APK payload. The receipt records ${layer.packages.len} APKs.')
}

fn main() {
	if os.args.len != 4 {
		eprintln('Usage: iso-docker-provenance IMAGE_MANIFEST DOCKER_STAGING NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3]) or {
		eprintln(err)
		exit(1)
	}
}
