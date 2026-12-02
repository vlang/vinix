// SPDX-License-Identifier: GPL-2.0-or-later
module networkipv4

import desktop.diagnosticlog

fn test_trial_outcomes_keep_the_legacy_exit_codes() {
	assert TrialResult.confirmed.exit_code() == 0
	assert TrialResult.restored.exit_code() == 1
	assert TrialResult.cancelled.exit_code() == 1
	assert TrialResult.superseded.exit_code() == 2
	assert TrialResult.restore_failed.exit_code() == 3
	assert TrialResult.start_failed.exit_code() == 4
}

fn test_trial_outcomes_have_distinct_exportable_kinds() ! {
	for result, expected in {
		TrialResult.confirmed:      'ipv4_trial_confirmed'
		TrialResult.cancelled:      'ipv4_trial_cancelled'
		TrialResult.restored:       'ipv4_trial_expired'
		TrialResult.superseded:     'ipv4_trial_superseded'
		TrialResult.restore_failed: 'ipv4_trial_restore_failed'
	} {
		kind := result.outcome_kind() or { return error('missing event kind for ${result}') }
		parsed := diagnosticlog.kind_named(expected) or { return error('unknown event kind ${expected}') }
		assert kind.str() == expected
		assert parsed == kind
	}
	assert TrialResult.start_failed.outcome_kind() == none
}
