// SPDX-License-Identifier: GPL-2.0-or-later
// Runs gfx's Apple GPU kernel on a real G13, under macOS on an M1, and compares
// its pixels with the CPU executor's. Everywhere else it does nothing.
//
//	v -gc none -o agx_metal_test gfx/agx_metal_test.v   # on any Mac
//	./agx_metal_test                                     # on the M1
//
// Metal takes shaders only from its own compiler, but a binary archive holds
// the machine code that compiler made, and is loaded back without a compiler.
// So a Metal kernel with the same four buffers, and more code and registers
// than gfx's needs, is compiled into an archive; its code there is replaced
// with gfx's; and the archive is loaded and run. This checks the instructions,
// not the command stream, which is Metal's own here.
//
// Metal remembers what a program compiled, and would run that instead of what
// the archive holds. So a copy of this program, under another name, makes the
// archive, and the Metal kernel is a different one every time.
module gfx

import os
import time

$if macos {
	#flag -framework Metal
	#flag -framework Foundation
	#include <objc/message.h>
	#include <objc/runtime.h>
	#include <dlfcn.h>
}

fn C.objc_getClass(name &char) voidptr
fn C.sel_registerName(name &char) voidptr
fn C.objc_msgSend()
fn C.dlsym(handle voidptr, name &char) voidptr

struct MetalSize {
	x u64
	y u64
	z u64
}

type Send0 = fn (voidptr, voidptr) voidptr

type Send1 = fn (voidptr, voidptr, voidptr) voidptr

type Send2 = fn (voidptr, voidptr, voidptr, voidptr) voidptr

type Send3 = fn (voidptr, voidptr, voidptr, voidptr, voidptr) voidptr

type Send4 = fn (voidptr, voidptr, voidptr, voidptr, voidptr, voidptr) voidptr

type SendSizes = fn (voidptr, voidptr, MetalSize, MetalSize) voidptr

type CreateDevice = fn () voidptr

const nothing = unsafe { voidptr(0) }

fn selector(name string) voidptr {
	return C.sel_registerName(&char(name.str))
}

fn class(name string) voidptr {
	return C.objc_getClass(&char(name.str))
}

fn send0(object voidptr, name string) voidptr {
	$if macos {
		f := unsafe { Send0(voidptr(C.objc_msgSend)) }
		return f(object, selector(name))
	}
	return nothing
}

fn send1(object voidptr, name string, a voidptr) voidptr {
	$if macos {
		f := unsafe { Send1(voidptr(C.objc_msgSend)) }
		return f(object, selector(name), a)
	}
	return nothing
}

fn send2(object voidptr, name string, a voidptr, b voidptr) voidptr {
	$if macos {
		f := unsafe { Send2(voidptr(C.objc_msgSend)) }
		return f(object, selector(name), a, b)
	}
	return nothing
}

fn send3(object voidptr, name string, a voidptr, b voidptr, c voidptr) voidptr {
	$if macos {
		f := unsafe { Send3(voidptr(C.objc_msgSend)) }
		return f(object, selector(name), a, b, c)
	}
	return nothing
}

fn send4(object voidptr, name string, a voidptr, b voidptr, c voidptr, d voidptr) voidptr {
	$if macos {
		f := unsafe { Send4(voidptr(C.objc_msgSend)) }
		return f(object, selector(name), a, b, c, d)
	}
	return nothing
}

fn ns_string(text string) voidptr {
	return send1(class('NSString'), 'stringWithUTF8String:', voidptr(text.str))
}

fn c_string(object voidptr) string {
	return if object == nothing {
		''
	} else {
		unsafe { cstring_to_vstring(&char(send0(object, 'UTF8String'))) }
	}
}

fn expect_no_error(problem voidptr, what string) {
	if problem != nothing {
		assert false, '${what}: ${c_string(send0(problem, 'localizedDescription'))}'
	}
}

