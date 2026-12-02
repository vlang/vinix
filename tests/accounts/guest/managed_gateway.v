// SPDX-License-Identifier: GPL-2.0-or-later
module main

import authclient
import authproto
import encoding.binary
import net
import os
import time

#include <sys/ioctl.h>
#include <sched.h>

fn C.unshare(flags int) int

const gateway_get = u64(0x89f0)
const gateway_set = u64(0x89f1)
const original_gateway = '10.0.2.3'
const silent_gateway = '10.0.2.13'

fn gateway_wire_denial(fingerprint string) int {
	mut response := authclient.ask_root(authclient.default_socket, authproto.op_run,
		'network-ipv4-gateway'.bytes(), []u8{}, []u8{}, fingerprint.bytes(), silent_gateway.bytes()) or { return 1 }
	defer { response.close() }
	return if response.code == authproto.status_denied { 0 } else { 2 }
}

fn gateway_ioctl_denial(mode string) int {
	fd := C.socket(C.AF_INET, C.SOCK_DGRAM, 0)
	if fd < 0 { return 90 }
	defer { C.close(fd) }
	if mode == 'namespace' {
		if C.unshare(C.CLONE_NEWNET) != 0 { return 91 }
		if C.ioctl(fd, gateway_get, voidptr(0)) == 0 || C.errno != C.EPERM { return 92 }
	}
	if C.ioctl(fd, gateway_set, voidptr(0)) == 0 || C.errno != C.EPERM { return 93 }
	return 0
}

fn gateway_transfer() ! {
	gateway_transfer_from('0.0.0.0')!
}

fn gateway_transfer_from(source string) ! {
	mut connection := net.listen_udp('${source}:0')!
	defer { connection.close() or {} }
	connection.set_read_timeout(time.second)
	peers := net.resolve_addrs('10.0.2.18:69', .ip, .udp)!
	request := '\x00\x01gateway-probe\x00octet\x00'
	if connection.write_to_string(peers[0], request)! != request.len { return error('short TFTP request') }
	mut result := []u8{len: 64}
	length, _ := connection.read(mut result)!
	if result[..length].bytestr() != '\x00\x03\x00\x01vinix-live-gateway' {
		return error('unexpected TFTP reply')
	}
}

fn wait_for_gateway_transfer() ! {
	for attempt in 0 .. 8 {
		gateway_transfer() or {
			if attempt < 7 { continue }
			return err
		}
		return
	}
}

fn gateway_ipv6_addresses() []string {
	mut addresses := []string{}
	for line in read_text('/proc/net/if_inet6').split_into_lines() {
		fields := line.fields()
		if fields.len == 6 && (fields[5] == 'lo' || (fields[5] == 'eth0' && fields[0].starts_with('fe80'))) {
			addresses << '${fields[0]} ${fields[1]} ${fields[5]}'
		}
	}
	return addresses
}

