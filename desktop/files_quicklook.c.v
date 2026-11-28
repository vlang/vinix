// SPDX-License-Identifier: GPL-2.0-or-later
// Space opens a bounded, read-only preview in the Files window. Images are
// decoded in the Files process and handed to the compositor as a VSF1 surface.
module main

import ui2
import os
import desktop.workflowcore

#include "quicklook_stb.h"

fn C.stbi_info_from_memory(buffer &u8, length int, width &int, height &int, channels &int) int
fn C.stbi_load_from_memory(buffer &u8, length int, width &int, height &int, channels &int, desired_channels int) &u8
fn C.stbi_image_free(buffer voidptr)

const files_quicklook_close = 'files.quicklook.close'
const files_quicklook_open = 'files.quicklook.open'
// The compositor draws the panel with this id as a floating surface.
const files_quicklook_panel_id = 'files.quicklook.panel'
const files_quicklook_image_app = 'vinix-preview'
const files_quicklook_title_height = 36
const files_quicklook_inset = 8
const files_quicklook_min_width = 320
const files_quicklook_max_source = u64(32 * 1024 * 1024)
const files_quicklook_max_pixels = 32 * 1024 * 1024
const files_quicklook_surface_pixels = 4 * 1024 * 1024
const files_quicklook_max_text = u64(128 * 1024)
const files_quicklook_max_lines = 1024
const files_quicklook_line_height = 17

enum FilesQuickLookKind {
	none_
	image
	text
	document
	// A folder or a file with no viewer: its icon, name and size.
	generic
}

struct FilesQuickLook {
mut:
	open           bool
	kind           FilesQuickLookKind
	path           string
	surface_path   string
	image_width    int
	image_height   int
	lines          []string
	scroll         int
	message        string
	truncated      bool
	surface_serial u64
	worker int
	work_directory string
	source_identity workflowcore.Identity
	is_directory   bool
	detail         string
	// The message is files.quicklook.cannot_preview, which is looked up
	// again as it is drawn so an open panel follows a change of language.
	cannot_preview bool
}

fn files_quicklook_kind(path string) FilesQuickLookKind {
	lower := path.to_lower()
	defer { unsafe { lower.free() } }
	if lower.ends_with('.png') || lower.ends_with('.jpg') || lower.ends_with('.jpeg')
		|| lower.ends_with('.jpe') || lower.ends_with('.jps') || lower.ends_with('.bmp')
		|| lower.ends_with('.gif') {
		return .image
	}
	for extension in ['.txt', '.py', '.v', '.c', '.h', '.cpp', '.hpp', '.js', '.ts', '.json', '.md',
		'.html', '.css', '.sh', '.yml', '.yaml', '.toml', '.xml', '.csv', '.log', '.ini', '.rs',
		'.go', '.java', '.rb', '.sql'] {
		if lower.ends_with(extension) {
			return .text
		}
	}
	for extension in ['.pdf', '.docx', '.xlsx', '.pptx', '.odt', '.ods', '.odp', '.epub', '.doc', '.xls', '.ppt', '.rtf', '.zip', '.tar', '.tgz', '.gz', '.bz2', '.xz', '.7z', '.rar', '.mp4', '.mkv', '.webm', '.mov', '.avi', '.mp3', '.wav', '.ogg', '.flac', '.m4a']! { if lower.ends_with(extension) { return .document } }
	return .none_
}

