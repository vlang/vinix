// SPDX-License-Identifier: GPL-2.0-or-later
module main

import hwhost
import os

fn main() {
	suite := hwhost.Suite{
		name:         'cgroup-process-counts'
		guest:        'tests/resource-groups/process-counts/guest'
		module_paths: ['.']
		scenarios:    [
			hwhost.Scenario{
				name:         'process-counts'
				about:        'namespace-filtered process counts, verified topology and group resource totals'
				arches:       ['aarch64', 'x86_64']
				qemu:         ['-smp', '1']
				qemu_aarch64: ['-drive', 'if=none,id=groups-read,format=raw,file={state}/group-read.raw',
					'-device', 'virtio-blk-device,drive=groups-read', '-drive',
					'if=none,id=groups-write,format=raw,file={state}/group-write.raw', '-device',
					'virtio-blk-device,drive=groups-write']
				qemu_x86_64:  ['-drive', 'if=ide,format=raw,file={state}/group-read.raw', '-drive',
					'if=ide,format=raw,file={state}/group-write.raw']
				disks:        [
					hwhost.Disk{
						name:      'group-read.raw'
						size_mib:  24
						header:    'VINIX-CGROUP-R'
						untouched: true
					},
					hwhost.Disk{ name: 'group-write.raw', size_mib: 24, header: 'VINIX-CGROUP-W' },
				]
				disk_bytes:   [hwhost.DiskBytes{
					disk:   'group-write.raw'
					offset: 16 * 1024 * 1024
					text:   'VINIX-GROUP-DISK-IO'
				}]
				required:     ['HWTEST START process-counts', 'HWTEST GROUP DISK I/O PASS inclusive bytes and operations after exit',
					'HWTEST CASE verified descendant groups through creation, removal and same-device bind refusal PASS',
					'HWTEST CASE verified zero, finite and unlimited topology limits, with enforcement and bind refusal PASS',
					'HWTEST CASE verified local freeze, inherited freeze and same-device bind refusal PASS',
					'HWTEST CASE verified split CPU time after exit',
					'HWTEST CASE group pressure reported CPU throttle events',
					'HWTEST CASE verified scheduled CPU throttle time',
					'HWTEST CASE verified elapsed CPU periods',
					'HWTEST CASE verified finite and unlimited CPU quotas, periods and same-device bind refusal PASS',
					'HWTEST CASE group pressure reported disk throttle events',
					'HWTEST CASE verified local disk limit devices 0 -> 1 -> 2 -> 1 -> 0, independent usage and same-device bind refusal PASS',
					'HWTEST CASE verified local byte rates, operation rates, both and no disk limits PASS',
					'HWTEST CASE group memory pressure normal, warning, normal PASS',
					'HWTEST CASE verified peak charged memory after exit',
					'HWTEST CASE charged memory subscription reuse and same-device bind refusal PASS',
					'HWTEST CASE verified configured memory limits and pressure events PASS',
					'HWTEST CASE verified OOM counters 0/0 -> 1/1 after one process exited and retained at its limiting group PASS',
					'HWTEST CASE verified one group OOM event selected two processes PASS',
					'HWTEST CASE verified OOM counters refuse a same-device bind PASS',
					'HWTEST CASE verified OOM policy 0 -> 1 -> 0, independent counters and same-device bind refusal PASS',
					'HWTEST CASE verified hierarchical swap charge, configured limits and same-device bind refusal PASS',
					'HWTEST CASE verified swap limit denials retained after exit and quota changes',
					'HWTEST CASE verified swap limit denials refuse a same-device bind PASS',
					'HWTEST CASE ordinary UID read its namespace root split CPU time PASS',
					'HWTEST CASE ordinary UID read its namespace root elapsed CPU periods PASS',
					'HWTEST CASE ordinary UID read its namespace root pressure PASS',
					'HWTEST CASE ordinary UID read its namespace root peak memory charge PASS',
					'HWTEST CASE ordinary UID read its namespace root memory limits and events PASS',
					'HWTEST CASE ordinary UID read its namespace root OOM counters PASS',
					'HWTEST CASE ordinary UID read its namespace root whole-group OOM policy PASS',
					'HWTEST CASE ordinary UID read its namespace root swap usage and limit PASS',
					'HWTEST CASE ordinary UID read its namespace root swap limit denials PASS',
					'HWTEST CASE ordinary UID read its namespace root disk totals PASS',
					'HWTEST CASE ordinary UID read its namespace root configured disk limit devices and rate types PASS',
					'HWTEST CASE verified group task count and configured limit PASS',
				'HWTEST CASE verified peak tasks and quota denials at the rejecting group PASS',
				'HWTEST CASE task controls reject all four same-device binds and skip the global root PASS',
				'HWTEST CASE ordinary UID read its namespace root task count, limit, peak and denials PASS',
					'HWTEST CASE ordinary UID read its namespace root descendant groups PASS',
					'HWTEST CASE ordinary UID read its namespace root topology limits PASS',
					'HWTEST CASE ordinary UID read its namespace root local freeze PASS',
					'HWTEST CASE two consecutive batches of 1000 count, identity, task, OOM and disk-stat reads kept all slab classes flat PASS',
					'HWTEST CASE the repeated read batches included pressure snapshots with peak charged memory PASS',
					'HWTEST CASE the repeated read batches included cgroup topology and limits PASS',
					'HWTEST CASE the repeated read batches included cgroup local freeze PASS',
					'HWTEST PASS process-counts']
				ending:       .poweroff
				timeout:      120
			},
		]
	}
	exit(hwhost.run_suite(suite, os.args[1..], @FILE))
}
