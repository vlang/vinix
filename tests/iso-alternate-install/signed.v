// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import hwhost
import json2
import net.unix
import os
import time
import tools.accounts.trialboot
import tools.packages.pkgcore
import tools.releasesignature
import tools.sourcecommand

const original_tag = 'iso-preview-2026-12-01'
const candidate_tag = 'iso-preview-2026-12-02'
const fixture_project = 'vlang/vinix'
const ready_prefix = 'INSTALLED READY RECEIPT '

struct Signing {
	update   string
	manifest string
	signer   string
	checkout string
	key      string
	signers  string
	commit   string
}

struct StagedIso {
	path        string
	digest      string
	review_args []string
}

struct Approval {
	fingerprint string @[required]
}

fn checked_output(argv []string) !string {
	exe := os.find_abs_path_of_executable(argv[0])!
	result := sourcecommand.capture([exe, ...argv[1..]], os.environ(), 180,
		pkgcore.max_metadata, unsafe { nil })!
	if result.status != 0 { return error('${argv[0]} failed: ${result.stderr}') }
	return result.stdout
}

fn init_signing(host hwhost.Host, state string, work string, tools []string) !Signing {
	checkout := os.join_path(work, 'checkout')
	repository := os.getenv_opt('VINIX_SIGNED_SLOT_SOURCE') or { host.root }
	checked(['git', 'clone', '--quiet', '--shared', '--no-checkout', repository, checkout])!
	commit := checked_output(['git', '-C', checkout, 'rev-parse', 'HEAD'])!.trim_space()
	key := os.join_path(work, 'test-key')
	checked(['ssh-keygen', '-q', '-N', '', '-t', 'ed25519', '-f', key])!
	signers := os.join_path(state, 'allowed-signers')
	os.write_file(signers, '${fixture_project} namespaces="${releasesignature.signature_namespace}" ${os.read_file(key + '.pub')!}')!
	os.write_file(os.join_path(state, 'signed-source.txt'), commit + '\n')!
	return Signing{tools[0], tools[1], tools[2], checkout, key, signers, commit}
}

fn (s Signing) stage_iso(host hwhost.Host, state string, iso string, tag string, base string) !StagedIso {
	bundle := os.join_path(state, tag + '-signed')
	os.mkdir(bundle, mode: 0o700)!
	image := os.join_path(bundle, 'vinix-amd64.iso')
	os.cp(iso, image)!
	manifest := os.join_path(bundle, 'vinix-image-amd64.json')
	os.write_file(manifest, checked_output([s.manifest, 'record', image, host.arch, tag, 'preview',
		fixture_project, s.checkout, s.commit, os.join_path(state, 'no-ui2'), host.v])!)!
	checksums := os.join_path(bundle, 'SHA256SUMS')
	signature := os.join_path(bundle, releasesignature.signature_name)
	digest := pkgcore.hash_file(image)!
	rows := '${digest}  vinix-amd64.iso\n${pkgcore.hash_file(manifest)!}  vinix-image-amd64.json\n'
	os.write_file(checksums, rows)!
	checked([s.signer, 'sign', fixture_project, tag, s.commit, checksums, s.key, signature])!
	os.write_file(checksums, rows + '${sha256.hexhash(os.read_file(signature)!)}  ${releasesignature.signature_name}\n')!
	identity := [s.signers, host.arch, base, tag, s.commit]
	approved := checked_output([s.update, 'review', bundle, ...identity])!
	approval := json2.decode[Approval](approved)!
	cache := os.join_path(state, tag + '-approved')
	result := checked_output([s.update, 'stage', approval.fingerprint, bundle, ...identity, cache])!
	if result != approved { return error('staged installation review differs from approval') }
	os.write_file(os.join_path(state, tag + '-review.json'), approved)!
	return StagedIso{os.join_path(cache, 'vinix-amd64.iso'), digest,
		[approval.fingerprint, cache, ...identity]}
}

struct ReceiptConsole {
	socket    string
	challenge string
}

