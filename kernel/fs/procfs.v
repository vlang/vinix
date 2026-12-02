// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
//
// A small procfs: enough of /proc for Linux userspace to find out about itself.
//
// Vinix answered the two entries that mattered most — /proc/self/exe and
// /proc/self/fd/N — by substituting a pathname during resolution, which is all
// readlink(2) and exec(2) need. Directories cannot be answered that way, and
// Chromium needs three of them: every child process checks that it is still
// single-threaded by reading the link count of /proc/self/task, relative to a
// descriptor it opened on /proc itself.
//
// The tree is therefore real VFS nodes, rebuilt from the process table when a
// directory is looked up or read rather than maintained from the scheduler.
// Nothing in the clone or exit path has to take a filesystem lock, and a
// directory can never describe a process that has already gone.
@[has_globals]
module fs

import kbudget
import stat
import klock
import lib
import memory
import katomic
import errno
import proc
import file
import resource
import event.eventstruct
import memory.mmap
import pagecache
import numa
import net as utsnet
import security
import time
import pager
import drm
import kprint
import slabreport

pub type NetTcpSnapshot = fn () string

// Matches what uname(2) reports, so a program that compares the two agrees
// with itself.
const uname_release = '0.1.0'

const uname_release_line = uname_release + '\n'

const linux_compat_release = '5.15.0-vinix'

const linux_compat_release_line = linux_compat_release + '\n'

// What a node under /proc describes. Directories are rebuilt on access; the
// files generate their contents when they are read.
enum ProcFSKind {
	directory
	symlink
	self_link
	thread_self_link
	cmdline
	comm
	process_stat
	statm
	status
	task_syscall
	task_user_stack
	meminfo
	kernel_resources
	slabinfo
	allocstart
	allocsites
	uptime
	version
	ostype
	osrelease
	boot_id
	bootlog
	installed_slot
	livepatch
	text
	cpuinfo
	machine_stat
	filesystems
	self_mounts
	mountinfo
	mounts
	mountstats
	maps
	smaps
	auxv
	limits
	oom_score_adj
	setgroups
	uid_map
	gid_map
	loginuid
	sessionid
	seat_session
	process_cgroup
	process_cgroup_identity
	environ
	sysctl
	memfd_noexec
	sysrq_trigger
	securelevel
	security_audit
	security_events
	net_tcp
	net_dev
	activity_io
	activity_gpu
	process_io
	net_tcp6
	net_if_inet6
	fdinfo
}

@[heap]
struct ProcFSResource {
pub mut:
	stat     stat.Stat
	refcount int
	l        klock.Lock
	event    eventstruct.Event
	status   int
	can_mmap bool
	// The node and every description share one box, released with the backend.
	box &resource.Resource = unsafe { nil }

	kind ProcFSKind
	// The process and thread this node describes, or zero for the machine-wide
	// files and the static ones under /proc/sys.
	pid  int
	tid  int
	// The exact task incarnation described by a live sample file.
	task_sample_identity u64
	// For an entry of /proc/<pid>/fdinfo, the descriptor it describes.
	fdnum int
	text string
	// A /proc/<pid> or /proc/<pid>/task/<tid> directory is filled in the first
	// time something looks inside it. Building every entry of every process
	// and thread on each refresh of /proc cost a few hundred nodes per Go
	// program, which outlive the process: pruning cannot free nodes a
	// concurrent path walk may still be standing on.
	lazy      bool
	populated bool
	// On a /proc root and the process and thread directories under it, the
	// pid namespace whose numbers name them; nil for the initial one.
	view voidptr
	// The text each open file of maps, smaps or tcp is reading; see snapshot_read().
	snapshots []ProcFSSnapshot
}

struct ProcFSSnapshot {
mut:
	handle voidptr
	text   string
}

struct ProcFS {}

// A /proc mounted from inside a pid namespace lists that namespace's members,
// by the numbers it gives them. Each namespace gets its own tree, made the
// first time it mounts one.
struct ProcFSView {
mut:
	ns   voidptr
	root &VFSNode = unsafe { nil }
}

__global (
	procfs_dev_id        u64
	procfs_inode_counter u64
	procfs_root          &VFSNode
	// The per-process `self` link. Its target depends on who is reading it, so
	// path resolution asks this module rather than reading a stored string.
	procfs_self_node        &VFSNode
	procfs_thread_self_node &VFSNode
	procfs_views            []ProcFSView
	// procfs owns only its own subtree. Keeping it off vfs_lock means a refresh
	// can run from the middle of path resolution, which does not hold that lock
	// and must not start to.
	procfs_lock klock.Lock
	net_tcp_snapshot NetTcpSnapshot = unsafe { nil }
	net_dev_snapshot NetTcpSnapshot = unsafe { nil }
	net_tcp6_snapshot NetTcpSnapshot = unsafe { nil }
	net_if_inet6_snapshot NetTcpSnapshot = unsafe { nil }
)

pub fn register_net_tcp_snapshot(snapshot NetTcpSnapshot) {
	net_tcp_snapshot = snapshot
}

pub fn register_net_dev_snapshot(snapshot NetTcpSnapshot) {
	net_dev_snapshot = snapshot
}

pub fn register_net_ipv6_snapshots(tcp NetTcpSnapshot, addresses NetTcpSnapshot) {
	net_tcp6_snapshot = tcp
	net_if_inet6_snapshot = addresses
}

fn (this ProcFS) instantiate() &FileSystem {
	// ProcFS carries no per-instance state. Its roots are cached by PID
	// namespace, so repeated mounts use the permanent registered backend.
	return unsafe { filesystems['procfs'] }
}

fn (this ProcFS) populate(_node &VFSNode) {}

fn (mut this ProcFS) mount(parent &VFSNode, name string, _source &VFSNode) ?&VFSNode {
	return this.mount_checked(parent, name, unsafe { nil })
}

// Reject mounting a cached tree on itself or one of its descendants. Select
// the actual tree, including an inactive namespace's reused root, under the
// same lock before changing its view. The registered template is permanent.
fn (mut this ProcFS) mount_checked(parent &VFSNode, name string, target &VFSNode) ?&VFSNode {
	procfs_lock.acquire()
	defer { procfs_lock.release() }
	if procfs_dev_id == 0 {
		procfs_dev_id = resource.create_dev_id()
	}
	// Linux numbers the procfs root inode PROC_ROOT_INO (1), and container
	// runtimes reject a /proc whose root is not inode 1 as a spoofed procfs
	// (CVE-2019-16884). Start the counter there so the root, made first, is 1;
	// a namespace's root is given inode 1 too.
	if procfs_inode_counter == 0 {
		procfs_inode_counter = 1
	}
	view := proc.current_pid_namespace()
	if proc.numbers_own(view) {
		for existing in procfs_views {
			if existing.ns == voidptr(view) {
				if is_beneath(target, existing.root) {
					errno.set(errno.ebusy)
					return none
				}
				return existing.root
			}
		}
		// A namespace nothing is left in has no more use for its tree, and a
		// container's comes and goes with every run.
		for i in 0 .. procfs_views.len {
			if !proc.namespace_has_members(unsafe { &proc.Namespace(procfs_views[i].ns) }) {
				mut reused := procfs_views[i].root
				if is_beneath(target, reused) {
					errno.set(errno.ebusy)
					return none
				}
				procfs_views[i].ns = voidptr(view)
				retarget_view(mut reused, voidptr(view))
				return reused
			}
		}
		mut root := this.build_root(parent, name, voidptr(view))
		procfs_views << ProcFSView{
			ns:   voidptr(view)
			root: root
		}
		return root
	}
	if unsafe { procfs_root != 0 } {
		if is_beneath(target, procfs_root) {
			errno.set(errno.ebusy)
			return none
		}
		return procfs_root
	}
	mut root := this.build_root(parent, name, unsafe { nil })
	procfs_root = root
	procfs_self_node = unsafe { root.children['self'] }
	procfs_thread_self_node = unsafe { root.children['thread-self'] }
	return root
}

// Hand a tree to another pid namespace. The directories of the old one's
// processes go: its numbers start again at 1 in the new one.
fn retarget_view(mut root VFSNode, view voidptr) {
	mut root_resource := unsafe { &ProcFSResource(root.resource) }
	root_resource.view = view
	for link_name in ['self', 'thread-self']! {
		if link_name in root.children {
			link := unsafe { root.children[link_name] }
			mut link_resource := unsafe { &ProcFSResource(link.resource) }
			link_resource.view = view
		}
	}
	prune_directories(mut root, []int{})
}

