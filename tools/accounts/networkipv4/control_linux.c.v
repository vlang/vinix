// SPDX-License-Identifier: GPL-2.0-or-later
module networkipv4

import os

#include <errno.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

fn C.ioctl(fd int, request u64, ...voidptr) int
fn C.socket(domain int, kind int, protocol int) int

const siocgipv4gateway = u64(0x89f0)
const siocsipv4gateway = u64(0x89f1)

fn read_gateway(fd int) !GatewayState {
	mut state := GatewayState{}
	if C.ioctl(fd, siocgipv4gateway, &state) != 0 {
		if C.errno == C.EOPNOTSUPP || C.errno == C.ENOTTY {
			return error('live IPv4 gateway management requires an attached static Vinix eth0 profile')
		}
		return error('cannot read the live IPv4 gateway: ${os.last_error()}')
	}
	if state.index != 2 { return error('unexpected live IPv4 interface') }
	return state
}

fn apply_gateway(fd int, state GatewayState, fingerprint string, gateway u32) ! {
	if fingerprint != state.fingerprint(gateway) {
		return error('the live IPv4 gateway review differs from the requested change or current interface; review again')
	}
	change := GatewayChange{expected: state, gateway: gateway}
	if C.ioctl(fd, siocsipv4gateway, &change) != 0 {
		if C.errno == C.EAGAIN { return error('the live IPv4 gateway changed during apply; review again') }
		return error('cannot change the live IPv4 gateway: ${os.last_error()}')
	}
}

pub fn run(args []string) ! {
	status := args == ['gateway']
	review := args.len == 2 && args[0] == 'gateway-review'
	apply := args.len == 3 && args[0] == 'gateway-apply'
	if !status && !review && !apply {
		return error('usage: vinix-system ipv4 gateway | gateway-review ADDRESS | gateway-apply FINGERPRINT ADDRESS')
	}
	if apply && C.geteuid() != 0 { return error('only root may apply the IPv4 gateway; ask through vinix-auth') }
	fd := C.socket(C.AF_INET, C.SOCK_DGRAM | C.SOCK_CLOEXEC, 0)
	if fd < 0 { return error('cannot open the IPv4 gateway control socket: ${os.last_error()}') }
	defer { C.close(fd) }
	state := read_gateway(fd)!
	if status {
		print(state.status_text())
		return
	}
	gateway := parse_gateway(args.last())!
	state.check(gateway)!
	if review {
		print(state.status_text())
		println('proposed-gateway\t${dotted(gateway)}\nfingerprint\t${state.fingerprint(gateway)}')
		return
	}
	apply_gateway(fd, state, args[1], gateway)!
	println('eth0 gateway ${dotted(gateway)}')
}
