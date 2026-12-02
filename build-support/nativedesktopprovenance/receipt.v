// SPDX-License-Identifier: GPL-2.0-or-later
module nativedesktopprovenance

import crypto.sha256
import devtoolsarchive
import json2
import os
import tarstream
import tools.packages.pkgcore

pub const receipt_path = '/usr/share/vinix/provenance/native-desktop.json'
pub const max_receipt_bytes = 16 * 1024
pub const executable_paths = ['/usr/bin/vinix-desktop', '/usr/bin/vinix-diagnostics',
	'/usr/bin/vinix-service-runner', '/usr/bin/vinix-session', '/usr/bin/vinix-timesync']!
pub const boot_link = '/usr/libexec/vinix-diagnostics-boot'
const boot_target = '../bin/vinix-diagnostics'
const input_archives = ['vinix.tar', 'ui2.tar', 'sysroot.tar', 'v-runtime.tar']!

pub struct File {
pub:
	path   string
	kind   string
	mode   i64 @[omitempty]
	bytes  i64
	sha256 string @[omitempty]
	target string @[omitempty]
}

pub struct Source {
pub:
	commit         string
	archive_sha256 string
	license        string
	license_sha256 string
}

pub struct Receipt {
pub:
	format                   int
	architecture             string
	source_date_epoch        i64
	vinix                    Source
	ui2                      Source
	sysroot_sha256           string
	v_runtime_sha256         string
	clang_sha256             string
	linker_sha256            string
	strip_sha256             string
	host_cc_sha256           string
	qualified_overlay_sha256 string
	files                    []File
}

pub struct Layer {
pub:
	receipt_sha256 string
	receipt        Receipt
}

fn commit_valid(value string) bool {
	return value.len == 40 && value.bytes().all((it >= `0` && it <= `9`) || (it >= `a` && it <= `f`))
}

fn source_valid(source Source, license string) bool {
	return commit_valid(source.commit) && pkgcore.digest_valid(source.archive_sha256)
		&& source.license == license && pkgcore.digest_valid(source.license_sha256)
}

fn validate(receipt Receipt, architecture string) ! {
	if receipt.format != 1 || architecture !in ['x86_64', 'aarch64']!
		|| receipt.architecture != architecture || !source_valid(receipt.vinix, 'GPL-2.0-or-later')
		|| !source_valid(receipt.ui2, 'MIT') {
		return error('invalid native desktop provenance identity')
	}
	devtoolsarchive.parse_epoch(receipt.source_date_epoch.str())!
	for digest in [receipt.sysroot_sha256, receipt.v_runtime_sha256, receipt.clang_sha256,
		receipt.linker_sha256, receipt.strip_sha256, receipt.host_cc_sha256,
		receipt.qualified_overlay_sha256] {
		if !pkgcore.digest_valid(digest) {
			return error('invalid native desktop provenance input digest')
		}
	}
	if receipt.files.len != executable_paths.len + 1 {
		return error('incomplete native desktop provenance file list')
	}
	for index, path in executable_paths {
		file := receipt.files[index]
		if file.path != path || file.kind != 'file' || file.mode != 0o755 || file.bytes < 64
			|| !pkgcore.digest_valid(file.sha256) || file.target != '' {
			return error('invalid native desktop executable receipt: ${path}')
		}
	}
	if receipt.files.last() != File{ path: boot_link, kind: 'symlink', target: boot_target } {
		return error('invalid native desktop diagnostics boot link receipt')
	}
}

pub fn match_image(text string, architecture string, files map[string]File) !Layer {
	if text.len == 0 || text.len > max_receipt_bytes {
		return error('invalid native desktop receipt size')
	}
	receipt := json2.decode[Receipt](text)!
	validate(receipt, architecture)!
	if text != json2.encode(receipt) + '\n' {
		return error('expected an unmodified native desktop qualification receipt')
	}
	for expected in receipt.files {
		actual := files[expected.path] or { return error('missing native desktop member: ${expected.path}') }
		if actual != expected {
			return error('native desktop member differs from its qualified overlay: ${expected.path}')
		}
	}
	return Layer{ receipt_sha256: sha256.hexhash(text), receipt: receipt }
}

fn input_hashes(directory string) !map[string]string {
	mut hashes := map[string]string{}
	for line in pkgcore.read_metadata(directory + '/SHA256SUMS')!.split_into_lines() {
		fields := line.split('  ')
		if fields.len != 2 || !pkgcore.digest_valid(fields[0]) || fields[1] !in input_archives
			|| fields[1] in hashes {
			return error('invalid native desktop qualification input checksum record')
		}
		hashes[fields[1]] = fields[0]
	}
	for name in input_archives {
		expected := hashes[name] or { return error('missing qualification input checksum: ${name}') }
		if pkgcore.hash_file(directory + '/' + name)! != expected {
			return error('native desktop qualification input differs: ${name}')
		}
	}
	return hashes
}

fn metadata_last_line(path string) !string {
	text := pkgcore.read_metadata(path)!.trim_space()
	if text == '' { return error('empty qualification metadata: ${path}') }
	return text.split_into_lines().last()
}

