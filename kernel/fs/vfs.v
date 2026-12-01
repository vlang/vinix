@[has_globals]
module fs

import kbudget
import resource
import stat
import katomic
import klock
import memory.mmap
import proc
import file
import drm
import errno
import security
import ioctl
import time
import usercopy
import lib

pub const at_fdcwd = -100
pub const at_empty_path = 0x1000
pub const at_symlink_follow = 0x400
pub const at_symlink_nofollow = 0x100
pub const at_removedir = 0x200
pub const at_eaccess = 0x200
pub const seek_cur = 1
pub const seek_end = 2
pub const seek_set = 0
pub const seek_data = 3
pub const seek_hole = 4
pub const resolve_no_xdev = u64(0x01)
pub const resolve_no_magiclinks = u64(0x02)
pub const resolve_no_symlinks = u64(0x04)
pub const resolve_beneath = u64(0x08)
// Resolve as if the descriptor's directory were the root (openat2).
pub const resolve_in_root = u64(0x10)

pub interface FileSystem {
mut:
	instantiate() &FileSystem
	populate(&VFSNode)
	mount(&VFSNode, string, &VFSNode) ?&VFSNode
	create(&VFSNode, string, u32) &VFSNode
	symlink(&VFSNode, string, string) &VFSNode
	link(&VFSNode, string, mut VFSNode) ?&VFSNode
	rename(&VFSNode, string, &VFSNode, string, int) ?
}

pub struct VFSNode {
pub mut:
	kernel_charge kbudget.Charge
	mountpoint     &VFSNode           = unsafe { nil }
	redir          &VFSNode           = unsafe { nil }
	resource       &resource.Resource = unsafe { nil }
	filesystem     &FileSystem        = unsafe { nil }
	name           string
	parent         &VFSNode             = unsafe { nil }
	children       &map[string]&VFSNode = unsafe { nil }
	symlink_target string
	// Enforced independently of mount flags for immutable on-disk trees.
	read_only bool
	// A procfs link that leads to a node rather than to a path: an open
	// descriptor, a namespace or a running program.
	magic_target &VFSNode = unsafe { nil }
	// How many mount namespaces other than the initial one mount something
	// on this node, or unmount what the initial one has there; see mount.v.
	ns_mounts int
	// Set once the node has been the root of a mount, which is when `..`
	// has to consult the mount table instead of following the parent.
	mount_root bool
	// Set when the directory is removed; see unlink().
	removed bool
	// A device of the seat: the display, the keyboard, the pointer, sound.
	// Opening it, and every use of the descriptor after, follows who holds
	// the seat; see proc/login.v.
	seat bool
	// What an overlay node is made of; see overlay.v.
	overlay &OverlayEntry = unsafe { nil }
	// Intrusive owners of a staging work directory; invalidated on removal.
	overlay_work_owners &OverlayFS = unsafe { nil }
	// How many open-file descriptions lead to this node, whether no name does
	// any more, and whether it has been handed to the grace queue; see
	// removed.v. Overlay entries count their backing-node ownership; mounts
	// retain their existing lifetime pins.
	handles       int
	orphan        bool
	retired       u32
	// Unlinked children keep their old parent until their node is reclaimed.
	// Dot redirects do not count: the directory owns them, without a cycle.
	parent_refs int
	parent_held u32
	// A removed directory keeps its namespace resource reference until reap.
	directory_resource bool
	// The retired queue node owns its resource until its last use and grace.
	retained_resource bool
	// Active and still-reachable detached mounts of this mqueue inode.
	mqueue_views u64
	directory_released u64
	overlay_refs  int
	mount_covered bool
	// Set on a directory whose entries are still only on its disk: ext2 reads a
	// directory in when it is first looked in rather than the whole volume at
	// mount. See ensure_loaded().
	unloaded u32
}

__global (
	vfs_lock    klock.Lock
	children_lock klock.Lock
	vfs_root    &VFSNode
	filesystems map[string]&FileSystem
)

// Read a directory's entries in from its filesystem if that has not been done
// yet. Looking a name up does it; so must anything that looks at what a
// directory holds as a whole (its being empty, a listing, an overlay's merge),
// which a walk does not: a walk loads the directory it looks a name up in,
// not the one it ends at. Never called with children_lock held.
pub fn ensure_loaded(node &VFSNode) bool {
	if node == unsafe { nil } || katomic.load(&node.unloaded) == 0 {
		return true
	}
	node.filesystem.populate(node)
	// Still unloaded: reading it failed, and errno says why. The directory
	// must not then pass for empty, nor a name in it for absent.
	return katomic.load(&node.unloaded) == 0
}

// Protect map storage separately from the VFS writer lock. Path walkers also
// run inside writer operations, so they cannot acquire vfs_lock recursively.
// Only copy pointers or change map storage here; callbacks and node retirement
// run after unlocking. The removed-node grace period protects copied pointers.
fn lookup_child_synced(node &VFSNode, name string) &VFSNode {
	if is_mqueue_directory(node) && name != '.' && name != '..' {
		return mqueue_lookup(node, name)
	}
	if is_procfs_resource(node.resource) || is_sysfs_resource(node.resource) {
		return lookup_child(node, name)
	}
	if !ensure_loaded(node) { return unsafe { nil } }
	children_lock.acquire()
	child := lookup_child(node, name)
	children_lock.release()
	return child
}

fn directory_snapshot_synced(node &VFSNode) ([]string, []&VFSNode) {
	if is_mqueue_directory(node) { return []string{}, mqueue_snapshot(node) }
	if is_procfs_resource(node.resource) || is_sysfs_resource(node.resource) {
		return directory_snapshot(node)
	}
	ensure_loaded(node)
	children_lock.acquire()
	names, nodes := directory_snapshot(node)
	children_lock.release()
	return names, nodes
}

pub fn publish_child(parent &VFSNode, name string, child &VFSNode) {
	children_lock.acquire()
	mut directory := unsafe { parent }
	unsafe { directory.children[name] = child }
	children_lock.release()
}

fn remove_child(parent &VFSNode, name string) {
	children_lock.acquire()
	mut directory := unsafe { parent }
	directory.children.delete(name)
	children_lock.release()
}

pub fn create_node(filesystem &FileSystem, parent &VFSNode, name string, dir bool) &VFSNode {
	mut node := &VFSNode{
		name:       name
		parent:     unsafe { parent }
		mountpoint: unsafe { nil }
		redir:      unsafe { nil }
		children:   unsafe { nil }
		resource:   &resource.Resource(unsafe { nil })
		filesystem: unsafe { filesystem }
	}
	if dir {
		node.children = &map[string]&VFSNode{}
	}
	return node
}

pub fn add_filesystem(filesystem &FileSystem, identifier string) {
	unsafe {
		filesystems[identifier] = filesystem
	}
}

pub fn initialise() {
	vfs_root = create_node(&TmpFS(unsafe { nil }), &VFSNode(unsafe { nil }), '', false)
	file.on_handle_released(release_handle_node)
	mmap.on_executable_node(retain_handle_node, release_handle_node)
	proc.on_directory_released(node_reference_releasing)
	file.on_mount_flags(raw_mount_flags)
	file.on_mount_writer_released(release_mount_writer)

	filesystems = map[string]&FileSystem{}

	// Install filesystems by name string
	filesystems['tmpfs'] = &TmpFS{}
	filesystems['devtmpfs'] = &DevTmpFS{}
	filesystems['procfs'] = &ProcFS{}
	filesystems['sysfs'] = &SysFS{}
	filesystems['cgroup2'] = &CGroupFS{}
	filesystems['9p'] = &NinePFS{}
	filesystems['smb2'] = &SMB2FS{}
	filesystems['nfs'] = &NFSFS{}
	init_mount_tables()
}

fn reduce_node(node &VFSNode, follow_symlinks bool) &VFSNode {
	return reduce_node_bounded(node, follow_symlinks, 0, true)
}

fn reduce_node_bounded(node &VFSNode, follow_symlinks bool, depth int, effective bool) &VFSNode {
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	if !starting_mount(node, identity) { return unsafe { nil } }
	return reduce_node_on_mount(node, follow_symlinks, depth, effective, identity)
}

fn reduce_node_on_mount(node &VFSNode, follow_symlinks bool, depth int, effective bool, identity &lib.MountContext) &VFSNode {
	return reduce_node_resolved(node, follow_symlinks, depth, effective, identity, 0)
}

fn reduce_node_resolved(node &VFSNode, follow_symlinks bool, depth int, effective bool, identity &lib.MountContext, resolve u64) &VFSNode {
	if depth > 64 { errno.set(errno.eloop); return unsafe { nil } }
	if node == unsafe { nil } { errno.set(errno.enoent); return unsafe { nil } }
	if node.resource != unsafe { nil } && voidptr(node.resource) == voidptr(retired_mqueue_resource) {
		errno.set(errno.enoent)
		return unsafe { nil }
	}
	if unsafe { node.redir != 0 } {
		return reduce_node_resolved(node.redir, follow_symlinks, depth + 1, effective, identity, resolve)
	}
	previous_mount := lib.mount_context_top(identity)
	if !self_mount_at(node, identity) { return unsafe { nil } }
	if !resolve_mount_allowed(resolve, previous_mount, identity) { return unsafe { nil } }
	mounted := mount_of(node)
	if mounted != unsafe { nil } {
		if resolve & resolve_no_xdev != 0 { errno.set(errno.exdev); return unsafe { nil } }
		if !mount_at(node, mounted, identity) { return unsafe { nil } }
		return reduce_node_resolved(mounted, follow_symlinks, depth + 1, effective, identity, resolve)
	}
	// Check the inode actually being followed, including links reached inside
	// another link's target. A separate pathname precheck races with rename.
	if follow_symlinks && node.resource != unsafe { nil }
		&& stat.islnk(node.resource.stat.mode) && resolve & resolve_no_symlinks != 0 {
		errno.set(errno.eloop)
		return unsafe { nil }
	}
	if follow_symlinks && !procfs_may_follow(node) {
		errno.set(errno.eacces)
		return unsafe { nil }
	}
	if follow_symlinks && node.magic_target != unsafe { nil } {
		if resolve & resolve_no_magiclinks != 0 {
			errno.set(errno.eloop)
			return unsafe { nil }
		}
		// A magic link can lead anywhere: a lookup scoped to a root refuses it
		// (Linux returns EXDEV).
		if resolve & (resolve_in_root | resolve_beneath) != 0 {
			errno.set(errno.exdev)
			return unsafe { nil }
		}
		target := magic_link_mount(node, identity)
		if target == unsafe { nil } { return unsafe { nil } }
		if !resolve_mount_allowed(resolve, previous_mount, identity) { return unsafe { nil } }
		return reduce_node_resolved(target, follow_symlinks, depth + 1, effective, identity, resolve)
	}
	if follow_symlinks && procfs_is_dynamic_link(node) {
		// /proc/self and /proc/thread-self name the reading process, so their
		// target cannot be a string stored on the node.
		target := procfs_dynamic_link_target(node)
		if target.len == 0 {
			errno.set(errno.enoent)
			return unsafe { nil }
		}
		_, next_node, _ := walk_path_resolved(node.parent, target, depth + 1, effective, identity, resolve)
		// Made afresh for every walk through the link, and nothing the walk
		// returned points into it.
		unsafe { target.free() }
		if unsafe { next_node == 0 } {
			return unsafe { nil }
		}
		return reduce_node_resolved(next_node, follow_symlinks, depth + 1, effective, identity, resolve)
	}
	// A descriptor that no name leads to is reached through the link itself.
	if follow_symlinks && is_anonymous_descriptor_link(node) {
		if resolve & resolve_no_magiclinks != 0 {
			errno.set(errno.eloop)
			return unsafe { nil }
		}
		if resolve & (resolve_in_root | resolve_beneath) != 0 {
			errno.set(errno.exdev)
			return unsafe { nil }
		}
		return unsafe { node }
	}
	if node.symlink_target.len != 0 && follow_symlinks == true {
		// Resolving a link reads its contents even when the target is public.
		mac_node(node, proc.mac_read) or { return unsafe { nil } }
		target := node.symlink_target
		_, next_node, _ := walk_path_resolved(node.parent, target, depth + 1,
			effective, identity, resolve)
		if unsafe { next_node == 0 } {
			return unsafe { nil }
		}
		return reduce_node_resolved(next_node, follow_symlinks, depth + 1, effective, identity, resolve)
	}
	return unsafe { node }
}

// Resolve `path`, returning the directory it ends in, the node it names (nil
// when that does not exist yet) and its final component. The component points
// into `path`: a caller that makes a node with it gives the node a copy, and
// copying it for every lookup left the copies behind on every other path.
fn walk_path(parent &VFSNode, path string, depth int, effective bool) (&VFSNode, &VFSNode, string) {
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	if !starting_mount(parent, identity) { return unsafe { nil }, unsafe { nil }, '' }
	return walk_path_on_mount(parent, path, depth, effective, identity)
}

fn walk_path_on_mount(parent &VFSNode, path string, depth int, effective bool, identity &lib.MountContext) (&VFSNode, &VFSNode, string) {
	return walk_path_resolved(parent, path, depth, effective, identity, 0)
}

fn walk_path_resolved(parent &VFSNode, path string, depth int, effective bool, identity &lib.MountContext, resolve u64) (&VFSNode, &VFSNode, string) {
	return walk_path_bounded(parent, path, depth, effective, identity, resolve, unsafe { nil })
}

fn walk_path_bounded(parent &VFSNode, path string, depth int, effective bool, identity &lib.MountContext, resolve u64, boundary &VFSNode) (&VFSNode, &VFSNode, string) {
	if depth > 64 { errno.set(errno.eloop); return unsafe { nil }, unsafe { nil }, '' }
	if path.len > 4096 { errno.set(errno.einval); return unsafe { nil }, unsafe { nil }, '' }
	if path.len == 0 {
		errno.set(errno.enoent)
		return unsafe { nil }, unsafe { nil }, ''
	}
	mut index := u64(0)
	mut current_node := reduce_node_resolved(parent, false, depth + 1, effective, identity, resolve)
	if current_node == unsafe { nil } { return unsafe { nil }, unsafe { nil }, '' }

	if path[index] == `/` {
		previous_mount := lib.mount_context_top(identity)
		root := root_with_context(identity) or { return unsafe { nil }, unsafe { nil }, '' }
		if !resolve_mount_allowed(resolve, previous_mount, identity) { return unsafe { nil }, unsafe { nil }, '' }
		current_node = reduce_node_resolved(root, false, depth + 1, effective, identity, resolve)
		for path[index] == `/` {
			if index == u64(path.len) - 1 {
				return current_node, current_node, ''
			}
			index++
		}
	}

	for {
		start := index
		for index < path.len && path[index] != `/` {
			index++
		}
		// A view into `path`, not a copy: looking a name up needs none, and
		// the copies made here for every component of every path were never
		// freed.
		elem_str := unsafe { tos(path.str + start, int(index - start)) }

		for index < path.len && path[index] == `/` {
			index++
		}

		last := index == u64(path.len)

		current_node = reduce_node_resolved(current_node, false, depth + 1, effective, identity, resolve)
		if current_node == unsafe { nil } { return unsafe { nil }, unsafe { nil }, '' }

		if current_node == unsafe { nil } || current_node.resource == unsafe { nil }
			|| current_node.children == unsafe { nil } || !stat.isdir(current_node.resource.stat.mode) {
			errno.set(errno.enotdir)
			return unsafe { nil }, unsafe { nil }, ''
		}
		check_access(current_node, access_exec, effective) or { return unsafe { nil }, unsafe { nil }, '' }
		mut new_node := &VFSNode(unsafe { nil })
		if elem_str == '..' {
			if current_node == boundary {
				errno.set(errno.exdev)
				return unsafe { nil }, unsafe { nil }, ''
			}
			// The way out of a directory depends on how it was reached: see
			// logical_parent().
			previous_mount := lib.mount_context_top(identity)
			parent_node := parent_on_mount(current_node, identity)
			if parent_node == unsafe { nil } { return unsafe { nil }, unsafe { nil }, '' }
			if !resolve_mount_allowed(resolve, previous_mount, identity) { return unsafe { nil }, unsafe { nil }, '' }
			new_node = reduce_node_resolved(parent_node, false, depth + 1,
				effective, identity, resolve)
		} else {
			// A directory that could not be read in fails the walk with its
			// errno: its names are not absent.
			if !ensure_loaded(current_node) { return unsafe { nil }, unsafe { nil }, '' }
			if !overlay_lookup_refresh(current_node) { return unsafe { nil }, unsafe { nil }, '' }
			child := lookup_child_synced(current_node, elem_str)
			if child == unsafe { nil } {
				errno.set(errno.enoent)
				if last == true {
					return current_node, unsafe { nil }, elem_str
				}
				return unsafe { nil }, unsafe { nil }, ''
			}

			new_node = reduce_node_resolved(child, false,
				depth + 1, effective, identity, resolve)
		}

		if last == true {
			return current_node, new_node, elem_str
		}

		if new_node == unsafe { nil } { return unsafe { nil }, unsafe { nil }, '' }
		current_node = new_node

		if stat.islnk(current_node.resource.stat.mode) {
			current_node = reduce_node_resolved(current_node, true, depth + 1, effective, identity, resolve)
			if voidptr(current_node) == unsafe { nil } {
				return unsafe { nil }, unsafe { nil }, ''
			}
		}

		if !stat.isdir(current_node.resource.stat.mode) {
			errno.set(errno.enotdir)
			return unsafe { nil }, unsafe { nil }, ''
		}
	}

	errno.set(errno.enoent)
	return unsafe { nil }, unsafe { nil }, ''
}

