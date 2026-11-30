// SPDX-License-Identifier: GPL-2.0-or-later
// genicons draws the icons of the Vinix applications that have no supplied
// artwork, and of Settings' categories, in the style of the supplied ones
// (desktop/assets/SOURCES.md), Terminal's dark window and Files' folder above
// all. Each is an object rather than a tile, lit from above, in the desktop's
// blue, white and steel with green, cyan and orange accents, and sits on a soft
// shadow. They are written as lossless 512 x 512 QOI images to desktop/assets,
// which every desktop build embeds (app_icon.v). A category's is 160 x 160:
// Settings only draws it at 20 pixels, which is a whole fraction of that on a
// 1x and a 2x display.
//
//   v run desktop/tools/genicons.v [--png DIR] [NAME...]
//
// --png also writes each icon as a PNG for review. Each line printed names an
// icon and the hash desktop/tools/tests/app_icon_test.v expects of it. Run it
// as above: an optimised build rounds a few pixels differently.
module main

import math
import os
import stbi

const size = 512
const names = ['settings', 'editor', 'calculator', 'preview', 'console', 'system_information',
	'archive', 'disk_utility', 'backup', 'notes', 'reminders', 'grapher', 'color_meter', 'dictionary',
	'software']

const tab_size = 160
const tabs = ['appearance', 'taskbar', 'date_time', 'language', 'theme', 'wallpaper', 'wifi', 'display',
	'battery', 'power', 'keyboard', 'pointer', 'about', 'sound', 'bluetooth', 'printers', 'users',
	'network', 'privacy', 'storage', 'updates', 'accessibility', 'clock', 'session', 'shortcuts',
	'gestures', 'graphics']
const tab_prefix = 'settings_'

// The supplied artwork's colours.
const blue = u32(0xff2f8bf7)
const blue_deep = u32(0xff1667d8)
const blue_light = u32(0xff62adff)
const navy = u32(0xff1a2335)
const paper = u32(0xffffffff)
const paper_shade = u32(0xffe6edf6)
const line = u32(0xffc9d4e3)
const green = u32(0xff3cc75b)
const green_deep = u32(0xff23a645)
const cyan = u32(0xff22c4e6)
const orange = u32(0xffff9a1f)
const orange_deep = u32(0xffff7a00)
const yellow = u32(0xffffd23f)
const yellow_deep = u32(0xfff5b50d)
const silver = u32(0xfff3f6fa)
const silver_deep = u32(0xffc3cedc)
const shadow = u32(0xff0a1a33)

struct Pt {
	x f64
	y f64
}

enum Kind {
	rrect
	circle
	capsule
	ring
	arc
	poly
}

// Shape is a signed-distance shape in canvas pixels: negative inside.
struct Shape {
	kind  Kind
	x0    f64
	y0    f64
	x1    f64
	y1    f64
	r     f64
	w     f64
	start f64
	sweep f64
	pts   []Pt
	// Grown by soft all round, which rounds a polygon's corners.
	soft f64
	// Turned by turn degrees clockwise about (px, py).
	turn f64
	px   f64
	py   f64
	// Only where it is also inside every clip shape, and outside every cut.
	clip []Shape
	cut  []Shape
}

fn rrect(x0 f64, y0 f64, x1 f64, y1 f64, r f64) Shape {
	return Shape{
		kind: .rrect
		x0:   x0
		y0:   y0
		x1:   x1
		y1:   y1
		r:    r
	}
}

fn circle(x f64, y f64, r f64) Shape {
	return Shape{
		kind: .circle
		x0:   x
		y0:   y
		r:    r
	}
}

fn capsule(x0 f64, y0 f64, x1 f64, y1 f64, w f64) Shape {
	return Shape{
		kind: .capsule
		x0:   x0
		y0:   y0
		x1:   x1
		y1:   y1
		w:    w
	}
}

fn ring(x f64, y f64, r f64, w f64) Shape {
	return Shape{
		kind: .ring
		x0:   x
		y0:   y
		r:    r
		w:    w
	}
}

// arc runs from start degrees, counterclockwise from three o'clock as drawn,
// through sweep degrees more.
fn arc(x f64, y f64, r f64, w f64, start f64, sweep f64) Shape {
	return Shape{
		kind:  .arc
		x0:    x
		y0:    y
		r:     r
		w:     w
		start: start
		sweep: sweep
	}
}

fn poly(pts []Pt) Shape {
	return Shape{
		kind: .poly
		pts:  pts
	}
}

fn (s Shape) turned(degrees f64, x f64, y f64) Shape {
	return Shape{
		...s
		turn: degrees
		px:   x
		py:   y
	}
}

fn (s Shape) softened(by f64) Shape {
	return Shape{
		...s
		soft: by
	}
}

// gear is a wheel of evenly spaced teeth, each narrowing from the root circle
// to the tip circle. base and top are the teeth's half widths in degrees.
fn gear(x f64, y f64, teeth int, root f64, tip f64, base f64, top f64) Shape {
	mut pts := []Pt{}
	step := 360.0 / teeth
	for i in 0 .. teeth {
		middle := i * step - 90
		for corner in [Pt{-base, root}, Pt{-top, tip}, Pt{top, tip}, Pt{base, root}]! {
			a := (middle + corner.x) * math.pi / 180
			pts << Pt{x + corner.y * math.cos(a), y + corner.y * math.sin(a)}
		}
		// The root circle up to the next tooth.
		for k in 1 .. 4 {
			a := (middle + base + (step - 2 * base) * k / 4) * math.pi / 180
			pts << Pt{x + root * math.cos(a), y + root * math.sin(a)}
		}
	}
	return poly(pts)
}

fn (s Shape) clipped(clip Shape) Shape {
	mut clips := s.clip.clone()
	clips << clip
	return Shape{
		...s
		clip: clips
	}
}

fn (s Shape) without(cut Shape) Shape {
	mut cuts := s.cut.clone()
	cuts << cut
	return Shape{
		...s
		cut: cuts
	}
}

fn segment_distance(x f64, y f64, x0 f64, y0 f64, x1 f64, y1 f64) f64 {
	dx := x1 - x0
	dy := y1 - y0
	length := dx * dx + dy * dy
	mut t := if length > 0 { ((x - x0) * dx + (y - y0) * dy) / length } else { 0.0 }
	t = math.max(0.0, math.min(1.0, t))
	ex := x - (x0 + t * dx)
	ey := y - (y0 + t * dy)
	return math.sqrt(ex * ex + ey * ey)
}

fn (s Shape) dist(px f64, py f64) f64 {
	mut x := px
	mut y := py
	if s.turn != 0 {
		a := -s.turn * math.pi / 180
		dx := px - s.px
		dy := py - s.py
		x = s.px + dx * math.cos(a) - dy * math.sin(a)
		y = s.py + dx * math.sin(a) + dy * math.cos(a)
	}
	mut d := match s.kind {
		.rrect {
			hw := (s.x1 - s.x0) / 2
			hh := (s.y1 - s.y0) / 2
			qx := math.abs(x - (s.x0 + hw)) - (hw - s.r)
			qy := math.abs(y - (s.y0 + hh)) - (hh - s.r)
			ox := math.max(qx, 0)
			oy := math.max(qy, 0)
			math.sqrt(ox * ox + oy * oy) + math.min(math.max(qx, qy), 0) - s.r
		}
		.circle {
			math.sqrt((x - s.x0) * (x - s.x0) + (y - s.y0) * (y - s.y0)) - s.r
		}
		.capsule {
			segment_distance(x, y, s.x0, s.y0, s.x1, s.y1) - s.w / 2
		}
		.ring {
			math.abs(math.sqrt((x - s.x0) * (x - s.x0) + (y - s.y0) * (y - s.y0)) - s.r) - s.w / 2
		}
		.arc {
			dx := x - s.x0
			dy := y - s.y0
			radius := math.sqrt(dx * dx + dy * dy)
			mut angle := math.atan2(-dy, dx) * 180 / math.pi - s.start
			for angle < 0 {
				angle += 360
			}
			for angle >= 360 {
				angle -= 360
			}
			if angle <= s.sweep {
				math.abs(radius - s.r) - s.w / 2
			} else {
				a0 := s.start * math.pi / 180
				a1 := (s.start + s.sweep) * math.pi / 180
				e0 := math.hypot(s.x0 + s.r * math.cos(a0) - x, s.y0 - s.r * math.sin(a0) - y)
				e1 := math.hypot(s.x0 + s.r * math.cos(a1) - x, s.y0 - s.r * math.sin(a1) - y)
				math.min(e0, e1) - s.w / 2
			}
		}
		.poly {
			polygon_distance(s.pts, x, y)
		}
	}
	d -= s.soft
	for c in s.clip {
		d = math.max(d, c.dist(px, py))
	}
	for c in s.cut {
		d = math.max(d, -c.dist(px, py))
	}
	return d
}

