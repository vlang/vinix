// SPDX-License-Identifier: GPL-2.0-or-later
module main

fn test_studio_entry_keeps_the_panel_and_recovery_entries() {
	config := 'timeout: 5

/Vinix
    protocol: limine
    kernel_path: boot():/boot/vinix
    module_path: $boot():/boot/initramfs.tar
    resolution: 1024x768x32
    cmdline: vinix.apple_dcp=1 vinix.apple_dcp_modeset=1 vinix.apple_gpu=1 vinix.apple_wifi=1 vinix.persist=PARTUUID=test vinix.display_hotplug=0 vinix.display_coldplug=off

/Vinix without Apple DCP
    cmdline: vinix.apple_dcp=0
'
	updated := studio_entry(config)!
	assert updated.starts_with(config)
	assert updated.all_after(studio_title + '\n') == '    protocol: limine
    kernel_path: boot():/boot/vinix
    module_path: $boot():/boot/initramfs.tar
    cmdline: vinix.apple_gpu=1 vinix.apple_wifi=1 vinix.persist=PARTUUID=test vinix.display=external vinix.display_hotplug=1 vinix.display_coldplug=reboot vinix.apple_dcp=0
'
	assert studio_entry(updated)! == updated
}

fn test_studio_entry_requires_a_single_panel_cmdline() {
	if result := studio_entry('/Other\n    cmdline: example\n') {
		assert false, result
	}
	if result := studio_entry('/Vinix\n    cmdline: one\n    cmdline: two\n') {
		assert false, result
	}
}
