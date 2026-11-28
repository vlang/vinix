module partition

import memory
import stat
import klock
import event.eventstruct
import resource
import lib
import fs
import errno
import katomic

const gpt_signature = u64(0x5452415020494645)

struct Partition {
pub mut:
	stat     stat.Stat
	refcount int
	l        klock.Lock
	event    eventstruct.Event
	status   int
	can_mmap bool

	parent_device &resource.Resource
	device_offset u64
	sector_cnt    u64
	identity resource.BlockIdentity
}

@[packed]
struct MBRPartition {
pub mut:
	drive_status   u8
	starting_chs   [3]u8
	partition_type u8
	ending_chs     [3]u8
	starting_lba   u32
	sector_cnt     u32
}

struct GPTPartitionEntry {
pub mut:
	partition_type_guid [2]u64
	partition_guid      [2]u64
	starting_lba        u64
	last_lba            u64
	flags               u64
	name                [9]u64
}

@[packed]
struct GPTPartitionTableHDR {
pub mut:
	identifier            u64
	version               u32
	hdr_size              u32
	checksum              u32
	reserved0             u32
	hdr_lba               u64
	alt_hdr_lba           u64
	first_block           u64
	last_block            u64
	guid                  [2]u64
	partition_array_lba   u64
	partition_entry_cnt   u32
	partition_entry_size  u32
	crc32_partition_array u32
}

fn (this &Partition) block_identity() resource.BlockIdentity { return this.identity }

fn (mut this Partition) read_only_backend() bool { return resource.backend_is_read_only(mut this.parent_device) }

fn (mut this Partition) block_status() resource.BlockStatus {
	mut result := resource.block_status(mut this.parent_device) or { return resource.BlockStatus{version: 0} }
	result.bytes = u64(this.stat.size)
	result.sector = u64(this.stat.blksize)
	result.disk_id = this.identity.disk_id
	result.start = this.identity.start
	result.flags |= resource.block_parent_counters
	return result
}

fn partition_identity(parent resource.BlockIdentity, offset u64, length u64) resource.BlockIdentity {
	if !parent.valid() || offset > parent.length || length > parent.length - offset {
		return resource.BlockIdentity{is_block: true}
	}
	return resource.BlockIdentity{is_block: true, disk_id: parent.disk_id, start: parent.start + offset, length: length}
}

fn (mut this Partition) write(handle voidptr, buffer voidptr, loc u64, count u64) ?i64 {
	if (count + loc) > (this.sector_cnt * this.parent_device.stat.blksize) {
		return none
	}

	return this.parent_device.write(handle, buffer, loc + this.device_offset, count)
}

fn (mut this Partition) read(handle voidptr, buffer voidptr, loc u64, count u64) ?i64 {
	if (count + loc) > (this.sector_cnt * this.parent_device.stat.blksize) {
		return none
	}

	return this.parent_device.read(handle, buffer, loc + this.device_offset, count)
}

fn (mut this Partition) ioctl(handle voidptr, request u64, argp voidptr) ?int {
	return this.parent_device.ioctl(handle, request, argp)
}

// A partition has no separate write cache. Its persistence barrier is the
// parent's, including errors from the hardware cache flush.
fn (mut this Partition) sync(handle voidptr) ? {
	resource.sync_resource(mut this.parent_device, handle)?
}

fn (mut this Partition) discard(offset u64, bytes u64) ? {
	if !resource.discard_range_valid(u64(this.stat.size), u64(this.stat.blksize), offset, bytes) {
		errno.set(errno.einval); return none
	}
	if resource.backend_is_read_only(mut this.parent_device) { errno.set(errno.erofs); return none }
	resource.discard_resource(mut this.parent_device, this.device_offset + offset, bytes)?
}

fn (mut this Partition) unref(_handle voidptr) ? {
	katomic.dec(mut &this.refcount)
}

fn (mut this Partition) link(_handle voidptr) ? {
}

fn (mut this Partition) unlink(_handle voidptr) ? {
}

fn (mut this Partition) grow(handle voidptr, new_size u64) ? {
	return this.parent_device.grow(handle, new_size)
}

fn (mut this Partition) mmap(handle voidptr, page u64, flags int) voidptr {
	return this.parent_device.mmap(handle, page, flags)
}

// The device name of partition `index`: the device's own and the number. The
// device node keeps it as its name.
fn partition_name(prefix string, index int) string {
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(prefix.len + 20) }
	text.add(prefix)
	text.add_decimal(i64(index))
	return text.str()
}

fn publish(parent &resource.Resource, name string, first u64, count u64) {
	mut parent_device := unsafe { parent }
	sector := u64(parent_device.stat.blksize)
	mut part := &Partition{
		refcount: 1
		device_offset: first * sector
		sector_cnt: count
		parent_device: unsafe { parent }
	}
	part.stat.blocks = count
	part.stat.blksize = parent_device.stat.blksize
	part.stat.size = count * sector
	part.identity = partition_identity(resource.block_identity(mut parent_device), part.device_offset,
		u64(part.stat.size))
	part.stat.rdev = resource.create_dev_id()
	part.stat.mode = 0o600 | stat.ifblk
	fs.devtmpfs_add_device(part, name)
}

// The ISO installer replaces the table before any process can open these
// nodes. Drop the old extents before publishing nodes from the new table.
pub fn remove_boot_partitions(disk &fs.VFSNode) bool {
	dev := fs.devtmpfs_get_root()
	mut old := []&fs.VFSNode{} @[freed]
	defer { unsafe { old.free() } }
	for _, node in dev.children {
		if node.resource == unsafe { nil } { continue }
		part := node.resource
		if part is Partition && voidptr(part.parent_device) == voidptr(disk.resource) {
			old << node
		}
	}
	for node in old {
		if !fs.devtmpfs_remove_device(node.name, node.resource) { return false }
	}
	return true
}

