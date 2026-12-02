// SPDX-License-Identifier: GPL-2.0-or-later
module diagnosticlog

pub struct DesktopHealthReceipt {
pub:
	format    int    @[required]
	challenge string @[required]
	boot_id   string @[required]
	state     string @[required]
}

pub fn valid_health_challenge(challenge string) bool {
	if challenge.len != 64 { return false }
	for byte in challenge {
		if !(byte >= `0` && byte <= `9`) && !(byte >= `a` && byte <= `f`) { return false }
	}
	return true
}
