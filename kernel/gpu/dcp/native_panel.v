// SPDX-License-Identifier: GPL-2.0-only OR MIT
// Copyright The Asahi Linux Contributors
module dcp

import aarch64.timer
import devicetree
import errno
import event
import fs
import gpu.dcp.scanout
import klock
import lib
import memory
import term

enum PanelModeStatus {
	ready
	queued
	running
	active
	rejected
	changed
	faulted
}

@[heap]
struct NativePanel {
	surface  scanout.Surface
	property &u8
mut:
	// The IOMFB owner alone receives properties and swap callbacks.
	property_length   int
	property_received int
	swap_id           u32
	waiting_swap      bool
	swap_complete     bool
	// Sysfs and the worker exchange only requests and complete snapshots.
	lock        klock.Lock
	catalog     scanout.Catalog
	status      PanelModeStatus
	request     scanout.DisplayMode
	active      scanout.DisplayMode
	have_active bool
}

// As in m1n1's kboot.c, the display subsystem's memory-region references the
// boot VRAM and names the scanout IOVA. PIODMA uses a different DART SID.
// Keep the inherited page tables and never allocate or remap a scanout IOVA.
fn discover_native_panel() ?&NativePanel {
	root := devicetree.find_node('/')?
	if !has_compatible(root, 'apple,j313') { return none }
	fb := term.boot_framebuffer_config()?
	if fb.stride % 64 != 0 {
		return none
	}
	format := scanout.framebuffer_format(fb.red.length, fb.green.length, fb.blue.length,
		fb.red.offset, fb.green.offset, fb.blue.offset)?
	hhdm := memory.get_hhdm_offset()
	if fb.physical_address < hhdm { return none }
	phys := fb.physical_address - hhdm
	length := lib.align_up(u64(fb.stride) * fb.height, real_dart_page_size)
	if phys % real_dart_page_size != 0 || phys > ~u64(0) - length { return none }
	display := devicetree.find_compatible('apple,display-subsystem')?
	provider, spec := discover_iommu(display)?
	if spec.sid != 0 || !node_enabled(provider) { return none }
	mut mappings := RealPlan{}
	defer { unsafe { mappings.display_mappings.free() } }
	if !append_reserved_mappings(display, true, mut mappings) { return none }
	for mapping in mappings.display_mappings {
		if phys < mapping.phys || length > mapping.size || phys - mapping.phys > mapping.size - length {
			continue
		}
		offset := phys - mapping.phys
		if mapping.iova > ~u64(0) - offset { return none }
		iova := mapping.iova + offset
		if iova == 0 || iova >= u64(1) << 36 || length > (u64(1) << 36) - iova { return none }
		property := unsafe { &u8(memory.malloc_packed_fallible(u64(scanout.max_property))) }
		if property == unsafe { nil } { return none }
		return &NativePanel{
			surface:  scanout.Surface{iova, fb.width, fb.height, fb.stride, format}
			property: property
		}
	}
	return none
}

fn (mut panel NativePanel) property_callback(step u32, input u64, input_len u32) bool {
	match step {
		0 {
			if input_len < 4 || panel.property_length != 0 { return false }
			size := read_le32_at(input)
			if size == 0 || size > scanout.max_property { return false }
			panel.property_length = int(size)
			panel.property_received = 0
			return true
		}
		1 {
			if input_len < 0x1008 || panel.property_length == 0 { return false }
			offset := read_le32_at(input + 0x1000)
			length := read_le32_at(input + 0x1004)
			if panel.property_received < 0 || offset != u32(panel.property_received) || length > 0x1000
				|| length > panel.property_length - panel.property_received {
				panel.property_received = -1
				return false
			}
			unsafe { C.memcpy(panel.property + offset, voidptr(input), length) }
			panel.property_received += int(length)
			return true
		}
		2 {
			complete := panel.property_length > 0 && panel.property_received == panel.property_length
			length := panel.property_length
			panel.property_length = 0
			panel.property_received = 0
			if input_len < 64 { return false }
			if !bytes_equal(input, 'TimingElements', 64) { return complete }
			catalog := if complete {
				scanout.parse_catalog(panel.property, length) or { scanout.Catalog{} }
			} else {
				scanout.Catalog{}
			}
			panel.lock.acquire()
			panel.catalog = catalog
			panel.lock.release()
			return complete && catalog.count > 0
		}
		else { return false }
	}
}

fn native_panel_modes(context voidptr, mut text lib.Text) {
	mut panel := unsafe { &NativePanel(context) }
	panel.lock.acquire()
	catalog := panel.catalog
	panel.lock.release()
	for index in 0 .. catalog.count {
		mode := catalog.modes[index]
		if !panel.surface.supports(mode) { continue }
		text.add_unsigned(mode.timing)
		text.add_byte(` `)
		text.add_unsigned(mode.width)
		text.add_byte(`x`)
		text.add_unsigned(mode.height)
		text.add(' refresh_millihz=')
		text.add_unsigned((u64(mode.rate_fp) * 1000 + 32768) >> 16)
		text.add_byte(`\n`)
	}
}

fn native_panel_status(context voidptr, mut text lib.Text) {
	mut panel := unsafe { &NativePanel(context) }
	panel.lock.acquire()
	status := panel.status
	active := panel.active.timing
	have_active := panel.have_active
	have_modes := panel.catalog.count != 0
	panel.lock.release()
	text.add('status=')
	text.add(match status {
		.ready {
			if have_modes { 'ready' } else { 'waiting_for_modes' }
		}
		.queued { 'queued' }
		.running { 'running' }
		.active { 'active' }
		.rejected { 'rejected' }
		.changed { 'catalog_changed' }
		.faulted { 'faulted' }
	})
	text.add('\nactive_timing=')
	if have_active { text.add_unsigned(active) } else { text.add('unknown') }
	text.add_byte(`\n`)
}

