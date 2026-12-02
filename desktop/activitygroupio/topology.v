// SPDX-License-Identifier: GPL-2.0-or-later
module activitygroupio

// The cgroup filesystem measures live descendant directories, including empty
// groups, at both the global and cgroup namespace roots.
pub fn descendant_groups(directory int, device u64, buffer &u8) ?u64 {
	data := verified_control_text(directory, c'cgroup.stat', device, buffer, 256)?
	if data.len == 0 || data[data.len - 1] != `\n` { return none }
	return control_number(data, 'nr_descendants ')
}
