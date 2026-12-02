// SPDX-License-Identifier: GPL-2.0-or-later
module remoteshare

import desktop.sessionipc
import tools.packages.audiopcm

#include <signal.h>
#include <sys/wait.h>

fn C.socketpair(int, int, int, &i32) int
fn C.waitpid(int, &i32, int) int
fn C.fork() int
fn C.kill(int, int) int
fn C._exit(int)

const audio_socket_name = 'screen-share-audio'
const audio_clip_request = UploadRequest{
	line: 'POST /audio HTTP/1.0\r\n'
	limit: audiopcm.clip_limit
}
const audio_receive_ms = 30_000
const audio_playback_ms = 10_000

pub enum AudioPhase {
	idle
	waiting
	playing
	complete
	failed
}

struct AudioPlayback {
mut:
	transfer FileUpload
	phase    AudioPhase
	worker   int
	guard    int = -1
	playback_completed bool
}

pub fn (s &Server) audio_phase() AudioPhase { return s.audio.phase }

// Consume the observed playback result independently of the upload reply.
pub fn (mut s Server) take_audio_playback_completed() bool {
	completed := s.audio.playback_completed
	s.audio.playback_completed = false
	return completed
}

pub fn (s &Server) audio_poll_fd() int {
	return if s.audio.transfer.peer >= 0 { s.audio.transfer.peer } else { s.audio.transfer.listener.fd }
}

pub fn (s &Server) audio_poll_events() i16 {
	return if s.audio.phase == .playing && s.audio.worker == 0 { C.POLLOUT } else { C.POLLIN }
}

pub fn (mut s Server) arm_audio(now i64) bool {
	if !s.file_available() || C.getuid() == 0 || s.audio.worker != 0
		|| s.audio.phase in [.waiting, .playing]! || !sessionipc.desktop_peer_connected(s.peer_fd) {
		return false
	}
	listener := transfer_listener(audio_socket_name) or {
		unsafe { err.free() }
		s.audio.phase = .failed
		return false
	}
	s.audio.transfer = FileUpload{ listener: listener, deadline: now + audio_receive_ms, phase: .waiting }
	s.audio.phase = .waiting
	return true
}

pub fn (mut s Server) cancel_audio() {
	if s.audio.phase != .idle { s.audio.finish(.idle) }
}

// A canceled child can still be unwinding a driver operation. Reap it even
// while the share is off and wait to arm another clip until it has exited.
pub fn (mut s Server) reap_canceled_audio() {
	if s.audio.phase != .playing && s.audio.worker > 0 { _ = s.audio.worker_result() }
}

fn (mut a AudioPlayback) close_guard() {
	if a.guard < 0 { return }
	sessionipc.desktop_close(a.guard)
	a.guard = -1
}

fn (mut a AudioPlayback) finish(phase AudioPhase) {
	a.transfer.finish(.idle)
	a.close_guard()
	if a.worker > 0 { C.kill(a.worker, C.SIGUSR1) }
	a.phase = phase
}

fn (mut a AudioPlayback) worker_result() ?bool {
	mut status := i32(0)
	result := C.waitpid(a.worker, &status, C.WNOHANG)
	if result == 0 || (result < 0 && C.errno == C.EINTR) { return none }
	finished := result == a.worker && status == 0
	a.worker = 0
	a.close_guard()
	return finished
}

fn (mut a AudioPlayback) start(now i64) bool {
	if a.transfer.body.len == 0 || a.transfer.body.len % audiopcm.frame_bytes != 0 { return false }
	mut pair := [2]i32{}
	if C.socketpair(C.AF_UNIX, C.SOCK_STREAM, 0, &pair[0]) != 0 { return false }
	defer { sessionipc.desktop_close(pair[1]) }
	if !sessionipc.desktop_set_cloexec(pair[0], true) {
		sessionipc.desktop_close(pair[0])
		return false
	}
	pid := C.fork()
	if pid < 0 {
		sessionipc.desktop_close(pair[0])
		return false
	}
	if pid == 0 { C._exit(if audiopcm.play_clip(pair[1], a.transfer.body) { 0 } else { 1 }) }
	a.guard = pair[0]
	a.worker = pid
	a.transfer.clear_body()
	a.transfer.deadline = now + audio_playback_ms
	a.phase = .playing
	return true
}

// A curl upload keeps this connection open until playback finishes. An EOF,
// a socket error or bytes beyond the declared body revoke the clip.
fn audio_sender_waiting(fd int) bool {
	mut byte := u8(0)
	n := unsafe { C.recv(fd, &byte, 1, C.MSG_PEEK) }
	return n < 0 && C.errno in [C.EINTR, C.EAGAIN, C.EWOULDBLOCK]!
}

fn (mut a AudioPlayback) tick(viewer int, now i64) {
	if a.phase !in [.waiting, .playing]! { return }
	if !sessionipc.desktop_peer_connected(viewer) {
		a.finish(.idle)
		return
	}
	if now >= a.transfer.deadline {
		a.finish(.failed)
		return
	}
	if a.phase == .waiting {
		if !a.transfer.receive(audio_clip_request) {
			a.finish(.failed)
		} else if a.transfer.phase == .acknowledging && (!audio_sender_waiting(a.transfer.peer) || !a.start(now)) {
			a.finish(.failed)
		}
		return
	}
	if !audio_sender_waiting(a.transfer.peer) {
		a.finish(.failed)
		return
	}
	if a.worker > 0 {
		played := a.worker_result() or { return }
		if !played {
			a.finish(.failed)
			return
		}
		a.playback_completed = true
	}
	if !a.transfer.acknowledge(now) {
		a.finish(.failed)
	} else if a.transfer.phase == .ready {
		a.finish(.complete)
	}
}
