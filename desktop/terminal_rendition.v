// SPDX-License-Identifier: GPL-2.0-or-later
module main

import ui2

const terminal_font_family = 'terminal'
// TextStyle uses zero for a transparent background. Keep RGB black distinct.
const terminal_opaque_background = u32(0x1000000)

struct TerminalCellStyle {
mut:
	foreground    u32 = terminal_text
	background    u32 = terminal_bg
	bold          bool
	underline     bool
	strikethrough bool
}

struct TerminalRendition {
mut:
	style   TerminalCellStyle
	dim     bool
	reverse bool
}

struct TerminalCell {
	ch    rune = ` `
	style TerminalCellStyle
}

fn (cell TerminalCell) is_plain_space() bool {
	return cell.ch == ` ` && cell.style.background == terminal_bg && !cell.style.underline
		&& !cell.style.strikethrough
}

fn (rendition TerminalRendition) display_style() TerminalCellStyle {
	mut style := rendition.style
	if rendition.reverse {
		style.foreground, style.background = style.background, style.foreground
	}
	if rendition.dim {
		style.foreground = ((style.foreground & 0xfefefe) >> 1) + ((style.background & 0xfefefe) >> 1)
	}
	return style
}

fn (rendition TerminalRendition) blank_cell() TerminalCell {
	return TerminalCell{ style: TerminalCellStyle{ background: rendition.display_style().background } }
}

fn terminal_palette(index int) u32 {
	if index < 16 {
		return [u32(0x000000), 0xcd0000, 0x00cd00, 0xcdcd00, 0x5c5cff, 0xcd00cd, 0x00cdcd, 0xe5e5e5,
			0x7f7f7f, 0xff0000, 0x00ff00, 0xffff00, 0x8080ff, 0xff00ff, 0x00ffff, 0xffffff]![index]
	}
	if index < 232 {
		levels := [u32(0), 95, 135, 175, 215, 255]!
		color := index - 16
		return levels[color / 36] << 16 | levels[(color / 6) % 6] << 8 | levels[color % 6]
	}
	return u32(8 + (index - 232) * 10) * 0x010101
}

fn (a &TerminalApp) sgr_subparam(index int) bool {
	return a.csi_colons & (u16(1) << index) != 0
}

fn (a &TerminalApp) sgr_subparam_end(start int) int {
	mut end := start + 1
	for end < a.csi_count && a.sgr_subparam(end) {
		end++
	}
	return end
}

// Consume the color and its arguments as a unit. A truncated or invalid
// color must not turn its remaining components into unrelated SGR commands.
fn (a &TerminalApp) sgr_color(start int, end int, subparams bool) ?u32 {
	count := end - start
	if count == 2 && a.csi_params[start] == 5 && a.csi_params[start + 1] <= 255 {
		return terminal_palette(a.csi_params[start + 1])
	}
	if (count == 4 || (count == 5 && subparams && a.csi_params[start + 1] == 0))
		&& a.csi_params[start] == 2 {
		red := a.csi_params[end - 3]
		green := a.csi_params[end - 2]
		blue := a.csi_params[end - 1]
		if red <= 255 && green <= 255 && blue <= 255 {
			return u32(red << 16 | green << 8 | blue)
		}
	}
	return none
}

fn (mut a TerminalApp) apply_sgr() {
	mut index := 0
	for index < a.csi_count {
		param := a.csi_params[index]
		mut end := a.sgr_subparam_end(index)
		if param == 38 || param == 48 || param == 58 {
			start := index + 1
			subparams := end > start
			if !subparams && start < a.csi_count {
				count := match a.csi_params[start] {
					2 { 4 }
					5 { 2 }
					else { 1 }
				}
				end = terminal_clamp(start + count, start, a.csi_count)
			}
			if color := a.sgr_color(start, end, subparams) {
				if param == 38 {
					a.rendition.style.foreground = color
				} else if param == 48 {
					a.rendition.style.background = color
				}
			}
		} else if end == index + 1 {
			match param {
				0 { a.rendition = TerminalRendition{} }
				1 { a.rendition.style.bold = true }
				2 { a.rendition.dim = true }
				4 { a.rendition.style.underline = true }
				7 { a.rendition.reverse = true }
				9 { a.rendition.style.strikethrough = true }
				22 {
					a.rendition.style.bold = false
					a.rendition.dim = false
				}
				24 { a.rendition.style.underline = false }
				27 { a.rendition.reverse = false }
				29 { a.rendition.style.strikethrough = false }
				30...37 { a.rendition.style.foreground = terminal_palette(param - 30) }
				39 { a.rendition.style.foreground = terminal_text }
				40...47 { a.rendition.style.background = terminal_palette(param - 40) }
				49 { a.rendition.style.background = terminal_bg }
				90...97 { a.rendition.style.foreground = terminal_palette(param - 90 + 8) }
				100...107 { a.rendition.style.background = terminal_palette(param - 100 + 8) }
				else {}
			}
		}
		index = end
	}
}

struct TerminalRun {
	column     int
	width      int
	start_byte int
	end_byte   int
	style      TerminalCellStyle
}

struct TerminalRenderedRow {
mut:
	text string
	runs []TerminalRun
}

fn (mut row TerminalRenderedRow) update_runs(cells []TerminalCell, start int, end int, cursor int) {
	unsafe { row.runs.flags |= .noslices }
	row.runs.clear()
	mut index := start
	mut byte_offset := 0
	for index < end {
		style := cells[index].style
		from := index
		from_byte := byte_offset
		for index < end && cells[index].style == style {
			byte_offset += if index == cursor { 1 } else { terminal_utf8_len(cells[index].ch) }
			index++
		}
		row.runs << TerminalRun{
			column:     from - start
			width:      index - from
			start_byte: from_byte
			end_byte:   byte_offset
			style:      style
		}
	}
}

fn terminal_run_label(text string, column int, width int, y int, style TerminalCellStyle, background bool) ui2.Element {
	return ui2.label('', text, ui2.rect(f64(terminal_padding + column * terminal_column_width),
		f64(y), f64(width * terminal_column_width), terminal_row_height), ui2.TextStyle{
		color:            style.foreground
		background_color: if background && style.background != terminal_bg {
			style.background | terminal_opaque_background
		} else {
			0
		}
		font_family:      terminal_font_family
		size:             13
		bold:             style.bold
		underline:        style.underline
		strikethrough:    style.strikethrough
	})
}

fn (row &TerminalRenderedRow) build_backgrounds(mut children []ui2.Element, y int) {
	for run in row.runs {
		if run.style.background != terminal_bg {
			children << terminal_run_label('', run.column, run.width, y, run.style, true)
		}
	}
}

fn (row &TerminalRenderedRow) build_text(mut children []ui2.Element, y int, background bool) {
	for run in row.runs {
		// The cached row owns the UTF-8. The frame borrows each complete span.
		text := unsafe { tos(row.text.str + run.start_byte, run.end_byte - run.start_byte) }
		children << terminal_run_label(text, run.column, run.width, y, run.style, background)
	}
}
