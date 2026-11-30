// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

// gfx is Vinix's own graphics API: devices, textures, command buffers and
// fences, in the spirit of Metal, for the drawing a desktop actually does.
//
// A program opens a Device, describes its images as Textures, records
// drawing into a CommandBuffer and commits it. Committing returns a Fence
// that completes when the work is done. Nothing in it needs Mesa, EGL, LLVM
// or a shader compiler, so the whole API costs a program a few kilobytes.
//
//	mut device := gfx.open()
//	mut image := device.new_texture(640, 480, .xrgb8888)!
//	mut commands := device.new_command_buffer()
//	commands.fill(image, gfx.Rect{0, 0, 640, 480}, 0x202020)
//	commands.blend_fill(image, gfx.Rect{20, 20, 100, 50}, 0xffffff, 128)
//	commands.commit()!.wait()
//
// Every operation is defined to the bit (see cpu.v), so the same command
// buffer gives the same pixels on every backend. See README.md.
module gfx

import os

// Format is how a texture's elements are laid out in memory.
pub enum Format as u8 {
	// 32-bit little-endian 0xXXRRGGBB: blue, green, red and an unused byte.
	// The desktop composes in this format and most framebuffers scan it out.
	xrgb8888
	// 32-bit little-endian 0xXXBBGGRR: red first in memory.
	xbgr8888
	// 8-bit coverage, such as a glyph atlas.
	a8
}

// bytes_per_element is the size of one pixel in memory.
pub fn (f Format) bytes_per_element() int {
	return if f == .a8 { 1 } else { 4 }
}

// Rect is a rectangle in a texture's pixels: x and y are its top-left corner.
pub struct Rect {
pub mut:
	x int
	y int
	w int
	h int
}

pub fn (r Rect) is_empty() bool {
	return r.w <= 0 || r.h <= 0
}

// intersect is the part of r that is also in other; it is empty when they do
// not overlap.
pub fn (r Rect) intersect(other Rect) Rect {
	x0 := if r.x > other.x { r.x } else { other.x }
	y0 := if r.y > other.y { r.y } else { other.y }
	ax := r.x + r.w
	bx := other.x + other.w
	ay := r.y + r.h
	by := other.y + other.h
	x1 := if ax < bx { ax } else { bx }
	y1 := if ay < by { ay } else { by }
	if x1 <= x0 || y1 <= y0 {
		return Rect{x0, y0, 0, 0}
	}
	return Rect{x0, y0, x1 - x0, y1 - y0}
}

// Filter is how a scaled copy samples its source.
pub enum Filter as u8 {
	nearest
	bilinear
}

// Backend is what executes a device's command buffers.
pub enum Backend as u8 {
	// The CPU executes every command. Always available.
	cpu
	// An Apple GPU (AGX, M1 to M5) through Vinix's Asahi DRM render node.
	agx
	// Any GPU Mesa has a driver for, through OpenGL ES. Only in programs built
	// with `-d gfx_mesa`, which link against Mesa.
	mesa
}

// has_render_node reports that the machine has a GPU some driver could drive: a
// DRM render node that is neither the plain framebuffer's nor a simulation.
pub fn has_render_node() bool {
	for minor in 128 .. 136 {
		path := '/dev/dri/renderD${minor}'
		fd := C.gfx_sys_open(&char(path.str))
		unsafe { path.free() }
		if fd < 0 {
			continue
		}
		mut device := AgxDevice{
			fd: fd
		}
		name := device.driver_name()
		simulated := name == 'asahi' && device.read_params()
			&& device.params.feat_compat & asahi_feat_vinix_fake_g17 != 0
		real := name != '' && name != 'vinix-dumb' && !simulated
		unsafe { name.free() }
		device.close()
		if real {
			return true
		}
	}
	return false
}

// DeviceInfo describes a device to the program that opened it.
pub struct DeviceInfo {
pub:
	backend Backend
	// For people: "CPU" or "Apple G13G (M1)".
	name string
	// The Asahi GPU generation (13 for M1 ... 17 for M5), 0 for the CPU.
	generation int
	variant    u8
	cores      int
	// The CPU and the device share memory, so textures need no uploads.
	unified_memory bool
	// Command buffers run on the GPU itself. False while a GPU backend
	// executes on the CPU over GPU memory.
	gpu_execution bool
}

// Device owns the connection to the hardware and the memory it hands out.
@[heap]
pub struct Device {
pub:
	info DeviceInfo
mut:
	agx       AgxDevice
	gl        GlDevice
	gpu       GpuState
	submitted u64
	completed u64
	textures  int
}

// open returns the best device on this machine: the GPU where gfx can drive it
// and it proves itself, and otherwise the CPU, so a program always gets one.
// VINIX_GFX=cpu, agx or mesa asks for one backend, and VINIX_GFX=record for a
// device that records as for a GPU and executes on the CPU (recording_device).
pub fn open() &Device {
	match os.getenv('VINIX_GFX') {
		'cpu' {
			return new_cpu_device()
		}
		'agx' {
			return open_backend(.agx) or { new_cpu_device() }
		}
		'mesa' {
			return open_backend(.mesa) or { new_cpu_device() }
		}
		'record' {
			return recording_device()
		}
		else {}
	}
	mut device := open_backend(.agx) or { return new_cpu_device() }
	if !device.info.gpu_execution {
		device.close()
		return new_cpu_device()
	}
	return device
}

// open_backend opens exactly the backend asked for.
pub fn open_backend(backend Backend) !&Device {
	match backend {
		.cpu {
			return new_cpu_device()
		}
		.agx {
			agx := open_agx()!
			mut device := &Device{
				info: agx.info()
				agx:  agx
			}
			if device.info.gpu_execution {
				device.agx.start_queue() or {
					device.close()
					return err
				}
				device.qualify() or {
					device.close()
					return err
				}
			}
			return device
		}
		.mesa {
			mut device := open_mesa()!
			device.qualify() or {
				device.close()
				return err
			}
			return device
		}
	}
}

// recording_device is a GPU device without a GPU: everything is recorded,
// staged and batched as for one, in ordinary memory, and the CPU executes it. A
// program that draws through it shows whether it waits for the GPU where it
// must, on any machine.
pub fn recording_device() &Device {
	return &Device{
		info: DeviceInfo{
			backend:        .cpu
			name:           'CPU, recorded as for a GPU'
			cores:          1
			unified_memory: true
			gpu_execution:  true
		}
	}
}

fn new_cpu_device() &Device {
	return &Device{
		info: DeviceInfo{
			backend:        .cpu
			name:           'CPU'
			cores:          1
			unified_memory: true
		}
	}
}

// close releases the hardware connection. Textures it allocated must have
// been freed first.
pub fn (mut d Device) close() {
	for chunk in d.gpu.scratch {
		d.release(chunk.memory)
	}
	unsafe { d.gpu.scratch.free() }
	d.gpu.scratch = []ScratchChunk{}
	if d.gpu.program.bytes != 0 {
		d.release(d.gpu.program)
		d.gpu.program = GpuMemory{}
	}
	match d.info.backend {
		.agx { d.agx.close() }
		.mesa { d.gl.close() }
		.cpu {}
	}
}

// Fence completes when the command buffer that returned it has finished.
pub struct Fence {
	device &Device = unsafe { nil }
	value  u64
}

pub fn (f Fence) is_complete() bool {
	return f.device == unsafe { nil } || f.device.completed >= f.value
}

// wait blocks until the work is done.
pub fn (f Fence) wait() {
	// Every backend completes a command buffer before commit returns: a
	// compositor has nothing to do in the meantime, and what it draws next, the
	// CPU may draw.
}
