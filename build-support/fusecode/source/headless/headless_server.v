module main

import copilotcli
import crypto.rand as crypto_rand
import json2
import net.http
import os
import processspawn
import rand
import time

const headless_max_prompt_bytes = 64 * 1024

struct HeadlessRequest {
	token      string
	session_id string
	provider   string
	model      string
	permission int
	prompt     string
}

struct HeadlessResponse {
	ok         bool
	session_id string
	text       string
	token      string
	error      string
}

struct HeadlessPairRequest {
	credential string
}

struct HeadlessSession {
	provider  string
	resume_id string
}

struct HeadlessWireEvent {
	typ          string @[json: 'type']
	result       string
	text         string
	data         string
	session_id   string @[json: 'session_id']
	session_id_2 string @[json: 'sessionID']
	session_id_3 string @[json: 'sessionId']
	part         HeadlessWirePart
	item         HeadlessWireItem
	role         string
	content      string
}

struct HeadlessWirePart {
	text string
}

struct HeadlessWireItem {
	typ  string @[json: 'type']
	text string
}

pub struct HeadlessApp {
pub:
	page               string
	token              string
	workdir            string
	pairing_token      string
	pairing_expires_at i64
mut:
	sessions         map[string]HeadlessSession
	pairing_consumed bool
}

fn main() {
	port := env_int('FUSECODE_HEADLESS_PORT', 8095)
	host := os.getenv('FUSECODE_HEADLESS_HOST').trim_space()
	bind_host := if host.len > 0 { host } else { '127.0.0.1' }
	workdir_env := os.getenv('FUSECODE_HEADLESS_WORKDIR').trim_space()
	workdir := if workdir_env.len > 0 { os.real_path(workdir_env) } else { os.getwd() }
	if !os.is_dir(workdir) {
		panic('FUSECODE_HEADLESS_WORKDIR is not a directory: ${workdir}')
	}
	token_env := os.getenv('FUSECODE_HEADLESS_TOKEN').trim_space()
	token := if token_env.len > 0 {
		token_env
	} else {
		headless_credential()
	}
	pairing_token := headless_credential()
	pairing_minutes := env_int('FUSECODE_HEADLESS_PAIRING_MINUTES', 10)
	pairing_expires_at := time.now().unix() +
		i64(if pairing_minutes > 0 { pairing_minutes } else { 10 }) * 60
	page := $embed_file('headless.html').to_string()
	mut app := &HeadlessApp{
		page:               page
		token:              token
		workdir:            workdir
		pairing_token:      pairing_token
		pairing_expires_at: pairing_expires_at
		sessions:           map[string]HeadlessSession{}
	}
	public_env := os.getenv('FUSECODE_HEADLESS_PUBLIC_URL').trim_space().trim_right('/')
	public_url := if public_env.len > 0 { public_env } else { 'http://${bind_host}:${port}' }
	pairing_url := '${public_url}/pair#${pairing_token}'
	println('[headless] repository: ${workdir}')
	println('[headless] pairing URL (one use, ${pairing_minutes}m):\n${pairing_url}')
	print_headless_qr_if_available(pairing_url)
	mut server := http.Server{
		addr:       '${bind_host}:${port}'
		handler:    HeadlessHandler{
			app: app
		}
		worker_num: 1
	}
	server.listen_and_serve()
}

fn headless_credential() string {
	bytes := crypto_rand.bytes(24) or { panic('Could not generate a FuseCode credential: ${err}') }
	return bytes.hex()
}

fn env_int(key string, fallback int) int {
	raw := os.getenv(key).trim_space()
	return if raw.len > 0 { raw.int() } else { fallback }
}

fn print_headless_qr_if_available(url string) {
	qrencode := os.find_abs_path_of_executable('qrencode') or { return }
	result := processspawn.execute(qrencode, ['-t', 'ANSIUTF8', url], '') or { return }
	if result.exit_code == 0 && result.output.trim_space().len > 0 {
		println(result.output)
	}
}

struct HeadlessHandler {
mut:
	app &HeadlessApp
}

