// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import crypto.sha256
import json2
import limineprovenance
import muslnative.muslprovenance
import nativedesktopprovenance
import os
import tarstream
import tools.packages.pkgcore

fn C.mkdtemp(&char) &char

const inventory_entry_limit = 32 * 1024
const alpine_receipt_paths = [apkprovenance.network_receipt_path, apkprovenance.toolchain_receipt_path,
	apkprovenance.developer_tools_receipt_path,
	apkprovenance.utilities_receipt_path, apkprovenance.x11_receipt_path,
	apkprovenance.x11_legacy_glx_receipt_path, apkprovenance.ruby_receipt_path,
	apkprovenance.go_receipt_path, apkprovenance.java_receipt_path, apkprovenance.firefox_receipt_path,
	apkprovenance.python_receipt_path, apkprovenance.chromium_receipt_path, apkprovenance.libreoffice_receipt_path,
	apkprovenance.qemu_system_receipt_path, apkprovenance.qemu_user_receipt_path, apkprovenance.tcc_receipt_path,
	apkprovenance.hyprland_receipt_path, apkprovenance.docker_receipt_path,
	apkprovenance.minirootfs_receipt_path]!

struct Source {
	repository               string
	commit                   string
	license                  string = 'GPL-2.0-or-later'
	license_sha256           string
	kernel_dependency_sha256 string
	ui2_commit               string @[omitempty]
	ui2_has_local_changes    bool
	ui2_license_sha256       string @[omitempty]
	v_version                string
	v_executable_sha256      string
}

struct Artifact {
	name   string
	bytes  u64
	sha256 string
}

struct Member {
	path   string
	type   string
	mode   i64
	uid    i64
	gid    i64
	bytes  i64    @[omitempty]
	sha256 string @[omitempty]
	target string @[omitempty]
	major  i64    @[omitempty]
	minor  i64    @[omitempty]
}

struct Image {
	iso                    Artifact
	initramfs              Artifact
	installed_release      string @[omitempty]
	alpine_release         string @[omitempty]
	license_notices        []string
	signed_package_receipt ?Artifact                      @[omitempty]
	alpine_network         ?apkprovenance.Layer           @[omitempty]
	alpine_toolchain       ?apkprovenance.Layer           @[omitempty]
	alpine_developer_tools ?apkprovenance.Layer           @[omitempty]
	alpine_utilities       ?apkprovenance.Layer           @[omitempty]
	alpine_minirootfs      ?apkprovenance.MinirootfsLayer @[omitempty]
	alpine_x11             ?apkprovenance.Layer           @[omitempty]
	alpine_x11_legacy_glx  ?apkprovenance.Layer           @[omitempty]
	alpine_ruby            ?apkprovenance.Layer           @[omitempty]
	alpine_go              ?apkprovenance.Layer           @[omitempty]
	alpine_java            ?apkprovenance.Layer           @[omitempty]
	alpine_firefox         ?apkprovenance.Layer           @[omitempty]
	alpine_python          ?apkprovenance.Layer           @[omitempty]
	alpine_chromium         ?apkprovenance.Layer           @[omitempty]
	alpine_libreoffice      ?apkprovenance.Layer           @[omitempty]
	alpine_qemu_system      ?apkprovenance.Layer           @[omitempty]
	alpine_qemu_user        ?apkprovenance.Layer           @[omitempty]
	alpine_tcc              ?apkprovenance.Layer           @[omitempty]
	alpine_hyprland         ?apkprovenance.Layer           @[omitempty]
	alpine_docker           ?apkprovenance.Layer           @[omitempty]
	limine                 ?limineprovenance.Layer       @[omitempty]
	native_desktop         ?nativedesktopprovenance.Layer @[omitempty]
	musl                   ?muslprovenance.Layer          @[omitempty]
	members                []Member
}

struct Manifest {
	format       int = 1
	tag          string
	channel      string
	architecture string
	source       Source
	image        Image
}

fn command(executable string, args []string) !string {
	mut child := os.new_process(executable)
	defer { child.close() }
	child.set_args(args)
	child.set_redirect_stdio_merged()
	child.run()
	output := child.stdout_slurp()
	child.wait()
	if child.code != 0 {
		return error('${os.file_name(executable)} failed: ${output}')
	}
	return output
}

