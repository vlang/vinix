// SPDX-License-Identifier: GPL-2.0-or-later
// The Vinix applications' icons share one style: a rounded tile in a two-tone
// gradient of the application's colour, carrying a white symbol drawn on the
// 16-unit grid of the toolbar glyphs (toolbar_glyphs.v). They are drawn
// rather than stored, so every size, from a menu entry to the switcher's
// tile, is rendered for its backing pixels, then kept with the bundled
// artwork's sizes (app_icon.v). Their image paths are app:<name>.
module main

import math

// AppTileLayer is part of a tile's symbol: white, or cut back out of what the
// layers before it drew, so the tile shows through for detail.
struct AppTileLayer {
	strokes []ToolbarStroke
	cut     bool
}

struct AppTile {
	// The gradient, from the tile's top to its bottom.
	top    u32
	bottom u32
	layers []AppTileLayer
}

fn app_tile_paint(strokes []ToolbarStroke) AppTileLayer {
	return AppTileLayer{
		strokes: strokes
	}
}

fn app_tile_cut(strokes []ToolbarStroke) AppTileLayer {
	return AppTileLayer{
		strokes: strokes
		cut:     true
	}
}

// Files: a folder, its front flap set off from the tab behind it.
const app_tile_files = AppTile{
	top:    0x5bb1ff
	bottom: 0x1c6bea
	layers: [
		app_tile_paint([glyph_box(1.5, 2.5, 7.5, 6.5, 1.25), glyph_box(1.5, 4.25, 14.5, 13.5, 1.75)]),
		app_tile_cut([glyph_stroke(1.5, 6.6, 14.5, 6.6, 0.9)]),
	]
}

// Terminal: a prompt and a cursor.
const app_tile_terminal = AppTile{
	top:    0x4c535f
	bottom: 0x16191f
	layers: [
		app_tile_paint([glyph_stroke(3.5, 4.25, 7.5, 8, 1.75), glyph_stroke(7.5, 8, 3.5, 11.75,
			1.75), glyph_stroke(9, 11.75, 12.75, 11.75, 1.75)]),
	]
}

const app_tile_settings = AppTile{
	top:    0xb3b8c1
	bottom: 0x6c717a
	layers: [
		app_tile_paint([
			ToolbarStroke{
				kind: .gear
				x0:   8
				y0:   8
				r:    5.1
				x1:   8
				y1:   7.3
				w:    2.6
			},
		]),
	]
}

// Activity Monitor: a pulse.
const app_tile_activity = AppTile{
	top:    0x8fe36e
	bottom: 0x2b9f3a
	layers: [
		app_tile_paint([glyph_stroke(1.25, 8.75, 4.25, 8.75, 1.6), glyph_stroke(4.25, 8.75,
			6.25, 3.5, 1.6), glyph_stroke(6.25, 3.5, 9.5, 13, 1.6), glyph_stroke(9.5, 13,
			11.25, 8.75, 1.6), glyph_stroke(11.25, 8.75, 14.75, 8.75, 1.6)]),
	]
}

// Calculator: plus, minus, times and equals.
const app_tile_calculator = AppTile{
	top:    0xffc857
	bottom: 0xf2930f
	layers: [
		app_tile_paint([glyph_line(2.75, 4.75, 6.75, 4.75), glyph_line(4.75, 2.75, 4.75, 6.75),
			glyph_line(9.25, 4.75, 13.25, 4.75), glyph_line(3.35, 9.85, 6.15, 12.65),
			glyph_line(6.15, 9.85, 3.35, 12.65), glyph_line(9.25, 10.25, 13.25, 10.25),
			glyph_line(9.25, 12.25, 13.25, 12.25)]),
	]
}

// Text Editor: a page of text with a pencil across its corner.
const app_tile_editor = AppTile{
	top:    0x9c8dff
	bottom: 0x5b3ee0
	layers: [
		app_tile_paint([glyph_box(2, 1.5, 11.75, 14.5, 1.6)]),
		app_tile_cut([glyph_stroke(4.25, 4.75, 9.5, 4.75, 1.15),
			glyph_stroke(4.25, 7.5, 9.5, 7.5, 1.15), glyph_stroke(4.25, 10.25, 7, 10.25, 1.15),
			glyph_stroke(8.75, 13.75, 14.25, 8.25, 4.1)]),
		app_tile_paint([glyph_stroke(8.75, 13.75, 14.25, 8.25, 2.3)]),
		app_tile_cut([glyph_stroke(9.35, 11.65, 10.85, 13.15, 0.7)]),
	]
}

