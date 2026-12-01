// SPDX-License-Identifier: GPL-2.0-only OR MIT
module dcp

const iomfb_packet_header_size = u32(12)
const iomfb_channel_size = u32(0x8000)
const iomfb_packet_alignment = u32(0x40)
const iomfb_max_call_depth = 8

struct IomfbCall {
	offset     u16
	context    u8
	length     u32
	input_len  u32
	output_len u32
	tag        u32
}

struct IomfbCalls {
mut:
	depth     int
	frames    [iomfb_max_call_depth]IomfbCall
	completed [iomfb_max_call_depth]bool
}

fn (mut calls IomfbCalls) push(tag string, input_len u32, output_len u32) ?(IomfbCall, int) {
	length := u64(iomfb_packet_header_size) + input_len + output_len
	if tag.len != 4 || calls.depth >= iomfb_max_call_depth || length > iomfb_channel_size {
		return none
	}
	level := calls.depth
	mut offset := u32(0)
	if level > 0 {
		// CMD and nested CB commands use the same outgoing buffer.
		parent := calls.frames[level - 1]
		end := u32(parent.offset) + parent.length
		offset = (end + iomfb_packet_alignment - 1) & ~(iomfb_packet_alignment - 1)
	}
	if offset + length > iomfb_channel_size {
		return none
	}
	call := IomfbCall{
		offset:     u16(offset)
		context:    if level == 0 { u8(2) } else { u8(0) }
		length:     u32(length)
		input_len:  input_len
		output_len: output_len
		tag:        (u32(tag[0]) << 24) | (u32(tag[1]) << 16) | (u32(tag[2]) << 8) | u32(tag[3])
	}
	calls.frames[level] = call
	calls.completed[level] = false
	calls.depth++
	return call, level
}

fn (calls &IomfbCalls) pending_ack(context u8, offset u16, length u32) ?IomfbCall {
	if calls.depth == 0 {
		return none
	}
	call := calls.frames[calls.depth - 1]
	if context != call.context {
		return none
	}
	// Firmware can acknowledge by context alone. Read the response from the
	// outstanding call's slot, even when the mailbox supplies no offset.
	if length == 0 {
		if offset != 0 && offset != call.offset {
			return none
		}
	} else if offset != call.offset || length != call.length {
		return none
	}
	return call
}

fn (mut calls IomfbCalls) complete() {
	calls.depth--
	calls.completed[calls.depth] = true
}

fn (mut calls IomfbCalls) accept_ack(transmit u64, message u64) bool {
	context := u8((message >> 8) & 0xf)
	offset := u16((message >> 16) & 0xffff)
	length := u32(message >> 32)
	call := calls.pending_ack(context, offset, length) or { return false }
	packet := transmit + u64(call.offset)
	if read_le32_at(packet) != call.tag || read_le32_at(packet + 4) != call.input_len
		|| read_le32_at(packet + 8) != call.output_len {
		return false
	}
	calls.complete()
	return true
}

@[inline]
fn read_le32_at(address u64) u32 {
	p := unsafe { &u8(address) }
	return unsafe { u32(p[0]) | (u32(p[1]) << 8) | (u32(p[2]) << 16) | (u32(p[3]) << 24) }
}
