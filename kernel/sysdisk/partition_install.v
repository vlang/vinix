// SPDX-License-Identifier: GPL-2.0-or-later
module sysdisk

import fs
import fs.ext2
import initramfs
import pagecache
import resource
import stat
import sysdisk.disklayout

// The macOS profile writes this identifier and zero padding to the newly
// allocated partition. The same identifier announces support to the host.
const partition_seed = 'VINIX-SSD-PROVISION-V1'
const partition_install_id = 'vinix-ssd-v1'

// The caller has already resolved and authorized the exact writable partition.
// A pending seed permits a retry after an interrupted first boot. After it is
// retired, a damaged or foreign filesystem fails closed instead of formatting.
pub fn install_or_mount_partition(device &fs.VFSNode) ?Outcome {
	mut backend := device.resource
	if u64(backend.stat.size) < disklayout.min_disk_bytes || resource.backend_is_read_only(mut backend) {
		return none
	}
	mut boot_area := [1024]u8{}
	if !read_disk(device, &boot_area[0], 0, sizeof(boot_area)) {
		return none
	}
	mut pending := true
	mut cleared := true
	for i in 0 .. boot_area.len {
		expected := if i < partition_seed.len { partition_seed[i] } else { u8(0) }
		pending = pending && boot_area[i] == expected
		cleared = cleared && boot_area[i] == 0
	}
	if !pending && !cleared {
		return none
	}
	if pending {
		println('sysdisk: preparing VINIX-SSD-PROVISION-V1; keep the Mac connected to power')
		return provision_partition(device, &boot_area, partition_install_id, false)
	}
	mount_provisioned_partition(device, partition_install_id)?
	println('sysdisk: running from the SSD partition')
	return .booted
}

fn mount_provisioned_partition(device &fs.VFSNode, id string) ? {
	mut root := open_root(device)?
	installed := read_id(root)
	defer { unsafe { installed.free() } }
	if installed != id || !fs.install_disk_root(mut root) {
		return none
	}
}

fn provision_partition(device &fs.VFSNode, boot_area &[1024]u8, id string, retain_source bool) ?Outcome {
	if !initramfs.has_system_archive() || !ext2.format_with_boot_area(device, 'vinix', boot_area) {
		return none
	}
	mut filesystem, ok := ext2.ext2_init(device)
	if !ok {
		return none
	}
	mut root := ext2.ext2_root(mut filesystem)?
	if !fs.install_empty_disk_root(mut root) {
		return none
	}
	if retain_source {
		initramfs.install_prepared_ext2()
	} else {
		initramfs.install('')
	}
	init := fs.get_node(root, '/sbin/init', true)?
	if !stat.isreg(init.resource.stat.mode) || init.resource.stat.mode & 0o111 == 0
		|| init.resource.stat.size <= 0 || !pagecache.sync_all() || !write_id(id)
		|| !pagecache.sync_all() {
		return none
	}
	filesystem.clear_boot_area()?
	println('sysdisk: SSD installation complete')
	return .installed
}
