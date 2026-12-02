// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import json2
import os
import time
import tools.accounts.trialboot

#include <fcntl.h>
#include <sys/ioctl.h>
#include <unistd.h>

fn C.ioctl(int, u64, ...voidptr) int

const scope_options = '[--system|--session]'
const journal_options = '${scope_options} [--current-boot] [--kind KIND]'
const retained_options = '${scope_options} [--current-boot|--boot-id UUID] [--kind KIND]'
const component_option = ' [--component NAME]'
const follow_replay_option = ' [--include-retained]'
const uptime_options = ' [--uptime-from-ms MS] [--uptime-to-ms MS]'
const export_last_option = ' [--last N]'
const uptime_error = 'diagnostics uptime bounds must be decimal milliseconds from 0 to 9223372036854775807'
const boots_options = '${scope_options} [--kind KIND]'
const boots_usage = 'boots ${boots_options}${component_option}'
const help = 'Usage\n  vinix-diagnostics show ${retained_options}${component_option}${uptime_options}\n  vinix-diagnostics tail N ${retained_options}${component_option}${uptime_options}\n  vinix-diagnostics ${boots_usage}\n  vinix-diagnostics export ${retained_options}${component_option}${uptime_options}${export_last_option}\n  vinix-diagnostics follow SECONDS ${journal_options}${component_option}${follow_replay_option}\n  vinix-diagnostics kinds\n  vinix-diagnostics inspect PID [--thread TID]\n  vinix-diagnostics observe PID [--thread TID] SECONDS [--stack]\n  vinix-diagnostics stack PID [--thread TID]\n  vinix-diagnostics failures\n  vinix-diagnostics ${failure_export_usage}\n  vinix-diagnostics crashes\n  vinix-diagnostics ${crash_export_usage}\n  vinix-diagnostics installed-ready CHALLENGE\n\nshow prints private JSON Lines records. export prints aggregate event counts.\nexport --last N counts only the last 1 to ${diagnosticlog.max_tail_records} matching retained records.\ntail prints the last 1 to ${diagnosticlog.max_tail_records} matching retained records in journal order.\nboots lists the identifiers and record counts in the retained journal.\nfollow streams new private records for 1 to 30 seconds. --include-retained replays the existing snapshot first.\nRoot reads the system journal by default. Other users read their session journal.\n--current-boot limits journal commands to records from this boot.\n--boot-id UUID selects one retained boot for show, tail or export.\nJournal uptime bounds are inclusive milliseconds and require --current-boot or --boot-id.\nkinds lists names accepted by --kind.\n--component selects records with an exact component identifier.\ninspect prints a read-only snapshot of an accessible task.\nobserve samples the same task once a second for 1 to 30 seconds. --stack adds its user stack to each sample.\nstack prints a bounded private sample of user instruction addresses.\nfailures lists accessible recent signal deaths and nonzero exits.\nexport-failures prints shareable counts for the caller from the current boot. Uptime bounds are inclusive.\ncrashes prints accessible recent synchronous user crash stacks.\nexport-crashes counts the caller\'s retained crash samples by signal from the current boot. Uptime bounds are inclusive.\ninstalled-ready prints the installed boot receipt after the current desktop first frame.'

// The desktop switches the console to KD_GRAPHICS on its first frame. The
// existing ARM watchdog still sends its deeper thread dump to the console.
fn graphics_mode() ?bool {
	fd := C.open(c'/dev/console', C.O_RDONLY | C.O_NONBLOCK | C.O_NOCTTY | C.O_CLOEXEC, 0)
	if fd < 0 {
		return none
	}
	defer { C.close(fd) }
	mut mode := 0
	if C.ioctl(fd, u64(0x4b3b), &mode) != 0 {
		return none
	}
	return mode == 1
}

fn watch_boot() ! {
	journal := diagnosticlog.system()!
	trialboot.prepare_first_frame() or { eprintln('vinix-diagnostics: ${err.msg()}') }
	journal.report(diagnosticlog.event(.boot_started, 'init', 0, 0))
	started := time.sys_mono_now()
	mut deadline := 45
	mut observable := false
	for {
		elapsed := int((time.sys_mono_now() - started) / time.second)
		if graphics := graphics_mode() {
			observable = true
			if graphics {
				journal.report(diagnosticlog.event(.desktop_ready, 'desktop', 0, elapsed))
				trialboot.publish_first_frame() or { eprintln('vinix-diagnostics: ${err.msg()}') }
				return
			}
		}
		if elapsed >= deadline {
			kind := if observable {
				diagnosticlog.Kind.desktop_timeout
			} else {
				diagnosticlog.Kind.desktop_probe_unavailable
			}
			journal.report(diagnosticlog.event(kind, 'desktop', 0, elapsed))
			if deadline == 90 {
				return
			}
			deadline = 90
		}
		time.sleep(time.second)
	}
}

