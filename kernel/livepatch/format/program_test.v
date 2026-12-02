// SPDX-License-Identifier: GPL-2.0-or-later
module format

fn test_verified_echo_expression() {
	command := parse('${echo_target} 4 ipv6 not length 520 le or\n') or { panic('valid program') }
	assert command.generation == 4
	assert !command.rollback
	assert command.program.allow(521, false)
	assert command.program.allow(520, true)
	assert !command.program.allow(521, true)
}

fn test_reject_incompatible_or_malformed_programs() {
	for text in [
		'icmp-echo/v2 0 1',
		'${echo_target} 18446744073709551616 1',
		'${echo_target} 0',
		'${echo_target} 0 le',
		'${echo_target} 0 1 and',
		'${echo_target} 0 1 2',
		'${echo_target} 0 length 65536 le',
		'${echo_target} 0 1 jump',
		'${echo_target} 0 1\x00',
		'${echo_target} 0 rollback 1',
		'${echo_target} 0 1 ' + 'not '.repeat(16),
		'${echo_target} 0 1 ' + ' '.repeat(max_write),
	] {
		assert parse(text) == none, text
	}
}

fn test_rollback_and_identity() {
	command := parse('${echo_target}\t18446744073709551615 rollback\r\n') or { panic('valid rollback') }
	assert command.rollback
	assert command.generation == ~u64(0)
	assert !command.program.active()
	assert command.program.allow(65535, true)
}
