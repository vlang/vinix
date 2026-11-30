// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

// An assembler for the Apple GPU's shader core (the G13 of the M1), with the
// instructions gfx's kernels need and no others. There is no compiler: a
// kernel is a V function that calls these methods in order.
//
// A shader has 16-bit register halves; gr(n) is the 32-bit register made of
// halves 2n and 2n+1. r0's low half is the execution stack's counter: a thread
// runs an instruction only while it is zero, and the if, while and pop
// instructions below are arithmetic on it. Loads complete asynchronously and
// must be waited for.
module gfx

enum AgxOperandKind as u8 {
	register
	uniform
	immediate
}

struct AgxOperand {
	kind AgxOperandKind
	// The first register or uniform half, or the immediate's value.
	index int
	size  int = 32
}

// gr is the 32-bit register n.
fn gr(n int) AgxOperand {
	return AgxOperand{
		index: 2 * n
	}
}

// gr64 is the 64-bit register made of gr(n) and gr(n+1); n must be even where an
// ALU instruction writes it.
fn gr64(n int) AgxOperand {
	return AgxOperand{
		index: 2 * n
		size:  64
	}
}

// gr16 is the 16-bit register half n.
fn gr16(n int) AgxOperand {
	return AgxOperand{
		index: n
		size:  16
	}
}

// u64_ is the 64-bit uniform that starts at half n.
fn u64_(n int) AgxOperand {
	return AgxOperand{
		kind:  .uniform
		index: n
		size:  64
	}
}

// imm is an 8-bit immediate.
fn imm(value int) AgxOperand {
	return AgxOperand{
		kind:  .immediate
		index: value
		size:  16
	}
}

// How an integer comparison reads its operands; .ult is unsigned less-than.
enum AgxCondition as u8 {
	ueq = 0
	ult = 1
	ugt = 2
}

// Special registers.
const agx_sr_grid_x = 80
const agx_sr_grid_y = 81
const agx_sr_grid_z = 82

// Memory formats of a load or store: the width of one element.
const agx_format_i8 = u64(0)
const agx_format_i32 = u64(2)

// Truth tables of the one bitwise instruction.
const agx_and = u64(0x8)
const agx_or = u64(0xe)
const agx_xor = u64(0x6)
const agx_mov = u64(0xa)

struct AgxAsm {
mut:
	code []u8
	// The most 32-bit registers any instruction touches, for the USC state.
	registers int
	failed    string
}

// A label is a byte offset. A forward jump is patched when its target is known.
type AgxLabel = int

fn (mut a AgxAsm) fail(what string) {
	if a.failed == '' {
		a.failed = what
	}
}

fn (mut a AgxAsm) touch(o AgxOperand, count int) {
	if o.kind == .register {
		last := (o.index + count * o.size / 16 + 1) / 2
		if last > a.registers {
			a.registers = last
		}
	}
}

fn (mut a AgxAsm) emit(raw u64, bytes int) {
	for i in 0 .. bytes {
		a.code << u8(raw >> (8 * u64(i)))
	}
}

// An ALU destination: bits 0..7 of the result go at bit 7 of the instruction,
// the rest in its extension.
fn (mut a AgxAsm) alu_dst(o AgxOperand) u64 {
	a.touch(o, 1)
	if o.kind != .register || (o.size >= 32 && o.index & 1 != 0)
		|| (o.size == 64 && o.index & 3 != 0) {
		a.fail('bad ALU destination')
	}
	mut value := u64(o.index) << 2
	if o.size >= 32 {
		value |= 2
	}
	if o.size == 64 {
		value |= 4
	}
	return value
}

// An ALU source: ten bits in place and two in the extension.
fn (mut a AgxAsm) alu_src(o AgxOperand) u64 {
	a.touch(o, 1)
	index := u64(o.index)
	match o.kind {
		.immediate {
			if o.index < 0 || o.index > 255 {
				a.fail('ALU immediate out of range')
			}
			return (index & 63) | (index >> 6) << 10
		}
		.uniform {
			mut value := (index & 63) | u64(1) << 8 | ((index >> 6) & 3) << 10
			if index & 0x100 != 0 {
				value |= 1 << 6
			}
			if o.size == 32 {
				value |= 1 << 7
			}
			return value
		}
		.register {
			// Hint 1: the register is used again.
			size := if o.size == 64 {
				u64(3)
			} else if o.size == 32 {
				u64(2)
			} else {
				u64(0)
			}
			return (index & 63) | u64(1) << 6 | size << 8 | ((index >> 6) & 3) << 10
		}
	}
}

