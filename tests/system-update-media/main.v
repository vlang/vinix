// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import hwhost
import json2
import net.unix
import os
import time
import tools.packages.pkgcore
import tools.releasesignature
import tools.sourcecommand
import trialboot

const project = 'vlang/vinix'
const base_tag = 'iso-preview-2026-11-28'
const old_tag = 'iso-preview-2026-12-01'
const next_tag = 'iso-preview-2026-12-02'
const generation_prefix = 'generation-'

struct ReviewPlan {
	fingerprint string
}

struct Generation {
	tag         string
	fingerprint string
	image       string
	digest      string
}

struct TrialConsole {
	socket    string
	challenge string
}

fn invoke(argv []string, timeout f64) !sourcecommand.Output {
	exe := os.find_abs_path_of_executable(argv[0])!
	return sourcecommand.capture([exe, ...argv[1..]], os.environ(), timeout,
		pkgcore.max_metadata, unsafe { nil })
}

fn checked(argv []string, timeout f64) !sourcecommand.Output {
	output := invoke(argv, timeout)!
	if output.status != 0 { return error('${argv[0]} failed: ${output.stderr}') }
	return output
}

fn stage_generation(host hwhost.Host, state string, bank string, guest string, admin string, kernel string,
	tool string, manifest_tool string, signer_tool string, signers string, key string, commit string,
	checkout string, tag string) !Generation {
	assembly := os.join_path(state, tag)
	extras := os.join_path(assembly, 'extras')
	os.mkdir_all(os.join_path(extras, 'etc'))!
	os.mkdir_all(os.join_path(extras, 'usr', 'bin'))!
	os.cp(admin, os.join_path(extras, 'usr', 'bin', 'vinix-admin'))!
	os.chmod(os.join_path(extras, 'usr', 'bin', 'vinix-admin'), 0o755)!
	os.write_file(os.join_path(extras, 'etc', 'vinix-release'), tag + '\n')!
	initramfs := hwhost.build_initramfs(guest, 'update-media', assembly, extras)!
	args := hwhost.boot_media(host, kernel, initramfs, '', assembly)!
	bundle := os.join_path(assembly, 'bundle')
	os.mkdir(bundle, mode: 0o700)!
	image := os.join_path(bundle, 'vinix-amd64.iso')
	os.rename(args.last(), image)!
	manifest := os.join_path(bundle, 'vinix-image-amd64.json')
	inventory := checked([manifest_tool, 'record', image, host.arch, tag, 'preview', project,
		checkout, commit, os.join_path(state, 'no-ui2'), host.v], 120)!
	os.write_file(manifest, inventory.stdout)!
	checksums := os.join_path(bundle, 'SHA256SUMS')
	signature := os.join_path(bundle, releasesignature.signature_name)
	digest := pkgcore.hash_file(image)!
	text := '${digest}  vinix-amd64.iso\n${pkgcore.hash_file(manifest)!}  vinix-image-amd64.json\n'
	os.write_file(checksums, text)!
	checked([signer_tool, 'sign', project, tag, commit, checksums, key, signature], 60)!
	os.write_file(checksums, text + '${sha256.hexhash(os.read_file(signature)!)}  ${releasesignature.signature_name}\n')!
	arguments := [bundle, signers, host.arch, base_tag, tag, commit]
	review := checked([tool, 'review', ...arguments], 120)!.stdout
	parsed := json2.decode[ReviewPlan](review)!
	if !pkgcore.digest_valid(parsed.fingerprint) {
		return error('invalid media review fingerprint')
	}
	os.write_file(os.join_path(assembly, 'review.json'), review)!
	cache := os.join_path(bank, generation_prefix + parsed.fingerprint)
	staged := checked([tool, 'stage', parsed.fingerprint, ...arguments, cache], 120)!.stdout
	if staged != review { return error('staged media review differs') }
	os.rename(bundle, os.join_path(assembly, 'offline-original'))!
	return Generation{tag, parsed.fingerprint, os.join_path(cache, 'vinix-amd64.iso'), digest}
}

fn select_generation(tool string, state string, name string, bank string, signers string,
	commit string, generation Generation) ! {
	result := checked([tool, 'select-media', generation.fingerprint, bank, signers, 'x86_64', base_tag,
		generation.tag, commit], 120)!
	os.write_file(os.join_path(state, 'selection-${name}.json'), result.stdout)!
	boot := os.join_path(bank, 'boot.iso')
	if os.real_path(boot) != os.real_path(generation.image)
		|| pkgcore.hash_file(os.real_path(boot))! != generation.digest {
		return error('selected media differs from the reviewed generation')
	}
}

