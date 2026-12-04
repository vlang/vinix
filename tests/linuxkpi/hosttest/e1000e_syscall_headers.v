// SPDX-License-Identifier: GPL-2.0-only
// Generate only original syscall-number declarations required by x86 headers.
// The caller authenticates the archive against upstream.json before this call.
module hosttest

import strconv

fn e1000e_syscall_header(table string, abis []string, prefix string, filename string) ![]u8 {
	if filename !in ['unistd_64.h', 'unistd_64_x32.h', 'unistd_32_ia32.h']
		|| prefix !in ['', 'x32_', 'ia32_'] {
		return error('Unsupported e1000e syscall header selection')
	}
	guard := '_UAPI_ASM_' + filename.to_upper().replace('.', '_')
	mut lines := ['#ifndef ' + guard, '#define ' + guard, '']
	mut names := map[string]bool{}
	mut previous := i64(-1)
	for raw in table.split_into_lines() {
		line := raw.all_before('#').trim_space()
		if line == '' { continue }
		fields := line.fields()
		if fields.len < 3 || fields.len > 5
			|| !fields[0].bytes().all(it.is_digit())
			|| fields[1] !in ['common', '64', 'x32', 'i386'] {
			return error('Unexpected pinned syscall table row: ' + line)
		}
		if fields[1] !in abis { continue }
		number := strconv.parse_int(fields[0], 10, 32)!
		name := fields[2]
		if number <= previous || name in names || name == ''
			|| !(name[0].is_letter() || name[0] == `_`)
			|| !name.bytes().all(it.is_alnum() || it == `_`) {
			return error('Invalid or repeated pinned syscall declaration: ' + line)
		}
		previous = number
		names[name] = true
		lines << '#define __NR_' + prefix + name + ' ' + fields[0]
	}
	if previous < 0 { return error('No syscalls match the pinned ABI selection') }
	lines << ['', '#ifdef __KERNEL__',
		'#define __NR_' + prefix + 'syscalls ' + (previous + 1).str(),
		'#endif', '', '#endif /* ' + guard + ' */', '']
	return lines.join('\n').bytes()
}

pub fn e1000e_unistd64_inputs(archive string, release string) !map[string][]u8 {
	base := 'arch/x86/entry/syscalls/'
	files := [base + 'Makefile', base + 'syscall_64.tbl',
		base + 'syscall_32.tbl', 'scripts/syscallhdr.sh']
	archive_prefix := release + '/'
	members := archive_members(archive, files.map(archive_prefix + it))!
	mut result := map[string][]u8{}
	for file in files {
		result[file] = members[archive_prefix + file] or {
			return error('Missing original syscall generation input: ' + file)
		}
	}
	kbuild := result[base + 'Makefile'].bytestr()
	// These are the actual three headers included by x86 asm/unistd.h,
	// including compatibility-number metadata even with compat ABIs disabled.
	for selection in [
		'$(uapi)/unistd_64.h: abis := common,64',
		'$(out)/unistd_64_x32.h: abis := x32',
		'$(out)/unistd_64_x32.h: prefix := x32_',
		'$(out)/unistd_32_ia32.h: abis := i386',
		'$(out)/unistd_32_ia32.h: prefix := ia32_',
	] {
		if selection !in kbuild.split_into_lines() {
			return error('Pinned x86 syscall generation selection changed: ' + selection)
		}
	}
	if !kbuild.contains('$(syshdr) --abis $(abis) --emit-nr') {
		return error('Pinned x86 syscall-count generation changed')
	}
	table64 := result[base + 'syscall_64.tbl'].bytestr()
	table32 := result[base + 'syscall_32.tbl'].bytestr()
	result['include/asm/unistd_64.h'] =
		e1000e_syscall_header(table64, ['common', '64'], '', 'unistd_64.h')!
	result['include/asm/unistd_64_x32.h'] =
		e1000e_syscall_header(table64, ['x32'], 'x32_', 'unistd_64_x32.h')!
	result['include/asm/unistd_32_ia32.h'] =
		e1000e_syscall_header(table32, ['i386'], 'ia32_', 'unistd_32_ia32.h')!
	return result
}
