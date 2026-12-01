// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apple.spi_keyboard.spicore

@[export: 'vinix_mmio_read32']
fn unexpected_mmio_read(_address voidptr) u32 {
	panic('brightness key decoding accessed MMIO')
}

@[export: 'vinix_mmio_write32']
fn unexpected_mmio_write(_address voidptr, _value u32) {
	panic('brightness key decoding accessed MMIO')
}

fn test_brightness_keys_keep_their_press_identity_through_repeat_and_release() {
	mut decoder := spicore.Decoder{}
	mut report := [10]u8{}
	mut out := [128]u8{}
	unsafe {
		report[3] = 58
		pressed := spicore.accept_report(&decoder, &report[0], 100, 2, &out[0], 128)
		assert tos(&out[0], int(pressed)) == '\x1b[?224;1k'
		report[9] = 1
		spicore.accept_report(&decoder, &report[0], 200, 2, &out[0], 128)
		repeated := spicore.repeat_key(&decoder, 500100, 2, &out[0], 128)
		assert tos(&out[0], int(repeated)) == '\x1b[?224;2k'
		report[3] = 59
		changed := spicore.accept_report(&decoder, &report[0], 500200, 2, &out[0], 128)
		assert tos(&out[0], int(changed)) == '\x1b[?224;0k\x1b[?59;1h'
		report[3] = 0
		report[9] = 0
		spicore.accept_report(&decoder, &report[0], 500300, 2, &out[0], 128)
		report[3] = 59
		up := spicore.accept_report(&decoder, &report[0], 500400, 2, &out[0], 128)
		assert tos(&out[0], int(up)) == '\x1b[?225;1k'
	}
}
