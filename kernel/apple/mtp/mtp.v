// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The built-in keyboard of an M5 Pro or Max MacBook Pro as the kernel has it: where
// iBoot's tree says everything is (platform.v), the registers mapped, memory, a clock, and
// the driver over it (mtpcore, where what it is and where it comes from is told).
//
// One thread starts the MTP, which may take seconds if it does not answer. From then on
// the console's poll does the rest, as for the M1's keyboard (apple/spi_keyboard): it
// never waits, takes no interrupt, and needs no memory.
//
// Each step is printed, in lines that begin with "mtp:", before the next is taken: on the
// first boots a photograph of the screen is all there is. `vinix.apple_keyboard=0` leaves
// the MTP alone.
@[has_globals]
module mtp

import aarch64.cpu
import aarch64.kio
import aarch64.timer
import apple.mtp.mtpcore
import devcore
import devicetree
import klock
import memory
import sched

// What the MTP is given for the buffers its firmware asks for.
const memory_bytes = u64(0x200000)

__global (
	mtp_lock    klock.Lock
	mtp_core    = &mtpcore.Core(unsafe { nil })
	mtp_begun   = false
	mtp_running = false
)

// What is handed over as a value has a name of its own: V may take another module's
// function of the same name instead.
fn mtp_read32(_context voidptr, address u64) u32 {
	return kio.mmin32(unsafe { &u32(address) })
}

fn mtp_read64(_context voidptr, address u64) u64 {
	return kio.mmin64(unsafe { &u64(address) })
}

fn mtp_write32(_context voidptr, address u64, value u32) {
	kio.mmout32(unsafe { &u32(address) }, value)
}

fn mtp_write64(_context voidptr, address u64, value u64) {
	kio.mmout64(unsafe { &u64(address) }, value)
}

fn mtp_now_us(_context voidptr) u64 {
	return timer.get_us()
}

fn mtp_delay_us(_context voidptr, us u32) {
	timer.busywait_us(u64(us))
}

fn mtp_sleep_ms(_context voidptr, ms u32) {
	devcore.sleep_ms(u64(ms))
}

fn mtp_memory_barrier(_context voidptr) {
	cpu.dsb_sy()
}

fn mtp_tell_notes(_context voidptr) {
	mut core := mtp_core
	mut note := mtpcore.Note{}
	for core.take_note(mut note) {
		mtp_tell(note.event, note.a, note.b, note.c)
	}
}

// The register as the tree has it, whatever it was mapped at.
fn physical(address u64) u64 {
	return if address >= memory.get_hhdm_offset() {
		address - memory.get_hhdm_offset()
	} else {
		address
	}
}

fn mtp_tell(event mtpcore.Event, a u64, b u64, c u64) {
	match event {
		.nothing {}
		.filter {
			C.kprintf(c'mtp: address filter set, %d ranges%s\n', i32(a), if c != 0 {
				c', locked already'
			} else if b != 0 {
				c', which do not all read back'
			} else {
				c''
			})
		}
		.translation {
			C.kprintf(c'mtp: DART version 0x%llx with %d levels, memory at 0x%llx\n', a, i32(b), c)
		}
		.locked {
			C.kprintf(c'mtp: DART locked (0x%llx) and left as it is\n', a)
		}
		.processor {
			C.kprintf(c'mtp: CPU found with control 0x%llx, status 0x%llx\n', a, b)
		}
		.hello {
			C.kprintf(c'mtp: firmware answers, RTKit version %d, endpoints 0x%llx\n', i32(a), b)
		}
		.buffer {
			C.kprintf(c'mtp: endpoint %d has 0x%llx bytes at 0x%llx\n', i32(a), c, b)
		}
		.no_buffer {
			C.kprintf(c'mtp: endpoint %d asks for a buffer it cannot have (0x%llx)\n', i32(a), b)
		}
		.power {
			C.kprintf(c'mtp: firmware up, power 0x%llx and 0x%llx\n', a, b)
		}
		.announced {
			C.kprintf(c'mtp: interface %d is %s, HID descriptor of %d bytes\n', i32(a), interface_name(b), i32(c))
		}
		.stm {
			C.kprintf(c'mtp: STM says vendor 0x%llx, product 0x%llx, version 0x%llx\n', a, b, c)
		}
		.no_stm {
			C.kprintf(c'mtp: STM %s (0x%llx), going on without it\n', match a {
				1 { c'refuses' }
				2 { c'does not answer' }
				3 { c'does not get ready' }
				else { c'has no ID' }
			}, b)
		}
		.enabled {
			C.kprintf(c'mtp: keyboard enabled\n')
		}
		.ready {
			C.kprintf(c'mtp: keyboard ready\n')
		}
		.not_ready {
			C.kprintf(c'mtp: the keyboard has not said that it is ready\n')
		}
		.typed {
			C.kprintf(c'mtp: first key report\n')
		}
		.silence {
			C.kprintf(c'mtp: no keyboard announced yet: %llu bytes, %llu frames, %llu bytes of none\n', a, b, c)
		}
		.pin {
			C.kprintf(c'mtp: interface %d asks for pin %d, command %d: told there is none\n', i32(a), i32(b), i32(c))
		}
		.stopped {
			mtp_tell_stop()
		}
	}
}

