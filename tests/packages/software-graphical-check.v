// SPDX-License-Identifier: GPL-2.0-or-later
// v -path '@vlib|@vmodules|.|tools|tests/hardware-platform|build-support' run tests/packages/software-graphical-check.v ...
// Inputs are an unbooted root from native-catalog-check --software --image,
// a production framebuffer compositor ELF, and its matching architecture kernel.
module main

import crypto.sha256
import hwhost
import json2
import net.unix
import os
import plainiso
import qmpclient
import screenshotcore
import stbi
import time
import tools.packages.pkgcore
import tools.packages.pkgprotocol

#include <signal.h>
#include <poll.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <errno.h>

struct C.pollfd { pub mut: fd i32 events i16 revents i16 }
$if macos || ios || freebsd || openbsd || dragonfly || android || termux {
	fn C.poll(&C.pollfd, u32, i32) i32
} $else {
	fn C.poll(&C.pollfd, uint, i32) i32
}

fn shutdown_line(mut connection unix.StreamConn, deadline u64) !string {
	mut line := []u8{}
	for {
		if time.sys_mono_now() >= deadline { return error('QMP shutdown deadline expired') }
		mut descriptor := C.pollfd{fd: connection.sock.handle, events: i16(C.POLLIN)}
		ready := C.poll(&descriptor, 1, 50)
		if ready == 0 { continue }
		if ready < 0 { if C.errno == C.EINTR { continue }; return os.error_posix() }
		mut byte := u8(0)
		count := C.recv(connection.sock.handle, &byte, 1, 0)
		if count == 0 { return error('QMP closed before guest shutdown') }
		if count < 0 { if C.errno in [C.EAGAIN, C.EINTR] { continue }; return os.error_posix() }
		if byte == `\n` { return line.bytestr() }
		if line.len >= 1024 * 1024 { return error('QMP shutdown line exceeds limit') }
		line << byte
	}
	return error('QMP shutdown stream ended')
}

fn shutdown_record(mut connection unix.StreamConn, mut transcript os.File, deadline u64) !map[string]json2.Any {
	line := shutdown_line(mut connection, deadline)!
	transcript.writeln(line)!
	return json2.decode[json2.Any](line)!.as_map()
}

fn shutdown_connect(path string, mut transcript os.File, deadline u64, boot int) !&unix.StreamConn {
	mut connection := unix.connect_stream(path)!
	mut admitted := false
	defer { if !admitted { connection.close() or {} } }
	if C.fcntl(connection.sock.handle, C.F_SETFD, C.FD_CLOEXEC) != 0 ||
		C.fcntl(connection.sock.handle, C.F_SETFL, C.O_NONBLOCK) != 0 { return os.error_posix() }
	transcript.writeln(json2.encode({'graphical_boot': boot}))!
	greeting := shutdown_record(mut connection, mut transcript, deadline)!
	if 'QMP' !in greeting { return error('invalid shutdown QMP greeting') }
	request := '{"execute":"qmp_capabilities"}\n'
	if C.send(connection.sock.handle, request.str, uint(request.len), 0) != request.len {
		return error('could not enable shutdown QMP events')
	}
	reply := shutdown_record(mut connection, mut transcript, deadline)!
	if 'return' !in reply { return error('shutdown QMP capabilities refused') }
	admitted = true
	return connection
}

fn shutdown_event(mut connection unix.StreamConn, mut transcript os.File, deadline u64) ! {
	for _ in 0 .. 128 {
		reply := shutdown_record(mut connection, mut transcript, deadline)!
		event := (reply['event'] or { json2.Any('') }).str()
		if event in ['RESET', 'GUEST_PANICKED'] { return error('forbidden QMP power event: ' + event) }
		if event == 'SHUTDOWN' {
			data := (reply['data'] or { return error('QMP shutdown has no data') }).as_map()
			if (data['guest'] or { json2.Any(false) }) != json2.Any(true) ||
				(data['reason'] or { json2.Any('') }) != json2.Any('guest-shutdown') {
				return error('QMP did not report guest-initiated shutdown')
			}
			return
		}
	}
	return error('too many QMP shutdown events')
}

struct GraphicalReceipt {
	architecture string
	platform     string = 'qemu-framebuffer-root-compositor-ordinary-package'
	artifacts    map[string]string
	artifact_paths map[string]string
}

fn invoke(program string, arguments []string) ! {
	mut child := os.new_process(program)
	defer { child.close() }
	child.set_args(arguments)
	child.run()
	child.wait()
	if child.code != 0 { return error(program + ' failed') }
}

fn required(options map[string]string, name string) !string {
	value := options[name] or { return error('required: ' + name) }
	if value == '' { return error('empty ' + name) }
	return os.abs_path(value)
}

fn point(mut monitor qmpclient.Monitor, x int, y int) ! {
	monitor.command('input-send-event', {
		'events': json2.Any([
			json2.Any({
				'type': json2.Any('abs')
				'data': json2.Any({
					'axis':  json2.Any('x')
					'value': json2.Any(x * 32767 / 1024)
				})
			}),
			json2.Any({
				'type': json2.Any('abs')
				'data': json2.Any({
					'axis':  json2.Any('y')
					'value': json2.Any(y * 32767 / 768)
				})
			}),
		])
	})!
	// QMP acknowledges queued input before the compositor repaints the pointer.
	// Keep canonical framebuffer captures and subsequent button events settled.
	time.sleep(200 * time.millisecond)
}

fn button(mut monitor qmpclient.Monitor, down bool) ! {
	monitor.command('input-send-event', {
		'events': json2.Any([json2.Any({
			'type': json2.Any('btn')
			'data': json2.Any({
				'button': json2.Any('left')
				'down':   json2.Any(down)
			})
		})])
	})!
}

fn press_before_shutdown(mut monitor qmpclient.Monitor, x int, y int) ! {
	point(mut monitor, x, y)!
	// USB HID samples button state: down/up in one request can coalesce before
	// the guest observes a press. Hold it across at least one device poll.
	button(mut monitor, true)!
	time.sleep(200 * time.millisecond)
	// The release reply may race a fast guest shutdown. The independent QMP
	// guest-SHUTDOWN event and successful process exit remain mandatory below.
	button(mut monitor, false) or {}
}

fn click(mut monitor qmpclient.Monitor, x int, y int) ! {
	point(mut monitor, x, y)!
	for down in [true, false] {
		button(mut monitor, down)!
		time.sleep(100 * time.millisecond)
	}
	time.sleep(500 * time.millisecond)
}

fn region_changes(before screenshotcore.Image, after screenshotcore.Image, x int, y int, width int, height int) int {
	mut changed := 0
	for row in y .. y + height {
		for col in x .. x + width {
			index := (row * before.width + col) * 3
			if before.pixels[index..index + 3] != after.pixels[index..index + 3] { changed++ }
		}
	}
	return changed
}

