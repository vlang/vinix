// SPDX-License-Identifier: GPL-2.0-or-later
module main

import net
import os
import time

#include <resolv.h>

fn C.res_query(&char, int, int, &u8, int) int

const test_active_resolver = '/etc/resolv.conf'
const test_dhcp_resolver = '/etc/.vinix-dhcp-resolv.conf'
const static_boot_resolver = '# Vinix static resolver v1\nnameserver 192.0.2.53\noptions attempts:2 timeout:2\n'

fn managed_dns_lookup(mode string) int {
	// Both checks read the standard resolver file without a general
	// filesystem promise. The wire lookup also needs inet for musl's bind.
	pledge_number := $if arm64 { i64(248) } $else { i64(501) }
	promises := if mode == 'query' { c'stdio inet dns error' } else { c'stdio dns error' }
	if C.syscall(pledge_number, voidptr(promises), voidptr(0)) != 0 { return 89 }
	if !read_text(test_active_resolver).contains('nameserver 127.0.0.1\n') { return 88 }
	if mode == 'file' { return 0 }
	mut response := [512]u8{}
	length := C.res_query(c'managed-dns.vinix.invalid', 1, 1, &response[0], response.len)
	if length < 16 || length > response.len {
		eprintln('libc DNS query failed: ${length}')
		return 87
	}
	if response[length - 4] != 192 || response[length - 3] != 0
		|| response[length - 2] != 2 || response[length - 1] != 70 {
		return 86
	}
	println('192.0.2.70')
	return 0
}

fn answer_fixture_dns(mut resolver net.UdpConn) {
	resolver.set_read_timeout(10 * time.second)
	mut buffer := []u8{len: 512}
	for _ in 0 .. 4 {
		count, peer := resolver.read(mut buffer) or { break }
		if count < 17 || buffer[4] != 0 || buffer[5] != 1 { continue }
		mut end := 12
		for end < count && buffer[end] > 0 && buffer[end] <= 63 {
			end += int(buffer[end]) + 1
		}
		if end + 5 > count || buffer[end] != 0 { continue }
		is_address := buffer[end + 1] == 0 && buffer[end + 2] == 1
		mut reply := buffer[..end + 5].clone()
		reply[2] = 0x81
		reply[3] = 0x80
		for index in 6 .. 12 { reply[index] = 0 }
		if is_address {
			reply[7] = 1
			reply << [u8(0xc0), 12, 0, 1, 0, 1, 0, 0, 0, 1, 0, 4, 192, 0, 2, 70]
		}
		resolver.write_to(peer, reply) or { break }
	}
	resolver.close() or {}
}

fn verify_managed_dns_profile(mut t Test) ! {
	// Supply a profile before the first writeback. Kernel publication must
	// create the automatic source while preserving these existing bytes.
	os.write_file(test_active_resolver, static_boot_resolver)!
	os.chmod(test_active_resolver, 0o644)!
	mut source := ''
	for _ in 0 .. 300 {
		source = read_text(test_dhcp_resolver)
		if source.starts_with('# Vinix DHCP resolver v1\nnameserver ') { break }
		time.sleep(100 * time.millisecond)
	}
	if !t.check(source.starts_with('# Vinix DHCP resolver v1\nnameserver ')
		&& read_text(test_active_resolver) == static_boot_resolver, 'DHCP publishes its source and preserves the active static profile') {
		return
	}
	db := t.make_accounts()
	alex := must_user(db, 'alex')
	sam := must_user(db, 'sam')
	t.start_authd()
	tool := ['/usr/bin/vinix-admin', 'network']
	initial := run([...tool, 'dns-review-static', '127.0.0.1'], '', db, sam)
	fingerprint := hosts_fingerprint(initial.output)
	if !t.check(initial.status == 0 && fingerprint.len == 64, 'ordinary account can review static DNS: ${initial.output}') {
		return
	}
	apply := [...tool, 'dns-apply-static', fingerprint, '127.0.0.1']
	denied := run(apply, sam_password + '\n', db, sam)
	t.check(denied.status != 0 && read_text(test_active_resolver) == static_boot_resolver, 'ordinary account cannot change DNS')
	direct := run(['/usr/sbin/vinix-system', 'dns', 'apply-static', fingerprint, '127.0.0.1'], '', db, alex)
	t.check(direct.status != 0 && read_text(test_active_resolver) == static_boot_resolver, 'administrator must use authorization service')
	changed := static_boot_resolver.replace('192.0.2.53', '192.0.2.54')
	os.write_file(test_active_resolver, changed)!
	stale := run(apply, alex_password + '\n', db, alex)
	t.check(stale.status != 0 && read_text(test_active_resolver) == changed, 'stale static review cannot replace new settings')
	fresh := run([...tool, 'dns-review-static', '127.0.0.1'], '', db, alex)
	applied := run([...tool, 'dns-apply-static', hosts_fingerprint(fresh.output), '127.0.0.1'], alex_password + '\n', db, alex)
	if !t.check(applied.status == 0, 'authorized DNS profile apply: ${applied.output}') { return }
	mut resolver := net.listen_udp('127.0.0.1:53')!
	spawn answer_fixture_dns(mut resolver)
	file := run(['/sbin/init', 'managed-dns-lookup', 'file'], '', db, sam)
	t.check(file.status == 0, 'a DNS-only pledge can read the active resolver file')
	lookup := run(['/sbin/init', 'managed-dns-lookup', 'query'], '', db, sam)
	t.check(lookup.status == 0 && lookup.output.contains('192.0.2.70'), 'libc follows the selected nameserver under inet and dns pledges: ${lookup.output}')
	preview := run([...tool, 'dns-review-dhcp'], '', db, sam)
	restored := run([...tool, 'dns-apply-dhcp', hosts_fingerprint(preview.output)], alex_password + '\n', db, alex)
	status := run([...tool, 'dns'], '', db, sam)
	t.check(restored.status == 0 && status.status == 0 && status.output.contains('mode\tdhcp')
		&& read_text(test_active_resolver) == source, 'return to the current DHCP resolvers: ${restored.output}')
	log := read_text('/var/log/vinix/auth.log')
	t.check(log.contains('uid=${alex.uid} run network-dns-static as alex: exit 0')
		&& log.contains('uid=${alex.uid} run network-dns-dhcp as alex: exit 0'), 'audit names the actor and both DNS actions')
}

fn scenario_managed_dns(mut t Test) {
	verify_managed_dns_profile(mut t) or { t.check(false, err.msg()) }
}