// polygon_distance is the signed distance to any simple polygon.
fn polygon_distance(pts []Pt, x f64, y f64) f64 {
	mut d := (x - pts[0].x) * (x - pts[0].x) + (y - pts[0].y) * (y - pts[0].y)
	mut sign := 1.0
	mut j := pts.len - 1
	for i in 0 .. pts.len {
		ex := pts[j].x - pts[i].x
		ey := pts[j].y - pts[i].y
		wx := x - pts[i].x
		wy := y - pts[i].y
		t := math.max(0.0, math.min(1.0, (wx * ex + wy * ey) / (ex * ex + ey * ey)))
		bx := wx - ex * t
		by := wy - ey * t
		d = math.min(d, bx * bx + by * by)
		a := y >= pts[i].y
		b := y < pts[j].y
		c := ex * wy > ey * wx
		if (a && b && c) || (!a && !b && !c) {
			sign = -sign
		}
		j = i
	}
	return sign * math.sqrt(d)
}

// Paint is a colour, or a linear gradient from a at (x0, y0) to b at
// (x1, y1). Colours are 0xAARRGGBB.
struct Paint {
	a  u32
	b  u32
	x0 f64
	y0 f64
	x1 f64
	y1 f64
}

fn solid(c u32) Paint {
	return Paint{
		a: c
		b: c
	}
}

// down runs from a at y0 to b at y1.
fn down(a u32, b u32, y0 f64, y1 f64) Paint {
	return Paint{
		a:  a
		b:  b
		y0: y0
		y1: y1
	}
}

fn channel(c u32, shift u32) f64 {
	return f64((c >> shift) & 0xff) / 255
}

fn (p Paint) at(x f64, y f64) (f64, f64, f64, f64) {
	if p.a == p.b {
		return channel(p.a, 16), channel(p.a, 8), channel(p.a, 0), channel(p.a, 24)
	}
	dx := p.x1 - p.x0
	dy := p.y1 - p.y0
	mut t := ((x - p.x0) * dx + (y - p.y0) * dy) / (dx * dx + dy * dy)
	t = math.max(0.0, math.min(1.0, t))
	return mix(channel(p.a, 16), channel(p.b, 16), t), mix(channel(p.a, 8), channel(p.b, 8), t), mix(channel(p.a,
		0), channel(p.b, 0), t), mix(channel(p.a, 24), channel(p.b, 24), t)
}

fn mix(a f64, b f64, t f64) f64 {
	return a + (b - a) * t
}

// Canvas holds premultiplied red, green, blue and alpha per pixel.
struct Canvas {
	// An icon is drawn on a 512-unit grid, enlarged by zoom about its middle
	// so that each object fills the image as much as the supplied ones do.
	zoom f64 = 1.0
	// The image is side x side pixels, and the grid is scaled to it.
	side int = size
mut:
	px []f64
}

fn new_canvas(zoom f64, side int) Canvas {
	return Canvas{
		zoom: zoom
		side: side
		px:   []f64{len: side * side * 4}
	}
}

// scale is how many pixels a grid unit is.
fn (c &Canvas) scale() f64 {
	return c.zoom * c.side / size
}

// grid is where a pixel's centre falls on the drawing grid.
fn (c &Canvas) grid(x int, y int) (f64, f64) {
	half := f64(c.side) / 2
	middle := f64(size) / 2
	scale := c.scale()
	return middle + (f64(x) + 0.5 - half) / scale, middle + (f64(y) + 0.5 - half) / scale
}

fn (mut c Canvas) blend(i int, r f64, g f64, b f64, a f64) {
	at := i * 4
	c.px[at] = r * a + c.px[at] * (1 - a)
	c.px[at + 1] = g * a + c.px[at + 1] * (1 - a)
	c.px[at + 2] = b * a + c.px[at + 2] * (1 - a)
	c.px[at + 3] = a + c.px[at + 3] * (1 - a)
}

fn (mut c Canvas) fill(s Shape, p Paint) {
	for y in 0 .. c.side {
		for x in 0 .. c.side {
			cx, cy := c.grid(x, y)
			cover := 0.5 - s.dist(cx, cy) * c.scale()
			if cover <= 0 {
				continue
			}
			r, g, b, a := p.at(cx, cy)
			c.blend(y * c.side + x, r, g, b, a * math.min(cover, 1.0))
		}
	}
}

// rim lights the inside edge of a shape, w pixels of a 512-pixel image deep.
fn (mut c Canvas) rim(s Shape, w f64, p Paint) {
	depth := w * c.side / size
	for y in 0 .. c.side {
		for x in 0 .. c.side {
			cx, cy := c.grid(x, y)
			d := s.dist(cx, cy) * c.scale()
			cover := math.min(0.5 - d, 1.0) * math.min(0.5 + d + depth, 1.0)
			if cover <= 0 || d > 0.5 {
				continue
			}
			r, g, b, a := p.at(cx, cy)
			c.blend(y * c.side + x, r, g, b, a * cover)
		}
	}
}

// drop casts a soft shadow of a shape, moved down by dy and spread by blur.
fn (mut c Canvas) drop(s Shape, dy f64, blur f64, alpha f64) {
	for y in 0 .. c.side {
		for x in 0 .. c.side {
			cx, cy := c.grid(x, y)
			d := s.dist(cx, cy - dy)
			t := math.max(0.0, math.min(1.0, (d + blur * 0.3) / blur))
			a := alpha * (1 - t * t * (3 - 2 * t))
			if a <= 0.002 {
				continue
			}
			c.blend(y * c.side + x, channel(shadow, 16), channel(shadow, 8), channel(shadow, 0),
				a)
		}
	}
}

// body draws a shape as the supplied artwork draws its objects: a shadow
// beneath, a fill lit from above, and a light rim inside its top edge.
fn (mut c Canvas) body(s Shape, p Paint, top f64, bottom f64) {
	c.drop(s, 9, 22, 0.34)
	c.fill(s, p)
	c.rim(s, 4, down(0x66ffffff, 0x00ffffff, top, top + (bottom - top) * 0.35))
}

fn draw_preview(mut c Canvas) {
	back := rrect(70, 92, 430, 372, 34).turned(-9, 256, 256)
	c.body(back, down(blue_light, blue_deep, 70, 400), 70, 400)
	card := rrect(62, 128, 450, 430, 34)
	c.body(card, down(paper, paper_shade, 128, 430), 128, 430)
	picture := rrect(92, 158, 420, 400, 18)
	c.fill(picture, down(0xff8ccbff, 0xffdff0ff, 158, 400))
	c.fill(circle(346, 226, 32), down(0xffffc061, orange_deep, 194, 258))
	c.fill(circle(176, 520, 210).clipped(picture), down(0xff76dc8b, green, 310, 400))
	c.fill(circle(388, 540, 200).clipped(picture), down(green, green_deep, 340, 400))
}

// Console: a slate panel and three lines of its log, flat.
fn draw_console(mut c Canvas) {
	c.fill(rrect(51, 85, 461, 427, 51), solid(0xff23394f))
	c.fill(rrect(119, 171, 392, 205, 0), solid(0xff8be0b1))
	c.fill(rrect(119, 239, 392, 273, 0), solid(0xff8be0b1))
	c.fill(rrect(119, 307, 256, 341, 0), solid(0xff8be0b1))
}

