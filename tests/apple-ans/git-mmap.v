// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import time

fn C.reboot(int) int

fn git(arguments []string) !string {
	result := os.exec(['git', ...arguments])
	if result.exit_code != 0 {
		return error('git ${arguments.join(' ')}: ${result.output.trim_space()}')
	}
	return result.output.trim_space()
}

fn check(directory string, source string) ! {
	os.chdir(directory)!
	git(['clone', '--', source, 'gitly'])!
	os.chdir('gitly')!
	if !os.is_file('README.md') {
		return error('clone did not produce a working tree')
	}
	git(['config', '--local', 'test.mmap', 'works'])!
	if git(['config', '--local', '--get', 'test.mmap'])! != 'works' {
		return error('rewritten .git/config lost its new value')
	}
}

fn main() {
	$if ans_git_mmap_init ? {
		os.setenv('PATH', '/usr/bin:/bin', true)
		if _ := check('/root', 'file:///gitly-source') {
			println('ANS-GIT-MMAP PASS')
		} else {
			eprintln('ANS-GIT-MMAP FAIL ${err}')
		}
		C.reboot(0x4321fedc) // Linux RB_POWER_OFF
		for {
			time.sleep(time.second)
		}
	} $else {
		if os.args.len != 3 {
			eprintln('usage: git-mmap FRESH-DESTINATION-PARENT SOURCE-URL')
			exit(2)
		}
		check(os.args[1], os.args[2]) or {
			eprintln('ANS-GIT-MMAP FAIL ${err}')
			exit(1)
		}
		println('ANS-GIT-MMAP PASS')
	}
}