// A /proc tree: the machine-wide files, and the process directories of the pid
// namespace `view` (nil for the initial one), filled in on first look.
fn (mut this ProcFS) build_root(parent &VFSNode, name string, view voidptr) &VFSNode {
	mut root := create_node(this, parent, name, true)
	mut root_resource := new_procfs_resource(.directory, stat.ifdir | 0o555, 0, 0)
	root_resource.view = view
	if view != unsafe { nil } {
		root_resource.stat.ino = 1
	}
	root.resource = root_resource.box

	// The machine-wide files never come and go, so they are made once.
	// Machine counters are cumulative; userspace chooses its sampling interval.
	add_procfs_file(mut root, 'meminfo', .meminfo)
	add_procfs_file(mut root, 'kernel-resources', .kernel_resources)
	add_procfs_file(mut root, 'activity_io', .activity_io)
	add_procfs_file(mut root, 'activity_gpu', .activity_gpu)
	mut pressure := create_node(root.filesystem, root, 'vmpressure', false)
	pressure.resource = file.new_memory_pressure_source(stat.Stat{
		mode: stat.ifreg | 0o444
		dev: procfs_dev_id
		ino: procfs_inode_counter++
		nlink: 1
		blksize: 512
	})
	unsafe { root.children['vmpressure'] = pressure }
	add_procfs_file(mut root, 'slabinfo', .slabinfo)
	$if alloc_track ? {
		add_procfs_file(mut root, 'allocstart', .allocstart)
		add_procfs_file(mut root, 'allocsites', .allocsites)
	}
	add_procfs_file(mut root, 'uptime', .uptime)
	add_procfs_file(mut root, 'version', .version)
	add_procfs_file(mut root, 'bootlog', .bootlog)
	add_procfs_file(mut root, 'vinix_installed_slot', .installed_slot)
	mut audit_node := add_procfs_file(mut root, 'security_audit', .security_audit)
	audit_node.resource.stat.mode = stat.ifreg | 0o400
	// Decisions the kernel made and trusted services report; see
	// security/events.v.
	mut events_node := add_procfs_file(mut root, 'security_events', .security_events)
	events_node.resource.stat.mode = stat.ifreg | 0o600
	mut sysrq := add_procfs_file(mut root, 'sysrq-trigger', .sysrq_trigger)
	sysrq.resource.stat.mode = stat.ifreg | 0o200

	mut sys := add_procfs_directory(mut root, 'sys')
	mut sys_fs := add_procfs_directory(mut sys, 'fs')
	add_procfs_text(mut sys_fs, 'nr_open', decimal_line(proc.max_fds))
	mut inotify := add_procfs_directory(mut sys_fs, 'inotify')
	add_procfs_text(mut inotify, 'max_user_watches', '8192\n')
	add_procfs_text(mut inotify, 'max_user_instances', '128\n')
	add_procfs_text(mut inotify, 'max_queued_events', '16384\n')
	mut sys_kernel := add_procfs_directory(mut sys, 'kernel')
	add_procfs_file(mut sys_kernel, 'ostype', .ostype)
	add_procfs_file(mut sys_kernel, 'osrelease', .osrelease)
	mut patch_node := add_procfs_file(mut sys_kernel, 'vinix_livepatch', .livepatch)
	patch_node.resource.stat.mode = stat.ifreg | 0o644
	mut sys_random := add_procfs_directory(mut sys_kernel, 'random')
	add_procfs_file(mut sys_random, 'boot_id', .boot_id)
	// Fixed fallback identity policy. These informational files are read-only.
	add_procfs_text(mut sys_kernel, 'overflowuid', '65534\n')
	add_procfs_text(mut sys_kernel, 'overflowgid', '65534\n')
	add_procfs_text(mut sys_kernel, 'pid_max', decimal_line(proc.max_pid))
	add_procfs_text(mut sys_kernel, 'threads-max', decimal_line(proc.max_pid))
	// Writable, so root can raise it; see security.set_securelevel.
	mut securelevel_node := add_procfs_file(mut sys_kernel, 'securelevel', .securelevel)
	securelevel_node.resource.stat.mode = stat.ifreg | 0o644
	// Which login session holds the seat; see proc/login.v.
	mut seat_node := add_procfs_file(mut sys_kernel, 'seat_session', .seat_session)
	seat_node.resource.stat.mode = stat.ifreg | 0o644
	mut sys_kernel_keys := add_procfs_directory(mut sys_kernel, 'keys')
	add_procfs_text(mut sys_kernel_keys, 'root_maxkeys', '1000000\n')
	add_procfs_text(mut sys_kernel_keys, 'root_maxbytes', '25000000\n')
	add_procfs_text(mut sys_kernel_keys, 'maxkeys', '1000000\n')
	add_procfs_text(mut sys_kernel_keys, 'maxbytes', '25000000\n')

	// `self` is a symlink whose target is the reader's own directory. The
	// stored target is only what a listing shows; resolution goes through
	// procfs_dynamic_link_target().
	mut self_node := create_node(this, root, 'self', false)
	mut self_resource := new_procfs_resource(.self_link, stat.iflnk | 0o777, 0, 0)
	self_resource.view = view
	self_node.resource = self_resource.box
	self_node.symlink_target = 'self'
	unsafe {
		root.children['self'] = self_node
	}

	mut thread_self := create_node(this, root, 'thread-self', false)
	mut thread_self_resource := new_procfs_resource(.thread_self_link, stat.iflnk | 0o777,
		0, 0)
	thread_self_resource.view = view
	thread_self.resource = thread_self_resource.box
	thread_self.symlink_target = 'thread-self'
	unsafe {
		root.children['thread-self'] = thread_self
	}

	// Machine-wide files a container runtime reads at startup.
	add_procfs_file(mut root, 'cpuinfo', .cpuinfo)
	add_procfs_file(mut root, 'stat', .machine_stat)
	add_procfs_file(mut root, 'filesystems', .filesystems)
	add_procfs_file(mut root, 'mounts', .self_mounts)
	add_procfs_text(mut sys_kernel, 'cap_last_cap', decimal_line(proc.cap_last_cap))
	add_procfs_text(mut sys_kernel, 'hostname', 'vinix\n')
	mut sys_vm := add_procfs_directory(mut sys, 'vm')
	add_procfs_text(mut sys_vm, 'overcommit_memory', '0\n')
	add_procfs_text(mut sys_vm, 'max_map_count', '1048576\n')
	add_procfs_text(mut sys_vm, 'mmap_min_addr', '65536\n')
	mut memfd_policy := add_procfs_file(mut sys_vm, 'memfd_noexec', .memfd_noexec)
	memfd_policy.resource.stat.mode = stat.ifreg | 0o644
	mut sys_net := add_procfs_directory(mut sys, 'net')
	mut sys_net_core := add_procfs_directory(mut sys_net, 'core')
	add_procfs_text(mut sys_net_core, 'somaxconn', '4096\n')
	build_net_sysctls(mut sys_net)
	mut net := add_procfs_directory(mut root, 'net')
	add_procfs_file(mut net, 'tcp', .net_tcp)
	add_procfs_file(mut net, 'dev', .net_dev)
	add_procfs_file(mut net, 'tcp6', .net_tcp6)
	add_procfs_file(mut net, 'if_inet6', .net_if_inet6)

	return root
}

fn (mut this ProcFS) create(_parent &VFSNode, _name string, _mode u32) &VFSNode {
	return unsafe { nil }
}

fn (mut this ProcFS) symlink(_parent &VFSNode, _dest string, _target string) &VFSNode {
	return unsafe { nil }
}

fn (mut this ProcFS) link(_parent &VFSNode, _path string, mut _old_node VFSNode) ?&VFSNode {
	errno.set(errno.eperm)
	return none
}

fn (mut this ProcFS) rename(_old_parent &VFSNode, _old_name string, _new_parent &VFSNode,
	_new_name string, _flags int) ? {
	errno.set(errno.eperm)
	return none
}

fn new_procfs_resource(kind ProcFSKind, mode u32, pid int, tid int) &ProcFSResource {
	mut new_resource := &ProcFSResource{
		kind:     kind
		pid:      pid
		tid:      tid
		refcount: 1
	} @[freed]
	new_resource.stat.size = 0
	new_resource.stat.blocks = 0
	new_resource.stat.blksize = 512
	new_resource.stat.dev = procfs_dev_id
	new_resource.stat.ino = procfs_inode_counter++
	new_resource.stat.mode = mode
	// A directory starts at two links, for itself and for its `.` entry. Each
	// subdirectory adds one; Chromium reads exactly this number off
	// /proc/self/task to count the threads of the process it is running in.
	new_resource.stat.nlink = if stat.isdir(mode) { u64(2) } else { u64(1) }
	new_resource.stat.atim = realtime_clock
	new_resource.stat.ctim = realtime_clock
	new_resource.stat.mtim = realtime_clock
	new_resource.box = new_resource @[freed]
	return new_resource
}

fn add_procfs_directory(mut parent VFSNode, name string) &VFSNode {
	mut node := create_node(parent.filesystem, parent, name, true)
	node.resource = new_procfs_resource(.directory, stat.ifdir | 0o555, 0, 0).box
	node.create_dotentries(parent)
	unsafe {
		parent.children[name] = node
		parent.resource.stat.nlink++
	}
	return node
}

// A writable /proc/sys knob. Vinix does not act on most of these, but a
// container runtime reads and writes them at startup and refuses to run if one
// it expects is missing, so each is present, readable and remembers what was
// written.
fn add_procfs_sysctl(mut parent VFSNode, name string, default string) &VFSNode {
	mut node := create_node(parent.filesystem, parent, name, false)
	mut res := new_procfs_resource(.sysctl, stat.ifreg | 0o644, 0, 0)
	res.text = default
	res.stat.size = u64(default.len)
	node.resource = res.box
	unsafe {
		parent.children[name] = node
	}
	return node
}

// The /proc/sys/net tree Docker's bridge driver and libnetwork consult:
// forwarding switches per family and per interface class, and a few netfilter
// and conntrack tunables. ip_forward in particular is read during bridge
// driver registration, and its absence stops the daemon from starting.
fn build_net_sysctls(mut sys_net VFSNode) {
	mut ipv4 := add_procfs_directory(mut sys_net, 'ipv4')
	add_procfs_sysctl(mut ipv4, 'ip_forward', '1\n')
	add_procfs_sysctl(mut ipv4, 'ip_local_port_range', '32768\t60999\n')
	add_procfs_sysctl(mut ipv4, 'ip_unprivileged_port_start', '1024\n')
	mut ipv4_conf := add_procfs_directory(mut ipv4, 'conf')
	for scope in ['all', 'default']! {
		mut dir := add_procfs_directory(mut ipv4_conf, scope)
		add_procfs_sysctl(mut dir, 'forwarding', '1\n')
		add_procfs_sysctl(mut dir, 'route_localnet', '0\n')
		add_procfs_sysctl(mut dir, 'rp_filter', '0\n')
		add_procfs_sysctl(mut dir, 'accept_redirects', '0\n')
	}
	mut ipv4_neigh := add_procfs_directory(mut ipv4, 'neigh')
	mut ipv4_neigh_default := add_procfs_directory(mut ipv4_neigh, 'default')
	add_procfs_sysctl(mut ipv4_neigh_default, 'gc_thresh1', '128\n')
	add_procfs_sysctl(mut ipv4_neigh_default, 'gc_thresh2', '512\n')
	add_procfs_sysctl(mut ipv4_neigh_default, 'gc_thresh3', '1024\n')

	mut ipv6 := add_procfs_directory(mut sys_net, 'ipv6')
	add_procfs_sysctl(mut ipv6, 'ip_nonlocal_bind', '0\n')
	mut ipv6_conf := add_procfs_directory(mut ipv6, 'conf')
	for scope in ['all', 'default']! {
		mut dir := add_procfs_directory(mut ipv6_conf, scope)
		add_procfs_sysctl(mut dir, 'forwarding', '0\n')
		add_procfs_sysctl(mut dir, 'disable_ipv6', '0\n')
		add_procfs_sysctl(mut dir, 'accept_ra', '1\n')
	}

	mut netfilter := add_procfs_directory(mut sys_net, 'netfilter')
	add_procfs_sysctl(mut netfilter, 'nf_conntrack_max', '131072\n')
	add_procfs_sysctl(mut netfilter, 'nf_conntrack_tcp_timeout_established', '86400\n')

	mut bridge := add_procfs_directory(mut sys_net, 'bridge')
	for knob in ['bridge-nf-call-iptables', 'bridge-nf-call-ip6tables',
		'bridge-nf-call-arptables']! {
		add_procfs_sysctl(mut bridge, knob, '0\n')
	}
}

fn add_procfs_file(mut parent VFSNode, name string, kind ProcFSKind) &VFSNode {
	mut node := create_node(parent.filesystem, parent, name, false)
	node.resource = new_procfs_resource(kind, stat.ifreg | 0o444, 0, 0).box
	unsafe {
		parent.children[name] = node
	}
	return node
}

// A per-process file a container runtime writes to. The id maps and setgroups
// are writable by definition; oom_score_adj is 0644 as on Linux.
fn add_process_writable(mut parent VFSNode, name string, kind ProcFSKind, pid int) {
	mut node := create_node(parent.filesystem, parent, name, false)
	// Vinix keeps per-process files root's, where Linux gives them to the
	// process. The id map and setgroups files authorize each write
	// themselves (proc.write_id_map: the target's user namespace capability,
	// from it or its parent), so the mode must not stop a process configuring
	// its own new user namespace.
	mode := match kind {
		.uid_map, .gid_map, .setgroups { u32(0o666) }
		else { u32(0o644) }
	}
	node.resource = new_procfs_resource(kind, stat.ifreg | mode, pid, 0).box
	unsafe {
		parent.children[name] = node
	}
}

// The node /proc/<pid>/root, /cwd and /exe lead to. A magic link, so a runtime
// entering a container's mount view through /proc/<pid>/root reaches the real
// directory rather than a stored path.
fn process_root_node(pid int) &VFSNode {
	proc.lock_table()
	defer { proc.unlock_table() }
	process := proc.process_at(pid)
	if process == unsafe { nil } || process.root_directory == unsafe { nil } {
		return vfs_root
	}
	return unsafe { &VFSNode(process.root_directory) }
}

fn process_cwd_node(pid int) &VFSNode {
	proc.lock_table()
	defer { proc.unlock_table() }
	process := proc.process_at(pid)
	if process == unsafe { nil } || process.current_directory == unsafe { nil } {
		return unsafe { nil }
	}
	return unsafe { &VFSNode(process.current_directory) }
}

fn process_exe_node(pid int) &VFSNode {
	proc.lock_table()
	defer { proc.unlock_table() }
	process := proc.process_at(pid)
	if process == unsafe { nil } || process.exe_node == unsafe { nil } {
		return unsafe { nil }
	}
	return unsafe { &VFSNode(process.exe_node) }
}

// `value` and a newline, as a /proc/sys file reads, without the string an
// interpolated number leaves behind.
fn decimal_line(value i64) string {
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(24) }
	text.add_decimal(value)
	text.add_byte(`\n`)
	return text.str()
}

fn add_procfs_text(mut parent VFSNode, name string, text string) &VFSNode {
	mut node := add_procfs_file(mut parent, name, .text)
	mut file_resource := unsafe { &ProcFSResource(node.resource) }
	file_resource.text = text
	file_resource.stat.size = u64(text.len)
	return node
}

