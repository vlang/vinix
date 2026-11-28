// SPDX-License-Identifier: GPL-2.0-or-later
module main

import ui2

const software_deployment_form_actions = ['software.deployment.choose', 'software.deployment.review',
	'software.deployment.audit', 'software.deployment.digest', 'software.deployment.export', 'software.deployment.snapshot', 'software.policy',
	'software.deployment.release', 'software.deployment.release-audit', 'software.failure',
	'software.deployment.release-add', 'software.deployment.release-coverage',
	'software.deployment.media-save']
const software_deployment_form_titles = ['Choose file…', 'Review deployment', 'Check installed',
	'Use lock SHA-256…', 'Export offline…', 'Save installed…', 'Organization policy', 'Review release apps', 'Check release apps', 'Failure details',
	'Add release apps', 'Check release coverage', 'Offline media…']
const software_deployment_form_help = [
	'Choose a file. Selection fills the path; it starts no package changes.',
	'Review the full app set and removals. Applying it needs separate approval.',
	'Compare exact installed metadata. Trust and health are separate checks.',
	'Use the trusted SHA-256 for the selected lock to check coverage or review additions.',
	'Review an offline export of the saved lock and its exact applications and runtimes.',
	'Save metadata to a new file. Payloads, trust and personal data stay out.',
	'Read organization policy before reviewing a change.',
	'Review all release apps and removals. Applying it needs separate approval.',
	'Compare the release baseline with installed metadata. Trust and health are separate.',
	'Read the complete failure report. This starts no package changes.',
	'Review release apps alongside your installed applications. Applying it needs separate approval.',
	'Check the pinned release apps and dependencies. Other installed apps are allowed.',
	'Import signed offline repositories or save a release lock from imported media.',
]

fn (a &SoftwareApp) deployment_form_idle() bool {
	return a.deployment_mode && a.worker == unsafe { nil } && a.review == ''
		&& !a.audit_mode && !a.snapshot_mode && !a.policy_mode
}

fn (a &SoftwareApp) deployment_form_action_available(index int) bool {
	if index < 0 || index >= software_deployment_form_actions.len { return false }
	return match software_deployment_form_actions[index] {
		'software.deployment.release', 'software.deployment.release-audit', 'software.deployment.release-add',
		'software.deployment.release-coverage' { a.release_deployment_available }
		'software.failure' { a.failure_pages.len > 0 }
		'software.deployment.export' { a.saved_media_deployment_digest() != '' }
		else { true }
	}
}

fn (mut a SoftwareApp) normalize_deployment_action() {
	if !a.deployment_form_action_available(a.deployment_action) { a.deployment_action = 0 }
}

fn (mut a SoftwareApp) navigate_deployment_form(step int) {
	if !a.deployment_form_idle() || !a.deployment_form_compact { return }
	a.normalize_deployment_action()
	mut next := a.deployment_action + step
	for next >= 0 && next < software_deployment_form_actions.len {
		if a.deployment_form_action_available(next) {
			a.deployment_action = next
			a.focus = false; a.select_all = false
			return
		}
		next += step
	}
}

fn (mut a SoftwareApp) build_deployment_form(width int, height int) ui2.Element {
	a.initialize_deployment_field()
	a.normalize_deployment_action()
	a.deployment_form_compact = true
	mut children := frame_elements(10)
	content := width - 28
	pinned_media := a.saved_media_deployment_digest() != ''
	children << software_label('Deployment', 14, 8, width - 98, 28, false)
	children << software_button('software.deployment.back', 'Back', width - 70, 8, 56)
	children << software_label(if pinned_media { 'Saved media lock (SHA-256 required)' }
		else { 'Deployment file (absolute path)' }, 14, 42, content, 18, false)
	children << console_field('software.deployment.path', editor_bytes_text(a.deployment_path), 14, 64, content, a.focus)
	if a.deployment_action == 0 && a.deployment_choice_pending {
		children << software_label('Choosing file…', 14, 104, content, 28, false)
	} else {
		title := if pinned_media && a.deployment_action == 1 { 'Review additions' }
			else if pinned_media && a.deployment_action == 2 { 'Check coverage' }
			else { software_deployment_form_titles[a.deployment_action] }
		children << software_button(software_deployment_form_actions[a.deployment_action], title, 14, 104, content)
	}
	help := if pinned_media && a.deployment_action == 1 { 'Review additions using the saved SHA-256. Applying them needs separate approval.' }
		else if pinned_media && a.deployment_action == 2 { 'Check the exact saved lock against installed metadata.' }
		else { software_deployment_form_help[a.deployment_action] }
	children << software_label(help, 14, 142, content, height - 186, false)
	button := (content - 16) / 3
	children << software_button('software.deployment.action.previous', 'Previous', 14, height - 36, button)
	if a.status_readable() { children << software_button('software.status', 'Status', 14 + button + 8, height - 36, button) }
	children << software_button('software.deployment.action.next', 'Next', width - 14 - button, height - 36, button)
	return ui2.screen(app_surface, children)
}

