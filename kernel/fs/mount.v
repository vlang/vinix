// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
//
// Mounts, mount namespaces, chroot(2) and pivot_root(2).
//
// A mount attaches the root of a tree to the node it covers. In the initial
// namespace that is the node's own `mountpoint` field. Any other namespace keeps
// an override table on top: a node it mounts over, or unmounts, is looked up
// there first, and everything it has not touched falls through to the initial
// namespace. Mounts made there later therefore show up everywhere, much like a
// Linux mount namespace whose mounts are slaves of the initial one, while the
// mounts a container makes stay its own.
//
// Every namespace also lists its mounts in order. /proc/<pid>/mountinfo is made
// from that list, and it is what `..` consults at the root of a mount: the way
// out of a mount is through the directory it covers in this namespace, which
// for a filesystem mounted in two places depends on who is asking.
@[has_globals]
module fs

import errno
import drm
import katomic
import klock
import lib
import proc
import security
import stat
import usercopy

pub const ms_rdonly = u64(0x1)
pub const ms_nosuid = u64(0x2)
pub const ms_nodev = u64(0x4)
pub const ms_noexec = u64(0x8)
pub const ms_remount = u64(0x20)
pub const ms_noatime = u64(0x400)
pub const ms_nodiratime = u64(0x800)
pub const ms_bind = u64(0x1000)
pub const ms_move = u64(0x2000)
pub const ms_rec = u64(0x4000)
pub const ms_silent = u64(0x8000)
pub const ms_unbindable = u64(0x20000)
pub const ms_private = u64(0x40000)
pub const ms_slave = u64(0x80000)
pub const ms_shared = u64(0x100000)
pub const ms_relatime = u64(0x200000)
pub const ms_strictatime = u64(0x1000000)
// Internal executable policy, set only by the administrator's wxallowed
// mount option. It is not an additional userspace mount flag.
pub const ms_wxallowed = u64(1) << 63

const ms_propagation = ms_unbindable | ms_private | ms_slave | ms_shared
const ms_per_mount = ms_rdonly | ms_nosuid | ms_nodev | ms_noexec | ms_noatime | ms_nodiratime | ms_relatime | ms_strictatime | ms_wxallowed

const mnt_force = 1
const mnt_detach = 2
const mnt_expire = 4
const umount_nofollow = 8

@[heap]
pub struct Mount {
pub mut:
	// Namespace copies keep the route key and receive a new userspace ID.
	id      int
	public_id int
	covered &VFSNode = unsafe { nil }
	// A moved-to vnode has a counted pin when it lacks a permanent mount pin.
	covered_ref bool
	root    &VFSNode = unsafe { nil }
	// Bind roots retain the original filesystem root for relative path queries.
	filesystem_root &VFSNode = unsafe { nil }
	parent  lib.MountContext
	move_epoch u64
	lock klock.Lock
	detached bool
	source  string
	fstype  string
	flags   u64
	// Open regular-file descriptions and in-flight opens on this object.
	// Namespace copies start with zero writers; inherited FDs keep the old pin.
	writers u64
	// Published file descriptions retain this actual attachment until their
	// final Handle reference and filesystem close callbacks have been released.
	descriptions u64
	mqueue_view bool
	// Keep the device number for mountinfo readers that already have this
	// record when the last reference to a bound queue goes away.
	mqueue_device u64
	// Under lock: ordinary unmount closes regular-file writer admission before
	// checking the backend. Lazy detach leaves retained routes writable.
	unmount_closed bool
	options string
	// Inherited by a mount namespace an unprivileged user namespace owns, as
	// Linux MNT_LOCKED: it cannot be unmounted or moved by itself, which would
	// reveal what it covers. locked_flags are restrictions (read-only,
	// nosuid, nodev, noexec) a remount there may not clear.
	locked       bool
	locked_flags u64
}

@[heap]
pub struct MountTable {
pub mut:
	lock      klock.Lock
	mounts    []&Mount
	overrides map[u64]voidptr
	initial   bool
	released  bool
	// The root pivot_root(2) last installed here: where setns(2) into this
	// namespace puts the joining process.
	root_hint &VFSNode = unsafe { nil }
	root_hint_mount lib.MountContext
}

__global (
	initial_mount_table &MountTable
	mount_id_counter    = int(0)
	dma_buf_mount_id    int
)

fn allocate_mount_id() int {
	return katomic.inc(mut &mount_id_counter) + 1
}

pub const mount_unique_id_offset = u64(1) << 31

// The DMA-BUF filesystem has one internal mount, so a stat snapshot's
// filesystem device ID also identifies that mount.
pub fn dma_buf_mount_id_for_device(device u64, unique bool) u64 {
	if !drm.is_prime_stat_device(device) { return 0 }
	id := u64(dma_buf_mount_id)
	// This mount is reserved once at boot and its ordinary ID is never reused.
	return if unique { mount_unique_id_offset + id } else { id }
}

fn init_mount_tables() {
	// The DMA-BUF pseudo-filesystem has an ID but no namespace attachment.
	dma_buf_mount_id = allocate_mount_id()
	initial_mount_table = &MountTable{
		initial: true
	}
	initial_mount_table.mounts.flags |= .noslices
}

fn calling_process() &proc.Process {
	thr := proc.current_thread()
	if thr == unsafe { nil } {
		return unsafe { nil }
	}
	return thr.process
}

fn table_of(process &proc.Process) &MountTable {
	ns := proc.mount_namespace_of(process)
	if ns == unsafe { nil } || ns.data == unsafe { nil } {
		return initial_mount_table
	}
	return unsafe { &MountTable(ns.data) }
}

// The directory a process' absolute paths start from, as the calling thread
// sees it.
pub fn process_root(process &proc.Process) &VFSNode {
	root := proc.root_directory_of(process)
	if root == unsafe { nil } {
		return vfs_root
	}
	return unsafe { &VFSNode(root) }
}

fn calling_root() &VFSNode {
	// openat2(RESOLVE_IN_ROOT): `..` stops at the descriptor's directory too.
	task := proc.current_thread()
	if task != unsafe { nil } && task.resolve_root != unsafe { nil } {
		return unsafe { &VFSNode(task.resolve_root) }
	}
	return process_root(calling_process())
}

// What is mounted on `node` for the calling process, or nil.
fn mount_of(node &VFSNode) &VFSNode {
	if node.ns_mounts > 0 {
		mut table := table_of(calling_process())
		if !table.initial {
			key := u64(voidptr(node))
			table.lock.acquire()
			if key in table.overrides {
				target := unsafe { &VFSNode(table.overrides[key]) }
				table.lock.release()
				return target
			}
			table.lock.release()
		}
	}
	return node.mountpoint
}

fn attach_mount(mut table MountTable, mut covered VFSNode, root &VFSNode) {
	table.lock.acquire()
	attach_mount_locked(mut table, mut covered, root)
	table.lock.release()
}

fn attach_mount_locked(mut table MountTable, mut covered VFSNode, root &VFSNode) {
	// Singleton pseudo filesystems can return the already-mounted root.
	// Their mount record carries the new policy; a self redirect would loop.
	if voidptr(covered) == voidptr(root) { return }
	if table.initial {
		covered.mountpoint = unsafe { root }
		return
	}
	key := u64(voidptr(covered))
	if key !in table.overrides {
		katomic.inc(mut &covered.ns_mounts)
	}
	table.overrides[key] = voidptr(root)
}

// Take away what `table` has mounted on `covered`. Outside the initial
// namespace the override itself goes, so that the directory can be removed
// again once nothing is mounted on it, unless it has to stay to hide a mount
// the initial namespace has there.
fn detach_mount(mut table MountTable, mut covered VFSNode) {
	table.lock.acquire()
	detach_mount_locked(mut table, mut covered)
	table.lock.release()
}

fn detach_mount_locked(mut table MountTable, mut covered VFSNode) {
	if table.initial {
		covered.mountpoint = unsafe { nil }
		return
	}
	key := u64(voidptr(covered))
	if covered.mountpoint != unsafe { nil } {
		if key !in table.overrides {
			katomic.inc(mut &covered.ns_mounts)
		}
		table.overrides[key] = unsafe { nil }
	} else if key in table.overrides {
		table.overrides.delete(key)
		katomic.dec(mut &covered.ns_mounts)
	}
}

// The table keeps copies of the strings, which callers are free to let go of.
// An entry and its strings are never freed: the copies other namespaces take
// of a table share them, and /proc/<pid>/mountinfo reads them unlocked.
fn record_mount(mut table MountTable, covered &VFSNode, root &VFSNode, source string,
	fstype string, flags u64, options string, parent_mount &lib.MountContext) &Mount {
	mut entry := new_mount_record(covered, root, source, fstype, flags, options, parent_mount)
	table.lock.acquire()
	append_mount_record_locked(mut table, mut entry)
	table.lock.release()
	return entry
}

// A namespace copy sees the redirect and the mount that owns it together.
fn publish_mount_attachment(mut table MountTable, mut covered VFSNode, root &VFSNode,
	source string, fstype string, flags u64, options string, parent &lib.MountContext, original &Mount) ? {
	table.lock.acquire()
	defer { table.lock.release() }
	if table.released { errno.set(errno.enoent); return none }
	mut entry := new_mount_record(covered, root, source, fstype, flags, options, parent)
	if original != unsafe { nil } {
		entry.filesystem_root = original.filesystem_root
		entry.locked_flags |= original.locked_flags
	}
	attach_mount_locked(mut table, mut covered, root)
	append_mount_record_locked(mut table, mut entry)
}

fn new_mount_record(covered &VFSNode, root &VFSNode, source string,
	fstype string, flags u64, options string, parent_mount &lib.MountContext) &Mount {
	mut entry := &Mount{
		covered: unsafe { covered }
		root:    unsafe { root }
		filesystem_root: unsafe { root }
		source:  source.clone()
		fstype:  fstype.clone()
		flags:   flags & ms_per_mount
		locked_flags: if fstype == 'mqueue' { ms_noexec | ms_nodev } else { u64(0) }
		options: public_mount_options(root, options).clone()
	}
	lib.copy_mount_context(&entry.parent, parent_mount)
	return entry
}

