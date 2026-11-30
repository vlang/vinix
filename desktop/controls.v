// SPDX-License-Identifier: GPL-2.0-or-later
// The native applications' shared controls, so every window speaks the same
// visual language as Files' toolbar: push buttons with a white face and a
// hairline edge, one-of-several choices as a segmented control, and
// borderless icon buttons drawn with the line glyphs of toolbar_glyphs.v.
//
// They ask the compositor for native styling, which adds the hover and press
// states (render.v), and which the macOS theme turns into AppKit's bezels.
// An app published on its own to an older running desktop keeps the filled
// look that compositor draws (app_extended_controls).
module main

import ui2

const control_height = 28
// The groove's padding round its segments.
const control_segment_inset = 2

enum ControlRole {
	normal
	// The window's main action, in the accent.
	primary
	// A choice in force: a toggle that is on, a mode or filter chosen.
	chosen
}

// controls_modern says whether the compositor draws the shared controls.
fn controls_modern() bool {
	return app_compositor_extended & app_extended_controls != 0
}

fn control_checkbox(id string, title string, checked bool, x int, y int, width int) ui2.Element {
	mut contents := frame_elements(2)
	mut mark := frame_elements(1)
	if checked {
		check := ui2.image('', 'builtin:check', ui2.rect(1, 0, 15, 16))
		mark << ui2.Element{
			...check
			text_style: ui2.TextStyle{ color: app_on_accent }
		}
	}
	contents << ui2.view('', ui2.rect(0, 4, 17, 17), ui2.BoxStyle{
		bg:            if checked { app_accent } else { app_surface }
		radius:        4
		border_color:  if checked { app_accent } else { body_muted }
		border_left:   1
		border_right:  1
		border_top:    1
		border_bottom: 1
	}, mark)
	if width > 27 {
		contents << ui2.label('', title, ui2.rect(27, 0, f64(width - 27), 26), ui2.TextStyle{
			color: body_text
			size:  13
		})
	}
	return ui2.Element{
		...ui2.clickable_view(id, ui2.rect(f64(x), f64(y), f64(width), 26), ui2.BoxStyle{
			transparent: true
		}, contents)
		accessibility_role:  'checkbox'
		accessibility_label: title
		checked:             checked
	}
}

// control_button is a push button.
fn control_button(action string, text string, frame ui2.Rect, role ControlRole, enabled bool) ui2.Element {
	if !controls_modern() {
		return control_button_older(action, text, frame, role, enabled)
	}
	face, edge, ink := match true {
		!enabled { control_disabled_face, control_disabled_edge, control_disabled_ink }
		role == .primary { control_primary_face, control_primary_edge, app_on_accent }
		role == .chosen { control_chosen_face, control_chosen_edge, control_chosen_ink }
		else { control_face, control_edge, control_ink }
	}
	return ui2.Element{
		...ui2.button(action, text, frame, ui2.BoxStyle{
			bg:            face
			radius:        6
			border_color:  edge
			border_left:   1
			border_top:    1
			border_right:  1
			border_bottom: 1
		}, ui2.TextStyle{
			color: ink
			size:  12
			bold:  role == .primary && enabled
			align: .center
		})
		native_style:        true
		// AppKit draws a chosen or default button blue.
		checked:             role != .normal
		enabled:             enabled
		accessibility_value: if role == .chosen { tr('settings.choice.selected') } else { '' }
	}
}

// control_button_older is the filled button a compositor without the
// shared controls draws well: a panel, or the accent when chosen.
fn control_button_older(action string, text string, frame ui2.Rect, role ControlRole, enabled bool) ui2.Element {
	filled := enabled && role != .normal
	return ui2.Element{
		...ui2.button(action, text, frame, ui2.BoxStyle{
			bg:     if filled { app_accent } else { body_panel }
			radius: 5
		}, ui2.TextStyle{
			color: if filled {
				app_on_accent
			} else if enabled {
				body_text
			} else {
				body_muted
			}
			size:  12
			align: .center
		})
		enabled:             enabled
		accessibility_value: if role == .chosen { tr('settings.choice.selected') } else { '' }
	}
}