fn shot(mut monitor qmpclient.Monitor, work string, name string) !screenshotcore.Image {
	path := work + '/' + name + '.ppm'
	monitor.command('screendump', {
		'filename': json2.Any(path)
	})!
	image := screenshotcore.read(path)!
	if image.width != 1024 || image.height != 768 { return error('requires 1024x768 framebuffer') }
	stbi.stbi_write_png(work + '/' + name + '.png', image.width, image.height,
		image.channels, image.pixels.data, image.width * image.channels)!
	os.rm(path)!
	return image
}

fn pin(mut artifacts map[string]string, mut paths map[string]string, name string, path string) ! {
	// Installed media is sparse but its logical size is 4 GiB. Hash in bounded
	// chunks instead of retaining one allocation as large as the whole disk.
	mut file := os.open(path)!
	defer { file.close() }
	mut digest := sha256.new()
	defer { unsafe { digest.free() } }
	mut buffer := []u8{len: 1024 * 1024}
	for {
		count := file.read(mut buffer) or { if err is os.Eof { break } else { return err } }
		if count == 0 { break }
		digest.write(buffer[..count])!
	}
	artifacts[name] = digest.sum([]u8{}).hex()
	paths[name] = os.real_path(path)
}

fn admit_desktop(desktop string, ordinary bool) ! {
	directory := os.dir(desktop)
	path := directory + '/desktop-build.json'
	if !os.is_file(path) {
		if ordinary { return error('ordinary seat requires a frozen desktop-build.json') }
		return
	}
	manifest := json2.decode[map[string]string](os.read_file(path)!)!
	if manifest['vinix-desktop'] != sha256.sum(os.read_bytes(desktop)!).hex() {
		return error('desktop build receipt does not match the supplied compositor')
	}
	for name, expected in manifest {
		if name in ['compiler', 'repository-head'] { continue }
		if name.starts_with('/') || '..' in name.split('/') {
			return error('desktop build receipt contains an invalid path')
		}
		input := directory + if name.starts_with('app/') || name == 'vinix-desktop' {
			'/' + name
		} else {
			'/source/' + name
		}
		if sha256.sum(os.read_bytes(input)!).hex() != expected {
			return error('desktop source/build input changed after compilation: ' + name)
		}
	}
}

fn healthy(mut child os.Process, log string, deadline u64) !string {
	transcript := os.read_file(log) or { '' }
	if ['SOFTWARE GRAPHICAL FAIL', 'KERNEL PANIC', 'V panic:', 'FATAL EXCEPTION'].any(transcript.contains(it)) {
		return error('guest failed: ' + log)
	}
	if !child.is_alive() || time.sys_mono_now() >= deadline {
		return error('guest exited or timed out: ' + log)
	}
	return transcript
}

fn key(mut monitor qmpclient.Monitor, code string) ! {
	for down in [true, false] {
		monitor.command('input-send-event', {'events': json2.Any([json2.Any({
			'type': json2.Any('key')
			'data': json2.Any({'down': json2.Any(down), 'key': json2.Any({
				'type': json2.Any('qcode'), 'data': json2.Any(code)})})
		})])})!
		time.sleep(30 * time.millisecond)
	}
}

fn type_graphical_text(mut monitor qmpclient.Monitor, value string) ! {
	for byte in value.bytes() {
		key(mut monitor, if byte == ` ` { 'spc' } else { byte.ascii_str() })!
	}
}

fn production_login(mut child os.Process, mut monitor qmpclient.Monitor, log string, deadline u64,
	work string, boot int) ! {
	if boot == 1 {
		wait_marker(mut child, log, deadline, 'SOFTWARE GRAPHICAL PRODUCTION root registration READY')!
		time.sleep(time.second)
		shot(mut monitor, work, 'production-01-registration')!
		type_graphical_text(mut monitor, 'alex')!
		key(mut monitor, 'tab')!
		type_graphical_text(mut monitor, 'graphical acceptance password')!
		key(mut monitor, 'tab')!
		type_graphical_text(mut monitor, 'graphical acceptance password')!
		key(mut monitor, 'ret')!
		wait_marker(mut child, log, deadline, 'SOFTWARE GRAPHICAL PRODUCTION first account signed in automatically uid=1000')!
		return
	}
	wait_marker(mut child, log, deadline, 'SOFTWARE GRAPHICAL PRODUCTION ordinary greeter uid=101 READY')!
	time.sleep(time.second)
	shot(mut monitor, work, 'production-04-reboot-greeter')!
	type_graphical_text(mut monitor, 'alex')!
	key(mut monitor, 'tab')!
	type_graphical_text(mut monitor, 'graphical acceptance password')!
	key(mut monitor, 'ret')!
}

fn wait_marker(mut child os.Process, log string, deadline u64, marker string) ! {
	for {
		if healthy(mut child, log, deadline)!.contains(marker) { return }
		time.sleep(200 * time.millisecond)
	}
}

fn label_ink(image screenshotcore.Image) bool {
	mut dark := 0
	for row in 120 .. 200 {
		for column in 50 .. 350 {
			index := (row * image.width + column) * 3
			if image.pixels[index] < 100 && image.pixels[index + 1] < 100 &&
				image.pixels[index + 2] < 100 { dark++ }
		}
	}
	return dark >= 8
}

fn release_card(image screenshotcore.Image) bool {
	// Fixed production card at 1024x768: backdrop, ordinary card, Review/Skip.
	for point in [[100, 300, 0x172235], [180, 300, 0xfbfcfe],
		[210, 439, 0x5b9cf8], [210, 491, 0xffffff]] {
		at := (point[1] * image.width + point[0]) * 3
		color := int(image.pixels[at]) << 16 | int(image.pixels[at + 1]) << 8 | int(image.pixels[at + 2])
		if color != point[2] { return false }
	}
	return true
}

fn wait_label(mut child os.Process, mut monitor qmpclient.Monitor, log string,
	deadline u64, work string, name string, expected screenshotcore.Image) !screenshotcore.Image {
	// Launch is asynchronous, especially under TCG. Keep the canonical image
	// only after the actual label appears; saved labels still require exact pixels.
	for {
		healthy(mut child, log, deadline)!
		image := shot(mut monitor, work, name)!
		if label_ink(image) && (expected.pixels.len == 0 ||
			region_changes(expected, image, 50, 120, 300, 80) == 0) { return image }
		time.sleep(200 * time.millisecond)
	}
	return error('Counter label did not render')
}

