// SPDX-License-Identifier: GPL-2.0-or-later
module main

import devcore
import json2
import net
import net.unix
import os
import sourcecommand
import time
import vmcore

const share_proof = 'vinix-guest-share\n'
const guest_setup = r'#!/bin/sh
set -eu
test "$(cat /mnt/vinix/share-proof)" = vinix-guest-share
if (printf bad > /mnt/vinix/share-proof) 2>/tmp/vinix-write-error; then
    exit 1
fi
grep -F "Read-only file system" /tmp/vinix-write-error
apk --no-network --repositories-file /dev/null -X /mnt/vinix/repo/main \
    -X /mnt/vinix/repo/community add --no-progress qemu-guest-agent openssh-server
modprobe virtio_console
for entry in /sys/class/virtio-ports/*; do
    if test "$(cat "$entry/name")" = org.qemu.guest_agent.0; then
        agent_device="/dev/${entry##*/}"
        break
    fi
done
test -c "$agent_device"
qemu-ga --daemon --path="$agent_device" \
    --allow-rpcs=guest-sync-delimited,guest-ping,guest-info,guest-get-osinfo,guest-network-get-interfaces

interface=$(ls /sys/class/net | grep -vx lo)
ip link set "$interface" up
udhcpc -i "$interface" -q -n -t 4
adduser -D vmcheck
printf "vmcheck:%s\n" "$(head -c 32 /dev/urandom | base64)" | chpasswd
mkdir -m 700 /home/vmcheck/.ssh
cp /mnt/vinix/client.pub /home/vmcheck/.ssh/authorized_keys
chmod 600 /home/vmcheck/.ssh/authorized_keys
chown -R vmcheck:vmcheck /home/vmcheck/.ssh
mkdir -p /run/sshd
cp /mnt/vinix/host /run/sshd/host
chmod 600 /run/sshd/host
/usr/sbin/sshd -f /mnt/vinix/sshd_config
'
const sshd_config = 'HostKey /run/sshd/host\nAllowUsers vmcheck\nPermitRootLogin no\n' +
	'PasswordAuthentication no\nKbdInteractiveAuthentication no\nAuthenticationMethods publickey\n' +
	'DisableForwarding yes\nPermitTTY no\n'

struct GuestCommand {
	name    string
	enabled bool
}

struct AgentInfo {
	version            string
	supported_commands []GuestCommand
}

fn command(argv []string, timeout f64) !string {
	result := sourcecommand.capture(argv, os.environ(), timeout, 65536, unsafe { nil })!
	if result.status != 0 {
		return error('${argv[0]} ${argv[1..]} exited ${result.status}: ${result.stderr}${result.stdout}')
	}
	return result.stdout.trim_space()
}

fn pin(path string) !devcore.Pin {
	return devcore.Pin{os.real_path(path), devcore.file_hash(path)!}
}

fn loopback_port() !int {
	mut socket := net.listen_tcp(.ip, '127.0.0.1:0', net.ListenOptions{})!
	defer { socket.close() or {} }
	return int(socket.addr()!.port()!)
}

fn wait_serial(mut owner os.Process, mut serial unix.StreamConn, state string, marker string, timeout int) ! {
	deadline := time.sys_mono_now() + u64(timeout * time.second)
	mut buffer := []u8{len: 4096}
	for owner.is_alive() && time.sys_mono_now() < deadline {
		log := os.read_file(state + '/serial.log') or { '' }
		if log.contains(marker) { return }
		if log.contains('\nVINIX_GUEST_SETUP_FAILED') { break }
		// QEMU's serial logfile stalls if its connected socket stops draining.
		if (serial.read(mut buffer) or { 0 }) == 0 { time.sleep(20 * time.millisecond) }
	}
	return error('serial marker ${marker} unavailable. See ${state}/serial.log and qemu.log')
}

fn prepare_guest(mut owner os.Process, cli string, config vmcore.Config, state string) ! {
	mut serial := unix.connect_stream(state + '/serial.sock')!
	defer { serial.close() or {} }
	serial.set_read_timeout(20 * time.millisecond)
	serial.set_write_timeout(5 * time.second)
	command([cli, 'resume', state], 10)!
	if config.architecture == 'x86_64' {
		wait_serial(mut owner, mut serial, state, 'GNU GRUB', 60)!
		serial.write_string('c')!
		wait_serial(mut owner, mut serial, state, 'grub>', 10)!
		for line in [
			'linux /boot/vmlinuz-lts modules=loop,squashfs,sd-mod,usb-storage console=ttyS0,115200 quiet',
			'initrd /boot/initramfs-lts',
			'boot',
		] {
			serial.write_string(line + '\r')!
			time.sleep(250 * time.millisecond)
		}
	}
	wait_serial(mut owner, mut serial, state, 'localhost login:', 150)!
	serial.write_string('root\r')!
	wait_serial(mut owner, mut serial, state, 'localhost:~#', 10)!
	serial.write_string('modprobe 9pnet_virtio && mkdir -p /mnt/vinix && ' +
		'mount -t 9p -o trans=virtio,version=9p2000.L vinix-share /mnt/vinix && ' +
		'sh /mnt/vinix/setup && printf "VINIX_GUEST_SETUP_%s\\n" OK ' +
		'|| printf "VINIX_GUEST_SETUP_%s\\n" FAILED\r')!
	wait_serial(mut owner, mut serial, state, 'VINIX_GUEST_SETUP_OK', 120)!
}

