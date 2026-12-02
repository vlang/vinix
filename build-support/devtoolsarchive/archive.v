// SPDX-License-Identifier: GPL-2.0-or-later
module devtoolsarchive

import os
import strconv
import tarcore

const latest_epoch = i64(4354819199)

pub fn parse_epoch(value string) !i64 {
	if value == '' || value.bytes().any(it < `0` || it > `9`) {
		return error('SOURCE_DATE_EPOCH must be non-negative Unix seconds through 2107')
	}
	epoch := strconv.parse_int(value, 10, 64) or {
		return error('SOURCE_DATE_EPOCH must be non-negative Unix seconds through 2107')
	}
	if epoch > latest_epoch {
		return error('SOURCE_DATE_EPOCH must be non-negative Unix seconds through 2107')
	}
	return epoch
}

struct Archive {
	root  string
	epoch i64
mut:
	writer tarcore.Writer
	links  map[string]string
	buffer []u8
}

fn (mut archive Archive) regular(path string, info os.Stat, mut member tarcore.Member) ! {
	if info.nlink > 1 {
		key := '${info.dev}:${info.inode}'
		if target := archive.links[key] {
			member.kind = `1`
			member.linkname = target
			archive.writer.add(member, []u8{})!
			return
		}
		archive.links[key] = member.name
	}
	mut source := os.open(path)!
	defer { source.close() }
	member.size = i64(info.size)
	archive.writer.write(tarcore.header(member)!)!
	mut remaining := member.size
	for {
		count := source.read(mut archive.buffer) or {
			if err is os.Eof { break }
			return err
		}
		if count == 0 { break }
		if count > remaining {
			return error('file grew while packaging ${path}')
		}
		archive.writer.write(archive.buffer[..count])!
		remaining -= count
	}
	after := os.lstat(path)!
	if remaining != 0 || after.dev != info.dev || after.inode != info.inode
		|| after.mode != info.mode || after.size != info.size || after.mtime != info.mtime
		|| after.ctime != info.ctime {
		return error('file changed while packaging ${path}')
	}
	archive.writer.padding(member.size)!
}

fn (mut archive Archive) add(name string) ! {
	path := os.join_path(archive.root, name)
	info := os.lstat(path)!
	mut member := tarcore.Member{
		name:  name
		mode:  i64(info.mode & 0o7777)
		mtime: archive.epoch
		uname: 'root'
		gname: 'root'
	}
	match info.get_filetype() {
		.directory {
			member.kind = `5`
			archive.writer.add(member, []u8{})!
			mut entries := os.ls(path)!
			entries.sort()
			for entry in entries {
				// Keep the original ./ member prefix in the installed layer.
				archive.add(name + '/' + entry)!
			}
		}
		.regular {
			archive.regular(path, info, mut member)!
		}
		.symbolic_link {
			member.kind = `2`
			member.linkname = os.readlink(path)!
			archive.writer.add(member, []u8{})!
		}
		else {
			return error('unsupported Alpine devtools member ${path}')
		}
	}
}

pub fn pack(root string, output string, epoch i64) ! {
	if (os.lstat(root)!).get_filetype() != .directory {
		return error('expected an Alpine devtools staging directory')
	}
	root_path := os.real_path(root)
	output_parent := os.real_path(os.dir(output))
	if output_parent == root_path || output_parent.starts_with(root_path + '/') {
		return error('the archive destination must be outside the staging directory')
	}
	mut archive := Archive{
		root:   root_path
		epoch:  epoch
		writer: tarcore.create_stream(output)!
		buffer: []u8{len: 64 * 1024}
	}
	defer { archive.writer.close() }
	archive.add('.')!
	archive.writer.finish()!
	archive.writer.close_checked()!
}
