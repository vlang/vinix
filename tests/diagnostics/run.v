// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn main() {
	mut binaries := []hwhost.RootBinary{}
	mut files := []hwhost.RootFile{}
	mut required := ['HWTEST START diagnostics', 'HWTEST DIAGNOSTICS FOLLOW PASS', 'HWTEST DIAGNOSTICS FILTER PASS',
		'HWTEST DIAGNOSTICS REPLAY PASS', 'HWTEST DIAGNOSTICS UPTIME PASS',
		'HWTEST DIAGNOSTICS RETAINED BOOT PASS', 'HWTEST DIAGNOSTICS BOOT INVENTORY PASS', 'HWTEST DIAGNOSTICS TAIL PASS',
		'HWTEST DIAGNOSTICS FILTERED BOOTS PASS', 'HWTEST DIAGNOSTICS ADMIN TAIL PASS',
		'HWTEST DIAGNOSTICS COMPONENT EXPORT PASS', 'HWTEST DIAGNOSTICS RECENT EXPORT PASS',
		'HWTEST PASS diagnostics']
	if fixture := os.getenv_opt('VINIX_APP_DIAGNOSTICS_BINARY') {
		binaries << hwhost.RootBinary{source: fixture, path: 'usr/bin/vinix-app-diagnostics-fixture'}
		files << hwhost.RootFile{path: 'etc/passwd', text: 'root:x:0:0:root:/root:/bin/sh\nordinary:x:1000:1000:Ordinary:/home/ordinary:/bin/sh\n'}
		required.insert(1, 'HWTEST APP DIAGNOSTICS PASS')
	}
	suite := hwhost.Suite{
		name:         'diagnostics'
		guest:        'tests/diagnostics/guest'
		module_paths: ['.', 'tools/accounts']
		programs:     [hwhost.Program{
			source: 'desktop/services/diagnostics'
			path:   'usr/bin/vinix-diagnostics'
			flags:  ['-manualfree']
		}, hwhost.Program{
			source: 'tools/accounts/admin.v'
			path:   'usr/bin/vinix-admin'
		}]
		binaries:     binaries
		files:        files
		directories:  ['var/log', 'usr/libexec', 'home/ordinary:0700', 'tmp:1777']
		scenarios:    [hwhost.Scenario{
			name:     'diagnostics'
			about:    'system boot records, private session diagnostics, and redacted export'
			arches:   ['aarch64', 'x86_64']
			required: required
			ending:   .poweroff
			timeout:  if binaries.len == 0 { 35 } else { 90 }
		}, hwhost.Scenario{
			name:     'process-diagnostics'
			about:    'UID-scoped task snapshots, stacks and aggregate process failure and crash reports'
			arches:   ['aarch64', 'x86_64']
			required: ['HWTEST START process-diagnostics', 'HWTEST EXIT EXPORT PASS', 'HWTEST OBSERVE STACK PASS',
				'HWTEST CRASH STACK PASS', 'HWTEST CRASH EXPORT PASS', 'HWTEST PASS process-diagnostics']
			ending:   .poweroff
			timeout:  60
		}, hwhost.Scenario{
			name:     'syscall-policy-crash'
			about:    'retained syscall-site stack for a seccomp process kill, limited to the eligible account'
			arches:   ['aarch64', 'x86_64']
			required: ['HWTEST START syscall-policy-crash', 'HWTEST SYSCALL POLICY CRASH PASS',
				'HWTEST SYSCALL POLICY CRASH EXPORT PASS', 'HWTEST PASS syscall-policy-crash']
			ending:   .poweroff
			timeout:  30
		}]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
