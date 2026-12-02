// SPDX-License-Identifier: GPL-2.0-or-later
module main

import authclient
import authproto
import desktop.diagnosticlog
import json2
import os
import time

const trial_cli = [admin_program, 'network']
const trial_control = '/run/vinix-ipv4-trial/confirm.sock'
const unreachable_profile = '10.0.2.30/29,10.0.2.25'

fn trial_wire_denial(operation string, arguments ...string) int {
	mut fields := ['network-ipv4-profile-${operation}'.bytes(), []u8{}, []u8{}]
	for argument in arguments {
		fields << argument.bytes()
	}
	mut response := authclient.ask_root(authclient.default_socket, authproto.op_run, ...fields) or { return 1 }
	defer { response.close() }
	return if response.code == authproto.status_denied { 0 } else { 2 }
}

fn trial_review(profile string) !string {
	review := run([...trial_cli, 'ipv4-profile-review', profile], '', none, none)
	fingerprint := hosts_fingerprint(review.output)
	if review.status != 0 || fingerprint.len != 64 { return error('cannot review live trial: ${review.output}') }
	return fingerprint
}

fn require_trial_profile(address string, gateway string) ! {
	status := run([...trial_cli, 'ipv4-profile'], '', none, none)
	if status.status != 0 || !status.output.contains('address\t${address}\ngateway\t${gateway}\n') {
		return error('unexpected live profile: ${status.output}')
	}
}

fn wait_for_trial_result(completed int, value int, outcome diagnosticlog.Kind) ! {
	deadline := time.sys_mono_now() + 20 * time.second
	for time.sys_mono_now() < deadline {
		lines := read_text('/var/log/vinix-diagnostics/events.jsonl').split_into_lines()
			.filter(it.contains('"component":"ipv4-trial"'))
		if lines.len == completed * 2 && !os.exists(trial_control) {
			exited := json2.decode[diagnosticlog.Event](lines.last())!
			result := json2.decode[diagnosticlog.Event](lines[lines.len - 2])!
			if exited.kind == .service_exited && exited.pid > 0 && exited.value == value
				&& result.kind == outcome && result.pid == 0 && result.value == 0 {
				return
			}
		}
		time.sleep(100 * time.millisecond)
	}
	return error('IPv4 trial did not report ${outcome} and legacy exit status ${value}')
}

fn require_trial_outcome_counts(expected []diagnosticlog.Count) ! {
	journal := diagnosticlog.system()!
	actual := journal.summary(component: 'ipv4-trial')!
	if actual.events != expected { return error('unexpected IPv4 trial event counts: ${actual.events}') }
}