// ── Generated file contents ──────────────────────────────────────────────────

fn (this &ProcFSResource) contents() string {
	match this.kind {
		.text, .sysctl {
			return this.text
		}
		.kernel_resources {
			usage := kbudget.snapshot()
			mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
   unsafe { *text = lib.new_text(1024) }
			text.add('Limit: '); text.add_unsigned(usage.limit)
			text.add('\nOwnerLimit: '); text.add_unsigned(usage.owner_limit)
			text.add('\nCharged: '); text.add_unsigned(usage.bytes)
			text.add('\nAccounts: '); text.add_unsigned(usage.accounts)
			text.add('\nDenied: '); text.add_unsigned(usage.denials)
			text.add('\nKind Objects Bytes\n')
			names := ['file', 'descriptor', 'socket', 'ipc', 'mapping', 'process', 'thread', 'scratch']!
			for i in 0 .. kbudget.kinds {
				text.add(names[i]); text.add(' '); text.add_unsigned(usage.objects[i])
				text.add(' '); text.add_unsigned(usage.charged[i]); text.add('\n')
			}
			reasons := ['invalid', 'accounts', 'objects', 'global', 'owner', 'cgroup']!
			for i in 0 .. kbudget.denial_reasons {
				text.add('Denied.'); text.add(reasons[i]); text.add(': ')
				text.add_unsigned(usage.denied_by_reason[i]); text.add('\n')
			}
			if usage.last_reason >= 0 && usage.last_reason < kbudget.denial_reasons {
				text.add('LastDenied: '); text.add(reasons[usage.last_reason])
				text.add('\nLastDeniedOwner: '); text.add_unsigned(usage.last_owner.slot)
				text.add('/'); text.add_unsigned(usage.last_owner.generation)
				text.add('\nLastDeniedKind: '); text.add(names[int(usage.last_kind)])
				text.add('\nLastDeniedRequested: '); text.add_unsigned(usage.last_requested)
				text.add('\nLastDeniedGlobalBytes: '); text.add_unsigned(usage.last_global_bytes)
				text.add('\nLastDeniedOwnerBytes: '); text.add_unsigned(usage.last_owner_bytes)
				text.add('\n')
			}
			return lib.finish_text(*text)
		}
		.meminfo {
			total_kb := memory.total_bytes() / 1024
			free_kb := memory.free_bytes() / 1024
			available_kb := free_kb + memory.reclaimable_bytes() / 1024
			// Cached is the file data the page caches hold; Slab is every page
			// the kernel heap has, the page caches' own storage included.
			cached_kb := pagecache.resident_bytes() / 1024
			slab_kb := heap_pages() * page_size / 1024
			mut meminfo_builder := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
			unsafe { *meminfo_builder = lib.new_text(256) }
			meminfo_builder.add('MemTotal:       ')
			meminfo_builder.add_unsigned(total_kb)
			meminfo_builder.add(' kB\nMemFree:        ')
			meminfo_builder.add_unsigned(free_kb)
			meminfo_builder.add(' kB\nMemAvailable:   ')
			meminfo_builder.add_unsigned(if available_kb <= total_kb { available_kb } else { total_kb })
			meminfo_builder.add(' kB\nBuffers:               0 kB\nCached:         ')
			meminfo_builder.add_unsigned(cached_kb)
			swap := pager.snapshot()
			meminfo_builder.add(' kB\nSwapTotal:      ')
			meminfo_builder.add_unsigned(swap.total / 1024)
			meminfo_builder.add(' kB\nSwapFree:       ')
			meminfo_builder.add_unsigned((swap.total - swap.used) / 1024)
			meminfo_builder.add(' kB\nZswap:          ')
			meminfo_builder.add_unsigned(swap.compressed_bytes / 1024)
			meminfo_builder.add(' kB\nZswapped:       ')
			meminfo_builder.add_unsigned(swap.compressed_pages * memory.page_size / 1024)
			meminfo_builder.add(' kB\nVinixPageouts:  ')
			meminfo_builder.add_unsigned(swap.pageouts)
			meminfo_builder.add('\nVinixRefaults:  ')
			meminfo_builder.add_unsigned(swap.refaults)
			meminfo_builder.add('\nVinixSwapErrors: ')
			meminfo_builder.add_unsigned(swap.io_errors)
			meminfo_builder.add('\nSlab:           ')
			meminfo_builder.add_unsigned(slab_kb)
			meminfo_builder.add(' kB\nVinixMemoryPressure: ')
			meminfo_builder.add_decimal(memory.pressure_snapshot().level)
			meminfo_builder.add('\n')
			return lib.finish_text(*meminfo_builder)
		}
		// Leak hunting, in an ALLOC_TRACK=1 kernel: see c/alloc_track.c.
		.allocstart {
			$if alloc_track ? {
				C.alloc_track_start()
			}
			return 'ok\n'
		}
		.allocsites {
			$if alloc_track ? {
				// A group seen fewer than 50 times is noise for a leak that
				// repeats with what is being measured.
				cap := u64(256 * 1024)
				buf := unsafe { &u8(memory.malloc(cap)) }
				n := C.alloc_track_dump(unsafe { &char(buf) }, cap, 50)
				return unsafe { tos(buf, int(n)) }
			}
			return ''
		}
		.uptime {
			seconds := time.monotonic_ns() / 1000000000
			hundredths := (time.monotonic_ns() / 10000000) % 100
			mut uptime_builder := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
			unsafe { *uptime_builder = lib.new_text(48) }
			for i in 0 .. 2 {
				if i > 0 {
					uptime_builder.add_byte(` `)
				}
				uptime_builder.add_unsigned(seconds)
				uptime_builder.add_byte(`.`)
				uptime_builder.add_radix(hundredths, 10, 2)
			}
			uptime_builder.add_byte(`\n`)
			return lib.finish_text(*uptime_builder)
		}
		.livepatch { return livepatch_status() }
		.bootlog {
			return kprint.bootlog_snapshot()
		}
		.version {
			// Match uname's host identity and Linux-compatible UTS namespaces.
			in_container := utsnet.in_own_uts_namespace()
			sysname := if in_container { 'Linux' } else { 'Vinix' }
			release := if in_container { linux_compat_release } else { uname_release }
			// Freed by read(), as every generated text is.
			text := '${sysname} version ${release} (vinix) #1 SMP\n' @[freed]
			return text
		}
		.ostype {
			return if utsnet.in_own_uts_namespace() { 'Linux\n' } else { 'Vinix\n' }
		}
		.osrelease {
			return if utsnet.in_own_uts_namespace() { linux_compat_release_line } else { uname_release_line }
		}
		.cmdline {
			return proc.process_command_line(this.pid)
		}
		.comm {
			if this.tid != 0 {
				return text_with_ending(proc.thread_command(this.pid, this.tid), `\n`)
			}
			return text_with_ending(proc.process_command(this.pid), `\n`)
		}
		.process_stat {
			return proc.process_stat_line(this.pid, this.tid, unsafe { &proc.Namespace(this.view) })
		}
		.statm {
			// Linux's first two fields: the size of the address space and what
			// of it is resident.
			counted := process_memory(this.pid)
			mut statm_builder := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
			unsafe { *statm_builder = lib.new_text(64) }
			statm_builder.add_unsigned(counted.mapped / page_size)
			statm_builder.add_byte(` `)
			statm_builder.add_unsigned(counted.resident / page_size)
			statm_builder.add(' 0 0 0 0 0\n')
			return lib.finish_text(*statm_builder)
		}
		.status {
			return proc.process_status_text(this.pid, this.tid, unsafe { &proc.Namespace(this.view) })
		}
		.cpuinfo {
			return cpuinfo_text()
		}
		.machine_stat {
			return machine_stat_text()
		}
		.activity_io {
			return proc.machine_io_text()
		}
		.activity_gpu {
			return drm.activity_text()
		}
		.process_io {
			return proc.process_io_text(this.pid)
		}
		.fdinfo {
			return fdinfo_text(this.pid, this.fdnum)
		}
		.net_dev {
			if net_dev_snapshot != unsafe { nil } { return net_dev_snapshot() }
			return 'Inter-|   Receive                                                |  Transmit\n face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed\n'
		}
		.net_tcp {
			if net_tcp_snapshot != unsafe { nil } {
				return net_tcp_snapshot()
			}
			return '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n'
		}
		.net_tcp6 {
			if net_tcp6_snapshot != unsafe { nil } { return net_tcp6_snapshot() }
			return '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n'
		}
		.net_if_inet6 {
			if net_if_inet6_snapshot != unsafe { nil } { return net_if_inet6_snapshot() }
			return ''
		}
		.filesystems {
			// The `nodev` column matters: a container runtime skips those when
			// choosing what to mount for a rootfs.
			if btrfs_mount != unsafe { nil } {
				return 'nodev\ttmpfs\nnodev\tproc\nnodev\tsysfs\nnodev\tdevtmpfs\nnodev\tcgroup2\nnodev\tdevpts\nnodev\toverlay\n\text2\n\text4\n\tbtrfs\n'
			}
			return 'nodev\ttmpfs\nnodev\tproc\nnodev\tsysfs\nnodev\tdevtmpfs\nnodev\tcgroup2\nnodev\tdevpts\nnodev\toverlay\n\text2\n\text4\n'
		}
		.self_mounts, .mounts {
			pid := if this.kind == .self_mounts { proc.current_thread().process.pid } else { this.pid }
			return mounts_text(pid)
		}
		.mountinfo {
			return mountinfo_text(this.pid)
		}
		.mountstats {
			return ''
		}
		.maps {
			return maps_text(this.pid, false)
		}
		.limits {
			return proc.process_limits_text(this.pid)
		}
		.auxv {
			mut bytes := proc.process_auxv(this.pid)
			text := bytes.bytestr()
			unsafe { bytes.free() }
			return text
		}
		.smaps {
			return maps_text(this.pid, true)
		}
		.oom_score_adj {
			mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
			unsafe { *text = lib.new_text(16) }
			text.add_decimal(proc.process_oom_score_adj(this.pid))
			text.add_byte(`\n`)
			return text.str()
		}
		.setgroups {
			return proc.setgroups_text(this.pid)
		}
		.uid_map {
			return proc.id_map_text(this.pid, false)
		}
		.gid_map {
			return proc.id_map_text(this.pid, true)
		}
		.loginuid, .sessionid, .seat_session {
			mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
			unsafe { *text = lib.new_text(16) }
			login_uid, login_session := proc.login_identity(this.pid)
			text.add_decimal(i64(match this.kind {
				.loginuid { login_uid }
				.sessionid { login_session }
				else { proc.seat_session() }
			}))
			text.add_byte(`\n`)
			return text.str()
		}
		.process_cgroup {
			return process_cgroup_text(this.pid, false)
		}
		.process_cgroup_identity {
			return process_cgroup_text(this.pid, true)
		}
		.environ {
			return ''
		}
		.securelevel {
			mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
			unsafe { *text = lib.new_text(8) }
			text.add_decimal(i64(security.securelevel()))
			text.add_byte(`\n`)
			return text.str()
		}
		.security_audit {
			return security.audit_text()
		}
		.security_events {
			return security.events_text()
		}
		else {
			return ''
		}
	}
}

// `owned` with one byte after it, as a new string; `owned` is freed.
fn text_with_ending(owned string, ending u8) string {
	// Formatting helpers borrow this builder; str() returns independent owned bytes.
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(owned.len + 1) }
	text.add(owned)
	text.add_byte(ending)
	unsafe { owned.free() }
	return text.str()
}

