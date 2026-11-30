// SPDX-License-Identifier: GPL-2.0-or-later
// Runs gfx's Apple GPU kernel without one: an interpreter of the instructions
// the assembler emits, decoded from their bits, executes the kernel for every
// pixel of random batches, and the result must be the CPU executor's to the
// bit. gfx/tools/agx_metal.v runs the same code on a real M1.
module gfx

// Lane is one thread of a shader. Executing one at a time is the same as 32
// together: a jump depends on whether any thread runs, and this is the only one.
struct Lane {
mut:
	half     [256]u16
	uniforms [512]u16
	sr       [256]u32
	pc       int
	// Registers a load has not delivered yet; reading one before a wait is a bug.
	pending [256]bool
	steps   int
}

fn bits(raw u64, at int, count int) u64 {
	return (raw >> u64(at)) & ((u64(1) << u64(count)) - 1)
}

fn (mut l Lane) read_register(index int, size int) u64 {
	mut value := u64(0)
	for i in 0 .. size / 16 {
		assert !l.pending[index + i], 'register half ${index + i} read before its load was waited for (pc ${l.pc})'
		value |= u64(l.half[index + i]) << u64(16 * i)
	}
	return value
}

fn (mut l Lane) write_register(index int, size int, value u64) {
	for i in 0 .. size / 16 {
		assert !l.pending[index + i], 'register half ${index + i} written while a load is pending (pc ${l.pc})'
		l.half[index + i] = u16(value >> u64(16 * i))
	}
}

fn (mut l Lane) write_dst(raw u64, high u64, value u64) {
	index := int(bits(raw, 9, 6) | high << 6)
	if bits(raw, 8, 1) == 0 {
		l.write_register(index, 16, value)
	} else if index & 1 == 1 {
		l.write_register(index - 1, 64, value)
	} else {
		l.write_register(index, 32, value)
	}
}

// An ALU source: a 6-bit value with four flag bits above it and two more value
// bits elsewhere.
fn (mut l Lane) source(raw u64, at int, high u64) u64 {
	value := int(bits(raw, at, 6) | high << 6)
	flags := bits(raw, at + 6, 4)
	if flags == 0 {
		return u64(value)
	}
	if flags >> 2 == 1 {
		index := value | int(flags & 1) << 8
		mut result := u64(l.uniforms[index])
		if flags & 2 != 0 {
			result |= u64(l.uniforms[index + 1]) << 16
		}
		return result
	}
	assert flags & 3 != 0
	return match flags >> 2 {
		0 { l.read_register(value, 16) }
		2 { l.read_register(value, 32) }
		3 { l.read_register(value, 64) }
		else { panic('source flags ${flags}') }
	}
}

fn (mut l Lane) select_source(raw u64, at int, high u64, size int) u64 {
	value := int(bits(raw, at, 6) | high << 6)
	flags := bits(raw, at + 6, 3)
	if flags == 4 {
		return u64(value)
	}
	assert flags & 4 == 0 && flags & 3 != 0
	return l.read_register(value, size)
}

fn compare(condition u64, x u64, y u64) bool {
	return match condition {
		0 { x == y }
		1 { x < y }
		2 { x > y }
		else { panic('condition ${condition}') }
	}
}

fn (mut l Lane) fetch(code []u8, at int, count int) u64 {
	mut value := u64(0)
	for i in 0 .. count {
		value |= u64(code[at + i]) << u64(8 * i)
	}
	return value
}