// Settings: a gear in Files' material, its bore open, a dish turned into it.
fn draw_settings(mut c Canvas) {
	bore := circle(256, 256, 70)
	wheel := gear(256, 256, 8, 160, 216, 15, 10).softened(9).without(bore)
	c.drop(wheel, 10, 24, 0.42)
	c.fill(wheel, down(0xffb9dcfc, 0xff3a7cc9, 30, 480))
	c.rim(wheel, 5, down(0xddffffff, 0x22ffffff, 30, 480))
	c.fill(circle(256, 256, 128).without(bore), down(0xff4f94dd, 0xffa5d0f8, 128, 384))
	c.fill(circle(256, 258, 120).without(bore), down(0xffa9d3fa, 0xff5a9be0, 136, 378))
	c.rim(wheel, 5, down(0x44ffffff, 0x22ffffff, 30, 480))
}

// Text Editor: a page with its corner turned down, and a pencil across it.
fn draw_editor(mut c Canvas) {
	page := poly([Pt{98, 50}, Pt{306, 50}, Pt{394, 138}, Pt{394, 462}, Pt{98, 462}]).softened(14)
	c.drop(page, 10, 24, 0.42)
	c.fill(page, down(paper, 0xffdfe8f3, 36, 476))
	// A slate edge, so the page holds its shape on a white menu.
	c.rim(page, 7, down(0x887f93ad, 0xcc7f93ad, 36, 476))
	fold := poly([Pt{306, 50}, Pt{306, 138}, Pt{394, 138}]).softened(14)
	c.drop(fold.clipped(page), 8, 18, 0.3)
	c.fill(fold.clipped(page), Paint{ a: 0xffc3d1e3, b: 0xfff4f8fd, x0: 306, y0: 138, x1: 354, y1: 90 })
	c.fill(capsule(140, 140, 252, 140, 24), solid(blue))
	ends := [352.0, 330, 352, 300, 236]!
	for i, end in ends {
		y := 204.0 + i * 50
		c.fill(capsule(138, y, end, y, 18), solid(0xffa9b8cc))
	}
	// The pencil, drawn lying along y = 320 and turned to lean across the page.
	lean := fn (s Shape) Shape {
		return s.turned(-48, 330, 320)
	}
	body := lean(rrect(214, 286, 458, 354, 2))
	tip := lean(poly([Pt{214, 286}, Pt{132, 320}, Pt{214, 354}]))
	end := lean(rrect(458, 286, 530, 354, 16))
	for part in [body, tip, end]! {
		c.drop(part, 12, 22, 0.38)
	}
	c.fill(tip, solid(0xfff3d3a4))
	c.fill(lean(poly([Pt{214, 286}, Pt{132, 320}, Pt{214, 309}])), solid(0xfffde8c8))
	c.fill(lean(poly([Pt{160, 308}, Pt{132, 320}, Pt{160, 332}])), solid(0xff2b3445))
	c.fill(body, solid(orange))
	c.fill(lean(rrect(214, 286, 458, 308, 0)), solid(0xffffbe5c))
	c.fill(lean(rrect(214, 333, 458, 354, 0)), solid(0xffe67a06))
	c.fill(end, solid(0xfff27d8a))
	c.fill(lean(rrect(486, 290, 526, 308, 8)), solid(0x77ffffff))
	c.fill(lean(rrect(448, 284, 486, 356, 3)), solid(0xffc9d3df))
	c.fill(lean(rrect(448, 284, 486, 306, 3)), solid(0xfff2f5f9))
	c.fill(lean(rrect(448, 334, 486, 356, 3)), solid(0xff97a5b8))
}

// seven draws a digit's lit segments, as a desk calculator shows it.
fn seven(mut c Canvas, digit int, x f64, y f64, w f64, h f64, t f64, p Paint) {
	lit := [0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f]!
	m := y + h / 2
	g := t * 0.72
	segments := [capsule(x + g, y, x + w - g, y, t), capsule(x + w, y + g, x + w, m - g, t),
		capsule(x + w, m + g, x + w, y + h - g, t), capsule(x + g, y + h, x + w - g, y + h, t),
		capsule(x, m + g, x, y + h - g, t), capsule(x, y + g, x, m - g, t),
		capsule(x + g, m, x + w - g, m, t)]!
	for i, segment in segments {
		if lit[digit] & (1 << i) != 0 {
			c.fill(segment, p)
		}
	}
}

// Calculator: a graphite desk calculator with a lit display.
fn draw_calculator(mut c Canvas) {
	body := rrect(88, 34, 424, 478, 46)
	c.drop(body, 10, 24, 0.45)
	c.fill(body, down(0xff75839a, 0xff2b3443, 34, 478))
	c.fill(rrect(94, 40, 418, 472, 40), down(0xff56627a, 0xff262e3c, 40, 472))
	c.rim(body, 4, down(0x99ffffff, 0x00ffffff, 34, 240))
	c.fill(rrect(116, 62, 396, 170, 18), solid(0xff161c27))
	screen := rrect(122, 68, 390, 164, 13)
	c.fill(screen, down(0xffc4ead9, 0xffe6fbf0, 68, 164))
	for i, digit in [1, 2, 8]! {
		seven(mut c, digit, 206 + i * 62, 85, 42, 62, 10, solid(0xff1d3a35))
	}
	for row in 0 .. 4 {
		for column in 0 .. 4 {
			x := 116.0 + column * 72
			y := 190.0 + row * 67
			cap := rrect(x, y, x + 64, y + 57, 13)
			c.fill(rrect(x, y + 5, x + 64, y + 62, 13), solid(0xff151b26))
			face := if column == 3 {
				down(0xffffb454, orange_deep, y, y + 57)
			} else if row == 0 {
				down(0xffb9c5d6, 0xff8d9cb2, y, y + 57)
			} else {
				down(paper, 0xffd0dae7, y, y + 57)
			}
			c.fill(cap, face)
			c.rim(cap, 3, down(0x99ffffff, 0x00ffffff, y, y + 30))
			if column == 3 {
				mx := x + 32
				my := y + 28
				white := solid(paper)
				match row {
					0 {
						c.fill(capsule(mx - 13, my, mx + 13, my, 7), white)
						c.fill(circle(mx, my - 12, 4.5), white)
						c.fill(circle(mx, my + 12, 4.5), white)
					}
					1 {
						c.fill(capsule(mx - 10, my - 10, mx + 10, my + 10, 7), white)
						c.fill(capsule(mx - 10, my + 10, mx + 10, my - 10, 7), white)
					}
					2 {
						c.fill(capsule(mx - 13, my, mx + 13, my, 7), white)
						c.fill(capsule(mx, my - 13, mx, my + 13, 7), white)
					}
					else {
						c.fill(capsule(mx - 13, my - 7, mx + 13, my - 7, 7), white)
						c.fill(capsule(mx - 13, my + 7, mx + 13, my + 7, 7), white)
					}
				}
			}
		}
	}
}

fn draw_system_information(mut c Canvas) {
	for i in 0 .. 4 {
		at := 176.0 + i * 53.3
		for pin in [capsule(at, 70, at, 130, 22), capsule(at, 382, at, 442, 22),
			capsule(70, at, 130, at, 22), capsule(382, at, 442, at, 22)]! {
			c.fill(pin, down(silver, silver_deep, 70, 442))
		}
	}
	chip := rrect(112, 112, 400, 400, 46)
	c.body(chip, down(blue_light, blue_deep, 112, 400), 112, 400)
	c.fill(rrect(136, 136, 376, 376, 32), down(blue, blue_deep, 136, 376))
	c.fill(circle(256, 256, 84), down(paper, paper_shade, 172, 340))
	c.fill(circle(256, 214, 15), solid(blue_deep))
	c.fill(capsule(256, 250, 256, 304, 28), solid(blue_deep))
}