fn (mut a SoftwareApp) open_deployment_digest() {
	if !a.deployment_form_idle() { return }
	if !software_deployment_path_valid(editor_bytes_text(a.deployment_path)) {
		a.set_status('Choose a saved lock or enter its absolute path first.')
		return
	}
	a.deployment_digest_mode = true
	a.deployment_digest_input.clear()
	a.focus = true
	a.select_all = false
	a.set_status('Enter the saved digest from your save receipt or trusted release receipt.')
}

fn (mut a SoftwareApp) close_deployment_digest() {
	a.deployment_digest_mode = false
	a.deployment_digest_input.clear()
	a.focus = false
	a.select_all = false
}

fn (mut a SoftwareApp) handle_deployment_digest(event_id string) {
	match event_id {
		'software.deployment.digest.back' {
			a.close_deployment_digest()
			a.set_status('Choose how to check or review the deployment file.')
		}
		'software.deployment.digest.input' { a.focus = true; a.select_all = false }
		'software.deployment.digest.use' {
			if a.deployment_digest_input.len != 64 {
				a.set_status('Enter all 64 lowercase hexadecimal digits of the trusted SHA-256.')
				return
			}
			a.bind_saved_media_deployment(editor_bytes_text(a.deployment_path), editor_bytes_text(a.deployment_digest_input))
			a.close_deployment_digest()
			a.deployment_action = 1
			a.set_status('Check coverage or review additions using the supplied SHA-256.')
		}
		else {}
	}
}

fn (mut a SoftwareApp) deployment_digest_key_input(input string) {
	match input {
		'\x1b' { a.handle_deployment_digest('software.deployment.digest.back') }
		'\r', '\n' { a.handle_deployment_digest('software.deployment.digest.use') }
		'\x01' { a.select_all = true }
		'\x08', '\x7f' {
			console_backspace(mut a.deployment_digest_input, a.select_all)
			a.select_all = false
		}
		else { a.deployment_digest_paste_input(input) }
	}
}

fn (mut a SoftwareApp) deployment_digest_paste_input(input string) {
	if !a.focus || input == '' { return }
	problem := software_edit_sha256(mut a.deployment_digest_input, input, a.select_all)
	if problem != '' { a.set_status(problem); return }
	a.select_all = false
}

fn (a &SoftwareApp) build_deployment_digest(width int, height int) ui2.Element {
	mut children := frame_elements(6)
	content := width - 28
	if width < 320 || height < 240 {
		children << software_button('software.deployment.digest.back', 'Back', 14, 8, 56)
		children << software_label('Enlarge to enter the saved lock SHA-256.', 14, 48, content, 48, false)
	} else {
		children << software_label('Saved lock SHA-256', 14, 8, width - 98, 28, false)
		children << software_button('software.deployment.digest.back', 'Back', width - 70, 8, 56)
		children << software_label(editor_bytes_text(a.deployment_path), 14, 42, content, 38, false)
		children << console_field('software.deployment.digest.input', editor_bytes_text(a.deployment_digest_input), 14, 86, content, a.focus)
		children << software_label(a.status, 14, 126, content, 60, false)
		children << software_button('software.deployment.digest.use', 'Use SHA-256', 14, 196, 160)
	}
	return ui2.screen(app_surface, children)
}
