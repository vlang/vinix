// SPDX-License-Identifier: GPL-2.0-only OR MIT
module dcp

fn test_startup_accepts_an_ack_without_a_mailbox_payload() {
	mut calls := IomfbCalls{}
	call, level := calls.push('A401', 0, 4) or { panic('startup reservation failed') }
	assert call.context == 2
	assert call.offset == 0
	assert call.length == 16
	assert call.tag == 0x41343031
	mut packet := [u8(`1`), `0`, `4`, `A`, 0, 0, 0, 0, 4, 0, 0, 0, 1, 0, 0, 0]!
	transmit := u64(unsafe { &packet[0] })
	packet[8] = 5
	assert !calls.accept_ack(transmit, 0x242)
	assert !calls.completed[level]
	packet[8] = 4
	assert calls.accept_ack(transmit, 0x242)
	assert calls.completed[level]
	assert calls.depth == 0
	assert !calls.accept_ack(transmit, 0x242)
}

fn test_nested_calls_keep_the_outer_packet_and_complete_in_order() {
	mut calls := IomfbCalls{}
	outer, outer_level := calls.push('A401', 0, 4) or { panic('outer reservation failed') }
	nested, nested_level := calls.push('A373', 0, 0) or { panic('nested reservation failed') }
	assert nested.context == 0
	assert nested.offset == 0x40
	assert calls.pending_ack(2, 0, 0) == none
	assert calls.pending_ack(0, 0x80, 0) == none
	assert calls.pending_ack(0, nested.offset, nested.length - 1) == none
	assert calls.pending_ack(0, 0, 0)? == nested
	assert calls.pending_ack(0, nested.offset, 0)? == nested
	assert calls.pending_ack(0, nested.offset, nested.length)? == nested
	mut transmit := [0x50]u8{}
	transmit[0x40] = `3`
	transmit[0x41] = `7`
	transmit[0x42] = `3`
	transmit[0x43] = `A`
	assert calls.accept_ack(u64(unsafe { &transmit[0] }), 0x42)
	assert calls.completed[nested_level]
	assert !calls.completed[outer_level]
	next, next_level := calls.push('A445', 0, 4) or { panic('second nested reservation failed') }
	assert next.offset == nested.offset
	assert !calls.completed[next_level]
	calls.complete()
	assert calls.pending_ack(2, 0, 0)? == outer
	calls.complete()
	assert calls.completed[outer_level]
}

fn test_full_transmit_buffer_refuses_a_nested_call() {
	mut calls := IomfbCalls{}
	_, _ := calls.push('A408', iomfb_channel_size - iomfb_packet_header_size, 0)?
	if _, _ := calls.push('A401', 0, 4) {
		assert false
	}
	assert calls.depth == 1
}
