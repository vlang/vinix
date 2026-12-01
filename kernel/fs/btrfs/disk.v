// SPDX-License-Identifier: GPL-2.0-or-later
module btrfs

import errno
import fs
import memory

// On-disk keys and offsets follow Linux's uapi/linux/btrfs_tree.h.
const inode_item = u8(1)
const directory_item = u8(84)
const directory_index = u8(96)
const file_extent = u8(108)
const checksum_item = u8(128)
const root_item = u8(132)
const extent_item = u8(168)
const device_extent = u8(204)
const chunk_item = u8(228)
const chunk_object = u64(256)
const checksum_object = u64(-10)
const super_offset = u64(65536)
const super_bytes = 4096
const header_bytes = 101
const leaf_item_bytes = 25
const pointer_bytes = 33
const max_level = u8(7)
const data_chunk = u64(1)
const system_chunk = u64(2)
const metadata_chunk = u64(4)
const duplicate_chunk = u64(32)
const max_i64 = u64(0x7fff_ffff_ffff_ffff)

struct Key {
	object u64
	kind   u8
	offset u64
}

fn (a Key) before(b Key) bool {
	if a.object != b.object { return a.object < b.object }
	if a.kind != b.kind { return a.kind < b.kind }
	return a.offset < b.offset
}

fn key(p &u8) Key {
	return Key{le64(p), get8(p, 8), le64(at(p, 9))}
}

fn at(p &u8, offset u64) &u8 {
	return unsafe { p + offset }
}

fn get8(p &u8, offset u64) u8 {
	return unsafe { p[offset] }
}

fn le16(p &u8) u16 {
	mut value := u16(0)
	unsafe { C.memcpy(&value, p, 2) }
	return value
}

fn le32(p &u8) u32 {
	mut value := u32(0)
	unsafe { C.memcpy(&value, p, 4) }
	return value
}

fn le64(p &u8) u64 {
	mut value := u64(0)
	unsafe { C.memcpy(&value, p, 8) }
	return value
}

fn same_bytes(a &u8, b &u8, size u64) bool {
	return unsafe { C.memcmp(a, b, size) } == 0
}

fn crc32c(seed u32, p &u8, size u64) u32 {
	// Reflected Castagnoli polynomial, four bits at a time.
	table := [u32(0), 0x105ec76f, 0x20bd8ede, 0x30e349b1, 0x417b1dbc, 0x5125dad3, 0x61c69362,
		0x7198540d, 0x82f63b78, 0x92a8fc17, 0xa24bb5a6, 0xb21572c9, 0xc38d26c4, 0xd3d3e1ab, 0xe330a81a,
		0xf36e6f75]!
	mut value := seed
	for i in 0 .. size {
		value ^= u32(get8(p, i))
		value = (value >> 4) ^ table[value & 15]
		value = (value >> 4) ^ table[value & 15]
	}
	return value
}

struct Tree {
	logical    u64
	generation u64
	level      u8
	owner      u64
}

struct Chunk {
	start    u64
	length   u64
	flags    u64
	physical u64
	mirror   u64
}

struct Volume {
	device &fs.VFSNode
mut:
	bytes          u64
	used           u64
	sector         u64
	nodesize       u64
	devid          u64
	generation     u64
	fsid           [16]u8
	device_uuid    [16]u8
	chunk_uuid     [16]u8
	roots          Tree
	chunks         Tree
	checksums      Tree
	system         [25]Chunk
	system_count   int
	write_features bool
}

fn (v &Volume) disk_read(buf voidptr, offset u64, size u64) bool {
	if offset > v.bytes || size > v.bytes - offset { return false }
	mut backing := unsafe { v.device.resource }
	n := backing.read(unsafe { nil }, buf, offset, size) or { return false }
	return n == i64(size)
}

