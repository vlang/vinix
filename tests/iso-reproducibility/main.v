// SPDX-License-Identifier: GPL-2.0-or-later
module main

import compress.gzip
import crypto.sha256
import os
import strconv
import time

const source_date = i64(1700000001)
const invalid_date = '4354819200'

fn run(argv []string, env map[string]string, log string) !os.Result {
	mut proc := os.new_process(os.find_abs_path_of_executable(argv[0])!)
	defer { proc.close() }
	proc.set_args(argv[1..])
	proc.set_environment(env)
	proc.set_redirect_stdio_merged()
	proc.run()
	output := proc.stdout_slurp()
	proc.wait()
	os.write_file(log, output)!
	return os.Result{ exit_code: proc.code, output: output }
}

fn checked(argv []string, env map[string]string, log string) !string {
	result := run(argv, env, log)!
	if result.exit_code != 0 {
		return error('${argv[0]} failed (${result.exit_code}). See ${log}\n${result.output}')
	}
	return result.output
}

fn build(repo string, path string, arch string, date ?string, zone string, mtime i64, source string) !string {
	os.mkdir(path)!
	os.symlink(os.join_path(source, 'limine'), os.join_path(path, 'limine'))!
	kernel := os.join_path(path, 'kernel')
	initramfs := os.join_path(path, 'initramfs.tar')
	loader := os.join_path(path, 'BOOTAA64.EFI')
	for input in [kernel, initramfs, loader] {
		os.cp(os.join_path(source, os.file_name(input)), input)!
		os.utime(input, mtime, mtime)!
	}
	iso := os.join_path(path, 'vinix.iso')
	mut env := os.environ()
	if epoch := date { env['SOURCE_DATE_EPOCH'] = epoch } else { env.delete('SOURCE_DATE_EPOCH') }
	env['TZ'] = zone
	env['LC_ALL'] = 'C'
	env['VINIX_CMDLINE'] = ''
	key := 'VINIX_${arch.to_upper()}'
	env['${key}_ISO_BUILD_DIR'] = path
	env['${key}_KERNEL'] = kernel
	env['${key}_INITRAMFS'] = initramfs
	env['${key}_ISO'] = iso
	env['VINIX_AARCH64_ISO_EFI'] = loader
	log := os.join_path(path, 'build.log')
	result := run([os.join_path(repo, 'build-support', 'build-${arch}-iso.sh')], env, log)!
	if date == ?string(invalid_date) {
		if result.exit_code == 0 || !result.output.contains('SOURCE_DATE_EPOCH must be') || os.exists(iso) {
			return error('invalid epoch was not rejected. See ${log}')
		}
		return ''
	}
	if result.exit_code != 0 || !os.is_file(iso) {
		return error('${arch} build failed (${result.exit_code}). See ${log}\n${result.output}')
	}
	return iso
}

fn tar_octal(raw []u8) !i64 {
	return strconv.parse_int(raw.bytestr().trim(' \x00'), 8, 64)
}

fn check_iso(iso string, arch string, source string) ! {
	path := os.dir(iso)
	env := os.environ()
	info := checked(['xorriso', '-no_rc', '-indev', iso, '-pvd_info', '-report_el_torito', 'plain'],
		env, os.join_path(path, 'catalog.log'))!
	image_count := info.split_into_lines().filter(it.starts_with('El Torito boot img')).len
	if !info.contains('2023111422132100') || image_count != if arch == 'amd64' { 2 } else { 1 } {
		return error('volume date or boot catalog does not match for ${arch}\n${info}')
	}
	archive := os.join_path(path, 'verified-initramfs.tar.gz')
	checked(['xorriso', '-no_rc', '-osirrox', 'on', '-indev', iso, '-extract', '/boot/initramfs.tar.gz',
		archive],
		env, os.join_path(path, 'extract.log'))!
	compressed := os.read_bytes(archive)!
	original := os.read_bytes(os.join_path(source, 'initramfs.tar'))!
	id := sha256.sum(original).hex()[..16]
	comment := 'vinix-image-id=${id}\x00'
	if compressed.len <= 10 + comment.len || compressed[10..10 + comment.len].bytestr() != comment {
		return error('missing initramfs gzip identity')
	}
	data := gzip.decompress(compressed)!
	// The fixture starts with one short ustar payload and its data block.
	if data.len < 2048 || data[..1024] != original[..1024] {
		return error('original initramfs member differs')
	}
	marker := data[1024..1536]
	if marker[..100].bytestr().trim_right('\x00') != './.vinix-image-id'
		|| tar_octal(marker[108..116])! != 0 || tar_octal(marker[116..124])! != 0
		|| tar_octal(marker[136..148])! != source_date || data[1536..1553].bytestr() != '${id}\n' {
		return error('appended initramfs identity or metadata differs')
	}
	if arch == 'aarch64' {
		cd := os.join_path(path, 'verified-uefi-cd.bin')
		checked(['xorriso', '-no_rc', '-osirrox', 'on', '-indev', iso, '-extract',
			'/boot/limine-uefi-cd.bin', cd],
			env, os.join_path(path, 'extract-cd.log'))!
		loader := os.join_path(path, 'verified-BOOTAA64.EFI')
		checked(['mcopy', '-i', cd, '::/EFI/BOOT/BOOTAA64.EFI', loader], env, os.join_path(path, 'extract-loader.log'))!
		if os.read_bytes(loader)! != os.read_bytes(os.join_path(source, 'BOOTAA64.EFI'))! {
			return error('EFI CD loader differs from the pinned input')
		}
	}
}