fn append_mount_record_locked(mut table MountTable, mut entry Mount) {
	// Allocate the public ID at publication so each table stays ordered even
	// when two filesystems finish preparing their mount at the same time.
	entry.id = allocate_mount_id()
	entry.public_id = entry.id
	root := entry.root
	covered := entry.covered
	if is_mqueue_inode(root) {
		mut queue_node := unsafe { root }
		hold_mqueue_view(mut queue_node)
		entry.mqueue_view = true
		entry.mqueue_device = root.resource.stat.dev
	}
	if voidptr(covered) != voidptr(root) {
		mut root_node := unsafe { root }
		root_node.mount_root = true
	}
	// Entries are never freed, and copies in other namespaces keep this one's
	// node after the mount here is gone: it is never freed either.
	if covered != unsafe { nil } {
		mut covered_node := unsafe { covered }
		covered_node.mount_covered = true
	}
	table.mounts << unsafe { &entry }
}

// The mount table a new mount namespace starts with: a copy of its parent's.
pub fn copy_mount_table(parent &MountTable) &MountTable {
	return copy_mount_table_for(parent, false)
}

const ms_lockable = ms_rdonly | ms_nosuid | ms_nodev | ms_noexec

// `unprivileged`: the copy is for a mount namespace owned by a user namespace
// other than the initial one. Every inherited mount but the namespace root
// (a self mount) is then locked, and every one keeps its restrictive flags.
pub fn copy_mount_table_for(parent &MountTable, unprivileged bool) &MountTable {
	mut table := &MountTable{}
	table.mounts.flags |= .noslices
	mut source := unsafe { parent }
	source.lock.acquire()
	table.root_hint = source.root_hint
	table.root_hint_mount = source.root_hint_mount
	for entry in source.mounts {
		mut original := unsafe { entry }
		original.lock.acquire()
		// A retained route in a lazily detached mqueue mount still needs the
		// original attachment. Do not replace it with an unowned identity.
		if entry.detached && is_mqueue_inode(entry.root) {
			original.lock.release()
			continue
		}
		if entry.mqueue_view {
			mut queue_node := entry.root
			hold_mqueue_view(mut queue_node)
			// Preserve the inherited redirect when the original namespace
			// later detaches the mount of this mqueue inode.
			mut covered := entry.covered
			if source.initial && covered != unsafe { nil }
				&& voidptr(covered.mountpoint) == voidptr(entry.root) {
				key := u64(voidptr(covered))
				if key !in table.overrides { katomic.inc(mut &covered.ns_mounts) }
				table.overrides[key] = voidptr(entry.root)
			}
		}
		if entry.covered_ref { retain_handle_node(voidptr(entry.covered)) }
		table.mounts << &Mount{
			id:      entry.id
			public_id: allocate_mount_id()
			covered: entry.covered
			covered_ref: entry.covered_ref
			root:    entry.root
			filesystem_root: entry.filesystem_root
			parent:  entry.parent
			move_epoch: entry.move_epoch
			detached: entry.detached
			source:  entry.source
			fstype:  entry.fstype
			flags:   entry.flags
			mqueue_view: entry.mqueue_view
			mqueue_device: entry.mqueue_device
			options: entry.options
			locked:  entry.locked || (unprivileged && voidptr(entry.covered) != voidptr(entry.root))
			locked_flags: entry.locked_flags | if unprivileged { entry.flags & ms_lockable } else { u64(0) }
		}
		original.lock.release()
	}
	if !source.initial {
		for key, value in source.overrides {
			table.overrides[key] = value
			mut node := unsafe { &VFSNode(key) }
			katomic.inc(mut &node.ns_mounts)
		}
	}
	source.lock.release()
	return table
}

pub fn release_mount_table(mut table MountTable) {
	if table.initial {
		return
	}
	table.lock.acquire()
	table.released = true
	for key, _ in table.overrides {
		mut node := unsafe { &VFSNode(key) }
		katomic.dec(mut &node.ns_mounts)
	}
	table.overrides.clear()
	for mut entry in table.mounts { retire_mqueue_view(mut entry, false) }
	table.mounts.clear()
	table.lock.release()
}

// The node a mount root stands for in the caller's namespace: the one it
// covers. Nil for anything that is not the root of a mount here.
fn covered_by(node &VFSNode) &VFSNode {
	if !node.mount_root {
		return unsafe { nil }
	}
	mut table := table_of(calling_process())
	table.lock.acquire()
	defer {
		table.lock.release()
	}
	for i := table.mounts.len - 1; i >= 0; i-- {
		entry := table.mounts[i]
		if !entry.detached && voidptr(entry.root) == voidptr(node) && voidptr(entry.covered) != voidptr(node) {
			return entry.covered
		}
	}
	return unsafe { nil }
}

fn is_calling_root(node &VFSNode) bool {
	root := calling_root()
	if voidptr(node) == voidptr(root) {
		return true
	}
	top := reduce_node_bounded(root, false, 0, false)
	return top != unsafe { nil } && voidptr(node) == voidptr(top)
}

// Where `..` leads from `node`. The root of the caller's tree is its own
// parent, and the root of a mount leads out through the node it covers.
fn logical_parent(node &VFSNode) &VFSNode {
	mut current := unsafe { node }
	for _ in 0 .. 64 {
		if is_calling_root(current) {
			return current
		}
		covered := covered_by(current)
		if covered == unsafe { nil } {
			break
		}
		current = covered
	}
	if is_calling_root(current) || current.parent == unsafe { nil } {
		return current
	}
	return current.parent
}

// The path of `node` as seen from `root`, or none when it cannot be reached
// from there at all.
pub fn path_from_root(node &VFSNode, root &VFSNode) ?string {
	top := reduce_node_bounded(root, false, 0, false)
	// The nodes, not their names: freeing a []string frees every string in
	// it, and these are the nodes' own names. Sized so that pushing does not
	// grow it, since a grown array leaves its old buffer behind here.
	mut components := []&VFSNode{cap: 32} @[freed]
	// A path deeper than that grows it; nothing slices it, so the outgrown
	// buffer is freed.
	components.flags |= .noslices
	defer {
		unsafe { components.free() }
	}
	mut current := unsafe { node }
	for _ in 0 .. 4096 {
		if current == unsafe { nil } {
			return none
		}
		if voidptr(current) == voidptr(root) || (top != unsafe { nil }
			&& voidptr(current) == voidptr(top)) {
			if components.len == 0 {
				return '/'
			}
			return join_path(components)
		}
		covered := covered_by(current)
		if covered != unsafe { nil } {
			current = covered
			continue
		}
		if current.parent == unsafe { nil } {
			return none
		}
		components << current
		current = current.parent
	}
	return none
}

// ── mount(2) ─────────────────────────────────────────────────────────────────

fn optional_user_string(pointer charptr, limit int) string {
	if pointer == unsafe { nil } {
		return ''
	}
	// Sized up front: a buffer that grows leaves each outgrown one behind.
	mut bytes := []u8{cap: limit} @[freed]
	defer {
		erase_mount_scratch(bytes.data, uint(bytes.len))
		unsafe { bytes.free() }
	}
	for i := 0; i < limit; i++ {
		mut c := u8(0)
		if !usercopy.copy_from_user(voidptr(&c), u64(pointer) + u64(i), 1) {
			break
		}
		if c == 0 {
			break
		}
		bytes << c
	}
	return bytes.bytestr()
}

pub fn syscall_mount(_ voidptr, src charptr, tgt charptr, fs_type charptr, mountflags u64, data voidptr) (u64, u64) {
	if !security.permitted(security.filesystem_mount) {
		return errno.err, errno.eperm
	}
	// A mount could put anything under a path the caller has unveiled.
	if !policy_may_change_mounts() {
		return errno.err, errno.get()
	}
	// Copy the names before resolving anything: the caller may change or unmap
	// its buffers afterwards, and a bad pointer must be an EFAULT rather than a
	// kernel dereference. The source is required, as the smoke test expects. The
	// type may be NULL, as it is for a remount, bind, move or propagation change.
	// The mount table keeps copies of what it shows in /proc/mounts.
	// Linux ignores the source of a remount or a propagation change, which
	// callers such as bubblewrap pass as NULL.
	source := if src == unsafe { nil } && mountflags & (ms_remount | ms_propagation) != 0 {
		''
	} else {
		usercopy.copy_cstring_from_user(u64(src), 4096) or { return errno.err, errno.get() }
	}
	defer { unsafe { source.free() } }
	target := usercopy.copy_cstring_from_user(u64(tgt), 4096) or { return errno.err, errno.get() }
	defer { unsafe { target.free() } }
	mut fstype := ''
	if fs_type != unsafe { nil } {
		fstype = usercopy.copy_cstring_from_user(u64(fs_type), 4096) or {
			return errno.err, errno.get()
		}
	}
	defer { unsafe { fstype.free() } }
	options := optional_user_string(charptr(data), 4096)
	defer { free_mount_options(options) }
	mut flags := mountflags
	// Old programs still put MS_MGC_VAL in the top half of the flags.
	if flags & 0xffff0000 == 0xc0ed0000 {
		flags &= 0xffff
	}
	directory := calling_directory()
	mount_request(directory, source, target, fstype, flags, options) or {
		return errno.err, errno.get()
	}
	return 0, 0
}

fn calling_directory() &VFSNode {
	directory := proc.current_directory_of(calling_process())
	if directory == unsafe { nil } {
		return vfs_root
	}
	return unsafe { &VFSNode(directory) }
}

