// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import json2
import net.unix
import os
import time
import tools.development.devcore
import tools.development.vmcore
import tools.packages.pkgcore

#include <signal.h>
fn C.kill(int, int) int

fn managed_pin(path string) !devcore.Pin {
	real := os.real_path(path)
	return devcore.Pin{real, pkgcore.hash_file(real)!}
}

fn initialise_managed_vm(manager string, state string, host hwhost.Host, disk devcore.Pin,
	variables string, network bool) !vmcore.Config {
	config := vmcore.Config{architecture: 'x86_64', memory_mib: 1536, cpus: 2, serial_console: true,
		disk_bus: 'sata', network: network,
		qemu: managed_pin(host.qemu)!, qemu_img: managed_pin(os.find_abs_path_of_executable('qemu-img')!)!,
		disk: disk, firmware_code: managed_pin(host.firmware)!, firmware_vars: managed_pin(variables)!}
	config_path := os.join_path(state, 'vm-input.json')
	os.write_file(config_path, json2.encode(config, prettify: true) + '\n')!
	checked_output([manager, 'init', config_path, os.join_path(state, 'vm')])!
	return config
}

fn (t BootOnceTrial) managed_wait(log string, probe HealthProbe, marker string, mut owner hwhost.Child) ! {
	deadline := hwhost.now_ms() + 90_000
	for hwhost.now_ms() < deadline && !hwhost.interrupted() {
		data := os.read_file(log) or { '' }
		if data.contains('VINIX SLOT FAIL') || data.contains('KERNEL PANIC') { break }
		if data.contains(marker) { return }
		if owner.poll() { break }
		time.sleep(25 * time.millisecond)
	}
	os.cp(log, os.join_path(t.state, probe.name + '.serial.log')) or {}
	return error('${probe.name} did not report ${marker}: ${owner.outcome()}')
}

fn wait_managed_exit(label string, mut owner hwhost.Child) ! {
	deadline := hwhost.now_ms() + 40_000
	for hwhost.now_ms() < deadline && !hwhost.interrupted() && !owner.poll() {
		time.sleep(25 * time.millisecond)
	}
	if owner.exit_code() != 0 { return error('${label}: ${owner.outcome()}') }
}

fn stop_managed_child(vm string, mut owner hwhost.Child) {
	if owner.poll() { return }
	// Cancel the foreground operation before retiring its disposable guest.
	// An unconfirmed exit by itself would start the fallback slot.
	C.kill(owner.pid, C.SIGTERM)
	vmcore.control('stop', vm) or {}
	owner.stop()
}

fn (t BootOnceTrial) check_managed_boot(vm string, log string, probe HealthProbe, mode string, previous string,
	mut owner hwhost.Child) !string {
	mut serial := health_serial(os.join_path(vm, 'serial.sock'), mut owner)!
	defer { serial.close() or {} }
	t.managed_wait(log, probe, receipt_ready, mut owner)!
	request := mode + probe.challenge + '\n'
	if serial.write_string(request)! != request.len { return error('partial managed boot challenge') }
	marker := if mode == '' { ready_prefix } else { live_ready }
	t.managed_wait(log, probe, marker, mut owner)!
	if mode == '' { wait_managed_exit(probe.name, mut owner)! }
	text := os.read_file(log)!
	os.write_file(os.join_path(t.state, probe.name + '.serial.log'), text)!
	installed := text.split_into_lines().filter(it.starts_with('{"measurement":'))
	ready := text.split_into_lines().filter(it.starts_with(ready_prefix))
	if installed.len != 1 || ready.len != 1 || !text.contains('INSTALLED READY REFUSED ORDINARY USER')
		|| !text.contains('VINIX SLOT EXISTING ${probe.release}') {
		return error('managed boot did not preserve the installed readiness or persistent marker')
	}
	os.write_file(os.join_path(t.state, probe.name + '.receipt.json'), installed[0] + '\n')!
	path := os.join_path(t.state, probe.name + '.ready.json')
	os.write_file(path, ready[0][ready_prefix.len..] + '\n')!
	verify_receipt(t.state, probe.name, t.reference, probe.reference, probe.challenge)!
	receipt := ready_receipt(t.state, probe.name)!
	t.check_health_receipt(probe, probe.name, probe.challenge, path, previous, hwhost.now_ms() + 30_000)!
	return receipt.boot_id
}