fn (mut p FilesQuickLook) close() {
	if p.worker > 0 { C.kill(-p.worker, C.SIGTERM); C.kill(p.worker, C.SIGTERM); mut status := 0; C.waitpid(p.worker, unsafe { &status }, C.WNOHANG); p.worker = 0 }
	if p.work_directory.len > 0 { os.rmdir_all(p.work_directory) or {}; unsafe { p.work_directory.free() }; p.work_directory = '' }
	if p.surface_path.len > 0 {
		desktop_unlink(p.surface_path)
		unsafe { p.surface_path.free() }
	}
	if p.path.len > 0 {
		unsafe { p.path.free() }
	}
	if p.lines.cap > 0 {
		unsafe { p.lines.free() }
	}
	if p.message.len > 0 {
		unsafe { p.message.free() }
	}
	if p.detail.len > 0 {
		unsafe { p.detail.free() }
	}
	p.detail = ''
	p.is_directory = false
	p.cannot_preview = false
	p.surface_path = ''
	p.path = ''
	p.lines = []string{}
	p.message = ''
	p.kind = .none_
	p.scroll = 0
	p.image_width = 0
	p.image_height = 0
	p.truncated = false
	p.open = false
}

fn files_quicklook_put_u32(mut bytes []u8, at int, value u32) {
	for shift in 0 .. 4 {
		bytes[at + shift] = u8(value >> (shift * 8))
	}
}

fn (mut p FilesQuickLook) load_image() bool {
	node := desktop_lstat(p.path) or { return false }
	if !node.is_file {
		return false
	}
	info := desktop_stat(p.path) or { return false }
	if info.is_dir || info.size == 0 || info.size > files_quicklook_max_source {
		return false
	}
	mut source := []u8{len: int(info.size)}
	defer { unsafe { source.free() } }
	if desktop_read_file(p.path, source.data, info.size) != i64(info.size) {
		return false
	}
	mut width := 0
	mut height := 0
	mut channels := 0
	if C.stbi_info_from_memory(source.data, source.len, unsafe { &width }, unsafe { &height }, unsafe { &channels }) == 0
		|| width <= 0 || height <= 0 || width > 8192 || height > 8192
		|| i64(width) * i64(height) > files_quicklook_max_pixels {
		return false
	}
	pixels := C.stbi_load_from_memory(source.data, source.len, unsafe { &width }, unsafe { &height }, unsafe { &channels }, 4)
	if pixels == unsafe { nil } {
		return false
	}
	defer { C.stbi_image_free(pixels) }
	mut output_width := width
	mut output_height := height
	for output_width > 2048 || output_height > 2048
		|| output_width * output_height > files_quicklook_surface_pixels {
		output_width = if output_width > 1 { output_width / 2 } else { 1 }
		output_height = if output_height > 1 { output_height / 2 } else { 1 }
	}
	stride := output_width * 4
	buffer_size := stride * output_height
	mut surface := []u8{len: 48 + buffer_size}
	defer { unsafe { surface.free() } }
	files_quicklook_put_u32(mut surface, 0, vinix_surface_magic)
	files_quicklook_put_u32(mut surface, 4, vinix_surface_version)
	files_quicklook_put_u32(mut surface, 8, u32(vinix_surface_header_size))
	files_quicklook_put_u32(mut surface, 12, u32(output_width))
	files_quicklook_put_u32(mut surface, 16, u32(output_height))
	files_quicklook_put_u32(mut surface, 20, u32(stride))
	files_quicklook_put_u32(mut surface, 24, vinix_surface_format_xrgb8888)
	files_quicklook_put_u32(mut surface, 40, u32(buffer_size))
	for y in 0 .. output_height {
		for x in 0 .. output_width {
			input_at := ((y * height / output_height) * width + x * width / output_width) * 4
			output_at := (y * output_width + x) * 4
			alpha := int(unsafe { pixels[input_at + 3] })
			for color in 0 .. 3 {
				value := int(unsafe { pixels[input_at + color] })
				composed := u8((value * alpha + 255 * (255 - alpha)) / 255)
				// VSF1 is little-endian XRGB8888, so the byte order is B, G, R, 0.
				surface[48 + output_at + (2 - color)] = composed
			}
		}
	}
	// A new path also gives the compositor's scaled-preview cache a new key.
	p.surface_serial++
	path := '/tmp/vinix-files-preview-${C.getpid()}-${p.surface_serial}.surface'
	fd := C.open(&char(path.str), C.O_WRONLY | C.O_CREAT | C.O_EXCL, 0o600)
	if fd < 0 {
		unsafe { path.free() }
		return false
	}
	written := desktop_write_all(fd, surface.data, u64(surface.len))
		&& desktop_write_all(fd, unsafe { &surface[48] }, u64(buffer_size))
	ok := desktop_close(fd) == 0 && written
	if !ok {
		desktop_unlink(path)
		unsafe { path.free() }
		return false
	}
	p.surface_path = path
	p.image_width = output_width
	p.image_height = output_height
	return true
}

