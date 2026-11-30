// SPDX-License-Identifier: GPL-2.0-or-later
// Every operation is checked against a plain per-pixel reference, the same
// loops the desktop drew with before it used gfx.
module gfx

struct Rng {
mut:
	state u64 = 0x9e3779b97f4a7c15
}

fn (mut r Rng) next() u32 {
	r.state ^= r.state << 13
	r.state ^= r.state >> 7
	r.state ^= r.state << 17
	return u32(r.state >> 16)
}

fn random_texture(mut device Device, w int, h int, format Format, mut rng Rng) &Texture {
	mut t := device.new_texture(w, h, format) or { panic(err) }
	for y in 0 .. h {
		for x in 0 .. w {
			if format == .a8 {
				// Mostly empty and full, as a glyph is, with some edges.
				v := rng.next()
				coverage := match v % 4 {
					0 { u8(0) }
					1 { u8(255) }
					else { u8(v >> 8) }
				}
				unsafe {
					(&u8(t.row(y)))[x] = coverage
				}
			} else {
				unsafe {
					(&u32(t.row(y)))[x] = rng.next()
				}
			}
		}
	}
	return t
}

fn pixel(t &Texture, x int, y int) u32 {
	return unsafe { (&u32(t.row(y)))[x] }
}

fn set_pixel(t &Texture, x int, y int, value u32) {
	unsafe {
		(&u32(t.row(y)))[x] = value
	}
}

fn same_pixels(a &Texture, b &Texture) bool {
	for y in 0 .. a.height {
		for x in 0 .. a.width {
			if pixel(a, x, y) != pixel(b, x, y) {
				eprintln('first difference at ${x},${y}: 0x${pixel(a, x, y):08x} != 0x${pixel(b, x, y):08x}')
				return false
			}
		}
	}
	return true
}

fn clone_texture(mut device Device, t &Texture) &Texture {
	mut c := device.new_texture(t.width, t.height, t.format) or { panic(err) }
	for y in 0 .. t.height {
		unsafe { vmemcpy(c.row(y), t.row(y), t.width * t.format.bytes_per_element()) }
	}
	return c
}

fn test_rect_intersect() {
	assert Rect{0, 0, 10, 10}.intersect(Rect{5, 5, 10, 10}) == Rect{5, 5, 5, 5}
	assert Rect{0, 0, 10, 10}.intersect(Rect{10, 0, 4, 4}).is_empty()
	assert Rect{-5, -5, 10, 10}.intersect(Rect{0, 0, 3, 3}) == Rect{0, 0, 3, 3}
}

fn test_fill_clips_to_texture_and_scissor() {
	mut device := open_backend(.cpu)!
	mut t := device.new_texture(16, 8, .xrgb8888)!
	mut cb := device.new_command_buffer()
	cb.fill(t, t.bounds(), 0x111111)
	cb.fill(t, Rect{-4, -4, 8, 8}, 0x222222)
	cb.set_scissor(Rect{8, 0, 8, 8})
	cb.fill(t, Rect{6, 6, 100, 100}, 0x333333)
	cb.commit()!.wait()
	for y in 0 .. 8 {
		for x in 0 .. 16 {
			expected := if x < 4 && y < 4 {
				u32(0x222222)
			} else if x >= 8 && y >= 6 {
				u32(0x333333)
			} else {
				u32(0x111111)
			}
			assert pixel(t, x, y) == expected
		}
	}
	device.free_texture(mut t)
	cb.free()
}

fn test_blend_fill_matches_per_pixel_blend() {
	mut device := open_backend(.cpu)!
	mut rng := Rng{}
	for alpha in [u32(1), 37, 128, 200, 254, 255] {
		mut t := random_texture(mut device, 37, 13, .xrgb8888, mut rng)
		mut reference := clone_texture(mut device, t)
		color := rng.next() & 0xffffff
		r := Rect{3, 2, 30, 9}
		for y in r.y .. r.y + r.h {
			for x in r.x .. r.x + r.w {
				set_pixel(reference, x, y, if alpha >= 255 {
					color
				} else {
					blend(pixel(reference, x, y), color, alpha)
				})
			}
		}
		mut cb := device.new_command_buffer()
		cb.blend_fill(t, r, color, alpha)
		cb.commit()!
		assert same_pixels(t, reference), 'alpha ${alpha}'
		device.free_texture(mut t)
		device.free_texture(mut reference)
		cb.free()
	}
}