// Calendar: a page on two rings, the header and the days set into it.
const app_tile_calendar = AppTile{
	top:    0xff7f72
	bottom: 0xe2362f
	layers: [
		app_tile_paint([glyph_box(2, 3, 14, 14.25, 2)]),
		app_tile_cut([glyph_stroke(2, 6.5, 14, 6.5, 0.9), glyph_dot(5, 9.25, 0.95),
			glyph_dot(8, 9.25, 0.95), glyph_dot(11, 9.25, 0.95), glyph_dot(5, 11.85, 0.95),
			glyph_dot(8, 11.85, 0.95), glyph_stroke(5.25, 1, 5.25, 4.25, 2.7),
			glyph_stroke(10.75, 1, 10.75, 4.25, 2.7)]),
		app_tile_paint([glyph_stroke(5.25, 1.25, 5.25, 4, 1.35), glyph_stroke(10.75, 1.25,
			10.75, 4, 1.35)]),
	]
}

// The taskbar's Calendar shows the date on the tile itself (render.v).
const app_tile_calendar_face = AppTile{
	top:    0xff7f72
	bottom: 0xe2362f
}

// Clock: a face, its hands set into it.
const app_tile_clock = AppTile{
	top:    0x56627d
	bottom: 0x1d2435
	layers: [
		app_tile_paint([glyph_dot(8, 8, 6.5)]),
		app_tile_cut([glyph_stroke(8, 8, 8, 3.9, 1.4), glyph_stroke(8, 8, 11, 9.75, 1.4)]),
	]
}

// Capture: a crop's corners round a shutter.
const app_tile_capture = AppTile{
	top:    0xf58ee0
	bottom: 0xc23aaf
	layers: [
		app_tile_paint([glyph_stroke(2, 5.5, 2, 2, 1.6), glyph_stroke(2, 2, 5.5, 2, 1.6),
			glyph_stroke(10.5, 2, 14, 2, 1.6), glyph_stroke(14, 2, 14, 5.5, 1.6),
			glyph_stroke(2, 10.5, 2, 14, 1.6), glyph_stroke(2, 14, 5.5, 14, 1.6),
			glyph_stroke(10.5, 14, 14, 14, 1.6), glyph_stroke(14, 14, 14, 10.5, 1.6),
			glyph_dot(8, 8, 2.75)]),
	]
}

// Disk Usage: a pie with one slice drawn out.
const app_tile_disk_usage = AppTile{
	top:    0x6ad8f2
	bottom: 0x148bc9
	layers: [
		app_tile_paint([glyph_sector(7.5, 8.5, 6.1, 90, 270), glyph_sector(8.6, 7.4, 6.1,
			0, 90)]),
	]
}

// Preview: a photograph, its hills and sun set into it.
const app_tile_preview = AppTile{
	top:    0x74e3e3
	bottom: 0x139fb5
	layers: [
		app_tile_paint([glyph_box(1.5, 2.75, 14.5, 13.25, 1.75)]),
		app_tile_cut([glyph_stroke(3.75, 11, 6.5, 7.25, 1.6), glyph_stroke(6.5, 7.25, 9, 10.25,
			1.6), glyph_stroke(9, 10.25, 10.6, 8.5, 1.6), glyph_stroke(10.6, 8.5, 12.5, 11,
			1.6), glyph_dot(10.6, 5.5, 1.35)]),
	]
}

// Console: rows of a log.
const app_tile_console = AppTile{
	top:    0x6c7a93
	bottom: 0x343f56
	layers: [
		app_tile_paint([glyph_dot(3, 4.25, 1.2), glyph_line(6, 4.25, 13.5, 4.25), glyph_dot(3, 8, 1.2),
			glyph_line(6, 8, 11.25, 8), glyph_dot(3, 11.75, 1.2), glyph_line(6, 11.75, 12.5, 11.75)]),
	]
}

