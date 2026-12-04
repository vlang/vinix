// SPDX-License-Identifier: GPL-2.0-or-later
module hosttest

import os

pub enum DriverHeader {
	elf
	mm
	ioprio
	sock
	swap
}

pub fn (kind DriverHeader) source_path() string {
	return match kind {
		.elf { 'arch/x86/include/asm/elf.h' }
		.mm { 'include/linux/mm.h' }
		.ioprio { 'include/linux/ioprio.h' }
		.sock { 'include/net/sock.h' }
		.swap { 'include/linux/swap.h' }
	}
}

// Import the pinned public headers while leaving native task ELF, address
// space, socket fragments and reclaim operations unresolved until owned.
// Original records and every byte outside the selected inlines are retained.
pub fn generate_driver_header(kind DriverHeader, input_arg string, output_arg string) ! {
	input := resolve_path(input_arg)!
	output := resolve_path(output_arg)!
	suffix := '/' + kind.source_path()
	if !input.ends_with(suffix) {
		return error('Expected the pinned source path ' + suffix)
	}
	if inside_import(output, input.trim_string_right(suffix))
		|| inside_import(output, resolve_path(upstream_default())!) {
		return error('Compatibility output must be outside the Linux import')
	}
	before := bounds_file_state(input)!
	if os.exists(output) {
		state := bounds_file_state(output)!
		if state['st_dev']! == before['st_dev']! && state['st_ino']! == before['st_ino']! {
			return error('Compatibility output aliases the Linux input')
		}
	}
	expected := match kind {
		.elf { 'fcc1c97bf331e66d0e3c69e3b4267d990d63f87b822637741844b689685919aa' }
		.mm { 'd8099984661c784a083cfc39eed0e4cd517045414326eee3a15d942e6799621f' }
		.ioprio { '502b3e20d7488e6c7ab26416e49c7ae3ebf3f29aa4b15a2d4146f719e2432a4d' }
		.sock { 'df1a3980ced9e62fc81ee56f3812705beafb6955073b7e90cad3854d847ebb99' }
		.swap { '7ce1d6a14fb249efd5912e2c714c2522b9c3244c1ea374c3e31ce805fc39d23e' }
	}
	original := os.read_file(input)!
	if text_sha(original) != expected {
		return error('SHA256 mismatch for Linux ' + kind.source_path())
	}
	mut prefix := '/* Generated from pinned Linux; native implementations are required at link time. */\n'
	if kind == .elf {
		prefix += 'struct thread_struct;\nstruct pt_regs;\n'
	}
	signatures := match kind {
		.elf {
			{ 'elf_common_init': 'extern void elf_common_init(struct thread_struct *t,\n\t\t\t\t   struct pt_regs *regs, const u16 ds);' }
		}
		.mm { { 'vma_is_foreign': 'extern bool vma_is_foreign(struct vm_area_struct *vma);' } }
		.ioprio { { 'task_nice_ioclass': 'extern int task_nice_ioclass(struct task_struct *task);' } }
		.sock { { 'sk_page_frag': 'extern struct page_frag *sk_page_frag(struct sock *sk);' } }
		.swap { { 'mm_account_reclaimed_pages': 'extern void mm_account_reclaimed_pages(unsigned long pages);' } }
	}
	generated := native_inline_declarations(original, prefix, signatures)!
	if bounds_file_state(input)! != before || sha(input)! != expected {
		return error('Linux source changed during compatibility header generation')
	}
	bounds_publish(output, generated.header.bytes())!
}
