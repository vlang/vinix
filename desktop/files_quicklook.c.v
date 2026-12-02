// SPDX-License-Identifier: GPL-2.0-or-later
// Space opens a bounded, read-only preview in the Files window. Images,
// waveforms and font samples are drawn in the Files process (fonts in a
// limited worker) and handed to the compositor as a VSF1 surface. The formats
// themselves are in files_quicklook_formats.c.v.
module main

import ui2
import os
import desktop.workflowcore

#include "quicklook_stb.h"

// The size arguments are C ints: pass i32s, never V ints, which are wider
// here and would keep garbage in their upper half after a negative value.
fn C.stbi_info_from_memory(buffer &u8, length int, width voidptr, height voidptr, channels voidptr) int
fn C.stbi_load_from_memory(buffer &u8, length int, width voidptr, height voidptr, channels voidptr, desired_channels int) &u8
fn C.stbi_image_free(buffer voidptr)

const files_quicklook_close = 'files.quicklook.close'
const files_quicklook_open = 'files.quicklook.open'
// The compositor draws the panel with this id as a floating surface.
const files_quicklook_panel_id = 'files.quicklook.panel'
const files_quicklook_image_app = 'vinix-preview'
const files_quicklook_title_height = 36
const files_quicklook_caption_height = 24
const files_quicklook_inset = 8
const files_quicklook_min_width = 320
const files_quicklook_max_source = u64(32 * 1024 * 1024)
const files_quicklook_max_pixels = 32 * 1024 * 1024
const files_quicklook_surface_pixels = 4 * 1024 * 1024
const files_quicklook_max_text = u64(128 * 1024)
const files_quicklook_max_lines = 1024
const files_quicklook_max_line_bytes = 240
const files_quicklook_line_height = 17
const files_quicklook_row_height = 22

enum FilesQuickLookKind {
	none_
	image
	text
	// Comma- or tab-separated values, drawn as a table.
	table
	// A font file, shown as a sample of its letters.
	font
	// A WAV file, shown as its waveform.
	audio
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
	// A table's cells, row by row; the first row is its header.
	rows           [][]string
	scroll         int
	message        string
	truncated      bool
	surface_serial u64
	worker int
	work_directory string
	source_identity workflowcore.Identity
	is_directory   bool
	detail         string
	// A line under a picture: an image's size, a sound's length and format,
	// a font's name.
	caption        string
	// How far the desktop's clock is from UTC, for a file's modified time.
	tz_offset_seconds i64
	// The message is files.quicklook.cannot_preview, which is looked up
	// again as it is drawn so an open panel follows a change of language.
	cannot_preview bool
	// Code and data are shown in the fixed-width face.
	mono           bool
	// Syntax colouring: every line's tokens, and where each line's begin.
	tokens         []FilesQuickLookToken
	line_tokens    []int
}

