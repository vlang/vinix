// SPDX-License-Identifier: GPL-2.0-or-later
module networkinterfaces

import encoding.binary
import os
import time

#include <linux/rtnetlink.h>
#include <poll.h>
#include <sys/socket.h>

fn C.socket(domain int, kind int, protocol int) int
fn C.sendto(fd i32, data voidptr, len uint, flags i32, addr voidptr, addrlen u32) i32
fn C.recvfrom(fd i32, data voidptr, len uint, flags i32, addr voidptr, addrlen &u32) i32
fn C.poll(fds &C.pollfd, count u64, timeout int) int

struct C.pollfd {
mut:
	fd     int
	events i16
}

fn read_dump(kind u16, request_size int) ![][]u8 {
	fd := C.socket(C.AF_NETLINK, C.SOCK_RAW | C.SOCK_CLOEXEC | C.SOCK_NONBLOCK, C.NETLINK_ROUTE)
	if fd < 0 { return error('cannot open the network interface socket. ${os.last_error()}') }
	defer { C.close(fd) }
	mut request := []u8{len: request_size}
	sequence := u32(1)
	binary.little_endian_put_u32(mut request, u32(request.len))
	binary.little_endian_put_u16_at(mut request, kind + 2, 4) // corresponding RTM_GET*
	binary.little_endian_put_u16_at(mut request, u16(C.NLM_F_REQUEST | C.NLM_F_DUMP), 6)
	binary.little_endian_put_u32_at(mut request, sequence, 8)
	kernel := [u8(C.AF_NETLINK), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]!
	if C.sendto(fd, request.data, uint(request.len), 0, &kernel[0], u32(kernel.len)) != request.len {
		return error('cannot request the network interface dump. ${os.last_error()}')
	}
	mut response := Dump{}
	mut reply := []u8{len: 65536}
	deadline := time.ticks() + 2000
	mut received := 0
	for !response.done {
		mut waiting := C.pollfd{ fd: fd, events: i16(C.POLLIN) }
		remaining := deadline - time.ticks()
		if remaining <= 0 || C.poll(&waiting, 1, int(remaining)) != 1 {
			return error('network interface dump did not finish')
		}
		mut source := [12]u8{}
		mut source_len := u32(source.len)
		count := C.recvfrom(fd, reply.data, uint(reply.len), C.MSG_TRUNC, &source[0], &source_len)
		if count <= 0 || count > reply.len || source_len != u32(source.len) || source != kernel {
			return error('invalid or truncated reply to the network interface request')
		}
		received += int(count)
		if received > 1024 * 1024 { return error('network interface dump is too large') }
		response.parse(reply[..int(count)], kind, sequence)!
	}
	return response.messages
}

pub fn read() !Inventory {
	links := read_dump(rtm_newlink, 32)!
	addresses := read_dump(rtm_newaddr, 24)!
	return decode_inventory(links, addresses)
}

pub fn read_routes() !RouteInventory {
	before := read_dump(rtm_newlink, 32)!
	routes := read_dump(rtm_newroute, 28)!
	after := read_dump(rtm_newlink, 32)!
	return decode_routes(before, routes, after)
}
