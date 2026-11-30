// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module gfx

// Where a texture's memory came from, and so who frees it.
pub enum Storage as u8 {
	// The program's own memory, such as a mapped framebuffer or a window
	// surface; gfx never frees it.
	external
	// Allocated by the device in ordinary process memory.
	heap
	// A GPU buffer object, mapped for the CPU and bound into the device's
	// GPU address space.
	gpu
}

// The largest texture side any backend accepts.
pub const max_texture_side = 16384

// Texture is an image in memory the CPU can address. `stride` counts
// elements, not bytes: pixels for the 32-bit formats, bytes for a8.
pub struct Texture {
pub:
	width   int
	height  int
	stride  int
	format  Format
	storage Storage
	// The texture's first element.
	data voidptr
	// Where the GPU sees `data`; zero for memory the GPU cannot reach.
	gpu_address u64
mut:
	handle u32
	bytes  u64
}

// wrap describes memory the program owns as a texture, without copying it.
// The memory must stay valid until every command that uses it has completed.
pub fn wrap(data voidptr, width int, height int, stride int, format Format) Texture {
	return Texture{
		width:   width
		height:  height
		stride:  stride
		format:  format
		storage: .external
		data:    data
	}
}

// view describes a rectangle of device memory the program keeps itself, such
// as the pixels of a texture it made: wrap, for memory the GPU reaches too.
pub fn view(data voidptr, gpu_address u64, width int, height int, stride int, format Format) Texture {
	return Texture{
		width:       width
		height:      height
		stride:      stride
		format:      format
		storage:     .external
		data:        data
		gpu_address: gpu_address
	}
}

// bounds is the whole texture as a rectangle.
pub fn (t &Texture) bounds() Rect {
	return Rect{0, 0, t.width, t.height}
}

// is_valid reports that the texture describes addressable memory.
pub fn (t &Texture) is_valid() bool {
	return t.data != unsafe { nil } && t.width > 0 && t.height > 0 && t.stride >= t.width
		&& t.width <= max_texture_side && t.height <= max_texture_side
}

// row is the address of row y's first element.
@[inline]
pub fn (t &Texture) row(y int) voidptr {
	return unsafe { voidptr(&u8(t.data) + i64(y) * i64(t.stride) * t.format.bytes_per_element()) }
}

// new_texture allocates a texture on the device. Its contents are undefined
// until something draws them.
pub fn (mut d Device) new_texture(width int, height int, format Format) !&Texture {
	if width <= 0 || height <= 0 || width > max_texture_side || height > max_texture_side {
		return error('gfx: texture size ${width}x${height} is out of range')
	}
	// Rows start on 64-byte boundaries, which every backend's DMA and the
	// CPU's vector stores like.
	element := format.bytes_per_element()
	row_bytes := (width * element + 63) & ~63
	stride := row_bytes / element
	bytes := u64(row_bytes) * u64(height)
	if d.info.gpu_execution || d.info.backend != .cpu {
		memory := d.allocate(bytes)!
		d.textures++
		return &Texture{
			width:       width
			height:      height
			stride:      stride
			format:      format
			storage:     .gpu
			data:        memory.cpu
			gpu_address: memory.address
			handle:      memory.handle
			bytes:       memory.bytes
		}
	}
	data := unsafe { malloc(int(bytes)) }
	if data == unsafe { nil } {
		return error('gfx: out of memory for a ${width}x${height} texture')
	}
	d.textures++
	return &Texture{
		width:   width
		height:  height
		stride:  stride
		format:  format
		storage: .heap
		data:    data
		bytes:   bytes
	}
}

// free_texture returns a texture the device allocated. Wrapped textures are
// left alone: their memory belongs to the program.
pub fn (mut d Device) free_texture(mut t Texture) {
	match t.storage {
		.external {
			return
		}
		.heap {
			unsafe { free(t.data) }
		}
		.gpu {
			d.release(GpuMemory{
				handle:  t.handle
				cpu:     t.data
				address: t.gpu_address
				bytes:   t.bytes
			})
		}
	}
	d.textures--
	unsafe {
		t.data = nil
		free(t)
	}
}

