// SPDX-License-Identifier: GPL-2.0-or-later
// The formats Quick Look shows, as macOS's does: pictures (with icon files and
// EXIF orientation), plain and marked-up text, tables, sounds and fonts. Every
// decoder is bounded; fonts, whose rasteriser does not check its input, are
// only opened in the preview worker.
module main

import math
import os
import desktop.workflowcore

#include "quicklook_truetype.h"

@[typedef]
struct C.stbtt_fontinfo {}

// Out-parameters are C ints, so they are i32s: V ints are wider here.

fn C.stbtt_GetFontOffsetForIndex(data &u8, index int) int
fn C.stbtt_InitFont(info &C.stbtt_fontinfo, data &u8, offset int) int
fn C.stbtt_ScaleForPixelHeight(info &C.stbtt_fontinfo, height f32) f32
fn C.stbtt_GetFontVMetrics(info &C.stbtt_fontinfo, ascent &i32, descent &i32, gap &i32)
fn C.stbtt_GetCodepointHMetrics(info &C.stbtt_fontinfo, codepoint int, advance &i32, bearing &i32)
fn C.stbtt_GetCodepointKernAdvance(info &C.stbtt_fontinfo, first int, second int) int
fn C.stbtt_GetCodepointBitmapBox(info &C.stbtt_fontinfo, codepoint int, scale_x f32, scale_y f32, x0 &i32, y0 &i32, x1 &i32, y1 &i32)
fn C.stbtt_MakeCodepointBitmap(info &C.stbtt_fontinfo, output &u8, width int, height int, stride int, scale_x f32, scale_y f32, codepoint int)
fn C.stbtt_FindGlyphIndex(info &C.stbtt_fontinfo, codepoint int) int
fn C.stbtt_GetFontNameString(info &C.stbtt_fontinfo, length &i32, platform int, encoding int, language int, name int) &u8

const files_quicklook_image_extensions = ['.png', '.jpg', '.jpeg', '.jpe', '.jfif', '.jps', '.bmp',
	'.dib', '.gif', '.tga', '.icb', '.vda', '.vst', '.psd', '.hdr', '.pic', '.ppm', '.pgm', '.pnm',
	'.ico', '.cur']
const files_quicklook_table_extensions = ['.csv', '.tsv', '.tab']
const files_quicklook_font_extensions = ['.ttf', '.otf', '.ttc', '.otc']
const files_quicklook_audio_extensions = ['.wav', '.wave']
const files_quicklook_text_extensions = ['.txt', '.text', '.md', '.markdown', '.rst', '.adoc',
	'.org', '.tex', '.log', '.ini', '.cfg', '.conf', '.config', '.properties', '.env', '.toml',
	'.yml', '.yaml', '.json', '.jsonc', '.json5', '.ndjson', '.xml', '.plist', '.svg', '.xsl',
	'.html', '.htm', '.xhtml', '.rtf', '.css', '.scss', '.sass', '.less', '.js', '.mjs', '.cjs',
	'.jsx', '.ts', '.tsx', '.vue', '.svelte', '.py', '.pyw', '.pyi', '.rb', '.pl', '.pm', '.php',
	'.lua', '.tcl', '.sh', '.bash', '.zsh', '.fish', '.ksh', '.ps1', '.bat', '.cmd', '.v', '.vsh',
	'.vv', '.c', '.h', '.cc', '.cpp', '.cxx', '.hh', '.hpp', '.hxx', '.m', '.mm', '.cs', '.java',
	'.kt', '.kts', '.scala', '.groovy', '.gradle', '.swift', '.go', '.rs', '.zig', '.nim', '.d',
	'.dart', '.hs', '.ml', '.mli', '.fs', '.ex', '.exs', '.erl', '.clj', '.lisp', '.el', '.scm',
	'.r', '.jl', '.f90', '.asm', '.s', '.sql', '.graphql', '.proto', '.mk', '.cmake', '.diff',
	'.patch', '.srt', '.vtt', '.sub', '.nfo', '.gitignore', '.gitattributes', '.editorconfig',
	'.dockerignore', '.npmrc', '.service', '.desktop', '.lock', '.mod', '.sum', '.tr']
const files_quicklook_text_names = ['makefile', 'gnumakefile', 'dockerfile', 'containerfile',
	'readme', 'license', 'licence', 'copying', 'authors', 'contributors', 'changelog', 'changes',
	'news', 'todo', 'install', 'vagrantfile', 'gemfile', 'rakefile', 'procfile', 'jenkinsfile',
	'cmakelists.txt', 'meson.build', 'pkgbuild', 'apkbuild', '.bashrc', '.zshrc', '.profile',
	'.vimrc', '.xinitrc', 'fstab', 'hosts', 'passwd', 'group', 'crontab']
const files_quicklook_document_extensions = ['.pdf', '.docx', '.xlsx', '.pptx', '.odt', '.ods',
	'.odp', '.epub', '.doc', '.xls', '.ppt', '.zip', '.tar', '.tgz', '.gz', '.bz2', '.xz', '.7z',
	'.rar', '.mp4', '.mkv', '.webm', '.mov', '.avi', '.mp3', '.ogg', '.flac', '.m4a', '.aac',
	'.opus']
const files_quicklook_table_max_rows = 500
const files_quicklook_table_max_columns = 40
const files_quicklook_table_max_cell = 120
const files_quicklook_wave_width = 720
const files_quicklook_wave_height = 200

enum FilesQuickLookMarkup {
	none_
	html
	rtf
}

