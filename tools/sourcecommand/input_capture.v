// SPDX-License-Identifier: GPL-2.0-or-later
module sourcecommand

// Capture both streams while using the caller's already-open file as stdin.
pub fn capture_input(argv []string, env map[string]string, input i32, timeout f64, limit int) !Output {
	if input < 3 || limit < 0 { return error('invalid command input descriptor or output limit') }
	return capture_stream_input_arch(argv, env, timeout, limit, unsafe { nil }, unsafe { nil },
		unsafe { nil }, unsafe { nil }, 0, false, false, '', '', false, '', '', false, limit,
		true, input)
}
