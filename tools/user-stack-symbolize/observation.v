// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2

const observation_sample_limit = 31
const observation_limit = 32 * 1024

struct ObservedTask {
	version int @[required]
	pid     int @[required]
	tid     int @[required]
}

struct ObservationSample {
	elapsed_ms i64          @[required]
	task       ObservedTask @[required]
	stack      Stack        @[required]
}

struct Observation {
	version int                 @[required]
	samples []ObservationSample @[required]
}

struct ResolvedSample {
	elapsed_ms i64
	status     string
	frames     []Frame
}

struct ObservationReport {
	version            int = 1
	pid                int
	tid                int
	observation_sha256 string
	maps_sha256        string
	samples            []ResolvedSample
}

fn parse_observation(data string) !Observation {
	observation := json2.decode[Observation](data) or { return error('invalid stack observation JSON') }
	if observation.version != 1 || observation.samples.len < 2
		|| observation.samples.len > observation_sample_limit {
		return error('invalid version 1 stack observation')
	}
	target := observation.samples[0].task
	mut previous := i64(-1)
	for sample in observation.samples {
		if sample.elapsed_ms <= previous {
			return error('stack observation times must be nonnegative and increasing')
		}
		previous = sample.elapsed_ms
		validate_stack(sample.stack)!
		if sample.task.version != 1 || sample.task.pid != target.pid || sample.task.tid != target.tid
			|| sample.task.pid != sample.stack.pid || sample.task.tid != sample.stack.tid {
			return error('stack observation must describe the same task throughout')
		}
	}
	return observation
}

fn symbolize_observation(args []string, source_lines bool) !ObservationReport {
	data := pinned_bytes(args[0], args[1], observation_limit, 'observation')!
	observation := parse_observation(data.bytestr())!
	mut unique := []string{}
	mut index := map[string]int{}
	for sample in observation.samples {
		for address in sample.stack.frames {
			if address !in index {
				index[address] = unique.len
				unique << address
			}
		}
	}
	frames := symbolize_frames(args[2..], unique, source_lines)!
	mut samples := []ResolvedSample{cap: observation.samples.len}
	for sample in observation.samples {
		samples << ResolvedSample{
			elapsed_ms: sample.elapsed_ms
			status:     sample.stack.status
			frames:     sample.stack.frames.map(frames[index[it]])
		}
	}
	return ObservationReport{
		pid:                observation.samples[0].task.pid
		tid:                observation.samples[0].task.tid
		observation_sha256: args[1]
		maps_sha256:        args[3]
		samples:            samples
	}
}