// files_quicklook_extension is the lower-case extension of path's name, with
// its dot, or '' when the name has none. It borrows nothing from path.
fn files_quicklook_extension(lower string) string {
	slash := lower.last_index('/') or { -1 }
	dot := lower.last_index('.') or { return '' }
	if dot < slash + 1 || dot + 1 >= lower.len {
		return ''
	}
	// A dot file such as .gitignore is named by its whole name.
	return lower[dot..]
}

fn files_quicklook_kind(path string) FilesQuickLookKind {
	lower := path.to_lower()
	defer { unsafe { lower.free() } }
	extension := files_quicklook_extension(lower)
	defer { unsafe { extension.free() } }
	if extension in files_quicklook_image_extensions {
		return .image
	}
	if extension in files_quicklook_table_extensions {
		return .table
	}
	if extension in files_quicklook_font_extensions {
		return .font
	}
	if extension in files_quicklook_audio_extensions {
		return .audio
	}
	if extension in files_quicklook_text_extensions {
		return .text
	}
	if extension in files_quicklook_document_extensions {
		return .document
	}
	slash := lower.last_index('/') or { -1 }
	name := lower[slash + 1..]
	defer { unsafe { name.free() } }
	if name in files_quicklook_text_names || name.starts_with('readme.')
		|| name.starts_with('license.') || name.starts_with('dockerfile.') {
		return .text
	}
	return .none_
}

// files_quicklook_is_prose says whether a text file is prose, shown in the
// proportional face, rather than code or data, shown in the fixed-width one.
fn files_quicklook_is_prose(path string) bool {
	lower := path.to_lower()
	defer { unsafe { lower.free() } }
	extension := files_quicklook_extension(lower)
	defer { unsafe { extension.free() } }
	if extension in ['.txt', '.text', '.md', '.markdown', '.rst', '.adoc', '.org', '.html', '.htm',
		'.xhtml', '.rtf', '.nfo', '.srt', '.vtt', '.sub']! {
		return true
	}
	if extension != '' {
		return false
	}
	// Of the files known by name, build files and settings are code.
	slash := lower.last_index('/') or { -1 }
	name := lower[slash + 1..]
	defer { unsafe { name.free() } }
	return name !in files_quicklook_text_names || name in ['readme', 'license', 'licence', 'copying',
		'authors', 'contributors', 'changelog', 'changes', 'news', 'todo', 'install']!
}

fn files_quicklook_markup(path string) FilesQuickLookMarkup {
	lower := path.to_lower()
	defer { unsafe { lower.free() } }
	if lower.ends_with('.html') || lower.ends_with('.htm') || lower.ends_with('.xhtml') {
		return .html
	}
	if lower.ends_with('.rtf') {
		return .rtf
	}
	return .none_
}

// files_quicklook_opens_in_preview says whether Preview can open path, which
// is what the panel's Open with Preview button promises.
fn files_quicklook_opens_in_preview(path string) bool {
	lower := path.to_lower()
	defer { unsafe { lower.free() } }
	return lower.ends_with('.png') || lower.ends_with('.jpg') || lower.ends_with('.jpeg')
		|| lower.ends_with('.jpe')
}

// files_quicklook_looks_like_text says whether the start of a file reads as
// UTF-8 text: no NUL bytes, valid sequences (one may be cut at the end) and
// few control characters.
fn files_quicklook_looks_like_text(bytes []u8) bool {
	if bytes.len == 0 {
		return false
	}
	mut controls := 0
	mut index := 0
	for index < bytes.len {
		ch := bytes[index]
		if ch == 0 {
			return false
		}
		if ch < 0x80 {
			if (ch < 32 && ch !in [`\t`, `\n`, `\r`, 0x0c, 0x1b]) || ch == 127 {
				controls++
			}
			index++
			continue
		}
		size := if ch >= 0xc2 && ch <= 0xdf { 2 } else if ch >= 0xe0 && ch <= 0xef { 3 } else if ch >= 0xf0 && ch <= 0xf4 { 4 } else { 0 }
		if size == 0 {
			return false
		}
		for k in 1 .. size {
			if index + k >= bytes.len {
				// A sequence cut off by the sample's end.
				return controls * 20 <= bytes.len
			}
			if bytes[index + k] & 0xc0 != 0x80 {
				return false
			}
		}
		index += size
	}
	return controls * 20 <= bytes.len
}

// files_quicklook_sniff_text reads the start of an ordinary file of an
// unknown type to see if it is text.
fn files_quicklook_sniff_text(path string) bool {
	node := desktop_lstat(path) or { return false }
	if !node.is_file {
		return false
	}
	info := desktop_stat(path) or { return false }
	if info.is_dir || info.size == 0 {
		return false
	}
	limit := if info.size > 4096 { u64(4096) } else { info.size }
	mut sample := []u8{len: int(limit)}
	defer { unsafe { sample.free() } }
	got := desktop_read_file(path, sample.data, limit)
	if got <= 0 {
		return false
	}
	return files_quicklook_looks_like_text(sample[..int(got)])
}

fn files_quicklook_image_caption(path string, width int, height int) string {
	kind := files_list_kind_text(file_path_name(path), false)
	defer { unsafe { kind.free() } }
	return '${kind} · ${width} × ${height}'
}

// ── Icons ──

fn files_quicklook_u16(bytes []u8, at int) int {
	return int(bytes[at]) | int(bytes[at + 1]) << 8
}

fn files_quicklook_u32(bytes []u8, at int) u32 {
	return u32(bytes[at]) | u32(bytes[at + 1]) << 8 | u32(bytes[at + 2]) << 16 | u32(bytes[at + 3]) << 24
}

// files_quicklook_is_icon recognises a Windows .ico or .cur directory.
fn files_quicklook_is_icon(bytes []u8) bool {
	if bytes.len < 22 || bytes[0] != 0 || bytes[1] != 0 {
		return false
	}
	kind := files_quicklook_u16(bytes, 2)
	count := files_quicklook_u16(bytes, 4)
	return (kind == 1 || kind == 2) && count > 0 && 6 + count * 16 <= bytes.len
}

