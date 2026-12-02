// SPDX-License-Identifier: GPL-2.0-or-later
module linuxkpi

import x86.msr

@[export: 'vinix_linuxkpi_read_msr']
fn read_msr(index u32) u64 {
	return msr.rdmsr(index)
}

@[export: 'vinix_linuxkpi_write_msr']
fn write_msr(index u32, value u64) {
	msr.wrmsr(index, value)
}
