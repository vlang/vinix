// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn main() {
	suite := hwhost.Suite{
		name:         'remote-screen-sharing'
		guest:        'tests/remote-screen-sharing/guest'
		guest_flags:  ['-enable-globals', '-manualfree']
		module_paths: ['.']
		scenarios:    [hwhost.Scenario{
			name:     'screen-sharing'
			about:    'same-account Unix peer credentials, local consent, clipboard, audio and framebuffer revocation'
			arches:   ['aarch64', 'x86_64']
			qemu: ['-audiodev', 'wav,id=shareaudio,path={state}/viewer.wav,out.frequency=48000']
			qemu_aarch64: ['-device', 'virtio-sound-device,audiodev=shareaudio,streams=1']
			qemu_x86_64: ['-device', 'intel-hda', '-device', 'hda-output,audiodev=shareaudio,mixer=off']
			sounds: [hwhost.Sound{ file: 'viewer.wav', levels: [7000], frames: 4000 }]
			required: ['HWTEST START screen-sharing', 'HWTEST STEP screen-sharing clipboard send canceled',
				'HWTEST STEP screen-sharing clipboard writes completed once',
				'HWTEST STEP screen-sharing audio played and revoked',
				'HWTEST PASS screen-sharing']
			ending:   .poweroff
			timeout:  60
		}]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