fn connect_console(pid int, path string, deadline u64) !&unix.StreamConn {
	for time.sys_mono_now() < deadline && !sourcecommand.child_exited(pid)! {
		if connection := unix.connect_stream(path) { return connection }
		time.sleep(20 * time.millisecond)
	}
	return error('trial guest serial socket unavailable')
}

fn observe_trial_console(pid int, context voidptr) ! {
	proof := unsafe { &TrialConsole(context) }
	deadline := time.sys_mono_now() + u64(120 * time.second)
	mut connection := connect_console(pid, proof.socket, deadline)!
	defer { connection.close() or {} }
	connection.set_read_timeout(50 * time.millisecond)
	connection.set_write_timeout(time.second)
	ready := 'TRIAL RECEIPT READY\n'
	mut buffer := []u8{len: 4096}
	mut pending := ''
	mut sent := false
	for time.sys_mono_now() < deadline {
		if sourcecommand.child_exited(pid)! {
			if sent { return }
			return error('trial guest exited before requesting its challenge')
		}
		count := connection.read(mut buffer) or { 0 }
		if count == 0 {
			time.sleep(20 * time.millisecond)
			continue
		}
		if sent { continue }
		pending += buffer[..count].bytestr()
		if pending.contains(ready) {
			if connection.write_string(proof.challenge)! != proof.challenge.len {
				return error('trial boot challenge was only partly sent')
			}
			sent = true
		}
		if pending.len > ready.len { pending = pending[pending.len - ready.len..] }
	}
	return error('trial guest did not power off after reporting its receipt')
}

fn boot_selection(host hwhost.Host, state string, name string, bank string, challenge string) !string {
	work := sourcecommand.temporary('vtr')!
	defer { os.rmdir_all(work) or {} }
	context := TrialConsole{os.join_path(work, 'serial.sock'), challenge}
	serial := os.join_path(state, 'serial-${name}.log')
	console := 'socket,id=trial,path=${context.socket.replace(',', ',,')},server=on,wait=on,logfile=${serial.replace(',', ',,')}'
	argv := [host.qemu, '-machine', 'q35,smm=off', ...host.accelerator(), '-m', '1024', '-drive',
		'if=pflash,format=raw,unit=0,readonly=on,file=' + host.firmware, '-cdrom',
		os.join_path(bank, 'boot.iso'), '-boot', 'order=d', '-display', 'none', '-chardev', console,
		'-serial', 'chardev:trial', '-monitor', 'none', '-nic', 'none']
	os.write_file(os.join_path(state, 'qemu-${name}.argv.json'), json2.encode(argv) + '\n')!
	log := os.join_path(state, 'qemu-${name}.log')
	output := sourcecommand.run_logged_owned(argv, os.environ(), unsafe { nil }, log, false, '',
		observe_trial_console, unsafe { &context }, 0) or {
		return error('${err}. See ${serial} and ${log}')
	}
	if output.status != 0 { return error('trial guest failed. See ${serial} and ${log}') }
	lines := os.read_file(serial)!.split_into_lines().filter(it.starts_with('{"format":1,"challenge":'))
	if lines.len != 1 { return error('expected one trial boot receipt in ${serial}') }
	return lines[0] + '\n'
}

fn confirm_boot(tool string, state string, name string, bank string, signers string, commit string,
	generation Generation, challenge string, receipt_path string, expected_error string) ! {
	argv := [tool, 'check-boot', generation.fingerprint, bank, signers, 'x86_64', base_tag,
		generation.tag, commit, challenge, receipt_path]
	output := invoke(argv, 120)!
	os.write_file(os.join_path(state, 'check-boot-${name}.log'), output.stdout + output.stderr)!
	if expected_error == '' {
		if output.status != 0 { return error('trial boot verification failed: ${output.stderr}') }
	} else if output.status == 0 || !output.stderr.contains(expected_error) {
		return error('expected trial boot rejection for ${name}: ${output.stderr}')
	}
}

