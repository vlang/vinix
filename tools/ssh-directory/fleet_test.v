// SPDX-License-Identifier: GPL-2.0-or-later
module main

import accountcore
import encoding.base64
import tools.fleet.fleetcore

const test_authority = 'SHA256:17l6/d0eYT4dFTS7ILvmeQB1U2/CoGfBn24IwpCKDiU'
const test_other_authority = 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'

fn test_fleet_review_rejects_cross_authority_inventory() ! {
	first := accountcore.SshEnrollmentSnapshot{'alice', 1000, 'alice@example.test', test_authority, 'a'.repeat(64)}
	foreign := accountcore.SshEnrollmentSnapshot{'bob', 1001, 'bob@example.test', test_other_authority, 'b'.repeat(64)}
	assert checked_inventory('', test_authority)!.len == 0
	assert checked_inventory(first.encode(), test_authority)! == [first]
	checked_inventory(first.encode() + foreign.encode(), test_authority) or {
		assert err.msg().contains('different authority')
		return
	}
	assert false, 'accepted another SSH authority in the captured inventory'
}

fn test_fleet_receipt_rejects_cross_authority_or_directory_review() ! {
	mut wire := '\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x20'.bytes()
	wire << []u8{len: 32}
	host := fleetcore.Host{
		name: 'test-one'
		address: '127.0.0.1'
		port: 2201
		user: 'admin'
		key: base64.encode(wire)
		lock_path: '/unused'
	}
	source := accountcore.SshDirectorySource{'ldap.example.test:636', 'a'.repeat(64), 'dc=example,dc=test'}
	review := accountcore.SshDirectoryReview{
		source: source
		result: 'absent'
		principal: '-'
		snapshot: accountcore.SshEnrollmentSnapshot{'alice', 1000, 'alice@example.test', test_authority, 'b'.repeat(64)}
	}
	body := batch_review_header + '1\n' + review.encode()
	receipt := FleetReceipt{test_authority, source, [FleetEntry{host, body}]}
	assert parse_fleet_receipt(receipt.encode())!.entries[0].report == body
	assert parse_fleet_receipt(FleetReceipt{test_authority, source, [FleetEntry{host, ''}]}.encode())!.entries[0].report == ''
	for invalid in [receipt.encode().replace(test_authority, test_other_authority),
		receipt.encode().replace('ldap.example.test', 'different.example.test')] {
		parse_fleet_receipt(invalid) or {
			assert err.msg().contains('different directory or SSH authority')
			continue
		}
		assert false, 'accepted a host report from another review scope'
	}
}
