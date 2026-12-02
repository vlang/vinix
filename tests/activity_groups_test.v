// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import ui2

fn activity_groups_test_process(proc_root string, pid string, accounting_id string, membership string) ! {
	path := '${proc_root}/${pid}'
	os.mkdir_all(path)!
	os.write_file(path + '/status', 'Pid:\t${pid}\nVinixAccountingId:\t${accounting_id}\n')!
	os.write_file(path + '/cgroup', membership)!
}

fn test_activity_groups_match_full_path_and_sample_identity() ! {
	scratch := os.getenv_opt('TMPDIR') or { os.temp_dir() }
	proc_root := os.join_path(scratch, 'vinix-activity-groups-fixture-${os.getpid()}')
	os.mkdir(proc_root)!
	defer { os.rmdir_all(proc_root) or {} }
	activity_groups_test_process(proc_root, '20', '4', '0::/team-a/worker\n')!
	activity_groups_test_process(proc_root, '21', '5', '0::/team-a/worker\n')!
	activity_groups_test_process(proc_root, '22', '6', '0::/team-b/worker\n')!
	activity_groups_test_process(proc_root, '23', '7', '0::/unsafe\tname\n')!
	activity_groups_test_process(proc_root, '24', '90', '0::/private/new-owner\n')!
	activity_groups_test_process(proc_root, '25', '9', '0::/\n')!
	mut app := ActivityApp{ view: .groups }
	defer { app.close_app() }
	app.monitor.process_total = 9
	app.monitor.rows = [
		ActivityRow{
			pid:           20
			pid_text:      '20'
			accounting_id: 4
			cpu_time_ns:   4_000_000_000
			gpu_time_ns:   500_000_000
			memory_bytes:  8200
		},
		ActivityRow{
			pid:           21
			pid_text:      '21'
			accounting_id: 5
			cpu_time_ns:   2_000_000_000
			gpu_time_ns:   700_000_000
			memory_bytes:  300
		},
		ActivityRow{ pid: 22, pid_text: '22', accounting_id: 6, memory_bytes: 4096 },
		ActivityRow{ pid: 23, pid_text: '23', accounting_id: 7, memory_bytes: 4096 },
		ActivityRow{ pid: 24, pid_text: '24', accounting_id: 8, memory_bytes: 4096 },
		ActivityRow{ pid: 25, pid_text: '25', accounting_id: 9, gpu_time_ns: 0 },
		ActivityRow{ pid: 26, pid_text: '26', accounting_id: 0 },
	]
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows.len == 3
	assert app.groups.skipped == 5
	assert app.groups.rows[0].path == '/' && app.groups.rows[0].gpu_text == '0.00 s'
	a := &app.groups.rows[1]
	assert a.path == '/team-a/worker' && a.count == 2
	assert a.cpu_ns? == 6_000_000_000 && a.gpu_ns? == 1_200_000_000 && a.rss_bytes? == 8500
	b := &app.groups.rows[2]
	assert b.path == '/team-b/worker' && b.count == 1
	assert b.gpu_ns == none && b.gpu_text == '—'
	begin_frame_elements()
	tree := app.build(ui2.rect(0, 0, 900, 460))!
	assert activity_views_element(tree, 'activity.view.groups') != none
	body := activity_views_element(tree, 'activity.groups') or { panic('missing group summary') }
	assert body.children.any(it.text == '/team-a/worker')
	assert body.children.any(it.text == '6.00 s')
	free_tree(tree)
	app.handle('activity.view.processes')!
	assert app.groups.rows.len == 0
}

fn test_activity_group_unknown_and_overflow_do_not_become_known_totals() ! {
	assert activity_group_sum(u64(max_u64), 1) == none
	assert activity_group_sum(none, 0) == none
	assert activity_group_sum(u64(5), 0)? == 5
}

fn test_activity_groups_only_use_counts_from_the_bound_descriptor() ! {
	workspace := os.join_path(os.temp_dir(), 'vinix-activity-group-counts-${os.getpid()}')
	defer { os.rmdir_all(workspace) or {} }
	proc_root := workspace + '/proc'
	self := proc_root + '/self'
	misleading := workspace + '/wrong'
	hierarchy := workspace + '/hierarchy'
	os.mkdir_all(self)!
	os.mkdir_all(misleading + '/batch')!
	os.mkdir_all(hierarchy + '/batch')!
	os.write_file(self + '/mountinfo', '11 1 0:4 / ${misleading} rw - cgroup2 cgroup2 rw\n12 1 0:4 / ${hierarchy} rw - cgroup2 cgroup2 rw\n')!
	activity_groups_test_process(proc_root, '22', '6', '0::/batch\n')!
	count_file := hierarchy + '/batch' + activity_group_count_file
	os.write_file(count_file, 'direct 12\nsubtree 16\n')!
	os.write_file(misleading + '/batch' + activity_group_count_file, 'direct 88\nsubtree 99\n')!
	info := os.stat(count_file)!
	source := proc_root + '/22/cgroup_identity'
	os.write_file(source, '6 ${info.dev} ${info.inode}\n0::/batch\n')!
	mut app := ActivityApp{ view: .groups }
	defer { app.close_app() }
	app.monitor.rows = [ActivityRow{ pid: 22, pid_text: '22', accounting_id: 6, gpu_time_ns: 0 }]
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live? == ActivityGroupCounts{12, 16}
	assert app.groups.rows[0].count_text == '12 / 16'
	begin_frame_elements()
	tree := app.build(ui2.rect(0, 0, 900, 460))!
	body := activity_views_element(tree, 'activity.groups') or { panic('missing group summary') }
	assert body.children.any(it.text == tr('activity.groups.live_count'))
	assert body.children.any(it.text == '12 / 16')
	free_tree(tree)

	os.write_file(source, '7 ${info.dev} ${info.inode}\n0::/batch\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live == none && app.groups.rows[0].count_text == '1'
	os.write_file(source, '6 ${info.dev} ${info.inode}\n0::/unrelated\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live == none
	os.write_file(source, '6 ${info.dev} ${info.inode}\n0::/batch\n')!
	os.write_file(count_file, 'direct 12\nsubtree 3\n')!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live == none
	os.write_file(count_file, 'direct 12\nsubtree 16\n')!
	os.rename(count_file, count_file + '.moved')!
	os.symlink(count_file + '.moved', count_file)!
	app.groups.sample(&app.monitor, proc_root)
	assert app.groups.rows[0].live == none
	begin_frame_elements()
	fallback_tree := app.build(ui2.rect(0, 0, 900, 460))!
	fallback := activity_views_element(fallback_tree, 'activity.groups') or { panic('missing fallback') }
	assert fallback.children.any(it.text == tr('activity.groups.sampled_count'))
	free_tree(fallback_tree)
}

fn test_activity_group_labels_are_available_in_each_desktop_language() {
	fonts := load_fonts()
	for language in desktop_languages {
		table := desktop_translations[language.code()]
		for key in ['activity.view.groups', 'activity.groups.scope', 'activity.groups.skipped',
			'activity.groups.rss', 'activity.groups.live_count', 'activity.groups.sampled_count']! {
			text := table[key]
			assert text != ''
			assert text.contains('{0}') == (key == 'activity.groups.skipped')
			for letter in text.runes() {
				if letter in [` `, ` `] { continue }
				for face in fonts {
					glyph := face.glyph_for(u32(letter))
					assert glyph.width > 0 && glyph.height > 0, '${language.code()} ${key}: no glyph for ${letter}'
				}
			}
		}
	}
}
