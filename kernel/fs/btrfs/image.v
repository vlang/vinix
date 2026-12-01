// SPDX-License-Identifier: GPL-2.0-or-later
module btrfs

import errno
import event.eventstruct
import fs
import katomic
import klock
import memory
import resource
import security
import stat

const system_image = 'vinix-system.img'

struct ImageRange {
	offset   u64
	physical u64
mut:
	length u64
}

struct ImageDevice {
pub mut:
	stat     stat.Stat
	refcount int
	l        klock.Lock
	event    eventstruct.Event
	status   int
	can_mmap bool
mut:
	backing &resource.Resource
	ranges  []ImageRange
	pin     int
}

struct ImageCheck {
	volume  &Volume
	inode   Inode
	extents Tree
	devices Tree
	scratch &u8
mut:
	offset u64
	ranges []ImageRange
}

fn has_checksum(_ voidptr, _ Item) ?bool {
	return false
}

fn (check &ImageCheck) validate_extent(item Item, extent Extent) ?u64 {
	v := check.volume
	if extent.kind != 1 || extent.logical == 0 || extent.generation <= check.inode.root.last_snapshot
		|| extent.generation > v.generation || extent.skip != 0 || extent.length != extent.disk_bytes
		|| item.key.offset != check.offset || extent.length > u64(check.inode.st.size) - check.offset {
		errno.set(errno.eopnotsupp)
		return none
	}
	extent_record := v.exact(check.extents, Key{extent.logical, extent_item, extent.disk_bytes}, check.scratch)?
	// Require one inline data reference to this exact inode and file offset.
	p := extent_record.data
	if extent_record.size != 53 || le64(p) != 1 || le64(at(p, 8)) <= check.inode.root.last_snapshot
		|| le64(at(p, 16)) != 1 || get8(p, 24) != 178 || le64(at(p, 25)) != check.inode.root.tree.owner
		|| le64(at(p, 33)) != check.inode.id || le64(at(p, 41)) != item.key.offset || le32(at(p, 49)) != 1 {
		errno.set(errno.eopnotsupp)
		return none
	}
	before := v.checksum_record(extent.logical, check.scratch)?
	if before.data != unsafe { nil } && (extent.logical - before.key.offset) / v.sector < before.size / 4 {
		errno.set(errno.eopnotsupp)
		return none
	}
	query := Scan{Key{checksum_object, checksum_item, extent.logical}, Key{checksum_object, checksum_item, extent.logical + extent.length - 1}, has_checksum, unsafe { nil }}
	if !v.scan(v.checksums, unsafe { &query })? {
		errno.set(errno.eopnotsupp)
		return none
	}
	chunk := v.chunk(extent.logical, false)?
	delta := extent.logical - chunk.start
	if chunk.flags != data_chunk || extent.length > chunk.length - delta {
		errno.set(errno.eopnotsupp)
		return none
	}
	device_record := v.exact(check.devices, Key{v.devid, device_extent, chunk.physical}, check.scratch)?
	q := device_record.data
	if device_record.size != 48 || le64(q) != 3 || le64(at(q, 8)) != chunk_object
		|| le64(at(q, 16)) != chunk.start || le64(at(q, 24)) != chunk.length {
		errno.set(errno.eio)
		return none
	}
	// Linux can leave the legacy chunk UUID zero on new device extents.
	if (le64(at(q, 32)) != 0 || le64(at(q, 40)) != 0)
		&& !same_bytes(at(q, 32), &v.chunk_uuid[0], 16) {
		errno.set(errno.eio)
		return none
	}
	physical := chunk.physical + delta
	for mirror in [super_offset, u64(64) << 20, u64(256) << 30]! {
		if physical < mirror + super_bytes && mirror < physical + extent.length {
			errno.set(errno.eio)
			return none
		}
	}
	return physical
}

fn check_image_item(context voidptr, item Item) ?bool {
	mut check := unsafe { &ImageCheck(context) }
	extent := check.volume.extent(item)?
	physical := check.validate_extent(item, extent)?
	i := check.ranges.len - 1
	if i >= 0 && check.ranges[i].physical + check.ranges[i].length == physical {
		check.ranges[i].length += extent.length
	} else {
		if check.ranges.len == 65536 {
			errno.set(errno.eopnotsupp)
			return none
		}
		check.ranges << ImageRange{ offset: check.offset, physical: physical, length: extent.length }
	}
	check.offset += extent.length
	return true
}

fn (v &Volume) validate_image_superblocks(p &u8) ? {
	// A stale primary must never authorize writes against a newer allocation
	// tree. Refuse a valid newer mirror rather than recovering a writable view.
	for offset in [u64(64) << 20, u64(256) << 30]! {
		if offset >= v.bytes || super_bytes > v.bytes - offset { continue }
		if !v.disk_read(p, offset, super_bytes) {
			errno.set(errno.eio)
			return none
		}
		if le64(at(p, 64)) == u64(0x4d5f53665248425f) && le16(at(p, 196)) == 0
			&& le64(at(p, 48)) == offset && le32(p) == ~crc32c(u32(-1), at(p, 32), super_bytes - 32)
			&& (!same_bytes(at(p, 32), &v.fsid[0], 16) || le64(at(p, 72)) > v.generation
				|| (le64(at(p, 72)) == v.generation && le64(at(p, 96)) != 0)) {
			errno.set(errno.eio)
			return none
		}
	}
}

