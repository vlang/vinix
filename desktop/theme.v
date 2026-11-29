// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// One place for every color and measurement the desktop draws with, so the
// look can be changed without going through the layout code.
module main

// ── Wallpaper ──────────────────────────────────────────────────────

// The default theme's title bar height, for sizing a window before its
// theme is known — an AppFactory declares a height in the abstract.
const default_title_height = 22

// The invisible resize target at each corner remains large enough to grab at
// either logical scale, while the frame cannot be collapsed past a useful
// title bar and a small application body. The upper corners' targets are only
// as thick as the gap above and beside the title bar's buttons.
const window_resize_grip_size = 18
const window_resize_edge_size = 5
const window_min_width = 180
const window_min_body_height = 96

// ── Windows ────────────────────────────────────────────────────────

// Windows 7's caption buttons hang from the window's top edge as one group:
// minimise, maximise, then a wider close, six pixels in from the frame's outer
// edge. A width includes the dividing line on the button's left, and the
// group's last column is its right edge. The 19 rows start under the frame's
// outer line and end with the group's own lower edge, whose two outer corners
// are rounded.
const aero_caption_minimize_width = 28
const aero_caption_maximize_width = 27
const aero_caption_close_width = 48
const aero_caption_width = aero_caption_minimize_width + aero_caption_maximize_width +
	aero_caption_close_width
const aero_caption_height = 19
const aero_caption_inset = 6
const aero_caption_radius = 4
// The icon that leads a title, under the themes that show one.
const title_icon_size = 16

// Windows XP's caption buttons are three 21-pixel squares two pixels apart,
// six in from the window's edge and five down from its top, with corners
// rounded by three pixels inside a white line.
const luna_caption_size = 21
const luna_caption_gap = 2
const luna_caption_inset = 6
const luna_caption_top = 5
const luna_caption_radius = 3
// A Luna window's upper corners.
const luna_corner_radius = 8

// ── Window contents ────────────────────────────────────────────────
// ── Application interiors ──────────────────────────────────────────
// Declared custom controls do not follow the chrome's theme. A button that
// explicitly requests ui2's native style is the exception: the Catalina theme
// gives it the measured AppKit bezel below, just as AppKit does on macOS.
const app_surface = u32(0xfbfcfe)
const app_accent = u32(0x5b9cf8)
const app_on_accent = u32(0xffffff)

// Catalina's standard push button is a 21-pixel Aqua bezel. These scanlines
// were sampled from the installed 10.15.7 system in
// docs/catalina-reference/push-buttons-*.png. AppKit uses the blue default
// rendition for a selected choice and a darker blue rendition for every
// enabled button while the mouse is down; pointer hover alone changes nothing.
const catalina_button_height = 21
const catalina_button_radius = 5
const catalina_button_normal_outer = [u32(0xc9c9c9), 0xc6c6c6, 0xc5c5c5, 0xc4c4c4, 0xc3c3c3, 0xc3c3c3,
	0xc2c2c2, 0xc2c2c2, 0xc2c2c2, 0xc2c2c2, 0xc2c2c2, 0xc2c2c2, 0xc2c2c2, 0xc2c2c2, 0xc2c2c2, 0xc2c2c2,
	0xc3c3c3, 0xc2c2c2, 0xc2c2c2, 0xbfbfbf, 0xacacac]
const catalina_button_face = u32(0xffffff)
const catalina_button_text = u32(0x262626)
const catalina_button_disabled_edge = u32(0xd5d5d5)
const catalina_button_disabled_face = u32(0xf5f5f5)
const catalina_button_disabled_text = u32(0xa5a5a5)
// The flat faces as one-colour palettes, made once: an array literal at the
// call is a new allocation every time a button is drawn.
const catalina_button_face_palette = [catalina_button_face, catalina_button_face]
const catalina_button_disabled_edge_palette = [catalina_button_disabled_edge,
	catalina_button_disabled_edge]
const catalina_button_disabled_face_palette = [catalina_button_disabled_face,
	catalina_button_disabled_face]
// The default face is the softer blue of docs/catalina-reference/
// push-buttons-focus-default.png, with tighter corners than the white bezel.
// Its side edge was measured on rows 4-16; the rows the corners hide continue
// that gradient.
const catalina_button_default_radius = 4
const catalina_button_default_outer = [u32(0x5b89f2), 0x5b8cf3, 0x5889f3, 0x5586f3, 0x5283f3, 0x4f80f3,
	0x4b7cf3, 0x497af4, 0x4578f3, 0x4376f4, 0x4071f5, 0x3c6ff5, 0x396bf5, 0x3669f5, 0x3365f5, 0x3162f4,
	0x2f61f6, 0x2c5ef6, 0x295bf6, 0x2658f6, 0x2657f5]
