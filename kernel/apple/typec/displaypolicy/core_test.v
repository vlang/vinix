// SPDX-License-Identifier: GPL-2.0-only
module displaypolicy

fn test_default_recovery_requires_display_evidence() {
	assert display_connected(plug_present, data_connected | displayport)
	assert display_connected(plug_present, data_connected | hpd_level | (1 << 16))
	assert !display_connected(plug_present, data_connected | (1 << 16))
	assert !display_connected(plug_present, data_connected | (1 << 23))
	assert !display_connected(0, data_connected | displayport)
	assert !display_connected(plug_present, displayport)
}

fn test_restart_arms_only_after_a_debounced_physical_unplug() {
	mut port := Port{}
	assert !port.observe(plug_present, 100, 500)
	assert !port.observe(plug_present, 2000, 500)
	assert !port.observe(0, 2100, 500)
	assert !port.observe(0, 2599, 500)
	assert !port.observe(plug_present, 2600, 500)
	assert !port.observe(0, 3000, 500)
	assert !port.observe(0, 3500, 500)
	assert port.observe(plug_present, 3600, 500)
}

fn test_panel_geometry_requires_the_native_air_mode() {
	assert air_panel(2560, 1600)
	assert !air_panel(5120, 2880)
	assert !air_panel(1024, 768)
	assert !air_panel(0, 0)
}
