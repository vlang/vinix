// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module proc

import errno
import memory

// Capabilities in a new user namespace never grant inspection of its parent.
// Vinix currently models user namespaces as identities without a parent tree.
fn inspection_capable(caller &Process, target &Process) bool {
	if !is_initial_namespace(caller.ns.user)
		&& voidptr(caller.ns.user) != voidptr(target.ns.user) {
		return false
	}
	// REALCREDS selects permitted capabilities for the subset check below;
	// an active CAP_SYS_PTRACE override always requires the effective set.
	return caller.caps.effective & (u64(1) << cap_sys_ptrace) != 0
}

enum InspectionCredentials {
	real
	effective
	filesystem
}

fn inspection_allowed(caller &Process, target &Process, credentials InspectionCredentials) bool {
	if !mac_peer_allowed(caller, target) { return false }
	if voidptr(caller) == voidptr(target) || inspection_capable(caller, target) { return true }
	if dumpability(target) != 1 || voidptr(caller.ns.user) != voidptr(target.ns.user) { return false }
	return inspection_credentials_match(caller, inspection_identity(target), credentials)
}

// The same scalar checks apply to a live target or an exit record. A record
// never pins Process, Namespace or MAC policy storage after exit.
struct InspectionIdentity {
	user_ns u64
	domain u32
	dumpable u32
	uid u32
	euid u32
	suid u32
	gid u32
	egid u32
	sgid u32
	permitted u64
}

fn inspection_identity(target &Process) InspectionIdentity {
	return InspectionIdentity{
		user_ns: user_namespace_id(target)
		domain: target.mac_domain
		dumpable: dumpability(target)
		uid: target.uid
		euid: target.euid
		suid: target.suid
		gid: target.gid
		egid: target.egid
		sgid: target.sgid
		permitted: target.caps.permitted
	}
}

fn inspection_exit_allowed(caller &Process, target InspectionIdentity) bool {
	if caller.mac_domain != 0 && caller.mac_domain != target.domain { return false }
	same_namespace := user_namespace_id(caller) == target.user_ns
	if (is_initial_namespace(caller.ns.user) || same_namespace)
		&& caller.caps.effective & (u64(1) << cap_sys_ptrace) != 0 { return true }
	return same_namespace && target.dumpable == 1
		&& inspection_credentials_match(caller, target, .effective)
}

fn inspection_credentials_match(caller &Process, target InspectionIdentity, credentials InspectionCredentials) bool {
	uid := match credentials {
		.real { caller.uid }
		.effective { caller.euid }
		.filesystem { caller.fsuid }
	}
	gid := match credentials {
		.real { caller.gid }
		.effective { caller.egid }
		.filesystem { caller.fsgid }
	}
	caps := if credentials == .real { caller.caps.permitted } else { caller.caps.effective }
	return target.uid == uid && target.euid == uid && target.suid == uid
		&& target.gid == gid && target.egid == gid && target.sgid == gid
		&& target.permitted & ~caps == 0
}

// Whether the calling process may read where process `pid` keeps things: its
// mappings and its auxiliary vector, in /proc/<pid>/maps, smaps and auxv.
// Every user could read them for every process, which handed out each
// address the randomization of its program, libraries, stack and heap had
// picked to anyone wanting to attack it. As Linux's ptrace check for reading
// has it, they are for the process itself, for a process whose user and group
// IDs are all the caller's effective ones -- not one that changed them, as a
// daemon dropping root does -- and for a caller with CAP_SYS_PTRACE.
pub fn may_inspect(pid int) bool {
	lock_table()
	defer {
		unlock_table()
	}
	return may_inspect_locked(process_at(pid))
}

// may_inspect() for a process looked up with the table locked, as the text
// of those files is made: checked again there, a pid that changed hands
// since the read began does not hand over its new owner's layout.
pub fn may_inspect_locked(target &Process) bool {
	if target == unsafe { nil } {
		return false
	}
	current := current_thread().process
	return inspection_allowed(current, target, .effective)
}

// get_robust_list uses READ_REALCREDS, as process_vm_* does. The caller holds
// the process table lock through the credential check and scalar snapshot.
pub fn may_inspect_realcreds_locked(target &Process) bool {
	if target == unsafe { nil } {
		return false
	}
	current := current_thread().process
	return inspection_allowed(current, target, .real)
}

