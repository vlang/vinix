// SPDX-License-Identifier: GPL-2.0-or-later
module diagnosticlog

fn test_service_check_kinds_keep_legacy_ordinals() {
	legacy := stored_kind('26') or { panic('missing legacy kind') }
	assert legacy == .screen_share_audio_receive_approved
	for kind in [Kind.service_check_passed, .service_check_failed] {
		line := json_line(event(kind, 'sshd', 0, 0))
		record := decode_record(line, ScanOptions{}) or { panic('missing check record') }
		assert record.kind == kind && record.component == 'sshd' && record.pid == 0 && record.value == 0
	}
}