fn test_copy_formats_and_opaque() {
	mut device := open_backend(.cpu)!
	mut rng := Rng{}
	mut src := random_texture(mut device, 20, 10, .xrgb8888, mut rng)
	mut dst := random_texture(mut device, 20, 10, .xrgb8888, mut rng)
	mut swapped := random_texture(mut device, 20, 10, .xbgr8888, mut rng)
	mut cb := device.new_command_buffer()
	cb.copy(src, Rect{0, 0, 10, 10}, dst, 0, 0)
	cb.copy_opaque(src, Rect{10, 0, 10, 10}, dst, 10, 0)
	cb.copy(src, src.bounds(), swapped, 0, 0)
	cb.commit()!
	for y in 0 .. 10 {
		for x in 0 .. 20 {
			p := pixel(src, x, y)
			assert pixel(dst, x, y) == if x < 10 { p } else { p & 0xffffff }
			assert pixel(swapped, x, y) == (p & 0xff) << 16 | (p & 0xff00) | (p >> 16) & 0xff
		}
	}
	device.free_texture(mut src)
	device.free_texture(mut dst)
	device.free_texture(mut swapped)
	cb.free()
}

fn test_copy_clips_source_and_destination() {
	mut device := open_backend(.cpu)!
	mut rng := Rng{}
	mut src := random_texture(mut device, 8, 8, .xrgb8888, mut rng)
	mut dst := random_texture(mut device, 8, 8, .xrgb8888, mut rng)
	mut reference := clone_texture(mut device, dst)
	// A source rectangle hanging off the top-left, placed hanging off the
	// destination's bottom-right.
	from := Rect{-2, -2, 6, 6}
	for sy in from.y .. from.y + from.h {
		for sx in from.x .. from.x + from.w {
			dx := 5 + sx - from.x
			dy := 4 + sy - from.y
			if sx >= 0 && sy >= 0 && dx < 8 && dy < 8 {
				set_pixel(reference, dx, dy, pixel(src, sx, sy))
			}
		}
	}
	mut cb := device.new_command_buffer()
	cb.copy(src, from, dst, 5, 4)
	cb.commit()!
	assert same_pixels(dst, reference)
	device.free_texture(mut src)
	device.free_texture(mut dst)
	device.free_texture(mut reference)
	cb.free()
}

fn test_overlapping_copies_within_one_texture() {
	mut device := open_backend(.cpu)!
	for opaque in [false, true] {
		for offset in [[3, 0], [-3, 0], [0, 2], [0, -2], [2, 3], [-2, -3]] {
			mut rng := Rng{}
			mut t := random_texture(mut device, 24, 16, .xrgb8888, mut rng)
			mut before := clone_texture(mut device, t)
			mut reference := clone_texture(mut device, t)
			from := Rect{4, 4, 14, 8}
			for y in 0 .. from.h {
				for x in 0 .. from.w {
					p := pixel(before, from.x + x, from.y + y)
					set_pixel(reference, from.x + x + offset[0], from.y + y + offset[1], if opaque {
						p & 0xffffff
					} else {
						p
					})
				}
			}
			mut cb := device.new_command_buffer()
			if opaque {
				cb.copy_opaque(t, from, t, from.x + offset[0], from.y + offset[1])
			} else {
				cb.copy(t, from, t, from.x + offset[0], from.y + offset[1])
			}
			cb.commit()!
			assert same_pixels(t, reference), 'offset ${offset} opaque ${opaque}'
			device.free_texture(mut t)
			device.free_texture(mut before)
			device.free_texture(mut reference)
			cb.free()
		}
	}
}

