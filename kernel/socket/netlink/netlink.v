// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module netlink

import proc
import kbudget
import stat
import klock
import event.eventstruct
import event
import errno
import resource
import file
import katomic
import socket.inet
import socket.public as sock_pub

// A small NETLINK_ROUTE (rtnetlink) socket. It reports lo and the currently
// attached eth0, along with their addresses and routes. This is what
// `ip addr` and `ip route` ask for, and what
// runc asks when it brings lo up in a container (RTM_GETLINK by name, then an
// RTM_NEWLINK). Unsupported changes fail with EOPNOTSUPP: acknowledging a
// change that did not reach the stack would mislead network administrators.

// nlmsghdr types.
const nlmsg_noop = u16(1)
const nlmsg_error = u16(2)
const nlmsg_done = u16(3)
const rtm_newlink = u16(16)
const rtm_getlink = u16(18)
const rtm_setlink = u16(19)
const rtm_newaddr = u16(20)
const rtm_getaddr = u16(22)
const rtm_newroute = u16(24)
const rtm_getroute = u16(26)

// nlmsghdr flags.
const nlm_f_request = u16(1)
const nlm_f_multi = u16(2)
const nlm_f_ack = u16(4)
const nlm_f_dump = u16(0x300) // NLM_F_ROOT | NLM_F_MATCH
const msg_peek = 0x02
const msg_trunc = 0x20

const af_inet = u8(2)
const af_inet6 = u8(10)
const enodev = 19
const eopnotsupp = 95

// Operational states.
const if_oper_unknown = u8(0)
const if_oper_down = u8(2)
const if_oper_up = u8(6)

// Attribute types.
const ifla_address = u16(1)
const ifla_broadcast = u16(2)
const ifla_ifname = u16(3)
const ifla_mtu = u16(4)
const ifla_txqlen = u16(13)
const ifla_operstate = u16(16)
const ifa_address = u16(1)
const ifa_local = u16(2)
const ifa_label = u16(3)
const ifa_broadcast = u16(4)
const rta_dst = u16(1)
const rta_oif = u16(4)
const rta_gateway = u16(5)
const rta_prefsrc = u16(7)
const rta_table = u16(15)

const ifa_f_permanent = u8(0x80)
const rt_table_main = u8(254)
const rt_scope_universe = u8(0)
const rt_scope_link = u8(253)
const rt_scope_host = u8(254)
const rtprot_kernel = u8(2)
const rtprot_static = u8(4)
const rtprot_dhcp = u8(16)
const rtn_unicast = u8(1)

pub struct SockaddrNl {
pub mut:
	nl_family u16
	nl_pad    u16
	nl_pid    u32
	nl_groups u32
}

pub struct NetlinkSocket {
pub mut:
	kernel_charge kbudget.Charge
	receive_reservation int = 262144
	stat     stat.Stat
	refcount int
	l        klock.Lock
	status   int
	can_mmap bool
	event    eventstruct.Event

	protocol int
	nl_pid   u32
	groups   u32
	bound    bool
	// Reply datagrams waiting to be received, one per request sent.
	rx            [][]u8
	receive_limit int = 262144
	send_limit    int = 262144
	queued_bytes  int // Readable datagrams and active reservations.
	receive_space eventstruct.Event
	// The interface box its descriptor is made with, freed with the socket.
	box &resource.Resource = unsafe { nil }
}

// NETLINK_ROUTE is the only family there is. Any other -- kernel uevents,
// generic netlink, netfilter -- is refused as Linux refuses a family it was
// built without, so a program sees EPROTONOSUPPORT and takes its fallback.
// Handing it a socket that answers as rtnetlink would leave a uevent listener
// waiting for ever, and hand a generic-netlink client replies it cannot parse.
const netlink_route = 0

pub fn create(@type int, protocol int) ?&NetlinkSocket {
	if protocol != netlink_route {
		errno.set(errno.eprotonosupport)
		return none
	}
	charge := proc.reserve_kernel(.socket, 2 * 262144 + 8192)?
	mut s := &NetlinkSocket{
		kernel_charge: charge
		protocol: protocol
		status:   file.pollout
	}
	s.stat.mode = stat.ifsock | 0o777
	s.box = &resource.Resource(s) @[freed]
	return s
}

