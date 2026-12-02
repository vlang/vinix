// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import os
import tarstream
import time

const limine_cache_file = 'limine-binary-12.9.3.tar.gz'
const marker = './.vinix-image-id'
const build_inputs = ['build-support/limine-binary.sh',
	'build-support/find-v.sh', 'build-support/run-v-tool.sh', 'build-support/isoboot/main.v',
	'build-support/isoboot/disklayout', 'kernel/sysdisk/disklayout']
const disc_loader_path = '/boot/limine-uefi-cd.bin'
const efi_loader_path = '/EFI/BOOT/BOOTAA64.EFI'

fn command(argv []string, env map[string]string, cwd string, log string) !string {
	mut child := os.new_process(os.find_abs_path_of_executable(argv[0])!)
	defer { child.close() }
	child.set_args(argv[1..])
	child.set_environment(env)
	child.set_work_folder(cwd)
	child.set_redirect_stdio_merged()
	child.run()
	output := child.stdout_slurp()
	child.wait()
	os.write_file(log, argv.map(os.quoted_path(it)).join(' ') + '\n' + output)!
	if child.code != 0 { return error('${argv[0]} exited ${child.code}. See ${log}') }
	return output.trim_space()
}

fn file_hash(path string) !string {
	mut file := os.open(path)!
	defer { file.close() }
	mut digest := sha256.new()
	mut buffer := []u8{len: 64 * 1024}
	for {
		length := file.read(mut buffer) or {
			if err is os.Eof { break }
			return err
		}
		if length == 0 { break }
		digest.write(buffer[..length])!
	}
	return digest.sum([]u8{}).hex()
}