// A kernel that keeps eighty values alive, so that it is compiled with more
// registers and more code than gfx's.
fn host_kernel(salt string) string {
	mut body := ''
	for i in 0 .. 80 {
		body += 'uint v${i} = tiles[p.x * ${i + 1} + p.y];\n'
	}
	for round in 0 .. 2 {
		for i in 0 .. 80 {
			body += 'v${i} = v${i} * v${(i + 1) % 80} + (v${(i + 37) % 80} ^ list[v${(i + 11 + round) % 80} & 1023]);\n'
		}
	}
	body += 'uint s = commands[p.z] + ${salt}u;\n'
	for i in 0 .. 80 {
		body += 's = s * 31 + v${i};\n'
	}
	return '#include <metal_stdlib>
using namespace metal;
kernel void k(device uint *dst [[buffer(0)]], device const uint *tiles [[buffer(1)]],
              device const uint *list [[buffer(2)]], device const uint *commands [[buffer(3)]],
              uint3 p [[thread_position_in_grid]])
{
${body}
    dst[p.x + p.y * 4096] = s;
}
'
}

fn le32(data []u8, at int) int {
	return int(u32(data[at]) | u32(data[at + 1]) << 8 | u32(data[at + 2]) << 16 | u32(data[at + 3]) << 24)
}

fn be32(data []u8, at int) int {
	return int(u32(data[at + 3]) | u32(data[at + 2]) << 8 | u32(data[at + 1]) << 16 | u32(data[at]) << 24)
}

fn name_at(data []u8, at int, limit int) string {
	mut end := at
	for end < at + limit && data[end] != 0 {
		end++
	}
	return data[at..end].bytestr()
}

// macho_section finds a section of the 64-bit Mach-O file that starts at `base`:
// where it is and how long.
fn macho_section(data []u8, base int, wanted_segment string, wanted_section string) ?(int, int) {
	mut at := base + 32
	for _ in 0 .. le32(data, base + 16) {
		if le32(data, at) == 0x19 {
			for section in 0 .. le32(data, at + 64) {
				s := at + 72 + section * 80
				if name_at(data, s, 16) == wanted_section && name_at(data, s + 16, 16) == wanted_segment {
					return base + le32(data, s + 48), le32(data, s + 40)
				}
			}
		}
		at += le32(data, at + 4)
	}
	return none
}

fn macho_symbol(data []u8, base int, wanted string) ?int {
	mut at := base + 32
	for _ in 0 .. le32(data, base + 16) {
		if le32(data, at) == 2 {
			symbols := base + le32(data, at + 8)
			names := base + le32(data, at + 16)
			for i in 0 .. le32(data, at + 12) {
				if name_at(data, names + le32(data, symbols + i * 16), 256) == wanted {
					return le32(data, symbols + i * 16 + 8)
				}
			}
		}
		at += le32(data, at + 4)
	}
	return none
}

// replace_code puts `code` where the archive has the kernel's G13 code.
fn replace_code(mut archive []u8, code []u8) ! {
	for i in 0 .. be32(archive, 4) {
		entry := 8 + i * 20
		if be32(archive, entry) != 0x01000013 {
			continue
		}
		slice := be32(archive, entry + 8)
		outer, _ := macho_section(archive, slice, '__TEXT', '__compute') or {
			return error('no compute section')
		}
		text, size := macho_section(archive, outer, '__TEXT', '__text') or {
			return error('no code in the compute section')
		}
		main := macho_symbol(archive, outer, '_agc.main') or { return error('no main') }
		if main + code.len > size {
			return error('the Metal kernel is too small to replace')
		}
		for k, value in code {
			archive[text + main + k] = value
		}
		return
	}
	return error('the archive has no Apple GPU code')
}

struct MetalGpu {
mut:
	device   voidptr
	queue    voidptr
	pipeline voidptr
	heap     voidptr
	cpu      &u8 = unsafe { nil }
	address  u64
	used     u64
}

const metal_heap_bytes = u64(192) << 20
const metal_archive_variable = 'VINIX_GFX_METAL_ARCHIVE'
const metal_salt_variable = 'VINIX_GFX_METAL_SALT'

fn metal_function(device voidptr, salt string) voidptr {
	mut problem := nothing
	library := send3(device, 'newLibraryWithSource:options:error:', ns_string(host_kernel(salt)),
		nothing, voidptr(&problem))
	assert library != nothing, 'the Metal kernel does not compile: ${c_string(send0(problem, 'localizedDescription'))}'
	return send1(library, 'newFunctionWithName:', ns_string('k'))
}

fn metal_description(function voidptr) voidptr {
	description := send0(send0(class('MTLComputePipelineDescriptor'), 'alloc'), 'init')
	send1(description, 'setComputeFunction:', function)
	return description
}