// ── little-endian buffer helpers ─────────────────────────────────────────────

fn put_u16(mut b []u8, v u16) {
	b << u8(v)
	b << u8(v >> 8)
}

fn put_u32(mut b []u8, v u32) {
	b << u8(v)
	b << u8(v >> 8)
	b << u8(v >> 16)
	b << u8(v >> 24)
}

fn align4(mut b []u8) {
	for b.len % 4 != 0 {
		b << u8(0)
	}
}

fn read_u16(buf voidptr, off u64) u16 {
	p := unsafe { &u8(u64(buf) + off) }
	return u16(unsafe { p[0] }) | (u16(unsafe { p[1] }) << 8)
}

fn read_u32(buf voidptr, off u64) u32 {
	p := unsafe { &u8(u64(buf) + off) }
	return u32(unsafe { p[0] }) | (u32(unsafe { p[1] }) << 8) | (u32(unsafe { p[2] }) << 16) | (u32(unsafe { p[3] }) << 24)
}

// ── message builders ─────────────────────────────────────────────────────────

// Start a message in `m`, returning where it starts so finish_message can
// fill in its length.
fn start_message(mut m []u8, kind u16, flags u16, seq u32, pid u32) int {
	start := m.len
	put_u32(mut m, 0)
	put_u16(mut m, kind)
	put_u16(mut m, flags)
	put_u32(mut m, seq)
	put_u32(mut m, pid)
	return start
}

fn finish_message(mut m []u8, start int) {
	align4(mut m)
	total := u32(m.len - start)
	m[start] = u8(total)
	m[start + 1] = u8(total >> 8)
	m[start + 2] = u8(total >> 16)
	m[start + 3] = u8(total >> 24)
}

fn put_attr_bytes(mut m []u8, kind u16, data &u8, len int) {
	put_u16(mut m, u16(4 + len))
	put_u16(mut m, kind)
	for i in 0 .. len {
		m << unsafe { data[i] }
	}
	align4(mut m)
}

fn put_attr_u32(mut m []u8, kind u16, value u32) {
	put_u16(mut m, 8)
	put_u16(mut m, kind)
	put_u32(mut m, value)
}

fn put_attr_u8(mut m []u8, kind u16, value u8) {
	put_u16(mut m, 5)
	put_u16(mut m, kind)
	m << value
	align4(mut m)
}

fn put_attr_string(mut m []u8, kind u16, text string) {
	put_u16(mut m, u16(4 + text.len + 1))
	put_u16(mut m, kind)
	for i in 0 .. text.len {
		m << text[i]
	}
	m << u8(0)
	align4(mut m)
}

fn put_link(mut m []u8, iface inet.Interface, seq u32, pid u32, multi bool) {
	start := start_message(mut m, rtm_newlink, if multi { nlm_f_multi } else { u16(0) }, seq,
		pid)
	// ifinfomsg.
	m << u8(0) // ifi_family = AF_UNSPEC
	m << u8(0)
	put_u16(mut m, iface.kind)
	put_u32(mut m, iface.index)
	put_u32(mut m, iface.flags)
	put_u32(mut m, 0) // ifi_change
	put_attr_string(mut m, ifla_ifname, iface.name)
	put_attr_u32(mut m, ifla_mtu, iface.mtu)
	put_attr_u32(mut m, ifla_txqlen, iface.txqlen)
	put_attr_u8(mut m, ifla_operstate, if iface.kind == inet.arphrd_ether {
		if iface.flags & inet.iff_lower_up != 0 { if_oper_up } else { if_oper_down }
	} else {
		if_oper_unknown
	})
	mut broadcast := [6]u8{}
	if iface.kind == inet.arphrd_ether {
		for i in 0 .. 6 {
			broadcast[i] = 0xff
		}
	}
	put_attr_bytes(mut m, ifla_address, &iface.mac[0], 6)
	put_attr_bytes(mut m, ifla_broadcast, &broadcast[0], 6)
	finish_message(mut m, start)
}

