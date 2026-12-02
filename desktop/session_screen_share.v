// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import desktop.remoteshare
import desktop.sessioncore
import ui2

const action_screen_share = 'tray.share.panel'
const action_screen_share_open = 'tray.share.open'
const action_screen_share_invite = 'tray.share.invite'
const action_screen_share_approve = 'tray.share.approve'
const action_screen_share_control = 'tray.share.control'
const action_screen_share_stop = 'tray.share.stop'
const action_screen_share_send_text = 'tray.share.text.send'
const action_screen_share_cancel_send = 'tray.share.text.cancel_send'
const action_screen_share_receive_text = 'tray.share.text.receive'
const action_screen_share_copy_text = 'tray.share.text.copy'
const action_screen_share_discard_text = 'tray.share.text.discard'
const action_screen_share_offer_file = 'tray.share.file.offer'
const action_screen_share_cancel_file = 'tray.share.file.cancel'
const action_screen_share_receive_file = 'tray.share.upload.receive'
const action_screen_share_cancel_upload = 'tray.share.upload.cancel'
const action_screen_share_save_upload = 'tray.share.upload.save'
const action_screen_share_allow_audio = 'tray.share.audio.allow'
const action_screen_share_cancel_audio = 'tray.share.audio.cancel'
const screen_share_badge_width = 100
const cancellable_file_phases = [remoteshare.FilePhase.offered, .sending]!
const cancellable_upload_phases = [remoteshare.UploadPhase.waiting, .receiving, .acknowledging, .ready]!
const cancellable_audio_phases = [remoteshare.AudioPhase.waiting, .playing]!

enum ScreenShareLogState {
	inactive
	view_only
	control
}

fn (mut d Desktop) report_screen_share_change() {
	state := if d.screen_share.phase() != .sharing {
		ScreenShareLogState.inactive
	} else if d.screen_share.controlling() {
		ScreenShareLogState.control
	} else {
		ScreenShareLogState.view_only
	}
	previous := d.screen_share_log_state
	if previous == state { return }
	d.screen_share_log_state = state
	journal := diagnosticlog.session(d.home) or {
		unsafe { err.free() }
		return
	}
	if previous == .inactive {
		journal.report(diagnosticlog.event(.screen_share_started, 'screen-share', 0, 0))
	}
	if state == .control {
		journal.report(diagnosticlog.event(.screen_share_control_granted, 'screen-share', 0, 0))
	} else if previous == .control {
		journal.report(diagnosticlog.event(.screen_share_control_revoked, 'screen-share', 0, 0))
	}
	if state == .inactive {
		journal.report(diagnosticlog.event(.screen_share_stopped, 'screen-share', 0, 0))
	}
}

fn (d &Desktop) report_screen_share_transfer(kind diagnosticlog.Kind) {
	journal := diagnosticlog.session(d.home) or {
		unsafe { err.free() }
		return
	}
	journal.report(diagnosticlog.event(kind, 'screen-share', 0, 0))
}

fn screen_share_available() bool {
	return desktop_managed_session && desktop_identity.uid != 0
}

fn (d &Desktop) screen_share_frame() remoteshare.Frame {
	return remoteshare.Frame{
		pixels: d.canvas.pixels
		width:  d.canvas.physical_width
		height: d.canvas.physical_height
		stride: d.canvas.stride
	}
}

fn (mut d Desktop) stop_screen_share() {
	defer { d.report_screen_share_change() }
	if d.hub.dialog.transfer != .none_ { d.finish_shell_dialog('') }
	if d.screen_share.phase() == .off { return }
	d.screen_share.stop()
	d.release_screen_share_input()
	if d.tray.flyout == .share { d.close_tray_flyout() }
	d.dirty = true
}