fn send_challenge(pid int, data voidptr) ! {
	console := unsafe { &ReceiptConsole(data) }
	deadline := time.sys_mono_now() + u64(240 * time.second)
	mut connection := &unix.StreamConn(unsafe { nil })
	for time.sys_mono_now() < deadline && !sourcecommand.child_exited(pid)! {
		if conn := unix.connect_stream(console.socket) { connection = conn; break }
		time.sleep(20 * time.millisecond)
	}
	if isnil(connection) { return error('installed guest serial socket unavailable') }
	defer { connection.close() or {} }
	connection.set_read_timeout(50 * time.millisecond)
	connection.set_write_timeout(time.second)
	ready := 'INSTALLED RECEIPT READY'
	mut buffer := []u8{len: 4096}
	mut pending := ''
	mut sent := false
	for time.sys_mono_now() < deadline {
		if sourcecommand.child_exited(pid)! {
			if sent { return }
			return error('installed guest exited before requesting its challenge')
		}
		count := connection.read(mut buffer) or { 0 }
		if count == 0 { time.sleep(20 * time.millisecond); continue }
		if sent { continue }
		pending += buffer[..count].bytestr()
		if pending.contains(ready + '\n') || pending.contains(ready + '\r\n') {
			request := console.challenge + '\n'
			if connection.write_string(request)! != request.len { return error('partial challenge') }
			sent = true
		}
		if pending.len > ready.len + 2 { pending = pending[pending.len - ready.len - 2..] }
	}
	return error('installed guest did not finish the receipt observation')
}

fn receive_receipt(host hwhost.Host, root string, log string, argv []string, spec Boot) ! {
	work := sourcecommand.temporary('vslot')!
	defer { os.rmdir_all(work) or {} }
	context := ReceiptConsole{os.join_path(work, 'serial.sock'), spec.challenge}
	serial := 'socket,id=slot,path=${context.socket.replace(',', ',,')},server=on,wait=on,logfile=${log.replace(',', ',,')}'
	command := [host.qemu, ...argv, '-chardev', serial, '-serial', 'chardev:slot']
	os.write_file(os.join_path(root, spec.name + '.argv.json'), json2.encode(command) + '\n')!
	result := sourcecommand.run_logged_owned(command, os.environ(), unsafe { nil },
		os.join_path(root, spec.name + '.qemu.log'), false, '', send_challenge, unsafe { &context }, 0) or {
		return error('${err}. See ${log}')
	}
	text := os.read_file(log)!
	lines := text.split_into_lines().filter(it.starts_with('{"measurement":'))
	if result.status != 0 || lines.len != 1 || !text.contains(spec.expect) || text.contains('VINIX SLOT FAIL') {
		return error('installed receipt boot failed. See ${log}')
	}
	os.write_file(os.join_path(root, spec.name + '.receipt.json'), lines[0] + '\n')!
	ready := text.split_into_lines().filter(it.starts_with(ready_prefix))
	if ready.len > 0 {
		if ready.len != 1 || !text.contains('INSTALLED READY REFUSED ORDINARY USER') {
			return error('installed readiness boot did not demonstrate the caller boundary. See ${log}')
		}
		os.write_file(os.join_path(root, spec.name + '.ready.json'), ready[0][ready_prefix.len..] + '\n')!
	}
}

fn (s Signing) check_receipt(state string, name string, image StagedIso, challenge string,
	esp string, path string, deny string) ! {
	argv := [s.update, 'check-installed', ...image.review_args, challenge, esp, path]
	result := sourcecommand.capture(argv, os.environ(), 180, pkgcore.max_metadata, unsafe { nil })!
	os.write_file(os.join_path(state, 'check-${name}.log'), result.stdout + result.stderr)!
	if deny == '' {
		if result.status != 0 { return error('installed receipt failed: ${result.stderr}') }
	} else if result.status == 0 || !result.stderr.contains(deny) {
		return error('expected installed receipt refusal for ${name}: ${result.stderr}')
	}
}

fn (s Signing) challenge(state string, name string) !string {
	if s.update == '' { return '' }
	value := checked_output([s.update, 'boot-challenge'])!.trim_space()
	if !pkgcore.digest_valid(value) { return error('invalid installed boot challenge') }
	os.write_file(os.join_path(state, name + '.challenge'), value + '\n')!
	return value
}

fn check_esp_kernel(state string, disk string, name string, offset i64, image StagedIso) ! {
	from_iso := os.join_path(state, name + '-iso-kernel')
	from_disk := os.join_path(state, name + '-esp-kernel')
	checked(['xorriso', '-osirrox', 'on', '-indev', image.path, '-extract', '/boot/vinix', from_iso])!
	checked(['mcopy', '-i', '${disk}@@${offset * sector_bytes}', '::/boot/vinix', from_disk])!
	digest := pkgcore.hash_file(from_iso)!
	if pkgcore.hash_file(from_disk)! != digest { return error('${name} ESP kernel differs from the signed ISO') }
	os.write_file(os.join_path(state, name + '-esp-kernel.sha256'), '${digest}\n')!
}