fn qualify_managed_gateway(mut t Test) ! {
	os.write_file(test_active_resolver, static_boot_resolver)!
	wait_for_gateway_transfer()!
	addresses := gateway_ipv6_addresses()
	if addresses.len != 2 { return error('fixture expected loopback and external IPv6 link-local addresses') }
	db := t.make_accounts()
	alex := must_user(db, 'alex')
	sam := must_user(db, 'sam')
	t.start_authd()
	cli := [admin_program, 'network']
	preview := run([...cli, 'ipv4-gateway-review', silent_gateway], '', db, sam)
	fingerprint := hosts_fingerprint(preview.output)
	if !t.check(preview.status == 0 && fingerprint.len == 64
		&& preview.output.contains('address\t10.0.2.6/28\ngateway\t${original_gateway}\n'),
		'ordinary account can review the current static interface: ${preview.output}') { return }
	wrong := run([...cli, 'ipv4-gateway-review', '10.0.2.18'], '', db, sam)
	t.check(wrong.status != 0 && wrong.output.contains('usable address on the current subnet'), 'off-link gateway fails review')
	apply := [...cli, 'ipv4-gateway-apply', fingerprint, silent_gateway]
	denied := run(apply, sam_password + '\n', db, sam)
	t.check(denied.status != 0 && denied.output.contains('not permitted'), 'ordinary account cannot authorize the change')
	wire := run(['/sbin/init', 'gateway-wire-denial', fingerprint], '', db, sam)
	t.check(wire.status == 0, 'the daemon refuses a direct ordinary account request')
	direct := run(['/usr/sbin/vinix-system', 'ipv4', 'gateway-apply', fingerprint, silent_gateway], '', db, alex)
	t.check(direct.status != 0 && direct.output.contains('only root'), 'administrator password is needed through the service')
	for mode in ['ordinary', 'namespace'] {
		probe := if mode == 'ordinary' {
			run(['/sbin/init', 'gateway-ioctl-denial', mode], '', db, sam)
		} else {
			run(['/sbin/init', 'gateway-ioctl-denial', mode], '', none, none)
		}
		t.check(probe.status == 0, 'raw ioctl refuses ${mode} caller (${probe.status}): ${probe.output}')
	}
	fd := C.socket(C.AF_INET, C.SOCK_DGRAM, 0)
	if fd < 0 { return error('fixture cannot open gateway socket') }
	defer { C.close(fd) }
	mut saved := []u8{len: 64}
	if C.ioctl(fd, gateway_get, saved.data) != 0 { return error('fixture cannot capture the raw gateway state') }
	binary.little_endian_put_u32_at(mut saved, 0x1202000a, 56)
	t.check(C.ioctl(fd, gateway_set, saved.data) != 0 && C.errno == C.EINVAL, 'kernel also refuses an off-link gateway')
	wait_for_gateway_transfer()!
	applied := run(apply, alex_password + '\n', db, alex)
	if !t.check(applied.status == 0, 'administrator applied the reviewed gateway: ${applied.output}') { return }
	changed := run([...cli, 'ipv4-gateway'], '', db, sam)
	t.check(changed.status == 0 && changed.output.contains('address\t10.0.2.6/28\ngateway\t${silent_gateway}\n'), 'the active gateway changed with the interface address intact')
	if _ := gateway_transfer() { t.check(false, 'traffic still reached the former gateway') }
	binary.little_endian_put_u32_at(mut saved, 0x0302000a, 56)
	t.check(C.ioctl(fd, gateway_set, saved.data) != 0 && C.errno == C.EAGAIN, 'kernel refuses a stale pre-change snapshot')
	restore := run([...cli, 'ipv4-gateway-review', original_gateway], '', db, sam)
	restored := run([...cli, 'ipv4-gateway-apply', hosts_fingerprint(restore.output), original_gateway], alex_password + '\n', db, alex)
	t.check(restore.status == 0 && restored.status == 0, 'fresh review restored the original gateway: ${restored.output}')
	wait_for_gateway_transfer()!
	replayed := run(apply, alex_password + '\n', db, alex)
	t.check(replayed.status != 0 && replayed.output.contains('review differs'), 'a review cannot be replayed after changing the gateway back')
	t.check(read_text(test_active_resolver) == static_boot_resolver && !os.exists(test_dhcp_resolver), 'static DNS and DHCP resolver state are preserved')
	t.check(gateway_ipv6_addresses() == addresses, 'loopback and external link-local IPv6 addresses are preserved')
	log := read_text('/var/log/vinix/auth.log')
	t.check(log.contains('uid=${alex.uid} run network-ipv4-gateway as alex: exit 0')
		&& log.contains('uid=${sam.uid} run network-ipv4-gateway: denied'), 'audit attributes valid and denied requests')
	t.info('gateway moved from ${original_gateway} to ${silent_gateway} and back; off-link TFTP failed during the change and recovered')
}

fn scenario_managed_gateway(mut t Test) {
	qualify_managed_gateway(mut t) or { t.check(false, err.msg()) }
}
