// SPDX-License-Identifier: GPL-2.0-or-later
module guestsetup

import json2

pub const share_proof = 'vinix-guest-share\n'
pub const script = r'#!/bin/sh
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
pub const sshd_config = 'HostKey /run/sshd/host\nAllowUsers vmcheck\nPermitRootLogin no\n' +
	'PasswordAuthentication no\nKbdInteractiveAuthentication no\nAuthenticationMethods publickey\n' +
	'DisableForwarding yes\nPermitTTY no\n'
pub const mount = 'modprobe 9pnet_virtio && mkdir -p /mnt/vinix && ' +
	'mount -t 9p -o trans=virtio,version=9p2000.L vinix-share /mnt/vinix && ' +
	'sh /mnt/vinix/setup'
pub const queries = ['guest-ping', 'guest-info', 'guest-osinfo', 'guest-network']
pub const readback = 'test "$(id -un)" = vmcheck && test "$(id -u)" -ne 0 && cat /mnt/vinix/share-proof'
pub const installed_port = 2222
pub const installed_share = '/opt/vm-guest-share'

struct GuestCommand {
	name    string
	enabled bool
}

struct AgentInfo {
	version            string
	supported_commands []GuestCommand
}

struct AgentAddress {
	value string @[json: 'ip-address']
}

struct AgentInterface {
	name      string
	addresses []AgentAddress @[json: 'ip-addresses']
}

pub fn check(results map[string]string) !string {
	info := json2.decode[AgentInfo](results['guest-info'])!
	osinfo := json2.decode[map[string]json2.Any](results['guest-osinfo'])!
	interfaces := json2.decode[[]AgentInterface](results['guest-network'])!
	mut has_qemu_address := false
	for adapter in interfaces {
		if adapter.name != 'lo' && adapter.addresses.any(it.value == '10.0.2.15') {
			has_qemu_address = true
		}
	}
	if json2.decode[map[string]json2.Any](results['guest-ping'])!.len != 0 || info.version == ''
		|| osinfo['id']!.str() != 'alpine' || !interfaces.any(it.name == 'lo') || !has_qemu_address {
		return error('unexpected Alpine guest capabilities or network state')
	}
	mut enabled := info.supported_commands.filter(it.enabled).map(it.name)
	enabled.sort()
	if enabled != ['guest-get-osinfo', 'guest-info', 'guest-network-get-interfaces', 'guest-ping',
		'guest-sync-delimited'] {
		return error('guest agent does not enforce the configured read-only commands')
	}
	return info.version
}
