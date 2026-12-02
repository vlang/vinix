// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import os

#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

fn C.ioctl(int, u64, ...int) int
fn C.reboot(int) int
fn C.waitpid(int, &int, int) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.clock_gettime(int, &C.timespec) int
fn C.clock_settime(int, &C.timespec) int

struct C.timespec {
mut:
	tv_sec  i64
	tv_nsec i64
}

@[c: 'pread']
fn C.boot_identity_pread(int, voidptr, uint, i64) int

const program = '/usr/bin/vinix-diagnostics'
const admin_program = '/usr/bin/vinix-admin'
const app_fixture = '/usr/bin/vinix-app-diagnostics-fixture'
const private_home = '/home/ordinary'
const system_log = '/var/log/vinix-diagnostics/events.jsonl'
const first_frame_stamp = '/run/vinix-installed-ready'
const diagnostics_boot = '/usr/libexec/vinix-diagnostics-boot'
const serial_device = $if arm64 { c'/dev/console' } $else { c'/dev/com1' }
const boot_id_path = '/proc/sys/kernel/random/boot_id'

fn report(line string) {
	fd := C.open(serial_device, C.O_WRONLY | C.O_CLOEXEC, 0)
	text := line + '\n'
	C.write(if fd >= 0 { fd } else { 1 }, text.str, uint(text.len))
	if fd >= 0 { C.close(fd) }
}

fn run(command string, args []string) os.Result {
	mut child := os.new_process(command)
	defer { child.close() }
	child.set_args(args)
	child.set_redirect_stdio()
	child.run()
	combined := child.stdout_slurp() + child.stderr_slurp()
	child.wait()
	return os.Result{ exit_code: child.code, output: combined }
}

fn check_live_follow(journal diagnosticlog.Journal, boot_id string, marker string, command string, args []string) ! {
	replay := args.contains('--include-retained')
	if replay {
		journal.append(diagnosticlog.event(.service_started, marker, 1121, 0))!
	}
	mut child := os.new_process(command)
	defer {
		if child.is_alive() {
			child.signal_term()
			child.wait()
		}
		child.close()
	}
	child.set_args(args)
	child.set_redirect_stdio()
	child.run()
	wait_for_diagnostics_sleep(mut child)!
	if args.contains('--kind') {
		journal.append(diagnosticlog.event(.service_start_failed, marker, 0, 0))!
		journal.append(diagnosticlog.event(.service_started, 'other-live-component', 1124, 0))!
	}
	journal.append(diagnosticlog.event(.service_started, marker, 1123, 0))!
	mut streamed := ''
	for _ in 0 .. 250 {
		if !child.is_alive() { break }
		streamed += child.stdout_read()
		if streamed.contains('"pid":1123') { break }
		C.usleep(4_000)
	}
	stdout := streamed + child.stdout_slurp()
	stderr := child.stderr_slurp()
	child.wait()
	lines := stdout.split_into_lines()
	expected := if replay { 2 } else { 1 }
	if !streamed.contains('"pid":1123') || child.code != 0 || stderr != '' || lines.len != expected
		|| lines.any(!it.contains(marker) || !it.contains('"boot_id":"${boot_id}"'))
		|| !lines.last().contains('"pid":1123') || (replay && !lines[0].contains('"pid":1121')) {
		return error('did not stream the expected current-boot events in order before exit: ${stdout}${stderr}')
	}
}

fn check_admin_tail(count string, expected string) ! {
	result := run(admin_program, ['diagnostics', 'tail', count])
	if result.exit_code != 0 || result.output != expected {
		return error('administrative tail did not return the expected caller journal: ${result.output}')
	}
}

fn check_recent_export(executable string, args []string, expected string) ! {
	result := run(executable, args)
	if result.exit_code != 0 || result.output != expected + '\n' {
		return error('recent export did not return the expected counts: ${result.output}')
	}
}

fn check_admin_boots(expected string) ! {
	result := run(admin_program, ['diagnostics', 'boots'])
	if result.exit_code != 0 || result.output.trim_space() != expected {
		return error('administrative boot inventory did not return the expected caller journal: ${result.output}')
	}
	refused := run(admin_program, ['diagnostics', 'boots', '--system'])
	if refused.exit_code != 2 || refused.output.contains('"boots":') {
		return error('administrative boot inventory accepted a scope override: ${refused.output}')
	}
}

