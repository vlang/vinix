// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import os
import serialcore as _
import tests.development.installedproof

#include <grp.h>
#include <sys/reboot.h>
#include <sys/wait.h>

fn C.fork() int
fn C.setgroups(uint, voidptr) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.waitpid(int, &int, int) int
fn C._exit(int)
fn C.sync()
fn C.reboot(int) int

const prefix = 'VINIX INSTALLED DEVELOPMENT:'
const fixture = '/usr/share/vinix-installed-development'
const home = '/home/developer'
const package_recipe = fixture + '/' + installedproof.recipe

struct Workload {
	plan string
	output string
	kernel bool
}

fn installed_workload() Workload {
	if os.exists(fixture + '/kernel-plan.json') {
		return Workload{fixture + '/kernel-plan.json', home + '/kernel-build', true}
	}
	return Workload{fixture + '/plan.json', home + '/lscpu-build', false}
}

fn require(condition bool, message string) ! {
	if !condition {
		return error(message)
	}
}

fn own_path(path string, device u64, uid u32, gid u32) ! {
	info := os.lstat(path)!
	require(info.dev == device && info.uid == uid && info.gid == gid, 'wrong device or ownership: ' +
		path)!
}

fn artifact_hash(output string, name string, device u64) !string {
	path := output + '/' + name
	own_path(path, device, 1000, 1000)!
	return sha256.hexhash(os.read_file(path)!)
}

fn package_evidence(output string, device u64, architecture string, digest string) !string {
	mut evidence := ''
	mut hashes := map[string]string{}
	for name in installedproof.package_files(architecture, digest) {
		hashes[name] = artifact_hash(output, name, device)!
		evidence += hashes[name] + '  ' + name + '\n'
	}
	manifest := installedproof.manifest(architecture)
	object := installedproof.object(digest)
	require(hashes['work/' + installedproof.payload] == digest
		&& hashes['work/repository/' + object] == digest, 'package payload differs from the built lscpu')!
	installedproof.verify_archive(['/bin/busybox', 'tar'], output + '/work/' + installedproof.archive,
		{
			manifest: hashes['work/repository/' + manifest]
			object:   digest
		})!
	println('${prefix} PACKAGE ${hashes['work/' + installedproof.archive]}')
	return evidence
}

fn check_output(workload Workload, device u64) !string {
	output := workload.output
	mut evidence := ''
	if workload.kernel {
		for name in ['receipt.json', 'work/kernel/bin/vinix', 'kernel.log'] {
			hash := artifact_hash(output, name, device)!
			evidence += hash + '  ' + name + '\n'
			if name == 'work/kernel/bin/vinix' { println('${prefix} KERNEL ${hash}') }
		}
		return evidence
	}
	mut digest := ''
	for name in ['receipt.json', 'work/lscpu', 'test.log', 'compile.log', 'run.log'] {
		hash := artifact_hash(output, name, device)!
		evidence += hash + '  ' + name + '\n'
		if name == 'work/lscpu' { digest = hash }
	}
	tests := os.read_file(output + '/test.log')!
	require(tests.contains('4 passed, 4 total'), 'lscpu parser tests did not report all four passes')!
	probe := os.exec_opt([output + '/work/lscpu'])!
	architecture := $if amd64 { 'x86_64' } $else { 'aarch64' }
	require(probe.exit_code == 0 && probe.output.contains('Architecture:     ${architecture}\n')
		&& probe.output.contains('CPU Count:        2\n')
		&& probe.output == os.read_file(output + '/run.log')!, 'lscpu output differs from the build run: ' +
		probe.output)!
	println(probe.output.trim_space())
	if os.exists(package_recipe) { evidence += package_evidence(output, device, architecture, digest)! }
	return evidence
}

fn developer(workload Workload, device u64, verify bool) ! {
	require(C.setgroups(0, unsafe { nil }) == 0 && C.setgid(1000) == 0 && C.setuid(1000) == 0
		&& os.getuid() == 1000 && os.geteuid() == 1000 && os.getgid() == 1000 && os.getegid() == 1000,
		'cannot enter UID/GID 1000')!
	println('${prefix} uid=${os.getuid()} gid=${os.getgid()} root-device=${device}')
	own_path(home, device, 1000, 1000)!
	output := workload.output
	receipt := output + '/persisted.sha256'
	if !verify {
		os.setenv('PATH', '/usr/bin:/bin', true)
		os.setenv('HOME', home, true)
		os.setenv('TMPDIR', home, true)
		result := os.exec(['/usr/bin/vinix-build', 'build', workload.plan, output])
		println(result.output.trim_space())
		if result.exit_code != 0 {
			for name in ['kernel', 'test', 'compile', 'run', 'prepare-payload', 'copy-payload', 'pack-package',
				'archive-package'] {
				log := os.read_file(output + '/' + name + '.log') or { continue }
				println(log[if log.len > 32768 { log.len - 32768 } else { 0 }..].trim_space())
			}
			return error('vinix-build returned ${result.exit_code}')
		}
		os.write_file(receipt, check_output(workload, device)!)!
	} else {
		own_path(receipt, device, 1000, 1000)!
		require(os.read_file(receipt)! == check_output(workload, device)!, 'persisted build evidence changed')!
	}
}

fn run() !string {
	require(os.uname().sysname == 'Vinix', 'expected a Vinix guest')!
	mounts := os.read_file('/proc/mounts')!
	roots := mounts.split_into_lines().filter(it.starts_with('/dev/root / ext2 '))
	if roots.len == 0 {
		return 'REFUSED LIVE ROOT'
	}
	require(roots.len == 1, 'ambiguous installed root mount')!
	println('${prefix} MOUNT ${roots[0]}')
	device := (os.stat('/')!).dev
	workload := installed_workload()
	mut inputs := ['/sbin/init', '/usr/bin/gcc', '/usr/lib/vlang/v', '/usr/bin/vinix-build',
		workload.plan, if workload.kernel { '/source/SOURCE_REVISION' } else { fixture + '/lscpu/main.v' }]
	if os.exists(package_recipe) { inputs << [package_recipe, installedproof.package_cli] }
	for path in inputs {
		own_path(path, device, 0, 0)!
		require((os.lstat(path)!).mode & 0o022 == 0, 'writable installed input: ' + path)!
	}
	if !os.exists(home) {
		os.mkdir_all('/home')!
		os.mkdir(home, mode: 0o700)!
		os.chown(home, 1000, 1000)!
		return 'INSTALLED ROOT'
	}
	verify := os.exists(workload.output)
	pid := C.fork()
	require(pid >= 0, 'cannot start the ordinary developer')!
	if pid == 0 {
		developer(workload, device, verify) or {
			eprintln('${prefix} FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	mut status := 0
	require(C.waitpid(pid, &status, 0) == pid && status == 0, 'ordinary developer exited with status ${status}')!
	return if verify { 'PASS' } else { 'BUILT' }
}

fn main() {
	message := run() or {
		eprintln('${prefix} FAIL ${err}')
		return
	}
	C.sync()
	println('${prefix} ${message}')
	if C.reboot(C.RB_POWER_OFF) != 0 {
		eprintln('${prefix} FAIL power off')
	}
}
