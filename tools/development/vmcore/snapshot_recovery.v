// SPDX-License-Identifier: GPL-2.0-or-later
module vmcore

import devcore
import json2
import os

struct SnapshotPending {
	schema   int = 1
	action   string
	snapshot Snapshot
}

// Flush the record and its directory before the next transaction phase.
fn write_snapshot_record(path string, text string, sync SnapshotSync) ! {
	os.write_file(path + '.new', text)!
	os.chmod(path + '.new', 0o600)!
	sync(path + '.new', .file)!
	os.rename(path + '.new', path)!
	sync(os.dir(path), .directory)!
}

fn write_snapshot_pending(state string, pending SnapshotPending, sync SnapshotSync) ! {
	write_snapshot_record(state + '/snapshot.pending.json', json2.encode(pending) + '\n', sync)!
}

fn run_snapshot(config Config, state string, action string, selector string, log string, sync SnapshotSync) ! {
	flag := match action {
		'snapshot-create' { '-c' }
		'snapshot-restore' { '-a' }
		else { '-d' }
	}
	// The bundled QEMU supports --image-opts but lacks snapshot's -f flag.
	// Keep both the image format and its local file protocol explicit.
	disk := (state + '/disk.qcow2').replace(',', ',,')
	status := devcore.run([config.qemu_img.path, 'snapshot', '--image-opts', flag, selector,
		'driver=qcow2,file.driver=file,file.filename=' + disk], state, devcore.environment(0),
		300, state + '/' + log)!
	if status != 0 {
		// A nonzero exit cannot establish whether the backend changed the
		// image. Preserve the journal and every saved variable image.
		return error('snapshot operation failed; see ${log}')
	}
	// A successful backend exit precedes durable publication of the paired
	// firmware or a completion record.
	sync(state + '/disk.qcow2', .file)!
}

// Existing sidecars must agree before recovery overwrites or removes anything.
// A legacy manifest may lack the identity now recorded by the pending operation.
fn verify_snapshot_manifest(state string, saved Snapshot, required bool) ! {
	path := state + '/snapshots/' + saved.name + '.json'
	if !os.exists(path) && !required { return }
	existing := json2.decode[Snapshot](os.read_file(path)!, strict: true)!
	validate_snapshot_receipt(existing, saved.name)!
	if existing.vars_sha256 != saved.vars_sha256
		|| existing.disk_identity != '' && existing.disk_identity != saved.disk_identity {
		return error('snapshot manifest changed; recovery refused')
	}
}

fn finish_snapshot_create(state string, pending SnapshotPending, sync SnapshotSync) ! {
	saved := pending.snapshot
	devcore.verify(devcore.Pin{state + '/snapshots/' + saved.name + '.fd', saved.vars_sha256})!
	verify_snapshot_manifest(state, saved, false)!
	write_snapshot_record(state + '/snapshots/' + saved.name + '.json', json2.encode(saved) + '\n', sync)!
}

fn finish_snapshot_restore(state string, saved Snapshot, sync SnapshotSync) ! {
	devcore.verify(devcore.Pin{state + '/vars.restore', saved.vars_sha256})!
	os.rename(state + '/vars.restore', state + '/vars.fd')!
	sync(state, .directory)!
}

fn verify_snapshot_delete(state string, saved Snapshot) ! {
	verify_snapshot_manifest(state, saved, false)!
	vars := state + '/snapshots/' + saved.name + '.fd'
	if os.exists(vars) { devcore.verify(devcore.Pin{vars, saved.vars_sha256})! }
}

fn confirm_snapshot_deleted(config Config, state string, name string) ! {
	if snapshot_inventory(inspect_snapshots(config, state)!)!.snapshots.any(it.name == name) {
		return error('snapshot still exists after deletion; recovery required')
	}
}

fn finish_snapshot_delete(state string, saved Snapshot, sync SnapshotSync) ! {
	verify_snapshot_delete(state, saved)!
	for suffix in ['.json', '.fd'] {
		path := state + '/snapshots/' + saved.name + suffix
		if os.exists(path) { os.rm(path)! }
	}
	sync(state + '/snapshots', .directory)!
}

fn finish_snapshot_operation(state string, sync SnapshotSync) ! {
	os.rm(state + '/snapshot.pending.json')!
	sync(state, .directory)!
}