// load_icon shows the largest picture in an icon file. Each is a PNG or a
// headerless BMP whose height counts its transparency mask as well.
fn (mut p FilesQuickLook) load_icon(bytes []u8) bool {
	count := files_quicklook_u16(bytes, 4)
	mut best := -1
	mut best_score := i64(-1)
	for index in 0 .. count {
		entry := 6 + index * 16
		width := if bytes[entry] == 0 { 256 } else { int(bytes[entry]) }
		height := if bytes[entry + 1] == 0 { 256 } else { int(bytes[entry + 1]) }
		depth := files_quicklook_u16(bytes, entry + 6)
		size := files_quicklook_u32(bytes, entry + 8)
		offset := files_quicklook_u32(bytes, entry + 12)
		if size < 40 || u64(offset) + u64(size) > u64(bytes.len) {
			continue
		}
		score := i64(width) * i64(height) * 64 + i64(depth)
		if score > best_score {
			best_score = score
			best = index
		}
	}
	if best < 0 {
		return false
	}
	entry := 6 + best * 16
	size := int(files_quicklook_u32(bytes, entry + 8))
	offset := int(files_quicklook_u32(bytes, entry + 12))
	image := bytes[offset..offset + size]
	if image[0] == 0x89 && image[1] == `P` && image[2] == `N` && image[3] == `G` {
		return p.decode_image(image, 1)
	}
	header := int(files_quicklook_u32(image, 0))
	if header < 40 || header > size {
		return false
	}
	depth := files_quicklook_u16(image, 14)
	mut colors := int(files_quicklook_u32(image, 32))
	if colors == 0 && depth <= 8 {
		colors = 1 << depth
	}
	if colors > 256 || header + colors * 4 > size {
		return false
	}
	// Give the bitmap the file header an icon leaves out, and halve its
	// height so the reader stops before the mask.
	mut file := []u8{len: 14 + size}
	defer { unsafe { file.free() } }
	file[0] = `B`
	file[1] = `M`
	files_quicklook_put_u32(mut file, 2, u32(file.len))
	files_quicklook_put_u32(mut file, 10, u32(14 + header + colors * 4))
	for index in 0 .. size {
		file[14 + index] = image[index]
	}
	height := i32(files_quicklook_u32(image, 8))
	files_quicklook_put_u32(mut file, 14 + 8, u32(height / 2))
	return p.decode_image(file, 1)
}

// ── Sounds ──

struct FilesQuickLookWave {
	format      int
	channels    int
	sample_rate int
	bits        int
	data_offset int
	data_size   int
}

fn files_quicklook_parse_wave(bytes []u8) ?FilesQuickLookWave {
	if bytes.len < 12 || !files_quicklook_tag(bytes, 0, 'RIFF') || !files_quicklook_tag(bytes, 8, 'WAVE') {
		return none
	}
	mut format := 0
	mut channels := 0
	mut rate := 0
	mut bits := 0
	mut at := 12
	for at + 8 <= bytes.len {
		size := int(files_quicklook_u32(bytes, at + 4))
		body := at + 8
		if size < 0 {
			return none
		}
		if files_quicklook_tag(bytes, at, 'fmt ') && size >= 16 && body + 16 <= bytes.len {
			format = files_quicklook_u16(bytes, body)
			channels = files_quicklook_u16(bytes, body + 2)
			rate = int(files_quicklook_u32(bytes, body + 4))
			bits = files_quicklook_u16(bytes, body + 14)
			// WAVE_FORMAT_EXTENSIBLE names the real format in its sub-format.
			if format == 0xfffe && size >= 26 && body + 26 <= bytes.len {
				format = files_quicklook_u16(bytes, body + 24)
			}
		} else if files_quicklook_tag(bytes, at, 'data') {
			available := bytes.len - body
			return FilesQuickLookWave{
				format:      format
				channels:    channels
				sample_rate: rate
				bits:        bits
				data_offset: body
				data_size:   if size > available || size == 0 { available } else { size }
			}
		}
		at = body + size + (size & 1)
	}
	return none
}

@[inline]
fn files_quicklook_tag(bytes []u8, at int, tag string) bool {
	return at + 4 <= bytes.len && bytes[at] == tag[0] && bytes[at + 1] == tag[1]
		&& bytes[at + 2] == tag[2] && bytes[at + 3] == tag[3]
}

// files_quicklook_sample reads one sample as a value in -1..1.
@[inline]
fn files_quicklook_sample(bytes []u8, at int, format int, bits int) f64 {
	return match bits {
		8 {
			(f64(bytes[at]) - 128.0) / 128.0
		}
		16 {
			f64(i16(u16(bytes[at]) | u16(bytes[at + 1]) << 8)) / 32768.0
		}
		24 {
			f64(i32(u32(bytes[at]) << 8 | u32(bytes[at + 1]) << 16 | u32(bytes[at + 2]) << 24) >> 8) / 8388608.0
		}
		32 {
			bits32 := files_quicklook_u32(bytes, at)
			if format == 3 {
				value := f64(math.f32_from_bits(bits32))
				if value > 1.0 { 1.0 } else if value < -1.0 { -1.0 } else { value }
			} else {
				f64(i32(bits32)) / 2147483648.0
			}
		}
		else {
			0.0
		}
	}
}

fn files_quicklook_duration(seconds int) string {
	if seconds >= 3600 {
		return '${seconds / 3600}:${(seconds / 60 % 60):02}:${(seconds % 60):02}'
	}
	return '${seconds / 60}:${(seconds % 60):02}'
}

