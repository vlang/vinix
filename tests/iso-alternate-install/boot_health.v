// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import json2
import net.unix
import os
import time
import tools.accounts.trialboot
import tools.packages.pkgcore
import tools.sourcecommand

const receipt_ready = 'INSTALLED RECEIPT READY'
const serial_health_limit = 2 * 1024 * 1024

struct HealthProbe {
	name      string
	release   string
	esp       string
	reference string
	challenge string
	approval  []string
}

struct HealthResult {
	outcome              string
	candidate_error      string
	timeout_seconds      int
	candidate_elapsed_ms i64
	qemu_pid             int
}

struct HealthControl {
	previous_boot      string
	withhold_challenge bool
	withhold_ready     bool
	live               bool
	stall              bool
	ssh_client_key     string
}

enum HealthMode {
	installed
	first_frame
	live
	promotion
}

fn (t BootOnceTrial) health_probe(name string, release string, base string, esp string, reference string) !HealthProbe {
	approval := json2.decode[Approval](os.read_file(os.join_path(t.reference, release +
		'-review.json'))!)!
	source := os.read_file(os.join_path(t.reference, 'signed-source.txt'))!.trim_space()
	challenge := t.signing.challenge(t.state, name)!
	return HealthProbe{name, release, esp, reference, challenge, [
		approval.fingerprint,
		os.join_path(t.reference, release + '-approved'),
		os.join_path(t.reference, 'allowed-signers'),
		'x86_64',
		base,
		release,
		source,
	]}
}

fn (t BootOnceTrial) check_health_receipt(probe HealthProbe, label string, challenge string, path string, previous_boot string, deadline i64) ! {
	command := if previous_boot == '' { 'check-installed' } else { 'check-installed-ready' }
	mut argv := [t.signing.update, command, ...probe.approval, challenge, probe.esp]
	if previous_boot != '' { argv << previous_boot }
	argv << path
	t.run_health_check(probe, label, argv, deadline)!
}

fn (t BootOnceTrial) run_health_check(probe HealthProbe, label string, argv []string, deadline i64) ! {
	remaining := f64(deadline - hwhost.now_ms()) / 1000.0
	if remaining <= 0 {
		return error('health deadline expired before signed receipt verification')
	}
	checked := sourcecommand.capture(argv, os.environ(), remaining, pkgcore.max_metadata,
		hwhost.interrupted)!
	os.write_file(os.join_path(t.state, 'check-${label}.log'), checked.stdout + checked.stderr)!
	if checked.status != 0 {
		return error('signed installed receipt rejected for ${probe.release}: ${checked.stderr.trim_space()}')
	}
}

fn (t BootOnceTrial) preflight_health_receipt(probe HealthProbe) ! {
	known := retained_receipt(t.reference, probe.reference)!
	t.check_health_receipt(probe, 'reference-${probe.name}', known.measurement.challenge,
		os.join_path(t.reference, probe.reference + '.receipt.json'), '', hwhost.now_ms() + 30_000)!
}

fn ready_receipt(state string, name string) !trialboot.InstalledReadyReceipt {
	receipt := json2.decode[trialboot.InstalledReadyReceipt](os.read_file(os.join_path(state,
		name + '.ready.json'))!)!
	if receipt.installed != retained_receipt(state, name)! {
		return error('first-frame receipt differs from the verified installed receipt for ${name}')
	}
	return receipt
}

fn (t BootOnceTrial) verify_ready_baseline(original HealthProbe) !string {
	prior := ready_receipt(t.reference, original.reference)!
	if prior.boot_id == '' { return error('retained original is missing its boot UUID') }
	current := ready_receipt(t.state, 'boot-default')!
	t.check_health_receipt(original, 'boot-default-ready', current.installed.measurement.challenge,
		os.join_path(t.state, 'boot-default.ready.json'), prior.boot_id, hwhost.now_ms() + 30_000)!
	return current.boot_id
}

