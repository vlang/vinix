// SPDX-License-Identifier: GPL-2.0-only
// Exercise the actual importer against authenticated input and contamination.
module main

import hosttest
import os

fn invoke(tool string, operation string, linux string, archive string, directory string, log string) !int {
	return hosttest.capture([tool, operation, linux, archive, directory], log, 120, os.environ())!.code
}

fn run() ! {
	if os.args.len != 5 {
		return error('Usage: e1000e_source_check.v IMPORTER LINUX_SOURCE ARCHIVE NEW_STATE')
	}
	tool := hosttest.resolve_path(os.args[1])!
	linux := hosttest.resolve_path(os.args[2])!
	archive := hosttest.resolve_path(os.args[3])!
	state := hosttest.work_dir(os.args[4], 'vinix-e1000e-import-test-')!
	source := os.join_path(state, 'source')
	if invoke(tool, 'prepare', linux, archive, source, state + '/prepare.log')! != 0
		|| invoke(tool, 'verify', linux, archive, source, state + '/verify.log')! != 0 {
		return error('Authentic driver preparation/verification failed')
	}
	unit := os.join_path(source, 'drivers/net/ethernet/intel/e1000e/netdev.c')
	original := os.read_file(unit)!
	mutation := original + '\n'
	os.write_file(unit, mutation)!
	modified := invoke(tool, 'verify', linux, archive, source, state + '/modified.log')!
	overwrite := invoke(tool, 'prepare', linux, archive, source, state + '/overwrite.log')!
	preserved := os.read_file(unit)! == mutation
	os.write_file(unit, original)!
	if modified == 0 || overwrite == 0 || !preserved {
		return error('Importer accepted or silently replaced a modified driver')
	}
	extra := os.join_path(source, 'include/unexpected.h')
	os.write_file(extra, '/* unexpected compiler input */\n')!
	contaminated := invoke(tool, 'verify', linux, archive, source, state + '/extra.log')!
	os.rm(extra)!
	if contaminated == 0 { return error('Verifier accepted an extra compiler input') }
	manifest := os.join_path(source, '.vinix-e1000e.json')
	original_manifest := os.read_file(manifest)!
	target := os.join_path(state, 'unexpected-manifest-write.json')
	os.rm(manifest)!
	os.symlink(target, manifest)!
	linked := invoke(tool, 'prepare', linux, archive, source, state + '/manifest-link.log')!
	link_preserved := os.is_link(manifest)
	wrote_target := os.exists(target)
	os.rm(manifest)!
	os.write_file(manifest, original_manifest)!
	if linked == 0 || !link_preserved || wrote_target {
		return error('Importer followed or replaced a dangling manifest symlink')
	}
	if invoke(tool, 'verify', linux, archive, source, state + '/restored.log')! != 0 {
		return error('Restored authentic driver did not verify')
	}
	println('e1000e importer: authentic source, mutation rejection, overwrite refusal, extra-header rejection and dangling-manifest rejection passed')
}

fn main() {
	run() or { eprintln(err.msg()); exit(1) }
}