// files_quicklook_rate writes a sample rate the way Finder does: 44.1 kHz,
// 22.05 kHz, 48 kHz.
fn files_quicklook_rate(rate int) string {
	whole := rate / 1000
	part := rate % 1000
	if part == 0 {
		return '${whole} kHz'
	}
	mut digits := '${part:03}'
	for digits.ends_with('0') {
		trimmed := digits[..digits.len - 1]
		unsafe { digits.free() }
		digits = trimmed
	}
	text := '${whole}.${digits} kHz'
	unsafe { digits.free() }
	return text
}

// load_audio draws a WAV file's waveform, as Quick Look shows a sound with
// its length and format beneath it.
fn (mut p FilesQuickLook) load_audio() bool {
	bytes := p.read_source(files_quicklook_max_source) or { return false }
	defer { unsafe { bytes.free() } }
	wave := files_quicklook_parse_wave(bytes) or { return false }
	if wave.channels < 1 || wave.channels > 32 || wave.sample_rate < 1
		|| wave.bits !in [8, 16, 24, 32] || (wave.format != 1 && wave.format != 3)
		|| (wave.format == 3 && wave.bits != 32) {
		return false
	}
	frame := wave.channels * wave.bits / 8
	frames := wave.data_size / frame
	width := files_quicklook_wave_width
	height := files_quicklook_wave_height
	mut pixels := []u8{len: width * height * 4, init: 255}
	defer { unsafe { pixels.free() } }
	middle := height / 2
	for x in 0 .. width {
		files_quicklook_paint(mut pixels, width, x, middle, 0xd7dce4)
	}
	if frames > 0 {
		for x in 0 .. width {
			first := i64(x) * frames / width
			mut last := i64(x + 1) * frames / width
			if last <= first { last = first + 1 }
			mut low := 0.0
			mut high := 0.0
			for index in first .. last {
				if index >= frames { break }
				at := wave.data_offset + int(index) * frame
				for channel in 0 .. wave.channels {
					value := files_quicklook_sample(bytes, at + channel * wave.bits / 8, wave.format, wave.bits)
					if value < low { low = value }
					if value > high { high = value }
				}
			}
			top := middle - int(high * f64(middle - 8))
			bottom := middle - int(low * f64(middle - 8))
			for y in top .. bottom + 1 {
				files_quicklook_paint(mut pixels, width, x, y, 0x2f7cf6)
			}
		}
	}
	if !p.publish_rgba(pixels.data, width, height, 1) {
		return false
	}
	duration := files_quicklook_duration(int(i64(frames) / wave.sample_rate))
	defer { unsafe { duration.free() } }
	channels := match wave.channels {
		1 { tr('files.quicklook.mono').clone() }
		2 { tr('files.quicklook.stereo').clone() }
		else { '${wave.channels} ch' }
	}
	defer { unsafe { channels.free() } }
	rate := files_quicklook_rate(wave.sample_rate)
	defer { unsafe { rate.free() } }
	p.caption = '${duration} · ${rate} · ${channels} · ${wave.bits}-bit'
	return true
}

@[inline]
fn files_quicklook_paint(mut pixels []u8, width int, x int, y int, color u32) {
	if x < 0 || y < 0 || x >= width || (y + 1) * width * 4 > pixels.len {
		return
	}
	at := (y * width + x) * 4
	pixels[at] = u8(color >> 16)
	pixels[at + 1] = u8(color >> 8)
	pixels[at + 2] = u8(color)
	pixels[at + 3] = 255
}

// ── Tables ──

// files_quicklook_cell keeps at most files_quicklook_table_max_cell bytes of
// a cell, cut at a character boundary.
fn files_quicklook_cell(cell []u8) string {
	mut end := if cell.len > files_quicklook_table_max_cell { files_quicklook_table_max_cell } else { cell.len }
	for end > 0 && end < cell.len && cell[end] & 0xc0 == 0x80 {
		end--
	}
	return cell[..end].bytestr()
}

// files_quicklook_parse_table reads comma-, semicolon- or tab-separated
// values with RFC 4180 quoting.
fn files_quicklook_parse_table(bytes []u8, tabs bool) ([][]string, bool) {
	mut separator := if tabs { u8(`\t`) } else { u8(`,`) }
	if !tabs {
		// Pick the separator the first line uses most.
		mut commas := 0
		mut semicolons := 0
		mut tab_count := 0
		for ch in bytes {
			if ch == `\n` { break }
			if ch == `,` { commas++ } else if ch == `;` { semicolons++ } else if ch == `\t` { tab_count++ }
		}
		if semicolons > commas && semicolons >= tab_count {
			separator = `;`
		} else if tab_count > commas {
			separator = `\t`
		}
	}
	mut rows := [][]string{}
	mut row := []string{}
	mut cell := []u8{cap: 64}
	defer { unsafe { cell.free() } }
	mut quoted := false
	mut truncated := false
	mut index := 0
	for index < bytes.len {
		ch := bytes[index]
		index++
		if quoted {
			if ch == `"` {
				if index < bytes.len && bytes[index] == `"` {
					cell << `"`
					index++
				} else {
					quoted = false
				}
			} else if cell.len <= files_quicklook_table_max_cell + 4 {
				cell << if ch == `\n` || ch == `\r` || ch == `\t` { u8(` `) } else { ch }
			}
			continue
		}
		if ch == `"` && cell.len == 0 {
			quoted = true
		} else if ch == separator {
			if row.len < files_quicklook_table_max_columns {
				row << files_quicklook_cell(cell)
			} else {
				truncated = true
			}
			cell.clear()
		} else if ch == `\n` {
			if row.len < files_quicklook_table_max_columns {
				row << files_quicklook_cell(cell)
			}
			cell.clear()
			rows << row
			row = []string{}
			if rows.len >= files_quicklook_table_max_rows {
				return rows, index < bytes.len
			}
		} else if ch != `\r` && cell.len <= files_quicklook_table_max_cell + 4 {
			cell << ch
		}
	}
	if cell.len > 0 || row.len > 0 {
		if row.len < files_quicklook_table_max_columns {
			row << files_quicklook_cell(cell)
		}
		rows << row
	} else {
		unsafe { row.free() }
	}
	return rows, truncated
}