const catalina_button_default_inner = [u32(0x779ff5), 0x749df4, 0x709bf4, 0x6c97f5, 0x6894f5, 0x6391f5,
	0x608ef5, 0x5a89f5, 0x5686f5, 0x5082f5, 0x4c7ff6, 0x477af5, 0x4276f6, 0x3e73f6, 0x3a6ef6, 0x366bf6,
	0x3368f6, 0x3064f6, 0x2e62f6]
// Every bezel casts a one-pixel shadow: #ececec under it becomes #e5e5e5.
const catalina_button_shadow_alpha = u32(8)
// A focused button in the key window is ringed three pixels deep in
// translucent blue, which also tints the bezel's own edge.
const catalina_button_focus_ring = u32(0x125ae6)
const catalina_button_focus_alpha = u32(124)
const catalina_button_focus_width = 3
const catalina_button_pressed_outer = [u32(0x2670ff), 0x246efd, 0x236cfc, 0x226bfb, 0x216afa, 0x1f68f8,
	0x1e67f7, 0x1c64f5, 0x1961f2, 0x1860f1, 0x165def, 0x145aed, 0x1359ec, 0x1056e9, 0x0f54e7, 0x0c50e5,
	0x0b4fe4, 0x0950e2, 0x074de1, 0x064adf, 0x0448de]
const catalina_button_pressed_inner = [u32(0x4c8bfe), 0x4989fd, 0x4686fc, 0x4485fb, 0x4082fa, 0x3d80f9,
	0x397cf7, 0x3478f5, 0x3075f4, 0x2d72f2, 0x296ef1, 0x246aef, 0x2067ed, 0x1d65ec, 0x1961eb, 0x165ee9,
	0x125be8, 0x0f58e7, 0x0c55e5]

// Standard AppKit controls measured from the same Catalina installation. The
// blue is Catalina's system accent, not the lighter desktop application accent.
const catalina_control_text = u32(0x262626)
const catalina_control_disabled_text = u32(0xa7a7a7)
const catalina_control_edge = u32(0xaaaaaa)
const catalina_control_edge_dark = u32(0x8e8e8e)
const catalina_control_face = u32(0xffffff)
const catalina_control_pressed_face = u32(0xe5e5e5)
const catalina_control_accent = u32(0x3478f6)
const catalina_control_accent_pressed = u32(0x1f66dc)
// The four straight raster rows around a focused NSTextField in Catalina are
// an outer highlight, two focus-ring rows, then the field edge.
const catalina_text_focus_outer = u32(0x7aacf1)
const catalina_text_focus_ring = u32(0x77aaf0)
const catalina_text_focus_edge = u32(0x6093d9)
const catalina_text_selection = u32(0xb3d7ff)
const catalina_checkbox_size = 14
const catalina_popup_height = 22
const catalina_text_input_height = 22
const catalina_text_input_inset = 6
// Finder's toolbar search field: rounder than a text field, a lighter edge,
// and its text after the magnifier.
const catalina_search_radius = 5
const catalina_search_edge = u32(0xc8c8c8)
const catalina_search_glyph = u32(0x6f6f6f)
const catalina_search_placeholder = u32(0xa6a6a6)
const catalina_search_text_inset = 24
const catalina_slider_track = u32(0xc8c8c8)
const catalina_slider_track_edge = u32(0xb4b4b4)
const catalina_switch_on = u32(0x64c466)
const catalina_switch_off = u32(0xb8b8b8)

const body_text = u32(0x30394a)
const body_muted = u32(0x7b8698)
const body_heading = u32(0x141c2b)
const body_rule = u32(0xe8ebf0)
const body_panel = u32(0xf3f5f9)

// ── Battery ───────────────────────────────────────────────────────
const battery_level = u32(0x42a766)
const battery_graph_rule = u32(0xdde3e9)

