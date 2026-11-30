// SPDX-License-Identifier: GPL-2.0-or-later
module main

import ui2

fn (mut c Canvas) draw_terminal_label(face &FontFace, el &ui2.Element, x int, y int, w int, h int) {
	if !c.clip_touches(x, y, w, h) {
		return
	}
	style := el.text_style
	if style.background_color & terminal_opaque_background != 0 {
		c.fill_rect(x, y, w, h, style.background_color & 0xffffff)
	}
	if el.text.len == 0 {
		return
	}
	baseline := (y + (h - face.line_height) / 2) * c.scale
	pixels := face.coverage()
	mut pen := x
	mut offset := 0
	for _ in 0 .. w / terminal_column_width {
		if offset >= el.text.len {
			break
		}
		code, size := next_rune(el.text, offset)
		offset += size
		if c.draw_terminal_graphic(code, pen, y, style.color) {
			pen += terminal_column_width
			continue
		}
		// The atlas already carries the visually equivalent micro sign.
		glyph := face.glyph_for(if code == 0x03bc { u32(0x00b5) } else { code })
		if glyph.width > 0 && glyph.height > 0 {
			gx := pen * c.scale + glyph.bearing_x
			gy := baseline + glyph.bearing_y
			c.blit_glyph(pixels, glyph, gx, gy, style.color)
			if style.bold {
				c.blit_glyph(pixels, glyph, gx + 1, gy, style.color)
			}
		}
		advance := glyph.advance / c.scale
		pen += if advance > terminal_column_width { advance } else { terminal_column_width }
	}
	if style.underline {
		c.fill_rect(x, y + h - 2, w, 1, style.color)
	}
	if style.strikethrough {
		c.fill_rect(x, y + h / 2, w, 1, style.color)
	}
}

// Draw terminal graphics on the cell edges so adjacent glyphs connect at
// both desktop scales. The font atlas handles ordinary text.
fn (mut c Canvas) draw_terminal_graphic(code u32, x int, y int, color u32) bool {
	match code {
		0x2800...0x28ff {
			dots := code - 0x2800
			// Unicode numbers the first three dots in each column first.
			for bit, position in [0, 2, 4, 1, 3, 5, 6, 7]! {
				if dots & (u32(1) << bit) != 0 {
					c.fill_rect(x + 1 + (position % 2) * 4, y + 1 + (position / 2) * 4, 2, 2, color)
				}
			}
		}
		0x2580 { c.fill_rect(x, y, 8, 8, color) }
		0x2581...0x2588 {
			h := int(code - 0x2580) * 2
			c.fill_rect(x, y + 16 - h, 8, h, color)
		}
		0x2589...0x258f { c.fill_rect(x, y, int(0x2590 - code), 16, color) }
		0x2590 { c.fill_rect(x + 4, y, 4, 16, color) }
		0x2591...0x2593 {
			opacity := [u32(64), 128, 192]![code - 0x2591]
			c.blend_rect(x, y, 8, 16, color, opacity)
		}
		0x2594 { c.fill_rect(x, y, 8, 2, color) }
		0x2595 { c.fill_rect(x + 7, y, 1, 16, color) }
		0x2596...0x259f {
			quadrants := [4, 8, 1, 13, 9, 7, 11, 2, 6, 14]![code - 0x2596]
			for quadrant in 0 .. 4 {
				if quadrants & (1 << quadrant) != 0 {
					c.fill_rect(x + quadrant % 2 * 4, y + quadrant / 2 * 8, 4, 8, color)
				}
			}
		}
		0x25a0 { c.fill_rect(x + 1, y + 5, 6, 6, color) }
		0x25b2, 0x25bc {
			for step in 0 .. 3 {
				dy := if code == 0x25b2 { step } else { 2 - step }
				c.fill_rect(x + 3 - step, y + 5 + dy * 2, 2 + step * 2, 2, color)
			}
		}
		0x25cb {
			c.fill_rect(x + 3, y + 5, 2, 1, color)
			c.fill_rect(x + 2, y + 6, 1, 4, color)
			c.fill_rect(x + 5, y + 6, 1, 4, color)
			c.fill_rect(x + 3, y + 10, 2, 1, color)
		}
		0x2190...0x2193, 0x21b5 { c.draw_terminal_arrow(code, x, y, color) }
		0x2070, 0x2074...0x2079 { c.draw_terminal_superscript(code - 0x2070, x, y, color) }
		else { return c.draw_terminal_box(code, x, y, color) }
	}
	return true
}

