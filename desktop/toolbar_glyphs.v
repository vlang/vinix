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
	// Part of a circle round (x0, y0) of radius r, w wide: from x1 degrees
	// (counterclockwise from three o'clock) through y1 degrees more.
	arc
	// A filled rounded rectangle from (x0, y0) to (x1, y1), corner radius r.
	box
	// A filled slice of the disc round (x0, y0) of radius r: from x1 degrees
	// through y1 degrees more, turning as an arc does.
	sector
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
	// The square a button gives the icon beside its label is the glyph's own.
	if w == h && w <= 20 {
		return w
	}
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
			.arc {
				toolbar_arc_distance(x, y, stroke) - stroke.w / 2
			}
			.box {
				toolbar_round_box_distance(x, y, stroke.x0, stroke.y0, stroke.x1, stroke.y1,
					stroke.r)
			}
			.sector {
				toolbar_sector_distance(x, y, stroke)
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

// toolbar_arc_distance is the distance from (x, y) to an arc's centre line:
// to the circle where the point's angle falls inside the arc, otherwise to
// the nearer end.
fn toolbar_arc_distance(x f64, y f64, arc ToolbarStroke) f64 {
	dx := x - arc.x0
	dy := y - arc.y0
	radius := math.sqrt(dx * dx + dy * dy)
	// Glyph y grows downwards; angles turn counterclockwise as drawn.
	mut angle := math.atan2(-dy, dx) * 180 / math.pi - arc.x1
	for angle < 0 {
		angle += 360
	}
	for angle >= 360 {
		angle -= 360
	}
	if angle <= arc.y1 {
		return math.abs(radius - arc.r)
	}
	start := arc.x1 * math.pi / 180
	end := (arc.x1 + arc.y1) * math.pi / 180
	sx := arc.x0 + arc.r * math.cos(start) - x
	sy := arc.y0 - arc.r * math.sin(start) - y
	ex := arc.x0 + arc.r * math.cos(end) - x
	ey := arc.y0 - arc.r * math.sin(end) - y
	return math.min(math.sqrt(sx * sx + sy * sy), math.sqrt(ex * ex + ey * ey))
}

// toolbar_sector_distance is the signed distance to a filled slice of a disc:
// the disc's edge or the nearer of the two radii that bound it.
fn toolbar_sector_distance(x f64, y f64, sector ToolbarStroke) f64 {
	dx := x - sector.x0
	// Angles turn counterclockwise as drawn, with y growing downwards.
	dy := sector.y0 - y
	disc := math.sqrt(dx * dx + dy * dy) - sector.r
	start := sector.x1 * math.pi / 180
	end := (sector.x1 + sector.y1) * math.pi / 180
	// Each radius bounds a half-plane: past the start, and short of the end.
	after_start := dx * math.sin(start) - dy * math.cos(start)
	before_end := dy * math.cos(end) - dx * math.sin(end)
	wedge := if sector.y1 <= 180 {
		math.max(after_start, before_end)
	} else {
		math.min(after_start, before_end)
	}
	return math.max(disc, wedge)
}

// Shorthands for the glyphs below, all on the 16-unit grid.
fn glyph_line(x0 f64, y0 f64, x1 f64, y1 f64) ToolbarStroke {
	return ToolbarStroke{
		kind: .segment
		x0:   x0
		y0:   y0
		x1:   x1
		y1:   y1
	}
}

fn glyph_arc(cx f64, cy f64, r f64, start f64, sweep f64) ToolbarStroke {
	return ToolbarStroke{
		kind: .arc
		x0:   cx
		y0:   cy
		r:    r
		x1:   start
		y1:   sweep
	}
}

fn glyph_ring(cx f64, cy f64, r f64) ToolbarStroke {
	return ToolbarStroke{
		kind: .ring
		x0:   cx
		y0:   cy
		r:    r
		w:    1.4
	}
}

fn glyph_dot(cx f64, cy f64, r f64) ToolbarStroke {
	return ToolbarStroke{
		kind: .disc
		x0:   cx
		y0:   cy
		r:    r
	}
}

// glyph_stroke is a line w units wide.
fn glyph_stroke(x0 f64, y0 f64, x1 f64, y1 f64, w f64) ToolbarStroke {
	return ToolbarStroke{
		kind: .segment
		x0:   x0
		y0:   y0
		x1:   x1
		y1:   y1
		w:    w
	}
}

// glyph_bend is an arc w units wide.
fn glyph_bend(cx f64, cy f64, r f64, start f64, sweep f64, w f64) ToolbarStroke {
	return ToolbarStroke{
		kind: .arc
		x0:   cx
		y0:   cy
		r:    r
		x1:   start
		y1:   sweep
		w:    w
	}
}

fn glyph_hoop(cx f64, cy f64, r f64, w f64) ToolbarStroke {
	return ToolbarStroke{
		kind: .ring
		x0:   cx
		y0:   cy
		r:    r
		w:    w
	}
}

fn glyph_box(x0 f64, y0 f64, x1 f64, y1 f64, r f64) ToolbarStroke {
	return ToolbarStroke{
		kind: .box
		x0:   x0
		y0:   y0
		x1:   x1
		y1:   y1
		r:    r
	}
}

fn glyph_sector(cx f64, cy f64, r f64, start f64, sweep f64) ToolbarStroke {
	return ToolbarStroke{
		kind: .sector
		x0:   cx
		y0:   cy
		r:    r
		x1:   start
		y1:   sweep
	}
}

fn glyph_frame(x0 f64, y0 f64, x1 f64, y1 f64, r f64) ToolbarStroke {
	return ToolbarStroke{
		kind: .frame
		x0:   x0
		y0:   y0
		x1:   x1
		y1:   y1
		r:    r
	}
}

// The controls' glyphs (controls.v) and the Start menu's.
const toolbar_glyph_plus = [glyph_line(8, 3.25, 8, 12.75), glyph_line(3.25, 8, 12.75, 8)]
const toolbar_glyph_minus = [glyph_line(3.25, 8, 12.75, 8)]
const toolbar_glyph_close = [glyph_line(4, 4, 12, 12), glyph_line(12, 4, 4, 12)]
const toolbar_glyph_search = [glyph_ring(6.75, 6.75, 4.5), glyph_line(10.1, 10.1, 13.25, 13.25)]
const toolbar_glyph_chevron_up = [glyph_line(3.25, 10.25, 8, 5.5), glyph_line(8, 5.5, 12.75, 10.25)]
const toolbar_glyph_chevron_down = [glyph_line(3.25, 5.75, 8, 10.5), glyph_line(8, 10.5, 12.75, 5.75)]
const toolbar_glyph_refresh = [glyph_arc(8, 8.25, 5, 100, 290), glyph_line(7.1, 3.3, 9.4, 1.6),
	glyph_line(7.1, 3.3, 9.3, 5.2)]
const toolbar_glyph_undo = [glyph_arc(9, 9.75, 4.25, 0, 180), glyph_line(13.25, 9.75, 13.25, 12.5),
	glyph_line(4.75, 9.75, 2.5, 7.5), glyph_line(4.75, 9.75, 7, 7.5)]
const toolbar_glyph_redo = [glyph_arc(7, 9.75, 4.25, 0, 180), glyph_line(2.75, 9.75, 2.75, 12.5),
	glyph_line(11.25, 9.75, 9, 7.5), glyph_line(11.25, 9.75, 13.5, 7.5)]
const toolbar_glyph_power = [glyph_arc(8, 8.75, 5.25, 125, 290), glyph_line(8, 2.25, 8, 7.5)]
const toolbar_glyph_restart = [glyph_arc(8, 8.5, 5.25, 115, 300), glyph_line(5.8, 3.75, 8.4, 2.2),
	glyph_line(5.8, 3.75, 7.3, 6.2)]
const toolbar_glyph_folder = [glyph_frame(1.75, 4.75, 14.25, 13.25, 1.5), glyph_line(1.75, 5.5,
	1.75, 3.25), glyph_line(1.75, 2.75, 6, 2.75), glyph_line(6, 2.75, 7.5, 4.75)]
const toolbar_glyph_document = [glyph_frame(3.25, 1.75, 12.75, 14.25, 1.75), glyph_line(5.75, 6,
	10.25, 6), glyph_line(5.75, 8.75, 10.25, 8.75), glyph_line(5.75, 11.5, 8.5, 11.5)]
const toolbar_glyph_clock = [glyph_ring(8, 8, 6.25), glyph_line(8, 8, 8, 4.5), glyph_line(8, 8,
	10.5, 9.75)]
const toolbar_glyph_monitor = [glyph_frame(1.75, 2.75, 14.25, 11.25, 1.5), glyph_line(8, 11.25,
	8, 13.5), glyph_line(5, 13.75, 11, 13.75)]
const toolbar_glyph_terminal = [glyph_frame(1.75, 2.75, 14.25, 13.25, 2), glyph_line(4.75, 6,
	7, 8), glyph_line(7, 8, 4.75, 10), glyph_line(8.75, 10.25, 11.25, 10.25)]
const toolbar_glyph_activity = [glyph_line(1.75, 8.5, 4.75, 8.5), glyph_line(4.75, 8.5, 6.5, 3.75),
	glyph_line(6.5, 3.75, 9.25, 12.5), glyph_line(9.25, 12.5, 11, 8.5), glyph_line(11, 8.5, 14.25,
		8.5)]
const toolbar_glyph_help = [glyph_ring(8, 8, 6.5), glyph_arc(8, 6.5, 2, 330, 210), glyph_line(9.75,
	7.5, 8, 8.75), glyph_line(8, 8.75, 8, 9.5), glyph_dot(8, 11.6, 0.95)]
const toolbar_glyph_play = [glyph_line(5.25, 3.5, 5.25, 12.5), glyph_line(5.25, 3.5, 12.5, 8),
	glyph_line(12.5, 8, 5.25, 12.5)]
const toolbar_glyph_pause = [glyph_line(5.75, 3.75, 5.75, 12.25), glyph_line(10.25, 3.75, 10.25,
	12.25)]
const toolbar_glyph_trash = [glyph_line(2.75, 4.25, 13.25, 4.25), glyph_line(6.25, 4, 6.75, 2.25),
	glyph_line(6.75, 2.25, 9.25, 2.25), glyph_line(9.25, 2.25, 9.75, 4), glyph_frame(4.25, 4.25,
		11.75, 14, 1.5), glyph_line(6.75, 7, 6.75, 11.25), glyph_line(9.25, 7, 9.25, 11.25)]
const toolbar_glyph_stop = [ToolbarStroke{
	kind: .frame
	x0:   4
	y0:   4
	x1:   12
	y1:   12
	r:    1.5
	w:    1.6
}]

// draw_named_toolbar_glyph draws builtin:toolbar_<name> and reports whether
// the name is one of these glyphs.
fn (mut c Canvas) draw_named_toolbar_glyph(name string, x int, y int, w int, h int, color u32) bool {
	strokes := match name {
		'toolbar_back' { toolbar_glyph_back }
		'toolbar_forward' { toolbar_glyph_forward }
		'toolbar_up' { toolbar_glyph_up }
		'toolbar_list' { toolbar_glyph_list }
		'toolbar_columns' { toolbar_glyph_columns }
		'toolbar_panes' { toolbar_glyph_panes }
		'toolbar_gear' { toolbar_glyph_gear }
		'toolbar_info' { toolbar_glyph_info }
		'toolbar_plus' { toolbar_glyph_plus }
		'toolbar_minus' { toolbar_glyph_minus }
		'toolbar_close' { toolbar_glyph_close }
		'toolbar_search' { toolbar_glyph_search }
		'toolbar_chevron_up' { toolbar_glyph_chevron_up }
		'toolbar_chevron_down' { toolbar_glyph_chevron_down }
		'toolbar_refresh' { toolbar_glyph_refresh }
		'toolbar_undo' { toolbar_glyph_undo }
		'toolbar_redo' { toolbar_glyph_redo }
		'toolbar_power' { toolbar_glyph_power }
		'toolbar_restart' { toolbar_glyph_restart }
		'toolbar_folder' { toolbar_glyph_folder }
		'toolbar_document' { toolbar_glyph_document }
		'toolbar_clock' { toolbar_glyph_clock }
		'toolbar_monitor' { toolbar_glyph_monitor }
		'toolbar_terminal' { toolbar_glyph_terminal }
		'toolbar_activity' { toolbar_glyph_activity }
		'toolbar_help' { toolbar_glyph_help }
		'toolbar_play' { toolbar_glyph_play }
		'toolbar_pause' { toolbar_glyph_pause }
		'toolbar_trash' { toolbar_glyph_trash }
		'toolbar_stop' { toolbar_glyph_stop }
		'toolbar_moon' { toolbar_glyph_moon }
		else { return false }
	}
	c.draw_toolbar_glyph(strokes, x, y, w, h, color)
	return true
}

// Sleep: a crescent, the inner edge an arc of a second circle.
const toolbar_glyph_moon = [glyph_arc(8, 8, 5.75, 50, 260), glyph_arc(11.2, 5.2, 4.1, 150, 205)]
