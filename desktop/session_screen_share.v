// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.remoteshare
import ui2

const action_screen_share = 'tray.share.panel'
const action_screen_share_open = 'tray.share.open'
const action_screen_share_invite = 'tray.share.invite'
const action_screen_share_approve = 'tray.share.approve'
const action_screen_share_control = 'tray.share.control'
const action_screen_share_stop = 'tray.share.stop'
const screen_share_badge_width = 100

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
	if d.screen_share.phase() == .off { return }
	d.screen_share.stop()
	d.release_screen_share_input()
	if d.tray.flyout == .share { d.close_tray_flyout() }
	d.dirty = true
}

fn (mut d Desktop) tick_screen_share(presented bool) {
	before := d.screen_share.phase()
	if before == .off { return }
	if !d.running || d.idle.display_off || d.idle.sleep_requested {
		d.stop_screen_share()
		return
	}
	d.screen_share.tick(d.screen_share_frame(), presented, monotonic_millis())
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
	if after == before { return }
	if after == .consent {
		d.open_tray_flyout(.share, action_screen_share)
	} else if after == .off {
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
		else { return }
	}
	d.dirty = true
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
			children << tray_flyout_line(if d.screen_share.controlling() { tr('tray.share.control_active') }
			else { tr('tray.share.active') }, pad, 40, width, false)
			children << d.tray_flyout_button(action_screen_share_stop, tr('tray.share.stop'), pad,
				66, width)
			return 108
		}
	}
}