// The selected operands of a compare-and-select, which take the destination's
// size.
fn (mut a AgxAsm) select_src(o AgxOperand) u64 {
	a.touch(o, 1)
	index := u64(o.index)
	if o.kind == .immediate {
		return (index & 63) | u64(4) << 6 | (index >> 6) << 10
	}
	if o.kind != .register {
		a.fail('select source must be a register or an immediate')
	}
	return (index & 63) | u64(1) << 6 | ((index >> 6) & 3) << 10
}

// Destination and source extension bits, two each, from the top down.
fn agx_extension(dst u64, s0 u64, s1 u64, s2 u64, s3 u64) u64 {
	return (dst >> 8) << 12 | (s0 >> 10) << 10 | (s1 >> 10) << 8 | (s2 >> 10) << 6 | (s3 >> 10) << 4
}

// mov_imm puts a 32-bit constant in a register.
fn (mut a AgxAsm) mov_imm(dst AgxOperand, value u32) {
	d := a.alu_dst(dst)
	mut raw := u64(0x62) | (d & 0xff) << 7 | u64(value) << 16
	extension := (d >> 8) << 12
	mut length := if dst.size == 16 { 4 } else { 6 }
	if dst.size == 16 && value > 0xffff {
		a.fail('16-bit immediate out of range')
	}
	if extension != 0 {
		raw |= 1 << 15
		length += 2
		raw |= extension << u64((length - 2) * 8)
	}
	a.emit(raw, length)
}

fn (mut a AgxAsm) bitop(dst AgxOperand, x AgxOperand, y AgxOperand, table u64) {
	d := a.alu_dst(dst)
	sx := a.alu_src(x)
	sy := a.alu_src(y)
	raw := u64(0x7e) | (d & 0xff) << 7 | (sx & 0x3ff) << 16 | (sy & 0x3ff) << 28 | (table & 3) << 26 | (table >> 2) << 38 | agx_extension(d, sx, sy, 0, 0) << 32
	a.emit(raw, 6)
}

fn (mut a AgxAsm) and(dst AgxOperand, x AgxOperand, y AgxOperand) {
	a.bitop(dst, x, y, agx_and)
}

fn (mut a AgxAsm) or(dst AgxOperand, x AgxOperand, y AgxOperand) {
	a.bitop(dst, x, y, agx_or)
}

fn (mut a AgxAsm) mov(dst AgxOperand, x AgxOperand) {
	a.bitop(dst, x, imm(0), agx_mov)
}

// iadd is dst = x + y, or x - y when negate is set.
fn (mut a AgxAsm) add_with(dst AgxOperand, x AgxOperand, y AgxOperand, negate bool) {
	d := a.alu_dst(dst)
	sx := a.alu_src(x)
	sy := a.alu_src(y)
	mut raw := u64(0x0e) | (d & 0xff) << 7 | (sx & 0x3ff) << 16 | (sy & 0x3ff) << 28 | agx_extension(d, sx, sy, 0, 0) << 32
	if negate {
		raw |= 1 << 27
	}
	a.emit(raw, 8)
}

fn (mut a AgxAsm) iadd(dst AgxOperand, x AgxOperand, y AgxOperand) {
	a.add_with(dst, x, y, false)
}

fn (mut a AgxAsm) isub(dst AgxOperand, x AgxOperand, y AgxOperand) {
	a.add_with(dst, x, y, true)
}