// The desktop's 2x HiDPI expansion of a logical image (copy_logical_patch).
fn test_nearest_scale_matches_hidpi_expansion() {
	mut device := open_backend(.cpu)!
	mut rng := Rng{}
	mut logical := random_texture(mut device, 13, 7, .xrgb8888, mut rng)
	mut t := random_texture(mut device, 40, 20, .xrgb8888, mut rng)
	mut reference := clone_texture(mut device, t)
	x := 3
	y := 2
	scale := 2
	for py in y * scale .. 20 {
		for px in x * scale .. 40 {
			lx := px / scale - x
			ly := py / scale - y
			if lx < 13 && ly < 7 {
				set_pixel(reference, px, py, pixel(logical, lx, ly))
			}
		}
	}
	mut cb := device.new_command_buffer()
	cb.scale(logical, logical.bounds(), t, Rect{x * scale, y * scale, 13 * scale, 7 * scale},
		.nearest)
	cb.commit()!
	assert same_pixels(t, reference)
	device.free_texture(mut logical)
	device.free_texture(mut t)
	device.free_texture(mut reference)
	cb.free()
}

// The bilinear loop the desktop scales X11 and client windows with (xwd.v).
fn reference_bilinear(src &Texture, dst &Texture, x int, y int, width int, height int) {
	step_x := if width > 1 { (src.width - 1) * 65536 / (width - 1) } else { 0 }
	step_y := if height > 1 { (src.height - 1) * 65536 / (height - 1) } else { 0 }
	for destination_y := 0; destination_y < height; destination_y++ {
		fixed_y := if destination_y + 1 == height {
			(src.height - 1) * 65536
		} else {
			destination_y * step_y
		}
		source_y := fixed_y >> 16
		next_y := if source_y + 1 < src.height { source_y + 1 } else { source_y }
		fraction_y := u32(fixed_y & 0xffff) >> 8
		mut fixed_x := 0
		for destination_x := 0; destination_x < width; destination_x++ {
			if destination_x + 1 == width {
				fixed_x = (src.width - 1) * 65536
			}
			source_x := fixed_x >> 16
			next_x := if source_x + 1 < src.width { source_x + 1 } else { source_x }
			fraction_x := u32(fixed_x & 0xffff) >> 8
			color := bilinear(pixel(src, source_x, source_y) & 0xffffff, pixel(src, next_x,
				source_y) & 0xffffff, pixel(src, source_x, next_y) & 0xffffff, pixel(src,
				next_x, next_y) & 0xffffff, fraction_x, fraction_y)
			px := x + destination_x
			py := y + destination_y
			if px >= 0 && py >= 0 && px < dst.width && py < dst.height {
				set_pixel(dst, px, py, color)
			}
			fixed_x += step_x
		}
	}
}

fn test_bilinear_scale_matches_window_scaling() {
	mut device := open_backend(.cpu)!
	for size in [[17, 9, 31, 23], [31, 23, 17, 9], [5, 5, 5, 5], [1, 1, 6, 4], [9, 4, 1, 1]] {
		mut rng := Rng{}
		mut src := random_texture(mut device, size[0], size[1], .xrgb8888, mut rng)
		mut t := random_texture(mut device, 40, 30, .xrgb8888, mut rng)
		mut reference := clone_texture(mut device, t)
		// Placed partly off the left and top edges, to check clipping.
		x := -2
		y := -1
		reference_bilinear(src, reference, x, y, size[2], size[3])
		mut cb := device.new_command_buffer()
		cb.scale(src, src.bounds(), t, Rect{x, y, size[2], size[3]}, .bilinear)
		cb.commit()!
		assert same_pixels(t, reference), 'size ${size}'
		device.free_texture(mut src)
		device.free_texture(mut t)
		device.free_texture(mut reference)
		cb.free()
	}
}

// Glyph drawing: blend_physical_pixel per covered pixel (font.v).
fn test_mask_matches_glyph_blending() {
	mut device := open_backend(.cpu)!
	for alpha in [u32(255), 100] {
		mut rng := Rng{}
		mut glyphs := random_texture(mut device, 30, 12, .a8, mut rng)
		mut t := random_texture(mut device, 32, 16, .xrgb8888, mut rng)
		mut reference := clone_texture(mut device, t)
		color := u32(0x3366cc)
		from := Rect{4, 1, 22, 10}
		for row in 0 .. from.h {
			for col in 0 .. from.w {
				coverage := u32(unsafe { (&u8(glyphs.row(from.y + row)))[from.x + col] })
				a := if alpha < 255 { coverage * alpha / 255 } else { coverage }
				px := 15 + col
				py := 9 + row
				if a != 0 && px < 32 && py < 16 {
					set_pixel(reference, px, py, blend(pixel(reference, px, py), color, a))
				}
			}
		}
		mut cb := device.new_command_buffer()
		cb.mask(glyphs, from, t, 15, 9, color, alpha)
		cb.commit()!
		assert same_pixels(t, reference), 'alpha ${alpha}'
		device.free_texture(mut glyphs)
		device.free_texture(mut t)
		device.free_texture(mut reference)
		cb.free()
	}
}

