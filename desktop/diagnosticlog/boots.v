// SPDX-License-Identifier: GPL-2.0-or-later
module diagnosticlog

pub struct BootCount {
pub:
	boot_id string
pub mut:
	records int
}

pub struct BootInventory {
pub:
	version int = 1
pub mut:
	boots            []BootCount
	untagged_records int
}

pub fn (inventory &BootInventory) release() {
	unsafe {
		for boot in inventory.boots {
			boot.boot_id.free()
		}
		inventory.boots.free()
	}
}

// Group matching rows in a single retained snapshot. Keep boot identifiers
// in order of their first matching record.
pub fn (j Journal) boot_inventory(options ScanOptions) !BootInventory {
	options.validate()!
	files := j.files()!
	defer {
		files[0].close()
		files[1].close()
	}
	mut inventory := BootInventory{}
	unsafe { inventory.boots.flags |= .noslices }
	mut positions := map[string]int{}
	defer { unsafe { positions.free() } }
	for file in files {
		if file.size == 0 { continue }
		buffer := read_file_buffer(file, 0) or {
			inventory.release()
			return err
		}
		mut records := &RecordCursor{ buffer: buffer }
		defer {
			unsafe {
				free(records)
				buffer.free()
			}
		}
		for {
			entry := records.next(options) or { break }
			if entry.boot_id == '' {
				inventory.untagged_records++
			} else if position := positions[entry.boot_id] {
				inventory.boots[position].records++
			} else {
				positions[entry.boot_id] = inventory.boots.len
				inventory.boots << BootCount{entry.boot_id.clone(), 1}
			}
			entry.release_decoded()
		}
	}
	return inventory
}