fn wait_graphical_change(mut child os.Process, mut monitor qmpclient.Monitor, log string, deadline u64,
	work string, name string, before screenshotcore.Image, x int, y int, width int, height int) !screenshotcore.Image {
	for {
		healthy(mut child, log, deadline)!
		image := shot(mut monitor, work, name)!
		if region_changes(before, image, x, y, width, height) > 8 { return image }
		time.sleep(200 * time.millisecond)
	}
	return error('framebuffer did not change: ' + name)
}

fn graphical_targeted_refresh(mut child os.Process, mut monitor qmpclient.Monitor, log string, deadline u64,
	work string, catalog screenshotcore.Image) !screenshotcore.Image {
	wait_marker(mut child, log, deadline, 'SOFTWARE TARGETED REFRESH isolated field release READY')!
	click(mut monitor, 475, 82)!
	point(mut monitor, 800, 500)!
	repositories := wait_graphical_change(mut child, mut monitor, log, deadline, work,
		'targeted-01-repositories', catalog, 14, 142, 236, 28)!
	click(mut monitor, 135, 156)!
	point(mut monitor, 800, 500)!
	selected := wait_graphical_change(mut child, mut monitor, log, deadline, work,
		'targeted-02-selected', repositories, 338, 68, 174, 28)!
	click(mut monitor, 573, 82)!
	point(mut monitor, 800, 500)!
	policy := wait_graphical_change(mut child, mut monitor, log, deadline, work,
		'targeted-03-policy', selected, 524, 68, 102, 28)!
	click(mut monitor, 573, 82)!
	point(mut monitor, 800, 500)!
	offline := wait_graphical_change(mut child, mut monitor, log, deadline, work,
		'targeted-04-offline', policy, 524, 68, 102, 28)!
	if region_changes(selected, offline, 524, 68, 102, 28) != 0 {
		return error('repository access toggle did not return to offline mode')
	}
	click(mut monitor, 420, 82)!
	point(mut monitor, 800, 500)!
	prompt := wait_graphical_change(mut child, mut monitor, log, deadline, work,
		'targeted-05-administrator', offline, 14, 154, 500, 30)!
	type_graphical_password(mut monitor)!
	point(mut monitor, 800, 500)!
	wait_graphical_change(mut child, mut monitor, log, deadline, work,
		'targeted-06-password-mask', prompt, 22, 156, 350, 26)!
	key(mut monitor, 'ret')!
	wait_marker(mut child, log, deadline, 'SOFTWARE TARGETED REFRESH single approval kept HTTPS snapshot and generation PASS')!
	for {
		healthy(mut child, log, deadline)!
		done := shot(mut monitor, work, 'targeted-07-complete')!
		if region_changes(selected, done, 338, 68, 174, 28) == 0 &&
			region_changes(offline, done, 14, 644, 820, 27) > 8 { break }
		time.sleep(200 * time.millisecond)
	}
	click(mut monitor, 908, 44)!
	point(mut monitor, 800, 500)!
	return wait_graphical_change(mut child, mut monitor, log, deadline, work,
		'targeted-08-catalog', selected, 14, 112, 236, 88)
}