fn resolve_mount_allowed(resolve u64, previous voidptr, identity &lib.MountContext) bool {
	if resolve & resolve_no_xdev != 0 && previous != lib.mount_context_top(identity) {
		errno.set(errno.exdev)
		return false
	}
	return true
}

// Whether a directory descriptor argument is AT_FDCWD. A descriptor is a C
// int, and only its low 32 bits are the caller's: the AArch64 procedure call
// standard leaves the rest of the register to whatever was there, and Linux
// reads the int alone. GNU tar's mkdirat(AT_FDCWD, ...) came in as
// 0xffffff9c, was taken for descriptor 4294967196, and failed with EBADF.
pub fn is_fdcwd(dirfd int) bool {
	return i32(dirfd) == i32(at_fdcwd)
}

fn get_parent_dir(dirfd int, path string) ?&VFSNode {
	is_absolute := path[0] == `/`

	current_process := proc.current_thread().process

	mut parent := &VFSNode(unsafe { nil })

	if is_absolute == true {
		parent = calling_root()
	} else {
		if is_fdcwd(dirfd) {
			parent = unsafe { &VFSNode(proc.current_directory_of(current_process)) }
		} else {
			// The lookup's reference is given back once the directory's node
			// is known; nodes outlive the descriptors that name them. Keeping
			// it held every directory any *at() call had named open for good.
			mut dir_fd := file.fd_from_fdnum(current_process, int(i32(dirfd))) or { return none }
			dir_handle := dir_fd.handle
			if stat.isdir(dir_handle.resource.stat.mode) == false {
				dir_fd.unref()
				errno.set(errno.enotdir)
				return none
			}
			parent = unsafe { &VFSNode(dir_handle.node) }
			dir_fd.unref()
		}
	}

	return parent
}

// Whether a change may not be made through `node`: its filesystem is
// read-only, or the mount it is in has been made so.
fn read_only(node &VFSNode) bool {
	return node.read_only || in_read_only_mount(node)
}

pub fn get_node(parent &VFSNode, path string, follow_links bool) ?&VFSNode {
	return get_node_with_credentials(parent, path, follow_links, true)
}

fn get_node_with_credentials(parent &VFSNode, path string, follow_links bool,
	effective bool) ?&VFSNode {
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	if !starting_mount(parent, identity) { return none }
	return get_node_with_credentials_on_mount(parent, path, follow_links, effective, identity)
}

fn get_node_with_credentials_on_mount(parent &VFSNode, path string, follow_links bool,
	effective bool, identity &lib.MountContext) ?&VFSNode {
	_, node, _ := walk_path_on_mount(parent, path, 0, effective, identity)
	if voidptr(node) == unsafe { nil } {
		return none
	}
	if follow_links == true {
		ret := reduce_node_on_mount(node, true, 0, effective, identity)
		if unsafe { ret == 0 } {
			return none
		}
		return ret
	}
	return node
}

// Kernel subsystems that discover boot-time storage do not receive a process
// working directory. Keep the root pointer private and expose only the scoped
// mount operation they need.
pub fn mount_at_root(source string, target string, filesystem string) ? {
	return mount(vfs_root, source, target, filesystem)
}

pub fn (mut node VFSNode) create_dotentries(parent &VFSNode) {
	// Create . and .. entries
	mut dot := create_node(node.filesystem, node, '.', false)
	mut dotdot := create_node(node.filesystem, node, '..', false)
	unsafe {
		dot.redir = node
		dotdot.redir = parent
	}
	publish_child(node, '.', dot)
	publish_child(node, '..', dotdot)
}

// The path of a node as the calling process sees it: from its root, through
// the mounts of its namespace. A node that cannot be reached from there is
// named by its path from the system root instead.
pub fn pathname(node &VFSNode) string {
	if node == unsafe { nil } {
		return '/'
	}
	return path_from_root(node, calling_root()) or { global_pathname(node) }
}

fn global_pathname(node &VFSNode) string {
	// Nodes rather than their names; see path_from_root().
	mut components := []&VFSNode{cap: 32} @[freed]
	components.flags |= .noslices
	defer {
		unsafe { components.free() }
	}

	mut current_node := unsafe { node }

	for current_node != unsafe { nil } {
		if current_node.name == '' {
			break
		}
		components << current_node
		current_node = current_node.parent
	}

	if components.len == 0 {
		return '/'
	}

	return join_path(components)
}

// `/` and the names of `nodes` in reverse, the order a walk up from a node
// collects them in. Built in one buffer: appending to a string makes a new one
// for each component and nothing frees the ones before, which every /proc link
// refreshed paid for.
fn join_path(nodes []&VFSNode) string {
	mut total := 0
	for node in nodes {
		total += node.name.len + 1
	}
	mut buffer := []u8{cap: total} @[freed]
	defer {
		unsafe { buffer.free() }
	}
	for i := nodes.len - 1; i >= 0; i-- {
		buffer << `/`
		for c in nodes[i].name {
			buffer << c
		}
	}
	return buffer.bytestr()
}

pub fn symlink(parent &VFSNode, dest string, target string) ?&VFSNode {
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	return symlink_on_mount(parent, dest, target, identity, false)
}

fn symlink_on_mount(parent &VFSNode, dest string, target string, identity &lib.MountContext, explicit_identity bool) ?&VFSNode {
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	// Kernel callers start from a node. Syscall callers already captured the
	// directory and attachment together, so keep that route during the walk.
	if !explicit_identity && !starting_mount(parent, identity) { return none }
	mut parent_of_tgt_node, mut target_node, basename := walk_path_on_mount(parent, target, 0, true, identity)

	if parent_of_tgt_node != unsafe { nil }
		&& !policy_check_name(parent_of_tgt_node, basename, proc.policy_create) {
		return none
	}
	if unsafe { parent_of_tgt_node == 0 } { return none }
	if unsafe { target_node != 0 } {
		errno.set(errno.eexist)
		return none
	}

	if read_only_on_mount(parent_of_tgt_node, identity)
		|| (!explicit_identity && read_only(parent_of_tgt_node)) { errno.set(errno.erofs); return none }
	if !attr_allows_dir_add(parent_of_tgt_node) { return none }
	require_access(parent_of_tgt_node, access_write | access_exec)?
	require_linked(parent_of_tgt_node)?
	charge := proc.reserve_kernel(.file, 8192 + u64(dest.len + basename.len) * 2)?
	mut charge_transferred := false
	defer { if !charge_transferred { kbudget.release(charge) } }
	// The node keeps its name; `basename` points into `target`.
	name := basename.clone()
	target_node = parent_of_tgt_node.filesystem.symlink(parent_of_tgt_node, dest, name)
	if target_node == unsafe { nil } {
		unsafe { name.free() }
		return none
	}
	target_node.kernel_charge = charge
	charge_transferred = true
	apply_creation_identity(mut target_node, parent_of_tgt_node) or {
		failure := errno.get()
		discard_created_node(mut target_node, parent_of_tgt_node)
		errno.set(failure)
		return none
	}

 commit_created_node(mut target_node, parent_of_tgt_node)?
	publish_child(parent_of_tgt_node, basename, target_node)
	inotify_emit(parent_of_tgt_node, basename, in_create, 0)
	return target_node
}

pub fn link(parent &VFSNode, dest string, target string) ?&VFSNode {
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	// The new node is named by `dest`, so the final component is only
	// looked at.
	mut parent_of_tgt_node, mut target_node, basename := walk_path(parent, target, 0, true)

	if unsafe { parent_of_tgt_node == 0 } { return none }
	if unsafe { target_node != 0 } {
		errno.set(errno.eexist)
		return none
	}

	_, mut dest_node, _ := walk_path(calling_root(), dest, 0, true)
	if dest_node == unsafe { nil } { return none }
	if managed_volume_node(dest_node) { errno.set(errno.ebusy); return none }
	if read_only(dest_node) { errno.set(errno.erofs); return none }
	mac_node(dest_node, proc.mac_metadata)?
	mac_node(parent_of_tgt_node, proc.mac_create)?

	if read_only(parent_of_tgt_node) { errno.set(errno.erofs); return none }
	if !attr_allows_dir_add(parent_of_tgt_node) { return none }
	require_access(parent_of_tgt_node, access_write | access_exec)?
	require_linked(parent_of_tgt_node)?
	charge := proc.reserve_kernel(.file, 4096 + u64(basename.len) * 2)?
	mut charge_transferred := false
	defer { if !charge_transferred { kbudget.release(charge) } }
	// The new entry's name, as linkat() passes it. This passed `dest`, the
	// existing file's path, which ext2 wrote into the directory as the name:
	// every hard link in an image unpacked onto a disk was called
	// `./usr/bin/...`.
	name := basename.clone()
	target_node = parent_of_tgt_node.filesystem.link(parent_of_tgt_node, name, mut dest_node) or {
		unsafe { name.free() }
		return none
	}
	if target_node == unsafe { nil } { return none }
	target_node.kernel_charge = charge
	charge_transferred = true

 commit_created_node(mut target_node, parent_of_tgt_node)?
	publish_child(parent_of_tgt_node, basename, target_node)
	inotify_emit(parent_of_tgt_node, basename, in_create, 0)
	inotify_emit(dest_node, '', in_attrib, 0)
	return target_node
}

pub fn unlink(parent &VFSNode, name string, remove_dir bool) ? {
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	unlink_on_mount(parent, name, remove_dir, identity, false)?
}

fn unlink_on_mount(parent &VFSNode, name string, remove_dir bool, identity &lib.MountContext, explicit_identity bool) ? {
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	// Internal callers infer a route under the lock. Syscall callers retain
	// the directory and attachment captured together before the walk.
	if !explicit_identity && !starting_mount(parent, identity) { return none }
	// Nothing here keeps the final component, so it stays a view into `name`.
	mut parent_of_tgt, mut node, basename := walk_path_on_mount(parent, name, 0, true, identity)
	if node == unsafe { nil } || parent_of_tgt == unsafe { nil } { return none }
	if managed_volume_node(node) { errno.set(errno.ebusy); return none }
	if !policy_check_name(parent_of_tgt, basename, proc.policy_create) { return none }
	if read_only_on_mount(node, identity) || read_only_on_mount(parent_of_tgt, identity)
		|| (!explicit_identity && (read_only(node) || read_only(parent_of_tgt))) { errno.set(errno.erofs); return none }
	// An immutable or append-only file cannot be removed, nor anything from an
	// immutable or append-only directory.
	if !attr_allows_remove(node) || !attr_allows_dir_remove(parent_of_tgt) { return none }
	may_remove(parent_of_tgt, node)?
	if basename == '.' || basename == '..' || basename == '' { errno.set(errno.einval); return none }
	// Something mounted here, in this or any other namespace, keeps the name.
	if is_mqueue_directory(parent_of_tgt) {
		if mqueue_child_mounted_on(mqueue_lookup(parent_of_tgt, basename)) {
			errno.set(errno.ebusy)
			return none
		}
	} else if basename in parent_of_tgt.children {
		covered := unsafe { parent_of_tgt.children[basename] }
		if covered.mountpoint != unsafe { nil } || covered.ns_mounts > 0 {
			errno.set(errno.ebusy)
			return none
		}
	}
	if remove_dir && !stat.isdir(node.resource.stat.mode) {
		errno.set(errno.enotdir)
		return none
	}
	if stat.isdir(node.resource.stat.mode) {
		if !remove_dir { errno.set(errno.eisdir); return none }
		// A cgroup directory is never empty: its interface files come and go
		// with it, once no process and no child group is left inside.
		if is_cgroup_resource(node.resource) {
			cgroup_may_remove(node)?
		}
		if !ensure_loaded(node) { return none }
		if node.children.len > 2 { errno.set(errno.enotempty); return none }
	}
	if parent_of_tgt.overlay != unsafe { nil } {
		overlay_unlink(mut parent_of_tgt, mut node, basename)?
		dir_flag := if stat.isdir(node.resource.stat.mode) { in_isdir } else { u32(0) }
		inotify_emit(parent_of_tgt, basename, in_delete | dir_flag, 0)
		inotify_emit(node, '', in_delete_self, 0)
		inotify_forget(node)
		return
	}
	if is_mqueue_directory(parent_of_tgt) { return mqueue_unlink(parent_of_tgt, node) }
	// A read-only or failing backend must leave the namespace intact.
	node.resource.unlink(voidptr(node))?
	// Establish the orphan's parent pin before the map can appear empty to
	// rmdir, including while dropping an ext2 reference may block on I/O.
	hold_parent(mut node)
	dir_flag := if stat.isdir(node.resource.stat.mode) { in_isdir } else { u32(0) }
	inotify_emit(parent_of_tgt, basename, in_delete | dir_flag, 0)
	inotify_emit(node, '', in_delete_self, 0)
	inotify_forget(node)
	// Keep a removed directory's dot entries and namespace resource reference
	// until neither cwd/root, open descriptions nor unlinked children need it.
	if stat.isdir(node.resource.stat.mode) {
		node.removed = true
		node.resource.stat.nlink = 0
		node.directory_resource = true
	}
	remove_child(parent_of_tgt, basename)
	mode := node.resource.stat.mode
	if !node.directory_resource {
		// The namespace reference protects lockless metadata readers too.
		// Release outside vfs_lock: a final PTY close can remove another name.
		release_resource_after_grace(node.resource)
	}
	orphan_node(mut node, mode)
}

// Whether the entry `name` in `parent` has something mounted on it, in this
// or any other mount namespace.
fn name_is_mounted_on(parent &VFSNode, name string) bool {
	if parent.children == unsafe { nil } || name !in parent.children {
		return false
	}
	covered := unsafe { parent.children[name] }
	return covered.mountpoint != unsafe { nil } || covered.ns_mounts > 0
}

// Nothing is made in a directory that has been removed; Linux says ENOENT.
fn require_linked(directory &VFSNode) ? {
	if directory.removed {
		errno.set(errno.enoent)
		return none
	}
}

pub fn create(parent &VFSNode, name string, mode u32) ?&VFSNode {
	// bind(2) makes a socket's name with this; pledge(2) covers that with
	// "unix" rather than "cpath".
	access := if mode & stat.ifmt == stat.ifsock {
		proc.policy_socket | proc.policy_create
	} else {
		proc.policy_create
	}
	return internal_create_checked(parent, name, mode, access)
}

