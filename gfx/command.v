// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module gfx

// What a command does. Each is defined exactly in cpu.v.
enum Op as u8 {
	fill
	blend
	copy
	scale
	mask
	image
}

// The command clears the unused byte of every pixel it writes.
const flag_opaque = u8(1)

// Surface is all an executor needs to know about a texture: where it is, how
// far apart its rows are and how its pixels are laid out. Commands keep this
// rather than a pointer to the Texture, so a texture description can live on
// the caller's stack.
struct Surface {
	data   voidptr
	stride int
	format Format
	// The same memory as the GPU sees it, or zero where it does not.
	gpu_address u64
}

fn surface_of(t &Texture) Surface {
	return Surface{
		data:        t.data
		stride:      t.stride
		format:      t.format
		gpu_address: t.gpu_address
	}
}

// Command is one recorded operation, already clipped: `clip` is exactly the
// destination pixels it writes. For copy and mask, the source pixel for
// clip.x, clip.y is source.x, source.y. A scale maps all of `source` onto
// all of `target`, of which it writes only `clip`.
struct Command {
mut:
	op     Op
	filter Filter
	flags  u8
	alpha  u8
	color  u32
	dst    Surface
	src    Surface
	clip   Rect
	target Rect
	source Rect
}

// How many commands a buffer holds before it submits what it has: a few where
// the CPU executes them, a whole frame's worth where a GPU does.
pub const command_capacity = 64
pub const gpu_command_capacity = 4096

// CommandBuffer records drawing for its device. Recording never allocates:
// a full buffer is submitted and recording carries on. Rectangles are clipped
// to the destination and to the scissor while they are recorded.
//
// Colors are 0xRRGGBB whatever the destination's format; alpha and mask
// coverage are 0..255.
@[heap]
pub struct CommandBuffer {
mut:
	device   &Device  = unsafe { nil }
	commands &Command = unsafe { nil }
	capacity int
	count    int
	// Only with a GPU: the one texture the recorded commands draw into, and
	// how many pixels they write.
	target        Surface
	target_width  int
	target_height int
	pixels        i64
	scissor   Rect
	scissored bool
	invalid   int
	problem   string
pub mut:
	// Commands recorded since the buffer was made, for statistics.
	recorded u64
}

// new_command_buffer makes a reusable command buffer. It is empty again after
// each commit.
pub fn (mut d Device) new_command_buffer() &CommandBuffer {
	capacity := if d.info.gpu_execution { gpu_command_capacity } else { command_capacity }
	return &CommandBuffer{
		device:   d
		capacity: capacity
		commands: unsafe { &Command(malloc(capacity * int(sizeof(Command)))) }
	}
}

// free releases the buffer itself. Commit it first: recorded work is dropped.
pub fn (mut cb CommandBuffer) free() {
	unsafe {
		free(cb.commands)
		free(cb)
	}
}

// set_scissor limits the following commands to r, in destination pixels.
pub fn (mut cb CommandBuffer) set_scissor(r Rect) {
	cb.scissor = r
	cb.scissored = true
}

pub fn (mut cb CommandBuffer) clear_scissor() {
	cb.scissored = false
}

// pending is the number of recorded commands not yet submitted.
pub fn (cb &CommandBuffer) pending() int {
	return cb.count
}

fn (mut cb CommandBuffer) reject(problem string) {
	if cb.invalid == 0 {
		cb.problem = problem
	}
	cb.invalid++
}

fn (cb &CommandBuffer) destination_bounds(t &Texture) Rect {
	bounds := t.bounds()
	return if cb.scissored { bounds.intersect(cb.scissor) } else { bounds }
}

@[inline]
fn (mut cb CommandBuffer) push(dst &Texture, command Command) {
	if cb.device.info.gpu_execution {
		cb.push_gpu(dst, command)
		return
	}
	if cb.count == cb.capacity {
		cb.submit()
	}
	unsafe {
		cb.commands[cb.count] = command
	}
	cb.count++
	cb.recorded++
}