// step executes one instruction and reports whether the thread goes on.
fn (mut l Lane) step(code []u8) bool {
	raw := l.fetch(code, l.pc, if l.pc + 8 <= code.len { 8 } else { code.len - l.pc })
	on := l.half[0] == 0
	opcode := raw & 0x7f
	if raw & 0xffff == 0x88 {
		return false
	}
	if raw & 0xff == 0x38 {
		for i in 0 .. 256 {
			l.pending[i] = false
		}
		l.pc += 2
		return true
	}
	if raw & 0xffff == 0xc000 || raw & 0xffff == 0xc020 {
		taken := if raw & 0x20 == 0 { on } else { !on }
		l.pc += if taken { int(i32(u32(raw >> 16))) } else { 6 }
		return true
	}
	if opcode == 0x52 {
		n := u16(bits(raw, 11, 2))
		op := bits(raw, 9, 2)
		mut v := l.half[0]
		if op == 3 {
			v = if v > n { v - n } else { u16(0) }
		} else {
			mut holds := false
			// The comparison is only made where the thread is running.
			if v == 0 {
				holds = compare(bits(raw, 13, 3), l.source(raw, 16, bits(raw, 42, 2)), l.source(raw, 28, bits(raw, 40, 2))) != (bits(raw, 8, 1) == 1)
			}
			if op == 0 {
				if v != 0 {
					v += n
				} else if !holds {
					v = 1
				}
			} else if op == 2 {
				if v < n {
					v = if holds { u16(0) } else { n }
				}
			} else {
				panic('else is not used')
			}
		}
		l.half[0] = v
		l.pc += 6
		return true
	}
	match opcode {
		0x62 {
			long := bits(raw, 15, 1) == 1
			wide := bits(raw, 8, 1) == 1
			length := (if wide { 6 } else { 4 }) + (if long { 2 } else { 0 })
			high := if long { bits(raw, length * 8 - 4, 2) } else { u64(0) }
			if on {
				l.write_dst(raw, high, bits(raw, 16, if wide { 32 } else { 16 }))
			}
			l.pc += length
		}
		0x72 {
			if on {
				l.write_dst(raw, bits(raw, 28, 2), u64(l.sr[bits(raw, 16, 6) | bits(raw, 26, 2) << 6]))
			}
			l.pc += 4
		}
		0x7e {
			if on {
				x := l.source(raw, 16, bits(raw, 42, 2))
				y := l.source(raw, 28, bits(raw, 40, 2))
				table := bits(raw, 26, 2) | bits(raw, 38, 2) << 2
				mut value := u64(0)
				for i in 0 .. 32 {
					at := ((x >> u64(i)) & 1) | ((y >> u64(i)) & 1) << 1
					value |= ((table >> at) & 1) << u64(i)
				}
				l.write_dst(raw, bits(raw, 44, 2), value)
			}
			l.pc += 6
		}
		0x0e, 0x4e {
			if on {
				x := l.source(raw, 16, bits(raw, 42, 2))
				y := l.source(raw, 28, bits(raw, 40, 2))
				assert bits(raw, 26, 1) == 0 && bits(raw, 38, 1) == 0 && bits(raw, 39, 1) == 0
				assert bits(raw, 52, 2) == 0
				l.write_dst(raw, bits(raw, 44, 2), if bits(raw, 27, 1) == 1 { x - y } else { x + y })
			}
			l.pc += 8
		}
		0x1e {
			if on {
				x := l.source(raw, 16, bits(raw, 58, 2))
				y := l.source(raw, 28, bits(raw, 56, 2))
				z := l.source(raw, 40, bits(raw, 54, 2))
				assert bits(raw, 26, 2) == 0 && bits(raw, 38, 2) == 0 && bits(raw, 50, 3) == 0
				l.write_dst(raw, bits(raw, 60, 2), x * y + z)
			}
			l.pc += 8
		}
		0x2e {
			if on {
				x := l.source(raw, 16, bits(raw, 58, 2))
				y := l.source(raw, 28, bits(raw, 56, 2))
				shift := l.source(raw, 40, bits(raw, 54, 2)) & 0x7f
				width := bits(raw, 38, 2) | bits(raw, 50, 2) << 2 | bits(raw, 63, 1) << 4
				mask := if width == 0 { u64(0xffffffff) } else { (u64(1) << width) - 1 }
				assert bits(raw, 26, 2) == 0
				value := if bits(raw, 15, 1) == 1 {
					(x & ~mask) | ((y >> shift) & mask)
				} else {
					(x & ~(mask << shift)) | ((y & mask) << shift)
				}
				l.write_dst(raw, bits(raw, 60, 2), value)
			}
			l.pc += 8
		}
		0x12 {
			long := bits(raw, 15, 1) == 1
			extension := if long { l.fetch(code, l.pc + 8, 2) } else { u64(0) }
			if on {
				size := if bits(raw, 8, 1) == 1 { 32 } else { 16 }
				x := l.source(raw, 16, bits(extension, 10, 2))
				y := l.source(raw, 28, bits(extension, 8, 2))
				yes := l.select_source(raw, 40, bits(extension, 6, 2), size)
				no := l.select_source(raw, 52, bits(extension, 4, 2), size)
				l.write_dst(raw, bits(extension, 12, 2), if compare(bits(raw, 61, 3), x, y) {
					yes
				} else {
					no
				})
			}
			l.pc += if long { 10 } else { 8 }
		}
		0x05, 0x45 {
			assert bits(raw, 47, 1) == 1 && bits(raw, 26, 1) == 1 && bits(raw, 44, 3) == 4
			assert bits(raw, 49, 1) == 1 && bits(raw, 30, 1) == 0 && bits(raw, 42, 2) == 0
			format := bits(raw, 7, 3) | bits(raw, 48, 1) << 3
			register := int(bits(raw, 10, 6) | bits(raw, 40, 2) << 6)
			base := int(bits(raw, 16, 4) | bits(raw, 36, 4) << 4)
			index := bits(raw, 20, 4) | bits(raw, 32, 4) << 4 | bits(raw, 56, 8) << 8
			mask := bits(raw, 52, 4)
			if on {
				mut address := u64(0)
				if bits(raw, 27, 1) == 1 {
					for i in 0 .. 4 {
						address |= u64(l.uniforms[base + i]) << u64(16 * i)
					}
				} else {
					address = l.read_register(base, 64)
				}
				mut at := index
				if bits(raw, 24, 1) == 0 {
					assert bits(raw, 25, 1) == 1
					at = l.read_register(int(index), 32)
				}
				mut element := 0
				for i in 0 .. 4 {
					if mask & (u64(1) << u64(i)) == 0 {
						continue
					}
					to := register + 2 * element
					element++
					where := at + u64(i)
					if opcode == 0x45 {
						assert format == 2
						unsafe {
							(&u32(voidptr(address)))[where] = u32(l.read_register(to, 32))
						}
						continue
					}
					value := match format {
						0 { u32(unsafe { (&u8(voidptr(address)))[where] }) }
						2 { unsafe { (&u32(voidptr(address)))[where] } }
						else { panic('format ${format}') }
					}

					l.write_register(to, 32, u64(value))
					l.pending[to] = true
					l.pending[to + 1] = true
				}
			}
			l.pc += 8
		}
		else {
			panic('opcode 0x${opcode:x} at ${l.pc}')
		}
	}

	return true
}