fn ordinary(boot_id string, previous_boot string) bool {
	if C.setgid(1000) != 0 || C.setuid(1000) != 0 || C.geteuid() != 1000 {
		return false
	}
	if _ := os.read_file(system_log) {
		return false
	}
	if os.read_file(first_frame_stamp) or { '' } != boot_id + '\n' {
		return false
	}
	if mut stamp := os.open_file(first_frame_stamp, 'a') {
		stamp.close()
		return false
	}
	prepare := run(diagnostics_boot, ['--prepare-first-frame'])
	if prepare.exit_code != 1 || !prepare.output.contains('requires root') {
		return false
	}
	observed := diagnosticlog.current_boot_id() or { return false }
	if observed != boot_id { return false }
	denial := run(program, ['show', '--system', '--current-boot'])
	if denial.exit_code != 1 || !denial.output.contains('require root') {
		return false
	}
	follow_denial := run(program, ['follow', '1', '--system', '--include-retained'])
	if follow_denial.exit_code != 1 || !follow_denial.output.contains('require root') || follow_denial.output.contains('"kind":') {
		return false
	}
	filtered_denial := run(program, ['show', '--system', '--kind', 'process_crash', '--component', 'private-service'])
	if filtered_denial.exit_code != 1 || !filtered_denial.output.contains('require root')
		|| filtered_denial.output.contains('private-service') {
		return false
	}
	export_denial := run(program, ['export', '--system', '--component', 'private-service'])
	if export_denial.exit_code != 1 || !export_denial.output.contains('require root')
		|| export_denial.output.contains('private-service') || export_denial.output.contains('"events":') {
		return false
	}
	for command in [['show'], ['export'], ['tail', '4'], ['export', '--last', '2']] {
		denied := run(program, [...command, '--system', '--current-boot', '--uptime-from-ms', '0'])
		if denied.exit_code != 1 || !denied.output.contains('require root') || denied.output.contains('"version":') {
			return false
		}
		retained_denied := run(program, [...command, '--system', '--boot-id', previous_boot])
		if retained_denied.exit_code != 1 || !retained_denied.output.contains('require root')
			|| retained_denied.output.contains('"version":') {
			return false
		}
	}
	os.setenv('HOME', private_home, true)
	journal := diagnosticlog.session(private_home) or { return false }
	journal.append(diagnosticlog.Event{
		...diagnosticlog.event(.service_started, 'private-unit', 1122, 0)
		uptime_ms: 120
	}) or { return false }
	expected_boots := '{"version":1,"boots":[{"boot_id":"${boot_id}","records":1}],"untagged_records":0}'
	for args in [['boots'], ['boots', '--session'], ['boots', '--kind', 'service_started', '--component', 'private-unit']] {
		inventory := run(program, args)
		if inventory.exit_code != 0 || inventory.output.trim_space() != expected_boots {
			report('ordinary boot inventory did not match the session journal: ${inventory.output}')
			return false
		}
	}
	check_admin_boots(expected_boots) or {
		report(err.msg())
		return false
	}
	boot_denial := run(program, ['boots', '--system'])
	if boot_denial.exit_code != 1 || !boot_denial.output.contains('require root') || boot_denial.output.contains('"boots":') {
		return false
	}
	window := ['--current-boot', '--uptime-from-ms', '120', '--uptime-to-ms', '120']
	show := run(program, ['show', '--kind', 'service_started', '--component', 'private-unit', ...window])
	tail := run(program, ['tail', '1', '--kind', 'service_started', '--component', 'private-unit', ...window])
	exported := run(program, ['export', '--kind', 'service_started', '--component', 'private-unit', ...window])
	if show.exit_code != 0 || !show.output.contains('private-unit') || exported.exit_code != 0
		|| !show.output.contains(boot_id)
		|| exported.output != '{"version":1,"events":[{"kind":"service_started","count":1}]}\n'
		|| tail.exit_code != 0 || tail.output != show.output {
		return false
	}
	check_admin_tail('1', show.output) or {
		report(err.msg())
		return false
	}
	counts := '{"version":1,"events":[{"kind":"service_started","count":1}]}'
	check_recent_export(program, ['export', '--last', '2', ...window], counts) or {
		report(err.msg())
		return false
	}
	check_recent_export(admin_program, ['diagnostics', 'export-last', '2'], counts) or {
		report(err.msg())
		return false
	}
	recent_refused := run(admin_program, ['diagnostics', 'export-last', '1', '--system'])
	bad_limit := run(admin_program, ['diagnostics', 'export-last', '257'])
	if recent_refused.exit_code != 2 || !recent_refused.output.contains('usage: vinix-admin diagnostics export-last N')
		|| recent_refused.output.contains('"events":') || bad_limit.exit_code != 1
		|| !bad_limit.output.contains('diagnostics export --last count must be 1 to 256')
		|| bad_limit.output.contains('"events":') {
		return false
	}
	for count in ['0', '257', '--system'] {
		refused := run(admin_program, ['diagnostics', 'tail', count])
		if refused.exit_code != 1 || !refused.output.contains('diagnostics tail count must be 1 to 256')
			|| refused.output.contains('"version":') {
			return false
		}
	}
	refused := run(admin_program, ['diagnostics', 'tail', '1', '--system'])
	if refused.exit_code != 2 || !refused.output.contains('usage: vinix-admin diagnostics tail N')
		|| refused.output.contains('"version":') {
		return false
	}
	explicit := run(program, ['export', '--boot-id', boot_id, '--uptime-from-ms', '120', '--uptime-to-ms', '120'])
	if explicit.exit_code != 0 || explicit.output.trim_space() != '{"version":1,"events":[{"kind":"service_started","count":1}]}' {
		return false
	}
	check_live_follow(journal, boot_id, 'private-session-live', admin_program,
		['diagnostics', 'follow', '2']) or {
		report(err.msg())
		return false
	}
	if os.exists(app_fixture) {
		checked := run(app_fixture, ['--app-diagnostics-integration', '--require-vinix'])
		if checked.exit_code != 0 || !checked.output.contains('APP DIAGNOSTICS PASS') {
			report('application diagnostics fixture exit ${checked.exit_code}: ${checked.output}')
			return false
		}
	}
	return true
}