// Create and adopt a socket's namespace reference in one writer transaction.
// A competing unlink must never retire the placeholder between creation and
// adoption, or both paths would release its namespace reference.
// The endpoint keeps the original filesystem resource for namespace operations
// and inode cleanup. Initialize that ownership before exposing the endpoint.
pub fn create_with_resource(parent &VFSNode, name string, mode u32, res &resource.Resource,
	namespace &&resource.Resource) ?&VFSNode {
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	access := if mode & stat.ifmt == stat.ifsock {
		proc.policy_socket | proc.policy_create
	} else { proc.policy_create }
	mut node := internal_create_with_acl_locked(parent, name, mode, access, false)?
	mut target := unsafe { res }
	target.stat = node.resource.stat
	unsafe { *namespace = node.resource }
	if node.overlay != unsafe { nil } {
		overlay_replace_resource(mut node, res)
	} else { node.resource = unsafe { res } }
	return node
}

// Replace a small regular file from a kernel service.  DHCP uses this after
// the initramfs is mounted to publish its resolver list to libc; keeping the
// VFS mechanics here avoids exposing vfs_root outside the fs module.
pub fn write_kernel_file(path string, data voidptr, length u64) bool {
	mut node := get_node(vfs_root, path, false) or {
		create(vfs_root, path, stat.ifreg | 0o644) or { return false }
	}
	mut res := node.resource
	if !stat.isreg(res.stat.mode) {
		return false
	}
	res.grow(unsafe { nil }, length) or { return false }
	res.write(unsafe { nil }, data, 0, length) or { return false }
	return true
}

pub fn internal_create(parent &VFSNode, name string, mode u32) ?&VFSNode {
	return internal_create_checked(parent, name, mode, 0)
}

// internal_create(), for a syscall that makes `access` (proc.policy_*) to the
// new name; see policy.v. The name is judged in the directory the walk found,
// before anything is said about whether it exists.
fn internal_create_checked(parent &VFSNode, name string, mode u32, access u32) ?&VFSNode {
	return internal_create_with_acl(parent, name, mode, access, false)
}

fn internal_create_with_acl(parent &VFSNode, name string, mode u32, access u32,
	apply_umask bool) ?&VFSNode {
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	return internal_create_with_acl_locked(parent, name, mode, access, apply_umask)
}

fn internal_create_with_acl_locked(parent &VFSNode, name string, mode u32, access u32,
	apply_umask bool) ?&VFSNode {
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	if !starting_mount(parent, identity) { return none }
	return internal_create_resolved_locked(parent, name, mode, access, apply_umask, identity, 0, false, false, 0)
}

fn internal_create_resolved(parent &VFSNode, name string, mode u32, access u32,
	identity &lib.MountContext, resolve u64, follow_final bool) ?&VFSNode {
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	return internal_create_resolved_locked(parent, name, mode, access, true, identity, resolve, follow_final, true, 0)
}

fn internal_create_resolved_locked(parent &VFSNode, name string, mode u32, access u32,
	apply_umask bool, identity &lib.MountContext, resolve u64, follow_final bool, explicit_identity bool, depth int) ?&VFSNode {
	if depth > 64 { errno.set(errno.eloop); return none }
	mut parent_of_tgt_node, mut target_node, basename := walk_path_resolved(parent, name, depth, true, identity, resolve)
	if parent_of_tgt_node == unsafe { nil } { return none }
	if follow_final && name.len != 0 && name[name.len - 1] == `/` {
		// O_CREAT also rejects a trailing slash supplied by a link target.
		errno.set(errno.eisdir)
		return none
	}

	if access != 0 && parent_of_tgt_node != unsafe { nil }
		&& !policy_check_name(parent_of_tgt_node, basename, access) {
		return none
	}
	if unsafe { target_node != 0 } {
		if follow_final && target_node.symlink_target.len != 0 {
			if resolve & resolve_no_symlinks != 0 { errno.set(errno.eloop); return none }
			if !procfs_may_follow(target_node) { errno.set(errno.eacces); return none }
			mac_node(target_node, proc.mac_read) or { return none }
			// The VFS lock keeps this borrowed target and parent alive through
			// creation. Retain the walk's mount identity and resolution policy.
			return internal_create_resolved_locked(target_node.parent,
				target_node.symlink_target, mode, access, apply_umask, identity,
				resolve, true, explicit_identity, depth + 1)
		}
		errno.set(errno.eexist)
		return none
	}

	if unsafe { parent_of_tgt_node == 0 } { return none }

	// Retained directory descriptions keep their policy after lazy unmount or
	// namespace retirement, when the inode has no active mount in this table.
	// Internal inode-only callers retain their conservative fallback. Syscalls
	// that preserve the starting route must use only the selected attachment.
	if read_only_on_mount(parent_of_tgt_node, identity)
		|| (!explicit_identity && read_only(parent_of_tgt_node)) {
		errno.set(errno.erofs)
		return none
	}
	if !attr_allows_dir_add(parent_of_tgt_node) { return none }
	require_access(parent_of_tgt_node, access_write | access_exec)?
	require_linked(parent_of_tgt_node)?
	if is_mqueue_directory(parent_of_tgt_node) {
		return mqueue_create(parent_of_tgt_node, basename, mode, apply_umask)
	}
	charge := proc.reserve_kernel(.file, 8192 + u64(basename.len) * 2)?
	mut charge_transferred := false
	defer { if !charge_transferred { kbudget.release(charge) } }
	mut defaults := []u8{} @[freed]
	defaults.flags |= .noslices
	defer { unsafe { defaults.free() } }
	mut acl := []u8{} @[freed]
	acl.flags |= .noslices
	defer { unsafe { acl.free() } }
	final_mode := creation_acl(parent_of_tgt_node, mode, apply_umask, mut defaults, mut acl)?
	// The node keeps its name; `basename` points into `name`.
	node_name := basename.clone()
	// Keep the inode inaccessible until its identity and ACL are initialized.
	target_node = parent_of_tgt_node.filesystem.create(parent_of_tgt_node, node_name, mode & stat.ifmt)
	if target_node == unsafe { nil } {
		unsafe { node_name.free() }
		return none
	}
	target_node.kernel_charge = charge
	charge_transferred = true
	apply_creation_identity(mut target_node, parent_of_tgt_node) or {
		failure := errno.get()
		discard_created_node(mut target_node, parent_of_tgt_node)
		errno.set(failure)
		return none
	}
	apply_creation_acl(mut target_node, final_mode, defaults, acl) or {
		failure := errno.get()
		discard_created_node(mut target_node, parent_of_tgt_node)
		errno.set(failure)
		return none
	}

 commit_created_node(mut target_node, parent_of_tgt_node)?
	if stat.isdir(target_node.resource.stat.mode) {
		target_node.create_dotentries(parent_of_tgt_node)
	}
	publish_child(parent_of_tgt_node, basename, target_node)
	dir_flag := if stat.isdir(target_node.resource.stat.mode) { in_isdir } else { u32(0) }
	inotify_emit(parent_of_tgt_node, basename, in_create | dir_flag, 0)

	return target_node
}

fn fd_create_from_node(mut node VFSNode, flags int, identity &lib.MountContext, created bool) ?&file.FD {
	current_process := proc.current_thread().process
	if node.seat && !proc.seat_may_open() {
		security.event(security.event_seat, true, 0, node.name)
		errno.set(errno.eacces)
		return none
	}
	katomic.inc(mut &node.handles)
 mut node_transferred := false
 defer { if !node_transferred { release_handle_node(voidptr(node)) } }
 mut node_resource := node.resource
 if node_resource != unsafe { nil } && voidptr(node_resource) == voidptr(retired_mqueue_resource) {
  errno.set(errno.enoent)
  return none
 }
 retain_open_origin(mut node_resource)?
 mut origin_transferred := false
 defer { if !origin_transferred { resource.release_resource(mut node_resource) } }
	// O_PATH names the node without opening it: no device or FIFO open runs,
	// as Linux skips f_op->open. bubblewrap binds /dev/tty from an O_PATH
	// descriptor in a process with no controlling terminal.
	mut opened_resource := if flags & resource.o_path != 0 {
		resource.OpenedResource{resource: node_resource}
	} else {
		resource.open_resource(mut node_resource, flags) or { return none }
	}
	// Keep nsfs pins on the shared open description, including O_PATH. A
	// concrete dispatch avoids boxing another interface on every open.
	if mut node_resource is NsFSResource {
		node_resource.pin_description() or {
   return none
  }
	}
	// If open returns the same resource, its description reference already
	// keeps the origin alive. Remove the extra lookup pin before any close
	// callback: PTY/FIFO close semantics depend on their description counts.
	if opened_resource.resource == node_resource {
		if !opened_resource.owned {
			resource.retain_resource(mut node_resource)
			opened_resource = resource.OpenedResource{resource: opened_resource.resource, owned: true}
		}
		resource.release_resource(mut node_resource)
		origin_transferred = true
	}
	mut fd := file.fd_create_from_opened(opened_resource, flags) or { return none }
	if flags & resource.o_path == 0 {
		if mut node_resource is SysFSResource {
			node_resource.capture_user_namespace(mut fd.handle, current_process)
		}
	}
	fd.handle.created = created
	fd.handle.mac_device = stat.ischr(node_resource.stat.mode) || stat.isblk(node_resource.stat.mode)
	fd.handle.mac_block_device = stat.isblk(node_resource.stat.mode)
	fd.handle.seat_gated = node.seat
	fd.handle.seat_owner = current_process.login_session
	fd.handle.node = voidptr(node)
	lib.copy_mount_context(&fd.handle.mount, identity)
 node_transferred = true
 if !origin_transferred { fd.handle.origin_resource = node_resource }
 origin_transferred = true
	access := flags & resource.o_accmode
	if flags & resource.o_path == 0 && stat.isreg(node_resource.stat.mode)
		&& (access == resource.o_wronly || access == resource.o_rdwr) {
		writer := retain_mount_writer(identity) or {
			fd.unref()
			return none
		}
		fd.handle.mount_writer = writer
	}
	if fd.handle.mac_device {
		drm.add_client(mut fd.handle, current_process)
	}
	return fd
}

// PATH_MAX: the longest path a syscall takes, its terminator included.
pub const path_max = 4096

// A path from userspace, copied in: EFAULT for a pointer that leads nowhere,
// which read as it stood stopped the machine, and ENAMETOOLONG past PATH_MAX.
pub fn user_path(pointer charptr) ?string {
	return usercopy.copy_cstring_from_user(u64(pointer), path_max)
}

pub fn syscall_unlinkat(_ voidptr, dirfd int, _path charptr, flags int) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: unlinkat(%d, %p, 0x%x)\n', process.name.str, dirfd, _path,
		flags)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	path := user_path(_path) or { return errno.err, errno.get() }
	defer {
		unsafe { path.free() }
	}

	if path.len == 0 {
		return errno.err, errno.enoent
	}

	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	parent := parent_and_mount_for(dirfd, path, identity) or { return errno.err, errno.get() }

	remove_dir := flags & at_removedir != 0

	unlink_on_mount(parent, path, remove_dir, identity, true) or { return errno.err, errno.get() }

	return 0, 0
}

pub fn syscall_mkdirat(_ voidptr, dirfd int, _path charptr, mode u32) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: mkdirat(%d, %p, 0x%x)\n', process.name.str, dirfd, _path,
		mode)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	path := user_path(_path) or { return errno.err, errno.get() }
	defer {
		unsafe { path.free() }
	}

	if path.len == 0 {
		return errno.err, errno.enoent
	}

	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	parent := parent_and_mount_for(dirfd, path, identity) or { return errno.err, errno.get() }

	internal_create_resolved(parent, path, (mode & 0o7777) | stat.ifdir, proc.policy_create,
		identity, 0, false) or {
		return errno.err, errno.get()
	}

	return 0, 0
}

pub const proc_self_prefix = '/proc/self/'

// Chromium starts each of its child processes by executing /proc/self/exe, and
// a child that kept that literal path would resolve its own /proc/self/exe to
// itself forever. A path through /proc is therefore replaced by the path of
// what it leads to, when the caller can reach that by name at all.
pub fn resolve_self_reference(path string) string {
	if !path.starts_with('/proc/') {
		return path
	}
	node := get_node(calling_directory(), path, true) or { return path }
	return path_from_root(node, calling_root()) or { path }
}

// What /proc/<pid>/exe says a program is: the path it was run by, unless that
// went through /proc, in which case the path of the file itself -- or, for a
// file with no name at all, the "/memfd:... (deleted)" Linux shows.
pub fn program_path(node &VFSNode, requested string) string {
	if !requested.starts_with('/proc/') {
		return requested.clone()
	}
	if node.parent == unsafe { nil } && node.name.len > 0 {
		// The process keeps this as its executable_path, which is freed when
		// that is replaced or the process goes.
		deleted := '/${node.name} (deleted)' @[freed]
		return deleted
	}
	return pathname(node)
}

pub fn syscall_readlinkat(_ voidptr, dirfd int, _path charptr, buf voidptr, limit u64) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: readlinkat(%d, %p, 0x%llx, 0x%llx)\n', process.name.str,
		dirfd, _path, buf, limit)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	path := user_path(_path) or { return errno.err, errno.get() }
	defer {
		unsafe { path.free() }
	}

	if path.len == 0 {
		if is_fdcwd(dirfd) { return errno.err, errno.enoent }
		// The description pins its symlink node, even after unlink. Keep
		// that reference until the target has been checked and copied.
		mut fd := file.fd_from_fdnum(process, int(i32(dirfd))) or {
			return errno.err, errno.get()
		}
		defer { fd.unref() }
		node := unsafe { &VFSNode(fd.handle.node) }
		if node == unsafe { nil } || !stat.islnk(fd.handle.resource.stat.mode) {
			return errno.err, errno.enoent
		}
		return readlink_node(node, buf, limit)
	}
	parent := get_parent_dir(dirfd, path) or { return errno.err, errno.get() }

	node := get_node(parent, path, false) or { return errno.err, errno.get() }
	return readlink_node(node, buf, limit)
}

fn readlink_node(node &VFSNode, buf voidptr, limit u64) (u64, u64) {
	if !policy_check(node, proc.policy_inspect) {
		return errno.err, errno.get()
	}

	if stat.islnk(node.resource.stat.mode) == false {
		return errno.err, errno.einval
	}
	follow_error := procfs_follow_error(node)
	if follow_error != 0 {
		return errno.err, follow_error
	}

	if descriptor := procfs_anonymous_descriptor(node) {
		mut fd := procfs_pin_descriptor(descriptor.pid, descriptor.fdnum) or {
			return errno.err, errno.get()
		}
		defer { fd.unref() }
		mut res := fd.handle.resource
		mut target := [drm.prime_link_capacity]u8{}
		if length := drm.prime_link_target(mut res, unsafe { &target[0] }) {
			return copy_link_target(unsafe { &target[0] }, length, buf, limit)
		}
	}

	if procfs_is_dynamic_link(node) {
		self_target := procfs_dynamic_link_target(node)
		defer {
			unsafe { self_target.free() }
		}
		if self_target.len == 0 {
			return errno.err, errno.enoent
		}
		return copy_link_target(self_target.str, u64(self_target.len), buf, limit)
	}

	target := node.symlink_target
	return copy_link_target(target.str, u64(target.len), buf, limit)
}

fn copy_link_target(target &u8, length u64, buf voidptr, limit u64) (u64, u64) {
	// readlink(2) does not terminate the buffer, and reports only the bytes it
	// placed there. Counting the NUL made every caller see a target one byte
	// longer than it is.
	to_copy := if length > limit { limit } else { length }
	if !usercopy.copy_to_user(u64(buf), target, to_copy) {
		return errno.err, errno.efault
	}
	return to_copy, 0
}

pub fn syscall_openat(gpr_state voidptr, dirfd int, path charptr, flags int, mode u32) (u64, u64) {
	return syscall_openat_resolved(gpr_state, dirfd, path, flags, mode, 0)
}