fn (mut p FilesQuickLook) load_text() bool {
	node := desktop_lstat(p.path) or { return false }
	if !node.is_file {
		return false
	}
	info := desktop_stat(p.path) or { return false }
	if info.is_dir {
		return false
	}
	limit := if info.size > files_quicklook_max_text { files_quicklook_max_text } else { info.size }
	if limit == 0 {
		return true
	}
	mut source := []u8{len: int(limit)}
	defer { unsafe { source.free() } }
	got := desktop_read_file(p.path, source.data, limit)
	if got < 0 {
		return false
	}
	p.truncated = info.size > limit
	mut line := []u8{cap: 240}
	defer { unsafe { line.free() } }
	for index in 0 .. int(got) {
		ch := source[index]
		if ch == `\n` {
			p.lines << line.bytestr()
			line.clear()
			if p.lines.len >= files_quicklook_max_lines {
				p.truncated = true
				break
			}
			continue
		}
		if ch == `\r` {
			continue
		}
		if ch == `\t` {
			for _ in 0 .. 4 {
				if line.len < 240 { line << ` ` }
			}
		} else if line.len < 240 {
			line << if ch < 32 || ch == 127 { ` ` } else { ch }
		}
	}
	if line.len > 0 && p.lines.len < files_quicklook_max_lines {
		p.lines << line.bytestr()
	}
	return true
}

fn (mut p FilesQuickLook) show(path string) {
	p.close()
	p.kind = files_quicklook_kind(path)
	if p.kind == .none_ {
		return
	}
	p.path = workflowcore.canonical(path) or { path.clone() }
	p.source_identity = workflowcore.identify(p.path) or { workflowcore.Identity{} }
	p.open = true
	ok := match p.kind {
		.image { p.load_image() }
		.text { p.load_text() }
		.document { p.start_document_preview() }
		.none_, .generic { false }
	}
	if !ok {
		// close() frees the message, so it is the preview's own copy.
		p.message = tr('files.quicklook.cannot_preview').clone()
		p.cannot_preview = true
	}
	if ok && p.kind == .image { files_store_thumbnail(p.path, p.surface_path, p.source_identity) or {} }
}

// show_any previews whatever is selected, as Finder's Quick Look does: a
// folder or a file with no viewer gets its icon, name and size, so moving
// through a folder with the arrow keys never closes the panel.
fn (mut p FilesQuickLook) show_any(path string) {
	p.show(path)
	if p.open {
		return
	}
	p.path = workflowcore.canonical(path) or { path.clone() }
	p.kind = .generic
	p.open = true
	if info := desktop_stat(p.path) {
		p.is_directory = info.is_dir
		p.detail = if info.is_dir { tr('files.kind.folder').clone() } else { human_size(info.size) }
	} else {
		p.message = tr('files.quicklook.cannot_preview').clone()
		p.cannot_preview = true
	}
}

// files_quicklook_fit scales width x height down, never up, to fit inside
// max_width x max_height, keeping its proportions.
fn files_quicklook_fit(width int, height int, max_width int, max_height int) (int, int) {
	mut fit_width := if width > 0 { width } else { 1 }
	mut fit_height := if height > 0 { height } else { 1 }
	if fit_width > max_width {
		fit_height = fit_height * max_width / fit_width
		fit_width = max_width
	}
	if fit_height > max_height {
		fit_width = fit_width * max_height / fit_height
		fit_height = max_height
	}
	return if fit_width > 0 { fit_width } else { 1 }, if fit_height > 0 { fit_height } else { 1 }
}

