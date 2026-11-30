// SPDX-License-Identifier: GPL-2.0-or-later
module authproto

#include <sys/socket.h>
#include <unistd.h>
#include <fcntl.h>
#define vinix_launch_iovec iovec
#define vinix_launch_msghdr msghdr
#define vinix_launch_cmsghdr cmsghdr
#define vinix_launch_sendmsg sendmsg
#define vinix_launch_recvmsg recvmsg
#define vinix_launch_firsthdr CMSG_FIRSTHDR
#define vinix_launch_nexthdr CMSG_NXTHDR
#define vinix_launch_data CMSG_DATA
#define vinix_launch_len CMSG_LEN
#define vinix_launch_space CMSG_SPACE

struct C.vinix_launch_iovec {
mut:
	iov_base voidptr
	iov_len  uint
}

struct C.vinix_launch_msghdr {
mut:
	msg_iov        &C.vinix_launch_iovec
	msg_iovlen     uint
	msg_control    voidptr
	msg_controllen uint
	msg_flags      int
}

struct C.vinix_launch_cmsghdr {
mut:
	cmsg_len   uint
	cmsg_level int
	cmsg_type  int
}

fn C.vinix_launch_sendmsg(int, &C.vinix_launch_msghdr, int) int
fn C.vinix_launch_recvmsg(int, &C.vinix_launch_msghdr, int) int
fn C.vinix_launch_firsthdr(&C.vinix_launch_msghdr) &C.vinix_launch_cmsghdr
fn C.vinix_launch_nexthdr(&C.vinix_launch_msghdr, &C.vinix_launch_cmsghdr) &C.vinix_launch_cmsghdr
fn C.vinix_launch_data(&C.vinix_launch_cmsghdr) voidptr
fn C.vinix_launch_len(uint) uint
fn C.vinix_launch_space(uint) uint
fn C.fcntl(int, int, ...int) int

pub fn send_standard_streams(fd int, streams [3]i32) ! {
	mut byte := u8(`s`)
	mut control := [8]u64{}
	mut vector := C.vinix_launch_iovec{ iov_base: &byte, iov_len: 1 }
	mut message := C.vinix_launch_msghdr{ msg_iov: &vector, msg_iovlen: 1, msg_control: &control[0], msg_controllen: C.vinix_launch_space(3 * sizeof(i32)) }
	header := C.vinix_launch_firsthdr(&message)
	unsafe {
		header.cmsg_level = C.SOL_SOCKET
		header.cmsg_type = C.SCM_RIGHTS
		header.cmsg_len = C.vinix_launch_len(3 * sizeof(i32))
		vmemcpy(C.vinix_launch_data(header), &streams[0], int(3 * sizeof(i32)))
	}
	if C.vinix_launch_sendmsg(fd, &message, 0) != 1 { return error('cannot pass standard streams') }
}

// The caller sets its own receive deadline. Delivered rights are closed on
// malformed messages. On success the caller owns exactly three descriptors.
pub fn receive_standard_streams(fd int) ![3]i32 {
	mut byte := u8(0)
	mut control := [128]u64{}
	mut vector := C.vinix_launch_iovec{ iov_base: &byte, iov_len: 1 }
	mut message := C.vinix_launch_msghdr{ msg_iov: &vector, msg_iovlen: 1, msg_control: &control[0], msg_controllen: uint(sizeof(control)) }
	count := C.vinix_launch_recvmsg(fd, &message, 0)
	mut streams := [i32(-1), -1, -1]!
	mut found := 0
	mut headers := 0
	mut valid := count == 1 && byte == `s` && message.msg_flags & C.MSG_CTRUNC == 0
	mut accepted := false
	defer {
		if !accepted {
			for stream in streams { if stream >= 0 { C.close(stream) } }
		}
	}
	mut header := C.vinix_launch_firsthdr(&message)
	unsafe {
		for header != nil {
			headers++
			if header.cmsg_level != C.SOL_SOCKET || header.cmsg_type != C.SCM_RIGHTS || header.cmsg_len < C.vinix_launch_len(0) {
				valid = false
				break
			}
			bytes := header.cmsg_len - C.vinix_launch_len(0)
			if bytes % sizeof(i32) != 0 { valid = false }
			for index in 0 .. int(bytes / sizeof(i32)) {
				stream := (&i32(C.vinix_launch_data(header)))[index]
				if found < 3 {
					streams[found] = stream
				} else {
					C.close(stream)
					valid = false
				}
				found++
			}
			header = C.vinix_launch_nexthdr(&message, header)
		}
	}
	if !valid || found != 3 || headers != 1 {
		return error('expected exactly three standard streams')
	}
	for stream in streams {
		if C.fcntl(stream, C.F_SETFD, C.FD_CLOEXEC) != 0 {
			return error('cannot protect standard stream')
		}
	}
	accepted = true
	return streams
}
