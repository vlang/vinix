// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module ans

import fs
import resource
import stat
import file
import memory
import memory.mmap
import klock
import katomic
import errno
import event.eventstruct
import time

fn C.vinix_ans_data_open() i32

fn C.vinix_ans_data_begin() i32

fn C.vinix_ans_data_stat(inode u32, fields &u64) i32

fn C.vinix_ans_data_read(inode u32, buffer voidptr, offset u64, count u64) i64

fn C.vinix_ans_data_write(inode u32, buffer voidptr, offset u64, count u64) i64

fn C.vinix_ans_data_truncate(inode u32, size u64) i32

fn C.vinix_ans_data_set_attributes(inode u32, mode u32, uid u32, gid u32, atime u32, mtime u32, ctime u32) i32

fn C.vinix_ans_data_next(directory u32, offset &u64, inode &u32, name &char, capacity u64) i32

fn C.vinix_ans_data_create(parent u32, name &char, name_length u64, mode u32, inode &u32) i32

fn C.vinix_ans_data_symlink(parent u32, name &char, name_length u64,
	target &char, target_length u64, inode &u32) i32

fn C.vinix_ans_data_link(parent u32, name &char, name_length u64, inode u32) i32

fn C.vinix_ans_data_unlink(parent u32, name &char, name_length u64, directory i32) i32

fn C.vinix_ans_data_rename(old_parent u32, old_name &char, old_length u64,
	new_parent u32, new_name &char, new_length u64, replace i32) i32

fn data_errno(code i64) {
	value := if code < 0 { -code } else { code }
	match value {
		2, 5, 17, 20, 21, 22, 27, 28, 30, 36, 39, 95 { errno.set(u64(value)) }
		else { errno.set(errno.eio) }
	}
}

struct AnsDataFS {
mut:
	dev_id u64
}

struct AnsDataResource {
pub mut:
	stat     stat.Stat
	refcount int = 1
	l        klock.Lock
	event    eventstruct.Event
	status   int
	can_mmap bool
	// The names that share this resource. Each holds a reference, as each open
	// file does.
	names int = 1
	// References of names that are gone. The kernel drops each after a while.
	owed int
	// The last name is gone, and its inode with it: the number may be another
	// file's by now.
	gone bool
}

// Whether anything but names refers to this. It may say so for a file that is not
// open, never the other way round.
fn (this &AnsDataResource) in_use() bool {
	return this.refcount > this.names + this.owed
}

// Read what a write changes. The permission bits, owner and times are memory's to
// keep: someone may have set them and not stored them yet.
fn (mut this AnsDataResource) refresh() bool {
	mut fields := [10]u64{}
	ans_lock.acquire()
	result := C.vinix_ans_data_stat(u32(this.stat.ino), &fields[0])
	ans_lock.release()
	if result != 0 {
		data_errno(result)
		return false
	}
	this.stat.size = i64(fields[0])
	this.stat.nlink = fields[4]
	this.stat.blocks = i64(fields[5])
	return true
}

// Read everything, for a node just found or made.
fn (mut this AnsDataResource) load() bool {
	mut fields := [10]u64{}
	ans_lock.acquire()
	result := C.vinix_ans_data_stat(u32(this.stat.ino), &fields[0])
	ans_lock.release()
	if result != 0 {
		data_errno(result)
		return false
	}
	this.stat.size = i64(fields[0])
	this.stat.mode = u32(fields[1])
	this.stat.uid = u32(fields[2])
	this.stat.gid = u32(fields[3])
	this.stat.nlink = fields[4]
	this.stat.blocks = i64(fields[5])
	this.stat.blksize = i64(fields[9])
	this.stat.atim.tv_sec = i64(fields[6])
	this.stat.mtim.tv_sec = i64(fields[7])
	this.stat.ctim.tv_sec = i64(fields[8])
	return true
}

// The disk keeps whole seconds since 1970.
fn data_seconds(value time.TimeSpec) u32 {
	if value.tv_sec <= 0 {
		return 0
	}
	return if value.tv_sec > i64(0xffffffff) { u32(0xffffffff) } else { u32(value.tv_sec) }
}

// Store the permission bits, owner and times. They are read under the lock, so
// whoever changed them last stores them last.
fn (this &AnsDataResource) store_attributes() bool {
	ans_lock.acquire()
	if this.gone {
		ans_lock.release()
		return true
	}
	result := C.vinix_ans_data_set_attributes(u32(this.stat.ino), this.stat.mode & 0o7777,
		this.stat.uid, this.stat.gid, data_seconds(this.stat.atim), data_seconds(this.stat.mtim),
		data_seconds(this.stat.ctim))
	ans_lock.release()
	if result != 0 {
		data_errno(result)
		return false
	}
	return true
}

