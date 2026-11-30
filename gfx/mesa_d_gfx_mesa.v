// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

// The Mesa backend: the same tile programs (tiles.v) as the Apple GPU backend,
// executed by the same kernel written as an OpenGL ES 3.1 compute shader, on
// any GPU Mesa drives. It is compiled only with `-d gfx_mesa`, because it links
// libEGL and libGLESv2 and with them everything Mesa loads.
//
// All memory is one buffer object, mapped for as long as the device is open:
// textures, scratch and programs are ranges of it, and the shader sees them as
// one array of words. Nothing is uploaded or read back.
module gfx

import os

#flag -lEGL
#flag -lGLESv2

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl31.h>
#include "@DIR/gfx_gl.h"

fn C.eglGetProcAddress(name &char) voidptr
fn C.eglInitialize(display voidptr, major &i32, minor &i32) u32
fn C.eglBindAPI(api u32) u32
fn C.eglChooseConfig(display voidptr, attributes &i32, configs &voidptr, size i32, count &i32) u32
fn C.eglCreatePbufferSurface(display voidptr, config voidptr, attributes &i32) voidptr
fn C.eglCreateContext(display voidptr, config voidptr, share voidptr, attributes &i32) voidptr
fn C.eglMakeCurrent(display voidptr, draw voidptr, read voidptr, context voidptr) u32
fn C.eglDestroySurface(display voidptr, surface voidptr) u32
fn C.eglDestroyContext(display voidptr, context voidptr) u32
fn C.eglTerminate(display voidptr) u32
fn C.glGetString(name u32) &u8
fn C.glGetError() u32
fn C.glGetIntegerv(name u32, value &i32)
fn C.glCreateShader(kind u32) u32
fn C.glShaderSource(shader u32, count i32, source voidptr, lengths &i32)
fn C.glCompileShader(shader u32)
fn C.glGetShaderiv(shader u32, name u32, value &i32)
fn C.glGetShaderInfoLog(shader u32, size i32, length &i32, text &char)
fn C.glDeleteShader(shader u32)
fn C.glCreateProgram() u32
fn C.glAttachShader(program u32, shader u32)
fn C.glLinkProgram(program u32)
fn C.glGetProgramiv(program u32, name u32, value &i32)
fn C.glDeleteProgram(program u32)
fn C.glUseProgram(program u32)
fn C.glGetUniformLocation(program u32, name &char) i32
fn C.glUniform4ui(location i32, x u32, y u32, z u32, w u32)
fn C.glGenBuffers(count i32, names &u32)
fn C.glDeleteBuffers(count i32, names &u32)
fn C.glBindBuffer(target u32, name u32)
fn C.glBindBufferBase(target u32, index u32, name u32)
fn C.glMapBufferRange(target u32, offset i64, size i64, access u32) voidptr
fn C.glUnmapBuffer(target u32) u8
fn C.glDispatchCompute(x u32, y u32, z u32)
fn C.glMemoryBarrier(bits u32)
fn C.glFinish()
fn C.gfx_gl_fence() voidptr
fn C.gfx_gl_wait(fence voidptr, timeout u64) i32
fn C.gfx_gl_platform_display(entry voidptr) voidptr
fn C.gfx_gl_buffer_storage(entry voidptr, size i64) i32

// The one buffer. Mesa's Apple driver takes shader storage of up to 128 MiB; a
// 2560x1600 frame is 16.
const gl_heap_bytes = u64(96) << 20

// Addresses start here rather than at zero, so that the base of a partly staged
// source, which lies before its first row, is not below zero.
const gl_heap_base = u64(1) << 30

struct GlRange {
mut:
	address u64
	bytes   u64
}

struct GlDevice {
mut:
	display  voidptr
	surface  voidptr
	context  voidptr
	program  u32
	location i32
	buffer   u32
	mapping  voidptr
	// Free ranges of the buffer, in order of address, never adjacent.
	free []GlRange
}

const gl_kernel = '#version 310 es
precision highp float;
precision highp int;
layout(local_size_x = 32, local_size_y = 4) in;
layout(std430, binding = 0) coherent buffer Heap { uint mem[]; };
uniform uvec4 at; // the words of the destination, tiles, list and commands

const uint base = 0x10000000u; // gl_heap_base in words

uint word(uint index) { return mem[index - base]; }