// ── File browser ───────────────────────────────────────────────────
const files_up = u32(0x4a6fa5)
const files_up_disabled = u32(0xe7eaf0)
const files_row_base = u32(0xffffff)
const files_row_alt = u32(0xf4f5f5)
const files_row_hover = u32(0xeaf1fb)
const files_error = u32(0xc0392b)
const files_folder_icon = u32(0x5b8def)
const files_file_icon = u32(0x9aa5b5)
const files_sidebar_bg = u32(0xf3f5f9)
const files_sidebar_selected = u32(0xdfe7f5)
const files_sidebar_icon = u32(0x6d82a0)
// The default theme's Files toolbar: borderless icon buttons, and the views as
// one segmented control whose chosen segment is a raised white tile.
const files_toolbar_glyph = u32(0x465264)
const files_toolbar_glyph_disabled = u32(0xbcc3ce)
const files_segment_groove = u32(0xebeef3)
const files_segment_selected = u32(0xffffff)
const files_segment_shadow = u32(0xcdd3dc)
const files_segment_glyph = u32(0x6b7588)
const files_segment_glyph_selected = u32(0x1f2a3c)
// What a borderless toolbar button is tinted with under the pointer.
const toolbar_button_tint = u32(0x1d2939)
// The native apps' shared controls (controls.v): a white push button with a
// hairline edge, the window's main action in a deeper accent, and a chosen
// option tinted with the accent rather than filled with it.
const control_face = u32(0xffffff)
const control_edge = u32(0xc5ccd7)
const control_ink = u32(0x30394a)
const control_disabled_face = u32(0xf5f6f9)
const control_disabled_edge = u32(0xe3e7ed)
const control_disabled_ink = u32(0xa3acb9)
const control_primary_face = u32(0x2f6fe4)
const control_primary_edge = u32(0x285fc6)
const control_chosen_face = u32(0xe8f0ff)
const control_chosen_edge = u32(0xa5c1f3)
const control_chosen_ink = u32(0x1f56c2)

// Finder in Catalina 10.15.7, which Files becomes under the macOS theme. The
// toolbar and sidebar come from docs/catalina-reference/installed-finder-window.png,
// the columns from a 1x column-view capture of the same system. The toolbar
// shares the title bar's gradient, 55 pixels in all, and its controls are 24
// pixels tall, two below the 22-pixel title bar and seven from either edge.
const finder_toolbar_height = 33
const finder_control_top = 2
const finder_control_height = 24
const finder_control_inset = 7
const finder_control_face = u32(0xf8f8f8)
const finder_control_edge = u32(0xc6c6c6)
const finder_control_bottom = u32(0xaeaeae)
const finder_control_divider = u32(0xdfdfdf)
const finder_control_glyph = u32(0x565656)
const finder_control_disabled = u32(0xacacac)
const finder_control_selected = u32(0x6a6a6a)
const finder_control_selected_bottom = u32(0x5b5b5b)
// Before the compositor draws the toolbar into the title bar, it is a body
// strip like any other, in the middle of that gradient.
const finder_toolbar_fallback = u32(0xdadada)
const finder_search_width = 276
const finder_sidebar_width = 147
const finder_sidebar_bg = u32(0xebebeb)
const finder_sidebar_rule = u32(0xd4d4d4)
const finder_sidebar_selected = u32(0xc3c3c3)
const finder_sidebar_heading = u32(0x6e6e6e)
const finder_sidebar_icon = u32(0x6c6c6c)
const finder_sidebar_row_height = 26
const finder_text = u32(0x262626)
const finder_text_muted = u32(0x808080)
const finder_selection = u32(0x0063e1)
const finder_selection_inactive = u32(0xdcdcdc)
const finder_on_selection = u32(0xffffff)
const finder_folder_icon = u32(0x8ac8f2)
const finder_file_icon = u32(0xa8a8a8)
const finder_chevron = u32(0x6e6e6e)
const finder_row_height = 18
// A column is 190 pixels of rows and a 15-pixel always-visible scroller,
// whose lower end is the grip that resizes the column.
const finder_column_width = 190
const finder_scroller_width = 15
const finder_scroller_track = u32(0xf8f8f8)
const finder_scroller_left = u32(0xe8e8e8)
const finder_scroller_right = u32(0xededed)
const finder_scroller_thumb = u32(0xc1c1c1)
const finder_scroller_grip = u32(0xa3a3a3)
const finder_list_header_height = 17
const finder_list_rule = u32(0xdcdcdc)

// ── Activity monitor ───────────────────────────────────────────────
// A long list of small numbers, so the stripe is barely there and only the
// figures worth acting on are given a colour.
const activity_row_alt = u32(0xf5f7fa)
const activity_busy = u32(0xc0632b)
// The share of one CPU at which a process is worth pointing at. Below this
// everything on an idle machine would be marked and the mark would say
// nothing.
const activity_busy_percent = 10.0