fn put_address(mut m []u8, iface inet.Interface, seq u32, pid u32) {
	start := start_message(mut m, rtm_newaddr, nlm_f_multi, seq, pid)
	loopback := iface.kind == inet.arphrd_loopback
	// ifaddrmsg.
	m << af_inet
	m << inet.prefix_length(iface.netmask)
	m << if loopback || iface.static_ipv4 { ifa_f_permanent } else { u8(0) }
	m << if loopback { rt_scope_host } else { rt_scope_universe }
	put_u32(mut m, iface.index)
	put_attr_u32(mut m, ifa_address, iface.address)
	put_attr_u32(mut m, ifa_local, iface.address)
	if !loopback {
		put_attr_u32(mut m, ifa_broadcast, iface.address | ~iface.netmask)
	}
	put_attr_string(mut m, ifa_label, iface.name)
	finish_message(mut m, start)
}

fn put_ipv6_address(mut m []u8, index u32, address inet.IPv6InterfaceAddress, seq u32, pid u32) {
	start := start_message(mut m, rtm_newaddr, nlm_f_multi, seq, pid)
	m << af_inet6
	m << address.prefix
	m << address.flags
	m << address.scope
	put_u32(mut m, index)
	put_attr_bytes(mut m, ifa_address, unsafe { &address.bytes[0] }, 16)
	finish_message(mut m, start)
}

fn put_route(mut m []u8, iface inet.Interface, seq u32, pid u32, default_route bool) {
	start := start_message(mut m, rtm_newroute, nlm_f_multi, seq, pid)
	// rtmsg.
	m << af_inet
	m << if default_route { u8(0) } else { inet.prefix_length(iface.netmask) }
	m << u8(0) // rtm_src_len
	m << u8(0) // rtm_tos
	m << rt_table_main
	m << if !default_route { rtprot_kernel } else if iface.static_ipv4 { rtprot_static } else { rtprot_dhcp }
	m << if default_route { rt_scope_universe } else { rt_scope_link }
	m << rtn_unicast
	put_u32(mut m, 0) // rtm_flags
	put_attr_u32(mut m, rta_table, u32(rt_table_main))
	if default_route {
		put_attr_u32(mut m, rta_gateway, iface.gateway)
	} else {
		put_attr_u32(mut m, rta_dst, iface.address & iface.netmask)
		put_attr_u32(mut m, rta_prefsrc, iface.address)
	}
	put_attr_u32(mut m, rta_oif, iface.index)
	finish_message(mut m, start)
}

// The interface a non-dump RTM_GETLINK names by index or IFLA_IFNAME. One
// that names neither gets lo, which is all such a request has ever wanted here.
fn requested_link(list []inet.Interface, request voidptr, length u64) ?inet.Interface {
	if length < 32 {
		return list[0]
	}
	index := read_u32(request, 20)
	mut off := u64(32)
	for off + 4 <= length {
		attr_len := u64(read_u16(request, off))
		if attr_len < 4 || off + attr_len > length {
			break
		}
		if read_u16(request, off + 2) == ifla_ifname {
			name := unsafe { tos_clone(&u8(u64(request) + off + 4)) }
			defer {
				unsafe { name.free() }
			}
			for iface in list {
				if iface.name == name {
					return iface
				}
			}
			return none
		}
		off += (attr_len + 3) & ~u64(3)
	}
	if index == 0 {
		return list[0]
	}
	for iface in list {
		if iface.index == index {
			return iface
		}
	}
	return none
}

// An NLMSG_ERROR carrying `code` (0 is a plain ACK), echoing the request header.
fn put_ack(mut m []u8, seq u32, pid u32, code i32, request voidptr, request_len u64) {
	start := start_message(mut m, nlmsg_error, 0, seq, pid)
	put_u32(mut m, u32(code)) // errno (negative on real errors; 0 = ACK)
	// The original request header (first 16 bytes) follows.
	copy_len := if request_len < 16 { request_len } else { u64(16) }
	rp := unsafe { &u8(request) }
	for i := u64(0); i < copy_len; i++ {
		m << unsafe { rp[i] }
	}
	for m.len - start < 36 {
		m << u8(0)
	}
	finish_message(mut m, start)
}

fn put_done(mut m []u8, seq u32, pid u32) {
	start := start_message(mut m, nlmsg_done, nlm_f_multi, seq, pid)
	put_u32(mut m, 0) // NLMSG_DONE payload: error = 0
	finish_message(mut m, start)
}