// imad is dst = x * y + z, all unsigned. A 64-bit dst keeps the whole product.
fn (mut a AgxAsm) imad(dst AgxOperand, x AgxOperand, y AgxOperand, z AgxOperand) {
	d := a.alu_dst(dst)
	sx := a.alu_src(x)
	sy := a.alu_src(y)
	sz := a.alu_src(z)
	raw := u64(0x1e) | (d & 0xff) << 7 | (sx & 0x3ff) << 16 | (sy & 0x3ff) << 28 | (sz & 0x3ff) << 40 | agx_extension(d, sx, sy, sz, 0) << 48
	a.emit(raw, 8)
}

fn (mut a AgxAsm) bitfield(dst AgxOperand, x AgxOperand, y AgxOperand, shift int, width int, extract bool) {
	if shift < 0 || shift > 31 || width < 0 || width > 31 {
		a.fail('bitfield out of range')
	}
	d := a.alu_dst(dst)
	sx := a.alu_src(x)
	sy := a.alu_src(y)
	sc := a.alu_src(imm(shift))
	m := u64(width)
	mut raw := u64(0x2e) | (d & 0xff) << 7 | (sx & 0x3ff) << 16 | (sy & 0x3ff) << 28 | (sc & 0x3ff) << 40 | (m & 3) << 38 | ((m >> 2) & 3) << 50 | (m >> 4) << 63 | agx_extension(d, sx, sy, sc, 0) << 48
	if extract {
		raw |= 1 << 15
	}
	a.emit(raw, 8)
}

// shl is dst = x << shift.
fn (mut a AgxAsm) shl(dst AgxOperand, x AgxOperand, shift int) {
	a.bitfield(dst, imm(0), x, shift, 0, false)
}

// shr is dst = x >> shift.
fn (mut a AgxAsm) shr(dst AgxOperand, x AgxOperand, shift int) {
	a.bitfield(dst, imm(0), x, shift, 0, true)
}

// field is dst = (x >> shift) & (1 << width) - 1.
fn (mut a AgxAsm) field(dst AgxOperand, x AgxOperand, shift int, width int) {
	a.bitfield(dst, imm(0), x, shift, width, true)
}

// select is dst = x <condition> y ? yes : no.
fn (mut a AgxAsm) select(dst AgxOperand, x AgxOperand, y AgxOperand, condition AgxCondition, yes AgxOperand, no AgxOperand) {
	d := a.alu_dst(dst)
	sx := a.alu_src(x)
	sy := a.alu_src(y)
	syes := a.select_src(yes)
	sno := a.select_src(no)
	mut raw := u64(0x12) | (d & 0xff) << 7 | (sx & 0x3ff) << 16 | (sy & 0x3ff) << 28 | (syes & 0x3ff) << 40 | (sno & 0x3ff) << 52 | u64(condition) << 61
	extension := agx_extension(d, sx, sy, syes, sno)
	if extension != 0 {
		raw |= 1 << 15
	}
	a.emit(raw, 8)
	if extension != 0 {
		a.emit(extension, 2)
	}
}

fn (mut a AgxAsm) get_sr(dst AgxOperand, register int) {
	d := a.alu_dst(dst)
	sr := u64(register)
	raw := u64(0x72) | (d & 0xff) << 7 | (sr & 63) << 16 | (sr >> 6) << 26 | (d >> 8) << 28
	a.emit(raw, 4)
}

fn (mut a AgxAsm) memory(store bool, value AgxOperand, count int, base AgxOperand, index AgxOperand, format u64) {
	a.touch(value, count)
	if value.kind != .register || value.index & 1 != 0 || base.size != 64 || base.index & 1 != 0
		|| base.index >= 0x100 || count < 1 || count > 4 {
		a.fail('bad memory operand')
	}
	v := u64(value.index)
	b := u64(base.index)
	i := u64(index.index)
	mut raw := u64(if store { 0x45 } else { 0x05 }) | (format & 7) << 7 | (v & 63) << 10 | (b & 15) << 16 | (i & 15) << 20 | u64(1) << 26 | ((i >> 4) & 15) << 32 | ((b >> 4) & 15) << 36 | ((v >> 6) & 3) << 40 | u64(4) << 44 | u64(1) << 47 | (format >> 3) << 48 | u64(1) << 49 | u64((1 << count) - 1) << 52 | (i >> 8) << 56
	if index.kind == .immediate {
		raw |= 1 << 24
	} else {
		if index.kind != .register || index.size != 32 || index.index & 1 != 0 {
			a.fail('bad memory index')
		}
		// The index register is unsigned.
		raw |= 1 << 25
	}
	if base.kind == .uniform {
		raw |= 1 << 27
	}
	a.emit(raw, 8)
}

