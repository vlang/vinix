// SPDX-License-Identifier: GPL-2.0-only
@[has_globals]
module apic
__global fixture_eoi_count u32
pub fn fixture_reset() { fixture_eoi_count = 0 }
pub fn fixture_eois() u32 { return fixture_eoi_count }
pub fn lapic_eoi() { fixture_eoi_count++ }
