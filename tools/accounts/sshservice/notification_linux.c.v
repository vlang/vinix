// SPDX-License-Identifier: GPL-2.0-or-later
module sshservice

import os
import time

#include <poll.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

struct C.iovec {
mut:
	iov_base voidptr
	iov_len  u64
}

struct C.msghdr {
mut:
	msg_iov        &C.iovec
	msg_iovlen     u64
	msg_control    voidptr
	msg_controllen u64
	msg_flags      int
}

struct C.cmsghdr {
	cmsg_len   u64
	cmsg_level int
	cmsg_type  int
}

struct C.ucred {
	pid int
	uid u32
	gid u32
}

fn C.setsockopt(int, int, int, voidptr, u32) int
fn C.recvmsg(int, &C.msghdr, int) i64
fn C.CMSG_FIRSTHDR(&C.msghdr) &C.cmsghdr
fn C.CMSG_DATA(&C.cmsghdr) voidptr
fn C.CMSG_LEN(u64) u64
fn C.CMSG_SPACE(u64) u64

const ready_message = 'READY=1'

struct ReadinessDatagram {
mut:
	payload [8]u8
	// Reserve space for one credential record. No descriptors are expected.
	control [4]u64
	vector  C.iovec
	message C.msghdr
}

fn notification_socket() !int {
	fd := bind_socket(notify_path, C.SOCK_DGRAM)!
	passcred := i32(1)
	if C.setsockopt(fd, C.SOL_SOCKET, C.SO_PASSCRED, unsafe { &passcred }, sizeof(passcred)) != 0 {
		C.close(fd)
		os.rm(notify_path) or {}
		return error('cannot authenticate the OpenSSH readiness notification')
	}
	return fd
}

fn (mut packet ReadinessDatagram) received_ready(fd int, pid int) bool {
	packet.vector = C.iovec{ iov_base: &packet.payload[0], iov_len: sizeof(packet.payload) }
	packet.message = C.msghdr{
		msg_iov:        &packet.vector
		msg_iovlen:     1
		msg_control:    &packet.control[0]
		msg_controllen: C.CMSG_SPACE(sizeof(C.ucred))
	}
	count := C.recvmsg(fd, &packet.message, C.MSG_DONTWAIT)
	if count != ready_message.len || packet.message.msg_flags & (C.MSG_TRUNC | C.MSG_CTRUNC) != 0 {
		return false
	}
	return unsafe {
		header := C.CMSG_FIRSTHDR(&packet.message)
		if header == nil || header.cmsg_len != C.CMSG_LEN(sizeof(C.ucred))
			|| header.cmsg_level != C.SOL_SOCKET || header.cmsg_type != C.SCM_CREDENTIALS {
			false
		} else {
			identity := &C.ucred(C.CMSG_DATA(header))
			identity.pid == pid && identity.uid == 0
				&& tos(&packet.payload[0], int(count)) == ready_message
		}
	}
}

fn wait_for_ready(fd int, pid int) (int, i32) {
	mut packet := &ReadinessDatagram{}
	defer { unsafe { free(packet) } }
	deadline := time.sys_mono_now() + startup_timeout_ms * time.millisecond
	for {
		waited, status := wait_daemon(pid, C.WNOHANG)
		if waited != 0 { return waited, status }
		if time.sys_mono_now() >= deadline { break }
		// OpenSSH sends this only after opening its listeners. An occupied
		// port can delay the child, but its lifetime alone signals nothing.
		if readable(fd, 100) && packet.received_ready(fd, pid) {
			return wait_daemon(pid, C.WNOHANG)
		}
	}
	C.kill(pid, C.SIGKILL)
	wait_daemon(pid, 0)
	return -1, 0
}

fn control_ready(listener int, notifier int) bool {
	mut watched := [PollFd{ fd: listener, events: C.POLLIN }, PollFd{ fd: notifier, events: C.POLLIN }]!
	if C.poll(&watched[0], watched.len, 250) <= 0 { return false }
	// SIGHUP can send reload and ready notifications through the same socket.
	// Drain the datagrams so a later reload cannot block writing to it.
	if watched[1].revents & C.POLLIN != 0 {
		mut ignored := u8(0)
		C.recv(notifier, &ignored, 1, C.MSG_DONTWAIT)
	}
	return watched[0].revents & C.POLLIN != 0
}