fn (mut d Desktop) tick_screen_share(presented bool) {
	defer { d.report_screen_share_change() }
	before := d.screen_share.phase()
	clipboard_before := d.screen_share.clipboard_phase()
	clipboard_available_before := d.screen_share.clipboard_available()
	clipboard_send_before := d.screen_share.clipboard_send_pending()
	file_before := d.screen_share.file_phase()
	upload_before := d.screen_share.upload_phase()
	audio_before := d.screen_share.audio_phase()
	d.screen_share.reap_canceled_audio()
	if before == .off { return }
	if !d.running || d.idle.display_off || d.idle.sleep_requested {
		d.stop_screen_share()
		return
	}
	if d.tray.flyout != .share || !d.hub.policy.clipboard_apps {
		d.screen_share.revoke_clipboard()
	}
	if d.tray.flyout != .share { d.screen_share.cancel_audio() }
	d.screen_share.tick(d.screen_share_frame(), presented, monotonic_millis())
	file_after := d.screen_share.file_phase()
	if file_before != .complete && file_after == .complete {
		d.report_screen_share_transfer(.screen_share_file_send_completed)
	}
	if d.screen_share.take_clipboard_send_completed() {
		d.report_screen_share_transfer(.screen_share_clipboard_send_completed)
	}
	if d.screen_share.take_audio_playback_completed() {
		d.report_screen_share_transfer(.screen_share_audio_playback_completed)
	}
	if d.hub.dialog.transfer == .receive && d.screen_share.upload_phase() != .ready {
		d.finish_shell_dialog('')
	}
	after := d.screen_share.phase()
	if d.screen_share.controlling() {
		if d.screen_share_input_blocked() {
			d.revoke_screen_share_control()
		} else if event := d.screen_share.take_input() {
			if !d.screen_share_input.wait_for_local_release {
				match event.kind {
					.key { d.screen_share_key(event.key, event.down) }
					.pointer { d.screen_share_pointer(event) }
				}
			}
		}
	}
	if after == before {
		if d.tray.flyout == .share && (clipboard_before != d.screen_share.clipboard_phase()
			|| clipboard_available_before != d.screen_share.clipboard_available()
			|| clipboard_send_before != d.screen_share.clipboard_send_pending()
			|| file_before != file_after || upload_before != d.screen_share.upload_phase()
			|| audio_before != d.screen_share.audio_phase()) {
			d.dirty = true
		}
		return
	}
	if after == .consent {
		d.open_tray_flyout(.share, action_screen_share)
	} else if after == .off {
		if d.hub.dialog.transfer != .none_ { d.finish_shell_dialog('') }
		d.release_screen_share_input()
		if d.tray.flyout == .share { d.close_tray_flyout() }
	}
	d.dirty = true
}

fn (mut d Desktop) handle_screen_share_action(action string) {
	if !screen_share_available() { return }
	state := d.screen_share.phase()
	if action == action_screen_share || action == action_screen_share_open {
		if d.tray.flyout == .share {
			d.close_tray_flyout()
		} else {
			anchor := if state == .off { d.tray.flyout_anchor } else { action_screen_share }
			d.screen_share_failed = false
			d.open_tray_flyout(.share, anchor)
		}
		return
	}
	// Only the compositor's local panel has these consent controls.
	if d.tray.flyout != .share { return }
	match action {
		action_screen_share_invite {
			if state != .off { return }
			d.screen_share_failed = false
			d.screen_share.invite(monotonic_millis()) or {
				d.screen_share_failed = true
				unsafe { err.free() }
			}
		}
		action_screen_share_approve, action_screen_share_control {
			if state != .consent { return }
			access := if action == action_screen_share_control { remoteshare.Access.control } else { .view_only }
			if d.screen_share.approve_with_access(d.screen_share_frame(), monotonic_millis(), access) {
				if access == .control {
					d.screen_share_input.wait_for_local_release = d.buttons != 0
					d.hub.gesture_pid = 0
					d.hub.gesture_at = 0
				}
				d.close_tray_flyout()
			} else {
				d.screen_share_failed = true
			}
		}
		action_screen_share_stop { d.stop_screen_share() }
		action_screen_share_offer_file { d.open_screen_share_file_dialog(.offer) }
		action_screen_share_cancel_file {
			pending := d.screen_share_file_allowed() && d.screen_share.file_phase() in cancellable_file_phases
			d.screen_share.cancel_file()
			if pending { d.report_screen_share_transfer(.screen_share_file_send_cancelled) }
		}
		action_screen_share_receive_file, action_screen_share_cancel_upload, action_screen_share_save_upload {
			d.screen_share_upload_action(action, monotonic_millis())
		}
		action_screen_share_allow_audio {
			if d.screen_share_file_allowed() && d.screen_share.arm_audio(monotonic_millis()) {
				d.report_screen_share_transfer(.screen_share_audio_receive_approved)
			}
		}
		action_screen_share_cancel_audio {
			pending := d.screen_share_file_allowed() && d.screen_share.audio_phase() in cancellable_audio_phases
			d.screen_share.cancel_audio()
			if pending { d.report_screen_share_transfer(.screen_share_audio_receive_cancelled) }
		}
		action_screen_share_send_text, action_screen_share_cancel_send, action_screen_share_receive_text,
			action_screen_share_copy_text, action_screen_share_discard_text {
			d.screen_share_failed = !d.screen_share_clipboard_action(action, monotonic_millis())
		}
		else { return }
	}
	d.report_screen_share_change()
	d.dirty = true
}