// make_archive is the copy's job: the Metal kernel, compiled, with gfx's code
// in place of its own.
fn make_archive(device voidptr, path string, salt string) {
	kernel := build_agx_kernel() or { panic(err) }
	mut problem := nothing
	archive := send2(device, 'newBinaryArchiveWithDescriptor:error:', send0(send0(class('MTLBinaryArchiveDescriptor'),
		'alloc'), 'init'), voidptr(&problem))
	expect_no_error(problem, 'making an archive')
	send2(archive, 'addComputePipelineFunctionsWithDescriptor:error:', metal_description(metal_function(device,
		salt)), voidptr(&problem))
	expect_no_error(problem, 'compiling into the archive')
	send2(archive, 'serializeToURL:error:', send1(class('NSURL'), 'fileURLWithPath:', ns_string(path)),
		voidptr(&problem))
	expect_no_error(problem, 'writing the archive')
	mut bytes := os.read_bytes(path) or { panic(err) }
	replace_code(mut bytes, kernel.code) or { assert false, err.msg() }
	os.write_bytes(path, bytes) or { panic(err) }
}

fn start_metal(device voidptr) MetalGpu {
	work := os.join_path(os.temp_dir(), 'vinix-gfx-metal-${os.getpid()}')
	os.mkdir(work) or { panic(err) }
	defer {
		os.rmdir_all(work) or {}
	}
	maker := os.join_path(work, 'maker-${os.getpid()}')
	os.cp(os.executable(), maker) or { panic(err) }
	path := os.join_path(work, 'kernel.archive')
	salt := '${u32(time.now().unix_nano())}'
	os.setenv(metal_archive_variable, path, true)
	os.setenv(metal_salt_variable, salt, true)
	made := os.exec([maker])
	os.unsetenv(metal_archive_variable)
	assert made.exit_code == 0 && os.exists(path), 'making the archive failed: ${made.output}'
	mut problem := nothing
	archive_description := send0(send0(class('MTLBinaryArchiveDescriptor'), 'alloc'), 'init')
	send1(archive_description, 'setUrl:', send1(class('NSURL'), 'fileURLWithPath:', ns_string(path)))
	archive := send2(device, 'newBinaryArchiveWithDescriptor:error:', archive_description,
		voidptr(&problem))
	expect_no_error(problem, 'reading the archive back')
	description := metal_description(metal_function(device, salt))
	send1(description, 'setBinaryArchives:', send1(class('NSArray'), 'arrayWithObject:', archive))
	// Option 4: fail rather than compile anything.
	pipeline := send4(device, 'newComputePipelineStateWithDescriptor:options:reflection:error:',
		description, unsafe { voidptr(4) }, nothing, voidptr(&problem))
	expect_no_error(problem, 'loading the replaced kernel')
	heap := send2(device, 'newBufferWithLength:options:', unsafe { voidptr(metal_heap_bytes) },
		nothing)
	return MetalGpu{
		device:   device
		queue:    send0(device, 'newCommandQueue')
		pipeline: pipeline
		heap:     heap
		cpu:      unsafe { &u8(send0(heap, 'contents')) }
		address:  u64(send0(heap, 'gpuAddress'))
	}
}

fn (mut m MetalGpu) take(bytes u64) (voidptr, u64) {
	at := m.used
	m.used += (bytes + 255) & ~u64(255)
	assert m.used <= metal_heap_bytes
	return unsafe { voidptr(m.cpu + at) }, m.address + at
}

fn (mut m MetalGpu) texture(width int, height int, format Format) &Texture {
	element := format.bytes_per_element()
	stride := ((width * element + 63) & ~63) / element
	data, address := m.take(u64(stride) * u64(height) * u64(element))
	return &Texture{
		...view(data, address, width, height, stride, format)
	}
}