// System Information: a chip, an i set into it.
const app_tile_system_information = AppTile{
	top:    0x9eaabd
	bottom: 0x58657b
	layers: [
		app_tile_paint([glyph_box(3.75, 3.75, 12.25, 12.25, 1.6), glyph_stroke(6, 1.5, 6, 4, 1.25),
			glyph_stroke(10, 1.5, 10, 4, 1.25), glyph_stroke(6, 12, 6, 14.5, 1.25),
			glyph_stroke(10, 12, 10, 14.5, 1.25), glyph_stroke(1.5, 6, 4, 6, 1.25),
			glyph_stroke(1.5, 10, 4, 10, 1.25), glyph_stroke(12, 6, 14.5, 6, 1.25),
			glyph_stroke(12, 10, 14.5, 10, 1.25)]),
		app_tile_cut([glyph_dot(8, 5.9, 1.05), glyph_stroke(8, 7.9, 8, 10.4, 1.55)]),
	]
}

// Archive Utility: a box with a lid and a handle.
const app_tile_archive = AppTile{
	top:    0xdcaa76
	bottom: 0xa2622c
	layers: [
		app_tile_paint([glyph_box(1.5, 2.25, 14.5, 5.75, 1.2), glyph_box(2.5, 4.75, 13.5, 14,
			1.4)]),
		app_tile_cut([glyph_stroke(1.5, 5.65, 14.5, 5.65, 0.9), glyph_box(6, 7.6, 10, 9.3,
			0.85)]),
	]
}

// Disk Utility: a drive, its slot and light set into it.
const app_tile_disk_utility = AppTile{
	top:    0x86abcf
	bottom: 0x3d6386
	layers: [
		app_tile_paint([glyph_box(1.5, 4.5, 14.5, 11.5, 2)]),
		app_tile_cut([glyph_stroke(3.75, 8, 9, 8, 1.15), glyph_dot(11.75, 8, 0.95)]),
	]
}

// Backup: hands turning back round a clock.
const app_tile_backup = AppTile{
	top:    0x6de6b8
	bottom: 0x13a174
	layers: [
		app_tile_paint([glyph_bend(8, 8.25, 5.5, 100, 290, 1.6), glyph_stroke(7.05, 2.85,
			9.6, 1.1, 1.6), glyph_stroke(7.05, 2.85, 9.5, 4.85, 1.6), glyph_stroke(8, 8.25,
			8, 5.6, 1.5), glyph_stroke(8, 8.25, 10, 9.5, 1.5)]),
	]
}

// Notes: a pad, its binding and lines set into it.
const app_tile_notes = AppTile{
	top:    0xffdd6b
	bottom: 0xeaa90f
	layers: [
		app_tile_paint([glyph_box(2.75, 1.75, 13.25, 14.25, 1.6)]),
		app_tile_cut([glyph_stroke(2.75, 4.6, 13.25, 4.6, 0.9), glyph_stroke(5, 7.4, 11, 7.4,
			1.15), glyph_stroke(5, 9.9, 11, 9.9, 1.15), glyph_stroke(5, 12.4, 8.75, 12.4,
			1.15)]),
	]
}

// Reminders: a list, one done and two to do.
const app_tile_reminders = AppTile{
	top:    0xffae69
	bottom: 0xf26522
	layers: [
		app_tile_paint([glyph_stroke(2.25, 4.25, 3.6, 5.6, 1.5), glyph_stroke(3.6, 5.6, 6, 2.9,
			1.5), glyph_line(8, 4.25, 14, 4.25), glyph_hoop(4, 8.25, 1.6, 1.3),
			glyph_line(8, 8.25, 14, 8.25), glyph_hoop(4, 12.25, 1.6, 1.3),
			glyph_line(8, 12.25, 12.5, 12.25)]),
	]
}

