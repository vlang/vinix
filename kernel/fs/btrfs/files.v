// SPDX-License-Identifier: GPL-2.0-or-later
module btrfs

import errno
import memory
import stat
import time

const first_free_object = u64(256)
const top_level = u64(5)
const inode_nodatasum = u64(1)
const inode_nodatacow = u64(2)
const inode_readonly = u64(4)
const inode_immutable = u64(64)
const inode_append = u64(128)
const inode_compress = u64(2048)

struct Inode {
	root  Root
	id    u64
	flags u64
	st    stat.Stat
}

fn read_timespec(p &u8) time.TimeSpec {
	return time.TimeSpec{ tv_sec: i64(le64(p)), tv_nsec: i64(le32(at(p, 8))) }
}

fn (v &Volume) inode(root Root, id u64, dev u64) ?Inode {
	p := unsafe { &u8(memory.malloc(v.nodesize)) }
	if p == unsafe { nil } {
		errno.set(errno.enomem)
		return none
	}
	defer { memory.free(p) }
	item := v.exact(root.tree, Key{id, inode_item, 0}, p)?
	q := item.data
	if item.size < 160 || le64(at(q, 16)) > max_i64 || le64(at(q, 24)) > max_i64
		|| le32(at(q, 40)) == 0 {
		errno.set(errno.eio)
		return none
	}
	return Inode{
		root:  root
		id:    id
		flags: le64(at(q, 64))
		st:    stat.Stat{
			dev:     dev
			ino:     id
			nlink:   le32(at(q, 40))
			mode:    le32(at(q, 52))
			uid:     le32(at(q, 44))
			gid:     le32(at(q, 48))
			size:    i64(le64(at(q, 16)))
			blksize: i64(v.sector)
			blocks:  i64(le64(at(q, 24)) / 512)
			atim:    read_timespec(at(q, 112))
			ctim:    read_timespec(at(q, 124))
			mtim:    read_timespec(at(q, 136))
		}
	}
}

struct DirEntry {
	location Key
	name     string
	bytes    u64
}

fn unpack_dir_item(p &u8, size u64) ?DirEntry {
	if size < 30 {
		errno.set(errno.eio)
		return none
	}
	name_len := u64(le16(at(p, 27)))
	total := u64(30) + name_len + u64(le16(at(p, 25)))
	if name_len == 0 || name_len > 255 || total > size {
		errno.set(errno.eio)
		return none
	}
	for i in 0 .. name_len {
		ch := get8(p, 30 + i)
		if ch == 0 || ch == `/` {
			errno.set(errno.eio)
			return none
		}
	}
	name := unsafe { tos(at(p, 30), int(name_len)) }
	if name == '.' || name == '..' {
		errno.set(errno.eio)
		return none
	}
	return DirEntry{key(p), name, total}
}

fn (v &Volume) lookup(tree Tree, dir u64, name string) ?Key {
	p := unsafe { &u8(memory.malloc(v.nodesize)) }
	if p == unsafe { nil } {
		errno.set(errno.enomem)
		return none
	}
	defer { memory.free(p) }
	name_hash := crc32c(u32(-2), name.str, u64(name.len))
	wanted := Key{dir, directory_item, name_hash}
	item := v.exact(tree, wanted, p)?
	mut offset := u64(0)
	size := item.size
	for offset < size {
		entry := unpack_dir_item(at(item.data, offset), item.size - offset)?
		if entry.name == name {
			return entry.location
		}
		offset += entry.bytes
	}
	errno.set(errno.enoent)
	return none
}

fn (v &Volume) subvolume(path string) ?Root {
	mut root := v.read_root(top_level)?
	mut inode := root.inode
	mut start := 0
	for end in 0 .. path.len + 1 {
		if end != path.len && path[end] != `/` { continue }
		if end == start {
			start = end + 1
			continue
		}
		name := unsafe { tos(path.str + start, end - start) }
		if name == '.' || name == '..' || name.len > 255 {
			errno.set(errno.einval)
			return none
		}
		entry := v.lookup(root.tree, inode, name)?
		if entry.kind == root_item {
			root = v.read_root(entry.object)?
			inode = root.inode
		} else if entry.kind == inode_item {
			inode = entry.object
		} else {
			errno.set(errno.eio)
			return none
		}
		start = end + 1
	}
	if inode != root.inode {
		errno.set(errno.einval)
		return none
	}
	return root
}

struct Extent {
	kind       u8
	generation u64
	logical    u64
	disk_bytes u64
	skip       u64
	length     u64
}

fn (v &Volume) extent(item Item) ?Extent {
	p := item.data
	if item.size < 21 {
		errno.set(errno.eio)
		return none
	}
	kind := get8(p, 20)
	encoding := le32(at(p, 16))
	generation := le64(p)
	if encoding != 0 {
		errno.set(errno.eopnotsupp)
		return none
	}
	if kind == 0 {
		length := le64(at(p, 8))
		if item.key.offset != 0 || length != item.size - 21 {
			errno.set(errno.eio)
			return none
		}
		return Extent{ kind: kind, generation: generation, length: length }
	}
	if item.size != 53 || (kind != 1 && kind != 2) {
		errno.set(errno.eio)
		return none
	}
	logical := le64(at(p, 21))
	disk_bytes := le64(at(p, 29))
	skip := le64(at(p, 37))
	length := le64(at(p, 45))
	if item.key.offset % v.sector != 0 || logical % v.sector != 0
		|| disk_bytes % v.sector != 0 || skip % v.sector != 0 || length % v.sector != 0
		|| length == 0 || length > u64(-1) - item.key.offset || disk_bytes > u64(-1) - logical
		|| (logical != 0 && (skip > disk_bytes || length > disk_bytes - skip)) {
		errno.set(errno.eio)
		return none
	}
	return Extent{ kind: kind, generation: generation, logical: logical, disk_bytes: disk_bytes, skip: skip, length: length }
}

