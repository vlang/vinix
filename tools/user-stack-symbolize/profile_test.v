// SPDX-License-Identifier: GPL-2.0-or-later
module main

fn profile_symbol(digest string, name string, address string, offset string) Frame {
	return Frame{
		address:         '0x1234'
		status:          'symbolized'
		image_sha256:    digest
		object_address:  address
		function:        name
		function_offset: offset
	}
}

fn test_profile_groups_offsets_by_function_and_counts_recursive_inclusion_once() ! {
	site_a := profile_symbol('a'.repeat(64), 'blocked', '0x105', '0x5')
	site_b := profile_symbol('a'.repeat(64), 'blocked', '0x10e', '0xe')
	wrapper := profile_symbol('a'.repeat(64), 'wrapper', '0x20a', '0xa')
	other_image := profile_symbol('b'.repeat(64), 'blocked', '0x105', '0x5')
	other_function := profile_symbol('a'.repeat(64), 'blocked', '0x305', '0x5')
	report := ObservationReport{
		pid:                7
		tid:                9
		observation_sha256: '1'.repeat(64)
		maps_sha256:        '2'.repeat(64)
		samples:            [
			ResolvedSample{0, 'sampled', [site_a, site_b, wrapper]},
			ResolvedSample{1, 'running', []},
			ResolvedSample{2, 'sampled', [site_b, site_a, wrapper]},
			ResolvedSample{3, 'unavailable', []},
			ResolvedSample{4, 'sampled', [other_image, other_function]},
		]
	}
	profile := stack_profile(report)!
	assert profile.pid == 7
	assert profile.tid == 9
	assert profile.observation_sha256 == report.observation_sha256
	assert profile.maps_sha256 == report.maps_sha256
	assert profile.total_samples == 5
	assert profile.sampled == 3
	assert profile.running == 1
	assert profile.unavailable == 1
	assert profile.stacks.len == 2
	assert profile.stacks[0].count == 2
	assert profile.stacks[0].frames[0] == profile.stacks[0].frames[1]
	assert profile.stacks[0].frames[0].object_address or { '' } == '0x100'
	assert profile.locations.len == 4
	assert profile.locations.map(it.inclusive) == [2, 2, 1, 1]
	assert profile.locations.map(it.leaf) == [2, 0, 1, 0]
}

fn test_profile_distinguishes_source_lines_and_keeps_unresolved_addresses() ! {
	mut first := profile_symbol('a'.repeat(64), 'blocked', '0x105', '0x5')
	first.source = SourceLocation{'fixture.v', 7, 2}
	mut second := first
	second.source = SourceLocation{'fixture.v', 8, 2}
	missing := Frame{ address: '0x0012', status: 'object_missing' }
	unmapped := Frame{ address: '0x0013', status: 'unmapped' }
	report := ObservationReport{
		samples: [
			ResolvedSample{0, 'sampled', [first, missing, unmapped]},
			ResolvedSample{1, 'sampled', [second, missing, unmapped]},
		]
	}
	profile := stack_profile(report)!
	assert profile.stacks.len == 2
	assert profile.locations.len == 4
	assert profile.locations[1].location.runtime_address or { '' } == '0x12'
	assert profile.locations[1].location.status == 'object_missing'
	assert profile.locations[2].location.runtime_address or { '' } == '0x13'
	assert profile.locations[2].location.status == 'unmapped'
	assert profile.locations.map(it.inclusive) == [1, 2, 2, 1]
	assert profile.locations.map(it.leaf) == [1, 0, 0, 1]
}
