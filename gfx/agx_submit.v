// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

// Running a batch on an Apple GPU: the compute queue, the kernel's state words
// and the command stream that launches it.
//
// The GPU reads three things. A command stream (CDM) says how many threads to
// launch and names a pipeline; the pipeline (USC words) says which code to run,
// with how many registers, and which memory to preload into its uniform
// registers; and the uniforms are the addresses of the batch's four buffers.
// Their formats are Mesa's src/asahi/genxml/cmdbuf.xml.
module gfx

const asahi_queue_create_number = u32(0x46)
const asahi_queue_destroy_number = u32(0x47)
const asahi_submit_number = u32(0x48)
const drm_syncobj_create_number = u32(0xbf)
const drm_syncobj_destroy_number = u32(0xc0)
const drm_syncobj_wait_number = u32(0xc3)

const asahi_cmd_compute = u32(2)
const asahi_queue_cap_compute = u32(1) << 2
const asahi_priority_medium = u32(1)
const asahi_barrier_none = u32(0xffffffff)
const asahi_status_complete = u32(1)

struct AsahiQueueCreate {
mut:
	extensions u64
	flags      u32
	vm_id      u32
	queue_caps u32
	priority   u32
	queue_id   u32
	pad        u32
}

struct AsahiQueueDestroy {
mut:
	extensions u64
	queue_id   u32
	pad        u32
}

struct AsahiSync {
mut:
	extensions     u64
	sync_type      u32
	handle         u32
	timeline_value u64
}

struct AsahiCommand {
mut:
	extensions      u64
	cmd_type        u32
	flags           u32
	cmd_buffer      u64
	cmd_buffer_size u64
	result_offset   u64
	result_size     u64
	barriers        [2]u32
}

struct AsahiSubmit {
mut:
	extensions     u64
	in_syncs       u64
	out_syncs      u64
	commands       u64
	flags          u32
	queue_id       u32
	result_handle  u32
	in_sync_count  u32
	out_sync_count u32
	command_count  u32
}

struct AsahiCmdCompute {
mut:
	extensions       u64
	flags            u64
	encoder_ptr      u64
	encoder_end      u64
	usc_base         u64
	attachments      u64
	attachment_count u32
	pad              u32
	helper_program   u32
	helper_cfg       u32
	helper_arg       u64
	encoder_id       u32
	cmd_id           u32
	sampler_array    u64
	sampler_count    u32
	sampler_max      u32
	iogpu_unk_40     u32
	unk_mask         u32
}

struct AsahiResultCompute {
	status     u32
	fault_type u32
	unit       u32
	sideband   u32
	level      u8
	is_read    u8
	pad        u16
	extra      u32
	address    u64
	flags      u64
	ts_start   u64
	ts_end     u64
}

struct DrmSyncobjCreate {
mut:
	handle u32
	flags  u32
}

struct DrmSyncobjWait {
mut:
	handles        u64
	timeout_nsec   i64
	count_handles  u32
	flags          u32
	first_signaled u32
	pad            u32
	deadline_nsec  u64
}

fn C.gfx_sys_now() i64

// What a queue needs, in one buffer object of the shader window.
struct AgxQueue {
mut:
	id      u32
	syncobj u32
	// Kernel code, then the pipeline words, the uniforms and the stream.
	memory GpuMemory
	// Where the GPU reports what became of a batch.
	result    GpuMemory
	registers int
	next_id   u32
}

// The layout of AgxQueue.memory, after the code.
const agx_pipeline_offset = 0x2000
const agx_uniforms_offset = 0x2100
const agx_stream_offset = 0x2200

fn (mut a AgxDevice) start_queue() ! {
	kernel := build_agx_kernel()!
	if kernel.code.len > agx_pipeline_offset {
		return error('gfx: the AGX kernel outgrew its memory')
	}
	a.queue.memory = a.allocate(0x4000, true)!
	a.queue.result = a.allocate(0x4000, false)!
	unsafe { vmemcpy(a.queue.memory.cpu, kernel.code.data, kernel.code.len) }
	a.queue.registers = kernel.registers
	unsafe { kernel.code.free() }
	mut create := AsahiQueueCreate{
		vm_id:      a.vm_id
		queue_caps: asahi_queue_cap_compute
		priority:   asahi_priority_medium
	}
	a.request(ioc_write | ioc_read, sizeof(AsahiQueueCreate), asahi_queue_create_number, &create)!
	a.queue.id = create.queue_id
	mut sync := DrmSyncobjCreate{}
	a.request(ioc_write | ioc_read, sizeof(DrmSyncobjCreate), drm_syncobj_create_number, &sync)!
	a.queue.syncobj = sync.handle
}

fn (mut a AgxDevice) stop_queue() {
	if a.queue.id != 0 {
		mut destroy := AsahiQueueDestroy{
			queue_id: a.queue.id
		}
		C.gfx_sys_ioctl(a.fd, drm_request(ioc_write, sizeof(AsahiQueueDestroy), asahi_queue_destroy_number),
			&destroy)
		a.queue.id = 0
	}
	if a.queue.syncobj != 0 {
		mut destroy := DrmSyncobjCreate{
			handle: a.queue.syncobj
		}
		C.gfx_sys_ioctl(a.fd, drm_request(ioc_write | ioc_read, sizeof(DrmSyncobjCreate), drm_syncobj_destroy_number),
			&destroy)
		a.queue.syncobj = 0
	}
	if a.queue.memory.bytes != 0 {
		a.release(a.queue.memory)
		a.queue.memory = GpuMemory{}
	}
	if a.queue.result.bytes != 0 {
		a.release(a.queue.result)
		a.queue.result = GpuMemory{}
	}
}