fn health_serial(path string, mut child hwhost.Child) !&unix.StreamConn {
	deadline := hwhost.now_ms() + 15_000
	for hwhost.now_ms() < deadline && !child.poll() && !hwhost.interrupted() {
		if os.exists(path) {
			if mut connection := unix.connect_stream(path) {
				connection.set_read_timeout(30 * time.millisecond)
				connection.set_write_timeout(time.second)
				return connection
			}
		}
		time.sleep(20 * time.millisecond)
	}
	return error('trial serial socket did not become available')
}

fn (t BootOnceTrial) wait_health_receipt(probe HealthProbe, mut serial unix.StreamConn, mut child hwhost.Child, deadline i64, control HealthControl) ! {
	mut lines := hwhost.LineSplitter{}
	mut buffer := []u8{len: 4096}
	mut bytes_read := 0
	mut expected_slot := false
	mut ready := false
	mut installed := false
	mut ordinary_refused := false
	mut first_frame_seen := false
	mut window := LiveWindow{}
	for hwhost.now_ms() < deadline && !hwhost.interrupted() {
		if child.poll() {
			return error('QEMU exited during ${probe.name}: ${child.outcome()}')
		}
		if control.live { window.request(mut serial)! }
		serial.wait_for_read() or { continue }
		count := serial.read(mut buffer)!
		bytes_read += count
		if bytes_read > serial_health_limit {
			return error('serial health probe exceeded its byte limit')
		}
		for raw in lines.feed(buffer[..count]) {
			line := hwhost.clean_line(raw).trim_space()
			if line.starts_with('VINIX SLOT FAIL ') {
				return error('signed fixture reported a boot failure: ${line}')
			}
			if line == 'VINIX SLOT EXISTING ${probe.release}' {
				expected_slot = true
			}
			if line == receipt_ready {
				if !expected_slot || ready {
					return error('unexpected serial receipt prompt before the expected persistent marker')
				}
				ready = true
				if control.withhold_challenge {
					os.write_file(os.join_path(t.state, 'candidate-probe-withheld.txt'),
						'The candidate announced readiness after verifying its persistent marker.\n')!
				} else {
					prefix := if control.ssh_client_key != '' { 'S' } else if control.stall { '!' }
						else if control.live { '+' } else { '' }
					mut request := prefix + probe.challenge + '\n'
					if control.ssh_client_key != '' { request += control.ssh_client_key + '\n' }
					if serial.write_string(request)! != request.len {
						return error('partial serial health challenge')
					}
				}
			}
			if raw.starts_with('{"measurement":') {
				if !ready || control.withhold_challenge || installed {
					return error('unexpected installed receipt for ${probe.name}')
				}
				path := os.join_path(t.state, probe.name + '.receipt.json')
				os.write_file(path, raw.trim_space() + '\n')!
				verify_receipt(t.state, probe.name, t.reference, probe.reference, probe.challenge)!
				t.check_health_receipt(probe, probe.name, probe.challenge, path, '', deadline)!
				if hwhost.now_ms() >= deadline {
					return error('health deadline expired while verifying ${probe.release}')
				}
				if control.previous_boot == '' { return }
				installed = true
			}
			if line == 'INSTALLED READY REFUSED ORDINARY USER' {
				ordinary_refused = true
			}
			if control.previous_boot != '' && raw.starts_with(ready_prefix) {
				if !installed || !ordinary_refused || first_frame_seen {
					return error('unexpected first-frame receipt for ${probe.name}')
				}
				first_frame_seen = true
				if control.withhold_ready {
					os.write_file(os.join_path(t.state, 'candidate-ready-withheld.txt'),
						'The candidate returned a verified installed receipt. The first-frame receipt was withheld from verification.\n')!
					continue
				}
				path := os.join_path(t.state, probe.name + '.ready.json')
				os.write_file(path, raw[ready_prefix.len..].trim_space() + '\n')!
				first_frame := ready_receipt(t.state, probe.name)!
				t.check_health_receipt(probe, probe.name + '-ready', probe.challenge, path,
					control.previous_boot, deadline)!
				if hwhost.now_ms() >= deadline {
					return error('health deadline expired while verifying readiness for ${probe.release}')
				}
				if !control.live && control.ssh_client_key == '' { return }
				window.boot_id = first_frame.boot_id
			}
			if control.ssh_client_key != '' && line.starts_with(ssh_ready_prefix) {
				if window.boot_id == '' { return error('SSH endpoint preceded verified first-frame evidence') }
				os.write_file(os.join_path(t.state, probe.name + '.ssh-host-key'),
					line[ssh_ready_prefix.len..] + '\n')!
				return
			}
			if control.live && line == live_ready {
				if window.boot_id == '' || window.announced { return error('unexpected live health prompt') }
				window.announced = true
			}
			if control.live && raw.starts_with(live_prefix) {
				if hwhost.now_ms() >= deadline { return error('health deadline expired during live sampling') }
				text := raw[live_prefix.len..].trim_space()
				challenge := window.challenge
				window.record(text, os.join_path(t.state, probe.name + '.live.json'))!
				if window.samples.len == live_samples {
					path := os.join_path(t.state, probe.name + '.live-receipt.json')
					os.write_file(path, text + '\n')!
					ready_path := os.join_path(t.state, probe.name + '.ready.json')
					t.run_health_check(probe, probe.name + '-live', [t.signing.update,
						'check-installed-health', ...probe.approval, probe.challenge, probe.esp,
						control.previous_boot, ready_path, challenge, path], deadline)!
					return
				}
			}
		}
	}
	if hwhost.interrupted() {
		return hwhost.Interrupted{}
	}
	evidence := if control.ssh_client_key != '' && window.boot_id != '' { ' SSH endpoint' }
		else if control.live && window.boot_id != '' { ' live desktop samples' }
		else if control.previous_boot != '' && installed { ' first-frame evidence' }
		else { '' }
	return error('health deadline expired while waiting for ${probe.release}${evidence}')
}

