// SPDX-License-Identifier: GPL-2.0-or-later
module vmcore

import crypto.sha256
import devcore
import json2
import os
import sourcecommand

struct Snapshot {
	schema      int = 1
	name        string
	vars_sha256 string
	// Absent in legacy receipts. Bind new sidecars to the actual backend
	// snapshot, including its creation time: qcow2 can reuse deleted IDs.
	disk_identity string
}

struct DiskSnapshot {
	id   string
	name string
	date_sec  i64 = -1 @[json: 'date-sec']
	date_nsec i64 = -1 @[json: 'date-nsec']
}

struct SnapshotInventory {
	format    string
	snapshots []DiskSnapshot
}

// qcow2 restore tries an internal ID before a name. Resolve the user's exact
// name first so a numeric name cannot select another snapshot's disk state.
fn snapshot_inventory(text string) !SnapshotInventory {
	inventory := json2.decode[SnapshotInventory](text)!
	if inventory.format != 'qcow2' { return error('snapshot inventory must describe a qcow2 image') }
	return inventory
}

fn snapshot_target(text string, name string) !DiskSnapshot {
	inventory := snapshot_inventory(text)!
	mut target := DiskSnapshot{}
	mut matches := 0
	for entry in inventory.snapshots {
		if entry.name == name { target = entry; matches++ }
	}
	if matches == 0 { return error('snapshot name not found in disk image: ${name}') }
	if matches != 1 { return error('snapshot name is ambiguous in disk image: ${name}') }
	if target.id == '' || target.id.contains('\x00') { return error('invalid snapshot ID in disk image') }
	if inventory.snapshots.filter(it.id == target.id).len != 1 {
		return error('snapshot ID is ambiguous in disk image')
	}
	return target
}

fn disk_snapshot_identity(target DiskSnapshot) !string {
	if target.date_sec < 0 || target.date_nsec < 0 || target.date_nsec >= 1000000000 {
		return error('invalid snapshot creation time in disk image')
	}
	return sha256.sum(json2.encode(target).bytes()).hex()
}

fn inspect_snapshots(config Config, state string) !string {
	result := sourcecommand.capture([config.qemu_img.path, 'info', '-f', 'qcow2',
		'--output=json', state + '/disk.qcow2'], devcore.environment(0), 30,
		1024 * 1024, unsafe { nil })!
	os.write_file(state + '/snapshot-info.log', result.stderr)!
	if result.status != 0 { return error('cannot inspect disk snapshots; see snapshot-info.log') }
	os.write_file(state + '/snapshot-info.json', result.stdout)!
	return result.stdout
}

fn validate_snapshot_name(name string) ! {
	if name == '' || name.len > 64 || !name.bytes().all(it.is_alnum() || it in [`-`, `_`]) {
		return error('snapshot name must contain only letters, digits, dash or underscore')
	}
}

fn validate_snapshot_receipt(saved Snapshot, name string) ! {
	validate_snapshot_name(name)!
	if saved.schema != 1 || saved.name != name || !snapshot_hash(saved.vars_sha256)
		|| (saved.disk_identity != '' && !snapshot_hash(saved.disk_identity)) {
		return error('invalid snapshot receipt')
	}
}

fn snapshot_hash(value string) bool {
	return value.len == 64 && value.bytes().all(it.is_hex_digit())
}

fn begin_snapshot(state string, pending SnapshotPending, vars string, sync SnapshotSync) ! {
	if pending.action == 'snapshot-create' {
		// Recovery depends on the sidecar once the journal is published.
		sync(vars, .file)!
		sync(os.dir(vars), .directory)!
	}
	write_snapshot_pending(state, pending, sync)!
}

pub fn snapshot(action string, path string, name string) ! {
	snapshot_with_sync(action, path, name, sync_snapshot_path)!
}

fn snapshot_with_sync(action string, path string, name string, sync SnapshotSync) ! {
	validate_snapshot_name(name)!
	if action !in ['snapshot-create', 'snapshot-restore', 'snapshot-delete'] {
		return error('unknown snapshot action')
	}
	state, config := load(path)!
	devcore.verify(config.qemu_img)!
	mut guard := lease(state)!
	defer { guard.release() }
	ensure_stopped(state)!
	marker := state + '/snapshot.pending.json'
	if os.exists(marker) {
		return error('incomplete snapshot operation requires recovery')
	}
	manifest := state + '/snapshots/' + name + '.json'
	vars := state + '/snapshots/' + name + '.fd'
	mut disk_selector := name
	mut saved := Snapshot{name: name}
	if action == 'snapshot-create' {
		if os.exists(manifest) || os.is_link(manifest) || os.exists(vars) || os.is_link(vars) {
			return error('snapshot already exists or is incomplete')
		}
		inventory := snapshot_inventory(inspect_snapshots(config, state)!)!
		if inventory.snapshots.any(it.name == name) {
			return error('snapshot name already exists in disk image: ${name}')
		}
		source := state + '/vars.fd'
		firmware_pin := devcore.Pin{source, devcore.file_hash(source)!}
		copy_vm_input(firmware_pin, vars, 0o600)!
		saved = Snapshot{name: name, vars_sha256: firmware_pin.sha256}
	} else {
		saved = json2.decode[Snapshot](os.read_file(manifest)!, strict: true)!
		validate_snapshot_receipt(saved, name)!
		devcore.verify(devcore.Pin{vars, saved.vars_sha256})!
		target := snapshot_target(inspect_snapshots(config, state)!, name)!
		identity := disk_snapshot_identity(target)!
		if saved.disk_identity != '' && identity != saved.disk_identity {
			return error('snapshot identity changed in disk image: ${name}')
		}
		// Bind the pending operation even when the original receipt predates
		// backend identity checks. Recovery must never fall back to a new ID.
		saved = Snapshot{...saved, disk_identity: identity}
		if action == 'snapshot-restore' {
			// Inspect under the existing offline lease, before copying variables
			// or publishing an in-flight receipt. Old sidecars remain readable.
			disk_selector = target.id
			os.cp(vars, state + '/vars.restore')!
			sync(state + '/vars.restore', .file)!
		}
	}
	pending := SnapshotPending{action: action, snapshot: saved}
	begin_snapshot(state, pending, vars, sync) or {
		failure := err
		if action == 'snapshot-create' && !os.exists(marker) {
			// Our exclusive copy has no published journal or backend mutation.
			os.rm(vars) or { return error('${failure}; remove unpublished firmware: ${err}') }
			sync(os.dir(vars), .directory) or { return error('${failure}; ${err}') }
		}
		return failure
	}
	run_snapshot(config, state, action, disk_selector, 'snapshot.log', sync)!
	match action {
		'snapshot-create' {
			target := snapshot_target(inspect_snapshots(config, state)!, name)!
			bound := SnapshotPending{action: action, snapshot: Snapshot{
				...saved, disk_identity: disk_snapshot_identity(target)!
			}}
			// Record the identity before publishing the manifest. A recovery
			// after this point can establish exactly which snapshot we created.
			write_snapshot_pending(state, bound, sync)!
			finish_snapshot_create(state, bound, sync)!
		}
		'snapshot-restore' {
			finish_snapshot_restore(state, saved, sync)!
		}
		else {
			confirm_snapshot_deleted(config, state, name)!
			finish_snapshot_delete(state, saved, sync)!
		}
	}
	finish_snapshot_operation(state, sync)!
}