fn source(directory string, name string, license string, digest string) !Source {
	path := directory + '/' + name + '.tar'
	commit := metadata_last_line(directory + '/' + name + '-revision.log')!
	mut git := os.new_process(os.find_abs_path_of_executable('git')!)
	defer { git.close() }
	git.set_args(['get-tar-commit-id'])
	git.set_stdin_path(path)
	git.set_redirect_stdio_merged()
	git.run()
	archived_commit := git.stdout_slurp().trim_space()
	git.wait()
	if git.code != 0 || !commit_valid(commit) || archived_commit != commit {
		return error('qualification source archive does not identify the expected ${name} revision')
	}
	mut reader := tarstream.open_plain_bounded(path, max_receipt_bytes)!
	defer { reader.close() }
	for {
		member := reader.next() or {
			if err is tarstream.End {
				return error('missing qualification license in ${name} source archive')
			}
			return err
		}
		if member.name != 'LICENSE' { continue }
		if !member.regular() || member.size < 1 || member.size > 64 * 1024 {
			return error('invalid qualification license in ${name} source archive')
		}
		mut content := []u8{len: int(member.size)}
		reader.read(mut content)!
		return Source{ commit: commit, archive_sha256: digest, license: license, license_sha256: sha256.sum(content).hex() }
	}
	return error('missing qualification license in ${name} source archive')
}

fn overlay_files(path string, architecture string, epoch i64) ![]File {
	mut reader := tarstream.open_plain_bounded(path, max_receipt_bytes)!
	defer { reader.close() }
	mut seen := map[string]bool{}
	mut files := []File{}
	mut buffer := []u8{len: 64 * 1024}
	machine := if architecture == 'aarch64' { u8(183) } else { u8(62) }
	for {
		member := reader.next() or {
			if err is tarstream.End { break }
			return err
		}
		if member.name in seen || !member.name.starts_with('.') || member.mtime != epoch
			|| member.uid != 0 || member.gid != 0 {
			return error('duplicate or non-normalized native desktop overlay member: ${member.name}')
		}
		seen[member.name] = true
		if member.name in ['.', './usr', './usr/bin', './usr/libexec']! && member.kind == `5` {
			continue
		}
		name := member.name[1..]
		if name == boot_link && member.kind == `2` {
			files << File{ path: name, kind: 'symlink', bytes: member.size, target: member.linkname }
			continue
		}
		if name !in executable_paths || !member.regular() || member.size < 64 {
			return error('unexpected native desktop overlay member: ${member.name}')
		}
		count := reader.read(mut buffer)!
		if buffer[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1] || buffer[16..20] != [u8(2), 0, machine,
			0] {
			return error('expected a native ${architecture} ELF executable: ${name}')
		}
		mut digest := sha256.new()
		digest.write(buffer[..count])!
		for {
			length := reader.read(mut buffer)!
			if length == 0 { break }
			digest.write(buffer[..length])!
		}
		files << File{ path: name, kind: 'file', mode: member.mode, bytes: member.size, sha256: digest.sum([]u8{}).hex() }
	}
	files.sort(a.path < b.path)
	return files
}

pub fn record(architecture string, proof string) !string {
	if architecture !in ['x86_64', 'aarch64']! {
		return error('invalid native desktop architecture')
	}
	first := proof + '/run-1/overlay.tar'
	second := proof + '/run-2/overlay.tar'
	first_stat := os.lstat(first)!
	second_stat := os.lstat(second)!
	if first_stat.dev == second_stat.dev && first_stat.inode == second_stat.inode {
		return error('expected two independent native desktop overlay files')
	}
	overlay := pkgcore.hash_file(first)!
	if overlay != pkgcore.hash_file(second)! {
		return error('native desktop qualification overlays differ')
	}
	inputs := proof + '/inputs'
	epoch := devtoolsarchive.parse_epoch(metadata_last_line(inputs + '/epoch.log')!)!
	files := overlay_files(first, architecture, epoch)!
	hashes := input_hashes(inputs)!
	receipt := Receipt{
		format:                   1
		architecture:             architecture
		source_date_epoch:        epoch
		vinix:                    source(inputs, 'vinix', 'GPL-2.0-or-later', hashes['vinix.tar'])!
		ui2:                      source(inputs, 'ui2', 'MIT', hashes['ui2.tar'])!
		sysroot_sha256:           hashes['sysroot.tar']
		v_runtime_sha256:         hashes['v-runtime.tar']
		clang_sha256:             metadata_last_line(inputs + '/clang.sha256')!
		linker_sha256:            metadata_last_line(inputs + '/ld.lld.sha256')!
		strip_sha256:             metadata_last_line(inputs + '/strip.sha256')!
		host_cc_sha256:           metadata_last_line(inputs + '/cc.sha256')!
		qualified_overlay_sha256: overlay
		files:                    files
	}
	validate(receipt, architecture)!
	return json2.encode(receipt) + '\n'
}
