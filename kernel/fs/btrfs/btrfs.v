// SPDX-License-Identifier: GPL-2.0-or-later
module btrfs

import errno
import event.eventstruct
import fs
import katomic
import klock
import memory
import resource
import stat

struct Btrfs {
mut:
	volume Volume
	lock   klock.Lock
	box    &fs.FileSystem = unsafe { nil }
}

struct BtrfsFile {
pub mut:
	stat     stat.Stat
	refcount int
	l        klock.Lock
	event    eventstruct.Event
	status   int
	can_mmap bool
mut:
	volume &Volume = unsafe { nil }
	inode  Inode
	box    &resource.Resource = unsafe { nil }
}

fn init() {
	fs.register_btrfs_mount(mount_volume)
}

fn (v &Volume) mount_root(options string) ?Root {
	if options.len == 0 {
		loc := v.lookup(v.roots, 6, 'default') or {
			if errno.get() == errno.enoent { return v.read_root(top_level) }
			return none
		}
		if loc.kind != root_item {
			errno.set(errno.eio)
			return none
		}
		return v.read_root(loc.object)
	}
	if options.starts_with('subvol=') && options.len > 7 && !options.contains(',') {
		return v.subvolume(unsafe { tos(options.str + 7, options.len - 7) })
	}
	if options.starts_with('subvolid=') && options.len > 9 {
		mut id := u64(0)
		for i in 9 .. options.len {
			digit := options[i]
			if digit < `0` || digit > `9` || id > (u64(-1) - u64(digit - `0`)) / 10 {
				errno.set(errno.einval)
				return none
			}
			id = id * 10 + u64(digit - `0`)
		}
		if id == 0 || id == top_level { return v.read_root(top_level) }
		if id >= first_free_object && id < u64(-256) { return v.read_root(id) }
	}
	errno.set(errno.einval)
	return none
}

fn mount_volume(parent &fs.VFSNode, name string, source &fs.VFSNode, options string) ?&fs.VFSNode {
	mut filesystem := &Btrfs{ volume: Volume{ device: unsafe { source } } }
	mut mounted := false
	defer { if !mounted { memory.free(filesystem) } }
	filesystem.volume.load()?
	root := filesystem.volume.mount_root(options)?
	inode := filesystem.volume.inode(root, root.inode, resource.create_dev_id())?
	if !stat.isdir(inode.st.mode) {
		errno.set(errno.eio)
		return none
	}
	filesystem.box = &fs.FileSystem(filesystem)
	node := filesystem.make_node(parent, name, inode, '')
	mounted = true
	return node
}

fn (mut b Btrfs) make_node(parent &fs.VFSNode, name string, inode Inode, target string) &fs.VFSNode {
	dir := stat.isdir(inode.st.mode)
	mut node := fs.create_node(b.box, parent, name, dir)
	mut file := &BtrfsFile{
		stat:     inode.st
		inode:    inode
		volume:   unsafe { &b.volume }
		refcount: 1
		can_mmap: stat.isreg(inode.st.mode)
	}
	file.box = &resource.Resource(file) @[freed]
	node.resource = file.box
	node.read_only = true
	node.symlink_target = target
	if dir {
		node.unloaded = 1
		if parent != unsafe { nil } { node.create_dotentries(parent) }
	}
	return node
}

struct DirectoryRead {
	filesystem &Btrfs
	node       &fs.VFSNode
	file       &BtrfsFile
}

fn read_directory_item(context voidptr, item Item) ?bool {
	read := unsafe { &DirectoryRead(context) }
	mut offset := u64(0)
	for offset < item.size {
		entry := unpack_dir_item(at(item.data, offset), item.size - offset)?
		offset += entry.bytes
		if entry.name in read.node.children { continue }
		mut b := unsafe { read.filesystem }
		mut root := read.file.inode.root
		mut id := entry.location.object
		mut dev := read.file.stat.dev
		if entry.location.kind == root_item {
			root = b.volume.read_root(id)?
			id = root.inode
			dev = resource.create_dev_id()
		} else if entry.location.kind != inode_item || entry.location.offset != 0 {
			errno.set(errno.eio)
			return none
		}
		inode := b.volume.inode(root, id, dev)?
		mut target := ''
		if stat.islnk(inode.st.mode) {
			size := u64(inode.st.size)
			if size == 0 || size > 4095 {
				errno.set(errno.eio)
				return none
			}
			text := unsafe { &u8(memory.malloc(size + 1)) }
			if text == unsafe { nil } {
				errno.set(errno.enomem)
				return none
			}
			b.volume.read_file(&inode, text, 0, size) or {
				memory.free(text)
				return none
			}
			for i in 0 .. size {
				if get8(text, i) == 0 {
					memory.free(text)
					errno.set(errno.eio)
					return none
				}
			}
			unsafe {
				text[size] = 0
				target = tos(text, int(size))
			}
		}
		name := entry.name.clone()
		child := b.make_node(read.node, name, inode, target)
		fs.publish_child(read.node, name, child)
	}
	return true
}