fn draw_archive(mut c Canvas) {
	box := rrect(78, 168, 434, 444, 34)
	c.body(box, down(blue_light, blue_deep, 168, 444), 168, 444)
	lid := rrect(58, 98, 454, 198, 30)
	c.body(lid, down(0xff4f9dff, blue, 98, 198), 98, 198)
	// A zipper down the front, its teeth alternating, and its pull.
	c.fill(rrect(232, 198, 280, 400, 10), solid(0xff1b5fc4))
	for i in 0 .. 8 {
		y := 212.0 + i * 22
		x := if i % 2 == 0 { 236.0 } else { 256.0 }
		c.fill(rrect(x, y, x + 20, y + 14, 4), down(silver, silver_deep, y, y + 14))
	}
	c.body(rrect(226, 376, 286, 430, 16), down(paper, paper_shade, 376, 430), 376, 430)
	c.fill(rrect(246, 392, 266, 414, 8), solid(blue_deep))
}

fn draw_disk_utility(mut c Canvas) {
	drive := rrect(56, 150, 456, 346, 46)
	c.body(drive, down(silver, silver_deep, 150, 346), 150, 346)
	c.fill(rrect(56, 292, 456, 346, 46).clipped(drive), down(0xffb4c1d3, 0xffa3b2c7, 292, 346))
	c.fill(capsule(110, 232, 290, 232, 20), solid(0xff8392a8))
	c.fill(circle(396, 232, 14), solid(green))
	// A badge: the repair the utility does.
	badge := circle(372, 362, 78)
	c.drop(badge, 8, 18, 0.35)
	c.fill(badge, solid(paper))
	c.fill(circle(372, 362, 66), down(blue_light, blue_deep, 296, 428))
	c.fill(capsule(372, 326, 372, 398, 30), solid(paper))
	c.fill(capsule(336, 362, 408, 362, 30), solid(paper))
}

fn draw_backup(mut c Canvas) {
	// A green arrow turning back round a clock.
	sweep := arc(256, 256, 196, 44, 118, 292)
	c.drop(sweep, 8, 20, 0.3)
	c.fill(sweep, down(0xff5bd677, green_deep, 60, 452))
	start := 118 * math.pi / 180
	tip := Pt{256 + 196 * math.cos(start), 256 - 196 * math.sin(start)}
	head := poly([Pt{tip.x - 58, tip.y - 18}, Pt{tip.x + 30, tip.y - 52}, Pt{tip.x + 18, tip.y + 48}])
	c.fill(head, down(0xff5bd677, green, tip.y - 52, tip.y + 48))
	face := circle(256, 256, 140)
	c.body(face, down(paper, paper_shade, 116, 396), 116, 396)
	c.fill(ring(256, 256, 132, 18), down(blue_light, blue_deep, 116, 396))
	for hour in 0 .. 12 {
		a := hour * math.pi / 6
		c.fill(capsule(256 + 96 * math.cos(a), 256 + 96 * math.sin(a), 256 + 108 * math.cos(a),
			256 + 108 * math.sin(a), 8), solid(0xff9aa8bc))
	}
	c.fill(capsule(256, 256, 256, 168, 18), solid(navy))
	c.fill(capsule(256, 256, 318, 296, 18), solid(navy))
	c.fill(circle(256, 256, 15), solid(blue_deep))
}

// A pad of paper: two sheets showing beneath the top one.
fn sheets(mut c Canvas, x0 f64, y0 f64, x1 f64, y1 f64) Shape {
	for i, shade in [u32(0xffc5d1e1), 0xffdbe3ee]! {
		lift := f64(2 - i) * 12
		c.body(rrect(x0 + 6, y0 + lift, x1 - 6, y1 + lift, 30), solid(shade), y0, y1)
	}
	page := rrect(x0, y0, x1, y1, 30)
	c.body(page, down(paper, 0xfff1f5fa, y0, y1), y0, y1)
	return page
}

fn draw_notes(mut c Canvas) {
	page := sheets(mut c, 84, 70, 428, 420)
	c.fill(rrect(84, 70, 428, 160, 30).clipped(page), down(yellow, yellow_deep, 70, 160))
	c.fill(capsule(84, 160, 428, 160, 4).clipped(page), solid(0xffe0a400))
	for i in 0 .. 4 {
		y := 216.0 + i * 54
		end := if i == 3 { 286.0 } else { 382 }
		c.fill(capsule(130, y, end, y, 16), solid(line))
	}
}

fn draw_reminders(mut c Canvas) {
	card := rrect(70, 70, 442, 442, 58)
	c.body(card, down(paper, paper_shade, 70, 442), 70, 442)
	marks := [blue, orange, green]!
	for row in 0 .. 3 {
		y := 168.0 + row * 88
		if row == 0 {
			c.fill(circle(150, y, 32), down(blue_light, blue_deep, y - 32, y + 32))
			c.fill(capsule(134, y + 2, 146, y + 14, 10), solid(paper))
			c.fill(capsule(146, y + 14, 168, y - 12, 10), solid(paper))
		} else {
			c.fill(ring(150, y, 27, 10), solid(marks[row]))
		}
		end := [360.0, 382, 320]!
		c.fill(capsule(214, y, end[row], y, 24), solid(if row == 0 { 0xffdde5ef } else { line }))
	}
}

fn draw_grapher(mut c Canvas) {
	card := rrect(56, 78, 456, 434, 44)
	c.body(card, down(paper, paper_shade, 78, 434), 78, 434)
	inside := rrect(80, 102, 432, 410, 26)
	for i in 1 .. 8 {
		x := 80.0 + i * 44
		y := 102.0 + i * 38.5
		c.fill(capsule(x, 102, x, 410, 3).clipped(inside), solid(0xffe0ebf8))
		c.fill(capsule(80, y, 432, y, 3).clipped(inside), solid(0xffe0ebf8))
	}
	c.fill(capsule(128, 126, 128, 386, 10), solid(blue))
	c.fill(capsule(110, 300, 410, 300, 10), solid(blue))
	c.fill(capsule(150, 372, 398, 150, 14), solid(green))
	c.fill(arc(198, 300, 62, 16, 0, 180), solid(orange))
	c.fill(arc(322, 300, 62, 16, 180, 180), solid(orange))
}

fn draw_color_meter(mut c Canvas) {
	card := rrect(56, 128, 384, 452, 44)
	c.body(card, down(paper, paper_shade, 128, 452), 128, 452)
	swatches := [blue, green, orange, cyan]!
	for i in 0 .. 4 {
		x := 88.0 + (i % 2) * 140
		y := 160.0 + (i / 2) * 140
		c.fill(rrect(x, y, x + 124, y + 124, 22), solid(swatches[i]))
	}
	// An eyedropper drawing the orange sample.
	dropper := [capsule(262, 250, 392, 120, 46), circle(424, 88, 50), capsule(364, 116, 424, 176, 30)]!
	for part in dropper {
		c.drop(part, 10, 18, 0.3)
	}
	c.fill(capsule(262, 250, 392, 120, 46), down(0xffe9f4ff, 0xffbfdcf7, 120, 250))
	c.fill(capsule(282, 230, 360, 152, 24), down(0xffffb24a, orange_deep, 152, 230))
	c.fill(capsule(220, 292, 262, 250, 18), solid(0xff3b4558))
	c.fill(capsule(364, 116, 424, 176, 30), down(silver, silver_deep, 116, 176))
	c.fill(circle(424, 88, 50), down(0xff4b5568, 0xff252c3a, 38, 138))
	c.rim(circle(424, 88, 50), 4, down(0x55ffffff, 0x00ffffff, 38, 80))
}

fn draw_dictionary(mut c Canvas) {
	pages := rrect(118, 82, 420, 452, 26)
	c.body(pages, down(paper, paper_shade, 82, 452), 82, 452)
	for i in 0 .. 4 {
		x := 410.0 - i * 7
		c.fill(capsule(x, 100, x, 432, 2), solid(0xffd5deea))
	}
	cover := rrect(92, 60, 400, 430, 30)
	c.body(cover, down(blue_light, blue_deep, 60, 430), 60, 430)
	c.fill(rrect(92, 60, 150, 430, 30).clipped(cover), down(0xff1f6fe0, 0xff0f55bb, 60, 430))
	c.fill(poly([Pt{318, 54}, Pt{352, 54}, Pt{352, 150}, Pt{335, 132}, Pt{318, 150}]), down(orange,
		orange_deep, 54, 150))
	// Aa on the cover.
	white := solid(paper)
	c.fill(capsule(190, 322, 230, 198, 26), white)
	c.fill(capsule(230, 198, 270, 322, 26), white)
	c.fill(capsule(206, 278, 254, 278, 22), white)
	c.fill(ring(318, 292, 30, 20), white)
	c.fill(capsule(348, 258, 348, 322, 20), white)
}