fn (mut v Volume) load() ? {
	device_sector := u64(v.device.resource.stat.blksize)
	if v.device.resource.stat.size < i64(super_offset + super_bytes)
		|| device_sector == 0 || super_bytes % device_sector != 0 {
		errno.set(errno.einval)
		return none
	}
	v.bytes = u64(v.device.resource.stat.size)
	p := unsafe { &u8(memory.malloc(super_bytes)) }
	if p == unsafe { nil } {
		errno.set(errno.enomem)
		return none
	}
	defer { memory.free(p) }
	if !v.disk_read(p, super_offset, super_bytes) || le64(at(p, 64)) != u64(0x4d5f53665248425f) {
		errno.set(errno.einval)
		return none
	}
	if le16(at(p, 196)) != 0 {
		errno.set(errno.eopnotsupp)
		return none
	}
	if le32(p) != ~crc32c(u32(-1), at(p, 32), super_bytes - 32)
		|| le64(at(p, 48)) != super_offset {
		errno.set(errno.eio)
		return none
	}
	// Single-device, committed volumes with the conventional extent/checksum
	// trees. Compression bits describe possible file encodings.
	incompat := le64(at(p, 188))
	supported := u64(0x37f) // bits 0–6 and 8–9
	if le64(at(p, 136)) != 1 || le64(at(p, 96)) != 0
		|| le64(at(p, 56)) & ~u64(1) != 0 || incompat & ~supported != 0 {
		errno.set(errno.eopnotsupp)
		return none
	}
	v.write_features = le64(at(p, 180)) & ~u64(3) == 0 && le64(at(p, 172)) == 0
	v.sector = le32(at(p, 144))
	v.nodesize = le32(at(p, 148))
	total := le64(at(p, 112))
	v.used = le64(at(p, 120))
	v.generation = le64(at(p, 72))
	if v.sector < 4096 || v.sector > 65536 || v.sector & (v.sector - 1) != 0
		|| v.nodesize < v.sector || v.nodesize > 65536 || v.nodesize & (v.nodesize - 1) != 0
		|| total > v.bytes || v.used > total || v.generation == 0 {
		errno.set(errno.eio)
		return none
	}
	v.bytes = total
	v.devid = le64(at(p, 201))
	unsafe {
		C.memcpy(&v.fsid[0], at(p, 32), 16)
		C.memcpy(&v.device_uuid[0], at(p, 267), 16)
	}
	v.roots = Tree{le64(at(p, 80)), v.generation, get8(p, 198), 1}
	v.chunks = Tree{le64(at(p, 88)), le64(at(p, 164)), get8(p, 199), 3}
	array_len := u64(le32(at(p, 160)))
	if array_len > 2048 || v.chunks.level > max_level || v.roots.level > max_level {
		errno.set(errno.eio)
		return none
	}
	mut i := u64(0)
	for i < array_len {
		entry := at(p, 811 + i)
		if array_len - i < 17 + 80 || v.system_count == v.system.len {
			errno.set(errno.eio)
			return none
		}
		k := key(entry)
		length := u64(48) + u64(le16(at(entry, 17 + 44))) * 32
		if k.object != chunk_object || k.kind != chunk_item || length > array_len - i - 17 {
			errno.set(errno.eio)
			return none
		}
		chunk := v.parse_chunk(k.offset, at(entry, 17), length)?
		if chunk.flags & system_chunk == 0 {
			errno.set(errno.eio)
			return none
		}
		v.system[v.system_count] = chunk
		v.system_count++
		i += 17 + length
	}
	// The chunk tree itself is addressed solely through the system array.
	if !v.read_tree_block(v.chunks, p, super_bytes, true)? {
		errno.set(errno.eio)
		return none
	}
	unsafe { C.memcpy(&v.chunk_uuid[0], at(p, 64), 16) }
	v.checksums = (v.read_root(7)?).tree
	if v.checksums.logical == 0 { return none }
}

fn (v &Volume) parse_chunk(start u64, p &u8, size u64) ?Chunk {
	if size < 80 || le64(at(p, 8)) != 2 {
		errno.set(errno.eio)
		return none
	}
	flags := le64(at(p, 24))
	count := le16(at(p, 44))
	if flags & ~u64(data_chunk | system_chunk | metadata_chunk | duplicate_chunk) != 0
		|| flags & 7 == 0 || count != (if flags & duplicate_chunk != 0 { u16(2) } else { u16(1) })
		|| size != 48 + u64(count) * 32 {
		errno.set(errno.eopnotsupp)
		return none
	}
	length := le64(p)
	if length == 0 || start % v.sector != 0 || length % v.sector != 0 || length > u64(-1) - start {
		errno.set(errno.eio)
		return none
	}
	mut physical := [2]u64{}
	for i in 0 .. int(count) {
		stripe := at(p, 48 + u64(i) * 32)
		offset := le64(at(stripe, 8))
		if le64(stripe) != v.devid || !same_bytes(at(stripe, 16), &v.device_uuid[0], 16)
			|| offset % v.sector != 0 || offset == 0 || offset >= v.bytes || length > v.bytes - offset {
			errno.set(errno.eio)
			return none
		}
		physical[i] = offset
	}
	if count == 2 && physical[0] < physical[1] + length && physical[1] < physical[0] + length {
		errno.set(errno.eio)
		return none
	}
	return Chunk{start, length, flags, physical[0], physical[1]}
}