fn (v &Volume) checksum_record(logical u64, p &u8) ?Item {
	item := v.floor(v.checksums, Key{checksum_object, checksum_item, logical}, p)?
	if item.key.object != checksum_object || item.key.kind != checksum_item { return Item{} }
	if item.size == 0 || item.size % 4 != 0 || item.key.offset % v.sector != 0
		|| item.size / 4 > (u64(-1) - item.key.offset) / v.sector {
		errno.set(errno.eio)
		return none
	}
	return item
}

fn (v &Volume) read_data(out &u8, logical u64, length u64, checksummed bool) ? {
	mut csum_buf := &u8(unsafe { nil })
	mut sector_buf := &u8(unsafe { nil })
	defer {
		if csum_buf != unsafe { nil } { memory.free(csum_buf) }
		if sector_buf != unsafe { nil } { memory.free(sector_buf) }
	}
	if checksummed {
		csum_buf = unsafe { &u8(memory.malloc(v.nodesize)) }
		if csum_buf == unsafe { nil } {
			errno.set(errno.enomem)
			return none
		}
	}
	if checksummed || logical % v.sector != 0 || length % v.sector != 0 {
		sector_buf = unsafe { &u8(memory.malloc(v.sector)) }
		if sector_buf == unsafe { nil } {
			errno.set(errno.enomem)
			return none
		}
	}
	mut record := Item{}
	mut chunk := Chunk{}
	mut done := u64(0)
	for done < length {
		addr := logical + done
		if addr - chunk.start >= chunk.length {
			chunk = v.chunk(addr, false)?
			if chunk.flags & data_chunk == 0 {
				errno.set(errno.eio)
				return none
			}
		}
		delta := addr - chunk.start
		mut count := if length - done < chunk.length - delta {
			length - done
		} else {
			chunk.length - delta
		}
		mut read_ok := false
		missing := addr % v.sector
		if checksummed || missing != 0 || count < v.sector {
			base := addr - missing
			mut want := u32(0)
			if checksummed {
				if record.data == unsafe { nil } || base < record.key.offset
					|| (base - record.key.offset) / v.sector >= record.size / 4 {
					record = v.checksum_record(base, csum_buf)?
					if record.data == unsafe { nil } || (base - record.key.offset) / v.sector >= record.size / 4 {
						errno.set(errno.eio)
						return none
					}
				}
				want = le32(at(record.data, (base - record.key.offset) / v.sector * 4))
			}
			for stripe in [chunk.physical, chunk.mirror]! {
				if stripe != 0 && v.disk_read(sector_buf, stripe + delta - missing, v.sector)
					&& (!checksummed || ~crc32c(u32(-1), sector_buf, v.sector) == want) {
					read_ok = true
					break
				}
			}
			if count > v.sector - missing { count = v.sector - missing }
			if read_ok { unsafe { C.memcpy(at(out, done), at(sector_buf, missing), count) } }
		} else {
			count -= count % v.sector
			for stripe in [chunk.physical, chunk.mirror]! {
				if stripe != 0 && v.disk_read(at(out, done), stripe + delta, count) {
					read_ok = true
					break
				}
			}
		}
		if !read_ok {
			errno.set(errno.eio)
			return none
		}
		done += count
	}
}

struct FileRead {
	volume      &Volume
	output      &u8
	start       u64
	end         u64
	checksummed bool
mut:
	covered u64
}

fn read_file_item(context voidptr, item Item) ?bool {
	mut read := unsafe { &FileRead(context) }
	extent := read.volume.extent(item)?
	start := item.key.offset
	end := start + extent.length
	if end <= read.start { return true }
	begin := if start > read.start { start } else { read.start }
	stop := if end < read.end { end } else { read.end }
	if begin < read.covered || begin >= stop {
		errno.set(errno.eio)
		return none
	}
	if extent.kind == 0 {
		unsafe { C.memcpy(at(read.output, begin - read.start), at(item.data, 21 + begin), stop - begin) }
	} else if extent.kind == 1 && extent.logical != 0 {
		read.volume.read_data(at(read.output, begin - read.start), extent.logical + extent.skip + begin - start,
			stop - begin, read.checksummed)?
	}
	read.covered = stop
	return stop < read.end
}

fn (v &Volume) read_file(inode &Inode, out &u8, offset u64, length u64) ?i64 {
	size := u64(inode.st.size)
	if offset >= size || length == 0 { return 0 }
	count := if length < size - offset { length } else { size - offset }
	p := unsafe { &u8(memory.malloc(v.nodesize)) }
	if p == unsafe { nil } {
		errno.set(errno.enomem)
		return none
	}
	defer { memory.free(p) }
	key_at_offset := Key{inode.id, file_extent, offset}
	preceding := v.floor(inode.root.tree, key_at_offset, p)?
	first := if preceding.key.object == inode.id && preceding.key.kind == file_extent {
		preceding.key
	} else {
		key_at_offset
	}
	unsafe { C.memset(out, 0, count) }
	mut read := FileRead{
		volume:      v
		output:      out
		start:       offset
		end:         offset + count
		covered:     offset
		checksummed: inode.flags & inode_nodatasum == 0
	}
	query := Scan{first, Key{inode.id, file_extent, offset + count - 1}, read_file_item, unsafe { &read }}
	v.scan(inode.root.tree, unsafe { &query })?
	return i64(count)
}