fn check_kernel_boot_id(id string) ! {
	fd := C.open(&char(boot_id_path.str), C.O_RDONLY | C.O_CLOEXEC, 0)
	if fd < 0 { return error('could not open the boot identifier') }
	defer { C.close(fd) }
	line := id + '\n'
	mut data := [37]u8{}
	for _ in 0 .. 256 {
		if C.boot_identity_pread(fd, unsafe { &data[0] }, 7, 0) != 7
			|| C.boot_identity_pread(fd, unsafe { &data[7] }, 30, 7) != 30
			|| unsafe { tos(&data[0], data.len) } != line
			|| C.boot_identity_pread(fd, unsafe { &data[0] }, 1, 37) != 0 {
			return error('boot identifier did not support stable offset reads')
		}
	}
	writable := C.open(&char(boot_id_path.str), C.O_WRONLY | C.O_CLOEXEC, 0)
	if writable >= 0 {
		defer { C.close(writable) }
		if C.write(writable, line.str, u32(line.len)) >= 0 {
			return error('boot identifier accepted a write')
		}
	}
	mut before := C.timespec{}
	if C.clock_gettime(C.CLOCK_REALTIME, &before) != 0 { return error('could not read the guest clock') }
	shifted := C.timespec{ tv_sec: before.tv_sec - 60, tv_nsec: before.tv_nsec }
	if C.clock_settime(C.CLOCK_REALTIME, &shifted) != 0 { return error('could not step the guest clock') }
	observed := diagnosticlog.current_boot_id() or { '' }
	if C.clock_settime(C.CLOCK_REALTIME, &before) != 0 { return error('could not restore the guest clock') }
	if observed != id { return error('boot identifier changed with the guest clock') }
	compact := id.replace('-', '')
	for path in ['/proc/security_events', '/proc/security_audit'] {
		records := os.read_file(path)!
		if !records.starts_with('version=1 ') || !records.contains(' boot=${compact}\n') {
			return error('security ring has a different boot identifier')
		}
	}
	report('HWTEST DIAGNOSTICS BOOT ID ${id}')
}

