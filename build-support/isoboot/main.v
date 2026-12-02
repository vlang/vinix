// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import compress.gzip
import crypto.sha256
import disklayout
import strconv
import time

fn main() {
	if os.args.len != 7 {
		eprintln('usage: boottemplate ISO_ROOT BOOT_EFI LIMINE_TOOL LIMINE_BIOS_SYS CMDLINE IMAGE_ID_DIR')
		exit(2)
	}
	build(os.args[1], os.args[2], os.args[3], os.args[4], os.args[5], os.args[6]) or {
		eprintln('boottemplate: ${err}')
		exit(1)
	}
}

struct AssemblyTime {
	fixed bool
	epoch i64
}

fn assembly_time() !AssemblyTime {
	value := os.getenv_opt('SOURCE_DATE_EPOCH') or { return AssemblyTime{} }
	if value == '' || value.bytes().any(it < `0` || it > `9`) {
		return error('SOURCE_DATE_EPOCH must be non-negative Unix seconds through 2107')
	}
	epoch := strconv.parse_int(value, 10, 64) or {
		return error('SOURCE_DATE_EPOCH must be non-negative Unix seconds through 2107')
	}
	if epoch > 4354819199 {
		return error('SOURCE_DATE_EPOCH must be non-negative Unix seconds through 2107')
	}
	return AssemblyTime{fixed: true, epoch: epoch}
}

fn append_image_id(root string, efi string, directory string, stamp AssemblyTime) ! {
	mut env := os.environ()
	env['COPYFILE_DISABLE'] = '1'
	mut args := ['tar', '--format=ustar']
	if stamp.fixed {
		marker := os.join_path(directory, '.vinix-image-id')
		os.chmod(marker, 0o644)!
		os.utime(marker, stamp.epoch, stamp.epoch)!
		version := os.exec(['tar', '--version'])
		if version.exit_code == 0 && version.output.starts_with('bsdtar ') {
			args << ['--uid', '0', '--gid', '0', '--uname', 'root', '--gname', 'root']
		} else if version.exit_code == 0 && version.output.starts_with('tar (GNU tar) ') {
			args << ['--owner=root:0', '--group=root:0']
		} else {
			return error('reproducible ISO assembly requires GNU tar or bsdtar')
		}
		date := time.unix(stamp.epoch).custom_format('YYYYMMDDHHmmss') + '00'
		image_id := os.read_file(marker)!
		guid := sha256.hexhash('Vinix ISO\n${date}\n${os.file_name(efi)}\n${image_id}')[..32]
		os.write_file(os.join_path(os.dir(root), 'iso-metadata'), '${date} ${guid}\n')!
	}
	args << ['-rf', os.join_path(root, 'boot', 'initramfs.tar'), '-C', directory, './.vinix-image-id']
	run(args, env)!
}

fn mtools_environment(stamp AssemblyTime) map[string]string {
	mut env := os.environ()
	if stamp.fixed {
		// FAT timestamps start in 1980. Keep earlier epochs in the ISO and tar.
		fat_epoch := if stamp.epoch < 315532800 { i64(315532800) } else { stamp.epoch }
		env['SOURCE_DATE_EPOCH'] = fat_epoch.str()
		env['TZ'] = 'UTC0'
		env['MTOOLSRC'] = '/dev/null'
	}
	return env
}

