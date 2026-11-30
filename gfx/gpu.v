// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

// What every GPU backend shares: recording for a GPU, the memory commands read
// from, and handing a batch to the hardware.
//
// A recorded command's source has to stay as it was until the batch runs, and
// has to be somewhere the GPU can read. A texture of the device is both. Any
// other memory -- a window's surface, a glyph, an icon -- is copied into scratch
// memory while it is recorded, only the part the command reads.
//
// Small batches run on the CPU over the same memory: waking the GPU for a
// blinking caret takes longer than drawing it. The pixels are the same either
// way.
module gfx

// GpuMemory is a block of memory the CPU and the GPU share.
struct GpuMemory {
	cpu     voidptr
	address u64
	bytes   u64
	handle  u32
}

struct ScratchChunk {
mut:
	memory GpuMemory
	used   u64
}

// A batch that writes fewer pixels than this is drawn by the CPU.
pub const gpu_min_pixels = i64(32768)

const scratch_chunk_bytes = u64(4) << 20
// Scratch memory kept from frame to frame; more is given back.
const scratch_keep_bytes = u64(32) << 20

// How long the GPU may take over one batch. A frame takes milliseconds.
const gpu_timeout_ms = 2000

struct GpuState {
mut:
	plan    GpuPlan
	program GpuMemory
	scratch []ScratchChunk
	// The chunk being filled; those before it are full.
	chunk int
	// A batch failed or did not finish. Nothing more is sent to the GPU.
	lost        bool
	lost_reason string
	gpu_batches u64
	cpu_batches u64
}

// GpuStatistics is what a GPU device has done since it was opened.
pub struct GpuStatistics {
pub:
	// Batches executed by the GPU, and by the CPU because they were small.
	gpu_batches   u64
	cpu_batches   u64
	scratch_bytes u64
}

pub fn (d &Device) statistics() GpuStatistics {
	mut bytes := u64(0)
	for chunk in d.gpu.scratch {
		bytes += chunk.memory.bytes
	}
	return GpuStatistics{
		gpu_batches:   d.gpu.gpu_batches
		cpu_batches:   d.gpu.cpu_batches
		scratch_bytes: bytes
	}
}

// is_lost reports that the GPU failed a batch. The device keeps working, with
// the CPU executing everything, but pixels of the failed batch may be missing:
// redraw.
pub fn (d &Device) is_lost() bool {
	return d.gpu.lost
}

pub fn (d &Device) lost_reason() string {
	return d.gpu.lost_reason
}

fn (mut d Device) allocate(bytes u64) !GpuMemory {
	match d.info.backend {
		.agx { return d.agx.allocate(bytes, false) }
		.mesa { return d.gl.allocate(bytes) }
		.cpu {
			// A recording device: ordinary memory, at the address it has.
			data := unsafe { malloc(int(bytes)) }
			return GpuMemory{
				cpu:     data
				address: u64(data)
				bytes:   bytes
			}
		}
	}
}

fn (mut d Device) release(memory GpuMemory) {
	match d.info.backend {
		.agx { d.agx.release(memory) }
		.mesa { d.gl.release(memory) }
		.cpu { unsafe { free(memory.cpu) } }
	}
}

// scratch_memory finds room for `bytes` of scratch.
fn (mut d Device) scratch_memory(bytes u64) ?(voidptr, u64) {
	need := (bytes + 63) & ~u64(63)
	for d.gpu.chunk < d.gpu.scratch.len {
		mut chunk := &d.gpu.scratch[d.gpu.chunk]
		if chunk.memory.bytes - chunk.used >= need {
			at := chunk.used
			chunk.used += need
			return unsafe { voidptr(&u8(chunk.memory.cpu) + at) }, chunk.memory.address + at
		}
		d.gpu.chunk++
	}
	size := if need > scratch_chunk_bytes { need } else { scratch_chunk_bytes }
	memory := d.allocate(size) or {
		unsafe { err.free() }
		return none
	}
	d.gpu.scratch << ScratchChunk{
		memory: memory
		used:   need
	}
	d.gpu.chunk = d.gpu.scratch.len - 1
	return memory.cpu, memory.address
}

fn (mut d Device) reset_scratch() {
	mut kept := u64(0)
	mut i := 0
	for i < d.gpu.scratch.len {
		kept += d.gpu.scratch[i].memory.bytes
		if kept > scratch_keep_bytes && i > 0 {
			d.release(d.gpu.scratch[i].memory)
			d.gpu.scratch.delete(i)
			continue
		}
		d.gpu.scratch[i].used = 0
		i++
	}
	d.gpu.chunk = 0
}

