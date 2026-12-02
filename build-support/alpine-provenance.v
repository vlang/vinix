// SPDX-License-Identifier: GPL-2.0-or-later
module main

import apkprovenance
import cachecli
import os

fn stage(staging string, member string, content string) ! {
	if staging == '' || !os.is_dir(staging) {
		return error('expected an existing staging directory')
	}
	destination := staging.trim_right('/') + member
	cachecli.publish(destination, content)!
	os.chmod(destination, 0o644)!
}

fn run(args []string) ! {
	if args.len == 4 {
		print(apkprovenance.record(args[0], args[1], args[2], args[3])!)
		return
	}
	if args.len == 6 && args[0] == 'stage-minirootfs' {
		stage(args[1], apkprovenance.minirootfs_receipt_path,
			apkprovenance.record_minirootfs(args[2], args[3], args[4], args[5])!)!
		return
	}
	if args.len != 7 || args[0] != 'stage' {
		return error_with_code('Usage: alpine-provenance ARCH MIRROR PACKAGE_SELECTION DOWNLOAD_DIRECTORY\n       alpine-provenance stage toolchain|developer-tools|utilities|x11|x11-legacy-glx|ruby|go|java|firefox|python|chromium|libreoffice|qemu-system|qemu-user|tcc|hyprland|docker STAGING ARCH MIRROR PACKAGE_SELECTION DOWNLOAD_DIRECTORY\n       alpine-provenance stage-minirootfs STAGING ARCH MIRROR ARCHIVE SHA256', 2)
	}
	member := match args[1] {
		'toolchain' { apkprovenance.toolchain_receipt_path }
		'developer-tools' { apkprovenance.developer_tools_receipt_path }
		'utilities' { apkprovenance.utilities_receipt_path }
		'x11' { apkprovenance.x11_receipt_path }
		'x11-legacy-glx' { apkprovenance.x11_legacy_glx_receipt_path }
		'ruby' { apkprovenance.ruby_receipt_path }
		'go' { apkprovenance.go_receipt_path }
		'java' { apkprovenance.java_receipt_path }
		'firefox' { apkprovenance.firefox_receipt_path }
		'python' { apkprovenance.python_receipt_path }
		'chromium' { apkprovenance.chromium_receipt_path }
		'libreoffice' { apkprovenance.libreoffice_receipt_path }
		'qemu-system' { apkprovenance.qemu_system_receipt_path }
		'qemu-user' { apkprovenance.qemu_user_receipt_path }
		'tcc' { apkprovenance.tcc_receipt_path }
		'hyprland' { apkprovenance.hyprland_receipt_path }
		'docker' { apkprovenance.docker_receipt_path }
		else { return error_with_code('expected toolchain, developer-tools, utilities, x11, x11-legacy-glx, ruby, go, java, firefox, python, chromium, libreoffice, qemu-system, qemu-user, tcc, hyprland or docker', 2) }
	}
	stage(args[2], member, apkprovenance.record(args[3], args[4], args[5], args[6],
		arch_prefixed_cache: args[1] == 'qemu-user'
	)!)!
}

fn main() {
	run(os.args[1..]) or {
		eprintln('alpine-provenance: ${err}')
		exit(if err.code() == 2 { 2 } else { 1 })
	}
}