// Turn one request datagram into its reply datagram and queue it.
fn (mut this NetlinkSocket) handle_request(buf voidptr, count u64) bool {
	// Queued on rx, or freed here when empty; read() and recvmsg() free it.
	// Nothing slices it, so growing can free each outgrown block.
	scratch := proc.reserve_kernel(.scratch, u64(this.receive_reservation) * 2 + 65536) or { return false }
	defer { kbudget.release(scratch) }
	mut reply := []u8{cap: 1024} @[freed]
	reply.flags |= .noslices
	mut off := u64(0)
	for off + 16 <= count {
		msg_len := read_u32(buf, off)
		if msg_len < 16 {
			break
		}
		if u64(msg_len) > count - off {
			break
		}
		msg_type := read_u16(buf, off + 4)
		msg_flags := read_u16(buf, off + 6)
		seq := read_u32(buf, off + 8)
		pid := read_u32(buf, off + 12)
		req := voidptr(u64(buf) + off)

		is_dump := (msg_flags & nlm_f_dump) == nlm_f_dump
		// RTM_GET* types are the ones that are 2 mod 4.
		is_get := msg_type >= rtm_newlink && msg_type & 3 == 2
		if msg_type == rtm_getlink && is_dump {
			list := inet.interfaces()
			for iface in list {
				put_link(mut reply, iface, seq, pid, true)
			}
			unsafe { list.free() }
			put_done(mut reply, seq, pid)
		} else if msg_type == rtm_getlink {
			list := inet.interfaces()
			if iface := requested_link(list, req, u64(msg_len)) {
				put_link(mut reply, iface, seq, pid, false)
			} else {
				put_ack(mut reply, seq, pid, -enodev, req, u64(msg_len))
			}
			unsafe { list.free() }
		} else if msg_type == rtm_getaddr && is_dump {
			family := if msg_len > 16 { unsafe { *(&u8(u64(req) + 16)) } } else { u8(0) }
			list := inet.interfaces()
			for iface in list {
				if iface.address != 0 && (family == 0 || family == af_inet) {
					put_address(mut reply, iface, seq, pid)
				}
				if family == 0 || family == af_inet6 {
					for slot := u32(0); slot < 6; slot++ {
						if address := inet.ipv6_address(iface.index, slot) {
							put_ipv6_address(mut reply, iface.index, address, seq, pid)
						}
					}
				}
			}
			unsafe { list.free() }
			put_done(mut reply, seq, pid)
		} else if msg_type == rtm_getroute && is_dump {
			list := inet.interfaces()
			for iface in list {
				if iface.kind != inet.arphrd_ether || iface.address == 0 {
					continue
				}
				if iface.gateway != 0 {
					put_route(mut reply, iface, seq, pid, true)
				}
				put_route(mut reply, iface, seq, pid, false)
			}
			unsafe { list.free() }
			put_done(mut reply, seq, pid)
		} else if is_get && is_dump {
			// Neighbours, rules, qdiscs and the rest: there are none to list.
			put_done(mut reply, seq, pid)
		} else if is_get {
			// A lookup that is not answered would leave its caller waiting.
			put_ack(mut reply, seq, pid, -eopnotsupp, req, u64(msg_len))
		} else if (msg_type == rtm_newaddr || msg_type == rtm_newlink) && isolated_loopback_request(req, u64(msg_len)) {
			// Bringing up the loopback of a network namespace of its own, as
			// bubblewrap does: it is up with 127.0.0.1/8 already.
			if msg_flags & nlm_f_ack != 0 {
				put_ack(mut reply, seq, pid, 0, req, u64(msg_len))
			}
		} else {
			// Failed requests always receive NLMSG_ERROR, even without NLM_F_ACK.
			// No mutable interface/route API exists yet; never report a change
			// as successful when the packet stack did not apply it.
			put_ack(mut reply, seq, pid, -eopnotsupp, req, u64(msg_len))
		}
		if reply.cap > this.receive_limit { unsafe { reply.free() }; return false }
		off += u64((msg_len + 3) & u32(0xfffffffc))
	}
	if reply.len == 0 {
		unsafe { reply.free() }
		return true
	}
	// Charge retained capacity plus reply-array metadata, so tiny requests
	// cannot keep a kilobyte allocation for every 36-byte error indefinitely.
	charge := reply.cap + 64
	if charge > this.receive_limit || this.queued_bytes > this.receive_limit - charge {
		unsafe { reply.free() }
		return false
	}
	this.queued_bytes += charge
	this.rx.flags |= .noslices
	// Transfer the buffer header. Appending a nested array clones its data.
	this.rx.insert(this.rx.len, unsafe { &reply })
	this.status |= file.pollin
	event.trigger(mut this.event, false)
	return true
}