fn (mut b Btrfs) populate(node &fs.VFSNode) {
	b.lock.acquire()
	defer { b.lock.release() }
	if katomic.load(&node.unloaded) == 0 { return }
	b.populate_directory(node) or { return }
	mut dir := unsafe { node }
	katomic.store(mut &dir.unloaded, u32(0))
}

fn (mut b Btrfs) populate_directory(node &fs.VFSNode) ? {
	mut file := unsafe { node.resource }
	if mut file is BtrfsFile {
		id := file.inode.id
		read := DirectoryRead{unsafe { &b }, unsafe { node }, file}
		query := Scan{Key{id, directory_index, 0}, Key{id, directory_index, u64(-1)}, read_directory_item, unsafe { &read }}
		b.volume.scan(file.inode.root.tree, unsafe { &query })?
	}
}

fn (mut b Btrfs) instantiate() &fs.FileSystem { return b.box }

fn (mut b Btrfs) mount(_ &fs.VFSNode, _ string, _ &fs.VFSNode) ?&fs.VFSNode {
	errno.set(errno.einval)
	return none
}

fn (mut b Btrfs) create(_ &fs.VFSNode, _ string, _ u32) &fs.VFSNode {
	errno.set(errno.erofs)
	return unsafe { nil }
}

fn (mut b Btrfs) symlink(_ &fs.VFSNode, _ string, _ string) &fs.VFSNode {
	errno.set(errno.erofs)
	return unsafe { nil }
}

fn (mut b Btrfs) link(_ &fs.VFSNode, _ string, mut _node fs.VFSNode) ?&fs.VFSNode {
	errno.set(errno.erofs)
	return none
}

fn (mut b Btrfs) rename(_ &fs.VFSNode, _ string, _ &fs.VFSNode, _ string, _ int) ? {
	errno.set(errno.erofs)
	return none
}

fn (mut file BtrfsFile) filesystem_stat() resource.FileSystemStat {
	v := file.volume
	return resource.FileSystemStat{
		@type:  0x9123683e
		bsize:  v.sector
		frsize: v.sector
		blocks: v.bytes / v.sector
		bfree:  (v.bytes - v.used) / v.sector
		bavail: (v.bytes - v.used) / v.sector
		fsid:   le64(&v.fsid[0]) ^ le64(&v.fsid[8])
	}
}

fn (mut file BtrfsFile) read(_ voidptr, buffer voidptr, offset u64, count u64) ?i64 {
	if !stat.isreg(file.stat.mode) && !stat.islnk(file.stat.mode) {
		errno.set(if stat.isdir(file.stat.mode) { errno.eisdir } else { errno.enodev })
		return none
	}
	return file.volume.read_file(&file.inode, unsafe { &u8(buffer) }, offset, count)
}

fn (mut file BtrfsFile) mmap(_ voidptr, page u64, _ int) voidptr {
	if !stat.isreg(file.stat.mode) || page > u64(-1) / memory.page_size { return unsafe { nil } }
	physical := memory.pmm_alloc_user(1)
	if physical == unsafe { nil } {
		errno.set(errno.enomem)
		return unsafe { nil }
	}
	out := unsafe { &u8(u64(physical) + memory.get_hhdm_offset()) }
	file.volume.read_file(&file.inode, out, page * memory.page_size, memory.page_size) or {
		memory.pmm_free(physical, 1)
		return unsafe { nil }
	}
	return physical
}

fn (mut file BtrfsFile) release_mapping(_ voidptr, _ u64, physical voidptr, _ int) {
	memory.pmm_free(physical, 1)
}

fn (mut file BtrfsFile) grow(_ voidptr, _ u64) ? {
	errno.set(errno.erofs)
	return none
}

fn (mut file BtrfsFile) write(_ voidptr, _ voidptr, _ u64, _ u64) ?i64 {
	errno.set(errno.erofs)
	return none
}

fn (mut file BtrfsFile) ioctl(handle voidptr, request u64, arg voidptr) ?int {
	return resource.default_ioctl(handle, request, arg)
}

fn (mut file BtrfsFile) unref(_ voidptr) ? {
	if !katomic.dec(mut &file.refcount) {
		memory.free(file.box)
		memory.free(file)
	}
}

fn (mut file BtrfsFile) link(_ voidptr) ? {
	errno.set(errno.erofs)
	return none
}

fn (mut file BtrfsFile) unlink(_ voidptr) ? {
	errno.set(errno.erofs)
	return none
}
