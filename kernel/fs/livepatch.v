// SPDX-License-Identifier: GPL-2.0-or-later
module fs

import errno
import lib
import livepatch
import livepatch.format
import security

fn livepatch_status() string {
	state := livepatch.echo_state()
	mut text := unsafe { &lib.Text(C.vinix_stack_alloc(sizeof(lib.Text))) }
	unsafe { *text = lib.new_text(96) }
	text.add(format.echo_target)
	text.add(' generation=')
	text.add_unsigned(state.generation)
	text.add(' active=')
	text.add_byte(if state.active { `1` } else { `0` })
	text.add(' rollback=')
	text.add_byte(if state.can_rollback { `1` } else { `0` })
	text.add_byte(`\n`)
	return lib.finish_text(*text)
}

fn livepatch_write(buf voidptr, loc u64, count u64) ?i64 {
	if !security.permitted(security.kernel_livepatch) {
		errno.set(errno.eperm)
		return none
	}
	if loc != 0 || count == 0 || count > format.max_write {
		errno.set(errno.einval)
		return none
	}
	command := format.parse(unsafe { tos(&u8(buf), int(count)) }) or {
		errno.set(errno.einval)
		return none
	}
	match livepatch.update_echo(unsafe { &command }) {
		.ok { return i64(count) }
		.stale { errno.set(errno.estale) }
		.no_rollback { errno.set(errno.enoent) }
		.exhausted { errno.set(errno.eoverflow) }
	}
	return none
}
