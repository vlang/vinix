// SPDX-License-Identifier: GPL-2.0-only
// Original Linux helper signatures; capability reporting follows the native
// single-queue profile rather than advertising unavailable socket services.
@[translated]
module networkheadercore

#include "linuxkpi_network_net_v_contract.h"

@[typedef]
struct C.vnn_ulong {}
@[typedef]
struct C.vnn_const_ulong {}

struct C.ethtool_ts_info {
mut:
	cmd u32
	so_timestamping u32
	phc_index i32
	tx_types u32
	tx_reserved [3]u32
	rx_filters u32
	rx_reserved [3]u32
}

fn C.vinix_linuxkpi_network_rss_key_fill(voidptr, u32) bool

@[export: 'netdev_rss_key_fill']
pub fn netdev_rss_key_fill(buffer voidptr, length uint) {
	net_require(length <= uint(C.NETDEV_RSS_KEY_LEN)
		&& (length == 0 || buffer != unsafe { nil }))
	net_require(C.vinix_linuxkpi_network_rss_key_fill(buffer, u32(length)))
}

@[export: 'ethtool_op_get_link']
pub fn ethtool_op_get_link(dev &C.net_device) u32 {
	return if dev != unsafe { nil } && C.netif_carrier_ok(dev) { u32(1) } else { u32(0) }
}

@[export: 'ethtool_op_get_ts_info']
pub fn ethtool_op_get_ts_info(dev &C.net_device, info &C.ethtool_ts_info) i32 {
	if dev == unsafe { nil } || info == unsafe { nil } { return -22 }
	// No SO_TIMESTAMPING delivery or registered PTP clock exists in this
	// profile. Leave cmd intact and return an explicit unsupported result.
	unsafe {
		info.so_timestamping = 0
		info.phc_index = -1
		info.tx_types = 0
		info.rx_filters = 0
		for i in 0 .. 3 { info.tx_reserved[i] = 0; info.rx_reserved[i] = 0 }
	}
	return -95
}

@[export: 'ethtool_convert_legacy_u32_to_link_mode']
pub fn ethtool_convert_legacy_u32_to_link_mode(destination &C.vnn_ulong, legacy u32) {
	net_require(destination != unsafe { nil })
	bits := uint(C.__ETHTOOL_LINK_MODE_MASK_NBITS)
	words := (bits + 63) / 64
	output := unsafe { &uint(destination) }
	unsafe {
		for i := uint(0); i < words; i++ { output[i] = 0 }
		output[0] = uint(legacy)
	}
}

@[export: 'ethtool_convert_link_mode_to_legacy_u32']
pub fn ethtool_convert_link_mode_to_legacy_u32(legacy &u32, source &C.vnn_const_ulong) bool {
	net_require(legacy != unsafe { nil } && source != unsafe { nil })
	input := unsafe { &uint(source) }
	unsafe { *legacy = u32(input[0]) }
	// Ignore padding above the genuine Linux mask width, and always write
	// the lower 32 bits even when the old representation loses a mode.
	bits := uint(C.__ETHTOOL_LINK_MODE_MASK_NBITS)
	for bit := uint(32); bit < bits; bit++ {
		if unsafe { input[bit / 64] } & (uint(1) << (bit % 64)) != 0 { return false }
	}
	return true
}