// Grapher: a wave across two axes.
const app_tile_grapher = AppTile{
	top:    0xcf8dff
	bottom: 0x8a3dd9
	layers: [
		app_tile_paint([glyph_stroke(2.5, 1.75, 2.5, 13.75, 1.3), glyph_stroke(2.5, 13.75,
			14.5, 13.75, 1.3), glyph_bend(6.75, 8.25, 2.6, 0, 180, 1.6), glyph_bend(11.95,
			8.25, 2.6, 180, 180, 1.6)]),
	]
}

// Color Meter: an eyedropper.
const app_tile_color_meter = AppTile{
	top:    0xff8ca9
	bottom: 0xe33d66
	layers: [
		app_tile_paint([glyph_stroke(3.25, 12.75, 9, 7, 2.1), glyph_stroke(2.4, 13.6, 3.25,
			12.75, 1.1), glyph_stroke(7.9, 5.4, 10.6, 8.1, 1.8), glyph_dot(11.25, 4.75, 2.5)]),
	]
}

// Dictionary: a book, its spine and an A set into it.
const app_tile_dictionary = AppTile{
	top:    0xd9726b
	bottom: 0x9b2e2b
	layers: [
		app_tile_paint([glyph_box(2.75, 1.75, 13.75, 14.25, 1.4)]),
		app_tile_cut([glyph_stroke(5.25, 1.75, 5.25, 14.25, 0.9), glyph_stroke(7.25, 11.25,
			9.5, 4.75, 1.3), glyph_stroke(9.5, 4.75, 11.75, 11.25, 1.3), glyph_stroke(8.15,
			9.05, 10.85, 9.05, 1.2)]),
	]
}

// Software: a download into a tray.
const app_tile_software = AppTile{
	top:    0x7e8eff
	bottom: 0x3a47dd
	layers: [
		app_tile_paint([glyph_stroke(8, 1.75, 8, 9.5, 1.6), glyph_stroke(4.75, 6.5, 8, 9.75,
			1.6), glyph_stroke(8, 9.75, 11.25, 6.5, 1.6), glyph_stroke(2, 10.25, 2, 13.75,
			1.6), glyph_stroke(2, 13.75, 14, 13.75, 1.6), glyph_stroke(14, 13.75, 14, 10.25,
			1.6)]),
	]
}

// app_tile is the tile an image path names, or none for any other image.
fn app_tile(path string) ?AppTile {
	return match path {
		'app:files' { app_tile_files }
		'app:terminal' { app_tile_terminal }
		'app:settings' { app_tile_settings }
		'app:activity' { app_tile_activity }
		'app:calculator' { app_tile_calculator }
		'app:editor' { app_tile_editor }
		'app:calendar' { app_tile_calendar }
		'app:calendar_face' { app_tile_calendar_face }
		'app:clock' { app_tile_clock }
		'app:capture' { app_tile_capture }
		'app:disk_usage' { app_tile_disk_usage }
		'app:preview' { app_tile_preview }
		'app:console' { app_tile_console }
		'app:system_information' { app_tile_system_information }
		'app:archive' { app_tile_archive }
		'app:disk_utility' { app_tile_disk_utility }
		'app:backup' { app_tile_backup }
		'app:notes' { app_tile_notes }
		'app:reminders' { app_tile_reminders }
		'app:grapher' { app_tile_grapher }
		'app:color_meter' { app_tile_color_meter }
		'app:dictionary' { app_tile_dictionary }
		'app:software' { app_tile_software }
		else { none }
	}
}

fn app_tile_path(path string) bool {
	if path.starts_with('app:') {
		if _ := app_tile(path) {
			return true
		}
	}
	return false
}

// AppTileFrame is where a tile lies in an image of side pixels: the tile
// leaves room round it for its shadow, more below it than above.
struct AppTileFrame {
	x      f64
	y      f64
	side   f64
	radius f64
}

fn app_tile_frame(left f64, top f64, side f64) AppTileFrame {
	margin := side * 0.06
	tile := side - 2 * margin
	return AppTileFrame{
		x:      left + margin
		y:      top + margin * 0.6
		side:   tile
		radius: tile * 0.225
	}
}

fn app_tile_clamp(value f64) f64 {
	return if value < 0 {
		0.0
	} else if value > 1 {
		1.0
	} else {
		value
	}
}