fn mount_request(parent &VFSNode, source string, target string, fstype string, _flags u64, options string) ? {
	flags := (_flags & ~ms_wxallowed) | if mount_option_present(options, 'wxallowed') {
		ms_wxallowed
	} else { u64(0) }
	if !proc.is_initial_namespace(calling_process().ns.user) {
		user_namespace_mount_allowed(fstype, flags, options)?
	}
	if flags & ms_remount != 0 {
		return remount(parent, target, flags, options)
	}
	if flags & ms_bind != 0 {
		return bind_mount(parent, source, target, flags)
	}
	if flags & ms_propagation != 0 {
		// Propagation types are accepted but not modelled: see the top of this
		// file for the one arrangement every namespace has. Data options do not
		// supply flags for this request.
		return validate_mount_propagation(parent, target, _flags & ~ms_wxallowed)
	}
	if flags & ms_move != 0 {
		return move_mount(parent, source, target)
	}
	return new_mount(parent, source, target, fstype, flags, options)
}

fn validate_mount_propagation(parent &VFSNode, target string, flags u64) ? {
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	node := get_node_and_mount(parent, target, true, identity)?
	entry := namespace_mount(lib.mount_context_top(identity))
	type_flags := flags & ~(ms_rec | ms_silent)
	// A retained path may name a detached tree. Propagation requires a mounted
	// root; ordinary directories and files cannot stand in for that root.
	if entry == unsafe { nil } || entry.detached || voidptr(entry.root) != voidptr(node)
		|| type_flags & ~ms_propagation != 0 || type_flags == 0
		|| type_flags & (type_flags - 1) != 0 {
		errno.set(errno.einval)
		return none
	}
}

// Kernel callers: mount a new filesystem instance with default options.
pub fn mount(parent &VFSNode, source string, target string, filesystem string) ? {
	return new_mount(parent, source, target, filesystem, 0, '')
}

// The registered filesystem behind a Linux filesystem type name.
fn filesystem_kind(fstype string) string {
	return match fstype {
		'proc' { 'procfs' }
		'shm', 'ramfs' { 'tmpfs' }
		else { fstype }
	}
}

// The name mountinfo shows for a filesystem type.
fn display_fstype(fstype string) string {
	return match fstype {
		'procfs' { 'proc' }
		else { fstype }
	}
}

const pseudo_filesystems = ['tmpfs', 'procfs', 'sysfs', 'devtmpfs', 'cgroup2', 'overlay', 'mqueue']

fn new_mount(parent &VFSNode, source string, target string, fstype string, flags u64, options string) ? {
	kind := filesystem_kind(fstype)
	if kind == 'devpts' {
		return mount_devpts(parent, target, flags, options)
	}
	mut block_token := -1
	mut block_committed := false
	defer { security.finish_block_mount(block_token, block_committed) }
	if (kind == 'btrfs' && btrfs_mount == unsafe { nil })
		|| (kind !in filesystems && kind !in ['overlay', 'ext2', 'ext4', 'mqueue', 'btrfs']) {
		errno.set(errno.enodev)
		return none
	}

	vfs_lock.acquire()
	mut resolving := true
	defer { if resolving { vfs_lock.release() } }
	mut source_node := &VFSNode(unsafe { nil })
	// Probe the registered template without instantiating or boxing it. Only
	// opt-in backends interpret source as a specifier rather than a VFS path.
	mut raw_specifier := false
	if kind in filesystems {
		template := unsafe { filesystems[kind] }
		raw_specifier = template != unsafe { nil } && template is MountSpecifier
	}
	if source.len != 0 && kind !in pseudo_filesystems && !raw_specifier {
		_, source_node, _ = walk_path(parent, source, 0, true)
		if voidptr(source_node) == unsafe { nil } {
			errno.set(errno.enoent)
			return none
		}
		source_node = reduce_node(source_node, true)
		if source_node == unsafe { nil } { return none }
		if volume_mount_node(source_node) { errno.set(errno.ebusy); return none }
		if stat.isdir(source_node.resource.stat.mode) {
			errno.set(errno.enotblk)
			return none
		}
	}
	if kind in ['ext2', 'ext4', 'btrfs'] && (source_node == unsafe { nil }
		|| !stat.isblk(source_node.resource.stat.mode)) {
		errno.set(errno.enotblk)
		return none
	}

	target_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	if !starting_mount(parent, target_mount) { return none }
	parent_of_tgt_node, mut target_node, final_component := walk_path_on_mount(parent, target, 0, true, target_mount)
	if target_node == unsafe { nil } {
		errno.set(errno.enoent)
		return none
	}
	// The mount point is reached through normal path resolution, so a final
	// symlink is followed too. runc mounts onto /proc/self/fd/<n>, a magic link
	// to the real directory it opened, to avoid a TOCTOU on the path.
	target_node = reduce_node_on_mount(target_node, true, 0, true, target_mount)
	if target_node == unsafe { nil } {
		errno.set(errno.enoent)
		return none
	}
	mut table := table_of(calling_process())
	require_mount_destination(mut table, target_mount, voidptr(target_node) == voidptr(vfs_root))?
	if volume_mount_node(target_node) { errno.set(errno.ebusy); return none }
	vfs_lock.release()
	resolving = false
	mounting_root := voidptr(target_node) == voidptr(vfs_root)
	if !mounting_root && !stat.isdir(target_node.resource.stat.mode) {
		errno.set(errno.enotdir)
		return none
	}

	// A filesystem that makes a new root names it with this copy; one that
	// hands back a root it already has keeps nothing of it.
	basename := final_component.clone()
	mut mount_node := &VFSNode(unsafe { nil })
	mut mount_flags := flags
	if kind == 'mqueue' {
		if mqueue_mount == unsafe { nil } {
			unsafe { basename.free() }
			errno.set(errno.enodev)
			return none
		}
		mount_node = mqueue_mount() or {
			unsafe { basename.free() }
			return none
		}
		mount_flags |= ms_noexec | ms_nodev
	} else if kind == 'cgroup2' {
		mount_node = cgroup_mount_root(parent_of_tgt_node, basename) or {
			unsafe { basename.free() }
			return none
		}
	} else if kind == 'overlay' {
		mount_node = overlay_mount(parent, parent_of_tgt_node, basename, options) or {
			unsafe { basename.free() }
			return none
		}
		// With no upper layer there is nowhere for a change to go.
		if mount_node.read_only {
			mount_flags |= ms_rdonly
		}
	} else if kind == 'btrfs' {
		block_token = begin_block_device_mount(source_node) or {
			unsafe { basename.free() }
			return none
		}
		mount_node = btrfs_mount(parent_of_tgt_node, basename, source_node, options) or {
			unsafe { basename.free() }
			return none
		}
		mount_flags |= ms_rdonly | ms_nodev | ms_nosuid
	} else if kind == 'procfs' {
		// ProcFS is stateless and owns persistent cached roots. Select on its
		// registered template, so denial creates no unused instance or box.
		mut template := unsafe { filesystems[kind] }
		if mut template is ProcFS {
			mount_node = template.mount_checked(parent_of_tgt_node, basename, target_node) or {
				unsafe { basename.free() }
				return none
			}
		} else {
			errno.set(errno.enodev)
			unsafe { basename.free() }
			return none
		}
	} else {
		// Reserve on the actual template before instantiate reads backing
		// metadata or allocates an instance. EXT2 clones this exact device.
		mut template := if kind in ['ext2', 'ext4'] { block_filesystem(kind, source_node) } else { unsafe { filesystems[kind] } }
		if kind in ['ext2', 'ext4'] {
			block_token = begin_block_device_mount(source_node) or {
				unsafe { basename.free() }
				return none
			}
			if template == unsafe { nil } {
				template = probe_block_filesystem(kind, source_node) or {
					unsafe { basename.free() }
					return none
				}
			}
		}
		if template == unsafe { nil } {
			errno.set(errno.einval)
			unsafe { basename.free() }
			return none
		}
		if kind in ['ext2', 'ext4'] {
			// The registered template retains its cache even if constructing
			// the root below fails. Keep its backing extent protected too:
			// raw writes or reconfiguration would otherwise stale that cache.
			block_committed = true
		}
		if kind !in ['ext2', 'ext4'] {
			block_token = begin_filesystem_block_mount(mut template) or {
				unsafe { basename.free() }
				return none
			}
		}
		mut f_sys := unsafe { template.instantiate() }
		if f_sys == unsafe { nil } {
			unsafe { basename.free() }
			return none
		}
		if raw_specifier {
			mount_node = mount_filesystem_specifier(mut f_sys, parent_of_tgt_node, basename,
				source, flags, options) or {
				unsafe { basename.free() }
				return none
			}
		} else {
			mount_node = f_sys.mount(parent_of_tgt_node, basename, source_node) or {
				unsafe { basename.free() }
				return none
			}
		}
	}
	if mount_node.read_only { mount_flags |= ms_rdonly }
	if mount_node.name.str != basename.str {
		unsafe { basename.free() }
	}
	if mount_node.children != unsafe { nil } && '.' !in mount_node.children {
		mount_node.create_dotentries(parent_of_tgt_node)
	}
	if kind == 'tmpfs' {
		// As on Linux, a new tmpfs belongs to whoever mounted it: a sandbox
		// mounting one in its own user namespace has to populate it.
		mounter := calling_process()
		if mounter != unsafe { nil } && mount_node.resource != unsafe { nil } {
			mount_node.resource.stat.uid = mounter.fsuid
			mount_node.resource.stat.gid = mounter.fsgid
		}
		apply_tmpfs_options(mut mount_node, options)
		// In a child user namespace uid= and gid= could only name the mapped id
		// (owner_options_mapped), which stands for the mounter's own.
		if mounter != unsafe { nil } && mount_node.resource != unsafe { nil }
			&& !proc.is_initial_namespace(mounter.ns.user) {
			mount_node.resource.stat.uid = mounter.fsuid
			mount_node.resource.stat.gid = mounter.fsgid
		}
		// Snapshot after translating ownership, before publishing the mount.
		capture_tmpfs_mount_options(mount_node)
	}

	shown := if fstype == kind { display_fstype(kind) } else { fstype }
	shown_source := if source.len > 0 { source } else { shown }
	if kind == 'mqueue' {
		defer { drop_mqueue_view(mut mount_node) }
		vfs_lock.acquire()
		defer { vfs_lock.release() }
		require_mount_destination(mut table, target_mount, mounting_root)?
		require_linked(target_node)?
		publish_mount_attachment(mut table, mut target_node, mount_node, shown_source, kind,
			mount_flags, options, target_mount, unsafe { nil })?
	} else {
		attach_mount(mut table, mut target_node, mount_node)
		record_mount(mut table, target_node, mount_node, shown_source,
			shown, mount_flags, options, target_mount)
	}
	block_committed = true

	if source.len > 0 {
		C.kprintf(c'vfs: Mounted `%.*s` to `%.*s` with filesystem `%.*s`\n', i32(source.len),
			source.str, i32(target.len), target.str, i32(fstype.len), fstype.str)
	} else {
		C.kprintf(c'vfs: Mounted %.*s to `%.*s`\n', i32(fstype.len), fstype.str, i32(target.len),
			target.str)
	}
}

