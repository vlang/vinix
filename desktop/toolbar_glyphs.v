// SPDX-License-Identifier: GPL-2.0-or-later
module main

import math

// Toolbar glyphs are line icons drawn on a 16-unit grid. Like the Downloads
// mark, every backing pixel takes its coverage from its distance to the
// nearest stroke, so diagonals, round ends and circles stay smooth at 100%
// and at 200%. Straight strokes 1.5 units wide are centred a quarter unit off
// the grid, so their edges land on whole pixels at 200%.

enum ToolbarStrokeKind {
	// A line from (x0, y0) to (x1, y1), w wide, with round ends.
	segment
	// A circle round (x0, y0) of radius r, w wide.
	ring
	// A filled disc round (x0, y0) of radius r.
	disc
	// A rounded rectangle's outline from (x0, y0) to (x1, y1), corner radius r,
	// w wide. The outline is centred on that rectangle.
	frame
	// A gear round (x0, y0): a body of radius r, x1 teeth reaching y1 out,
	// each w wide, and a hole in the middle.
	gear
}

struct ToolbarStroke {
	kind ToolbarStrokeKind
	x0   f64
	y0   f64
	x1   f64
	y1   f64
	r    f64
	w    f64 = 1.5
}

const toolbar_glyph_units = 16.0

const toolbar_glyph_back = [
	ToolbarStroke{
		kind: .segment
		x0:   10.25
		y0:   3.25
		x1:   5.5
		y1:   8.0
	},
	ToolbarStroke{
		kind: .segment
		x0:   5.5
		y0:   8.0
		x1:   10.25
		y1:   12.75
	},
]

const toolbar_glyph_forward = [
	ToolbarStroke{
		kind: .segment
		x0:   5.75
		y0:   3.25
		x1:   10.5
		y1:   8.0
	},
	ToolbarStroke{
		kind: .segment
		x0:   10.5
		y0:   8.0
		x1:   5.75
		y1:   12.75
	},
]

const toolbar_glyph_up = [
	ToolbarStroke{
		kind: .segment
		x0:   8.0
		y0:   3.5
		x1:   8.0
		y1:   13.0
	},
	ToolbarStroke{
		kind: .segment
		x0:   3.75
		y0:   7.75
		x1:   8.0
		y1:   3.5
	},
	ToolbarStroke{
		kind: .segment
		x0:   12.25
		y0:   7.75
		x1:   8.0
		y1:   3.5
	},
]

// Rows: a bullet and a name, three times.
const toolbar_glyph_list = [
	ToolbarStroke{
		kind: .disc
		x0:   2.75
		y0:   4.25
		r:    1.1
	},
	ToolbarStroke{
		kind: .segment
		x0:   6.0
		y0:   4.25
		x1:   13.75
		y1:   4.25
	},
	ToolbarStroke{
		kind: .disc
		x0:   2.75
		y0:   8.0
		r:    1.1
	},
	ToolbarStroke{
		kind: .segment
		x0:   6.0
		y0:   8.0
		x1:   13.75
		y1:   8.0
	},
	ToolbarStroke{
		kind: .disc
		x0:   2.75
		y0:   11.75
		r:    1.1
	},
	ToolbarStroke{
		kind: .segment
		x0:   6.0
		y0:   11.75
		x1:   13.75
		y1:   11.75
	},
]

// Miller columns: one pane cut into three.
const toolbar_glyph_columns = [
	ToolbarStroke{
		kind: .frame
		x0:   1.75
		y0:   2.75
		x1:   14.25
		y1:   13.25
		r:    2.0
	},
	ToolbarStroke{
		kind: .segment
		x0:   5.75
		y0:   2.75
		x1:   5.75
		y1:   13.25
	},
	ToolbarStroke{
		kind: .segment
		x0:   10.25
		y0:   2.75
		x1:   10.25
		y1:   13.25
	},
]

// The commander: two panes side by side, each with its own listing.
const toolbar_glyph_panes = [
	ToolbarStroke{
		kind: .frame
		x0:   1.75
		y0:   2.75
		x1:   7.25
		y1:   13.25
		r:    1.75
	},
	ToolbarStroke{
		kind: .frame
		x0:   8.75
		y0:   2.75
		x1:   14.25
		y1:   13.25
		r:    1.75
	},
	ToolbarStroke{
		kind: .segment
		x0:   3.75
		y0:   6.25
		x1:   5.25
		y1:   6.25
		w:    1.25
	},
	ToolbarStroke{
		kind: .segment
		x0:   3.75
		y0:   9.25
		x1:   5.25
		y1:   9.25
		w:    1.25
	},
	ToolbarStroke{
		kind: .segment
		x0:   10.75
		y0:   6.25
		x1:   12.25
		y1:   6.25
		w:    1.25
	},
	ToolbarStroke{
		kind: .segment
		x0:   10.75
		y0:   9.25
		x1:   12.25
		y1:   9.25
		w:    1.25
	},
]

