// SPDX-License-Identifier: GPL-2.0-or-later
module main

import math
import os
import ui2

const ink = u32(0x152a40)
const muted = u32(0x53677a)
const accent = u32(0x1469c8)
const mist = u32(0xe8f0fa)
const background = u32(0xf3f6fb)

fn action(id string, title_ string, x f64, y f64, w f64, primary bool) ui2.Element {
	return ui2.button(id, title_, ui2.rect(x, y, w, 34), ui2.BoxStyle{
		bg:     if primary { accent } else { mist }
		radius: 7
	}, ui2.TextStyle{ color: if primary { u32(0xffffff) } else { ink }, bold: true, size: 13 })
}

fn text_line(text string, x f64, y f64, w f64, h f64, size f64, color u32, bold bool, lines int) ui2.Element {
	return ui2.label('', text, ui2.rect(x, y, w, h), ui2.TextStyle{
		color: color
		size:  size
		bold:  bold
		lines: lines
	})
}

fn build() ui2.Element {
	frame := ui2.bounds()
	margin := if frame.width < 410 { 16.0 } else { 28.0 }
	width := math.max(1, frame.width - 2 * margin)
	mut children := []ui2.Element{}
	children << text_line(title, margin, 17, width, 38, 27, ink, true, 1)
	children << text_line('Share files on the same Wi-Fi network', margin, 56, width, 24,
		14, muted, false, 1)
	if !app.busy {
		children << action('send-tab', 'Send', margin, 96, 104, app.screen == .send)
		children << action('receive-tab', 'Receive', margin + 112, 96, 104, app.screen == .receive)
	}
	y := if app.busy { 100.0 } else { 146.0 }
	height := math.max(1, frame.height - y - margin)
	mut content := []ui2.Element{}
	if app.busy {
		build_job(mut content, width)
	} else if app.screen == .receive {
		build_receive(mut content, width)
	} else {
		build_send(mut content, width, height)
	}
	children << ui2.view('transfer-panel', ui2.rect(margin, y, width, height),
		ui2.BoxStyle{ bg: 0xffffff, radius: 12 }, content)
	if app.picker.visible {
		children << app.picker.render(frame)
	}
	return ui2.screen(background, children)
}

fn build_send(mut content []ui2.Element, width f64, height f64) {
	content << text_line('File to send', 16, 13, width - 32, 23, 14, muted, false, 1)
	content << action('file', if app.path == '' { 'Choose file…' } else { 'Change…' }, width - 126,
		40, 110, app.path == '')
	content << text_line(if app.path == '' { 'No file selected' } else { os.base(app.path) },
		16, 40, math.max(1, width - 154), 34, 16, ink, true, 1)
	if app.path == '' {
		build_status(mut content, width, 94,
			'Open Vinix AirDrop on the other device and turn on Receive.')
		return
	}
	content << text_line('Nearby devices', 16, 86, width - 132, 30, 17, ink, true, 1)
	content << action('search', 'Refresh', width - 108, 85, 92, false)
	list_height := math.max(36, height - 236)
	if app.peers.len > 0 {
		mut rows := []ui2.Element{cap: app.peers.len}
		for i, peer in app.peers {
			rows << ui2.button('peer-${i}', '${peer.name}  ·  ${peer.ip}', ui2.rect(0, f64(i) * 36,
				width - 32, 33), ui2.BoxStyle{ bg: mist, radius: 5 },
				ui2.TextStyle{ color: ink, size: 13 })
		}
		content << ui2.scroll('nearby', ui2.rect(16, 125, width - 32, list_height), 0xffffff, rows)
	}
	y := 134 + if app.peers.len > 0 { list_height } else { 0 }
	content << ui2.text_field_with_submit('address', 'connect', 'Or enter an IPv4 address', '',
		ui2.rect(16, y, math.max(1, width - 136), 34), ui2.BoxStyle{ bg: background, radius: 6 },
		ui2.TextStyle{ color: ink, size: 13 }, ui2.keyboard_default)
	content << action('connect', 'Connect', width - 112, y, 96, false)
	build_status(mut content, width, y + 43, app.status)
}

fn build_receive(mut content []ui2.Element, width f64) {
	content << text_line('Receive folder', 16, 13, width - 32, 23, 14, muted, false, 1)
	content << text_line(app.folder, 16, 40, math.max(1, width - 150), 34, 15, ink, true, 1)
	content << action('folder', 'Change…', width - 126, 40, 110, false)
	content << action('visible', 'Turn on Receive', 16, 94, 158, true)
	build_status(mut content, width, 144, if app.status == '' {
		'Your device will be visible for five minutes or until one transfer finishes.'
	} else {
		app.status
	})
}

fn build_job(mut content []ui2.Element, width f64) {
	if app.code != '' {
		content << text_line(app.status, 16, 14, width - 32, 42, 16, ink, true, 2)
		content << text_line(app.code, 16, 60, width - 32, 49, 36, accent, true, 1)
		if app.phase == .offer {
			content << text_line('${app.offer}  ·  ${format_size(app.size)}', 16, 120,
				width - 32, 42, 15, ink, true, 2)
			content << action('confirm', 'Accept file', 16, 179, 126, true)
			content << action('decline', 'Decline', 150, 179, 100, false)
			return
		}
		if app.phase == .verify_sender {
			content << action('confirm', 'Codes match', 16, 179, 126, true)
		}
		content << action('cancel', 'Cancel', if app.phase == .verify_sender { 150.0 } else { 16.0 },
			179, 100, false)
		return
	}
	build_status(mut content, width, 20, app.status)
	if app.phase in [.sending, .receiving] && app.size > 0 {
		content << ui2.progress_bar(
			id:         'transfer-progress'
			frame:      ui2.rect(16, 78, width - 32, 8)
			value:      f64(app.done)
			max:        f64(app.size)
			color:      accent
			background: mist
		)
		content << text_line('${format_size(app.done)} of ${format_size(app.size)}',
			16, 90, width - 32, 25, 13, muted, false, 1)
	}
	if !app.cancelled {
		content << action('cancel', if app.phase == .listening {
			'Stop receiving'
		} else {
			'Cancel'
		},
			16, 133, 132, false)
	}
}

fn build_status(mut content []ui2.Element, width f64, y f64, text string) {
	if text != '' {
		content << text_line(text, 16, y, width - 32, 56, 14, if app.failed {
			u32(0xa32030)
		} else {
			muted
		},
			false, 3)
	}
}

fn format_size(bytes u64) string {
	for i, unit in ['GiB', 'MiB', 'KiB'] {
		divisor := u64(1) << (30 - 10 * i)
		if bytes >= divisor {
			return '${f64(bytes) / f64(divisor):.1f} ${unit}'
		}
	}
	return '${bytes} B'
}