fn machine_stat_text() string {
	count := numa.cpu_count()
	now_ns := proc.cpu_time_now_ns()
	mut user := u64(0)
	mut system := u64(0)
	mut idle := u64(0)
	for i := 0; i < count; i++ {
		u, s, d := proc.machine_cpu_times(i, now_ns)
		user += u
		system += s
		idle += d
	}
	// Formatting helpers borrow the stack builder; finish_text returns owned bytes.
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(count * 128 + 256) }
	text.add('cpu ')
	add_cpu_stat_fields(mut text, user, system, idle)
	for i := 0; i < count; i++ {
		text.add('cpu')
		text.add_unsigned(u64(i))
		text.add_byte(` `)
		u, s, d := proc.machine_cpu_times(i, now_ns)
		add_cpu_stat_fields(mut text, u, s, d)
	}
	seconds := time.monotonic_ns() / 1000000000
	boot := (realtime_clock.tv_sec - i64(seconds))
	text.add('intr 0\nctxt 0\nbtime ')
	text.add_decimal(boot)
	text.add('\nprocesses ')
	text.add_decimal(i64(proc.process_count()))
	text.add('\nprocs_running 1\nprocs_blocked 0\n')
	return lib.finish_text(*text)
}

// Linux procfs reports USER_HZ=100, as process stat and times(2) do.
fn add_cpu_stat_fields(mut text lib.Text, user u64, system u64, idle u64) {
	text.add_unsigned(user / 10000000)
	text.add(' 0 ')
	text.add_unsigned(system / 10000000)
	text.add_byte(` `)
	text.add_unsigned(idle / 10000000)
	text.add(' 0 0 0 0 0 0\n')
}

// The files that say where a process keeps things; see proc.may_inspect.
fn (this &ProcFSResource) shows_layout() bool {
	return match this.kind {
		.maps, .smaps, .auxv, .process_io, .fdinfo { true }
		else { false }
	}
}

// Virtual filesystem files have a poll operation even when their contents
// need no wait. Keep them distinct from ordinary files for epoll admission.
fn (mut this ProcFSResource) poll_status(_access int) int {
	return 0x145 // IN | OUT | RDNORM | WRNORM
}

fn read_boot_id(buf voidptr, loc u64, count u64) ?i64 {
	mut line := [37]u8{}
	if loc >= u64(line.len) || count == 0 { return i64(0) }
	id := security.boot_identity() or {
		errno.set(errno.eagain)
		return none
	}
	digits := '0123456789abcdef'
	mut at := 0
	for index, byte in id {
		if index == 4 || index == 6 || index == 8 || index == 10 {
			line[at] = `-`
			at++
		}
		line[at] = digits[byte >> 4]
		line[at + 1] = digits[byte & 0x0f]
		at += 2
	}
	line[at] = `\n`
	remaining := u64(line.len) - loc
	actual := if count < remaining { count } else { remaining }
	unsafe { C.memcpy(buf, &line[loc], actual) }
	return i64(actual)
}

fn (mut this ProcFSResource) read(_handle voidptr, buf voidptr, loc u64, count u64) ?i64 {
	if stat.isdir(this.stat.mode) {
		errno.set(errno.eisdir)
		return none
	}
	if this.kind == .slabinfo {
		return slabinfo_read(buf, loc, count)
	}
	if this.kind == .installed_slot {
		return read_prepared_slot(buf, loc, count)
	}
	if this.kind == .memfd_noexec {
		return memfd_policy_read(buf, loc, count)
	}
	if this.kind == .boot_id {
		return read_boot_id(buf, loc, count)
	}
	if (this.kind == .allocstart || this.kind == .allocsites)
		&& !proc.may_read_kernel_diagnostics() {
		errno.set(errno.eacces)
		return none
	}
	if (this.kind == .security_audit || this.kind == .security_events)
		&& !security.audit_may_read() {
		errno.set(errno.eacces)
		return none
	}
	if this.shows_layout() && !proc.may_inspect(this.pid) {
		errno.set(errno.eacces)
		return none
	}
	// As on Linux, an entry for a descriptor closed since it was listed reads
	// as gone rather than empty.
	if this.kind == .fdinfo && !fdinfo_descriptor_open(this.pid, this.fdnum) {
		errno.set(errno.enoent)
		return none
	}
	if (this.kind == .bootlog || this.kind == .maps || this.kind == .smaps || this.kind == .net_tcp || this.kind == .net_dev
		|| this.kind == .security_audit || this.kind == .security_events || this.kind == .net_tcp6 || this.kind == .net_if_inet6 || this.kind == .fdinfo)
		&& _handle != unsafe { nil } {
		return this.snapshot_read(_handle, buf, loc, count)
	}

	text := match this.kind {
		.task_syscall { proc.syscall_sample_text(this.pid, this.tid, this.task_sample_identity)? }
		.task_user_stack { proc.user_stack_sample_text(this.pid, this.tid, this.task_sample_identity)? }
		else { this.contents() }
	}
	// Every kind but the stored ones makes its text afresh for each read, and
	// it is only needed until copied out.
	defer {
		if this.kind != .text && this.kind != .sysctl {
			unsafe { text.free() }
		}
	}
	if loc >= u64(text.len) {
		return i64(0)
	}
	mut actual_count := count
	if actual_count > u64(text.len) - loc {
		actual_count = u64(text.len) - loc
	}
	unsafe { C.memcpy(buf, &u8(text.str) + loc, actual_count) }
	return i64(actual_count)
}

fn (mut this ProcFSResource) write(_handle voidptr, buf voidptr, loc u64, count u64) ?i64 {
	// A write must change the advertised state or return an error. User-id
	// remapping and setgroups namespace policy are not implemented; never let
	// a runtime infer that writing these files established isolation.
	match this.kind {
		.livepatch { return livepatch_write(buf, loc, count) }
		.memfd_noexec {
			return memfd_policy_write(buf, loc, count)
		}
		.oom_score_adj {
			// Read in place: copying the bytes out, into a string and a
			// trimmed string left all three behind on every write.
			if count == 0 {
				return i64(0)
			}
			written := unsafe { tos(&u8(buf), int(count)) }
			trimmed := written.trim_space()
			value := trimmed.int()
			unsafe { trimmed.free() }
			proc.set_process_oom_score_adj(this.pid, value)
			return i64(count)
		}
		.securelevel {
			if count == 0 {
				return i64(0)
			}
			if count > u64(security.securelevel_write_max) {
				errno.set(errno.einval)
				return none
			}
			written := unsafe { tos(&u8(buf), int(count)) }
			value, valid := security.parse_securelevel_value(written)
			if !valid {
				errno.set(errno.einval)
				return none
			}
			security.set_securelevel(value) or { return none }
			return i64(count)
		}
		.uid_map, .gid_map {
			// One "inside outside count" line; proc.write_id_map decides.
			if count == 0 || count > 64 {
				errno.set(errno.einval)
				return none
			}
			written := unsafe { tos(&u8(buf), int(count)) }
			mut values := [3]i64{}
			mut fields := 0
			mut value := i64(-1)
			for c in written {
				if c >= `0` && c <= `9` {
					value = if value < 0 { i64(c - `0`) } else { value * 10 + i64(c - `0`) }
					if value > 4294967295 { errno.set(errno.einval); return none }
				} else if c == ` ` || c == `\t` || c == `\n` {
					if value >= 0 {
						if fields == 3 { errno.set(errno.einval); return none }
						values[fields] = value
						fields++
						value = -1
					}
				} else {
					errno.set(errno.einval)
					return none
				}
			}
			if value >= 0 {
				if fields == 3 { errno.set(errno.einval); return none }
				values[fields] = value
				fields++
			}
			if fields != 3 {
				errno.set(errno.einval)
				return none
			}
			proc.write_id_map(this.pid, this.kind == .gid_map, values[0], values[1], values[2])?
			return i64(count)
		}
		.setgroups {
			if count == 0 || count > 16 {
				errno.set(errno.einval)
				return none
			}
			written := unsafe { tos(&u8(buf), int(count)) }
			word := written.trim_space()
			deny := word == 'deny'
			allow := word == 'allow'
			unsafe { word.free() }
			if !deny && !allow {
				errno.set(errno.einval)
				return none
			}
			proc.write_setgroups(this.pid, deny)?
			return i64(count)
		}
		.security_events {
			// A trusted service reporting a decision of its own:
			// "<pid> <0 allowed|1 denied> <label>", one line.
			if !security.event_may_report() {
				errno.set(errno.eperm)
				return none
			}
			if count < 5 || count > 128 {
				errno.set(errno.einval)
				return none
			}
			bytes := unsafe { &u8(buf) }
			mut at := u64(0)
			mut pid := 0
			for at < count && unsafe { bytes[at] } >= `0` && unsafe { bytes[at] } <= `9` && pid < 100000000 {
				pid = pid * 10 + int(unsafe { bytes[at] } - `0`)
				at++
			}
			if at == 0 || at + 3 >= count || unsafe { bytes[at] } != ` `
				|| (unsafe { bytes[at + 1] } != `0` && unsafe { bytes[at + 1] } != `1`)
				|| unsafe { bytes[at + 2] } != ` ` {
				errno.set(errno.einval)
				return none
			}
			denied := unsafe { bytes[at + 1] } == `1`
			mut length := count - at - 3
			if length > 0 && unsafe { bytes[count - 1] } == `\n` {
				length--
			}
			// A view of the caller's bytes: event_report copies what it keeps.
			label := unsafe { tos(bytes + at + 3, int(length)) }
			security.event_report(pid, denied, label)
			return i64(count)
		}
		.loginuid, .seat_session {
			// One decimal number. /proc/self/loginuid starts the caller's
			// login session; /proc/sys/kernel/seat_session says which login
			// session holds the seat. See proc/login.v.
			if count == 0 || count > 16 {
				errno.set(errno.einval)
				return none
			}
			mut value := u64(0)
			mut digits := 0
			for i := u64(0); i < count; i++ {
				ch := unsafe { (&u8(buf))[i] }
				if ch == `\n` && i == count - 1 {
					break
				}
				if ch < `0` || ch > `9` {
					errno.set(errno.einval)
					return none
				}
				value = value * 10 + u64(ch - `0`)
				digits++
			}
			if digits == 0 || value > u64(0xffffffff) {
				errno.set(errno.einval)
				return none
			}
			if this.kind == .loginuid {
				proc.start_login_session(this.pid, u32(value))?
				security.event(security.event_login, false, value, 'login')
				return i64(count)
			}
			if !security.permitted(security.system_seat_set) {
				errno.set(errno.eperm)
				return none
			}
			proc.set_seat_session(u32(value))
			security.event(security.event_seat, false, value, 'seat-given')
			return i64(count)
		}
		.sysrq_trigger {
			// Of the magic SysRq commands only 't', the task dump, is here.
			if count > 0 && unsafe { *&u8(buf) } == `t` {
				proc.dump_tasks()
			}

			return i64(count)
		}
		.sysctl {
			// The text it replaces stays: read() copies from it unlocked.
			if count == 0 {
				return i64(0)
			}
			written := unsafe { tos(&u8(buf), int(count)) }
			this.text = written.clone()
			this.stat.size = u64(this.text.len)
			return i64(count)
		}
		else {
			errno.set(errno.eperm)
			return none
		}
	}
}

fn (mut this ProcFSResource) ioctl(handle voidptr, request u64, argp voidptr) ?int {
	return resource.default_ioctl(handle, request, argp)
}

fn (mut this ProcFSResource) mmap(_handle voidptr, _page u64, _flags int) voidptr {
	return unsafe { nil }
}

fn (mut this ProcFSResource) grow(_handle voidptr, new_size u64) ? {
	// Opening a writable knob with O_TRUNC -- `echo 0 > file`, or a container
	// runtime setting a sysctl -- truncates it first. That is not a request to
	// resize anything; the write that follows replaces the value.
	match this.kind {
		.sysctl {
			if new_size == 0 {
				this.text = ''
				this.stat.size = 0
			}
			return
		}
		.oom_score_adj, .uid_map, .gid_map, .setgroups, .loginuid, .seat_session, .security_events,
		.sysrq_trigger, .memfd_noexec, .livepatch {
			return
		}
		else {
			errno.set(errno.eperm)
			return none
		}
	}
}

