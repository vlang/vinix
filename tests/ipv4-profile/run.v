// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

const network = 'user,net=10.0.2.0/24,host=10.0.2.18,dns=10.0.2.3,dhcpstart=10.0.2.20,tftp={state}/tftp'
const static_option = 'vinix.ipv4=10.0.2.6/28,10.0.2.3'

fn scenario(name string, options string, marker string) hwhost.Scenario {
	// Restricted slirp intentionally omits the DHCP router option.
	backend := if name == 'default-dhcp' { network } else { network + ',restrict=on' }
	mut required := ['HWTEST START ${name}', 'HWTEST LOG ${marker}', 'HWTEST PASS ${name}']
	if name == 'static' { required << 'HWTEST RTNETLINK LIVE PROFILE PASS' }
	return hwhost.Scenario{
		name:         name
		about:        'boot and exercise the ${name} IPv4 profile in a QEMU user network'
		arches:       ['aarch64', 'x86_64']
		cmdline:      options
		qemu_aarch64: ['-netdev', backend + ',id=ipv4', '-device', 'virtio-net-device,netdev=ipv4']
		qemu_x86_64:  ['-nic', backend + ',model=e1000']
		files:        [hwhost.StateFile{ path: 'tftp/ipv4-probe', text: 'ipv4-profile-okay' }]
		required:     required
		forbidden:    if name == 'default-dhcp' { []string{} } else { ['DHCP requested'] }
		ending:       .poweroff
		timeout:      60
	}
}

fn main() {
	suite := hwhost.Suite{
		name:      'ipv4-profile'
		guest:     'tests/ipv4-profile/guest'
		files:     [hwhost.RootFile{
			path: 'etc/resolv.conf'
			text: '# Vinix static resolver v1\nnameserver 192.0.2.53\noptions attempts:2 timeout:2\n'
		}]
		scenarios: [
			scenario('static', static_option, 'net: static IPv4 10.0.2.6'),
			scenario('default-dhcp', '', 'net: DHCP lease 10.0.2.20'),
			scenario('duplicate', static_option + ' vinix.ipv4=dhcp',
				'net: rejected invalid or duplicate vinix.ipv4 option'),
		]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
