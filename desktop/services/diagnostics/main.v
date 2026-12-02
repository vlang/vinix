// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.diagnosticlog
import json2
import os
import time

#include <fcntl.h>
#include <sys/ioctl.h>
#include <unistd.h>

fn C.ioctl(int, u64, ...voidptr) int

const help = 'Usage\n  vinix-diagnostics show [--system|--session]\n  vinix-diagnostics export [--system|--session]\n  vinix-diagnostics inspect PID [--thread TID]\n  vinix-diagnostics observe PID [--thread TID] SECONDS\n  vinix-diagnostics stack PID [--thread TID]\n  vinix-diagnostics failures\n  vinix-diagnostics crashes\n\nshow prints private JSON Lines records. export prints aggregate event counts.\nRoot reads the system journal by default. Other users read their session journal.\ninspect prints a read-only snapshot of an accessible task.\nobserve samples the same task once a second for 1 to 30 seconds.\nstack prints a bounded private sample of user instruction addresses.\nfailures lists accessible recent signal deaths and nonzero exits.\ncrashes prints accessible recent synchronous user crash stacks.'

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

fn run(args []string) ! {
	if args.len == 0 && os.file_name(os.args[0]) == 'vinix-diagnostics-boot' {
		watch_boot()!
		return
	}
	if args.len == 0 || args == ['--help'] || args == ['help'] {
		println(help)
		return
	}
	if args[0] == 'inspect' {
		println(json2.encode(inspect(args[1..])!))
		return
	}
	if args[0] == 'observe' {
		observation := observe(args[1..])!
		defer { unsafe { observation.samples.free() } }
		line := json2.encode(observation)
		defer { unsafe { line.free() } }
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
	if args[0] == 'crashes' {
		if args.len != 1 { return error('usage: vinix-diagnostics crashes') }
		line := crash_report()!
		defer { release_task_bytes(line.str, uint(line.len)) }
		println(line)
		return
	}
	if args.len > 2 || args[0] !in ['show', 'export'] || (args.len == 2 && args[1] !in [
		'--system',
		'--session',
	]) {
		return error('unknown diagnostics command. Run vinix-diagnostics --help.')
	}
	journal := if (args.len == 2 && args[1] == '--system') || (args.len == 1 && C.getuid() == 0) {
		diagnosticlog.system()!
	} else {
		diagnosticlog.session(os.home_dir())!
	}
	if args[0] == 'export' {
		println(json2.encode(journal.summary()!))
	} else {
		journal.scan(show_event)!
	}
}

fn main() {
	run(os.args[1..]) or {
		eprintln('vinix-diagnostics: ${err.msg()}')
		exit(1)
	}
}