// A list of mappings is read in pieces, and made afresh for every piece it
// changed under the reader: a piece could begin in other lines than the last
// one ended in, and a reader going through smaps a kilobyte at a time, as
// musl's stdio does, found the numbers of another mapping under the one it
// looked for. Each open file reads one text, made when it starts at the
// beginning, as Linux's seq_file does.
fn (mut this ProcFSResource) snapshot_read(handle voidptr, buf voidptr, loc u64, count u64) ?i64 {
	this.l.acquire()
	mut index := this.snapshot_index(handle)
	if index < 0 || loc == 0 {
		this.l.release()
		fresh := this.contents()
		this.l.acquire()
		index = this.snapshot_index(handle)
		if index < 0 {
			this.snapshots << ProcFSSnapshot{
				handle: handle
				text:   fresh
			}
			index = this.snapshots.len - 1
		} else {
			unsafe { this.snapshots[index].text.free() }
			this.snapshots[index].text = fresh
		}
	}
	defer {
		this.l.release()
	}
	text := this.snapshots[index].text
	if loc >= u64(text.len) {
		return i64(0)
	}
	mut actual_count := count
	if loc + actual_count > u64(text.len) {
		actual_count = u64(text.len) - loc
	}
	unsafe { C.memcpy(buf, &u8(text.str) + loc, actual_count) }
	return i64(actual_count)
}

fn (this &ProcFSResource) snapshot_index(handle voidptr) int {
	for i, snapshot in this.snapshots {
		if snapshot.handle == handle {
			return i
		}
	}
	return -1
}

fn (mut this ProcFSResource) unref(_handle voidptr) ? {
	// A closed file's text goes with it.
	if _handle != unsafe { nil } && this.snapshots.len > 0 {
		this.l.acquire()
		index := this.snapshot_index(_handle)
		if index >= 0 {
			unsafe { this.snapshots[index].text.free() }
			this.snapshots.delete(index)
		}
		this.l.release()
	}
	if !katomic.dec(mut &this.refcount) {
		unsafe {
			this.text.free()
			this.snapshots.free()
		}
		// Lockless metadata readers may still hold the node's resource. Its
		// namespace reference is released by the node reaper, after its owners.
		free_after_grace(this.box)
		free_after_grace(this)
	}
}

fn (mut this ProcFSResource) link(_handle voidptr) ? {
	katomic.inc(mut &this.stat.nlink)
}

fn (mut this ProcFSResource) unlink(_handle voidptr) ? {
	katomic.dec(mut &this.stat.nlink)
}

fn (mut this ProcFSResource) filesystem_stat() resource.FileSystemStat {
	return resource.FileSystemStat{
		@type:   0x9fa0 // PROC_SUPER_MAGIC
		bsize:   page_size
		blocks:  0
		bfree:   0
		bavail:  0
		files:   0
		ffree:   0
		namelen: 255
		frsize:  page_size
	}
}

// The pages the kernel heap holds: every size class's, and those of
// allocations too large for any class.
fn heap_pages() u64 {
	mut pages := memory.heap_big_pages()
	classes := memory.heap_classes()
	for class in classes {
		pages += class.pages
	}
	unsafe { classes.free() }
	return pages
}

// /proc/slabinfo: each heap size class, what is allocated from it and the
// pages it holds, then the allocations too large for any class. A count that
// only grows while processes come and go is a leak, and its size says where.
fn C.alloc_track_start()
fn C.alloc_track_dump(buf &char, cap u64, min_count u64) u64

fn slabinfo_read(buf voidptr, loc u64, count u64) ?i64 {
	$if xnu_zone ? {
		errno.set(errno.eopnotsupp)
		return none
	}
	// Explicit caller-frame storage: no class array, Text buffer or returned
	// string may allocate while observing the allocator. Nothing escapes this
	// synchronous read. Shards are still sampled under their individual locks.
	classes := unsafe { &memory.HeapClass(C.vinix_stack_alloc(18 * sizeof(memory.HeapClass))) }
	n := memory.heap_classes_into(classes, 18)
	if n < 0 {
		errno.set(errno.eio)
		return none
	}
	mut output := unsafe { &slabreport.Writer(C.vinix_stack_alloc(sizeof(slabreport.Writer))) }
	unsafe { *output = slabreport.writer(buf, loc, count) }
	output.header()
	for i in 0 .. n {
		class := unsafe { classes[i] }
		output.class(class.size, class.live, class.pages)
	}
	output.footer(memory.heap_big_pages(), memory.heap_written_after_free())
	return i64(output.count())
}

// What a process maps and has resident; see mmap.process_memory. The table
// lock keeps the process from being freed meanwhile, and the pagemap is
// counted without waiting for its own lock, so a busy process reads as empty
// once rather than as a deadlock.
fn process_memory(pid int) mmap.ProcessMemory {
	proc.lock_table()
	defer {
		proc.unlock_table()
	}
	process := proc.process_at(pid)
	if process == unsafe { nil } {
		return mmap.ProcessMemory{}
	}
	return mmap.process_memory(process.pagemap) or { mmap.ProcessMemory{} }
}

// /proc/<pid>/maps, and with `detailed` smaps: every mapping of the process
// as Linux lists it. glibc finds the main thread's stack in maps for
// pthread_getattr_np(), and redis will not start without smaps: it checks
// there that a page its child shares after fork counts as shared and dirty.
fn maps_text(pid int, detailed bool) string {
	mut list := []mmap.MappingInfo{}
	mut brk_base := u64(0)
	mut brk_current := u64(0)
	mut stack_end := u64(0)
	mut exe_node := &VFSNode(unsafe { nil })
	// The page map is only waited for a little at a time, with the process
	// table let go of in between.
	for _ in 0 .. 50 {
		proc.lock_table()
		process := proc.process_at(pid)
		if process == unsafe { nil } || !proc.may_inspect_locked(process) {
			proc.unlock_table()
			return ''
		}
		if process.pagemap != unsafe { nil } {
			brk_base = katomic.load(&process.pagemap.brk_base)
			brk_current = katomic.load(&process.pagemap.brk_current)
		}
		stack_end = process.stack_end
		exe_node = unsafe { &VFSNode(process.exe_node) }
		got := mmap.mappings(process.pagemap, detailed) or {
			proc.unlock_table()
			continue
		}
		proc.unlock_table()
		list = unsafe { got }
		break
	}
	defer {
		mmap.release_mappings(mut list)
	}

	mut exe_dev := u64(0)
	mut exe_ino := u64(0)
	if exe_node != unsafe { nil } && exe_node.resource != unsafe { nil } {
		exe_dev = exe_node.resource.stat.dev
		exe_ino = exe_node.resource.stat.ino
	}
	// Borrowed synchronously by formatting helpers; the owned bytes are consumed below.
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(list.len * if detailed { 900 } else { 100 }) }
	for info in list {
		line_start := text.len()
		text.add_radix(info.base, 16, 8)
		text.add_byte(`-`)
		text.add_radix(info.end, 16, 8)
		text.add_byte(` `)
		text.add_byte(if info.prot & mmap.prot_read != 0 { `r` } else { `-` })
		text.add_byte(if info.prot & mmap.prot_write != 0 { `w` } else { `-` })
		text.add_byte(if info.prot & mmap.prot_exec != 0 { `x` } else { `-` })
		text.add_byte(if info.shared { `s` } else { `p` })
		text.add_byte(` `)
		text.add_radix(info.offset, 16, 8)
		text.add_byte(` `)
		// st_dev split as glibc's major() and minor() split it.
		text.add_radix(((info.dev >> 8) & 0xfff) | ((info.dev >> 32) & ~u64(0xfff)), 16, 2)
		text.add_byte(`:`)
		text.add_radix((info.dev & 0xff) | ((info.dev >> 12) & ~u64(0xff)), 16, 2)
		text.add_byte(` `)
		text.add_unsigned(info.ino)
		text.add_byte(` `)
		shared_anonymous := info.shared && !info.file && info.ino != 0
		name := if shared_anonymous {
			'/dev/zero (deleted)'
		} else {
			mapping_name(info, exe_node, exe_dev, exe_ino, brk_base, brk_current, stack_end)
		}
		if name.len > 0 {
			// The name starts in the column Linux pads it out to.
			for text.len() < line_start + 72 {
				text.add_byte(` `)
			}
			text.add_byte(` `)
			text.add(name)
			if !shared_anonymous { unsafe { name.free() } }
		}
		text.add_byte(`\n`)
		if detailed {
			add_smaps_details(mut text, info)
		}
	}
	return lib.finish_text(*text)
}

// What names a mapping, as a string of its own: the file it maps, or what
// Linux calls the program's break and its first thread's stack. Empty for
// anonymous memory.
fn mapping_name(info mmap.MappingInfo, exe_node &VFSNode, exe_dev u64, exe_ino u64, brk_base u64, brk_current u64, stack_end u64) string {
	if info.handle != unsafe { nil } {
		handle := unsafe { &file.Handle(info.handle) }
		if handle.node != unsafe { nil } {
			return pathname(unsafe { &VFSNode(handle.node) })
		}
	}
	// The program and its interpreter are mapped by exec, with no open file
	// to name them; the program is known by its inode.
	if info.file && exe_node != unsafe { nil } && info.dev == exe_dev && info.ino == exe_ino {
		return pathname(exe_node)
	}
	if info.brk && brk_current > brk_base && info.base < brk_current {
		return '[heap]'.clone()
	}
	if stack_end != 0 && info.end == stack_end {
		return '[stack]'.clone()
	}
	return ''
}

fn add_smaps_details(mut text lib.Text, info mmap.MappingInfo) {
	resident := info.resident / 1024
	shared := info.shared_resident / 1024
	private := resident - shared
	// Anonymous memory is dirty once it is there; what a file mapping holds is
	// counted as the file's, and clean.
	anonymous := !info.file
	add_smaps_line(mut text, 'Size:', (info.end - info.base) / 1024)
	add_smaps_line(mut text, 'KernelPageSize:', page_size / 1024)
	add_smaps_line(mut text, 'MMUPageSize:', page_size / 1024)
	add_smaps_line(mut text, 'Rss:', resident)
	add_smaps_line(mut text, 'Pss:', info.share / 1024)
	add_smaps_line(mut text, 'Pss_Dirty:', if anonymous { info.share / 1024 } else { u64(0) })
	add_smaps_line(mut text, 'Shared_Clean:', if anonymous { u64(0) } else { shared })
	add_smaps_line(mut text, 'Shared_Dirty:', if anonymous { shared } else { u64(0) })
	add_smaps_line(mut text, 'Private_Clean:', if anonymous { u64(0) } else { private })
	add_smaps_line(mut text, 'Private_Dirty:', if anonymous { private } else { u64(0) })
	add_smaps_line(mut text, 'Referenced:', resident)
	add_smaps_line(mut text, 'Anonymous:', if anonymous { resident } else { u64(0) })
	for name in ['KSM:', 'LazyFree:', 'AnonHugePages:', 'ShmemPmdMapped:', 'FilePmdMapped:',
		'Shared_Hugetlb:', 'Private_Hugetlb:', 'Swap:', 'SwapPss:', 'Locked:']! {
		add_smaps_line(mut text, name, 0)
	}
	text.add('THPeligible:    0\nVmFlags:')
	if info.prot & mmap.prot_read != 0 {
		text.add(' rd')
	}
	if info.prot & mmap.prot_write != 0 {
		text.add(' wr')
	}
	if info.prot & mmap.prot_exec != 0 {
		text.add(' ex')
	}
	if info.shared {
		text.add(' sh')
	}
	text.add(' mr mw me\n')
}