fn source_metadata(repository string, checkout string, commit string, ui2 string, compiler string) !Source {
	git := os.find_abs_path_of_executable('git')!
	if command(git, ['-C', checkout, 'rev-parse', 'HEAD'])!.trim_space() != commit {
		return error('release checkout does not match the requested commit')
	}
	mut ui2_commit := ''
	mut ui2_local := false
	ui2_root := (command(git, ['-C', ui2, 'rev-parse', '--show-toplevel']) or { '' }).trim_space()
	if ui2_root != '' && os.real_path(ui2_root) == os.real_path(ui2) {
		ui2_commit = command(git, ['-C', ui2, 'rev-parse', 'HEAD'])!.trim_space()
		ui2_local = command(git, ['-C', ui2, 'status', '--porcelain', '--untracked-files=normal'])! != ''
	}
	ui2_license := os.join_path(ui2, 'LICENSE')
	return Source{
		repository:               repository
		commit:                   commit
		license_sha256:           sha256.hexhash(command(git, ['-C', checkout, 'cat-file', 'blob',
			commit + ':LICENSE'])!)
		kernel_dependency_sha256: sha256.hexhash(command(git, ['-C', checkout, 'cat-file', 'blob',
			commit + ':kernel/get-deps'])!)
		ui2_commit:               ui2_commit
		ui2_has_local_changes:    ui2_local
		ui2_license_sha256:       if os.is_file(ui2_license) {
			pkgcore.hash_file(ui2_license)!
		} else {
			''
		}
		v_version:                command(compiler, ['version'])!.trim_space()
		v_executable_sha256:      pkgcore.hash_file(os.real_path(compiler))!
	}
}

fn workspace() !string {
	mut pattern := os.join_path(os.temp_dir(), 'vinix-image-manifest-XXXXXX').bytes()
	pattern << u8(0)
	created := C.mkdtemp(unsafe { &char(pattern.data) })
	if created == unsafe { nil } {
		return error('cannot create an image manifest workspace')
	}
	return unsafe { cstring_to_vstring(created).clone() }
}

fn archive_path(name string) !string {
	if name in ['.', './']! {
		return '/'
	}
	path := if name.starts_with('./') { name[2..] } else { name }
	if path.split('/').any(it in ['', '.', '..']!) || path.contains('\x00') {
		return error('noncanonical initramfs path: ${name}')
	}
	return '/' + path
}

fn artifact(path string) !Artifact {
	return Artifact{
		name:   os.file_name(path)
		bytes:  os.file_size(path)
		sha256: pkgcore.hash_file(path)!
	}
}

fn alpine_layer(layers map[string]apkprovenance.Layer, path string) ?apkprovenance.Layer {
	return layers[path] or { return none }
}

fn archive_musl(text string, architecture string, members []Member) !muslprovenance.Layer {
	loader := muslprovenance.loader_path(architecture)
	alias := muslprovenance.alias_path(architecture)
	mut files := map[string]string{}
	mut links := map[string]string{}
	for member in members {
		if member.type == 'file' && (member.path == loader || member.path == muslprovenance.copyright_path) {
			files[member.path] = member.sha256
		} else if member.type == 'symlink' && member.path == alias {
			links[alias] = member.target
		}
	}
	return muslprovenance.match_image(text, architecture, files, links)!
}

