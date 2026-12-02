// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import hwhost
import os
import packageserver
import time

const desktop_path = '/usr/bin/vinix-desktop'
const system_desktop = '/usr/libexec/vinix-desktop-system'
const baseline_ready = 'HWTEST ACTIVITY LIVE BASELINE PASS'

fn stage_file(source string, destination string) ! {
	if os.exists(destination) || os.is_link(destination) { os.rm(destination)! }
	os.cp(source, destination)!
	os.chmod(destination, 0o755)!
}

fn publish_after_baseline(state string, app_store string) ! {
	deadline := time.sys_mono_now() + 150 * time.second
	for time.sys_mono_now() < deadline && !os.exists(state + '/boot-complete') {
		serial := os.read_file(state + '/boot/serial.log') or { '' }
		if serial.contains(baseline_ready) {
			os.rename(state + '/published-activity', app_store + '/vinix-activity')!
			os.rename(state + '/published-version', app_store + '/version')!
			return
		}
		time.sleep(100 * time.millisecond)
	}
	return error('the guest never reported its packaged Activity Monitor baseline')
}

fn run() ! {
	if os.args.len != 6 {
		return error('usage: run KERNEL DESKTOP_INITRAMFS PUBLISHED_ACTIVITY VERSION NEW_STATE_DIR')
	}
	kernel, archive, activity, version, state := os.abs_path(os.args[1]), os.abs_path(os.args[2]), os.abs_path(os.args[3]), os.abs_path(os.args[4]), os.abs_path(os.args[5])
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, 'aarch64', '')!
	os.mkdir(state, mode: 0o700)!
	stage := state + '/stage'
	os.mkdir(stage)!
	hwhost.run_tool(['tar', '-xf', archive, '-C', stage], {}, state + '/extract.log', 120)!
	for path in ['/sbin/init', desktop_path, '/bin/busybox', '/usr/bin/curl'] {
		if !os.is_executable(stage + path) { return error('desktop archive is missing ${path}') }
	}
	init := state + '/init'
	os.cp(stage + '/sbin/init', init)!
	os.rm(stage + '/sbin/init')!
	system_path := if os.is_executable(stage + system_desktop) {
		system_desktop
	} else {
		desktop_path
	}
	baseline_digest := sha256.hexhash(os.read_file(stage + desktop_path)!)
	desktop_digest := sha256.hexhash(os.read_file(stage + system_path)!)
	activity_digest := sha256.hexhash(os.read_file(activity)!)
	if activity_digest in [baseline_digest, desktop_digest]! {
		return error('supply a live build distinct from the packaged desktop')
	}
	version_text := os.read_file(version)!.trim_space()
	if version_text == '' { return error('published version is empty') }

	observer := hwhost.build_program(host, root + '/tests/activity-monitor/live-sync/guest',
		state + '/observer', 'verify-activity', [])!
	stage_file(observer, stage + '/usr/libexec/vinix-version-check')!
	stage_file(root + '/build-support/vinix-files-sync', stage + '/usr/bin/vinix-files-sync')!
	os.mkdir_all(stage + '/etc/vinix')!
	os.write_file(stage + '/etc/vinix/activity-sync-fixture',
		'${version_text}\n${activity_digest}\n${baseline_digest}\n${desktop_digest}\n')!

	package_source := state + '/source'
	app_store := package_source + '/build-aarch64-desktop-apps/activity-live'
	os.mkdir_all(app_store)!
	os.cp(activity, state + '/published-activity')!
	os.cp(version, state + '/published-version')!
	guard := packageserver.own_service()
	defer { guard.close() }
	mut server := packageserver.start(packageserver.Config{
		store:  state + '/packages.tar'
		port:   0
		source: package_source
	})!
	serving := spawn server.serve()
	defer {
		server.stop()
		serving.wait() or { eprintln(err) }
	}
	os.write_file(stage + '/etc/vinix/qemu-host-source-url', 'http://10.0.2.2:${server.port}\n')!
	hwhost.watch_interrupts()
	publishing := spawn publish_after_baseline(state, app_store)
	scenario := hwhost.Scenario{
		name:         'activity-live-sync'
		arches:       ['aarch64']
		cmdline:      'quiet vinix.ipv4=10.0.2.15/24,10.0.2.2'
		qemu_aarch64: ['-netdev', 'user,id=activitysync', '-device',
			'virtio-net-device,netdev=activitysync']
		required:     [baseline_ready, 'HWTEST PASS activity-live-sync ${activity_digest}']
		forbidden:    ['; restarting in one second']
		ending:       .poweroff
	}
	result := hwhost.run_scenario(host, scenario, hwhost.Run{
		kernel:        kernel
		guest:         init
		extras:        stage
		state:         state + '/boot'
		timeout:       160
		memory_mib:    2048
		keep:          true
		failures_only: true
	})
	os.write_file(state + '/boot-complete', '')!
	println(hwhost.report(host.arch, result))
	publishing.wait()!
	if !result.passed { return error('live Activity Monitor installation did not qualify') }
}

fn main() {
	run() or {
		eprintln(err.msg())
		exit(1)
	}
}