fn (mut handler HeadlessHandler) handle(req http.Request) http.Response {
	if req.method == .get && req.url in ['/', '/pair'] {
		return headless_http_response(200, 'text/html; charset=utf-8', handler.app.page)
	}
	if req.method == .post && req.url == '/api/pair' {
		request := json2.decode[HeadlessPairRequest](req.data) or {
			return headless_json_response(400, HeadlessResponse{ error: 'Invalid pairing request.' })
		}
		access_token := consume_headless_pairing(mut handler.app, request.credential,
			time.now().unix()) or {
			status := if err.msg().contains('expired') { 410 } else { 401 }
			return headless_json_response(status, HeadlessResponse{ error: err.msg() })
		}
		return headless_json_response(200, HeadlessResponse{ ok: true, token: access_token })
	}
	if req.method != .post || req.url != '/api/run' {
		return headless_http_response(404, 'text/plain; charset=utf-8', 'Not found.')
	}
	request := json2.decode[HeadlessRequest](req.data) or {
		return headless_json_response(400, HeadlessResponse{ error: 'Invalid JSON request.' })
	}
	if !headless_tokens_equal(request.token, handler.app.token) {
		return headless_json_response(401, HeadlessResponse{ error: 'Invalid access token.' })
	}
	if request.prompt.trim_space().len == 0 || request.prompt.len > headless_max_prompt_bytes {
		return headless_json_response(400, HeadlessResponse{ error: 'Prompt is empty or too large.' })
	}
	provider := request.provider.to_lower().trim_space()
	if provider !in ['claude', 'codex', 'cursor', 'opencode', 'grok', 'kimi', 'copilot'] {
		return headless_json_response(400, HeadlessResponse{ error: 'Unsupported provider.' })
	}
	local_id := if request.session_id.len > 0 { request.session_id } else { rand.uuid_v4() }
	previous := handler.app.sessions[local_id] or { HeadlessSession{} }
	resume_id := if previous.provider == provider { previous.resume_id } else { '' }
	result := run_headless_provider(handler.app.workdir, provider, request.model,
		request.permission, request.prompt, resume_id) or {
		return headless_json_response(500, HeadlessResponse{ session_id: local_id, error: err.msg() })
	}
	handler.app.sessions[local_id] = HeadlessSession{
		provider:  provider
		resume_id: result.resume_id
	}
	return headless_json_response(200, HeadlessResponse{
		ok:         true
		session_id: local_id
		text:       result.text
	})
}

fn headless_tokens_equal(left string, right string) bool {
	mut difference := left.len ^ right.len
	max_len := if left.len > right.len { left.len } else { right.len }
	for i in 0 .. max_len {
		left_byte := if i < left.len { left[i] } else { u8(0) }
		right_byte := if i < right.len { right[i] } else { u8(0) }
		difference |= int(left_byte ^ right_byte)
	}
	return difference == 0
}

fn consume_headless_pairing(mut app HeadlessApp, credential string, now_unix i64) !string {
	if app.pairing_consumed {
		return error('This pairing link has already been used.')
	}
	if now_unix > app.pairing_expires_at {
		return error('This pairing link has expired. Restart the headless server for a new link.')
	}
	if !headless_tokens_equal(credential, app.pairing_token) {
		return error('Invalid pairing credential.')
	}
	app.pairing_consumed = true
	return app.token
}

fn headless_json_response(status_code int, response HeadlessResponse) http.Response {
	return headless_http_response(status_code, 'application/json; charset=utf-8', json2.encode(response,
		escape_unicode: true
	))
}

fn headless_http_response(status_code int, content_type string, body string) http.Response {
	return http.Response{
		status_code: status_code
		header:      http.new_header_from_map({
			.content_type: content_type
		})
		body:        body
	}
}

struct HeadlessProviderResult {
	text      string
	resume_id string
}

fn run_headless_provider(workdir string, provider string, requested_model string, permission int, prompt string, resume_id string) !HeadlessProviderResult {
	executable := match provider {
		'claude' { 'claude' }
		'codex' { 'codex' }
		'cursor' { 'cursor-agent' }
		'opencode' { 'opencode' }
		'grok' { 'grok' }
		'kimi' { 'kimi' }
		'copilot' { 'copilot' }
		else { return error('Unsupported provider.') }
	}
	exe := os.find_abs_path_of_executable(executable) or {
		return error('${executable} is not installed or not on PATH.')
	}
	model := if requested_model.trim_space().len > 0 {
		requested_model.trim_space()
	} else {
		default_headless_model(provider)
	}
	args := build_headless_args(provider, model, permission, prompt, resume_id, workdir)
	captured := processspawn.execute_captured(exe, args, workdir)!
	execution := os.Result{
		exit_code: captured.exit_code
		output:    captured.output + captured.stderr
	}
	parsed := parse_headless_output(provider, execution.output)
	if execution.exit_code != 0 {
		detail := if parsed.text.len > 0 { parsed.text } else { execution.output.trim_space() }
		if detail.len > 0 {
			return error(detail)
		}
		return error('${provider} exited with code ${execution.exit_code}.')
	}
	if parsed.text.trim_space().len == 0 {
		return error('${provider} exited without a response.')
	}
	return parsed
}