fn (t BootOnceTrial) supervise_trial(candidate HealthProbe, original HealthProbe, timeout int, control HealthControl) !HealthResult {
	work := sourcecommand.temporary('vslot-health')!
	defer { os.rmdir_all(work) or {} }
	serial_path := os.join_path(work, 'serial.sock')
	qmp_path := os.join_path(work, 'qmp.sock')
	log := os.join_path(t.state, 'trial-serial.log')
	serial_cfg := 'socket,id=slot,path=${serial_path.replace(',', ',,')},server=on,wait=on,logfile=${log.replace(',', ',,')}'
	argv := [t.host.qemu, ...retained_argv(t.host, t.disk, t.staged), '-S', '-no-shutdown', '-qmp',
		'unix:${qmp_path.replace(',', ',,')},server=on,wait=off', '-chardev', serial_cfg, '-serial',
		'chardev:slot']
	os.write_file(os.join_path(t.state, 'trial.argv.json'), json2.encode(argv) + '\n')!
	mut child := hwhost.start_child(argv, {}, os.join_path(t.state, 'trial-qemu.log'))!
	defer { child.stop() }
	mut serial := health_serial(serial_path, mut child)!
	defer { serial.close() or {} }
	mut qmp := hwhost.qmp_connect(qmp_path, os.join_path(t.state, 'trial-qmp.log'), mut child,
		hwhost.now_ms())!
	defer { qmp.close() }
	qmp.execute('{"execute":"cont"}')!
	started := hwhost.now_ms()
	mut candidate_error := ''
	t.wait_health_receipt(candidate, mut serial, mut child, started + i64(timeout) * 1000,
		control) or { candidate_error = err.msg() }
	elapsed := hwhost.now_ms() - started
	if candidate_error == '' {
		return HealthResult{'candidate-verified', '', timeout, elapsed, child.pid}
	}
	os.write_file(os.join_path(t.state, 'candidate-health-error.txt'), candidate_error + '\n')!
	if hwhost.interrupted() {
		return hwhost.Interrupted{}
	}
	if child.poll() {
		return error('QEMU exited before the supervised reset: ${child.outcome()}')
	}
	qmp.drain()
	prior_resets := qmp.events.count('RESET')
	qmp.execute('{"execute":"system_reset"}')!
	qmp.execute('{"execute":"cont"}')!
	if qmp.events.count('RESET') != prior_resets + 1 {
		return error('QEMU did not acknowledge the requested reset')
	}
	t.wait_health_receipt(original, mut serial, mut child, hwhost.now_ms() + 240_000,
		HealthControl{previous_boot: control.previous_boot, live: control.live})!
	return HealthResult{'original-restored', candidate_error, timeout, elapsed, child.pid}
}

