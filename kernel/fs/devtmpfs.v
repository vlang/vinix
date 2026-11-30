@[has_globals]
module fs

import kbudget
import proc
import stat
import errno
import klock
import memory
import memory.mmap
import resource
import lib
import event.eventstruct
import katomic
import security

@[heap]
struct DevTmpFSResource {
pub mut:
	stat     stat.Stat
	refcount int
	l        klock.Lock
	event    eventstruct.Event
	status   int
	can_mmap bool

	storage  &u8
	capacity u64
	// The interface box its nodes and descriptors hold, freed with it; see
	// TmpFSResource.box.
	box &resource.Resource = unsafe { nil }
}

fn (mut this DevTmpFSResource) boxed() &resource.Resource {
	if this.box == unsafe { nil } {
		this.box = &resource.Resource(this) @[freed]
	}
	return this.box
}

fn (mut this DevTmpFSResource) mmap(_handle voidptr, page u64, flags int) voidptr {
	this.l.acquire()
	defer {
		this.l.release()
	}

	if flags & mmap.map_shared != 0 {
		unsafe {
			return voidptr(memory.kernel_virt2phys(u64(&this.storage[page * page_size])))
		}
	}

	// The process' own copy; with none to be had the fault fails, and a
	// process is killed for the memory rather than the kernel stopped.
	copy_page := memory.pmm_alloc_user(1)
	if copy_page == unsafe { nil } {
		return unsafe { nil }
	}

	unsafe {
		C.memcpy(voidptr(u64(copy_page) + higher_half), &this.storage[page * page_size], page_size)
	}

	return copy_page
}

fn (mut this DevTmpFSResource) release_mapping(_handle voidptr, _page u64,
	physical voidptr, flags int) {
	if flags & mmap.map_shared == 0 {
		memory.pmm_free(physical, 1)
	}
}

fn (mut this DevTmpFSResource) read(_handle voidptr, buf voidptr, loc u64, count u64) ?i64 {
	this.l.acquire()

	mut actual_count := count
	if loc + count > this.stat.size {
		actual_count = u64(count - ((loc + count) - this.stat.size))
	}

	unsafe { C.memcpy(buf, &this.storage[loc], actual_count) }

	this.l.release()

	return i64(actual_count)
}

fn (mut this DevTmpFSResource) write(_handle voidptr, buf voidptr, loc u64, count u64) ?i64 {
	this.l.acquire()

	if loc + count > this.capacity {
		mut new_capacity := this.capacity

		for loc + count > new_capacity {
			new_capacity *= 2
		}

		// A file in /dev is kept in memory as a tmpfs one is, and is refused
		// what programs need to run in for the same reason: see
		// memory/reserve.v. realloc() stops the kernel rather than fail.
		if !memory.file_room(new_capacity / page_size + 1) {
			this.l.release()
			errno.set(errno.enospc)
			return none
		}
		new_storage := memory.realloc(this.storage, new_capacity)

		if new_storage == 0 {
			this.l.release()
			return none
		}

		this.storage = new_storage
		this.capacity = new_capacity
	}

	unsafe { C.memcpy(&this.storage[loc], buf, count) }

	if loc + count > this.stat.size {
		this.stat.size = loc + count
		this.stat.blocks = lib.div_roundup(this.stat.size, this.stat.blksize)
	}

	this.l.release()

	return i64(count)
}

fn (mut this DevTmpFSResource) ioctl(handle voidptr, request u64, argp voidptr) ?int {
	return resource.default_ioctl(handle, request, argp)
}

fn (mut this DevTmpFSResource) filesystem_stat() resource.FileSystemStat {
	return resource.FileSystemStat{
		@type: 0x01021994
		bsize: page_size
		blocks: memory.total_bytes() / page_size
		bfree: memory.free_bytes() / page_size
		bavail: memory.free_bytes() / page_size
		files: u64(-1)
		ffree: u64(-1)
		namelen: 255
		frsize: page_size
	}
}