// Resolve existing names on one mount without following links. The directory
// boundary, its descendants and the final node remain coherent while rename
// and mount writers wait for the VFS lock. The open owns a node reference
// before letting those writers proceed.
fn open_beneath_node(dirfd int, path string, follow_links bool, identity &lib.MountContext, resolve u64) ?&VFSNode {
	if path[0] == `/` {
		errno.set(errno.exdev)
		return none
	}
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	parent := parent_and_mount_for(dirfd, path, identity)?
	boundary := reduce_node_resolved(parent, false, 0, true, identity, resolve)
	if boundary == unsafe { nil } { return none }
	_, found, _ := walk_path_bounded(boundary, path, 0, true, identity, resolve, boundary)
	if found == unsafe { nil } { return none }
	node := reduce_node_resolved(found, follow_links, 0, true, identity, resolve)
	if node == unsafe { nil } { return none }
	retain_handle_node(voidptr(node))
	return node
}

pub fn syscall_openat_resolved(_ voidptr, dirfd int, _path charptr, requested_flags int, mode u32, resolve u64) (u64, u64) {
	// Linux open/openat ignore access, creation and status flags with O_PATH.
	// Normalize before any mutation or permission decision. openat2 rejects
	// these combinations separately while validating its stricter open_how.
	flags := if requested_flags & resource.o_path != 0 {
		requested_flags & (resource.o_path | resource.o_cloexec | resource.o_directory | resource.o_nofollow)
	} else { requested_flags }
	// Validate this invalid creation combination before lookup or mutation.
	// Otherwise a failed directory open can leave a new regular file behind.
	if flags & (resource.o_creat | resource.o_directory) == (resource.o_creat | resource.o_directory) {
		return errno.err, errno.einval
	}
	if resolve & ~(resolve_no_xdev | resolve_no_magiclinks | resolve_no_symlinks | resolve_beneath | resolve_in_root) != 0 {
		return errno.err, errno.eopnotsupp
	}
	beneath := resolve & resolve_beneath != 0
	beneath_required := resolve_no_xdev | resolve_no_symlinks
	if beneath && (resolve & beneath_required != beneath_required || flags & resource.o_creat != 0) {
		return errno.err, errno.eopnotsupp
	}
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: openat(%d, %p, 0x%x, 0x%x)\n', process.name.str, dirfd,
		_path, flags, mode)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	path := user_path(_path) or { return errno.err, errno.get() }
	// Nothing keeps the path: a node created from it takes a copy of its name.
	defer {
		unsafe { path.free() }
	}

	if path.len == 0 {
		return errno.err, errno.enoent
	}

	// RESOLVE_IN_ROOT: for this walk the calling thread sees the descriptor's
	// directory as its root, as if chrooted there: an absolute path or link
	// starts from it and `..` stops at it (root_with_context, calling_root).
	defer {
		current_thread.resolve_root = unsafe { nil }
		current_thread.resolve_root_mount = unsafe { nil }
	}
	if resolve & resolve_in_root != 0 {
		root_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
		root := parent_and_mount_for(dirfd, '.', root_mount) or { return errno.err, errno.get() }
		if root.resource == unsafe { nil } || !stat.isdir(root.resource.stat.mode) {
			return errno.err, errno.enotdir
		}
		current_thread.resolve_root = voidptr(root)
		current_thread.resolve_root_mount = voidptr(root_mount)
	}

	open_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	require_directory := path[path.len - 1] == `/`
	creat_flags := flags & resource.file_creation_flags_mask
	exclusive_create := creat_flags & (resource.o_creat | resource.o_excl) == (resource.o_creat | resource.o_excl)
	// A trailing slash makes the last name a directory component; NOFOLLOW
	// only controls a final basename, and cannot return that symlink itself.
	follow_links := (flags & resource.o_nofollow == 0 && !exclusive_create) || require_directory
	parent := if beneath { unsafe { &VFSNode(nil) } } else {
		parent_and_mount_for(dirfd, path, open_mount) or { return errno.err, errno.get() }
	}
	parent_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	if !beneath { lib.copy_mount_context(parent_mount, open_mount) }

	if require_directory && creat_flags & resource.o_creat != 0 {
		// Resolve the prefix first so missing/non-directory prefixes retain
		// their errors. open(O_CREAT) cannot create a regular name ending '/'.
		prefix, _, _ := walk_path_resolved(parent, path, 0, true, open_mount, resolve)
		if prefix == unsafe { nil } { return errno.err, errno.get() }
		return errno.err, errno.eisdir
	}
	mut created := false
	mut node := if beneath {
		open_beneath_node(dirfd, path, follow_links, open_mount, resolve) or {
			return errno.err, errno.get()
		}
	} else {
		get_node_resolved(parent, path, follow_links, open_mount, resolve) or {
			if creat_flags & resource.o_creat == 0 || errno.get() != errno.enoent {
				return errno.err, errno.get()
			}
			// The Alpine package database creates executables directly with openat;
			// preserve the requested permission bits instead of forcing every new
			// regular file to 0644.
			created = true
			lib.copy_mount_context(open_mount, parent_mount)
			new_node := internal_create_resolved(parent, path,
				stat.ifreg | (mode & 0o7777), policy_open_access(flags), open_mount, resolve, follow_links) or {
				// Another creator can publish after the initial lookup. A plain
				// O_CREAT open then uses that file; O_EXCL still reports EEXIST.
				if errno.get() != errno.eexist || creat_flags & resource.o_excl != 0 {
					return errno.err, errno.get()
				}
				created = false
				lib.copy_mount_context(open_mount, parent_mount)
				get_node_resolved(parent, path, follow_links, open_mount, resolve) or {
					return errno.err, errno.get()
				}
			}
			new_node
		}
	}
	pinned_node := node
	defer { if beneath { release_handle_node(voidptr(pinned_node)) } }
	if !created && creat_flags & resource.o_creat != 0 && creat_flags & resource.o_excl != 0 {
		return errno.err, errno.eexist
	}

	// A symlink is only an error when the caller asked not to follow one.
	// This used to return ELOOP for every symlink, before the reduce_node()
	// below ever got the chance to resolve it, so open() on a symlink could
	// not work at all.
	if stat.islnk(node.resource.stat.mode) && !follow_links && flags & resource.o_path == 0 {
		return errno.err, errno.eloop
	}

	// O_PATH|O_NOFOLLOW holds the link itself, including dangling and procfs
	// magic links. Following it here would replace the requested inode.
	if !beneath {
		node = reduce_node_resolved(node, follow_links, 0, true, open_mount, resolve)
		if unsafe { node == 0 } {
			return errno.err, errno.get()
		}
	}
	// A file the call just made was judged by its name before it was made.
	if !created && !policy_check(node, policy_open_access(flags)) {
		return errno.err, errno.get()
	}
	if flags & resource.o_path == 0 {
		if descriptor := procfs_anonymous_descriptor(node) {
			return open_anonymous_descriptor(descriptor, flags)
		}
	}

	// O_PATH names a device without opening it; other opens must respect nodev.
	if flags & resource.o_path == 0 && mount_flags(open_mount) & ms_nodev != 0
		&& (stat.ischr(node.resource.stat.mode) || stat.isblk(node.resource.stat.mode)) {
		return errno.err, errno.eacces
	}
	if !stat.isdir(node.resource.stat.mode) && (flags & resource.o_directory != 0 || require_directory) {
		return errno.err, errno.enotdir
	}
	mut requested := u32(0)
	access_mode := flags & resource.o_accmode
	if access_mode == resource.o_rdonly || access_mode == resource.o_rdwr {
		requested |= access_read
	}
	if access_mode == resource.o_wronly || access_mode == resource.o_rdwr
		|| flags & resource.o_trunc != 0 {
		requested |= access_write
	}
	if flags & resource.o_path == 0 && requested & access_write != 0
		&& !security.user_device_write_allowed(mut node.resource) {
		return errno.err, errno.get()
	}
	if !created && flags & resource.o_path == 0 && requested != 0 {
		check_access(node, requested, true) or { return errno.err, errno.get() }
	}
	if stat.isdir(node.resource.stat.mode) && requested & access_write != 0 {
		return errno.err, errno.eisdir
	}

	if read_only_on_mount(node, open_mount)
		&& ((flags & 3) != 0 || flags & resource.o_trunc != 0) {
		return errno.err, errno.erofs
	}
	// A socket pathname grants metadata access through O_PATH, never a new
	// transport description. Validate permissions first, then refuse before
	// resource.open_resource or FD creation can acquire the live endpoint.
	if flags & resource.o_path == 0 && node.resource.stat.mode & stat.ifmt == stat.ifsock {
		return errno.err, errno.enxio
	}
	// An immutable file refuses to open for writing; an append-only one only
	// in append mode, and never to be truncated.
	if stat.isreg(node.resource.stat.mode) && flags & resource.o_path == 0 {
		writing := (flags & 3) != 0
		truncating := flags & resource.o_trunc != 0
		append := flags & resource.o_append != 0
		if (writing && !attr_allows_write(node, append)) || (truncating && !attr_allows_write(node, false)) {
			return errno.err, errno.get()
		}
	}
	// Hold a temporary writer before copy-up/truncation and through descriptor
	// construction. A writable Handle takes its own pin before publication;
	// read-only O_TRUNC and every failure release this temporary pin here.
	write_mount := if stat.isreg(node.resource.stat.mode) && flags & resource.o_path == 0
		&& (access_mode == resource.o_wronly || access_mode == resource.o_rdwr
		|| flags & resource.o_trunc != 0) {
		retain_mount_writer(open_mount) or { return errno.err, errno.get() }
	} else { unsafe { nil } }
	defer { release_mount_writer(write_mount) }
	// Copy-up and O_TRUNC can mutate before the open description exists.
	// Keep a write claim on the original inode through either operation.
	mut before := unsafe { &resource.TextAccess(C.vinix_stack_alloc(sizeof(resource.TextAccess))) }
	unsafe { *before = resource.TextAccess{} }
	mut original := &resource.Resource(unsafe { nil })
	defer {
		if original != unsafe { nil } {
			before.release()
			resource.release_resource(mut original)
		}
	}
	if flags & resource.o_path == 0 && stat.isreg(node.resource.stat.mode)
		&& (flags & resource.o_trunc != 0 || (node.overlay != unsafe { nil } && flags & 3 != 0)) {
		original = node.resource
		resource.retain_resource(mut original)
		before.acquire(original, false) or { return errno.err, errno.get() }
	}
	// A file on an overlay opened to be written is copied up first, so the
	// writes land in the upper layer.
	if node.overlay != unsafe { nil } && stat.isreg(node.resource.stat.mode)
		&& flags & resource.o_path == 0 && ((flags & 3) != 0 || flags & resource.o_trunc != 0) {
		overlay_copy_up(node) or { return errno.err, errno.get() }
	}
	mut upper := unsafe { &resource.TextAccess(C.vinix_stack_alloc(sizeof(resource.TextAccess))) }
	unsafe { *upper = resource.TextAccess{} }
	mut upper_resource := &resource.Resource(unsafe { nil })
	defer {
		if upper_resource != unsafe { nil } {
			upper.release()
			resource.release_resource(mut upper_resource)
		}
	}
	if original != unsafe { nil } && node.resource != original {
		upper_resource = node.resource
		resource.retain_resource(mut upper_resource)
		upper.acquire(upper_resource, false) or { return errno.err, errno.get() }
	}
	if flags & resource.o_trunc != 0 && stat.isreg(node.resource.stat.mode) {
		mut res := node.resource
		res.grow(unsafe { nil }, 0) or { return errno.err, errno.get() }
	}
	mut fd := fd_create_from_node(mut node, flags, open_mount, created) or { return errno.err, errno.get() }
	fdnum := file.fdnum_create_from_fd(process, fd, 0, false) or {
		// Roll back a device open if the descriptor table could not publish it.
		failure := errno.get()
		fd.unref()
		return errno.err, failure
	}
	inotify_emit(node, '', in_open, 0)

	return u64(fdnum), 0
}

fn is_anonymous_descriptor_link(node &VFSNode) bool {
	if _ := procfs_anonymous_descriptor(node) {
		return true
	}
	return false
}

// The descriptor an anonymous /proc/<pid>/fd/<n> link names, held, if the
// caller may reach into that process: its own, or one of its user's, or any
// with CAP_SYS_PTRACE.
fn anonymous_descriptor_fd(descriptor AnonymousDescriptor) ?&file.FD {
	proc.lock_table()
	defer { proc.unlock_table() }
	owner := proc.process_at(descriptor.pid)
	if owner == unsafe { nil } {
		errno.set(errno.enoent)
		return none
	}
	if !proc.may_inspect_locked(owner) {
		errno.set(errno.eacces)
		return none
	}
	return file.fd_from_fdnum(owner, descriptor.fdnum) or {
		errno.set(errno.enoent)
		return none
	}
}

// open(2) of a /proc/<pid>/fd/<n> that leads to a pipe: a new open file on
// the same pipe, for reading or writing as asked, as on Linux. Images point
// their logs at /dev/stdout and /dev/stderr, which lead here, to the pipes a
// container runtime gives the container; nginx could not start without it.
// A socket or anything else no name leads to cannot be opened this way,
// which Linux says with ENXIO.
fn open_anonymous_descriptor(descriptor AnonymousDescriptor, flags int) (u64, u64) {
	mut fd := anonymous_descriptor_fd(descriptor) or { return errno.err, errno.get() }
	defer {
		fd.unref()
	}
	mut res := fd.handle.resource
	if !stat.isifo(res.stat.mode) {
		return errno.err, errno.enxio
	}
	opened := resource.open_resource(mut res, flags) or { return errno.err, errno.get() }
	mut new_fd := file.fd_create_from_opened(opened, flags) or {
		return errno.err, errno.get()
	}
	fdnum := file.fdnum_create_from_fd(unsafe { nil }, new_fd, 0, false) or {
		new_fd.unref()
		return errno.err, errno.get()
	}
	return u64(fdnum), 0
}

// stat(2) of the same: what the descriptor is open on.
fn stat_anonymous_descriptor(descriptor AnonymousDescriptor, statbuf &stat.Stat, mount_info &StatMount) (u64, u64) {
	mut fd := anonymous_descriptor_fd(descriptor) or { return errno.err, errno.get() }
	defer { fd.unref() }
	return stat_description(mut fd.handle, statbuf, mount_info)
}

pub fn syscall_read(_ voidptr, fdnum int, buf voidptr, count u64) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: read(%d, 0x%llx, 0x%llx)\n', process.name.str, fdnum, buf,
		count)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	return read_descriptor(fdnum, buf, count, true)
}

// read(2) into the kernel's own buffer, for the calls built on it: sendfile(2).
pub fn read_to_kernel(fdnum int, buf voidptr, count u64) (u64, u64) {
	return read_descriptor(fdnum, buf, count, false)
}

// `to_user` says whose memory `buf` is, and it is the caller that knows: a
// buffer that came from a process is never taken for the kernel's, whatever
// address the process gave.
fn read_descriptor(fdnum int, buf voidptr, count u64, to_user bool) (u64, u64) {
	mut fd := file.fd_from_fdnum(unsafe { nil }, fdnum) or { return errno.err, errno.get() }
	defer {
		fd.unref()
	}
	return read_pinned_descriptor(mut fd, buf, count, to_user)
}

// The caller keeps its fd_from_fdnum reference until all pieces of the I/O
// finish. In particular, a vector must not resolve a reused number again.
pub fn read_pinned_descriptor(mut fd file.FD, buf voidptr, count u64, to_user bool) (u64, u64) {
	access := fd.handle.flags & resource.o_accmode
	if access != resource.o_rdonly && access != resource.o_rdwr {
		return errno.err, errno.ebadf
	}
	if fd.handle.resource is resource.NoByteIOResource { return errno.err, errno.einval }
	ret := if to_user {
		fd.handle.read_to_user(u64(buf), count) or { return errno.err, errno.get() }
	} else {
		fd.handle.read(buf, count) or { return errno.err, errno.get() }
	}
	if ret > 0 && fd.handle.node != unsafe { nil } {
		inotify_emit(unsafe { &VFSNode(fd.handle.node) }, '', in_access, 0)
	}
	return u64(ret), 0
}

pub fn syscall_write(_ voidptr, fdnum int, buf voidptr, count u64) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: write(%d, 0x%llx, 0x%llx)\n', process.name.str, fdnum,
		buf, count)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	return write_descriptor(fdnum, buf, count, true)
}

