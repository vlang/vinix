// SPDX-License-Identifier: GPL-2.0-or-later
module networkipv4

$if !linux {
	pub fn run(_ []string) ! {
		return error('live IPv4 gateway management is available on Vinix')
	}
}