fn (mut this DevTmpFSResource) unref(_handle voidptr) ? {
	katomic.dec(mut &this.refcount)

	if this.refcount != 0 {
		return
	}

	if stat.isreg(this.stat.mode) {
		memory.free(this.storage)
	}

	unsafe {
		free(voidptr(this.box))
		free(this)
	}
}

fn (mut this DevTmpFSResource) link(_handle voidptr) ? {
	katomic.inc(mut &this.stat.nlink)
}

fn (mut this DevTmpFSResource) unlink(_handle voidptr) ? {
	katomic.dec(mut &this.stat.nlink)
}

fn (mut this DevTmpFSResource) grow(_handle voidptr, new_size u64) ? {
	this.l.acquire()
	defer {
		this.l.release()
	}

	mut new_capacity := this.capacity
	for new_size > new_capacity {
		new_capacity *= 2
	}

	if new_capacity > this.capacity && !memory.file_room(new_capacity / page_size + 1) {
		errno.set(errno.enospc)
		return none
	}
	new_storage := memory.realloc(this.storage, new_capacity)

	if new_storage == 0 {
		return none
	}

	this.storage = new_storage
	this.capacity = new_capacity

	this.stat.size = new_size
	this.stat.blocks = lib.div_roundup(new_size, u64(this.stat.blksize))
}

struct DevTmpFS {
mut:
	// See TmpFS.as_filesystem().
	box &FileSystem = unsafe { nil }
}

fn (mut this DevTmpFS) as_filesystem() &FileSystem {
	if this.box == unsafe { nil } {
		this.box = &FileSystem(this)
	}
	return this.box
}

__global (
	devtmpfs_dev_id        u64
	devtmpfs_inode_counter u64
	devtmpfs_root          &VFSNode
)

fn (this DevTmpFS) instantiate() &FileSystem {
	mut new := &DevTmpFS{}
	return new.as_filesystem()
}

fn (this DevTmpFS) populate(_node &VFSNode) {}

fn (mut this DevTmpFS) mount(parent &VFSNode, name string, _source &VFSNode) ?&VFSNode {
	if devtmpfs_dev_id == 0 {
		devtmpfs_dev_id = resource.create_dev_id()
	}
	if unsafe { devtmpfs_root == 0 } {
		// XXX this will break if devtmpfs is mounted more than once
		// Searchable by everyone, like any /dev: without the x bits nobody
		// but root could reach even /dev/null.
		devtmpfs_root = this.create(parent, name, 0o755 | stat.ifdir)
	}
	return devtmpfs_root
}

// TODO	should it be maybe `mut parent`? doesn't `create_node` mutate `parent` in `unsafe`(passing it to `mut` field)?
fn (mut this DevTmpFS) create(parent &VFSNode, name string, mode u32) &VFSNode {
	mut new_node := create_node(this.as_filesystem(), parent, name, stat.isdir(mode))

	mut new_resource := &DevTmpFSResource{
		storage: unsafe { nil }
		refcount: 1
	}

	if stat.isreg(mode) {
		new_resource.capacity = 4096
		new_resource.storage = memory.malloc(new_resource.capacity)
		new_resource.can_mmap = true
	}

	new_resource.stat.size = 0
	new_resource.stat.blocks = 0
	new_resource.stat.blksize = 512
	new_resource.stat.dev = devtmpfs_dev_id
	new_resource.stat.ino = devtmpfs_inode_counter++
	new_resource.stat.mode = mode
	new_resource.stat.nlink = 1

	new_resource.stat.atim = realtime_clock
	new_resource.stat.ctim = realtime_clock
	new_resource.stat.mtim = realtime_clock

	new_node.resource = new_resource.boxed()

	return new_node
}

