// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.activityhistory

const activity_history_directory = activityhistory.directory_name
const activity_history_file = activityhistory.file_name
const activity_history_save_interval_ms = activityhistory.checkpoint_ms

struct ActivityHistoryStorage {
mut:
	archive      activityhistory.Archive
	enabled      bool
	failed       bool
	saved_at     u64
	saved_sample u64
	retry_at     u64
}

fn (mut s ActivityHistoryStorage) close() {
	s.archive.close()
	s.enabled = false
	s.retry_at = 0
}

fn (mut r ActivityResources) load_history(home int, now_ms u64, wall_ms u64) {
	retrying := r.storage.retry_at != 0
	r.storage.retry_at = 0
	match r.storage.archive.acquire(home, false) {
		.busy {
			// The session broker holds the same lease during a checkpoint.
			// Leave startup nonblocking and attach on a subsequent app poll.
			r.storage.retry_at = now_ms + 1000
			r.storage.failed = true
			return
		}
		.missing {
			r.storage.failed = false
			return
		}
		.invalid {
			r.storage.failed = true
			return
		}
		.locked {}
	}
	record, state := r.storage.archive.read()
	if state != .loaded || !r.storage.archive.remove_temporary() {
		r.storage.failed = state != .missing
		r.storage.close()
		return
	}
	r.storage.enabled = true
	r.storage.failed = false
	// If startup initially raced another writer, prefer its newer archive to
	// the locally collected points. Live CPU and I/O baselines stay intact.
	if retrying && record.count > 0 { r.reset_aggregate_history() }
	r.restore_history(unsafe { &record }, now_ms, wall_ms)
}

fn (mut r ActivityResources) toggle_history(home int, now_ms u64, wall_ms u64) {
	if r.storage.enabled {
		if r.storage.archive.disable() { r.storage.close() }
		r.storage.failed = r.storage.archive.failed
		return
	}
	if r.storage.archive.acquire(home, true) != .locked {
		r.storage.failed = true
		return
	}
	_, state := r.storage.archive.read()
	// A second instance can become active after this instance started. Never
	// overwrite an archive we did not load with older points from this window.
	if state != .missing {
		r.storage.failed = true
		r.storage.archive.close()
		return
	}
	r.storage.enabled = r.save_history(now_ms, wall_ms)
	if !r.storage.enabled {
		r.storage.close()
	} else if !desktop_preferences_fsync(home) && C.errno != C.EINVAL {
		r.storage.failed = true
	}
}

fn (mut r ActivityResources) save_history(now_ms u64, wall_ms u64) bool {
	// Advance the clock even on failure so an unwritable home is retried at
	// bounded intervals, never at the full sampler frequency.
	r.storage.saved_at = now_ms
	if r.cpu_history.count > 0 && (now_ms == 0 || wall_ms == 0) {
		r.storage.failed = true
		return false
	}
	data := r.encode_history(now_ms, wall_ms)
	defer { unsafe { data.free() } }
	published := r.storage.archive.publish(data, r.storage.enabled)
	r.storage.failed = r.storage.archive.failed
	if published { r.storage.saved_sample = r.last_ms }
	return published
}

fn (mut r ActivityResources) checkpoint_history(now_ms u64, closing bool) {
	if !r.storage.enabled || r.storage.saved_sample == r.last_ms { return }
	if closing || (now_ms > r.storage.saved_at && now_ms - r.storage.saved_at >= activity_history_save_interval_ms) {
		r.save_history(now_ms, activity_history_time())
	}
}
