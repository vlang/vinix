// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import hwhost
import json2
import os
import time
import tools.sourcecommand

const sector_bytes = i64(512)
const disk_bytes = i64(10) << 30
const foreign_first = i64(2048)
const foreign_sectors = i64(8 << 20) / sector_bytes
const esp_sectors = i64(64 << 20) / sector_bytes
const root_sectors = (i64(4) << 30) / sector_bytes
const old_esp = foreign_first + foreign_sectors
const old_root = old_esp + esp_sectors
const next_esp = old_root + root_sectors
const next_root = next_esp + esp_sectors
const old_guid = '20000000-0000-4000-8000-000000000001'
const next_guid = '20000000-0000-4000-8000-000000000002'
const old_entry = 'Install Vinix on an SSD partition (UEFI)'
const next_entry = 'Install Vinix in the alternate system slot (UEFI)'

struct Boot {
	name string
	expect string
	iso string
	alternate bool
	interrupt bool
	challenge string
	devices []string
}

fn checked(args []string) ! {
	result := os.exec(args)
	if result.exit_code != 0 { return error('${args[0]} failed: ${result.output}') }
}

fn read_at(path string, offset i64, size int) ![]u8 {
	mut file := os.open(path)!
	defer { file.close() }
	data := file.read_bytes_at(size, u64(offset))
	if data.len != size { return error('short read from ${path}') }
	return data
}

fn write_at(path string, offset i64, data []u8) ! {
	mut file := os.open_file(path, 'r+')!
	defer { file.close() }
	file.seek(offset, .start)!
	unsafe { file.write_full_buffer(data.data, uint(data.len))! }
}

fn extent_digest(path string, offset i64, size i64) !string {
	mut file := os.open(path)!
	defer { file.close() }
	file.seek(offset, .start)!
	mut digest := sha256.new()
	mut buffer := []u8{len: 1024 * 1024}
	mut total := i64(0)
	for total < size {
		remaining := size - total
		mut chunk := unsafe { buffer[..if remaining < buffer.len { int(remaining) } else { buffer.len }] }
		count := file.read(mut chunk)!
		if count <= 0 { return error('short read from ${path}') }
		digest.write(chunk[..count])!
		total += count
	}
	return digest.sum([]u8{}).hex()
}

fn original_partition_digest(path string) !string {
	return extent_digest(path, old_esp * sector_bytes, (esp_sectors + root_sectors) * sector_bytes)
}

fn disk_layout_digest(path string) ![]string {
	return [extent_digest(path, 0, 34 * sector_bytes)!,
		extent_digest(path, disk_bytes - 33 * sector_bytes, 33 * sector_bytes)!,
		extent_digest(path, foreign_first * sector_bytes, foreign_sectors * sector_bytes)!]
}

fn build_iso(host hwhost.Host, state string, guest string, admin string, diagnostics string, session string,
	kernel string, release string, entry string, ssh_payload string) !string {
	stage := os.join_path(state, release)
	extras := os.join_path(stage, 'extras', 'etc')
	os.mkdir_all(extras)!
	os.write_file(os.join_path(extras, 'vinix-release'), release + '\n')!
	if admin != '' {
		bin := os.join_path(stage, 'extras', 'usr', 'bin')
		os.mkdir_all(bin)!
		os.mkdir_all(os.join_path(stage, 'extras', 'run'))!
		path := os.join_path(bin, 'vinix-admin')
		os.cp(admin, path)!
		os.chmod(path, 0o755)!
		if session != '' {
			os.cp(session, os.join_path(bin, 'vinix-session'))!
			os.chmod(os.join_path(bin, 'vinix-session'), 0o755)!
		}
		helper := os.join_path(stage, 'extras', 'usr', 'libexec')
		os.mkdir_all(helper)!
		os.mkdir_all(os.join_path(stage, 'extras', 'var', 'log'))!
		boot_probe := os.join_path(helper, 'vinix-diagnostics-boot')
		os.cp(diagnostics, boot_probe)!
		os.chmod(boot_probe, 0o755)!
		command := os.join_path(bin, 'vinix-diagnostics')
		os.cp(diagnostics, command)!
		os.chmod(command, 0o755)!
	}
	if ssh_payload != '' { checked(['cp', '-Rp', ssh_payload + '/.', os.dir(extras)])! }
	archive := hwhost.build_initramfs(guest, 'alternate-install', stage,
		os.dir(extras))!
	assembled := hwhost.boot_media(host, kernel, archive, '', stage)!.last()
	config := os.join_path(stage, 'limine.conf')
	checked(['xorriso', '-osirrox', 'on', '-indev', assembled, '-extract',
		'/boot/limine.conf', config])!
	// Isolate the actual generated entry so the test can boot unattended. The
	// kernel, initramfs and disk boot template remain the standard ISO bytes.
	mut selected := []string{}
	for line in os.read_file(config)!.split_into_lines() {
		if line == '/${entry}' { selected << line; continue }
		if selected.len == 0 { continue }
		if line.starts_with('/') { break }
		selected << line
	}
	if selected.len == 0 { return error('generated installer menu is missing ${entry}') }
	options := os.join_path(stage, 'selected.conf')
	os.write_file(options, 'timeout: 0\nserial: yes\nverbose: yes\n\n' + selected.join('\n') + '\n')!
	selected_iso := os.join_path(stage, 'selected.iso')
	checked(['xorriso', '-return_with', 'FAILURE', '32', '-indev', assembled,
		'-outdev', selected_iso, '-map', options, '/boot/limine.conf', '-boot_image', 'any', 'replay'])!
	return selected_iso
}