// write(2) from the kernel's own buffer, for the calls built on it: writev(2)
// and sendfile(2).
pub fn write_from_kernel(fdnum int, buf voidptr, count u64) (u64, u64) {
	return write_descriptor(fdnum, buf, count, false)
}

fn write_descriptor(fdnum int, buf voidptr, count u64, from_user bool) (u64, u64) {
	mut fd := file.fd_from_fdnum(unsafe { nil }, fdnum) or { return errno.err, errno.get() }
	defer {
		fd.unref()
	}
	return write_pinned_descriptor(mut fd, buf, count, from_user)
}

// Borrow the caller's live descriptor, retaining access checks, policy,
// accounting and filesystem notifications for each resource operation.
pub fn write_pinned_descriptor(mut fd file.FD, buf voidptr, count u64, from_user bool) (u64, u64) {
	access := fd.handle.flags & resource.o_accmode
	if access != resource.o_wronly && access != resource.o_rdwr {
		return errno.err, errno.ebadf
	}
	if fd.handle.resource is resource.NoByteIOResource { return errno.err, errno.einval }
	ret := if from_user {
		fd.handle.write_from_user(u64(buf), count) or { return errno.err, errno.get() }
	} else {
		fd.handle.write(buf, count) or { return errno.err, errno.get() }
	}
	if ret > 0 && fd.handle.node != unsafe { nil } {
		inotify_emit(unsafe { &VFSNode(fd.handle.node) }, '', in_modify, 0)
	}
	return u64(ret), 0
}

pub fn syscall_close(_ voidptr, fdnum int) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: close(%d)\n', process.name.str, fdnum)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	mut node := &VFSNode(unsafe { nil })
	mut close_mask := in_close_nowrite
	mut fd := file.fd_from_fdnum(unsafe { nil }, fdnum) or { return errno.err, errno.get() }
	if fd.handle.node != unsafe { nil } {
		node = unsafe { &VFSNode(fd.handle.node) }
		access := fd.handle.flags & resource.o_accmode
		if access == resource.o_wronly || access == resource.o_rdwr {
			close_mask = in_close_write
		}
	}
	fd.unref()
	file.fdnum_close(unsafe { nil }, fdnum, true) or { return errno.err, errno.get() }
	if unsafe { node != nil } { inotify_emit(node, '', close_mask, 0) }
	return 0, 0
}

pub fn syscall_ioctl(_ voidptr, fdnum int, _request u64, argp voidptr) (u64, u64) {
	// The ioctl command is 32 bits. musl declares ioctl(2)'s request as an
	// int, so a command with bit 31 set, such as FS_IOC_GETFLAGS, reaches the
	// kernel sign-extended to 64 bits; Linux truncates it to unsigned int. Do
	// the same, or the match below never recognises one.
	request := _request & u64(0xffffffff)
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: ioctl(%d, 0x%llx, 0x%llx)\n', process.name.str, fdnum,
		request, argp)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	mut fd := file.fd_from_fdnum(unsafe { nil }, fdnum) or { return errno.err, errno.get() }
	defer {
		fd.unref()
	}
	if fd.handle.flags & resource.o_path != 0 {
		return errno.err, errno.ebadf
	}
	fd.handle.mac_check(proc.mac_ioctl) or { return errno.err, errno.get() }
	if storage_request(request) {
		if result := storage_ioctl(mut fd, request, argp) { return u64(result), 0 }
		if errno.get() != errno.enotty { return errno.err, errno.get() }
	}

	// A handful of requests belong to the descriptor rather than to whatever it
	// points at, and Linux settles them in do_vfs_ioctl() before any driver is
	// consulted. They have to be answered here for the same reason: the file's
	// own ioctl() knows nothing about descriptor flags. CPython's
	// _Py_set_inheritable() reaches for FIOCLEX first and only falls back to
	// fcntl() when it sees ENOTTY or EACCES, so a regular file that rejected
	// FIOCLEX made every `python3 script.py` fail to open its own script.
	match request {
		ioctl.fioclex {
			fd.flags |= resource.o_cloexec
			return 0, 0
		}
		ioctl.fionclex {
			fd.flags &= ~resource.o_cloexec
			return 0, 0
		}
		ioctl.fionbio, ioctl.fioasync {
			if argp == unsafe { nil } {
				return errno.err, errno.efault
			}
			bit := if request == u64(ioctl.fionbio) {
				resource.o_nonblock
			} else {
				resource.o_async
			}
			mut on := i32(0)
			if !usercopy.copy_from_user(&on, u64(argp), sizeof(i32)) {
				return errno.err, errno.efault
			}
			mut handle := fd.handle
			if on != 0 {
				handle.flags |= bit
			} else {
				handle.flags &= ~bit
			}
			return 0, 0
		}
		fs_ioc_getflags, fs_ioc_setflags {
			// chattr's immutable and append-only bits. Settled here as Linux's
			// do_vfs_ioctl() does, before any driver: a device that maps these
			// request numbers to something of its own is reached only when the
			// descriptor leads to no inode that keeps them.
			if argp == unsafe { nil } {
				return errno.err, errno.efault
			}
			if fd.handle.node != unsafe { nil } {
				mut node := unsafe { &VFSNode(fd.handle.node) }
				if result := file_flags_ioctl(mut node, request, argp, &fd.handle.mount) {
					return u64(result), 0
				}
				if errno.get() != errno.enotty {
					return errno.err, errno.get()
				}
			}
		}
		else {}
	}

	ret := fd.handle.ioctl(request, argp) or { return errno.err, errno.get() }
	return u64(ret), 0
}

pub fn syscall_getcwd(_ voidptr, buf charptr, len u64) (u64, u64) {
	directory := unsafe { &VFSNode(proc.current_directory_of(proc.current_thread().process)) }
	// A directory outside the caller's root has no name it could use, which
	// Linux reports by prefixing the path with "(unreachable)".
	cwd := path_from_root(directory, calling_root()) or {
		global := global_pathname(directory)
		unreachable := '(unreachable)' + global @[freed]
		unsafe { global.free() }
		unreachable
	}
	defer {
		unsafe { cwd.free() }
	}

	bytes_needed := u64(cwd.len + 1) // include null terminator
	if bytes_needed > len {
		return errno.err, errno.erange
	}

	// Checked, so a bad `buf` fails with EFAULT rather than faulting the
	// kernel with a write to a user address it never validated.
	if !usercopy.copy_to_user(u64(buf), cwd.str, bytes_needed) {
		return errno.err, errno.efault
	}
	return bytes_needed, 0
}

pub fn syscall_faccessat(_ voidptr, dirfd int, _path charptr, mode u32, flags int) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: faccessat(%d, %p, 0x%x, 0x%x)\n', process.name.str, dirfd,
		_path, mode, flags)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	path := user_path(_path) or { return errno.err, errno.get() }
	defer {
		unsafe { path.free() }
	}
	if mode & ~u32(7) != 0 || flags & ~(at_eaccess | at_symlink_nofollow | at_empty_path) != 0 {
		return errno.err, errno.einval
	}
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }

	if path.len == 0 {
		if flags & at_empty_path == 0 { return errno.err, errno.enoent }
		if is_fdcwd(dirfd) {
			node := parent_and_mount_for(dirfd, '.', identity) or { return errno.err, errno.get() }
			return faccess_node(node, mode, flags & at_eaccess != 0, identity, false)
		}
		// Hold the description until all metadata and ACL checks finish. An
		// unlinked file or O_PATH descriptor still names its original inode.
		mut fd := file.fd_from_fdnum(process, int(i32(dirfd))) or {
			return errno.err, errno.get()
		}
		defer { fd.unref() }
		if fd.handle.node != unsafe { nil } {
			// Empty-path queries retain the actual open mount's policy even
			// when a namespace copy with the same ID has different flags.
			lib.copy_mount_context(identity, &fd.handle.mount)
			return faccess_node(unsafe { &VFSNode(fd.handle.node) }, mode,
				flags & at_eaccess != 0, identity, true)
		}
		// Pipes, sockets and anonymous files have metadata but no pathname.
		// The scratch is borrowed only during these synchronous checks.
		mut anonymous := VFSNode{resource: fd.handle.resource}
		mac_node(unsafe { &anonymous }, proc.mac_inspect) or { return errno.err, errno.get() }
		check_access(unsafe { &anonymous }, mode, flags & at_eaccess != 0) or {
			return errno.err, errno.get()
		}
		return 0, 0
	}

	parent := parent_and_mount_for(dirfd, path, identity) or { return errno.err, errno.get() }

	follow_links := flags & at_symlink_nofollow == 0

	node := get_node_with_credentials_on_mount(parent, path, follow_links,
		flags & at_eaccess != 0, identity) or { return errno.err, errno.get() }
	return faccess_node(node, mode, flags & at_eaccess != 0, identity, false)
}

fn faccess_node(node &VFSNode, mode u32, effective bool, identity &lib.MountContext, description bool) (u64, u64) {
	// pledge(2) asks only "rpath" of access(2); unveil(2) the access asked about.
	mut policy_access := proc.policy_inspect
	if mode & access_read != 0 {
		policy_access |= proc.policy_read
	}
	if mode & access_write != 0 {
		policy_access |= proc.policy_write
	}
	if mode & access_exec != 0 {
		policy_access |= proc.policy_exec
	}
	if !policy_check(node, policy_access) {
		return errno.err, errno.get()
	}
	// Execute permission on a regular file also depends on its attachment.
	if mode & access_exec != 0 && stat.isreg(node.resource.stat.mode)
		&& (if description { raw_mount_flags(identity) } else { mount_flags(identity) }) & ms_noexec != 0 {
		return errno.err, errno.eacces
	}
	if mode != 0 {
		check_access(node, mode, effective) or { return errno.err, errno.get() }
	}
	// Device/FIFO/socket access does not write the containing filesystem.
	kind := node.resource.stat.mode & stat.ifmt
	special := kind == stat.ifchr || kind == stat.ifblk || kind == stat.ififo || kind == stat.ifsock
	if mode & access_write != 0 && !special
		&& (if description { read_only_on_description(node, identity) } else { read_only_on_mount(node, identity) }) {
		return errno.err, errno.erofs
	}

	return 0, 0
}

pub fn syscall_fstatat(_ voidptr, dirfd int, _path charptr, statbuf &stat.Stat, flags int) (u64, u64) {
	return stat_at(dirfd, _path, statbuf, flags, unsafe { nil })
}

pub fn stat_at(dirfd int, _path charptr, statbuf &stat.Stat, flags int, mount_info &StatMount) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: fstatat(%d, %p, 0x%llx, 0x%x)\n', process.name.str, dirfd,
		_path, statbuf, flags)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	path := user_path(_path) or { return errno.err, errno.get() }
	defer {
		unsafe { path.free() }
	}

	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	if path.len == 0 {
		if flags & at_empty_path == 0 {
			return errno.err, errno.enoent
		}

		if is_fdcwd(dirfd) {
			node := parent_and_mount_for(dirfd, path, identity) or { return errno.err, errno.get() }
			mac_node(node, proc.mac_inspect) or { return errno.err, errno.get() }
			capture_stat_mount(mount_info, identity, voidptr(node))
			mut res := node.resource
			return stat_path_resource(mut res, statbuf)
		}
		return stat_fd(dirfd, statbuf, mount_info)
	}
	parent := parent_and_mount_for(dirfd, path, identity) or { return errno.err, errno.get() }
	follow_links := flags & at_symlink_nofollow == 0
	node := get_node_with_credentials_on_mount(parent, path, follow_links, true, identity) or {
		return errno.err, errno.get()
	}
	if !policy_check(node, proc.policy_inspect) { return errno.err, errno.get() }
	if follow_links {
		if descriptor := procfs_anonymous_descriptor(node) {
			return stat_anonymous_descriptor(descriptor, statbuf, mount_info)
		}
	}
	capture_stat_mount(mount_info, identity, voidptr(node))
	mut res := node.resource
	return stat_path_resource(mut res, statbuf)
}

pub fn syscall_fstat(_ voidptr, fdnum int, statbuf &stat.Stat) (u64, u64) {
	return stat_fd(fdnum, statbuf, unsafe { nil })
}

pub fn stat_fd(fdnum int, statbuf &stat.Stat, mount_info &StatMount) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: fstat(%d, 0x%llx)\n', process.name.str, fdnum, statbuf)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	mut fd := file.fd_from_fdnum(unsafe { nil }, fdnum) or { return errno.err, errno.get() }
	defer {
		fd.unref()
	}
	return stat_description(mut fd.handle, statbuf, mount_info)
}

pub fn syscall_linkat(_ voidptr, olddirfd int, _oldpath charptr, newdirfd int, _newpath charptr, flags int) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: linkat(%d, %p, %d, %p, 0x%x)\n', process.name.str, olddirfd,
		_oldpath, newdirfd, _newpath, flags)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	oldpath := user_path(_oldpath) or { return errno.err, errno.get() }
	defer {
		unsafe { oldpath.free() }
	}
	// TODO handle AT_ENPTY_PATH?
	if oldpath.len == 0 {
		return errno.err, errno.enoent
	}

	newpath := user_path(_newpath) or { return errno.err, errno.get() }
	defer {
		unsafe { newpath.free() }
	}
	if newpath.len == 0 { return errno.err, errno.enoent }

	old_identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	new_identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	oldbase := parent_and_mount_for(olddirfd, oldpath, old_identity) or { return errno.err, errno.get() }
	newbase := parent_and_mount_for(newdirfd, newpath, new_identity) or { return errno.err, errno.get() }
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	oldparent, found_old_node, _ := walk_path_on_mount(oldbase, oldpath, 0, true, old_identity)
	if unsafe { oldparent == nil } || unsafe { found_old_node == nil } {
		return errno.err, errno.enoent
	}
	// Follow the source with its original route before comparing mounts.
	// Its final parent can belong to a different attachment or filesystem.
	mut old_node := if flags & at_symlink_follow != 0 {
		reduce_node_on_mount(found_old_node, true, 0, true, old_identity)
	} else {
		found_old_node
	}
	if old_node == unsafe { nil } { return errno.err, errno.get() }
	// A view into `newpath`, copied below for the node that keeps it.
	mut newparent, found_new_node, basename := walk_path_on_mount(newbase, newpath, 0, true, new_identity)
	if unsafe { newparent == nil } {
		return errno.err, errno.enoent
	}
	require_linked(newparent) or { return errno.err, errno.get() }
	if unsafe { found_new_node != nil } {
		return errno.err, errno.eexist
	}

	// Destination admission precedes linking permissions, as it does for
	// creation. Distinct bind or namespace-copy mounts are distinct even
	// when their inodes share a backing filesystem.
	if read_only_on_mount(newparent, new_identity) { return errno.err, errno.erofs }
	if lib.mount_context_top(old_identity) != lib.mount_context_top(new_identity)
		|| !same_filesystem(old_node, newparent) {
		return errno.err, errno.exdev
	}
	if old_node.read_only { return errno.err, errno.erofs }
	if managed_volume_node(old_node) { return errno.err, errno.ebusy }
	if stat.isdir(old_node.resource.stat.mode) {
		return errno.err, errno.eperm
	}
	may_link(old_node) or { return errno.err, errno.get() }
	mac_node(old_node, proc.mac_metadata) or { return errno.err, errno.get() }
	if !policy_check_link(old_node, newparent, basename) {
		return errno.err, errno.get()
	}
	check_access(newparent, access_write | access_exec, true) or { return errno.err, errno.get() }

	// An immutable or append-only file gets no new name, and none is made in
	// an immutable directory, as Linux's vfs_link refuses both.
	if !attr_allows_dir_add(newparent)
		|| node_attributes(old_node) & resource.attributes_kept != 0 {
		return errno.err, errno.eperm
	}
	charge := proc.reserve_kernel(.file, 4096 + u64(basename.len) * 2) or { return errno.err, errno.get() }
 name := basename.clone()
	mut new_node := newparent.filesystem.link(newparent, name, mut old_node) or {
  kbudget.release(charge)
		unsafe { name.free() }
		return errno.err, errno.get()
	}

 new_node.kernel_charge = charge
 commit_created_node(mut new_node, newparent) or { return errno.err, errno.get() }
	publish_child(newparent, basename, new_node)
	return 0, 0
}

