// SPDX-License-Identifier: GPL-2.0-or-later
// The Linux-PAM sshd stack invokes vinix-auth with a fixed operation. PAM
// passes the password on a pipe, with no line ending.
module sshauth

import accountcore
import authclient
import authproto
import os

$if linux {
	#include <errno.h>
	#include <pwd.h>
	#include <shadow.h>
	#include <string.h>
	#include <time.h>
	#include <unistd.h>

	struct C.passwd {
		pw_passwd &char
	}

	struct C.spwd {
		sp_pwdp   &char
		sp_expire i64
	}

	fn C.getpwnam(&char) &C.passwd
	fn C.getspnam(&char) &C.spwd
	fn C.explicit_bzero(voidptr, uint)
	fn C.time(voidptr) i64
}

pub fn verify() bool {
	$if linux {
		if C.geteuid() != 0 || os.getenv('PAM_TYPE') != 'auth' {
			return false
		}
		name := os.getenv('PAM_USER')
		mut password := []u8{len: accountcore.max_password + 1}
		defer {
			C.explicit_bzero(password.data, uint(password.len))
			unsafe { password.free() }
		}
		mut length := 0
		for length < password.len {
			n := unsafe { C.read(0, &password[length], u32(password.len - length)) }
			if n < 0 && C.errno == C.EINTR {
				continue
			}
			if n < 0 {
				return false
			}
			if n == 0 {
				// Use the same root peer check and throttle as desktop login.
				secret := unsafe { password[..length] }
				mut answer := authclient.ask_root(authclient.default_socket, authproto.op_verify,
					name.bytes(), secret) or { return false }
				defer { answer.close() }
				return answer.code == authproto.status_ok
			}
			length += int(n)
		}
	}
	return false
}

// With UsePAM, OpenSSH delegates account admission for public keys as well
// as passwords. Preserve its Linux lock and account-expiration checks even
// when vinix-authd is stopped. A shadow '*' disables password login only.
pub fn account_allowed() bool {
	$if linux {
		if C.geteuid() != 0 || os.getenv('PAM_TYPE') != 'account' {
			return false
		}
		name := os.getenv('PAM_USER')
		user := C.getpwnam(&char(name.str))
		if isnil(user) {
			return false
		}
		C.errno = 0
		shadow := C.getspnam(&char(name.str))
		if isnil(shadow) {
			return (C.errno == 0 || C.errno == C.ENOENT) && !locked(user.pw_passwd)
		}
		return !locked(shadow.sp_pwdp)
			&& (shadow.sp_expire == -1 || shadow.sp_expire >= C.time(nil) / 86400)
	} $else {
		return false
	}
}

fn locked(password &char) bool {
	return !isnil(password) && unsafe { *password == char(`!`) }
}
