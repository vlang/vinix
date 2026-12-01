// SPDX-License-Identifier: MIT
module main

import os
import sync

#include <signal.h>
#include <unistd.h>

fn C.kill(i32, i32) i32
fn C.sysconf(i32) i64

struct VinixProcess {
	pid    int
	parent int
	start  i64
	rss    i64
}

__global vinix_children_lock = sync.new_mutex()
__global vinix_children = map[int]i64{}

fn vinix_process(pid int) ?VinixProcess {
	if pid <= 1 { return none }
	stat := os.read_file('/proc/${pid}/stat') or { return none }
	first := stat.index('(') or { return none }
	last := stat.last_index(')') or { return none }
	if last + 2 >= stat.len || last <= first { return none }
	fields := stat[last + 2..].fields()
	if fields.len < 22 { return none }
	return VinixProcess{
		pid: pid
		parent: fields[1].int()
		start: fields[19].i64()
		rss: fields[21].i64() * C.sysconf(C._SC_PAGESIZE)
	}
}

fn vinix_process_tree(root VinixProcess) []VinixProcess {
	mut children := map[int][]VinixProcess{}
	for entry in os.ls('/proc') or { []string{} } {
		pid := entry.int()
		if pid == root.pid { continue }
		if child := vinix_process(pid) {
			children[child.parent] << child
		}
	}
	mut tree := [root]
	for i := 0; i < tree.len; i++ {
		tree << children[tree[i].pid]
		children.delete(tree[i].pid)
	}
	return tree
}

fn vinix_signal_process(process VinixProcess, signal i32) bool {
	current := vinix_process(process.pid) or { return false }
	return current.start == process.start && C.kill(i32(current.pid), signal) == 0
}

fn vinix_signal_tree(pid int, expected ?i64, signal i32) {
	root := vinix_process(pid) or { return }
	if start := expected {
		if root.start != start { return }
	}
	if root.pid == os.getpid() { return }
	for process in vinix_process_tree(root).reverse() {
		vinix_signal_process(process, signal)
	}
}

@[export: 'fusecode_kill_session_processes']
fn vinix_kill_session(pid int) { vinix_signal_tree(pid, none, C.SIGKILL) }

@[export: 'fusecode_sigterm_session_processes']
fn vinix_stop_session(pid int) { vinix_signal_tree(pid, none, C.SIGTERM) }

@[export: 'fusecode_register_session_pid']
fn vinix_register_child(pid int) {
	process := vinix_process(pid) or { return }
	vinix_children_lock.lock()
	vinix_children[pid] = process.start
	vinix_children_lock.unlock()
}

@[export: 'fusecode_unregister_session_pid']
fn vinix_unregister_child(pid int) {
	vinix_children_lock.lock()
	vinix_children.delete(pid)
	vinix_children_lock.unlock()
}

@[export: 'fusecode_kill_all_tracked_sessions']
fn vinix_kill_children() {
	vinix_children_lock.lock()
	children := vinix_children.clone()
	vinix_children.clear()
	vinix_children_lock.unlock()
	for pid, start in children {
		vinix_signal_tree(pid, start, C.SIGKILL)
	}
}

@[export: 'fusecode_get_self_footprint']
fn vinix_self_memory() i64 {
	process := vinix_process(os.getpid()) or { return -1 }
	return process.rss
}

@[export: 'fusecode_get_session_memory']
fn vinix_session_memory(pid int) i64 {
	process := vinix_process(pid) or { return -1 }
	mut rss := i64(0)
	for child in vinix_process_tree(process) { rss += child.rss }
	return rss
}

fn vinix_meminfo(field string) i64 {
	data := os.read_file('/proc/meminfo') or { return -1 }
	for line in data.split_into_lines() {
		if line.starts_with(field + ':') {
			return line.all_after(':').trim_space().i64() * 1024
		}
	}
	return -1
}

@[export: 'fusecode_get_available_system_memory']
fn vinix_memory_available() i64 { return vinix_meminfo('MemAvailable') }

@[export: 'fusecode_get_total_system_memory']
fn vinix_memory_total() i64 { return vinix_meminfo('MemTotal') }

@[export: 'fusecode_get_system_memory_pressure']
fn vinix_memory_pressure() int {
	available := vinix_memory_available()
	total := vinix_memory_total()
	if available < 0 || total <= 0 { return -1 }
	if available < total / 20 { return 2 }
	if available < total / 10 { return 1 }
	return 0
}

@[export: 'fusecode_process_alive']
fn vinix_process_alive(pid int) bool { return vinix_process(pid) != none }

// The desktop has its own process diagnostics viewer. The Windows snapshot
// bridge is inactive in this build.
@[export: 'fusecode_refresh_process_snapshot']
fn vinix_snapshot(_ &i32, _ int) int { return 0 }

@[export: 'fusecode_process_snapshot_pid']
fn vinix_snapshot_pid(_ int) int { return 0 }

@[export: 'fusecode_process_snapshot_ppid']
fn vinix_snapshot_ppid(_ int) int { return 0 }

@[export: 'fusecode_process_snapshot_root_pid']
fn vinix_snapshot_root(_ int) int { return 0 }

@[export: 'fusecode_process_snapshot_depth']
fn vinix_snapshot_depth(_ int) int { return 0 }

@[export: 'fusecode_process_snapshot_start_time_ms']
fn vinix_snapshot_start(_ int) i64 { return 0 }

@[export: 'fusecode_process_snapshot_elapsed_ms']
fn vinix_snapshot_elapsed(_ int) i64 { return 0 }

@[export: 'fusecode_process_snapshot_rss_bytes']
fn vinix_snapshot_rss(_ int) i64 { return 0 }

@[export: 'fusecode_process_snapshot_cpu_percent']
fn vinix_snapshot_cpu(_ int) f64 { return 0 }

@[export: 'fusecode_process_snapshot_command']
fn vinix_snapshot_command(_ int) &char { return unsafe { nil } }

@[export: 'fusecode_signal_process_if_identity']
fn vinix_snapshot_signal(_ int, _ i64, _ int) int { return 0 }