// Date this as changed now, and store that once a second.
fn (mut this AnsDataResource) store_change() bool {
	now := time.clock_now(time.clock_type_realtime) or { time.TimeSpec{} }
	stored := this.stat.mtim.tv_sec == now.tv_sec && this.stat.ctim.tv_sec == now.tv_sec
	this.stat.mtim = now
	this.stat.ctim = now
	return stored || this.store_attributes()
}

// chown, utimes and the owner and mode a new file gets: the kernel makes a file
// with no permission bits and sets both before anyone can open it.
fn (mut this AnsDataResource) persist_metadata() ? {
	this.l.acquire()
	defer { this.l.release() }
	if !this.store_attributes() {
		return none
	}
}

fn (mut this AnsDataResource) chmod_mode(mode u32) ? {
	this.l.acquire()
	defer { this.l.release() }
	old := this.stat.mode
	this.stat.mode = (old & stat.ifmt) | (mode & 0o7777)
	if !this.store_attributes() {
		this.stat.mode = old
		return none
	}
}

fn (mut this AnsDataResource) read(_handle voidptr, buf voidptr, loc u64, count u64) ?i64 {
	if !stat.isreg(this.stat.mode) {
		errno.set(errno.eisdir)
		return none
	}
	ans_lock.acquire()
	result := C.vinix_ans_data_read(u32(this.stat.ino), buf, loc, count)
	ans_lock.release()
	if result < 0 {
		data_errno(result)
		return none
	}
	return result
}

fn (mut this AnsDataResource) write(_handle voidptr, buf voidptr, loc u64, count u64) ?i64 {
	if !stat.isreg(this.stat.mode) {
		errno.set(errno.eisdir)
		return none
	}
	this.l.acquire()
	defer { this.l.release() }
	ans_lock.acquire()
	result := C.vinix_ans_data_write(u32(this.stat.ino), buf, loc, count)
	ans_lock.release()
	if result < 0 {
		data_errno(result)
		return none
	}
	if !this.refresh() || !this.store_change() {
		return none
	}
	return result
}

fn (mut this AnsDataResource) sync(_handle voidptr) ? {
	// File contents and metadata are written through by the C filesystem.
	// Complete the controller's durability barrier for this backing store.
	if !flush() {
		errno.set(errno.eio)
		return none
	}
}

fn (mut this AnsDataResource) grow(_handle voidptr, new_size u64) ? {
	if !stat.isreg(this.stat.mode) {
		errno.set(errno.eisdir)
		return none
	}
	this.l.acquire()
	defer { this.l.release() }
	ans_lock.acquire()
	result := C.vinix_ans_data_truncate(u32(this.stat.ino), new_size)
	ans_lock.release()
	if result != 0 {
		data_errno(result)
		return none
	}
	if !this.refresh() || !this.store_change() {
		return none
	}
}

fn (mut this AnsDataResource) unlink(handle voidptr) ? {
	if handle == unsafe { nil } {
		errno.set(errno.einval)
		return none
	}
	// Keeping an unlinked-but-open inode alive would require an orphan list.
	// Refuse that uncommon case instead of freeing blocks underneath an FD.
	if this.in_use() {
		errno.set(errno.ebusy)
		return none
	}
	node := unsafe { &fs.VFSNode(handle) }
	if node.parent == unsafe { nil } {
		errno.set(errno.einval)
		return none
	}
	ans_lock.acquire()
	result := C.vinix_ans_data_unlink(u32(node.parent.resource.stat.ino), unsafe { &char(node.name.str) }, u64(node.name.len), if stat.isdir(this.stat.mode) {
		1
	} else {
		0
	})
	if result == 0 {
		this.lost_name()
	}
	ans_lock.release()
	if result != 0 {
		data_errno(result)
		return none
	}
	if this.stat.nlink > 0 { this.stat.nlink-- }
	data_directory_changed(node.parent)
}

// A name of this file or directory is gone. The caller holds ans_lock, so nothing
// else has its inode yet if that was the last one.
fn (mut this AnsDataResource) lost_name() {
	mut fields := [10]u64{}
	this.gone = C.vinix_ans_data_stat(u32(this.stat.ino), &fields[0]) != 0
	if this.names > 1 {
		this.names--
		katomic.inc(mut &this.owed)
	}
}