// control_segment_groove lays a segmented control's groove, and the shadow
// under its chosen segment, behind segments that control_segment makes. The
// segments are separate children, so each is its own hit target.
fn control_segment_groove(mut children []ui2.Element, x int, y int, width int, count int, selected int) {
	if !controls_modern() || count <= 0 {
		return
	}
	children << ui2.view('', ui2.rect(f64(x), f64(y), f64(width), control_height), ui2.BoxStyle{
		bg:     files_segment_groove
		radius: 7
	}, [])
	if selected >= 0 && selected < count {
		frame := control_segment_frame(x, y, width, count, selected)
		shadow := ui2.rect(frame.x, frame.y + 1, frame.width, frame.height)
		children << ui2.view('', shadow, ui2.BoxStyle{
			bg:     files_segment_shadow
			radius: 5
		}, [])
	}
}

// control_segment_frame is segment `index` of `count` across a groove.
fn control_segment_frame(x int, y int, width int, count int, index int) ui2.Rect {
	inner := width - 2 * control_segment_inset
	each := inner / count
	left := x + control_segment_inset + index * each
	// The last segment takes what division leaves over.
	span := if index == count - 1 { inner - index * each } else { each }
	return ui2.rect(f64(left), f64(y + control_segment_inset), f64(span), control_height -
		2 * control_segment_inset)
}

// control_segment is one choice of a segmented control: the chosen one a
// raised white tile, the others borderless over the groove.
fn control_segment(action string, text string, x int, y int, width int, count int, index int, chosen bool) ui2.Element {
	if !controls_modern() {
		inner := ui2.rect(f64(x + index * width / count), f64(y), f64(width / count - 4), control_height)
		return control_button_older(action, text, inner, if chosen { .chosen } else { .normal },
			true)
	}
	frame := control_segment_frame(x, y, width, count, index)
	return ui2.Element{
		...ui2.button(action, text, frame, ui2.BoxStyle{
			bg:          files_segment_selected
			transparent: !chosen
			radius:      5
		}, ui2.TextStyle{
			color: if chosen { files_segment_glyph_selected } else { files_segment_glyph }
			size:  12
			bold:  chosen
			align: .center
		})
		native_style:        !chosen
		accessibility_value: if chosen { tr('settings.choice.selected') } else { '' }
	}
}

// control_icon_button is a borderless button showing a line glyph
// (builtin:toolbar_*), described by `label` for its tooltip. A compositor
// without the glyph gets `older`, the text the button used to show.
fn control_icon_button(action string, label string, icon string, older string, frame ui2.Rect, enabled bool) ui2.Element {
	if !controls_modern() {
		return ui2.Element{
			...control_button_older(action, older, frame, .normal, enabled)
			tooltip:             label
			accessibility_label: label
		}
	}
	return ui2.Element{
		...ui2.button_with_image(action, '', icon, frame, ui2.BoxStyle{
			transparent: true
			radius:      6
		}, ui2.TextStyle{
			color: if enabled { files_toolbar_glyph } else { files_toolbar_glyph_disabled }
		})
		native_style:        true
		enabled:             enabled
		tooltip:             label
		accessibility_label: label
	}
}

// control_sidebar_row is one entry of a sidebar list: plain text that tints
// under the pointer, with the chosen entry highlighted as Files' sidebar is.
fn control_sidebar_row(action string, text string, frame ui2.Rect, chosen bool) ui2.Element {
	if !controls_modern() {
		return control_button_older(action, text, frame, if chosen { .chosen } else { .normal },
			true)
	}
	return ui2.Element{
		...ui2.button(action, text, frame, ui2.BoxStyle{
			bg:          files_sidebar_selected
			transparent: !chosen
			radius:      6
		}, ui2.TextStyle{
			color: if chosen { body_heading } else { body_text }
			size:  12
			bold:  chosen
			align: .left
		})
		native_style:        !chosen
		padding_left:        10
		accessibility_value: if chosen { tr('settings.choice.selected') } else { '' }
	}
}