fn check_agent(cli string, root string, state string) ! {
	mut results := map[string]string{}
	for action in ['guest-ping', 'guest-info', 'guest-osinfo', 'guest-network'] {
		results[action] = command([cli, action, state], 10)!
		os.write_file('${root}/${action}.json', results[action] + '\n')!
	}
	info := json2.decode[AgentInfo](results['guest-info'])!
	operating_system := json2.decode[map[string]json2.Any](results['guest-osinfo'])!
	interfaces := json2.decode[[]map[string]json2.Any](results['guest-network'])!
	if json2.decode[map[string]json2.Any](results['guest-ping'])!.len != 0 || info.version == ''
		|| operating_system['id']!.str() != 'alpine' || interfaces.len < 2 {
		return error('unexpected Alpine guest capabilities or network state')
	}
	enabled := info.supported_commands.filter(it.enabled).map(it.name)
	if enabled.len != 5 || enabled.any(it !in ['guest-sync-delimited', 'guest-ping', 'guest-info',
		'guest-get-osinfo', 'guest-network-get-interfaces']) {
		return error('guest agent does not enforce the configured read-only commands')
	}
	println('Guest agent ${info.version} returned Alpine OS details and network interfaces')
}

fn verify_guest(cli string, config vmcore.Config, root string, state string) ! {
	mut owner := os.new_process(cli)
	owner.set_args(['start-install', state])
	owner.run()
	defer {
		if owner.is_alive() { owner.signal_term() }
		owner.wait()
		owner.close()
	}
	deadline := time.sys_mono_now() + u64(20 * time.second)
	for owner.is_alive() && time.sys_mono_now() < deadline {
		if os.exists(state + '/serial.sock') && os.exists(state + '/agent.sock') {
			command([cli, 'status', state], 2) or {
				time.sleep(20 * time.millisecond)
				continue
			}
			break
		}
		time.sleep(20 * time.millisecond)
	}
	prepare_guest(mut owner, cli, config, state)!
	check_agent(cli, root, state)!
	ssh_proof := command(['ssh', '-F', '/dev/null', '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes',
		'-o', 'IdentityAgent=none', '-o', 'StrictHostKeyChecking=yes', '-o',
		'UserKnownHostsFile=${root}/known_hosts', '-o', 'GlobalKnownHostsFile=/dev/null', '-o',
		'ConnectTimeout=5', '-i', root + '/client', '-p', config.ssh_port.str(), 'vmcheck@127.0.0.1',
		'test "$(id -un)" = vmcheck && test "$(id -u)" -ne 0 && cat /mnt/vinix/share-proof'], 15)!
	if ssh_proof + '\n' != share_proof || os.read_file(root + '/share/share-proof')! != share_proof {
		return error('wrong SSH share readback or the host share changed')
	}
	os.write_file(root + '/ssh-readback.txt', ssh_proof + '\n')!
	command([cli, 'stop', state], 15)!
	owner.wait()
	if owner.code != 0 { return error('VM manager return code ${owner.code}') }
	println('Authenticated loopback SSH and read-only 9p passed on ${config.architecture}')
}

fn qualify(architecture string, accelerator string, firmware string, iso devcore.Pin, repo string, destination string) ! {
	devcore.verify(iso)!
	devcore.fresh_directory(os.abs_path(destination))!
	root := os.real_path(destination)
	share := root + '/share'
	// The private parent protects host access. The guest's ordinary account
	// needs to traverse the exported directory to read the proof file.
	os.mkdir(share, mode: 0o700)!
	os.chmod(share, 0o755)!
	os.cp_all(repo, share + '/repo', false)!
	os.write_file(share + '/share-proof', share_proof)!
	os.chmod(share + '/share-proof', 0o644)!
	os.write_file(share + '/setup', guest_setup)!
	os.write_file(share + '/sshd_config', sshd_config)!
	for key in [root + '/client', share + '/host'] {
		command(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key], 15)!
	}
	os.cp(root + '/client.pub', share + '/client.pub')!
	cli := root + '/vinix-vm'
	command([@VEXE, '-enable-globals', '-cc', 'cc', '-o', cli, os.join_path(os.dir(@FILE), 'vm.v')], 120)!
	config := vmcore.Config{
		architecture:     architecture
		accelerator:      accelerator
		memory_mib:       768
		disk_size_mib:    128
		qemu:             pin(os.find_abs_path_of_executable('qemu-system-${architecture}')!)!
		qemu_img:         pin(os.find_abs_path_of_executable('qemu-img')!)!
		installer_iso:    iso
		firmware_code:    pin(os.join_path(firmware, 'edk2-${architecture}-code.fd'))!
		firmware_vars:    pin(os.join_path(firmware, if architecture == 'aarch64' {
			'edk2-arm-vars.fd'
		} else {
			'edk2-i386-vars.fd'
		}))!
		network:          true
		ssh_port:         loopback_port()!
		shared_directory: share
		guest_agent:      true
		serial_console:   true
		start_paused:     true
	}
	public_key := os.read_file(share + '/host.pub')!.trim_space()
	os.write_file(root + '/known_hosts', '[127.0.0.1]:${config.ssh_port} ${public_key}\n')!
	input := root + '/config.json'
	os.write_file(input, json2.encode(config))!
	state := root + '/vm'
	command([cli, 'init', input, state], 60)!
	verify_guest(cli, config, root, state)!
}

fn main() {
	if os.args.len != 8 || os.args[1] !in ['aarch64', 'x86_64'] || os.args[2] !in [
		'hvf',
		'tcg',
		'kvm',
	] {
		eprintln('Usage: qualify-vm ARCH ACCEL FIRMWARE-DIR ALPINE-ISO SHA256 APK-REPO FRESH-DIR')
		exit(2)
	}
	iso := devcore.Pin{os.real_path(os.args[4]), os.args[5]}
	qualify(os.args[1], os.args[2], os.args[3], iso, os.real_path(os.args[6]), os.args[7]) or {
		eprintln(err)
		exit(1)
	}
}