fn check_uptime_window(journal diagnosticlog.Journal, boot_id string) ! {
	for millis in [i64(599_999), 600_000, 600_100, 600_101]! {
		journal.append(diagnosticlog.Event{
			...diagnosticlog.event(.service_started, 'private-window', 1914, 0)
			uptime_ms: millis
		})!
	}
	window := ['--uptime-to-ms', '600100', '--current-boot', '--uptime-from-ms', '600000']
	show := run(program, ['show', ...window])
	lines := show.output.split_into_lines()
	if show.exit_code != 0 || lines.len != 2 || !lines[0].contains('"uptime_ms":600000')
		|| !lines[1].contains('"uptime_ms":600100') || show.output.count('private-window') != 2
		|| show.output.count(boot_id) != 2 {
		return error('uptime bounds lost an endpoint or included a different boot: ${show.output}')
	}
	exported := run(program, ['export', ...window])
	if exported.exit_code != 0 || exported.output.trim_space() != '{"version":1,"events":[{"kind":"service_started","count":2}]}' {
		return error('uptime window changed the redacted export schema or included extra records: ${exported.output}')
	}
	usage := run(program, ['--help'])
	if usage.exit_code != 0 || !usage.output.contains('--uptime-from-ms MS') || !usage.output.contains('--uptime-to-ms MS') {
		return error('uptime bounds are missing from diagnostics help')
	}
	for args, message in {
		'show --uptime-from-ms 0': 'require --current-boot'
		'export --uptime-to-ms 0': 'require --current-boot'
		'show --current-boot --uptime-from-ms': 'usage:'
		'follow 1 --current-boot --uptime-to-ms 9': 'usage:'
		'show --current-boot --uptime-from-ms 0 --uptime-from-ms 0': 'usage:'
		'export --current-boot --uptime-to-ms 0 --uptime-to-ms 0': 'usage:'
		'export --current-boot --uptime-from-ms 9 --uptime-to-ms 8': 'in order'
		'show --current-boot --uptime-to-ms -1': 'decimal milliseconds'
		'show --current-boot --uptime-to-ms +1': 'decimal milliseconds'
		'show --current-boot --uptime-to-ms 1.5': 'decimal milliseconds'
		'show --current-boot --uptime-to-ms 9223372036854775808': 'decimal milliseconds'
	} {
		refused := run(program, args.split(' '))
		if refused.exit_code != 1 || !refused.output.contains(message) || refused.output.contains('"version":') {
			return error('invalid uptime bounds emitted a report or succeeded: ${args}: ${refused.output}')
		}
	}
}

fn check_retained_boot(previous diagnosticlog.Event, boot_id string) ! {
	window := ['--boot-id', previous.boot_id, '--uptime-from-ms', '600000', '--uptime-to-ms', '600000']
	show := run(program, ['show', ...window, '--component', previous.component])
	all := run(program, ['show', '--boot-id', previous.boot_id])
	tail := run(program, ['tail', '1', ...window, '--kind', 'process_failed', '--component', previous.component])
	if show.exit_code != 0 || all.exit_code != 0 || show.output.trim_space() != diagnosticlog.json_line(previous)
		|| all.output != show.output || tail.exit_code != 0 || tail.output != show.output {
		return error('retained boot selection did not return exactly the tagged previous record: ${all.output}')
	}
	exported := run(program, ['export', ...window, '--kind', 'process_failed', '--component',
		previous.component])
	if exported.exit_code != 0 || exported.output.trim_space() != '{"version":1,"events":[{"kind":"process_failed","count":1}]}' {
		return error('incorrect count-only export for the selected boot: ${exported.output}')
	}
	missed := run(program, ['export', '--boot-id', previous.boot_id, '--uptime-from-ms', '600001'])
	if missed.exit_code != 0 || missed.output.trim_space() != '{"version":1,"events":[]}' {
		return error('retained-boot uptime bound included an earlier record: ${missed.output}')
	}
	current := run(program, ['show', '--current-boot'])
	explicit_current := run(program, ['show', '--boot-id', boot_id])
	if current.exit_code != 0 || explicit_current.exit_code != 0 || explicit_current.output != current.output {
		return error('explicit current UUID differs from --current-boot')
	}
	for args in [['show', '--boot-id', previous.boot_id.to_upper()], ['show', '--boot-id', '../boot'],
		['export', '--current-boot', '--boot-id', boot_id], ['show', '--boot-id', boot_id, '--current-boot'],
		['follow', '1', '--boot-id', boot_id]] {
		refused := run(program, args)
		if refused.exit_code != 1 || refused.output.contains('"version":') {
			return error('invalid retained boot selection was accepted')
		}
	}
}