pub fn syscall_fchmod(_ voidptr, fdnum int, mode u32) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: fchmod(%d, 0x%x)\n', process.name.str, fdnum, mode)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	mut fd := file.fd_from_fdnum(unsafe { nil }, fdnum) or { return errno.err, errno.get() }
	defer {
		fd.unref()
	}
	fd.handle.mac_check(proc.mac_metadata) or { return errno.err, errno.get() }

	if fd.handle.node != unsafe { nil } {
		node := unsafe { &VFSNode(fd.handle.node) }
		if read_only_on_description(node, &fd.handle.mount) { return errno.err, errno.erofs }
		if !attr_allows_metadata(node) { return errno.err, errno.get() }
	}
	if !owns_resource(fd.handle.resource.stat.uid) {
		return errno.err, errno.eperm
	}
	// Preserve file type bits (upper 4 bits), only change permission bits.
	mut res := handle_resource_to_change(fd.handle.node, fd.handle.resource) or {
		return errno.err, errno.get()
	}
	resource.set_mode(mut res, chmod_permissions(mode, res.stat.gid)) or { return errno.err, errno.get() }
	if fd.handle.node != unsafe { nil } {
		inotify_emit(unsafe { &VFSNode(fd.handle.node) }, '', in_attrib, 0)
	}
	return 0, 0
}

pub fn syscall_fchmodat(_ voidptr, dirfd int, _path charptr, mode u32) (u64, u64) {
	path := user_path(_path) or { return errno.err, errno.get() }
	defer {
		unsafe { path.free() }
	}
	if path.len == 0 {
		return errno.err, errno.enoent
	}

	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	parent := parent_and_mount_for(dirfd, path, identity) or { return errno.err, errno.get() }
	held := retain_path_target_on_mount(parent, path, true, identity) or { return errno.err, errno.get() }
	defer { release_path_target(held) }
	mut node := held.node
	if !policy_check(node, proc.policy_fattr) {
		return errno.err, errno.get()
	}
	if read_only_on_mount(node, identity) {
		return errno.err, errno.erofs
	}
	if !attr_allows_metadata(node) {
		return errno.err, errno.get()
	}
	if !owns_resource(node.resource.stat.uid) {
		return errno.err, errno.eperm
	}

	// Preserve the object type and update only permission/special bits, just as
	// fchmod does. Archive extractors use fchmodat after creating each file.
	mut node_resource := resource_to_change(node) or { return errno.err, errno.get() }
	resource.set_mode(mut node_resource, chmod_permissions(mode, node_resource.stat.gid)) or { return errno.err, errno.get() }
	inotify_emit(node, '', in_attrib, 0)
	return 0, 0
}

// fchmodat2(dirfd, path, mode, flags): Linux 6.6's fchmodat with flags. Only
// AT_SYMLINK_NOFOLLOW and AT_EMPTY_PATH are known (EINVAL otherwise, checked
// before anything else). Linux never changes a symbolic link's mode: naming
// one without following it is EOPNOTSUPP, as is an O_PATH descriptor of one,
// after the read-only and immutable checks and before ownership, the order of
// its notify_change. AT_EMPTY_PATH with an empty path changes dirfd's own
// file, an O_PATH descriptor's included. The mode is a 16-bit umode_t.
pub fn syscall_fchmodat2(_ voidptr, dirfd_word u64, _path charptr, mode_word u64, flags_word u64) (u64, u64) {
	flags := u32(flags_word)
	if flags & ~u32(at_symlink_nofollow | at_empty_path) != 0 {
		return errno.err, errno.einval
	}
	dirfd := int(i32(u32(dirfd_word)))
	mode := u32(u16(mode_word))
	path := user_path(_path) or { return errno.err, errno.get() }
	defer {
		unsafe { path.free() }
	}
	if path.len == 0 && flags & at_empty_path == 0 {
		return errno.err, errno.enoent
	}
	if path.len == 0 && dirfd != at_fdcwd {
		mut fd := file.fd_from_fdnum(unsafe { nil }, dirfd) or { return errno.err, errno.ebadf }
		defer {
			fd.unref()
		}
		fd.handle.mac_check(proc.mac_metadata) or { return errno.err, errno.get() }
		if fd.handle.node != unsafe { nil } {
			node := unsafe { &VFSNode(fd.handle.node) }
			if read_only_on_description(node, &fd.handle.mount) { return errno.err, errno.erofs }
			if !attr_allows_metadata(node) { return errno.err, errno.get() }
		}
		if stat.islnk(fd.handle.resource.stat.mode) { return errno.err, errno.eopnotsupp }
		if !owns_resource(fd.handle.resource.stat.uid) {
			return errno.err, errno.eperm
		}
		mut res := handle_resource_to_change(fd.handle.node, fd.handle.resource) or {
			return errno.err, errno.get()
		}
		resource.set_mode(mut res, chmod_permissions(mode, res.stat.gid)) or { return errno.err, errno.get() }
		if fd.handle.node != unsafe { nil } {
			inotify_emit(unsafe { &VFSNode(fd.handle.node) }, '', in_attrib, 0)
		}
		return 0, 0
	}
	// An empty path at AT_FDCWD is the working directory.
	target := if path.len == 0 { '.' } else { path }
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	parent := parent_and_mount_for(dirfd, target, identity) or { return errno.err, errno.get() }
	held := retain_path_target_on_mount(parent, target, flags & at_symlink_nofollow == 0, identity) or {
		return errno.err, errno.get()
	}
	defer { release_path_target(held) }
	mut node := held.node
	if !policy_check(node, proc.policy_fattr) {
		return errno.err, errno.get()
	}
	if read_only_on_mount(node, identity) {
		return errno.err, errno.erofs
	}
	if !attr_allows_metadata(node) {
		return errno.err, errno.get()
	}
	if stat.islnk(node.resource.stat.mode) {
		return errno.err, errno.eopnotsupp
	}
	if !owns_resource(node.resource.stat.uid) {
		return errno.err, errno.eperm
	}
	mut node_resource := resource_to_change(node) or { return errno.err, errno.get() }
	resource.set_mode(mut node_resource, chmod_permissions(mode, node_resource.stat.gid)) or { return errno.err, errno.get() }
	inotify_emit(node, '', in_attrib, 0)
	return 0, 0
}

pub fn syscall_chdir(_ voidptr, _path charptr) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: chdir(%p)\n', process.name.str, _path)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	path := user_path(_path) or { return errno.err, errno.get() }
	defer {
		unsafe { path.free() }
	}

	if path.len == 0 {
		return errno.err, errno.enoent
	}

	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	parent := parent_and_mount_for(at_fdcwd, path, identity) or { return errno.err, errno.get() }
	node := get_node_on_mount(parent, path, true, identity) or {
		return errno.err, errno.get()
	}
	if !policy_check(node, proc.policy_inspect) {
		return errno.err, errno.get()
	}

	if !stat.isdir(node.resource.stat.mode) {
		return errno.err, errno.enotdir
	}
	check_access(node, access_exec, true) or { return errno.err, errno.get() }

	proc.set_current_fs(mut process, node, identity)

	return 0, 0
}

fn C.strcpy(charptr, charptr) charptr

pub fn syscall_readdir(_ voidptr, fdnum int, mut buf stat.Dirent) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: readdir(%d, 0x%llx)\n', process.name.str, fdnum, buf)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	mut dir_fd := file.fd_from_fdnum(unsafe { nil }, fdnum) or { return errno.err, errno.get() }
	defer {
		dir_fd.unref()
	}

	mut dir_handle := dir_fd.handle
 dir_handle.l.acquire()
 defer { dir_handle.l.release() }
	dir_handle.mac_check(proc.mac_read) or { return errno.err, errno.get() }
	dir_resource := dir_handle.resource

	if stat.isdir(dir_resource.stat.mode) == false {
		return errno.err, errno.enotdir
	}

	mut dir_node := unsafe { &VFSNode(dir_handle.node) }

	if dir_handle.dirlist_valid == false {
		if !overlay_lookup_refresh(dir_node) { return errno.err, errno.get() }
		// A directory that could not be read in is not listed as empty.
		if !ensure_loaded(dir_node) { return errno.err, errno.get() }
		mut names, mut nodes := directory_snapshot_synced(dir_node)
		defer {
			unsafe {
				names.free()
				nodes.free()
			}
		}
		// Sized for the whole directory up front: growing it would leave each
		// outgrown buffer behind, and every entry takes a full Dirent.
		entry_count := names.len + nodes.len
		new_bytes := u64(entry_count) * sizeof(stat.Dirent) * 2
		if !proc.grow_kernel(mut dir_handle.kernel_charge, new_bytes) { return errno.err, errno.get() }
		old_bytes := u64(dir_handle.dirlist.cap) * sizeof(stat.Dirent) * 2
		unsafe { dir_handle.dirlist.free() }
		kbudget.shrink(mut dir_handle.kernel_charge, old_bytes)
		// Freed when the handle goes, or when the listing is made again.
		dir_handle.dirlist = []stat.Dirent{cap: entry_count} @[freed]
		// Validate the complete snapshot before copying a name into its fixed
		// Dirent buffer. tmpfs can contain names longer than EXT2's 255-byte
		// limit; return an error instead of overflowing the cached entry.
		for index in 0 .. entry_count {
			if nodes.len > 0 && nodes[index] == unsafe { nil } { continue }
			name := if nodes.len > 0 { nodes[index].name } else { names[index] }
			if name.len >= 1024 {
				errno.set(errno.enametoolong)
				return errno.err, errno.enametoolong
			}
		}
		mut new_dirent := unsafe { &stat.Dirent(C.vinix_stack_alloc(sizeof(stat.Dirent))) }
		mut i := u64(0)
		for index in 0 .. entry_count {
			child := if nodes.len > 0 { nodes[index] } else { lookup_child_synced(dir_node, names[index]) }
			if child == unsafe { nil } { continue }
			name := if nodes.len > 0 { child.name } else { names[index] }
			node := reduce_node(child, false)
			if node == unsafe { nil } || node.resource == unsafe { nil } { continue }
			t := match node.resource.stat.mode & stat.ifmt {
				stat.ifchr {
					stat.dt_chr
				}
				stat.ifblk {
					stat.dt_blk
				}
				stat.ifdir {
					stat.dt_dir
				}
				stat.iflnk {
					stat.dt_lnk
				}
				stat.ififo {
					stat.dt_fifo
				}
				stat.ifreg {
					stat.dt_reg
				}
				stat.ifsock {
					stat.dt_sock
				}
				else {
					stat.dt_unknown
				}
			}
			unsafe {
				*new_dirent = stat.Dirent{
					ino:    node.resource.stat.ino
					off:    i++
					reclen: u16(sizeof(stat.Dirent))
					@type:  u8(t)
				}
			}
			unsafe { C.memcpy(&new_dirent.name[0], name.str, u64(name.len)) }
			dir_handle.dirlist << *new_dirent
		}
		dir_handle.dirlist_valid = true
	}

	if dir_handle.dirlist_index >= dir_handle.dirlist.len {
		// End of dir.
		return errno.err, 0
	}

	unsafe {
		*buf = dir_handle.dirlist[dir_handle.dirlist_index]
	}
	dir_handle.dirlist_index++

	return 0, 0
}

// Put back the last entry returned by syscall_readdir(). Linux getdents64
// needs this when the next variable-length record does not fit in the caller's
// remaining buffer; consuming it would make directory enumeration skip one
// name at every buffer boundary.
pub fn readdir_unread(fdnum int) {
	mut dir_fd := file.fd_from_fdnum(unsafe { nil }, fdnum) or { return }
	defer {
		dir_fd.unref()
	}

	mut dir_handle := dir_fd.handle
 dir_handle.l.acquire()
 defer { dir_handle.l.release() }
	if dir_handle.dirlist_index > 0 {
		dir_handle.dirlist_index--
	}
}

pub fn syscall_seek(_ voidptr, fdnum int, offset i64, whence int) (u64, u64) {
	mut current_thread := proc.current_thread()
	mut process := current_thread.process

	C.printf(c'\n\e[32m%s\e[m: seek(%d, %lld, %d)\n', process.name.str, fdnum, offset,
		whence)
	defer {
		C.printf(c'\e[32m%s\e[m: returning\n', process.name.str)
	}

	mut fd := file.fd_from_fdnum(unsafe { nil }, fdnum) or { return errno.err, errno.get() }
	defer {
		fd.unref()
	}
	return seek_pinned_descriptor(fd, offset, whence)
}

pub fn seek_pinned_descriptor(fd &file.FD, offset i64, whence int) (u64, u64) {
	mut handle := fd.handle
	// O_PATH retains a pathname without granting seek access, including for
	// otherwise seekable nodes. Refuse it before policy/type/argument checks.
	if handle.flags & resource.o_path != 0 { return errno.err, errno.ebadf }
	// Reject selectors outside Linux's 0..4 range before resource-type checks.
	if whence < seek_set || whence > seek_hole { return errno.err, errno.einval }
	handle.mac_check(proc.mac_inspect) or { return errno.err, errno.get() }

	handle.l.acquire()
	defer {
		handle.l.release()
	}

	mut backing := handle.resource
	if mut backing is resource.SeekableResource {
		seekable := resource.SeekableResource(backing)
		stack_seekable := unsafe { &seekable }
		result := stack_seekable.seek_offset(offset, whence) or { return errno.err, errno.get() }
		return result, 0
	}

	match handle.resource.stat.mode & stat.ifmt {
		stat.ifchr, stat.ififo, stat.ifpipe, stat.ifsock {
			return errno.err, errno.espipe
		}
		else {}
	}

	mut base := i64(0)
	match whence {
		seek_set {
			base = offset
		}
		seek_cur {
			base = handle.loc + offset
		}
		seek_end {
			base = i64(handle.resource.stat.size) + offset
		}
		seek_data, seek_hole {
			// Generic Linux reporting treats every in-file byte as data and the
			// final EOF as a hole, without claiming physical extent discovery.
			if handle.resource.stat.mode & stat.ifmt != stat.ifreg {
				return errno.err, errno.einval
			}
			if offset < 0 || offset >= handle.resource.stat.size {
				return errno.err, errno.enxio
			}
			base = if whence == seek_data { offset } else { handle.resource.stat.size }
		}
		else {
			return errno.err, errno.einval
		}
	}

	if base < 0 {
		return errno.err, errno.einval
	}

	// Seeking beyond EOF only moves the open-file position. The file grows if a
	// later write occurs there, with the intervening hole reading back as zero.
	handle.loc = base
	return u64(base), 0
}

// symlinkat(target, newdirfd, linkpath): create `linkpath` pointing at `target`.
// The target is never resolved here, so a symlink may name something that does
// not exist yet.
pub fn syscall_symlinkat(_ voidptr, _target charptr, newdirfd int, _linkpath charptr) (u64, u64) {
	// Every filesystem keeps its own copy of the target.
	target := user_path(_target) or { return errno.err, errno.get() }
	defer {
		unsafe { target.free() }
	}
	linkpath := user_path(_linkpath) or { return errno.err, errno.get() }
	defer {
		unsafe { linkpath.free() }
	}

	if target.len == 0 || linkpath.len == 0 {
		return errno.err, errno.enoent
	}

	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	parent := parent_and_mount_for(newdirfd, linkpath, identity) or { return errno.err, errno.get() }

	symlink_on_mount(parent, target, linkpath, identity, true) or { return errno.err, errno.get() }

	return 0, 0
}

// renameat2 flags.
pub const rename_noreplace = 1

pub const rename_exchange = 2

pub const rename_whiteout = 4

// Move a name from one directory to another. The filesystem hook commits any
// durable namespace change first; only then does the VFS mirror it in the eager
// child maps and update the node's parent/name.
pub fn rename(oldparent &VFSNode, oldpath string, newparent &VFSNode, newpath string, flags int) ? {
	old_identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	new_identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	rename_on_mount(oldparent, oldpath, newparent, newpath, flags, old_identity, new_identity, false)?
}

