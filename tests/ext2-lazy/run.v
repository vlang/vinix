// SPDX-License-Identifier: GPL-2.0-or-later
// tests/ext2-lazy: ext2 reads a directory in when it is first looked in.
//
//   build-support/run-v-tool.sh tests/ext2-lazy/run.v --kernel-dir K --state-dir S
//
// Makes an ext2 volume of directories nothing will have looked in, boots
// guest.c on an arm64 kernel with it as the persistent /root volume, and
// then has e2fsck check what the guest left on it. S must not exist yet.
//
// Environment: VINIX_AARCH64_SYSROOT (default build-aarch64-userland/sysroot),
// VINIX_E2FSPROGS (default /opt/homebrew/opt/e2fsprogs/sbin), VINIX_QEMU_BIN
// as scripts/run-aarch64.sh takes it.
import os

fn fail(message string) {
	eprintln('ext2-lazy: ${message}')
	exit(1)
}

fn run(command string) os.Result {
	result := os.execute(command)
	if result.exit_code != 0 {
		fail('command failed (${result.exit_code}): ${command}\n${result.output}')
	}
	return result
}

fn write(path string, text string) {
	os.mkdir_all(os.dir(path)) or { fail(err.msg()) }
	os.write_file(path, text) or { fail(err.msg()) }
}

fn make_tree(tree string) {
	write('${tree}/full/one', '1')
	write('${tree}/full/two', '2')
	write('${tree}/target/keep', 'keep')
	os.mkdir_all('${tree}/target2') or { fail(err.msg()) }
	for name in ['existing', 'existing2', 'existing3'] {
		write('${tree}/${name}/file.txt', 'old')
	}
	write('${tree}/a/b/c/deep.txt', 'deep')
	write('${tree}/d/e/f/deep.txt', 'deep')
	write('${tree}/g/h/i.txt', 'i')
	os.mkdir_all('${tree}/g2') or { fail(err.msg()) }
	write('${tree}/j/k.txt', 'k')
	for i in 0 .. 200 {
		write('${tree}/many/f${i:03}', '${i}')
	}
	// Hard links whose names are in different directories.
	write('${tree}/linked1/x', 'orig')
	os.mkdir_all('${tree}/linked2') or { fail(err.msg()) }
	os.link('${tree}/linked1/x', '${tree}/linked2/y') or { fail(err.msg()) }
	os.mkdir_all('${tree}/linked3') or { fail(err.msg()) }
	write('${tree}/solo4/w', 'solo')
	os.mkdir_all('${tree}/solo5') or { fail(err.msg()) }
	os.link('${tree}/solo4/w', '${tree}/solo5/v') or { fail(err.msg()) }
	write('${tree}/open6/o', 'open')
	os.mkdir_all('${tree}/open7') or { fail(err.msg()) }
	os.link('${tree}/open6/o', '${tree}/open7/p') or { fail(err.msg()) }
	// An overlay whose layers are directories nothing has looked in, its
	// work directory already holding the work/ an earlier mount made.
	write('${tree}/olower/l.txt', 'lower')
	write('${tree}/oupper/u.txt', 'upper')
	os.mkdir_all('${tree}/owork/work') or { fail(err.msg()) }
}

fn main() {
	mut kernel_dir := ''
	mut state := ''
	for i := 1; i < os.args.len; i++ {
		match os.args[i] {
			'--kernel-dir' { i++; kernel_dir = os.real_path(os.args[i]) }
			'--state-dir' { i++; state = os.abs_path(os.args[i]) }
			else { fail('unknown argument ${os.args[i]}') }
		}
	}
	if kernel_dir == '' || state == '' {
		fail('usage: run.v --kernel-dir K --state-dir S')
	}
	if os.exists(state) {
		fail('${state} exists; give a fresh state directory')
	}
	repo := os.real_path(os.join_path(os.dir(@FILE), '..', '..'))
	sysroot := os.getenv_opt('VINIX_AARCH64_SYSROOT') or { '${repo}/build-aarch64-userland/sysroot' }
	e2fsprogs := os.getenv_opt('VINIX_E2FSPROGS') or { '/opt/homebrew/opt/e2fsprogs/sbin' }
	os.mkdir_all(state) or { fail(err.msg()) }

	tree := '${state}/tree'
	make_tree(tree)
	volume := '${state}/volume.ext2'
	run('${e2fsprogs}/mke2fs -q -t ext2 -b 4096 -d ${tree} ${volume} 64M')
	// work/ is root's and mode 0, as the mount that made it left it.
	for request in ['sif /owork/work mode 040000', 'sif /owork/work uid 0', 'sif /owork/work gid 0'] {
		run('${e2fsprogs}/debugfs -w -R "${request}" ${volume}')
	}
	links := run('${e2fsprogs}/debugfs -R "stat /linked1/x" ${volume} 2>/dev/null').output
	if !links.contains('Links: 2') {
		fail('mke2fs did not keep the hard link:\n${links}')
	}

	init := '${state}/init'
	run('clang --target=aarch64-linux-musl --sysroot=${sysroot} -static -O2 -Wall -Werror ' +
		'-fno-stack-protector ${repo}/tests/ext2-lazy/guest.c -L${sysroot}/lib -fuse-ld=lld -o ${init}')
	rootfs := '${state}/rootfs'
	os.mkdir_all('${rootfs}/root') or { fail(err.msg()) }
	os.mkdir_all('${rootfs}/sbin') or { fail(err.msg()) }
	run('COPYFILE_DISABLE=1 tar --format=ustar -cf ${state}/initramfs.tar -C ${rootfs} .')

	serial := '${state}/serial.log'
	env := 'VINIX_KERNEL_DIR=${kernel_dir} VINIX_INITRAMFS=${state}/initramfs.tar ' +
		'VINIX_QEMU_PERSIST_DISK=${volume} VINIX_QEMU_HOST_SOURCE=0 VINIX_QEMU_NETWORK=0 ' +
		'VINIX_QEMU_AUDIO=off'
	boot := os.execute('cd ${repo} && ${env} timeout 300 ./scripts/run-aarch64.sh --no-build ' +
		'--serial --ephemeral --guest-init=${init} > ${serial} 2>&1 < /dev/null')
	log := os.read_file(serial) or { '' }
	for line in log.split_into_lines() {
		if line.contains('EXT2LAZY') {
			println(line.all_after('EXT2LAZY '))
		}
	}
	if !log.contains('EXT2LAZY PASS') {
		fail('the guest did not pass (runner exit ${boot.exit_code}); see ${serial}')
	}
	fsck := os.execute('${e2fsprogs}/e2fsck -fn ${volume}')
	if fsck.exit_code != 0 {
		fail('e2fsck found the volume damaged:\n${fsck.output}')
	}
	println('e2fsck: volume clean')
	println('PASS ext2-lazy')
}
