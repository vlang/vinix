// SPDX-License-Identifier: GPL-2.0-or-later
module releaseversion

fn test_release_tags_use_real_dates_and_numeric_suffixes() ! {
	assert parse('iso-2024-02-29')! == Version{'stable', '2024-02-29', 1}
	assert parse('iso-preview-2026-12-01-10')! == Version{'preview', '2026-12-01', 10}
	for tag in ['iso-2026-02-29', 'iso-2026-13-01', 'iso-2026-12-00', 'iso-0000-01-01',
		'iso-2026-12-01-', 'iso-2026-12-01-02', 'iso-2026-12-01-1', 'iso-2026-12-01-4294967296',
		'iso-2026-1-01', 'iso-preview-2026-12-01-2x', 'nightly-2026-12-01', 'development'] {
		if _ := parse(tag) { return error('accepted malformed release tag ${tag}') }
	}
}