// A count of things the hardware takes in groups: never none, and all of them
// when the field overflows to zero.
fn agx_groups(count int, group int, bits int) u32 {
	if count == 0 {
		return 1
	}
	return u32((count + group - 1) / group) & u32((1 << bits) - 1)
}

// write_words stores a command's little-endian bytes one after the other.
struct AgxWords {
mut:
	at &u8 = unsafe { nil }
}

fn (mut w AgxWords) put(value u64, bytes int) {
	for i in 0 .. bytes {
		unsafe {
			w.at[i] = u8(value >> (8 * u64(i)))
		}
	}
	w.at = unsafe { w.at + bytes }
}

// agx_pipeline is the USC words: what a thread starts with.
fn agx_pipeline(memory voidptr, uniforms u64, code u32, registers int) int {
	mut w := AgxWords{
		at: unsafe { &u8(memory) }
	}
	// Uniform: preload the buffer addresses.
	w.put(u64(0x1d) | u64(0) << 8 | u64(agx_uniform_halves) << 20 | (uniforms >> 2) << 26, 8)
	// Shared: no thread group memory, in the compute layout.
	w.put(u64(0x4d) | u64(0x24) << 10, 4)
	// Shader: the code, at an offset from the shader window's start.
	w.put(u64(0x0d) | u64(3) << 10 | u64(code) << 16, 6)
	// Registers, counted in 16-bit halves.
	w.put(u64(0x8d) | u64(agx_groups(registers * 2, 8, 5)) << 8, 4)
	// No preshader.
	w.put(0x88, 2)
	return int(u64(w.at) - u64(memory))
}

// agx_stream is the command stream of one launch: a barrier that starts from
// clean caches, the launch, a barrier that writes everything back, and the end.
// It returns the offset of the end, which the kernel driver is given.
fn agx_stream(memory voidptr, pipeline u32, tiles int) int {
	mut w := AgxWords{
		at: unsafe { &u8(memory) }
	}
	// Barrier: USC cache invalidate and the bits that go with it.
	w.put(u64(3) << 29 | 1 << 3 | 1 << 5 | 1 << 6 | 1 << 8, 4)
	// Launch: uniforms, texture, sampler and preshader state counts.
	w.put(u64(agx_groups(agx_uniform_halves, 64, 3)) << 1 | u64(agx_groups(0, 8, 5)) << 4 | u64(agx_groups(0, 16, 4)) << 12,
		4)
	w.put(u64(pipeline), 4)
	// Threads in all, then threads per group.
	w.put(gpu_tile, 4)
	w.put(gpu_tile, 4)
	w.put(u64(tiles), 4)
	w.put(gpu_tile, 4)
	w.put(8, 4)
	w.put(1, 4)
	// Barrier: everything.
	w.put(u64(3) << 29 | 0xfffff, 4)
	end := int(u64(w.at) - u64(memory))
	w.put(u64(2) << 29, 8)
	return end
}

// run launches the kernel over `count` tiles and waits for it.
fn (mut a AgxDevice) run(dst u64, tiles u64, list u64, commands u64, count int) ! {
	memory := &u8(a.queue.memory.cpu)
	uniforms := unsafe { &u64(memory + agx_uniforms_offset) }
	unsafe {
		uniforms[0] = dst
		uniforms[1] = tiles
		uniforms[2] = list
		uniforms[3] = commands
	}
	window := a.shader_base
	code := u32(a.queue.memory.address - window)
	agx_pipeline(unsafe { voidptr(memory + agx_pipeline_offset) }, a.queue.memory.address +
		agx_uniforms_offset, code, a.queue.registers)
	end := agx_stream(unsafe { voidptr(memory + agx_stream_offset) }, code + agx_pipeline_offset, count)
	a.queue.next_id++
	mut compute := AsahiCmdCompute{
		encoder_ptr: a.queue.memory.address + agx_stream_offset
		encoder_end: a.queue.memory.address + agx_stream_offset + u64(end)
		usc_base:    window
		encoder_id:  a.queue.next_id * 2
		cmd_id:      a.queue.next_id * 2 + 1
		sampler_max: 1
		unk_mask:    0xffffffff
	}
	unsafe { vmemset(a.queue.result.cpu, 0, int(sizeof(AsahiResultCompute))) }
	mut command := AsahiCommand{
		cmd_type:        asahi_cmd_compute
		cmd_buffer:      u64(voidptr(&compute))
		cmd_buffer_size: sizeof(AsahiCmdCompute)
		result_size:     sizeof(AsahiResultCompute)
		barriers:        [asahi_barrier_none, asahi_barrier_none]!
	}
	mut sync := AsahiSync{
		handle: a.queue.syncobj
	}
	mut submit := AsahiSubmit{
		out_syncs:      u64(voidptr(&sync))
		commands:       u64(voidptr(&command))
		queue_id:       a.queue.id
		result_handle:  a.queue.result.handle
		out_sync_count: 1
		command_count:  1
	}
	a.request(ioc_write, sizeof(AsahiSubmit), asahi_submit_number, &submit)!
	mut handle := a.queue.syncobj
	mut wait := DrmSyncobjWait{
		handles:       u64(voidptr(&handle))
		timeout_nsec:  C.gfx_sys_now() + i64(gpu_timeout_ms) * 1000000
		count_handles: 1
	}
	a.request(ioc_write | ioc_read, sizeof(DrmSyncobjWait), drm_syncobj_wait_number, &wait) or {
		unsafe { err.free() }
		return error('the GPU did not finish a batch in ${gpu_timeout_ms} ms')
	}
	result := unsafe { &AsahiResultCompute(a.queue.result.cpu) }
	if result.status != asahi_status_complete {
		return error('the GPU failed a batch: status ${result.status}, fault ${result.fault_type} unit ${result.unit} at 0x${result.address:x}')
	}
}