fn (v &Volume) chunk(logical u64, system bool) ?Chunk {
	if system {
		for i in 0 .. v.system_count {
			chunk := v.system[i]
			if logical >= chunk.start && logical - chunk.start < chunk.length { return chunk }
		}
		errno.set(errno.eio)
		return none
	}
	p := unsafe { &u8(memory.malloc(v.nodesize)) }
	if p == unsafe { nil } {
		errno.set(errno.enomem)
		return none
	}
	defer { memory.free(p) }
	item := v.floor(v.chunks, Key{chunk_object, chunk_item, logical}, p)?
	if item.key.object != chunk_object || item.key.kind != chunk_item {
		errno.set(errno.eio)
		return none
	}
	chunk := v.parse_chunk(item.key.offset, item.data, item.size)?
	if logical - chunk.start >= chunk.length {
		errno.set(errno.eio)
		return none
	}
	return chunk
}

fn (v &Volume) tree_block_valid(tree Tree, p &u8) bool {
	if le64(at(p, 48)) != tree.logical || le64(at(p, 80)) != tree.generation
		|| get8(p, 100) != tree.level || !same_bytes(at(p, 32), &v.fsid[0], 16)
		|| le32(p) != ~crc32c(u32(-1), at(p, 32), v.nodesize - 32) {
		return false
	}
	// Snapshot blocks may have been written by another subvolume.
	return tree.owner >= 256 || le64(at(p, 88)) == tree.owner
}

fn (v &Volume) read_tree_block(tree Tree, p &u8, capacity u64, system bool) ?bool {
	if tree.level > max_level || tree.logical == 0 || tree.logical % v.sector != 0
		|| tree.generation == 0 || tree.generation > v.generation {
		errno.set(errno.eio)
		return none
	}
	chunk := v.chunk(tree.logical, system)?
	delta := tree.logical - chunk.start
	if v.nodesize > chunk.length - delta || chunk.flags & (system_chunk | metadata_chunk) == 0 {
		errno.set(errno.eio)
		return none
	}
	mut buf := unsafe { p }
	if capacity < v.nodesize {
		buf = unsafe { &u8(memory.malloc(v.nodesize)) }
		if buf == unsafe { nil } {
			errno.set(errno.enomem)
			return none
		}
	}
	defer { if buf != p { memory.free(buf) } }
	for start in [chunk.physical, chunk.mirror]! {
		if start != 0 && v.disk_read(buf, start + delta, v.nodesize)
			&& v.tree_block_valid(tree, buf) {
			if buf != p { unsafe { C.memcpy(p, buf, capacity) } }
			return true
		}
	}
	return false
}

struct Item {
	key  Key
	data &u8 = unsafe { nil }
	size u64
}

fn (v &Volume) block(tree Tree, p &u8) ?int {
	if !v.read_tree_block(tree, p, v.nodesize, tree.owner == 3)? {
		errno.set(errno.eio)
		return none
	}
	count := u64(le32(at(p, 96)))
	stride := u64(if tree.level == 0 { leaf_item_bytes } else { pointer_bytes })
	if count > (v.nodesize - header_bytes) / stride || (count == 0 && tree.level != 0) {
		errno.set(errno.eio)
		return none
	}
	mut previous := Key{}
	mut end := v.nodesize - header_bytes
	for i in 0 .. count {
		entry := at(p, header_bytes + i * stride)
		k := key(entry)
		if i != 0 && !previous.before(k) {
			errno.set(errno.eio)
			return none
		}
		if tree.level == 0 {
			start := u64(le32(at(entry, 17)))
			if start < count * stride || start > end || u64(le32(at(entry, 21))) > end - start {
				errno.set(errno.eio)
				return none
			}
			end = start
		}
		previous = k
	}
	return int(count)
}

