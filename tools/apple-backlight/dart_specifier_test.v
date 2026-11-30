// SPDX-License-Identifier: GPL-2.0-only OR MIT
// Copyright (c) 2026 Alexander Medvednikov
module dcp

fn test_t8103_display_dart_specifiers() {
	// Current t8103.dtsi DCP and PIODMA entries, with fixture phandles.
	controller := dcp_dart_specifier([u32(1), 0, 0, 0, 0, 0xfc000000], 5) or { panic('DCP binding') }
	display := dcp_dart_specifier([u32(2), 4, 0, 0, 0, 0xfc000000], 5) or { panic('PIODMA binding') }
	assert controller.sid == 0
	assert display.sid == 4
	assert controller.window == DcpDmaWindow{0, 0xfc000000}
	assert display.window == controller.window

	legacy := dcp_dart_specifier([u32(1), 0], 1) or { panic('legacy DCP binding') }
	assert legacy.sid == 0
	assert legacy.window.size == 0
	assert dcp_dma_window([u32(0), 0, 0, 0xfc000000])? == controller.window
}

fn test_dart_specifier_refuses_malformed_bindings() {
	assert dcp_dart_specifier([]u32{}, 5) == none
	assert dcp_dart_specifier([u32(1), 0], 5) == none
	assert dcp_dart_specifier([u32(1), 0, 0, 0, 0, 0xfc000000], 1) == none
	assert dcp_dart_specifier([u32(0), 0], 1) == none
	assert dcp_dart_specifier([u32(1), 16], 1) == none
	assert dcp_dart_specifier([u32(1), 0, 0, 0, 0, 0], 5) == none
	assert dcp_dma_window([u32(0), 0, 0, 0xfc000001]) == none
	assert dcp_dma_window([u32(0xf), 0xffffc000, 0, 0x8000]) == none
	assert dcp_dma_window([u32(0x10), 0, 0, 0x4000]) == none
	assert dcp_dma_window([u32(0xf), 0xffffc000, 0, 0x4000])? ==
		DcpDmaWindow{0xfffffc000, 0x4000}
}
