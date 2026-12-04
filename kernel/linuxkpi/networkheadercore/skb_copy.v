// SPDX-License-Identifier: GPL-2.0-only
// Original skb_copy_bits signature for the admitted bounded linear profile.
@[translated]
module networkheadercore

#include "linuxkpi_network_net_v_contract.h"

@[typedef]
struct C.vnn_const_skb {}

@[export: 'skb_copy_bits']
pub fn skb_copy_bits(original &C.vnn_const_skb, offset i32, destination voidptr, length i32) i32 {
	skb := unsafe { &C.sk_buff(original) }
	if length < 0 || (length != 0 && destination == unsafe { nil })
		|| !skb_span_valid(skb) { return -14 }
	// Header readers can request a negative offset into reserved headroom.
	// Widen before adding so INT_MIN/INT_MAX cannot wrap the range check.
	headroom := uint(skb.data) - uint(skb.head)
	start := i64(headroom) + i64(offset)
	if start < 0 || u64(start) > u64(skb.tail)
		|| u64(length) > u64(skb.tail) - u64(start) { return -14 }
	if length != 0 {
		unsafe { C.memcpy(destination, skb.head + uint(start), uint(length)) }
	}
	return 0
}