uint blend(uint dst, uint src, uint a) {
	if (a == 0u) return dst;
	if (a >= 255u) return src;
	uint inv = 255u - a;
	uint rb = (src & 0xff00ffu) * a + (dst & 0xff00ffu) * inv + 0x800080u;
	uint g = (src & 0x00ff00u) * a + (dst & 0x00ff00u) * inv + 0x008000u;
	return (((rb + ((rb >> 8) & 0xff00ffu)) >> 8) & 0xff00ffu) |
		(((g + ((g >> 8) & 0x00ff00u)) >> 8) & 0x00ff00u);
}

uint scaled(uint n, uint quotient, uint fraction) {
	uint high, low;
	umulExtended(n, fraction, high, low);
	return n * quotient + high;
}

uvec3 axis(uint n, uint step, uint source_last, uint target_last) {
	uint fixed_point = n == target_last ? source_last << 16 : n * step;
	uint pixel = fixed_point >> 16;
	return uvec3(pixel, min(pixel + 1u, source_last), (fixed_point >> 8) & 255u);
}

void main() {
	uint stride = word(at.y);
	uvec2 size = uvec2(word(at.y + 1u), word(at.y + 2u));
	uint tile = at.y + 4u + gl_GlobalInvocationID.z * 4u;
	uint origin = word(tile);
	uvec2 p = gl_GlobalInvocationID.xy + uvec2(origin & 0xffffu, origin >> 16);
	if (p.x >= size.x || p.y >= size.y) return;
	uint target = at.x + p.y * stride + p.x;
	uint color = (word(tile + 3u) & 1u) != 0u ? 0u : word(target);
	uint i = word(tile + 1u);
	uint end = i + word(tile + 2u);
	for (; i < end; i++) {
		uint c = at.w + word(at.z + i) * 16u;
		uint clip = word(c + 4u);
		uint extent = word(c + 5u);
		uvec2 d = p - uvec2(clip & 0xffffu, clip >> 16);
		if (d.x >= (extent & 0xffffu) || d.y >= (extent >> 16)) continue;
		uint first = word(c);
		uint op = first & 255u;
		uint s = word(c + 1u);
		uint a = word(c + 2u);
		if (op != 0u) {
			uint source = word(c + 6u);
			uint pitch = word(c + 8u);
			if (op == 3u) {
				uint byte_at = source + d.y * pitch + d.x;
				uint coverage = (word(byte_at >> 2) >> ((byte_at & 3u) * 8u)) & 255u;
				a = coverage * a / 255u;
			} else {
				uint texels = source >> 2;
				uint value;
				if (op < 3u) {
					value = word(texels + d.y * pitch + d.x);
					if (op == 2u) a = value >> 24;
				} else {
					uint shift = word(c + 9u);
					uvec2 n = d + uvec2(shift & 0xffffu, shift >> 16);
					uvec4 w = uvec4(word(c + 10u), word(c + 11u), word(c + 12u), word(c + 13u));
					if (op == 4u) {
						value = word(texels + scaled(n.y, w.z, w.w) * pitch + scaled(n.x, w.x, w.y));
					} else {
						uvec3 x = axis(n.x, w.x, w.y & 0xffffu, w.w & 0xffffu);
						uvec3 y = axis(n.y, w.z, w.y >> 16, w.w >> 16);
						uvec4 q = uvec4(word(texels + y.x * pitch + x.x), word(texels + y.x * pitch + x.y),
							word(texels + y.y * pitch + x.x), word(texels + y.y * pitch + x.y));
						uvec4 k = uvec4((256u - x.z) * (256u - y.z), x.z * (256u - y.z),
							(256u - x.z) * y.z, x.z * y.z);
						uvec4 red = ((q >> 16) & 255u) * k;
						uvec4 green = ((q >> 8) & 255u) * k;
						uvec4 blue = (q & 255u) * k;
						value = ((red.x + red.y + red.z + red.w + 32768u) >> 16) << 16 |
							((green.x + green.y + green.z + green.w + 32768u) >> 16) << 8 |
							((blue.x + blue.y + blue.z + blue.w + 32768u) >> 16);
					}
				}
				if ((first & 256u) != 0u)
					value = (value & 255u) << 16 | (value & 0xff00u) | ((value >> 16) & 255u);
				s = value & word(c + 3u);
			}
		}
		color = blend(color, s, a);
	}
	mem[target - base] = color;
}
'