fn test_full_buffer_submits_in_order() {
	mut device := open_backend(.cpu)!
	mut t := device.new_texture(1, 1, .xrgb8888)!
	mut cb := device.new_command_buffer()
	for i in 0 .. command_capacity * 3 + 5 {
		cb.fill(t, t.bounds(), u32(i))
	}
	assert cb.pending() == 5
	assert device.submitted == 3
	fence := cb.commit()!
	assert fence.is_complete()
	assert pixel(t, 0, 0) == u32(command_capacity * 3 + 4)
	assert cb.recorded == u64(command_capacity * 3 + 5)
	device.free_texture(mut t)
	cb.free()
}

fn test_invalid_commands_fail_the_commit() {
	mut device := open_backend(.cpu)!
	mut a := device.new_texture(4, 4, .xrgb8888)!
	mut m := device.new_texture(4, 4, .a8)!
	mut cb := device.new_command_buffer()
	cb.fill(a, a.bounds(), 7)
	cb.copy(m, m.bounds(), a, 0, 0)
	cb.commit() or {
		assert err.msg().contains('copy between incompatible textures')
		assert pixel(a, 3, 3) == 7
		cb.commit()!
		device.free_texture(mut a)
		device.free_texture(mut m)
		cb.free()
		return
	}
	assert false, 'commit accepted an a8 to xrgb8888 copy'
}

fn test_wrapped_memory_is_not_freed() {
	mut device := open_backend(.cpu)!
	mut memory := []u32{len: 64}
	mut t := wrap(memory.data, 8, 8, 8, .xrgb8888)
	mut cb := device.new_command_buffer()
	cb.fill(&t, Rect{0, 0, 8, 1}, 0xabcdef)
	cb.commit()!
	device.free_texture(mut t)
	assert memory[7] == 0xabcdef
	assert memory[8] == 0
	cb.free()
}

fn test_agx_names_and_requests() {
	assert agx_name(13, `G`) == 'Apple G13G (M1)'
	assert agx_name(14, `S`) == 'Apple G14S (M2 Pro)'
	assert agx_name(17, `C`) == 'Apple G17C (M5 Max)'
	assert agx_name(13, `D`) == 'Apple G13D (M1 Ultra)'
	// Linux's encodings, as Mesa's headers produce them.
	assert drm_request(ioc_write | ioc_read, sizeof(DrmVersion), drm_version_number) == 0xc0406400
	assert drm_request(ioc_write, sizeof(DrmGemClose), drm_gem_close_number) == 0x40086409
	assert drm_request(ioc_write | ioc_read, sizeof(AsahiGetParams), asahi_get_params_number) == 0xc0206440
	assert drm_request(ioc_write | ioc_read, sizeof(AsahiGemCreate), asahi_gem_create_number) == 0xc0206443
	assert drm_request(ioc_write | ioc_read, sizeof(AsahiGemMmapOffset), asahi_gem_mmap_offset_number) == 0xc0186444
	assert drm_request(ioc_write, sizeof(AsahiGemBind), asahi_gem_bind_number) == 0x40306445
	assert sizeof(AsahiParamsGlobal) == 432
	assert sizeof(AsahiVmCreate) == 32
	assert sizeof(AsahiVmDestroy) == 16
}

fn test_agx_address_space_reuses_freed_ranges() {
	mut a := AgxDevice{
		page_size:    0x4000
		next_address: 0x100000
		heap_end:     0x200000
	}
	first := a.reserve(0x8000, false)!
	second := a.reserve(0x4000, false)!
	assert first == 0x100000
	assert second == 0x108000
	a.free << AgxRange{first, 0x8000}
	assert a.reserve(0x8000, false)! == first
	assert a.reserve(0x100000, false) or { u64(1) } == 1
}

