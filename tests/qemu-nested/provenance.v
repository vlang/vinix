// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module main

import apkprovenance
import cachecli
import crypto.sha256
import imagehost
import json2
import os
import sourcecommand
import tarstream

const release_mirror = 'https://dl-cdn.alpinelinux.org/alpine/v3.21'

fn command(argv []string, environment map[string]string, log string) !sourcecommand.Output {
	result := sourcecommand.capture_full(argv, environment, 180, 1024 * 1024, cachecli.cancelled)!
	os.write_file(log, result.stdout + result.stderr)!
	return result
}

fn verify_initramfs(path string, expected string, repo string) !apkprovenance.MinirootfsLayer {
	mut reader := tarstream.open_plain(path)!
	defer { reader.close() }
	mut files := map[string]string{}
	mut receipt := ''
	mut activity_link := false
	mut sticky_tmp := false
	for {
		entry := reader.next() or {
			if err is tarstream.End { break }
			return err
		}
		name := '/' + entry.name.trim_string_left('./').trim_right('/')
		match name {
			apkprovenance.minirootfs_receipt_path {
				if receipt != '' || !entry.regular() || entry.mode != 0o644 || entry.size != expected.len {
					return error('invalid nested minirootfs receipt member')
				}
				mut buffer := []u8{len: int(entry.size)}
				mut content := []u8{cap: int(entry.size)}
				for {
					count := reader.read(mut buffer)!
					if count == 0 { break }
					content << buffer[..count]
				}
				receipt = content.bytestr()
			}
			'/usr/bin/vinix-activity' {
				activity_link = entry.kind == `2` && entry.linkname == 'vinix-desktop'
			}
			'/tmp' {
				sticky_tmp = entry.kind == `5` && entry.mode == 0o1777
			}
			else {
				if entry.regular() { files[name] = reader.digest()! }
			}
		}
	}
	if receipt != expected {
		return error('nested disk receipt differs from the pinned source capture')
	}
	for member, input in {
		'/sbin/init':             'build/desktop-init'
		'/usr/bin/vinix-desktop': 'build/vinix-desktop'
	} {
		if files[member] != sha256.hexhash(os.read_file(repo + '/' + input)!) {
			return error('nested disk changed the desktop input at ' + member)
		}
	}
	if !activity_link || !sticky_tmp { return error('nested desktop layout changed') }
	layer := apkprovenance.match_minirootfs(receipt, 'aarch64', files)!
	if '/bin/busybox' !in layer.matching_files || '/lib/apk/db/installed' !in layer.matching_files {
		return error('nested disk does not match BusyBox and the installed Alpine database')
	}
	return layer
}

fn run() ! {
	if os.args.len != 4 {
		return error('Usage: nested desktop provenance ALPINE_ARCHIVE SHA256 NEW_STATE')
	}
	repo := os.real_path(os.dir(@FILE) + '/../..')
	input, pin, state := os.real_path(os.args[1]), os.args[2], os.abs_path(os.args[3])
	expected := apkprovenance.record_minirootfs('aarch64', release_mirror, input, pin)!
	os.mkdir(state, mode: 0o700)!
	scratch := state + '/scratch with spaces'
	source := state + '/Alpine cache with spaces'
	os.mkdir(scratch)!
	os.mkdir(source)!
	archive := os.join_path(source, os.file_name(input))
	os.cp(input, archive)!
	mut environment := os.environ()
	environment['TMPDIR'] = scratch
	environment['VINIX_ALPINE_MINIROOTFS'] = archive
	environment['VINIX_ALPINE_MINIROOTFS_REPOSITORY'] = release_mirror
	environment['ALPINE_SHA256'] = pin
	builder := repo + '/scripts/build-nested-desktop-aarch64.sh'
	image := state + '/nested desktop.img'
	built := command([builder, image], environment, state + '/build.log')!
	if built.status != 0 || os.ls(scratch)!.len != 0 {
		return error('nested desktop build or scratch cleanup failed')
	}
	boot := command(['mtype', '-i', image, '::/boot/limine.conf'], environment, state + '/limine.conf')!
	if boot.status != 0 || boot.stdout != imagehost.limine_config + '    resolution: 1024x768x32\n' {
		return error('nested desktop boot configuration changed')
	}
	initramfs := state + '/initramfs.tar'
	copied := command(['mcopy', '-i', image, '::/boot/initramfs.tar', initramfs], environment,
		state + '/disk-readback.log')!
	if copied.status != 0 { return error('could not read nested desktop initramfs from disk') }
	layer := verify_initramfs(initramfs, expected, repo)!
	os.write_file(state + '/alpine-minirootfs.json', expected)!
	os.write_file(state + '/verified-base.json', json2.encode(layer) + '\n')!
	mut modified := os.open_append(archive)!
	modified.write_string('changed after the original archive was pinned')!
	modified.close()
	refused_image := state + '/refused.img'
	refused := command([builder, refused_image], environment, state + '/refusal.log')!
	if refused.status == 0 || !refused.stderr.contains('SHA-256 pin') || os.exists(refused_image)
		|| os.ls(scratch)!.len != 0 || os.glob(refused_image + '.partial.*')!.len != 0 {
		return error('changed minirootfs was not refused before image publication')
	}
	println('Nested desktop minirootfs PASS (${layer.packages.len} packages, ${layer.matching_files.len} matching regular paths)')
}

fn main() {
	guard := cachecli.own_commands()
	defer { guard.close() }
	run() or {
		eprintln(err)
		exit(1)
	}
}