// app_tile_symbol is how much of the symbol covers a point of its grid.
// grow widens every edge, in pixels, so thin strokes survive small sizes.
fn app_tile_symbol(layers []AppTileLayer, x f64, y f64, unit f64, grow f64) f64 {
	mut cover := 0.0
	for layer in layers {
		edge := toolbar_glyph_distance(layer.strokes, x, y) * unit - grow
		amount := app_tile_clamp(0.5 - edge)
		cover = if layer.cut { cover * (1 - amount) } else { cover + amount * (1 - cover) }
	}
	return cover
}

fn app_tile_mix(from u32, to u32, amount f64) u32 {
	mut out := u32(0)
	for shift in [u32(16), 8, 0]! {
		a := f64((from >> shift) & 0xff)
		b := f64((to >> shift) & 0xff)
		out |= u32(math.round(a + (b - a) * amount)) << shift
	}
	return out
}

// render_app_tile draws a tile into a width x height image of backing
// pixels, 0xAARRGGBB, centred where the image is not square.
fn render_app_tile(tile AppTile, width int, height int) AppIcon {
	mut pixels := []u32{len: width * height}
	side := f64(if width < height { width } else { height })
	frame := app_tile_frame((f64(width) - side) / 2, (f64(height) - side) / 2, side)
	right := frame.x + frame.side
	bottom := frame.y + frame.side
	drop := side * 0.03
	blur := side * 0.06
	// The symbol's grid spans most of the tile.
	span := frame.side * 0.64
	unit := span / toolbar_glyph_units
	grid_x := frame.x + (frame.side - span) / 2
	grid_y := frame.y + (frame.side - span) / 2
	// A 1.5-unit stroke stays at least a pixel wide in a menu's small icon.
	stroke := 1.5 * unit
	grow := if stroke < 1.2 { (1.2 - stroke) / 2 } else { 0.0 }
	for py in 0 .. height {
		y := f64(py) + 0.5
		for px in 0 .. width {
			x := f64(px) + 0.5
			edge := toolbar_round_box_distance(x, y, frame.x, frame.y, right, bottom, frame.radius)
			cover := app_tile_clamp(0.5 - edge)
			// A soft shadow under the tile.
			below := toolbar_round_box_distance(x, y - drop, frame.x, frame.y, right, bottom,
				frame.radius)
			fade := app_tile_clamp(1 - below / blur)
			shadow := 0.3 * fade * fade
			if cover <= 0 && shadow <= 0 {
				continue
			}
			mut colour := u32(0)
			if cover > 0 {
				colour = app_tile_mix(tile.top, tile.bottom, app_tile_clamp((y - frame.y) / frame.side))
				// The rim: a shade darker at the very edge, lighter just inside
				// the top, so a tile holds its shape on a pale menu or a dark
				// wallpaper alike.
				if edge > -1.25 {
					colour = app_tile_mix(colour, tile.bottom, 0.45)
				} else if edge > -2.5 && y < frame.y + frame.side * 0.3 {
					colour = app_tile_mix(colour, 0xffffff, 0.18)
				}
				if tile.layers.len > 0 {
					gx := (x - grid_x) / unit
					gy := (y - grid_y) / unit
					if gx > -3 && gx < 19 && gy > -3 && gy < 19 {
						// A faint shadow lifts the symbol off the tile.
						under := app_tile_symbol(tile.layers, gx, gy - 0.45, unit, grow + 0.3)
						colour = app_tile_mix(colour, 0x000000, 0.16 * under)
						symbol := app_tile_symbol(tile.layers, gx, gy, unit, grow)
						colour = app_tile_mix(colour, 0xffffff, symbol)
					}
				}
			}
			// The tile over its shadow, kept unpremultiplied as AppIcon is.
			alpha := cover + shadow * (1 - cover)
			if alpha <= 0 {
				continue
			}
			shade := app_tile_mix(0x000000, colour, cover / alpha)
			pixels[py * width + px] = u32(math.round(alpha * 255)) << 24 | shade
		}
	}
	return AppIcon{
		width:  width
		height: height
		pixels: pixels
	}
}
