// SPDX-License-Identifier: GPL-2.0-only
@[has_globals]
module local
pub struct GPRState {}
pub struct Local {
pub mut:
	online u64
	lapic_id u32
}
__global cpu_locals []&Local
pub fn fixture_reset() { cpu_locals = [&Local{online: 1, lapic_id: 2}] }