// tmpfs takes mode=, uid= and gid= for its root directory. Sizes are accepted
// and not enforced: tmpfs here grows until memory runs out.
fn apply_tmpfs_options(mut root VFSNode, options string) {
	if root.resource == unsafe { nil } {
		return
	}
	mut res := root.resource
	// Each option and value is a view into `options`: split() and slicing
	// copy, and nothing freed the copies.
	mut start := 0
	for start <= options.len {
		mut end := start
		for end < options.len && options[end] != `,` {
			end++
		}
		option := unsafe { tos(options.str + start, end - start) }
		start = end + 1
		if option.starts_with('mode=') {
			mut mode := u32(0)
			for i in 5 .. option.len {
				digit := option[i]
				if digit < `0` || digit > `7` {
					break
				}
				mode = mode * 8 + u32(digit - `0`)
			}
			res.stat.mode = (res.stat.mode & stat.ifmt) | (mode & 0o7777)
		} else if option.starts_with('uid=') {
			value := unsafe { tos(option.str + 4, option.len - 4) }
			res.stat.uid = value.u32()
		} else if option.starts_with('gid=') {
			value := unsafe { tos(option.str + 4, option.len - 4) }
			res.stat.gid = value.u32()
		}
	}
}

// devpts: there is one pseudo terminal namespace, /dev/pts, and a devpts mount
// elsewhere shows that directory again.
fn mount_devpts(parent &VFSNode, target string, flags u64, options string) ? {
	if devtmpfs_root == unsafe { nil } {
		errno.set(errno.enodev)
		return none
	}
	vfs_lock.acquire()
	mut resolving := true
	defer { if resolving { vfs_lock.release() } }
	target_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	if !starting_mount(parent, target_mount) { return none }
	_, mut target_node, _ := walk_path_on_mount(parent, target, 0, true, target_mount)
	if target_node == unsafe { nil } {
		errno.set(errno.enoent)
		return none
	}
	target_node = reduce_node_on_mount(target_node, true, 0, true, target_mount)
	if target_node == unsafe { nil } {
		errno.set(errno.enoent)
		return none
	}
	if !stat.isdir(target_node.resource.stat.mode) {
		errno.set(errno.enotdir)
		return none
	}
	mut table := table_of(calling_process())
	require_mount_destination(mut table, target_mount, false)?
	vfs_lock.release()
	resolving = false
	// Preparing the shared backend can call internal_create, which takes the
	// VFS lock itself. Invalid destinations must not prepare that directory.
	mut pts := &VFSNode(unsafe { nil })
	if 'pts' in devtmpfs_root.children {
		pts = unsafe { devtmpfs_root.children['pts'] }
	} else {
		pts = internal_create(devtmpfs_root, 'pts', stat.ifdir | 0o755)?
	}
	if voidptr(target_node) != voidptr(pts) {
		attach_mount(mut table, mut target_node, pts)
	}
	record_mount(mut table, target_node, pts, 'devpts', 'devpts', flags, options, target_mount)
}

// mount --bind: make `target` lead to what `source` names. Everything mounted
// below the source is part of what it names, so every bind here behaves as a
// recursive one.
fn bind_mount(parent &VFSNode, source string, target string, flags u64) ? {
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	source_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	source_node := get_node_and_mount(parent, source, true, source_mount)?
	mut table := table_of(calling_process())
	source_entry := attached_namespace_mount(mut table, lib.mount_context_top(source_mount))
	if source_entry == unsafe { nil } {
		errno.set(errno.einval)
		return none
	}
	// A bind keeps the restrictions locked on its source (Linux clone_mnt
	// copies MNT_LOCK_*), so a copy cannot be remounted writable.
	target_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	if !starting_mount(parent, target_mount) { return none }
	_, mut target_node, _ := walk_path_on_mount(parent, target, 0, true, target_mount)
	if target_node == unsafe { nil } {
		errno.set(errno.enoent)
		return none
	}
	target_node = reduce_node_on_mount(target_node, true, 0, true, target_mount)
	if target_node == unsafe { nil } {
		errno.set(errno.enoent)
		return none
	}
	require_mount_destination(mut table, target_mount, false)?
	if volume_mount_node(source_node) || volume_mount_node(target_node) { errno.set(errno.ebusy); return none }
	if stat.isdir(source_node.resource.stat.mode) != stat.isdir(target_node.resource.stat.mode) {
		errno.set(if stat.isdir(target_node.resource.stat.mode) {
			errno.enotdir
		} else {
			errno.eisdir
		})
		return none
	}
	if is_mqueue_inode(source_node) {
		origin := path_from_root(source_node, vfs_root) or { pathname(source_node) }
		defer { unsafe { origin.free() } }
		return publish_mount_attachment(mut table, mut target_node, source_node, origin, 'mqueue',
			mount_flags(source_mount) | flags, 'bind', target_mount, source_entry)
	}
	origin := path_from_root(source_node, vfs_root) or { pathname(source_node) }
	defer { unsafe { origin.free() } }
	return publish_mount_attachment(mut table, mut target_node, source_node, origin, source_entry.fstype,
		mount_flags(source_mount) | flags, 'bind', target_mount, source_entry)
}

fn is_beneath(node &VFSNode, ancestor &VFSNode) bool {
	mut current := unsafe { node }
	for _ in 0 .. 4096 {
		if current == unsafe { nil } {
			return false
		}
		if voidptr(current) == voidptr(ancestor) {
			return true
		}
		current = current.parent
	}
	return false
}

// Physical inode ancestry is insufficient for bind aliases: the same inode
// can be reached through an attachment outside the requested root. Follow
// current namespace parents rather than a descriptor's saved cursor prefix.
fn mount_path_beneath(mut table MountTable, node &VFSNode, entry &Mount,
	root &VFSNode, root_entry &Mount) bool {
	table.lock.acquire()
	defer { table.lock.release() }
	return mount_path_beneath_locked(table, node, entry, root, root_entry)
}

fn mount_path_beneath_locked(table &MountTable, node &VFSNode, entry &Mount,
	root &VFSNode, root_entry &Mount) bool {
	mut current_node := unsafe { node }
	mut current_entry := unsafe { entry }
	for _ in 0 .. 64 {
		if current_entry == unsafe { nil } { return false }
		if current_entry.id == root_entry.id { return is_beneath(current_node, root) }
		current_entry.lock.acquire()
		current_node = current_entry.covered
		identity := lib.mount_context_top(&current_entry.parent)
		current_entry.lock.release()
		current_entry = mount_by_route_locked(table, identity, false)
	}
	return false
}

// Whether the caller's namespace has made the mount `node` lies in read-only.
// The nearest mount root above the node decides. A bind mount shares its
// nodes with the tree it was made from, so the same directory can be
// read-only in a container, after runc remounts its rootfs with MS_RDONLY,
// and writable for the daemon outside.
fn in_read_only_mount(node &VFSNode) bool {
	mut table := table_of(calling_process())
	if table == unsafe { nil } {
		return false
	}
	table.lock.acquire()
	defer {
		table.lock.release()
	}
	mut current := unsafe { node }
	for _ in 0 .. 4096 {
		if current == unsafe { nil } {
			return false
		}
		for i := table.mounts.len - 1; i >= 0; i-- {
			if !table.mounts[i].detached && voidptr(table.mounts[i].root) == voidptr(current) {
				return table.mounts[i].flags & ms_rdonly != 0
			}
		}
		current = current.parent
	}
	return false
}

// Mount objects remain permanent. Copy their parent identity under the entry
// lock, then release it before namespace lookup takes the table lock.
fn mount_parent_in_namespace(mut table MountTable, _entry &Mount) (&Mount, bool) {
	mut entry := unsafe { _entry }
	entry.lock.acquire()
	identity := lib.mount_context_top(&entry.parent)
	entry.lock.release()
	if identity == unsafe { nil } { return unsafe { nil }, true }
	parent := attached_namespace_mount(mut table, identity)
	return parent, parent != unsafe { nil }
}

// Predict the two changed parent links before publishing a pivot. Every other
// mount keeps its current namespace parent, including descendants of either
// root. This checks cycles and cursor capacity without modifying any entry.
fn pivot_parent(mut table MountTable, _entry &Mount, old_entry &Mount,
	new_entry &Mount, put_entry &Mount) (&Mount, bool) {
	if _entry.id == old_entry.id { return put_entry, true }
	mut entry := unsafe { if _entry.id == new_entry.id { old_entry } else { _entry } }
	return mount_parent_in_namespace(mut table, entry)
}

