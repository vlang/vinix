// SPDX-License-Identifier: GPL-2.0-or-later
module main

import admincli
import json2
import os
import trialboot

#include <unistd.h>

fn C.execv(&char, &&char) int

fn help(group string) ! {
	mut lines := []string{}
	for command in admincli.commands {
		if group == '' || group == command.group { lines << '  ' + command.usage() }
	}
	if lines.len == 0 { return error('unknown command group. Run vinix-admin help.') }
	println('Usage: vinix-admin COMMAND\n       vinix-admin help [GROUP]\n' + lines.join('\n'))
}

fn show_snapshot(path string) ! {
	mut file := os.open(path)!
	defer { file.close() }
	mut buffer := []u8{len: 4096}
	for {
		count := file.read(mut buffer) or {
			if err is os.Eof { break }
			return err
		}
		if count == 0 { break }
		for i in 0 .. count {
			if (buffer[i] < 32 && buffer[i] !in [`\t`, `\n`]) || buffer[i] == 127 {
				buffer[i] = `?`
			}
		}
		print(unsafe { tos(buffer.data, count) })
	}
}

fn release_tag(path string) ?string {
	mut file := os.open(path) or { return none }
	defer { file.close() }
	mut buffer := []u8{len: 256}
	count := file.read(mut buffer) or { return none }
	if count == 0 || count == buffer.len { return none }
	value := buffer[..count].bytestr().trim_space()
	if !value.starts_with('iso-') || value.len <= 4 { return none }
	for ch in value {
		if !(ch >= `0` && ch <= `9`) && !(ch >= `a` && ch <= `z`) && ch != `-` {
			return none
		}
	}
	return value
}

fn release_status(machine_readable bool) {
	installed_tag := release_tag('/etc/vinix-release')
	cached_tag := release_tag('/run/vinix-latest-release')
	if machine_readable {
		println(json2.encode(admincli.release_status(installed_tag, cached_tag)))
		return
	}
	installed := installed_tag or { 'development' }
	latest := cached_tag or { 'unavailable' }
	println('Installed image: ${installed}\nCached release check: ${latest}')
}

fn execute(command admincli.Command, args []string) ! {
	if command.group == 'updates' && command.verb == 'trial-receipt' {
		println(trialboot.collect(args[0])!.encode())
		return
	}
	if command.group == 'updates' && command.verb == 'installed-receipt' {
		println(trialboot.collect_installed(args[0])!.encode())
		return
	}
	if command.group == 'updates' && command.verb == 'installed-ready' {
		println(trialboot.collect_installed_ready(args[0])!.encode())
		return
	}
	if command.program == '' {
		if command.arguments.len == 0 {
			release_status(command.verb == 'status-json')
			return
		}
		show_snapshot(command.arguments[0])!
		return
	}
	argv := command.argv(args, os.geteuid() == 0)
	mut native := []&char{cap: argv.len + 2}
	native << &char(command.program.str)
	for arg in argv { native << &char(arg.str) }
	native << &char(unsafe { nil })
	C.execv(native[0], native.data)
	return error('cannot execute ${command.program}: ${os.posix_get_error_msg(C.errno)}')
}

fn main() {
	args := os.args[1..]
	if args.len == 0 || (args.len == 1 && args[0] in ['help', '--help', '-h']) {
		help('') or {}
		return
	}
	if args.len == 2 && args[0] == 'help' {
		help(args[1]) or {
			eprintln('vinix-admin: ${err}')
			exit(2)
		}
		return
	}
	command := admincli.find(args) or {
		eprintln('vinix-admin: ${err}')
		exit(2)
	}
	execute(command, args[2..]) or {
		eprintln('vinix-admin: ${err}')
		exit(1)
	}
}
