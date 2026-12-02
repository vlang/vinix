// SPDX-License-Identifier: GPL-2.0-or-later
module diagnosticlog

import time

const follow_poll_interval = 100 * time.millisecond

struct FollowCursor {
mut:
	file   File
	offset i64
}

enum FollowSample {
	skip_retained
	read_retained
	next
}

fn (f File) matches(other File) bool {
	return f.fd >= 0 && other.fd >= 0 && f.dev == other.dev && f.ino == other.ino
}

fn (j Journal) follow_sample(mut cursor FollowCursor, sample FollowSample, visit fn (Event), options ScanOptions) ! {
	mut files := j.files()!
	defer {
		files[0].close()
		files[1].close()
	}
	latest := if files[1].fd >= 0 { 1 } else { 0 }
	mut first := 0
	mut offset := 0
	if sample == .skip_retained {
		first = latest + 1
		offset = files[latest].size
	} else if sample == .next {
		first = 1
		if cursor.file.fd >= 0 {
			if cursor.file.matches(files[0]) {
				first = 0
			} else if !cursor.file.matches(files[1]) {
				return error('diagnostics journal rotated past the follow cursor')
			}
		} else if files[0].fd >= 0 {
			return error('diagnostics journal rotated before the first follow sample')
		}
		offset = cursor.offset
	}
	for index in first .. latest + 1 {
		offset = read_file(files[index], offset, options, visit)!
		if index < latest {
			offset = 0
		}
	}
	// Keep the inode alive between samples so an unrelated new file cannot
	// reuse its identity if the journal rotates more than once.
	cursor.file.close()
	cursor.file = files[latest]
	files[latest] = File{}
	cursor.offset = offset
}

// follow streams records appended after the initial journal snapshot.
pub fn (j Journal) follow(seconds int, visit fn (Event), options ScanOptions) ! {
	j.follow_from(seconds, visit, options, .skip_retained)!
}

// follow_retained reads the bounded retained snapshot, then follows new records.
pub fn (j Journal) follow_retained(seconds int, visit fn (Event), options ScanOptions) ! {
	j.follow_from(seconds, visit, options, .read_retained)!
}

fn (j Journal) follow_from(seconds int, visit fn (Event), options ScanOptions, initial FollowSample) ! {
	if seconds < 1 || seconds > 30 {
		return error('diagnostics follow duration must be 1 to 30 seconds')
	}
	options.validate()!
	mut cursor := FollowCursor{}
	defer { cursor.file.close() }
	j.follow_sample(mut cursor, initial, visit, options)!
	deadline := time.sys_mono_now() + i64(seconds) * time.second
	for {
		remaining := deadline - time.sys_mono_now()
		if remaining > 0 {
			time.sleep(time.Duration(if remaining < follow_poll_interval {
				remaining
			} else {
				follow_poll_interval
			}))
		}
		j.follow_sample(mut cursor, .next, visit, options) or {
			if err.code() == journal_busy_code && time.sys_mono_now() < deadline {
				unsafe { err.free() }
				continue
			}
			return err
		}
		if time.sys_mono_now() >= deadline {
			return
		}
	}
}