// scratch is a texture that lives until the next commit, for pixels the
// program makes itself and then draws from. Its contents are undefined. Only a
// device that executes on a GPU has one, and it may run out.
pub fn (mut cb CommandBuffer) scratch(width int, height int, format Format) ?Texture {
	if !cb.device.info.gpu_execution || width <= 0 || height <= 0 || width > max_texture_side
		|| height > max_texture_side {
		return none
	}
	element := format.bytes_per_element()
	stride := ((width * element + 3) & ~3) / element
	mut device := cb.device
	data, address := device.scratch_memory(u64(stride) * u64(height) * u64(element))?
	return Texture{
		width:       width
		height:      height
		stride:      stride
		format:      format
		storage:     .external
		data:        data
		gpu_address: address
	}
}

// source_row is the row of its source a scale reads for row y of its
// destination, as the executors work it out.
fn (c &Command) source_row(y int) int {
	j := i64(y - c.target.y)
	if c.filter == .nearest {
		return int(j * c.source.h / c.target.h)
	}
	if j + 1 == c.target.h {
		return c.source.h - 1
	}
	step := if c.target.h > 1 { i64(c.source.h - 1) * 65536 / (c.target.h - 1) } else { i64(0) }
	return int((j * step) >> 16)
}

// stage copies the part of a source a command reads into scratch memory and
// points the command there.
fn (mut d Device) stage(mut c Command) bool {
	mut first := c.source.y
	mut last := c.source.y + c.source.h - 1
	if c.op == .scale {
		// Only the rows that land inside the clip. Bilinear reads the row below
		// each as well.
		top := c.source_row(c.clip.y)
		bottom := c.source_row(c.clip.y + c.clip.h - 1) + if c.filter == .bilinear { 1 } else { 0 }
		first = c.source.y + top
		if c.source.y + bottom < last {
			last = c.source.y + bottom
		}
	}
	element := c.src.format.bytes_per_element()
	stride := ((c.source.w * element + 3) & ~3) / element
	rows := last - first + 1
	memory, address := d.scratch_memory(u64(stride) * u64(rows) * u64(element)) or { return false }
	row_bytes := c.source.w * element
	for row in 0 .. rows {
		from := unsafe { &u8(c.src.data) + (i64(first + row) * c.src.stride + c.source.x) * element }
		unsafe { vmemcpy(&u8(memory) + i64(row) * stride * element, from, row_bytes) }
	}
	// Row zero of the source is where it would be had it been copied too.
	above := i64(first - c.source.y) * stride * element
	c.src = Surface{
		data:        unsafe { voidptr(&u8(memory) - above) }
		stride:      stride
		format:      c.src.format
		gpu_address: address - u64(above)
	}
	c.source.x = 0
	c.source.y = 0
	return true
}

// push_gpu records a command for the GPU. What it cannot do -- an a8 or
// unreachable destination, a texture copied onto itself -- the CPU does at
// once, after everything recorded before it.
fn (mut cb CommandBuffer) push_gpu(dst &Texture, command Command) {
	cb.recorded++
	if cb.count > 0 && dst.data != cb.target.data {
		cb.submit()
	}
	mut device := cb.device
	mut c := command
	reads := c.op != .fill && c.op != .blend
	mut on_cpu := dst.gpu_address == 0 || dst.format == .a8
	if reads && !on_cpu {
		start := u64(dst.data)
		end := start + u64(dst.stride) * u64(dst.height) * 4
		if u64(c.src.data) >= start && u64(c.src.data) < end {
			on_cpu = true
		} else if c.op == .scale && !gpu_can_scale(c.target, c.clip) {
			on_cpu = true
		} else if c.src.gpu_address == 0 && !device.stage(mut c) {
			on_cpu = true
		}
	}
	if on_cpu {
		cb.submit()
		execute(&c)
		return
	}
	if cb.count == cb.capacity {
		cb.submit()
	}
	if cb.count == 0 {
		cb.target = surface_of(dst)
		cb.target_width = dst.width
		cb.target_height = dst.height
	}
	unsafe {
		cb.commands[cb.count] = c
	}
	cb.count++
	cb.pixels += i64(c.clip.w) * c.clip.h
}

fn (mut cb CommandBuffer) submit_gpu() {
	mut device := cb.device
	if device.gpu.lost || cb.pixels < gpu_min_pixels || device.info.backend == .cpu {
		device.gpu.cpu_batches++
		cb.execute_all()
		return
	}
	cb.run_on_gpu() or {
		device.gpu.lost = true
		device.gpu.lost_reason = err.msg()
		// The GPU may have done none of it, and from now on does nothing.
		cb.execute_all()
		return
	}
	device.gpu.gpu_batches++
}

fn (mut cb CommandBuffer) execute_all() {
	for i in 0 .. cb.count {
		execute(unsafe { &cb.commands[i] })
	}
}

