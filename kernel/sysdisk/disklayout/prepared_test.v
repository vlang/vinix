// SPDX-License-Identifier: GPL-2.0-or-later
module disklayout

fn gpt_name(value string) [36]u16 {
	mut name := [36]u16{}
	for i in 0 .. value.len {
		name[i] = u16(value[i])
	}
	return name
}

fn test_prepared_pair_preserves_foreign_entries_and_requires_identical_tables() {
	sectors := u64(8) * (1 << 30) / sector_bytes
	mut table := &Table{}
	unsafe {
		table.entries[0] = Entry{
			kind:  esp_type
			id:    Guid{ low: 1 }
			first: 2048
			last:  4095
			name:  gpt_name('Existing OS')
		}
		table.entries[3] = Entry{
			kind:  esp_type
			id:    Guid{ low: 2 }
			first: esp_start
			last:  root_start - 1
			name:  gpt_name('Vinix Boot')
		}
		table.entries[7] = Entry{
			kind:  linux_data_type
			id:    Guid{ low: 3 }
			first: root_start
			last:  root_end(sectors) - 1
			name:  gpt_name('Vinix System')
		}
	}
	disk := Guid{ low: 4 }
	primary := header(table, sectors, disk, false)
	backup := header(table, sectors, disk, true)
	pair := prepared_pair(primary, table, backup, table, sectors) or { panic('prepared GPT was rejected') }
	assert pair.disk.matches(disk)
	assert pair.esp.index == 3 && pair.esp.count * sector_bytes == esp_bytes
	assert pair.root.index == 7 && pair.root.first == root_start
	assert !pair.btrfs
	assert prepared_pair(primary, table, backup, table, sectors + 1) == none
	mut mirror := &Table{}
	unsafe {
		*mirror = *table
		mirror.entries[0].name = gpt_name('Different backup GPT')
	}
	assert prepared_pair(primary, table, header(mirror, sectors, disk, true), mirror, sectors) == none
	unsafe { table.entries[0].last++ }
	assert prepared_pair(header(table, sectors, disk, false), table, header(table, sectors, disk, true), table, sectors) == none
	unsafe {
		table.entries[0].last--
		table.entries[7].flags = u64(1) << 60
	}
	assert prepared_pair(header(table, sectors, disk, false), table, header(table, sectors, disk, true), table, sectors) == none
	unsafe {
		table.entries[7].flags = 0
		table.entries[0].id = table.entries[7].id
	}
	assert prepared_pair(header(table, sectors, disk, false), table, header(table, sectors, disk, true), table, sectors) == none
}

fn test_prepared_btrfs_pair() {
	sectors := u64(16) * (1 << 30) / sector_bytes
	mut table := &Table{}
	disk := Guid{ low: 1 }
	unsafe {
		table.entries[0] = Entry{
			kind:  esp_type
			id:    Guid{ low: 2 }
			first: esp_start
			last:  root_start - 1
			name:  gpt_name('Vinix Boot')
		}
		table.entries[1] = Entry{
			kind:  linux_data_type
			id:    Guid{ low: 3 }
			first: root_start
			last:  root_start + min_disk_bytes / sector_bytes - 1
			name:  gpt_name('Vinix Btrfs')
		}
	}
	pair := prepared_pair(header(table, sectors, disk, false), table, header(table, sectors, disk, true), table, sectors) or {
		panic('prepared Btrfs GPT was rejected')
	}
	assert pair.btrfs && pair.root.index == 1
	unsafe {
		table.entries[2] = Entry{
			kind:  linux_data_type
			id:    Guid{ low: 4 }
			first: table.entries[1].last + 1
			last:  root_end(sectors) - 1
			name:  gpt_name('Vinix System')
		}
	}
	assert prepared_pair(header(table, sectors, disk, false), table, header(table, sectors, disk, true), table, sectors) == none
}

fn test_prepared_pair_refuses_hybrid_mbr() {
	sectors := min_disk_bytes / sector_bytes
	mut mbr := protective_mbr(sectors)
	assert plain_protective_mbr(&mbr, sectors)
	assert !plain_protective_mbr(&mbr, sectors + 1)
	mbr[466] = 0x83
	assert !plain_protective_mbr(&mbr, sectors)
}
