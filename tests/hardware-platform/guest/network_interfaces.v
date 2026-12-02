// SPDX-License-Identifier: GPL-2.0-or-later
module main

#include <errno.h>
#include <linux/netlink.h>
#include <linux/rtnetlink.h>
#include <net/if.h>
#include <sys/ioctl.h>
#include <sys/socket.h>

fn C.recvmsg(i32, &C.msghdr, i32) isize

struct C.iovec {
mut:
	iov_base voidptr
	iov_len  usize
}

struct C.msghdr {
mut:
	msg_iov    &C.iovec
	msg_iovlen usize
	msg_flags  i32
}

fn ethernet_has_no_ipv4() bool {
	fd := C.socket(af_inet, sock_dgram, 0)
	if fd < 0 { return false }
	defer { C.close(fd) }
	mut request := [40]u8{}
	for i, byte in 'eth0' { request[i] = byte }
	return C.ioctl(fd, u64(C.SIOCGIFADDR), &request) == -1 && C.errno == C.EADDRNOTAVAIL
}

fn scenario_network_interfaces(mut t Test) {
	before := read_text('/proc/net/dev') or {
		t.check(false, 'could not read /proc/net/dev')
		return
	}
	t.check(net_dev_row(before, 'eth0').len == 16, 'eth0 is attached')
	t.check(ethernet_has_no_ipv4(), 'eth0 has no IPv4 lease')
	fd := C.socket(C.AF_NETLINK, C.SOCK_RAW | C.SOCK_NONBLOCK, C.NETLINK_ROUTE)
	if !t.check(fd >= 0, 'open a route netlink socket') { return }
	defer { C.close(fd) }
	// A 16-byte nlmsghdr followed by an empty ifinfomsg asks for all links.
	request := [u8(32), 0, 0, 0, u8(C.RTM_GETLINK), 0, 1, 3, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]!
	destination := [u8(C.AF_NETLINK), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]!
	if !t.check(C.sendto(fd, &request[0], 32, 0, &destination[0], 12) == 32,
		'send RTM_GETLINK') {
		return
	}
	mut io := C.iovec{}
	mut message := C.msghdr{ msg_iov: &io, msg_iovlen: 1 }
	size := C.recvmsg(fd, &message, C.MSG_PEEK | C.MSG_TRUNC)
	if !t.check(size > 0 && size <= 1024 && message.msg_flags & C.MSG_TRUNC != 0,
		'empty netlink peek returns the full reply length and MSG_TRUNC') {
		return
	}
	mut prefix := u8(0)
	t.check(C.recvfrom(fd, &prefix, 1, C.MSG_PEEK | C.MSG_TRUNC, unsafe { nil }, unsafe { nil }) == size,
		'recvfrom can also peek at the same queued reply')
	mut reply := [1024]u8{}
	io.iov_base = unsafe { &reply[0] }
	io.iov_len = usize(reply.len)
	if !t.check(C.recvmsg(fd, &message, 0) == size && message.msg_flags & C.MSG_TRUNC == 0,
		'reading after a peek returns and consumes the entire reply') {
		return
	}
	links := unsafe { tos(&reply[0], int(size)) }
	t.check(links.contains('lo\x00') && links.contains('eth0\x00'),
		'RTM_GETLINK lists loopback and eth0 before IPv4 configuration')
	t.check(C.recvmsg(fd, &message, 0) == -1 && C.errno == C.EAGAIN,
		'the queue is empty after the consuming read')
}
