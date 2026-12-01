// SPDX-License-Identifier: GPL-2.0-or-later
module main

#include <sys/file.h>

const activity_history_directory = '.vinix-activity-history'
const activity_history_file = 'samples.v1'
const activity_history_temporary = 'samples.tmp'

struct ActivityHistoryStorage {
mut:
	directory    int = -1
	lock         int = -1
	enabled      bool
	failed       bool
	saved_at     u64
	saved_sample u64
}

fn (mut s ActivityHistoryStorage) close() {
	if s.lock >= 0 { desktop_close(s.lock) }
	if s.directory >= 0 { desktop_close(s.directory) }
	s.lock = -1
	s.directory = -1
	s.enabled = false
}

// -1 is an absent file, -2 is unreadable or unsuitable. Use owner-only
// ordinary files with one link, including the sibling lock and temporary.
fn activity_history_open_file(directory int, name string, flags int, mut info C.stat) int {
	fd := C.openat(directory, &char(name.str), flags | C.O_NOFOLLOW | C.O_CLOEXEC | C.O_NONBLOCK, 0o600)
	if fd < 0 { return if C.errno == C.ENOENT { -1 } else { -2 } }
	if unsafe { C.fstat(fd, &info) } != 0 || info.st_uid != C.getuid() || info.st_nlink != 1
		|| u32(info.st_mode) & (u32(C.S_IFMT) | 0o7777) != u32(C.S_IFREG) | 0o600
		|| info.st_size < 0 || info.st_size > activity_history_limit {
		desktop_close(fd)
		return -2
	}
	return fd
}

fn activity_history_open_directory(home int, create bool) int {
	if home < 0 || C.getuid() != C.geteuid() { return if create { -2 } else { -1 } }
	mut info := C.stat{}
	if unsafe { C.fstat(home, &info) } != 0 || info.st_uid != C.getuid() || u32(info.st_mode) & 0o022 != 0 {
		return if create { -2 } else { -1 }
	}
	if create && C.mkdirat(home, &char(activity_history_directory.str), 0o700) != 0 && C.errno != C.EEXIST {
		return -2
	}
	directory := C.openat(home, &char(activity_history_directory.str), C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC | C.O_NOFOLLOW, 0)
	if directory < 0 { return if C.errno == C.ENOENT { -1 } else { -2 } }
	if unsafe { C.fstat(directory, &info) } != 0 || info.st_uid != C.getuid() || u32(info.st_mode) & 0o7777 != 0o700 {
		desktop_close(directory)
		return -2
	}
	return directory
}

fn (mut s ActivityHistoryStorage) acquire(home int, create bool) bool {
	if s.directory >= 0 { return true }
	s.directory = activity_history_open_directory(home, create)
	if s.directory < 0 {
		s.failed = s.directory == -2 || create
		return false
	}
	mut info := C.stat{}
	s.lock = activity_history_open_file(s.directory, 'lock', C.O_RDWR | C.O_CREAT, mut info)
	if s.lock < 0 || C.flock(s.lock, C.LOCK_EX | C.LOCK_NB) != 0 {
		s.close()
		s.failed = true
		return false
	}
	return true
}

fn (s &ActivityHistoryStorage) read() (ActivityHistoryRecord, PreferenceFileState) {
	mut info := C.stat{}
	fd := activity_history_open_file(s.directory, activity_history_file, C.O_RDONLY, mut info)
	if fd < 0 {
		return ActivityHistoryRecord{}, if fd == -1 {
			PreferenceFileState.missing
		} else {
			PreferenceFileState.invalid
		}
	}
	defer { desktop_close(fd) }
	if info.st_size < activity_history_magic.len { return ActivityHistoryRecord{}, .invalid }
	// Read through the admitted descriptor and probe one trailing byte to
	// detect growth. The bounded allocation is owned under -manualfree.
	mut data := []u8{len: int(info.st_size)}
	defer { unsafe { data.free() } }
	mut used := 0
	mut retries := 0
	for used < data.len {
		count := desktop_read(fd, unsafe { &data[used] }, u64(data.len - used))
		if count < 0 && C.errno == C.EINTR && retries < 8 {
			retries++
			continue
		}
		if count < 0 { return ActivityHistoryRecord{}, .invalid }
		if count == 0 { break }
		used += int(count)
	}
	mut trailing := u8(0)
	if used != data.len || desktop_read(fd, unsafe { &trailing }, 1) != 0 {
		return ActivityHistoryRecord{}, .invalid
	}
	record := activity_history_decode(data) or { return ActivityHistoryRecord{}, .invalid }
	return record, .loaded
}