// The system image is a deliberately initialized, unshared NOCOW file. Its
// fixed mapping is checked in full before exposing any writable block I/O.
pub fn open_system_image(device &fs.VFSNode, subvol string, minimum u64) ?&fs.VFSNode {
	mut backend := unsafe { device.resource }
	if resource.backend_is_read_only(mut backend) {
		errno.set(errno.erofs)
		return none
	}
	identity := resource.block_identity(mut backend)
	token := security.pin_file_backing(identity)?
	mut keep := false
	defer { if !keep { security.unpin_file_backing(token) } }
	mut volume := &Volume{ device: unsafe { device } }
	defer { memory.free(volume) }
	volume.load()?
	root := volume.subvolume(subvol)?
	if !volume.write_features || volume.sector != 4096 || root.tree.owner < first_free_object
		|| root.flags & 1 != 0 {
		errno.set(errno.eopnotsupp)
		return none
	}
	loc := volume.lookup(root.tree, root.inode, system_image)?
	if loc.kind != inode_item || loc.offset != 0 {
		errno.set(errno.einval)
		return none
	}
	inode := volume.inode(root, loc.object, 0)?
	constraints := inode_readonly | inode_immutable | inode_append | inode_compress
	if !stat.isreg(inode.st.mode) || inode.st.nlink != 1 || u64(inode.st.size) < minimum
		|| u64(inode.st.size) % volume.sector != 0
		|| inode.flags & (inode_nodatasum | inode_nodatacow | constraints) != inode_nodatasum | inode_nodatacow {
		errno.set(errno.eopnotsupp)
		return none
	}
	scratch := unsafe { &u8(memory.malloc(volume.nodesize)) }
	if scratch == unsafe { nil } {
		errno.set(errno.enomem)
		return none
	}
	defer { memory.free(scratch) }
	volume.validate_image_superblocks(scratch)?
	mut check := ImageCheck{
		volume:  volume
		inode:   inode
		extents: (volume.read_root(2)?).tree
		devices: (volume.read_root(4)?).tree
		scratch: scratch
		ranges:  []ImageRange{cap: 32}
	}
	check.ranges.flags |= .noslices
	defer { if !keep { unsafe { check.ranges.free() } } }
	query := Scan{Key{inode.id, file_extent, 0}, Key{inode.id, file_extent, u64(-1)}, check_image_item, unsafe { &check }}
	volume.scan(root.tree, unsafe { &query })?
	if check.offset != u64(inode.st.size) {
		errno.set(errno.eopnotsupp)
		return none
	}
	mut image := &ImageDevice{
		stat:     stat.Stat{ size: inode.st.size, blksize: device.resource.stat.blksize, mode: stat.ifblk | 0o600 }
		backing:  backend
		refcount: 1
		ranges:   check.ranges
		pin:      token
	}
	mut node := fs.create_node(unsafe { nil }, unsafe { nil }, system_image, false)
	node.resource = &resource.Resource(image)
	keep = true
	return node
}

// The caller may release a rejected target before an inner filesystem has
// opened it. An accepted target stays pinned for the lifetime of the boot.
pub fn close_unused_image(node &fs.VFSNode) {
	mut backend := unsafe { node.resource }
	backend.unref(unsafe { nil }) or {}
	memory.free(backend)
	memory.free(node)
}

fn (image &ImageDevice) block_identity() resource.BlockIdentity {
	mut backend := image.backing
	// Policy covers the partition behind the file, including whole-disk aliases.
	return resource.block_identity(mut backend)
}

fn (image &ImageDevice) range_for(offset u64) int {
	mut lo := 0
	mut hi := image.ranges.len
	for lo + 1 < hi {
		mid := lo + (hi - lo) / 2
		if offset < image.ranges[mid].offset { hi = mid } else { lo = mid }
	}
	return lo
}

fn (mut image ImageDevice) transfer(buffer voidptr, offset u64, count u64, write bool) ?i64 {
	size := u64(image.stat.size)
	if offset > size || count > size - offset {
		errno.set(errno.eio)
		return none
	}
	if count == 0 { return 0 }
	p := unsafe { &u8(buffer) }
	mut done := u64(0)
	for i in image.range_for(offset) .. image.ranges.len {
		r := image.ranges[i]
		delta := offset + done - r.offset
		length := if r.length - delta < count - done { r.length - delta } else { count - done }
		physical := r.physical + delta
		got := if write {
			image.backing.write(unsafe { nil }, at(p, done), physical, length)?
		} else {
			image.backing.read(unsafe { nil }, at(p, done), physical, length)?
		}
		if got != i64(length) {
			errno.set(errno.eio)
			return none
		}
		done += length
		if done == count { return i64(done) }
	}
	errno.set(errno.eio)
	return none
}

fn (mut image ImageDevice) read(_ voidptr, buffer voidptr, offset u64, count u64) ?i64 {
	return image.transfer(buffer, offset, count, false)
}

fn (mut image ImageDevice) write(_ voidptr, buffer voidptr, offset u64, count u64) ?i64 {
	return image.transfer(buffer, offset, count, true)
}

fn (mut image ImageDevice) sync(_ voidptr) ? {
	resource.sync_resource(mut image.backing, unsafe { nil })?
}

fn (mut image ImageDevice) grow(_ voidptr, _ u64) ? {
	errno.set(errno.einval)
	return none
}

fn (mut image ImageDevice) ioctl(handle voidptr, request u64, arg voidptr) ?int {
	return resource.default_ioctl(handle, request, arg)
}

fn (mut image ImageDevice) unref(_ voidptr) ? {
	if !katomic.dec(mut &image.refcount) {
		security.unpin_file_backing(image.pin)
		unsafe { image.ranges.free() }
		memory.free(image)
	}
}

fn (mut image ImageDevice) link(_ voidptr) ? {
	errno.set(errno.eperm)
	return none
}

fn (mut image ImageDevice) unlink(_ voidptr) ? {
	errno.set(errno.eperm)
	return none
}

fn (mut image ImageDevice) mmap(_ voidptr, _ u64, _ int) voidptr { return unsafe { nil } }