// ── Desktop utilities ─────────────────────────────────────────────
const editor_button = u32(0x4a6fa5)
const editor_path_focus = u32(0xdfeafb)
const editor_cursor = u32(0x2563a6)
const editor_modified = u32(0xb45f06)

const calendar_button = u32(0xe9edf4)
const calendar_today = u32(0xdfeafb)

const clock_stopwatch = u32(0x2563a6)
const clock_button = u32(0xe9edf4)
const clock_stop = u32(0xc94c4c)

// ── Disk Usage ─────────────────────────────────────────────────────
// Two rankings sit side by side, so folders and files each get a colour and
// every proportion bar in a panel is drawn in its panel's own.
const disk_usage_folders_accent = u32(0xd08a24)
const disk_usage_files_accent = u32(0x7c5cd6)
const disk_usage_phase_scanning = u32(0x1d4ed8)
const disk_usage_phase_complete = u32(0x15803d)
const disk_usage_phase_stopped = u32(0xb45309)

// ── Settings ───────────────────────────────────────────────────────
// ── Terminal ───────────────────────────────────────────────────────
const terminal_bg = u32(0x1b1d23)
const terminal_text = u32(0xd8dee9)
const terminal_button = u32(0x333843)

const settings_sidebar_bg = u32(0xf3f5f9)
const settings_category_selected = u32(0xdfe7f5)
const settings_choice_bg = u32(0xe9edf4)
// A choice that is in force and cannot be changed: the accent, washed out.
const settings_choice_fixed = u32(0xc3d6f3)

// ── Desktop shortcuts ──────────────────────────────────────────────
// Icons sit down the left edge of the wallpaper, out of the way of where
// windows open.
const shortcut_width = 84
const shortcut_height = 76
const shortcut_top = 18
const shortcut_left = 18
const shortcut_gap = 6
const shortcut_icon = 36

// ── Taskbar ────────────────────────────────────────────────────────
// The default theme is compact; the other themes keep their original height.
const taskbar_height = 32
const classic_taskbar_height = 46
// A minimised window's entry, dimmed rather than marked with a character.
const taskbar_item_height = 28
const taskbar_item_width = 168
// Entries shrink to share the bar before any of them is dropped, but only
// down to here — narrower than this and a title says nothing useful.
const taskbar_item_min_width = 84
// The bottom-right clock keeps this much logical room, independently of the
// framebuffer's physical density. At 200% the canvas expands it along with the
// rest of the desktop, so task buttons can never paint over it on an M1.
const taskbar_clock_width = 132
const compact_clock_width = 104
const compact_clock_size = 13
// Classic themes keep the clock's two lines, right-aligned in that room.
const taskbar_clock_time_size = 17
const taskbar_clock_date_size = 11
const taskbar_build_width = 132
// A dock's entries are narrower than a taskbar's, and the panel floats this
// far clear of the screen's bottom edge.
const dock_item_width = 122
const dock_bottom_gap = 6
const taskbar_item_gap = 6
const taskbar_padding = 10
// Large, label-free buttons used by the Windows-7-style taskbar variant.
// The V anchor remains its own 42-pixel button at the lower left.
const taskbar_icon_item_width = 48
const taskbar_icon_item_min_width = 42
const taskbar_icon_item_height = 40
// Four compact numbered desktops, shown between the task buttons and clock.
const workspace_button_width = 24
const workspace_button_gap = 4

// ── Window switcher ────────────────────────────────────────────────
// Cmd-Tab's panel, in the middle of the screen. It is the same dark slab under
// either theme, and translucent: it sits over whatever is open for as long as
// a key is held, so what it covers should stay legible behind it, and a panel
// that took the chrome's colour would vanish into a light desktop. The
// selection is the theme's accent, which is the one part of it that belongs to
// the desktop's own look rather than to the panel.
const switcher_panel_id = 'switcher'
const switcher_bg = u32(0x11151f)
const switcher_alpha = u32(216)
const switcher_edge = u32(0x3a425c)
const switcher_text = u32(0xffffff)
const switcher_icon = u32(0xdfe6f4)
const switcher_icon_selected = u32(0xffffff)
const switcher_icon_minimized = u32(0x7c869c)
const switcher_tile = 84
const switcher_icon_size = 44
const switcher_gap = 6
const switcher_padding = 18
const switcher_label_height = 24
const switcher_radius = 18
const switcher_select_radius = 12
// What the panel leaves clear at the screen's edges before it wraps its tiles
// onto a second row.
const switcher_margin = 60

// ── Pointer ────────────────────────────────────────────────────────
const cursor_fill = u32(0xffffff)
const cursor_edge = u32(0x0d1220)
