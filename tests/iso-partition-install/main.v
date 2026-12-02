// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os
import strconv
import time

const disk_bytes = i64(6) << 30
const sector = i64(512)
const other_start = i64(2048)
const boot_start = other_start + (8 << 20) / sector
const system_start = boot_start + (64 << 20) / sector
const wrote = 'VINIX REBOOT PERSISTENCE: WROTE MARKER, REBOOTING'
const passed = 'VINIX REBOOT PERSISTENCE: PASS'
const dev_marker = 'VINIX INSTALLED DEVELOPMENT:'
const desktop_painted = dev_marker + ' DESKTOP PAINTED'

enum Development {
	none
	ordinary
	kernel
	desktop
	desktop_seat
}

fn main() {
	if os.args.len == 6 && os.args[1] == '--verify-development-disk' && os.args[2] in ['amd64', 'arm64'] {
		state := os.abs_path(os.args[5])
		verify_development_disk(os.args[2], os.real_path(os.args[3]), os.real_path(os.args[4]), state) or {
			eprintln(err)
			exit(1)
		}
		return
	}
	mode := if os.args.len == 6 {
		match os.args[5] {
			'--development' { Development.ordinary }
			'--kernel-development' { Development.kernel }
			'--desktop-development' { if os.args[1] == 'arm64' { Development.desktop } else { Development.none } }
			'--desktop-seat' { if os.args[1] == 'arm64' { Development.desktop_seat } else { Development.none } }
			else { Development.none }
		}
	} else { Development.none }
	if (os.args.len !in [5, 7] && mode == .none) || os.args[1] !in ['amd64', 'arm64'] {
		eprintln('usage: run amd64|arm64 FIXTURE_ISO QMP_CLIENT NEW_STATE_DIR [--development | --kernel-development | --desktop-development | --desktop-seat | BTRFS_VOLUME SHARED_BTRFS_VOLUME]')
		eprintln('       run --verify-development-disk amd64|arm64 DISPOSABLE_DISK QMP_CLIENT NEW_STATE_DIR')
		exit(2)
	}
	volumes := if os.args.len == 7 { os.args[5..].map(os.real_path(it)) } else { []string{} }
	check(os.args[1], os.real_path(os.args[2]), os.real_path(os.args[3]), os.abs_path(os.args[4]), volumes, mode) or {
		eprintln(err)
		exit(1)
	}
}

fn verify_development_disk(arch string, disk string, qmp string, state string) ! {
	if !os.is_file(disk) || os.file_size(disk) != u64(disk_bytes) {
		return error('expected the disposable 6 GiB development disk')
	}
	os.mkdir(state)!
	boot(arch, '', qmp, state, disk, 'disk-verify', dev_marker + ' PASS', false)!
	require_development_mount(state, 'disk-verify')!
}

fn require_development_mount(state string, name string) ! {
	if !os.read_file(os.join_path(state, '${name}.log'))!.contains(dev_marker + ' MOUNT /dev/root / ext2 ') {
		return error('no installed root mount reported in ${name}')
	}
}

fn run(argv []string) ! {
	result := os.exec_opt(argv)!
	if result.exit_code != 0 { return error(result.output) }
}

fn read_at(path string, at i64, len int) ![]u8 {
	mut file := os.open(path)!
	defer { file.close() }
	data := file.read_bytes_at(len, u64(at))
	if data.len != len { return error('short read from ${path}') }
	return data
}

fn write_at(path string, at i64, value string) ! {
	mut file := os.open_file(path, 'r+')!
	defer { file.close() }
	file.seek(at, .start)!
	file.write_string(value)!
}