fn check_elf(header []u8, arch string) ! {
	machine := if arch == 'aarch64' { u8(183) } else { u8(62) }
	if header.len < 64 || header[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
		|| header[18] != machine || header[19] != 0 {
		return error('expected a native ${arch} ELF')
	}
}

struct ImagePayload {
	kernel    string
	initramfs string
	identity  string
	loader    string
}

fn extract_payload(iso string, work string, arch string, env map[string]string, log string) !ImagePayload {
	os.mkdir(work)!
	kernel := work + '/vinix'
	initramfs := work + '/initramfs.tar.gz'
	mut args := ['xorriso', '-no_rc', '-osirrox', 'on', '-indev', iso, '-extract', '/boot/vinix', kernel,
		'-extract', '/boot/initramfs.tar.gz', initramfs]
	loader := if arch == 'aarch64' { work + '/BOOTAA64.EFI' } else { '' }
	if loader != '' {
		args << ['-extract', efi_loader_path, loader, '-extract', disc_loader_path, work + '/uefi-cd.bin']
	}
	command(args, env, work, log)!
	if loader != '' {
		disc_loader := work + '/disc-BOOTAA64.EFI'
		command(['mcopy', '-i', work + '/uefi-cd.bin', '::${efi_loader_path}', disc_loader], env,
			work, log + '.efi')!
		if os.read_bytes(loader)! != os.read_bytes(disc_loader)! {
			return error('the ISO and its UEFI boot image have different EFI loaders')
		}
	}
	mut file := os.open(kernel)!
	defer { file.close() }
	mut header := []u8{len: 64}
	if file.read(mut header)! != header.len { return error('short kernel header') }
	check_elf(header, arch)!

	mut gzip := os.open(initramfs)!
	defer { gzip.close() }
	mut prefix := []u8{len: 42}
	if gzip.read(mut prefix)! != prefix.len || prefix[0..4] != [u8(0x1f), 0x8b, 8, 16]
		|| prefix[10..25].bytestr() != 'vinix-image-id=' || prefix[41] != 0 {
		return error('missing native Vinix initramfs identity')
	}
	id := prefix[25..41].bytestr()
	if id.bytes().any((it < `0` || it > `9`) && (it < `a` || it > `f`)) {
		return error('invalid native Vinix initramfs identity')
	}
	return ImagePayload{kernel, initramfs, id, loader}
}

struct ArchiveLayout {
	marker_offset u64
	entries       int
	desktop_entry u64
}

// The production builder appends the identity as its final USTAR member.
// Count the validated members to recover its byte offset without searching
// payload data for a name that could also occur inside an ordinary file.
fn archive_layout(payload ImagePayload, arch string, epoch ?i64) !ArchiveLayout {
	mut archive := tarstream.open_boot_ustar(payload.initramfs)!
	defer { archive.close() }
	mut offset := u64(0)
	mut identity_offset := u64(0)
	mut identity_found := false
	mut desktop := false
	mut desktop_entry := u64(0)
	mut entries := 0
	mut init := false
	mut busybox := false
	for {
		member := archive.next() or {
			if err is tarstream.End { break }
			return err
		}
		if identity_found { return error('unexpected member after the final image identity') }
		match member.name {
			'./sbin/init', 'sbin/init' { init = member.regular() && member.size > 0 }
			'./bin/busybox', 'bin/busybox' { busybox = member.regular() && member.size > 64 }
			'./usr/bin/vinix-desktop', 'usr/bin/vinix-desktop' {
				if !member.regular() || member.size < 64 {
					return error('missing real desktop executable')
				}
				mut header := []u8{len: 64}
				if archive.read(mut header)! != header.len { return error('short desktop header') }
				check_elf(header, arch)!
				if header[16] == 2 && header[17] == 0 {
					for index in 0 .. 8 {
						desktop_entry |= u64(header[24 + index]) << (8 * index)
					}
				}
				desktop = true
			}
			marker {
				if !member.regular() || member.size != 17 {
					return error('invalid identity member size')
				}
				mut data := []u8{len: 17}
				if archive.read(mut data)! != data.len || data.bytestr() != payload.identity + '\n' {
					return error('the gzip and USTAR identities disagree')
				}
				if stamp := epoch {
					if member.uid != 0 || member.gid != 0 || member.mtime != stamp || member.mode != 0o644 {
						return error('the rebuilt image identity metadata differs')
					}
				}
				identity_offset = offset
				identity_found = true
			}
			else {}
		}
		entries++
		offset += 512 + (u64(member.size) + 511) / 512 * 512
	}
	if !identity_found || !desktop || !init || !busybox {
		return error('expected a Vinix desktop release with a kernel, init, BusyBox and identity marker')
	}
	return ArchiveLayout{identity_offset, entries, desktop_entry}
}

fn recover_initramfs(payload ImagePayload, destination string, layout ArchiveLayout, env map[string]string, log string) !string {
	mut left := layout.marker_offset
	command(['gzip', '-dk', payload.initramfs], env, os.dir(destination), log)!
	mut input := os.open(payload.initramfs.all_before_last('.gz'))!
	defer { input.close() }
	mut output := os.create(destination)!
	defer { output.close() }
	mut buffer := []u8{len: 64 * 1024}
	mut digest := sha256.new()
	for left != 0 {
		length := input.read(mut buffer)!
		if length == 0 { return error('short decompressed archive') }
		keep := if u64(length) > left { int(left) } else { length }
		output.write(buffer[..keep])!
		digest.write(buffer[..keep])!
		left -= u64(keep)
	}
	// The standalone input can carry additional zero record padding from its
	// tar writer. Recover the original bytes using the existing image ID.
	zeros := []u8{len: 512}
	for block in 1 .. 129 {
		output.write(zeros)!
		digest.write(zeros)!
		if block < 2 { continue }
		pin := digest.sum([]u8{}).hex()
		if pin[..16] == payload.identity { return pin }
	}
	return error('the original standalone initramfs padding did not match the release identity')
}

fn assemble(state string, side string, proof string, source ImagePayload, initramfs string, limine string, arch string, base map[string]string, tz string, mtime i64, mask string) !string {
	work := state + '/' + side
	repo := work + '/source'
	build := work + '/build'
	os.mkdir_all(repo)!
	os.mkdir_all(build + '/limine')!
	os.mkdir(work + '/tmp')!
	command(['tar', '-xf', proof + '/source.tar'], base, repo, proof + '/' + side + '-extract.log')!
	input_kernel := work + '/kernel'
	input_initramfs := work + '/initramfs.tar'
	input_limine := build + '/limine/' + limine_cache_file
	mut inputs := {input_kernel: source.kernel, input_initramfs: initramfs, input_limine: limine}
	loader := work + '/BOOTAA64.EFI'
	if arch == 'aarch64' { inputs[loader] = source.loader }
	for path, input in inputs {
		os.cp(input, path)!
		os.utime(path, mtime, mtime)!
		if file_hash(path)! != file_hash(input)! { return error('cold build input copy differs') }
	}
	iso := proof + '/' + side + '.iso'
	mut env := base.clone()
	env['TZ'] = tz
	env['TMPDIR'] = work + '/tmp'
	env['VTMP'] = env['TMPDIR']
	env['VCACHE'] = work + '/tmp/v-cache'
	env['VTOOLS_CACHE_DIR'] = work + '/tmp/tool-cache'
	prefix := 'VINIX_${arch.to_upper()}'
	env['${prefix}_ISO_BUILD_DIR'] = build
	env['${prefix}_KERNEL'] = input_kernel
	env['${prefix}_INITRAMFS'] = input_initramfs
	env['${prefix}_ISO'] = iso
	if arch == 'aarch64' { env['VINIX_AARCH64_ISO_EFI'] = loader }
	command(['bash', '-c', 'umask "$1"; exec "$2"', 'iso-rebuild', mask,
		repo + '/build-support/build-${arch}-iso.sh'], env, repo, proof + '/' + side + '-build.log')!
	return iso
}

fn arm_boot_accelerator() []string {
	$if macos && arm64 {
		if os.getenv('VINIX_HWTEST_TCG') != '1' { return ['-accel', 'hvf', '-cpu', 'host'] }
	}
	return ['-accel', 'tcg', '-cpu', 'max']
}

fn boot_arm_release(iso string, firmware string, layout ArchiveLayout, env map[string]string) ! {
	if layout.desktop_entry == 0 { return error('the AArch64 boot witness needs a static desktop entry point') }
	qemu := os.find_abs_path_of_executable('qemu-system-aarch64')!
	log := iso + '.serial.log'
	argv := [qemu, '-machine', 'virt,gic-version=3', ...arm_boot_accelerator(), '-smp', '1', '-m', '4096',
		'-bios', firmware, '-device', 'virtio-scsi-pci,id=replay-scsi', '-drive',
		'if=none,id=replay-iso,media=cdrom,format=raw,readonly=on,file=${iso.replace(',', ',,')}',
		'-device', 'scsi-cd,bus=replay-scsi.0,drive=replay-iso,bootindex=1', '-device', 'ramfb',
		'-device', 'virtio-keyboard-device', '-device', 'virtio-tablet-device',
		'-display', 'none', '-monitor', 'none', '-nic', 'none', '-serial', 'file:${log}', '-no-reboot']
	os.write_file(iso + '.qemu-command.txt', argv.map(os.quoted_path(it)).join(' ') + '\n')!
	mut child := os.new_process(qemu)
	defer { child.close() }
	child.set_args(argv[1..])
	child.set_environment(env)
	child.set_redirect_stdio_merged()
	child.run()
	deadline := time.sys_mono_now() + u64(120 * time.second)
	entry := ' entry=0x${layout.desktop_entry.hex()}'
	archive := 'initramfs: Done (${layout.entries} entries)'
	mut started := false
	for time.sys_mono_now() < deadline {
		if os.is_file(log) && os.file_size(log) > 8 * 1024 * 1024 { break }
		serial := os.read_file(log) or { '' }
		if serial.contains('FATAL EXCEPTION:') { break }
		if serial.contains(archive) && serial.contains('*** Starting /sbin/init ***')
			&& serial.split_into_lines().any(it.contains('base=0x0 phdr=') && it.trim_space().ends_with(entry)) {
			started = true
			break
		}
		if !child.is_alive() { break }
		time.sleep(200 * time.millisecond)
	}
	if child.is_alive() { child.signal_kill() }
	output := child.stdout_slurp()
	child.wait()
	os.write_file(iso + '.qemu.log', output)!
	if !started { return error('AArch64 UEFI did not load the desktop. See ${log}') }
	os.write_file(iso + '.boot-result.txt', '${archive}\n/sbin/init started\nNative desktop ELF${entry} loaded\n')!
}

fn qualify() ! {
	if os.args.len != 7 && (os.args.len != 9 || os.args[7] != '--aarch64') {
		return error('usage: release-iso-reproducibility NEW_STATE REPO REVISION RELEASE_ISO ISO_SHA256 LIMINE-12.9.3-TAR.GZ [--aarch64 EDK2-FIRMWARE]')
	}
	arch := if os.args.len == 9 { 'aarch64' } else { 'amd64' }
	firmware := if arch == 'aarch64' { os.real_path(os.args[8]) } else { '' }
	state := os.abs_path(os.args[1])
	repo := os.real_path(os.args[2])
	revision := os.args[3]
	input := os.real_path(os.args[4])
	expected := os.args[5]
	limine := os.real_path(os.args[6])
	if file_hash(input)! != expected { return error('release ISO checksum differs') }
	if arch == 'aarch64' && !os.is_file(firmware) { return error('expected AArch64 EDK2 firmware') }
	os.mkdir(state, mode: 0o700)!
	proof := state + '/proof'
	os.mkdir(proof)!
	os.mkdir(state + '/offline')!
	os.symlink(os.find_abs_path_of_executable('false')!, state + '/offline/curl')!
	mut env := os.environ()
	env['PATH'] = state + '/offline:' + os.getenv('PATH')
	env['LC_ALL'] = 'C'
	env['VINIX_CMDLINE'] = ''
	commit := command(['git', 'rev-parse', '--verify', '--end-of-options', revision + '^{commit}'],
		env, repo, proof + '/revision.log')!
	env['SOURCE_DATE_EPOCH'] = command(['git', 'show', '-s', '--format=%ct', commit], env, repo,
		proof + '/epoch.log')!
	receipt_tool := 'build-support/limine-provenance.v'
	mut inputs := build_inputs.clone()
	if command(['git', 'ls-tree', '--name-only', commit, '--', receipt_tool], env, repo,
		proof + '/provenance-source.log')! == receipt_tool {
		inputs << [receipt_tool, 'build-support/limineprovenance']
	}
	command(['git', 'archive', '-o', proof + '/source.tar', commit, ...inputs,
		'build-support/build-${arch}-iso.sh'], env, repo,
		proof + '/source.log')!
	for tool in ['v', 'cc', 'gzip', 'xorriso', 'tar', 'mformat'] {
		flag := if tool == 'mformat' { '-V' } else { '--version' }
		command([tool, flag], env, repo, proof + '/' + tool + '-version.log')!
	}
	source := extract_payload(input, state + '/release', arch, env, proof + '/release-extract.log')!
	initramfs := state + '/release/standalone.tar'
	source_layout := archive_layout(source, arch, none)!
	seed := recover_initramfs(source, initramfs, source_layout, env, proof + '/release-inflate.log')!
	mut pins := '${expected}  ${input}\n${file_hash(limine)!}  ${limine}\n${file_hash(source.kernel)!}  release/boot/vinix\n${seed}  release/standalone.tar\n'
	if arch == 'aarch64' {
		command(['qemu-system-aarch64', '--version'], env, repo, proof + '/qemu-version.log')!
		pins += '${file_hash(source.loader)!}  release/EFI/BOOT/BOOTAA64.EFI\n${file_hash(firmware)!}  ${firmware}\n'
	}
	os.write_file(proof + '/inputs.sha256', pins)!

	first := assemble(state, 'build-A', proof, source, initramfs, limine, arch, env, 'Pacific/Honolulu', 1500000000, '022')!
	time.sleep(1100 * time.millisecond)
	second := assemble(state, 'build-B', proof, source, initramfs, limine, arch, env, 'Asia/Tokyo', 1600000000, '077')!
	command(['cmp', '-s', first, second], env, state, proof + '/byte-compare.log')!
	rebuilt := extract_payload(first, state + '/recovered', arch, env, proof + '/rebuilt-extract.log')!
	epoch := env['SOURCE_DATE_EPOCH'].i64()
	rebuilt_layout := archive_layout(rebuilt, arch, epoch)!
	if recover_initramfs(rebuilt, state + '/recovered/standalone.tar', rebuilt_layout, env, proof + '/rebuilt-inflate.log')! != seed
		|| file_hash(rebuilt.kernel)! != file_hash(source.kernel)! || file_hash(input)! != expected
		|| (arch == 'aarch64' && file_hash(rebuilt.loader)! != file_hash(source.loader)!) {
		return error('the production payload changed during replay')
	}
	catalog := command(['xorriso', '-no_rc', '-indev', first, '-pvd_info', '-report_el_torito',
		'plain'],
		env, state, proof + '/catalog.log')!
	date := time.unix(epoch).custom_format('YYYYMMDDHHmmss') + '00'
	entries := catalog.split_into_lines().filter(it.starts_with('El Torito boot img'))
	if !catalog.contains(date) || entries.filter(it.contains(' UEFI ')).len != 1
		|| entries.len != if arch == 'aarch64' { 1 } else { 2 }
		|| (arch == 'amd64' && entries.filter(it.contains(' BIOS ')).len != 1) {
		return error('missing fixed image timestamp or expected El Torito boot entries')
	}
	if arch == 'aarch64' {
		boot_arm_release(first, firmware, rebuilt_layout, env)!
		boot_arm_release(second, firmware, rebuilt_layout, env)!
	}
	pin := file_hash(first)!
	os.write_file(proof + '/result.txt', 'SHA-256 ${pin}\nBytes ${os.file_size(first)}\nBoth ${arch} cold production assemblies match.\n')!
	println('${arch} production ISO reproducibility PASS ${os.file_size(first)} bytes SHA-256 ${pin}')
}

fn main() {
	qualify() or {
		eprintln('release ISO reproducibility: ${err}')
		exit(1)
	}
}