// `name` padded to sixteen columns and `kb` right-aligned in eight after it,
// as Linux lays out a line of smaps.
fn add_smaps_line(mut text lib.Text, name string, kb u64) {
	text.add(name)
	mut width := name.len
	mut digits := 1
	for rest := kb / 10; rest > 0; rest /= 10 {
		digits++
	}
	for width < 16 + 8 - digits {
		text.add_byte(` `)
		width++
	}
	text.add_unsigned(kb)
	text.add(' kB\n')
}

// ── Rebuilding the tree ──────────────────────────────────────────────────────

// True when the node resolves per reading thread: /proc/self and
// /proc/thread-self.
pub fn procfs_is_dynamic_link(node &VFSNode) bool {
	if node == unsafe { nil } || node.resource == unsafe { nil } || !is_procfs_resource(node.resource) {
		return false
	}
	link := unsafe { &ProcFSResource(node.resource) }
	return link.kind == .self_link || link.kind == .thread_self_link
}

// Where /proc/self or /proc/thread-self leads for the thread reading it.
pub fn procfs_dynamic_link_target(node &VFSNode) string {
	current := proc.current_thread()
	if current == unsafe { nil } || unsafe { current.process == nil } {
		return ''
	}
	// The reader as the tree the link is in numbers it. A runtime inside a new
	// pid namespace still reads the /proc it started with until it mounts the
	// namespace's own, and there it is known by its kernel pid. A reader that
	// tree cannot see has no self in it.
	link := unsafe { &ProcFSResource(node.resource) }
	view := unsafe { &proc.Namespace(link.view) }
	pid := proc.pid_in(current.process, view)
	if pid <= 0 {
		return ''
	}
	// Made on every walk through the link, so without the string an
	// interpolated number leaves behind; the caller frees it.
	// Borrowed synchronously by formatting helpers; the owned bytes are consumed below.
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(40) }
	// Relative to this procfs root, including alternate mounts and chroots.
	text.add_decimal(i64(pid))
	if link.kind == .thread_self_link {
		text.add('/task/')
		text.add_decimal(i64(proc.tid_in(current, view)))
	}
	return lib.finish_text(*text)
}

// Kept for callers that only need /proc/self.
pub fn procfs_self_target() string {
	current := proc.current_thread()
	if current == unsafe { nil } || unsafe { current.process == nil } {
		return ''
	}
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(24) }
	text.add_decimal(i64(proc.own_pid(current.process)))
	return text.str()
}

// Bring a procfs directory up to date with the process table. Called from path
// resolution and from readdir, and a no-op for every other filesystem.
pub fn procfs_refresh(node &VFSNode) {
	procfs_refresh_named(node, '')
}

// The same for a lookup of `name` in it; '' is a listing.
fn procfs_refresh_named(node &VFSNode, name string) {
	if node == unsafe { nil } || node.resource == unsafe { nil }
		|| !is_procfs_resource(node.resource) { return }
	procfs_lock.acquire()
	defer { procfs_lock.release() }
	procfs_refresh_named_locked(node, name)
}

// The caller holds procfs_lock, including while it copies the child pointers
// produced by this refresh. A map's value storage can move on any insertion.
fn procfs_refresh_named_locked(node &VFSNode, name string) {
	if unsafe { procfs_root == 0 } || node == unsafe { nil } {
		return
	}
	mut target := unsafe { node }
	if target.resource == unsafe { nil } || !stat.isdir(target.resource.stat.mode) {
		return
	}
	if voidptr(target.filesystem) == unsafe { nil } || target.children == unsafe { nil } {
		return
	}
	if !is_procfs_resource(target.resource) {
		return
	}
	mut directory := unsafe { &ProcFSResource(target.resource) }
	if target.removed { return }

	if directory.lazy && !directory.populated {
		if name.len > 0 {
			add_process_entry(mut target, directory.pid, name, directory.tid == 0)
			return
		}
		directory.populated = true
		if directory.tid == 0 {
			populate_process_directory(mut target, directory.pid)
		} else {
			add_process_entries(mut target, directory.pid)
		}
		return
	}

	if voidptr(target) == voidptr(procfs_root) || (directory.view != unsafe { nil }
		&& directory.pid == 0) {
		refresh_process_directories(mut target, directory.view)
	} else if directory.tid == 0 && directory.pid != 0 {
		if target.name == 'task' {
			refresh_thread_directories(mut target, directory.pid)
		} else if target.name == 'fd' {
			refresh_fd_directory(mut target, directory.pid)
		} else if target.name == 'fdinfo' {
			refresh_fdinfo_directory(mut target, directory.pid)
		} else if target.name == 'ns' {
			refresh_ns_directory(mut target, directory.pid)
		}
	}
}

// Called for every name looked up in a procfs directory. The descriptor and
// namespace directories, and a process' exe, cwd and root links, change under
// a process that is already listed, so they are brought up to date on each
// lookup. Cached process roots are checked against registration. A cached task
// is validated on its own: a bulk thread-list snapshot can temporarily omit
// live siblings while the list lock is busy.
fn procfs_lookup_refresh_locked(node &VFSNode, name string) {
	if unsafe { procfs_root == 0 } || node == unsafe { nil } || node.removed || node.resource == unsafe { nil }
		|| node.children == unsafe { nil } || !is_procfs_resource(node.resource) {
		return
	}
	directory := unsafe { &ProcFSResource(node.resource) }
	if directory.pid == 0 && (voidptr(node) == voidptr(procfs_root)
		|| directory.view != unsafe { nil }) && name.len > 0 && name[0] >= `0`
		&& name[0] <= `9` && name in node.children {
		child := unsafe { node.children[name] }
		if child != unsafe { nil } && is_procfs_resource(child.resource) {
			process := unsafe { &ProcFSResource(child.resource) }
			if process.kind == .directory && process.pid > 0 && process.tid == 0
				&& !proc.task_attached(process.pid, process.pid) {
				drop_procfs_directory(mut unsafe { node }, child)
			}
		}
		return
	}
	if directory.pid != 0 && directory.tid == 0 && node.name == 'task'
		&& name in node.children {
		child := unsafe { node.children[name] }
		if child != unsafe { nil } && is_procfs_resource(child.resource) {
			task := unsafe { &ProcFSResource(child.resource) }
			if task.kind == .directory && task.pid == directory.pid && task.tid > 0
				&& !proc.task_attached(task.pid, task.tid) {
				drop_procfs_directory(mut unsafe { node }, child)
			}
		}
		return
	}
	if directory.pid != 0 && (node.name == 'fd' || node.name == 'fdinfo' || node.name == 'ns') {
		procfs_refresh_named_locked(node, '')
		return
	}
	if directory.pid != 0 && (name == 'syscall' || name == 'user_stack') && name in node.children {
		child := unsafe { node.children[name] }
		entry := unsafe { &ProcFSResource(child.resource) }
		if entry.task_sample_identity != proc.sample_task_identity(directory.pid, directory.tid) {
			drop_procfs_directory(mut unsafe { node }, child)
			add_process_entry(mut unsafe { node }, directory.pid, name, false)
		}
		return
	}
	// A process directory is filled in as it is used; do that before looking
	// at what it holds.
	if name !in node.children {
		procfs_refresh_named_locked(node, name)
	}
	if directory.pid != 0 && (name == 'exe' || name == 'cwd' || name == 'root')
		&& name in node.children {
		mut link := unsafe { node.children[name] }
		match name {
			'exe' {
				link.magic_target = process_exe_node(directory.pid)
				set_link_text(mut link, exe_link_text(directory.pid, link.magic_target))
			}
			'cwd' {
				link.magic_target = process_cwd_node(directory.pid)
				if link.magic_target != unsafe { nil } {
					set_link_text(mut link, pathname(link.magic_target))
				}
			}
			else {
				link.magic_target = process_root_node(directory.pid)
				if link.magic_target != unsafe { nil } {
					set_link_text(mut link, pathname(link.magic_target))
				}
			}
		}
	}
}

// Refresh and copy a directory's child under the same lock. Never pass a map
// value-storage pointer to the path walker: another procfs lookup can grow or
// compact that map as soon as this lock is released. Pruned nodes receive the
// removed-node grace period, so the copied node remains safe to reduce after
// unlocking, including when reduction recursively follows a symlink.
fn lookup_child(node &VFSNode, name string) &VFSNode {
	// /sys loses entries too, under a lock of its own.
	if is_sysfs_resource(node.resource) {
		return sysfs_lookup_child(node, name)
	}
	protected := is_procfs_resource(node.resource)
	if protected { procfs_lock.acquire() }
	defer { if protected { procfs_lock.release() } }
	if protected { procfs_lookup_refresh_locked(node, name) }
	if name !in node.children { return unsafe { nil } }
	child := unsafe { node.children[name] }
	return child
}

// Procfs listings copy child pointers, then borrow each retained node's name.
// Other filesystems keep their existing owned-key listing. Resolving redirects
// and mounts happens after unlocking, never while holding procfs_lock.
fn directory_snapshot(node &VFSNode) ([]string, []&VFSNode) {
	if is_sysfs_resource(node.resource) {
		return sysfs_directory_snapshot(node)
	}
	if !is_procfs_resource(node.resource) {
		return node.children.keys(), []&VFSNode{}
	}
	procfs_lock.acquire()
	defer { procfs_lock.release() }
	procfs_refresh_named_locked(node, '')
	return []string{}, node.children.values()
}

// What a process' exe link says: the path, as the reader sees it, of the file
// the process runs, or the path it was run by when there is no such file.
// Made in one go: setting the one and then the other, as this was, left one
// of them behind on every lookup of a program run by another name, such as
// through a symlink.
fn exe_link_text(pid int, exe &VFSNode) string {
	if exe != unsafe { nil } {
		return pathname(exe)
	}
	return proc.process_program(pid)
}

// Give a link freshly made text, keeping what it has if that is the same.
// Links are looked up on every path walk through them and nearly always say
// what they said before, so the new copy is the one freed. A changed text
// leaves the old one behind: a readlink on another CPU may be copying it.
fn set_link_text(mut link VFSNode, text string) {
	if link.symlink_target == text {
		unsafe { text.free() }
		return
	}
	link.symlink_target = text
}

fn is_procfs_resource(res &resource.Resource) bool {
	// /proc also hosts openable resources such as vmpressure. Sharing its
	// device number does not give them ProcFSResource's kind/view layout.
	return res is ProcFSResource && res.stat.dev == procfs_dev_id && procfs_dev_id != 0
}

// One directory per live process `view` can see, named by the number it
// gives the process.
fn refresh_process_directories(mut root VFSNode, view voidptr) {
	// Nothing slices these, so growing them frees each outgrown buffer; they
	// were left behind on every lookup in /proc.
	mut live := []int{}
	mut numbers := []int{}
	live.flags |= .noslices
	numbers.flags |= .noslices
	defer {
		unsafe {
			live.free()
			numbers.free()
		}
	}
	viewer := unsafe { &proc.Namespace(view) }
	proc.lock_table()
	for pid := 1; pid < proc.max_pid; pid++ {
		process := proc.process_at(pid)
		if process == unsafe { nil } {
			continue
		}
		number := proc.pid_in(process, viewer)
		if number > 0 {
			live << pid
			numbers << number
		}
	}
	proc.unlock_table()

	for i, pid in live {
		name := numbers[i].str()
		if name in root.children {
			// exec() replaces the program without replacing the process, so
			// the link has to be taken again rather than only created once.
			mut existing := unsafe { root.children[name] }
			if existing != unsafe { nil } && existing.children != unsafe { nil }
				&& 'exe' in existing.children {
				mut exe := unsafe { existing.children['exe'] }
				set_link_text(mut exe, exe_link_text(pid, process_exe_node(pid)))
			}
			unsafe { name.free() }
			continue
		}
		add_process_directory(mut root, pid, name, view)
	}
	prune_directories(mut root, numbers)
}

fn add_process_directory(mut root VFSNode, pid int, name string, view voidptr) {
	mut node := create_node(root.filesystem, root, name, true)
	mut directory := new_procfs_resource(.directory, stat.ifdir | 0o555, pid, 0)
	directory.lazy = true
	directory.view = view
	node.resource = directory.box
	node.create_dotentries(root)
	unsafe {
		root.children[name] = node
		root.resource.stat.nlink++
	}
}

