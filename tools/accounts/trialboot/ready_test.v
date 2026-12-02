// SPDX-License-Identifier: GPL-2.0-or-later
module trialboot

import desktop.diagnosticlog
import os
import tools.sourcecommand

fn test_desktop_ready_requires_current_boot_record_from_boot_probe() ! {
	work := sourcecommand.temporary('vinix-trial-ready')!
	defer { os.rmdir_all(work) or {} }
	journal := diagnosticlog.session(work)!
	probe := diagnosticlog.event(.desktop_ready, 'desktop', 0, 8)
	journal.append(probe)!
	path := os.join_path(work, '.vinix-diagnostics', 'events.jsonl')
	previous := '11111111-2222-4333-8444-555555555555'
	current := '66666666-7777-4888-9999-aaaaaaaaaaaa'
	old := diagnosticlog.json_line(diagnosticlog.Event{...probe, boot_id: previous})
	imposter := diagnosticlog.json_line(diagnosticlog.Event{...probe, boot_id: current, pid: 123})
	os.write_file(path, old + '\n' + imposter + '\n')!
	if _ := require_desktop_ready(journal, current) {
		return error('accepted previous-boot or unrelated readiness')
	}
	live := diagnosticlog.json_line(diagnosticlog.Event{...probe, boot_id: current})
	os.write_file(path, old + '\n' + live + '\n')!
	require_desktop_ready(journal, current)!
}
