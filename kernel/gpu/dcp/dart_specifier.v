// SPDX-License-Identifier: GPL-2.0-only OR MIT
// Copyright (c) 2026 Alexander Medvednikov
module dcp

const real_dart_page_size = u64(0x4000)

struct DcpDmaWindow {
	base u64
	size u64
}

struct DcpDartSpecifier {
	sid    u8
	window DcpDmaWindow
}

fn dcp_dma_window(cells []u32) ?DcpDmaWindow {
	if cells.len != 4 {
		return none
	}
	base := (u64(cells[0]) << 32) | u64(cells[1])
	size := (u64(cells[2]) << 32) | u64(cells[3])
	limit := u64(1) << 36
	if size == 0 || base >= limit || size > limit - base
		|| (base | size) & (real_dart_page_size - 1) != 0 {
		return none
	}
	return DcpDmaWindow{base, size}
}

// The t8103 DART binding takes a stream ID, optionally followed by the
// 64-bit DMA start and length. Older trees put that window on the provider.
fn dcp_dart_specifier(cells []u32, argument_count u32) ?DcpDartSpecifier {
	if (argument_count != 1 && argument_count != 5) || cells.len != int(argument_count) + 1
		|| cells[0] == 0 || cells[1] > 15 {
		return none
	}
	window := if argument_count == 5 {
		dcp_dma_window(cells[2..]) or { return none }
	} else {
		DcpDmaWindow{}
	}
	return DcpDartSpecifier{u8(cells[1]), window}
}