fn (mut c Canvas) draw_terminal_box(code u32, x int, y int, color u32) bool {
	// Bit order is left, right, up, down.
	connections := match code {
		0x2500, 0x2550 { 3 }
		0x2502, 0x2551 { 12 }
		0x250c, 0x2554, 0x256d { 10 }
		0x2510, 0x2557, 0x256e { 9 }
		0x2514, 0x255a, 0x2570 { 6 }
		0x2518, 0x255d, 0x256f { 5 }
		0x251c, 0x2560 { 14 }
		0x2524, 0x2563 { 13 }
		0x252c, 0x2566 { 11 }
		0x2534, 0x2569 { 7 }
		0x253c, 0x256c { 15 }
		0x254e {
			c.fill_rect(x + 4, y + 2, 1, 5, color)
			c.fill_rect(x + 4, y + 9, 1, 5, color)
			return true
		}
		else { return false }
	}
	if code >= 0x2550 && code <= 0x256c {
		c.draw_terminal_double_box(connections, x, y, color)
	} else if code >= 0x256d && code <= 0x2570 {
		dx := if connections & 1 != 0 { -1 } else { 1 }
		dy := if connections & 4 != 0 { -1 } else { 1 }
		for step in 0 .. 3 {
			c.fill_rect(x + 4 + step * dx, y + 8 + (2 - step) * dy, 1, 1, color)
		}
		c.draw_terminal_box_strokes(connections & 3, x, y, 4 + 2 * dx, 8, color)
		c.draw_terminal_box_strokes(connections & 12, x, y, 4, 8 + 2 * dy, color)
	} else {
		c.draw_terminal_box_strokes(connections, x, y, 4, 8, color)
	}
	return true
}

fn (mut c Canvas) draw_terminal_double_box(connections int, x int, y int, color u32) {
	horizontal := connections & 3
	vertical := connections & 12
	for offset in [-1, 1]! {
		if horizontal == 3 && vertical in [4, 8]! {
			// Join the stem to the nearer line of the crossbar.
			nearest := if vertical == 4 { 7 } else { 9 }
			c.draw_terminal_box_strokes(horizontal, x, y, 4, 8 + offset, color)
			c.draw_terminal_box_strokes(vertical, x, y, 4 + offset, nearest, color)
		} else if vertical == 12 && horizontal in [1, 2]! {
			nearest := if horizontal == 1 { 3 } else { 5 }
			c.draw_terminal_box_strokes(horizontal, x, y, nearest, 8 + offset, color)
			c.draw_terminal_box_strokes(vertical, x, y, 4 + offset, 8, color)
		} else {
			dy := if connections == 9 || connections == 6 { -offset } else { offset }
			c.draw_terminal_box_strokes(connections, x, y, 4 + offset, 8 + dy, color)
		}
	}
}

fn (mut c Canvas) draw_terminal_box_strokes(connections int, x int, y int, cx int, cy int, color u32) {
	if connections & 1 != 0 { c.fill_rect(x, y + cy, cx + 1, 1, color) }
	if connections & 2 != 0 { c.fill_rect(x + cx, y + cy, 8 - cx, 1, color) }
	if connections & 4 != 0 { c.fill_rect(x + cx, y, 1, cy + 1, color) }
	if connections & 8 != 0 { c.fill_rect(x + cx, y + cy, 1, 16 - cy, color) }
}

fn (mut c Canvas) draw_terminal_arrow(code u32, x int, y int, color u32) {
	if code == 0x2190 || code == 0x2192 || code == 0x21b5 {
		left := code != 0x2192
		for step in 0 .. 3 {
			px := if left { x + 1 + step } else { x + 6 - step }
			c.fill_rect(px, y + 8 - step, 1, 1, color)
			c.fill_rect(px, y + 8 + step, 1, 1, color)
		}
		c.fill_rect(x + 1, y + 8, 6, 1, color)
		if code == 0x21b5 { c.fill_rect(x + 6, y + 4, 1, 4, color) }
	} else {
		up := code == 0x2191
		for step in 0 .. 3 {
			py := if up { y + 4 + step } else { y + 11 - step }
			c.fill_rect(x + 4 - step, py, 1, 1, color)
			c.fill_rect(x + 4 + step, py, 1, 1, color)
		}
		c.fill_rect(x + 4, y + 4, 1, 8, color)
	}
}

fn (mut c Canvas) draw_terminal_superscript(digit u32, x int, y int, color u32) {
	rows := [0o75557, 0, 0, 0, 0o55711, 0o74717, 0o74757, 0o71124, 0o75757, 0o75717]![digit]
	for row in 0 .. 5 {
		for column in 0 .. 3 {
			if rows & (1 << ((4 - row) * 3 + 2 - column)) != 0 {
				c.fill_rect(x + 2 + column, y + 2 + row, 1, 1, color)
			}
		}
	}
}