// run launches the kernel as AgxDevice.run does, and reports how long the GPU
// took in milliseconds.
fn (mut m MetalGpu) run(dst u64, tiles u64, list u64, commands u64, count int) f64 {
	buffer := send0(m.queue, 'commandBuffer')
	encoder := send0(buffer, 'computeCommandEncoder')
	send1(encoder, 'setComputePipelineState:', m.pipeline)
	for i, address in [dst, tiles, list, commands] {
		send3(encoder, 'setBuffer:offset:atIndex:', m.heap, unsafe { voidptr(address - m.address) },
			unsafe { voidptr(u64(i)) })
	}
	$if macos {
		dispatch := unsafe { SendSizes(voidptr(C.objc_msgSend)) }
		dispatch(encoder, selector('dispatchThreads:threadsPerThreadgroup:'), MetalSize{gpu_tile, gpu_tile, u64(count)}, MetalSize{gpu_tile, 8, 1})
	}
	send0(encoder, 'endEncoding')
	send0(buffer, 'commit')
	send0(buffer, 'waitUntilCompleted')
	expect_no_error(send0(buffer, 'error'), 'running the kernel')
	return (metal_seconds(buffer, 'GPUEndTime') - metal_seconds(buffer, 'GPUStartTime')) * 1000
}

type SendSeconds = fn (voidptr, voidptr) f64

fn metal_seconds(object voidptr, name string) f64 {
	$if macos {
		f := unsafe { SendSeconds(voidptr(C.objc_msgSend)) }
		return f(object, selector(name))
	}
	return 0
}

// draw_with runs what a command buffer has recorded.
fn (mut m MetalGpu) draw_with(recorded &CommandBuffer, dst &Texture) f64 {
	mark := m.used
	mut plan := GpuPlan{}
	plan.plan(recorded.commands, recorded.count, dst.width, dst.height)
	program, address := m.take(u64(plan.program_bytes(recorded.count)))
	plan.emit(recorded.commands, recorded.count, surface_of(dst), dst.width, dst.height, program)
	list := address + u64((plan.tiles + 1) * gpu_tile_words * 4)
	took := m.run(dst.gpu_address, address, list, list + u64(plan.entries * 4), plan.tiles)
	m.used = mark
	return took
}

struct Random {
mut:
	state u64 = 88172645463325252
}

fn (mut g Random) below(limit int) int {
	g.state ^= g.state << 13
	g.state ^= g.state >> 7
	g.state ^= g.state << 17
	return int((g.state >> 11) % u64(limit))
}

fn test_kernel_on_an_m1() {
	$if !macos {
		return
	}
	create := unsafe { CreateDevice(C.dlsym(voidptr(i64(-2)), c'MTLCreateSystemDefaultDevice')) }
	device := if voidptr(create) == nothing { nothing } else { create() }
	name := if device == nothing { '' } else { c_string(send0(device, 'name')) }
	if name != 'Apple M1' {
		println('skipped: this needs an M1, not `${name}`')
		return
	}
	if path := os.getenv_opt(metal_archive_variable) {
		make_archive(device, path, os.getenv(metal_salt_variable))
		return
	}
	mut metal := start_metal(device)
	mut cpu := new_cpu_device()
	mut g := Random{}
	start := metal.used
	for round in 0 .. 120 {
		metal.used = start
		width := 1 + g.below(if round % 2 == 0 { 1200 } else { 150 })
		height := 1 + g.below(if round % 2 == 0 { 800 } else { 150 })
		format := if round % 3 == 2 { Format.xbgr8888 } else { Format.xrgb8888 }
		mut got := metal.texture(width, height, format)
		mut expected := cpu.new_texture(width, height, format)!
		images := [metal.texture(310, 190, .xrgb8888), metal.texture(90, 170, .xbgr8888),
			metal.texture(1, 1, .xrgb8888)]
		mask := metal.texture(120, 60, .a8)
		for t in [expected, images[0], images[1], images[2], mask] {
			for y in 0 .. t.height {
				for x in 0 .. t.width {
					unsafe {
						if t.format == .a8 {
							(&u8(t.row(y)))[x] = u8(if g.below(3) == 0 { 0 } else { g.below(256) })
						} else {
							(&u32(t.row(y)))[x] = u32(g.below(1 << 24)) | u32(g.below(256)) << 24
						}
					}
				}
			}
		}
		for y in 0 .. height {
			unsafe { vmemcpy(got.row(y), expected.row(y), width * 4) }
		}
		count := 1 + g.below(60)
		seed := g.state
		mut on_cpu := cpu.new_command_buffer()
		for _ in 0 .. count {
			metal_random(mut g, mut on_cpu, expected, images, mask)
		}
		on_cpu.commit()!
		g.state = seed
		mut recorded := cpu.new_command_buffer()
		for _ in 0 .. count {
			metal_random(mut g, mut recorded, got, images, mask)
		}
		metal.draw_with(recorded, got)
		for y in 0 .. height {
			for x in 0 .. width {
				a := unsafe { (&u32(expected.row(y)))[x] }
				b := unsafe { (&u32(got.row(y)))[x] }
				assert a == b, 'round ${round} (${width}x${height}, ${count} commands), pixel ${x},${y}: CPU ${a:08x}, GPU ${b:08x}'
			}
		}
		recorded.count = 0
		recorded.free()
		on_cpu.free()
		cpu.free_texture(mut expected)
	}
	println('120 pictures: the M1 drew every pixel as cpu.v defines it')
	metal.used = start
	measure_metal(mut metal)
}