// ── resource methods ─────────────────────────────────────────────────────────

fn (mut this NetlinkSocket) write(_handle voidptr, buf voidptr, _loc u64, count u64) ?i64 {
	this.l.acquire()
	defer {
		this.l.release()
	}
	if count > u64(this.send_limit) {
		errno.set(errno.emsgsize)
		return none
	}
	if !this.handle_request(buf, count) {
		errno.set(errno.enobufs)
		return none
	}
	return i64(count)
}

fn (mut this NetlinkSocket) lock_reply(_handle voidptr) ? {
	this.l.acquire()
	handle := unsafe { &file.Handle(_handle) }
	for this.rx.len == 0 {
		if _handle != unsafe { nil } && handle.flags & resource.o_nonblock != 0 {
			this.l.release()
			errno.set(errno.ewouldblock)
			return none
		}
		this.l.release()
		event.await_one(mut this.event, true) or {
			errno.set(errno.eintr)
			return none
		}
		this.l.acquire()
	}
}

fn (mut this NetlinkSocket) consume_reply_locked(mut datagram []u8) {
	this.release_receive_charge_locked(datagram.cap + 64)
	this.rx.delete(0)
	if this.rx.len == 0 {
		this.status &= ~file.pollin
	}
	unsafe { datagram.free() }
}

fn (mut this NetlinkSocket) read(_handle voidptr, buf voidptr, _loc u64, count u64) ?i64 {
	return this.read_datagram(_handle, buf, count, 0)
}

pub fn (mut this NetlinkSocket) read_datagram(_handle voidptr, buf voidptr, count u64, flags int) ?i64 {
	this.lock_reply(_handle)?
	defer { this.l.release() }
	mut datagram := this.rx[0]
	length := u64(datagram.len)
	copied := if length < count { length } else { count }
	if copied != 0 { unsafe { C.memcpy(buf, datagram.data, copied) } }
	if flags & msg_peek == 0 {
		this.consume_reply_locked(mut datagram)
	}
	return i64(if flags & msg_trunc != 0 { length } else { copied })
}

pub fn (mut this NetlinkSocket) bind(_handle voidptr, _addr voidptr, addrlen u32) ? {
	if _addr != unsafe { nil } && addrlen >= u32(sizeof(SockaddrNl)) {
		addr := unsafe { &SockaddrNl(_addr) }
		this.nl_pid = addr.nl_pid
		this.groups = addr.nl_groups
	}
	this.bound = true
}

pub fn (mut this NetlinkSocket) sockname(_handle voidptr, _addr voidptr, addrlen &u32) ? {
	mut out := SockaddrNl{
		nl_family: u16(sock_pub.af_netlink)
		nl_pid:    this.nl_pid
		nl_groups: this.groups
	}
	mut want := unsafe { *addrlen }
	if want > u32(sizeof(SockaddrNl)) {
		want = u32(sizeof(SockaddrNl))
	}
	unsafe { C.memcpy(_addr, voidptr(&out), want) }
	unsafe {
		*addrlen = u32(sizeof(SockaddrNl))
	}
}