fn draw_software(mut c Canvas) {
	c.fill(arc(256, 180, 72, 26, 0, 180), down(blue_deep, 0xff0f55bb, 100, 180))
	bag := poly([Pt{104, 172}, Pt{408, 172}, Pt{432, 448}, Pt{80, 448}])
	shape := rrect(80, 172, 432, 448, 40).clipped(bag)
	c.body(shape, down(blue_light, blue_deep, 172, 448), 172, 448)
	c.fill(capsule(256, 236, 256, 352, 36), solid(paper))
	c.fill(poly([Pt{186, 316}, Pt{326, 316}, Pt{256, 396}]), solid(paper))
}

// Settings' categories. Each is seen at 20 pixels on a pale sidebar, so it is
// one bold object, and a light one is held by a slate edge.

// object draws a shape on its shadow.
fn (mut c Canvas) object(s Shape, p Paint) {
	c.drop(s, 12, 30, 0.36)
	c.fill(s, p)
}

// outline holds a light object's shape on the pale sidebar.
fn (mut c Canvas) outline(s Shape) {
	c.rim(s, 14, down(0xaa8296b0, 0xee6f849f, 40, 470))
}

// Appearance: a window, light and dark.
fn tab_appearance(mut c Canvas) {
	window := rrect(30, 64, 482, 440, 46)
	c.object(window, down(paper, 0xffe6edf6, 64, 440))
	c.fill(poly([Pt{520, 150}, Pt{520, 450}, Pt{136, 450}]).clipped(window), down(0xff4d5d78, navy,
		180, 440))
	c.fill(window.clipped(rrect(0, 0, size, 178, 0)), down(blue_light, blue_deep, 64, 178))
	for i in 0 .. 3 {
		c.fill(circle(96 + i * 66, 121, 23), solid(0xf2ffffff))
	}
	c.outline(window)
}

// Taskbar: a desktop with applications on its bar.
fn tab_taskbar(mut c Canvas) {
	screen := rrect(30, 70, 482, 442, 46)
	c.object(screen, down(0xff9fd6ff, 0xff3f97f5, 70, 320))
	c.fill(screen.clipped(rrect(0, 304, size, size, 0)), down(0xff33425c, navy, 304, 442))
	tones := [[blue_light, blue]!, [0xff6fdf88, green]!, [0xffffbf66, orange]!]!
	for i, tone in tones {
		x := 72.0 + i * 98
		c.fill(rrect(x, 338, x + 70, 408, 16), down(tone[0], tone[1], 338, 408))
	}
	c.fill(capsule(396, 373, 440, 373, 24), solid(0xff8fa3c2))
	c.rim(screen, 12, down(0x55234d86, 0x990c1526, 70, 442))
}

// Date & Time: a calendar page and a clock.
fn tab_date_time(mut c Canvas) {
	page := rrect(44, 68, 420, 444, 48)
	c.object(page, down(paper, 0xffe3eaf4, 68, 444))
	c.fill(page.clipped(rrect(0, 0, size, 176, 0)), down(0xffff7a66, 0xffe0392f, 68, 176))
	for row in 0 .. 3 {
		for column in 0 .. 3 {
			x := 84.0 + column * 104
			y := 214.0 + row * 72
			c.fill(rrect(x, y, x + 62, y + 44, 10), solid(0xff9fb0c7))
		}
	}
	c.outline(page.clipped(rrect(0, 176, size, size, 0)))
	for x in [142.0, 322]! {
		c.fill(capsule(x, 44, x, 104, 34), down(silver, 0xff8b9bb1, 30, 120))
	}
	face := circle(364, 364, 116)
	c.object(face, down(blue_light, blue_deep, 248, 480))
	c.fill(circle(364, 364, 84), solid(paper))
	c.fill(capsule(364, 364, 364, 308, 24), solid(navy))
	c.fill(capsule(364, 364, 406, 384, 24), solid(navy))
}

// bubble is a speech bubble whose tail is at tail_x.
fn bubble(mut c Canvas, x0 f64, y0 f64, x1 f64, y1 f64, tail_x f64, lean f64, p Paint) {
	body := rrect(x0, y0, x1, y1, 58)
	tail := poly([Pt{tail_x - 40, y1 - 30}, Pt{tail_x + 40, y1 - 30}, Pt{tail_x + lean, y1 + 58}]).softened(6)
	c.drop(tail, 12, 26, 0.3)
	c.object(body, p)
	c.fill(tail, p)
}

// Language: two people's words, in two scripts.
fn tab_language(mut c Canvas) {
	bubble(mut c, 208, 34, 486, 288, 400, 40, down(0xff6fdf88, green_deep, 34, 320))
	ink := solid(paper)
	// 文
	c.fill(capsule(356, 76, 366, 94, 24), ink)
	c.fill(capsule(286, 122, 440, 122, 24), ink)
	c.fill(capsule(406, 126, 322, 238, 24), ink)
	c.fill(capsule(322, 126, 412, 238, 24), ink)
	bubble(mut c, 26, 172, 314, 420, 116, -40, down(blue_light, blue_deep, 172, 450))
	c.fill(capsule(104, 372, 170, 222, 38), ink)
	c.fill(capsule(170, 222, 236, 372, 38), ink)
	c.fill(capsule(126, 326, 214, 326, 30), ink)
}

// Theme: a painter's palette.
fn tab_theme(mut c Canvas) {
	board := circle(256, 256, 216).without(circle(318, 372, 50))
	c.object(board, down(0xfff7dcae, 0xffd29a55, 40, 472))
	c.rim(board, 14, down(0xccc98f4c, 0xee9b6327, 40, 472))
	paints := [Pt{148, 288}, Pt{158, 168}, Pt{264, 116}, Pt{368, 180}, Pt{178, 388}]!
	tones := [u32(0xfff0483e), blue, green, yellow_deep, 0xffa05be0]!
	for i, at in paints {
		c.fill(circle(at.x, at.y + 5, 49), solid(0x44613a10))
		c.fill(circle(at.x, at.y, 47), solid(tones[i]))
		c.fill(circle(at.x - 14, at.y - 16, 13), solid(0x88ffffff))
	}
}

// Wallpaper: a framed picture.
fn tab_wallpaper(mut c Canvas) {
	frame := rrect(28, 68, 484, 444, 40)
	c.object(frame, down(0xfff0c98e, 0xffb5762f, 68, 444))
	c.rim(frame, 10, down(0x88a5682a, 0xcc7c4915, 68, 444))
	picture := rrect(78, 118, 434, 394, 14)
	c.fill(picture, down(0xff4aa8ff, 0xffd8efff, 118, 394))
	c.fill(circle(344, 196, 42), down(0xfffff0a8, yellow, 154, 238))
	c.fill(poly([Pt{40, 420}, Pt{196, 214}, Pt{352, 420}]).clipped(picture), down(0xff6c86ad,
		0xff3f5a85, 214, 394))
	c.fill(poly([Pt{196, 214}, Pt{160, 262}, Pt{192, 254}, Pt{214, 270}, Pt{236, 266}]), solid(0xfff4f9ff))
	c.fill(circle(400, 520, 208).clipped(picture), down(0xff76dc8b, green_deep, 312, 394))
}

// Wi-Fi: a dot and the waves from it.
fn tab_wifi(mut c Canvas) {
	waves := [arc(256, 396, 298, 60, 46, 88), arc(256, 396, 200, 60, 46, 88),
		arc(256, 396, 102, 60, 46, 88)]!
	tone := down(0xff58a9ff, blue_deep, 50, 450)
	for wave in waves {
		c.drop(wave, 10, 22, 0.28)
	}
	dot := circle(256, 400, 45)
	c.drop(dot, 10, 22, 0.28)
	for wave in waves {
		c.fill(wave, tone)
	}
	c.fill(dot, tone)
}

