// SPDX-License-Identifier: GPL-2.0-or-later
module main

const sample_boot = '00112233-4455-4677-8899-aabbccddeeff'

fn test_boot_inventory_only_accepts_one_journal_scope() {
	for args in [['--system', '--session'], ['--session', '--session'], ['--current-boot'],
		['--boot-id', sample_boot], ['--kind', 'boot_started'], ['']] {
		list_boots(args) or {
			assert err.msg() == 'usage: vinix-diagnostics boots [--system|--session]'
			continue
		}
		assert false, 'accepted unsupported boot inventory options ${args}'
	}
}

fn test_explicit_boot_requires_the_canonical_kernel_uuid_format() {
	for value in ['', sample_boot.to_upper(), sample_boot.replace('-', ''), '00112233-4455-1677-8899-aabbccddeeff',
		'00112233-4455-4677-0899-aabbccddeeff', '../boot', '${sample_boot}\n'] {
		view_journal(['show', '--boot-id', value]) or {
			assert err.msg().contains('canonical lowercase boot UUID')
			continue
		}
		assert false, 'accepted invalid boot UUID ${value}'
	}
}

fn test_explicit_boot_accepts_one_selector_in_retained_journal_commands() {
	for args in [['show', '--boot-id'], ['show', '--current-boot', '--boot-id', sample_boot],
		['export', '--boot-id', sample_boot, '--current-boot'],
		['export', '--boot-id', sample_boot, '--boot-id', sample_boot],
		['follow', '1', '--boot-id', sample_boot]] {
		view_journal(args) or {
			assert err.msg().starts_with('usage: vinix-diagnostics ')
			continue
		}
		assert false, 'accepted invalid boot selection ${args}'
	}
}

fn test_include_retained_is_a_single_follow_option() {
	for args in [['show', '--include-retained'], ['export', '--include-retained'],
		['tail', '4', '--include-retained'],
		['follow', '1', '--include-retained', '--include-retained']] {
		view_journal(args) or {
			assert err.msg().starts_with('usage: vinix-diagnostics ')
			continue
		}
		assert false, 'accepted invalid replay option ${args}'
	}
}

fn test_tail_count_is_bounded_before_journal_access() {
	if _ := view_journal(['tail']) {
		assert false, 'accepted missing tail count'
	} else {
		assert err.msg().starts_with('usage: vinix-diagnostics tail N ')
	}
	for value in ['0', '257', '-1', '1.5', '999999999999999999999', '', '+1'] {
		view_journal(['tail', value]) or {
			assert err.msg() == 'diagnostics tail count must be 1 to 256'
			continue
		}
		assert false, 'accepted invalid tail count ${value}'
	}
	view_journal(['tail', '256', '--uptime-from-ms', '0']) or {
		assert err.msg() == 'diagnostics uptime bounds require --current-boot or --boot-id'
		return
	}
	assert false, 'accepted unscoped tail uptime bounds'
}
