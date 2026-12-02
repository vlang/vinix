// SPDX-License-Identifier: GPL-2.0-or-later
module sessiondaemon

import desktop.sessioncore
import os

fn test_network_settings_lists_eth0_before_it_has_an_ipv4_address() {
	path := os.join_path(os.temp_dir(), 'vinix-network-settings-${os.getpid()}')
	defer { os.rm(path) or {} }
	os.write_file(path, 'Inter-| Receive | Transmit\n face |bytes packets\n    lo: 0 0\n  eth0: 0 0')!
	mut status := sessioncore.SettingsStatus{}
	settings_network_interfaces(mut status, path)
	assert status.count == 2
	assert status.lines[0].str() == 'lo'
	assert status.lines[1].str() == 'eth0'
}
