// SPDX-License-Identifier: GPL-2.0-or-later
module limineprovenance

import crypto.sha256
import json2
import os

fn C.mkdtemp(&char) &char

pub const receipt_path = '/boot/limine-provenance.json'
pub const receipt_limit = u64(16 * 1024)
pub const member_limit = u64(4 * 1024 * 1024)
const binary_archive_limit = u64(8 * 1024 * 1024)
const license_path = '/boot/limine-license.txt'
const notices_path = '/boot/limine-third-party.md'
const optical_efi_path = '/boot/limine-uefi-cd.bin'
const optical_bios_path = '/boot/limine-bios-cd.bin'
const bios_path = '/boot/limine-bios.sys'
const arm_efi_path = '/EFI/BOOT/BOOTAA64.EFI'
const amd_efi_path = '/EFI/BOOT/BOOTX64.EFI'
const release_origin = 'https://github.com/limine-bootloader/limine/releases/download'

pub struct Artifact {
pub:
	path   string
	bytes  u64
	sha256 string
}

struct InputArchive {
	url    string
	sha256 string
}

pub struct Receipt {
pub:
	format                 int = 1
	architecture           string
	version                string
	license                string
	binary_archive         InputArchive
	upstream_sources       InputArchive
	efi_origin             string
	vinix_efi_patch_sha256 string @[omitempty]
	// AMD64's BIOS CD bytes 8 through 63 are recorded with a zero boot info table.
	members []Artifact
}

pub struct Layer {
pub:
	receipt_sha256 string
	receipt        Receipt
	iso_members    []Artifact
}

pub fn member_paths(architecture string) ![]string {
	return match architecture {
		'aarch64' { [arm_efi_path, license_path, notices_path, optical_efi_path] }
		'x86_64' {
			[amd_efi_path, optical_bios_path, bios_path, license_path, notices_path, optical_efi_path]
		}
		else { return error('unsupported Limine architecture') }
	}
}

fn valid_digest(hash string) bool {
	return hash.len == 64 && hash.bytes().all((it >= `0` && it <= `9`) || (it >= `a` && it <= `f`))
}

fn valid_version(version string) bool {
	parts := version.split('.')
	return version.len <= 20 && parts.len == 3 && parts.all(it.len > 0 && it.is_int())
		&& version.bytes().all((it >= `0` && it <= `9`) || it == `.`)
}

fn binary_url(version string) string {
	return '${release_origin}/v${version}/limine-binary.tar.gz'
}

fn source_url(version string) string {
	return '${release_origin}/v${version}/limine-${version}.tar.gz'
}

fn (receipt Receipt) validate(architecture string) ! {
	paths := member_paths(architecture)!
	if receipt.format != 1 || receipt.architecture != architecture || !valid_version(receipt.version)
		|| receipt.license != 'BSD-2-Clause'
		|| receipt.binary_archive.url != binary_url(receipt.version)
		|| !valid_digest(receipt.binary_archive.sha256)
		|| receipt.upstream_sources.url != source_url(receipt.version)
		|| !valid_digest(receipt.upstream_sources.sha256) || receipt.members.len != paths.len {
		return error('invalid Limine provenance metadata')
	}
	match receipt.efi_origin {
		'upstream-binary' {
			if architecture != 'x86_64' || receipt.vinix_efi_patch_sha256 != '' {
				return error('invalid Limine upstream EFI origin')
			}
		}
		'vinix-source-build' {
			if architecture != 'aarch64' || !valid_digest(receipt.vinix_efi_patch_sha256) {
				return error('invalid Limine source build origin')
			}
		}
		'external-loader' {
			if architecture != 'aarch64' || receipt.vinix_efi_patch_sha256 != '' {
				return error('invalid externally supplied Limine EFI origin')
			}
		}
		else { return error('unknown Limine EFI origin') }
	}
	for index, member in receipt.members {
		if member.path != paths[index] || member.bytes == 0 || member.bytes > member_limit
			|| !valid_digest(member.sha256) || (member.path == optical_bios_path && member.bytes < 64) {
			return error('invalid Limine provenance member: ${member.path}')
		}
	}
}

pub fn read_bounded(path string, limit u64) ![]u8 {
	info := os.lstat(path)!
	if info.get_filetype() != .regular || info.size == 0 || info.size > limit {
		return error('invalid Limine provenance file: ${path}')
	}
	data := os.read_bytes(path)!
	if u64(data.len) != info.size {
		return error('Limine provenance file changed while being read: ${path}')
	}
	return data
}

fn artifact(path string, data []u8) Artifact {
	return Artifact{path, u64(data.len), sha256.sum(data).hex()}
}