fn capture_archive(path string, iso Artifact, architecture string, receipt ?Artifact) !Image {
	initramfs := artifact(path)!
	mut reader := tarstream.open_boot_ustar(path)!
	defer { reader.close() }
	mut names := map[string]bool{}
	mut members := []Member{}
	mut notice_paths := []string{}
	mut alpine_release := ''
	mut installed_release := ''
	mut alpine_receipts := map[string]string{}
	mut native_receipt := ''
	mut musl_receipt := ''
	mut buffer := []u8{len: 64 * 1024}
	for {
		item := reader.next() or {
			if err is tarstream.End {
				break
			}
			return err
		}
		if members.len == inventory_entry_limit {
			return error('too many initramfs members for an image manifest')
		}
		name := archive_path(item.name)!
		if name in names {
			return error('duplicate initramfs path: ${name}')
		}
		names[name] = true
		mut digest := ''
		is_alpine_receipt := name in alpine_receipt_paths
		is_native_receipt := name == nativedesktopprovenance.receipt_path
		is_musl_receipt := name == muslprovenance.receipt_path
		if is_alpine_receipt && (!item.regular() || item.size == 0 || item.size > apkprovenance.max_receipt_bytes) {
			return error('invalid Alpine provenance member: ${name}')
		}
		if is_native_receipt && (!item.regular() || item.size == 0 || item.size > nativedesktopprovenance.max_receipt_bytes) {
			return error('invalid native desktop provenance member: ${name}')
		}
		if is_musl_receipt && (!item.regular() || item.size == 0 || item.size > muslprovenance.max_receipt_bytes) {
			return error('invalid musl provenance member: ${name}')
		}
		if item.regular() {
			mut receipt_bytes := []u8{}
			is_marker := name in ['/etc/alpine-release', '/etc/vinix-release']!
			if is_marker && item.size > 256 {
				return error('unexpected release metadata length: ${name}')
			}
			mut hash := sha256.new()
			for {
				n := reader.read(mut buffer)!
				if n == 0 {
					break
				}
				hash.write(buffer[..n])!
				if is_alpine_receipt || is_native_receipt || is_musl_receipt { receipt_bytes << buffer[..n] }
				if is_marker {
					value := buffer[..n].bytestr()
					if name == '/etc/alpine-release' {
						alpine_release += value
					} else {
						installed_release += value
					}
				}
			}
			digest = hash.sum([]u8{}).hex()
			if is_alpine_receipt {
				alpine_receipts[name] = receipt_bytes.bytestr()
			}
			if is_native_receipt {
				native_receipt = receipt_bytes.bytestr()
			}
			if is_musl_receipt {
				musl_receipt = receipt_bytes.bytestr()
			}
			if name.starts_with('/usr/share/licenses/') {
				notice_paths << name
			}
		}
		members << Member{
			path:   name
			type:   match item.kind {
				`1` { 'hardlink' }
				`2` { 'symlink' }
				`3` { 'character_device' }
				`4` { 'block_device' }
				`5` { 'directory' }
				`6` { 'fifo' }
				else { 'file' }
			}
			mode:   item.mode
			uid:    item.uid
			gid:    item.gid
			bytes:  item.size
			sha256: digest
			target: item.linkname
			major:  item.major
			minor:  item.minor
		}
	}
	members.sort(a.path < b.path)
	notice_paths.sort()
	mut alpine_layers := map[string]apkprovenance.Layer{}
	mut minirootfs := ?apkprovenance.MinirootfsLayer(none)
	if alpine_receipts.len > 0 {
		mut files := map[string]string{}
		for member in members {
			if member.type == 'file' { files[member.path] = member.sha256 }
		}
		for receipt_path in alpine_receipt_paths {
			if content := alpine_receipts[receipt_path] {
				if receipt_path == apkprovenance.minirootfs_receipt_path {
					minirootfs = apkprovenance.match_minirootfs(content, architecture, files) or {
						return error('${receipt_path}: ${err}')
					}
					continue
				}
				alpine_layers[receipt_path] = apkprovenance.match_image(content, architecture, files) or {
					return error('${receipt_path}: ${err}')
				}
			}
		}
	}
	mut native_desktop := ?nativedesktopprovenance.Layer(none)
	if native_receipt != '' {
		mut files := map[string]nativedesktopprovenance.File{}
		for member in members {
			if member.path in nativedesktopprovenance.executable_paths || member.path == nativedesktopprovenance.boot_link {
				files[member.path] = nativedesktopprovenance.File{
					path: member.path
					kind: member.type
					mode: if member.type == 'symlink' { 0 } else { member.mode }
					bytes: member.bytes
					sha256: member.sha256
					target: member.target
				}
			}
		}
		native_desktop = nativedesktopprovenance.match_image(native_receipt, architecture, files)!
	}
	mut musl := ?muslprovenance.Layer(none)
	if musl_receipt != '' {
		musl = archive_musl(musl_receipt, architecture, members)!
	}
	return Image{
		iso:                    iso
		initramfs:              initramfs
		installed_release:      installed_release.trim_space()
		alpine_release:         alpine_release.trim_space()
		license_notices:        notice_paths
		signed_package_receipt: receipt
		alpine_network:         alpine_layer(alpine_layers, apkprovenance.network_receipt_path)
		alpine_toolchain:       alpine_layer(alpine_layers, apkprovenance.toolchain_receipt_path)
		alpine_developer_tools: alpine_layer(alpine_layers, apkprovenance.developer_tools_receipt_path)
		alpine_utilities:       alpine_layer(alpine_layers, apkprovenance.utilities_receipt_path)
		alpine_minirootfs:      minirootfs
		alpine_x11:             alpine_layer(alpine_layers, apkprovenance.x11_receipt_path)
		alpine_x11_legacy_glx:  alpine_layer(alpine_layers, apkprovenance.x11_legacy_glx_receipt_path)
		alpine_ruby:            alpine_layer(alpine_layers, apkprovenance.ruby_receipt_path)
		alpine_go:              alpine_layer(alpine_layers, apkprovenance.go_receipt_path)
		alpine_java:            alpine_layer(alpine_layers, apkprovenance.java_receipt_path)
		alpine_firefox:         alpine_layer(alpine_layers, apkprovenance.firefox_receipt_path)
		alpine_python:          alpine_layer(alpine_layers, apkprovenance.python_receipt_path)
		alpine_chromium:        alpine_layer(alpine_layers, apkprovenance.chromium_receipt_path)
		alpine_libreoffice:     alpine_layer(alpine_layers, apkprovenance.libreoffice_receipt_path)
		alpine_qemu_system:     alpine_layer(alpine_layers, apkprovenance.qemu_system_receipt_path)
		alpine_qemu_user:       alpine_layer(alpine_layers, apkprovenance.qemu_user_receipt_path)
		alpine_tcc:             alpine_layer(alpine_layers, apkprovenance.tcc_receipt_path)
		alpine_hyprland:        alpine_layer(alpine_layers, apkprovenance.hyprland_receipt_path)
		alpine_docker:          alpine_layer(alpine_layers, apkprovenance.docker_receipt_path)
		native_desktop:         native_desktop
		musl:                   musl
		members:                members
	}
}

