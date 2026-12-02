// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module netcore

#include <lwip/dhcp.h>
#include <lwip/prot/dhcp.h>

pub struct C.dhcp {
pub mut:
	xid             u32
	state           u8
	tries           u8
	request_timeout u16
}

struct C.dhcp_msg {
mut:
	flags u16
}

pub struct DhcpTrace {
pub mut:
	discover     u32
	request      u32
	broadcast    u32
	replies      u32
	other_client u32
	offers       u32
	acks         u32
	naks         u32
	state        u8
	tries        u8
}

__global (
	realtek_dhcp_trace     DhcpTrace
	realtek_dhcp_broadcast bool
)

fn reset_dhcp_trace() {
	realtek_dhcp_trace = DhcpTrace{}
	realtek_dhcp_broadcast = false
}

fn dhcp_client() &C.dhcp {
	return unsafe { &C.dhcp(net_physical_netif.client_data[C.LWIP_NETIF_CLIENT_DATA_INDEX_DHCP]) }
}

// Call under inet's network lock, as with the rest of the lwIP state.
pub fn pending_dhcp_trace(driver int) ?DhcpTrace {
	if driver != driver_rtl8169 || vinix_net_owner() != driver || !net_boot_dhcp
		|| C.dhcp_supplied_address(&net_physical_netif) != 0 {
		return none
	}
	client := dhcp_client()
	if client == unsafe { nil } { return none }
	return DhcpTrace{
		...realtek_dhcp_trace
		state: client.state
		tries: client.tries
	}
}

@[export: 'vinix_lwip_dhcp_outgoing']
fn dhcp_outgoing(client &C.dhcp, mut message C.dhcp_msg, kind u8) {
	if net_active_driver != driver_rtl8169 { return }
	match kind {
		C.DHCP_DISCOVER {
			realtek_dhcp_trace.discover++
			// Allow unicast replies on the first two tries. If neither gets
			// an offer, ask the server to broadcast before we have an address.
			realtek_dhcp_broadcast = client.tries >= 2
		}
		C.DHCP_REQUEST {
			realtek_dhcp_trace.request++
			if client.state != C.DHCP_STATE_REQUESTING { return }
		}
		else { return }
	}
	if realtek_dhcp_broadcast {
		message.flags |= C.lwip_htons(u16(0x8000))
		realtek_dhcp_trace.broadcast++
	}
}

fn dhcp_be16(bytes &u8, offset u32) u32 {
	return unsafe { u32(bytes[offset]) << 8 | u32(bytes[offset + 1]) }
}

// Count a reply before IPv4 and DHCP validation can discard it. The counters
// describe complete, untagged BOOTP replies seen on the Ethernet interface.
fn trace_dhcp_reply(frame voidptr, length u32) {
	if net_active_driver != driver_rtl8169 || !net_boot_dhcp || length < 282 { return }
	client := dhcp_client()
	if client == unsafe { nil } || C.dhcp_supplied_address(&net_physical_netif) != 0 { return }
	bytes := unsafe { &u8(frame) }
	unsafe {
		if dhcp_be16(bytes, 12) != 0x0800 || bytes[14] >> 4 != 4 || bytes[23] != 17
			|| dhcp_be16(bytes, 20) & 0x3fff != 0 {
			return
		}
		ihl := u32(bytes[14] & 15) * 4
		ip_length := dhcp_be16(bytes, 16)
		if ihl < 20 || ip_length < ihl + 8 + 240 || ip_length > length - 14 { return }
		udp := 14 + ihl
		udp_length := dhcp_be16(bytes, udp + 4)
		if udp_length < 248 || udp_length > ip_length - ihl || dhcp_be16(bytes, udp) != 67
			|| dhcp_be16(bytes, udp + 2) != 68 {
			return
		}
		bootp := udp + 8
		if bytes[bootp] != 2 || bytes[bootp + 1] != 1 || bytes[bootp + 2] != 6
			|| dhcp_be16(bytes, bootp + 236) != 0x6382 || dhcp_be16(bytes, bootp + 238) != 0x5363 {
			return
		}
		realtek_dhcp_trace.replies++
		xid := dhcp_be16(bytes, bootp + 4) << 16 | dhcp_be16(bytes, bootp + 6)
		if client.xid != xid || C.memcmp(bytes + bootp + 28, &net_active_mac[0], 6) != 0 {
			realtek_dhcp_trace.other_client++
			return
		}
		end := udp + udp_length
		mut offset := bootp + 240
		for offset < end {
			option := bytes[offset]
			offset++
			if option == 0 { continue }
			if option == 255 || offset == end { return }
			size := u32(bytes[offset])
			offset++
			if size > end - offset { return }
			if option == 53 && size == 1 {
				match bytes[offset] {
					C.DHCP_OFFER { realtek_dhcp_trace.offers++ }
					C.DHCP_ACK { realtek_dhcp_trace.acks++ }
					C.DHCP_NAK { realtek_dhcp_trace.naks++ }
					else {}
				}
				return
			}
			offset += size
		}
	}
}