// load starts reading `count` consecutive elements at base + index elements
// into 32-bit registers from value on. wait() completes it.
fn (mut a AgxAsm) load(value AgxOperand, count int, base AgxOperand, index AgxOperand, format u64) {
	a.memory(false, value, count, base, index, format)
}

fn (mut a AgxAsm) store(value AgxOperand, count int, base AgxOperand, index AgxOperand, format u64) {
	a.memory(true, value, count, base, index, format)
}

// wait blocks until the loads started so far have written their registers.
fn (mut a AgxAsm) wait() {
	a.emit(0x38, 2)
}

// ── Control flow ───────────────────────────────────────────────────

// begin_control_flow clears the execution counter; it comes before the first
// if.
fn (mut a AgxAsm) begin_control_flow() {
	a.mov_imm(gr16(0), 0)
}

fn (mut a AgxAsm) mask_compare(op u64, x AgxOperand, y AgxOperand, condition AgxCondition, invert bool, n int) {
	sx := a.alu_src(x)
	sy := a.alu_src(y)
	mut raw := u64(0x52) | op << 9 | u64(n) << 11 | u64(condition) << 13 | (sx & 0x3ff) << 16 | (sy & 0x3ff) << 28 | agx_extension(0, sx, sy, 0, 0) << 32
	if invert {
		raw |= 1 << 8
	}
	a.emit(raw, 6)
}

// if_ leaves running only the threads for which x <condition> y. Threads
// stopped already count one deeper. Every if_ needs a pop.
fn (mut a AgxAsm) if_(x AgxOperand, y AgxOperand, condition AgxCondition) {
	a.mask_compare(0, x, y, condition, false, 1)
}

// if_not is if_ with the condition inverted.
fn (mut a AgxAsm) if_not(x AgxOperand, y AgxOperand, condition AgxCondition) {
	a.mask_compare(0, x, y, condition, true, 1)
}

// push counts the stopped threads one deeper and changes nothing for the
// running ones: the start of a loop.
fn (mut a AgxAsm) push() {
	a.mask_compare(0, imm(0), imm(0), .ueq, false, 1)
}

// while_ stops the running threads for which the condition is false, at the
// end of a loop's body.
fn (mut a AgxAsm) while_(x AgxOperand, y AgxOperand, condition AgxCondition) {
	a.mask_compare(2, x, y, condition, false, 1)
}

// pop undoes `levels` ifs or pushes.
fn (mut a AgxAsm) pop(levels int) {
	if levels < 1 || levels > 3 {
		a.fail('pop out of range')
	}
	a.emit(u64(0x52) | u64(3) << 9 | u64(levels) << 11, 6)
}

fn (a &AgxAsm) here() AgxLabel {
	return AgxLabel(a.code.len)
}

// jump_if_none skips ahead when no thread of the group is running; the
// returned jump is given its target by land().
fn (mut a AgxAsm) jump_if_none() AgxLabel {
	at := a.here()
	a.emit(0xc020, 6)
	return at
}

// jump_if_any goes back to `target` while any thread of the group is running.
fn (mut a AgxAsm) jump_if_any(target AgxLabel) {
	offset := u32(i32(int(target) - int(a.here())))
	a.emit(u64(0xc000) | u64(offset) << 16, 6)
}

fn (mut a AgxAsm) land(jump AgxLabel) {
	offset := u32(int(a.here()) - int(jump))
	for i in 0 .. 4 {
		a.code[int(jump) + 2 + i] = u8(offset >> (8 * u32(i)))
	}
}

// finish ends the shader, with the trap padding the hardware's instruction
// prefetch expects after it.
fn (mut a AgxAsm) finish() {
	a.emit(0x88, 2)
	for _ in 0 .. 8 {
		a.emit(0x08, 2)
	}
}
