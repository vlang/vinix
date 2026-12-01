// SPDX-License-Identifier: GPL-2.0-or-later
module networkhosts

import crypto.rand
import os

const sample_hosts = '127.0.0.1 localhost\n# kept as entered\n192.0.2.1 existing.example Alias.example   # other owner\n'

fn test_managed_records_preserve_other_hosts_and_sort() ! {
	first := plan(sample_hosts, 'Z.BUSINESS.EXAMPLE', '2001:0DB8:0:0::1')!
	assert first.host == 'z.business.example'
	assert first.new_address == '2001:db8::1'
	assert first.old_address == ''
	assert first.fingerprint.len == 64
	second := plan(first.content, 'a.business.example', '192.0.2.123')!
	assert second.content.starts_with(sample_hosts)
	assert second.content.contains('192.0.2.123\ta.business.example\n2001:db8::1\tz.business.example\n')
	updated := plan(second.content, 'A.business.example', '192.0.2.124')!
	assert updated.old_address == '192.0.2.123'
	assert !updated.content.contains('192.0.2.123')
	removed := plan(updated.content, 'a.business.example', '')!
	assert removed.content == first.content
	assert plan(removed.content, 'z.business.example', '')!.content == sample_hosts
}

fn test_profile_refuses_reserved_aliases_bad_addresses_and_corrupt_blocks() ! {
	for host in ['unknown\nservice', '..example', 'alias.EXAMPLE', 'remote.localhost', '127.0.0.8',
		'-bad'] {
		if _ := plan(sample_hosts, host, '192.0.2.17') {
			assert false, host
		}
	}
	for address in ['example.net', '256.1.1.1', 'eth0::2', '1.2.3.4\t', '::1\x00x'] {
		if _ := plan(sample_hosts, 'remote.test', address) {
			assert false, address
		}
	}
	for broken in [begin_marker, end_marker, '${begin_marker}\n::1\tname\n::1\tname\n${end_marker}\n'] {
		if _ := plan(sample_hosts + broken, 'remote.test', '::1') {
			assert false, broken
		}
	}
}

fn accepted(store Store, fingerprint string, host string, address string) bool {
	store.apply(fingerprint, host, address) or { return false }
	return true
}

fn test_apply_rejects_stale_or_substituted_review_and_publishes_whole_file() ! {
	directory := os.join_path(os.temp_dir(), 'vinix-managed-hosts-test-' + rand.bytes(16)!.hex())
	os.mkdir(directory, mode: 0o700)!
	defer { os.rmdir_all(directory) or {} }
	path := os.join_path(directory, 'hosts')
	os.write_file(path, sample_hosts)!
	os.chmod(path, 0o644)!
	store := Store{ directory: directory, owner: u32(os.geteuid()) }
	change := plan(store.inspect()!, 'build.example', '192.0.2.9')!
	assert !accepted(store, change.fingerprint, 'build.example', '192.0.2.19')
	os.write_file(path, sample_hosts + '# written after review\n')!
	assert !accepted(store, change.fingerprint, 'build.example', '192.0.2.9')
	assert os.read_file(path)! == sample_hosts + '# written after review\n'
	os.write_file(path, sample_hosts)!
	store.apply(change.fingerprint, 'build.example', '192.0.2.9')!
	assert os.read_file(path)! == change.content
	assert os.lstat(path)!.mode & 0o777 == 0o644
	remove := plan(store.inspect()!, 'build.example', '')!
	store.apply(remove.fingerprint, 'build.example', '')!
	assert os.read_file(path)! == sample_hosts
	assert os.ls(directory)!.sorted() == ['.vinix-managed-hosts.lock', 'hosts']
	os.chmod(path, 0o600)!
	assert !accepted(store, change.fingerprint, 'build.example', '192.0.2.9')
	assert os.lstat(path)!.mode & 0o777 == 0o600

	outside := os.join_path(directory, 'outside')
	os.write_file(outside, sample_hosts)!
	os.rm(path)!
	os.symlink(outside, path)!
	assert !accepted(store, change.fingerprint, 'build.example', '192.0.2.9')
	assert os.read_file(outside)! == sample_hosts
	assert os.is_link(path)
}