fn qualify(tool string, manifest_tool string, signer_tool string, kernel string, state string) ! {
	os.mkdir(state, mode: 0o700)!
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, 'x86_64', '')!
	key_work := sourcecommand.temporary('vinix-trial-sign')!
	defer { os.rmdir_all(key_work) or {} }
	// A separate checkout pins release provenance across both assemblies
	// while other sessions can continue committing to the original checkout.
	checkout := os.join_path(key_work, 'checkout')
	checked(['git', 'clone', '--quiet', '--shared', '--no-checkout', root, checkout], 30)!
	commit := checked(['git', '-C', checkout, 'rev-parse', 'HEAD'], 15)!.stdout.trim_space()
	os.write_file(os.join_path(state, 'source.txt'), commit + '\n')!
	os.write_file(os.join_path(state, 'kernel.sha256'), pkgcore.hash_file(kernel)! + '\n')!
	guest := hwhost.build_program(host, os.join_path(root, 'tests', 'system-update-media',
		'guest'), os.join_path(state, 'guest'), 'init', [])!
	admin := hwhost.build_program_with_flags(host, os.join_path(root, 'tools', 'accounts', 'admin.v'),
		os.join_path(state, 'guest'), 'vinix-admin', ['.', 'tools/accounts'], ['-manualfree'])!
	key := os.join_path(key_work, 'test-release-key')
	checked(['ssh-keygen', '-q', '-N', '', '-t', 'ed25519', '-f', key], 30)!
	signers := os.join_path(state, 'allowed-signers')
	os.write_file(signers, '${project} namespaces="${releasesignature.signature_namespace}" ${os.read_file(key + '.pub')!}')!
	bank := os.join_path(state, 'media')
	os.mkdir(bank, mode: 0o700)!
	old := stage_generation(host, state, bank, guest, admin, kernel, tool, manifest_tool, signer_tool,
		signers, key, commit, checkout, old_tag)!
	next := stage_generation(host, state, bank, guest, admin, kernel, tool, manifest_tool, signer_tool,
		signers, key, commit, checkout, next_tag)!
	mut previous := ?trialboot.Receipt(none)
	for name in ['original', 'candidate', 'restored'] {
		generation := if name == 'candidate' { next } else { old }
		select_generation(tool, state, name, bank, signers, commit, generation)!
		challenge := checked([tool, 'boot-challenge'], 15)!.stdout.trim_space()
		if !pkgcore.digest_valid(challenge) { return error('invalid challenge from the update verifier') }
		os.write_file(os.join_path(state, 'challenge-${name}.txt'), challenge + '\n')!
		contents := boot_selection(host, state, name, bank, challenge)!
		path := os.join_path(state, 'receipt-${name}.json')
		os.write_file(path, contents)!
		confirm_boot(tool, state, name, bank, signers, commit, generation, challenge, path, '')!
		receipt := json2.decode[trialboot.Receipt](contents)!
		if name == 'original' {
			previous = receipt
		} else {
			original := previous or { return error('original trial receipt unavailable') }
			confirm_boot(tool, state, '${name}-old-challenge', bank, signers, commit, generation,
				original.challenge, path, 'format or challenge differs')!
			if name == 'candidate' {
				confirm_boot(tool, state, 'unselected-original', bank, signers, commit, old,
					original.challenge, os.join_path(state, 'receipt-original.json'), 'does not select the approved generation')!
				stale := os.join_path(state, 'receipt-stale-image.json')
				os.write_file(stale, trialboot.Receipt{...receipt, image_id_sha256: original.image_id_sha256}.encode() + '\n')!
				confirm_boot(tool, state, 'stale-image', bank, signers, commit, next, challenge,
					stale, 'trial boot measurement differs for /.vinix-image-id')!
			}
		}
		println('TRIAL MEDIA ${name} ${generation.tag} PASS')
	}
	if pkgcore.hash_file(old.image)! != old.digest || pkgcore.hash_file(next.image)! != next.digest {
		return error('a retained trial image changed after selection and rollback')
	}
}

fn main() {
	if os.args.len != 6 {
		eprintln('usage: system-update-media SYSTEM_UPDATE IMAGE_MANIFEST RELEASE_SIGNATURE KERNEL NEW_STATE_DIR')
		exit(2)
	}
	qualify(os.args[1], os.args[2], os.args[3], os.args[4], os.args[5]) or {
		eprintln(err)
		exit(1)
	}
}
