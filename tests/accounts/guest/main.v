// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
//
// The guest half of the account tests: /sbin/init of a machine whose root
// file system holds the account tools and nothing else.
//
// The controller puts the name of one scenario in /etc/hwtest-scenario.
// This program runs it and reports on the serial port, in the lines the
// hardware tests use (tests/hardware-platform/guest/main.v).
//
// The same binary is also what the scenarios run *as an account* to see
// what that account can do: `/sbin/init probe <what>` (probe.v). Nothing in
// the image is a shell.
module main

import os

fn main() {
	if os.args.len == 3 && os.args[1] == 'managed-dns-lookup' { exit(managed_dns_lookup(os.args[2])) }
	if os.args.len == 3 && os.args[1] == 'gateway-ioctl-denial' { exit(gateway_ioctl_denial(os.args[2])) }
	if os.args.len == 3 && os.args[1] == 'gateway-wire-denial' { exit(gateway_wire_denial(os.args[2])) }
	if os.args.len == 3 && os.args[1] == 'profile-ioctl-denial' { exit(profile_ioctl_denial(os.args[2] == 'namespace')) }
	if os.args.len == 3 && os.args[1] == 'profile-wire-denial' { exit(profile_wire_denial(os.args[2])) }
	if os.args.len == 3 && os.args[1] == 'trial-confirm-wire-denial' { exit(trial_wire_denial('confirm', os.args[2])) }
	if os.args.len == 3 && os.args[1] == 'trial-cancel-wire-denial' { exit(trial_wire_denial('cancel', os.args[2])) }
	if os.args.len == 2 && os.args[1] == 'trial-status-wire-denial' { exit(trial_wire_denial('trial-status')) }
	if os.args.len == 2 && os.args[1] == 'trial-status-json-wire-denial' { exit(trial_wire_denial('trial-status-json')) }
	if os.args.len == 2 && os.args[1] == 'service-admin-worker' {
		service_admin_worker()
		return
	}
	if os.args.len == 3 && os.args[1] == 'package-index-case' {
		mut test := new_test()
		qualify_package_index_case(mut test, os.args[2].int()) or { eprintln(err); exit(89) }
		exit(0)
	}
	if os.args.len == 2 && os.args[1] == 'package-resolver' {
		mut test := new_test()
		architecture := $if arm64 { 'aarch64' } $else { 'x86_64' }
		qualify_package_resolver(mut test, architecture) or { eprintln(err); exit(89) }
		exit(0)
	}
	if os.args.len == 2 && os.args[1] == 'package-index-schema' {
		mut test := new_test()
		qualify_package_index_schema(mut test) or { eprintln(err); exit(89) }
		exit(0)
	}
	if os.args.len == 2 && os.args[1] == 'package-isolated-peer-probe' { exit(package_isolated_peer_probe() or { eprintln(err); 89 }) }
	if os.args.len > 1 && os.args[1] == 'package-isolated-probe' { exit(package_isolated_application_probe() or { eprintln(err); 89 }) }
	if os.args.len > 1 && os.args[1] == 'package-isolated-window-probe' { exit(package_isolated_window_probe() or { eprintln(err); 89 }) }
	if os.args.len == 2 && os.args[1] == 'package-isolated-terminal-client' { exit(package_isolated_terminal_client() or { eprintln(err); 89 }) }
	if os.args.len == 3 && os.args[1] == 'package-admin-disconnect' { exit(package_admin_disconnect(os.args[2]) or { eprintln(err); 89 }) }
	if os.args.len == 4 && os.args[1] == 'package-admin-peer-probe' { exit(package_admin_peer_probe(os.args[2], os.args[3]) or { eprintln(err); 89 }) }
	if os.args.len > 1 && os.args[1] == 'package-signing-probe' {
		qualify_package_signing() or { eprintln(err); exit(1) }
		exit(0)
	}
	if os.args.len > 1 && os.args[1] == '--uid' { exit(package_sandbox_handoff_probe()) }
	if os.args.len > 1 && os.args[1] == 'package-probe' { exit(package_application_probe()) }
	if os.args.len > 1 && os.args[1] == 'package-policy-probe' { exit(package_policy_probe()) }
	if os.args.len > 1 && os.args[1] == 'package-context-probe' { exit(package_context_probe() or { eprintln(err); 89 }) }
	if os.args.len == 3 && os.args[1] == 'package-collection-limit-probe' {
		exit(package_collection_limit_probe(os.args[2]) or { eprintln(err); 89 })
	}
	if os.args.len > 1 && os.args[1] == 'probe' {
		exit(run_probe(os.args[2..]))
	}
	if os.args.len > 1 && os.args[1] == 'sudo-probe' {
		exit(sudo_probe())
	}
	if os.args.len > 1 && os.args[1] == 'sudo-wire-denial' {
		exit(sudo_wire_denial())
	}
	if os.args.len > 1 && os.args[1] == '-l' {
		// Started as someone's login shell.
		exit(run_probe(['ids']))
	}
	mut t := new_test()
	name := read_text('/etc/hwtest-scenario').trim_space()
	t.scenario = if name == '' { 'unknown' } else { name }
	t.say('HWTEST START ${t.scenario}')
	// Root's home is root's alone on a real system; the test image's tar
	// made it like every other directory.
	os.chmod('/root', 0o700) or {}
	match name {
		'accounts' { scenario_accounts(mut t) }
		'admin' { scenario_admin(mut t) }
		'update-status' { scenario_update_status(mut t) }
		'service-admin' { scenario_service_admin(mut t) }
		'managed-hosts' { scenario_managed_hosts(mut t) }
		'managed-dns' { scenario_managed_dns(mut t) }
		'managed-gateway' { scenario_managed_gateway(mut t) }
		'managed-ipv4-profile' { scenario_managed_ipv4_profile(mut t) }
		'managed-ipv4-trial' { scenario_managed_ipv4_trial(mut t) }
		'managed-ipv4-cancel' { scenario_managed_ipv4_cancel(mut t) }
		'packages' { scenario_packages(mut t) }
		'packages-enforced' { scenario_packages_enforced(mut t) }
		'packages-linux' { scenario_packages_linux(mut t) }
		'packages-sqlite' { scenario_packages_sqlite(mut t) }
		'packages-ffmpeg' { scenario_packages_ffmpeg(mut t) }
		'packages-composition' { scenario_packages_composition(mut t) }
		'packages-context' { scenario_packages_context(mut t) }
		'packages-apple' { scenario_packages_apple(mut t) }
		'packages-window' { scenario_packages_window(mut t) }
		'packages-window-input' { scenario_packages_window_input(mut t) }
		'packages-native-catalog' { scenario_packages_native_catalog(mut t) }
		'packages-native-image' { scenario_packages_native_image(mut t) }
		'packages-software-image' { scenario_packages_software_image(mut t) }
		'packages-software-persistence' { scenario_packages_software_persistence(mut t) }
		'packages-software-installed' { scenario_packages_software_persistence(mut t) }
		'packages-admin' { scenario_packages_admin(mut t) }
		'packages-isolated-launch' { scenario_packages_isolated_launch(mut t) }
		'packages-launch-data' { scenario_packages_launch_data(mut t) }
		'packages-state-schema' { scenario_packages_state_schema(mut t) }
		'packages-keygen' { scenario_package_keygen(mut t) }
		'packages-crash-staged', 'packages-crash-published', 'packages-crash-activated' {
			scenario_package_recovery(mut t)
		}
		'refresh-cut-fetched', 'refresh-cut-history', 'refresh-cut-catalog' {
			scenario_package_refresh_recovery(mut t)
		}
		'enrollment-cut-history', 'enrollment-cut-configuration' {
			scenario_package_enrollment_recovery(mut t)
		}
		'revocation-cut-reviewed', 'revocation-cut-configuration' {
			scenario_package_revocation_recovery(mut t)
		}
		'policy-cut-reviewed', 'policy-cut-configuration' {
			scenario_package_policy_recovery(mut t)
		}
		'elevation' { scenario_elevation(mut t) }
		'sudo' { scenario_sudo(mut t) }
		'unprivileged' { scenario_unprivileged(mut t) }
		'seat' { scenario_seat(mut t) }
		'sessions' { scenario_sessions(mut t) }
		'audit' { scenario_audit(mut t) }
		'keyring' { scenario_keyring(mut t) }
		else { t.check(false, 'the guest program has no scenario of this name') }
	}
	t.finish()
}