fn pivot_context(mut table MountTable, _entry &Mount, old_entry &Mount,
	new_entry &Mount, put_entry &Mount, context &lib.MountContext) bool {
	mut reversed := [64]lib.MountStep{}
	mut depth := 0
	mut entry := unsafe { _entry }
	for entry != unsafe { nil } {
		if depth == 64 { errno.set(errno.eloop); return false }
		entry.lock.acquire()
		epoch := entry.move_epoch + if entry.id == old_entry.id || entry.id == new_entry.id { u64(1) } else { u64(0) }
		entry.lock.release()
		reversed[depth] = lib.MountStep{identity: voidptr(entry), move_epoch: epoch}
		depth++
		next, valid := pivot_parent(mut table, entry, old_entry, new_entry, put_entry)
		if !valid { errno.set(errno.einval); return false }
		entry = next
	}
	if context != unsafe { nil } {
		lib.copy_mount_context(context, unsafe { nil })
		unsafe {
			for i in 0 .. depth { context.steps[i] = reversed[depth - i - 1] }
			context.depth = depth
		}
	}
	return true
}

fn prepare_pivot(mut table MountTable, old_entry &Mount, new_entry &Mount,
	put_entry &Mount, new_context &lib.MountContext, put_context &lib.MountContext) bool {
	table.lock.acquire()
	count := table.mounts.len
	table.lock.release()
	for i in 0 .. count {
		table.lock.acquire()
		if i >= table.mounts.len { table.lock.release(); errno.set(errno.enoent); return false }
		entry := table.mounts[i]
		detached := entry.detached
		table.lock.release()
		if !detached && !pivot_context(mut table, entry, old_entry, new_entry, put_entry, unsafe { nil }) { return false }
	}
	return pivot_context(mut table, new_entry, old_entry, new_entry, put_entry, new_context)
		&& pivot_context(mut table, put_entry, old_entry, new_entry, put_entry, put_context)
}

// The caller holds the entry lock and releases the returned pin after
// publishing the new route. Detached entries still own their current vnode.
fn replace_mount_covered_locked(mut entry Mount, covered &VFSNode) voidptr {
	if voidptr(entry.covered) == voidptr(covered) { return unsafe { nil } }
	drop := if entry.covered_ref { voidptr(entry.covered) } else { unsafe { nil } }
	entry.covered_ref = !covered.mount_covered && !covered.mount_root
	if entry.covered_ref { retain_handle_node(voidptr(covered)) }
	entry.covered = unsafe { covered }
	return drop
}

fn publish_pivot(mut table MountTable, _old_entry &Mount, _new_entry &Mount,
	put_old &VFSNode, new_context &lib.MountContext, put_context &lib.MountContext) {
	mut old_entry := unsafe { _old_entry }
	mut new_entry := unsafe { _new_entry }
	mut old_covered := old_entry.covered
	mut new_covered := new_entry.covered
	self_root := voidptr(old_covered) == voidptr(old_entry.root)
	if !self_root { detach_mount(mut table, mut old_covered) }
	if voidptr(new_covered) != voidptr(new_entry.root) { detach_mount(mut table, mut new_covered) }
	mut destination := unsafe { put_old }
	attach_mount(mut table, mut destination, old_entry.root)
	// A namespace root represented by a self mount has no containing redirect.
	// Its processes and root hint select the new root, while held old-root fds
	// continue to name the original inode rather than following a redirect.
	if !self_root { attach_mount(mut table, mut old_covered, new_entry.root) }
	new_entry.lock.acquire()
	drop_new := replace_mount_covered_locked(mut new_entry, if self_root { new_entry.root } else { old_covered })
	lib.copy_mount_context(&new_entry.parent, new_context)
	new_entry.parent.depth--
	new_entry.move_epoch++
	new_entry.lock.release()
	old_entry.lock.acquire()
	drop_old := replace_mount_covered_locked(mut old_entry, destination)
	lib.copy_mount_context(&old_entry.parent, put_context)
	old_entry.move_epoch++
	old_entry.lock.release()
	if drop_new != unsafe { nil } { release_handle_node(drop_new) }
	if drop_old != unsafe { nil } { release_handle_node(drop_old) }
}

// Called with table.lock held. Detached records remain permanent, so a child
// can still follow its parent after an earlier teardown step detached it.
// This is ancestry for removal, never admission to a detached attachment.
fn mount_descends_locked(table &MountTable, _entry &Mount, ancestor &Mount) bool {
	mut entry := unsafe { _entry }
	for _ in 0 .. 64 {
		if entry.id == ancestor.id { return true }
		entry.lock.acquire()
		identity := lib.mount_context_top(&entry.parent)
		entry.lock.release()
		entry = mount_by_route_locked(table, identity, true)
		if entry == unsafe { nil } { return false }
	}
	return false
}

fn mount_by_route_locked(table &MountTable, identity voidptr, include_detached bool) &Mount {
	if identity == unsafe { nil } { return unsafe { nil } }
	id := unsafe { &Mount(identity) }.id
	mut low := 0
	mut high := table.mounts.len
	for low < high {
		mid := low + (high - low) / 2
		candidate := table.mounts[mid]
		if candidate.id == id {
			return if include_detached || !candidate.detached { candidate } else { unsafe { nil } }
		}
		if candidate.id < id { low = mid + 1 } else { high = mid }
	}
	return unsafe { nil }
}

// Called under vfs_lock before changing either attachment. Saved cwd/fd routes
// can predate reparenting, so follow current namespace parents by stable id.
fn validate_mount_move(mut table MountTable, entry &Mount, target_mount &lib.MountContext) ? {
	mut ancestor := attached_namespace_mount(mut table, lib.mount_context_top(target_mount))
	if ancestor == unsafe { nil } {
		errno.set(mount_destination_error(mut table, lib.mount_context_top(target_mount)))
		return none
	}
	mut destination_depth := 0
	// Reserve one of the cursor's 64 steps for the mount being moved.
	for _ in 0 .. 63 {
		if ancestor == unsafe { nil } { break }
		if ancestor.id == entry.id { errno.set(errno.eloop); return none }
		destination_depth++
		next, valid := mount_parent_in_namespace(mut table, ancestor)
		if !valid { errno.set(errno.einval); return none }
		ancestor = next
	}
	if ancestor != unsafe { nil } { errno.set(errno.eloop); return none }

	// Moving a shallow root also moves its existing descendants. A destination
	// that fits on its own must not make any of those mounts unreachable.
	table.lock.acquire()
	count := table.mounts.len
	table.lock.release()
	for i in 0 .. count {
		table.lock.acquire()
		if i >= table.mounts.len {
			table.lock.release()
			errno.set(errno.enoent)
			return none
		}
		candidate := table.mounts[i]
		detached := candidate.detached
		table.lock.release()
		if detached { continue }
		mut current := candidate
		mut depth := 1
		for _ in 0 .. 64 {
			if current == unsafe { nil } { break }
			if current.id == entry.id {
				if destination_depth + depth > 64 { errno.set(errno.eloop); return none }
				break
			}
			depth++
			next, valid := mount_parent_in_namespace(mut table, current)
			if !valid { errno.set(errno.einval); return none }
			current = next
		}
	}
}

fn move_mount(parent &VFSNode, source string, target string) ? {
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	source_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	source_root := get_node_and_mount(parent, source, true, source_mount)?
	mut table := table_of(calling_process())
	entry := attached_namespace_mount(mut table, lib.mount_context_top(source_mount))
	if entry == unsafe { nil } || entry.detached || voidptr(entry.root) != voidptr(source_root) || entry.locked {
		errno.set(errno.einval)
		return none
	}
	target_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	if !starting_mount(parent, target_mount) { return none }
	_, mut target_node, _ := walk_path_on_mount(parent, target, 0, true, target_mount)
	if target_node == unsafe { nil } {
		errno.set(errno.enoent)
		return none
	}
	target_node = reduce_node_on_mount(target_node, true, 0, true, target_mount)
	if target_node == unsafe { nil } {
		return none
	}
	return move_attached_mount_locked(mut table, entry, mut target_node, target_mount)
}

// The VFS lock protects the resolved target through validation and publication.
fn move_attached_mount_locked(mut table MountTable, _entry &Mount, mut target_node VFSNode,
	target_mount &lib.MountContext) ? {
	mut entry := unsafe { _entry }
	if stat.isdir(entry.root.resource.stat.mode) != stat.isdir(target_node.resource.stat.mode) {
		errno.set(errno.einval)
		return none
	}
	if volume_mount_node(target_node) { errno.set(errno.ebusy); return none }
	validate_mount_move(mut table, entry, target_mount)?
	table.lock.acquire()
	defer { table.lock.release() }
	if table.released { errno.set(errno.enoent); return none }
	mut old_covered := entry.covered
	if voidptr(old_covered) != voidptr(entry.root) {
		detach_mount_locked(mut table, mut old_covered)
	}
	attach_mount_locked(mut table, mut target_node, entry.root)
	entry.lock.acquire()
	if is_mqueue_inode(target_node) { target_node.mount_covered = true }
	drop := replace_mount_covered_locked(mut entry, target_node)
	lib.copy_mount_context(&entry.parent, target_mount)
	entry.move_epoch++
	entry.lock.release()
	if drop != unsafe { nil } { release_handle_node(drop) }
}

fn remount(parent &VFSNode, target string, flags u64, options string) ? {
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	node := get_node_and_mount(parent, target, true, identity)?
	mut table := table_of(calling_process())
	mut entry := attached_namespace_mount(mut table, lib.mount_context_top(identity))
	if entry == unsafe { nil } || voidptr(entry.root) != voidptr(node) {
		errno.set(errno.einval)
		return none
	}
	if node.read_only && flags & ms_rdonly == 0 {
		errno.set(errno.erofs)
		return none
	}
	entry.lock.acquire()
	defer { entry.lock.release() }
	if entry.locked_flags & ~flags != 0 {
		errno.set(errno.eperm)
		return none
	}
	if flags & ms_rdonly != 0 && entry.flags & ms_rdonly == 0 && entry.writers != 0 {
		errno.set(errno.ebusy)
		return none
	}
	entry.flags = flags & ms_per_mount
	if flags & ms_bind == 0 && options.len > 0 && options != entry.options {
		// The old options may be another namespace's too, so they stay.
		entry.options = public_mount_options(entry.root, options).clone()
	}
}