fn (mut p FilesQuickLook) load_table() bool {
	node := desktop_lstat(p.path) or { return false }
	if !node.is_file {
		return false
	}
	info := desktop_stat(p.path) or { return false }
	limit := if info.size > 1024 * 1024 { u64(1024 * 1024) } else { info.size }
	if info.is_dir {
		return false
	}
	if limit == 0 {
		return true
	}
	mut source := []u8{len: int(limit)}
	defer { unsafe { source.free() } }
	got := desktop_read_file(p.path, source.data, limit)
	if got < 0 {
		return false
	}
	lower := p.path.to_lower()
	defer { unsafe { lower.free() } }
	rows, truncated := files_quicklook_parse_table(source[..int(got)], lower.ends_with('.tsv')
		|| lower.ends_with('.tab'))
	p.rows = rows
	p.truncated = truncated || info.size > limit
	return true
}

// files_quicklook_columns sizes each column to its longest cell, in pixels.
fn files_quicklook_columns(rows [][]string) []int {
	mut columns := []int{}
	for row in rows {
		for index, cell in row {
			width := cell.len_utf8() * 7 + 18
			clamped := if width < 44 { 44 } else if width > 240 { 240 } else { width }
			if index >= columns.len {
				columns << clamped
			} else if clamped > columns[index] {
				columns[index] = clamped
			}
		}
	}
	return columns
}

// ── Marked-up text ──

fn files_quicklook_push_rune(mut out []u8, code u32) {
	if code == 0 || code > 0x10ffff || (code >= 0xd800 && code <= 0xdfff) {
		return
	}
	if code < 0x80 {
		out << u8(code)
	} else if code < 0x800 {
		out << u8(0xc0 | code >> 6)
		out << u8(0x80 | code & 0x3f)
	} else if code < 0x10000 {
		out << u8(0xe0 | code >> 12)
		out << u8(0x80 | (code >> 6) & 0x3f)
		out << u8(0x80 | code & 0x3f)
	} else {
		out << u8(0xf0 | code >> 18)
		out << u8(0x80 | (code >> 12) & 0x3f)
		out << u8(0x80 | (code >> 6) & 0x3f)
		out << u8(0x80 | code & 0x3f)
	}
}

// files_quicklook_entity is the code point an HTML character reference names.
fn files_quicklook_entity(name string) u32 {
	if name.starts_with('#x') || name.starts_with('#X') {
		return u32(name[2..].parse_uint(16, 32) or { 0 })
	}
	if name.starts_with('#') {
		return u32(name[1..].parse_uint(10, 32) or { 0 })
	}
	return match name {
		'amp' { `&` }
		'lt' { `<` }
		'gt' { `>` }
		'quot' { `"` }
		'apos' { `'` }
		'nbsp' { ` ` }
		'copy' { 0xa9 }
		'reg' { 0xae }
		'trade' { 0x2122 }
		'mdash' { 0x2014 }
		'ndash' { 0x2013 }
		'hellip' { 0x2026 }
		'lsquo' { 0x2018 }
		'rsquo' { 0x2019 }
		'ldquo' { 0x201c }
		'rdquo' { 0x201d }
		'laquo' { 0xab }
		'raquo' { 0xbb }
		'bull' { 0x2022 }
		'middot' { 0xb7 }
		'times' { 0xd7 }
		'euro' { 0x20ac }
		'deg' { 0xb0 }
		else { 0 }
	}
}

@[inline]
fn files_quicklook_lower(ch u8) u8 {
	return if ch >= `A` && ch <= `Z` { ch + 32 } else { ch }
}

// Tags that start a new line, and tags that set a paragraph apart.
const files_quicklook_html_lines = ['br', 'div', 'tr', 'dt', 'dd', 'title', 'figcaption', 'nav',
	'main', 'aside', 'form', 'address', 'body']
const files_quicklook_html_blocks = ['p', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'ul', 'ol', 'dl',
	'table', 'section', 'article', 'header', 'footer', 'blockquote', 'pre', 'hr', 'figure']
const files_quicklook_html_hidden = ['script', 'style', 'head', 'noscript', 'template', 'svg',
	'iframe', 'object']

// files_quicklook_newline ends the current line, and with blank set leaves a
// blank line after it as well. Runs of breaks collapse.
fn files_quicklook_newline(mut out []u8, blank bool) {
	for out.len > 0 && out[out.len - 1] == ` ` {
		out.delete_last()
	}
	if out.len == 0 {
		return
	}
	if out[out.len - 1] != `\n` {
		out << `\n`
	}
	if blank && (out.len < 2 || out[out.len - 2] != `\n`) {
		out << `\n`
	}
}