// panel is the Quick Look panel's frame in a Files window of width x height.
// Like Finder's, it floats over the browser: an image's panel takes the
// image's proportions, a text preview's as much of the window as it can, and a
// message's or a folder's only what they need. The vertical layout depends on
// the height alone, so keyboard scrolling can work without the width.
fn (p &FilesQuickLook) panel(width int, height int) (int, int, int, int) {
	margin_x := if width < 400 { 8 } else { 24 }
	margin_y := if height < 260 { 8 } else { 20 }
	max_width := if width - margin_x * 2 > 160 { width - margin_x * 2 } else { 160 }
	max_height := if height - margin_y * 2 > 120 { height - margin_y * 2 } else { 120 }
	mut panel_width := max_width
	mut panel_height := max_height
	if p.message == '' && p.kind == .image && p.image_width > 0 && p.image_height > 0 {
		image_width, image_height := files_quicklook_fit(p.image_width, p.image_height,
			max_width - files_quicklook_inset * 2,
			max_height - files_quicklook_title_height - files_quicklook_inset * 2)
		minimum := if max_width < files_quicklook_min_width { max_width } else { files_quicklook_min_width }
		panel_width = image_width + files_quicklook_inset * 2
		if panel_width < minimum {
			panel_width = minimum
		}
		panel_height = image_height + files_quicklook_title_height + files_quicklook_inset * 2
	} else if p.message != '' || p.kind == .generic {
		panel_width = if max_width < 360 { max_width } else { 360 }
		panel_height = if max_height < 230 { max_height } else { 230 }
	}
	return (width - panel_width) / 2, (height - panel_height) / 2, panel_width, panel_height
}

fn (p &FilesQuickLook) contains(x int, y int, width int, height int) bool {
	left, top, panel_width, panel_height := p.panel(width, height)
	return x >= left && x < left + panel_width && y >= top && y < top + panel_height
}

fn (p &FilesQuickLook) visible_lines(height int) int {
	_, _, _, panel_height := p.panel(1000, height)
	count := (panel_height - files_quicklook_title_height - 20) / files_quicklook_line_height
	return if count > 1 { count } else { 1 }
}

fn (mut p FilesQuickLook) scroll_by(delta int, height int) {
	if !p.open || p.kind !in [.text, .document] {
		return
	}
	maximum := p.lines.len - p.visible_lines(height)
	p.scroll = files_clamp(p.scroll + delta, if maximum > 0 { maximum } else { 0 })
}

// open_label names what the title bar's Open button does: an image opens in
// Preview, anything else in its default application.
fn (p &FilesQuickLook) open_label() string {
	return if p.kind == .image && files_quicklook_kind(p.path) == .image {
		tr('files.quicklook.open_preview')
	} else {
		tr('files.quicklook.open')
	}
}