fn (mut this DevTmpFS) link(parent &VFSNode, path string, mut old_node VFSNode) ?&VFSNode {
	mut new_node := create_node(this.as_filesystem(), parent, path, false)

	katomic.inc(mut &old_node.resource.refcount)
	katomic.inc(mut &old_node.resource.stat.nlink)

	new_node.resource = old_node.resource
	new_node.children = old_node.children
	new_node.seat = old_node.seat

	return new_node
}

fn (mut this DevTmpFS) rename(_old_parent &VFSNode, _old_name string,
	_new_parent &VFSNode, _new_name string, _flags int) ? {}

fn (mut this DevTmpFS) symlink(parent &VFSNode, dest string, target string) &VFSNode {
	mut new_node := create_node(this.as_filesystem(), parent, target, false)

	mut new_resource := &DevTmpFSResource{
		storage: unsafe { nil }
		refcount: 1
	}

	new_resource.stat.size = u64(target.len)
	new_resource.stat.blocks = 0
	new_resource.stat.blksize = 512
	new_resource.stat.dev = devtmpfs_dev_id
	new_resource.stat.ino = devtmpfs_inode_counter++
	new_resource.stat.mode = stat.iflnk | 0o777
	new_resource.stat.nlink = 1

	new_resource.stat.atim = realtime_clock
	new_resource.stat.ctim = realtime_clock
	new_resource.stat.mtim = realtime_clock

	new_node.resource = new_resource.boxed()

	// A copy of its own, as every filesystem keeps: symlinkat(2) frees the
	// text it was given.
	new_node.symlink_target = dest.clone()

	return new_node
}

fn ensure_devtmpfs_dir(parent &VFSNode, name string) &VFSNode {
	if name in parent.children {
		return unsafe { parent.children[name] or { panic('devtmpfs: missing child ${name}') } }
	}
	node := create_devtmpfs_dir(parent, name)
	publish_child(parent, name, node)
	return node
}

fn create_devtmpfs_dir(parent &VFSNode, name string) &VFSNode {
	// `name` may point into a longer path; the node keeps a copy.
	// Mounts instantiate their own filesystem. Children must use that same
	// instance so later namespace checks recognize them as part of this mount.
	mut new_node := create_node(parent.filesystem, parent, name.clone(), true)
	mut new_resource := &DevTmpFSResource{
		storage: unsafe { nil }
		refcount: 1
	}

	new_resource.stat.size = 0
	new_resource.stat.blocks = 0
	new_resource.stat.blksize = 512
	new_resource.stat.dev = devtmpfs_dev_id
	new_resource.stat.ino = devtmpfs_inode_counter++
	new_resource.stat.mode = stat.ifdir | 0o755
	new_resource.stat.nlink = 1
	new_resource.stat.atim = realtime_clock
	new_resource.stat.ctim = realtime_clock
	new_resource.stat.mtim = realtime_clock

	new_node.resource = new_resource.boxed()
	new_node.create_dotentries(parent)
	return new_node
}

// Whether a device, by the name it is registered under, belongs to the
// seat: what shows the screen, what reads the keyboard and the pointer,
// what plays and records sound, the radio, and the kernel's console, which is
// both a keyboard and something a person reads. Terminals of the pseudo kind are
// not: they belong to whoever opened their master. `tty` is not either: it
// is whatever terminal the caller already has.
fn seat_device_name(name string) bool {
	for whole in ['console', 'pointer', 'mouse', 'dsp', 'mixer', 'audio', 'display-hpd', 'apple-panel-bl', 'wlan0']! {
		if name == whole {
			return true
		}
	}
	for prefix in ['fb', 'dri/', 'input/', 'tty', 'dsp', 'mixer', 'video', 'snd/']! {
		if name.len > prefix.len && name.starts_with(prefix) {
			// ttyS0 and its like are serial lines, not the seat.
			if prefix == 'tty' && (name[3] < `0` || name[3] > `9`) {
				continue
			}
			return true
		}
	}
	return false
}