fn (d &Desktop) screen_share_file_allowed() bool {
	return d.running && !d.idle.display_off && !d.idle.sleep_requested && d.screen_share.file_available()
}

fn (mut d Desktop) screen_share_upload_action(action string, now i64) {
	if d.tray.flyout != .share || !d.screen_share_file_allowed() { return }
	match action {
		action_screen_share_receive_file {
			if d.screen_share.arm_upload(now) {
				d.report_screen_share_transfer(.screen_share_file_receive_approved)
			}
		}
		action_screen_share_cancel_upload {
			pending := d.screen_share.upload_phase() in cancellable_upload_phases
			d.screen_share.cancel_upload()
			if pending { d.report_screen_share_transfer(.screen_share_file_receive_cancelled) }
		}
		action_screen_share_save_upload { d.open_screen_share_file_dialog(.receive) }
		else { return }
	}
}

fn (mut d Desktop) open_screen_share_file_dialog(transfer ShareFileDialog) {
	if d.tray.flyout != .share || d.hub.dialog.pid > 0 || !d.screen_share_file_allowed() { return }
	receiving := transfer == .receive
	if receiving && d.screen_share.upload_phase() != .ready { return }
	if !receiving && d.screen_share.file_phase() in [.offered, .sending]! { return }
	directory := sessioncore.text(d.home) or {
		unsafe { err.free() }
		return
	}
	d.close_tray_flyout()
	if !d.screen_share_file_allowed() { return }
	d.show_shell_dialog(ShellDialog{
		pid: C.getpid()
		kind: if receiving { 2 } else { 0 }
		edit: receiving
		transfer: transfer
		directory: directory
	})
}

fn (d &Desktop) screen_share_clipboard_allowed() bool {
	return d.running && !d.idle.display_off && !d.idle.sleep_requested && d.tray.flyout == .share
		&& d.hub.policy.clipboard_apps && d.screen_share.clipboard_available()
}

fn (d &Desktop) screen_share_has_sendable_text() bool {
	if d.hub.clipboard == unsafe { nil } { return false }
	clip := &d.hub.clipboard.current
	return clip.len > 0 && clip.kind == .text && !clip.sensitive
}