fn (p &FilesQuickLook) build(size ui2.Rect) ui2.Element {
	x, y, width, height := p.panel(int(size.width), int(size.height))
	title_height := files_quicklook_title_height
	open_label := p.open_label()
	open_width := if p.is_directory { 0 } else { 24 + open_label.len * 7 }
	mut title := frame_elements(4)
	title << ui2.button(files_quicklook_close, '×', ui2.rect(8, f64((title_height - 22) / 2), 22, 22),
		ui2.BoxStyle{ bg: 0xe2e5ea, radius: 11 }, ui2.TextStyle{
			color: body_text
			size:  15
			align: .center
		})
	name_left := if open_width + 12 > 40 { open_width + 12 } else { 40 }
	title << ui2.label('', file_path_name(p.path), ui2.rect(f64(name_left), 0,
		f64(width - name_left * 2), f64(title_height)), ui2.TextStyle{
		color: body_heading
		size:  13
		bold:  true
		align: .center
	})
	if open_width > 0 && width > open_width + 120 {
		title << ui2.button(files_quicklook_open, open_label, ui2.rect(f64(width - open_width - 8),
			f64((title_height - 24) / 2), f64(open_width), 24), ui2.BoxStyle{
			bg:     0xffffff
			radius: 6
			border_color: 0xcfd4dc
			border_left: 1
			border_top: 1
			border_right: 1
			border_bottom: 1
		}, ui2.TextStyle{
			color: body_text
			size:  12
			align: .center
		})
	}
	mut body := frame_elements(7 + p.visible_lines(int(size.height)))
	// The title bar is rounded at the top only, like the panel.
	body << ui2.view('', ui2.rect(0, 0, f64(width), f64(title_height)), ui2.BoxStyle{
		bg:     body_panel
		radius: 10
	}, [])
	body << ui2.view('', ui2.rect(0, 10, f64(width), f64(title_height - 10)), ui2.BoxStyle{ bg: body_panel }, [])
	body << ui2.view('', ui2.rect(0, 0, f64(width), f64(title_height)), ui2.BoxStyle{ transparent: true }, title)
	body << ui2.view('', ui2.rect(0, f64(title_height - 1), f64(width), 1), ui2.BoxStyle{ bg: body_rule }, [])
	content_height := height - title_height
	if p.message != '' {
		body << ui2.label('', if p.cannot_preview { tr('files.quicklook.cannot_preview') } else { p.message }, ui2.rect(20, f64(title_height + 24), f64(width - 40), 80), ui2.TextStyle{
			color: files_error
			size:  13
			lines: 4
			align: .center
		})
	} else if p.kind == .image {
		image_width, image_height := files_quicklook_fit(p.image_width, p.image_height,
			width - files_quicklook_inset * 2, content_height - files_quicklook_inset * 2)
		body << ui2.image('', '${vinix_preview_image_prefix}${p.surface_path}', ui2.rect(f64((width - image_width) / 2),
			f64(title_height + (content_height - image_height) / 2), f64(image_width), f64(image_height)))
	} else if p.kind == .generic {
		icon := 72
		body << ui2.button_with_image('', '', if p.is_directory { 'builtin:folder' } else { 'builtin:file' },
			ui2.rect(f64((width - icon) / 2), f64(title_height + 22), f64(icon), f64(icon)),
			ui2.BoxStyle{ transparent: true }, ui2.TextStyle{
			color: if p.is_directory { files_folder_icon } else { files_file_icon }
		})
		body << ui2.label('', file_path_name(p.path), ui2.rect(16, f64(title_height + 30 + icon),
			f64(width - 32), 20), ui2.TextStyle{
			color: body_heading
			size:  14
			bold:  true
			align: .center
		})
		body << ui2.label('', p.detail, ui2.rect(16, f64(title_height + 52 + icon), f64(width - 32), 18),
			ui2.TextStyle{
			color: body_muted
			size:  12
			align: .center
		})
	} else {
		visible := p.visible_lines(int(size.height))
		mut text_children := frame_elements(visible + 1)
		for row := 0; row < visible; row++ {
			index := p.scroll + row
			if index >= p.lines.len { break }
			text_children << ui2.label('', p.lines[index], ui2.rect(0, f64(row * files_quicklook_line_height),
				f64(width - 40), files_quicklook_line_height), ui2.TextStyle{ color: body_text, size: 12 })
		}
		body << ui2.view('', ui2.rect(20, f64(title_height + 10), f64(width - 40), f64(content_height - 30)),
			ui2.BoxStyle{ transparent: true }, text_children)
		if p.truncated {
			body << ui2.label('', tr('files.quicklook.truncated'), ui2.rect(20, f64(height - 20),
				f64(width - 40), 16), ui2.TextStyle{ color: body_muted, size: 11 })
		}
	}
	// The panel is a hit target of its own, so a click on the picture does not
	// reach the row under it. The compositor gives it a window's shadow.
	return ui2.clickable_view(files_quicklook_panel_id, ui2.rect(f64(x), f64(y), f64(width), f64(height)),
		ui2.BoxStyle{
		bg:     0xffffff
		radius: 10
	}, body)
}