fn (mut cb CommandBuffer) run_on_gpu() ! {
	mut device := cb.device
	device.gpu.plan.plan(cb.commands, cb.count, cb.target_width, cb.target_height)
	bytes := u64(device.gpu.plan.program_bytes(cb.count))
	if device.gpu.program.bytes < bytes {
		if device.gpu.program.bytes != 0 {
			device.release(device.gpu.program)
			device.gpu.program = GpuMemory{}
		}
		device.gpu.program = device.allocate(bytes + bytes / 2)!
	}
	program := device.gpu.program
	device.gpu.plan.emit(cb.commands, cb.count, cb.target, cb.target_width, cb.target_height,
		program.cpu)
	tiles := device.gpu.plan.tiles
	list := program.address + u64((tiles + 1) * gpu_tile_words * 4)
	words := list + u64(device.gpu.plan.entries * 4)
	match device.info.backend {
		.agx { device.agx.run(cb.target.gpu_address, program.address, list, words, tiles)! }
		.mesa { device.gl.run(cb.target.gpu_address, program.address, list, words, tiles)! }
		.cpu {}
	}
}

// qualify proves the GPU on a small picture before the device is handed out:
// every operation, compared with the CPU pixel for pixel. A device that gets
// one pixel wrong, reports an error or does not answer in time is refused.
fn (mut d Device) qualify() ! {
	w, h := 200, 120
	mut target := d.new_texture(w, h, .xrgb8888)!
	mut image := d.new_texture(40, 30, .xrgb8888)!
	mut mask := d.new_texture(50, 20, .a8)!
	mut reference := []u32{len: w * h, init: u32(index) * 2654435761 & 0xffffff}
	for y in 0 .. h {
		unsafe { vmemcpy(target.row(y), &reference[y * w], w * 4) }
	}
	for y in 0 .. image.height {
		for x in 0 .. image.width {
			unsafe {
				(&u32(image.row(y)))[x] = u32(x * 747796405 + y * 2891336453)
			}
		}
	}
	for y in 0 .. mask.height {
		for x in 0 .. mask.width {
			unsafe {
				(&u8(mask.row(y)))[x] = u8(x * 23 + y * 71)
			}
		}
	}
	mut cpu := new_cpu_device()
	mut expected := wrap(reference.data, w, h, w, .xrgb8888)
	mut failure := ''
	for round in 0 .. 2 {
		mut commands := if round == 0 { cpu.new_command_buffer() } else { d.new_command_buffer() }
		dst := if round == 0 { &expected } else { target }
		commands.fill(dst, Rect{10, 5, 100, 60}, 0x336699)
		commands.blend_fill(dst, Rect{40, 20, 150, 90}, 0xffcc00, 77)
		commands.copy(image, image.bounds(), dst, 3, 70)
		commands.copy_opaque(image, Rect{5, 5, 30, 20}, dst, 60, 80)
		commands.image(image, image.bounds(), dst, 100, 10)
		commands.mask(mask, mask.bounds(), dst, 120, 70, 0x10f0a0, 255)
		commands.mask(mask, mask.bounds(), dst, 20, 40, 0xff2080, 130)
		commands.scale(image, image.bounds(), dst, Rect{140, 4, 57, 43}, .nearest)
		commands.scale(image, Rect{2, 3, 31, 22}, dst, Rect{-20, 90, 160, 90}, .bilinear)
		if round == 0 {
			commands.submit()
		} else {
			commands.run_on_gpu() or { failure = err.msg() }
			commands.count = 0
			commands.pixels = 0
		}
		commands.free()
	}
	if failure == '' {
		for y in 0 .. h {
			if unsafe { vmemcmp(target.row(y), &reference[y * w], w * 4) } != 0 {
				failure = 'row ${y} of the test picture is wrong'
				break
			}
		}
	}
	d.free_texture(mut target)
	d.free_texture(mut image)
	d.free_texture(mut mask)
	unsafe {
		reference.free()
		free(cpu)
	}
	if failure != '' {
		return error('gfx: ${d.info.name} failed its self-test: ${failure}')
	}
}

// probe_submission takes one batch through the kernel driver -- queue, command
// stream, fence, result -- on a device that is not trusted to execute, such as
// the simulated Apple GPU. What the batch drew is not looked at.
pub fn (mut d Device) probe_submission() ! {
	if d.info.backend != .agx || d.info.gpu_execution {
		return error('gfx: only an Apple GPU that does not execute is probed')
	}
	d.agx.start_queue()!
	defer { d.agx.stop_queue() }
	mut target := d.new_texture(64, 64, .xrgb8888)!
	mut commands := d.new_command_buffer()
	commands.fill(target, target.bounds(), 0x336699)
	commands.target = surface_of(target)
	commands.target_width = target.width
	commands.target_height = target.height
	mut problem := ''
	for _ in 0 .. 3 {
		commands.run_on_gpu() or { problem = err.msg() }
	}
	commands.count = 0
	commands.free()
	if d.gpu.program.bytes != 0 {
		d.release(d.gpu.program)
		d.gpu.program = GpuMemory{}
	}
	d.free_texture(mut target)
	if problem != '' {
		return error(problem)
	}
}