fn (mut d Desktop) screen_share_clipboard_action(action string, now i64) bool {
	if !d.screen_share_clipboard_allowed() { return false }
	match action {
		action_screen_share_send_text {
			if !d.screen_share_has_sendable_text() { return false }
			if !d.screen_share.send_clipboard(d.hub.clipboard.current.data(), now) { return false }
			d.report_screen_share_transfer(.screen_share_clipboard_send_approved)
		}
		action_screen_share_cancel_send {
			pending := d.screen_share.clipboard_send_pending()
			d.screen_share.cancel_clipboard_send()
			if pending { d.report_screen_share_transfer(.screen_share_clipboard_send_cancelled) }
		}
		action_screen_share_receive_text {
			if !d.screen_share.arm_clipboard(now) { return false }
			d.report_screen_share_transfer(.screen_share_clipboard_receive_approved)
		}
		action_screen_share_discard_text { d.screen_share.discard_received_clipboard() }
		action_screen_share_copy_text {
			text := d.screen_share.take_clipboard(now) or { return false }
			defer { unsafe { text.free() } }
			d.clipboard.close_request()
			if !d.clipboard.set_local_text(text) { return false }
			// Install the explicitly accepted text for local paste. Its sensitive
			// classification keeps it out of history and out of later sends.
			if !d.record_session_copy(text, C.getpid(), true) { return false }
			d.report_screen_share_transfer(.screen_share_clipboard_receive_copied)
		}
		else { return false }
	}
	return true
}

fn (d &Desktop) screen_share_badge(x int, y int, height int) ui2.Element {
	sharing := d.screen_share.phase() == .sharing
	return ui2.button(action_screen_share,
		if d.screen_share.controlling() { tr('tray.share.control_short') }
		else if sharing { tr('tray.share.active_short') } else { tr('tray.share.title') },
		ui2.rect(f64(x + 1), f64(y + 2), f64(screen_share_badge_width - 2), f64(height - 4)),
		ui2.BoxStyle{ bg: if sharing { u32(0xa62636) } else { u32(0x254978) }, radius: 4 },
		ui2.TextStyle{ color: 0xffffff, size: 11, bold: true, align: .center })
}

fn (d &Desktop) screen_share_controls(mut children []ui2.Element, pad int, width int) int {
	children << tray_flyout_heading(tr('tray.share.title'), pad, 12, width)
	match d.screen_share.phase() {
		.off {
			children << tray_flyout_line(if d.screen_share_failed {
				tr('tray.share.failed')
			} else {
				tr('tray.share.description')
			}, pad, 40, width, true)
			children << d.tray_flyout_button(action_screen_share_invite, tr('tray.share.invite'), pad,
				66, width)
			return 108
		}
		.waiting {
			children << tray_flyout_line(tr('tray.share.waiting'), pad, 40, width, true)
			children << d.tray_flyout_button(action_screen_share_stop, tr('tray.share.cancel'), pad,
				66, width)
			return 108
		}
		.consent {
			children << tray_flyout_line(tr('tray.share.viewer'), pad, 40, width, false)
			children << tray_flyout_line(tr('tray.share.confirm'), pad, 58, width, true)
			children << d.tray_flyout_button(action_screen_share_approve, tr('tray.share.approve'), pad,
				84, width)
			children << d.tray_flyout_button(action_screen_share_control, tr('tray.share.control'), pad,
				120, width)
			children << d.tray_flyout_button(action_screen_share_stop, tr('tray.share.deny'), pad,
				156, width)
			return 198
		}
		.sharing {
			audio := d.screen_share.audio_phase()
			status := match audio {
				.waiting { tr('tray.share.audio.waiting') }
				.playing { tr('tray.share.audio.playing') }
				.complete { tr('tray.share.audio.complete') }
				.failed { tr('tray.share.audio.failed') }
				.idle { if d.screen_share.controlling() { tr('tray.share.control_active') } else { tr('tray.share.active') } }
			}
			children << tray_flyout_line(status, pad, 40, width, audio == .failed)
			mut y := if d.screen_share_clipboard_allowed() {
				d.screen_share_clipboard_controls(mut children, pad, width)
			} else { 66 }
			if d.screen_share_file_allowed() {
				y = d.screen_share_file_controls(mut children, pad, width, y)
				y = d.screen_share_upload_controls(mut children, pad, width, y)
				y = d.screen_share_audio_controls(mut children, pad, width, y)
			}
			children << d.tray_flyout_button(action_screen_share_stop, tr('tray.share.stop'), pad,
				y, width)
			return y + 42
		}
	}
}

