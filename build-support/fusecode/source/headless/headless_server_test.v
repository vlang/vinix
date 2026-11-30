module main

import os

fn test_headless_copilot_parses_jsonl_and_resumes_without_repeating_deltas() {
	output := '{"type":"session.start","data":{"sessionId":"session-a"}}\n' +
		'{"type":"assistant.message_delta","data":{"messageId":"m1","deltaContent":"Hello"}}\n' +
		'{"type":"assistant.message","data":{"messageId":"m1","content":"Hello"}}\n' +
		'{"type":"assistant.message","data":{"messageId":"sub","content":"Hidden","parentToolCallId":"tool"}}\n' +
		'{"type":"assistant.message","data":{"messageId":"m2","content":" world"}}\n' +
		'{"type":"result","sessionId":"session-a","exitCode":0}\n'
	result := parse_headless_output('copilot', output)
	assert result.text == 'Hello world'
	assert result.resume_id == 'session-a'
	args := build_headless_args('copilot', 'auto', 3, 'Continue exactly', result.resume_id,
		os.temp_dir())
	assert args[0..2] == ['-p', 'Continue exactly']
	assert '--resume=session-a' in args
	assert '--yolo' in args
	assert '--no-ask-user' in args
}

fn test_headless_provider_preserves_arguments_workdir_and_stderr() {
	$if windows { return }
	root := os.join_path(os.vtmp_dir(), "fusecode-headless-${os.getpid()} space ' & dollar")
	bin_dir := os.join_path(root, 'bin')
	workdir := os.join_path(root, 'repo')
	os.mkdir_all(bin_dir) or { panic(err) }
	os.mkdir_all(workdir) or { panic(err) }
	old_path := os.getenv('PATH')
	defer {
		os.setenv('PATH', old_path, true)
		os.rmdir_all(root) or {}
	}
	exe := os.join_path(bin_dir, 'claude')
	os.write_file(exe, '#!/bin/sh\n' +
		'printf "%s" "$PWD" > observed-cwd\n' +
		'printf "%s\\n" "$@" > observed-args\n' +
		'printf \'{"result":"fixture reply","session_id":"fixture-session"}\\n\'\n') or { panic(err) }
	os.chmod(exe, 0o755) or { panic(err) }
	os.setenv('PATH', bin_dir, true)
	prompt := 'preserve "quotes", spaces & $(commands); exactly'
	result := run_headless_provider(workdir, 'claude', 'sonnet', 0, prompt, '') or { panic(err) }
	assert result.text == 'fixture reply'
	assert result.resume_id == 'fixture-session'
	assert os.read_file(os.join_path(workdir, 'observed-cwd')) or { panic(err) } == os.real_path(workdir)
	args := os.read_file(os.join_path(workdir, 'observed-args')) or { panic(err) }
	assert args.ends_with('--\n${prompt}\n')
	os.write_file(exe, '#!/bin/sh\nprintf "fixture provider failed\\n" >&2\nexit 7\n') or { panic(err) }
	if _ := run_headless_provider(workdir, 'claude', 'sonnet', 0, prompt, '') {
		assert false
	} else {
		assert err.msg().contains('fixture provider failed')
	}
}

fn test_headless_pairing_is_one_time_and_returns_access_token() {
	mut app := HeadlessApp{
		token:              'access-token'
		pairing_token:      'pair-token'
		pairing_expires_at: 200
		sessions:           map[string]HeadlessSession{}
	}
	token := consume_headless_pairing(mut app, 'pair-token', 100) or { panic(err) }
	assert token == 'access-token'
	assert app.pairing_consumed
	if _ := consume_headless_pairing(mut app, 'pair-token', 101) {
		assert false
	} else {
		assert err.msg().contains('already been used')
	}
}

fn test_headless_pairing_rejects_expired_and_invalid_credentials() {
	mut expired := HeadlessApp{
		token:              'access-token'
		pairing_token:      'pair-token'
		pairing_expires_at: 99
		sessions:           map[string]HeadlessSession{}
	}
	if _ := consume_headless_pairing(mut expired, 'pair-token', 100) {
		assert false
	} else {
		assert err.msg().contains('expired')
	}
	mut invalid := HeadlessApp{
		token:              'access-token'
		pairing_token:      'pair-token'
		pairing_expires_at: 200
		sessions:           map[string]HeadlessSession{}
	}
	if _ := consume_headless_pairing(mut invalid, 'wrong', 100) {
		assert false
	} else {
		assert err.msg().contains('Invalid')
	}
}

fn test_headless_token_comparison_handles_different_lengths() {
	assert headless_tokens_equal('same', 'same')
	assert !headless_tokens_equal('same', 'different')
	assert !headless_tokens_equal('same', 'same-more')
}