fn graphical_boot(arch string, qemu string, arguments []string, qmp string, work string, ordinary bool,
	installed bool, first_run bool, release_routing bool, first_run_refresh bool, production bool, targeted bool, boot int,
	previous screenshotcore.Image) !screenshotcore.Image {
	log := work + if boot == 1 { '/serial.log' } else { '/serial-2.log' }
	mut child := os.new_process(qemu)
	defer {
		if child.is_alive() { child.signal_kill(); child.wait() }
		child.close()
		os.rm(qmp) or {}
		os.rm(qmp + '.power') or {}
	}
	child.set_args([...arguments, '-serial', 'file:' + log])
	child.run()
	// Full-strength scrypt for setup and approval executes through x86 TCG.
	deadline := u64(time.sys_mono_now() + 1200 * time.second)
	// The optional helper starts alongside production init's other children.
	// Use its verified manager marker after those startup traces settle.
	entry := if production { 'SOFTWARE GRAPHICAL PRODUCTION direct-child graphical manager PASS' }
		else { 'SOFTWARE GRAPHICAL START' }
	wait_marker(mut child, log, deadline, entry)!
	mut monitor := qmpclient.connect_bounded(qmp, deadline, unsafe { nil })!
	defer { monitor.close() }
	mut shutdown_log := os.create(work + '/shutdown-' + boot.str() + '.jsonl')!
	defer { shutdown_log.close() }
	mut shutdown := shutdown_connect(qmp + '.power', mut shutdown_log, deadline, boot)!
	defer { shutdown.close() or {} }
	if production { production_login(mut child, mut monitor, log, deadline, work, boot)! }
	if first_run && boot == 1 {
		wait_marker(mut child, log, deadline, 'SOFTWARE FIRST RUN pre-ready compositor')!
		for {
			healthy(mut child, log, deadline)!
			if release_card(shot(mut monitor, work, 'first-run-01-card')!) { break }
			time.sleep(200 * time.millisecond)
		}
		if production { shot(mut monitor, work, 'production-02-first-desktop')! }
		click(mut monitor, 512, if release_routing { 491 } else { 439 })!
	}
	wait_marker(mut child, log, deadline, 'vinix-desktop: ready')!
	if ordinary { wait_marker(mut child, log, deadline, 'SOFTWARE GRAPHICAL ordinary-compositor')! }
	time.sleep(2 * time.second)
	if release_routing && boot == 1 {
		// A minimal root has no Files binary, so the normal initial window is
		// the fallback System panel. Close it through real input before freezing
		// the desktop: its live frame counter would invalidate exact controls.
		click(mut monitor, 936, 70)!
		point(mut monitor, 800, 700)!
		before := shot(mut monitor, work, 'release-routing-01-desktop')!
		if healthy(mut child, log, deadline)!.contains('SOFTWARE RELEASE ROUTING malformed') {
			return error('routing controls began before the desktop baseline was captured')
		}
		for control in ['extra-token', 'action'] {
			wait_marker(mut child, log, deadline,
				'SOFTWARE RELEASE ROUTING malformed ' + control + ' enqueued PASS')!
			// A queued dialog follows the malformed action. Its real cancellation
			// is a FIFO barrier: only the compositor may complete dialog.result.
			for {
				healthy(mut child, log, deadline)!
				barrier := shot(mut monitor, work, if control == 'extra-token' {
					'release-routing-02-extra-barrier'
				} else { 'release-routing-03-action-barrier' })!
				if region_changes(before, barrier, 140, 90, 650, 450) > 100 { break }
				time.sleep(100 * time.millisecond)
			}
			key(mut monitor, 'esc')!
			wait_marker(mut child, log, deadline,
				'SOFTWARE RELEASE ROUTING malformed ' + control + ' drained PASS')!
			time.sleep(time.second)
			after := shot(mut monitor, work, if control == 'extra-token' {
				'release-routing-02-extra-refused'
			} else { 'release-routing-03-action-refused' })!
			later := if control == 'extra-token' { 'SOFTWARE RELEASE ROUTING malformed action' }
				else { 'SOFTWARE RELEASE ROUTING exact software.release-review' }
			if healthy(mut child, log, deadline)!.contains(later) ||
				region_changes(before, after, 0, 70, 1024, 620) != 0 {
				return error('malformed release route changed the desktop or exceeded its observation window')
			}
		}
		os.write_file(work + '/release-routing-controls.json', json2.encode({
			'format': json2.Any(1),
			'malformed_extra_token': json2.Any('no Software window'),
			'malformed_action': json2.Any('no Software window'),
			'unchanged_region': json2.Any([json2.Any(0), json2.Any(70), json2.Any(1024), json2.Any(620)]),
		}) + '\n')!
		wait_marker(mut child, log, deadline,
			'SOFTWARE FIRST RUN review handed to Software without activation or approval PASS')!
		// The signed proposal oracle runs independently of the compositor. Wait
		// for its queued action to render before targeting the title-bar control.
		for {
			healthy(mut child, log, deadline)!
			proposal := shot(mut monitor, work, 'first-run-02-proposal')!
			if region_changes(before, proposal, 0, 70, 1024, 620) > 100 { break }
			time.sleep(100 * time.millisecond)
		}
	}
	if first_run && boot == 2 {
		choice := if release_routing { 'skip' } else { 'review' }
		wait_marker(mut child, log, deadline, 'SOFTWARE FIRST RUN BOOT 2 retained ' +
			choice + ' decision no repeated prompt PASS')!
		shot(mut monitor, work, 'first-run-03-reboot-desktop')!
		// Explicitly open Software through the normal Start search, after ready.
		click(mut monitor, 24, 744)!
		for byte in 'software'.bytes() { key(mut monitor, byte.ascii_str())! }
		key(mut monitor, 'ret')!
		time.sleep(2 * time.second)
	}
	shot(mut monitor, work, if boot == 1 { '01-catalog' } else { '09-reboot-catalog' })!
	click(mut monitor, if ordinary { 984 } else { 975 }, if ordinary { 57 } else { 49 })!
	time.sleep(time.second)
	if first_run_refresh && boot == 1 {
		wait_marker(mut child, log, deadline, 'SOFTWARE FIRST RUN REFRESH no cached catalog or prior package approval PASS')!
		before := shot(mut monitor, work, 'first-run-refresh-01-catalog')!
		// The maximized Software content starts below its title bar.
		click(mut monitor, 110, 150)!
		point(mut monitor, 800, 700)!
		prompt := shot(mut monitor, work, 'first-run-refresh-02-administrator')!
		if region_changes(before, prompt, 15, 90, 445, 165) < 100 {
			return error('offline refresh did not open the graphical administrator prompt')
		}
		type_graphical_password(mut monitor)!
		shot(mut monitor, work, 'first-run-refresh-03-password-mask')!
		key(mut monitor, 'ret')!
		wait_marker(mut child, log, deadline, 'SOFTWARE FIRST RUN REFRESH authenticated catalog and read-only proposal before activation PASS')!
	}
	mut catalog := screenshotcore.Image{}
	if boot == 1 { catalog = shot(mut monitor, work, '02-maximized')! }
	if !first_run || boot == 2 { click(mut monitor, 140, 138)! }
	if installed && boot == 1 {
		// The fixed 1024x768 layout exposes Install, then the frozen review's
		// Confirm action. Real key events enter this account's password.
		if first_run {
			if !first_run_refresh {
				wait_marker(mut child, log, deadline, 'SOFTWARE FIRST RUN review handed to Software without activation or approval PASS')!
			}
			shot(mut monitor, work, 'first-run-02-proposal')!
		} else { click(mut monitor, 350, 562)! }
		time.sleep(2 * time.second)
		shot(mut monitor, work, 'install-01-review')!
		click(mut monitor, 340, 600)!
		time.sleep(time.second)
		shot(mut monitor, work, 'install-02-administrator')!
		type_graphical_password(mut monitor)!
		time.sleep(300 * time.millisecond)
		shot(mut monitor, work, 'install-03-password-mask')!
		key(mut monitor, 'ret')!
		wait_marker(mut child, log, deadline,
			'SOFTWARE GRAPHICAL INSTALLED reviewed-password-approved') or {
			shot(mut monitor, work, 'install-04-acquired')!
			return err
		}
		time.sleep(time.second)
		point(mut monitor, 800, 500)!
		catalog = shot(mut monitor, work, 'install-04-acquired')!
		if targeted {
			catalog = graphical_targeted_refresh(mut child, mut monitor, log, deadline, work, catalog)!
		}
		// Successful acquisition reloads the catalog and clears the selection.
		click(mut monitor, 140, 138)!
	}
	click(mut monitor, 930, 94)!
	point(mut monitor, 800, 500)!
	if boot == 2 {
		wait_label(mut child, mut monitor, log, deadline, work,
			'10-reboot-counter-retained', previous)!
		click(mut monitor, 250, 320)!
		point(mut monitor, 800, 500)!
		shot(mut monitor, work, '11-reboot-counter-four')!
		press_before_shutdown(mut monitor, 930, 56)!
	} else {
		before := wait_label(mut child, mut monitor, log, deadline, work,
			'03-counter-zero', screenshotcore.Image{})!
		click(mut monitor, 250, 320)!
		click(mut monitor, 250, 320)!
		point(mut monitor, 800, 500)!
		after := shot(mut monitor, work, '04-counter-two')!
		if region_changes(before, after, 50, 120, 300, 80) < 8 {
			return error('native Counter label did not visibly change after pointer input')
		}
		click(mut monitor, 930, 56)!
		wait_marker(mut child, log, deadline, 'SOFTWARE GRAPHICAL ordinary-counter')!
		point(mut monitor, 800, 500)!
		// The save precedes child reaping. Wait for the Close application
		// control to become Back to Software before sending the second click.
		for {
			healthy(mut child, log, deadline)!
			finished := shot(mut monitor, work, '05-persisted')!
			if region_changes(after, finished, 846, 30, 164, 28) >= 8 { break }
			time.sleep(200 * time.millisecond)
		}
		click(mut monitor, 930, 44)!
		point(mut monitor, 800, 500)!
		for {
			healthy(mut child, log, deadline)!
			returned := shot(mut monitor, work, '06-catalog-return')!
			if region_changes(after, returned, 50, 120, 300, 80) >= 8 &&
				region_changes(catalog, returned, 14, 112, 236, 88) == 0 { break }
			time.sleep(200 * time.millisecond)
		}
		click(mut monitor, 140, 138)!
		click(mut monitor, 930, 94)!
		point(mut monitor, 800, 500)!
		wait_label(mut child, mut monitor, log, deadline, work,
			'07-counter-reopened', after)!
		if !installed { return after }
		click(mut monitor, 250, 320)!
		point(mut monitor, 800, 500)!
		checkpoint := shot(mut monitor, work, '08-counter-three')!
		press_before_shutdown(mut monitor, 930, 56)!
		if production { production_shutdown(mut child, mut monitor, log, deadline, work, boot)! }
		shutdown_event(mut shutdown, mut shutdown_log, deadline)!
		wait_poweroff(mut child, log, deadline, 1, arch == 'aarch64')!
		return checkpoint
	}
	if production { production_shutdown(mut child, mut monitor, log, deadline, work, boot)! }
	shutdown_event(mut shutdown, mut shutdown_log, deadline)!
	wait_poweroff(mut child, log, deadline, 2, arch == 'aarch64')!
	return previous
}