fn show_event(event diagnosticlog.Event) {
	line := diagnosticlog.json_line(event)
	defer { unsafe { line.free() } }
	println(line)
}

fn show_followed_event(event diagnosticlog.Event) {
	show_event(event)
	flush_stdout()
}

fn uptime_bound(value string) ?i64 {
	if value.len == 0 || value.len > 19 { return none }
	mut parsed := u64(0)
	for byte in value {
		if byte < `0` || byte > `9` { return none }
		parsed = parsed * 10 + u64(byte - `0`)
	}
	if parsed > u64(max_i64) { return none }
	return i64(parsed)
}

struct UptimeWindow {
	from_ms i64
	to_ms   i64 = max_i64
}

fn export_uptime(args []string, usage string) !UptimeWindow {
	mut from_ms := ?i64(none)
	mut to_ms := ?i64(none)
	for at := 0; at < args.len; at += 2 {
		if at + 1 == args.len {
			return error('usage: vinix-diagnostics ${usage}')
		}
		if args[at] == '--uptime-from-ms' && from_ms == none {
			from_ms = uptime_bound(args[at + 1]) or { return error(uptime_error) }
		} else if args[at] == '--uptime-to-ms' && to_ms == none {
			to_ms = uptime_bound(args[at + 1]) or { return error(uptime_error) }
		} else {
			return error('usage: vinix-diagnostics ${usage}')
		}
	}
	window := UptimeWindow{from_ms or { 0 }, to_ms or { max_i64 }}
	if window.from_ms > window.to_ms {
		return error('diagnostics uptime lower bound exceeds upper bound')
	}
	return window
}

fn (window UptimeWindow) includes(at_ns u64) bool {
	uptime_ms := i64(at_ns / 1_000_000)
	return uptime_ms >= window.from_ms && uptime_ms <= window.to_ms
}

fn journal_in_scope(scope string) !diagnosticlog.Journal {
	return if scope == '--system' || (scope == '' && C.getuid() == 0) {
		diagnosticlog.system()!
	} else {
		diagnosticlog.session(os.home_dir())!
	}
}

fn print_boot_inventory(journal diagnosticlog.Journal, options diagnosticlog.ScanOptions) ! {
	inventory := journal.boot_inventory(options)!
	defer { inventory.release() }
	line := json2.encode(inventory)
	defer { unsafe { line.free() } }
	println(line)
}

fn retained_record_limit(value string) ?int {
	count := decimal(value)?
	if count < 1 || count > diagnosticlog.max_tail_records { return none }
	return count
}

fn view_journal(args []string) ! {
	command := args[0]
	if command !in ['show', 'tail', 'export', 'follow', 'boots'] {
		return error('unknown diagnostics command. Run vinix-diagnostics --help.')
	}
	syntax := match command {
		'tail' { 'tail N' }
		'follow' { 'follow SECONDS' }
		else { command }
	}
	supports_boot_selection := command in ['show', 'tail', 'export']
	base_options := match command {
		'boots' { boots_options }
		'follow' { journal_options }
		else { retained_options }
	}
	extra_options := match command {
		'boots' { '' }
		'follow' { follow_replay_option }
		'export' { uptime_options + export_last_option }
		else { uptime_options }
	}
	usage := 'usage: vinix-diagnostics ${syntax} ${base_options}${component_option}${extra_options}'
	mut limit := 0
	mut option_start := 1
	if command in ['follow', 'tail'] {
		if args.len < 2 {
			return error(usage)
		}
		limit = if command == 'tail' {
			retained_record_limit(args[1]) or {
				return error('diagnostics tail count must be 1 to ${diagnosticlog.max_tail_records}')
			}
		} else {
			decimal(args[1]) or { return error('diagnostics follow duration must be 1 to 30 seconds') }
		}
		option_start++
	}
	mut scope := ''
	mut current := false
	mut include_retained := false
	mut selected_boot := ''
	mut kind := ?diagnosticlog.Kind(none)
	mut component := ''
	mut from_ms := ?i64(none)
	mut to_ms := ?i64(none)
	for at := option_start; at < args.len; at++ {
		option := args[at]
		if command != 'boots' && option == '--current-boot' && !current && selected_boot == '' {
			current = true
		} else if command == 'follow' && option == '--include-retained' && !include_retained {
			include_retained = true
		} else if command == 'export' && option == '--last' && limit == 0 && at + 1 < args.len {
			at++
			limit = retained_record_limit(args[at]) or {
				return error('diagnostics export --last count must be 1 to ${diagnosticlog.max_tail_records}')
			}
		} else if supports_boot_selection && option == '--boot-id' && !current && selected_boot == '' && at + 1 < args.len {
			at++
			if !diagnosticlog.valid_boot_id(args[at]) {
				return error('diagnostics --boot-id requires a canonical lowercase boot UUID')
			}
			selected_boot = args[at]
		} else if option in ['--system', '--session'] && scope == '' {
			scope = option
		} else if option == '--kind' && kind == none && at + 1 < args.len {
			at++
			kind = diagnosticlog.kind_named(args[at]) or {
				return error('unknown diagnostics event kind. Run vinix-diagnostics kinds.')
			}
		} else if option == '--component' && component == '' && at + 1 < args.len {
			at++
			component = args[at]
			if !diagnosticlog.valid_component_name(component) {
				return error('invalid diagnostics component filter')
			}
		} else if supports_boot_selection && option == '--uptime-from-ms' && from_ms == none && at + 1 < args.len {
			at++
			from_ms = uptime_bound(args[at]) or { return error(uptime_error) }
		} else if supports_boot_selection && option == '--uptime-to-ms' && to_ms == none && at + 1 < args.len {
			at++
			to_ms = uptime_bound(args[at]) or { return error(uptime_error) }
		} else {
			return error(usage)
		}
	}
	if !current && selected_boot == '' && (from_ms != none || to_ms != none) {
		return error('diagnostics uptime bounds require --current-boot or --boot-id')
	}
	journal := journal_in_scope(scope)!
	boot_id := if current { diagnosticlog.current_boot_id()! } else { selected_boot }
	defer { if current { unsafe { boot_id.free() } } }
	options := diagnosticlog.ScanOptions{
		boot_id: boot_id
		kind: kind
		component: component
		uptime_from_ms: from_ms
		uptime_to_ms: to_ms
	}
	if command == 'follow' {
		if include_retained {
			journal.follow_retained(limit, show_followed_event, options)!
		} else {
			journal.follow(limit, show_followed_event, options)!
		}
	} else if command == 'tail' {
		journal.tail(limit, show_event, options)!
	} else if command == 'boots' {
		print_boot_inventory(journal, options)!
	} else if command == 'export' {
		summary := if limit == 0 { journal.summary(options)! } else { journal.summary_recent(limit, options)! }
		defer { unsafe { summary.events.free() } }
		line := json2.encode(summary)
		defer { unsafe { line.free() } }
		println(line)
	} else {
		journal.scan(show_event, options)!
	}
}

