// SPDX-License-Identifier: GPL-2.0-or-later
module releasenotice

import os
import tools.sourcecommand

const first_boot = '00112233-4455-4677-8899-aabbccddeeff'
const next_boot = 'fedcba98-7654-4321-a234-56789abcdef0'

fn test_notice_marker_is_private_and_tied_to_the_boot() ! {
	directory := sourcecommand.temporary('release-notice')!
	defer { os.rmdir_all(directory) or {} }
	marker := os.join_path(directory, 'posted')
	assert claim(marker, first_boot)!
	assert os.stat(marker)!.mode & 0o777 == 0o600
	assert !claim(marker, first_boot)!
	assert claim(marker, next_boot)!
	assert os.read_file(marker)! == next_boot
	assert !claim(marker, next_boot)!
}

fn test_notice_marker_refuses_links_and_unprotected_files() ! {
	directory := sourcecommand.temporary('release-notice-links')!
	defer { os.rmdir_all(directory) or {} }
	marker := os.join_path(directory, 'posted')
	target := os.join_path(directory, 'target')
	os.write_file(target, 'original')!
	os.symlink(target, marker)!
	if _ := claim(marker, first_boot) {
		assert false, 'accepted symbolic link'
	}
	assert os.read_file(target)! == 'original'
	os.rm(marker)!
	os.write_file(marker, 'original')!
	os.chmod(marker, 0o644)!
	if _ := claim(marker, first_boot) {
		assert false, 'accepted public marker'
	}
	os.chmod(marker, 0o600)!
	os.link(marker, os.join_path(directory, 'alias'))!
	if _ := claim(marker, first_boot) {
		assert false, 'accepted multiply linked marker'
	}
	assert os.read_file(marker)! == 'original'
}
