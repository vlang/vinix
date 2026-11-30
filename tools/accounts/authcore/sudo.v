// SPDX-License-Identifier: GPL-2.0-or-later
module authcore

import accountcore
import authproto
import sudocore

#include <unistd.h>

fn C.alarm(u32) u32

pub fn serve_sudo(env Env, connection int, peer Peer, mut request authproto.Frame) {
	mut response := env.sudo(connection, peer, mut request)
	defer { response.close() }
	authproto.write_frame(connection, response) or {}
}

fn (env Env) sudo(connection int, peer Peer, mut request authproto.Frame) authproto.Frame {
	defer { request.wipe() }
	if !env.store.owned {
		return reply(authproto.status_denied, 'sudo requires the system authentication service')
	}
	command := sudocore.decode(request) or { return reply(authproto.status_invalid, err.msg()) }
	what := 'sudo ${command.argv[0]}'
	db := env.load() or { return reply(authproto.status_failed, 'the account database is unreadable') }
	user := db.user_by_uid(peer.uid) or {
		env.record(peer, what, 'denied: unknown user')
		return reply(authproto.status_denied, 'unknown user')
	}
	if peer.uid != accountcore.uid_root {
		if !accountcore.is_person(user) || !db.is_admin(user) {
			env.record(peer, what, 'denied: administrator membership required')
			return reply(authproto.status_denied, '${user.name} is not an administrator')
		}
		if request.fields[0].len == 0 {
			return reply(authproto.status_password_needed, user.name)
		}
		status, wait := env.check_password(db, user, request.fields[0])
		if status == authproto.status_wait {
			env.record(peer, what, 'wait ${wait}s')
			return reply(status, wait.str())
		}
		if status != authproto.status_ok {
			env.record(peer, what, 'denied: wrong password or locked account')
			return reply(authproto.status_denied, 'authentication failed')
		}
	}
	request.wipe()
	// Keep the descriptor handoff separate from the password frame. The
	// client only sends ancillary data after it receives this acceptance.
	authproto.write_frame(connection, authproto.Frame{ code: authproto.status_ok }) or {
		return reply(authproto.status_failed, 'cannot accept command')
	}
	C.alarm(5)
	streams := authproto.receive_standard_streams(connection) or {
		env.record(peer, what, 'failed: missing standard streams')
		return reply(authproto.status_failed, 'cannot receive standard streams')
	}
	// The request and handoff were bounded. An authenticated command may
	// keep running until it exits or the client disconnects.
	C.alarm(0)
	env.record(peer, what, 'ok')
	status := sudocore.execute(connection, command, streams, peer.uid, peer.gid, user.name) or {
		env.record(peer, what, 'failed: ${err.msg()}')
		return reply(authproto.status_failed, err.msg())
	}
	env.record(peer, what, 'exit ${status}')
	return reply(authproto.status_ok, status.str())
}
