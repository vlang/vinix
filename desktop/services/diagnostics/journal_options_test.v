// SPDX-License-Identifier: GPL-2.0-or-later
module main

const sample_boot = '00112233-4455-4677-8899-aabbccddeeff'

fn test_boot_inventory_rejects_duplicate_and_unsupported_options() {
	for args in [['boots', '--system', '--session'], ['boots', '--session', '--session'],
		['boots', '--current-boot'], ['boots', '--boot-id', sample_boot],
		['boots', '--uptime-from-ms', '0'], ['boots', '--uptime-to-ms', '0'],
		['boots', '--include-retained'], ['boots', '--kind'],
		['boots', '--kind', 'boot_started', '--kind', 'desktop_ready'], ['boots', '--component'],
		['boots', '--component', 'init', '--component', 'desktop'], ['boots', '']] {
		view_journal(args) or {
			assert err.msg() == 'usage: vinix-diagnostics boots [--system|--session] [--kind KIND] [--component NAME]'
			continue
		}
		assert false, 'accepted unsupported boot inventory options ${args}'
	}
}

fn test_boot_inventory_validates_kind_and_component_filters() {
	if _ := view_journal(['boots', '--kind', '*']) {
		assert false
	} else {
		assert err.msg() == 'unknown diagnostics event kind. Run vinix-diagnostics kinds.'
	}
	if _ := view_journal(['boots', '--component', 'private/file']) {
		assert false
	} else {
		assert err.msg() == 'invalid diagnostics component filter'
	}
}

fn test_export_component_uses_the_shared_filter_syntax() {
	assert help.contains('vinix-diagnostics export ${retained_options}${component_option}${uptime_options}${export_last_option}')
	for args in [['export', '--component'], ['export', '--component', 'desktop', '--component', 'init']] {
		view_journal(args) or {
			assert err.msg() == 'usage: vinix-diagnostics export ${retained_options}${component_option}${uptime_options}${export_last_option}'
			continue
		}
		assert false, 'accepted invalid component selection ${args}'
	}
	for name in ['', '../private', 'private service'] {
		view_journal(['export', '--component', name]) or {
			assert err.msg() == 'invalid diagnostics component filter'
			continue
		}
		assert false, 'accepted invalid component name ${name}'
	}
}

fn test_export_last_is_a_single_bounded_option() {
	for args in [['export', '--last'], ['export', '--last', '1', '--last', '2'],
		['show', '--last', '1'], ['tail', '2', '--last', '1'], ['boots', '--last', '1'],
		['follow', '1', '--last', '1']] {
		view_journal(args) or {
			assert err.msg().starts_with('usage: vinix-diagnostics ')
			continue
		}
		assert false, 'accepted invalid recent export options ${args}'
	}
	for value in ['0', '257', '-1', '1.5', '', '+1', '999999999999999999999'] {
		view_journal(['export', '--last', value]) or {
			assert err.msg() == 'diagnostics export --last count must be 1 to 256'
			continue
		}
		assert false, 'accepted invalid recent export count ${value}'
	}
	view_journal(['export', '--last', '256', '--uptime-from-ms', '0']) or {
		assert err.msg() == 'diagnostics uptime bounds require --current-boot or --boot-id'
		return
	}
	assert false, 'accepted unscoped recent export uptime bounds'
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