// files_quicklook_html_text renders an HTML page as readable text: hidden
// elements dropped, blocks on their own lines, list items bulleted, spaces
// collapsed and character references decoded.
fn files_quicklook_html_text(source []u8) []u8 {
	mut out := []u8{cap: source.len + 1024}
	unsafe { out.flags |= .noslices }
	mut index := 0
	mut preformatted := false
	mut name := []u8{cap: 16}
	defer { unsafe { name.free() } }
	for index < source.len {
		ch := source[index]
		if ch == `<` {
			if index + 3 < source.len && source[index + 1] == `!` && source[index + 2] == `-`
				&& source[index + 3] == `-` {
				mut end := index + 4
				for end + 2 < source.len && !(source[end] == `-` && source[end + 1] == `-` && source[end + 2] == `>`) {
					end++
				}
				index = end + 3
				continue
			}
			mut at := index + 1
			closing := at < source.len && source[at] == `/`
			if closing { at++ }
			name.clear()
			for at < source.len && (source[at].is_letter() || source[at].is_digit()) {
				name << files_quicklook_lower(source[at])
				at++
			}
			// Find the end of the tag, stepping over quoted attributes.
			mut quote := u8(0)
			for at < source.len {
				c := source[at]
				if quote != 0 {
					if c == quote { quote = 0 }
				} else if c == `"` || c == `'` {
					quote = c
				} else if c == `>` {
					break
				}
				at++
			}
			index = at + 1
			tag := name.bytestr()
			if !closing && tag in files_quicklook_html_hidden {
				// Skip to the matching end tag.
				close := '</${tag}'
				mut end := index
				for end + close.len <= source.len {
					mut matched := true
					for k in 0 .. close.len {
						if files_quicklook_lower(source[end + k]) != close[k] {
							matched = false
							break
						}
					}
					if matched { break }
					end++
				}
				for end < source.len && source[end] != `>` { end++ }
				index = end + 1
				unsafe { close.free(); tag.free() }
				continue
			}
			if tag == 'pre' {
				preformatted = !closing
			}
			if tag == 'li' && !closing {
				files_quicklook_newline(mut out, false)
				files_quicklook_push_rune(mut out, 0x2022)
				out << ` `
			} else if (tag == 'td' || tag == 'th') && !closing {
				if out.len > 0 && out[out.len - 1] != `\n` {
					out << ` `
					out << ` `
					out << ` `
				}
			} else if tag in files_quicklook_html_blocks {
				files_quicklook_newline(mut out, true)
			} else if tag in files_quicklook_html_lines {
				files_quicklook_newline(mut out, false)
			}
			unsafe { tag.free() }
			continue
		}
		if ch == `&` {
			mut end := index + 1
			for end < source.len && end - index < 12 && source[end] != `;` && source[end] != ` ` {
				end++
			}
			if end < source.len && source[end] == `;` {
				reference := source[index + 1..end].bytestr()
				code := files_quicklook_entity(reference)
				unsafe { reference.free() }
				if code != 0 {
					files_quicklook_push_rune(mut out, code)
					index = end + 1
					continue
				}
			}
			out << ch
			index++
			continue
		}
		if !preformatted && (ch == ` ` || ch == `\n` || ch == `\r` || ch == `\t`) {
			if out.len > 0 && out[out.len - 1] != ` ` && out[out.len - 1] != `\n` {
				out << ` `
			}
			index++
			continue
		}
		out << ch
		index++
	}
	return out
}

const files_quicklook_rtf_hidden = ['fonttbl', 'colortbl', 'stylesheet', 'info', 'pict', 'object',
	'themedata', 'colorschememapping', 'latentstyles', 'datastore', 'xmlnstbl', 'listtable',
	'listoverridetable', 'rsidtbl', 'generator', 'fldinst', 'header', 'footer', 'headerl',
	'headerr', 'footerl', 'footerr', 'filetbl', 'revtbl', 'mmathPr', 'fchars', 'lchars']

// Windows-1252's 0x80..0x9f, where it differs from Latin-1.
const files_quicklook_cp1252 = [u32(0x20ac), 0x81, 0x201a, 0x192, 0x201e, 0x2026, 0x2020, 0x2021,
	0x2c6, 0x2030, 0x160, 0x2039, 0x152, 0x8d, 0x17d, 0x8f, 0x90, 0x2018, 0x2019, 0x201c, 0x201d,
	0x2022, 0x2013, 0x2014, 0x2dc, 0x2122, 0x161, 0x203a, 0x153, 0x9d, 0x17e, 0x178]