fn wait_for(mut process os.Process, log string, marker string, deadline u64) ! {
	for time.sys_mono_now() < deadline {
		data := os.read_file(log) or { '' }
		if data.contains(marker) { return }
		if data.contains('VINIX SLOT FAIL') || !process.is_alive() { break }
		time.sleep(50 * time.millisecond)
	}
	return error('guest did not report ${marker}. See ${log}')
}

fn boot(host hwhost.Host, variables string, root string, disk string, spec Boot) ! {
	log := os.join_path(root, spec.name + '.log')
	vars := os.join_path(root, spec.name + '.fd')
	if spec.iso == '' {
		if spec.alternate {
			select_esp(variables, vars, 6, next_esp, next_guid)!
		} else {
			select_esp(variables, vars, 2, old_esp, old_guid)!
		}
	} else {
		os.cp(variables, vars)!
	}
	mut argv := ['-machine', 'q35,smm=off', ...host.accelerator(), '-m', '1536', '-drive',
		'if=pflash,format=raw,unit=0,readonly=on,file=${host.firmware}', '-drive',
		'if=pflash,format=raw,unit=1,file=${vars}', '-drive',
		'format=raw,file=${disk},cache=none' + if spec.interrupt { ',bps_wr=4194304' } else { '' },
		'-display', 'none', '-monitor', 'none',
		'-nic', 'none', '-no-reboot']
	if spec.iso != '' { argv << ['-boot', 'order=d', '-cdrom', spec.iso] }
	if spec.challenge != '' { return receive_receipt(host, root, log, argv, spec) }
	argv << ['-serial', 'file:${log}']
	os.write_file(os.join_path(root, spec.name + '.argv.json'), json2.encode([host.qemu, ...argv]) + '\n')!
	mut process := os.new_process(host.qemu)
	process.set_args(argv)
	process.run()
	defer {
		if process.is_alive() { process.signal_kill() }
		process.wait()
		process.close()
	}
	deadline := time.sys_mono_now() + u64(240 * time.second)
	if spec.interrupt {
		// The guest flushed the pending seed. Retain evidence of a partial
		// write to the ESP before interrupting its rate-limited raw host disk.
		for time.sys_mono_now() < deadline {
			if read_at(disk, next_esp * sector_bytes, 512)!.any(it != 0) { break }
			if !process.is_alive() { return error('candidate installer exited before writing EFI files. See ${log}') }
			time.sleep(25 * time.millisecond)
		}
		process.signal_kill()
		process.wait()
		if !read_at(disk, next_root * sector_bytes, 128)!.bytestr().starts_with('vinix-iso-partition-v1-')
			|| read_at(disk, next_esp * sector_bytes, 512)!.all(it == 0)
			|| os.read_file(log)!.contains('sysdisk: installed;') {
			return error('failed to interrupt a pending candidate installation')
		}
		return
	}
	wait_for(mut process, log, spec.expect, deadline)!
	for _ in 0 .. 100 {
		if !process.is_alive() {
			process.wait()
			if process.code == 0 { return }
			return error('guest exited with ${process.code}. See ${log}')
		}
		time.sleep(100 * time.millisecond)
	}
	return error('guest did not power off. See ${log}')
}

