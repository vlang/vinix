// SPDX-License-Identifier: GPL-2.0-or-later
module apkprovenance

import crypto.sha256
import encoding.utf8
import json2
import os
import tarstream

pub const minirootfs_receipt_path = '/usr/share/vinix/provenance/alpine-minirootfs.json'
const installed_database = '/lib/apk/db/installed'
const max_minirootfs_archive = 64 * 1024 * 1024
const max_minirootfs_payload = 128 * 1024 * 1024
const max_installed_database = 1024 * 1024

pub struct MinirootfsPackage {
pub:
	name          string
	version       string
	architecture  string
	origin        string @[omitempty]
	aports_commit string @[omitempty]
	license       string
}

struct MinirootfsReceipt {
	format         int = 1
	architecture   string
	archive        string
	archive_sha256 string
	source_url     string @[omitempty]
	packages       []MinirootfsPackage
	files          []PayloadFile
}

pub struct MinirootfsLayer {
pub:
	receipt_sha256 string
	archive        string
	archive_sha256 string
	source_url     string @[omitempty]
	packages       []MinirootfsPackage
	matching_files []string
}

fn minirootfs_archive_name(name string, architecture string) bool {
	return architecture in ['aarch64', 'x86_64'] && token(name)
		&& name.starts_with('alpine-minirootfs-')
		&& name.ends_with('-${architecture}.tar.gz')
		&& token(name.all_after('alpine-minirootfs-').all_before_last('-${architecture}.tar.gz'))
}

fn minirootfs_package_valid(info MinirootfsPackage, architecture string) bool {
	return token(info.name) && token(info.version) && info.architecture in [
		architecture,
		'noarch',
	]
		&& (info.origin == '' || token(info.origin))
		&& (info.aports_commit == '' || hexadecimal(info.aports_commit, 40))
		&& info.license.len > 0 && info.license.len <= 512
		&& info.license.bytes().all(it >= 32 && it < 127)
}

fn minirootfs_packages(text string) ![]MinirootfsPackage {
	if !utf8.validate_str(text) { return error('Alpine installed database must be UTF-8') }
	mut packages := []MinirootfsPackage{}
	for entry in text.trim_right('\n').split('\n\n') {
		if packages.len == max_packages { return error('too many Alpine minirootfs packages') }
		mut fields := map[string]string{}
		for line in entry.split_into_lines() {
			key, value := line.split_once(':') or { continue }
			if key !in ['P', 'V', 'A', 'o', 'c', 'L'] { continue }
			if key in fields { return error('duplicate Alpine installed package field: ${key}') }
			fields[key] = value
		}
		packages << MinirootfsPackage{
			name:          fields['P']
			version:       fields['V']
			architecture:  fields['A']
			origin:        fields['o']
			aports_commit: fields['c']
			license:       fields['L']
		}
	}
	packages.sort(a.name < b.name)
	return packages
}

fn minirootfs_text(receipt MinirootfsReceipt) !string {
	if !minirootfs_archive_name(receipt.archive, receipt.architecture)
		|| !hexadecimal(receipt.archive_sha256, 64) || receipt.format != 1
		|| receipt.packages.len == 0 || receipt.packages.len > max_packages
		|| !receipt.packages.any(it.architecture == receipt.architecture)
		|| receipt.files.len == 0 || receipt.files.len > max_payload_files {
		return error('invalid Alpine minirootfs receipt')
	}
	if receipt.source_url != '' && (receipt.source_url != public_mirror(receipt.source_url)
		|| !receipt.source_url.ends_with('/releases/${receipt.architecture}/${receipt.archive}')) {
		return error('invalid Alpine minirootfs source URL')
	}
	mut previous := ''
	for info in receipt.packages {
		if info.name <= previous || !minirootfs_package_valid(info, receipt.architecture) {
			return error('invalid Alpine minirootfs package metadata')
		}
		previous = info.name
	}
	previous = ''
	for file in receipt.files {
		if file.path <= previous || !valid_path(file.path) || !hexadecimal(file.sha256, 64) {
			return error('invalid Alpine minirootfs file metadata')
		}
		previous = file.path
	}
	if !receipt.files.any(it.path == installed_database) {
		return error('Alpine minirootfs receipt is missing its installed database')
	}
	text := json2.encode(receipt) + '\n'
	if text.len > max_receipt_bytes { return error('Alpine minirootfs receipt is too large') }
	return text
}

pub fn record_minirootfs(architecture string, mirror string, path string, expected_sha256 string) !string {
	name := os.file_name(path)
	bytes := os.file_size(path)
	if !minirootfs_archive_name(name, architecture) || !hexadecimal(expected_sha256, 64)
		|| bytes == 0 || bytes > max_minirootfs_archive {
		return error('invalid Alpine minirootfs archive or pin')
	}
	if hash_file(path)! != expected_sha256 {
		return error('Alpine minirootfs archive does not match its SHA-256 pin')
	}
	mut reader := tarstream.open_bounded(path, max_pkginfo)!
	defer { reader.close() }
	mut files := []PayloadFile{}
	mut packages := []MinirootfsPackage{}
	mut seen := map[string]bool{}
	mut member_count := 0
	mut payload_bytes := i64(0)
	mut buffer := []u8{len: 64 * 1024}
	for {
		entry := reader.next() or {
			if err is tarstream.End { break }
			return err
		}
		member_count++
		if member_count > max_payload_files { return error('too many Alpine minirootfs entries') }
		if entry.size > max_minirootfs_payload - payload_bytes {
			return error('Alpine minirootfs payload is too large')
		}
		payload_bytes += entry.size
		if !entry.regular() { continue }
		member := payload_path(entry.name)!
		if member in seen || files.len == max_payload_files {
			return error('duplicate path or oversized Alpine minirootfs file list')
		}
		seen[member] = true
		is_database := member == installed_database
		if is_database && (entry.size <= 0 || entry.size > max_installed_database) {
			return error('invalid Alpine installed database size')
		}
		mut text := []u8{}
		mut hash := sha256.new()
		for {
			count := reader.read(mut buffer)!
			if count == 0 { break }
			hash.write(buffer[..count])!
			if is_database { text << buffer[..count] }
		}
		if is_database { packages = minirootfs_packages(text.bytestr())! }
		files << PayloadFile{ path: member, sha256: hash.sum([]u8{}).hex() }
	}
	if os.file_size(path) != bytes || hash_file(path)! != expected_sha256 {
		return error('Alpine minirootfs archive changed during capture')
	}
	files.sort(a.path < b.path)
	return minirootfs_text(MinirootfsReceipt{
		architecture:   architecture
		archive:        name
		archive_sha256: expected_sha256
		source_url:     public_mirror('${mirror.trim_right('/')}/releases/${architecture}/${name}')
		packages:       packages
		files:          files
	})
}

pub fn match_minirootfs(text string, architecture string, image_files map[string]string) !MinirootfsLayer {
	if text.len == 0 || text.len > max_receipt_bytes {
		return error('invalid Alpine minirootfs receipt size')
	}
	receipt := json2.decode[MinirootfsReceipt](text)!
	if receipt.architecture != architecture || text != minirootfs_text(receipt)! {
		return error('invalid Alpine minirootfs receipt')
	}
	mut matches := []string{}
	for file in receipt.files {
		if image_files[file.path] == file.sha256 { matches << file.path }
	}
	return MinirootfsLayer{
		receipt_sha256: sha256.hexhash(text)
		archive:        receipt.archive
		archive_sha256: receipt.archive_sha256
		source_url:     receipt.source_url
		packages:       receipt.packages
		matching_files: matches
	}
}
