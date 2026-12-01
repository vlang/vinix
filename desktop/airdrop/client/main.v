// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module main

import desktop.airdrop
import os
import ui2

const title = 'Vinix AirDrop'
const picker_id = 'choose_file'

enum Screen {
	send
	receive
}

@[heap]
struct App {
mut:
	screen      Screen
	path        string
	folder      string
	picker      ui2.FilePicker
	pick_folder bool
	job         airdrop.Job
	worker      thread
	busy        bool
	cancelled   bool
	phase       airdrop.Phase
	status      string
	failed      bool
	code        string
	offer       string
	size        u64
	done        u64
	peers       []airdrop.Peer
}

__global app = &App{}

fn main() {
	$if vinix_airdrop ? {
		// The compositor also passes the shell's HOME separately.
		if profile := os.getenv_opt('VINIX_USER_HOME') {
			if profile != '' {
				os.setenv('HOME', profile, true)
			}
		}
		ui2.set_vinix_poll_handler(poll_updates)
	} $else {
		ui2.on_drop(drop_files)
	}
	app.folder = os.join_path(os.home_dir(), 'Downloads')
	ui2.run_window(title, 600, 480, build, handle)
	if app.busy {
		app.job.decisions.close()
		app.worker.wait()
	}
}

fn drop_files(event ui2.DropEvent) {
	if app.busy || app.screen != .send || app.picker.visible || event.paths.len == 0 {
		return
	}
	select_path(event.paths[0])
	ui2.refresh()
}

fn select_path(path string) {
	unsafe { app.path.free() }
	app.path = path.clone()
	start_search()
}

fn choose(folder bool) {
	start := if folder && os.is_dir(app.folder) { app.folder } else { os.home_dir() }
	config := ui2.FileDialogConfig{
		kind:      if folder { .folder } else { .open }
		title:     if folder { 'Choose receive folder' } else { 'Choose a file to send' }
		directory: start
	}
	$if macos {
		paths := if folder { ui2.open_folder_dialog(config) } else { ui2.open_file_dialog(config) }
		if paths.len > 0 {
			chosen(paths[0], folder)
		}
	} $else {
		app.picker = ui2.new_file_picker(id: picker_id, dialog: config) or {
			app.status = err.msg()
			app.failed = true
			return
		}
		app.picker.visible = true
		app.pick_folder = folder
		// Forget a path edit from a previous visit to the picker.
		ui2.set_text(app.picker.path_id(), app.picker.directory)
	}
}

fn chosen(path string, folder bool) {
	if folder {
		unsafe { app.folder.free() }
		app.folder = path.clone()
		app.status = ''
	} else {
		select_path(path)
	}
}

fn begin() {
	app.job = airdrop.new_job()
	app.busy = true
	app.cancelled = false
	app.failed = false
	app.code = ''
	app.offer = ''
	app.size = 0
	app.done = 0
}

fn watch() {
	$if !vinix_airdrop ? {
		ui2.after(0.12, timer_poll)
	}
}

fn timer_poll() {
	poll_updates()
	if app.busy {
		watch()
	}
}

fn start_search() {
	begin()
	app.phase = .discovered
	app.status = 'Looking for nearby devices…'
	app.worker = spawn airdrop.discover(app.job)
	watch()
}

fn start_send(ip string) {
	begin()
	app.phase = .sending
	app.status = 'Connecting…'
	app.worker = spawn airdrop.send(app.job, app.path, ip)
	watch()
}

fn start_receive() {
	begin()
	app.phase = .listening
	app.status = 'Starting discovery…'
	app.worker = spawn airdrop.receive(app.job, app.folder)
	watch()
}

fn cancel() {
	app.cancelled = true
	app.job.decisions.close()
	app.code = ''
	app.status = 'Stopping…'
}

fn discard_peers() {
	for peer in app.peers {
		unsafe {
			peer.name.free()
			peer.ip.free()
		}
	}
	unsafe { app.peers.free() }
	app.peers = []
}

fn poll_updates() bool {
	if !app.busy {
		return false
	}
	mut changed := false
	mut update := airdrop.Update{}
	for app.job.updates.try_pop(mut update) == .success {
		changed = true
		if update.phase in [.failed, .finished, .discovered] {
			app.worker.wait()
			app.busy = false
		}
		if app.cancelled && update.phase != .finished {
			if !app.busy {
				app.status = 'Cancelled.'
			}
			continue
		}
		match update.phase {
			.listening {
				app.status = 'Visible as ${update.name} for 5 minutes.'
			}
			.verify_sender {
				app.code = update.code
				app.status = 'Compare this code with the recipient.'
			}
			.verify_receiver {
				app.code = update.code
				app.status = 'Compare this code with the sender.'
			}
			.offer {
				app.offer = update.name
				app.size = update.size
				app.status = 'Accept only if the codes match.'
			}
			.waiting {
				app.status = 'Waiting for the recipient to accept…'
			}
			.sending, .receiving {
				app.code = ''
				app.size = update.size
				app.status = if update.phase == .sending { 'Sending…' } else { 'Receiving…' }
			}
			.progress {
				app.done = update.done
				continue
			}
			.finished {
				app.code = ''
				app.status = if app.screen == .receive {
					'Saved to ${update.text}'
				} else {
					update.text
				}
			}
			.failed {
				app.code = ''
				app.failed = true
				app.status = update.text
			}
			.discovered {
				discard_peers()
				app.peers = update.peers
				app.status = if app.peers.len == 0 {
					'No devices found. Turn on Receive on the other device.'
				} else {
					'Choose a device to send the file.'
				}
			}
		}
		app.phase = update.phase
	}
	return changed
}

fn handle(action string) {
	if app.picker.visible {
		result := app.picker.handle(action, ui2.text(app.picker.path_id()))
		if result.done && result.paths.len > 0 {
			chosen(result.paths[0], app.pick_folder)
		}
		ui2.refresh()
		return
	}
	if app.busy {
		match action {
			'confirm' {
				if app.phase in [.verify_sender, .offer] && !app.cancelled {
					app.job.decisions.try_push(true)
					app.phase = .waiting
					app.status = 'Confirming…'
				}
			}
			'decline' {
				if app.phase == .offer {
					app.job.decisions.try_push(false)
					app.phase = .waiting
					app.code = ''
					app.status = 'Declining…'
				}
			}
			'cancel' {
				if !app.cancelled {
					cancel()
				}
			}
			else {}
		}
		ui2.refresh()
		return
	}
	match action {
		'send-tab', 'receive-tab' {
			app.screen = if action == 'send-tab' { .send } else { .receive }
			app.status = ''
			app.failed = false
		}
		'file' { choose(false) }
		'folder' { choose(true) }
		'visible' { start_receive() }
		'search' {
			if app.path != '' {
				start_search()
			}
		}
		'connect' {
			ip := ui2.text('address').trim_space()
			if app.path != '' && ip != '' {
				start_send(ip)
			}
		}
		else {
			if action.starts_with('peer-') {
				index := action['peer-'.len..].int()
				if index >= 0 && index < app.peers.len && app.path != '' {
					start_send(app.peers[index].ip)
				}
			}
		}
	}
	ui2.refresh()
}
