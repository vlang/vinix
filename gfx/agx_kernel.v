// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

// The one kernel gfx runs on an Apple GPU, written for the assembler in
// agx_asm.v. It composes 32x32 tiles, one pixel per thread: the pixel is kept in a register while the tile's list of commands
// (tiles.v) is applied to it in order, and stored once at the end. Blending is
// therefore ordered without barriers, and a pixel costs one load and one store
// however many commands touch it.
//
// Every command gives exactly the bits cpu.v defines.
module gfx

// Where the kernel finds its four buffers: 64-bit uniforms, in halves.
const agx_uniform_dst = 0
const agx_uniform_tiles = 4
const agx_uniform_list = 8
const agx_uniform_commands = 12
const agx_uniform_halves = 16

struct AgxKernel {
	code      []u8
	registers int
}

// Register assignment. r0 is the execution counter.
const kr_tile_z = 1
const kr_x = 2
const kr_y = 3
const kr_header = 4 // stride, width, height, unused
const kr_tile = 8 // origin, list start, command count, flags
const kr_dst_index = 12
const kr_color = 13
const kr_i = 14
const kr_end = 15
const kr_command = 16 // index of the command's first word
const kr_word = 17 // a word index near it
const kr_c0 = 20 // op, color, alpha, pixel mask
const kr_c4 = 24 // clip origin, clip size, source address (r26:r27)
const kr_c8 = 28 // stride, offset in target, scale words
const kr_c12 = 32
const kr_dx = 36
const kr_dy = 37
const kr_op = 38
const kr_s = 39
const kr_a = 40
const kr_t = 41
const kr_index = 42
const kr_p = 43
const kr_wide = 44 // a 64-bit product (r44:r45)
const kr_sx = 46
const kr_sy = 47
const kr_rb_mask = 48
const kr_g_mask = 49
const kr_rb_round = 50
const kr_g_round = 51
const kr_u = 52
const kr_v = 53
const kr_fx = 54
const kr_fy = 55
const kr_div255 = 56
const kr_px0 = 57 // four neighbours, r57..r60
const kr_w = 61 // four weights, r61..r64
const kr_red = 65
const kr_green = 66
const kr_blue = 67

