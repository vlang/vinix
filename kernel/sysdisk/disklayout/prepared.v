// SPDX-License-Identifier: GPL-2.0-or-later
module disklayout

const linux_data_type = Guid{0x477284830fc63daf, 0xe47d47d8693d798e}
pub const esp_bytes = (root_start - esp_start) * sector_bytes

pub struct Extent {
pub:
	index int
	id    Guid
	first u64
	count u64
}

pub struct PreparedPair {
pub:
	disk Guid
	esp  Extent
	root Extent
	btrfs bool
}

pub enum PreparedSlot {
	primary
	alternate
}

// Accept the ordinary 128-entry GPT produced by disk partitioning tools. Both
// copies must agree before any partition on a shared disk can be installed.
fn valid_shared_header(hdr Header, table &Table, sectors u64, backup bool) bool {
	if sectors < min_disk_bytes / sector_bytes || hdr.signature != gpt_signature
		|| hdr.revision != 0x10000 || hdr.size != header_bytes || hdr.reserved != 0
		|| hdr.current != header_lba(sectors, backup) || hdr.other != header_lba(sectors, !backup)
		|| hdr.first < 2 + table_sectors || hdr.first > hdr.last || hdr.last >= root_end(sectors)
		|| hdr.table_lba != table_lba(sectors, backup) || hdr.entry_count != 128
		|| hdr.entry_size != 128 || hdr.disk.matches(Guid{}) {
		return false
	}
	mut checked := hdr
	checked.checksum = 0
	return hdr.checksum == crc32(unsafe { &u8(&checked) }, header_bytes)
		&& hdr.table_crc == crc32(unsafe { &u8(table) }, u32(sizeof(Table)))
}

fn (entry &Entry) named(name string) bool {
	for i in 0 .. entry.name.len {
		if entry.name[i] != if i < name.len { u16(name[i]) } else { u16(0) } {
			return false
		}
	}
	return true
}

pub fn prepared_pair(primary Header, table &Table, backup Header, mirror &Table, sectors u64) ?PreparedPair {
	return prepared_pair_for_slot(primary, table, backup, mirror, sectors, .primary)
}

pub fn prepared_pair_for_slot(primary Header, table &Table, backup Header, mirror &Table, sectors u64,
	slot PreparedSlot) ?PreparedPair {
	if !valid_shared_header(primary, table, sectors, false) || !valid_shared_header(backup, mirror, sectors, true)
		|| !primary.disk.matches(backup.disk) || primary.first != backup.first || primary.last != backup.last
		|| unsafe { C.memcmp(table, mirror, sizeof(Table)) } != 0 {
		return none
	}
	mut esp := Extent{}
	mut root := Extent{}
	mut btrfs := false
	esp_name := if slot == .alternate { 'Vinix Boot B' } else { 'Vinix Boot' }
	root_name := if slot == .alternate { 'Vinix System B' } else { 'Vinix System' }
	for i in 0 .. table.entries.len {
		entry := unsafe { &table.entries[i] }
		if entry.kind.matches(Guid{}) { continue }
		if entry.first < primary.first || entry.first > entry.last || entry.last > primary.last
			|| entry.id.matches(Guid{}) {
			return none
		}
		for j in 0 .. i {
			other := unsafe { &table.entries[j] }
			if !other.kind.matches(Guid{}) && (entry.id.matches(other.id)
				|| (entry.first <= other.last && other.first <= entry.last)) {
				return none
			}
		}
		count := entry.last - entry.first + 1
		if entry.named(esp_name) {
			if esp.count != 0 || !entry.kind.matches(esp_type) || count != esp_bytes / sector_bytes
				|| entry.flags & (u64(1) << 60) != 0 {
				return none
			}
			esp = Extent{ index: i, id: entry.id, first: entry.first, count: count }
		}
		is_btrfs := slot == .primary && entry.named('Vinix Btrfs')
		if is_btrfs || entry.named(root_name) {
			if root.count != 0 || !entry.kind.matches(linux_data_type) || count < min_disk_bytes / sector_bytes
				|| entry.flags & (u64(1) << 60) != 0 {
				return none
			}
			root = Extent{ index: i, id: entry.id, first: entry.first, count: count }
			btrfs = is_btrfs
		}
	}
	if esp.count == 0 || root.count == 0 { return none }
	return PreparedPair{ disk: primary.disk, esp: esp, root: root, btrfs: btrfs }
}

// Hybrid MBR entries can describe other partitions over the same sectors.
pub fn plain_protective_mbr(mbr &[512]u8, sectors u64) bool {
	if mbr[510] != 0x55 || mbr[511] != 0xaa { return false }
	mut protective := false
	for i in [446, 462, 478, 494]! {
		kind := mbr[i + 4]
		if kind == 0 { continue }
		if kind != 0xee || protective { return false }
		start := u32(mbr[i + 8]) | u32(mbr[i + 9]) << 8 | u32(mbr[i + 10]) << 16 | u32(mbr[i + 11]) << 24
		count := u32(mbr[i + 12]) | u32(mbr[i + 13]) << 8 | u32(mbr[i + 14]) << 16 | u32(mbr[i + 15]) << 24
		if start != 1 || u64(count) != if sectors > 0x100000000 { u64(0xffffffff) } else { sectors - 1 } {
			return false
		}
		protective = true
	}
	return protective
}
