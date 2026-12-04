// SPDX-License-Identifier: GPL-2.0-only
module hosttest

fn test_e1000e_syscall_headers_preserve_selection_prefix_and_count() {
	table := '# selected ABI rows can contain numeric gaps\n' +
		'0 common read sys_read\n2 64 open sys_open\n' +
		'512 x32 rt_sigaction compat_sys_rt_sigaction\n'
	native := e1000e_syscall_header(table, ['common', '64'], '', 'unistd_64.h') or {
		assert false, err.msg()
		return
	}
	assert native.bytestr() == '#ifndef _UAPI_ASM_UNISTD_64_H\n' +
		'#define _UAPI_ASM_UNISTD_64_H\n\n#define __NR_read 0\n' +
		'#define __NR_open 2\n\n#ifdef __KERNEL__\n#define __NR_syscalls 3\n' +
		'#endif\n\n#endif /* _UAPI_ASM_UNISTD_64_H */\n'
	compat := e1000e_syscall_header(table, ['x32'], 'x32_', 'unistd_64_x32.h') or {
		assert false, err.msg()
		return
	}
	assert compat.bytestr().contains('#define __NR_x32_rt_sigaction 512\n')
	assert compat.bytestr().contains('#define __NR_x32_syscalls 513\n')
	assert !compat.bytestr().contains('__NR_x32_read')
	ia32 := e1000e_syscall_header('0 i386 restart_syscall sys_restart_syscall\n',
		['i386'], 'ia32_', 'unistd_32_ia32.h') or {
		assert false, err.msg()
		return
	}
	assert ia32.bytestr().contains('#define __NR_ia32_restart_syscall 0\n')
	assert ia32.bytestr().contains('#define __NR_ia32_syscalls 1\n')
}

fn test_e1000e_syscall_headers_reject_ambiguous_or_invalid_inputs() {
	for table in ['0 common read\n0 64 open\n',
		'0 common read\n1 64 read\n', '0 common bad-name\n',
		'2 common open\n1 common write\n', '0 x32 read\n',
		'not-a-number common read\n'] {
		if _ := e1000e_syscall_header(table, ['common', '64'], '', 'unistd_64.h') {
			assert false, 'Unexpected acceptance: ' + table
		}
	}
}
