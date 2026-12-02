// SPDX-License-Identifier: GPL-2.0-or-later
module networkipv4

import desktop.diagnosticlog

enum TrialResult {
	confirmed
	restored
	superseded
	restore_failed
	start_failed
	cancelled
}

// Both restoration paths use the legacy watchdog exit code 1.
fn (result TrialResult) exit_code() int {
	return if result == .cancelled { int(TrialResult.restored) } else { int(result) }
}

fn (result TrialResult) outcome_kind() ?diagnosticlog.Kind {
	return match result {
		.confirmed { diagnosticlog.Kind.ipv4_trial_confirmed }
		.restored { diagnosticlog.Kind.ipv4_trial_expired }
		.superseded { diagnosticlog.Kind.ipv4_trial_superseded }
		.restore_failed { diagnosticlog.Kind.ipv4_trial_restore_failed }
		.cancelled { diagnosticlog.Kind.ipv4_trial_cancelled }
		.start_failed { none }
	}
}