fn build(root string, efi string, limine string, bios_sys string, extra string, image_id_dir string) ! {
	if extra.contains('\n') || extra.contains('\r') {
		return error('the kernel command line must be a single line')
	}
	stage := os.dir(root)
	disk := os.join_path(stage, 'installer.raw')
	config := os.join_path(stage, 'limine.conf')
	boot := os.join_path(root, 'boot')
	stamp := assembly_time()!
	append_image_id(root, efi, image_id_dir, stamp)!
	env := mtools_environment(stamp)
	if limine == '' {
		// Start from the pinned CD boot image for every assembly. Only this
		// build's private copy receives the patched AArch64 EFI loader.
		mut cd_env := env.clone()
		cd_env['MTOOLS_SKIP_CHECK'] = '1'
		run(['mcopy', '-o', '-i', os.join_path(boot, 'limine-uefi-cd.bin'), efi,
			'::/EFI/BOOT/BOOTAA64.EFI'], cd_env)!
	}
	args := if extra == '' { '' } else { ' ${extra}' }
	options := '    protocol: limine\n    kernel_path: boot():/boot/vinix\n    resolution: 1024x768x32\n    kaslr: no\n'
	os.write_file(config, 'timeout: 0\nverbose: yes\n\n/Vinix\n${options}    cmdline: vinix.disk=installed${args}\n')!

	seed_gpt(disk)!
	esp := '${disk}@@${disklayout.esp_start * disklayout.sector_bytes}'
	sectors := disklayout.root_start - disklayout.esp_start
	mut format := ['mformat', '-i', esp, '-F', '-T', sectors.str()]
	if stamp.fixed {
		// mtools' timestamp override does not pin its FAT32 volume serial.
		serial := sha256.hexhash('Vinix installer FAT\n${stamp.epoch}\n${os.file_name(efi)}')[..8]
		format << ['-N', '0x${serial}']
	}
	format << '::'
	run(format, env)!
	run(['mmd', '-i', esp, '::/EFI', '::/EFI/BOOT', '::/boot'], env)!
	run(['mcopy', '-i', esp, efi, '::/EFI/BOOT/${os.file_name(efi)}'], env)!
	run(['mcopy', '-i', esp, os.join_path(boot, 'vinix'), '::/boot/vinix'], env)!
	run(['mcopy', '-i', esp, config, '::/limine.conf'], env)!
	if limine != '' {
		run(['mcopy', '-i', esp, bios_sys, '::/limine-bios.sys'], env)!
		run([limine, 'bios-install', disk, '1'], os.environ())!
	}
	// Only the boot regions are consumed by the kernel. The real disk gets
	// its own GPT, with its actual capacity and freshly generated identities.
	boot_bytes := int(disklayout.root_start * disklayout.sector_bytes)
	mut template := os.open(disk)!
	defer { template.close() }
	data := template.read_bytes(boot_bytes)
	if data.len != boot_bytes {
		return error('could not read the disk boot region')
	}
	compressed := gzip.compress(data)!
	os.write_file_array(os.join_path(boot, 'install-disk.gz'), compressed)!

	live := '${options}    module_path: boot():/boot/initramfs.tar.gz\n'
	install := '    module_path: boot():/boot/install-disk.gz\n    module_cmdline: vinix-install-disk\n'
	os.write_file(os.join_path(boot, 'limine.conf'), 'timeout: 15\nserial: yes\nverbose: yes\n\n' +
		'/Try Vinix (run from initramfs)\n${live}    cmdline: vinix.disk=live${args}\n\n' +
		'/Install Vinix on an empty disk\n${live}${install}    cmdline: vinix.disk=install${args}\n\n' +
		'/Erase a disk and install Vinix\n    comment: Disconnect all drives except the installer and the intended target.\n' +
		'//Confirm erase of the only target disk\n    comment: All partitions and files on the target disk will be lost.\n' +
		'${live}${install}    cmdline: vinix.disk=erase${args}\n\n' +
		'/Install Vinix on an SSD partition (UEFI)\n    comment: Use empty GPT partitions named Vinix Boot and Vinix System.\n' +
		'${live}${install}    cmdline: vinix.disk=install-partition${args}\n\n' +
		'/Install Vinix in a Btrfs subvolume (UEFI)\n    comment: Use Vinix Boot and a Vinix Btrfs partition with a prepared @vinix subvolume.\n' +
		'${live}${install}    cmdline: vinix.disk=install-btrfs${args}\n\n' +
		'/Boot or update a legacy Vinix disk\n${live}    cmdline: vinix.disk=legacy${args}\n\n' +
		'/Install Vinix in the alternate system slot (UEFI)\n    comment: Use empty Vinix Boot B and Vinix System B partitions alongside the existing ext2 pair.\n' +
		'${live}${install}    cmdline: vinix.disk=install-alternate${args}\n')!
}

fn run(args []string, env map[string]string) ! {
	executable := os.find_abs_path_of_executable(args[0])!
	mut process := os.new_process(executable)
	defer { process.close() }
	process.set_args(args[1..])
	process.set_environment(env)
	process.run()
	process.wait()
	if process.code != 0 {
		return error('${args[0]} exited with status ${process.code}')
	}
}

fn seed_gpt(path string) ! {
	mut disk := os.create(path)!
	defer { disk.close() }
	sectors := disklayout.min_disk_bytes / disklayout.sector_bytes
	id := disklayout.Identity{
		disk: disklayout.Guid{ low: 1 }
		bios: disklayout.Guid{ low: 2 }
		esp:  disklayout.Guid{ low: 3 }
		root: disklayout.Guid{ low: 4 }
	}
	table := &disklayout.Table{}
	disklayout.entries(table, sectors, id, true)
	mbr := disklayout.protective_mbr(sectors)
	unsafe { disk.write_full_buffer(&mbr[0], uint(disklayout.sector_bytes))! }
	for backup in [false, true]! {
		hdr := disklayout.header(table, sectors, id.disk, backup)
		disk.seek(i64(disklayout.header_lba(sectors, backup) * disklayout.sector_bytes), .start)!
		unsafe { disk.write_full_buffer(&hdr, uint(sizeof(disklayout.Header)))! }
		disk.seek(i64(disklayout.table_lba(sectors, backup) * disklayout.sector_bytes), .start)!
		unsafe { disk.write_full_buffer(table, uint(sizeof(disklayout.Table)))! }
	}
}