// Display: a monitor on its stand.
fn tab_display(mut c Canvas) {
	foot := rrect(146, 418, 366, 464, 22)
	c.object(foot, down(silver, 0xff93a3b9, 418, 464))
	c.fill(rrect(206, 360, 306, 432, 6), down(0xff8b9bb2, 0xffc6d1df, 360, 432))
	bezel := rrect(24, 50, 488, 378, 40)
	c.object(bezel, down(0xff5b6880, 0xff222b3a, 50, 378))
	screen := rrect(60, 86, 452, 342, 14)
	c.fill(screen, down(0xff63c0ff, blue_deep, 86, 342))
	c.fill(poly([Pt{60, 60}, Pt{330, 60}, Pt{170, 360}, Pt{60, 360}]).clipped(screen), solid(0x30ffffff))
}

// Graphics: a processor with a triangle on its lid.
fn tab_graphics(mut c Canvas) {
	for i in 0 .. 4 {
		at := 148.0 + i * 72
		c.drop(capsule(at, 34, at, 478, 28), 8, 16, 0.2)
		c.fill(capsule(at, 34, at, 478, 28), down(0xfff3d38a, 0xffb98a2c, 20, 492))
		c.fill(capsule(34, at, 478, at, 28), down(0xfff3d38a, 0xffb98a2c, at - 14, at + 14))
	}
	package := rrect(70, 70, 442, 442, 52)
	c.object(package, down(0xff5b6880, 0xff222b3a, 70, 442))
	lid := rrect(112, 112, 400, 400, 30)
	c.fill(lid, down(0xff2a3446, 0xff3d4a61, 112, 400))
	triangle := poly([Pt{256, 170}, Pt{344, 326}, Pt{168, 326}]).softened(16)
	c.fill(triangle, down(0xff8ff0ff, blue, 154, 342))
	c.fill(poly([Pt{256, 170}, Pt{344, 326}, Pt{256, 326}]).softened(16).clipped(rrect(256, 100, 420,
		400, 0)), solid(0x40ff7ad9))
}

// Battery: charged most of the way.
fn tab_battery(mut c Canvas) {
	c.object(rrect(420, 202, 492, 310, 28), down(0xff8f9db2, 0xff56647b, 202, 310))
	shell := rrect(20, 138, 450, 374, 58)
	c.object(shell, down(0xff77869e, 0xff3a465a, 138, 374))
	c.fill(rrect(46, 164, 424, 348, 36), down(0xfff8fbff, 0xffdbe4ef, 164, 348))
	charge := rrect(66, 184, 334, 328, 22)
	c.fill(charge, down(0xff7fe795, green_deep, 184, 328))
	c.fill(rrect(80, 198, 320, 234, 14), solid(0x44ffffff))
}

// Power: the button on the case.
fn tab_power(mut c Canvas) {
	button := circle(256, 256, 218)
	c.object(button, down(0xffeef3f9, 0xff94a4ba, 38, 474))
	c.fill(circle(256, 256, 178), down(0xff2a3446, 0xff4c5a72, 78, 434))
	glow := down(0xff9ff5b4, 0xff3ccf60, 110, 380)
	c.fill(arc(256, 268, 102, 44, 128, 284), glow)
	c.fill(capsule(256, 128, 256, 248, 44), glow)
}

// Keyboard: three rows of keys.
fn tab_keyboard(mut c Canvas) {
	case_ := rrect(14, 116, 498, 396, 46)
	c.object(case_, down(0xff6f7e96, 0xff2c3647, 116, 396))
	for row in 0 .. 2 {
		for column in 0 .. 5 {
			x := 48.0 + column * 86
			y := 150.0 + row * 78
			last := row == 1 && column == 4
			c.fill(rrect(x, y, x + 72, y + 60, 14), if last {
				down(blue_light, blue, y, y + 60)
			} else {
				down(paper, 0xffcfd9e6, y, y + 60)
			})
		}
	}
	y := 306.0
	c.fill(rrect(48, y, 120, y + 56, 14), down(paper, 0xffcfd9e6, y, y + 56))
	c.fill(rrect(134, y, 378, y + 56, 14), down(paper, 0xffcfd9e6, y, y + 56))
	c.fill(rrect(392, y, 464, y + 56, 14), down(paper, 0xffcfd9e6, y, y + 56))
}

// Mouse & trackpad: a mouse.
fn tab_pointer(mut c Canvas) {
	mouse := rrect(122, 26, 390, 486, 132)
	c.object(mouse, down(paper, 0xffcdd8e6, 26, 486))
	c.fill(rrect(0, 218, size, 234, 0).clipped(mouse), solid(0xff8b9db6))
	c.fill(rrect(248, 0, 264, 226, 0).clipped(mouse), solid(0xff8b9db6))
	c.rim(mouse, 18, down(0xcc8296b0, 0xff6f849f, 26, 486))
	c.fill(capsule(256, 112, 256, 166, 76), solid(0xffe9f0f8))
	c.fill(capsule(256, 112, 256, 166, 52), down(blue_light, blue_deep, 86, 192))
}

// About: what is inside the computer.
fn tab_about(mut c Canvas) {
	for i in 0 .. 3 {
		at := 168.0 + i * 88
		for pin in [capsule(at, 48, at, 464, 34), capsule(48, at, 464, at, 34)]! {
			c.fill(pin, down(0xffffd978, 0xffd9931a, 48, 464))
		}
	}
	chip := rrect(84, 84, 428, 428, 54)
	c.object(chip, down(0xff5a6a85, 0xff1f2838, 84, 428))
	c.fill(circle(256, 172, 36), solid(paper))
	c.fill(capsule(256, 260, 256, 350, 58), solid(paper))
}

// Sound: a loudspeaker.
fn tab_sound(mut c Canvas) {
	horn := poly([Pt{52, 196}, Pt{146, 196}, Pt{258, 92}, Pt{258, 420}, Pt{146, 316}, Pt{52, 316}]).softened(22)
	c.object(horn, down(0xff7b8ba4, 0xff2f3a4e, 70, 442))
	waves := [arc(258, 256, 112, 50, -48, 96), arc(258, 256, 206, 50, -48, 96)]!
	for wave in waves {
		c.drop(wave, 8, 20, 0.22)
		c.fill(wave, down(0xff58a9ff, blue_deep, 80, 430))
	}
}

// Bluetooth: its rune on a blue stone.
fn tab_bluetooth(mut c Canvas) {
	stone := rrect(102, 26, 410, 486, 154)
	c.object(stone, down(blue_light, 0xff0f58c4, 26, 486))
	ink := solid(paper)
	for part in [capsule(256, 112, 256, 400, 38), capsule(256, 112, 342, 186, 38),
		capsule(342, 186, 174, 326, 38), capsule(256, 400, 342, 326, 38),
		capsule(342, 326, 174, 186, 38)]! {
		c.fill(part, ink)
	}
}

// Printers: a printer with a page coming out.
fn tab_printers(mut c Canvas) {
	feed := rrect(128, 36, 384, 260, 22)
	c.object(feed, down(paper, 0xffd5dfeb, 36, 240))
	c.outline(feed)
	case_ := rrect(26, 168, 486, 392, 52)
	c.object(case_, down(0xff8292ab, 0xff3a475d, 168, 392))
	c.fill(circle(414, 232, 26), down(0xff8bf0a1, green, 206, 258))
	c.fill(capsule(112, 300, 400, 300, 40), solid(0xff1b2433))
	page := rrect(118, 300, 394, 478, 18)
	c.object(page, down(0xffdfe7f1, paper, 300, 370))
	c.outline(page.clipped(rrect(0, 316, size, size, 0)))
	c.fill(capsule(172, 366, 340, 366, 24), solid(blue))
	c.fill(capsule(172, 420, 290, 420, 24), solid(0xff9fb0c7))
}

// person is a head and shoulders standing on y = floor.
fn person(mut c Canvas, x f64, head_y f64, r f64, floor f64, p Paint) {
	shoulders := rrect(x - r * 1.85, head_y + r * 1.3, x + r * 1.85, floor + r * 2, r * 1.5).clipped(rrect(x - r * 1.85,
		head_y, x + r * 1.85, floor, r * 0.5))
	head := circle(x, head_y, r)
	c.object(shoulders, p)
	c.object(head, p)
}