fn check_snapshot_image(config Config, state string) ! {
	// Interrupted qcow2 metadata updates can require repair. Check without
	// -r: recovery must not choose a repair policy on the account's behalf.
	status := devcore.run([config.qemu_img.path, 'check', '-f', 'qcow2', '--output=json',
		state + '/disk.qcow2'], state, devcore.environment(0), 300, state + '/snapshot-check.log')!
	if status != 0 { return error('snapshot image consistency check failed; see snapshot-check.log') }
}

pub fn snapshot_recover(path string) ! {
	snapshot_recover_with_sync(path, sync_snapshot_path)!
}

fn snapshot_recover_with_sync(path string, sync SnapshotSync) ! {
	state, config := load(path)!
	devcore.verify(config.qemu_img)!
	mut guard := lease(state)!
	defer { guard.release() }
	ensure_stopped(state)!
	marker := state + '/snapshot.pending.json'
	pending := json2.decode[SnapshotPending](os.read_file(marker)!, strict: true)!
	if pending.schema != 1 || pending.action !in ['snapshot-create', 'snapshot-restore', 'snapshot-delete'] {
		return error('unsupported snapshot journal; manual recovery required')
	}
	saved := pending.snapshot
	validate_snapshot_receipt(saved, saved.name)!
	if pending.action != 'snapshot-create' && saved.disk_identity == '' {
		return error('snapshot journal has no backend identity; manual recovery required')
	}
	check_snapshot_image(config, state)!
	inventory_text := inspect_snapshots(config, state)!
	inventory := snapshot_inventory(inventory_text)!
	exists := inventory.snapshots.any(it.name == saved.name)
	// The previous attempt may have published the journal but failed its
	// directory flush. Make the existing intent durable before replay.
	sync(marker, .file)!
	sync(state, .directory)!
	if pending.action == 'snapshot-create' && saved.disk_identity == '' {
		if exists {
			return error('created snapshot identity was not recorded; manual recovery required')
		}
		// No backend was created and no manifest could have been published.
		// Abandon this preparation only after checking the preserved variables.
		if os.exists(state + '/snapshots/' + saved.name + '.json') {
			return error('unexpected snapshot manifest; recovery refused')
		}
		sync(state + '/disk.qcow2', .file)!
		vars := state + '/snapshots/' + saved.name + '.fd'
		if os.exists(vars) {
			devcore.verify(devcore.Pin{vars, saved.vars_sha256})!
			os.rm(vars)!
		}
		sync(state + '/snapshots', .directory)!
	} else {
		mut target := DiskSnapshot{}
		if exists {
			target = snapshot_target(inventory_text, saved.name)!
			if disk_snapshot_identity(target)! != saved.disk_identity {
				return error('snapshot identity changed in disk image: ${saved.name}')
			}
		} else if pending.action != 'snapshot-delete' {
			return error('snapshot name not found in disk image: ${saved.name}')
		}
		match pending.action {
			'snapshot-create' {
				sync(state + '/snapshots/' + saved.name + '.fd', .file)!
				sync(state + '/disk.qcow2', .file)!
				finish_snapshot_create(state, pending, sync)!
			}
			'snapshot-restore' {
				verify_snapshot_manifest(state, saved, true)!
				vars := state + '/snapshots/' + saved.name + '.fd'
				devcore.verify(devcore.Pin{vars, saved.vars_sha256})!
				os.cp(vars, state + '/vars.restore')!
				sync(state + '/vars.restore', .file)!
				// Reapplying the verified target also repairs an interruption
				// between applying the disk and replacing vars.fd.
				run_snapshot(config, state, pending.action, target.id, 'snapshot-recover.log', sync)!
				finish_snapshot_restore(state, saved, sync)!
			}
			else {
				verify_snapshot_delete(state, saved)!
				if exists {
					run_snapshot(config, state, pending.action, saved.name, 'snapshot-recover.log', sync)!
					confirm_snapshot_deleted(config, state, saved.name)!
				} else {
					sync(state + '/disk.qcow2', .file)!
				}
				finish_snapshot_delete(state, saved, sync)!
			}
		}
	}
	finish_snapshot_operation(state, sync)!
}