fn default_headless_model(provider string) string {
	return match provider {
		'claude' { 'sonnet' }
		'codex' { 'gpt-5.4' }
		'cursor' { 'auto' }
		'grok' { 'grok-build' }
		'kimi' { 'k3' }
		else { '' }
	}
}

fn build_headless_args(provider string, model string, permission int, prompt string, resume_id string, workdir string) []string {
	mut args := []string{}
	match provider {
		'claude' {
			args = ['-p', '--output-format', 'json']
			if model.len > 0 { args << ['--model', model] }
			if resume_id.len > 0 { args << ['--resume', resume_id] }
			match permission {
				1 { args << ['--permission-mode', 'acceptEdits'] }
				2 { args << ['--permission-mode', 'dontAsk'] }
				3 { args << '--dangerously-skip-permissions' }
				else { args << ['--permission-mode', 'default'] }
			}
			args << ['--', prompt]
		}
		'codex' {
			// Codex approval policy is a top-level option. It must precede `exec`,
			// especially for resumed sessions whose subcommand accepts fewer flags.
			if permission >= 3 {
				args << '--dangerously-bypass-approvals-and-sandbox'
			} else if permission >= 2 {
				args << ['--sandbox', 'workspace-write', '--ask-for-approval', 'never']
			} else {
				args << ['--sandbox', 'workspace-write', '--ask-for-approval', 'untrusted']
			}
			args << 'exec'
			if resume_id.len > 0 { args << ['resume', resume_id] }
			if model.len > 0 { args << ['--model', model] }
			args << ['--json', '--', prompt]
		}
		'copilot' {
			args = copilotcli.build_args(prompt, []string{}, model, resume_id, permission)
		}
		'cursor' {
			args = ['-p', prompt, '--output-format', 'stream-json']
			if model.len > 0 { args << ['--model', model] }
			if resume_id.len > 0 { args << ['--resume', resume_id] }
			if permission >= 2 { args << '--force' }
		}
		'opencode' {
			args = ['run', '--format', 'json', '--dir', workdir]
			if model.len > 0 { args << ['--model', model] }
			if resume_id.len > 0 { args << ['--session', resume_id] }
			if permission > 0 { args << '--auto' }
			args << ['--', prompt]
		}
		'grok' {
			args = ['-p', prompt, '--output-format', 'json', '--cwd', workdir]
			if model.len > 0 { args << ['--model', model] }
			if resume_id.len > 0 { args << ['--resume', resume_id] }
			if permission >= 3 { args << '--yolo' }
		}
		'kimi' {
			args = ['-m', model, '--output-format', 'stream-json']
			if resume_id.len > 0 { args << ['-S', resume_id] }
			args << ['-p', prompt]
		}
		else {}
	}
	return args
}

fn parse_headless_output(provider string, raw string) HeadlessProviderResult {
	mut text_parts := []string{}
	mut resume_id := ''
	for line in raw.split_into_lines() {
		if provider == 'copilot' {
			event := json2.decode[copilotcli.Event](line) or { continue }
			defer { event.release() }
			if event.session_id.len > 0 { resume_id = event.session_id.clone() }
			if event.typ in ['session.start', 'session.resume'] && event.data.session_id.len > 0 {
				resume_id = event.data.session_id.clone()
			}
			// Full message events include all streamed deltas.
			if event.typ == 'assistant.message' && event.data.parent_tool_call_id.len == 0 {
				text_parts << event.data.content.clone()
			}
			if event.typ == 'session.error' { text_parts << event.data.message.clone() }
			continue
		}
		event := json2.decode[HeadlessWireEvent](line) or { continue }
		if event.session_id.len > 0 { resume_id = event.session_id }
		if event.session_id_2.len > 0 { resume_id = event.session_id_2 }
		if event.session_id_3.len > 0 { resume_id = event.session_id_3 }
		if event.result.len > 0 { text_parts = [event.result] }
		if event.text.len > 0 && provider == 'grok' { text_parts = [event.text] }
		if event.data.len > 0 && provider == 'grok' { text_parts << event.data }
		if event.part.text.len > 0 { text_parts << event.part.text }
		if event.item.typ == 'agent_message' && event.item.text.len > 0 {
			text_parts << event.item.text
		}
		if event.role == 'assistant' && event.content.len > 0 { text_parts << event.content }
	}
	if text_parts.len == 0 && !raw.trim_space().starts_with('{') {
		text_parts << raw.trim_space()
	}
	return HeadlessProviderResult{
		text:      text_parts.join('')
		resume_id: resume_id
	}
}