fn check_limine_inventory(tool string, repo string, iso string, arch string) ! {
	path := os.dir(iso)
	env := os.environ()
	revision := checked(['git', '-C', repo, 'rev-parse', 'HEAD'], env, path + '/revision.log')!.trim_space()
	architecture := if arch == 'amd64' { 'x86_64' } else { arch }
	compiler := os.getenv_opt('VEXE') or { os.find_abs_path_of_executable('v')! }
	inputs := [architecture, 'iso-2026-12-02', 'stable', 'vlang/vinix', repo, revision,
		path + '/no-ui2', compiler]
	first := checked([tool, 'record', iso, ...inputs], env, path + '/image-manifest.json')!
	second := checked([tool, 'record', iso, ...inputs], env, path + '/image-manifest-repeat.json')!
	origin := if arch == 'amd64' { 'upstream-binary' } else { 'external-loader' }
	if first != second || !first.contains('"efi_origin":"${origin}"')
		|| !first.contains('"/boot/limine-third-party.md"') || !first.contains('"iso_members":[') {
		return error('Limine optical inventory was absent or inconsistent')
	}
	checked([tool, 'verify', iso, path + '/image-manifest.json'], env, path + '/manifest-verify.log')!

	// The receipt is unchanged in this copy, so the verifier must refuse the
	// notice itself, independently of any previously recorded whole-ISO hash.
	notice := path + '/replacement-license.txt'
	tampered := path + '/altered-license.iso'
	os.write_file(notice, 'Different license bytes\n')!
	checked(['xorriso', '-no_rc', '-indev', iso, '-outdev', tampered, '-map', notice,
		'/boot/limine-license.txt'], env, path + '/altered-image.log')!
	refusal := run([tool, 'record', tampered, ...inputs], env, path + '/altered-manifest.log')!
	if refusal.exit_code == 0
		|| !refusal.output.contains('Limine provenance member differs: /boot/limine-license.txt') {
		return error('changed Limine notice was not rejected')
	}
}

fn verify() ! {
	if os.args.len !in [4, 5]! {
		return error('usage: iso-reproducibility NEW_STATE LIMINE_BINARY_ARCHIVE PATCHED_BOOTAA64_EFI [IMAGE_MANIFEST_TOOL]')
	}
	repo := os.real_path(os.join_path(os.dir(@FILE), '..', '..'))
	state := os.abs_path(os.args[1])
	os.mkdir(state, mode: 0o700)!
	source := os.join_path(state, 'inputs')
	os.mkdir(source)!
	cache := os.join_path(source, 'limine')
	os.mkdir(cache)!
	os.cp(os.args[2], os.join_path(cache, 'limine-binary-12.9.3.tar.gz'))!
	os.cp(os.args[3], os.join_path(source, 'BOOTAA64.EFI'))!
	os.write_file(os.join_path(source, 'kernel'), 'Synthetic kernel fixture\n')!
	payload := os.join_path(source, 'payload')
	os.write_file(payload, 'Fixed initramfs member\n')!
	os.utime(payload, source_date, source_date)!
	env := os.environ()
	checked(['tar', '--format=ustar', '-cf', os.join_path(source, 'initramfs.tar'), '-C', source,
		'payload'],
		env, os.join_path(state, 'tar.log'))!
	for arch in ['amd64', 'aarch64'] {
		first := build(repo, os.join_path(state, '${arch}-first'), arch, source_date.str(),
			'Pacific/Honolulu', 1500000000, source)!
		time.sleep(2100 * time.millisecond)
		second := build(repo, os.join_path(state, '${arch} second'), arch, source_date.str(),
			'Asia/Tokyo', 1600000000, source)!
		bytes := os.read_bytes(first)!
		if bytes != os.read_bytes(second)! {
			return error('${arch} ISO assemblies are not byte-identical')
		}
		check_iso(first, arch, source)!
		if os.args.len == 5 {
			check_limine_inventory(os.abs_path(os.args[4]), repo, first, arch)!
		}
		println('${arch} reproducible ISO PASS ${bytes.len} bytes SHA-256 ${sha256.sum(bytes).hex()}')
	}
	build(repo, os.join_path(state, 'invalid-epoch'), 'amd64', invalid_date, 'UTC0', source_date, source)!
	build(repo, os.join_path(state, 'unset-epoch'), 'amd64', none, 'UTC0', source_date, source)!
	println('Invalid epoch refusal and unset epoch assembly PASS')
}

fn main() {
	verify() or {
		eprintln('iso-reproducibility: ${err}')
		exit(1)
	}
}
