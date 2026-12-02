// SPDX-License-Identifier: GPL-2.0-or-later
module trialboot

import encoding.hex
import json2

const prepared_prefix = 'vinix-iso-partition-v1-'

pub struct InstalledSlot {
pub:
	disk_guid string @[required]
	esp_guid  string @[required]
	root_guid string @[required]
}

pub struct InstalledReceipt {
pub:
	measurement Receipt       @[required]
	slot        InstalledSlot @[required]
}

pub fn valid_guid(value string) bool {
	if value.len != 36 || value == '00000000-0000-0000-0000-000000000000' { return false }
	for i, byte in value {
		if i in [8, 13, 18, 23]! {
			if byte != `-` { return false }
		} else if !(byte >= `0` && byte <= `9`) && !(byte >= `a` && byte <= `f`) {
			return false
		}
	}
	return true
}

// The kernel writes each little-endian u64 of the GPT GUID in hexadecimal.
fn prepared_guid(value string) !string {
	encoded := hex.decode(value)!
	if encoded.len != 16 { return error('invalid prepared slot GUID') }
	// Undo the u64 display and the GPT field byte order in one permutation.
	bytes := [encoded[4], encoded[5], encoded[6], encoded[7], encoded[2], encoded[3],
		encoded[0], encoded[1], encoded[15], encoded[14], encoded[13], encoded[12],
		encoded[11], encoded[10], encoded[9], encoded[8]]
	text := bytes.hex()
	guid := '${text[..8]}-${text[8..12]}-${text[12..16]}-${text[16..20]}-${text[20..]}'
	if !valid_guid(guid) { return error('invalid prepared slot GUID') }
	return guid
}

fn prepared_slot(marker string) !InstalledSlot {
	if !marker.starts_with(prepared_prefix) || marker.len != prepared_prefix.len + 96 {
		return error('expected the marker of a prepared ext2 installation')
	}
	ids := marker[prepared_prefix.len..]
	return InstalledSlot{prepared_guid(ids[..32])!, prepared_guid(ids[32..64])!,
		prepared_guid(ids[64..])!}
}

pub fn collect_installed(challenge string) !InstalledReceipt {
	// The installer itself mounts the new root. The kernel publishes the
	// identity only after an installed boot checked its EFI partition.
	marker := read_small('/proc/vinix_installed_slot', 128)!.trim_space()
	if marker == '' {
		return error('capture the installed boot receipt after a disk-only boot')
	}
	slot := prepared_slot(marker)!
	return InstalledReceipt{measurement: measure(challenge, 'ext2', source_image_id_path)!, slot: slot}
}

pub fn (receipt InstalledReceipt) encode() string {
	return json2.encode(receipt)
}