fn (mut a FilesContextApp) quicklook_move_selection(delta int) {
	if a.files.view_mode == .commander {
		mut path := ''
		if a.files.active_pane == 0 {
			path = files_commander_next_selection(mut a.files.dual_left, delta)
		} else {
			path = files_commander_next_selection(mut a.files.dual_right, delta)
		}
		if path.len > 0 {
			a.set_context_path(path)
			unsafe { path.free() }
			a.focus_path(a.context_path)
		}
		return
	}
	if a.files.view_mode == .list {
		count := a.files.browser.entries.len
		if count == 0 { return }
		current := a.files.browser.selected_row
		next := files_clamp(current + delta, count - 1)
		a.files.browser.selected_row = next
		path := join_path(a.files.browser.path, a.files.browser.entries[next].name)
		a.set_context_path(path)
		unsafe { path.free() }
		a.focus_path(a.context_path)
		return
	}
	if a.files.columns.len == 0 { return }
	index := a.files.columns.len - 1
	count := a.files.columns[index].browser.entries.len
	if count == 0 { return }
	current := a.files.columns[index].selected_row
	next := files_clamp(current + delta, count - 1)
	a.files.columns[index].selected_row = next
	path := join_path(a.files.columns[index].browser.path, a.files.columns[index].browser.entries[next].name)
	a.set_context_path(path)
	unsafe { path.free() }
	a.focus_path(a.context_path)
}

// quicklook_follow_selection keeps an open panel on the selected item, as
// Finder's does while the selection moves.
fn (mut a FilesContextApp) quicklook_follow_selection() {
	if !a.preview.open || a.context_path.len == 0 || a.context_path == a.preview.path {
		return
	}
	a.preview.show_any(a.context_path)
}

// quicklook_action is what the panel does with a click while it is open. A
// click on another item previews that item; any other control closes the
// panel and then does what it does.
fn (mut a FilesContextApp) quicklook_action(event_id string) ! {
	match event_id {
		files_quicklook_close {
			a.preview.close()
		}
		files_quicklook_open {
			if a.preview.is_directory {
				return
			}
			if a.preview.kind == .image && files_quicklook_kind(a.preview.path) == .image {
				a.queue_document_open(a.preview.path, files_quicklook_image_app)
			} else {
				a.queue_document_open(a.preview.path, '')
			}
			a.preview.close()
		}
		files_quicklook_panel_id {}
		else {
			follow := a.is_row_action(event_id)
			a.preview.close()
			a.handle(event_id)!
			if follow && !a.preview.open && a.context_path.len > 0 {
				a.preview.show_any(a.context_path)
			}
		}
	}
}

fn (mut a FilesContextApp) quicklook_key_input(input string) {
	if a.rename_path.len > 0 { return }
	height := a.files.rows_height + files_header_height()
	mut index := 0
	for index < input.len {
		ch := input[index]
		if ch == 0x1b && index + 2 < input.len && input[index + 1] == `[` {
			code := input[index + 2]
			// Up and Down move the selection; with the panel open Left and
			// Right do too, and the panel follows the selection.
			if code == `A` || code == `B` || (a.preview.open && (code == `C` || code == `D`)) {
				a.quicklook_move_selection(if code == `A` || code == `D` { -1 } else { 1 })
				a.quicklook_follow_selection()
				index += 3
				continue
			}
			// Page Up and Page Down scroll a text preview.
			if (code == `5` || code == `6`) && index + 3 < input.len && input[index + 3] == `~` {
				if a.preview.open {
					page := a.preview.visible_lines(height) - 1
					a.preview.scroll_by(if code == `5` { -page } else { page }, height)
				}
				index += 4
				continue
			}
		}
		if a.preview.open {
			if ch == ` ` || ch == 0x1b {
				a.preview.close()
			}
		} else if ch == ` ` && a.context_path.len > 0 {
			a.preview.show_any(a.context_path)
		}
		index++
	}
}