fn check_component_export(journal diagnosticlog.Journal) ! {
	// The uptime fixture already put two private-window records at the bounds.
	// Give an equally timed record of the same kind a distinct component.
	journal.append(diagnosticlog.Event{
		...diagnosticlog.event(.service_started, 'private-window-other', 1915, 0)
		uptime_ms: 600_000
	})!
	filters := ['export', '--system', '--current-boot', '--kind', 'service_started',
		'--uptime-from-ms', '600000', '--uptime-to-ms', '600100']
	all := run(program, filters)
	selected := run(program, [...filters, '--component', 'private-window'])
	missing := run(program, [...filters, '--component', 'private-win'])
	if all.exit_code != 0 || all.output != '{"version":1,"events":[{"kind":"service_started","count":3}]}\n'
		|| selected.exit_code != 0 || selected.output != '{"version":1,"events":[{"kind":"service_started","count":2}]}\n'
		|| missing.exit_code != 0 || missing.output != '{"version":1,"events":[]}\n' {
		return error('incorrect count-only component selection: ${all.output}${selected.output}${missing.output}')
	}
	check_recent_export(program, [...filters, '--component', 'private-window', '--last', '4'],
		'{"version":1,"events":[{"kind":"service_started","count":2}]}')!
	check_recent_export(program, [...filters, '--component', 'private-window', '--last', '1'],
		'{"version":1,"events":[{"kind":"service_started","count":1}]}')!
}