// Users: two people.
fn tab_users(mut c Canvas) {
	person(mut c, 350, 170, 78, 432, down(0xff7be393, green_deep, 92, 432))
	person(mut c, 190, 178, 92, 474, down(0xff6fb6ff, blue_deep, 86, 474))
}

// Network: the globe.
fn tab_network(mut c Canvas) {
	globe := circle(256, 256, 218)
	c.object(globe, down(0xff62c8ff, 0xff1462d2, 38, 474))
	ink := solid(0xddffffff)
	inside := circle(256, 256, 206)
	for part in [capsule(256, 0, 256, 512, 24), capsule(0, 256, 512, 256, 24),
		ring(452, 256, 288, 24), ring(60, 256, 288, 24), capsule(60, 140, 452, 140, 22),
		capsule(60, 372, 452, 372, 22)]! {
		c.fill(part.clipped(inside), ink)
	}
	c.rim(globe, 18, down(0x881a6fd8, 0xff0f4fb0, 38, 474))
}

// Privacy: a padlock.
fn tab_privacy(mut c Canvas) {
	bow := rrect(118, 34, 394, 420, 138).without(rrect(178, 94, 334, 420, 78)).clipped(rrect(0,
		0, size, 280, 0))
	c.object(bow, down(silver, 0xff8797ae, 40, 280))
	c.rim(bow, 12, solid(0xbb708299))
	body := rrect(74, 216, 438, 480, 54)
	c.object(body, down(0xffffd65c, 0xfff09a0c, 216, 480))
	c.rim(body, 12, down(0x55b87400, 0xaab06a00, 216, 480))
	c.fill(circle(256, 326, 40), solid(0xff6b3f00))
	c.fill(capsule(256, 326, 256, 404, 38), solid(0xff6b3f00))
}

// Storage: a hard drive, its lid off.
fn tab_storage(mut c Canvas) {
	case_ := rrect(80, 18, 432, 494, 48)
	c.object(case_, down(0xff8394ad, 0xff374357, 18, 494))
	c.rim(case_, 10, down(0x66ffffff, 0x11ffffff, 18, 494))
	platter := circle(256, 200, 146)
	c.fill(circle(256, 206, 150), solid(0x55101a2a))
	c.fill(platter, Paint{ a: 0xffffffff, b: 0xffaebccf, x0: 150, y0: 80, x1: 360, y1: 320 })
	c.fill(circle(256, 200, 54), down(0xff9fb0c6, 0xff64748c, 146, 254))
	c.fill(circle(256, 200, 24), solid(0xfff3f6fa))
	c.drop(capsule(366, 424, 312, 250, 36), 6, 14, 0.4)
	c.fill(capsule(366, 424, 312, 250, 36), down(0xffffb454, orange_deep, 250, 424))
	c.fill(circle(366, 424, 42), down(0xffffc373, orange_deep, 382, 466))
	c.fill(circle(146, 430, 26), down(0xff8bf0a1, green, 404, 456))
}

// Updates: round again, in two arrows.
fn tab_updates(mut c Canvas) {
	tone := down(0xff6be083, 0xff1c9a3d, 40, 470)
	mut parts := []Shape{}
	for turn in [0.0, 180]! {
		parts << arc(256, 256, 162, 66, 38 + turn, 112)
		a := (38 + turn) * math.pi / 180
		x := 256 + 162 * math.cos(a)
		y := 256 - 162 * math.sin(a)
		parts << poly([Pt{x + 78 * math.cos(a), y - 78 * math.sin(a)}, Pt{x - 78 * math.cos(a), y +
			78 * math.sin(a)}, Pt{x + 116 * math.sin(a), y + 116 * math.cos(a)}]).softened(12)
	}
	for part in parts {
		c.drop(part, 10, 22, 0.26)
	}
	for part in parts {
		c.fill(part, tone)
	}
}

// Accessibility: the figure with arms out.
fn tab_accessibility(mut c Canvas) {
	disc := circle(256, 256, 218)
	c.object(disc, down(0xff5fb0ff, 0xff125cca, 38, 474))
	ink := solid(paper)
	c.fill(circle(256, 130, 44), ink)
	c.fill(capsule(134, 212, 378, 212, 40), ink)
	c.fill(capsule(256, 222, 256, 296, 62), ink)
	c.fill(capsule(244, 296, 188, 404, 42), ink)
	c.fill(capsule(268, 296, 324, 404, 42), ink)
}

// Clock & timezone: a clock face.
fn tab_clock(mut c Canvas) {
	face := circle(256, 256, 218)
	c.object(face, down(0xff5b6a83, 0xff232d3d, 38, 474))
	c.fill(circle(256, 256, 174), down(paper, 0xffe3eaf4, 82, 430))
	for hour in 0 .. 4 {
		a := hour * math.pi / 2
		c.fill(capsule(256 + 138 * math.cos(a), 256 + 138 * math.sin(a), 256 + 144 * math.cos(a),
			256 + 144 * math.sin(a), 26), solid(0xff8797ae))
	}
	c.fill(capsule(256, 256, 256, 144, 32), solid(navy))
	c.fill(capsule(256, 256, 334, 300, 32), solid(navy))
	c.fill(capsule(256, 256, 196, 352, 16), solid(0xffe0392f))
	c.fill(circle(256, 256, 26), solid(0xffe0392f))
}

// Session: the windows it starts with.
fn tab_session(mut c Canvas) {
	back := rrect(128, 44, 488, 332, 40)
	c.object(back, down(0xffd6e0ec, 0xffa3b4ca, 44, 332))
	c.fill(back.clipped(rrect(0, 0, size, 124, 0)), down(0xff8fa3c0, 0xff66799a, 44, 124))
	front := rrect(24, 138, 404, 442, 40)
	c.object(front, down(paper, 0xffe3eaf4, 138, 442))
	c.fill(front.clipped(rrect(0, 0, size, 224, 0)), down(blue_light, blue_deep, 138, 224))
	c.outline(front)
	badge := circle(372, 366, 116)
	c.object(badge, down(0xff6be083, 0xff1c9a3d, 250, 482))
	c.fill(poly([Pt{344, 314}, Pt{344, 418}, Pt{428, 366}]).softened(10), solid(paper))
}

// Shortcuts: a key.
fn tab_shortcuts(mut c Canvas) {
	base := rrect(34, 34, 478, 478, 84)
	c.object(base, down(0xffc9d4e2, 0xff71829b, 34, 478))
	c.fill(rrect(74, 48, 438, 412, 60), down(paper, 0xffe9eff7, 48, 412))
	ink := solid(0xff33425c)
	x := 256.0
	y := 230.0
	a := 38.0
	r := 40.0
	w := 28.0
	for side in [-1.0, 1]! {
		c.fill(capsule(x + side * a, y - a - r, x + side * a, y + a + r, w), ink)
		c.fill(capsule(x - a - r, y + side * a, x + a + r, y + side * a, w), ink)
	}
	c.fill(arc(x + a + r, y - a - r, r, w, -90, 270), ink)
	c.fill(arc(x - a - r, y - a - r, r, w, 0, 270), ink)
	c.fill(arc(x - a - r, y + a + r, r, w, 90, 270), ink)
	c.fill(arc(x + a + r, y + a + r, r, w, 180, 270), ink)
}