// What a /proc/<pid> directory holds. A listing makes all of it; a lookup
// makes only the entry it names (see add_process_entry()).
fn populate_process_directory(mut node VFSNode, pid int) {
	add_process_entries(mut node, pid)
	add_process_entry(mut node, pid, 'task', true)
}

// What /proc/<pid> and /proc/<pid>/task/<tid> both hold. A thread's
// descriptors, namespaces and mounts are its process', since Vinix threads
// share all three.

const process_entry_names = ['cmdline', 'comm', 'stat', 'statm', 'status', 'syscall', 'user_stack', 'io', 'cgroup', 'cgroup_identity', 'environ',
	'mountinfo', 'mounts', 'mountstats', 'maps', 'smaps', 'auxv', 'limits', 'loginuid', 'sessionid',
	'oom_score_adj', 'uid_map', 'gid_map', 'setgroups', 'root', 'cwd', 'exe', 'fd', 'fdinfo', 'ns', 'attr']

fn add_process_entries(mut node VFSNode, pid int) {
	for name in process_entry_names {
		add_process_entry(mut node, pid, name, false)
	}
}

// Make the entry `name` of a process or thread directory unless it is there
// already, and answer whether such a directory has one. A lookup makes only
// the entry it names. Making them all on the first look gave every process
// anything looked in about thirty nodes of a kilobyte and more each, and
// each of its threads as many again, none of them ever freed: some 400 KB
// for every container a runtime started. `name` is only compared; the nodes
// are named by the literals here.
fn add_process_entry(mut node VFSNode, pid int, name string, is_process bool) bool {
	if name in node.children {
		return true
	}
	match name {
		'cmdline' { add_process_file(mut node, 'cmdline', .cmdline, pid) }
		'comm' { add_process_file(mut node, 'comm', .comm, pid) }
		'stat' { add_process_file(mut node, 'stat', .process_stat, pid) }
		'statm' { add_process_file(mut node, 'statm', .statm, pid) }
		'status' { add_process_file(mut node, 'status', .status, pid) }
		'syscall' { add_process_file(mut node, 'syscall', .task_syscall, pid) }
		'user_stack' { add_process_file(mut node, 'user_stack', .task_user_stack, pid) }
		'io' { add_process_file(mut node, 'io', .process_io, pid) }
		'cgroup' { add_process_file(mut node, 'cgroup', .process_cgroup, pid) }
		'cgroup_identity' { add_process_file(mut node, 'cgroup_identity', .process_cgroup_identity, pid) }
		'environ' { add_process_file(mut node, 'environ', .environ, pid) }
		'mountinfo' { add_process_file(mut node, 'mountinfo', .mountinfo, pid) }
		'mounts' { add_process_file(mut node, 'mounts', .mounts, pid) }
		'mountstats' { add_process_file(mut node, 'mountstats', .mountstats, pid) }
		'maps' { add_process_file(mut node, 'maps', .maps, pid) }
		'smaps' { add_process_file(mut node, 'smaps', .smaps, pid) }
		'auxv' { add_process_file(mut node, 'auxv', .auxv, pid) }
		'limits' { add_process_file(mut node, 'limits', .limits, pid) }
		'loginuid' { add_process_writable(mut node, 'loginuid', .loginuid, pid) }
		'sessionid' { add_process_file(mut node, 'sessionid', .sessionid, pid) }
		'oom_score_adj' { add_process_writable(mut node, 'oom_score_adj', .oom_score_adj, pid) }
		'uid_map' { add_process_writable(mut node, 'uid_map', .uid_map, pid) }
		'gid_map' { add_process_writable(mut node, 'gid_map', .gid_map, pid) }
		'setgroups' { add_process_writable(mut node, 'setgroups', .setgroups, pid) }
		'root' {
			mut root_link := add_process_link(mut node, 'root', pid)
			root_link.magic_target = process_root_node(pid)
			if root_link.magic_target != unsafe { nil } {
				root_link.symlink_target = pathname(root_link.magic_target)
			}
		}
		'cwd' {
			mut cwd_link := add_process_link(mut node, 'cwd', pid)
			cwd_link.magic_target = process_cwd_node(pid)
			if cwd_link.magic_target != unsafe { nil } {
				cwd_link.symlink_target = pathname(cwd_link.magic_target)
			}
		}
		'exe' {
			mut exe := add_process_link(mut node, 'exe', pid)
			exe.magic_target = process_exe_node(pid)
			exe.symlink_target = exe_link_text(pid, exe.magic_target)
		}
		'fd' {
			mut descriptors := add_procfs_directory(mut node, 'fd')
			mut fd_resource := unsafe { &ProcFSResource(descriptors.resource) }
			fd_resource.pid = pid
			refresh_fd_directory(mut descriptors, pid)
		}
		'fdinfo' {
			mut infos := add_procfs_directory(mut node, 'fdinfo')
			mut infos_resource := unsafe { &ProcFSResource(infos.resource) }
			infos_resource.pid = pid
			refresh_fdinfo_directory(mut infos, pid)
		}
		'ns' {
			mut namespaces := add_procfs_directory(mut node, 'ns')
			mut ns_resource := unsafe { &ProcFSResource(namespaces.resource) }
			ns_resource.pid = pid
			refresh_ns_directory(mut namespaces, pid)
		}
		'attr' {
			mut attr := add_procfs_directory(mut node, 'attr')
			add_process_file(mut attr, 'current', .environ, pid)
		}
		'task' {
			if !is_process {
				return false
			}
			mut task := add_procfs_directory(mut node, 'task')
			mut task_resource := unsafe { &ProcFSResource(task.resource) }
			task_resource.pid = pid
			task_resource.view = unsafe { &ProcFSResource(node.resource) }.view
			refresh_thread_directories(mut task, pid)
		}
		else {
			return false
		}
	}
	return true
}

fn add_process_link(mut node VFSNode, name string, pid int) &VFSNode {
	mut link := create_node(node.filesystem, node, name, false)
	link.resource = new_procfs_resource(.symlink, stat.iflnk | 0o777, pid, 0).box
	unsafe {
		node.children[name] = link
	}
	return link
}

// One symlink per open descriptor, named by its number. Chromium's sandbox
// counts these and refuses to start a child that inherited a directory.
fn refresh_fd_directory(mut descriptors VFSNode, pid int) {
	mut live := []int{}
	mut nodes := []&VFSNode{}
	mut texts := []string{}
	defer {
		unsafe {
			live.free()
			nodes.free()
			texts.free()
		}
	}

	// Taken without blocking: this holds the process table and procfs, and a
	// process in the middle of opening a file holds its descriptor table while
	// it goes on to take filesystem locks. A busy table is retried a bounded
	// number of times; if it stays busy the listing is left exactly as it was,
	// since pruning against an empty scan would make every descriptor of a
	// busy multithreaded process vanish from /proc/<pid>/fd for that lookup.
	mut scanned := false
	for attempt := 0; attempt < 4096 && !scanned; attempt++ {
		proc.lock_table()
		mut process := proc.process_at(pid)
		if process == unsafe { nil } {
			proc.unlock_table()
			break
		}
		if process.fds_lock.test_and_acquire() {
			scanned = true
			// Sized first: an array that outgrows its buffer leaves the old one
			// behind, and this runs on every lookup in the directory.
			mut open_count := 0
			for fdnum := 0; fdnum < process.fds.len; fdnum++ {
				if process.fds[fdnum] != unsafe { nil } {
					open_count++
				}
			}
			unsafe {
				live.free()
				nodes.free()
				texts.free()
			}
			live = []int{cap: open_count} @[freed]
			nodes = []&VFSNode{cap: open_count} @[freed]
			texts = []string{cap: open_count} @[freed]
			for fdnum := 0; fdnum < process.fds.len; fdnum++ {
				if process.fds[fdnum] == unsafe { nil } {
					continue
				}
				entry := unsafe { &file.FD(process.fds[fdnum]) }
				if entry.handle == unsafe { nil } || entry.handle.resource == unsafe { nil } {
					continue
				}
				live << fdnum
				if entry.handle.node == unsafe { nil } {
					// Pipes, sockets and the anonymous descriptors have no
					// name. Linux shows their kind and inode instead, and so
					// does this; opening one again by this name is not
					// supported.
					nodes << &VFSNode(unsafe { nil })
					texts << anonymous_descriptor_text(entry.handle.resource)
				} else {
					nodes << unsafe { &VFSNode(entry.handle.node) }
					texts << ''
				}
			}
			process.fds_lock.release()
		}
		proc.unlock_table()
	}
	if !scanned {
		// The process is gone, or its descriptor table stayed busy. Either
		// way what the links lead to may be gone: a closed file's node is
		// freed some seconds on. The listing goes if the process has, and the
		// links stop leading anywhere otherwise, until the next lookup here.
		if proc.process_at(pid) == unsafe { nil } {
			prune_directories(mut descriptors, live)
			return
		}
		for _, child in descriptors.children {
			if child != unsafe { nil } && child.name.len > 0 && child.name[0] >= `0`
				&& child.name[0] <= `9` {
				mut link := unsafe { child }
				link.magic_target = unsafe { nil }
			}
		}
		return
	}

	for index, fdnum in live {
		name := fdnum.str()
		target := nodes[index]
		// A copy of the kind-and-inode text: freeing `texts` frees the strings
		// in it, and the link keeps this one.
		text := if target == unsafe { nil } { texts[index].clone() } else { descriptor_link_text(target) }
		if name in descriptors.children {
			mut existing := unsafe { descriptors.children[name] }
			existing.redir = unsafe { nil }
			existing.magic_target = target
			set_link_text(mut existing, text)
			unsafe { name.free() }
			continue
		}
		// A magic link rather than a stored pathname: following it leads to
		// the file the descriptor is open on, which Chromium relies on when it
		// stats these names through the directory, and which runc relies on
		// when it re-executes itself from a memfd.
		mut link := create_node(descriptors.filesystem, descriptors, name, false)
		link.resource = new_procfs_resource(.symlink, stat.iflnk | 0o700, pid, 0).box
		link.magic_target = target
		link.symlink_target = text
		unsafe {
			descriptors.children[name] = link
		}
	}
	prune_directories(mut descriptors, live)
}

// /proc/<pid>/fdinfo holds one file per open descriptor, made by the scan
// /proc/<pid>/fd makes; what each file says is made when it is read. A busy
// descriptor table leaves the listing as it was.
fn refresh_fdinfo_directory(mut infos VFSNode, pid int) {
	mut live := []int{}
	defer {
		unsafe { live.free() }
	}
	mut scanned := false
	for attempt := 0; attempt < 4096 && !scanned; attempt++ {
		proc.lock_table()
		mut process := proc.process_at(pid)
		if process == unsafe { nil } {
			proc.unlock_table()
			break
		}
		if process.fds_lock.test_and_acquire() {
			scanned = true
			// Sized first, as in refresh_fd_directory().
			mut open_count := 0
			for fdnum := 0; fdnum < process.fds.len; fdnum++ {
				if process.fds[fdnum] != unsafe { nil } {
					open_count++
				}
			}
			unsafe { live.free() }
			live = []int{cap: open_count} @[freed]
			for fdnum := 0; fdnum < process.fds.len; fdnum++ {
				if process.fds[fdnum] == unsafe { nil } {
					continue
				}
				entry := unsafe { &file.FD(process.fds[fdnum]) }
				if entry.handle != unsafe { nil } && entry.handle.resource != unsafe { nil } {
					live << fdnum
				}
			}
			process.fds_lock.release()
		}
		proc.unlock_table()
	}
	if !scanned {
		if proc.process_at(pid) == unsafe { nil } {
			prune_directories(mut infos, live)
		}
		return
	}
	for fdnum in live {
		name := fdnum.str()
		if name in infos.children {
			unsafe { name.free() }
			continue
		}
		mut info := create_node(infos.filesystem, infos, name, false)
		mut info_resource := new_procfs_resource(.fdinfo, stat.ifreg | 0o444, pid, 0)
		info_resource.fdnum = fdnum
		info.resource = info_resource.box
		unsafe {
			infos.children[name] = info
		}
	}
	prune_directories(mut infos, live)
}

