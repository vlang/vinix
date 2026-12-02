// SPDX-License-Identifier: GPL-2.0-only
module inet

import errno
import socket.public as sock_pub
import usercopy

const ipproto_icmp = 1
const ipproto_icmpv6 = 58
const icmp6_filter = 1
const sol_raw = 255
const ipv6_checksum = 7
const ipv6_2292hoplimit = 8
const ipv6_recvhoplimit = 51
const ipv6_hoplimit = 52
const ipv6_recverr = 25
const ip_recvttl = 12

fn C.vinix_socket_receive_hoplimit(socket &C.vinix_socket) i32
fn C.vinix_socket_icmp6_filter(socket &C.vinix_socket, filter voidptr, set i32)
fn C.vinix_socket_new_echo(family i32, protocol i32) &C.vinix_socket
fn C.vinix_socket_bind_echo(socket &C.vinix_socket, endpoint &C.vinix_net_endpoint) i32
fn C.vinix_socket_echo_port(socket &C.vinix_socket) u16

fn icmp_protocol(family int) int {
	return if family == sock_pub.af_inet6 { ipproto_icmpv6 } else { ipproto_icmp }
}

fn (this &InetSocket) is_echo_socket() bool {
	return this.socktype == sock_pub.sock_dgram && this.protocol == icmp_protocol(this.family)
}

fn (this &InetSocket) is_recverr_option(level int, option int) bool {
	return (level == ipproto_ip && option == ip_recverr)
		|| (this.family == sock_pub.af_inet6 && this.is_echo_socket() && level == ipproto_ipv6
		&& option == ipv6_recverr)
}

pub fn is_icmp6_filter(level int, option int) bool {
	return level == ipproto_icmpv6 && option == icmp6_filter
}

pub fn (this &InetSocket) transfer_icmp6_filter(address u64, length u32, set bool) ?u32 {
	if this.protocol != ipproto_icmpv6 {
		errno.set(errno.enoprotoopt)
		return none
	}
	size := u32(32)
	if set && length < size {
		errno.set(errno.einval)
		return none
	}
	filter := C.vinix_stack_alloc(size)
	if set && !usercopy.copy_from_user(filter, address, size) {
		errno.set(errno.efault)
		return none
	}
	net_lock.acquire()
	C.vinix_socket_icmp6_filter(this.handle, filter, int(set))
	net_lock.release()
	used := if length < size { length } else { size }
	if !set && !usercopy.copy_to_user(address, filter, used) {
		errno.set(errno.efault)
		return none
	}
	return used
}

fn (this &InetSocket) hoplimit_control_bit(level int, option int) int {
	if this.family == sock_pub.af_inet {
		return if level == ipproto_ip && option == ip_recvttl { 4 } else { 0 }
	}
	if level != ipproto_ipv6 { return 0 }
	return match option {
		ipv6_2292hoplimit { 1 }
		ipv6_recvhoplimit { 2 }
		else { 0 }
	}
}

struct HoplimitControl {
	length u64
	level  i32
	kind   i32
	value  i32
	pad    i32
}

fn (mut this InetSocket) write_hoplimit(msg &sock_pub.MsgHdr, hoplimit i32) {
	capacity := msg.msg_controllen
	unsafe { msg.msg_controllen = 0 }
	if hoplimit < 0 { return }
	this.l.acquire()
	options := this.hoplimit_options
	this.l.release()
	for bit, kind in [ipv6_2292hoplimit, ipv6_hoplimit, ip_ttl]! {
		if options & (1 << bit) == 0 { continue }
		available := capacity - msg.msg_controllen
		if available < 20 || msg.msg_control == unsafe { nil } {
			unsafe { msg.msg_flags |= 8 } // MSG_CTRUNC
			return
		}
		control := HoplimitControl{
			length: 20
			level:  if kind == ip_ttl { ipproto_ip } else { ipproto_ipv6 }
			kind:   i32(kind)
			value:  hoplimit
		}
		used := if available < sizeof(HoplimitControl) {
			available
		} else {
			sizeof(HoplimitControl)
		}
		unsafe {
			C.memcpy(voidptr(u64(msg.msg_control) + msg.msg_controllen), &control, used)
			msg.msg_controllen += used
		}
	}
}