fn (d &Desktop) screen_share_clipboard_controls(mut children []ui2.Element, pad int, width int) int {
	if d.screen_share.clipboard_send_pending() {
		children << d.tray_flyout_button(action_screen_share_cancel_send, tr(action_screen_share_cancel_send),
			pad, 66, width)
	} else if d.screen_share_has_sendable_text() {
		children << d.tray_flyout_button(action_screen_share_send_text, tr('tray.share.text.send'), pad,
			66, width)
	}
	if d.screen_share.clipboard_phase() == .idle {
		children << d.tray_flyout_button(action_screen_share_receive_text, tr('tray.share.text.receive'), pad,
			102, width)
	} else {
		children << d.tray_flyout_button(action_screen_share_discard_text, tr('tray.share.text.discard'), pad,
			102, width)
		if d.screen_share.clipboard_phase() == .received {
			children << d.tray_flyout_button(action_screen_share_copy_text, tr('tray.share.text.copy'), pad,
			138, width)
		} else {
			children << tray_flyout_line(tr('tray.share.text.waiting'), pad, 144, width, true)
		}
	}
	if d.screen_share_failed {
		children << tray_flyout_line(tr('tray.share.text.failed'), pad, 174, width, true)
	}
	return 202
}

fn (d &Desktop) screen_share_file_controls(mut children []ui2.Element, pad int, width int, y int) int {
	phase := d.screen_share.file_phase()
	if phase in cancellable_file_phases {
		children << d.tray_flyout_button(action_screen_share_cancel_file, tr('tray.share.file.cancel'), pad, y, width)
	} else {
		children << d.tray_flyout_button(action_screen_share_offer_file, tr('tray.share.file.offer'), pad, y, width)
	}
	if phase == .idle { return y + 36 }
	message := match phase {
		.offered { tr('tray.share.file.waiting') }
		.sending { tr('tray.share.file.sending') }
		.complete { tr('tray.share.file.complete') }
		.failed { tr('tray.share.file.failed') }
		else { '' }
	}
	children << tray_flyout_line(message, pad, y + 42, width, phase == .failed)
	return y + 66
}

fn (d &Desktop) screen_share_upload_controls(mut children []ui2.Element, pad int, width int, y int) int {
	phase := d.screen_share.upload_phase()
	if phase == .ready {
		children << d.tray_flyout_button(action_screen_share_save_upload, tr('tray.share.upload.save'), pad, y, width)
	}
	mut next := if phase == .ready { y + 36 } else { y }
	if phase in cancellable_upload_phases {
		children << d.tray_flyout_button(action_screen_share_cancel_upload, tr('tray.share.upload.cancel'), pad, next, width)
	} else {
		children << d.tray_flyout_button(action_screen_share_receive_file, tr('tray.share.upload.receive'), pad, next, width)
	}
	next += 36
	if phase == .idle { return next }
	label := match phase {
		.waiting, .receiving, .acknowledging { tr('tray.share.upload.waiting') }
		.ready { tr('tray.share.upload.ready') }
		.failed { tr('tray.share.upload.failed') }
		.saved { tr('tray.share.upload.saved') }
		else { '' }
	}
	children << tray_flyout_line(label, pad, next + 6, width, phase == .failed)
	return next + 30
}

fn (d &Desktop) screen_share_audio_controls(mut children []ui2.Element, pad int, width int, y int) int {
	if d.screen_share.audio_phase() in cancellable_audio_phases {
		children << d.tray_flyout_button(action_screen_share_cancel_audio,
			tr(action_screen_share_cancel_audio), pad, y, width)
	} else {
		children << d.tray_flyout_button(action_screen_share_allow_audio,
			tr(action_screen_share_allow_audio), pad, y, width)
	}
	return y + 36
}