const toolbar_glyph_gear = [
	ToolbarStroke{
		kind: .gear
		x0:   8.0
		y0:   8.0
		r:    4.9
		x1:   8
		y1:   7.0
		w:    2.5
	},
]

// About this item: an i in a circle.
const toolbar_glyph_info = [
	ToolbarStroke{
		kind: .ring
		x0:   8.0
		y0:   8.0
		r:    6.5
		w:    1.4
	},
	ToolbarStroke{
		kind: .disc
		x0:   8.0
		y0:   4.9
		r:    1.0
	},
	ToolbarStroke{
		kind: .segment
		x0:   8.0
		y0:   7.4
		x1:   8.0
		y1:   11.4
		w:    1.6
	},
]

// toolbar_glyph_side is the glyph's square: 16 pixels where the control has
// room for it and a margin, smaller in a smaller one.
fn toolbar_glyph_side(w int, h int) int {
	room := (if w < h { w } else { h }) - 4
	return if room < 16 { room } else { 16 }
}

// draw_toolbar_glyph centres the glyph in the control at (x, y, w, h).
fn (mut c Canvas) draw_toolbar_glyph(strokes []ToolbarStroke, x int, y int, w int, h int, color u32) {
	side := toolbar_glyph_side(w, h)
	if side <= 0 || c.scale <= 0 {
		return
	}
	unit := f64(side * c.scale) / toolbar_glyph_units
	left := (x + (w - side) / 2) * c.scale
	top := (y + (h - side) / 2) * c.scale
	extent := side * c.scale
	for py := top; py < top + extent; py++ {
		uy := (f64(py - top) + 0.5) / unit
		for px := left; px < left + extent; px++ {
			ux := (f64(px - left) + 0.5) / unit
			// The distance outside the glyph, in backing pixels; negative inside.
			edge := toolbar_glyph_distance(strokes, ux, uy) * unit
			if edge < 0.5 {
				coverage := if edge <= -0.5 { u32(255) } else { u32((0.5 - edge) * 255) }
				c.blend_physical_pixel(px, py, color, coverage)
			}
		}
	}
}

// toolbar_glyph_distance is the signed distance from (x, y) to the nearest
// stroke, in glyph units.
fn toolbar_glyph_distance(strokes []ToolbarStroke, x f64, y f64) f64 {
	mut nearest := toolbar_glyph_units
	for stroke in strokes {
		distance := match stroke.kind {
			.segment {
				distance_to_segment(x, y, stroke.x0, stroke.y0, stroke.x1, stroke.y1) - stroke.w / 2
			}
			.ring {
				math.abs(math.sqrt((x - stroke.x0) * (x - stroke.x0) + (y - stroke.y0) * (y - stroke.y0)) - stroke.r) - stroke.w / 2
			}
			.disc {
				math.sqrt((x - stroke.x0) * (x - stroke.x0) + (y - stroke.y0) * (y - stroke.y0)) - stroke.r
			}
			.frame {
				math.abs(toolbar_round_box_distance(x, y, stroke.x0, stroke.y0, stroke.x1,
					stroke.y1, stroke.r)) - stroke.w / 2
			}
			.gear {
				toolbar_gear_distance(x - stroke.x0, y - stroke.y0, stroke)
			}
		}
		if distance < nearest {
			nearest = distance
		}
	}
	return nearest
}

// toolbar_round_box_distance is the signed distance to a rounded rectangle's
// edge: negative inside it.
fn toolbar_round_box_distance(x f64, y f64, x0 f64, y0 f64, x1 f64, y1 f64, radius f64) f64 {
	half_w := (x1 - x0) / 2
	half_h := (y1 - y0) / 2
	qx := math.abs(x - (x0 + half_w)) - (half_w - radius)
	qy := math.abs(y - (y0 + half_h)) - (half_h - radius)
	outside_x := if qx > 0 { qx } else { 0.0 }
	outside_y := if qy > 0 { qy } else { 0.0 }
	inside := if qx > qy { qx } else { qy }
	return math.sqrt(outside_x * outside_x + outside_y * outside_y) +
		(if inside < 0 { inside } else { 0.0 }) - radius
}

// toolbar_gear_distance is the signed distance to a gear centred on the
// origin: its body, the nearest tooth, less the hole.
fn toolbar_gear_distance(x f64, y f64, gear ToolbarStroke) f64 {
	radius := math.sqrt(x * x + y * y)
	body := radius - gear.r
	// Turn the point onto the nearest tooth, which then points along +x.
	teeth := gear.x1
	step := 2 * math.pi / teeth
	angle := math.atan2(y, x)
	tooth_angle := math.round(angle / step) * step
	along := x * math.cos(tooth_angle) + y * math.sin(tooth_angle)
	across := -x * math.sin(tooth_angle) + y * math.cos(tooth_angle)
	tooth := toolbar_round_box_distance(along, across, gear.r - 1, -gear.w / 2, gear.y1,
		gear.w / 2, 0.6)
	solid := if tooth < body { tooth } else { body }
	hole := gear.r / 2.2 - radius
	return if hole > solid { hole } else { solid }
}