fn check(arch string, iso string, qmp string, state string, volumes []string, mode Development) ! {
	os.mkdir(state)!
	disk := os.join_path(state, 'target.img')
	use_btrfs := volumes.len != 0
	partition_name := if use_btrfs { 'Vinix Btrfs' } else { 'Vinix System' }
	run(['truncate', '-s', disk_bytes.str(), disk])!
	run(['sgdisk', '--clear', '--new=1:${other_start}:${boot_start - 1}', '--typecode=1:8300',
		'--change-name=1:Other system', '--new=4:${boot_start}:${system_start - 1}', '--typecode=4:EF00',
		'--change-name=4:Vinix Boot', '--new=8:${system_start}:0', '--typecode=8:8300',
		'--change-name=8:${partition_name}', disk])!
	write_at(disk, other_start * sector + 4096, 'unrelated partition data')!
	primary := read_at(disk, 0, int(34 * sector))!
	backup := read_at(disk, disk_bytes - 33 * sector, int(33 * sector))!
	other := read_at(disk, other_start * sector, 8 << 20)!
	if use_btrfs {
		check_btrfs_install(arch, iso, qmp, state, disk, volumes)!
	} else {
		development := mode != .none
		occupied := system_start * sector + (128 << 20)
		occupied_data := 'unrelated data in the proposed system partition'
		write_at(disk, occupied, occupied_data)!
		boot(arch, iso, qmp, state, disk, 'refused',
			if development { dev_marker + ' REFUSED LIVE ROOT' } else { wrote }, false)!
		if read_at(disk, boot_start * sector, 64 << 20)!.any(it != 0)
			|| read_at(disk, system_start * sector, 1024)!.any(it != 0)
			|| read_at(disk, occupied, occupied_data.len)!.bytestr() != occupied_data {
			return error('the installer wrote to an occupied target')
		}
		write_at(disk, occupied, '\x00'.repeat(occupied_data.len))!
		boot(arch, iso, qmp, state, disk, 'installed',
			if development { dev_marker + ' INSTALLED ROOT' } else { wrote }, false)!
		if development {
			build := match mode {
				.desktop, .desktop_seat { 'disk-desktop-build' }
				.kernel { 'disk-kernel-build' }
				else { 'disk-build' }
			}
			verify := if mode == .desktop_seat { 'disk-desktop-seat' } else { 'disk-verify' }
			boot(arch, '', qmp, state, disk, build, dev_marker + ' BUILT', false)!
			boot(arch, '', qmp, state, disk, verify, dev_marker + ' PASS', false)!
			for name in [build, verify] { require_development_mount(state, name)! }
		} else {
			boot(arch, '', qmp, state, disk, 'disk-only', passed, false)!
		}
	}
	if primary != read_at(disk, 0, primary.len)!
		|| backup != read_at(disk, disk_bytes - 33 * sector, backup.len)!
		|| other != read_at(disk, other_start * sector, other.len)! {
		return error('the installer changed GPT bytes or an unrelated partition')
	}
	if read_at(disk, system_start * sector, 1024)!.any(it != 0) {
		return error('the installer left a pending marker on the completed system')
	}
	println('${arch}: refused an unsafe target, preserved both GPT copies and other data, and booted from the installed disk')
}

fn copy_volume(volume string, disk string) ! {
	if os.file_size(volume) > u64(disk_bytes - (system_start + 33) * sector)
		|| os.file_size(volume) < (u64(4) << 30) {
		return error('expected a Btrfs filesystem image that fits the prepared partition')
	}
	// Recreate the system partition as a hole so sparse copies do not leave
	// data behind from the previous fixture.
	backup_offset := disk_bytes - 33 * sector
	backup := read_at(disk, backup_offset, int(33 * sector))!
	run(['truncate', '-s', (system_start * sector).str(), disk])!
	run(['dd', 'if=${volume}', 'of=${disk}', 'bs=1048576',
		'seek=${system_start * sector / 1048576}', 'conv=notrunc,sparse'])!
	write_at(disk, backup_offset, backup.bytestr())!
}