fn boot_managed_template(args []string) ! {
	if args.len != 6 {
		return error('usage: --managed-template SYSTEM_UPDATE OVMF_TOOL VM_TOOL SIGNED_STATE SELECTED_TRIAL_STATE NEW_STATE_DIR')
	}
	update, tool, manager, reference, trial, state := os.abs_path(args[0]), os.abs_path(args[1]), os.abs_path(args[2]), os.abs_path(args[3]), os.abs_path(args[4]), os.abs_path(args[5])
	hwhost.watch_interrupts()
	host := hwhost.find_host(hwhost.find_root(@FILE)!, 'x86_64', '')!
	old_vars := os.join_path(trial, 'original-vars.fd')
	disk := os.join_path(reference, 'target.raw')
	pins := os.read_lines(os.join_path(trial, 'input-sha256.txt'))!
	old_sha := pkgcore.hash_file(old_vars)!
	disk_pin := managed_pin(disk)!
	if pins.len != 2 || pins[0].fields() != [disk_pin.sha256, 'target.raw']
		|| pins[1].fields() != [old_sha, 'original-vars.fd'] {
		return error('managed boot input differs from the signed SSH trial pins')
	}
	selected := json2.decode[SSHPromotionSelection](os.read_file(os.join_path(trial, 'ssh-selected.json'))!)!
	next_sha := selected.template.selected.sha256
	next_vars := os.join_path(trial, 'template-bank', selected.template.selected.name)
	if selected.template.previous_sha256 != old_sha || selected.firmware.sha256 != next_sha
		|| pkgcore.hash_file(next_vars)! != next_sha {
		return error('retained promotion differs from the signed SSH selection')
	}
	os.mkdir(state, mode: 0o700)!
	bank := os.join_path(state, 'bank')
	os.mkdir(bank, mode: 0o700)!
	vm := os.join_path(state, 'vm')
	config := initialise_managed_vm(manager, state, host, disk_pin, old_vars, false)!
	select_test_template(tool, bank, 'none', old_vars, old_sha, old_guid,
		os.join_path(state, 'select-original.json'))!
	review := json2.decode[BootOnceReview](os.read_file(os.join_path(trial, 'review-after-restore.json'))!)!
	t := BootOnceTrial{host: host, signing: Signing{update: update}, reference: reference, state: state,
		reviewed: review}
	old := t.health_probe('managed-original', original_tag, 'iso-preview-2026-11-28', old_guid, 'rollback-original')!
	prior := ready_receipt(reference, old.reference)!.boot_id
	mut first := hwhost.start_child([manager, 'start', vm], {}, os.join_path(state, old.name + '.manager.log'))!
	defer { stop_managed_child(vm, mut first) }
	serial_log := os.join_path(vm, 'serial.log')
	first_boot := t.check_managed_boot(vm, serial_log, old, '+', prior, mut first)!
	first_working_sha := pkgcore.hash_file(os.join_path(vm, 'vars.fd'))!
	refuse([manager, 'restart-template', vm, bank, next_sha], 'differs from the expected SHA-256')!
	if first.poll() || os.exists(os.join_path(vm, 'vars.previous.fd')) {
		return error('a rejected template changed the running instance or its firmware')
	}
	select_test_template(tool, bank, old_sha, next_vars, next_sha, next_guid,
		os.join_path(state, 'select-promoted.json'))!
	next := t.health_probe('managed-promoted', candidate_tag, original_tag, next_guid, 'boot-alternate')!
	mut second := hwhost.start_child([manager, 'restart-template', vm, bank, next_sha], {},
		os.join_path(state, next.name + '.manager.log'))!
	defer { stop_managed_child(vm, mut second) }
	wait_managed_exit(old.name, mut first)!
	// Wait for the new slot marker before connecting. A stale serial log and
	// socket from the first child cannot satisfy this check.
	t.managed_wait(serial_log, next, 'VINIX SLOT EXISTING ${next.release}', mut second)!
	second_boot := t.check_managed_boot(vm, serial_log, next, '', first_boot, mut second)!
	working := os.join_path(vm, 'vars.fd')
	previous := os.join_path(vm, 'vars.previous.fd')
	promoted_working_sha := pkgcore.hash_file(working)!
	if pkgcore.hash_file(previous)! != first_working_sha {
		return error('managed restart lost the previous instance’s working firmware')
	}
	os.cp(working, os.join_path(state, 'promoted-vars.fd'))!
	os.cp(previous, os.join_path(state, 'original-working-vars.fd'))!
	select_test_template(tool, bank, next_sha, old_vars, old_sha, old_guid,
		os.join_path(state, 'select-restored.json'))!
	// Remove the old log so a repeated boot marker is always fresh.
	os.rm(serial_log)!
	restored := t.health_probe('managed-restored', original_tag, 'iso-preview-2026-11-28', old_guid, 'rollback-original')!
	mut third := hwhost.start_child([manager, 'start-template', vm, bank, old_sha], {},
		os.join_path(state, restored.name + '.manager.log'))!
	defer { stop_managed_child(vm, mut third) }
	third_boot := t.check_managed_boot(vm, serial_log, restored, '', second_boot, mut third)!
	if first_boot == third_boot || pkgcore.hash_file(previous)! != promoted_working_sha
		|| pkgcore.hash_file(disk)! != disk_pin.sha256
		|| pkgcore.hash_file(os.join_path(bank, 'vars-${old_sha}.fd'))! != old_sha
		|| pkgcore.hash_file(os.join_path(bank, 'vars-${next_sha}.fd'))! != next_sha {
		return error('managed activation changed retained inputs or lost prior working firmware')
	}
	check_managed_start_failure(manager, vm, bank, old_sha, config, state)!
	println('MANAGED TEMPLATE PASS ${first_boot} ${second_boot} ${third_boot} ${next_sha}')
}

fn check_managed_start_failure(manager string, vm string, bank string, sha string, config vmcore.Config, state string) ! {
	// A pinned executable that exits without a monitor makes the failure
	// deterministic and exercises the real manager's startup recovery.
	path := os.join_path(vm, 'config.json')
	good := os.read_file(path)!
	failed := vmcore.Config{...config, qemu: managed_pin(os.executable())!}
	working := os.join_path(vm, 'vars.fd')
	digest := pkgcore.hash_file(working)!
	os.write_file(path, json2.encode(failed))!
	defer { os.write_file(path, good) or {} }
	refuse([manager, 'start-template', vm, bank, sha], 'QEMU exited before its monitor was ready')!
	if pkgcore.hash_file(working)! != digest { return error('failed launch changed working firmware') }
	os.cp(os.join_path(vm, 'exit.json'), os.join_path(state, 'failed-start.json'))!
}