// Whether `fdnum` is still open in `pid`. A table that stays busy counts as
// open; the text then says what it can.
fn fdinfo_descriptor_open(pid int, fdnum int) bool {
	for attempt := 0; attempt < 4096; attempt++ {
		proc.lock_table()
		mut process := proc.process_at(pid)
		if process == unsafe { nil } {
			proc.unlock_table()
			return false
		}
		if process.fds_lock.test_and_acquire() {
			present := fdnum >= 0 && fdnum < process.fds.len && process.fds[fdnum] != unsafe { nil }
			process.fds_lock.release()
			proc.unlock_table()
			return present
		}
		proc.unlock_table()
	}
	return true
}

// Pin a descriptor without waiting for its table while holding the process
// table lock. The caller uses it with both locks released.
fn procfs_pin_descriptor(pid int, fdnum int) ?&file.FD {
	for _ in 0 .. 4096 {
		proc.lock_table()
		mut process := proc.process_at(pid)
		if process == unsafe { nil } {
			proc.unlock_table()
			errno.set(errno.enoent)
			return none
		}
		if !proc.may_inspect_locked(process) {
			proc.unlock_table()
			errno.set(errno.eacces)
			return none
		}
		if process.fds_lock.test_and_acquire() {
			mut descriptor := &file.FD(unsafe { nil })
			if fdnum >= 0 && fdnum < process.fds.len && process.fds[fdnum] != unsafe { nil } {
				mut candidate := unsafe { &file.FD(process.fds[fdnum]) }
				if candidate.handle != unsafe { nil } && candidate.handle.resource != unsafe { nil } {
					katomic.inc(mut &candidate.handle.refcount)
					katomic.inc(mut &candidate.refcount)
					descriptor = candidate
				}
			}
			process.fds_lock.release()
			proc.unlock_table()
			if descriptor == unsafe { nil } {
				errno.set(errno.enoent)
				return none
			}
			return descriptor
		}
		proc.unlock_table()
	}
	errno.set(errno.eagain)
	return none
}

// Linux's fdinfo: the offset, the open flags with O_CLOEXEC, the mount and the
// inode, then what the kind of file adds. A descriptor that is gone reads as empty.
fn fdinfo_text(pid int, fdnum int) string {
	mut descriptor := procfs_pin_descriptor(pid, fdnum) or { return '' }
	defer {
		descriptor.unref()
	}
	handle := descriptor.handle
	// PRIME exports create their descriptions directly with the requested
	// access mode, without the O_LARGEFILE default from open(2).
	mut flags := u64(handle.flags) & ~u64(resource.o_creat | resource.o_excl
		| resource.o_noctty | resource.o_trunc)
	prime := drm.is_prime_resource(handle.resource)
	if !prime {
		flags |= u64(resource.o_largefile)
	}
	if descriptor.flags & resource.o_cloexec != 0 {
		flags |= u64(resource.o_cloexec)
	}
	// PRIME exports share the DMA-BUF pseudo-filesystem's internal mount ID.
	mut mount_id := 0
	top := lib.mount_context_top(&handle.mount)
	if top != unsafe { nil } {
		mount_id = unsafe { &Mount(top) }.public_id
	} else if prime {
		mount_id = dma_buf_mount_id
	}
	// Formatting helpers borrow the stack builder; finish_text returns owned bytes.
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(160) }
	text.add('pos:\t')
	text.add_decimal(handle.loc)
	text.add('\nflags:\t0')
	text.add_radix(flags, 8, 0)
	text.add('\nmnt_id:\t')
	text.add_decimal(mount_id)
	text.add('\nino:\t')
	text.add_unsigned(handle.resource.stat.ino)
	text.add_byte(`\n`)
	drm.add_fdinfo(voidptr(handle), mut text)
	return lib.finish_text(*text)
}

// The link takes the text, or set_link_text() frees it when it says what the
// link says already, as it nearly always does.
fn descriptor_link_text(node &VFSNode) string {
	if node.parent == unsafe { nil } && node.name.len > 0 {
		// A memfd or another file that was never in a directory.
		text := '/${node.name} (deleted)' @[freed]
		return text
	}
	return pathname(node)
}

// A /proc/<pid>/fd/<n> link to a descriptor that no name leads to: a pipe,
// a socket, an eventfd. Its text only says what that is, so following it
// takes the descriptor from the process instead; see
// open_anonymous_descriptor().
pub struct AnonymousDescriptor {
pub:
	pid   int
	fdnum int
}

// Process magic links reveal files and descriptors as well as addresses.
// Recheck on every follow/readlink so an already-listed node cannot bypass
// a later PR_SET_DUMPABLE or credential change.
fn procfs_may_follow(node &VFSNode) bool {
	return procfs_follow_error(node) == 0
}

// A task disappearing after lookup is distinct from a live task whose
// credentials deny inspection. Decide both under the same process-table lock.
fn procfs_follow_error(node &VFSNode) u64 {
	if node.resource == unsafe { nil } || !is_procfs_resource(node.resource) {
		return 0
	}
	link := unsafe { &ProcFSResource(node.resource) }
	if link.kind != .symlink || link.pid == 0 { return 0 }
	proc.lock_table()
	defer { proc.unlock_table() }
	target := proc.process_at(link.pid)
	if target == unsafe { nil } { return errno.enoent }
	return if proc.may_inspect_locked(target) { u64(0) } else { errno.eacces }
}

pub fn procfs_anonymous_descriptor(node &VFSNode) ?AnonymousDescriptor {
	if node == unsafe { nil } || node.resource == unsafe { nil } || node.magic_target != unsafe { nil }
		|| node.parent == unsafe { nil } || node.name.len == 0 || !is_procfs_resource(node.resource) {
		return none
	}
	link := unsafe { &ProcFSResource(node.resource) }
	if link.kind != .symlink || link.pid == 0 || node.parent.name != 'fd' {
		return none
	}
	mut fdnum := 0
	for c in node.name {
		if c < `0` || c > `9` {
			return none
		}
		fdnum = fdnum * 10 + int(c - `0`)
	}
	return AnonymousDescriptor{
		pid:   link.pid
		fdnum: fdnum
	}
}

// Made for every such descriptor on every lookup in /proc/<pid>/fd, so
// without the string an interpolated number leaves behind.
fn anonymous_descriptor_text(res &resource.Resource) string {
	mode := res.stat.mode & stat.ifmt
	mut text := lib.new_text(32)
	if mode == stat.ifpipe || mode == stat.ififo {
		text.add('pipe:[')
	} else if mode == stat.ifsock {
		text.add('socket:[')
	} else {
		text.add('anon_inode:[')
	}
	text.add_unsigned(res.stat.ino)
	text.add_byte(`]`)
	// Consuming the value avoids V boxing this temporary for a mut receiver.
	return lib.finish_text(text)
}

// A process's file shows ids as the tree it is in numbers them.
fn add_process_file(mut parent VFSNode, name string, kind ProcFSKind, pid int) {
	mut node := create_node(parent.filesystem, parent, name, false)
	// A file in /proc/<pid>/task/<tid> knows its thread.
	mut pfile := new_procfs_resource(kind, stat.ifreg | 0o444, pid,
		unsafe { &ProcFSResource(parent.resource) }.tid)
	pfile.view = unsafe { &ProcFSResource(parent.resource) }.view
	if kind == .task_syscall || kind == .task_user_stack {
		pfile.task_sample_identity = proc.sample_task_identity(pid, pfile.tid)
	}
	node.resource = pfile.box
	unsafe {
		parent.children[name] = node
	}
}

// One directory per live thread, named by tid. Its link count is what tells a
// caller how many threads the process has.
fn refresh_thread_directories(mut task VFSNode, pid int) {
	mut live := proc.thread_ids(pid)
	view := unsafe { &ProcFSResource(task.resource) }.view
	mut numbers := proc.thread_numbers(live, unsafe { &proc.Namespace(view) })
	defer {
		unsafe {
			live.free()
			numbers.free()
		}
	}

	for i, tid in live {
		if numbers[i] <= 0 {
			continue
		}
		name := numbers[i].str()
		if name in task.children {
			unsafe { name.free() }
			continue
		}
		mut node := create_node(task.filesystem, task, name, true)
		mut directory := new_procfs_resource(.directory, stat.ifdir | 0o555, pid, tid)
		directory.lazy = true
		directory.view = view
		node.resource = directory.box
		node.create_dotentries(task)
		unsafe {
			task.children[name] = node
			task.resource.stat.nlink++
		}
	}
	prune_directories(mut task, numbers)
}

// Drop the directories whose process or thread has gone. The removed-node
// reaper keeps path walkers, cwd/root users and descriptors alive through grace.
//
// The nodes are gone through by value and known by their own names, which in
// procfs are their keys: a loop over the keys copies every one, and nothing
// freed the copies.
fn prune_directories(mut parent VFSNode, live []int) {
	mut stale := []&VFSNode{}
	defer {
		unsafe { stale.free() }
	}
	for _, child in parent.children {
		if child == unsafe { nil } {
			continue
		}
		name := child.name
		if name.len == 0 || name[0] < `0` || name[0] > `9` {
			continue
		}
		mut identifier := 0
		mut numeric := true
		for digit in name {
			if digit < `0` || digit > `9` {
				numeric = false
				break
			}
			identifier = identifier * 10 + int(digit - `0`)
		}
		if !numeric {
			continue
		}
		mut found := false
		for value in live {
			if value == identifier {
				found = true
				break
			}
		}
		if !found {
			stale << child
		}
	}

	for stale_node in stale {
		drop_procfs_directory(mut parent, stale_node)
	}
}

// Called with procfs_lock held. Retire children before their parent, leaving
// owned dot redirects for free_node(). Each orphan pins its old parent, so a
// retained descendant also protects every '..' along the detached subtree.
fn drop_procfs_directory(mut parent VFSNode, child &VFSNode) {
	mut node := unsafe { child }
	if node.removed { return }
	node.removed = true
	if node.children != unsafe { nil } {
		mut children := []&VFSNode{cap: node.children.len} @[freed]
		for _, entry in node.children {
			if entry != unsafe { nil } && entry.name != '.' && entry.name != '..' {
				children << entry
			}
		}
		for entry in children { drop_procfs_directory(mut node, entry) }
		unsafe { children.free() }
	}
	// A pruned link may still be held by a lookup, and must not lead to a
	// node that goes when its descriptor does.
	node.magic_target = unsafe { nil }
	parent.children.delete(node.name)
	unsafe {
		if node.resource != unsafe { nil } && stat.isdir(node.resource.stat.mode)
			&& parent.resource.stat.nlink > 2 {
			parent.resource.stat.nlink--
		}
	}
	mut node_resource := node.resource
	if node_resource != unsafe { nil } {
		node_resource.stat.nlink = 0
		// Keep the namespace resource reference until the node itself is
		// reaped, including for proc files and links held through O_PATH.
		node.directory_resource = true
		orphan_node(mut node, node_resource.stat.mode)
	}
}

// Whether `node` is the root of a procfs tree (the initial one or a pid
// namespace's), not a directory inside one: a bind of /proc/sys is not a
// whole proc. Takes procfs_lock.
fn is_procfs_root(node &VFSNode) bool {
	if node == unsafe { nil } {
		return false
	}
	procfs_lock.acquire()
	defer { procfs_lock.release() }
	if voidptr(node) == voidptr(procfs_root) {
		return true
	}
	for view in procfs_views {
		if voidptr(view.root) == voidptr(node) {
			return true
		}
	}
	return false
}