fn check_btrfs_install(arch string, iso string, qmp string, state string, disk string, volumes []string) ! {
	copy_volume(volumes[1], disk)!
	boot(arch, iso, qmp, state, disk, 'refused', wrote, true)!
	refused := os.read_file(os.join_path(state, 'refused.log'))!
	if !refused.contains('VINIX BTRFS: LIVE ROOT') || !refused.contains('VINIX BTRFS: PASS')
		|| read_at(disk, boot_start * sector, 64 << 20)!.any(it != 0) {
		return error('installer failed to refuse the shared Btrfs image')
	}
	copy_volume(volumes[0], disk)!
	boot(arch, iso, qmp, state, disk, 'installed', wrote, true)!
	require_installed_btrfs(state, 'installed')!
	boot(arch, '', qmp, state, disk, 'disk-only', passed, true)!
	require_installed_btrfs(state, 'disk-only')!
}

fn require_installed_btrfs(state string, name string) ! {
	log := os.read_file(os.join_path(state, '${name}.log'))!
	if !log.contains('VINIX BTRFS: INSTALLED ROOT') || !log.contains('VINIX BTRFS: PASS') {
		return error('Btrfs installation or read-only mount checks failed in ${name}')
	}
}

fn development_boot_timeout() !time.Duration {
	raw := os.getenv_opt('VINIX_PARTITION_DEVELOPMENT_TIMEOUT') or { return 900 * time.second }
	seconds := strconv.parse_uint(raw, 10, 64)!
	if seconds == 0 || seconds > u64(max_i64) / u64(time.second) {
		return error('VINIX_PARTITION_DEVELOPMENT_TIMEOUT must be a positive duration in seconds')
	}
	return time.Duration(seconds * u64(time.second))
}

fn capture_desktop(qmp string, socket string, image string) ! {
	run([qmp, 'qmp', socket, '{"execute":"screendump","arguments":{"filename":${json2.encode(image)}}}'])!
	pixels := os.read_bytes(image)!
	header := 'P6\n1024 768\n255\n'
	if pixels.len != header.len + 1024 * 768 * 3 || pixels[..header.len].bytestr() != header {
		return error('invalid framebuffer readback in ${image}')
	}
	for i := header.len + 3; i < pixels.len; i += 3 {
		if pixels[i] != pixels[header.len] || pixels[i + 1] != pixels[header.len + 1]
			|| pixels[i + 2] != pixels[header.len + 2] { return }
	}
	return error('installed desktop framebuffer contains one color')
}

