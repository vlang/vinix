// SPDX-License-Identifier: GPL-2.0-or-later
module activitygroupio

pub struct TopologyLimits {
pub:
	// The cgroup controller represents an unlimited setting with max_u64.
	max_descendants ?u64
	max_depth       ?u64
}

// The cgroup filesystem measures live descendant directories, including empty
// groups, at both the global and cgroup namespace roots.
pub fn descendant_groups(directory int, device u64, buffer &u8) ?u64 {
	data := verified_control_text(directory, c'cgroup.stat', device, buffer, 256)?
	if data.len == 0 || data[data.len - 1] != `\n` { return none }
	return control_number(data, 'nr_descendants ')
}

fn topology_limit(directory int, name &char, device u64, buffer &u8) ?u64 {
	data := verified_control_text(directory, name, device, buffer, 32)?
	if data == 'max\n' { return u64(max_u64) }
	return control_line_number(data, 0)
}

pub fn topology_limits(directory int, device u64, buffer &u8) TopologyLimits {
	return TopologyLimits{
		max_descendants: topology_limit(directory, c'cgroup.max.descendants', device, buffer)
		max_depth: topology_limit(directory, c'cgroup.max.depth', device, buffer)
	}
}

// cgroup.freeze reports the group's own setting. Reading cgroup.events for
// the inherited state would also walk the process table for populated.
pub fn local_freeze(directory int, device u64, buffer &u8) ?bool {
	data := verified_control_text(directory, c'cgroup.freeze', device, buffer, 3)?
	return match data {
		'0\n' { false }
		'1\n' { true }
		else { none }
	}
}