fn qualify_managed_ipv4_trial(mut t Test) ! {
	wait_for_gateway_transfer()!
	cmdline := read_text('/proc/cmdline')
	db := t.make_accounts()
	alex := must_user(db, 'alex')
	sam := must_user(db, 'sam')
	t.start_authd()
	failed_review := trial_review(unreachable_profile)!
	start_failed := [...trial_cli, 'ipv4-profile-trial', failed_review, unreachable_profile, '5']
	denied := run(start_failed, sam_password + '\n', db, sam)
	t.check(denied.status != 0 && denied.output.contains('not permitted'), 'ordinary account cannot apply an IPv4 trial')
	invalid := run(['/usr/sbin/vinix-system', 'ipv4', 'profile-trial', failed_review, unreachable_profile, '0'],
		'', none, none)
	t.check(invalid.status != 0 && invalid.output.contains('5 through 120'), 'invalid trial duration refused before apply')
	require_trial_profile('10.0.2.6/28', '10.0.2.3')!
	result := run(start_failed, alex_password + '\n', db, alex)
	if result.status != 0 || !os.exists(trial_control) {
		return error('authorized trial did not return with supervisor active: ${result.output}')
	}
	require_trial_profile('10.0.2.30/29', '10.0.2.25')!
	if _ := gateway_transfer_from('10.0.2.30') { return error('trial unexpectedly reached management endpoint') }
	wait_for_trial_result(1, 256, .ipv4_trial_expired)!
	require_trial_profile('10.0.2.6/28', '10.0.2.3')!
	gateway_transfer_from('10.0.2.6')!
	t.info('unconfirmed trial expired and restored actual UDP connectivity')

	fingerprint := trial_review(replacement_ipv4_profile)!
	start_working := [...trial_cli, 'ipv4-profile-trial', fingerprint, replacement_ipv4_profile, '25']
	result_ok := run(start_working, alex_password + '\n', db, alex)
	if result_ok.status != 0 { return error('reachable trial failed: ${result_ok.output}') }
	require_trial_profile('10.0.2.22/29', '10.0.2.18')!
	gateway_transfer_from('10.0.2.22')!
	overlap := run(['/usr/sbin/vinix-system', 'ipv4', 'profile-trial', trial_review(boot_ipv4_profile)!,
		boot_ipv4_profile, '5'], '', none, none)
	t.check(overlap.status != 0 && overlap.output.contains('already running'), 'a second trial cannot replace the first watchdog')
	wrong := run(['/usr/sbin/vinix-system', 'ipv4', 'profile-confirm', '0'.repeat(64)], '', none, none)
	t.check(wrong.status != 0, 'a different review cannot confirm the active trial')
	no_root := run(['/usr/sbin/vinix-system', 'ipv4', 'profile-confirm', fingerprint], '', db, alex)
	no_admin := run([...trial_cli, 'ipv4-profile-confirm', fingerprint], sam_password + '\n', db, sam)
	denied_wire := run(['/sbin/init', 'trial-confirm-wire-denial', fingerprint], '', db, sam)
	t.check(no_root.status != 0 && no_root.output.contains('only root') && no_admin.status != 0
		&& no_admin.output.contains('not permitted') && denied_wire.status == 0,
		'only a fresh authorized admin action confirms the trial')
	accepted := run([...trial_cli, 'ipv4-profile-confirm', fingerprint], alex_password + '\n', db, alex)
	if accepted.status != 0 { return error('could not confirm reachable trial: ${accepted.output}') }
	wait_for_trial_result(2, 0, .ipv4_trial_confirmed)!
	require_trial_profile('10.0.2.22/29', '10.0.2.18')!
	gateway_transfer_from('10.0.2.22')!
	replay := run(['/usr/sbin/vinix-system', 'ipv4', 'profile-confirm', fingerprint], '', none, none)
	t.check(replay.status != 0, 'a confirmed trial cannot be replayed')
	t.info('confirmed trial kept the reachable address after the watchdog exited')

	new_fingerprint := trial_review(boot_ipv4_profile)!
	supersede_trial := run(['/usr/sbin/vinix-system', 'ipv4', 'profile-trial', new_fingerprint,
		boot_ipv4_profile, '5'], '', none, none)
	if supersede_trial.status != 0 { return error('supersession fixture failed: ${supersede_trial.output}') }
	gateway_review := run([...trial_cli, 'ipv4-gateway-review', silent_gateway], '', none, none)
	newer := run(['/usr/sbin/vinix-system', 'ipv4', 'gateway-apply', hosts_fingerprint(gateway_review.output),
		silent_gateway], '', none, none)
	if newer.status != 0 { return error('cannot apply newer gateway revision: ${newer.output}') }
	stale_confirm := run(['/usr/sbin/vinix-system', 'ipv4', 'profile-confirm', new_fingerprint], '', none, none)
	t.check(stale_confirm.status != 0, 'a superseded revision refuses confirmation')
	wait_for_trial_result(3, 512, .ipv4_trial_superseded)!
	require_trial_profile('10.0.2.6/28', silent_gateway)!
	restored := run(['/usr/sbin/vinix-system', 'ipv4', 'profile-apply', trial_review(boot_ipv4_profile)!,
		boot_ipv4_profile], '', none, none)
	if restored.status != 0 { return error('cannot restore the fixture gateway: ${restored.output}') }
	gateway_transfer_from('10.0.2.6')!
	t.check(read_text('/proc/cmdline') == cmdline, 'trial left persistent boot options untouched')
	audit := read_text('/var/log/vinix/auth.log')
	t.check(audit.contains('uid=${alex.uid} run network-ipv4-profile-trial as alex: exit 0')
		&& audit.contains('uid=${alex.uid} run network-ipv4-profile-confirm as alex: exit 0')
		&& audit.contains('uid=${sam.uid} run network-ipv4-profile-confirm: denied'),
		'authentication audit records trial and confirm with caller identity')
	t.info('expired trial left the newer gateway revision intact')
	require_trial_outcome_counts([diagnosticlog.Count{.service_exited, 3},
		diagnosticlog.Count{.ipv4_trial_confirmed, 1}, diagnosticlog.Count{.ipv4_trial_expired, 1},
		diagnosticlog.Count{.ipv4_trial_superseded, 1}])!
	t.info('IPv4 journal distinguished confirmation, expiry and supersession')
}

fn scenario_managed_ipv4_trial(mut t Test) {
	qualify_managed_ipv4_trial(mut t) or { t.check(false, err.msg()) }
}