fn interface_name(kind u64) &char {
	if kind == u64(int(mtpcore.Kind.keyboard)) {
		return c'the keyboard'
	}
	if kind == u64(int(mtpcore.Kind.stm)) {
		return c'STM'
	}
	return c'the trackpad'
}

fn mtp_tell_stop() {
	core := mtp_core
	stage := mtpcore.stage_name(core.stop.stage)
	C.kprintf(c'mtp: stopped at %.*s: %.*s (0x%llx reads 0x%llx)\n', i32(stage.len), stage.str,
		i32(core.stop.what.len), core.stop.what.str, physical(core.stop.address), core.stop.value)
	if core.stop.stage == .board || core.stop.stage == .filter || core.stop.stage == .translation {
		return
	}
	now := core.condition()
	C.kprintf(c'mtp: control 0x%llx, status 0x%llx, mailbox 0x%llx and 0x%llx\n', u64(now.control),
		u64(now.status), u64(now.outgoing), u64(now.incoming))
	if now.received != 0 {
		C.kprintf(c'mtp: the FIFO gave %llu bytes, %llu frames, %llu bytes of none\n', now.received,
			now.good, now.dropped)
	}
	if now.refused {
		C.kprintf(c'mtp: the DART refused it 0x%llx (0x%llx)\n', now.refused_where, u64(now.refused_how))
	}
	if core.stop.stage != .crashed {
		return
	}
	mut text := [96]u8{}
	length := core.crash_text(unsafe { &text[0] }, u32(text.len))
	if length != 0 {
		C.kprintf(c'mtp: "%.*s"\n', i32(length), unsafe { &text[0] })
	}
}

