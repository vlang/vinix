// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

const scenario_name = 'managed-dns-reboot'
const boot_options = 'vinix.disk=auto vinix.nameservers=192.0.2.'
const programs = [
	hwhost.Program{
		source: 'tools/accounts/admin.v'
		path:   'usr/bin/vinix-admin'
	},
	hwhost.Program{
		source: 'tools/accounts/auth.v'
		path:   'usr/bin/vinix-auth'
	},
	hwhost.Program{
		source: 'tools/accounts/account.v'
		path:   'usr/sbin/vinix-account'
	},
	hwhost.Program{
		source: 'tools/accounts/authd.v'
		path:   'usr/sbin/vinix-authd'
	},
	hwhost.Program{
		source: 'tools/accounts/system.v'
		path:   'usr/sbin/vinix-system'
	},
]

fn root_files() ![]hwhost.RootFile {
	checkout := os.dir(os.dir(os.dir(@FILE)))
	mut files := [
		hwhost.RootFile{
			// AArch64's plain USTAR boot uses this stable install ID.
			path: '.vinix-image-id'
			text: 'managed-dns-reboot-v1\n'
		},
		hwhost.RootFile{
			path: 'etc/passwd'
			text: 'root:x:0:0:root:/root:/sbin/init\n'
		},
		hwhost.RootFile{
			path: 'etc/group'
			text: 'root:x:0:\ntty:x:5:\n'
		},
		hwhost.RootFile{
			path: 'etc/vinix/auth.conf'
			text: 'scrypt_ln = 10\n'
		},
	]
	for action in ['network-dns-static', 'network-dns-dhcp'] {
		files << hwhost.RootFile{
			path: 'usr/share/vinix/actions/${action}'
			text: os.read_file(os.join_path(checkout, 'tools', 'accounts', 'actions', action))!
		}
	}
	return files
}

fn main() {
	files := root_files() or {
		eprintln(err)
		exit(2)
	}
	suite := hwhost.Suite{
		name:         scenario_name
		guest:        'tests/managed-dns-reboot/guest'
		guest_flags:  ['-enable-globals']
		module_paths: ['.', 'tools/accounts']
		programs:     programs
		files:        files
		directories:  ['run', 'home', 'var/log', 'root:700', 'tmp:1777']
		scenarios:    [
			hwhost.Scenario{
				name:         scenario_name
				about:        'reviewed DNS profile persistence across clean installed ext2 root boots'
				arches:       ['aarch64', 'x86_64']
				cmdline:      boot_options + '53'
				qemu_aarch64: ['-drive', 'if=none,id=system,format=raw,file={state}/installed.raw',
					'-device', 'virtio-blk-device,drive=system', '-netdev', 'user,id=dns', '-device',
					'virtio-net-device,netdev=dns']
				qemu_x86_64:  ['-drive', 'if=ide,format=raw,file={state}/installed.raw', '-nic',
					'user,model=e1000']
				disks:        [hwhost.Disk{
					name:     'installed.raw'
					size_mib: 4096
				}]
				reboots:      [
					hwhost.Reboot{
						own_cmdline: true
						cmdline:     boot_options + '54'
					},
					hwhost.Reboot{
						own_cmdline: true
						cmdline:     boot_options + '55'
					},
				]
				required:     ['HWTEST START ${scenario_name}',
					'HWTEST STEP static applied on installed ext2 root',
					'HWTEST STEP static survived fresh DHCP publication and DHCP was restored',
					'HWTEST STEP restored DHCP followed a fresh publication on reboot',
					'HWTEST PASS ${scenario_name}']
				ending:       .poweroff
				disk_bytes:   [hwhost.DiskBytes{
					disk:   'installed.raw'
					offset: 1080
					text:   'VJ'
				}]
				timeout:      180
			},
		]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