// Whether a device node is a partition of another device, however its driver
// named it: sd0-1 on SATA, nvme0n1p1 on NVMe.
pub fn is_partition(node &fs.VFSNode) bool {
	if node.resource == unsafe { nil } { return false }
	part := node.resource
	return part is Partition
}

// Publish an extent from a table the caller has already validated. The disk
// driver may have published this same partition earlier in the boot.
pub fn ensure_device(disk &fs.VFSNode, index int, first u64, count u64) ?&fs.VFSNode {
	mut parent := unsafe { disk.resource }
	sector := u64(parent.stat.blksize)
	if sector == 0 || count == 0 || first > u64(parent.stat.size) / sector
		|| count > u64(parent.stat.size) / sector - first {
		return none
	}
	dev := fs.get_node(vfs_root, '/dev', true) or { return none }
	// The driver names what it finds itself; look for the extent, not a name.
	for _, node in dev.children {
		if node.resource == unsafe { nil } { continue }
		part := node.resource
		if part is Partition && voidptr(part.parent_device) == voidptr(disk.resource)
			&& part.device_offset == first * sector && part.sector_cnt == count {
			return node
		}
	}
	// Name a new one as the disk's driver would: NVMe puts a `p` between the
	// namespace and the number, as Linux does; the others a dash.
	separator := if disk.name.starts_with('nvme') { 'p' } else { '-' }
	prefix := '${disk.name}${separator}' @[freed]
	defer { unsafe { prefix.free() } }
	name := partition_name(prefix, index) @[freed]
	if existing := fs.get_node(dev, name, false) {
		unsafe { name.free() }
		mut child := unsafe { existing.resource }
		actual := resource.block_identity(mut child)
		wanted := partition_identity(resource.block_identity(mut parent), first * sector, count * sector)
		if !actual.valid() || actual.disk_id != wanted.disk_id || actual.start != wanted.start
			|| actual.length != wanted.length {
			return none
		}
		return existing
	}
	publish(parent, name, first, count)
	return fs.get_node(dev, name, false)
}

// Every partition found keeps `parent` for good, so it must be the device's
// interface box, made once and never freed: the one its device node holds.
// A `mut resource.Resource` argument cannot be kept: for a concrete device V
// passes the address of an interface it builds in the caller's frame, which
// is gone when the caller returns. Partitions holding that address worked
// until something reused the stack, and then the first read through one --
// hibernate's look at every disk's first block -- panicked with "interface
// method resource__Resource.read not implemented".
pub fn scan_partitions(parent &resource.Resource, prefix string) int {
	mut parent_device := unsafe { parent }
	lba_buffer := memory.malloc(u64(parent_device.stat.blksize))
	defer { memory.free(lba_buffer) }

	parent_device.read(0, lba_buffer, u64(parent_device.stat.blksize), u64(parent_device.stat.blksize)) or {
		print('block: unable to read from device\n')
		return -1
	}

	gpt_hdr := unsafe { *&GPTPartitionTableHDR(lba_buffer) }

	if gpt_hdr.identifier == gpt_signature {
		entry_list_lba := gpt_hdr.partition_array_lba
		entry_cnt := gpt_hdr.partition_entry_cnt
		entry_list_size := lib.align_up(sizeof(GPTPartitionEntry) * entry_cnt, u64(parent_device.stat.blksize))

		if gpt_hdr.partition_entry_size != sizeof(GPTPartitionEntry) {
			print('gpt: fatal parsing error\n')
			return -1
		}

		partition_entry_buffer := memory.malloc(entry_list_size)
		defer { memory.free(partition_entry_buffer) }

		parent_device.read(0, partition_entry_buffer, u64(entry_list_lba * parent_device.stat.blksize),
			entry_list_size) or {
			print('block: unable to read from device\n')
			return -1
		}

		partition_entry_list := unsafe { &GPTPartitionEntry(partition_entry_buffer) }

		for i := 0; i < entry_cnt; i++ {
			partition_entry := unsafe { &GPTPartitionEntry(&partition_entry_list[i]) }

			if partition_entry.partition_type_guid[0] == 0
				&& partition_entry.partition_type_guid[1] == 0 {
				continue
			}
			sectors := gpt_sector_count(partition_entry.starting_lba, partition_entry.last_lba,
				u64(parent_device.stat.size) / u64(parent_device.stat.blksize)) or { continue }

			C.kprintf(c'gpt: partition detected [start: %llx sector cnt: %llu]\n',
				partition_entry.starting_lba * parent_device.stat.blksize, sectors)
			publish(parent, partition_name(prefix, i), partition_entry.starting_lba, sectors)
		}

		return 0
	}

	parent_device.read(0, lba_buffer, 0, u64(parent_device.stat.blksize)) or {
		print('block: unable to read from device\n')
		return -1
	}

	mbr_signature := unsafe { &u16(lba_buffer)[255] }

	if mbr_signature == 0xaa55 {
		partitions := unsafe { &MBRPartition(u64(lba_buffer) + 0x1be) }

		for i := 0; i < 4; i++ {
			if unsafe { partitions[i].partition_type } == 0
				|| unsafe { partitions[i].partition_type } == 0xee {
				continue
			}

			partition_entry := unsafe { &MBRPartition(&partitions[i]) }

			C.kprintf(c'mbr: partition detected [start: %llx sector cnt: %llu]\n',
				u64(partition_entry.starting_lba) * parent_device.stat.blksize, u64(partition_entry.sector_cnt))
			publish(parent, partition_name(prefix, i), partition_entry.starting_lba, partition_entry.sector_cnt)
		}

		return 0
	}

	return -1
}
