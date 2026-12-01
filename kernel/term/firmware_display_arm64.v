// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module term

import dev.fbdev
import dev.fbdev.simple
import apple.typec.displaypolicy
import limine
import lib
import memory

__global (
	standby_framebuffer       &limine.LimineFramebuffer = unsafe { nil }
	boot_framebuffer          &limine.LimineFramebuffer = unsafe { nil }
	boot_framebuffer_is_panel = false
	showing_standby           = false
	console_callback          voidptr
)

pub fn set_console_callback(callback voidptr) {
	terminal_print_lock.acquire()
	console_callback = callback
	if flanterm_ctx != unsafe { nil } {
		C.flanterm_set_callback(flanterm_ctx, callback)
	}
	terminal_print_lock.release()
}

fn air_panel(fb &limine.LimineFramebuffer) bool {
	return displaypolicy.air_panel(fb.width, fb.height)
}

// Read boot geometry before scanout or a second firmware output is selected.
pub fn boot_framebuffer_config() ?simple.SimpleFBConfig {
	fb := selected_framebuffer()
	if fb == unsafe { nil } || fb.address == unsafe { nil } || !air_panel(fb)
		|| fb.bpp !in [u16(30), 32] || fb.pitch < fb.width * 4 || fb.pitch > 32768
		|| !fb_address_usable(fb) { return none }
	return framebuffer_config(fb)
}

fn switchable_framebuffer(fb &limine.LimineFramebuffer) bool {
	if fb == unsafe { nil } || fb.address == unsafe { nil } || fb.bpp != 32
		|| fb.width < 120 || fb.height < 60 || fb.width > 8192 || fb.height > 8192
		|| fb.pitch < fb.width * 4 || fb.pitch % 4 != 0 || fb.pitch > 32768
		|| !fb_address_usable(fb) {
		return false
	}
	return fb.red_mask_size == 8 && fb.green_mask_size == 8 && fb.blue_mask_size == 8
		&& fb.red_mask_shift in [u8(0), 8, 16] && fb.green_mask_shift in [u8(0), 8, 16]
		&& fb.blue_mask_shift in [u8(0), 8, 16] && fb.red_mask_shift != fb.green_mask_shift
		&& fb.red_mask_shift != fb.blue_mask_shift && fb.green_mask_shift != fb.blue_mask_shift
}

// Called once on the J313 before publishing fb0. Both surfaces must be
// independent, reserved and already mapped by the bootloader memory map.
pub fn prepare_firmware_display_switch() bool {
	if !framebuffer_external || flanterm_ctx == unsafe { nil } || fb_req.response == unsafe { nil }
		|| fb_req.response.framebuffer_count != 2 {
		return false
	}
	boot := framebuffer_tag
	peer := unsafe { fb_req.response.framebuffers[1 - framebuffer_index] }
	if !switchable_framebuffer(boot) || !switchable_framebuffer(peer) || air_panel(boot) == air_panel(peer) {
		return false
	}
	boot_base := u64(boot.address)
	peer_base := u64(peer.address)
	hhdm := memory.get_hhdm_offset()
	boot_span := lib.align_up(boot.pitch * boot.height, memory.page_size)
	peer_span := lib.align_up(peer.pitch * peer.height, memory.page_size)
	if boot_base < hhdm || peer_base < hhdm || boot_span > ~u64(0) - boot_base
		|| peer_span > ~u64(0) - peer_base || !memory.framebuffer_span_mapped(boot_base - hhdm, boot_span)
		|| !memory.framebuffer_span_mapped(peer_base - hhdm, peer_span) {
		return false
	}
	if boot_base < peer_base + peer_span && peer_base < boot_base + boot_span {
		return false
	}
	ctx := new_framebuffer_context(peer)
	if ctx == unsafe { nil } {
		return false
	}
	config := framebuffer_config(peer)
	if !fbdev.configure_standby(simple.framebuffer_info(&config)) {
		C.flanterm_deinit(ctx, voidptr(memory.free))
		return false
	}
	terminal_print_lock.acquire()
	standby_context = ctx
	boot_framebuffer = boot
	standby_framebuffer = peer
	boot_framebuffer_is_panel = air_panel(boot)
	terminal_print_lock.release()
	return true
}

fn C.flanterm_deinit(context voidptr, release voidptr)

pub fn firmware_display_switch_ready() bool {
	return standby_framebuffer != unsafe { nil }
}

pub fn switch_firmware_display(external_present bool) bool {
	if !firmware_display_switch_ready() {
		return false
	}
	use_standby := external_present == boot_framebuffer_is_panel
	terminal_print_lock.acquire()
	if use_standby == showing_standby {
		terminal_print_lock.release()
		return true
	}
	showing_standby = use_standby
	fb := if use_standby { standby_framebuffer } else { boot_framebuffer }
	previous := flanterm_ctx
	C.flanterm_set_callback(previous, unsafe { nil })
	flanterm_ctx = standby_context
	standby_context = previous
	C.flanterm_set_callback(flanterm_ctx, console_callback)
	framebuffer_tag = unsafe { fb }
	framebuffer_width = fb.width
	framebuffer_height = fb.height
	C.flanterm_get_dimensions(flanterm_ctx, &terminal_cols, &terminal_rows)
	fbdev.show_standby(use_standby)
	if !terminal_graphics_mode && !screen_dark {
		C.flanterm_full_refresh(flanterm_ctx)
	}
	terminal_print_lock.release()
	C.kprintf(c'display: switched to %s firmware framebuffer (%llux%llu)\n',
		if external_present { c'external' } else { c'internal' }, fb.width, fb.height)
	return true
}