fn leaf_item(p &u8, i int) Item {
	entry := at(p, header_bytes + u64(i) * leaf_item_bytes)
	return Item{key(entry), at(p, header_bytes + u64(le32(at(entry, 17)))), u64(le32(at(entry, 21)))}
}

fn child_tree(tree Tree, entry &u8) Tree {
	return Tree{le64(at(entry, 17)), le64(at(entry, 25)), tree.level - 1, tree.owner}
}

// The root and each leftmost child key bound the search from below.
fn (v &Volume) floor(tree Tree, wanted Key, p &u8) ?Item {
	mut current := tree
	mut lower := Key{}
	mut have_lower := false
	for {
		count := v.block(current, p)?
		stride := u64(if current.level == 0 { leaf_item_bytes } else { pointer_bytes })
		if have_lower && (count == 0 || key(at(p, header_bytes)) != lower) {
			errno.set(errno.eio)
			return none
		}
		mut first := 0
		mut end := count
		for first < end {
			mid := first + (end - first) / 2
			if wanted.before(key(at(p, header_bytes + u64(mid) * stride))) {
				end = mid
			} else {
				first = mid + 1
			}
		}
		if first == 0 { return Item{} }
		if current.level == 0 { return leaf_item(p, first - 1) }
		entry := at(p, header_bytes + u64(first - 1) * stride)
		lower = key(entry)
		have_lower = true
		current = child_tree(current, entry)
	}
	return Item{}
}

fn (v &Volume) exact(tree Tree, wanted Key, p &u8) ?Item {
	item := v.floor(tree, wanted, p)?
	if item.data == unsafe { nil } || item.key != wanted {
		errno.set(errno.enoent)
		return none
	}
	return item
}

struct Scan {
	low      Key
	high     Key
	callback fn (voidptr, Item) ?bool @[required]
	context  voidptr
}

fn (v &Volume) scan(tree Tree, query &Scan) ?bool {
	return v.scan_block(tree, query, Key{}, false)
}

fn (v &Volume) scan_block(tree Tree, query &Scan, lower Key, have_lower bool) ?bool {
	p := unsafe { &u8(memory.malloc(v.nodesize)) }
	if p == unsafe { nil } {
		errno.set(errno.enomem)
		return none
	}
	defer { memory.free(p) }
	count := v.block(tree, p)?
	if have_lower && (count == 0 || key(at(p, header_bytes)) != lower) {
		errno.set(errno.eio)
		return none
	}
	for i in 0 .. count {
		if tree.level == 0 {
			item := leaf_item(p, i)
			if query.high.before(item.key) { break }
			if !item.key.before(query.low) && !query.callback(query.context, item)? { return false }
		} else {
			entry := at(p, header_bytes + u64(i) * pointer_bytes)
			k := key(entry)
			if query.high.before(k) { break }
			if i + 1 < count && !query.low.before(key(at(entry, pointer_bytes))) { continue }
			if !v.scan_block(child_tree(tree, entry), query, k, true)? { return false }
		}
	}
	return true
}

struct Root {
	tree          Tree
	inode         u64
	flags         u64
	last_snapshot u64
}

fn (v &Volume) read_root(id u64) ?Root {
	p := unsafe { &u8(memory.malloc(v.nodesize)) }
	if p == unsafe { nil } {
		errno.set(errno.enomem)
		return none
	}
	defer { memory.free(p) }
	item := v.floor(v.roots, Key{id, root_item, u64(-1)}, p)?
	if item.key.object != id || item.key.kind != root_item {
		errno.set(errno.enoent)
		return none
	}
	q := item.data
	if item.size < 239 || get8(q, 238) > max_level
		|| le64(at(q, 192)) == 0 || le32(at(q, 216)) == 0 {
		errno.set(errno.eio)
		return none
	}
	return Root{
		tree:          Tree{le64(at(q, 176)), le64(at(q, 160)), get8(q, 238), id}
		inode:         le64(at(q, 168))
		flags:         le64(at(q, 208))
		last_snapshot: le64(at(q, 200))
	}
}