pub fn (mut this NetlinkSocket) recvmsg(_handle voidptr, msg &sock_pub.MsgHdr, flags int) ?u64 {
	// iproute2 first requests the length with an empty MSG_PEEK|MSG_TRUNC
	// receive. Keep the queued array and its budget charge until a real read.
	this.lock_reply(_handle)?
	defer { this.l.release() }
	mut datagram := this.rx[0]
	// Scatter the datagram across the caller's iovecs.
	length := u64(datagram.len)
	mut transferred := u64(0)
	mut left := length
	for i := u64(0); i < msg.msg_iovlen; i++ {
		if left == 0 {
			break
		}
		iov := unsafe { &msg.msg_iov[i] }
		n := if iov.iov_len < left { iov.iov_len } else { left }
		if n != 0 {
			unsafe { C.memcpy(iov.iov_base, voidptr(u64(datagram.data) + transferred), n) }
		}
		transferred += n
		left -= n
	}
	unsafe {
		msg.msg_controllen = 0
		msg.msg_flags = if left > 0 { msg_trunc } else { 0 }
	}
	// Every reply comes from the kernel, port 0. iproute2 and busybox ip skip
	// any message whose sender has another port, so leaving the caller's
	// uninitialised address there made `ip addr` wait for a reply for ever.
	if msg.msg_name != unsafe { nil } {
		write_kernel_source(msg.msg_name, unsafe { &msg.msg_namelen })
	}
	if flags & msg_peek == 0 {
		this.consume_reply_locked(mut datagram)
	}
	return if flags & msg_trunc != 0 { length } else { transferred }
}

pub fn (mut this NetlinkSocket) connect(_handle voidptr, _addr voidptr, addrlen u32) ? {
	// Netlink "connects" to the kernel; nothing to establish.
}

pub fn (mut this NetlinkSocket) peername(_handle voidptr, _addr voidptr, addrlen &u32) ? {
	mut out := SockaddrNl{
		nl_family: u16(sock_pub.af_netlink)
	}
	mut want := unsafe { *addrlen }
	if want > u32(sizeof(SockaddrNl)) {
		want = u32(sizeof(SockaddrNl))
	}
	unsafe { C.memcpy(_addr, voidptr(&out), want) }
	unsafe {
		*addrlen = u32(sizeof(SockaddrNl))
	}
}

pub fn (mut this NetlinkSocket) shutdown(_handle voidptr, how int) ? {}

pub fn (mut this NetlinkSocket) listen(_handle voidptr, backlog int) ? {
	errno.set(errno.eopnotsupp)
	return none
}

pub fn (mut this NetlinkSocket) accept(_handle voidptr) ?&resource.Resource {
	errno.set(errno.eopnotsupp)
	return none
}

pub fn (mut this NetlinkSocket) getsockopt(_handle voidptr, level int, optname int) ?int {
	this.l.acquire()
	defer { this.l.release() }
	if level == sock_pub.sol_socket {
		if optname == sock_pub.so_sndbuf { return this.send_limit }
		if optname == sock_pub.so_rcvbuf { return this.receive_limit }
	}
	errno.set(errno.enoprotoopt)
	return none
}

pub fn (mut this NetlinkSocket) setsockopt(_handle voidptr, level int, optname int, value int) ? {
	this.l.acquire()
	defer { this.l.release() }
	if level != sock_pub.sol_socket || (optname != sock_pub.so_sndbuf && optname != sock_pub.so_rcvbuf) {
		errno.set(errno.enoprotoopt)
		return none
	}
	if value < 0 {
		errno.set(errno.einval)
		return none
	}
	limit := if value < 2048 {
		4096
	} else if value > 2097152 {
		4194304
	} else {
		value * 2
	}
	if optname == sock_pub.so_sndbuf {
		this.send_limit = limit
	} else {
		if limit > this.receive_reservation {
			if !proc.grow_kernel(mut this.kernel_charge, u64(limit - this.receive_reservation) * 2) { return none }
			this.receive_reservation = limit
		}
		previous := this.receive_limit
		this.receive_limit = limit
		if limit > previous { event.trigger(mut this.receive_space, true) }
	}
}

// Write the address a received datagram came from: the kernel, pid 0. runc's
// netlink library asserts the source of every reply is a netlink sockaddr.
pub fn write_kernel_source(addr voidptr, addrlen &u32) {
	if addr == unsafe { nil } || addrlen == unsafe { nil } {
		return
	}
	mut out := SockaddrNl{
		nl_family: u16(sock_pub.af_netlink)
	}
	mut want := unsafe { *addrlen }
	if want > u32(sizeof(SockaddrNl)) {
		want = u32(sizeof(SockaddrNl))
	}
	unsafe { C.memcpy(addr, voidptr(&out), want) }
	unsafe {
		*addrlen = u32(sizeof(SockaddrNl))
	}
}