fn build_agx_kernel() !AgxKernel {
	mut a := AgxAsm{}
	a.get_sr(gr(kr_tile_z), agx_sr_grid_z)
	a.get_sr(gr(kr_x), agx_sr_grid_x)
	a.get_sr(gr(kr_y), agx_sr_grid_y)
	// tiles[0] is the header, tiles[1 + z] this thread's tile; four words each.
	a.load(gr(kr_header), 4, u64_(agx_uniform_tiles), imm(0), agx_format_i32)
	a.iadd(gr(kr_word), gr(kr_tile_z), imm(1))
	a.shl(gr(kr_word), gr(kr_word), 2)
	a.load(gr(kr_tile), 4, u64_(agx_uniform_tiles), gr(kr_word), agx_format_i32)
	a.wait()
	// Screen position of this thread's pixel.
	a.field(gr(kr_t), gr(kr_tile), 0, 16)
	a.iadd(gr(kr_x), gr(kr_x), gr(kr_t))
	a.shr(gr(kr_t), gr(kr_tile), 16)
	a.iadd(gr(kr_y), gr(kr_y), gr(kr_t))
	// A tile at the right or bottom edge hangs over it.
	a.begin_control_flow()
	a.if_(gr(kr_x), gr(kr_header + 1), .ult)
	a.if_(gr(kr_y), gr(kr_header + 2), .ult)
	done := a.jump_if_none()

	a.mov_imm(gr(kr_rb_mask), 0xff00ff)
	a.mov_imm(gr(kr_g_mask), 0x00ff00)
	a.mov_imm(gr(kr_rb_round), 0x800080)
	a.mov_imm(gr(kr_g_round), 0x008000)
	a.mov_imm(gr(kr_div255), 32897)
	a.imad(gr(kr_dst_index), gr(kr_y), gr(kr_header), gr(kr_x))
	// A tile whose first command covers it needs nothing that was there.
	a.mov_imm(gr(kr_color), 0)
	a.and(gr(kr_t), gr(kr_tile + 3), imm(1))
	a.if_(gr(kr_t), imm(0), .ueq)
	a.load(gr(kr_color), 1, u64_(agx_uniform_dst), gr(kr_dst_index), agx_format_i32)
	a.wait()
	a.pop(1)

	a.mov(gr(kr_i), gr(kr_tile + 1))
	a.iadd(gr(kr_end), gr(kr_tile + 1), gr(kr_tile + 2))
	a.push()
	loop := a.here()
	a.load(gr(kr_command), 1, u64_(agx_uniform_list), gr(kr_i), agx_format_i32)
	a.wait()
	a.shl(gr(kr_command), gr(kr_command), 4)
	a.load(gr(kr_c0), 4, u64_(agx_uniform_commands), gr(kr_command), agx_format_i32)
	a.iadd(gr(kr_word), gr(kr_command), imm(4))
	a.load(gr(kr_c4), 4, u64_(agx_uniform_commands), gr(kr_word), agx_format_i32)
	a.wait()
	// Inside the clip? As unsigned numbers, one comparison per axis.
	a.field(gr(kr_t), gr(kr_c4), 0, 16)
	a.isub(gr(kr_dx), gr(kr_x), gr(kr_t))
	a.shr(gr(kr_t), gr(kr_c4), 16)
	a.isub(gr(kr_dy), gr(kr_y), gr(kr_t))
	a.field(gr(kr_t), gr(kr_c4 + 1), 0, 16)
	a.shr(gr(kr_u), gr(kr_c4 + 1), 16)
	a.if_(gr(kr_dx), gr(kr_t), .ult)
	a.if_(gr(kr_dy), gr(kr_u), .ult)
	outside := a.jump_if_none()
	// s and a: the color to apply and its coverage. A solid command is done.
	a.mov(gr(kr_s), gr(kr_c0 + 1))
	a.mov(gr(kr_a), gr(kr_c0 + 2))
	a.field(gr(kr_op), gr(kr_c0), 0, 8)
	a.if_not(gr(kr_op), imm(gpu_op_solid), .ueq)
	solid := a.jump_if_none()
	a.iadd(gr(kr_word), gr(kr_command), imm(8))
	a.load(gr(kr_c8), 4, u64_(agx_uniform_commands), gr(kr_word), agx_format_i32)
	a.iadd(gr(kr_word), gr(kr_command), imm(12))
	a.load(gr(kr_c12), 2, u64_(agx_uniform_commands), gr(kr_word), agx_format_i32)
	a.wait()
	source := gr64(kr_c4 + 2)

	// Coverage: one byte per pixel, scaled by the command's alpha.
	a.if_(gr(kr_op), imm(gpu_op_mask), .ueq)
	not_mask := a.jump_if_none()
	a.imad(gr(kr_index), gr(kr_dy), gr(kr_c8), gr(kr_dx))
	a.load(gr(kr_p), 1, source, gr(kr_index), agx_format_i8)
	a.wait()
	a.imad(gr(kr_t), gr(kr_p), gr(kr_a), imm(0))
	a.imad(gr(kr_t), gr(kr_t), gr(kr_div255), imm(0))
	a.shr(gr(kr_a), gr(kr_t), 23)
	a.land(not_mask)
	a.pop(1)

	// Pixels of the same size as the destination's: a copy or a blended image.
	a.if_(gr(kr_op), imm(gpu_op_mask), .ult)
	not_pixels := a.jump_if_none()
	a.imad(gr(kr_index), gr(kr_dy), gr(kr_c8), gr(kr_dx))
	a.load(gr(kr_p), 1, source, gr(kr_index), agx_format_i32)
	a.wait()
	a.shr(gr(kr_t), gr(kr_p), 24)
	a.select(gr(kr_a), gr(kr_op), imm(gpu_op_image), .ueq, gr(kr_t), gr(kr_a))
	a.land(not_pixels)
	a.pop(1)

	// Scaled pixels. The clip may start part of the way into the target.
	a.if_(gr(kr_op), imm(gpu_op_mask), .ugt)
	not_scaled := a.jump_if_none()
	a.field(gr(kr_t), gr(kr_c8 + 1), 0, 16)
	a.iadd(gr(kr_sx), gr(kr_dx), gr(kr_t))
	a.shr(gr(kr_t), gr(kr_c8 + 1), 16)
	a.iadd(gr(kr_sy), gr(kr_dy), gr(kr_t))

	a.if_(gr(kr_op), imm(gpu_op_nearest), .ueq)
	not_nearest := a.jump_if_none()
	// n * source / target, as n * quotient + the high half of n * fraction.
	a.imad(gr64(kr_wide), gr(kr_sx), gr(kr_c8 + 3), imm(0))
	a.imad(gr(kr_t), gr(kr_sx), gr(kr_c8 + 2), gr(kr_wide + 1))
	a.imad(gr64(kr_wide), gr(kr_sy), gr(kr_c12 + 1), imm(0))
	a.imad(gr(kr_u), gr(kr_sy), gr(kr_c12), gr(kr_wide + 1))
	a.imad(gr(kr_index), gr(kr_u), gr(kr_c8), gr(kr_t))
	a.load(gr(kr_p), 1, source, gr(kr_index), agx_format_i32)
	a.wait()
	a.land(not_nearest)
	a.pop(1)

	a.if_(gr(kr_op), imm(gpu_op_bilinear), .ueq)
	not_bilinear := a.jump_if_none()
	build_agx_bilinear(mut a, source)
	a.land(not_bilinear)
	a.pop(1)
	a.land(not_scaled)
	a.pop(1)

	// Loaded pixels become the source color: red and blue exchanged when the
	// destination wants it, and the unused byte masked.
	a.if_not(gr(kr_op), imm(gpu_op_mask), .ueq)
	a.field(gr(kr_t), gr(kr_p), 16, 8)
	a.and(gr(kr_u), gr(kr_p), gr(kr_g_mask))
	a.and(gr(kr_v), gr(kr_p), imm(255))
	a.shl(gr(kr_v), gr(kr_v), 16)
	a.or(gr(kr_t), gr(kr_t), gr(kr_u))
	a.or(gr(kr_t), gr(kr_t), gr(kr_v))
	a.field(gr(kr_u), gr(kr_c0), 8, 1)
	a.select(gr(kr_p), gr(kr_u), imm(0), .ueq, gr(kr_p), gr(kr_t))
	a.and(gr(kr_s), gr(kr_p), gr(kr_c0 + 3))
	a.pop(1)
	a.land(solid)
	a.pop(1)

	// blend() of cpu.v.
	a.isub(gr(kr_t), imm(255), gr(kr_a))
	a.and(gr(kr_u), gr(kr_s), gr(kr_rb_mask))
	a.imad(gr(kr_u), gr(kr_u), gr(kr_a), gr(kr_rb_round))
	a.and(gr(kr_v), gr(kr_color), gr(kr_rb_mask))
	a.imad(gr(kr_u), gr(kr_v), gr(kr_t), gr(kr_u))
	a.and(gr(kr_p), gr(kr_s), gr(kr_g_mask))
	a.imad(gr(kr_p), gr(kr_p), gr(kr_a), gr(kr_g_round))
	a.and(gr(kr_v), gr(kr_color), gr(kr_g_mask))
	a.imad(gr(kr_p), gr(kr_v), gr(kr_t), gr(kr_p))
	a.shr(gr(kr_v), gr(kr_u), 8)
	a.and(gr(kr_v), gr(kr_v), gr(kr_rb_mask))
	a.iadd(gr(kr_u), gr(kr_u), gr(kr_v))
	a.shr(gr(kr_u), gr(kr_u), 8)
	a.and(gr(kr_u), gr(kr_u), gr(kr_rb_mask))
	a.shr(gr(kr_v), gr(kr_p), 8)
	a.and(gr(kr_v), gr(kr_v), gr(kr_g_mask))
	a.iadd(gr(kr_p), gr(kr_p), gr(kr_v))
	a.shr(gr(kr_p), gr(kr_p), 8)
	a.and(gr(kr_p), gr(kr_p), gr(kr_g_mask))
	a.or(gr(kr_u), gr(kr_u), gr(kr_p))
	a.select(gr(kr_u), gr(kr_a), imm(0), .ueq, gr(kr_color), gr(kr_u))
	a.select(gr(kr_color), gr(kr_a), imm(254), .ugt, gr(kr_s), gr(kr_u))

	a.land(outside)
	a.pop(2)
	a.iadd(gr(kr_i), gr(kr_i), imm(1))
	a.while_(gr(kr_i), gr(kr_end), .ult)
	a.jump_if_any(loop)
	a.pop(1)
	a.store(gr(kr_color), 1, u64_(agx_uniform_dst), gr(kr_dst_index), agx_format_i32)
	a.land(done)
	a.pop(2)
	a.finish()
	if a.failed != '' {
		return error('gfx: AGX kernel: ${a.failed}')
	}
	return AgxKernel{
		code:      a.code
		registers: a.registers
	}
}

