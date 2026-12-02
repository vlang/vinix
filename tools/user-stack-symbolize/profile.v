// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2

struct ProfileLocation {
	status          string
	image_sha256    ?string
	object_address  ?string
	runtime_address ?string
	function        ?string
	source          ?SourceLocation
}

struct ProfileStack {
	frames []ProfileLocation
mut:
	count int
}

struct ProfileCount {
	location ProfileLocation
mut:
	inclusive int
	leaf      int
}

struct StackProfile {
	version            int = 1
	pid                int
	tid                int
	observation_sha256 string
	maps_sha256        string
	total_samples      int
mut:
	sampled     int
	running     int
	unavailable int
	stacks      []ProfileStack
	locations   []ProfileCount
}

fn profile_location(frame Frame) !ProfileLocation {
	if address := frame.object_address {
		mut location := address
		if offset := frame.function_offset {
			pc := hex_value(address.all_after('0x'))!
			displacement := hex_value(offset.all_after('0x'))!
			if displacement > pc { return error('function offset exceeds its object address') }
			location = '0x${pc - displacement:x}'
		}
		return ProfileLocation{
			status:         frame.status
			image_sha256:   frame.image_sha256
			object_address: location
			function:       frame.function
			source:         frame.source
		}
	}
	return ProfileLocation{
		status:          frame.status
		runtime_address: '0x${frame_address(frame.address)!:x}'
	}
}

fn stack_profile(report ObservationReport) !StackProfile {
	mut profile := StackProfile{
		pid:                report.pid
		tid:                report.tid
		observation_sha256: report.observation_sha256
		maps_sha256:        report.maps_sha256
		total_samples:      report.samples.len
	}
	mut locations := map[string]int{}
	mut stacks := map[string]int{}
	for sample in report.samples {
		match sample.status {
			'running' {
				profile.running++
				continue
			}
			'unavailable' {
				profile.unavailable++
				continue
			}
			'sampled' { profile.sampled++ }
			else { return error('invalid observation status') }
		}
		mut frames := []ProfileLocation{cap: sample.frames.len}
		mut seen := map[int]bool{}
		for index, frame in sample.frames {
			location := profile_location(frame)!
			frames << location
			key := json2.encode(location)
			location_index := locations[key] or {
				next := profile.locations.len
				locations[key] = next
				profile.locations << ProfileCount{ location: location }
				next
			}
			if index == 0 { profile.locations[location_index].leaf++ }
			if location_index !in seen {
				profile.locations[location_index].inclusive++
				seen[location_index] = true
			}
		}
		key := json2.encode(frames)
		if stack_index := stacks[key] {
			profile.stacks[stack_index].count++
		} else {
			stacks[key] = profile.stacks.len
			profile.stacks << ProfileStack{ frames: frames, count: 1 }
		}
	}
	return profile
}
