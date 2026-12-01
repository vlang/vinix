// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn run() ! {
	if os.args.len != 4 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('usage: run aarch64|x86_64 KERNEL NEW_STATE_DIR')
	}
	root := hwhost.find_root(@FILE)!
	arch := os.args[1]
	host := hwhost.find_host(root, arch, '')!
	kernel, state := os.abs_path(os.args[2]), os.abs_path(os.args[3])
	os.mkdir(state, mode: 0o700)!
	stage := state + '/stage'
	for path in ['etc', 'home', 'run', 'usr/bin', 'usr/sbin', 'usr/share/vinix/actions', 'var/log'] {
		os.mkdir_all(stage + '/' + path)!
	}
	for name in ['passwd', 'group', 'shadow'] {
		os.cp(root + '/tools/accounts/defaults/' + name, stage + '/etc/' + name)!
	}
	os.chmod(stage + '/etc/shadow', 0o600)!
	for action in ['storage-map-apply', 'storage-grow-apply', 'storage-remove-apply'] {
		os.cp(root + '/tools/accounts/actions/' + action, stage + '/usr/share/vinix/actions/' + action)!
	}
	for name in ['account', 'auth', 'authd', 'admin'] {
		binary := hwhost.build_program_with_flags(host, root + '/tools/accounts/${name}.v', state + '/guest',
			'vinix-${name}', ['.', 'tools/accounts'], ['-manualfree', '-enable-globals'])!
		directory := if name in ['admin', 'auth'] { 'bin' } else { 'sbin' }
		os.cp(binary, stage + '/usr/${directory}/vinix-${name}')!
	}
	hwhost.run_tool([root + '/build-support/run-v-tool.sh',
		root + '/build-support/native-compat-tools/main.v', 'volume-stage', '--arch', arch, '--staging',
		stage], {}, state + '/stage.log', 120)!
	guest := hwhost.build_program(host, os.dir(@FILE) + '/guest', state + '/guest', 'init', [])!
	mut mbr := []u8{len: 512}
	mbr[440] = 0x78
	mbr[441] = 0x56
	mbr[442] = 0x34
	mbr[443] = 0x12
	mbr[510] = 0x55
	mbr[511] = 0xaa
	device := if arch == 'aarch64' {
		'virtio-blk-device,drive=map'
	} else {
		'ide-hd,drive=map,bus=ide.0'
	}
	outcome := hwhost.run_scenario(host, hwhost.Scenario{
		name:      'managed-map'
		about:     'Reviewed logical block mapping through the administrator CLI'
		arches:    [arch]
		qemu:      ['-drive', 'file={state}/map.raw,if=none,format=raw,id=map', '-device', device]
		disks:     [hwhost.Disk{ name: 'map.raw', size_mib: 8, header: mbr.bytestr(), untouched: true }]
		required:  ['HWTEST START managed-map', 'HWTEST PASS managed-map']
		forbidden: ['HWTEST FAIL managed-map']
		ending:    .running
	}, hwhost.Run{ kernel: kernel, guest: guest, extras: stage, state: state + '/boot', timeout: 100 })
	if !outcome.passed { return error('${outcome.reason}\n${outcome.tail.join('\n')}') }
	println('HWTEST PASS managed-map (${arch}). Evidence in ${outcome.state}')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