// files_quicklook_rtf_text extracts an RTF document's text: paragraphs and
// tabs kept, tables and pictures and other destinations dropped, \' and \u
// characters decoded.
fn files_quicklook_rtf_text(source []u8) []u8 {
	mut out := []u8{cap: source.len / 2 + 1024}
	unsafe { out.flags |= .noslices }
	// Each group remembers whether it is hidden and how many fallback
	// characters follow a \u escape.
	mut hidden := []bool{cap: 64}
	mut fallback := []int{cap: 64}
	defer { unsafe { hidden.free(); fallback.free() } }
	mut is_hidden := false
	mut skip_count := 1
	mut pending_skip := 0
	mut index := 0
	mut word := []u8{cap: 32}
	defer { unsafe { word.free() } }
	for index < source.len {
		ch := source[index]
		if ch == `{` {
			if hidden.len < 4096 {
				hidden << is_hidden
				fallback << skip_count
			}
			index++
			// {\* ...} is an optional destination a reader may ignore.
			if index + 1 < source.len && source[index] == `\\` && source[index + 1] == `*` {
				is_hidden = true
				index += 2
			}
			continue
		}
		if ch == `}` {
			if hidden.len > 0 {
				is_hidden = hidden.pop()
				skip_count = fallback.pop()
			}
			pending_skip = 0
			index++
			continue
		}
		if ch == `\\` && index + 1 < source.len {
			next := source[index + 1]
			if next == `'` && index + 3 < source.len {
				hex := source[index + 2..index + 4].bytestr()
				value := u32(hex.parse_uint(16, 8) or { 0 })
				unsafe { hex.free() }
				index += 4
				if pending_skip > 0 {
					pending_skip--
					continue
				}
				if !is_hidden && value != 0 {
					code := if value >= 0x80 && value < 0xa0 { files_quicklook_cp1252[value - 0x80] } else { value }
					files_quicklook_push_rune(mut out, code)
				}
				continue
			}
			if !next.is_letter() {
				index += 2
				if is_hidden { continue }
				match next {
					`\\`, `{`, `}` { out << next }
					`~` { out << ` ` }
					`_` { out << `-` }
					`\n`, `\r` { out << `\n` }
					else {}
				}
				continue
			}
			word.clear()
			mut at := index + 1
			for at < source.len && source[at].is_letter() && word.len < 31 {
				word << source[at]
				at++
			}
			mut negative := false
			if at < source.len && source[at] == `-` {
				negative = true
				at++
			}
			mut parameter := 0
			mut has_parameter := false
			for at < source.len && source[at].is_digit() {
				if parameter < 1000000 {
					parameter = parameter * 10 + int(source[at] - `0`)
				}
				has_parameter = true
				at++
			}
			if negative { parameter = -parameter }
			if at < source.len && source[at] == ` ` { at++ }
			index = at
			control := word.bytestr()
			if control in files_quicklook_rtf_hidden {
				is_hidden = true
			}
			if is_hidden {
				unsafe { control.free() }
				continue
			}
			match control {
				'par', 'line', 'sect', 'page', 'row' {
					out << `\n`
				}
				'tab', 'cell' {
					out << `\t`
				}
				'uc' {
					skip_count = if has_parameter { parameter } else { 1 }
				}
				'u' {
					if has_parameter {
						code := if parameter < 0 { u32(parameter + 65536) } else { u32(parameter) }
						files_quicklook_push_rune(mut out, code)
						pending_skip = skip_count
					}
				}
				'emdash' { files_quicklook_push_rune(mut out, 0x2014) }
				'endash' { files_quicklook_push_rune(mut out, 0x2013) }
				'bullet' { files_quicklook_push_rune(mut out, 0x2022) }
				'lquote' { files_quicklook_push_rune(mut out, 0x2018) }
				'rquote' { files_quicklook_push_rune(mut out, 0x2019) }
				'ldblquote' { files_quicklook_push_rune(mut out, 0x201c) }
				'rdblquote' { files_quicklook_push_rune(mut out, 0x201d) }
				else {}
			}
			unsafe { control.free() }
			continue
		}
		index++
		if ch == `\n` || ch == `\r` {
			continue
		}
		if pending_skip > 0 {
			pending_skip--
			continue
		}
		if !is_hidden {
			out << ch
		}
	}
	return out
}

// ── Fonts ──

const files_quicklook_font_samples = [
	['ABCDEFGHIJKLM', 'NOPQRSTUVWXYZ', 'abcdefghijklm', 'nopqrstuvwxyz', '1234567890'],
	['АБВГДЕЖЗИЙКЛМ', 'НОПРСТУФХЦЧШЩ', 'абвгдежзийклм', 'нопрстуфхцчшщ', '1234567890'],
	['ΑΒΓΔΕΖΗΘΙΚΛΜΝ', 'ΞΟΠΡΣΤΥΦΧΨΩ', 'αβγδεζηθικλμν', 'ξοπρστυφχψω'],
	['永東京国際空港', '春夏秋冬山川', 'あいうえおかき', 'アイウエオカキ'],
	['한국어 글꼴', '가나다라마바사'],
]

// files_quicklook_font_name is a font's full name from its name table, or ''
// when it has no Unicode or Macintosh Roman one.
fn files_quicklook_font_name(info &C.stbtt_fontinfo) string {
	mut length := i32(0)
	for name_id in [4, 1]! {
		text := C.stbtt_GetFontNameString(info, &length, 3, 1, 0x409, name_id)
		if text != unsafe { nil } && length > 1 && length < 512 {
			mut out := []u8{cap: length}
			for index := 0; index + 1 < length; index += 2 {
				files_quicklook_push_rune(mut out, u32(unsafe { text[index] }) << 8 | u32(unsafe { text[index + 1] }))
			}
			name := out.bytestr()
			unsafe { out.free() }
			return name
		}
		mac := C.stbtt_GetFontNameString(info, &length, 1, 0, 0, name_id)
		if mac != unsafe { nil } && length > 0 && length < 256 {
			mut out := []u8{cap: length}
			for index in 0 .. length {
				ch := unsafe { mac[index] }
				out << if ch < 0x80 { ch } else { `?` }
			}
			name := out.bytestr()
			unsafe { out.free() }
			return name
		}
	}
	return ''
}

// files_quicklook_bmp encodes 8-bit coverage as a 24-bit BMP, dark letters
// on white. Rows are stored bottom-up: stb_image's size query reports a
// top-down bitmap's height as negative.
fn files_quicklook_bmp(coverage []u8, width int, height int) []u8 {
	row := (width * 3 + 3) & ~3
	mut bmp := []u8{len: 54 + row * height}
	bmp[0] = `B`
	bmp[1] = `M`
	files_quicklook_put_u32(mut bmp, 2, u32(bmp.len))
	files_quicklook_put_u32(mut bmp, 10, 54)
	files_quicklook_put_u32(mut bmp, 14, 40)
	files_quicklook_put_u32(mut bmp, 18, u32(width))
	files_quicklook_put_u32(mut bmp, 22, u32(height))
	bmp[26] = 1
	bmp[28] = 24
	for y in 0 .. height {
		for x in 0 .. width {
			value := 255 - int(coverage[y * width + x]) * 235 / 255
			at := 54 + (height - 1 - y) * row + x * 3
			bmp[at] = u8(value)
			bmp[at + 1] = u8(value)
			bmp[at + 2] = u8(value)
		}
	}
	return bmp
}

