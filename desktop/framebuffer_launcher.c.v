// SPDX-License-Identifier: GPL-2.0-or-later
module main

fn desktop_start_framebuffer_client(name string) bool {
	path := '/usr/bin/${name}'
	defer { unsafe { path.free() } }
	if !shortcut_executable(path) { return false }
	home := 'HOME=${desktop_home}'
	path_env := 'PATH=${desktop_command_path}'
	defer { unsafe { home.free(); path_env.free() } }
	argv := [&char(path.str), &char(unsafe { nil })]!
	envp := [&char(home.str), &char(path_env.str), &char(desktop_user_entry.str),
		&char(desktop_logname_entry.str), &char(desktop_runtime_entry.str), &char(desktop_config_entry.str),
		&char(desktop_cache_entry.str), &char(desktop_data_entry.str), &char(desktop_state_entry.str),
		c'SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt', &char(unsafe { nil })]!
	launcher := C.fork()
	if launcher < 0 { return false }
	if launcher == 0 {
		// The session socket owns the window lifetime. The init supervisor
		// reaps the detached client once its last window is closed.
		child := C.fork()
		if child == 0 {
			unsafe { C.execve(&char(path.str), &argv[0], &envp[0]) }
			C._exit(127)
		}
		C._exit(if child > 0 { 0 } else { 1 })
	}
	return desktop_wait_child(launcher) == 0
}

fn framebuffer_client_factory(fd int) ?int {
	peer := session_peer(fd) or { return none }
	path := '/proc/${peer.pid}/exe'
	defer { unsafe { path.free() } }
	mut executable := [512]u8{}
	length := C.readlink(&char(path.str), &char(&executable[0]), executable.len)
	if length <= 0 || length >= executable.len { return none }
	actual := unsafe { tos(&executable[0], int(length)) }
	// Use the executable path, not an untrusted window title, to pick an icon.
	name := match actual {
		'/usr/libexec/vinix-vendetta/vendetta', '/usr/bin/vendetta' { 'vendetta' }
		'/usr/libexec/vinix-fusecode/fusecode', '/usr/bin/fusecode' { 'fusecode' }
		else { return none }
	}
	index := shortcut_app_index_named(name)
	if index >= 0 { return index }
	return none
}
