// SPDX-License-Identifier: GPL-2.0-or-later
module networkdns

import os
import rand

const leased = '${dhcp_header}nameserver 192.0.2.7\n${resolver_options}'

fn test_resolver_profiles_bind_inodes_and_effective_bytes() ! {
	old := ResolverFile{10, 20, leased}
	source := ResolverFile{10, 19, leased}
	first := plan_resolver(old, source, '192.0.2.15,2001:0DB8:0:0::4')!
	assert first.after.servers == ['192.0.2.15', '2001:db8::4']
	assert first.fingerprint == plan_resolver(old, source, '192.0.2.15,2001:db8::4')!.fingerprint
	assert first.fingerprint != plan_resolver(old, source, '2001:db8::4,192.0.2.15')!.fingerprint
	assert first.fingerprint != plan_resolver(ResolverFile{10, 21, leased}, source, '192.0.2.15,2001:db8::4')!.fingerprint
	assert plan_resolver(old, source, none)!.fingerprint != plan_resolver(old, ResolverFile{10, 21, leased}, none)!.fingerprint
	assert parse_resolver(first.after.content())!.manual
}

fn test_bad_resolver_inputs_are_refused() ! {
	old := ResolverFile{10, 20, leased}
	for invalid in ['', 'localhost', '127.0.0.1\nsearch site', '127.0.0.1\x00', '192.0.2.2,',
		'192.0.2.2,192.0.2.2', '2001:DB8::1,2001:db8::1', '1.1.1.1,2.2.2.2,3.3.3.3,4.4.4.4',
		'fe80::1%en0'] {
		if _ := plan_resolver(old, old, invalid) {
			assert false, invalid
		}
	}
	for bad in ['nameserver 1.1.1.1\n', '${dhcp_header}nameserver 1.1.1.1${resolver_options}',
		'${static_header}${resolver_options}',
		'${dhcp_header}nameserver 1.1.1.1\r\n${resolver_options}'] {
		if _ := parse_resolver(bad) {
			assert false, bad
		}
	}
}

fn test_switching_links_live_dhcp_and_refuses_stale_review() ! {
	directory := os.join_path(os.temp_dir(), 'vinix-dns-${rand.uuid_v4()}')
	os.mkdir(directory)!
	defer { os.rmdir_all(directory) or {} }
	store := Store{directory, u32(os.geteuid())}
	for name in [active_file, dhcp_file] {
		path := os.join_path(directory, name)
		os.write_file(path, leased)!
		os.chmod(path, 0o644)!
	}
	fd := store.open()!
	defer { C.close(fd) }
	auto := store.read(fd, dhcp_file)!
	current := store.read(fd, active_file)!
	static_review := plan_resolver(current, auto, '127.0.0.1,::1')!
	store.apply(static_review.fingerprint, '127.0.0.1,::1')!
	manual := store.read(fd, active_file)!
	assert manual.content == static_review.after.content()
	assert !manual.same_node(auto)
	if _ := store.apply(static_review.fingerprint, '127.0.0.1,::1') {
		assert false
	}
	restore := plan_resolver(manual, auto, none)!
	updated := '${dhcp_header}nameserver 192.0.2.8\n${resolver_options}'
	os.write_file(os.join_path(directory, dhcp_file), updated)!
	store.apply(restore.fingerprint, none)!
	assert store.read(fd, active_file)!.same_node(auto)
	assert store.read(fd, active_file)!.content == updated
	os.write_file(os.join_path(directory, dhcp_file), leased)!
	assert store.read(fd, active_file)!.content == leased
}

fn test_store_refuses_resolver_symlinks_and_loose_modes() ! {
	directory := os.join_path(os.temp_dir(), 'vinix-dns-${rand.uuid_v4()}')
	os.mkdir(directory)!
	defer { os.rmdir_all(directory) or {} }
	store := Store{directory, u32(os.geteuid())}
	path := os.join_path(directory, dhcp_file)
	os.write_file(path, leased)!
	os.chmod(path, 0o666)!
	os.symlink(path, os.join_path(directory, active_file))!
	fd := store.open()!
	defer { C.close(fd) }
	if _ := store.read(fd, active_file) {
		assert false
	}
	if _ := store.read(fd, dhcp_file) {
		assert false
	}
}
