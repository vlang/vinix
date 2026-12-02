// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import desktop.releasenotice
import os
import sessioncore

fn qualify_update_status(mut t Test) ! {
	installed_path := '/etc/vinix-release'
	cache_path := '/run/vinix-latest-release'
	no_releases := '{"version":1,"installed":null,"cached_latest":null,"comparison":"unknown"}\n'
	db := t.make_accounts()
	ordinary := must_user(db, 'sam')
	machine := [admin_program, 'updates', 'status-json']
	human := [admin_program, 'updates', 'status']
	help := run([admin_program, 'help', 'updates'], '', db, ordinary)
	invalid := run([...machine, '--system'], '', db, ordinary)
	t.check(help.status == 0 && '  updates status-json' in help.output.split_into_lines()
		&& invalid.status == 2, 'release status JSON has a fixed discoverable invocation')

	missing := run(machine, '', db, ordinary)
	t.check(missing.status == 0 && missing.output == no_releases,
		'development boot with an empty cache reports unknown')
	os.write_file(installed_path, 'iso-2026-12-01-2\n')!
	os.write_file(cache_path, 'iso-2026-12-01-10\n')!
	os.chmod(installed_path, 0o644)!
	os.chmod(cache_path, 0o644)!
	expected := '{"version":1,"installed":{"tag":"iso-2026-12-01-2","channel":"stable"},"cached_latest":{"tag":"iso-2026-12-01-10","channel":"stable"},"comparison":"cached_newer"}\n'
	root := run(machine, '', none, none)
	user := run(machine, '', db, ordinary)
	legacy := run(human, '', db, ordinary)
	t.check(root.status == 0 && user.status == 0 && root.output == expected && user.output == expected
		&& legacy.status == 0 && legacy.output == 'Installed image: iso-2026-12-01-2\nCached release check: iso-2026-12-01-10\n',
		'root and an ordinary account compare the same-day release numerically')

	other := must_user(db, 'alex')
	sessioncore.make_runtime_directory(ordinary)!
	sessioncore.make_runtime_directory(other)!
	claim_notice := ['/sbin/init', 'probe', 'release-notice']
	first_notice := run(claim_notice, '', db, ordinary)
	reloaded := run(claim_notice, '', db, ordinary)
	other_notice := run(claim_notice, '', db, other)
	marker := '/run/user/${ordinary.uid}/vinix-session.${ordinary.uid}/release-notice'
	boot_id := diagnosticlog.current_boot_id()!
	t.check(first_notice.status == 0 && first_notice.output == 'claimed\n'
		&& reloaded.status == 0 && reloaded.output == 'already claimed\n',
		'an ordinary desktop claims the notice once across reloads in the current boot')
	t.check(other_notice.status == 0 && other_notice.output == 'claimed\n'
		&& owner_of(marker) == int(ordinary.uid) && mode_of(marker) == 0o600
		&& os.read_file(marker)! == boot_id
		&& run(['/sbin/init', 'probe', 'read', marker], '', db, other).status != 0,
		'another account can claim its own notice and cannot read the private marker')
	after_notice := run(machine, '', db, ordinary)
	t.check(after_notice.status == 0 && after_notice.output == expected
		&& os.read_file(cache_path)! == 'iso-2026-12-01-10\n',
		'administrators can read the same cache after a desktop claims the notice')

	os.chmod(cache_path, 0o600)!
	private := run(machine, '', db, ordinary)
	installed_only := '{"version":1,"installed":{"tag":"iso-2026-12-01-2","channel":"stable"},"cached_latest":null,"comparison":"unknown"}\n'
	t.check(private.status == 0 && private.output == installed_only,
		'ordinary release status follows file read permissions')
	os.chmod(cache_path, 0o644)!
	os.write_file(cache_path, 'iso-preview-2026-12-02\n')!
	cross_channel := run(machine, '', db, ordinary)
	t.check(cross_channel.status == 0
		&& cross_channel.output == '{"version":1,"installed":{"tag":"iso-2026-12-01-2","channel":"stable"},"cached_latest":{"tag":"iso-preview-2026-12-02","channel":"preview"},"comparison":"different_channel"}\n',
		'preview cache does not become an applicable stable update')
	os.write_file(cache_path, 'iso-2026-02-29\n')!
	bad_date := run(machine, '', db, ordinary)
	os.write_file(cache_path, 'iso-2026-12-01\n' + 'x'.repeat(255))!
	oversized := run(machine, '', db, ordinary)
	t.check(bad_date.status == 0 && oversized.status == 0
		&& bad_date.output == installed_only && oversized.output == installed_only,
		'invalid dates and oversized cache files are unavailable')
}

fn probe_release_notice() int {
	claimed := releasenotice.claim_current_boot() or {
		eprintln(err.msg())
		return 1
	}
	println(if claimed { 'claimed' } else { 'already claimed' })
	return 0
}

fn scenario_update_status(mut t Test) {
	qualify_update_status(mut t) or { t.check(false, err.msg()) }
}
