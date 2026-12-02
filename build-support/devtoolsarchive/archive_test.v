// SPDX-License-Identifier: GPL-2.0-or-later
module devtoolsarchive

import crypto.sha256
import os
import tarstream

fn stage_fixture(path string, second bool) ! {
	os.mkdir_all(path + '/lib')!
	// Create both names of the hard-linked file in the opposite order.
	primary := if second { '/tool-alias' } else { '/tool' }
	alias := if second { '/tool' } else { '/tool-alias' }
	payload := path + primary
	os.write_file(payload, 'tools')!
	os.chmod(payload, 0o751)!
	os.link(payload, path + alias)!
	stamp := if second { i64(711) } else { i64(622) }
	os.utime(payload, stamp, stamp)!
	os.symlink('../tool', path + '/lib/tool')!
}

fn test_devtools_pack_fixes_metadata_and_order_but_preserves_modes_and_links() ! {
	work := os.join_path(os.temp_dir(), 'vinix-devtools-archive-${os.getpid()}')
	os.mkdir(work)!
	defer { os.rmdir_all(work) or {} }
	stage_fixture(work + '/first', false)!
	stage_fixture(work + '/second', true)!
	first := work + '/a.tar'
	second := work + '/b.tar'
	pack(work + '/first', first, 11)!
	pack(work + '/second', second, 11)!
	assert os.read_bytes(first)! == os.read_bytes(second)!
	assert os.stat(work + '/first/tool')!.mtime == 622
	assert os.stat(work + '/second/tool')!.mtime == 711

	mut reader := tarstream.open_plain(first)!
	defer { reader.close() }
	mut names := []string{}
	for {
		member := reader.next() or {
			if err is tarstream.End { break }
			return err
		}
		names << member.name
		assert member.mtime == 11
		assert member.uid == 0 && member.gid == 0 && member.uname == 'root' && member.gname == 'root'
		match member.name {
			'./lib/tool' {
				assert member.kind == `2` && member.linkname == '../tool'
			}
			'./tool' {
				assert member.kind == `0` && member.mode == 0o751
				assert reader.digest()! == sha256.hexhash('tools')
			}
			'./tool-alias' {
				assert member.kind == `1` && member.linkname == './tool' && member.mode == 0o751
			}
			else {
				assert member.kind == `5`
			}
		}
	}
	assert names == ['.', './lib', './lib/tool', './tool', './tool-alias']
}

fn test_source_dates_require_bounded_unix_seconds() ! {
	assert parse_epoch('0')! == 0
	assert parse_epoch('4354819199')! == latest_epoch
	for bad in ['', '-1', '+1', ' 1', '1.5', '4354819200', '9999999999999999999999999999'] {
		if result := parse_epoch(bad) {
			return error('${bad} accepted as ${result}')
		}
	}
}