fn (mut this AnsDataResource) link(_handle voidptr) ? {
	// The filesystem hook has already made the durable directory entry and
	// incremented the inode. This hook mirrors that count in the shared VFS node.
	this.stat.nlink++
}

fn (mut this AnsDataResource) unref(_handle voidptr) ? {
	// Mounted tree objects have boot lifetime. Dropping the baseline reference
	// would leave eagerly populated VFS nodes pointing at reclaimed memory.
	if this.refcount > 1 {
		katomic.dec(mut &this.refcount)
		// Which reference this was is not known. Taking it for an owed one makes
		// the file count as open for longer at worst.
		if katomic.load(&this.owed) > 0 {
			katomic.dec(mut &this.owed)
		}
	}
}

fn (mut this AnsDataResource) ioctl(handle voidptr, request u64, argp voidptr) ?int {
	return resource.default_ioctl(handle, request, argp)
}

fn (mut this AnsDataResource) admit_mapping_range(_handle voidptr, _offset u64, _length u64,
	mut request resource.MappingAdmission) bool {
	// Private mappings own their pages. A shared mapping would need to stay
	// coherent with ordinary writes and write modified pages back to disk.
	if request.flags & mmap.map_shared != 0 {
		errno.set(errno.enodev)
		return false
	}
	return true
}

fn (mut this AnsDataResource) mapping_can_grow() bool {
	return true
}

fn (mut this AnsDataResource) mmap(handle voidptr, page u64, _flags int) voidptr {
	if page > ~u64(0) / memory.page_size {
		return resource.mapping_eof
	}
	offset := page * memory.page_size
	this.l.acquire()
	defer { this.l.release() }
	if offset >= u64(this.stat.size) {
		return resource.mapping_eof
	}
	physical := memory.pmm_alloc_user(1)
	if physical == unsafe { nil } {
		errno.set(errno.enomem)
		return unsafe { nil }
	}
	// The page is zeroed, including any bytes after EOF in the last page.
	buffer := voidptr(u64(physical) + memory.get_hhdm_offset())
	this.read(handle, buffer, offset, memory.page_size) or {
		memory.pmm_free(physical, 1)
		return unsafe { nil }
	}
	return physical
}

fn (mut this AnsDataResource) release_mapping(_handle voidptr, _page u64,
	physical voidptr, _flags int) {
	memory.pmm_free(physical, 1)
}

fn (mut this AnsDataFS) instantiate() &fs.FileSystem {
	return &AnsDataFS{ dev_id: this.dev_id }
}

fn (mut this AnsDataFS) populate(_node &fs.VFSNode) {}

// An entry of `directory` came, went or changed its name. The entry itself is
// stored; only the directory's date is at stake, so a failure here is not theirs.
fn data_directory_changed(directory &fs.VFSNode) {
	mut res := directory.resource
	if mut res is AnsDataResource {
		res.store_change()
	}
}

// A file or directory just made, without times. If they cannot be stored, neither
// can its owner, which the kernel stores next and gives up on.
fn (mut this AnsDataFS) new_node(parent &fs.VFSNode, name string, ino u32) &fs.VFSNode {
	mut node := this.make_node(parent, name, ino) or { return unsafe { nil } }
	mut res := node.resource
	res.stat.atim = time.clock_now(time.clock_type_realtime) or { time.TimeSpec{} }
	if mut res is AnsDataResource {
		res.store_change()
	}
	data_directory_changed(parent)
	return node
}

// Kernels before this one could not store an owner or permission bits: what they
// made is root's, with none, and unusable to the person it belongs to. Root needs
// no bits, so giving the owner theirs changes nothing until vinix-account hands a
// home back to its user, which stores both.
fn adopt_unowned(mut res resource.Resource) {
	if res.stat.uid != 0 || res.stat.gid != 0 || res.stat.mode & 0o7777 != 0 {
		return
	}
	if stat.isdir(res.stat.mode) {
		res.stat.mode |= 0o700
	} else if stat.isreg(res.stat.mode) {
		res.stat.mode |= 0o600
	}
}

fn (mut this AnsDataFS) make_node(parent &fs.VFSNode, name string, ino u32) ?&fs.VFSNode {
	mut res := &AnsDataResource{ status: file.pollin | file.pollout }
	res.stat.dev = this.dev_id
	res.stat.ino = ino
	if !res.load() {
		return none
	}
	res.can_mmap = stat.isreg(res.stat.mode)
	mut node := fs.create_node(this, parent, name, stat.isdir(res.stat.mode))
	node.resource = res
	if stat.islnk(res.stat.mode) {
		mut target := []u8{len: int(res.stat.size) + 1} @[freed]
		ans_lock.acquire()
		result := C.vinix_ans_data_read(ino, target.data, 0, u64(res.stat.size))
		ans_lock.release()
		if result != res.stat.size {
			unsafe { target.free() }
			data_errno(result)
			return none
		}
		node.symlink_target = unsafe { tos(target.data, int(res.stat.size)).clone() }
		unsafe { target.free() }
	}
	return node
}

