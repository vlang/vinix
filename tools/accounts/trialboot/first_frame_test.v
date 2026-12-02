// SPDX-License-Identifier: GPL-2.0-or-later
module trialboot

import os
import tools.sourcecommand

const frame_test_current = '11111111-2222-4333-8444-555555555555'
const frame_test_previous = '66666666-7777-4888-9999-aaaaaaaaaaaa'

fn refuse_frame(directory FirstFrameDirectory, message string, pending bool) ! {
	directory.require_current(frame_test_current) or {
		assert err.msg().contains(message), err.msg()
		assert (err.code() == first_frame_pending_exit) == pending, err.msg()
		return
	}
	return error('accepted invalid first-frame evidence')
}

fn test_first_frame_pending_stale_and_current_publication() ! {
	root := sourcecommand.temporary('vinix-first-frame')!
	defer { os.rmdir_all(root) or {} }
	owner := u32(os.getuid())
	if existing := open_first_frame_directory(root, owner, false) {
		existing.close()
		return error('accepted a missing runtime directory')
	} else {
		assert err.code() == first_frame_pending_exit
	}
	directory := open_first_frame_directory(root, owner, true)!
	defer { directory.close() }
	refuse_frame(directory, 'no published desktop first frame', true)!
	directory.publish(frame_test_previous)!
	refuse_frame(directory, 'previous boot', false)!
	directory.remove_previous(frame_test_current)!
	refuse_frame(directory, 'no published desktop first frame', true)!
	directory.publish(frame_test_current)!
	directory.require_current(frame_test_current)!
	directory.remove_previous(frame_test_current)!
	directory.require_current(frame_test_current)!
	stamp := os.join_path(root, 'run', first_frame_name)
	assert os.read_file(stamp)! == frame_test_current + '\n'
	assert os.lstat(stamp)!.mode & 0o7777 == 0o444
	assert !os.exists(os.join_path(root, 'run', first_frame_temporary))
}

fn test_first_frame_refuses_unsafe_file_and_replaced_parent() ! {
	root := sourcecommand.temporary('vinix-first-frame-unsafe')!
	defer { os.rmdir_all(root) or {} }
	directory := open_first_frame_directory(root, u32(os.getuid()), true)!
	defer { directory.close() }
	path := os.join_path(root, 'run', first_frame_name)
	target := os.join_path(root, 'target')
	os.write_file(target, frame_test_current + '\n')!
	os.chmod(target, 0o444)!
	os.symlink(target, path)!
	refuse_frame(directory, 'cannot open the first-frame stamp', false)!
	os.rm(path)!
	os.link(target, path)!
	refuse_frame(directory, 'unsafe ownership, mode, links or size', false)!
	os.rm(path)!
	os.write_file(path, frame_test_current + '\n')!
	os.chmod(path, 0o666)!
	refuse_frame(directory, 'unsafe ownership, mode, links or size', false)!
	os.write_file(path, frame_test_current + '\nextra')!
	os.chmod(path, 0o444)!
	refuse_frame(directory, 'unsafe ownership, mode, links or size', false)!
	os.rm(path)!
	os.write_file(path, frame_test_current + ' ')!
	os.chmod(path, 0o444)!
	refuse_frame(directory, 'invalid first-frame stamp contents', false)!
	directory.publish(frame_test_current)!
	runtime := os.join_path(root, 'run')
	os.chmod(runtime, 0o777)!
	refuse_frame(directory, 'unsafe ownership or permissions', false)!
	os.chmod(runtime, 0o755)!
	os.rename(runtime, os.join_path(root, 'previous-run'))!
	os.mkdir(runtime, mode: 0o755)!
	refuse_frame(directory, 'runtime directory changed', false)!
}
