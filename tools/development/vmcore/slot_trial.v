// SPDX-License-Identifier: GPL-2.0-or-later
module vmcore

import crypto.rand
import devcore
import os
import qmpclient
import sourcecommand
import time
import tools.development.vmtrial
import tools.ovmfboot

const trial_monitor_socket = 'trial-qmp.sock'

struct SlotTrial {
	state string
	directory os.Stat
	ticket vmtrial.Ticket
mut:
	start &StartContext
	confirmed bool
	reason string
}

pub fn trial_slot(path string, fingerprint string, current_esp string, candidate_esp string,
	previous_boot_id string, seconds int) !int {
	if seconds < 1 || seconds > 240 { return error('slot trial deadline must be 1 through 240 seconds') }
	state, config := load(path)!
	directory := os.lstat(state)!
	if config.architecture != 'x86_64' || config.start_paused {
		return error('a slot trial requires an unpaused x86_64 VM')
	}
	verify_vm_boot_pins(config, state)!
	mut startup := StartContext{state: state, guest_agent: config.guest_agent, serial_console: config.serial_console,
		agent_guard: guest_lease(state)!}
	// The startup/channel lease spans the candidate and fallback startup.
	// The corresponding startup monitor releases it once the kept guest is ready.
	defer { startup.agent_guard.release() }
	mut guard := lease(state)!
	defer { guard.release() }
	check_trial_directory(state, directory)!
	ensure_stopped(state)!
	check_start_snapshot(state)!
	working := state + '/vars.fd'
	plan := ovmfboot.review_once(working, current_esp, candidate_esp)!
	challenge := rand.bytes(32)!.hex()
	trial_vars := state + '/.slot-trial-${challenge}.fd'
	ovmfboot.stage(fingerprint, working, current_esp, candidate_esp, trial_vars)!
	defer { os.rm(trial_vars) or {} }
	mut argv := boot_arguments_files(config, state, false, trial_vars, state + '/serial-slot-trial.log')!
	// Retain a candidate-only monitor connection while leaving the ordinary
	// monitor free for the operator's status and control commands.
	argv << ['-qmp', 'unix:${state}/${trial_monitor_socket},server=on,wait=off']
	check_trial_directory(state, directory)!
	remove_stale_channels(state)!
	if cancelled() { return error('slot trial interrupted') }
	ticket := vmtrial.Ticket{
		format: 1
		challenge: challenge
		current_esp: plan.selection.current_esp
		candidate_esp: plan.selection.next_esp
		previous_boot_id: previous_boot_id
		deadline_ns: vmtrial.now() + u64(seconds * time.second)
	}
	vmtrial.publish(state, ticket)!
	active := vmtrial.read(state) or {
		vmtrial.close(state, ticket) or {}
		return err
	}
	defer { vmtrial.close(state, active) or {} }
	mut context := SlotTrial{state: state, directory: directory, ticket: active, start: unsafe { &startup }}
	check_trial_directory(state, directory)!
	println('Slot trial ${challenge} awaits confirmation for ${seconds} seconds')
	result := sourcecommand.run_logged_owned(argv, vm_environment(config), cancelled,
		state + '/qemu-slot-trial.log', false, state, monitor_slot_trial, unsafe { &context }, 2) or {
		if cancelled() { return err }
		context.reason = err.msg()
		sourcecommand.Output{status: 1}
	}
	if cancelled() || context.confirmed {
		check_trial_directory(state, directory)!
		record_vm_exit(state, result.status)!
		return result.status
	}
	check_trial_directory(state, directory)!
	vmtrial.close(state, active)!
	ensure_stopped(state)!
	check_trial_directory(state, directory)!
	remove_stale_channels(state)!
	verify_vm_boot_pins(config, state)!
	devcore.verify(devcore.Pin{working, plan.selection.source_sha256})!
	argv_original := boot_arguments(config, state, false)!
	check_trial_directory(state, directory)!
	if cancelled() { return error('slot trial interrupted before fallback') }
	println('Slot trial ended without confirmation (${context.reason}); booting the original slot')
	fallback := sourcecommand.run_logged_owned(argv_original, vm_environment(config),
		cancelled, state + '/qemu.log', false, state, monitor_child, unsafe { &startup }, 2)!
	record_vm_exit(state, fallback.status)!
	return fallback.status
}

