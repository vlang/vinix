// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module proc

import katomic

__global gpu_accounting_available bool

pub fn set_gpu_accounting_available(available bool) {
	katomic.store(mut &gpu_accounting_available, available)
}

pub fn has_gpu_accounting() bool {
	return katomic.load(&gpu_accounting_available)
}

// The GPU worker calls this with its own locks released. The process table
// resolves the identity without keeping exited processes alive for GPU work.
pub fn account_gpu_time(pid int, accounting_id u64, elapsed_ns u64) {
	lock_table()
	defer { unlock_table() }
	mut process := unsafe { process_at(pid) }
	if process == unsafe { nil } || process.accounting_id != accounting_id { return }
	// The snapshot ABI reserves max_u64 for an unavailable counter.
	limit := max_u64 - 1
	process.gpu_time_ns += if elapsed_ns > limit - process.gpu_time_ns {
		limit - process.gpu_time_ns
	} else {
		elapsed_ns
	}
}