// emulate_kernel runs the kernel for every thread of every tile.
fn emulate_kernel(kernel AgxKernel, dst u64, tiles u64, list u64, commands u64, count int) int {
	mut most := 0
	for z in 0 .. count {
		for y in 0 .. gpu_tile {
			for x in 0 .. gpu_tile {
				mut lane := Lane{}
				lane.sr[agx_sr_grid_x] = u32(x)
				lane.sr[agx_sr_grid_y] = u32(y)
				lane.sr[agx_sr_grid_z] = u32(z)
				for i, address in [dst, tiles, list, commands]! {
					for half in 0 .. 4 {
						lane.uniforms[i * 4 + half] = u16(address >> u64(16 * half))
					}
				}
				// The counter starts as whatever was there before.
				lane.half[0] = 0xdead
				// A shader starts running whatever the counter says: the first
				// instructions do not look at it.
				mut first := true
				for {
					if first {
						first = lane.run_unmasked(kernel.code)
						continue
					}
					if !lane.step(kernel.code) {
						break
					}
					lane.steps++
					assert lane.steps < 200000, 'the kernel does not end'
				}
				if lane.steps > most {
					most = lane.steps
				}
			}
		}
	}
	return most
}

// Until the first write of the counter every thread runs.
fn (mut l Lane) run_unmasked(code []u8) bool {
	raw := l.fetch(code, l.pc, 8)
	clears := raw & 0x7f == 0x62 && bits(raw, 8, 8) == 0
	l.half[0] = 0
	l.step(code)
	return !clears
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

// random_command draws one random operation into a command buffer.
fn random_command(mut g Random, mut cb CommandBuffer, dst &Texture, images []&Texture, mask &Texture) {
	x := g.below(dst.width + 40) - 20
	y := g.below(dst.height + 40) - 20
	w := 1 + g.below(if g.below(3) == 0 { dst.width * 2 } else { 60 })
	h := 1 + g.below(if g.below(3) == 0 { dst.height * 2 } else { 60 })
	color := u32(g.below(1 << 24))
	image := images[g.below(images.len)]
	sx := g.below(image.width)
	sy := g.below(image.height)
	from := Rect{sx, sy, 1 + g.below(image.width - sx), 1 + g.below(image.height - sy)}
	match g.below(8) {
		0 { cb.fill(dst, Rect{x, y, w, h}, color) }
		1, 2 { cb.blend_fill(dst, Rect{x, y, w, h}, color, u32(g.below(256))) }
		3 { cb.copy(image, from, dst, x, y) }
		4 { cb.copy_opaque(image, from, dst, x, y) }
		5 { cb.mask(mask, mask.bounds(), dst, x, y, color, u32(1 + g.below(255))) }
		6 {
			filter := if g.below(2) == 0 { Filter.nearest } else { Filter.bilinear }
			if g.below(2) == 0 {
				cb.scale(image, from, dst, Rect{x, y, w, h}, filter)
			} else {
				cb.scale_opaque(image, from, dst, Rect{x, y, w, h}, filter)
			}
		}
		else { cb.image(image, from, dst, x, y) }
	}
}

fn random_texture(mut g Random, width int, height int, format Format) &Texture {
	mut device := new_cpu_device()
	mut t := device.new_texture(width, height, format) or { panic(err) }
	for y in 0 .. height {
		for x in 0 .. width {
			unsafe {
				if format == .a8 {
					(&u8(t.row(y)))[x] = u8(match g.below(4) {
						0 { 0 }
						1 { 255 }
						else { g.below(256) }
					})
				} else {
					alpha := match g.below(4) {
						0 { u32(0) }
						1 { u32(255) }
						else { u32(g.below(256)) }
					}
					(&u32(t.row(y)))[x] = u32(g.below(1 << 24)) | alpha << 24
				}
			}
		}
	}
	return t
}

// with_address is a texture whose GPU address is its CPU address, which is
// what the emulated GPU reads.
fn with_address(t &Texture) &Texture {
	return &Texture{
		...*t
		gpu_address: u64(t.data)
	}
}

fn test_kernel_assembles() {
	kernel := build_agx_kernel()!
	assert kernel.code.len > 400 && kernel.code.len <= agx_pipeline_offset
	assert kernel.registers <= 128
	println('AGX kernel: ${kernel.code.len} bytes, ${kernel.registers} registers')
}

fn test_kernel_gives_the_cpu_pixels() {
	kernel := build_agx_kernel()!
	mut g := Random{}
	mut most := 0
	for round in 0 .. 60 {
		width := 1 + g.below(if round % 7 == 0 { 140 } else { 70 })
		height := 1 + g.below(if round % 7 == 0 { 140 } else { 70 })
		format := if round % 3 == 2 { Format.xbgr8888 } else { Format.xrgb8888 }
		expected := random_texture(mut g, width, height, format)
		got := with_address(random_texture(mut g, width, height, format))
		for y in 0 .. height {
			unsafe { vmemcpy(got.row(y), expected.row(y), expected.stride * 4) }
		}
		images := [with_address(random_texture(mut g, 40, 33, .xrgb8888)),
			with_address(random_texture(mut g, 21, 57, .xbgr8888)),
			with_address(random_texture(mut g, 1, 1, .xrgb8888)),
			with_address(random_texture(mut g, 120, 110, .xrgb8888))]
		mask := with_address(random_texture(mut g, 37, 29, .a8))
		mut cpu := new_cpu_device()
		mut on_cpu := cpu.new_command_buffer()
		count := 1 + g.below(20)
		seed := g.state
		for _ in 0 .. count {
			random_command(mut g, mut on_cpu, expected, images, mask)
		}
		on_cpu.commit()!
		// The same commands again, recorded and left unexecuted.
		g.state = seed
		mut recorded := cpu.new_command_buffer()
		for _ in 0 .. count {
			random_command(mut g, mut recorded, got, images, mask)
		}
		mut plan := GpuPlan{}
		plan.plan(recorded.commands, recorded.count, width, height)
		mut program := []u32{len: plan.program_bytes(recorded.count) / 4}
		plan.emit(recorded.commands, recorded.count, surface_of(got), width, height, program.data)
		tiles := u64(program.data)
		list := tiles + u64((plan.tiles + 1) * gpu_tile_words * 4)
		steps := emulate_kernel(kernel, got.gpu_address, tiles, list, list + u64(plan.entries * 4), plan.tiles)
		if steps > most {
			most = steps
		}
		for y in 0 .. height {
			for x in 0 .. width {
				a := unsafe { (&u32(expected.row(y)))[x] }
				b := unsafe { (&u32(got.row(y)))[x] }
				if a != b {
					for k in 0 .. recorded.count {
						eprintln(unsafe { recorded.commands[k] })
					}
				}
				assert a == b, 'round ${round}, pixel ${x},${y}: CPU ${a:08x}, kernel ${b:08x}'
			}
		}
	}
	println('longest thread: ${most} instructions')
}

fn test_scale_parts_are_exact() {
	mut g := Random{}
	for _ in 0 .. 200000 {
		source := 1 + g.below(max_texture_side)
		target := 1 + g.below(max_texture_side)
		n := g.below(target)
		quotient, fraction := scale_parts(source, target)
		got := u64(n) * quotient + (u64(n) * fraction) >> 32
		assert got == u64(n) * u64(source) / u64(target)
	}
	// The hardest fractions: one step short of a whole.
	for target in [16383, 16384, 16381, 3, 2, 1] {
		for source in [target - 1, target, target + 1] {
			for n in [0, 1, target / 2, target - 1] {
				if source > 0 && n < target {
					quotient, fraction := scale_parts(source, target)
					assert u64(n) * quotient + (u64(n) * fraction) >> 32 == u64(n) * u64(source) / u64(target)
				}
			}
		}
	}
}

// A tile wholly covered by an opaque command keeps nothing recorded before it,
// and says it need not be read.
fn test_hidden_commands_are_dropped() {
	mut cpu := new_cpu_device()
	mut t := cpu.new_texture(100, 64, .xrgb8888)!
	mut cb := cpu.new_command_buffer()
	cb.fill(t, t.bounds(), 1)
	cb.blend_fill(t, Rect{0, 0, 100, 64}, 2, 100)
	cb.fill(t, Rect{32, 0, 68, 32}, 3)
	cb.blend_fill(t, Rect{40, 4, 4, 4}, 4, 50)
	mut plan := GpuPlan{}
	plan.plan(cb.commands, cb.count, 100, 64)
	// Four columns of two rows. The fill hides the first two commands in the
	// three tiles it covers, the narrow one at the edge included.
	assert plan.columns == 4 && plan.rows == 2 && plan.tiles == 8
	assert plan.entries == 5 * 2 + 2 + 1 + 1
	mut program := []u32{len: plan.program_bytes(cb.count) / 4}
	plan.emit(cb.commands, cb.count, surface_of(t), 100, 64, program.data)
	assert program[0] == u32(t.stride) && program[1] == 100 && program[2] == 64
	list := 9 * gpu_tile_words
	// The first tile: both early commands, starting with one that covers it.
	assert program[4..8] == [u32(0), 0, 2, gpu_tile_covered]
	assert program[list..list + 2] == [u32(0), 1]
	// The second: only the covering fill and the blend over it.
	assert program[8..12] == [u32(32), 2, 2, gpu_tile_covered]
	assert program[list + 2..list + 4] == [u32(2), 3]
	assert program[12..16] == [u32(64), 4, 1, gpu_tile_covered]
}

// The command stream and pipeline words against bytes worked out by hand from
// Mesa's cmdbuf.xml.
fn test_stream_words() {
	mut pipeline := [32]u8{}
	assert agx_pipeline(voidptr(&pipeline[0]), 0x1100002100, 0x40, 68) == 24
	words := unsafe { &u32(voidptr(&pipeline[0])) }
	uniform := unsafe { u64(words[0]) | u64(words[1]) << 32 }
	assert uniform & 0xff == 0x1d && (uniform >> 8) & 0xff == 0 && (uniform >> 20) & 63 == 16
	assert (uniform >> 26) << 2 == 0x1100002100
	assert unsafe { words[2] } == 0x904d
	assert pipeline[12] == 0x0d && pipeline[13] == 0x0c && pipeline[14] == 0x40
	// 136 halves are 17 groups of eight.
	assert pipeline[18] == 0x8d && pipeline[19] == 17
	assert pipeline[22] == 0x88 && pipeline[23] == 0
	mut stream := [64]u8{}
	end := agx_stream(voidptr(&stream[0]), 0x2000, 77)
	s := unsafe { &u32(voidptr(&stream[0])) }
	assert end == 40
	assert unsafe { s[0] } == 0x60000168
	assert unsafe { s[1] } == 0x00001012
	assert unsafe { s[2] } == 0x2000
	assert unsafe { [s[3], s[4], s[5], s[6], s[7], s[8]] } == [u32(32), 32, 77, 32, 8, 1]
	assert unsafe { s[9] } == 0x600fffff
	assert unsafe { s[10] } == 0x40000000 && unsafe { s[11] } == 0
}

// A GPU device without a GPU: its scratch memory is ordinary memory, at the
// same address for both.
fn emulated_device() &Device {
	bytes := u64(64) << 20
	memory := unsafe { malloc(int(bytes)) }
	mut device := &Device{
		info: DeviceInfo{
			backend:       .agx
			name:          'emulated'
			gpu_execution: true
		}
	}
	device.gpu.scratch << ScratchChunk{
		memory: GpuMemory{
			cpu:     memory
			address: u64(memory)
			bytes:   bytes
		}
	}
	return device
}

// Sources in the program's own memory are copied while they are recorded, and
// changing them afterwards must not matter. Both executors of a recorded batch
// -- the kernel, and the CPU for a small one -- give the pixels drawing at once
// would have.
fn test_staged_sources() {
	kernel := build_agx_kernel()!
	mut g := Random{}
	mut device := emulated_device()
	mut cpu := new_cpu_device()
	for round in 0 .. 60 {
		width := 1 + g.below(90)
		height := 1 + g.below(90)
		expected := random_texture(mut g, width, height, .xrgb8888)
		by_kernel := with_address(random_texture(mut g, width, height, .xrgb8888))
		by_cpu := with_address(random_texture(mut g, width, height, .xrgb8888))
		for y in 0 .. height {
			unsafe {
				vmemcpy(by_kernel.row(y), expected.row(y), width * 4)
				vmemcpy(by_cpu.row(y), expected.row(y), width * 4)
			}
		}
		images := [random_texture(mut g, 90, 170, .xrgb8888),
			random_texture(mut g, 41, 57, .xbgr8888), random_texture(mut g, 170, 3, .xrgb8888)]
		mask := random_texture(mut g, 37, 29, .a8)
		count := 1 + g.below(16)
		seed := g.state
		mut on_cpu := cpu.new_command_buffer()
		for _ in 0 .. count {
			random_command(mut g, mut on_cpu, expected, images, mask)
		}
		on_cpu.commit()!
		g.state = seed
		mut recorded := device.new_command_buffer()
		for _ in 0 .. count {
			random_command(mut g, mut recorded, by_kernel, images, mask)
		}
		for image in images {
			unsafe { vmemset(image.data, 0x5a, image.stride * image.height * 4) }
		}
		unsafe { vmemset(mask.data, 0x5a, mask.stride * mask.height) }
		mut plan := GpuPlan{}
		plan.plan(recorded.commands, recorded.count, width, height)
		mut program := []u32{len: plan.program_bytes(recorded.count) / 4}
		plan.emit(recorded.commands, recorded.count, surface_of(by_kernel), width, height,
			program.data)
		tiles := u64(program.data)
		list := tiles + u64((plan.tiles + 1) * gpu_tile_words * 4)
		emulate_kernel(kernel, by_kernel.gpu_address, tiles, list, list + u64(plan.entries * 4),
			plan.tiles)
		for k in 0 .. recorded.count {
			mut c := unsafe { recorded.commands[k] }
			c.dst = surface_of(by_cpu)
			execute(&c)
		}
		for y in 0 .. height {
			assert unsafe { vmemcmp(expected.row(y), by_kernel.row(y), width * 4) } == 0, 'kernel, round ${round}, row ${y}'
			assert unsafe { vmemcmp(expected.row(y), by_cpu.row(y), width * 4) } == 0, 'CPU, round ${round}, row ${y}'
		}
		recorded.count = 0
		device.reset_scratch()
	}
}

// What the GPU cannot do is done at once by the CPU, in order with the rest.
fn test_cpu_steps_keep_the_order() {
	mut g := Random{}
	mut device := emulated_device()
	// Small batches execute on the CPU, so no GPU is asked for anything.
	mut target := with_address(random_texture(mut g, 64, 64, .xrgb8888))
	mut cb := device.new_command_buffer()
	cb.fill(target, target.bounds(), 0x111111)
	cb.fill(target, Rect{0, 0, 8, 8}, 0x222222)
	assert cb.pending() == 2
	// A texture copied onto itself, and a destination the GPU cannot reach.
	cb.copy(target, Rect{0, 0, 8, 8}, target, 20, 20)
	assert cb.pending() == 0
	assert unsafe { (&u32(target.row(27)))[27] } == 0x222222
	mut cpu := new_cpu_device()
	mut screen := cpu.new_texture(64, 64, .xbgr8888)!
	cb.fill(target, Rect{1, 1, 1, 1}, 0x0000ff)
	cb.copy(target, target.bounds(), screen, 0, 0)
	assert unsafe { (&u32(screen.row(1)))[1] } == 0xff0000
	assert unsafe { (&u32(screen.row(2)))[2] } == 0x222222
	// A second texture starts a batch of its own.
	mut other := with_address(random_texture(mut g, 64, 64, .xrgb8888))
	cb.fill(target, Rect{0, 0, 4, 4}, 1)
	cb.fill(other, Rect{0, 0, 4, 4}, 2)
	assert cb.pending() == 1 && unsafe { (&u32(target.row(0)))[0] } == 1
	cb.commit()!
	assert unsafe { (&u32(other.row(0)))[0] } == 2
	assert device.statistics().cpu_batches > 0 && device.statistics().gpu_batches == 0
	// Scratch is this frame's only.
	first := cb.scratch(16, 16, .xrgb8888)?
	second := cb.scratch(16, 16, .xrgb8888)?
	assert first.data != second.data && first.gpu_address % 64 == 0
	cb.commit()!
	again := cb.scratch(16, 16, .xrgb8888)?
	assert again.data == first.data
}
