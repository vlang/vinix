// SPDX-License-Identifier: GPL-2.0-or-later
module sysdisk

import block.partition
import errno
import fs
import fs.btrfs
import initramfs
import lib
import limine
import memory
import sysdisk.disklayout as layout

const system_subvolume = '@vinix'

struct PreparedTarget {
	disk &fs.VFSNode = unsafe { nil }
	pair layout.PreparedPair
}

fn read_prepared_pair(disk &fs.VFSNode, table &layout.Table, mirror &layout.Table, slot layout.PreparedSlot,
	boot_esp layout.Guid) ?layout.PreparedPair {
	sectors := disk_sectors(disk)
	mut mbr := [512]u8{}
	mut primary := layout.Header{}
	mut backup := layout.Header{}
	if !read_disk(disk, &mbr[0], 0, sizeof(mbr)) || !layout.plain_protective_mbr(&mbr, sectors)
		|| !read_disk(disk, &primary, layout.sector_bytes, layout.sector_bytes)
		|| !read_disk(disk, table, layout.table_lba(sectors, false) * layout.sector_bytes, sizeof(layout.Table))
		|| !read_disk(disk, &backup, layout.header_lba(sectors, true) * layout.sector_bytes, layout.sector_bytes)
		|| !read_disk(disk, mirror, layout.table_lba(sectors, true) * layout.sector_bytes, sizeof(layout.Table)) {
		return none
	}
	if boot_esp.matches(layout.Guid{}) {
		if slot == .alternate {
			// An alternate install is only offered on a disk with the original
			// prepared ext2 layout too. Neither original extent is opened.
			original := layout.prepared_pair(primary, table, backup, mirror, sectors)?
			if original.btrfs { return none }
		}
		return layout.prepared_pair_for_slot(primary, table, backup, mirror, sectors, slot)
	}
	for candidate in [layout.PreparedSlot.primary, .alternate]! {
		pair := layout.prepared_pair_for_slot(primary, table, backup, mirror, sectors, candidate) or { continue }
		if pair.esp.id.matches(boot_esp) { return pair }
	}
	return none
}

fn prepared_id(pair layout.PreparedPair) string {
	mut text := lib.new_text(128)
	text.add(if pair.btrfs { 'vinix-iso-btrfs-v1-' } else { 'vinix-iso-partition-v1-' })
	for value in [pair.disk.low, pair.disk.high, pair.esp.id.low, pair.esp.id.high,
		pair.root.id.low, pair.root.id.high]! {
		text.add_radix(value, 16, 16)
	}
	return lib.finish_text(text)
}

fn select_prepared_target(file &limine.LimineFile, mode Mode) ?PreparedTarget {
	disks := whole_disks()
	defer { unsafe { disks.free() } }
	table := table_buffer()
	mirror := table_buffer()
	defer {
		memory.free(table)
		memory.free(mirror)
	}
	mut selected := PreparedTarget{}
	slot := if mode == .install_alternate { layout.PreparedSlot.alternate } else { layout.PreparedSlot.primary }
	for disk in disks {
		if !writable_install_disk(disk) { continue }
		pair := read_prepared_pair(disk, table, mirror, slot, layout.Guid{}) or { continue }
		if pair.btrfs != (mode == .install_btrfs) { continue }
		if is_installer_media(disk, file) or { return none } { continue }
		if selected.disk != unsafe { nil } {
			println('sysdisk: more than one disk matches this partition installation')
			return none
		}
		selected = PreparedTarget{ disk: disk, pair: pair }
	}
	if selected.disk == unsafe { nil } { return none }
	return selected
}

fn install_prepared_partition(mode Mode) Outcome {
	file := limine.kernel_file()
	if !limine.booted_with_uefi64() || file == unsafe { nil } {
		println('sysdisk: partition installation requires booting the ISO in UEFI mode')
		return .in_memory
	}
	target := select_prepared_target(file, mode) or {
		println(match mode {
			.install_btrfs { 'sysdisk: need one valid GPT disk with Vinix Boot and Vinix Btrfs partitions; running from initramfs' }
			.install_alternate { 'sysdisk: need one GPT disk with the original Vinix Boot and Vinix System and a Vinix Boot B and Vinix System B pair; running from initramfs' }
			else { 'sysdisk: need one valid GPT disk with Vinix Boot and Vinix System partitions; running from initramfs' }
		})
		return .in_memory
	}
	result := prepare_partition_installation(target) or {
		println(if mode == .install_btrfs {
			'sysdisk: need an empty EFI partition and initialized, exclusive @vinix/vinix-system.img, or a matching interrupted installation; running from initramfs'
		} else {
			'sysdisk: both prepared partitions must be empty or from this interrupted installation; running from initramfs'
		})
		return .in_memory
	}
	return result
}

