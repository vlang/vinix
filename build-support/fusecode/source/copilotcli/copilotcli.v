module copilotcli

// Copilot's non-interactive JSONL protocol uses the same session events as its
// SDK, followed by a CLI-specific result record. Keep this shared with headless.
pub struct Event {
pub:
	typ        string @[json: 'type']
	session_id string @[json: 'sessionId']
	exit_code  int    @[json: 'exitCode']
	data       EventData
}

pub struct EventData {
pub:
	session_id          string @[json: 'sessionId']
	message_id          string @[json: 'messageId']
	parent_tool_call_id string @[json: 'parentToolCallId']
	content             string
	delta_content       string @[json: 'deltaContent']
	message             string
	tool_call_id        string @[json: 'toolCallId']
	tool_name           string @[json: 'toolName']
	arguments           string @[raw]
	success             bool
	// Tool completions carry an object; model.call_final_result carries a string.
	// Decode the tool payload only when handling a tool completion.
	result string @[raw]
	error  ToolError
}

pub struct ToolResult {
pub:
	content string
}

pub struct ToolError {
pub:
	message string
}

pub struct ToolInput {
pub:
	path        string
	content     string
	file_text   string @[json: 'file_text']
	command     string
	description string
	old_string  string @[json: 'old_str']
	new_string  string @[json: 'new_str']
}

pub fn (input ToolInput) release() {
	unsafe {
		input.path.free()
		input.content.free()
		input.file_text.free()
		input.command.free()
		input.description.free()
		input.old_string.free()
		input.new_string.free()
	}
}

pub fn (event Event) release() {
	unsafe {
		event.typ.free()
		event.session_id.free()
		event.data.session_id.free()
		event.data.message_id.free()
		event.data.parent_tool_call_id.free()
		event.data.content.free()
		event.data.delta_content.free()
		event.data.message.free()
		event.data.tool_call_id.free()
		event.data.tool_name.free()
		event.data.arguments.free()
		event.data.result.free()
		event.data.error.message.free()
	}
}

pub fn build_args(prompt string, images []string, model string, resume_id string, permission int) []string {
	mut args := ['-p', prompt, '--output-format', 'json', '--stream', 'on', '--no-color',
		'--no-ask-user']
	if model.len > 0 {
		args << ['--model', model]
	}
	if resume_id.len > 0 {
		args << '--resume=${resume_id}'
	}
	match permission {
		1 { args << '--allow-tool=write' }
		2 { args << '--assisted-approval' }
		3 { args << '--yolo' }
		else {}
	}
	for image in images {
		args << '--attachment=${image}'
	}
	return args
}
