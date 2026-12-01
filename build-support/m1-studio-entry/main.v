// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

const studio_title = '/Vinix on Studio Display'

fn studio_entry(config string) !string {
	mut main_entry := false
	mut has_cmdline := false
	mut entry := []string{}
	for line in config.split_into_lines() {
		if line.starts_with('/') {
			if line == studio_title {
				return config
			}
			main_entry = line == '/Vinix'
			continue
		}
		if !main_entry || line.trim_space() == '' {
			continue
		}
		option := line.trim_space()
		if option.starts_with('resolution:') {
			continue
		}
		if !option.starts_with('cmdline:') {
			entry << line
			continue
		}
		if has_cmdline {
			return error('Vinix boot entry has more than one cmdline')
		}
		has_cmdline = true
		mut flags := []string{}
		for flag in option.all_after(':').fields() {
			if flag.all_before('=') !in ['vinix.apple_dcp', 'vinix.apple_dcp_modeset', 'vinix.display',
				'vinix.display_hotplug', 'vinix.display_coldplug'] {
				flags << flag
			}
		}
		flags << ['vinix.display=external', 'vinix.display_hotplug=1', 'vinix.display_coldplug=reboot',
			'vinix.apple_dcp=0']
		entry << '    cmdline: ' + flags.join(' ')
	}
	if !has_cmdline {
		return error('Vinix boot entry needs a cmdline for the Studio Display profile')
	}
	return config.trim_right('\r\n') + '\n\n' + studio_title + '\n' + entry.join('\n') + '\n'
}

fn main() {
	if os.args.len != 2 {
		eprintln('Usage: m1-studio-entry LIMINE_CONFIG')
		exit(2)
	}
	config := os.read_file(os.args[1]) or {
		eprintln(err)
		exit(1)
	}
	result := studio_entry(config) or {
		eprintln(err)
		exit(1)
	}
	print(result)
}