pub fn devtmpfs_add_device(device &resource.Resource, name string) {
	if stat.isblk(device.stat.mode) {
		mut actual_device := unsafe { device }
		security.register_block_device(resource.block_identity(mut actual_device))
	}
	vfs_lock.acquire()
	defer {
		vfs_lock.release()
	}

	mut parent := devtmpfs_root
	mut leaf := name

	if name.contains('/') {
		// Every pty's pts/N comes and goes through here. The components are
		// views into `name`, where split() made copies nothing freed, and the
		// node is given a copy of its own name.
		mut last := ''
		mut start := 0
		for end := 0; end <= name.len; end++ {
			if end < name.len && name[end] != `/` {
				continue
			}
			if end > start {
				if last.len > 0 {
					parent = ensure_devtmpfs_dir(parent, last)
				}
				last = unsafe { tos(name.str + start, end - start) }
			}
			start = end + 1
		}
		if last.len == 0 {
			return
		}
		leaf = last.clone()
	}

	if leaf.len == 0 {
		return
	}

	publish_devtmpfs_device(device, parent, leaf, seat_device_name(name))
}

// Check both DRM names under the same writer lock before transferring
// either resource to devtmpfs. A nil render resource requests only a card.
pub fn devtmpfs_add_dri_devices(card &resource.Resource, card_name string,
	render &resource.Resource, render_name string) ? {
	vfs_lock.acquire()
	defer { vfs_lock.release() }

	if devtmpfs_root == unsafe { nil } {
		errno.set(errno.enodev)
		return none
	}
	mut parent := unsafe { devtmpfs_root.children['dri'] or { &VFSNode(nil) } }
	if parent != unsafe { nil } {
		if parent.children == unsafe { nil } || !stat.isdir(parent.resource.stat.mode) {
			errno.set(errno.enotdir)
			return none
		}
		if card_name in parent.children || (render != unsafe { nil } && render_name in parent.children) {
			errno.set(errno.eexist)
			return none
		}
	}
	mut primary_leaf := prepare_dri_leaf(card_name)?
	mut render_leaf := unsafe { &VFSNode(nil) }
	if render != unsafe { nil } {
		render_leaf = prepare_dri_leaf(render_name) or {
			memory.free(primary_leaf.name.str)
			memory.free(primary_leaf)
			return none
		}
	}
	new_directory := parent == unsafe { nil }
	if new_directory {
		parent = create_devtmpfs_dir(devtmpfs_root, 'dri')
	}
	primary_leaf.parent = unsafe { parent }
	primary_leaf.filesystem = parent.filesystem
	init_devtmpfs_node(mut primary_leaf, card, true)
	if render_leaf != unsafe { nil } {
		render_leaf.parent = unsafe { parent }
		render_leaf.filesystem = parent.filesystem
		init_devtmpfs_node(mut render_leaf, render, true)
	}
	// Readers see both leaves together, including when the directory first appears.
	children_lock.acquire()
	unsafe {
		parent.children[primary_leaf.name] = primary_leaf
		if render_leaf != nil {
			parent.children[render_leaf.name] = render_leaf
		}
		if new_directory {
			devtmpfs_root.children['dri'] = parent
		}
	}
	children_lock.release()
}

// No namespace or resource reference is transferred until publication.
fn prepare_dri_leaf(name string) ?&VFSNode {
	storage := memory.malloc_packed_fallible(sizeof(VFSNode))
	if storage == unsafe { nil } {
		errno.set(errno.enomem)
		return none
	}
	name_storage := memory.malloc_packed_fallible(u64(name.len) + 1)
	if name_storage == unsafe { nil } {
		memory.free(storage)
		errno.set(errno.enomem)
		return none
	}
	mut node := unsafe { &VFSNode(storage) }
	unsafe {
		C.memcpy(name_storage, name.str, name.len)
		(&u8(name_storage))[name.len] = 0
		*node = VFSNode{
			name: tos(&u8(name_storage), name.len)
		}
	}
	return node
}

