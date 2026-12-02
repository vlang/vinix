// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module main

import apkprovenance
import cachecli
import imagehost
import os
import sourcecommand

const base_archive = 'alpine-minirootfs-3.21.7-aarch64.tar.gz'
const base_sha256 = 'd1d1a3fae5f4d6146e9742790a47fcb116199622cfb8439f218a4d5fbe5000da'
const alpine_repository = 'https://dl-cdn.alpinelinux.org/alpine/v3.21'
const app_names = ['vinix-files', 'vinix-calculator', 'vinix-terminal', 'vinix-settings',
	'vinix-activity', 'vinix-editor', 'vinix-calendar', 'vinix-clock', 'vinix-preview', 'vinix-console',
	'vinix-system-information', 'vinix-archive', 'vinix-disk-utility', 'vinix-backup', 'vinix-notes',
	'vinix-reminders', 'vinix-grapher']

fn install(source string, destination string, mode int) ! {
	if os.exists(destination) || os.is_link(destination) { os.rm(destination)! }
	os.cp(source, destination, fail_if_exists: true)!
	os.chmod(destination, mode)!
}

fn run() ! {
	args := cachecli.arguments(os.args[1..], [], [], [], 0, 1, 'Create an AArch64 desktop disk for nested QEMU.\nUsage: build-nested-desktop-aarch64.sh [OUTPUT]') or { return error_with_code(err.msg(), 2) }
	repo := os.real_path(os.dir(@FILE) + '/..')
	output := if args.positional.len == 0 {
		repo + '/build-aarch64-qemu-system/vinix-inner-desktop.img'
	} else {
		args.positional[0]
	}
	if os.exists(output) || os.is_link(output) { return error('image already exists: ' + output) }
	configured_archive := os.getenv('VINIX_ALPINE_MINIROOTFS')
	minirootfs := if configured_archive == '' {
		repo + '/build-aarch64-userland/downloads/' + base_archive
	} else {
		configured_archive
	}
	configured_pin := os.getenv('ALPINE_SHA256')
	pin := if configured_pin == '' { base_sha256 } else { configured_pin }
	for input in [minirootfs, repo + '/build/vinix-desktop', repo + '/build/desktop-init',
		repo + '/kernel/bin/vinix'] {
		if !os.is_file(input) { return error('missing nested desktop input: ' + input) }
	}

	work := sourcecommand.temporary('vinix-inner-desktop')!
	defer { os.rmdir_all(work) or {} }
	// A renamed copy of the default cache still has the canonical archive name.
	archive_name := if pin == base_sha256 { base_archive } else { os.file_name(minirootfs) }
	archive := os.join_path(work, archive_name)
	os.cp(minirootfs, archive)!
	mirror := os.getenv_opt('VINIX_ALPINE_MINIROOTFS_REPOSITORY') or {
		if pin == base_sha256 { alpine_repository } else { '' }
	}
	// Verify the exact private copy that tar will extract.
	receipt := apkprovenance.record_minirootfs('aarch64', mirror, archive, pin)!
	root := work + '/root'
	os.mkdir(root)!
	mut environment := os.environ()
	environment['COPYFILE_DISABLE'] = '1'
	imagehost.command(['tar', '-xzf', archive, '-C', root], environment)!
	for dir in ['usr/bin', 'sbin', 'usr/share/vinix/icons', 'dev', 'proc', 'sys', 'tmp', 'run',
		'root'] {
		os.mkdir_all(root + '/' + dir)!
	}
	receipt_path := root + apkprovenance.minirootfs_receipt_path
	cachecli.publish(receipt_path, receipt)!
	os.chmod(receipt_path, 0o644)!
	install(repo + '/build/vinix-desktop', root + '/usr/bin/vinix-desktop', 0o755)!
	install(repo + '/build/desktop-init', root + '/sbin/init', 0o755)!
	for icon in os.glob(repo + '/desktop/assets/*.qoi')! {
		install(icon, root + '/usr/share/vinix/icons/' + os.file_name(icon), 0o644)!
	}
	for app in app_names {
		path := root + '/usr/bin/' + app
		if os.exists(path) || os.is_link(path) { os.rm(path)! }
		os.symlink('vinix-desktop', path)!
	}
	os.chmod(root + '/tmp', 0o1777)!
	initramfs := work + '/initramfs.tar'
	imagehost.command(['tar', '--format=ustar', '-cf', initramfs, '-C', root, '.'], environment)!
	// The inner viewer has a fixed framebuffer. Include its configuration in
	// the atomic image publication, along with the initramfs and its receipt.
	size := imagehost.build(repo, output, initramfs, environment,
		limine: imagehost.limine_config + '    resolution: 1024x768x32\n'
	)!
	println('wrote ${output} (${size} MiB)')
}

fn main() {
	guard := cachecli.own_commands()
	defer { guard.close() }
	run() or {
		eprintln(err)
		exit(if cachecli.cancelled() {
			cachecli.interrupt_status()
		} else if err.code() == 2 {
			2
		} else {
			1
		})
	}
}