// Gestures & corners: a finger, and the touch it makes.
fn tab_gestures(mut c Canvas) {
	touch := arc(212, 150, 106, 42, -22, 224)
	c.drop(touch, 8, 20, 0.22)
	c.fill(touch, down(0xff58a9ff, blue_deep, 20, 200))
	finger := capsule(212, 148, 212, 340, 72)
	fingers := [rrect(236, 246, 306, 400, 34), rrect(292, 264, 362, 400, 34),
		rrect(348, 288, 416, 410, 33)]!
	thumb := capsule(126, 316, 220, 392, 66)
	palm := poly([Pt{216, 320}, Pt{376, 320}, Pt{376, 372}, Pt{338, 432}, Pt{244, 432}, Pt{206, 388}]).softened(40)
	mut parts := [thumb, palm, finger]
	for part in fingers {
		parts << part
	}
	// Drawn grown first, so the hand has one edge round all of it.
	for part in parts {
		c.drop(part.softened(8), 12, 26, 0.3)
	}
	for part in parts {
		c.fill(Shape{
			...part
			soft: part.soft + 10
		}, down(0xffbd7a3c, 0xff9a5a20, 110, 480))
	}
	skin := down(0xffffe6c8, 0xfff2b983, 110, 480)
	for part in parts {
		c.fill(part, skin)
	}
	for x in [300.0, 355]! {
		c.fill(capsule(x, 290 + (x - 300) * 0.3, x, 344, 12), solid(0xffb8743a))
	}
}

fn draw_tab(mut c Canvas, name string) {
	match name {
		'appearance' { tab_appearance(mut c) }
		'taskbar' { tab_taskbar(mut c) }
		'date_time' { tab_date_time(mut c) }
		'language' { tab_language(mut c) }
		'theme' { tab_theme(mut c) }
		'wallpaper' { tab_wallpaper(mut c) }
		'wifi' { tab_wifi(mut c) }
		'display' { tab_display(mut c) }
		'graphics' { tab_graphics(mut c) }
		'battery' { tab_battery(mut c) }
		'power' { tab_power(mut c) }
		'keyboard' { tab_keyboard(mut c) }
		'pointer' { tab_pointer(mut c) }
		'about' { tab_about(mut c) }
		'sound' { tab_sound(mut c) }
		'bluetooth' { tab_bluetooth(mut c) }
		'printers' { tab_printers(mut c) }
		'users' { tab_users(mut c) }
		'network' { tab_network(mut c) }
		'privacy' { tab_privacy(mut c) }
		'storage' { tab_storage(mut c) }
		'updates' { tab_updates(mut c) }
		'accessibility' { tab_accessibility(mut c) }
		'clock' { tab_clock(mut c) }
		'session' { tab_session(mut c) }
		'shortcuts' { tab_shortcuts(mut c) }
		'gestures' { tab_gestures(mut c) }
		else { panic('no category icon named ${name}') }
	}
}

// How much each icon is enlarged to fill its image like the supplied artwork.
fn zoom(name string) f64 {
	return match name {
		'preview', 'disk_utility', 'software' { 1.12 }
		'system_information', 'grapher', 'reminders', 'archive', 'color_meter' { 1.08 }
		'notes', 'dictionary' { 1.04 }
		'calculator', 'editor' { 1.02 }
		else { 1.0 }
	}
}

fn draw(name string) Canvas {
	if name.starts_with(tab_prefix) {
		mut c := new_canvas(1.0, tab_size)
		draw_tab(mut c, name[tab_prefix.len..])
		return c
	}
	mut c := new_canvas(zoom(name), size)
	match name {
		'settings' { draw_settings(mut c) }
		'editor' { draw_editor(mut c) }
		'calculator' { draw_calculator(mut c) }
		'preview' { draw_preview(mut c) }
		'console' { draw_console(mut c) }
		'system_information' { draw_system_information(mut c) }
		'archive' { draw_archive(mut c) }
		'disk_utility' { draw_disk_utility(mut c) }
		'backup' { draw_backup(mut c) }
		'notes' { draw_notes(mut c) }
		'reminders' { draw_reminders(mut c) }
		'grapher' { draw_grapher(mut c) }
		'color_meter' { draw_color_meter(mut c) }
		'dictionary' { draw_dictionary(mut c) }
		'software' { draw_software(mut c) }
		else { panic('no icon named ${name}') }
	}
	return c
}

// rgba is the canvas unpremultiplied, as QOI and PNG store it.
fn (c Canvas) rgba() []u8 {
	mut out := []u8{len: c.px.len}
	for i in 0 .. c.side * c.side {
		a := c.px[i * 4 + 3]
		if a <= 0 {
			continue
		}
		for k in 0 .. 3 {
			out[i * 4 + k] = u8(math.round(math.min(c.px[i * 4 + k] / a, 1.0) * 255))
		}
		out[i * 4 + 3] = u8(math.round(math.min(a, 1.0) * 255))
	}
	return out
}

fn put32(mut out []u8, v u32) {
	out << u8(v >> 24)
	out << u8(v >> 16)
	out << u8(v >> 8)
	out << u8(v)
}

// encode_qoi writes RGBA pixels in the Quite OK Image format.
fn encode_qoi(px []u8, side int) []u8 {
	mut out := []u8{cap: px.len / 2}
	out << 'qoif'.bytes()
	put32(mut out, u32(side))
	put32(mut out, u32(side))
	out << u8(4)
	out << u8(0)
	mut index := [64]u32{}
	mut prev := [u8(0), 0, 0, 255]!
	mut run := 0
	count := side * side
	for i in 0 .. count {
		r := px[i * 4]
		g := px[i * 4 + 1]
		b := px[i * 4 + 2]
		a := px[i * 4 + 3]
		if r == prev[0] && g == prev[1] && b == prev[2] && a == prev[3] {
			run++
			if run == 62 || i == count - 1 {
				out << u8(0xc0 | (run - 1))
				run = 0
			}
			continue
		}
		if run > 0 {
			out << u8(0xc0 | (run - 1))
			run = 0
		}
		value := u32(r) << 24 | u32(g) << 16 | u32(b) << 8 | u32(a)
		slot := (int(r) * 3 + int(g) * 5 + int(b) * 7 + int(a) * 11) % 64
		if index[slot] == value {
			out << u8(slot)
		} else {
			index[slot] = value
			if a == prev[3] {
				vr := int(i8(r - prev[0]))
				vg := int(i8(g - prev[1]))
				vb := int(i8(b - prev[2]))
				vg_r := vr - vg
				vg_b := vb - vg
				if vr > -3 && vr < 2 && vg > -3 && vg < 2 && vb > -3 && vb < 2 {
					out << u8(0x40 | (vr + 2) << 4 | (vg + 2) << 2 | (vb + 2))
				} else if vg_r > -9 && vg_r < 8 && vg > -33 && vg < 32 && vg_b > -9 && vg_b < 8 {
					out << u8(0x80 | (vg + 32))
					out << u8((vg_r + 8) << 4 | (vg_b + 8))
				} else {
					out << u8(0xfe)
					out << r
					out << g
					out << b
				}
			} else {
				out << u8(0xff)
				out << r
				out << g
				out << b
				out << a
			}
		}
		prev = [r, g, b, a]!
	}
	for _ in 0 .. 7 {
		out << u8(0)
	}
	out << u8(1)
	return out
}

// hash is app_icon_test.v's FNV-1a over the decoded 0xAARRGGBB pixels.
fn hash(px []u8) u32 {
	mut value := u32(2166136261)
	for i in 0 .. px.len / 4 {
		pixel := u32(px[i * 4 + 3]) << 24 | u32(px[i * 4]) << 16 | u32(px[i * 4 + 1]) << 8 | u32(px[i * 4 + 2])
		value = (value ^ pixel) * 16777619
	}
	return value
}

fn main() {
	mut args := os.args[1..].clone()
	mut png_dir := ''
	if args.len >= 2 && args[0] == '--png' {
		png_dir = args[1]
		args = args[2..].clone()
	}
	mut all := names.clone()
	for tab in tabs {
		all << tab_prefix + tab
	}
	wanted := if args.len > 0 { args } else { all }
	assets := os.join_path(os.dir(os.dir(@FILE)), 'assets')
	for name in wanted {
		if name !in all {
			eprintln('genicons: no icon named ${name}')
			exit(1)
		}
		c := draw(name)
		px := c.rgba()
		os.write_file_array(os.join_path(assets, name + '.qoi'), encode_qoi(px, c.side))!
		if png_dir != '' {
			os.mkdir_all(png_dir)!
			stbi.stbi_write_png(os.join_path(png_dir, name + '.png'), c.side, c.side, 4, px.data,
				c.side * 4)!
		}
		println("'${name}': u32(0x${hash(px).hex()})")
	}
}
