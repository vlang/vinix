// SPDX-License-Identifier: GPL-2.0-or-later
module fs

import errno
import resource
import stat

const managed_resolver_header = '# Vinix static resolver v1\n'

fn pin_resolver_file(path string) ?PathTarget {
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	mut node := get_node(vfs_root, path, false) or {
		if errno.get() != errno.enoent { return none }
		internal_create_with_acl_locked(vfs_root, path, stat.ifreg | 0o644, 0, false)?
	}
	if !stat.isreg(node.resource.stat.mode) || node.resource.stat.uid != 0
		|| node.resource.stat.mode & 0o7777 != 0o644 || read_only(node) {
		return none
	}
	return pin_path_target(node, node.resource)
}

fn overwrite_resolver(mut res resource.Resource, contents string) bool {
	length := u64(contents.len)
	written := res.write(unsafe { nil }, contents.str, 0, length) or { return false }
	return written == i64(length) && (res.stat.size == i64(length) || trim_resolver(mut res, length))
}

fn trim_resolver(mut res resource.Resource, length u64) bool {
	res.grow(unsafe { nil }, length) or { return false }
	return true
}

// Keep the automatic list in a stable inode. An enabled automatic profile
// links the libc pathname to it. Legacy automatic files also receive updates.
// Pin the current pathname across the read and write, so a concurrent admin
// rename cannot cause a DHCP update to truncate the replacement static file.
pub fn publish_dns_config(contents string) bool {
	automatic := pin_resolver_file('/etc/.vinix-dhcp-resolv.conf') or { return false }
	defer { release_path_target(automatic) }
	mut source := automatic.res
	if !overwrite_resolver(mut source, contents) { return false }
	effective := pin_resolver_file('/etc/resolv.conf') or { return false }
	defer { release_path_target(effective) }
	mut current := effective.res
	if voidptr(source) == voidptr(current) { return true }
	mut prefix := [32]u8{}
	length := managed_resolver_header.len
	read := current.read(unsafe { nil }, unsafe { &prefix[0] }, 0, u64(length)) or {
		return false
	}
	if read == length && unsafe { C.memcmp(&prefix[0], managed_resolver_header.str, uint(length)) } == 0 {
		return true
	}
	return overwrite_resolver(mut current, contents)
}