fn (mut this NetlinkSocket) ioctl(handle voidptr, request u64, argp voidptr) ?int {
	if inet.is_interface_ioctl(request) {
		return inet.interface_ioctl(request, argp)
	}
	return resource.default_ioctl(handle, request, argp)
}

fn (mut this NetlinkSocket) unref(_handle voidptr) ? {
	// A capacity waiter keeps the socket, but must look up the descriptor
	// again when the last reference to its original file description closes.
	if _handle != unsafe { nil } { event.trigger(mut this.receive_space, true) }
	if katomic.dec(mut &this.refcount) {
		return
	}
	kbudget.release(this.kernel_charge)
	// The last descriptor is gone, and with it anything that could still be
	// waiting for a reply. runc opens one of these for every container.
	for i in 0 .. this.rx.len {
		unsafe { this.rx[i].free() }
	}
	unsafe {
		this.rx.free()
		free(voidptr(this.box))
		free(this)
	}
}

fn (mut this NetlinkSocket) grow(_handle voidptr, _new_size u64) ? {}

fn (mut this NetlinkSocket) link(_handle voidptr) ? {}

fn (mut this NetlinkSocket) unlink(_handle voidptr) ? {}

fn (mut this NetlinkSocket) mmap(_handle voidptr, _page u64, _flags int) voidptr {
	return 0
}

// Receive space can be held by a registered notification before its datagram
// becomes readable. The notification owns this buffer and its socket pin.
pub struct ReservedDatagram {
mut:
	data []u8
}

pub fn prepare_kernel_datagram(data voidptr, length int) ReservedDatagram {
	mut payload := []u8{len: length} @[freed]
	unsafe { C.memcpy(payload.data, data, length) }
	return ReservedDatagram{data: unsafe { payload }}
}

pub fn (mut datagram ReservedDatagram) free() {
	unsafe { datagram.data.free() }
}

pub fn (mut this NetlinkSocket) try_reserve_datagram(datagram &ReservedDatagram) (bool, u64) {
	charge := datagram.data.cap + 64
	this.l.acquire()
	defer { this.l.release() }
	if this.queued_bytes != 0 && this.queued_bytes > this.receive_limit - charge {
		return false, event.generation(mut this.receive_space)
	}
	this.queued_bytes += charge
	return true, 0
}

pub fn (mut this NetlinkSocket) wait_receive_space(generation u64) ? {
	event.await_one_from_generation(mut this.receive_space, true, generation) or {
		errno.set(u64(proc.interrupted_errno))
		return none
	}
}

fn (mut this NetlinkSocket) release_receive_charge_locked(charge int) {
	this.queued_bytes -= charge
	event.trigger(mut this.receive_space, true)
}

pub fn (mut this NetlinkSocket) discard_reserved_datagram(mut datagram ReservedDatagram) {
	this.l.acquire()
	this.release_receive_charge_locked(datagram.data.cap + 64)
	this.l.release()
	datagram.free()
}

// Publish the existing reservation. Even a new, smaller receive limit does
// not discard it. The final byte carries the kernel caller's result.
pub fn (mut this NetlinkSocket) queue_reserved_datagram(mut datagram ReservedDatagram, result u8) {
	datagram.data[datagram.data.len - 1] = result
	this.l.acquire()
	this.rx.flags |= .noslices
	// Transfer the buffer header, as handle_request does.
	this.rx.insert(this.rx.len, unsafe { &datagram.data })
	this.status |= file.pollin
	event.trigger(mut this.event, false)
	this.l.release()
}

// A change to interface 1 (ifaddrmsg and ifinfomsg both keep the index at
// byte 4 of their header) from a caller in a network namespace its own user
// namespace owns, holding CAP_NET_ADMIN there. Such a namespace has only a
// loopback, which is already configured, so the change is a no-op.
fn isolated_loopback_request(req voidptr, length u64) bool {
	if inet.in_initial_network_namespace() || length < 24 {
		return false
	}
	process := proc.current_thread().process
	if !proc.has_namespace_capability(process, proc.cap_net_admin, process.ns.net.owner_user) {
		return false
	}
	return read_u32(req, 20) == 1
}