fn test_open_falls_back_to_the_cpu() {
	device := open()
	assert device.info.backend == .cpu || device.info.backend == .agx
	assert device.info.unified_memory
}

fn test_bilinear_lanes_match_bilinear() {
	mut rng := Rng{}
	for _ in 0 .. 200000 {
		tl := rng.next() & 0xffffff
		tr := rng.next() & 0xffffff
		bl := rng.next() & 0xffffff
		br := rng.next() & 0xffffff
		fx := rng.next() & 0xff
		fy := rng.next() & 0xff
		assert bilinear_lanes(tl, tr, bl, br, fx, fy) == bilinear(tl, tr, bl, br, fx, fy)
	}
	for fx in [u32(0), 255] {
		for fy in [u32(0), 255] {
			assert bilinear_lanes(0xffffff, 0xffffff, 0xffffff, 0xffffff, fx, fy) == 0xffffff
		}
	}
}

// Any ratio, up or down, clipped on every side: source column and row are
// floor(offset * source / target).
fn test_nearest_scale_at_any_ratio() {
	mut device := open_backend(.cpu)!
	for size in [[13, 7, 29, 15], [29, 15, 13, 7], [7, 7, 7, 7], [3, 9, 40, 2], [64, 3, 5, 30]] {
		mut rng := Rng{}
		mut src := random_texture(mut device, size[0], size[1], .xrgb8888, mut rng)
		mut t := random_texture(mut device, 36, 24, .xrgb8888, mut rng)
		mut reference := clone_texture(mut device, t)
		to := Rect{-3, -2, size[2], size[3]}
		cut := Rect{0, 0, 33, 20}
		for y in to.y .. to.y + to.h {
			for x in to.x .. to.x + to.w {
				if x >= cut.x && y >= cut.y && x < cut.x + cut.w && y < cut.y + cut.h {
					sx := (x - to.x) * size[0] / to.w
					sy := (y - to.y) * size[1] / to.h
					set_pixel(reference, x, y, pixel(src, sx, sy) & 0xffffff)
				}
			}
		}
		mut cb := device.new_command_buffer()
		cb.set_scissor(cut)
		cb.scale_opaque(src, src.bounds(), t, to, .nearest)
		cb.commit()!
		assert same_pixels(t, reference), 'size ${size}'
		device.free_texture(mut src)
		device.free_texture(mut t)
		device.free_texture(mut reference)
		cb.free()
	}
}

// A bilinear scale wider than one column chunk.
fn test_wide_bilinear_scale() {
	mut device := open_backend(.cpu)!
	mut rng := Rng{}
	mut src := random_texture(mut device, 300, 4, .xrgb8888, mut rng)
	mut t := random_texture(mut device, 700, 9, .xrgb8888, mut rng)
	mut reference := clone_texture(mut device, t)
	reference_bilinear(src, reference, 1, 1, 650, 7)
	mut cb := device.new_command_buffer()
	cb.scale(src, src.bounds(), t, Rect{1, 1, 650, 7}, .bilinear)
	cb.commit()!
	assert same_pixels(t, reference)
	device.free_texture(mut src)
	device.free_texture(mut t)
	device.free_texture(mut reference)
	cb.free()
}

// The 2x fast path, starting on an odd column and ending on one.
fn test_nearest_double_from_odd_columns() {
	mut device := open_backend(.cpu)!
	mut rng := Rng{}
	mut src := random_texture(mut device, 9, 5, .xrgb8888, mut rng)
	mut t := random_texture(mut device, 18, 10, .xrgb8888, mut rng)
	mut reference := clone_texture(mut device, t)
	for y in 1 .. 10 {
		for x in 3 .. 16 {
			set_pixel(reference, x, y, pixel(src, x / 2, y / 2))
		}
	}
	mut cb := device.new_command_buffer()
	cb.set_scissor(Rect{3, 1, 13, 9})
	cb.scale(src, src.bounds(), t, Rect{0, 0, 18, 10}, .nearest)
	cb.commit()!
	assert same_pixels(t, reference)
	device.free_texture(mut src)
	device.free_texture(mut t)
	device.free_texture(mut reference)
	cb.free()
}