fn open_mesa() !&Device {
	mut g := GlDevice{}
	g.start() or {
		g.close()
		return err
	}
	name := unsafe { tos_clone(C.glGetString(u32(C.GL_RENDERER))) }
	if os.getenv('VINIX_GFX_SOFTWARE_GL') != '1' {
		for software in ['llvmpipe', 'softpipe', 'swrast']! {
			if name.contains(software) {
				g.close()
				return error('gfx: Mesa has no driver for this GPU (${name})')
			}
		}
	}
	return &Device{
		info: DeviceInfo{
			backend:        .mesa
			name:           name
			cores:          1
			unified_memory: true
			gpu_execution:  true
		}
		gl:   g
	}
}

fn (mut g GlDevice) start() ! {
	platform_display := C.eglGetProcAddress(c'eglGetPlatformDisplayEXT')
	if platform_display == unsafe { nil } {
		return error('gfx: this EGL has no platform displays')
	}
	g.display = C.gfx_gl_platform_display(platform_display)
	if g.display == unsafe { nil } || C.eglInitialize(g.display, unsafe { nil }, unsafe { nil }) == 0 {
		g.display = unsafe { nil }
		return error('gfx: EGL does not start')
	}
	config_wanted := [i32(C.EGL_SURFACE_TYPE), C.EGL_PBUFFER_BIT, C.EGL_RENDERABLE_TYPE,
		C.EGL_OPENGL_ES3_BIT, C.EGL_NONE]!
	surface_wanted := [i32(C.EGL_WIDTH), 16, C.EGL_HEIGHT, 16, C.EGL_NONE]!
	context_wanted := [i32(C.EGL_CONTEXT_MAJOR_VERSION), 3, C.EGL_CONTEXT_MINOR_VERSION, 1,
		C.EGL_NONE]!
	mut config := unsafe { nil }
	mut count := i32(0)
	if C.eglBindAPI(u32(C.EGL_OPENGL_ES_API)) == 0
		|| C.eglChooseConfig(g.display, &config_wanted[0], &config, 1, &count) == 0 || count < 1 {
		return error('gfx: EGL has no OpenGL ES 3 config')
	}
	g.surface = C.eglCreatePbufferSurface(g.display, config, &surface_wanted[0])
	g.context = C.eglCreateContext(g.display, config, unsafe { nil }, &context_wanted[0])
	if g.surface == unsafe { nil } || g.context == unsafe { nil }
		|| C.eglMakeCurrent(g.display, g.surface, g.surface, g.context) == 0 {
		return error('gfx: no OpenGL ES 3.1 context')
	}
	g.build_kernel()!
	storage := C.eglGetProcAddress(c'glBufferStorageEXT')
	mut limit := i32(0)
	C.glGetIntegerv(u32(C.GL_MAX_SHADER_STORAGE_BLOCK_SIZE), &limit)
	heap := if limit > 0 && u64(limit) < gl_heap_bytes { u64(limit) } else { gl_heap_bytes }
	C.glGenBuffers(1, &g.buffer)
	C.glBindBuffer(u32(C.GL_SHADER_STORAGE_BUFFER), g.buffer)
	if storage == unsafe { nil } || C.gfx_gl_buffer_storage(storage, i64(heap)) == 0 {
		return error('gfx: no ${heap >> 20} MiB buffer that stays mapped')
	}
	g.mapping = C.glMapBufferRange(u32(C.GL_SHADER_STORAGE_BUFFER), 0, i64(heap), u32(C.GFX_GL_MAP_FLAGS))
	if g.mapping == unsafe { nil } {
		return error('gfx: the GPU buffer cannot be mapped')
	}
	C.glBindBufferBase(u32(C.GL_SHADER_STORAGE_BUFFER), 0, g.buffer)
	g.free << GlRange{gl_heap_base, heap}
}

