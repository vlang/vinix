// SPDX-License-Identifier: GPL-2.0-or-later
// genicons draws the icons of the Vinix applications that have no supplied
// artwork, in the style of the supplied ones (desktop/assets/SOURCES.md),
// Terminal's dark window and Files' folder above all. Each is an object rather
// than a tile, lit from above, in the desktop's blue, white and steel with
// green, cyan and orange accents, and sits on a soft shadow. They are written
// as lossless 512 x 512 QOI images to desktop/assets, which every desktop build
// embeds (app_icon.v).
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
mut:
	px []f64 = []f64{len: size * size * 4}
}

// grid is where a pixel's centre falls on the drawing grid.
fn (c &Canvas) grid(x int, y int) (f64, f64) {
	half := f64(size) / 2
	return half + (f64(x) + 0.5 - half) / c.zoom, half + (f64(y) + 0.5 - half) / c.zoom
}

fn (mut c Canvas) blend(i int, r f64, g f64, b f64, a f64) {
	at := i * 4
	c.px[at] = r * a + c.px[at] * (1 - a)
	c.px[at + 1] = g * a + c.px[at + 1] * (1 - a)
	c.px[at + 2] = b * a + c.px[at + 2] * (1 - a)
	c.px[at + 3] = a + c.px[at + 3] * (1 - a)
}

fn (mut c Canvas) fill(s Shape, p Paint) {
	for y in 0 .. size {
		for x in 0 .. size {
			cx, cy := c.grid(x, y)
			cover := 0.5 - s.dist(cx, cy) * c.zoom
			if cover <= 0 {
				continue
			}
			r, g, b, a := p.at(cx, cy)
			c.blend(y * size + x, r, g, b, a * math.min(cover, 1.0))
		}
	}
}

// rim lights the inside edge of a shape, w pixels deep.
fn (mut c Canvas) rim(s Shape, w f64, p Paint) {
	for y in 0 .. size {
		for x in 0 .. size {
			cx, cy := c.grid(x, y)
			d := s.dist(cx, cy) * c.zoom
			cover := math.min(0.5 - d, 1.0) * math.min(0.5 + d + w, 1.0)
			if cover <= 0 || d > 0.5 {
				continue
			}
			r, g, b, a := p.at(cx, cy)
			c.blend(y * size + x, r, g, b, a * cover)
		}
	}
}

// drop casts a soft shadow of a shape, moved down by dy and spread by blur.
fn (mut c Canvas) drop(s Shape, dy f64, blur f64, alpha f64) {
	for y in 0 .. size {
		for x in 0 .. size {
			cx, cy := c.grid(x, y)
			d := s.dist(cx, cy - dy)
			t := math.max(0.0, math.min(1.0, (d + blur * 0.3) / blur))
			a := alpha * (1 - t * t * (3 - 2 * t))
			if a <= 0.002 {
				continue
			}
			c.blend(y * size + x, channel(shadow, 16), channel(shadow, 8), channel(shadow, 0),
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

// Settings: a machined steel gear with a glassy blue hub.
fn draw_settings(mut c Canvas) {
	wheel := gear(256, 256, 10, 164, 212, 11.2, 7.4).softened(9)
	c.drop(wheel, 10, 24, 0.42)
	c.fill(wheel, down(0xfff2f5f9, 0xff8695aa, 40, 472))
	c.rim(wheel, 5, down(0xccffffff, 0x00ffffff, 40, 330))
	// A groove turned into the face, dark above and lit below.
	c.fill(circle(256, 256, 136), down(0xff6d7c92, 0xffb7c3d2, 120, 392))
	c.fill(circle(256, 257, 127), down(0xffe3e9f1, 0xffa7b4c5, 129, 384))
	// The hub, sunk in its bore.
	c.fill(circle(256, 256, 92), down(0xff4c5a70, 0xff8c9bb0, 164, 348))
	hub := circle(256, 256, 82)
	c.fill(hub, down(0xff8cc4fb, blue_deep, 174, 338))
	c.fill(circle(256, 122, 146).clipped(circle(256, 256, 78)), down(0x70ffffff, 0x10ffffff, 178, 268))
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
	mut c := Canvas{
		zoom: zoom(name)
	}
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
	mut out := []u8{len: size * size * 4}
	for i in 0 .. size * size {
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
fn encode_qoi(px []u8) []u8 {
	mut out := []u8{cap: px.len / 2}
	out << 'qoif'.bytes()
	put32(mut out, size)
	put32(mut out, size)
	out << u8(4)
	out << u8(0)
	mut index := [64]u32{}
	mut prev := [u8(0), 0, 0, 255]!
	mut run := 0
	count := size * size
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
	for i in 0 .. size * size {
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
	wanted := if args.len > 0 { args } else { names }
	assets := os.join_path(os.dir(os.dir(@FILE)), 'assets')
	for name in wanted {
		if name !in names {
			eprintln('genicons: no icon named ${name}')
			exit(1)
		}
		px := draw(name).rgba()
		os.write_file_array(os.join_path(assets, name + '.qoi'), encode_qoi(px))!
		if png_dir != '' {
			os.mkdir_all(png_dir)!
			stbi.stbi_write_png(os.join_path(png_dir, name + '.png'), size, size, 4, px.data,
				size * 4)!
		}
		println("'${name}': u32(0x${hash(px).hex()})")
	}
}