fn (s Signing) verify_installation(state string, disk string, old StagedIso, next StagedIso,
	candidate_challenge string, rollback_challenge string) ! {
	prior := os.read_file(os.join_path(state, 'recover-original.challenge'))!.trim_space()
	path := os.join_path(state, 'boot-alternate.receipt.json')
	rollback := os.join_path(state, 'rollback-original.receipt.json')
	s.check_receipt(state, 'original', old, prior, old_guid,
		os.join_path(state, 'recover-original.receipt.json'), '')!
	s.check_receipt(state, 'candidate', next, candidate_challenge, next_guid, path, '')!
	s.check_receipt(state, 'rollback', old, rollback_challenge, old_guid, rollback, '')!
	s.check_receipt(state, 'wrong-slot', next, candidate_challenge, old_guid, path,
		'does not identify the expected EFI partition')!
	s.check_receipt(state, 'stale-challenge', old, prior, old_guid, rollback, 'format or challenge differs')!
	receipt := json2.decode[trialboot.InstalledReceipt](os.read_file(path)!)!
	old_receipt := json2.decode[trialboot.InstalledReceipt](os.read_file(rollback)!)!
	wrong := trialboot.InstalledReceipt{...receipt, measurement: trialboot.Receipt{
		...receipt.measurement, image_id_sha256: old_receipt.measurement.image_id_sha256
	}}
	bad := os.join_path(state, 'stale-source.receipt.json')
	os.write_file(bad, wrong.encode() + '\n')!
	s.check_receipt(state, 'stale-source', next, candidate_challenge, next_guid, bad,
		'installed boot measurement differs for /.vinix-image-id')!
	s.verify_readiness(state, old, next, candidate_challenge, rollback_challenge)!
	check_esp_kernel(state, disk, 'original', old_esp, old)!
	check_esp_kernel(state, disk, 'candidate', next_esp, next)!
	if pkgcore.hash_file(old.path)! != old.digest || pkgcore.hash_file(next.path)! != next.digest {
		return error('staged signed installation media changed')
	}
	println('Verified both signed disk-only boot receipts, EFI kernel bytes, stale challenges and wrong-slot refusal.')
}

fn (s Signing) verify_readiness(state string, old StagedIso, next StagedIso,
	candidate_challenge string, rollback_challenge string) ! {
	prior_path := os.join_path(state, 'recover-original.ready.json')
	candidate_path := os.join_path(state, 'boot-alternate.ready.json')
	rollback_path := os.join_path(state, 'rollback-original.ready.json')
	prior := json2.decode[trialboot.InstalledReadyReceipt](os.read_file(prior_path)!)!
	candidate := json2.decode[trialboot.InstalledReadyReceipt](os.read_file(candidate_path)!)!
	rollback := json2.decode[trialboot.InstalledReadyReceipt](os.read_file(rollback_path)!)!
	if rollback.boot_id == prior.boot_id
		|| !os.read_file(os.join_path(state, 'rollback-original.log'))!.contains('INSTALLED READY REFUSED PREVIOUS BOOT RECORD') {
		return error('rollback did not exercise previous-boot journal evidence')
	}
	for command in [
		[s.update, 'check-installed-ready', ...next.review_args, candidate_challenge, next_guid,
			prior.boot_id, candidate_path],
		[s.update, 'check-installed-ready', ...old.review_args, rollback_challenge, old_guid,
			candidate.boot_id, rollback_path],
	] {
		verified := checked_output(command)!
		os.write_file(os.join_path(state, 'check-ready-${os.file_name(command.last())}.log'), verified)!
	}
	check_repeated := sourcecommand.capture([s.update, 'check-installed-ready', ...next.review_args,
		candidate_challenge, next_guid, candidate.boot_id, candidate_path], os.environ(), 180,
		pkgcore.max_metadata, unsafe { nil })!
	if check_repeated.status == 0 || check_repeated.stdout != ''
		|| !check_repeated.stderr.contains('reports the previous boot UUID') {
		return error('workstation accepted a readiness receipt for the previous boot UUID')
	}
	os.write_file(os.join_path(state, 'check-ready-repeated-boot.log'), check_repeated.stderr)!
	println('Verified fresh installed readiness for both slots, ordinary caller denial and previous-boot journal refusal.')
}
