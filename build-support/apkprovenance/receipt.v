// SPDX-License-Identifier: GPL-2.0-or-later
module apkprovenance

import crypto.sha256
import encoding.utf8
import json2
import net.urllib
import os
import tarstream

pub const network_receipt_path = '/usr/share/vinix/provenance/alpine-network.json'
pub const toolchain_receipt_path = '/usr/share/vinix/provenance/alpine-toolchain.json'
pub const developer_tools_receipt_path = '/usr/share/vinix/provenance/alpine-developer-tools.json'
pub const utilities_receipt_path = '/usr/share/vinix/provenance/alpine-utilities.json'
pub const x11_receipt_path = '/usr/share/vinix/provenance/alpine-x11.json'
pub const x11_legacy_glx_receipt_path = '/usr/share/vinix/provenance/alpine-x11-legacy-glx.json'
pub const ruby_receipt_path = '/usr/share/vinix/provenance/alpine-ruby.json'
pub const go_receipt_path = '/usr/share/vinix/provenance/alpine-go.json'
pub const java_receipt_path = '/usr/share/vinix/provenance/alpine-java.json'
pub const firefox_receipt_path = '/usr/share/vinix/provenance/alpine-firefox.json'
pub const python_receipt_path = '/usr/share/vinix/provenance/alpine-python.json'
pub const chromium_receipt_path = '/usr/share/vinix/provenance/alpine-chromium.json'
pub const libreoffice_receipt_path = '/usr/share/vinix/provenance/alpine-libreoffice.json'
pub const qemu_system_receipt_path = '/usr/share/vinix/provenance/alpine-qemu-system.json'
pub const qemu_user_receipt_path = '/usr/share/vinix/provenance/alpine-qemu-user.json'
pub const tcc_receipt_path = '/usr/share/vinix/provenance/alpine-tcc.json'
pub const hyprland_receipt_path = '/usr/share/vinix/provenance/alpine-hyprland.json'
pub const docker_receipt_path = '/usr/share/vinix/provenance/alpine-docker.json'
pub const max_receipt_bytes = 2 * 1024 * 1024
// LibreOffice and its dependencies exceed 256 packages on AArch64.
const max_packages = 384
const max_payload_files = 16 * 1024
const max_pkginfo = 64 * 1024

pub struct Package {
pub:
	name           string
	version        string
	architecture   string
	origin         string
	aports_commit  string
	license        string
	repository     string
	archive        string
	archive_sha256 string
}

pub struct PayloadFile {
pub:
	path   string
	sha256 string
}

struct InputPackage {
	info  Package
	files []PayloadFile
}

struct Receipt {
	format       int = 1
	architecture string
	mirror       string @[omitempty]
	packages     []InputPackage
}

pub struct Match {
pub:
	package        Package
	matching_files []string
}

pub struct Layer {
pub:
	receipt_sha256 string
	mirror         string @[omitempty]
	packages       []Match
}

fn token(text string) bool {
	return text.len > 0 && text.len <= 255 && text !in ['.', '..']
		&& text.bytes().all(it.is_alnum() || it in [`-`, `_`, `.`, `+`, `~`])
}

fn hexadecimal(text string, size int) bool {
	return text.len == size && text.bytes().all((it >= `0` && it <= `9`) || (it >= `a` && it <= `f`))
}

fn payload_path(raw string) !string {
	path := if raw.starts_with('./') { '/' + raw[2..] } else { '/' + raw }
	if !valid_path(path) { return error('invalid Alpine package payload path') }
	return path
}

fn valid_path(path string) bool {
	return path.starts_with('/') && path.len > 1 && path.len <= 1024
		&& !path.bytes().any(it < 32 || it == 127) && utf8.validate_str(path)
		&& !path[1..].split('/').any(it in ['', '.', '..'])
}

fn package_valid(info Package, architecture string) bool {
	return token(info.name) && token(info.version) && token(info.origin)
		&& info.architecture in [architecture, 'noarch']
		&& (info.aports_commit == '' || hexadecimal(info.aports_commit, 40))
		&& info.license.len > 0 && info.license.len <= 512
		&& info.license.bytes().all(it >= 32 && it < 127)
		&& info.repository in ['main', 'community']
		&& info.archive == '${info.name}-${info.version}.apk' && hexadecimal(info.archive_sha256, 64)
}

fn public_mirror(raw string) string {
	url := urllib.parse(raw) or { return '' }
	if url.scheme !in ['http', 'https'] || url.host == ''
		|| url.raw_query != '' || url.force_query || url.fragment != '' || raw.len > 512 {
		return ''
	}
	if user := url.user {
		if user.username != '' || user.password_set { return '' }
	}
	return raw.trim_right('/')
}

fn hash_file(path string) !string {
	mut file := os.open(path)!
	defer { file.close() }
	mut hash := sha256.new()
	mut buffer := []u8{len: 64 * 1024}
	for {
		count := file.read(mut buffer) or {
			if err is os.Eof { break }
			return err
		}
		if count == 0 { break }
		hash.write(buffer[..count])!
	}
	return hash.sum([]u8{}).hex()
}

