// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
//
// vinix-system: the privileged halves of what a desktop does for the person
// at it. Each is one fixed operation with at most one checked argument. The
// authentication service runs this as root when an action allows it
// (tools/accounts/actions); the desktop itself does not need to be root to
// turn the machine off or put it to sleep.
//
//	vinix-system power off|restart|suspend
//	vinix-system hostname NAME
//	vinix-system dns status|review-static|review-dhcp|apply-static|apply-dhcp
//	vinix-system interfaces
//	vinix-system routes
//	vinix-system ssh status|status-json|check|start|stop|reload|enable|disable|boot
module main

import json2
import networkdns
import networkhosts
import networkinterfaces
import networkipv4
import os
import sshservice

#include <unistd.h>
#include <sys/reboot.h>

fn C.sync()
fn C.reboot(command int) int
fn C.geteuid() u32
fn C.sethostname(name &char, length usize) int

fn fail(message string) {
	eprintln('vinix-system: ${message}')
	exit(1)
}

fn valid_hostname(name string) bool {
	if name.len == 0 || name.len > 63 || name[0] == `-` || name[name.len - 1] == `-` {
		return false
	}
	for i in 0 .. name.len {
		ch := name[i]
		if !((ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || (ch >= `0` && ch <= `9`)
			|| ch == `-`) {
			return false
		}
	}
	return true
}

fn hosts(args []string) ! {
	if args == ['list'] {
		print(networkhosts.list()!)
		return
	}
	if args.len == 3 && args[0] == 'review-set' && args[2] != '' {
		print(networkhosts.review(args[1], args[2])!.text())
		return
	}
	if args.len == 2 && args[0] == 'review-remove' {
		print(networkhosts.review(args[1], '')!.text())
		return
	}
	if args.len == 4 && args[0] == 'apply-set' && args[3] != '' {
		networkhosts.apply(args[1], args[2], args[3])!
		return
	}
	if args.len == 3 && args[0] == 'apply-remove' {
		networkhosts.apply(args[1], args[2], '')!
		return
	}
	return error('usage: vinix-system hosts list | review-set HOST ADDRESS | review-remove HOST | apply-set FINGERPRINT HOST ADDRESS | apply-remove FINGERPRINT HOST')
}

fn dns(args []string) ! {
	if args == ['status'] {
		print(networkdns.status()!)
		return
	}
	if args == ['review-dhcp'] {
		print(networkdns.review(none)!)
		return
	}
	if args.len == 2 && args[0] == 'review-static' {
		print(networkdns.review(args[1])!)
		return
	}
	if args.len == 2 && args[0] == 'apply-dhcp' {
		networkdns.apply(args[1], none)!
		return
	}
	if args.len == 3 && args[0] == 'apply-static' {
		networkdns.apply(args[1], args[2])!
		return
	}
	return error('usage: vinix-system dns status | review-static SERVERS | review-dhcp | apply-static FINGERPRINT SERVERS | apply-dhcp FINGERPRINT')
}

fn main() {
	args := os.args[1..]
	if args.len > 0 && args[0] == 'hosts' {
		hosts(args[1..]) or { fail(err.msg()) }
		return
	}
	if args.len > 0 && args[0] == 'dns' {
		dns(args[1..]) or { fail(err.msg()) }
		return
	}
	if args.len > 0 && args[0] == 'ipv4' {
		networkipv4.run(args[1..]) or { fail(err.msg()) }
		return
	}
	if args.len > 0 && args[0] == 'interfaces' {
		if args.len != 1 { fail('usage: vinix-system interfaces') }
		inventory := networkinterfaces.read() or {
			fail(err.msg())
			return
		}
		println(json2.encode(inventory))
		return
	}
	if args.len > 0 && args[0] == 'routes' {
		if args.len != 1 { fail('usage: vinix-system routes') }
		inventory := networkinterfaces.read_routes() or {
			fail(err.msg())
			return
		}
		println(json2.encode(inventory))
		return
	}
	if C.geteuid() != 0 {
		fail('only root may do this; ask through vinix-auth')
	}
	if args.len > 0 && args[0] == 'ssh' {
		sshservice.run(args[1..]) or { fail(err.msg()) }
		return
	}
	if args.len == 2 && args[0] == 'power' {
		match args[1] {
			'off' {
				C.sync()
				// RB_POWER_OFF.
				C.reboot(0x4321fedc)
				fail('the kernel refused to power off')
			}
			'restart' {
				C.sync()
				// RB_AUTOBOOT.
				C.reboot(0x01234567)
				fail('the kernel refused to restart')
			}
			'suspend' {
				offered := os.read_file('/sys/power/state') or {
					fail('this machine cannot sleep')
					return
				}
				// The deepest sleep the kernel offers that keeps memory.
				states := offered.trim_space().split(' ')
				state := if 'mem' in states {
					'mem'
				} else if 'freeze' in states {
					'freeze'
				} else {
					fail('this machine cannot sleep')
					return
				}
				C.sync()
				os.write_file('/sys/power/state', state) or { fail('the kernel refused to sleep') }
				return
			}
			else {}
		}
	}
	if args.len == 2 && args[0] == 'hostname' {
		if !valid_hostname(args[1]) {
			fail('invalid host name')
		}
		if C.sethostname(&char(args[1].str), usize(args[1].len)) != 0 {
			fail('the kernel refused the host name')
		}
		os.write_file('/etc/hostname.new', args[1] + '\n') or { fail('cannot write /etc/hostname') }
		os.rename('/etc/hostname.new', '/etc/hostname') or { fail('cannot write /etc/hostname') }
		C.sync()
		return
	}
	eprintln('usage: vinix-system power off|restart|suspend | hostname NAME | hosts COMMAND | dns COMMAND | ipv4 COMMAND | interfaces | routes | ssh status|status-json|check|start|stop|reload|enable|disable|boot')
	exit(2)
}