fn run(args []string) ! {
	if os.file_name(os.args[0]) == 'vinix-diagnostics-boot' {
		if args.len == 0 {
			watch_boot()!
			return
		}
		if args == ['--prepare-first-frame'] {
			trialboot.prepare_first_frame()!
			return
		}
	}
	if args.len == 0 || args == ['--help'] || args == ['help'] {
		println(help)
		return
	}
	if args[0] == 'kinds' {
		if args.len != 1 { return error('usage: vinix-diagnostics kinds') }
		$for kind in diagnosticlog.Kind.values {
			println(kind.name)
		}
		return
	}
	if args[0] == 'inspect' {
		println(json2.encode(inspect(args[1..])!))
		return
	}
	if args[0] == 'observe' {
		observation := observe(args[1..])!
		defer { observation.release() }
		line := json2.encode(observation)
		defer { release_task_bytes(line.str, uint(line.len)) }
		println(line)
		return
	}
	if args[0] == 'stack' {
		line := stack_report(args[1..])!
		defer { release_task_bytes(line.str, uint(line.len)) }
		println(line)
		return
	}
	if args[0] == 'failures' {
		if args.len != 1 { return error('usage: vinix-diagnostics failures') }
		println(json2.encode(recent_failures()!))
		return
	}
	if args[0] == 'export-failures' {
		summary := summarize_failures(args[1..])!
		defer { unsafe { summary.signal_deaths.free() } }
		line := json2.encode(summary)
		defer { unsafe { line.free() } }
		println(line)
		return
	}
	if args[0] == 'crashes' {
		if args.len != 1 { return error('usage: vinix-diagnostics crashes') }
		line := crash_report()!
		defer { release_task_bytes(line.str, uint(line.len)) }
		println(line)
		return
	}
	if args[0] == 'export-crashes' {
		summary := summarize_crashes(args[1..])!
		defer { unsafe { summary.signals.free() } }
		line := json2.encode(summary)
		defer { unsafe { line.free() } }
		println(line)
		return
	}
	if args[0] == 'installed-ready' {
		if args.len != 2 { return error('usage: vinix-diagnostics installed-ready CHALLENGE') }
		println(trialboot.collect_published_installed_ready(args[1])!.encode())
		return
	}
	view_journal(args)!
}

fn main() {
	run(os.args[1..]) or {
		eprintln('vinix-diagnostics: ${err.msg()}')
		if os.args.len == 3 && os.args[1] == 'installed-ready' && err.code() == trialboot.first_frame_pending_exit {
			exit(trialboot.first_frame_pending_exit)
		}
		exit(1)
	}
}