fn rename_on_mount(oldparent &VFSNode, oldpath string, newparent &VFSNode, newpath string, flags int,
	old_identity &lib.MountContext, new_identity &lib.MountContext, explicit_identity bool) ? {
	if flags & rename_whiteout != 0 {
		errno.set(errno.einval)
		return none
	}
	if flags & rename_noreplace != 0 && flags & rename_exchange != 0 {
		errno.set(errno.einval)
		return none
	}

	vfs_lock.acquire()
	defer {
		vfs_lock.release()
	}

	// Internal callers infer both routes under the lock. Syscalls preserve
	// the directory/attachment snapshots captured before either path walk.
	if !explicit_identity && (!starting_mount(oldparent, old_identity)
		|| !starting_mount(newparent, new_identity)) { return none }
	// Both names are views into the paths. A node that takes a name is given
	// a copy of its own.
	mut old_parent_of, mut old_node, old_basename := walk_path_on_mount(oldparent, oldpath, 0, true, old_identity)
	if unsafe { old_node == 0 } || unsafe { old_parent_of == 0 } { return none }

	mut new_parent_of, mut new_node, new_basename := walk_path_on_mount(newparent, newpath, 0, true, new_identity)
	if unsafe { new_parent_of == 0 } { return none }
	if managed_volume_node(old_node) || (new_node != unsafe { nil } && managed_volume_node(new_node)) { errno.set(errno.ebusy); return none }
	if !policy_check_name(old_parent_of, old_basename, proc.policy_create)
		|| !policy_check_name(new_parent_of, new_basename, proc.policy_create) {
		return none
	}

	if read_only_on_mount(old_parent_of, old_identity) || read_only_on_mount(new_parent_of, new_identity)
		|| read_only_on_mount(old_node, old_identity)
		|| (new_node != unsafe { nil } && read_only_on_mount(new_node, new_identity))
		|| (!explicit_identity && (read_only(old_parent_of) || read_only(new_parent_of)
		|| read_only(old_node) || (new_node != unsafe { nil } && read_only(new_node)))) {
		errno.set(errno.erofs)
		return none
	}
	// An immutable or append-only file is not moved, nor an entry out of such
	// a directory, nor one into an immutable directory. An existing name that
	// an immutable or append-only file holds is not replaced.
	if !attr_allows_remove(old_node) || !attr_allows_dir_remove(old_parent_of)
		|| !attr_allows_dir_add(new_parent_of)
		|| (new_node != unsafe { nil } && !attr_allows_remove(new_node)) {
		return none
	}
	may_remove(old_parent_of, old_node)?
	if unsafe { new_node != nil } {
		may_remove(new_parent_of, new_node)?
	} else {
		check_access(new_parent_of, access_write | access_exec, true)?
	}
	if !same_filesystem(old_parent_of, new_parent_of) {
		errno.set(errno.exdev)
		return none
	}
	// Something mounted on either name keeps it, as unlink() finds: the walk
	// leads to what is mounted there, and renaming over it dropped the
	// mounted-on node while the mount still led to it.
	if name_is_mounted_on(old_parent_of, old_basename)
		|| name_is_mounted_on(new_parent_of, new_basename) {
		errno.set(errno.ebusy)
		return none
	}
	// Bind aliases and copied namespace mounts remain distinct even when
	// their backing filesystem and stable mount IDs are the same.
	if explicit_identity && lib.mount_context_top(old_identity) != lib.mount_context_top(new_identity) {
		errno.set(errno.exdev)
		return none
	}
	mac_node(old_node, proc.mac_metadata) or { return none }
	if new_node != unsafe { nil } { mac_node(new_node, proc.mac_metadata) or { return none } }
	require_linked(new_parent_of)?

	if flags & rename_exchange != 0 {
		if unsafe { new_node == 0 } {
			errno.set(errno.enoent)
			return none
		}
		if is_ancestor(old_node, new_parent_of) || is_ancestor(new_node, old_parent_of) {
			errno.set(errno.einval)
			return none
		}
		// An overlay cannot swap two names in one step.
		if old_parent_of.overlay != unsafe { nil } {
			errno.set(errno.exdev)
			return none
		}
		guarded := rename_before_publish(mut old_parent_of.filesystem, old_parent_of,
			old_basename, old_node, new_parent_of, new_basename, new_node, flags)?

		children_lock.acquire()
		unsafe {
			old_parent_of.children[old_basename] = new_node
			new_parent_of.children[new_basename] = old_node
		}
		children_lock.release()
		adopt(mut old_node, mut new_parent_of, new_basename.clone())
		adopt(mut new_node, mut old_parent_of, old_basename.clone())
		rename_after_publish(mut old_parent_of.filesystem, guarded)
		first_cookie := inotify_next_cookie()
		old_dir_flag := if stat.isdir(old_node.resource.stat.mode) { in_isdir } else { u32(0) }
		new_dir_flag := if stat.isdir(new_node.resource.stat.mode) { in_isdir } else { u32(0) }
		inotify_emit(old_parent_of, old_basename, in_moved_from | old_dir_flag, first_cookie)
		inotify_emit(new_parent_of, new_basename, in_moved_to | old_dir_flag, first_cookie)
		second_cookie := inotify_next_cookie()
		inotify_emit(new_parent_of, new_basename, in_moved_from | new_dir_flag, second_cookie)
		inotify_emit(old_parent_of, old_basename, in_moved_to | new_dir_flag, second_cookie)
		inotify_emit(old_node, '', in_move_self, 0)
		inotify_emit(new_node, '', in_move_self, 0)
		return
	}

	// Renaming something onto itself, including through another hard link, is a
	// no-op and must not delete either name.
	if unsafe { new_node != 0 }
		&& (voidptr(old_node) == voidptr(new_node)
		|| (old_node.resource.stat.dev == new_node.resource.stat.dev
		&& old_node.resource.stat.ino == new_node.resource.stat.ino)) {
		return
	}

	// A directory cannot be moved underneath itself; the subtree would be
	// unreachable and the parent chain would loop.
	if is_ancestor(old_node, new_parent_of) {
		errno.set(errno.einval)
		return none
	}

	if unsafe { new_node != 0 } {
		if flags & rename_noreplace != 0 {
			errno.set(errno.eexist)
			return none
		}

		old_is_dir := stat.isdir(old_node.resource.stat.mode)
		new_is_dir := stat.isdir(new_node.resource.stat.mode)
		if new_is_dir && !old_is_dir {
			errno.set(errno.eisdir)
			return none
		}
		if !new_is_dir && old_is_dir {
			errno.set(errno.enotdir)
			return none
		}
		if new_is_dir && !ensure_loaded(new_node) { return none }
		if new_is_dir && new_node.children.len > 2 {
			errno.set(errno.enotempty)
			return none
		}
	}

	if old_parent_of.overlay != unsafe { nil } {
		// The moved node and its upper-layer node both keep the new name.
		overlay_rename(mut old_parent_of, old_basename, mut old_node, mut new_parent_of,
			new_basename, new_node)?
		cookie := inotify_next_cookie()
		dir_flag := if stat.isdir(old_node.resource.stat.mode) { in_isdir } else { u32(0) }
		inotify_emit(old_parent_of, old_basename, in_moved_from | dir_flag, cookie)
		inotify_emit(new_parent_of, new_basename, in_moved_to | dir_flag, cookie)
		inotify_emit(old_node, '', in_move_self, 0)
		return
	}

	// Give an on-disk filesystem the complete validated operation before the
	// in-memory namespace changes. RAM filesystems use a no-op implementation.
	guarded := rename_before_publish(mut old_parent_of.filesystem, old_parent_of,
		old_basename, old_node, new_parent_of, new_basename, new_node, flags)?

	// Publish the replacement before retiring its old node, without deleting
	// the destination key. Keep source deletion under the same map lock: its
	// backward shifts and compaction can also disturb concurrent lookups.
	// Assign through its existing slot: even updating an existing key with
	// map.set can grow and rehash the map before checking that key.
	children_lock.acquire()
	if unsafe { new_node != nil } {
		unsafe {
			mut destination := &new_parent_of.children[new_basename]
			*destination = old_node
		}
	} else {
		unsafe {
			new_parent_of.children[new_basename] = old_node
		}
	}
	old_parent_of.children.delete(old_basename)
	children_lock.release()
	adopt(mut old_node, mut new_parent_of, new_basename.clone())
	rename_after_publish(mut old_parent_of.filesystem, guarded)

	if unsafe { new_node != 0 } {
		// The filesystem rename hook already removed the destination name. Drop
		// the VFS link without invoking a second backend unlink.
		if new_node.resource.stat.nlink > 0 { new_node.resource.stat.nlink-- }
		hold_parent(mut new_node)
		inotify_emit(new_node, '', in_delete_self, 0)
		inotify_forget(new_node)
		replaced_mode := new_node.resource.stat.mode
		if stat.isdir(replaced_mode) {
			new_node.removed = true
			new_node.resource.stat.nlink = 0
			new_node.directory_resource = true
		} else {
			release_resource_after_grace(new_node.resource)
		}
		orphan_node(mut new_node, replaced_mode)
	}

	cookie := inotify_next_cookie()
	dir_flag := if stat.isdir(old_node.resource.stat.mode) { in_isdir } else { u32(0) }
	inotify_emit(old_parent_of, old_basename, in_moved_from | dir_flag, cookie)
	inotify_emit(new_parent_of, new_basename, in_moved_to | dir_flag, cookie)
	inotify_emit(old_node, '', in_move_self, 0)
}

// Re-parent a node after a move, keeping the "." and ".." entries a directory
// carries pointed at the right places.
fn adopt(mut node VFSNode, mut parent VFSNode, name string) {
	old_name := node.name
	node.name = name
	free_string_after_grace(old_name)
	if node.parent_held != 0 && voidptr(node.parent) != voidptr(parent) {
		// A retained overlay/mount node may keep an orphan hold.
		// Transfer it before publishing another parent or dropping the old one.
		katomic.inc(mut &parent.parent_refs)
		mut old_parent := node.parent
		node.parent = parent
		katomic.dec(mut &old_parent.parent_refs)
	} else {
		node.parent = parent
	}

	if !stat.isdir(node.resource.stat.mode) {
		return
	}
	if unsafe { node.children == 0 } {
		return
	}
	// ".." is a redirecting node the directory owns, not the parent itself:
	// rmdir frees it along with its children map. Point it somewhere new
	// rather than putting the parent in its place, or removing a renamed
	// directory frees its parent too.
	if '..' in node.children {
		mut dotdot := unsafe { node.children['..'] }
		dotdot.redir = parent
	}
}

// Two nodes share a filesystem when their interface values name the same
// underlying object. The &FileSystem pointers cannot be compared directly:
// create_node boxes the filesystem afresh for every node, so nodes on one
// filesystem hold different boxes and would look like different mounts.
fn same_filesystem(a &VFSNode, b &VFSNode) bool {
	if unsafe { a == 0 } || unsafe { b == 0 } {
		return false
	}
	return unsafe { *&voidptr(a.filesystem) == *&voidptr(b.filesystem) }
}

// Whether `ancestor` is `node` or sits anywhere above it.
fn is_ancestor(ancestor &VFSNode, node &VFSNode) bool {
	if unsafe { ancestor == 0 } || unsafe { node == 0 } {
		return false
	}

	mut walk := unsafe { node }
	for unsafe { walk != 0 } {
		if voidptr(walk) == voidptr(ancestor) {
			return true
		}
		if voidptr(walk.parent) == voidptr(walk) {
			break
		}
		walk = walk.parent
	}
	return false
}

// renameat2(olddirfd, oldpath, newdirfd, newpath, flags).
pub fn syscall_renameat2(_ voidptr, olddirfd int, _oldpath charptr, newdirfd int, _newpath charptr, flags int) (u64, u64) {
	// rename() copies what it keeps of either.
	oldpath := user_path(_oldpath) or { return errno.err, errno.get() }
	defer {
		unsafe { oldpath.free() }
	}
	newpath := user_path(_newpath) or { return errno.err, errno.get() }
	defer {
		unsafe { newpath.free() }
	}

	if oldpath.len == 0 || newpath.len == 0 {
		return errno.err, errno.enoent
	}

	old_identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	new_identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	oldparent := parent_and_mount_for(olddirfd, oldpath, old_identity) or { return errno.err, errno.get() }
	newparent := parent_and_mount_for(newdirfd, newpath, new_identity) or { return errno.err, errno.get() }

	rename_on_mount(oldparent, oldpath, newparent, newpath, flags, old_identity, new_identity, true) or { return errno.err, errno.get() }

	return 0, 0
}

// renameat(olddirfd, oldpath, newdirfd, newpath) is renameat2 with no flags.
pub fn syscall_renameat(gpr_state voidptr, olddirfd int, _oldpath charptr, newdirfd int, _newpath charptr) (u64, u64) {
	return syscall_renameat2(gpr_state, olddirfd, _oldpath, newdirfd, _newpath, 0)
}

// fchdir(fd): change directory to an already-open one. A shell walking a tree
// keeps a descriptor rather than a path, so that a rename underneath it cannot
// send it somewhere else.
pub fn syscall_fchdir(_ voidptr, fdnum int) (u64, u64) {
	mut process := proc.current_thread().process

	mut fd := file.fd_from_fdnum(process, fdnum) or { return errno.err, errno.ebadf }
	defer {
		fd.unref()
	}

	node := unsafe { &VFSNode(fd.handle.node) }
	if node == unsafe { nil } {
		return errno.err, errno.enotdir
	}
	if !stat.isdir(fd.handle.resource.stat.mode) {
		return errno.err, errno.enotdir
	}
	check_access(node, access_exec, true) or { return errno.err, errno.get() }

	proc.set_current_fs(mut process, voidptr(node), &fd.handle.mount)

	return 0, 0
}

// truncate(path, length): ftruncate's by-name twin.
pub fn syscall_truncate(_ voidptr, _path charptr, length i64) (u64, u64) {
	if length < 0 {
		return errno.err, errno.einval
	}

	path := user_path(_path) or { return errno.err, errno.get() }
	defer {
		unsafe { path.free() }
	}
	if path.len == 0 {
		return errno.err, errno.enoent
	}

	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	parent := parent_and_mount_for(at_fdcwd, path, identity) or { return errno.err, errno.get() }
	held := retain_path_target_on_mount(parent, path, true, identity) or { return errno.err, errno.get() }
	defer { release_path_target(held) }
	mut node := held.node
	mode := node.resource.stat.mode
	if stat.isdir(mode) { return errno.err, errno.eisdir }
	if !stat.isreg(mode) { return errno.err, errno.einval }
	if !policy_check(node, proc.policy_write) {
		return errno.err, errno.get()
	}
	if read_only_on_mount(node, identity) { return errno.err, errno.erofs }
	if !attr_allows_write(node, false) {
		return errno.err, errno.get()
	}
	mut res := node.resource

	check_access(node, access_write, true) or { return errno.err, errno.get() }
	mut original := unsafe { &resource.TextAccess(C.vinix_stack_alloc(sizeof(resource.TextAccess))) }
	unsafe { *original = resource.TextAccess{} }
	original.acquire(held.res, false) or { return errno.err, errno.get() }
	defer { original.release() }
	res = resource_to_change(node) or { return errno.err, errno.get() }
	mut upper := unsafe { &resource.TextAccess(C.vinix_stack_alloc(sizeof(resource.TextAccess))) }
	unsafe { *upper = resource.TextAccess{} }
	changed := res != held.res
	if changed { resource.retain_resource(mut res) }
	defer {
		if changed {
			upper.release()
			resource.release_resource(mut res)
		}
	}
	if changed { upper.acquire(res, false) or { return errno.err, errno.get() } }

	res.grow(unsafe { nil }, u64(length)) or { return errno.err, errno.get() }

	return 0, 0
}