fn extract_limine(xorriso string, iso string, directory string, architecture string) !limineprovenance.Layer {
	paths := [limineprovenance.receipt_path, ...limineprovenance.member_paths(architecture)!]
	mut lookup := ['-no_rc', '-indev', iso]
	mut extract := ['-no_rc', '-osirrox', 'on', '-indev', iso]
	for path in paths {
		limit := if path == limineprovenance.receipt_path {
			limineprovenance.receipt_limit
		} else {
			limineprovenance.member_limit
		}
		lookup << ['-find', os.dir(path), '-maxdepth', '1', '-name', os.file_name(path), '-type',
			'f', '-size', '-=${limit}c', '-exec', 'echo', '--']
		extract << ['-extract_single', path, os.join_path(directory, os.file_name(path))]
	}
	matches := command(xorriso, lookup)!.split_into_lines()
	for path in paths {
		if "'${path}'" !in matches {
			return error('missing, oversized or nonregular Limine provenance member: ${path}')
		}
	}
	command(xorriso, extract)!
	content := limineprovenance.read_bounded(os.join_path(directory,
		os.file_name(limineprovenance.receipt_path)), limineprovenance.receipt_limit)!
	return limineprovenance.match_image(content.bytestr(), architecture, directory)
}

fn capture_image(iso_path string, architecture string, receipt_path string) !Image {
	iso := artifact(iso_path)!
	receipt := if receipt_path == '' {
		none
	} else {
		content := pkgcore.read_metadata(receipt_path)!
		selected := json2.decode[pkgcore.IsoPackageReceipt](content)!
		if selected.format != 1 || selected.iso_sha256 != iso.sha256 || selected.architecture != architecture {
			return error('package receipt belongs to a different image')
		}
		?Artifact(Artifact{ name: os.file_name(receipt_path), bytes: u64(content.len), sha256: sha256.hexhash(content) })
	}
	scratch := workspace()!
	defer { os.rmdir_all(scratch) or {} }
	path := os.join_path(scratch, 'initramfs.tar.gz')
	xorriso := os.find_abs_path_of_executable('xorriso')!
	iso_absolute := os.abs_path(iso_path)
	listing := command(xorriso, ['-no_rc', '-osirrox', 'on', '-indev', iso_absolute,
		'-find', '/boot', '-maxdepth', '1', '-name', os.file_name(limineprovenance.receipt_path),
		'-exec', 'echo', '--', '-extract', '/boot/initramfs.tar.gz', path])!
	mut limine := ?limineprovenance.Layer(none)
	if "'${limineprovenance.receipt_path}'" in listing.split_into_lines() {
		limine = extract_limine(xorriso, iso_absolute, scratch, architecture)!
	}
	if pkgcore.hash_file(iso_path)! != iso.sha256 {
		return error('ISO changed while capturing its initramfs')
	}
	image := capture_archive(path, iso, architecture, receipt)!
	return Image{ ...image, limine: limine }
}