// ── umount2(2) ───────────────────────────────────────────────────────────────

pub fn syscall_umount(_ voidptr, tgt charptr, flags u64) (u64, u64) {
	if !security.permitted(security.filesystem_unmount) {
		return errno.err, errno.eperm
	}
	// A mount could put anything under a path the caller has unveiled.
	if !policy_may_change_mounts() {
		return errno.err, errno.get()
	}
	target := usercopy.copy_cstring_from_user(u64(tgt), 4096) or { return errno.err, errno.get() }
	defer { unsafe { target.free() } }
	if flags & ~u64(0xf) != 0 {
		return errno.err, errno.einval
	}
	if flags & mnt_expire != 0 && flags & (mnt_force | mnt_detach) != 0 {
		return errno.err, errno.einval
	}
	// Force needs backend cancellation; expiry needs access tracking and a
	// two-call protocol. Neither may silently detach an ordinary mount.
	if flags & (mnt_force | mnt_expire) != 0 {
		return errno.err, errno.enotsup
	}
	unmount(calling_directory(), target, flags) or { return errno.err, errno.get() }
	return 0, 0
}

fn unmount(parent &VFSNode, target string, flags u64) ? {
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	node := get_node_and_mount(parent, target, flags & umount_nofollow == 0, identity)?
	mut table := table_of(calling_process())
	mut entry := attached_namespace_mount(mut table, lib.mount_context_top(identity))
	if entry == unsafe { nil } || voidptr(entry.root) != voidptr(node) || entry.locked {
		errno.set(errno.einval)
		return none
	}
	// A lazy unmount removes the current attachment subtree. Inode ancestry
	// crosses bind aliases and cannot tell a pivoted new root from the old one.
	if flags & mnt_detach != 0 {
		table.lock.acquire()
		count := table.mounts.len
		table.lock.release()
		for i in 0 .. count {
			table.lock.acquire()
			if i >= table.mounts.len { table.lock.release(); break }
			mut candidate := table.mounts[i]
			remove := !candidate.detached && mount_descends_locked(table, candidate, entry)
			if remove { candidate.detached = true }
			// A locked mount goes with the tree but stays on what it covers (Linux
			// disconnect_mount keeps MNT_LOCKED children connected): a walk from a
			// descriptor held in the detached tree must not find what it hid.
			uncover := remove && !(candidate.locked && candidate.id != entry.id)
			if uncover && voidptr(candidate.covered) != voidptr(candidate.root) {
				mut covered := candidate.covered
				detach_mount_locked(mut table, mut covered)
			}
			table.lock.release()
			// A locked file redirect stays attached inside the detached tree.
			// Its table keeps the queue reference until it drops that redirect.
			if uncover || (remove && is_mqueue_directory(candidate.root)) {
				retire_mqueue_view(mut candidate, false)
			}
		}
		return
	}
	// Ordinary unmount must leave an attached subtree intact. Follow current
	// namespace attachment identities: bind aliases can share inodes, and moves
	// can change the parent without changing either mount's root directory.
	table.lock.acquire()
	for candidate in table.mounts {
		if !candidate.detached && candidate.id != entry.id
			&& mount_descends_locked(table, candidate, entry) {
			table.lock.release()
			errno.set(errno.ebusy)
			return none
		}
	}
	table.lock.release()
	begin_mount_unmount(mut entry)?
	mut completed := false
	defer { if !completed { cancel_mount_unmount(mut entry) } }
	if unmount_paths_in_use(entry) {
		errno.set(errno.ebusy)
		return none
	}
	mut filesystem := entry.root.filesystem
	if filesystem != unsafe { nil } { check_filesystem_unmount(mut filesystem)? }
	table.lock.acquire()
	if voidptr(entry.covered) != voidptr(entry.root) {
		mut covered := entry.covered
		detach_mount_locked(mut table, mut covered)
	}
	entry.detached = true
	table.lock.release()
	retire_mqueue_view(mut entry, true)
	completed = true
}

// ── chroot(2) and pivot_root(2) ──────────────────────────────────────────────

pub fn syscall_chroot(_ voidptr, _path charptr) (u64, u64) {
	if !proc.current_has_capability(proc.cap_sys_chroot) {
		return errno.err, errno.eperm
	}
	path := user_path(_path) or { return errno.err, errno.get() }
	defer {
		unsafe { path.free() }
	}
	if path.len == 0 {
		return errno.err, errno.enoent
	}
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	node := get_node_and_mount(calling_directory(), path, true, identity) or { return errno.err, errno.get() }
	if !stat.isdir(node.resource.stat.mode) {
		return errno.err, errno.enotdir
	}
	check_access(node, access_exec, true) or { return errno.err, errno.get() }
	mut process := calling_process()
	proc.set_root_fs(mut process, voidptr(node), identity)
	return 0, 0
}

// A bind alias can share the root inode while naming another attachment.
// Root/cwd updates must match the mount identity as well as the node. Only
// the original namespace root can have the boot-time empty saved context.
fn pivot_matches_path(node voidptr, context &lib.MountContext, old_root &VFSNode,
	old_top &VFSNode, old_entry &Mount, bootstrap_root bool) bool {
	if node != voidptr(old_root) && node != voidptr(old_top) { return false }
	identity := lib.mount_context_top(context)
	return if identity == unsafe { nil } { bootstrap_root }
		else { unsafe { &Mount(identity) }.id == old_entry.id }
}

pub fn syscall_pivot_root(_ voidptr, _new_root charptr, _put_old charptr) (u64, u64) {
	if !security.permitted(security.filesystem_mount) {
		return errno.err, errno.eperm
	}
	// A mount could put anything under a path the caller has unveiled.
	if !policy_may_change_mounts() {
		return errno.err, errno.get()
	}
	new_path := user_path(_new_root) or { return errno.err, errno.get() }
	defer {
		unsafe { new_path.free() }
	}
	old_path := user_path(_put_old) or { return errno.err, errno.get() }
	defer {
		unsafe { old_path.free() }
	}
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	directory := calling_directory()
	new_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	mut new_root := get_node_and_mount(directory, new_path, true, new_mount) or { return errno.err, errno.get() }
	put_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	mut put_old := get_node_and_mount(directory, old_path, true, put_mount) or { return errno.err, errno.get() }
	if !stat.isdir(new_root.resource.stat.mode) || !stat.isdir(put_old.resource.stat.mode) {
		return errno.err, errno.enotdir
	}

	mut process := calling_process()
	old_mount := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	old_directory := proc.snapshot_root_directory(process, old_mount)
	old_root := if old_directory == unsafe { nil } { vfs_root } else { unsafe { &VFSNode(old_directory) } }
	if old_mount.depth == 0 && !native_context(old_root, old_mount) { return errno.err, errno.get() }
	old_top := reduce_node_on_mount(old_root, false, 0, true, old_mount)
	if old_top == unsafe { nil } { return errno.err, errno.get() }
	bootstrap_root := old_mount.depth == 1
	mut table := table_of(process)
	require_mount_destination(mut table, put_mount, false) or { return errno.err, errno.get() }
	old_entry := attached_namespace_mount(mut table, lib.mount_context_top(old_mount))
	new_entry := attached_namespace_mount(mut table, lib.mount_context_top(new_mount))
	put_entry := attached_namespace_mount(mut table, lib.mount_context_top(put_mount))
	if old_entry == unsafe { nil } || new_entry == unsafe { nil } || put_entry == unsafe { nil } {
		return errno.err, errno.einval
	}
	if new_entry.id == old_entry.id || put_entry.id == old_entry.id {
		return errno.err, errno.ebusy
	}
	// A locked mount cannot become the root: that would move it away from
	// what it covers (Linux refuses an MNT_LOCKED new_root).
	if new_entry.locked {
		return errno.err, errno.einval
	}
	if voidptr(old_entry.root) != voidptr(old_top) || voidptr(new_entry.root) != voidptr(new_root)
		|| !mount_path_beneath(mut table, put_old, put_entry, new_root, new_entry)
		|| !mount_path_beneath(mut table, new_root, new_entry, old_top, old_entry) {
		return errno.err, errno.einval
	}

	if !prepare_pivot(mut table, old_entry, new_entry, put_entry, new_mount, put_mount) {
		return errno.err, errno.get()
	}
	publish_pivot(mut table, old_entry, new_entry, put_old, new_mount, put_mount)
	// The lock moves with the root, as on Linux: the new root now covers what
	// the old one did, and the old root may be detached. This is how a
	// sandbox drops the tree it was given.
	if old_entry.locked {
		mut new_locked := unsafe { new_entry }
		new_locked.locked = true
		mut old_locked := unsafe { old_entry }
		old_locked.locked = false
	}

	table.lock.acquire()
	table.root_hint = new_root
	table.root_hint_mount = unsafe { *new_mount }
	table.lock.release()

	// Keep a complete pass under the table lock so a fork cannot inherit an
	// old root into an already-visited PID. A busy thread list ends a partial
	// pass: pin its process, wait outside the table lock, then restart. Updates
	// already made are idempotent because their mount identity has changed.
	ns := proc.mount_namespace_of(process)
	for {
		mut busy := &proc.Process(unsafe { nil })
		proc.lock_table()
		for pid := 1; pid < proc.max_pid; pid++ {
			mut other := proc.process_at(pid)
			if other == unsafe { nil } { continue }
			if voidptr(other.ns.mnt) == voidptr(ns) {
				other.fs_lock.acquire()
				other_root := if other.root_directory == unsafe { nil } {
					vfs_root
				} else {
					unsafe { &VFSNode(other.root_directory) }
				}
				if pivot_matches_path(voidptr(other_root), &other.root_mount, old_root, old_top, old_entry, bootstrap_root) {
					proc.directory_releasing(other.root_directory)
					other.root_directory = voidptr(new_root)
					other.root_mount = unsafe { *new_mount }
				}
				if pivot_matches_path(other.current_directory, &other.current_mount, old_root, old_top, old_entry, bootstrap_root) {
					proc.directory_releasing(other.current_directory)
					other.current_directory = voidptr(new_root)
					other.current_mount = unsafe { *new_mount }
				}
				other.fs_lock.release()
			}
			// A process can have thread-owned views in different namespaces. The
			// list lock protects ThreadFS publication and retirement; do not skip
			// these views merely because the shared process namespace differs.
			if !other.threads_lock.test_and_acquire() {
				proc.pin_process(other)
				busy = other
				break
			}
			for task in other.threads {
				mut own := task.fs
				if own == unsafe { nil } { continue }
				own.lock.acquire()
				if voidptr(own.mnt) != voidptr(ns) { own.lock.release(); continue }
				own_root := if own.root_directory == unsafe { nil } {
					vfs_root
				} else {
					unsafe { &VFSNode(own.root_directory) }
				}
				if pivot_matches_path(voidptr(own_root), &own.root_mount, old_root, old_top, old_entry, bootstrap_root) {
					proc.directory_releasing(own.root_directory)
					own.root_directory = voidptr(new_root)
					own.root_mount = unsafe { *new_mount }
				}
				if pivot_matches_path(own.current_directory, &own.current_mount, old_root, old_top, old_entry, bootstrap_root) {
					proc.directory_releasing(own.current_directory)
					own.current_directory = voidptr(new_root)
					own.current_mount = unsafe { *new_mount }
				}
				own.lock.release()
			}
			other.threads_lock.release()
		}
		proc.unlock_table()
		if busy == unsafe { nil } { break }
		busy.threads_lock.acquire()
		busy.threads_lock.release()
		proc.unpin_process(busy)
	}
	return 0, 0
}

