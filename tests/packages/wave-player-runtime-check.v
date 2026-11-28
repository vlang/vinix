// SPDX-License-Identifier: GPL-2.0-or-later
module main

import audiotest
import encoding.binary
import hwhost
import json2
import math
import os
import plainiso
import time
import tools.packages.pkgcore

const scenario_name = 'packages-wave-player'

fn wave_document() []u8 {
	// One audible second between periods of real silence. QEMU may emit no
	// samples while the sound device is closed.
	mut bytes := []u8{len: 44 + (60_000 + 48_000 + 60_000) * 4}
	copy(mut bytes[..4], 'RIFF'.bytes())
	copy(mut bytes[8..16], 'WAVEfmt '.bytes())
	copy(mut bytes[36..40], 'data'.bytes())
	binary.little_endian_put_u32(mut bytes[4..8], u32(bytes.len - 8))
	binary.little_endian_put_u32(mut bytes[16..20], 16)
	binary.little_endian_put_u16(mut bytes[20..22], 1)
	binary.little_endian_put_u16(mut bytes[22..24], 2)
	binary.little_endian_put_u32(mut bytes[24..28], 48_000)
	binary.little_endian_put_u32(mut bytes[28..32], 192_000)
	binary.little_endian_put_u16(mut bytes[32..34], 4)
	binary.little_endian_put_u16(mut bytes[34..36], 16)
	binary.little_endian_put_u32(mut bytes[40..44], u32(bytes.len - 44))
	for frame in 0 .. 48_000 {
		value := u16(i16(math.sin(2 * math.pi * 660 * f64(frame) / 48_000) * 12_000))
		at := 44 + (60_000 + frame) * 4
		binary.little_endian_put_u16(mut bytes[at..at + 2], value)
		binary.little_endian_put_u16(mut bytes[at + 2..at + 4], value)
	}
	return bytes
}

fn suite(root string, publisher string, arch string, sandbox string, key string) !hwhost.Suite {
	config := pkgcore.Config{
		architecture: arch
		launch_user: 'sam'
		repositories: [pkgcore.Repository{id: 'wave-fixture', url: 'file:///usr/share/wave-publisher', public_key: key}]
		policy: pkgcore.Policy{offline: true, reserve_bytes: 0}
	}
	mut entries := [
		hwhost.RootFile{path: 'etc/passwd', text: 'root:x:0:0:root:/root:/bin/sh\n'},
		hwhost.RootFile{path: 'etc/group', text: 'root:x:0:\ntty:x:5:\n'},
		hwhost.RootFile{path: 'etc/vinix/auth.conf', text: 'scrypt_ln = 10\n'},
		hwhost.RootFile{path: 'etc/vinix-packages/config.json', text: json2.encode(config)},
	]
	for name in ['index.json', 'index.sig'] {
		entries << hwhost.RootFile{path: 'usr/share/wave-publisher/' + name, text: os.read_file(publisher + '/' + name)!}
	}
	for name in os.ls(root + '/tools/accounts/actions')! {
		entries << hwhost.RootFile{path: 'usr/share/vinix/actions/' + name, text: os.read_file(root + '/tools/accounts/actions/' + name)!}
	}
	return hwhost.Suite{
		guest: 'tests/packages/audio-portal-guest'
		module_paths: ['.', 'tools/accounts', 'tools/security-events', 'tools/keyring']
		programs: [
			hwhost.Program{source: 'tools/packages/main.v', path: 'usr/bin/vinix-package', flags: ['-prod']},
			hwhost.Program{source: 'tools/accounts/account.v', path: 'usr/sbin/vinix-account', flags: ['-prod']},
			hwhost.Program{source: 'tools/accounts/session.v', path: 'usr/sbin/vinix-session', flags: ['-prod', '-enable-globals']},
			hwhost.Program{source: 'tools/accounts/authd.v', path: 'usr/sbin/vinix-authd', flags: ['-prod']},
		]
		binaries: [hwhost.RootBinary{source: sandbox, path: 'usr/bin/vinix-sandbox'}]
		files: entries
		directories: ['run', 'home', 'var/log', 'tmp:1777', 'usr/share/wave-fixture']
	}
}