pub fn syscall_fchownat(_ voidptr, dirfd int, _path charptr, uid u32, gid u32, flags int) (u64, u64) {
	path := user_path(_path) or { return errno.err, errno.get() }
	defer {
		unsafe { path.free() }
	}

	mut process := proc.current_thread().process

	if path.len == 0 {
		if flags & at_empty_path == 0 {
			return errno.err, errno.enoent
		}
		mut fd := file.fd_from_fdnum(process, dirfd) or { return errno.err, errno.ebadf }
		defer {
			fd.unref()
		}
		fd.handle.mac_check(proc.mac_metadata) or { return errno.err, errno.get() }
		mut res := fd.handle.resource
		if fd.handle.node != unsafe { nil } {
			node := unsafe { &VFSNode(fd.handle.node) }
			if read_only_on_description(node, &fd.handle.mount) { return errno.err, errno.erofs }
			if !attr_allows_metadata(node) { return errno.err, errno.get() }
		}
		global_uid, global_gid := chown_ids(uid, gid) or { return errno.err, errno.get() }
		if !may_chown(res.stat.uid, global_uid, global_gid) {
			return errno.err, errno.eperm
		}
		res = handle_resource_to_change(fd.handle.node, res) or { return errno.err, errno.get() }
		change_owner(mut res, global_uid, global_gid) or { return errno.err, errno.get() }
		if fd.handle.node != unsafe { nil } {
			inotify_emit(unsafe { &VFSNode(fd.handle.node) }, '', in_attrib, 0)
		}
		return 0, 0
	}

	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	parent := parent_and_mount_for(dirfd, path, identity) or { return errno.err, errno.get() }

	follow_links := flags & at_symlink_nofollow == 0
	held := retain_path_target_on_mount(parent, path, follow_links, identity) or { return errno.err, errno.get() }
	defer { release_path_target(held) }
	mut node := held.node
	if !policy_check(node, proc.policy_chown) {
		return errno.err, errno.get()
	}
	if read_only_on_mount(node, identity) { return errno.err, errno.erofs }
	if !attr_allows_metadata(node) { return errno.err, errno.get() }
	mut res := node.resource
	global_uid, global_gid := chown_ids(uid, gid) or { return errno.err, errno.get() }
	if !may_chown(res.stat.uid, global_uid, global_gid) {
		return errno.err, errno.eperm
	}
	res = resource_to_change(node) or { return errno.err, errno.get() }

	change_owner(mut res, global_uid, global_gid) or { return errno.err, errno.get() }
	inotify_emit(node, '', in_attrib, 0)

	return 0, 0
}

pub fn syscall_fchown(_ voidptr, fdnum int, uid u32, gid u32) (u64, u64) {
	mut fd := file.fd_from_fdnum(unsafe { nil }, fdnum) or { return errno.err, errno.ebadf }
	defer {
		fd.unref()
	}
	fd.handle.mac_check(proc.mac_metadata) or { return errno.err, errno.get() }

	mut res := fd.handle.resource
	if fd.handle.node != unsafe { nil } {
		node := unsafe { &VFSNode(fd.handle.node) }
		if read_only_on_description(node, &fd.handle.mount) { return errno.err, errno.erofs }
		if !attr_allows_metadata(node) { return errno.err, errno.get() }
	}
	global_uid, global_gid := chown_ids(uid, gid) or { return errno.err, errno.get() }
	if !may_chown(res.stat.uid, global_uid, global_gid) {
		return errno.err, errno.eperm
	}
	res = handle_resource_to_change(fd.handle.node, res) or { return errno.err, errno.get() }
	change_owner(mut res, global_uid, global_gid) or { return errno.err, errno.get() }
	if fd.handle.node != unsafe { nil } {
		inotify_emit(unsafe { &VFSNode(fd.handle.node) }, '', in_attrib, 0)
	}

	return 0, 0
}

// statfs(path, buf). Its by-descriptor twin already existed; both describe the
// one filesystem this kernel has anything to say about.
pub fn syscall_statfs(_ voidptr, _path charptr, buf u64) (u64, u64) {
	path := user_path(_path) or { return errno.err, errno.get() }
	defer {
		unsafe { path.free() }
	}
	if path.len == 0 {
		return errno.err, errno.enoent
	}
	if buf == 0 {
		return errno.err, errno.efault
	}

	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	parent := parent_and_mount_for(at_fdcwd, path, identity) or { return errno.err, errno.get() }
	node := get_node_on_mount(parent, path, true, identity) or {
		return errno.err, errno.get()
	}
	if !policy_check(node, proc.policy_inspect) {
		return errno.err, errno.get()
	}

	mut res := node.resource
	if !fill_statfs_resource(mut res, buf, statfs_flags(mount_flags(identity), node.read_only)) {
		return errno.err, errno.get()
	}

	return 0, 0
}

pub fn syscall_fstatfs(_ voidptr, fdnum int, buf u64) (u64, u64) {
	if buf == 0 { return errno.err, errno.efault }
	mut fd := file.fd_from_fdnum(unsafe { nil }, fdnum) or {
		return errno.err, errno.get()
	}
	defer { fd.unref() }
	fd.handle.mac_check(proc.mac_inspect) or { return errno.err, errno.get() }
	mut res := fd.handle.resource
	node := unsafe { &VFSNode(fd.handle.node) }
	backend_readonly := node != unsafe { nil } && node.read_only
	if !fill_statfs_resource(mut res, buf, statfs_flags(raw_mount_flags(&fd.handle.mount), backend_readonly)) {
		return errno.err, errno.get()
	}
	return 0, 0
}

// Linux statfs flag numbers agree with the low mount bits except RELATIME.
// STRICTATIME and kernel-private executable policy have no statfs bit.
fn statfs_flags(policy u64, backend_readonly bool) u64 {
	mut flags := u64(0x20) | (policy & (ms_rdonly | ms_nosuid | ms_nodev | ms_noexec | ms_noatime | ms_nodiratime))
	if policy & ms_relatime != 0 { flags |= u64(0x1000) }
	if backend_readonly { flags |= ms_rdonly }
	return flags
}

fn fill_statfs_resource(mut res resource.Resource, buf u64, flags u64) bool {
	info := resource.filesystem_stat(mut res) or { return false }
	mut raw := [15]u64{}
	raw[0] = info.@type
	raw[1] = info.bsize
	raw[2] = info.blocks
	raw[3] = info.bfree
	raw[4] = info.bavail
	raw[5] = info.files
	raw[6] = info.ffree
	// Linux stores f_fsid as two native 32-bit words, low word first.
	fsid := unsafe { &u32(&raw[7]) }
	unsafe {
		fsid[0] = u32(info.fsid)
		fsid[1] = u32(info.fsid >> 32)
	}
	raw[8] = info.namelen
	raw[9] = info.frsize
	raw[10] = info.flags | flags

	if !usercopy.copy_to_user(buf, voidptr(&raw[0]), sizeof(u64) * 15) {
		errno.set(errno.efault)
		return false
	}
	return true
}

pub const utime_now = i64(0x3fffffff)
const utime_omit = i64(0x3ffffffe)

// utimensat updates the common VFS timestamps and asks persistent filesystems
// to commit the inode metadata before reporting success.
pub fn syscall_utimensat(_ voidptr, dirfd int, _path charptr, times u64, flags int) (u64, u64) {
	// No times is the time now for both.
	mut requested := [2]time.TimeSpec{init: time.TimeSpec{
		tv_nsec: utime_now
	}}
	if times != 0
		&& !usercopy.copy_from_user(voidptr(&requested[0]), times, sizeof(time.TimeSpec) * 2) {
		return errno.err, errno.efault
	}
	return set_file_times(dirfd, _path, requested, flags)
}

// utimensat(2) with the times given, for utime(2), utimes(2) and
// futimesat(2) as well: each tv_nsec may be UTIME_NOW or UTIME_OMIT.
pub fn set_file_times(dirfd int, _path charptr, requested [2]time.TimeSpec, flags int) (u64, u64) {
	if flags & ~(at_symlink_nofollow | at_empty_path) != 0 {
		return errno.err, errno.einval
	}
	// A null path is the file dirfd is open on, as Linux has it: glibc's
	// futimens(2) is this call, and GNU tar sets every time it extracts with
	// it. It was taken for a bad pointer, and tar, under dpkg, failed every
	// package apt installed.
	on_descriptor := _path == unsafe { nil } && !is_fdcwd(dirfd)
	if on_descriptor && flags & at_symlink_nofollow != 0 {
		return errno.err, errno.einval
	}
	path := if on_descriptor { '' } else { user_path(_path) or { return errno.err, errno.get() } }
	defer {
		if !on_descriptor {
			unsafe { path.free() }
		}
	}
	mut node := &VFSNode(unsafe { nil })
	mut res := &resource.Resource(unsafe { nil })
	// Keep descriptor-owned anonymous and unlinked resources alive through
	// every metadata access, including concurrent close of the table entry.
	mut held_fd := &file.FD(unsafe { nil })
	defer { if held_fd != unsafe { nil } { held_fd.unref() } }
	mut held_path := PathTarget{}
	defer { release_path_target(held_path) }
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	if path.len == 0 {
		if !on_descriptor && flags & at_empty_path == 0 { return errno.err, errno.enoent }
		if is_fdcwd(dirfd) {
			node = parent_and_mount_for(dirfd, path, identity) or { return errno.err, errno.get() }
			res = node.resource
		} else {
			// The descriptor may name something without a name, a pipe
			// among them; its own file is what changes.
			mut fd := file.fd_from_fdnum(unsafe { nil }, dirfd) or {
				return errno.err, errno.get()
			}
			held_fd = fd
			lib.copy_mount_context(identity, &fd.handle.mount)
			fd.handle.mac_check(proc.mac_metadata) or { return errno.err, errno.get() }
			node = unsafe { &VFSNode(fd.handle.node) }
			res = fd.handle.resource
		}
	} else {
		parent := parent_and_mount_for(dirfd, path, identity) or { return errno.err, errno.get() }
		held_path = retain_path_target_on_mount(parent, path, flags & at_symlink_nofollow == 0, identity) or {
			return errno.err, errno.get()
		}
		node = held_path.node
		if !policy_check(node, proc.policy_fattr) {
			return errno.err, errno.get()
		}
		res = held_path.res
	}
	mac_resource(mut res, proc.mac_metadata) or { return errno.err, errno.get() }
	if node != unsafe { nil } {
		readonly := if held_fd != unsafe { nil } {
			read_only_on_description(node, identity)
		} else { read_only_on_mount(node, identity) }
		if readonly { return errno.err, errno.erofs }
	}
	if node != unsafe { nil } && !attr_allows_metadata(node) { return errno.err, errno.get() }

	now := time.clock_now(time.clock_type_realtime) or { time.TimeSpec{} }
	mut explicit := false
	for value in requested {
		if value.tv_nsec != utime_now && value.tv_nsec != utime_omit
			&& (value.tv_nsec < 0 || value.tv_nsec >= 1000000000) {
			return errno.err, errno.einval
		}
		if value.tv_nsec != utime_now && value.tv_nsec != utime_omit {
			explicit = true
		}
	}
	if explicit {
		if !owns_resource(res.stat.uid) { return errno.err, errno.eperm }
	} else if !owns_resource(res.stat.uid) {
		if node == unsafe { nil } { return errno.err, errno.eacces }
		check_access(node, access_write, true) or { return errno.err, errno.get() }
	}
	if requested[0].tv_nsec == utime_omit && requested[1].tv_nsec == utime_omit {
		return 0, 0
	}

	res = handle_resource_to_change(voidptr(node), res) or { return errno.err, errno.get() }
	apply_file_times(mut res, requested, now) or {
		return errno.err, errno.get()
	}
	if node != unsafe { nil } {
		inotify_emit(node, '', in_attrib, 0)
	}
	return 0, 0
}

// sync(2) and syncfs(2). Writes reach their resource as they are made, so there
// is nothing held back to push out.
pub fn syscall_sync(_ voidptr) (u64, u64) {
	return 0, 0
}

// syncfs(2) asks the filesystem containing this descriptor to flush.
pub fn syscall_syncfs(_ voidptr, fdnum int) (u64, u64) {
	mut fd := file.fd_from_fdnum(unsafe { nil }, fdnum) or { return errno.err, errno.ebadf }
	fd.unref()

	return 0, 0
}


// Resolve the directory an *at() call's path is relative to. get_parent_dir is
// internal; execveat lives in the userland module, next to execve, and needs
// the same resolution.
pub fn parent_dir_for(dirfd int, path string) ?&VFSNode {
	return get_parent_dir(dirfd, path)
}

// memfd_create(name, flags): a tmpfs file with no directory entry.
pub const mfd_cloexec = 0x0001

pub const mfd_allow_sealing = 0x0002

const mfd_exec = 0x0010
const mfd_noexec_seal = 0x0008
const memfd_name_max = 249 // 255-byte name, less the "memfd:" prefix

pub fn syscall_memfd_create(_ voidptr, name u64, flags u32) (u64, u64) {
	if flags & ~u32(mfd_cloexec | mfd_allow_sealing | mfd_exec | mfd_noexec_seal) != 0
		|| flags & u32(mfd_exec | mfd_noexec_seal) == u32(mfd_exec | mfd_noexec_seal) {
		return errno.err, errno.einval
	}
	process := proc.current_thread().process
	scope := proc.memfd_noexec_scope(process.ns.pid)
	explicit_exec := flags & u32(mfd_exec) != 0
	if explicit_exec && scope == proc.memfd_noexec_enforced {
		return errno.err, errno.eacces
	}
	noexec := flags & u32(mfd_noexec_seal) != 0 || (!explicit_exec && scope >= proc.memfd_noexec_default)
	shown := usercopy.copy_cstring_from_user(name, memfd_name_max + 1) or {
		code := errno.get()
		return errno.err, if code == errno.enametoolong { errno.einval } else { code }
	}
	defer { unsafe { shown.free() } }

	// Reserve the number before creating the backing file. Keep the slot
	// private until /proc can resolve the descriptor's vnode.
	reservation := unsafe { &file.FdReservation(C.vinix_stack_alloc(sizeof(file.FdReservation))) }
	unsafe { *reservation = file.FdReservation{} }
	file.reserve_fd(unsafe { nil }, reservation) or { return errno.err, errno.get() }
	defer { file.cancel_fd_reservation(reservation) }

	mode := if noexec { u32(0o666) } else { u32(0o777) }
	mut res := create_anonymous(mode) or { return errno.err, errno.get() }
	defer {
		res.unref(unsafe { nil }) or {}
	}
	// Linux shmem files start with the creator's filesystem ids and no
	// directory links. The mode is independent of umask.
	res.stat.uid = process.fsuid
	res.stat.gid = process.fsgid
	res.stat.nlink = 0
	if mut res is TmpFSResource {
		res.memfd = true
		res.seals = if noexec {
			// NOEXEC_SEAL also allows callers to add further seals.
			f_seal_exec
		} else if flags & u32(mfd_allow_sealing) != 0 {
			u32(0)
		} else {
			f_seal_seal
		}
	}

	// memfd_create hands back a descriptor open for reading and writing. Saying
	// so matters: without an access mode the handle looks read-only, and
	// ftruncate — which is how a caller sizes the thing it just made — refuses.
	mut open_flags := resource.o_rdwr
	if flags & u32(mfd_cloexec) != 0 {
		open_flags |= resource.o_cloexec
	}

	mut fd := file.fd_create_from_resource(mut res, open_flags) or { return errno.err, errno.get() }
	// A node that is in no directory. It is what /proc/self/fd/N leads to, and
	// it is what lets execveat(2) -- or an exec of that /proc path -- run the
	// file, which is how runc starts its init from a sealed copy of itself.
	// With no name to lead to it, it goes once its descriptors and any
	// process running it have; see removed.v.
	node_name := 'memfd:${shown}' @[freed]
	mut node := create_node(unsafe { filesystems['tmpfs'] }, unsafe { nil }, node_name, false)
	node.resource = res
	node.orphan = true
	fd.handle.node = voidptr(node)
	retain_handle_node(voidptr(node))
	fdnum := file.fdnum_install_reserved_fd(reservation, fd) or {
		code := errno.get()
		fd.unref()
		return errno.err, code
	}

	return u64(fdnum), 0
}