// Another name of the file that `first` names. They share one resource, or a change
// made through one would be undone by the other storing what it remembers.
fn (mut this AnsDataFS) other_name(parent &fs.VFSNode, name string, first &fs.VFSNode) &fs.VFSNode {
	mut node := fs.create_node(this, parent, name, false)
	node.resource = first.resource
	node.symlink_target = first.symlink_target
	mut res := node.resource
	katomic.inc(mut &res.refcount)
	if mut res is AnsDataResource {
		res.names++
	}
	return node
}

struct DataDirectory {
	node  &fs.VFSNode
	depth int
}

fn (mut this AnsDataFS) build_tree(parent &fs.VFSNode, name string) ?&fs.VFSNode {
	mut root := this.make_node(parent, name, 2)?
	mut todo := []DataDirectory{}
	defer {
		unsafe { todo.free() }
	}
	todo << DataDirectory{ node: root }
	mut directories := map[u32]bool{}
	defer {
		unsafe { directories.free() }
	}
	directories[2] = true
	// The first name of each file that has more than one.
	mut linked := map[u32]&fs.VFSNode{}
	defer {
		unsafe { linked.free() }
	}
	mut total_nodes := 1
	mut directory_bytes := u64(0)
	for head := 0; head < todo.len; head++ {
		entry := todo[head]
		mut node := entry.node
		directory_bytes += u64(node.resource.stat.size)
		if directory_bytes > 0x4000000 || entry.depth > 32 {
			return none
		}
		mut position := u64(0)
		mut dots := 0
		for {
			mut name_bytes := [256]u8{}
			mut inode := u32(0)
			ans_lock.acquire()
			result := C.vinix_ans_data_next(u32(node.resource.stat.ino), &position, &inode, unsafe { &char(&name_bytes[0]) }, 256)
			ans_lock.release()
			if result < 0 {
				data_errno(result)
				return none
			}
			if result == 0 {
				break
			}
			child_name := unsafe { cstring_to_vstring(&name_bytes[0]).clone() }
			if child_name == '.' || child_name == '..' {
				expected := if child_name == '.' || node.resource.stat.ino == 2 {
					node.resource.stat.ino
				} else {
					node.parent.resource.stat.ino
				}
				bit := if child_name == '.' { 1 } else { 2 }
				unsafe { child_name.free() }
				if u64(inode) != expected || dots & bit != 0 {
					return none
				}
				dots |= bit
				continue
			}
			if child_name in node.children || total_nodes >= 32768 {
				unsafe { child_name.free() }
				return none
			}
			mut child := if inode in linked {
				first := unsafe { linked[inode] }
				this.other_name(node, child_name, first)
			} else {
				this.make_node(node, child_name, inode)?
			}
			mut child_resource := child.resource
			adopt_unowned(mut child_resource)
			if child_resource.stat.nlink > 1 && !stat.isdir(child_resource.stat.mode) {
				linked[inode] = child
			}
			unsafe { node.children[child_name] = child }
			total_nodes++
			if stat.isdir(child.resource.stat.mode) {
				if inode in directories {
					return none
				}
				directories[inode] = true
				todo << DataDirectory{ node: child, depth: entry.depth + 1 }
			}
		}
		if dots != 3 || total_nodes > 32766 {
			return none
		}
		total_nodes += 2
		mut dot := fs.create_node(this, node, '.', false)
		mut dotdot := fs.create_node(this, node, '..', false)
		dot.redir = node
		dotdot.redir = if node.parent == unsafe { nil } { node } else { node.parent }
		unsafe {
			node.children['.'] = dot
			node.children['..'] = dotdot
		}
	}
	return root
}

