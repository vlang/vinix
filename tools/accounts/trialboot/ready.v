// SPDX-License-Identifier: GPL-2.0-or-later
module trialboot

import desktop.diagnosticlog
import json2

pub const desktop_ready_condition = 'desktop-first-frame'

pub struct InstalledReadyReceipt {
pub:
	format    int              @[required]
	installed InstalledReceipt @[required]
	boot_id   string           @[required]
	condition string           @[required]
}

fn require_desktop_ready(journal diagnosticlog.Journal, boot_id string) ! {
	mut ready := [1]bool{}
	journal.scan(fn [mut ready] (entry diagnosticlog.Event) {
		if entry.kind == .desktop_ready && entry.component == 'desktop' && entry.pid == 0 {
			ready[0] = true
		}
	}, boot_id: boot_id)!
	if !ready[0] { return error('the current boot has no desktop first-frame record') }
}

pub fn collect_installed_ready(challenge string) !InstalledReadyReceipt {
	// Only the root-owned system journal records the boot helper's probe.
	journal := diagnosticlog.system()!
	boot_id := diagnosticlog.current_boot_id()!
	installed := collect_installed(challenge)!
	require_desktop_ready(journal, boot_id)!
	return InstalledReadyReceipt{1, installed, boot_id, desktop_ready_condition}
}

pub fn (receipt InstalledReadyReceipt) encode() string {
	return json2.encode(receipt)
}