fn run() ! {
	if os.args.len > 1 && os.args[1] == '--boot-once' {
		return boot_once(os.args[2..])
	}
	if os.args.len > 1 && os.args[1] == '--boot-health' {
		return boot_health(os.args[2..], .installed)
	}
	if os.args.len > 1 && os.args[1] == '--boot-health-ready' {
		return boot_health(os.args[2..], .first_frame)
	}
	if os.args.len > 1 && os.args[1] == '--boot-health-live' {
		return boot_health(os.args[2..], .live)
	}
	if os.args.len > 1 && os.args[1] == '--boot-promote-live' {
		return boot_health(os.args[2..], .promotion)
	}
	if os.args.len > 1 && os.args[1] == '--boot-health-staged' {
		return boot_staged_promotion(os.args[2..])
	}
	if os.args.len > 1 && os.args[1] == '--boot-health-ssh' {
		return boot_ssh_health(os.args[2..])
	}
	if os.args.len > 1 && os.args[1] == '--managed-template' {
		return boot_managed_template(os.args[2..])
	}
	if os.args.len > 1 && os.args[1] == '--managed-slot-trial' {
		return boot_managed_slot_trial(os.args[2..], false)
	}
	if os.args.len > 1 && os.args[1] == '--managed-slot-trial-ssh' {
		return boot_managed_slot_trial(os.args[2..], true)
	}
	signed_ssh := os.args.len == 10 && os.args[5] == '--signed-ssh'
	signed := signed_ssh || (os.args.len == 9 && os.args[5] in ['--signed', '--signed-live'])
	if os.args.len != 5 && !signed {
		return error('usage: run ORIGINAL_KERNEL CANDIDATE_KERNEL OVMF_VARS NEW_STATE_DIR [--signed|--signed-live SYSTEM_UPDATE IMAGE_MANIFEST RELEASE_SIGNATURE | --signed-ssh SYSTEM_UPDATE IMAGE_MANIFEST RELEASE_SIGNATURE NETWORK_ROOT]')
	}
	state := os.abs_path(os.args[4])
	os.mkdir(state, mode: 0o700)!
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, 'x86_64', '')!
	variables := os.real_path(os.args[3])
	guest := hwhost.build_program_with_flags(host, os.join_path(root, 'tests', 'iso-alternate-install', 'guest'),
		os.join_path(state, 'guest'), 'init', ['.'], ['-enable-globals'])!
	work := if signed { sourcecommand.temporary('vinix-slot-sign')! } else { '' }
	defer { if work != '' { os.rmdir_all(work) or {} } }
	signing := if signed { init_signing(host, state, work, os.args[6..9])! } else { Signing{} }
	admin := if signed {
		hwhost.build_program_with_flags(host, os.join_path(root, 'tools', 'accounts', 'admin.v'),
			os.join_path(state, 'guest'), 'vinix-admin', ['.', 'tools/accounts'], ['-manualfree'])!
	} else { '' }
	diagnostics := if signed {
		hwhost.build_program_with_flags(host, os.join_path(root, 'desktop', 'services', 'diagnostics'),
			os.join_path(state, 'guest'), 'vinix-diagnostics', ['.'], ['-manualfree'])!
	} else { '' }
	session := if signed && (signed_ssh || os.args[5] == '--signed-live') {
		hwhost.build_program_with_flags(host, os.join_path(root, 'desktop', 'services', 'session'),
			os.join_path(state, 'guest'), 'vinix-session', ['.'], ['-manualfree', '-enable-globals'])!
	} else { '' }
	ssh_payload := if signed_ssh { stage_signed_ssh(host, state, os.real_path(os.args[9]))! } else { '' }
	old := if signed { original_tag } else { 'original' }
	next := if signed { candidate_tag } else { 'candidate' }
	original := build_iso(host, state, guest, admin, diagnostics, session, os.real_path(os.args[1]), old,
		old_entry, ssh_payload)!
	candidate := build_iso(host, state, guest, admin, diagnostics, session, os.real_path(os.args[2]), next,
		next_entry, ssh_payload)!
	old_iso := if signed { signing.stage_iso(host, state, original, old, 'iso-preview-2026-11-28')! } else { StagedIso{path: original} }
	new_iso := if signed { signing.stage_iso(host, state, candidate, next, old)! } else { StagedIso{path: candidate} }
	disk := os.join_path(state, 'target.raw')
	checked(['truncate', '-s', disk_bytes.str(), disk])!
	checked(['sgdisk', '--clear',
		'--new=1:${foreign_first}:${old_esp - 1}', '--change-name=1:Existing data',
		'--new=2:${old_esp}:${old_root - 1}', '--typecode=2:ef00', '--change-name=2:Vinix Boot',
		'--partition-guid=2:${old_guid}', '--new=4:${old_root}:${next_esp - 1}', '--typecode=4:8300',
		'--change-name=4:Vinix System',
		'--new=6:${next_esp}:${next_root - 1}', '--typecode=6:ef00', '--change-name=6:Vinix Boot B',
		'--partition-guid=6:${next_guid}', '--new=8:${next_root}:${next_root + root_sectors - 1}',
		'--typecode=8:8300', '--change-name=8:Vinix System B', disk])!
	write_at(disk, foreign_first * sector_bytes + 4096, 'unchanged neighboring partition'.bytes())!
	baseline := disk_layout_digest(disk)!
	boot(host, variables, state, disk, Boot{ name: 'install-original', iso: old_iso.path,
		expect: 'VINIX SLOT CREATED ${old}' })!
	prior := original_partition_digest(disk)!
	foreign_offset := next_root * sector_bytes + (8 << 20)
	foreign := 'occupied candidate root'.bytes()
	write_at(disk, foreign_offset, foreign)!
	boot(host, variables, state, disk, Boot{ name: 'refuse-occupied', iso: new_iso.path,
		alternate: true, expect: 'VINIX SLOT LIVE ${next}' })!
	if read_at(disk, foreign_offset, foreign.len)! != foreign
		|| read_at(disk, next_esp * sector_bytes, int(esp_sectors * sector_bytes))!.any(it != 0) {
		return error('installer failed to refuse the occupied alternate slot')
	}
	write_at(disk, foreign_offset, []u8{len: foreign.len})!
	boot(host, variables, state, disk, Boot{ name: 'interrupt-alternate', iso: new_iso.path,
		alternate: true, interrupt: true })!
	if original_partition_digest(disk)! != prior {
		return error('refused or interrupted alternate installation changed the original slot')
	}
	boot(host, variables, state, disk, Boot{ name: 'recover-original',
		expect: 'VINIX SLOT EXISTING ${old}', challenge: signing.challenge(state, 'recover-original')! })!
	before_retry := original_partition_digest(disk)!
	boot(host, variables, state, disk, Boot{ name: 'complete-alternate', iso: new_iso.path,
		alternate: true, expect: 'VINIX SLOT CREATED ${next}' })!
	candidate_challenge := signing.challenge(state, 'boot-alternate')!
	boot(host, variables, state, disk, Boot{ name: 'boot-alternate', alternate: true,
		expect: 'VINIX SLOT EXISTING ${next}', challenge: candidate_challenge })!
	if original_partition_digest(disk)! != before_retry
		|| read_at(disk, next_root * sector_bytes, 1024)!.any(it != 0) {
		return error('committed alternate install touched the original slot or left a pending seed')
	}
	rollback_challenge := signing.challenge(state, 'rollback-original')!
	boot(host, variables, state, disk, Boot{ name: 'rollback-original',
		expect: 'VINIX SLOT EXISTING ${old}', challenge: rollback_challenge })!
	if disk_layout_digest(disk)! != baseline {
		return error('alternate install or reboot changed the GPT or neighboring data')
	}
	os.write_file(os.join_path(state, 'verified-digests.txt'),
		'GPT and neighboring partition\n' + baseline.join('\n') +
		'\nOriginal ESP and root before interruption\n${prior}\nOriginal ESP and root before retry\n${before_retry}\n')!
	if signed {
		signing.verify_installation(state, disk, old_iso, new_iso, candidate_challenge, rollback_challenge)!
	}
	println('Installed and booted both slots. Occupied-target refusal, interrupted install, retry, rollback and byte preservation passed.')
}

fn main() {
	if os.file_name(os.args[0]) == 'ssh' && os.getenv(fixture_ssh_executable_env) != '' {
		status := run_trial_fixture_ssh() or {
			eprintln(err)
			1
		}
		exit(status)
	}
	run() or {
		eprintln(err)
		exit(1)
	}
}
