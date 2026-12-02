// SPDX-License-Identifier: GPL-2.0-or-later
module installedproof

pub const userland_source = '/usr/share/vinix-installed-development/userland'
pub const userland_plan = '/usr/share/vinix-installed-development/userland-plan.json'
pub const userland_output = '/home/developer/userland-build'
pub const userland_utilities = ['chsh', 'fetch', 'mount', 'lscpu']
pub const userland_programs = ['chsh', 'fetch', 'mount', 'lscpu', 'vinix-init', 'vinix-package']

pub struct UserlandProbe {
pub:
	step string
	program string
	args []string
	expected string
}

pub fn userland_probes(architecture string) []UserlandProbe {
	mut probes := []UserlandProbe{cap: 7}
	for name in userland_utilities {
		probes << UserlandProbe{'version-' + name, name, ['--version'], name + ' from util-vinix\n'}
	}
	probes << UserlandProbe{'version-init', 'vinix-init', ['--version'], 'init from Vinix\n'}
	probes << UserlandProbe{'capabilities-package', 'vinix-package', ['capabilities'], '"package_formats":[1]'}
	probes << UserlandProbe{'inspect-lscpu', 'lscpu', [], 'Architecture:     ${architecture}\n'}
	return probes
}

pub fn userland_files(architecture string) []string {
	return ['receipt.json', ...userland_programs.map('work/' + it),
		...userland_programs.map('compile-' + it + '.log'),
		...userland_probes(architecture).map(it.step + '.log')]
}
