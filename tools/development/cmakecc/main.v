// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

fn main() {
	bin := os.dir(os.executable())
	args := os.args[1..]
	driver := $if vinix_cxx ? { 'g++' } $else { 'gcc' }
	// Alpine GCC's system headers stay at /usr/include when the driver is relocated.
	mut forwarded := []string{cap: args.len + 8}
	if '-nostdinc' !in args {
		include := os.join_path(os.dir(bin), 'include')
		$if vinix_cxx ? {
			if '-nostdinc++' !in args {
				headers := os.join_path(include, 'c++', '14.2.0')
				triplet := $if arm64 { 'aarch64-alpine-linux-musl' } $else { 'x86_64-alpine-linux-musl' }
				for directory in [headers, os.join_path(headers, triplet),
					os.join_path(headers, 'backward')] {
					forwarded << ['-isystem', directory]
				}
			}
			// The libstdc++ headers use include_next to reach the musl headers.
			forwarded << ['-idirafter', include]
		} $else {
			forwarded << ['-isystem', include]
		}
	}
	forwarded << args
	os.execvp(os.join_path(bin, driver), forwarded) or {
		eprintln('${driver}: ${err}')
		exit(1)
	}
}
