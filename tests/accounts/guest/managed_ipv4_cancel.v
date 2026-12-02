// SPDX-License-Identifier: GPL-2.0-or-later
module main

#include <sys/socket.h>
#include <sys/un.h>

fn start_cancel_fixture() !string {
	fingerprint := trial_review(replacement_ipv4_profile)!
	started := run(['/usr/sbin/vinix-system', 'ipv4', 'profile-trial', fingerprint,
		replacement_ipv4_profile, '45'], '', none, none)
	if started.status != 0 || !started.output.contains('Confirm or cancel') {
		return error('could not start the cancellation fixture: ${started.output}')
	}
	return fingerprint
}

// Send one packet to the real watchdog and close without reading a reply.
fn send_trial_record(record string) ! {
	fd := C.socket(C.AF_UNIX, C.SOCK_SEQPACKET | C.SOCK_CLOEXEC, 0)
	if fd < 0 { return error('could not open the trial test socket') }
	defer { C.close(fd) }
	mut address := C.sockaddr_un{sun_family: u16(C.AF_UNIX)}
	unsafe { vmemcpy(&address.sun_path[0], trial_control.str, trial_control.len) }
	if C.connect(fd, &address, u32(sizeof(C.sockaddr_un))) != 0
		|| C.write(fd, record.str, uint(record.len)) != record.len {
		return error('could not send the trial test record')
	}
}

fn qualify_managed_ipv4_cancel(mut t Test) ! {
	wait_for_gateway_transfer()!
	cmdline := read_text('/proc/cmdline')
	db := t.make_accounts()
	alex := must_user(db, 'alex')
	sam := must_user(db, 'sam')
	t.start_authd()
	direct := ['/usr/sbin/vinix-system', 'ipv4', 'profile-cancel']
	command := [...trial_cli, 'ipv4-profile-cancel']
	status := [...trial_cli, 'ipv4-profile-trial-status']
	direct_status := ['/usr/sbin/vinix-system', 'ipv4', 'profile-trial-status']
	help := run([admin_program, 'help', 'network'], '', none, none)
	inactive := run(status, '', none, none)
	t.check(help.status == 0 && help.output.split_into_lines().contains('  network ipv4-profile-trial-status')
		&& inactive.status == 0 && inactive.output == 'state\tinactive\n',
		'inactive IPv4 trial status is discoverable through administrative help')
	fingerprint := start_cancel_fixture()!
	require_trial_profile('10.0.2.22/29', '10.0.2.18')!
	gateway_transfer_from('10.0.2.22')!
	denied_status := run(status, sam_password + '\n', db, sam)
	unprivileged_status := run(direct_status, '', db, alex)
	denied_status_wire := run(['/sbin/init', 'trial-status-wire-denial'], '', db, sam)
	t.check(denied_status.status != 0 && denied_status.output.contains('not permitted')
		&& unprivileged_status.status != 0 && unprivileged_status.output.contains('only root')
		&& denied_status_wire.status == 0
		&& !denied_status.output.contains(fingerprint) && !unprivileged_status.output.contains(fingerprint),
		'only an authorized administrator can inspect the active trial')
	send_trial_record('status\n')!
	active_status := run(status, alex_password + '\n', db, alex)
	// The fixture merges the authorization notice with the command's output.
	fields := active_status.output.split_into_lines()
		.filter(it != 'Inspect the active live static IPv4 trial')
	if active_status.status != 0 || fields.len != 3 || fields[0] != 'state\tactive'
		|| fields[2] != 'fingerprint\t' + fingerprint {
		return error('active trial did not return its fingerprint: ${active_status.output}')
	}
	seconds := fields[1].all_after('remaining-seconds\t').int()
	if seconds < 1 || seconds > 45 || fields[1] != 'remaining-seconds\t${seconds}' {
		return error('active trial did not report its remaining interval')
	}
	no_root := run([...direct, fingerprint], '', db, alex)
	no_admin := run([...command, fingerprint], sam_password + '\n', db, sam)
	no_wire := run(['/sbin/init', 'trial-cancel-wire-denial', fingerprint], '', db, sam)
	t.check(no_root.status != 0 && no_root.output.contains('only root') && no_admin.status != 0
		&& no_admin.output.contains('not permitted') && no_wire.status == 0,
		'only a fresh authorized administrator action cancels the trial')
	wrong := run([...direct, '0'.repeat(64)], '', none, none)
	malformed := run([...direct, fingerprint + 'x'], '', none, none)
	t.check(wrong.status != 0 && malformed.status != 0, 'wrong and malformed cancellation fingerprints are refused')
	send_trial_record('cancel ${fingerprint}x')!
	accepted := run([...command, fingerprint], alex_password + '\n', db, alex)
	if accepted.status != 0 || !accepted.output.contains('previous profile restored') {
		return error('authenticated cancellation did not restore the profile: ${accepted.output}')
	}
	require_trial_profile('10.0.2.6/28', '10.0.2.3')!
	wait_for_trial_result(256)!
	finished := run(status, '', none, none)
	t.check(finished.status == 0 && finished.output == 'state\tinactive\n',
		'completed cancellation returns no active trial fingerprint')
	gateway_transfer_from('10.0.2.6')!
	replay := run([...direct, fingerprint], '', none, none)
	t.check(replay.status != 0, 'an already cancelled trial cannot be replayed')
	t.info('authenticated cancellation restored the previous address, prefix, gateway and UDP connectivity')

	active := start_cancel_fixture()!
	stale := run([...direct, fingerprint], '', none, none)
	t.check(stale.status != 0, 'a cancelled fingerprint cannot cancel a new trial for the same candidate')
	newer_profile := '10.0.2.6/28,${silent_gateway}'
	newer := run(['/usr/sbin/vinix-system', 'ipv4', 'profile-apply', trial_review(newer_profile)!, newer_profile],
		'', none, none)
	if newer.status != 0 { return error('could not supersede the trial: ${newer.output}') }
	superseded := run(status, '', none, none)
	t.check(superseded.status == 0 && superseded.output == 'state\tsuperseded\n',
		'superseded trial status omits the stale fingerprint')
	refused := run([...direct, active], '', none, none)
	if refused.status == 0 { return error('cancellation acknowledged a superseded trial') }
	wait_for_trial_result(512)!
	require_trial_profile('10.0.2.6/28', silent_gateway)!

	disconnected := start_cancel_fixture()!
	send_trial_record('cancel ${disconnected}')!
	wait_for_trial_result(256)!
	require_trial_profile('10.0.2.6/28', silent_gateway)!
	t.check(read_text('/proc/cmdline') == cmdline, 'cancellation leaves the saved boot options untouched')
	audit := read_text('/var/log/vinix/auth.log')
	t.check(audit.contains('uid=${alex.uid} run network-ipv4-profile-cancel as alex: exit 0')
		&& audit.contains('uid=${sam.uid} run network-ipv4-profile-cancel: denied'),
		'authentication audit records successful and denied cancellation with caller identity')
	t.check(audit.contains('uid=${alex.uid} run network-ipv4-profile-trial-status as alex: exit 0')
		&& audit.contains('uid=${sam.uid} run network-ipv4-profile-trial-status: denied')
		&& !audit.contains(fingerprint), 'status authorization audit records the caller without the fingerprint')
	t.info('a disconnected requester still rolled back and a superseding profile survived cancellation')
}

fn scenario_managed_ipv4_cancel(mut t Test) {
	qualify_managed_ipv4_cancel(mut t) or { t.check(false, err.msg()) }
}
