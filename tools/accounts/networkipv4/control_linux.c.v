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
const siocsipv4profile = u64(0x89f2)

fn read_live_ipv4(fd int) !GatewayState {
	mut state := GatewayState{}
	if C.ioctl(fd, siocgipv4gateway, &state) != 0 {
		if C.errno == C.EOPNOTSUPP || C.errno == C.ENOTTY {
			return error('live IPv4 management requires an attached static Vinix eth0 profile')
		}
		return error('cannot read the live IPv4 profile: ${os.last_error()}')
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

fn apply_profile(fd int, state GatewayState, fingerprint string, profile Profile) ! {
	check_profile_review(state, profile, fingerprint)!
	change_profile(fd, ProfileChange{
		expected: state
		address: profile.address
		mask: profile.mask()
		gateway: profile.gateway
	})!
}

fn check_profile_review(state GatewayState, profile Profile, fingerprint string) ! {
	if fingerprint != state.profile_fingerprint(profile) {
		return error('the live IPv4 profile review differs from the requested change or current interface. Review again.')
	}
}

fn change_profile(fd int, change ProfileChange) ! {
	if C.ioctl(fd, siocsipv4profile, &change) != 0 {
		if C.errno == C.EAGAIN {
			return error_with_code('the live IPv4 profile changed during apply. Review again.', C.EAGAIN)
		}
		return error('cannot change the live IPv4 profile: ${os.last_error()}')
	}
}

fn control_profile(fd int, state GatewayState, args []string) ! {
	profile := parse_profile(args.last())!
	state.check_profile(profile)!
	if args[0] == 'profile-review' {
		print(state.status_text())
		println('proposed-address\t${dotted(profile.address)}/${profile.prefix}\nproposed-gateway\t${dotted(profile.gateway)}\nfingerprint\t${state.profile_fingerprint(profile)}')
		return
	}
	apply_profile(fd, state, args[1], profile)!
	println('eth0 address ${dotted(profile.address)}/${profile.prefix}, gateway ${dotted(profile.gateway)}')
}

pub fn run(args []string) ! {
	if args.len == 1 && args[0] in ['profile-trial-status', 'profile-trial-status-json'] {
		if C.geteuid() != 0 {
			return error('only root may inspect the IPv4 profile trial. Use vinix-auth.')
		}
		profile_trial_status(args[0] == 'profile-trial-status-json')!
		return
	}
	status := args.len == 1 && args[0] in ['gateway', 'profile']
	review := args.len == 2 && args[0] in ['gateway-review', 'profile-review']
	apply := args.len == 3 && args[0] in ['gateway-apply', 'profile-apply']
	trial := args.len == 4 && args[0] == 'profile-trial'
	finish := args.len == 2 && args[0] in ['profile-confirm', 'profile-cancel']
	if !status && !review && !apply && !trial && !finish {
		return error('usage: vinix-system ipv4 ACTION\n  gateway | gateway-review ADDRESS | gateway-apply FINGERPRINT ADDRESS\n  profile | profile-review ADDRESS/PREFIX,GATEWAY | profile-apply FINGERPRINT ADDRESS/PREFIX,GATEWAY\n  profile-trial FINGERPRINT ADDRESS/PREFIX,GATEWAY SECONDS | profile-trial-status | profile-trial-status-json | profile-confirm FINGERPRINT | profile-cancel FINGERPRINT')
	}
	if (apply || trial || finish) && C.geteuid() != 0 {
		return error('only root may apply, confirm or cancel a live IPv4 change. Use vinix-auth.')
	}
	fd := C.socket(C.AF_INET, C.SOCK_DGRAM | C.SOCK_CLOEXEC, 0)
	if fd < 0 { return error('cannot open the IPv4 control socket: ${os.last_error()}') }
	defer { C.close(fd) }
	state := read_live_ipv4(fd)!
	if trial {
		start_profile_trial(fd, state, args[1], args[2], args[3])!
		return
	}
	if finish {
		finish_profile_trial(args[1], args[0] == 'profile-cancel')!
		return
	}
	if status {
		print(state.status_text())
		return
	}
	if args[0] in ['profile-review', 'profile-apply'] {
		control_profile(fd, state, args)!
		return
	}
	gateway := parse_address(args.last())!
	state.check(gateway)!
	if review {
		print(state.status_text())
		println('proposed-gateway\t${dotted(gateway)}\nfingerprint\t${state.fingerprint(gateway)}')
		return
	}
	apply_gateway(fd, state, args[1], gateway)!
	println('eth0 gateway ${dotted(gateway)}')
}