fn type_graphical_password(mut monitor qmpclient.Monitor) ! {
	click(mut monitor, 100, 166)!
	type_graphical_text(mut monitor, 'graphical acceptance password')!
}

fn installed_checkpoint(boot int) string {
	return if boot == 1 {
		'SOFTWARE GRAPHICAL INSTALLED BOOT 1 acquired pointer-saved cold-boot checkpoint PASS'
	} else {
		'SOFTWARE GRAPHICAL INSTALLED BOOT 2 retained Counter reopened and pointer-saved PASS'
	}
}

fn production_shutdown(mut child os.Process, mut monitor qmpclient.Monitor, log string, deadline u64,
	work string, boot int) ! {
	wait_marker(mut child, log, deadline, installed_checkpoint(boot))!
	click(mut monitor, 20, 750)!
	shot(mut monitor, work, if boot == 1 { 'production-03-shutdown-menu' } else { 'production-05-shutdown-menu' })!
	press_before_shutdown(mut monitor, 375, 700)!
}

fn wait_poweroff(mut child os.Process, log string, deadline u64, boot int, kernel_serial bool) ! {
	for child.is_alive() {
		transcript := os.read_file(log) or { '' }
		if transcript.contains('SOFTWARE GRAPHICAL FAIL') || transcript.contains('KERNEL PANIC') ||
			u64(time.sys_mono_now()) >= deadline { return error('installed graphical boot failed: ' + log) }
		time.sleep(200 * time.millisecond)
	}
	child.wait()
	transcript := os.read_file(log)!
	marker := installed_checkpoint(boot)
	if child.code != 0 || !transcript.contains(marker) ||
		(kernel_serial && !transcript.contains('syspower: power off: stopping devices')) ||
		transcript.contains('sysdisk: running from memory') || transcript.contains('sysdisk: updating the system on') {
		return error('installed graphical boot did not complete from its admitted disk: ' + log)
	}
}

fn stage_production_init(host hwhost.Host, input string, image string, guest string,
	mut artifacts map[string]string, mut artifact_paths map[string]string) !map[string]string {
	if host.arch == 'x86_64' &&
		os.read_file(input + '/sbin/init')! != os.read_file(host.root + '/build-support/init-amd64/desktop-init')! {
		return error('production x86 init must match build-support/init-amd64/desktop-init')
	}
	for directory in ['/root', '/dev', '/proc', '/sys', '/var/log'] {
		os.mkdir_all(image + directory)!
	}
	os.chmod(image + '/root', 0o700)!
	mut proof := map[string]string{}
	for path in ['/sbin/init', '/bin/busybox', '/lib/ld-musl-' + host.arch + '.so.1',
		'/usr/sbin/vinix-volume', '/usr/sbin/vinix-system', '/usr/share/vinix/actions/power-off'] {
		source := input + path
		target := image + path
		if !os.is_file(source) || os.is_link(source) || os.exists(target) || os.is_link(target) {
			return error('production helper requires an ordinary staged input and unused destination: ' + path)
		}
		os.mkdir_all(os.dir(target))!
		invoke('cp', ['-p', source, target])!
		pin(mut artifacts, mut artifact_paths, 'production-stage' + path, source)!
		pin(mut artifacts, mut artifact_paths, 'production-image' + path, target)!
		if artifacts['production-stage' + path] != artifacts['production-image' + path] {
			return error('production input changed while staging: ' + path)
		}
		proof[path] = artifacts['production-image' + path]
	}
	for applet in ['sh', 'mkdir', 'chmod', 'rm', 'ln', 'sleep', 'kill', 'mount', 'cat', 'sync', 'zsh'] {
		path := '/bin/' + applet
		os.symlink('busybox', image + path)!
		proof['@link:' + path] = 'busybox'
	}
	observer := '/usr/libexec/vinix-version-check'
	os.mkdir_all(os.dir(image + observer))!
	invoke('cp', ['-p', guest, image + observer])!
	pin(mut artifacts, mut artifact_paths, 'production-observer', image + observer)!
	proof[observer] = artifacts['production-observer']
	return proof
}

fn admit_staged_catalog(input string, arch string, repository pkgcore.Repository) ! {
	path := input + pkgprotocol.image_applications_path
	info := os.lstat(path)!
	if info.mode & 0o170000 != 0o100000 || info.mode & 0o777 != 0o644 {
		return error('staged application lock must be an ordinary 0644 file')
	}
	mut document := pkgprotocol.decode_deployment_document(os.read_file(path)!)!
	defer { document.close() }
	expected := ['org.vinix.counter', 'org.vinix.memo', 'org.vinix.package-hello']
	if document.format != 2 || document.architecture != arch || document.packages != expected ||
		document.locked.map(it.id) != expected {
		return error('staged catalog requires the complete native SDK image application lock')
	}
	base := input + pkgcore.image_repositories_path + '/native'
	index := pkgcore.verify_index(repository, os.read_file(base + '/index.json')!,
		os.read_file(base + '/index.sig')!, time.now().unix())!
	for pin in document.locked {
		if pin.architecture != arch || pin.repository != repository.id || pin.public_key != repository.public_key ||
			pin.minimum_sequence != index.sequence || pin.version != '1.0.0' {
			return error('staged application identity differs from the bundled release: ' + pin.id)
		}
		matches := index.packages.filter(it.id == pin.id && it.architecture == arch && it.version == pin.version)
		if matches.len != 1 || pkgcore.package_metadata_digest(matches[0])! != pin.metadata_sha256 {
			return error('staged application metadata differs from the bundled release: ' + pin.id)
		}
	}
}