fn prepare_partition_installation(target PreparedTarget) ?Outcome {
	pair := target.pair
	esp := partition.ensure_device(target.disk, pair.esp.index, pair.esp.first, pair.esp.count)?
	partition_device := partition.ensure_device(target.disk, pair.root.index, pair.root.first, pair.root.count)?
	root := if pair.btrfs {
		btrfs.open_system_image(partition_device, system_subvolume, layout.min_disk_bytes) or {
			C.kprintf(c'sysdisk: Btrfs system image open failed (errno %llu)\n', errno.get())
			return none
		}
	} else {
		partition_device
	}
	mut accepted := false
	defer { if pair.btrfs && !accepted { btrfs.close_unused_image(root) } }
	id := prepared_id(pair) @[freed]
	defer { unsafe { id.free() } }
	mut seed := [1024]u8{}
	unsafe { C.memcpy(&seed[0], id.str, id.len) }
	mut observed := [1024]u8{}
	if !read_disk(root, &observed[0], 0, sizeof(observed)) { return none }
	pending := unsafe { C.memcmp(&seed[0], &observed[0], sizeof(seed)) } == 0
	if !pending && (!blank(esp) || !blank(root) || !blank_interior(esp) || !blank_interior(root)) {
		return none
	}
	if !initramfs.has_system_archive() { panic('sysdisk: the ISO has no system archive') }
	image := initramfs.disk_boot_archive(layout.root_start * layout.sector_bytes) or {
		panic('sysdisk: the ISO has no valid boot image')
	}
	defer { image.release() }
	accepted = true
	// The seed binds any retry to these exact GPT identities. Record it before
	// writing the ESP; neither partition can be mistaken for blank afterward.
	if !pending && (!write_disk(root, &seed[0], 0, sizeof(seed)) || !flush_disk(root)) {
		panic('sysdisk: could not record the pending partition installation')
	}
	report('sysdisk: installing UEFI boot files on', esp, '')
	for offset := u64(0); offset < layout.esp_bytes; offset += transfer_bytes {
		address := voidptr(u64(image.address) + layout.esp_start * layout.sector_bytes + offset)
		if !write_disk(esp, address, offset, transfer_bytes) {
			panic('sysdisk: failed to write the EFI partition; retry from the ISO')
		}
	}
	if !flush_disk(esp) { panic('sysdisk: failed to flush the EFI partition; retry from the ISO') }
	if pair.btrfs {
		report('sysdisk: installing the system in @vinix on', partition_device, '')
	} else {
		report('sysdisk: installing the system on', root, '')
	}
	provision_partition(root, &seed, id, !pair.btrfs) or {
		panic('sysdisk: failed to install the system partition; retry from the ISO')
	}
	println('sysdisk: installed; remove the ISO or USB before the next boot')
	return .installed
}

fn mount_prepared_installation(disks []&fs.VFSNode, table &layout.Table, disk_id layout.Guid, esp_id layout.Guid) bool {
	if disk_id.matches(layout.Guid{}) || esp_id.matches(layout.Guid{}) { return false }
	mirror := table_buffer()
	defer { memory.free(mirror) }
	mut selected := PreparedTarget{}
	for disk in disks {
		if !writable_install_disk(disk) { continue }
		pair := read_prepared_pair(disk, table, mirror, .primary, esp_id) or { continue }
		if !pair.disk.matches(disk_id) { continue }
		if selected.disk != unsafe { nil } { return false }
		selected = PreparedTarget{ disk: disk, pair: pair }
	}
	if selected.disk == unsafe { nil } { return false }
	pair := selected.pair
	device := partition.ensure_device(selected.disk, pair.root.index, pair.root.first, pair.root.count) or { return false }
	root := if pair.btrfs {
		btrfs.open_system_image(device, system_subvolume, layout.min_disk_bytes) or {
			panic('sysdisk: could not safely open @vinix/vinix-system.img')
		}
	} else {
		device
	}
	mut boot_area := [1024]u8{}
	if !read_disk(root, &boot_area[0], 0, sizeof(boot_area)) { return false }
	for byte in boot_area {
		if byte != 0 {
			panic('sysdisk: partition installation unfinished; retry from the ISO')
		}
	}
	id := prepared_id(pair) @[freed]
	defer { unsafe { id.free() } }
	mount_provisioned_partition(root, id) or { return false }
	if pair.btrfs {
		report('sysdisk: running from the installed @vinix subvolume on', device, '')
	} else {
		fs.record_prepared_slot(id)
		report('sysdisk: running from the installed SSD partition on', device, '')
	}
	return true
}