fn native_timing_id(data &u8, length u64) ?u32 {
	if length == 0 || length > 11 { return none }
	mut count := int(length)
	if unsafe { data[count - 1] } == `\n` { count-- }
	if count == 0 || count > 10 { return none }
	mut result := u64(0)
	for i in 0 .. count {
		byte := unsafe { data[i] }
		if byte < `0` || byte > `9` { return none }
		result = result * 10 + u64(byte - `0`)
	}
	if result > 0xffff_ffff { return none }
	return u32(result)
}

fn native_panel_select(context voidptr, data &u8, length u64) u64 {
	timing := native_timing_id(data, length) or { return errno.einval }
	mut transport := unsafe { &RealTransport(context) }
	mut panel := transport.native_panel
	panel.lock.acquire()
	if panel.status == .faulted {
		panel.lock.release()
		return errno.eio
	}
	if panel.status == .queued || panel.status == .running {
		panel.lock.release()
		return errno.ebusy
	}
	for index in 0 .. panel.catalog.count {
		mode := panel.catalog.modes[index]
		if mode.timing == timing && panel.surface.supports(mode) {
			panel.request = mode
			panel.status = .queued
			panel.lock.release()
			event.trigger(mut transport.wake, false)
			return 0
		}
	}
	panel.lock.release()
	return errno.einval
}

fn (mut panel NativePanel) take_request() ?scanout.DisplayMode {
	panel.lock.acquire()
	defer { panel.lock.release() }
	if panel.status != .queued { return none }
	for index in 0 .. panel.catalog.count {
		if panel.catalog.modes[index] == panel.request {
			panel.status = .running
			return panel.request
		}
	}
	panel.status = .changed
	return none
}

fn (mut panel NativePanel) finish(status PanelModeStatus, mode scanout.DisplayMode) {
	panel.lock.acquire()
	panel.status = status
	if status == .active {
		panel.active = mode
		panel.have_active = true
	} else if status == .faulted {
		panel.have_active = false
	}
	panel.lock.release()
}

fn (mut transport RealTransport) present_native_panel(version scanout.Layout, mut request []u8) bool {
	mut panel := transport.native_panel
	mut start := [24]u8{}
	start_result := transport.rpc('A407', voidptr(&start[0]), 24, 24, real_rpc_timeout_ns) or { return false }
	if read_le32_at(start_result + 20) != 0 { return false }
	panel.swap_id = read_le32_at(start_result)
	panel.waiting_swap = true
	panel.swap_complete = false
	defer { panel.waiting_swap = false }
	scanout.put32(mut request, 0x50, panel.swap_id)
	layout := scanout.swap_layout(version)
	result := transport.rpc('A408', request.data, u32(layout.request_size), layout.response_size, real_rpc_timeout_ns) or { return false }
	if read_le32_at(result + layout.status_offset) != 0 { return false }
	deadline := timer.get_ns() + real_rpc_timeout_ns
	for !panel.swap_complete && !transport.poisoned && timer.get_ns() < deadline {
		if !transport.receive_one() {
			asm volatile aarch64 { yield ; ; ; memory }
		}
	}
	return panel.swap_complete && !transport.poisoned
}

fn (mut transport RealTransport) run_native_modeset() {
	mut panel := transport.native_panel
	mode := panel.take_request() or { return }
	version := if transport.firmware == .v12_3 {
		scanout.Layout.v12_3
	} else {
		scanout.Layout.v13_3
	}
	mut bytes := [scanout.max_swap]u8{}
	mut request := unsafe { (&bytes[0]).vbytes(bytes.len) }
	if !scanout.encode_swap(mut request, version, panel.surface, mode) {
		panel.finish(.rejected, mode)
		return
	}
	mut wire := scanout.mode_request(mode)
	// Aurora allows 8.5 seconds for the firmware's timing transition.
	result := transport.rpc('A412', voidptr(&wire[0]), 8, 4, 9_000_000_000) or {
		panel.finish(.faulted, mode)
		return
	}
	if read_le32_at(result) != 0 {
		panel.finish(.rejected, mode)
		return
	}
	if !transport.present_native_panel(version, mut request) {
		// The timing was already accepted. Do not claim any active timing or
		// reuse a command ID after a failed or unconfirmed swap.
		panel.finish(.faulted, mode)
		println('dcp: timing accepted but native panel swap failed')
		return
	}
	panel.finish(.active, mode)
	if transport.device != unsafe { nil } { transport.device.reapply() }
	C.printf(c'dcp: native panel timing %u active (%ux%u)\n', mode.timing, mode.width, mode.height)
}

fn (mut transport RealTransport) publish_native_panel() {
	if transport.native_panel == unsafe { nil } { return }
	context := voidptr(transport.native_panel)
	if fs.sysfs_attribute('class/graphics/apple-panel/modes', 0o444, native_panel_modes, unsafe { nil }, context) {
		fs.sysfs_attribute('class/graphics/apple-panel/mode', 0o444, native_panel_status,
			unsafe { nil }, context)
		fs.sysfs_attribute('class/graphics/apple-panel/select_timing', 0o200, unsafe { nil },
			native_panel_select, voidptr(transport))
	}
}