fn (mut this AnsDataFS) mount(parent &fs.VFSNode, name string, _source &fs.VFSNode) ?&fs.VFSNode {
	ans_lock.acquire()
	result := C.vinix_ans_data_open()
	ans_lock.release()
	if result != 0 {
		// ext2 answers with negative errnos: 95 a feature or layout this
		// writer does not handle, 22 inconsistent geometry, 5 a read error.
		C.kprintf(c'ans-data: ext2 volume refused (error %lld)\n', i64(result))
		if result == -5 {
			report('reading the ext2 volume', 0)
		}
		data_errno(result)
		return none
	}
	this.dev_id = resource.create_dev_id()
	mut root := this.build_tree(parent, name)?
	// No on-disk mutation happened while validating the eager tree. Mark the
	// filesystem dirty only once VFS publication is the sole remaining step.
	ans_lock.acquire()
	begin_result := C.vinix_ans_data_begin()
	ans_lock.release()
	if begin_result != 0 {
		C.kprintf(c'ans-data: could not mark the ext2 volume in use (error %lld)\n',
			i64(begin_result))
		report('marking the ext2 volume in use', 0)
		data_errno(begin_result)
		return none
	}
	return root
}

fn (mut this AnsDataFS) create(parent &fs.VFSNode, name string, mode u32) &fs.VFSNode {
	mut ino := u32(0)
	ans_lock.acquire()
	result := C.vinix_ans_data_create(u32(parent.resource.stat.ino), unsafe { &char(name.str) }, u64(name.len), mode, &ino)
	ans_lock.release()
	if result != 0 {
		data_errno(result)
		return unsafe { nil }
	}
	return this.new_node(parent, name, ino)
}

fn (mut this AnsDataFS) symlink(parent &fs.VFSNode, dest string, name string) &fs.VFSNode {
	mut ino := u32(0)
	ans_lock.acquire()
	result := C.vinix_ans_data_symlink(u32(parent.resource.stat.ino), unsafe { &char(name.str) }, u64(name.len), unsafe { &char(dest.str) }, u64(dest.len), &ino)
	ans_lock.release()
	if result != 0 {
		data_errno(result)
		return unsafe { nil }
	}
	return this.new_node(parent, name, ino)
}

fn (mut this AnsDataFS) link(parent &fs.VFSNode, name string, mut old_node fs.VFSNode) ?&fs.VFSNode {
	ans_lock.acquire()
	result := C.vinix_ans_data_link(u32(parent.resource.stat.ino), unsafe { &char(name.str) }, u64(name.len), u32(old_node.resource.stat.ino))
	ans_lock.release()
	if result != 0 {
		data_errno(result)
		return none
	}
	mut node := this.other_name(parent, name, old_node)
	katomic.inc(mut &old_node.resource.stat.nlink)
	data_directory_changed(parent)
	return node
}

fn (mut this AnsDataFS) rename(old_parent &fs.VFSNode, old_name string,
	new_parent &fs.VFSNode, new_name string, flags int) ? {
	if flags & fs.rename_exchange != 0 {
		errno.set(errno.eopnotsupp)
		return none
	}
	mut replaced := unsafe { &AnsDataResource(nil) }
	if new_name in new_parent.children {
		target := unsafe { new_parent.children[new_name] }
		mut res := target.resource
		if mut res is AnsDataResource {
			if res.in_use() {
				errno.set(errno.ebusy)
				return none
			}
			replaced = res
		}
	}
	ans_lock.acquire()
	result := C.vinix_ans_data_rename(u32(old_parent.resource.stat.ino), unsafe { &char(old_name.str) }, u64(old_name.len), u32(new_parent.resource.stat.ino), unsafe { &char(new_name.str) }, u64(new_name.len), if flags & fs.rename_noreplace == 0 {
		1
	} else {
		0
	})
	if result == 0 && replaced != unsafe { nil } {
		replaced.lost_name()
	}
	ans_lock.release()
	if result != 0 {
		data_errno(result)
		return none
	}
	data_directory_changed(old_parent)
	if voidptr(new_parent) != voidptr(old_parent) {
		data_directory_changed(new_parent)
	}
}

// An explicit vinix.persist=PARTUUID policy mounts the selected ext2 volume
// over /root, which is where the desktop editor and login shell keep user data.
// Failure is fatal to that explicit boot request; it never falls back to RAM
// while pretending that saves will survive a reboot.
pub fn mount_persistent() bool {
	if ans_policy_invalid {
		return false
	}
	if ans_boot_flags & 16 == 0 {
		return true
	}
	if !ans_ready {
		println('ans-data: requested persistent volume is unavailable')
		report('the SSD driver is not running', 0)
		return false
	}
	fs.add_filesystem(&AnsDataFS{}, 'ans-persist')
	fs.mount_at_root('', '/root', 'ans-persist') or {
		println('ans-data: clean supported ext2 volume could not be mounted at /root')
		return false
	}
	ans_data_mounted = true
	println('ans-data: persistent ext2 mounted read-write at /root')
	return true
}