fn measured(path string, data []u8) !Artifact {
	if path == optical_bios_path {
		// xorriso writes the standard El Torito boot info table here.
		if data.len < 64 { return error('short Limine BIOS CD image') }
		mut normalized := data.clone()
		for index in 8 .. 64 {
			normalized[index] = 0
		}
		return artifact(path, normalized)
	}
	return artifact(path, data)
}

pub fn parse(content string, architecture string) !Receipt {
	if u64(content.len) > receipt_limit { return error('oversized Limine provenance receipt') }
	receipt := json2.decode[Receipt](content)!
	receipt.validate(architecture)!
	if content != json2.encode(receipt) + '\n' {
		return error('Limine provenance receipt is not canonical')
	}
	return receipt
}

// The caller supplies the directory of individually extracted ISO files.
// No paths read from the receipt are used until its fixed member list is validated.
pub fn match_image(content string, architecture string, directory string) !Layer {
	receipt := parse(content, architecture)!
	mut actual := []Artifact{cap: receipt.members.len}
	for expected in receipt.members {
		data := read_bounded(os.join_path(directory, os.file_name(expected.path)), expected.bytes)!
		if measured(expected.path, data)! != expected {
			return error('Limine provenance member differs: ${expected.path}')
		}
		actual << artifact(expected.path, data)
	}
	return Layer{sha256.hexhash(content), receipt, actual}
}

fn archive_member(path string) string {
	return match path {
		license_path { 'LICENSE' }
		notices_path { '3RDPARTY.md' }
		else { os.file_name(path) }
	}
}

fn verify_archive(archive string, hash string) ! {
	if !valid_digest(hash) || sha256.sum(read_bounded(archive, binary_archive_limit)!).hex() != hash {
		return error('Limine binary archive does not match the expected digest')
	}
}

fn workspace() !string {
	selected := os.getenv('TMPDIR')
	// V's macOS temp_dir uses /tmp even when a build supplies TMPDIR.
	temp := if selected != '' { selected } else { os.temp_dir() }
	mut name := os.join_path(temp, 'vinix-limine-provenance-XXXXXX').bytes()
	name << u8(0)
	created := C.mkdtemp(unsafe { &char(name.data) })
	if isnil(created) {
		failure := os.error_posix()
		return error('cannot create Limine provenance workspace in ${temp}: ${failure.msg()}')
	}
	return unsafe { cstring_to_vstring(created).clone() }
}

// Stage the two redistributable notices and verify the files copied from the
// release archive against that archive, independently of the extraction cache.
pub fn stage(root string, arch string, version string, archive string, archive_hash string, source_hash string, extracted string, patch string) ! {
	paths := member_paths(arch)!
	verify_archive(archive, archive_hash)!
	archive_paths := paths.filter(it != arm_efi_path).map('limine-binary/' + archive_member(it))
	tar := os.find_abs_path_of_executable('tar')!
	directory := workspace()!
	defer { os.rmdir_all(directory) or {} }
	mut child := os.new_process(tar)
	defer { child.close() }
	child.set_args(['-xzf', os.abs_path(archive), '-C', directory, ...archive_paths])
	child.run()
	child.wait()
	if child.code != 0 { return error('cannot read Limine release archive members') }
	verify_archive(archive, archive_hash)!

	mut members := []Artifact{cap: paths.len}
	for path in paths {
		if path != arm_efi_path {
			original := read_bounded(os.join_path(directory, 'limine-binary', archive_member(path)), member_limit)!
			if path in [license_path, notices_path] {
				os.write_file_array(root + path, original)!
				os.chmod(root + path, 0o644)!
			} else {
				// The ARM CD image has already received the Vinix loader. Check
				// its original template separately and record the resulting bytes.
				input := if arch == 'aarch64' {
					os.join_path(extracted, archive_member(path))
				} else {
					root + path
				}
				if read_bounded(input, member_limit)! != original {
					return error('staged Limine input differs from pinned archive: ${path}')
				}
			}
		}
		members << measured(path, read_bounded(root + path, member_limit)!)!
	}
	receipt := Receipt{
		architecture:           arch
		version:                version
		license:                'BSD-2-Clause'
		binary_archive:         InputArchive{binary_url(version), archive_hash}
		upstream_sources:       InputArchive{source_url(version), source_hash}
		efi_origin:             if arch == 'x86_64' {
			'upstream-binary'
		} else if patch != '' {
			'vinix-source-build'
		} else {
			'external-loader'
		}
		vinix_efi_patch_sha256: if patch == '' {
			''
		} else {
			sha256.sum(read_bounded(patch, receipt_limit)!).hex()
		}
		members:                members
	}
	receipt.validate(arch)!
	os.write_file(root + receipt_path, json2.encode(receipt) + '\n')!
	os.chmod(root + receipt_path, 0o644)!
}