// Caller holds vfs_lock. The node takes ownership of leaf. A leaf belongs to
// its directory's mount, as ensure_devtmpfs_dir's directories do: each mount
// instantiates its own filesystem, and link(2) and rename(2) refuse to cross
// from one to another.
fn publish_devtmpfs_device(device &resource.Resource, parent &VFSNode, leaf string, seat bool) {
	mut new_node := create_node(parent.filesystem, parent, leaf, false)
	init_devtmpfs_node(mut new_node, device, seat)
	publish_child(parent, new_node.name, new_node)
}

fn init_devtmpfs_node(mut new_node VFSNode, device &resource.Resource, seat bool) {
	new_node.resource = unsafe { device }
	new_node.seat = seat
	new_node.resource.stat.dev = devtmpfs_dev_id
	new_node.resource.stat.ino = devtmpfs_inode_counter++
	new_node.resource.stat.nlink = 1
	new_node.resource.stat.atim = realtime_clock
	new_node.resource.stat.ctim = realtime_clock
	new_node.resource.stat.mtim = realtime_clock
}

// Remove a dynamically-created device node. The resource held one reference
// on behalf of the node; open file descriptions keep their own references and
// can therefore drain normally after the pathname disappears.
//
// The node itself goes the way an unlinked file's does (see removed.v), once
// the last description that leads to it has: they count themselves in it, and
// a shell whose terminal window closed first still had its /dev/pts/N open.
// Freed here at once, it was then written to as each of those closed -- the
// last one's close is what removes a pty's node -- and the kernel heap
// reported a 192-byte object written after it was freed.
pub fn devtmpfs_remove_device(name string, expected &resource.Resource) bool {
	mut node := detach_device_node(name, expected) or { return false }
	retire_detached_device(mut node)
	return true
}

// Remove both matching DRM names in one directory update. Each name's
// namespace reference is released once the map no longer exposes either name.
pub fn devtmpfs_remove_dri_devices(card &resource.Resource, card_name string,
	render &resource.Resource, render_name string) {
	vfs_lock.acquire()
	if devtmpfs_root == unsafe { nil } || 'dri' !in devtmpfs_root.children {
		vfs_lock.release()
		return
	}
	mut parent := unsafe { devtmpfs_root.children['dri'] }
	children_lock.acquire()
	mut render_leaf := detach_dri_leaf(mut parent, render_name, render)
	mut primary_leaf := detach_dri_leaf(mut parent, card_name, card)
	children_lock.release()
	drop_device_name(mut render_leaf)
	drop_device_name(mut primary_leaf)
	vfs_lock.release()
	retire_detached_device(mut render_leaf)
	retire_detached_device(mut primary_leaf)
}

// Caller holds vfs_lock and children_lock.
fn detach_dri_leaf(mut parent VFSNode, name string, expected &resource.Resource) &VFSNode {
	mut node := matching_device_node(parent, name, expected)
	if node != unsafe { nil } {
		hold_parent(mut node)
		parent.children.delete(name)
	}
	return node
}

fn retire_detached_device(mut node VFSNode) {
	if node == unsafe { nil } { return }
	node.orphan = true
	if katomic.load(&node.handles) == 0 {
		retire_node(mut node)
	}
}

