// SPDX-License-Identifier: GPL-2.0-or-later
module trialboot

fn test_prepared_slot_guid_byte_order() ! {
	marker := prepared_prefix + 'cdef89ab01234567efcdab8967452301' +
		'40000000200000000100000000000080' + '40000000200000000200000000000080'
	assert prepared_slot(marker)! == InstalledSlot{
		disk_guid: '01234567-89ab-cdef-0123-456789abcdef'
		esp_guid:  '20000000-0000-4000-8000-000000000001'
		root_guid: '20000000-0000-4000-8000-000000000002'
	}
	for invalid in [marker[..marker.len - 1], marker + '0', prepared_prefix + '0'.repeat(96),
		'vinix-iso-btrfs-v1-' + marker[prepared_prefix.len..], prepared_prefix + 'z'.repeat(96)] {
		prepared_slot(invalid) or { continue }
		return error('accepted an invalid prepared slot marker')
	}
}
