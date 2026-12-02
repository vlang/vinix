// SPDX-License-Identifier: GPL-2.0-or-later
module installedproof

pub const kernel_artifact = 'kernel/bin/vinix'
pub const sampler_binary = 'tests/native-generators/kernel-sampler'
pub const sampler_source = 'kernel/obj/heap_benchmark.c'
pub const sampler_steps = ['sampler-build', 'sampler-directory', 'sampler-source']

pub fn kernel_files(architecture string) []string {
	mut files := ['receipt.json', 'work/' + kernel_artifact, 'kernel.log']
	if architecture == 'x86_64' {
		files << ['work/' + sampler_binary, 'work/' + sampler_source,
			...sampler_steps.map(it + '.log')]
	}
	return files
}