// ── /proc/<pid>/mountinfo and /proc/<pid>/mounts ─────────────────────────────

fn add_mount_options(mut text lib.Text, flags u64) {
	text.add(if flags & ms_rdonly != 0 { 'ro' } else { 'rw' })
	if flags & ms_nosuid != 0 {
		text.add(',nosuid')
	}
	if flags & ms_nodev != 0 {
		text.add(',nodev')
	}
	if flags & ms_noexec != 0 {
		text.add(',noexec')
	}
	if flags & ms_wxallowed != 0 {
		text.add(',wxallowed')
	}
	if flags & ms_noatime != 0 {
		text.add(',noatime')
	} else {
		text.add(',relatime')
	}
}

// Linux escapes whitespace and backslashes in these fields as octal.
fn add_mount_field(mut text lib.Text, field string) {
	for c in field {
		match c {
			` ` { text.add('\\040') }
			`\t` { text.add('\\011') }
			`\n` { text.add('\\012') }
			`\\` { text.add('\\134') }
			else { text.add_byte(c) }
		}
	}
}

struct VisibleMount {
	entry &Mount
	path  string
}

fn visible_mounts(pid int) []VisibleMount {
	proc.lock_table()
	process := proc.process_at(pid)
	proc.unlock_table()
	if process == unsafe { nil } {
		return []VisibleMount{}
	}
	root := process_root(process)
	mut table := table_of(process)
	table.lock.acquire()
	entries := table.mounts.clone()
	table.lock.release()
	// Freed, with the paths in it, by free_visible_mounts().
	mut visible := []VisibleMount{cap: entries.len} @[freed]
	for entry in entries {
		if entry.detached { continue }
		path := path_from_root(entry.covered, root) or { continue }
		visible << VisibleMount{
			entry: entry
			path:  path
		}
	}
	unsafe { entries.free() }
	return visible
}

fn free_visible_mounts(mut visible []VisibleMount) {
	for item in visible {
		unsafe { item.path.free() }
	}
	unsafe { visible.free() }
}

// Whether a mount point is below another, `path` below `above`.
fn mount_path_under(path string, above string) bool {
	if above == '/' {
		return path.starts_with('/')
	}
	return path.len > above.len && path.starts_with(above) && path[above.len] == `/`
}

// Both are made afresh for every read, which runc does several times for
// every container it starts; they are built in one buffer, see lib.Text.
pub fn mountinfo_text(pid int) string {
	mut visible := visible_mounts(pid)
	defer {
		free_visible_mounts(mut visible)
	}
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(visible.len * 128 + 16) }
	for item in visible {
		entry := item.entry
		// The parent is the mount this one sits in: the closest one whose
		// mount point is a prefix of this one's.
		mut parent_id := entry.public_id
		mut best := -1
		for other in visible {
			if other.entry.id == entry.id {
				continue
			}
			if mount_path_under(item.path, other.path) && other.path.len > best {
				best = other.path.len
				parent_id = other.entry.public_id
			}
		}
		dev := if entry.mqueue_device != 0 {
			entry.mqueue_device
		} else if entry.root != unsafe { nil } && entry.root.resource != unsafe { nil } {
			entry.root.resource.stat.dev
		} else {
			u64(0)
		}
		text.add_decimal(entry.public_id)
		text.add_byte(` `)
		text.add_decimal(parent_id)
		text.add(' 0:')
		text.add_unsigned(dev)
		text.add_byte(` `)
		add_mount_field(mut text, if entry.options == 'bind' { entry.source } else { '/' })
		text.add_byte(` `)
		add_mount_field(mut text, item.path)
		text.add_byte(` `)
		add_mount_options(mut text, entry.flags)
		text.add(' - ')
		text.add(entry.fstype)
		text.add_byte(` `)
		add_mount_field(mut text, entry.source)
		text.add(' rw')
		add_superblock_options(mut text, entry.options)
		text.add_byte(`\n`)
	}
	return text.str()
}

pub fn mounts_text(pid int) string {
	mut visible := visible_mounts(pid)
	defer {
		free_visible_mounts(mut visible)
	}
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(visible.len * 96 + 16) }
	for item in visible {
		entry := item.entry
		add_mount_field(mut text, entry.source)
		text.add_byte(` `)
		add_mount_field(mut text, item.path)
		text.add_byte(` `)
		text.add(entry.fstype)
		text.add_byte(` `)
		add_mount_options(mut text, entry.flags)
		text.add(' 0 0\n')
	}
	return text.str()
}

// The boot code swaps the system root for an on-disk one, carrying /dev and
// /proc across and giving it RAM-backed scratch directories. The initial
// table is rebuilt from what the new root has mounted on it.
pub fn record_root_switch(root &VFSNode, fstype string) {
	// Boot-only publication has no userspace writers yet. Record the actual
	// root filesystem capability before any user task can open its disk.
	mut filesystem := root.filesystem
	block_token := begin_filesystem_block_mount(mut filesystem) or {
		lib.kpanic(unsafe { nil }, c'security: disk root has no registered block identity')
		return
	}
	security.finish_block_mount(block_token, true)
	mut table := initial_mount_table
	table.lock.acquire()
	mut old := table.mounts.clone()
	table.mounts.clear()
	table.lock.release()
	flags := if root.read_only { ms_rdonly } else { u64(0) }
	record_mount(mut table, root, root, '/dev/root', fstype, flags, '', unsafe { nil })
	mut names := root.children.keys()
	defer {
		unsafe {
			names.free()
			old.free()
		}
	}
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	for name in names {
		if is_dot_name(name) {
			continue
		}
		child := unsafe { root.children[name] }
		if child.mountpoint == unsafe { nil } {
			continue
		}
		mut shown := 'tmpfs'
		for entry in old {
			if voidptr(entry.root) == voidptr(child.mountpoint) {
				shown = entry.fstype
			}
		}
		if !starting_mount(child, identity) { continue }
		if shown == 'tmpfs' { capture_tmpfs_mount_options(child.mountpoint) }
		record_mount(mut table, child, child.mountpoint, shown, shown, 0, '', identity)
	}
	for mut entry in old { retire_mqueue_view(mut entry, false) }
}

// Whether a directory entry is `.` or `..`. A function of its own because
// comparing the key of a loop over a node's children in place is miscompiled.
fn is_dot_name(name string) bool {
	return name == '.' || name == '..'
}

// What a process in a child user namespace may ask of mount(2) beyond the
// namespace-ownership check in security.permitted: per-mount remounts only
// (a filesystem remount changes the superblock every namespace shares), binds,
// moves, propagation changes, and new instances of the filesystems Linux lets
// a user namespace mount for itself (FS_USERNS_MOUNT), which expose nothing
// the caller could not already reach. Device-backed and host-wide filesystems
// stay with the initial user namespace.
fn user_namespace_mount_allowed(fstype string, flags u64, options string) ? {
	// Exceptions to W^X are the administrator's to grant (wx_policy.v).
	if flags & ms_wxallowed != 0 {
		errno.set(errno.eperm)
		return none
	}
	// Mount entries are never freed (see record_mount), so every namespace an
	// unprivileged user makes may hold only so many. Linux has fs.mount-max.
	if flags & (ms_remount | ms_propagation) == 0 {
		table := table_of(calling_process())
		table.lock.acquire()
		count := table.mounts.len
		table.lock.release()
		if count >= max_user_namespace_mounts {
			errno.set(errno.enospc)
			return none
		}
	}
	if flags & ms_remount != 0 {
		if flags & ms_bind == 0 {
			errno.set(errno.eperm)
			return none
		}
		return
	}
	if flags & (ms_bind | ms_move | ms_propagation) != 0 {
		return
	}
	match fstype {
		'proc' {
			return user_namespace_proc_allowed(flags)
		}
		'tmpfs', 'ramfs' {
			// Its root may be given only an owner the namespace maps.
			if !owner_options_mapped(options) {
				errno.set(errno.einval)
				return none
			}
		}
		'mqueue', 'devpts' {}
		else {
			errno.set(errno.eperm)
			return none
		}
	}
}