fn fill(mut core mtpcore.Core, plan &Plan) bool {
	page := mtpcore.dart_page / memory.page_size
	table_bytes := u64(mtpcore.table_pages) * mtpcore.dart_page
	buffer_pages := (u64(mtpcore.frame_bytes) + memory.page_size - 1) / memory.page_size
	// Never given back: once the MTP has been told of it, it may write there.
	tables := u64(memory.pmm_alloc_aligned_fallible(table_bytes / memory.page_size, page))
	arena := u64(memory.pmm_alloc_aligned_fallible(memory_bytes / memory.page_size, page))
	buffer := u64(memory.pmm_alloc_aligned_fallible(buffer_pages, page))
	if tables == 0 || arena == 0 || buffer == 0 {
		println('mtp: no memory')
		if tables != 0 {
			memory.pmm_free(voidptr(tables), table_bytes / memory.page_size)
		}
		if arena != 0 {
			memory.pmm_free(voidptr(arena), memory_bytes / memory.page_size)
		}
		if buffer != 0 {
			memory.pmm_free(voidptr(buffer), buffer_pages)
		}
		return false
	}
	offset := memory.get_hhdm_offset()
	core.hw.context = unsafe { nil }
	core.hw.read32 = mtp_read32
	core.hw.read64 = mtp_read64
	core.hw.write32 = mtp_write32
	core.hw.write64 = mtp_write64
	core.hw.now_us = mtp_now_us
	core.hw.delay_us = mtp_delay_us
	core.hw.sleep_ms = mtp_sleep_ms
	core.hw.barrier = mtp_memory_barrier
	core.hw.told = mtp_tell_notes
	mut b := unsafe { &core.board }
	b.asc = memory.map_mmio(plan.asc.base, asc_span)
	b.mailbox = memory.map_mmio(plan.asc.base + asc_mailbox, mailbox_span)
	b.dart = memory.map_mmio(plan.dart.base, plan.dart.size)
	b.dart_span = plan.dart.size
	b.filter = memory.map_mmio(plan.filter.base, plan.filter.size)
	b.filter_span = plan.filter.size
	b.filter_list = plan.filter_list
	b.filter_length = plan.filter_length
	b.stream = plan.stream
	b.dva = plan.dva
	b.dva_size = plan.dva_size
	b.tables = voidptr(tables + offset)
	b.tables_address = tables
	b.tables_size = table_bytes
	b.memory = voidptr(arena + offset)
	b.memory_address = arena
	b.memory_size = memory_bytes
	b.sram = plan.sram
	b.sram_size = plan.sram_size
	b.sram_registers = memory.map_mmio(plan.sram, plan.sram_size)
	b.interrupts = memory.map_mmio(plan.interrupts.base, plan.interrupts.size)
	b.fifo = memory.map_mmio(plan.fifo.base, plan.fifo.size)
	b.fifo_size = plan.fifo_size
	b.free_mask = plan.free_mask
	b.buffer = unsafe { &u8(voidptr(buffer + offset)) }
	b.buffer_size = u32(buffer_pages * memory.page_size)
	b.has_stm = plan.has_stm
	return true
}

fn mtp_start_thread() {
	mut core := mtp_core
	if core.start() {
		mtp_lock.acquire()
		mtp_running = true
		mtp_lock.release()
	}
	sched.dequeue_and_die()
}

// Called once, with the console. Nothing but the discovery is done before the thread.
pub fn initialise() {
	if mtp_begun || !devicetree.is_apple_adt() {
		return
	}
	mtp_begun = true
	if !devcore.boot_flag('vinix.apple_keyboard=', true) {
		println('mtp: left alone (vinix.apple_keyboard=0)')
		return
	}
	mut plan := Plan{}
	if !discover(mut plan) {
		println('mtp: invalid or unsupported device-tree resources; not probing')
		return
	}
	show(&plan)
	// Zeroed, and kept for good.
	mut core := unsafe { &mtpcore.Core(memory.calloc(1, sizeof(mtpcore.Core))) }
	if core == unsafe { nil } || !fill(mut core, &plan) {
		return
	}
	mtp_core = core
	starter := sched.try_new_kernel_thread(voidptr(mtp_start_thread), unsafe { nil }) or {
		println('mtp: no memory for its thread')
		return
	}
	sched.enqueue_thread(starter, false)
}

// Caps Lock is the decoder's own state, a single byte read without the lock.
pub fn caps_lock() bool {
	return mtp_running && mtp_core.caps_lock()
}

// Called by the console's poll, never from an interrupt. Somebody else's poll is not
// waited for, and neither is the MTP. The caller feeds what was typed to the console when
// the lock is free again.
pub fn poll(output &u8, capacity u64, application_cursor bool, key_events bool) int {
	if !mtp_lock.test_and_acquire() {
		return 0
	}
	if !mtp_running {
		mtp_lock.release()
		return 0
	}
	mut core := mtp_core
	mut mode := i32(0)
	if application_cursor {
		mode |= 1
	}
	if key_events {
		mode |= 2
	}
	count := core.poll(output, u32(capacity), mode)
	mut told := !core.has_notes()
	mtp_lock.release()
	mut note := mtpcore.Note{}
	for !told {
		mtp_lock.acquire()
		told = !core.take_note(mut note)
		mtp_lock.release()
		if !told {
			mtp_tell(note.event, note.a, note.b, note.c)
		}
	}
	return int(count)
}
