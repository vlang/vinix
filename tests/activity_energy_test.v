// SPDX-License-Identifier: GPL-2.0-or-later
module main

fn test_activity_energy_preserves_signed_device_readings() {
	stats := activity_energy_parse('voltage_mv: 12480\ncurrent_ma: -875\npower_mw: -10920\n')
	assert stats.has_voltage && stats.has_current && stats.has_power
	assert stats.voltage_mv == 12480
	assert stats.current_ma == -875
	assert stats.power_mw == -10920
	zero := activity_energy_parse('power_mw: 0\n')
	assert zero.has_power
	assert zero.power_mw == 0
	assert !zero.has_voltage && !zero.has_current
}

fn test_activity_energy_missing_keys_are_unavailable_and_bad_numbers_are_rejected() {
	assert !activity_energy_parse('').has_power
	assert !activity_energy_parse('power_mw: -\n').has_power
	assert !activity_energy_parse('power_mw: 5x\n').has_power
	assert !activity_energy_parse('power_mw: 9223372036854775808\n').has_power
	assert !activity_energy_parse('power_mw: -9223372036854775809\n').has_power
	assert activity_energy_signed_field('power_mw: -9223372036854775808\n', 'power_mw') or { 0 } == i64(-9223372036854775807) - 1
	assert activity_energy_signed_field('power_mw: +875\n', 'power_mw') or { 0 } == 875
}

fn test_activity_energy_formats_milliunits_without_losing_small_negative_readings() {
	for reading, expected in {i64(0): '0.000', 1: '0.001', -1: '-0.001', 12080: '12.080', -875: '-0.875'} {
		text := activity_energy_milli_text(reading)
		assert text == expected
		unsafe { text.free() }
	}
}

fn test_activity_energy_requires_one_complete_package_power_value() {
	assert (activity_energy_package_mw('0\n') or { -1 }) == 0
	assert (activity_energy_package_mw('11925\n') or { -1 }) == 11925
	for data in ['', '\n', '-1\n', ' 11925\n', '11925', '11925 \n', '11925\n0\n',
		'9223372036854775808\n', '18446744073709551616\n'] {
		assert activity_energy_package_mw(data) == none
	}
}

fn test_activity_energy_displays_package_power_separately_from_battery_power() {
	mut energy := ActivityEnergy{
		stats: activity_energy_parse('power_mw: -10920\n')
		package_mw: i64(11925)
	}
	package := tr_fill('activity.energy.package_power', '11.925 W')
	battery := tr_fill('activity.energy.power', '-10.920')
	missing := tr_fill('activity.energy.package_power', tr('activity.resources.unavailable'))
	defer { unsafe { package.free(); battery.free(); missing.free() } }
	begin_frame_elements()
	tree := energy.build(480, activity_energy_min_height)
	assert tree.children.any(it.text == package)
	assert tree.children.any(it.text == battery)
	free_tree(tree)

	energy.package_mw = none
	begin_frame_elements()
	fallback := energy.build(480, activity_energy_min_height)
	assert fallback.children.any(it.text == missing)
	assert fallback.children.any(it.text == battery)
	free_tree(fallback)
}
