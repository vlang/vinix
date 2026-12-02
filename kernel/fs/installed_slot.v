// SPDX-License-Identifier: GPL-2.0-or-later
module fs

__global (
	prepared_slot_root &VFSNode
	prepared_slot_marker [128]u8
	prepared_slot_length u64
)

// Called during boot after the prepared root passed its EFI and disk
// identity check. The installer never publishes a slot while provisioning.
pub fn record_prepared_slot(marker string) {
	if marker.len + 1 > prepared_slot_marker.len { return }
	unsafe { C.memcpy(&prepared_slot_marker[0], marker.str, marker.len) }
	prepared_slot_marker[marker.len] = `\n`
	prepared_slot_root = vfs_root
	prepared_slot_length = u64(marker.len + 1)
}

fn read_prepared_slot(buf voidptr, loc u64, count u64) i64 {
	if loc >= prepared_slot_length || count == 0
		|| voidptr(calling_root()) != voidptr(prepared_slot_root) {
		return 0
	}
	remaining := prepared_slot_length - loc
	actual := if count < remaining { count } else { remaining }
	unsafe { C.memcpy(buf, &prepared_slot_marker[loc], actual) }
	return i64(actual)
}