fn manifest_text(manifest Manifest) string {
	return json2.encode(manifest) + '\n'
}

fn record(args []string) ! {
	architecture := args[1]
	if architecture !in ['x86_64', 'aarch64']! || args[3] !in ['stable', 'preview']! {
		return error('invalid release architecture or channel')
	}
	source := source_metadata(args[4], args[5], args[6], args[7], args[8])!
	image := capture_image(args[0], architecture, if args.len == 10 { args[9] } else { '' })!
	text := manifest_text(Manifest{
		tag:          args[2]
		channel:      args[3]
		architecture: architecture
		source:       source
		image:        image
	})
	if text.len > pkgcore.max_metadata {
		return error('image manifest exceeds the metadata limit')
	}
	print(text)
}

fn verify(iso string, path string, receipt string) ! {
	text := pkgcore.read_metadata(path)!
	manifest := json2.decode[Manifest](text)!
	if manifest.format != 1 || manifest.architecture !in ['x86_64', 'aarch64']!
		|| manifest.channel !in ['stable', 'preview']! || !pkgcore.digest_valid(manifest.source.license_sha256)
		|| !pkgcore.digest_valid(manifest.source.kernel_dependency_sha256)
		|| !pkgcore.digest_valid(manifest.source.v_executable_sha256) {
		return error('invalid release image manifest')
	}
	image := capture_image(iso, manifest.architecture, receipt)!
	if text != manifest_text(Manifest{ ...manifest, image: image }) {
		return error('image or package receipt differs from the recorded manifest')
	}
	println('Verified ${image.iso.name} (${image.members.len} initramfs entries)')
}

fn check_checksums(manifest_path string, sums_path string) ! {
	content := pkgcore.read_metadata(manifest_path)!
	manifest := json2.decode[Manifest](content)!
	lines := pkgcore.read_metadata(sums_path)!.split_into_lines()
	image := manifest.image.iso
	if '${image.sha256}  ${image.name}' !in lines
		|| '${sha256.hexhash(content)}  ${os.file_name(manifest_path)}' !in lines {
		return error('the image inventory and release checksums differ')
	}
	if receipt := manifest.image.signed_package_receipt {
		if '${receipt.sha256}  ${receipt.name}' !in lines {
			return error('the image inventory and package receipt checksums differ')
		}
	}
}

fn run() ! {
	if os.args.len in [11, 12]! && os.args[1] == 'record' {
		return record(os.args[2..])
	}
	if os.args.len in [4, 5]! && os.args[1] == 'verify' {
		return verify(os.args[2], os.args[3], if os.args.len == 5 { os.args[4] } else { '' })
	}
	if os.args.len == 4 && os.args[1] == 'check-checksums' {
		return check_checksums(os.args[2], os.args[3])
	}
	if os.args.len == 4 && os.args[1] == 'native-receipt' {
		print(nativedesktopprovenance.record(os.args[2], os.args[3])!)
		return
	}
	return error('usage: image-manifest record ISO ARCH TAG CHANNEL REPO CHECKOUT COMMIT UI2 V [PACKAGE_RECEIPT]\n       image-manifest verify ISO MANIFEST [PACKAGE_RECEIPT]\n       image-manifest check-checksums MANIFEST SHA256SUMS\n       image-manifest native-receipt ARCH QUALIFICATION_PROOF')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