fn check_trial_directory(state string, expected os.Stat) ! {
	info := os.lstat(state)!
	if info.get_filetype() != .directory || info.dev != expected.dev || info.inode != expected.inode
		|| info.uid != u32(os.getuid()) || info.mode & 0o077 != 0 {
		return error('managed VM trial state directory changed')
	}
}

fn monitor_slot_trial(pid int, raw voidptr) ! {
	mut context := unsafe { &SlotTrial(raw) }
	now := vmtrial.now()
	remaining := if now < context.ticket.deadline_ns { context.ticket.deadline_ns - now } else { u64(0) }
	startup_deadline := time.sys_mono_now() + u64_min(remaining, u64(30 * time.second))
	mut monitor := await_vm_start(pid, context.start, trial_monitor_socket, startup_deadline) or {
		context.reason = err.msg()
		vmtrial.close(context.state, context.ticket) or { eprintln(err) }
		if !sourcecommand.child_exited(pid)! && !cancelled() {
			eprintln('Slot trial fallback awaits its candidate exit: ${context.reason}')
			wait_trial_exit(pid)!
		}
		return
	}
	defer { monitor.close() }
	check_trial_directory(context.state, context.directory) or {
		context.reason = err.msg()
		eprintln('Slot trial fallback awaits its candidate exit: ${context.reason}')
		wait_trial_exit(pid)!
		return
	}
	defer {
		if cancelled() {
			monitor.set_cancel(unsafe { nil })
			trial_powerdown(pid, mut monitor, 5 * time.second) or {}
		}
	}
	for !cancelled() && !sourcecommand.child_exited(pid)! {
		observed := vmtrial.now()
		expired := observed >= context.ticket.deadline_ns
		confirmed := vmtrial.accepted(context.state, context.ticket) or {
			if vmtrial.is_busy(err) && observed < context.ticket.deadline_ns + u64(2 * time.second) {
				time.sleep(50 * time.millisecond)
				continue
			}
			context.reason = 'confirmation check failed: ${err.msg()}'
			false
		}
		if context.reason != '' { break }
		if confirmed {
			context.confirmed = true
			vmtrial.close(context.state, context.ticket) or { eprintln(err) }
			context.start.agent_guard.release()
			println('Slot trial ${context.ticket.challenge} confirmed for this boot')
			wait_trial_exit(pid)!
			return
		}
		if expired {
			context.reason = 'confirmation deadline expired'
			break
		}
		time.sleep(50 * time.millisecond)
	}
	if context.reason == '' { context.reason = 'candidate exited before confirmation' }
	vmtrial.close(context.state, context.ticket) or { eprintln(err) }
	if cancelled() || sourcecommand.child_exited(pid)! { return }
	check_trial_directory(context.state, context.directory) or {
		eprintln('Slot trial fallback awaits its candidate exit: ${err.msg()}')
		wait_trial_exit(pid)!
		return
	}
	trial_powerdown(pid, mut monitor, 30 * time.second) or {
		if !sourcecommand.child_exited(pid)! && !cancelled() {
			eprintln('Slot trial fallback awaits candidate shutdown: ${err.msg()}')
		}
		// Preserve the live guest and its ownership when its shutdown cannot
		// be verified. A later guest exit can still retire the trial and fall back.
		wait_trial_exit(pid)!
	}
}

fn wait_trial_exit(pid int) ! {
	for !cancelled() && !sourcecommand.child_exited(pid)! { time.sleep(20 * time.millisecond) }
}

fn trial_powerdown(pid int, mut monitor qmpclient.Monitor, grace time.Duration) ! {
	if sourcecommand.child_exited(pid)! { return }
	deadline := time.sys_mono_now() + u64(grace)
	monitor.set_deadline(deadline)
	monitor.powerdown()!
	for !sourcecommand.child_exited(pid)! {
		if time.sys_mono_now() >= deadline { return error('candidate QEMU did not exit') }
		time.sleep(20 * time.millisecond)
	}
}