pub struct ProcessInspection {
pub:
	pagemap &memory.Pagemap
	// Remote faults lack stable mapping-range and cgroup charging lifetimes.
	fault_missing bool
}

// process_vm_* uses Linux's REALCREDS access mode rather than /proc's effective
// credentials. Retain only the map, so neither an exiting Process nor a dying
// Thread is used after the table lock is released. The pid can name any thread.
pub fn inspect_pagemap(local_pid int) ?ProcessInspection {
	lock_table()
	defer { unlock_table() }
	caller := current_thread().process
	target := inspection_target_locked(caller, local_pid)
	if target == unsafe { nil } || target.exiting || target.pagemap == unsafe { nil } {
		errno.set(errno.esrch)
		return none
	}
	if !inspection_allowed(caller, target, .real) {
		errno.set(errno.eperm)
		return none
	}
	return ProcessInspection{
		pagemap:       retain_inspection_locked(target.pagemap)
		fault_missing: voidptr(target) == voidptr(caller)
	}
}

fn inspection_target_locked(caller &Process, local_pid int) &Process {
	pid := global_id_in(caller.numbered_in, local_pid)
	if pid <= 0 || pid >= max_pid {
		return unsafe { nil }
	}
	mut target := processes[pid]
	if target == unsafe { nil } {
		t := threads_by_tid[pid]
		if t != unsafe { nil } {
			target = t.process
		}
	}
	if target == unsafe { nil } || target.constructing || target.pid <= 0
		|| (numbers_own(caller.numbered_in)
			&& voidptr(target.numbered_in) != voidptr(caller.numbered_in)) {
		return unsafe { nil }
	}
	return target
}

// move_pages uses READ_REALCREDS for an explicit PID. Hold the old map
// through the complete vector even if the target exits or replaces it.
pub fn pin_page_location_pagemap(local_pid int) ?&memory.Pagemap {
	lock_table()
	defer { unlock_table() }
	caller := current_thread().process
	target := if local_pid == 0 { caller } else { inspection_target_locked(caller, local_pid) }
	if target == unsafe { nil } {
		errno.set(errno.esrch)
		return none
	}
	if local_pid != 0 && !inspection_allowed(caller, target, .real) {
		errno.set(errno.eperm)
		return none
	}
	if target.exiting || target.pagemap == unsafe { nil } {
		errno.set(errno.einval)
		return none
	}
	return retain_inspection_locked(target.pagemap)
}

// The table protects the target identity, credentials and current pagemap
// until its destruction can see this reference.
fn retain_inspection_locked(map_ &memory.Pagemap) &memory.Pagemap {
	mut pagemap := unsafe { map_ }
	pagemap.l.acquire()
	pagemap.inspection_refs++
	pagemap.l.release()
	return pagemap
}

pub fn pin_advice_pagemap(record &PidFile, valid_advice bool) ?&memory.Pagemap {
	lock_table()
	defer { unlock_table() }
	target := pidfd_target_locked(record)
	if target == unsafe { nil } {
		errno.set(errno.esrch)
		return none
	}
	if !valid_advice {
		errno.set(errno.einval)
		return none
	}
	pagemap := target.pagemap
	if target.exiting || pagemap == unsafe { nil } {
		errno.set(errno.esrch)
		return none
	}
	caller := current_thread().process
	if voidptr(pagemap) != voidptr(caller.pagemap) {
		if !inspection_allowed(caller, target, .filesystem) {
			errno.set(errno.eacces)
			return none
		}
		if !has_capability(caller, cap_sys_nice) {
			errno.set(errno.eperm)
			return none
		}
	}
	return retain_inspection_locked(pagemap)
}

// Allocation call chains expose kernel addresses and the global tracker can
// be reset. Namespace root and confined domains cannot operate this facility.
pub fn may_read_kernel_diagnostics() bool {
	p := current_thread().process
	return mac_trusted() && p.euid == 0 && is_initial_namespace(p.ns.user)
		&& has_capability(p, cap_sys_admin)
}

// kernel_id() for a caller that holds the process table lock, so a number it
// resolves cannot change hands before the lookup that uses it.
pub fn kernel_id_locked(local int) int {
	viewer := current_pid_namespace()
	if !numbers_own(viewer) || local <= 0 {
		return local
	}
	global := global_id_in(viewer, local)
	return if global > 0 { global } else { max_pid }
}