// One coordinate of a bilinear sample in 16.16 fixed point, pinned to the
// source's last pixel at the target's last. `position` becomes the source
// pixel, `next` its neighbour and `fraction` the 8-bit way between them.
fn build_agx_axis(mut a AgxAsm, position int, step int, source_last int, target_last int, next int, fraction int) {
	a.imad(gr(kr_u), gr(position), gr(step), imm(0))
	a.shl(gr(kr_v), gr(source_last), 16)
	a.select(gr(kr_u), gr(position), gr(target_last), .ueq, gr(kr_v), gr(kr_u))
	a.field(gr(fraction), gr(kr_u), 8, 8)
	a.shr(gr(position), gr(kr_u), 16)
	a.iadd(gr(next), gr(position), imm(1))
	a.select(gr(next), gr(next), gr(source_last), .ugt, gr(source_last), gr(next))
}

fn build_agx_bilinear(mut a AgxAsm, source AgxOperand) {
	// Words 11 and 13 hold the last source and target pixel of both axes.
	a.field(gr(kr_red), gr(kr_c8 + 3), 0, 16)
	a.field(gr(kr_green), gr(kr_c12 + 1), 0, 16)
	build_agx_axis(mut a, kr_sx, kr_c8 + 2, kr_red, kr_green, kr_t, kr_fx)
	a.shr(gr(kr_red), gr(kr_c8 + 3), 16)
	a.shr(gr(kr_green), gr(kr_c12 + 1), 16)
	build_agx_axis(mut a, kr_sy, kr_c12, kr_red, kr_green, kr_blue, kr_fy)
	// The four neighbours: kr_t and kr_blue are the next column and row.
	a.imad(gr(kr_index), gr(kr_sy), gr(kr_c8), gr(kr_sx))
	a.load(gr(kr_px0), 1, source, gr(kr_index), agx_format_i32)
	a.imad(gr(kr_index), gr(kr_sy), gr(kr_c8), gr(kr_t))
	a.load(gr(kr_px0 + 1), 1, source, gr(kr_index), agx_format_i32)
	a.imad(gr(kr_index), gr(kr_blue), gr(kr_c8), gr(kr_sx))
	a.load(gr(kr_px0 + 2), 1, source, gr(kr_index), agx_format_i32)
	a.imad(gr(kr_index), gr(kr_blue), gr(kr_c8), gr(kr_t))
	a.load(gr(kr_px0 + 3), 1, source, gr(kr_index), agx_format_i32)
	a.wait()
	// Their weights, which add up to 65536.
	a.mov_imm(gr(kr_t), 256)
	a.isub(gr(kr_u), gr(kr_t), gr(kr_fx))
	a.isub(gr(kr_v), gr(kr_t), gr(kr_fy))
	a.imad(gr(kr_w), gr(kr_u), gr(kr_v), imm(0))
	a.imad(gr(kr_w + 1), gr(kr_fx), gr(kr_v), imm(0))
	a.imad(gr(kr_w + 2), gr(kr_u), gr(kr_fy), imm(0))
	a.imad(gr(kr_w + 3), gr(kr_fx), gr(kr_fy), imm(0))
	for channel, sum in [kr_blue, kr_green, kr_red] {
		a.mov(gr(sum), gr(kr_g_round)) // 32768, the rounding half
		for i in 0 .. 4 {
			a.field(gr(kr_t), gr(kr_px0 + i), 8 * channel, 8)
			a.imad(gr(sum), gr(kr_t), gr(kr_w + i), gr(sum))
		}
		a.shr(gr(sum), gr(sum), 16)
	}
	a.shl(gr(kr_red), gr(kr_red), 16)
	a.shl(gr(kr_green), gr(kr_green), 8)
	a.or(gr(kr_p), gr(kr_red), gr(kr_green))
	a.or(gr(kr_p), gr(kr_p), gr(kr_blue))
}
