// SPDX-License-Identifier: GPL-2.0-only
module displaypolicy

const plug_present = u32(1 << 0)
const data_connected = u32(1 << 0)
const displayport = u32(1 << 8)
const hpd_level = u32(1 << 15)

pub fn air_panel(width u64, height u64) bool {
	return width == 2560 && height == 1600
}

// USB4 and Thunderbolt can also describe a storage device or an empty dock.
// DP negotiation is useful before the external DCP can raise HPD.
pub fn display_connected(status u32, data u32) bool {
	return status & plug_present != 0 && data & data_connected != 0
		&& data & (displayport | hpd_level) != 0
}

pub struct Port {
mut:
	unplugging    bool
	unplugged_at  u64
	restart_armed bool
}

// A cable present at boot can negotiate late. Wait for a physical unplug
// before treating that port as a new attach eligible for automatic restart.
pub fn (mut p Port) observe(status u32, now u64, debounce u64) bool {
	if status & plug_present != 0 {
		p.unplugging = false
		return p.restart_armed
	}
	if !p.unplugging {
		p.unplugging = true
		p.unplugged_at = now
	}
	if now - p.unplugged_at >= debounce {
		p.restart_armed = true
	}
	return false
}