fn (mut p FilesQuickLook) close() {
	if p.worker > 0 { C.kill(-p.worker, C.SIGTERM); C.kill(p.worker, C.SIGTERM); mut status := i32(0); C.waitpid(p.worker, unsafe { &status }, C.WNOHANG); p.worker = 0 }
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
	if p.rows.cap > 0 {
		for row in p.rows {
			unsafe { row.free() }
		}
		unsafe { p.rows.free() }
	}
	if p.message.len > 0 {
		unsafe { p.message.free() }
	}
	if p.detail.len > 0 {
		unsafe { p.detail.free() }
	}
	if p.caption.len > 0 {
		unsafe { p.caption.free() }
	}
	p.free_tokens()
	p.caption = ''
	p.detail = ''
	p.mono = false
	p.is_directory = false
	p.cannot_preview = false
	p.surface_path = ''
	p.path = ''
	p.lines = []string{}
	p.rows = [][]string{}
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

// read_source reads the whole previewed file, which must be an ordinary file
// of at most limit bytes.
fn (p &FilesQuickLook) read_source(limit u64) ?[]u8 {
	node := desktop_lstat(p.path) or { return none }
	if !node.is_file {
		return none
	}
	info := desktop_stat(p.path) or { return none }
	if info.is_dir || info.size == 0 || info.size > limit {
		return none
	}
	mut source := []u8{len: int(info.size)}
	if desktop_read_file(p.path, source.data, info.size) != i64(info.size) {
		unsafe { source.free() }
		return none
	}
	return source
}

fn (mut p FilesQuickLook) load_image() bool {
	source := p.read_source(files_quicklook_max_source) or { return false }
	defer { unsafe { source.free() } }
	if files_quicklook_is_icon(source) {
		return p.load_icon(source)
	}
	return p.decode_image(source, preview_jpeg_orientation(source))
}

// decode_image decodes a PNG, JPEG, GIF, BMP, TGA, PSD, HDR, PIC or PNM file
// held in memory and publishes it, turned upright by its EXIF orientation.
fn (mut p FilesQuickLook) decode_image(source []u8, orientation int) bool {
	// An owned buffer rather than locals: V moves a scalar whose address is
	// passed to C onto the heap and never frees it.
	mut size := []i32{len: 3}
	defer { unsafe { size.free() } }
	if C.stbi_info_from_memory(source.data, source.len, unsafe { &size[0] }, unsafe { &size[1] }, unsafe { &size[2] }) == 0 {
		return false
	}
	mut width := int(size[0])
	mut height := int(size[1])
	// stb_image reports a top-down bitmap's stored, negative height; it
	// decodes the picture the right way up.
	if height < 0 && source.len > 2 && source[0] == `B` && source[1] == `M` {
		height = -height
	}
	if width <= 0 || height <= 0 || width > 8192 || height > 8192
		|| i64(width) * i64(height) > files_quicklook_max_pixels {
		return false
	}
	pixels := C.stbi_load_from_memory(source.data, source.len, unsafe { &size[0] }, unsafe { &size[1] }, unsafe { &size[2] }, 4)
	if pixels == unsafe { nil } || int(size[0]) != width || int(size[1]) != height {
		if pixels != unsafe { nil } {
			C.stbi_image_free(pixels)
		}
		return false
	}
	defer { C.stbi_image_free(pixels) }
	if !p.publish_rgba(pixels, width, height, orientation) {
		return false
	}
	// A picture a worker drew for a document is not captioned as an image.
	if p.kind == .image && p.caption.len == 0 {
		upright_width := if orientation >= 5 { height } else { width }
		upright_height := if orientation >= 5 { width } else { height }
		p.caption = files_quicklook_image_caption(p.path, upright_width, upright_height)
	}
	return true
}

// files_quicklook_oriented maps a pixel of the upright picture back to the
// stored one for an EXIF orientation (CIPA DC-008, tag 0x0112).
@[inline]
fn files_quicklook_oriented(u int, v int, width int, height int, orientation int) (int, int) {
	return match orientation {
		2 { width - 1 - u, v }
		3 { width - 1 - u, height - 1 - v }
		4 { u, height - 1 - v }
		5 { v, u }
		6 { v, height - 1 - u }
		7 { width - 1 - v, height - 1 - u }
		8 { width - 1 - v, u }
		else { u, v }
	}
}

// publish_rgba writes straight-alpha RGBA pixels as the preview's surface,
// upright, composed over white, and averaged down to at most 2048 pixels a
// side so a photograph does not shimmer the way skipped pixels do.
fn (mut p FilesQuickLook) publish_rgba(pixels &u8, width int, height int, orientation int) bool {
	if width <= 0 || height <= 0 {
		return false
	}
	upright_width := if orientation >= 5 && orientation <= 8 { height } else { width }
	upright_height := if orientation >= 5 && orientation <= 8 { width } else { height }
	mut output_width := upright_width
	mut output_height := upright_height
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
		v0 := y * upright_height / output_height
		mut v1 := (y + 1) * upright_height / output_height
		if v1 <= v0 { v1 = v0 + 1 }
		for x in 0 .. output_width {
			u0 := x * upright_width / output_width
			mut u1 := (x + 1) * upright_width / output_width
			if u1 <= u0 { u1 = u0 + 1 }
			mut sums := [0, 0, 0]!
			mut count := 0
			for v in v0 .. v1 {
				for u in u0 .. u1 {
					sx, sy := files_quicklook_oriented(u, v, width, height, orientation)
					at := (sy * width + sx) * 4
					alpha := int(unsafe { pixels[at + 3] })
					for color in 0 .. 3 {
						value := int(unsafe { pixels[at + color] })
						sums[color] += (value * alpha + 255 * (255 - alpha)) / 255
					}
					count++
				}
			}
			output_at := 48 + (y * output_width + x) * 4
			// VSF1 is little-endian XRGB8888, so the byte order is B, G, R, 0.
			for color in 0 .. 3 {
				surface[output_at + (2 - color)] = u8(sums[color] / count)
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
	// A surface holds two buffers; the preview never flips, so both match.
	written := desktop_write_all(fd, surface.data, u64(surface.len))
		&& desktop_write_all(fd, unsafe { &surface[48] }, u64(buffer_size))
	ok := desktop_close(fd) == 0 && written
	if !ok {
		desktop_unlink(path)
		unsafe { path.free() }
		return false
	}
	if p.surface_path.len > 0 {
		desktop_unlink(p.surface_path)
		unsafe { p.surface_path.free() }
	}
	p.surface_path = path
	p.image_width = output_width
	p.image_height = output_height
	return true
}

// add_text appends text to the preview's lines: tabs expanded, control
// characters blanked, and long lines cut at a character boundary.
fn (mut p FilesQuickLook) add_text(source []u8) {
	mut line := []u8{cap: files_quicklook_max_line_bytes}
	defer { unsafe { line.free() } }
	mut skipping := false
	for ch in source {
		if p.lines.len >= files_quicklook_max_lines {
			p.truncated = true
			return
		}
		if ch == `\n` {
			p.lines << line.bytestr()
			line.clear()
			skipping = false
			continue
		}
		if ch == `\r` || skipping {
			continue
		}
		if ch == `\t` {
			for _ in 0 .. 4 {
				if line.len < files_quicklook_max_line_bytes { line << ` ` }
			}
			continue
		}
		// A character that does not fit ends the visible line.
		size := if ch >= 0xf0 { 4 } else if ch >= 0xe0 { 3 } else if ch >= 0xc0 { 2 } else { 1 }
		if ch < 0x80 || ch >= 0xc0 {
			if line.len + size > files_quicklook_max_line_bytes {
				skipping = true
				continue
			}
		}
		line << if ch < 32 || ch == 127 { ` ` } else { ch }
	}
	if line.len > 0 && p.lines.len < files_quicklook_max_lines {
		p.lines << line.bytestr()
	}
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
	// Markup is read whole, up to the source limit, since most of it is tags.
	markup := files_quicklook_markup(p.path)
	cap := if markup != .none_ { u64(4 * 1024 * 1024) } else { files_quicklook_max_text }
	limit := if info.size > cap { cap } else { info.size }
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
	p.mono = !files_quicklook_is_prose(p.path)
	if markup != .none_ {
		plain := match markup {
			.html { files_quicklook_html_text(source[..int(got)]) }
			.rtf { files_quicklook_rtf_text(source[..int(got)]) }
			.none_ { []u8{} }
		}
		defer { unsafe { plain.free() } }
		p.add_text(plain)
		return true
	}
	p.add_text(source[..int(got)])
	if p.mono {
		p.highlight()
	}
	return true
}

fn (mut p FilesQuickLook) show(path string) {
	p.close()
	p.kind = files_quicklook_kind(path)
	if p.kind == .none_ {
		// A file of an unknown type that reads as text is shown as text.
		if files_quicklook_sniff_text(path) {
			p.kind = .text
		} else {
			return
		}
	}
	p.path = workflowcore.canonical(path) or { path.clone() }
	p.source_identity = workflowcore.identify(p.path) or { workflowcore.Identity{} }
	p.open = true
	ok := match p.kind {
		.image { p.load_image() }
		.text { p.load_text() }
		.table { p.load_table() }
		.audio { p.load_audio() }
		.font, .document { p.start_document_preview() }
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
		// Finder's panel names the kind and size, or a folder's item count,
		// and when it was last changed.
		kind := files_list_kind_text(file_path_name(p.path), info.is_dir)
		amount := if info.is_dir {
			tr_count('files.quicklook.items', files_quicklook_item_count(p.path))
		} else {
			human_size(info.size)
		}
		p.detail = '${kind} · ${amount}'
		p.caption = files_list_modified_text(info.modified, p.tz_offset_seconds)
		unsafe { kind.free(); amount.free() }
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
	if p.shows_picture() {
		caption := p.caption_height()
		image_width, image_height := files_quicklook_fit(p.image_width, p.image_height,
			max_width - files_quicklook_inset * 2,
			max_height - files_quicklook_title_height - files_quicklook_inset * 2 - caption)
		minimum := if max_width < files_quicklook_min_width { max_width } else { files_quicklook_min_width }
		panel_width = image_width + files_quicklook_inset * 2
		if panel_width < minimum {
			panel_width = minimum
		}
		panel_height = image_height + files_quicklook_title_height + files_quicklook_inset * 2 + caption
	} else if p.message != '' || p.kind == .generic {
		panel_width = if max_width < 360 { max_width } else { 360 }
		panel_height = if max_height < 230 { max_height } else { 230 }
	}
	return (width - panel_width) / 2, (height - panel_height) / 2, panel_width, panel_height
}

// shows_picture says whether the panel shows a surface: a picture, a font's
// sample, a sound's waveform or a page or frame a worker drew.
fn (p &FilesQuickLook) shows_picture() bool {
	return p.message == '' && p.kind in [.image, .audio] && p.image_width > 0 && p.image_height > 0
}

fn (p &FilesQuickLook) caption_height() int {
	return if p.caption.len > 0 { files_quicklook_caption_height } else { 0 }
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

// visible_rows is how many table rows below the header fit in the panel.
fn (p &FilesQuickLook) visible_rows(height int) int {
	_, _, _, panel_height := p.panel(1000, height)
	count := (panel_height - files_quicklook_title_height - 16 - files_quicklook_row_height) / files_quicklook_row_height
	return if count > 1 { count } else { 1 }
}

fn (mut p FilesQuickLook) scroll_by(delta int, height int) {
	if !p.open || p.kind !in [.text, .document, .table] {
		return
	}
	maximum := if p.kind == .table {
		p.rows.len - 1 - p.visible_rows(height)
	} else {
		p.lines.len - p.visible_lines(height)
	}
	p.scroll = files_clamp(p.scroll + delta, if maximum > 0 { maximum } else { 0 })
}

// open_label names what the title bar's Open button does: an image opens in
// Preview, anything else in its default application.
fn (p &FilesQuickLook) open_label() string {
	return if p.kind == .image && files_quicklook_opens_in_preview(p.path) {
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
	} else if p.shows_picture() {
		caption := p.caption_height()
		picture_height := content_height - caption
		image_width, image_height := files_quicklook_fit(p.image_width, p.image_height,
			width - files_quicklook_inset * 2, picture_height - files_quicklook_inset * 2)
		body << ui2.image('', '${vinix_preview_image_prefix}${p.surface_path}', ui2.rect(f64((width - image_width) / 2),
			f64(title_height + (picture_height - image_height) / 2), f64(image_width), f64(image_height)))
		if caption > 0 {
			body << ui2.label('', p.caption, ui2.rect(12, f64(height - caption - 2), f64(width - 24),
				f64(caption)), ui2.TextStyle{
				color: body_muted
				size:  12
				align: .center
			})
		}
	} else if p.kind == .table {
		p.build_table(mut body, width, int(size.height))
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
		body << ui2.label('', p.detail, ui2.rect(16, f64(title_height + 54 + icon), f64(width - 32), 18),
			ui2.TextStyle{
			color: body_muted
			size:  12
			align: .center
		})
		if p.caption.len > 0 {
			body << ui2.label('', p.caption, ui2.rect(16, f64(title_height + 74 + icon), f64(width - 32), 18),
				ui2.TextStyle{
				color: body_muted
				size:  12
				align: .center
			})
		}
	} else {
		visible := p.visible_lines(int(size.height))
		mut text_children := if p.highlighted() {
			p.highlighted_rows(visible, width - 40)
		} else {
			frame_elements(visible + 1)
		}
		for row := 0; row < visible && !p.highlighted(); row++ {
			index := p.scroll + row
			if index >= p.lines.len { break }
			text_children << ui2.label('', p.lines[index], ui2.rect(0, f64(row * files_quicklook_line_height),
				f64(width - 40), files_quicklook_line_height), ui2.TextStyle{
				color:       body_text
				size:        12
				font_family: if p.mono { 'mono' } else { '' }
			})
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
	a.preview.tz_offset_seconds = a.files.tz_offset_seconds
	match event_id {
		files_quicklook_close {
			a.preview.close()
		}
		files_quicklook_open {
			if a.preview.is_directory {
				return
			}
			if a.preview.kind == .image && files_quicklook_opens_in_preview(a.preview.path) {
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
	a.preview.tz_offset_seconds = a.files.tz_offset_seconds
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

// build_table draws a table preview as Quick Look does: a header row, the
// rows below it on alternate stripes, and columns sized to their cells. What
// does not fit on the right is cut off; rows scroll.
fn (p &FilesQuickLook) build_table(mut body []ui2.Element, width int, window_height int) {
	if p.rows.len == 0 {
		return
	}
	columns := files_quicklook_columns(p.rows)
	defer { unsafe { columns.free() } }
	left := 10
	top := files_quicklook_title_height + 6
	area := width - left * 2
	visible := p.visible_rows(window_height)
	mut shown := 0
	mut used := 0
	for column in columns {
		if used >= area { break }
		used += column
		shown++
	}
	table_width := if used < area { used } else { area }
	row_height := files_quicklook_row_height
	mut cells := frame_elements((visible + 1) * (shown + 1) + shown + 2)
	for slot in 0 .. visible + 1 {
		index := if slot == 0 { 0 } else { p.scroll + slot }
		if index >= p.rows.len { break }
		y := slot * row_height
		if slot == 0 {
			cells << ui2.view('', ui2.rect(0, 0, f64(table_width), f64(row_height)), ui2.BoxStyle{ bg: body_panel }, [])
		} else if slot % 2 == 0 {
			cells << ui2.view('', ui2.rect(0, f64(y), f64(table_width), f64(row_height)), ui2.BoxStyle{ bg: 0xf6f7f9 }, [])
		}
		mut x := 0
		for column in 0 .. shown {
			column_width := if x + columns[column] > table_width { table_width - x } else { columns[column] }
			if column < p.rows[index].len && column_width > 12 {
				cells << ui2.label('', p.rows[index][column], ui2.rect(f64(x + 8), f64(y),
					f64(column_width - 12), f64(row_height)), ui2.TextStyle{
					color: if slot == 0 { body_heading } else { body_text }
					size:  12
					bold:  slot == 0
				})
			}
			x += columns[column]
		}
	}
	// Rules between the columns and under the header, as far as the rows go.
	rows_shown := if p.rows.len - 1 - p.scroll < visible { p.rows.len - p.scroll } else { visible + 1 }
	mut x := 0
	for column in 0 .. shown - 1 {
		x += columns[column]
		if x >= table_width { break }
		cells << ui2.view('', ui2.rect(f64(x), 0, 1, f64(rows_shown * row_height)), ui2.BoxStyle{ bg: body_rule }, [])
	}
	cells << ui2.view('', ui2.rect(0, f64(row_height - 1), f64(table_width), 1), ui2.BoxStyle{ bg: 0xd5dae2 }, [])
	body << ui2.view('', ui2.rect(f64(left), f64(top), f64(table_width), f64((visible + 1) * row_height)),
		ui2.BoxStyle{ transparent: true }, cells)
	if p.truncated {
		_, _, _, panel_height := p.panel(1000, window_height)
		body << ui2.label('', tr('files.quicklook.truncated'), ui2.rect(20, f64(panel_height - 20),
			f64(width - 40), 16), ui2.TextStyle{ color: body_muted, size: 11 })
	}
}

fn (p &FilesQuickLook) highlighted() bool {
	return p.mono && p.line_tokens.len == p.lines.len + 1 && p.lines.len > 0
}

// highlighted_rows draws the visible lines of coloured code: each token is a
// label at its column in the fixed-width face, and what runs past the right
// edge is cut off there.
fn (p &FilesQuickLook) highlighted_rows(visible int, width int) []ui2.Element {
	columns := width / files_quicklook_mono_advance
	last := if p.scroll + visible < p.lines.len { p.scroll + visible } else { p.lines.len }
	first := if p.scroll < last { p.scroll } else { last }
	mut rows := frame_elements(p.line_tokens[last] - p.line_tokens[first] + 1)
	for index in first .. last {
		y := f64((index - p.scroll) * files_quicklook_line_height)
		for k in p.line_tokens[index] .. p.line_tokens[index + 1] {
			token := p.tokens[k]
			if token.column >= columns {
				break
			}
			// One column to spare, so a token that fits is never ellipsised.
			span := columns - token.column
			rows << ui2.label('', token.text, ui2.rect(f64(token.column * files_quicklook_mono_advance), y,
				f64(span * files_quicklook_mono_advance), files_quicklook_line_height), ui2.TextStyle{
				color:       if token.color == 0 { body_text } else { token.color }
				size:        12
				font_family: 'mono'
			})
		}
	}
	return rows
}