// The most mounts a mount namespace owned by a child user namespace keeps,
// inherited ones included. A WebKit sandbox makes about fifty.
const max_user_namespace_mounts = 128

// A proc mount shows the caller's pid namespace, so its user namespace must
// own that (Linux: CAP_SYS_ADMIN over the pid namespace's owner). And a new
// proc must not uncover what a runtime masked, so the namespace must already
// show one proc in full, as Linux mnt_already_visible() asks: a proc mount no
// locked mount covers anything in, whose locked restrictions the new mount
// keeps.
fn user_namespace_proc_allowed(flags u64) ? {
	process := calling_process()
	if process == unsafe { nil } || process.ns.pid == unsafe { nil }
		|| !proc.has_namespace_capability(process, proc.cap_sys_admin, process.ns.pid.owner_user) {
		errno.set(errno.eperm)
		return none
	}
	mut table := table_of(process)
	// Candidates first: is_procfs_root takes procfs_lock, never under the
	// table lock. Entries are never freed, so the pointers stay valid.
	mut candidates := [16]u64{}
	mut count := 0
	table.lock.acquire()
	for visible in table.mounts {
		if count < candidates.len && !visible.detached && visible.fstype == 'proc'
			&& visible.locked_flags & ms_lockable & ~flags == 0 {
			candidates[count] = u64(voidptr(visible))
			count++
		}
	}
	table.lock.release()
	for index in 0 .. count {
		visible := unsafe { &Mount(voidptr(candidates[index])) }
		if !is_procfs_root(visible.root) {
			continue
		}
		table.lock.acquire()
		mut masked := false
		for child in table.mounts {
			if !child.detached && child.locked && child.id != visible.id
				&& is_beneath(child.covered, visible.root) {
				masked = true
				break
			}
		}
		table.lock.release()
		if !masked {
			return
		}
	}
	errno.set(errno.eperm)
	return none
}

// Whether every uid= and gid= in a tmpfs option string names the id the
// caller's user namespace maps (its one extent's inside id).
fn owner_options_mapped(options string) bool {
	process := calling_process()
	if process == unsafe { nil } || process.ns.user == unsafe { nil } {
		return false
	}
	// Views into `options`: split() and slicing would copy.
	mut start := 0
	for start <= options.len {
		mut end := start
		for end < options.len && options[end] != `,` {
			end++
		}
		option := unsafe { tos(options.str + start, end - start) }
		start = end + 1
		user := option.starts_with('uid=')
		if !user && !option.starts_with('gid=') {
			continue
		}
		mapped := if user { katomic.load(&process.ns.user.uid_inside) } else { katomic.load(&process.ns.user.gid_inside) }
		value := unsafe { tos(option.str + 4, option.len - 4) }
		if mapped < 0 || value.len == 0 || value.i64() != mapped {
			return false
		}
	}
	return true
}

// ── mount_setattr(2) ─────────────────────────────────────────────────────────

struct MountAttr {
	attr_set    u64
	attr_clr    u64
	propagation u64
	userns_fd   u64
}

const mount_attr_rdonly = u64(0x1)
const mount_attr_nosuid = u64(0x2)
const mount_attr_nodev = u64(0x4)
const mount_attr_noexec = u64(0x8)
const mount_attr_atime = u64(0x70) // the atime field: relatime (0), noatime, strictatime
const mount_attr_noatime = u64(0x10)
const mount_attr_strictatime = u64(0x20)
const mount_attr_nodiratime = u64(0x80)
const at_recursive = u32(0x8000)
const at_no_automount = u32(0x800)

// The per-mount flags an attribute word names. The atime field always maps
// to every atime flag when cleared, and to the one mode it holds when set.
fn mount_attr_flags(attr u64, setting bool) u64 {
	mut flags := u64(0)
	if attr & mount_attr_rdonly != 0 { flags |= ms_rdonly }
	if attr & mount_attr_nosuid != 0 { flags |= ms_nosuid }
	if attr & mount_attr_nodev != 0 { flags |= ms_nodev }
	if attr & mount_attr_noexec != 0 { flags |= ms_noexec }
	if attr & mount_attr_nodiratime != 0 { flags |= ms_nodiratime }
	if !setting {
		if attr & mount_attr_atime != 0 { flags |= ms_noatime | ms_strictatime | ms_relatime }
	}
	return flags
}

// mount_setattr(2): change the per-mount flags of the mount `path` names,
// and with AT_RECURSIVE of every mount below it, all or none. bubblewrap
// 0.13 makes its bind mounts read-only, nosuid and nodev this way, and the
// builds Vinix ships have no fallback to remounting. ID-mapped mounts and
// nosymfollow are not supported (EINVAL); propagation is accepted as by
// mount(2), which does not model it.
pub fn syscall_mount_setattr(_ voidptr, dirfd int, _path charptr, flags u32, attr_ptr u64, size u64) (u64, u64) {
	if !security.permitted(security.filesystem_mount) {
		return errno.err, errno.eperm
	}
	if !policy_may_change_mounts() {
		return errno.err, errno.get()
	}
	if flags & ~(u32(at_empty_path) | at_recursive | u32(at_symlink_nofollow) | at_no_automount) != 0 {
		return errno.err, errno.einval
	}
	// MOUNT_ATTR_SIZE_VER0; a larger structure only with zeros beyond it.
	if size < sizeof(MountAttr) {
		return errno.err, errno.einval
	}
	if size > 4096 {
		return errno.err, errno.e2big
	}
	mut attr := MountAttr{}
	if !usercopy.copy_from_user(voidptr(&attr), attr_ptr, sizeof(MountAttr)) {
		return errno.err, errno.efault
	}
	mut offset := u64(sizeof(MountAttr))
	for offset < size {
		mut extra := u8(0)
		if !usercopy.copy_from_user(voidptr(&extra), attr_ptr + offset, 1) {
			return errno.err, errno.efault
		}
		if extra != 0 {
			return errno.err, errno.e2big
		}
		offset++
	}
	known := mount_attr_rdonly | mount_attr_nosuid | mount_attr_nodev | mount_attr_noexec
		| mount_attr_atime | mount_attr_nodiratime
	if (attr.attr_set | attr.attr_clr) & ~known != 0 || attr.userns_fd != 0 {
		return errno.err, errno.einval
	}
	// Setting an atime mode must clear the whole field, and name one mode.
	atime := attr.attr_set & mount_attr_atime
	if (atime != 0 && attr.attr_clr & mount_attr_atime != mount_attr_atime)
		|| (atime != 0 && atime != mount_attr_noatime && atime != mount_attr_strictatime) {
		return errno.err, errno.einval
	}
	match attr.propagation {
		0, ms_private, ms_slave, ms_shared, ms_unbindable {}
		else { return errno.err, errno.einval }
	}
	mut set := mount_attr_flags(attr.attr_set, true)
	if attr.attr_clr & mount_attr_atime == mount_attr_atime {
		set |= match atime {
			mount_attr_noatime { ms_noatime }
			mount_attr_strictatime { ms_strictatime }
			else { ms_relatime }
		}
	}
	clear := mount_attr_flags(attr.attr_clr, false)
	path := if _path == unsafe { nil } { '' } else {
		usercopy.copy_cstring_from_user(u64(_path), 4096) or { return errno.err, errno.get() }
	}
	defer { unsafe { path.free() } }
	if path.len == 0 && flags & u32(at_empty_path) == 0 {
		return errno.err, errno.enoent
	}
	change_mount_flags(dirfd, path, flags & u32(at_symlink_nofollow) == 0,
		flags & at_recursive != 0, set, clear) or { return errno.err, errno.get() }
	return 0, 0
}

fn change_mount_flags(dirfd int, path string, follow bool, recursive bool, set u64, clear u64) ? {
	vfs_lock.acquire()
	defer { vfs_lock.release() }
	identity := unsafe { &lib.MountContext(C.vinix_stack_alloc(sizeof(lib.MountContext))) }
	node := if path.len == 0 {
		empty_path_node(dirfd, identity)?
	} else {
		parent := parent_and_mount_for(dirfd, path, identity)?
		get_node_resolved(parent, path, follow, identity, 0)?
	}
	mut table := table_of(calling_process())
	entry := attached_namespace_mount(mut table, lib.mount_context_top(identity))
	// Linux: the path must be the root of a mount.
	if entry == unsafe { nil } || voidptr(entry.root) != voidptr(node) {
		errno.set(errno.einval)
		return none
	}
	table.lock.acquire()
	defer { table.lock.release() }
	// All or none: check every mount before changing any.
	for pass in 0 .. 2 {
		for candidate in table.mounts {
			if candidate.detached || (candidate.id != entry.id
				&& (!recursive || !mount_descends_locked(table, candidate, entry))) {
				continue
			}
			mut target := unsafe { candidate }
			target.lock.acquire()
			updated := (target.flags & ~clear) | set
			if pass == 0 {
				// Restrictions locked by an unprivileged user namespace's copy
				// stay (see copy_mount_table_for), as for a remount.
				refused := if target.locked_flags & ms_lockable & ~updated != 0 {
					errno.eperm
				} else if updated & ms_rdonly != 0 && target.flags & ms_rdonly == 0
					&& target.writers != 0 {
					errno.ebusy
				} else {
					0
				}
				target.lock.release()
				if refused != 0 {
					errno.set(u64(refused))
					return none
				}
				continue
			}
			target.flags = updated & ms_per_mount
			target.lock.release()
		}
	}
}