fn metal_random(mut g Random, mut cb CommandBuffer, dst &Texture, images []&Texture, mask &Texture) {
	x := g.below(dst.width + 60) - 30
	y := g.below(dst.height + 60) - 30
	w := 1 + g.below(dst.width * 2)
	h := 1 + g.below(dst.height * 2)
	color := u32(g.below(1 << 24))
	image := images[g.below(images.len)]
	sx := g.below(image.width)
	sy := g.below(image.height)
	from := Rect{sx, sy, 1 + g.below(image.width - sx), 1 + g.below(image.height - sy)}
	match g.below(9) {
		0 { cb.fill(dst, Rect{x, y, w, h}, color) }
		1, 2 { cb.blend_fill(dst, Rect{x, y, w, h}, color, u32(g.below(256))) }
		3 { cb.copy(image, from, dst, x, y) }
		4 { cb.copy_opaque(image, from, dst, x, y) }
		5 { cb.mask(mask, mask.bounds(), dst, x, y, color, u32(1 + g.below(255))) }
		6 { cb.scale(image, from, dst, Rect{x, y, w, h}, .nearest) }
		7 { cb.scale(image, from, dst, Rect{x, y, w, h}, .bilinear) }
		else { cb.image(image, from, dst, x, y) }
	}
}

// How long the kernel takes over frames of the M1 Air's screen.
fn measure_metal(mut metal MetalGpu) {
	mut cpu := new_cpu_device()
	width, height := 2560, 1600
	frame := metal.texture(width, height, .xrgb8888)
	window := metal.texture(1280, 800, .xrgb8888)
	glyph := metal.texture(16, 28, .a8)
	unsafe { vmemset(glyph.data, 0x80, 16 * 28) }
	for label in ['fill', 'blend', 'copy 1280x800', 'scale 2x', 'bilinear', 'desktop',
		'desktop and 3000 glyphs'] {
		mut best := f64(1e9)
		for _ in 0 .. 8 {
			mut cb := cpu.new_command_buffer()
			cb.capacity = 4096
			unsafe {
				free(cb.commands)
				cb.commands = &Command(malloc(4096 * int(sizeof(Command))))
			}
			match label {
				'fill' {
					cb.fill(frame, frame.bounds(), 0x336699)
				}
				'blend' {
					cb.blend_fill(frame, frame.bounds(), 0x336699, 100)
				}
				'copy 1280x800' {
					cb.copy(window, window.bounds(), frame, 100, 100)
				}
				'scale 2x' {
					cb.scale(window, window.bounds(), frame, frame.bounds(), .nearest)
				}
				'bilinear' {
					cb.scale(window, window.bounds(), frame, Rect{0, 0, 2300, 1500}, .bilinear)
				}
				else {
					cb.scale(window, window.bounds(), frame, frame.bounds(), .nearest)
					for i in 0 .. 6 {
						cb.blend_fill(frame, Rect{100 + 200 * i, 80 + 60 * i, 1300, 900}, 0,
							40)
						cb.fill(frame, Rect{110 + 200 * i, 90 + 60 * i, 1280, 880}, 0xf0f0f0)
						cb.copy(window, window.bounds(), frame, 120 + 200 * i, 130 + 60 * i)
					}
					if label != 'desktop' {
						for i in 0 .. 3000 {
							cb.mask(glyph, glyph.bounds(), frame, 100 + (i % 120) * 18, 50 +
								(i / 120) * 40, 0, 255)
						}
					}
				}
			}

			took := metal.draw_with(cb, frame)
			if took < best {
				best = took
			}
			cb.count = 0
			cb.free()
		}
		println('M1 ${label}: ${best:.2f} ms')
	}
}
