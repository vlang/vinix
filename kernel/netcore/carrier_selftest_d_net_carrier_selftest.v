// SPDX-License-Identifier: GPL-2.0-or-later
// Opt-in boot regression using the production adapter and the real lwIP
// DHCP state machine. No physical Realtek controller is required.
@[translated]
module netcore

#include <lwip/prot/dhcp.h>

fn C.dhcp_fine_tmr()

__global dhcp_selftest_flags u32

fn dhcp_selftest_capture(_ &C.netif, packet &C.pbuf) Err_t {
	mut header := [54]u8{}
	unsafe {
		if C.pbuf_copy_partial(packet, &header[0], 54, 0) == 54
			&& dhcp_be16(&header[0], 12) == 0x0800 && header[14] == 0x45 && header[23] == 17
			&& dhcp_be16(&header[0], 34) == 68 && dhcp_be16(&header[0], 36) == 67 {
			dhcp_selftest_flags = dhcp_be16(&header[0], 52)
		}
	}
	return Err_t(Err_enum_t.err_ok)
}

fn realtek_dhcp_selftest(client &C.dhcp) bool {
	unsafe {
		original := net_physical_netif.linkoutput
		net_physical_netif.linkoutput = dhcp_selftest_capture
		defer { net_physical_netif.linkoutput = original }
		for flags in [u32(0), 0x8000]! {
			dhcp_selftest_flags = u32(-1)
			client.request_timeout = 1
			C.dhcp_fine_tmr()
			if dhcp_selftest_flags != flags { return false }
		}
		before := pending_dhcp_trace(driver_rtl8169) or { return false }
		if before.tries != 3 || before.discover != 4 || before.broadcast != 1 { return false }
		// A broadcast OFFER addressed to the active xid/MAC advances the real
		// stack and keeps the reply preference on the selecting REQUEST.
		mut frame := [342]u8{}
		for i in 0 .. 6 {
			frame[i] = 0xff
			frame[70 + i] = net_active_mac[i]
		}
		frame[6] = 2
		frame[12] = 8
		frame[14] = 0x45
		frame[16] = 1
		frame[17] = 72
		frame[22] = 64
		frame[23] = 17
		frame[26] = 192
		frame[28] = 2
		frame[29] = 1
		for i in 30 .. 34 { frame[i] = 0xff }
		checksum := C.inet_chksum(&frame[14], 20)
		frame[24] = u8(checksum)
		frame[25] = u8(u16(checksum) >> 8)
		frame[35] = 67
		frame[37] = 68
		frame[38] = 1
		frame[39] = 52
		frame[42] = 2
		frame[43] = 1
		frame[44] = 6
		for i in 0 .. 4 { frame[46 + i] = u8(client.xid >> (24 - 8 * i)) }
		frame[58] = 192
		frame[60] = 2
		frame[61] = 10
		options := [u8(0x63), 0x82, 0x53, 0x63, 53, 1, 2, 54, 4, 192, 0, 2, 1, 255]!
		for i, value in options { frame[278 + i] = value }

		frame[49] ^= 1
		trace_dhcp_reply(&frame[0], 342)
		frame[49] ^= 1
		trace_dhcp_reply(&frame[0], 281)
		dhcp_selftest_flags = u32(-1)
		if vinix_net_input(&frame[0], 342) != 0 { return false }
		after := pending_dhcp_trace(driver_rtl8169) or { return false }
		return after.replies == 2 && after.other_client == 1 && after.offers == 1
			&& after.state == C.DHCP_STATE_REQUESTING && after.request == 1
			&& after.broadcast == 2 && dhcp_selftest_flags == 0x8000
	}
}

pub fn carrier_selftest() bool {
	unsafe {
		original_driver := net_active_driver
		original_mac := net_active_mac
		vinix_net_detach()
		defer {
			vinix_net_detach()
			if original_driver != driver_none {
				_ = vinix_net_attach(&original_mac[0], original_driver)
			}
		}
		mac := [u8(2), 0, 0, 0, 0, 1]!
		for driver in [driver_rtl8169, driver_ath10k]! {
			if vinix_net_attach(&mac[0], driver) != 0 { return false }
			if vinix_net_owner() != driver { return false }
			client := dhcp_client()
			if is_null(client) || vinix_net_carrier() != 0 || client.state != C.DHCP_STATE_INIT {
				return false
			}
			// Interface enumeration must work while IPv4 and carrier are absent.
			mut fields := [16]u64{}
			if vinix_net_counters(1, &fields[0]) != 1
				|| vinix_net_counters(2, &fields[0]) != 1
				|| net_physical_netif.ip_addr.u_addr.ip4.addr != 0 { return false }
			vinix_net_set_link(driver_e1000, 1)
			if vinix_net_carrier() != 0 || client.state != C.DHCP_STATE_INIT { return false }
			vinix_net_set_link(driver, 1)
			if vinix_net_carrier() != 1 || client.state != C.DHCP_STATE_SELECTING || client.tries != 1 {
				return false
			}
			// Repeated up reports must not send another DISCOVER or reset retries.
			vinix_net_set_link(driver, 1)
			if client.state != C.DHCP_STATE_SELECTING || client.tries != 1 { return false }
			vinix_net_set_link(driver, 0)
			if vinix_net_carrier() != 0 { return false }
			vinix_net_set_link(driver, 1)
			if vinix_net_carrier() != 1 || client.state != C.DHCP_STATE_SELECTING || client.tries != 1 {
				return false
			}
			if driver == driver_rtl8169 && !realtek_dhcp_selftest(client) { return false }
			vinix_net_detach()
			if vinix_net_counters(2, &fields[0]) != 0 { return false }
		}
		C.kprintf(c'NET-CARRIER PASS: deferred DHCP, immediate carrier discovery, reconnect, driver ownership\n')
		C.printf_benchmark(c'NET-CARRIER PASS: deferred DHCP, immediate carrier discovery, reconnect, driver ownership\n')
		C.kprintf(c'NET-REALTEK-DHCP PASS: broadcast fallback and matching DHCP offer\n')
		return true
	}
}
