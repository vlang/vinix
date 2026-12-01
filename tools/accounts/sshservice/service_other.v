// SPDX-License-Identifier: GPL-2.0-or-later
module sshservice

$if !linux {
	pub fn run(args []string) ! {
		return error('managed OpenSSH service control is available on Vinix')
	}
}
