// SPDX-License-Identifier: GPL-2.0-or-later
module admincli

import json2

fn test_release_status_uses_numeric_order_within_the_same_channel() {
	assert release_status('iso-2026-12-01-2', 'iso-2026-12-01-10').comparison == .cached_newer
	assert release_status('iso-2026-12-02', 'iso-2026-12-01-10').comparison == .installed_newer
	assert release_status('iso-preview-2026-12-01', 'iso-preview-2026-12-01').comparison == .same_release
	assert release_status('iso-preview-2026-12-01', 'iso-2026-12-02').comparison == .different_channel
}

fn test_release_status_json_excludes_invalid_tags_and_internal_version_fields() {
	valid := release_status('iso-preview-2024-02-29', 'iso-2024-02-30')
	assert json2.encode(valid) == '{"version":1,"installed":{"tag":"iso-preview-2024-02-29","channel":"preview"},"cached_latest":null,"comparison":"unknown"}'
	assert json2.encode(release_status('iso-invalid', none)) == '{"version":1,"installed":null,"cached_latest":null,"comparison":"unknown"}'
}
