// SPDX-License-Identifier: GPL-2.0-or-later
module networkipv4

import json2

const trial_fingerprint_len = 64
const max_trial_seconds = 120
const inactive_trial_record = 'state\tinactive\n'
const superseded_trial_record = 'state\tsuperseded\n'
const active_trial_prefix = 'state\tactive\nremaining-seconds\t'
const trial_fingerprint_prefix = 'fingerprint\t'
const invalid_trial_status = 'the IPv4 trial supervisor returned an invalid status'

struct TrialStatus {
	version           int = 1
	state             string
	remaining_seconds int    @[omitempty]
	fingerprint       string @[omitempty]
}

fn valid_trial_fingerprint(fingerprint string) bool {
	if fingerprint.len != trial_fingerprint_len { return false }
	for byte in fingerprint {
		if !(byte >= `0` && byte <= `9`) && !(byte >= `a` && byte <= `f`) { return false }
	}
	return true
}

fn trial_seconds_from_record(text string) !int {
	if text.len < 1 || text.len > 3 || text[0] == `0` { return error(invalid_trial_status) }
	mut seconds := 0
	for digit in text {
		if digit < `0` || digit > `9` { return error(invalid_trial_status) }
		seconds = 10 * seconds + int(digit - `0`)
	}
	if seconds > max_trial_seconds { return error(invalid_trial_status) }
	return seconds
}

// The watchdog can outlive the invoking executable. Keep its status packet
// unchanged and verify it before converting it for the JSON caller.
fn trial_status_json(record string) !string {
	match record {
		inactive_trial_record { return json2.encode(TrialStatus{state: 'inactive'}) }
		superseded_trial_record { return json2.encode(TrialStatus{state: 'superseded'}) }
		else {}
	}
	if !record.starts_with(active_trial_prefix) { return error(invalid_trial_status) }
	separator := record.index_after('\n', active_trial_prefix.len) or { return error(invalid_trial_status) }
	digest_start := separator + 1 + trial_fingerprint_prefix.len
	if record.len != digest_start + trial_fingerprint_len + 1 || record[record.len - 1] != `\n` {
		return error(invalid_trial_status)
	}
	field := unsafe { tos(record.str + separator + 1, trial_fingerprint_prefix.len) }
	if field != trial_fingerprint_prefix { return error(invalid_trial_status) }
	digest := unsafe { tos(record.str + digest_start, trial_fingerprint_len) }
	if !valid_trial_fingerprint(digest) { return error(invalid_trial_status) }
	seconds := trial_seconds_from_record(unsafe { tos(record.str + active_trial_prefix.len,
		separator - active_trial_prefix.len) })!
	return json2.encode(TrialStatus{state: 'active', remaining_seconds: seconds, fingerprint: digest})
}
