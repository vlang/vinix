// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import json2
import net.unix
import os
import time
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

fn (t BootOnceTrial) check_health_receipt(probe HealthProbe, label string, challenge string, path string, deadline i64) ! {
	remaining := f64(deadline - hwhost.now_ms()) / 1000.0
	if remaining <= 0 {
		return error('health deadline expired before signed receipt verification')
	}
	argv := [t.signing.update, 'check-installed', ...probe.approval, challenge, probe.esp, path]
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
		os.join_path(t.reference, probe.reference + '.receipt.json'), hwhost.now_ms() + 30_000)!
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

fn (t BootOnceTrial) wait_health_receipt(probe HealthProbe, mut serial unix.StreamConn, mut child hwhost.Child, deadline i64, withhold bool) ! {
	mut lines := hwhost.LineSplitter{}
	mut buffer := []u8{len: 4096}
	mut bytes_read := 0
	mut expected_slot := false
	mut ready := false
	for hwhost.now_ms() < deadline && !hwhost.interrupted() {
		if child.poll() {
			return error('QEMU exited during ${probe.name}: ${child.outcome()}')
		}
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
				if withhold {
					os.write_file(os.join_path(t.state, 'candidate-probe-withheld.txt'),
						'The candidate announced readiness after verifying its persistent marker.\n')!
				} else {
					request := probe.challenge + '\n'
					if serial.write_string(request)! != request.len {
						return error('partial serial health challenge')
					}
				}
			}
			if raw.starts_with('{"measurement":') {
				if !ready || withhold {
					return error('installed receipt arrived before its health challenge')
				}
				path := os.join_path(t.state, probe.name + '.receipt.json')
				os.write_file(path, raw.trim_space() + '\n')!
				verify_receipt(t.state, probe.name, t.reference, probe.reference, probe.challenge)!
				t.check_health_receipt(probe, probe.name, probe.challenge, path, deadline)!
				if hwhost.now_ms() >= deadline {
					return error('health deadline expired while verifying ${probe.release}')
				}
				return
			}
		}
	}
	if hwhost.interrupted() {
		return hwhost.Interrupted{}
	}
	return error('health deadline expired while waiting for ${probe.release}')
}

fn (t BootOnceTrial) supervise_trial(candidate HealthProbe, original HealthProbe, timeout int, withhold bool) !HealthResult {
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
		withhold) or { candidate_error = err.msg() }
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
	t.wait_health_receipt(original, mut serial, mut child, hwhost.now_ms() + 240_000, false)!
	return HealthResult{'original-restored', candidate_error, timeout, elapsed, child.pid}
}

fn boot_health(args []string) ! {
	if args.len !in [6, 7] || (args.len == 7 && args[6] != '--withhold-candidate-probe') {
		return error('usage: run --boot-health BOOT_ONCE SYSTEM_UPDATE SIGNED_QEMU_EVIDENCE_DIR OVMF_VARS NEW_STATE_DIR DEADLINE_SECONDS [--withhold-candidate-probe]')
	}
	timeout := args[5].int()
	if timeout < 1 || timeout > 240 || args[5] != timeout.str() {
		return error('health deadline must be a whole second from 1 through 240')
	}
	hwhost.watch_interrupts()
	t := prepare_boot_once(args[..5])!
	candidate := t.health_probe('health-candidate', candidate_tag, original_tag, next_guid,
		'boot-alternate')!
	original := t.health_probe('health-restored', original_tag, 'iso-preview-2026-11-28',
		old_guid, 'rollback-original')!
	t.preflight_health_receipt(candidate)!
	t.preflight_health_receipt(original)!
	withhold := args.len == 7
	result := t.supervise_trial(candidate, original, timeout, withhold)!
	t.check_firmware()!
	if withhold && (result.outcome != 'original-restored'
		|| !result.candidate_error.starts_with('health deadline expired')
		|| !os.is_file(os.join_path(t.state, 'candidate-probe-withheld.txt'))) {
		return error('withheld probe did not exercise deadline-triggered fallback')
	}
	record := json2.encode(result)
	os.write_file(os.join_path(t.state, 'health-result.json'), record + '\n')!
	println(record)
}