fn (mut g GlDevice) build_kernel() ! {
	shader := C.glCreateShader(u32(C.GL_COMPUTE_SHADER))
	source := gl_kernel.str
	C.glShaderSource(shader, 1, unsafe { voidptr(&source) }, unsafe { nil })
	C.glCompileShader(shader)
	mut ok := i32(0)
	C.glGetShaderiv(shader, u32(C.GL_COMPILE_STATUS), &ok)
	if ok == 0 {
		mut log := [1024]char{}
		C.glGetShaderInfoLog(shader, 1023, unsafe { nil }, &log[0])
		C.glDeleteShader(shader)
		return error('gfx: the compute shader does not compile: ' +
			unsafe { cstring_to_vstring(&log[0]) })
	}
	g.program = C.glCreateProgram()
	C.glAttachShader(g.program, shader)
	C.glLinkProgram(g.program)
	C.glDeleteShader(shader)
	C.glGetProgramiv(g.program, u32(C.GL_LINK_STATUS), &ok)
	if ok == 0 {
		return error('gfx: the compute shader does not link')
	}
	g.location = C.glGetUniformLocation(g.program, c'at')
	C.glUseProgram(g.program)
}

fn (mut g GlDevice) close() {
	if g.display == unsafe { nil } {
		return
	}
	if g.context != unsafe { nil } {
		if g.mapping != unsafe { nil } {
			C.glBindBuffer(u32(C.GL_SHADER_STORAGE_BUFFER), g.buffer)
			C.glUnmapBuffer(u32(C.GL_SHADER_STORAGE_BUFFER))
			g.mapping = unsafe { nil }
		}
		if g.buffer != 0 {
			C.glDeleteBuffers(1, &g.buffer)
			g.buffer = 0
		}
		if g.program != 0 {
			C.glDeleteProgram(g.program)
			g.program = 0
		}
	}
	C.eglMakeCurrent(g.display, unsafe { nil }, unsafe { nil }, unsafe { nil })
	if g.surface != unsafe { nil } {
		C.eglDestroySurface(g.display, g.surface)
		g.surface = unsafe { nil }
	}
	if g.context != unsafe { nil } {
		C.eglDestroyContext(g.display, g.context)
		g.context = unsafe { nil }
	}
	C.eglTerminate(g.display)
	g.display = unsafe { nil }
	unsafe { g.free.free() }
	g.free = []GlRange{}
}

const gl_align = u64(256)

fn (mut g GlDevice) allocate(bytes u64) !GpuMemory {
	size := (bytes + gl_align - 1) & ~(gl_align - 1)
	for i in 0 .. g.free.len {
		if g.free[i].bytes < size {
			continue
		}
		address := g.free[i].address
		g.free[i].address += size
		g.free[i].bytes -= size
		if g.free[i].bytes == 0 {
			g.free.delete(i)
		}
		return GpuMemory{
			cpu:     unsafe { voidptr(&u8(g.mapping) + (address - gl_heap_base)) }
			address: address
			bytes:   size
		}
	}
	return error('gfx: out of GPU memory for ${size} bytes')
}

fn (mut g GlDevice) release(memory GpuMemory) {
	mut at := 0
	for at < g.free.len && g.free[at].address < memory.address {
		at++
	}
	g.free.insert(at, GlRange{memory.address, memory.bytes})
	// Join it to its neighbours.
	if at + 1 < g.free.len && g.free[at].address + g.free[at].bytes == g.free[at + 1].address {
		g.free[at].bytes += g.free[at + 1].bytes
		g.free.delete(at + 1)
	}
	if at > 0 && g.free[at - 1].address + g.free[at - 1].bytes == g.free[at].address {
		g.free[at - 1].bytes += g.free[at].bytes
		g.free.delete(at)
	}
}

fn (mut g GlDevice) run(dst u64, tiles u64, list u64, commands u64, count int) ! {
	C.glUniform4ui(g.location, u32(dst >> 2), u32(tiles >> 2), u32(list >> 2), u32(commands >> 2))
	C.glMemoryBarrier(u32(C.GFX_GL_CLIENT_BARRIER))
	C.glDispatchCompute(1, u32(gpu_tile / 4), u32(count))
	C.glMemoryBarrier(u32(C.GFX_GL_CLIENT_BARRIER))
	fence := C.gfx_gl_fence()
	done := C.gfx_gl_wait(fence, u64(gpu_timeout_ms) * 1000000)
	problem := C.glGetError()
	if problem != 0 {
		return error('OpenGL error 0x${problem:x}')
	}
	if done == 0 {
		return error('the GPU did not finish a batch in ${gpu_timeout_ms} ms')
	}
}