// fill sets every pixel of r to color.
pub fn (mut cb CommandBuffer) fill(dst &Texture, r Rect, color u32) {
	if !dst.is_valid() {
		cb.reject('fill into an invalid texture')
		return
	}
	clip := r.intersect(cb.destination_bounds(dst))
	if clip.is_empty() {
		return
	}
	cb.push(dst, Command{
		op:    .fill
		color: color
		dst:   surface_of(dst)
		clip:  clip
	})
}

// blend_fill mixes color over r at the given alpha: 255 is a fill, 0 does
// nothing.
pub fn (mut cb CommandBuffer) blend_fill(dst &Texture, r Rect, color u32, alpha u32) {
	if alpha == 0 {
		return
	}
	if alpha >= 255 {
		cb.fill(dst, r, color)
		return
	}
	if !dst.is_valid() || dst.format == .a8 {
		cb.reject('blend_fill needs a 32-bit destination')
		return
	}
	clip := r.intersect(cb.destination_bounds(dst))
	if clip.is_empty() {
		return
	}
	cb.push(dst, Command{
		op:    .blend
		alpha: u8(alpha)
		color: color
		dst:   surface_of(dst)
		clip:  clip
	})
}

fn formats_copy(src Format, dst Format) bool {
	if src == .a8 || dst == .a8 {
		return src == dst
	}
	return true
}

// The destination rectangle of a source-aligned operation, clipped, and the
// source pixel that lands on its top-left corner.
fn (cb &CommandBuffer) aligned(src &Texture, from Rect, dst &Texture, x int, y int) (Rect, Rect) {
	inside := from.intersect(src.bounds())
	if inside.is_empty() {
		return Rect{}, Rect{}
	}
	placed := Rect{x + inside.x - from.x, y + inside.y - from.y, inside.w, inside.h}
	clip := placed.intersect(cb.destination_bounds(dst))
	if clip.is_empty() {
		return Rect{}, Rect{}
	}
	source := Rect{inside.x + clip.x - placed.x, inside.y + clip.y - placed.y, clip.w, clip.h}
	return clip, source
}

fn (mut cb CommandBuffer) copy_with(src &Texture, from Rect, dst &Texture, x int, y int, flags u8) {
	if !src.is_valid() || !dst.is_valid() || !formats_copy(src.format, dst.format) {
		cb.reject('copy between incompatible textures')
		return
	}
	clip, source := cb.aligned(src, from, dst, x, y)
	if clip.is_empty() {
		return
	}
	cb.push(dst, Command{
		op:     .copy
		flags:  flags
		dst:    surface_of(dst)
		src:    surface_of(src)
		clip:   clip
		source: source
	})
}

// copy puts the pixels of `from` in src at (x, y) in dst. Between the two
// 32-bit formats it swaps red and blue and clears the unused byte; within one
// format the bits are copied as they are. Source and destination may be the
// same texture and may overlap.
pub fn (mut cb CommandBuffer) copy(src &Texture, from Rect, dst &Texture, x int, y int) {
	cb.copy_with(src, from, dst, x, y, 0)
}

// copy_opaque is copy that also clears the unused byte, for sources that
// leave garbage there, such as X11 and client window surfaces.
pub fn (mut cb CommandBuffer) copy_opaque(src &Texture, from Rect, dst &Texture, x int, y int) {
	cb.copy_with(src, from, dst, x, y, flag_opaque)
}

fn (mut cb CommandBuffer) scale_with(src &Texture, from Rect, dst &Texture, to Rect, filter Filter,
	flags u8) {
	if !src.is_valid() || !dst.is_valid() || src.format == .a8 || dst.format == .a8 {
		cb.reject('scale needs 32-bit textures')
		return
	}
	if from.is_empty() || to.is_empty() || from.intersect(src.bounds()) != from {
		cb.reject('scale source outside its texture')
		return
	}
	clip := to.intersect(cb.destination_bounds(dst))
	if clip.is_empty() {
		return
	}
	cb.push(dst, Command{
		op:     .scale
		filter: filter
		flags:  flags
		dst:    surface_of(dst)
		src:    surface_of(src)
		clip:   clip
		target: to
		source: from
	})
}

