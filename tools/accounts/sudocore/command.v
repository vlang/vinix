// SPDX-License-Identifier: GPL-2.0-or-later
module sudocore

import authproto

pub struct Command {
pub:
	argv []string
	cwd  string
	term string
}

// Chunk the argument vector to keep the limits of the shared auth protocol
// while preserving empty arguments and avoiding shell parsing. On success
// the returned frame owns password along with the fields it allocates.
pub fn (command Command) request(password []u8) !authproto.Frame {
	packed := command.argv.join('\x00')
	if packed.len > (authproto.max_fields - 3) * authproto.max_field {
		return error('argument list is too long')
	}
	mut fields := [password, command.cwd.bytes(), command.term.bytes()]
	for offset := 0; offset < packed.len; offset += authproto.max_field {
		end := if offset + authproto.max_field < packed.len {
			offset + authproto.max_field
		} else {
			packed.len
		}
		fields << packed[offset..end].bytes()
	}
	return authproto.Frame{ code: authproto.op_sudo, fields: fields }
}

pub fn decode(request authproto.Frame) !Command {
	if request.fields.len < 4 {
		return error('expected a working directory and command')
	}
	cwd := request.text(1)
	term := request.text(2)
	if !cwd.starts_with('/') || cwd.contains('\x00') {
		return error('invalid working directory')
	}
	if term.len > 64 || term.bytes().any(it !in [`-`, `_`, `+`, `.`] && !(it >= `a` && it <= `z`)
		&& !(it >= `A` && it <= `Z`) && !(it >= `0` && it <= `9`)) {
		return error('invalid terminal type')
	}
	mut packed := []u8{cap: (request.fields.len - 3) * authproto.max_field}
	for field in request.fields[3..] {
		packed << field
	}
	argv := packed.bytestr().split('\x00')
	if argv.len == 0 || argv[0] == '' {
		return error('missing command')
	}
	return Command{ argv: argv, cwd: cwd, term: term }
}
