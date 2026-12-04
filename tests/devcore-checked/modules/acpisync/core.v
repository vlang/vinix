// SPDX-License-Identifier: GPL-2.0-only
@[has_globals]
module acpisync

__global fixture_gate_held bool

pub fn create(_mutex bool) voidptr { return voidptr(1) }
pub fn thread_id() u64 { return 1 }
pub fn acquire(_gate voidptr, _timeout u16) {
	assert !fixture_gate_held
	fixture_gate_held = true
}
pub fn signal(_gate voidptr) {
	assert fixture_gate_held
	fixture_gate_held = false
}