fn check() ! {
	options := hwhost.parse_options(os.args[1..])!
	if options.help {
		println('VINIX_WAVE_WORKSPACE=DIR VINIX_WAVE_SANDBOX=ELF wave-player-runtime-check --arch ARCH --kernel ELF --state-dir NEW')
		return
	}
	workspace := os.getenv('VINIX_WAVE_WORKSPACE')
	sandbox := os.getenv('VINIX_WAVE_SANDBOX')
	if !os.is_dir(workspace) || !os.is_file(sandbox) || !os.is_file(options.kernel)
		|| !os.is_abs_path(options.state_dir) || options.arch == '' {
		return error('supply the built Wave Player workspace, target sandbox, kernel and a new absolute state directory')
	}
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, options.arch, options.qemu)!
	work := options.state_dir
	os.mkdir(work)!
	publisher := work + '/publisher'
	os.cp_all(workspace, publisher, false)!
	seed := work + '/fixture-key'
	key := pkgcore.keygen(seed)!
	defer { os.rm(seed) or {} }
	pkgcore.publish(publisher, 'wave-fixture', seed, 1, time.now().unix() + 86400)!
	fixture := suite(root, publisher, options.arch, sandbox, key)!
	extras := hwhost.build_extras(host, fixture, work + '/tools')!
	os.cp_all(publisher + '/objects', extras + '/usr/share/wave-publisher/objects', false)!
	os.write_file_array(extras + '/usr/share/wave-fixture/document.wav', wave_document())!
	guest := hwhost.build_program_with_flags(host, root + '/' + fixture.guest, work + '/guest', 'init', fixture.module_paths, ['-prod'])!
	runtime := if options.arch == 'x86_64' { hwhost.Host{...host, root: plainiso.prepare(root, work)!} } else { host }
	boot := work + '/boot'
	result := hwhost.run_scenario(runtime, hwhost.Scenario{
		name: scenario_name
		arches: [options.arch]
		ending: .poweroff
		required: ['WAVE PLAYER ungranted document refused PASS', 'WAVE PLAYER signed launch and endpoint cleanup PASS', 'HWTEST PASS ' + scenario_name]
		forbidden: ['HWTEST FAIL', 'AUDIO LOGIN FAIL', 'Kernel panic']
		actions: [
			hwhost.Action{after: 'HWTEST START ' + scenario_name,
				qmp: r'{"execute":"human-monitor-command","arguments":{"command-line":"wavcapture \"{state}/sound.wav\" pcm 48000 16 2"}}', answer_lacks: 'Failed to'},
			hwhost.Action{after: 'HWTEST PASS ' + scenario_name,
				qmp: '{"execute":"human-monitor-command","arguments":{"command-line":"stopcapture 0"}}'},
		]
		qemu: ['-nic', 'none', '-audiodev', 'none,id=pcm,out.frequency=48000,out.channels=2,out.format=s16']
		qemu_aarch64: ['-device', 'virtio-sound-device,audiodev=pcm,streams=1']
		qemu_x86_64: ['-device', 'intel-hda', '-device', 'hda-output,audiodev=pcm,mixer=off']
	}, hwhost.Run{kernel: options.kernel, guest: guest, extras: extras, state: boot, timeout: options.timeout,
		memory_mib: 1024, keep: true})
	os.write_file(work + '/result.json', json2.encode(result) + '\n')!
	if !result.passed || result.interrupted { return error(result.reason) }
	recording := audiotest.read(boot + '/sound.wav')!
	regions := recording.check_sequence([audiotest.Tone{frequency: 660}])!
	os.write_file(work + '/waveform.json', json2.encode(regions) + '\n')!
	println('SIGNED WAVE PLAYER ${options.arch} stereo waveform PASS (${result.seconds}s)')
}

fn main() {
	if plainiso.requested() { plainiso.build() or { eprintln(err); exit(1) }; return }
	check() or { eprintln(err); exit(1) }
}