fn pkginfo(text string, repository string, filename string, digest string) !Package {
	if !utf8.validate_str(text) { return error('Alpine package metadata must be UTF-8') }
	mut fields := map[string]string{}
	for line in text.split_into_lines() {
		key, value := line.split_once(' = ') or { continue }
		if key !in ['pkgname', 'pkgver', 'arch', 'origin', 'commit', 'license'] { continue }
		if key in fields { return error('duplicate ${key} in Alpine package metadata') }
		fields[key] = value
	}
	return Package{
		name:           fields['pkgname']
		version:        fields['pkgver']
		architecture:   fields['arch']
		origin:         fields['origin']
		aports_commit:  fields['commit']
		license:        fields['license']
		repository:     repository
		archive:        filename
		archive_sha256: digest
	}
}

fn read_archive(path string, repository string, filename string, architecture string) !InputPackage {
	digest := hash_file(path)!
	mut reader := tarstream.open_concatenated_bounded(path, max_pkginfo)!
	defer { reader.close() }
	mut info := Package{}
	mut files := []PayloadFile{}
	mut seen := map[string]bool{}
	mut buffer := []u8{len: 64 * 1024}
	for {
		item := reader.next() or {
			if err is tarstream.End { break }
			return err
		}
		if !item.regular() { continue }
		name := if item.name.starts_with('./') { item.name[2..] } else { item.name }
		if name == '.PKGINFO' {
			if info.archive != '' || item.size <= 0 || item.size > max_pkginfo {
				return error('invalid .PKGINFO entry in ${filename}')
			}
			mut text := []u8{cap: int(item.size)}
			for text.len < item.size {
				count := reader.read(mut buffer)!
				if count == 0 { return error('truncated .PKGINFO entry in ${filename}') }
				text << buffer[..count]
			}
			info = pkginfo(text.bytestr(), repository, filename, digest)!
			continue
		}
		// APK v2 control and signature entries are not installed payload.
		if name.starts_with('.') && !name.contains('/') { continue }
		payload := payload_path(item.name)!
		if payload in seen || files.len == max_payload_files {
			return error('duplicate path or oversized payload in ${filename}')
		}
		seen[payload] = true
		mut hash := sha256.new()
		for {
			count := reader.read(mut buffer)!
			if count == 0 { break }
			hash.write(buffer[..count])!
		}
		files << PayloadFile{ path: payload, sha256: hash.sum([]u8{}).hex() }
	}
	if !package_valid(info, architecture) {
		return error('package metadata disagrees with selection: ${filename}')
	}
	if digest != hash_file(path)! {
		return error('package archive changed during capture: ${filename}')
	}
	files.sort(a.path < b.path)
	return InputPackage{ info: info, files: files }
}

@[params]
pub struct RecordOptions {
pub:
	arch_prefixed_cache bool
}

pub fn record(architecture string, mirror string, selection string, downloads string, options RecordOptions) !string {
	if architecture !in ['aarch64', 'x86_64'] { return error('invalid Alpine architecture') }
	if os.file_size(selection) > max_pkginfo {
		return error('Alpine package selection is too large')
	}
	mut packages := []InputPackage{}
	mut names := map[string]bool{}
	mut file_count := 0
	for line in os.read_lines(selection)! {
		repository, filename := line.split_once('\t') or { return error('invalid Alpine package selection') }
		if !token(filename) || !filename.ends_with('.apk') || repository !in ['main', 'community']
			|| packages.len == max_packages {
			return error('invalid Alpine package selection')
		}
		cache_name := if options.arch_prefixed_cache { '${architecture}_${filename}' } else { filename }
		item := read_archive(os.join_path(downloads, cache_name), repository, filename, architecture)!
		file_count += item.files.len
		if item.info.name in names || file_count > max_payload_files {
			return error('duplicate package or oversized Alpine layer')
		}
		names[item.info.name] = true
		packages << item
	}
	if packages.len == 0 { return error('Alpine package selection is empty') }
	packages.sort(a.info.name < b.info.name)
	return receipt_text(Receipt{
		architecture: architecture
		mirror:       public_mirror(mirror)
		packages:     packages
	})
}

fn receipt_text(receipt Receipt) !string {
	text := json2.encode(receipt) + '\n'
	if text.len > max_receipt_bytes { return error('Alpine package receipt is too large') }
	return text
}

pub fn match_image(text string, architecture string, image_files map[string]string) !Layer {
	if text.len == 0 || text.len > max_receipt_bytes {
		return error('invalid Alpine package receipt size')
	}
	receipt := json2.decode[Receipt](text)!
	if receipt.format != 1 || receipt.architecture != architecture || receipt.packages.len == 0
		|| receipt.packages.len > max_packages || receipt.mirror != public_mirror(receipt.mirror)
		|| text != receipt_text(receipt)! {
		return error('invalid Alpine package receipt')
	}
	mut previous_package := ''
	mut file_count := 0
	mut result := []Match{cap: receipt.packages.len}
	for entry in receipt.packages {
		if entry.info.name <= previous_package || !package_valid(entry.info, architecture) {
			return error('invalid Alpine package receipt metadata')
		}
		previous_package = entry.info.name
		file_count += entry.files.len
		if file_count > max_payload_files {
			return error('Alpine package receipt has too many files')
		}
		mut previous_path := ''
		mut matched := []string{}
		for file in entry.files {
			if file.path <= previous_path || !valid_path(file.path) || !hexadecimal(file.sha256, 64) {
				return error('invalid Alpine package receipt payload')
			}
			previous_path = file.path
			if image_files[file.path] == file.sha256 { matched << file.path }
		}
		result << Match{ package: entry.info, matching_files: matched }
	}
	return Layer{ receipt_sha256: sha256.hexhash(text), mirror: receipt.mirror, packages: result }
}