fn check() ! {
	$if prod {} $else { return error('compile the graphical controller with -prod to freeze its embedded source') }
	embedded_controller := $embed_file('software-graphical-check.v').to_string()
	if sha256.sum(embedded_controller.bytes()).hex() != sha256.sum(os.read_bytes(@FILE)!).hex() {
		return error('controller source changed after controller compilation')
	}
	mut options := map[string]string{}
	for argument in os.args[1..] {
		if !argument.starts_with('--') || !argument.contains('=') {
			return error('use --arch=aarch64 --rootfs=DIR --desktop=ELF --kernel=ELF --out=DIR')
		}
		options[argument.all_before('=')] = argument.all_after('=')
	}
	arch := options['--arch'] or { 'aarch64' }
	ordinary := options['--ordinary'] or { 'false' }
	installed := options['--installed'] or { 'false' }
	first_run := options['--first-run'] or { 'false' }
	release_routing := options['--release-routing'] or { 'false' }
	first_run_refresh := options['--first-run-refresh'] or { 'false' }
	production := '--production-root' in options
	staged_catalog := options['--staged-catalog'] or { 'false' }
	targeted := options['--targeted-refresh'] or { 'false' }
	if ordinary !in ['true', 'false'] { return error('--ordinary must be true or false') }
	if installed !in ['true', 'false'] || (installed == 'true' && ordinary != 'true') {
		return error('--installed=true requires --ordinary=true')
	}
	if first_run !in ['true', 'false'] || (first_run == 'true' && installed != 'true') {
		return error('--first-run=true requires --installed=true')
	}
	if release_routing !in ['true', 'false'] || (release_routing == 'true' && first_run != 'true') {
		return error('--release-routing=true requires --first-run=true')
	}
	if first_run_refresh !in ['true', 'false'] ||
		(first_run_refresh == 'true' && (first_run != 'true' || release_routing == 'true')) {
		return error('--first-run-refresh=true requires first-run Review mode')
	}
	if production && first_run_refresh != 'true' {
		return error('--production-root requires --first-run-refresh=true')
	}
	if staged_catalog !in ['true', 'false'] ||
		(staged_catalog == 'true' && (!production || '--publisher' in options)) {
		return error('--staged-catalog=true requires production init and the unmodified image bundle')
	}
	if targeted !in ['true', 'false'] || (targeted == 'true' && staged_catalog != 'true') {
		return error('--targeted-refresh=true requires the staged production catalog')
	}
	if arch !in ['aarch64', 'x86_64'] { return error('unsupported architecture') }
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, arch, '')!
	input := required(options, '--rootfs')!
	desktop := required(options, '--desktop')!
	kernel := required(options, '--kernel')!
	admit_desktop(desktop, ordinary == 'true')!
	work := required(options, '--out')!
	if os.exists(work) { return error('output directory must be new') }
	config := input + '/etc/vinix-packages/config.json'
	if !os.is_file(config) || os.exists(input + '/var/lib/vinix-packages/state.json') {
		return error('requires a fresh, production-staged signed native image root')
	}
	configuration := pkgcore.load_config(input)!
	if configuration.launch_user != 'alex' || configuration.architecture != arch {
		return error('staged image must target the selected architecture and launch_user alex')
	}
	if first_run_refresh == 'true' &&
		(configuration.policy.offline || configuration.repositories.len != (if targeted == 'true' { 2 } else { 1 }) ||
		configuration.repositories[0].id != 'native' ||
		!configuration.repositories[0].url.starts_with('https://') ||
		!os.is_file(input + pkgcore.image_repositories_path + '/native/index.json')) {
		return error('first-run refresh requires a bundled HTTPS repository and an online-capable policy')
	}
	if staged_catalog == 'true' { admit_staged_catalog(input, arch, configuration.repositories[0])! }
	if targeted == 'true' {
		field := configuration.repositories[1]
		if field.id != 'field' || field.url != 'file://' + pkgcore.image_repositories_path + '/field' {
			return error('targeted refresh input requires the staged local field repository')
		}
		for position, directory in [input + pkgcore.image_repositories_path + '/field',
			input + '/usr/share/native-catalog/releases/field-next']! {
			index := pkgcore.verify_index(field, os.read_file(directory + '/index.json')!,
				os.read_file(directory + '/index.sig')!, time.now().unix())!
			if index.sequence != u64(position + 1) || index.packages.len != 0 {
				return error('targeted refresh requires signed field sequences 1 and 2')
			}
		}
	}
	os.mkdir_all(work + '/rootfs')!
	os.mkdir_all(work + '/source')!
	mut artifacts := map[string]string{}
	mut artifact_paths := map[string]string{}
	if staged_catalog == 'true' {
		pin(mut artifacts, mut artifact_paths, 'staged-lock-original', input + pkgprotocol.image_applications_path)!
	}
	if arch == 'x86_64' {
		os.write_file(work + '/source/plainiso.v', plainiso.source())!
		pin(mut artifacts, mut artifact_paths, 'source/plainiso.v', work + '/source/plainiso.v')!
		for name, path in plainiso.inputs(root)! { pin(mut artifacts, mut artifact_paths, name, path)! }
	}
	for name, path in {
		'controller': os.executable()
		'compiler':   host.v
		'qemu':       host.qemu
		'firmware':   host.firmware
	} {
		pin(mut artifacts, mut artifact_paths, name, path)!
	}
	cc_name := if arch == 'aarch64' { 'CC_AARCH64' } else { 'CC_AMD64' }
	cc := os.getenv_opt(cc_name) or { if arch == 'aarch64' {
		'clang'
	} else {
		'x86_64-linux-musl-gcc'
	} }
	pin(mut artifacts, mut artifact_paths, 'cross-compiler', os.find_abs_path_of_executable(cc)!)!
	for name in ['software-graphical-check.v', 'software-graphical-build.v'] {
		if name == 'software-graphical-check.v' {
			os.write_file(work + '/source/' + name, embedded_controller)!
		} else {
			os.cp(root + '/tests/packages/' + name, work + '/source/' + name)!
		}
		pin(mut artifacts, mut artifact_paths, 'source/' + name, work + '/source/' + name)!
	}
	invoke('cp', ['-Rp', root + '/tests/packages/software-graphical-guest', work + '/source/guest'])!
	for path in os.walk_ext(work + '/source/guest', '.v') {
		pin(mut artifacts, mut artifact_paths, 'source/guest/' + os.file_name(path), path)!
	}
	invoke('cp', ['-Rp', input + '/.', work + '/rootfs'])!
	if targeted == 'true' {
		path := work + '/rootfs/etc/software-graphical-targeted-refresh'
		os.write_file(path, '1\n')!
		pin(mut artifacts, mut artifact_paths, 'targeted-refresh-mode', path)!
		for name, directory in {
			'field-baseline': work + '/rootfs' + pkgcore.image_repositories_path + '/field'
			'field-next': work + '/rootfs/usr/share/native-catalog/releases/field-next'
		} {
			for leaf in ['index.json', 'index.sig']! {
				pin(mut artifacts, mut artifact_paths, name + '/' + leaf, directory + '/' + leaf)!
			}
		}
	}
	if first_run == 'true' {
		if os.exists(work + '/rootfs/usr/bin/pkg') { return error('first-run fixture requires no legacy pkg') }
		declaration := work + '/rootfs/usr/share/vinix-packages/applications.json'
		if staged_catalog == 'true' {
			path := work + '/rootfs/etc/software-graphical-staged-catalog'
			os.write_file(path, '1\n')!
			pin(mut artifacts, mut artifact_paths, 'staged-catalog-mode', path)!
		} else {
			os.write_file(declaration, json2.encode({'format': json2.Any(1),
				'architecture': json2.Any(arch), 'packages': json2.Any([json2.Any('org.vinix.counter')])}) + '\n')!
			os.chmod(declaration, 0o644)!
		}
		os.write_file(work + '/rootfs/etc/software-graphical-first-run', '1\n')!
		if first_run_refresh == 'true' {
			path := work + '/rootfs/etc/software-graphical-first-run-refresh'
			os.write_file(path, '1\n')!
			pin(mut artifacts, mut artifact_paths, 'first-run-refresh-mode', path)!
		}
	}
	os.write_file(work + '/rootfs/etc/software-graphical-mode', if ordinary == 'true' {
		'ordinary\n'
	} else {
		'root\n'
	})!
	if publisher := options['--publisher'] {
		// Refresh this private fixture's validity with its original signing key.
		repository := work + '/rootfs/usr/share/vinix-packages/repositories/native'
		os.rmdir_all(repository)!
		// A fresh workspace avoids changing the original publisher's retained
		// anti-rollback history or reusing a sequence for different bytes.
		invoke('cp', ['-Rp', os.real_path(publisher) + '/workspace-1.0.0',
			work + '/publisher-workspace'])!
		pkgcore.publish_release(work + '/publisher-workspace', 'native', os.real_path(publisher) + '/seed', u64(time.now().unix()), time.now().unix() + 3600, repository)!
	}
	if release_routing == 'true' {
		// Resolve the complete lock from an authenticated disposable copy. The
		// installed fixture itself stays fresh until its own initial refresh.
		invoke('cp', ['-Rp', work + '/rootfs', work + '/lock-root'])!
		// The guest's file URL is absolute inside its root. Only the disposable
		// host-side resolver uses the copied repository's host path.
		lock_config := work + '/lock-root/etc/vinix-packages/config.json'
		mut configuration_document := json2.decode[json2.Any](os.read_file(lock_config)!)!.as_map()
		mut repositories := configuration_document['repositories']!.as_array()
		for index, entry in repositories {
			mut repository := entry.as_map().clone()
			if repository['id']!.str() == 'native' {
				repository['url'] = json2.Any('file://' + work + '/lock-root/usr/share/vinix-packages/repositories/native')
				repositories[index] = json2.Any(repository)
			}
		}
		configuration_document['repositories'] = json2.Any(repositories)
		os.write_file(lock_config, json2.encode(configuration_document) + '\n')!
		service := pkgcore.Service{root: work + '/lock-root', offline: true}
		mut catalog := service.refresh()!
		defer { catalog.close() }
		mut document := service.lock_deployment(['org.vinix.counter'])!
		defer { document.close() }
		if document.format != 2 || document.packages != ['org.vinix.counter'] ||
			document.locked.len != 1 || document.locked[0].id != 'org.vinix.counter' ||
			document.locked[0].version != '1.0.0' {
			return error('release routing requires the exact complete signed Counter lock')
		}
		os.write_file(work + '/rootfs/usr/share/vinix-packages/applications.json', json2.encode(document) + '\n')!
		os.write_file(work + '/rootfs/etc/software-graphical-release-routing', '1\n')!
	}
	if first_run == 'true' {
		pin(mut artifacts, mut artifact_paths, 'release-declaration',
			work + '/rootfs/usr/share/vinix-packages/applications.json')!
		if staged_catalog == 'true' && artifacts['staged-lock-original'] != artifacts['release-declaration'] {
			return error('staged application lock changed during image capture')
		}
	}
	os.cp(desktop, work + '/rootfs/usr/bin/vinix-desktop')!
	os.chmod(work + '/rootfs/usr/bin/vinix-desktop', 0o755)!
	guest := hwhost.build_program_with_flags(host, work + '/source/guest', work + '/guest-build',
		'init', ['.'], ['-enable-globals'])!
	os.mkdir_all(work + '/rootfs/sbin')!
	mut proof := map[string]string{}
	if production {
		proof = stage_production_init(host, required(options, '--production-root')!, work + '/rootfs', guest,
			mut artifacts, mut artifact_paths)!
	} else {
		os.cp(guest, work + '/rootfs/sbin/init')!
		os.chmod(work + '/rootfs/sbin/init', 0o755)!
	}
	if installed == 'true' {
		os.write_file(work + '/rootfs/etc/software-graphical-installed', '1\n')!
		os.write_file(work + '/rootfs/.vinix-image-id', 'vinix-software-graphical-installed-1\n')!
		for path in ['/sbin/init', '/usr/bin/vinix-desktop', '/usr/bin/vinix-package',
			'/usr/bin/vinix-sandbox', '/usr/sbin/vinix-account', '/usr/sbin/vinix-authd',
			'/usr/sbin/vinix-session', '/usr/share/vinix/actions/packages-change',
			'/usr/share/vinix/actions/packages-launch', '/etc/vinix-packages/config.json'] {
			proof[path] = sha256.sum(os.read_bytes(work + '/rootfs' + path)!).hex()
		}
		if first_run == 'true' {
			proof['/usr/share/vinix-packages/applications.json'] = artifacts['release-declaration']
			if first_run_refresh == 'true' {
				proof['/etc/software-graphical-first-run-refresh'] = artifacts['first-run-refresh-mode']
			}
			if staged_catalog == 'true' {
				proof['/etc/software-graphical-staged-catalog'] = artifacts['staged-catalog-mode']
			}
			if targeted == 'true' {
				proof['/etc/software-graphical-targeted-refresh'] = artifacts['targeted-refresh-mode']
			}
		}
		os.write_file(work + '/rootfs/usr/share/software-graphical-installed.json', json2.encode(proof) + '\n')!
		os.write_file(work + '/system.vjfs', '')!
		os.truncate(work + '/system.vjfs', u64(4096) << 20)!
	}
	os.setenv('COPYFILE_DISABLE', '1', true)
	invoke('tar', ['--format=ustar', '-cf', work + '/initramfs.tar', '-C', work + '/rootfs', '.'])!
	media_host := if arch == 'x86_64' {
		hwhost.Host{...host, root: plainiso.prepare(root, work)!}
	} else { host }
	media := hwhost.boot_media(media_host, kernel, work + '/initramfs.tar', if installed == 'true' && arch == 'aarch64' {
		'quiet vinix.disk=auto'
	} else { 'quiet' }, work)!
	qmp := '/tmp/vinix-software-graphical-' + os.getpid().str() + '.qmp'
	defer { os.rm(qmp) or {}; os.rm(qmp + '.power') or {} }
	mut arguments := if arch == 'aarch64' {
		['-machine', 'virt,gic-version=3', '-accel', 'hvf', '-cpu', 'host', '-device', 'ramfb',
			'-device', 'virtio-keyboard-device', '-device', 'virtio-tablet-device']
	} else {
		// The pinned x86 kernel implements USB HID; virtio input is ARM-only.
		['-machine', 'q35,smm=off', '-accel', 'tcg', '-cpu', 'max', '-vga', 'std',
			'-device', 'qemu-xhci,id=gui-input', '-device', 'usb-kbd,bus=gui-input.0',
			'-device', 'usb-tablet,bus=gui-input.0']
	}
	arguments << ['-m', if arch == 'aarch64' { '2048' } else { '1024' }, '-smp', '2', ...media, '-display', 'none',
		'-qmp', 'unix:' + qmp + ',server=on,wait=off', '-no-reboot',
		'-qmp', 'unix:' + qmp + '.power,server=on,wait=off',
		'-nic', 'none']
	if installed == 'true' {
		arguments << if arch == 'aarch64' {
			['-drive', 'if=none,id=system,format=raw,cache=writeback,file=' + work + '/system.vjfs',
				'-device', 'virtio-blk-device,drive=system']
		} else { ['-drive', 'if=ide,format=raw,cache=writeback,file=' + work + '/system.vjfs'] }
	}
	if production {
		os.write_file(work + '/qemu-arguments.json', json2.encode(arguments) + '\n')!
		pin(mut artifacts, mut artifact_paths, 'qemu-arguments', work + '/qemu-arguments.json')!
	}
	checkpoint := graphical_boot(arch, host.qemu, arguments, qmp, work, ordinary == 'true',
		installed == 'true', first_run == 'true', release_routing == 'true', first_run_refresh == 'true', production,
		targeted == 'true', 1, screenshotcore.Image{})!
	if installed == 'true' {
		graphical_boot(arch, host.qemu, arguments, qmp, work, true, true, first_run == 'true', release_routing == 'true',
			first_run_refresh == 'true', production, targeted == 'true', 2, checkpoint)!
		pin(mut artifacts, mut artifact_paths, 'system-disk', work + '/system.vjfs')!
		pin(mut artifacts, mut artifact_paths, 'serial-2', work + '/serial-2.log')!
		pin(mut artifacts, mut artifact_paths, 'shutdown-2', work + '/shutdown-2.jsonl')!
		pin(mut artifacts, mut artifact_paths, 'installed-declaration', work + '/rootfs/usr/share/software-graphical-installed.json')!
	}
	if arch == 'x86_64' {
		for name, path in {
			'boot-iso': work + '/test.iso'
			'boot-configuration': work + '/iso/iso-root/boot/limine.conf'
			'boot-image-commands': work + '/image-commands.json'
		} { pin(mut artifacts, mut artifact_paths, name, path)! }
	}
	if release_routing == 'true' {
		pin(mut artifacts, mut artifact_paths, 'release-routing-controls', work + '/release-routing-controls.json')!
	}
	build_receipt := os.dir(desktop) + '/desktop-build.json'
	if os.is_file(build_receipt) {
		manifest := json2.decode[map[string]string](os.read_file(build_receipt)!)!
		if manifest['vinix-desktop'] != sha256.sum(os.read_bytes(desktop)!).hex() {
			return error('desktop build receipt does not match the supplied compositor')
		}
		os.cp(build_receipt, work + '/desktop-build.json')!
		pin(mut artifacts, mut artifact_paths, 'desktop-build', work + '/desktop-build.json')!
		pin(mut artifacts, mut artifact_paths, 'desktop-build-original', build_receipt)!
	}
	for name, path in {
		'kernel':    kernel
		'desktop':   desktop
		'config':    work + '/rootfs/etc/vinix-packages/config.json'
		'initramfs': work + '/initramfs.tar'
		'serial':    work + '/serial.log'
		'guest':     guest
		'guest-c':   work + '/guest-build/init.c'
		'shutdown-1': work + '/shutdown-1.jsonl'
	} {
		pin(mut artifacts, mut artifact_paths, name, path)!
	}
	repository := work + '/rootfs/usr/share/vinix-packages/repositories/native'
	for path in os.walk_ext(repository, '') {
		if os.is_file(path) {
			pin(mut artifacts, mut artifact_paths, 'repository/' + path[repository.len + 1..], path)!
		}
	}
	for path in os.walk_ext(work, '.png') {
		if os.dir(path) == work { pin(mut artifacts, mut artifact_paths, os.file_name(path).all_before_last('.'), path)! }
	}
	os.write_file(work + '/qualification.json', json2.encode(GraphicalReceipt{
		architecture: arch
		platform:     if targeted == 'true' {
			'qemu-framebuffer-production-login-targeted-refresh-installed-root-two-boots'
		} else if staged_catalog == 'true' {
			'qemu-framebuffer-production-login-staged-catalog-installed-root-two-boots'
		} else if production {
			'qemu-framebuffer-production-login-first-run-refresh-installed-root-two-boots'
		} else if release_routing == 'true' {
			'qemu-framebuffer-ordinary-seat-release-routing-installed-root-two-boots'
		} else if first_run_refresh == 'true' {
			'qemu-framebuffer-ordinary-seat-first-run-refresh-installed-root-two-boots'
		} else if first_run == 'true' {
			'qemu-framebuffer-ordinary-seat-first-run-installed-root-two-boots'
		} else if installed == 'true' {
			'qemu-framebuffer-ordinary-seat-installed-root-two-boots'
		} else if ordinary == 'true' {
			'qemu-framebuffer-ordinary-seat'
		} else {
			'qemu-framebuffer-root-compositor-ordinary-package'
		}
		artifacts:    artifacts
		artifact_paths: artifact_paths
	}) + '\n')!
	println('SOFTWARE GRAPHICAL PASS: production compositor, native pointer delivery, ordinary private data')
}

fn main() {
	unsafe { C.signal(C.SIGPIPE, C.SIG_IGN) }
	if plainiso.requested() {
		plainiso.build() or { eprintln(err); exit(1) }
		return
	}
	check() or {
		eprintln(err)
		exit(1)
	}
}