// Take a device node out of devtmpfs, and its name's reference to its
// resource; the node, for the caller to retire.
fn detach_device_node(name string, expected &resource.Resource) ?&VFSNode {
	vfs_lock.acquire()
	defer {
		vfs_lock.release()
	}

	mut parent := devtmpfs_root
	mut leaf := name
	if name.contains('/') {
		// Views into `name`, as in devtmpfs_add_device().
		mut last := ''
		mut start := 0
		for end := 0; end <= name.len; end++ {
			if end < name.len && name[end] != `/` {
				continue
			}
			if end > start {
				if last.len > 0 {
					if parent.children == unsafe { nil } || last !in parent.children {
						return none
					}
					parent = unsafe { parent.children[last] }
				}
				last = unsafe { tos(name.str + start, end - start) }
			}
			start = end + 1
		}
		if last.len == 0 {
			return none
		}
		leaf = last
	}

	mut node := matching_device_node(parent, leaf, expected)
	if node == unsafe { nil } { return none }
	if node.resource is LogicalVolume && pinned(node) { errno.set(errno.ebusy); return none }
	hold_parent(mut node)
	remove_child(parent, leaf)
	drop_device_name(mut node)
	return node
}

fn matching_device_node(parent &VFSNode, name string, expected &resource.Resource) &VFSNode {
	if expected == unsafe { nil } || parent == unsafe { nil } || parent.children == unsafe { nil }
		|| name !in parent.children { return unsafe { nil } }
	node := unsafe { parent.children[name] }
	// A reused pathname can already belong to a different device.
	if voidptr(node.resource) != voidptr(expected) { return unsafe { nil } }
	return node
}

fn drop_device_name(mut node VFSNode) {
	if node == unsafe { nil } { return }
	node.resource.stat.nlink = 0
	mut removed_resource := node.resource
	removed_resource.unref(unsafe { nil }) or {}
}

pub fn devtmpfs_get_root() &VFSNode {
	return devtmpfs_root
}

// The mapper directory and its managed endpoints have stable names. Refuse
// collisions atomically under the namespace lock; policy registration is
// owned by the volume registry rather than the permanent driver inventory.
__global logical_volume_directory &VFSNode

fn managed_volume_node(node &VFSNode) bool {
	if node == unsafe { nil } { return false }
	if voidptr(node) == voidptr(logical_volume_directory) { return true }
	return node.resource != unsafe { nil } && node.resource is LogicalVolume
}

// Alias wrappers remain removable, but cannot acquire permanent mount pins
// when their backing endpoint can be detached independently.
fn volume_mount_node(node &VFSNode) bool {
 if managed_volume_node(node) { return true }
 if node == unsafe { nil } || node.resource == unsafe { nil } { return false }
 mut backing := node.resource
 for _ in 0 .. 256 {
  actual := backing
  if actual == unsafe { nil } { return false }
  if actual is LogicalVolume { return true }
  if actual is MknodDeviceResource { backing = actual.backing } else { return false }
 }
 return true
}

fn devtmpfs_add_volume(device &resource.Resource, name string) ? {
	charge := proc.reserve_kernel(.file, 8192)?
	mut transferred := false
	defer { if !transferred { kbudget.release(charge) } }
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	if 'mapper' in devtmpfs_root.children {
		candidate := unsafe { devtmpfs_root.children['mapper'] }
		if !stat.isdir(candidate.resource.stat.mode) || voidptr(candidate.filesystem) != voidptr(devtmpfs_root.filesystem)
			|| candidate.mountpoint != unsafe { nil } || candidate.ns_mounts != 0 {
			errno.set(errno.enotdir); return none
		}
	}
	mut parent := ensure_devtmpfs_dir(devtmpfs_root, 'mapper')
	logical_volume_directory = parent
	leaf := unsafe { tos(name.str + 7, name.len - 7) }
	if leaf in parent.children { errno.set(errno.eexist); return none }
	mut node := create_node(parent.filesystem, parent, leaf.clone(), false)
	node.kernel_charge = charge
	transferred = true
	node.resource = unsafe { device }
	node.resource.stat.dev = devtmpfs_dev_id
	node.resource.stat.ino = devtmpfs_inode_counter++
	node.resource.stat.nlink = 1
	node.resource.stat.atim = realtime_clock
	node.resource.stat.ctim = realtime_clock
	node.resource.stat.mtim = realtime_clock
	publish_child(parent, leaf, node)
}