// scale maps `from` in src onto `to` in dst. Nearest keeps the source bits;
// bilinear blends the four neighbours with 8-bit weights, pins the last row
// and column to the source's last, and writes opaque pixels.
pub fn (mut cb CommandBuffer) scale(src &Texture, from Rect, dst &Texture, to Rect, filter Filter) {
	cb.scale_with(src, from, dst, to, filter, 0)
}

// scale_opaque is scale that also clears the unused byte.
pub fn (mut cb CommandBuffer) scale_opaque(src &Texture, from Rect, dst &Texture, to Rect,
	filter Filter) {
	cb.scale_with(src, from, dst, to, filter, flag_opaque)
}

// mask mixes color into dst through an a8 coverage mask placed at (x, y),
// such as a run of glyphs. alpha scales the coverage; 255 uses it as it is.
pub fn (mut cb CommandBuffer) mask(mask &Texture, from Rect, dst &Texture, x int, y int, color u32,
	alpha u32) {
	if alpha == 0 {
		return
	}
	if !mask.is_valid() || !dst.is_valid() || mask.format != .a8 || dst.format == .a8 {
		cb.reject('mask needs an a8 mask and a 32-bit destination')
		return
	}
	clip, source := cb.aligned(mask, from, dst, x, y)
	if clip.is_empty() {
		return
	}
	cb.push(dst, Command{
		op:     .mask
		alpha:  u8(if alpha > 255 { u32(255) } else { alpha })
		color:  color
		dst:    surface_of(dst)
		src:    surface_of(mask)
		clip:   clip
		source: source
	})
}

// image mixes `from` in src over dst with its top-left corner at (x, y). Each
// source pixel is 0xAARRGGBB in the source's format: its alpha is the coverage
// its color is mixed in at. 255 replaces the pixel and 0 leaves it alone.
pub fn (mut cb CommandBuffer) image(src &Texture, from Rect, dst &Texture, x int, y int) {
	if !src.is_valid() || !dst.is_valid() || src.format == .a8 || dst.format == .a8 {
		cb.reject('image needs 32-bit textures')
		return
	}
	clip, source := cb.aligned(src, from, dst, x, y)
	if clip.is_empty() {
		return
	}
	cb.push(dst, Command{
		op:     .image
		dst:    surface_of(dst)
		src:    surface_of(src)
		clip:   clip
		source: source
	})
}

// submit hands the recorded commands to the backend and waits for them.
fn (mut cb CommandBuffer) submit() {
	if cb.count == 0 {
		return
	}
	mut device := cb.device
	device.submitted++
	if device.info.gpu_execution {
		cb.submit_gpu()
	} else {
		for i in 0 .. cb.count {
			execute(unsafe { &cb.commands[i] })
		}
	}
	device.completed = device.submitted
	cb.count = 0
	cb.pixels = 0
}

// flush executes what has been recorded and waits for it, so that the program
// may read or write the destination itself. Unlike commit it keeps scratch
// textures and the scissor.
pub fn (mut cb CommandBuffer) flush() {
	cb.submit()
}

// commit submits everything recorded and returns the fence of that work. It
// fails if any command was invalid; the valid ones still run. Scratch textures
// are no longer valid afterwards.
pub fn (mut cb CommandBuffer) commit() !Fence {
	cb.submit()
	mut device := cb.device
	device.reset_scratch()
	fence := Fence{
		device: cb.device
		value:  cb.device.submitted
	}
	if cb.invalid > 0 {
		count := cb.invalid
		problem := cb.problem
		cb.invalid = 0
		cb.problem = ''
		return error('gfx: ${count} invalid command(s) dropped, first: ${problem}')
	}
	return fence
}