fn (s &ActivityHistoryStorage) remove_temporary() bool {
	mut info := C.stat{}
	fd := activity_history_open_file(s.directory, activity_history_temporary, C.O_RDONLY, mut info)
	if fd < 0 { return fd == -1 }
	defer { desktop_close(fd) }
	return activity_preferences_own_temporary(s.directory, activity_history_temporary, info)
		&& C.unlinkat(s.directory, &char(activity_history_temporary.str), 0) == 0
}

fn (mut s ActivityHistoryStorage) publish(data []u8) bool {
	if !s.remove_temporary() {
		s.failed = true
		return false
	}
	mut expected := C.stat{}
	old := activity_history_open_file(s.directory, activity_history_file, C.O_RDONLY, mut expected)
	if old == -2 {
		s.failed = true
		return false
	}
	defer { if old >= 0 { desktop_close(old) } }
	temporary := &char(activity_history_temporary.str)
	fd := C.openat(s.directory, temporary, C.O_WRONLY | C.O_CREAT | C.O_EXCL | C.O_CLOEXEC | C.O_NOFOLLOW, 0o600)
	if fd < 0 {
		s.failed = true
		return false
	}
	mut info := C.stat{}
	identified := unsafe { C.fstat(fd, &info) } == 0
	mut published := false
	defer {
		if !published && identified {
			activity_preferences_remove_temporary(s.directory, activity_history_temporary, info)
		}
		desktop_close(fd)
	}
	if !identified || !desktop_write_all(fd, data.data, u64(data.len)) || !desktop_preferences_fsync(fd)
		|| !activity_preferences_own_temporary(s.directory, activity_history_temporary, info) {
		s.failed = true
		return false
	}
	mut current := C.stat{}
	known := unsafe { C.fstatat(s.directory, &char(activity_history_file.str), &current, C.AT_SYMLINK_NOFOLLOW) } == 0
	if (old >= 0 && (!known || current.st_dev != expected.st_dev || current.st_ino != expected.st_ino))
		|| (old < 0 && (known || C.errno != C.ENOENT))
		|| C.renameat(s.directory, temporary, s.directory, &char(activity_history_file.str)) != 0 {
		s.failed = true
		return false
	}
	published = true
	s.failed = !archive_sync_parent(s.directory, fd)
	return true
}

fn (mut s ActivityHistoryStorage) disable() {
	mut info := C.stat{}
	fd := activity_history_open_file(s.directory, activity_history_file, C.O_RDONLY, mut info)
	if fd == -1 && s.remove_temporary() {
		s.close()
		s.failed = false
		return
	}
	if fd < 0 || !s.remove_temporary() || !activity_preferences_own_temporary(s.directory, activity_history_file, info)
		|| C.unlinkat(s.directory, &char(activity_history_file.str), 0) != 0 {
		if fd >= 0 { desktop_close(fd) }
		s.failed = true
		return
	}
	s.failed = !archive_sync_parent(s.directory, fd)
	desktop_close(fd)
	s.close()
}

fn (mut r ActivityResources) load_history(home int, now_ms u64, wall_ms u64) {
	if !r.storage.acquire(home, false) { return }
	record, state := r.storage.read()
	if state != .loaded || !r.storage.remove_temporary() {
		r.storage.failed = state != .missing
		r.storage.close()
		return
	}
	r.storage.enabled = true
	r.restore_history(unsafe { &record }, now_ms, wall_ms)
}

fn (mut r ActivityResources) toggle_history(home int, now_ms u64, wall_ms u64) {
	if r.storage.enabled {
		r.storage.disable()
		return
	}
	if !r.storage.acquire(home, true) { return }
	_, state := r.storage.read()
	// A second instance can become active after this instance started. Never
	// overwrite an archive we did not load with older points from this window.
	if state != .missing {
		r.storage.failed = true
		r.storage.close()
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
	if r.storage.publish(data) {
		r.storage.saved_sample = r.last_ms
		return true
	}
	return false
}

fn (mut r ActivityResources) checkpoint_history(now_ms u64, closing bool) {
	if !r.storage.enabled || r.storage.saved_sample == r.last_ms { return }
	if closing || (now_ms > r.storage.saved_at && now_ms - r.storage.saved_at >= activity_history_save_interval_ms) {
		r.save_history(now_ms, activity_history_time())
	}
}