fn boot(arch string, iso string, qmp string, state string, disk string, name string, expected string, use_btrfs bool) ! {
	arm := arch == 'arm64'
	qemu := os.find_abs_path_of_executable(if arm {
		'qemu-system-aarch64'
	} else {
		'qemu-system-x86_64'
	})!
	share := os.getenv_opt('VINIX_QEMU_FIRMWARE_DIR') or { os.join_path(os.dir(os.dir(qemu)), 'share', 'qemu') }
	firmware := os.join_path(share, if arm { 'edk2-aarch64-code.fd' } else { 'edk2-x86_64-code.fd' })
	log := os.join_path(state, '${name}.log')
	socket := os.join_path(state, 'qmp.sock')
	development := name in ['disk-build', 'disk-kernel-build', 'disk-verify', 'disk-desktop-build', 'disk-desktop-seat']
	memory := if name in ['disk-kernel-build', 'disk-desktop-build'] { '8192' } else if development { '4096' } else { '2048' }
	mut argv := ['-m', memory, '-smp', '2', '-display', 'none', '-serial', 'file:${log}',
		'-no-reboot', '-nic', 'none']
	if iso != '' || name == 'disk-desktop-seat' {
		os.rm(socket) or {}
		argv << ['-qmp', 'unix:${socket},server=on,wait=off']
	}
	if arm {
		argv << ['-machine', 'virt,gic-version=3', '-bios', firmware, '-device', 'ramfb', '-device',
			'qemu-xhci', '-device', 'usb-kbd', '-drive', 'if=none,id=target,format=raw,file=${disk}',
			'-device', 'virtio-blk-device,drive=target']
		$if macos && arm64 {
			argv << ['-accel', 'hvf', '-cpu', 'host']
		} $else {
			argv << ['-accel', 'tcg', '-cpu', 'max']
		}
		if iso != '' {
			argv << ['-device', 'virtio-scsi-pci', '-drive', 'if=none,id=cd,media=cdrom,file=${iso}',
				'-device', 'scsi-cd,drive=cd']
		}
	} else {
		argv << ['-machine', 'q35', '-cpu', 'max', '-drive',
			'if=pflash,format=raw,unit=0,readonly=on,file=${firmware}', '-drive',
			'format=raw,file=${disk}']
		if iso != '' { argv << ['-boot', 'order=d', '-cdrom', iso] }
	}
	os.write_file(os.join_path(state, '${name}.argv.json'), json2.encode([qemu, ...argv]) + '\n')!
	mut vm := os.new_process(qemu)
	vm.set_args(argv)
	vm.run()
	defer {
		if vm.is_alive() { vm.signal_kill() }
		vm.wait()
		vm.close()
	}
	if iso != '' {
		entry := if use_btrfs { 'Install Vinix in a Btrfs subvolume (UEFI)' } else { 'Install Vinix on an SSD partition (UEFI)' }
		wait_for(mut vm, log, entry, true, 240 * time.second)!
		keys := if use_btrfs { ['down', 'down', 'down', 'down', 'ret'] } else { ['down', 'down', 'down', 'ret'] }
		for key in keys {
			run([qmp, 'qmp', socket,
				'{"execute":"send-key","arguments":{"keys":[{"type":"qcode","data":"${key}"}]}}'])!
			time.sleep(250 * time.millisecond)
		}
	}
	development_installer := expected.starts_with(dev_marker)
	if name == 'disk-desktop-seat' {
		wait_for(mut vm, log, desktop_painted, false, 240 * time.second)!
		capture_desktop(qmp, socket, os.join_path(state, 'desktop.ppm'))!
	}
	// The x86 kernel plan allows two hours for make under TCG. Also allow
	// time for the sampler, filesystem checks and boot outside that step.
	timeout := if name == 'disk-kernel-build' && !arm { 8100 * time.second
	} else if name in ['disk-kernel-build', 'disk-desktop-build'] { 3900 * time.second
	} else if name in ['disk-build', 'disk-verify'] { development_boot_timeout()!
	} else if development || development_installer { 900 * time.second
	} else { 240 * time.second }
	wait_for(mut vm, log, expected, false, timeout)!
	for _ in 0 .. 100 {
		if !vm.is_alive() { return }
		time.sleep(100 * time.millisecond)
	}
	return error('the guest did not shut down after ${expected}')
}

fn wait_for(mut vm os.Process, log string, expected string, menu bool, timeout time.Duration) ! {
	deadline := time.now().add(timeout)
	for time.now() < deadline {
		contents := os.read_file(log) or { '' }
		observed := if menu { serial_text(contents) } else { contents }
		if observed.contains(expected) { return }
		if contents.contains('VINIX BTRFS: FAIL') || contents.contains(dev_marker + ' FAIL') {
			return error('guest checks failed in ${log}')
		}
		if !vm.is_alive() { break }
		time.sleep(150 * time.millisecond)
	}
	return error('did not see ${expected} in ${log}')
}

fn serial_text(contents string) string {
	mut output := []u8{cap: contents.len}
	for i := 0; i < contents.len; i++ {
		if contents[i] == 27 && i + 1 < contents.len && contents[i + 1] == `[` {
			i += 2
			for i < contents.len && (contents[i] < 0x40 || contents[i] > 0x7e) { i++ }
		} else {
			output << contents[i]
		}
	}
	return output.bytestr()
}