// files_quicklook_font_work draws a font file's sample, as Font Book and
// Quick Look do, into a BMP in the worker's directory. It runs only in the
// preview worker.
fn files_quicklook_font_work(path string, directory string) FilesPreviewWork {
	data := os.read_bytes(path) or { return FilesPreviewWork{error: 'Cannot read the font.'} }
	defer { unsafe { data.free() } }
	if data.len < 12 || data.len > int(files_quicklook_max_source) {
		return FilesPreviewWork{error: 'Not a font file.'}
	}
	offset := C.stbtt_GetFontOffsetForIndex(data.data, 0)
	if offset < 0 || offset >= data.len {
		return FilesPreviewWork{error: 'Not a font file.'}
	}
	mut info := C.stbtt_fontinfo{}
	if C.stbtt_InitFont(&info, data.data, offset) == 0 {
		return FilesPreviewWork{error: 'Not a font file.'}
	}
	// The first script the font has letters for.
	mut choice := 0
	for index, candidate in files_quicklook_font_samples {
		first := candidate[0].runes()[0]
		if C.stbtt_FindGlyphIndex(&info, int(first)) != 0 {
			choice = index
			break
		}
	}
	sample := files_quicklook_font_samples[choice]
	pixel_height := f32(60)
	scale := C.stbtt_ScaleForPixelHeight(&info, pixel_height)
	mut ascent := i32(0)
	mut descent := i32(0)
	mut gap := i32(0)
	C.stbtt_GetFontVMetrics(&info, &ascent, &descent, &gap)
	line := int(f32(ascent - descent + gap) * scale) + 6
	margin := 28
	width := 760
	height := margin * 2 + line * sample.len
	mut coverage := []u8{len: width * height}
	defer { unsafe { coverage.free() } }
	mut glyph := []u8{len: 256 * 256}
	defer { unsafe { glyph.free() } }
	for row, text in sample {
		baseline := margin + row * line + int(f32(ascent) * scale)
		mut pen := f32(margin)
		runes := text.runes()
		for index, code in runes {
			mut advance := i32(0)
			mut bearing := i32(0)
			C.stbtt_GetCodepointHMetrics(&info, int(code), &advance, &bearing)
			mut x0 := i32(0)
			mut y0 := i32(0)
			mut x1 := i32(0)
			mut y1 := i32(0)
			C.stbtt_GetCodepointBitmapBox(&info, int(code), scale, scale, &x0, &y0, &x1, &y1)
			glyph_width := int(x1 - x0)
			glyph_height := int(y1 - y0)
			if glyph_width > 0 && glyph_height > 0 && glyph_width <= 256 && glyph_height <= 256 {
				for k in 0 .. glyph_width * glyph_height { glyph[k] = 0 }
				C.stbtt_MakeCodepointBitmap(&info, glyph.data, glyph_width, glyph_height, glyph_width,
					scale, scale, int(code))
				left := int(pen) + int(x0)
				top := baseline + int(y0)
				for gy in 0 .. glyph_height {
					for gx in 0 .. glyph_width {
						x := left + gx
						y := top + gy
						if x < 0 || y < 0 || x >= width || y >= height { continue }
						value := glyph[gy * glyph_width + gx]
						if value > coverage[y * width + x] {
							coverage[y * width + x] = value
						}
					}
				}
			}
			pen += f32(advance) * scale
			if index + 1 < runes.len {
				pen += f32(C.stbtt_GetCodepointKernAdvance(&info, int(code), int(runes[index + 1]))) * scale
			}
		}
		unsafe { runes.free() }
	}
	bmp := files_quicklook_bmp(coverage, width, height)
	defer { unsafe { bmp.free() } }
	target := os.join_path(directory, 'sample.bmp')
	os.write_file_array(target, bmp) or {
		unsafe { target.free() }
		return FilesPreviewWork{error: 'Cannot draw the font.'}
	}
	name := files_quicklook_font_name(&info)
	return FilesPreviewWork{
		result:  workflowcore.Preview{
			image:    target
			provider: 'Font'
		}
		caption: name
	}
}

// ── Folders and other files ──

// files_quicklook_item_count counts a folder's entries.
fn files_quicklook_item_count(path string) int {
	names := os.ls(path) or { return 0 }
	count := names.len
	// []string.free releases the names as well.
	unsafe { names.free() }
	return count
}

// files_quicklook_media_caption is the line under a sound's waveform or a
// video's first frame: its artist and title when tagged, length and format.
fn files_quicklook_media_caption(info workflowcore.MediaInfo, video bool) string {
	if info.duration <= 0 && info.codec == '' {
		return ''
	}
	mut parts := []string{cap: 7}
	defer { unsafe { parts.free() } }
	if info.artist.len > 0 && info.title.len > 0 {
		parts << '${info.artist} – ${info.title}'
	} else if info.title.len > 0 {
		parts << info.title.clone()
	}
	if info.duration > 0 {
		parts << files_quicklook_duration(int(info.duration))
	}
	if video && info.width > 0 && info.height > 0 {
		parts << '${info.width} × ${info.height}'
	}
	if info.codec.len > 0 {
		parts << info.codec.to_upper()
	}
	if !video {
		if info.sample_rate > 0 {
			parts << files_quicklook_rate(info.sample_rate)
		}
		if info.channels == 1 {
			parts << tr('files.quicklook.mono').clone()
		} else if info.channels == 2 {
			parts << tr('files.quicklook.stereo').clone()
		} else if info.channels > 2 {
			parts << '${info.channels} ch'
		}
		if info.bit_rate >= 1000 {
			parts << '${info.bit_rate / 1000} kbps'
		}
	}
	return parts.join(' · ')
}
