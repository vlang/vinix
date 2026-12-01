// SPDX-License-Identifier: GPL-2.0-or-later
module devcore

fn test_kernel_arch_preserves_positional_path_names() {
	for name in ['aarch64', 'x86_64'] {
		operands := [name, 'output']
		architecture, args := kernel_arch_option(operands)!
		assert architecture == 'aarch64'
		assert args == operands
	}
}

fn test_kernel_arch_option_is_explicit() {
	architecture, args := kernel_arch_option(['--arch', 'x86_64', 'aarch64', 'output'])!
	assert architecture == 'x86_64'
	assert args == ['aarch64', 'output']
	for invalid in [['--arch'], ['--arch', 'amd64', 'source']] {
		kernel_arch_option(invalid) or { continue }
		assert false, 'invalid architecture was accepted'
	}
}