fn boot_health(args []string, condition HealthMode) ! {
	mode, test_flag := match condition {
		.installed { '--boot-health', '--withhold-candidate-probe' }
		.first_frame { '--boot-health-ready', '--withhold-candidate-ready' }
		.live { '--boot-health-live', '--stall-candidate-desktop' }
		.promotion { '--boot-promote-live', '--stall-candidate-desktop' }
	}
	if args.len !in [6, 7] || (args.len == 7 && args[6] != test_flag) {
		return error('usage: run ${mode} BOOT_ONCE SYSTEM_UPDATE SIGNED_QEMU_EVIDENCE_DIR OVMF_VARS NEW_STATE_DIR DEADLINE_SECONDS [${test_flag}]')
	}
	timeout := args[5].int()
	if timeout < 1 || timeout > 240 || args[5] != timeout.str() {
		return error('health deadline must be a whole second from 1 through 240')
	}
	hwhost.watch_interrupts()
	require_ready := condition != .installed
	live := condition in [.live, .promotion]
	t := prepare_boot_once(args[..5], require_ready)!
	candidate := t.health_probe('health-candidate', candidate_tag, original_tag, next_guid,
		'boot-alternate')!
	original := t.health_probe('health-restored', original_tag, 'iso-preview-2026-11-28',
		old_guid, 'rollback-original')!
	t.preflight_health_receipt(candidate)!
	t.preflight_health_receipt(original)!
	withhold := args.len == 7
	control := HealthControl{
		previous_boot: if require_ready { t.verify_ready_baseline(original)! } else { '' }
		withhold_challenge: withhold && condition == .installed
		withhold_ready: withhold && condition == .first_frame
		live: live
		stall: withhold && live
	}
	result := t.supervise_trial(candidate, original, timeout, control)!
	witness := if require_ready { 'candidate-ready-withheld.txt' } else { 'candidate-probe-withheld.txt' }
	if control.stall {
		samples := json2.decode[[]TimedLiveSample](os.read_file(os.join_path(t.state, 'health-candidate.live.json'))!)!
		if result.outcome != 'original-restored' || result.candidate_error != 'live desktop health reported stalled'
			|| samples.len < 2 || samples[0].sample.state != 'responsive' {
			return error('candidate health pause did not exercise rollback after a healthy sample and a reported stall')
		}
	}
	if (control.withhold_challenge || control.withhold_ready) && (result.outcome != 'original-restored'
		|| !result.candidate_error.starts_with('health deadline expired')
		|| !os.is_file(os.join_path(t.state, witness))) {
		return error('withheld evidence did not exercise deadline-triggered fallback')
	}
	if condition == .promotion && result.outcome == 'candidate-verified' {
		t.qualify_promotion(candidate, original)!
	}
	t.check_firmware()!
	record := json2.encode(result)
	os.write_file(os.join_path(t.state, 'health-result.json'), record + '\n')!
	println(record)
}