fn test_guest() ! {
	boot_id := diagnosticlog.current_boot_id()!
	check_kernel_boot_id(boot_id)!
	other_boot := if boot_id == '00112233-4455-4677-8899-aabbccddeeff' {
		'fedcba98-7654-4321-a234-56789abcdef0'
	} else {
		'00112233-4455-4677-8899-aabbccddeeff'
	}
	os.symlink(program, diagnostics_boot)!
	os.mkdir_all('/run', mode: 0o755)!
	os.write_file(first_frame_stamp, other_boot + '\n')!
	os.chmod(first_frame_stamp, 0o444)!
	prepared := run(diagnostics_boot, ['--prepare-first-frame'])
	if prepared.exit_code != 0 || prepared.output != '' || os.exists(first_frame_stamp) {
		return error('boot helper did not remove the stale first-frame stamp before services: ${prepared.output}')
	}
	console := C.open(c'/dev/console', C.O_RDONLY | C.O_CLOEXEC, 0)
	if console < 0 {
		return error('cannot open console')
	}
	defer { C.close(console) }
	// Use the same console transition as the compositor's first presentation.
	if C.ioctl(console, 0x4b3a, 1) != 0 {
		return error('cannot switch the test console to graphics mode')
	}
	defer { C.ioctl(console, 0x4b3a, 0) }
	result := run(diagnostics_boot, [])
	if result.exit_code != 0 || result.output != '' {
		return error('boot helper failed: ${result.output}')
	}
	stamp := os.lstat(first_frame_stamp)!
	if stamp.uid != 0 || stamp.mode & 0o7777 != 0o444
		|| os.read_file(first_frame_stamp)! != boot_id + '\n' {
		return error('the root boot probe did not publish the current first frame')
	}
	// A live filesystem must remain ineligible even after observing graphics.
	not_installed := run(program, ['installed-ready', 'a'.repeat(64)])
	if not_installed.exit_code != 1 || !not_installed.output.contains('disk-only boot') {
		return error('live root did not refuse an installed receipt: ${not_installed.output}')
	}
	journal := diagnosticlog.system()!
	journal.append(diagnosticlog.event(.process_crash, 'private-service', 1177, 11))!
	previous := diagnosticlog.Event{
		...diagnosticlog.event(.process_failed, 'private-previous', 1931, 7)
		boot_id: other_boot
		uptime_ms: 600_000
	}
	legacy := diagnosticlog.Event{ ...diagnosticlog.event(.desktop_timeout, 'private-legacy', 0, 45), uptime_ms: 600_100 }
	previous_path := '/var/log/vinix-diagnostics/events.previous.jsonl'
	os.write_file(previous_path, '${diagnosticlog.json_line(previous)}\n${diagnosticlog.json_line(legacy)}\n')!
	os.chmod(previous_path, 0o600)!
	show := run(program, ['show'])
	if show.exit_code != 0 || !show.output.contains('boot_started') || !show.output.contains('desktop_ready')
		|| !show.output.contains('private-service') || !show.output.contains('private-legacy')
		|| !show.output.contains('private-previous') {
		return error('missing private boot and crash records: ${show.output}')
	}
	expected_boots := '{"version":1,"boots":[{"boot_id":"${other_boot}","records":1},{"boot_id":"${boot_id}","records":3}],"untagged_records":1}'
	for args in [['boots'], ['boots', '--system']] {
		inventory := run(program, args)
		if inventory.exit_code != 0 || inventory.output.trim_space() != expected_boots {
			return error('boot inventory did not group the two retained files: ${inventory.output}')
		}
	}
	check_admin_boots(expected_boots)!
	for args, expected in {
		'--kind process_failed': '{"version":1,"boots":[{"boot_id":"${other_boot}","records":1}],"untagged_records":0}'
		'--component private-legacy': '{"version":1,"boots":[],"untagged_records":1}'
		'--kind process_crash --component private-service': '{"version":1,"boots":[{"boot_id":"${boot_id}","records":1}],"untagged_records":0}'
		'--kind process_crash --component private-previous': '{"version":1,"boots":[],"untagged_records":0}'
	} {
		inventory := run(program, ['boots', ...args.split(' ')])
		if inventory.exit_code != 0 || inventory.output.trim_space() != expected {
			return error('boot inventory did not apply ${args}: ${inventory.output}')
		}
	}
	lines := show.output.split_into_lines()
	tail := run(program, ['tail', '4', '--system'])
	if lines.len < 4 || tail.exit_code != 0 || tail.output.split_into_lines() != lines[lines.len - 4..] {
		return error('tail did not preserve journal order across both retained files: ${tail.output}')
	}
	check_admin_tail('4', tail.output)!
	recent_counts := '{"version":1,"events":[{"kind":"boot_started","count":1},{"kind":"desktop_ready","count":1},{"kind":"desktop_timeout","count":1},{"kind":"process_crash","count":1}]}'
	check_recent_export(program, ['export', '--last', '4', '--system'], recent_counts)!
	check_recent_export(admin_program, ['diagnostics', 'export-last', '4'], recent_counts)!
	help := run(admin_program, ['help', 'diagnostics'])
	help_lines := help.output.split_into_lines()
	if help.exit_code != 0 || '  diagnostics tail N' !in help_lines || '  diagnostics boots' !in help_lines
		|| '  diagnostics export-last N' !in help_lines {
		return error('administrative help did not list the bounded journal commands: ${help.output}')
	}
	filtered := run(program, ['show', '--current-boot', '--system'])
	if filtered.exit_code != 0 || filtered.output.split_into_lines().len != 3
		|| filtered.output.count('"boot_id":"${boot_id}"') != 3 {
		return error('current boot filter included historical records or lost a local event')
	}
	exported := run(program, ['export', '--system', '--current-boot'])
	if exported.exit_code != 0 || !exported.output.contains('process_crash') || exported.output.contains('private-service')
		|| exported.output.contains('1177') || exported.output.contains('time_unix') || exported.output.contains('boot_id')
		|| exported.output.contains('process_failed') || exported.output.contains('desktop_timeout') {
		return error('incorrect aggregate export: ${exported.output}')
	}
	kinds := run(program, ['kinds'])
	if kinds.exit_code != 0 || 'service_restart_exhausted' !in kinds.output.split_into_lines()
		|| kinds.output.contains('private-service') {
		return error('diagnostics kinds did not list the declared schema')
	}
	older := run(program, ['show', '--kind', 'process_failed', '--component', 'private-previous'])
	current := run(program, ['show', '--kind', 'process_failed', '--component', 'private-previous', '--current-boot'])
	if older.exit_code != 0 || !older.output.contains(other_boot) || older.output.split_into_lines().len != 1
		|| current.exit_code != 0 || current.output != '' {
		return error('kind and component filters did not compose with boot scope')
	}
	only_crash := run(program, ['export', '--kind', 'process_crash', '--current-boot'])
	if only_crash.exit_code != 0 || only_crash.output.trim_space() != '{"version":1,"events":[{"kind":"process_crash","count":1}]}' {
		return error('event filter did not produce the expected redacted export: ${only_crash.output}')
	}
	for args in [['show', '--kind'], ['export', '--component', 'private/service'],
		['export', '--component', 'private-service', '--component', 'desktop'],
		['show', '--kind', '999'], ['show', '--kind', 'process_crash', '--kind', 'desktop_ready'],
		['show', '--component', '../x'], ['show', '--component', ''], ['kinds', 'extra']] {
		refused := run(program, args)
		if refused.exit_code != 1 || refused.output.contains('"kind":') {
			return error('invalid diagnostic filter emitted a record or succeeded')
		}
	}
	check_uptime_window(journal, boot_id)!
	check_retained_boot(previous, boot_id)!
	check_component_export(journal)!
	check_live_follow(journal, boot_id, 'private-system-live', program,
		['follow', '2', '--current-boot', '--kind', 'service_started', '--component', 'private-system-live',
			'--include-retained'])!
	for value in ['0', '31', '999999999999999999999', '1.5', '-2'] {
		invalid := run(program, ['follow', value])
		if invalid.exit_code != 1 || !invalid.output.contains('duration must be 1 to 30 seconds') {
			return error('invalid follow duration was accepted: ${value}')
		}
	}
	os.chown(private_home, 1000, 1000)!
	child := C.fork()
	if child == 0 {
		C._exit(if ordinary(boot_id, other_boot) { 0 } else { 1 })
	}
	mut status := 0
	if child < 0 || C.waitpid(child, &status, 0) != child || status != 0 {
		return error('ordinary-user diagnostics scope failed')
	}
	report('HWTEST DIAGNOSTICS FOLLOW PASS system-and-session live JSON with boot filter and root-only system scope')
	report('HWTEST DIAGNOSTICS REPLAY PASS retained system event preceded live event, ordinary system access denied')
	report('HWTEST DIAGNOSTICS FILTER PASS exact kind and component selection, unchanged export and permissions')
	report('HWTEST DIAGNOSTICS COMPONENT EXPORT PASS exact active and retained selection, redacted counts and caller scope')
	report('HWTEST DIAGNOSTICS RECENT EXPORT PASS retained limit, redacted counts, filters and caller scope')
	report('HWTEST DIAGNOSTICS UPTIME PASS inclusive endpoints, single boot, aggregate export and permissions')
	report('HWTEST DIAGNOSTICS RETAINED BOOT PASS exact UUID selection, uptime bounds, aggregate export and permissions')
	report('HWTEST DIAGNOSTICS BOOT INVENTORY PASS retained and untagged counts with caller scope')
	report('HWTEST DIAGNOSTICS FILTERED BOOTS PASS exact counts, combined filters, help, root and UID 1000 admin alias')
	report('HWTEST DIAGNOSTICS TAIL PASS retained and active records, filters and caller permissions')
	report('HWTEST DIAGNOSTICS ADMIN TAIL PASS default root and session scope, help and count validation')
	if os.exists(app_fixture) {
		report('HWTEST APP DIAGNOSTICS PASS')
	}
}

fn main() {
	scenario := os.read_file('/etc/hwtest-scenario') or { 'diagnostics' }
	name := scenario.trim_space()
	report('HWTEST START ${name}')
	test_scenario(name) or {
		report('HWTEST FAIL ${name}: ${err.msg()}')
		C.reboot(0x4321fedc)
		return
	}
	report('HWTEST PASS ${name}')
	C.reboot(0x4321fedc)
}

fn test_scenario(name string) ! {
	match name {
		'diagnostics' { test_guest()! }
		'process-diagnostics' { test_process_guest()! }
		'syscall-policy-crash' { test_syscall_policy_crash()! }
		else { return error('unknown diagnostics scenario') }
	}
}
