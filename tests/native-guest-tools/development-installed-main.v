// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import json2
import os
import tests.development.installedproof
import tools.development.devcore
import tools.development.sourcecore
import tools.packages.pkgcore

const guest_fixture = '/usr/share/vinix-installed-development'
const guest_output = '/home/developer/lscpu-build'
const kernel_output = '/home/developer/kernel-build'
const guest_recipe = guest_fixture + '/' + installedproof.recipe
const usage = 'Usage: development-installed-main [--arch arm64|amd64] [--package NATIVE_CLI CLI_SHA256 | --kernel KERNEL_PLAN PLAN_SHA256 | --desktop | --desktop-seat | --userland] BASE_ISO ISO_SHA256 SDK_ARCHIVE SDK_SHA256 SOURCE_REVISION QMP_CLIENT NEW_STATE'

enum DesktopQualification {
	none
	readback
	seat
}

fn command(argv []string, log string) ! {
	result := os.exec(argv)
	os.write_file(log, result.output)!
	if result.exit_code != 0 {
		return error('${argv[0]} failed with status ${result.exit_code}. See ${log}')
	}
}

fn executable(name string, variable string) !string {
	selected := os.getenv_opt(variable) or { name }
	return os.find_abs_path_of_executable(selected)!
}

fn pin(root string, path string) !devcore.Pin {
	return devcore.Pin{path, devcore.file_hash(root + path)!}
}

fn write_package_recipe(root string, architecture string) ! {
	recipe := root + guest_recipe
	os.write_file(recipe, json2.encode(pkgcore.Package{
		id:           installedproof.package_id
		version:      installedproof.package_version
		architecture: architecture
		name:         'Native lscpu fixture'
		license:      'GPL-2.0-or-later'
		kind:         'native'
		entrypoint:   installedproof.entrypoint
		permissions:  ['files']
	}) + '\n')!
	os.chmod(recipe, 0o644)!
}

fn package_steps(executable string, architecture string) []devcore.BuildStep {
	manifest := installedproof.manifest(architecture)
	return [
		devcore.BuildStep{
			name: 'prepare-payload'
			argv: ['{busybox}', 'mkdir', '-p', os.dir(installedproof.payload)]
		},
		devcore.BuildStep{
			name:      'copy-payload'
			argv:      ['{busybox}', 'cp', 'lscpu', installedproof.payload]
			artifacts: [installedproof.payload]
		},
		devcore.BuildStep{
			name:      'pack-package'
			argv:      [executable, 'pack', guest_recipe, 'payload', 'repository']
			artifacts: ['repository/' + manifest]
		},
		devcore.BuildStep{
			name:      'archive-package'
			argv:      ['{busybox}', 'tar', '-cf', installedproof.archive, '-C', 'repository',
				manifest, 'objects']
			artifacts: [installedproof.archive]
		},
	]
}

fn write_plan(root string, arch string, packaging bool) !devcore.BuildPlan {
	v_args := ['{v}', '-cc', '{gcc}', '-gc', 'none', '-d', 'no_backtrace']
	project := guest_fixture + '/lscpu'
	mut tools := {
		'v':   pin(root, '/usr/lib/vlang/v')!
		'gcc': pin(root, '/usr/bin/gcc')!
	}
	mut inputs := [pin(root, '/usr/bin/vinix-build')!, pin(root, '/bin/busybox')!]
	mut steps := [
		devcore.BuildStep{ name: 'test', argv: [...v_args, '-stats', 'armcpu/info_test.v'] },
		devcore.BuildStep{ name: 'compile', argv: [...v_args, '-o', 'lscpu', '.'], artifacts: ['lscpu'] },
		devcore.BuildStep{ name: 'run', argv: ['{work}/lscpu'] },
	]
	if packaging {
		architecture := package_arch(arch)
		write_package_recipe(root, architecture)!
		inputs << pin(root, guest_recipe)!
		tools['package'] = pin(root, installedproof.package_cli)!
		tools['busybox'] = pin(root, '/bin/busybox')!
		steps << package_steps('{package}', architecture)
	}
	plan := devcore.BuildPlan{
		source:          devcore.Pin{project, devcore.tree_hash(root + project)!}
		inputs:          inputs
		tools:           tools
		epoch:           1700000000
		timeout_seconds: 360
		steps:           steps
	}
	path := root + guest_fixture + '/plan.json'
	os.write_file(path, json2.encode(plan, prettify: true) + '\n')!
	os.chmod(path, 0o644)!
	return plan
}

fn write_userland_plan(root string, repo string, revision string, arch string) !devcore.BuildPlan {
	architecture := package_arch(arch)
	project := root + installedproof.userland_source
	os.mkdir(project, mode: 0o755)!
	os.chmod(project, 0o755)!
	sourcecore.export_native_userland(repo, revision, project)!
	os.write_file(project + '/SOURCE_REVISION', revision + '\n')!
	os.chmod(project + '/SOURCE_REVISION', 0o644)!
	write_package_recipe(root, architecture)!
	mut inputs := [pin(root, '/usr/bin/vinix-build')!, pin(root, guest_recipe)!,
		pin(root, '/usr/lib/libc.a')!, pin(root, '/usr/lib/Scrt1.o')!,
		pin(root, '/usr/lib/crti.o')!, pin(root, '/usr/lib/crtn.o')!]
	for path in ['/usr/lib/vlang', '/usr/libexec/gcc', '/usr/lib/gcc', '/usr/include', '/lib',
		'/usr/${architecture}-alpine-linux-musl/bin'] {
		inputs << devcore.Pin{path, devcore.tree_hash(root + path)!}
	}
	v_args := ['{v}', '-nocache', '-no-retry-compilation', '-no-parallel', '-no-memory-limit',
		'-musl', '-gc', 'none', '-cc', '{gcc}', '-arch', arch]
	mut steps := []devcore.BuildStep{}
	for name in installedproof.userland_utilities {
		steps << devcore.BuildStep{
			name: 'compile-' + name
			argv: [...v_args, '-os', 'vinix', '-o', '{work}/' + name, '{work}/util-vinix/' + name]
			artifacts: [name]
		}
	}
	steps << devcore.BuildStep{
		name: 'compile-vinix-init'
		argv: [...v_args, '-os', 'vinix', '-o', '{work}/vinix-init', '{work}/init']
		artifacts: ['vinix-init']
	}
	steps << devcore.BuildStep{
		name: 'compile-vinix-package'
		argv: [...v_args, '-os', 'linux', '-path', sourcecore.native_package_module_path('{work}'),
			'-o', '{work}/vinix-package', '{work}/tools/packages/main.v']
		artifacts: ['vinix-package']
	}
	for probe in installedproof.userland_probes(architecture) {
		steps << devcore.BuildStep{ name: probe.step, argv: ['{work}/' + probe.program, ...probe.args] }
	}
	steps << package_steps('{work}/vinix-package', architecture)
	plan := devcore.BuildPlan{
		source: devcore.Pin{installedproof.userland_source, devcore.tree_hash(project)!}
		inputs: inputs
		tools: {
			'v': pin(root, '/usr/lib/vlang/v')!
			'gcc': pin(root, '/usr/bin/gcc')!
			'busybox': pin(root, '/bin/busybox')!
		}
		epoch: 1700000000
		// The full package CLI's native GCC stage needs a longer budget under x86 TCG.
		timeout_seconds: if architecture == 'x86_64' { 2400 } else { 600 }
		environment: { 'VJOBS': '1', 'V_C_ERROR_BUG_REPORT_DISABLED': '1' }
		steps: steps
	}
	path := root + installedproof.userland_plan
	os.write_file(path, json2.encode(plan, prettify: true) + '\n')!
	os.chmod(path, 0o644)!
	return plan
}

fn provision_desktop_account(root string) ! {
	for path, row in {
		'/etc/passwd': 'developer:x:1000:1000:Development fixture:/home/developer:/bin/sh'
		'/etc/group': 'developer:x:1000:'
		'/etc/shadow': 'developer:*:0:0:99999:7:::'
	} {
		path_on_disk := root + path
		contents := os.read_file(path_on_disk)!
		for line in contents.split_into_lines() {
			fields := line.split(':')
			if fields[0] == 'developer' || (path != '/etc/shadow' && fields.len > 2 && fields[2] == '1000') {
				return error('the desktop SDK already uses the fixture account name or ID in ' + path)
			}
		}
		os.write_file(path_on_disk, contents.trim_right('\n') + '\n' + row + '\n')!
	}
	path := root + installedproof.desktop_seat_fixture
	os.write_file(path, '')!
	os.chmod(path, 0o644)!
}

fn write_desktop_plan(root string, revision string, desktop DesktopQualification) !devcore.BuildPlan {
	source := installedproof.desktop_source
	if os.read_file(root + source + '/SOURCE_REVISION')!.trim_space() != revision {
		return error('the desktop SDK source revision must match the requested Git commit')
	}
	for name in ['desktop/main.v', 'desktop/gpu-present-soft.c', 'vmodules/ui2/v.mod'] {
		if !os.is_file(root + source + '/' + name) { return error('desktop SDK is missing ' + name) }
	}
	mut inputs := [pin(root, '/usr/bin/vinix-build')!, pin(root, '/bin/busybox')!,
		pin(root, '/usr/lib/vlang/VERSION')!, pin(root, '/usr/lib/libc.a')!]
	if desktop == .seat {
		provision_desktop_account(root)!
		inputs << pin(root, installedproof.desktop_launcher)!
	}
	plan := devcore.BuildPlan{
		source: devcore.Pin{source, devcore.tree_hash(root + source)!}
		tools: {
			'helper': pin(root, installedproof.desktop_builder)!
			'v':      pin(root, '/usr/lib/vlang/v')!
			'tcc':    pin(root, '/usr/bin/tcc')!
		}
		inputs: inputs
		epoch: 1700000000
		timeout_seconds: 3600
		environment: {
			'VINIX_DESKTOP_V_COMPILER': '{v}'
			'VINIX_DESKTOP_HOME_DEV':   '{output}/home'
			'VINIX_DESKTOP_V3CACHE':   '{output}/v3'
		}
		steps: [devcore.BuildStep{
			name: 'compile'
			argv: ['{helper}', '--no-reload', '--source={work}/desktop', '--modules={work}/vmodules',
				'--output={work}/vinix-desktop']
			artifacts: ['vinix-desktop']
		}]
	}
	path := root + guest_fixture + '/desktop-plan.json'
	os.write_file(path, json2.encode(plan, prettify: true) + '\n')!
	os.chmod(path, 0o644)!
	return plan
}

fn package_arch(arch string) string {
	return if arch == 'amd64' { 'x86_64' } else { 'aarch64' }
}

fn require_elf(path string, arch string) ! {
	mut elf := os.open(path)!
	defer { elf.close() }
	header := elf.read_bytes_at(20, 0)
	machine := if arch == 'amd64' { u8(62) } else { u8(183) }
	if header.len != 20 || header[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
		|| header[18..20] != [machine, 0] {
		return error('${path} does not have the expected ${arch} ELF header')
	}
}

fn install_kernel_plan(root string, revision string, input devcore.Pin, architecture string) !devcore.BuildPlan {
	text := os.read_file(input.path)!
	if sha256.hexhash(text) != input.sha256 { return error('kernel plan changed while reading') }
	plan := json2.decode[devcore.BuildPlan](text, strict: true)!
	x86 := architecture == 'x86_64'
	mut steps := []string{}
	if x86 { steps << installedproof.sampler_steps }
	steps << 'kernel'
	if plan.schema != 1 || plan.source.path != '/source' || plan.steps.map(it.name) != steps {
		return error('expected the native ${architecture} kernel build plan')
	}
	kernel := plan.steps.last()
	if kernel.directory != 'kernel' || kernel.artifacts != [installedproof.kernel_artifact]
		|| kernel.argv.filter(it.starts_with('ARCH=')) != ['ARCH=' + architecture] {
		return error('expected the native ${architecture} kernel build step')
	}
	if x86 && (plan.steps[0].artifacts != [installedproof.sampler_binary]
		|| plan.steps[1].artifacts.len != 0 || plan.steps[2].artifacts != [installedproof.sampler_source]) {
		return error('expected the native x86-64 sampler artifacts')
	}
	if os.read_file(root + '/source/SOURCE_REVISION')!.trim_space() != revision
		|| devcore.tree_hash(root + '/source')! != plan.source.sha256 {
		return error('kernel source archive differs from the plan or source revision')
	}
	path := root + guest_fixture + '/kernel-plan.json'
	os.write_file(path, text)!
	os.chmod(path, 0o644)!
	return plan
}

fn prepare(args []string, state string, repo string, v string, arch string, package_input devcore.Pin, kernel_input devcore.Pin, desktop DesktopQualification, userland bool) !devcore.BuildPlan {
	iso := os.real_path(args[0])
	sdk := os.real_path(args[2])
	for input in [devcore.Pin{iso, args[1]}, devcore.Pin{sdk, args[3]}] {
		devcore.verify(input)!
	}
	if package_input.path != '' {
		devcore.verify(package_input)!
		require_elf(package_input.path, arch)!
	}
	root := state + '/rootfs'
	os.mkdir(root)!
	mut archive_args := ['bsdtar', '-xpf', sdk, '-C', root, '--exclude=./sbin/init']
	if kernel_input.path == '' { archive_args << ['--exclude=./source', '--exclude=./source.sha256'] }
	command(archive_args, state + '/extract-sdk.log')!
	os.mkdir_all(root + guest_fixture)!
	os.chmod(root + guest_fixture, 0o755)!
	revision := os.exec(['git', '-C', repo, 'rev-parse', '--verify', args[4] + '^{commit}'])
	if revision.exit_code != 0 || revision.output.trim_space() != args[4] {
		return error('supply the full Git commit ID for the build source')
	}
	plan := if kernel_input.path != '' {
		install_kernel_plan(root, args[4], kernel_input, package_arch(arch))!
	} else if desktop != .none {
		write_desktop_plan(root, args[4], desktop)!
	} else if userland {
		write_userland_plan(root, repo, args[4], arch)!
	} else {
		project := root + guest_fixture + '/lscpu'
		os.mkdir(project, mode: 0o755)!
		os.chmod(project, 0o755)!
		source := state + '/lscpu-source.tar'
		command(['git', '-C', repo, '-c', 'tar.umask=0022', 'archive', '--format=tar',
			'--output=' + source, args[4] + ':util-vinix/lscpu'], state + '/git-archive.log')!
		command(['bsdtar', '-xpf', source, '-C', project], state + '/extract-project.log')!
		if package_input.path != '' {
			target := root + installedproof.package_cli
			os.cp(package_input.path, target)!
			os.chmod(target, 0o755)!
			devcore.verify(devcore.Pin{target, package_input.sha256})!
		}
		write_plan(root, arch, package_input.path != '')!
	}

	init_source := repo + '/tests/development/installedguest/main.v'
	init_c := state + '/init.c'
	cc := if arch == 'amd64' {
		executable('x86_64-linux-musl-gcc', 'CC_AMD64')!
	} else {
		executable('aarch64-linux-musl-gcc', 'CC_AARCH64')!
	}
	command([v, '-os', 'linux', '-arch', arch, '-path', '@vlib|@vmodules|' + repo + '|' + repo +
		'/tests/kernel-gaps', '-gc', 'none', '-d', 'no_backtrace', '-d', 'no_segfault_handler',
		'-o', init_c, init_source], state + '/generate-init.log')!
	init := root + '/sbin/init'
	runtime := os.dir(os.real_path(v)) + '/vlib/os/execute_capture_nix.c'
	objects := if os.is_file(runtime) { [init_c, runtime] } else { [init_c] }
	command([cc, '-static', '-O1', '-D_GNU_SOURCE', '-fpermissive', '-o', init, ...objects, '-lm',
		'-lpthread'], state + '/build-init.log')!
	os.chmod(init, 0o755)!

	archive := state + '/fixture.tar.gz'
	os.setenv('COPYFILE_DISABLE', '1', true)
	command(['bsdtar', '--format=ustar', '--uid=0', '--gid=0', '--uname=root', '--gname=root',
		'-czf', archive, '-C', root, '.'], state + '/build-archive.log')!
	command(['xorriso', '-return_with', 'FAILURE', '32', '-indev', iso, '-outdev',
		state + '/fixture.iso', '-map', archive, '/boot/initramfs.tar.gz', '-boot_image', 'any',
		'replay'], state + '/build-iso.log')!
	qmp := os.real_path(args[5])
	os.write_file(state + '/inputs.json', json2.encode({
		'architecture':                arch
		'workload':                    if desktop == .seat { 'desktop-seat' } else if desktop == .readback { 'desktop' } else if kernel_input.path != '' { 'kernel' } else if userland { 'userland' } else { 'lscpu' }
		'package_cli_path':            package_input.path
		'package_cli_sha256':          package_input.sha256
		'kernel_plan_path':             kernel_input.path
		'kernel_plan_sha256':           kernel_input.sha256
		'source_revision':             args[4]
		'base_iso_sha256':             args[1]
		'sdk_sha256':                  args[3]
		'fixture_iso_sha256':          devcore.file_hash(state + '/fixture.iso')!
		'fixture_archive_sha256':      devcore.file_hash(archive)!
		'fixture_init_sha256':         devcore.file_hash(init)!
		'fixture_controller_sha256':   devcore.file_hash(@FILE)!
		'fixture_guest_source_sha256': devcore.file_hash(init_source)!
		'package_proof_source_sha256': devcore.file_hash(repo + '/tests/development/installedproof/package.v')!
		'qmp_sha256':                  devcore.file_hash(qmp)!
		'host_v_sha256':               devcore.file_hash(v)!
		'cross_gcc_sha256':            devcore.file_hash(cc)!
	}) + '\n')!
	if userland {
		os.write_file(state + '/userland-proof-source.sha256',
			devcore.file_hash(repo + '/tests/development/installedproof/userland.v')! + '\n')!
	}
	return plan
}

fn prepare_debugfs_view(partition string) ! {
	// VJFS has the ext2 inode and directory layout and its own superblock
	// signature. Present the primary superblock as ext2 in the scratch copy
	// of a volume the guest has already synced and shut down.
	magic_offset := u64(1024 + 56)
	mut file := os.open_file(partition, 'r+')!
	defer { file.close() }
	if file.read_bytes_at(2, magic_offset) != [u8(0x56), 0x4a] {
		return error('expected a VJFS superblock in the installed system partition')
	}
	file.seek(i64(magic_offset), .start)!
	file.write([u8(0x53), 0xef])!
}

fn dump_artifact(debugfs string, partition string, output string, name string, file string) !string {
	from := output + '/' + name
	os.mkdir_all(os.dir(file))!
	command([debugfs, '-R', 'dump "${from}" "${file}"', partition], file + '.extract.log')!
	return devcore.file_hash(file)
}

fn verify_package(evidence string, architecture string, artifacts map[string]string) ! {
	digest := artifacts['work/lscpu']
	manifest := installedproof.manifest(architecture)
	object := installedproof.object(digest)
	text := os.read_file(evidence + '/package/repository/' + manifest)!
	p := json2.decode[pkgcore.Package](text, strict: true)!
	p.validate()!
	if p.id != installedproof.package_id || p.version != installedproof.package_version
		|| p.architecture != architecture || p.kind != 'native' || p.entrypoint != installedproof.entrypoint
		|| p.files != [pkgcore.Payload{
			path:       installedproof.entrypoint
			sha256:     digest
			bytes:      os.file_size(evidence + '/lscpu')
			executable: true
		}]
		|| artifacts['work/' + installedproof.payload] != digest
		|| artifacts['work/repository/' + object] != digest {
		return error('installed package does not describe the exact built lscpu')
	}
	installedproof.verify_archive(['bsdtar'], evidence + '/package/' + installedproof.archive,
		{
			manifest: sha256.hexhash(text)
			object:   digest
		})!
}

fn partition_start(disk string, index string, log string) !u64 {
	command(['sgdisk', '-i', index, disk], log)!
	geometry := os.read_file(log)!
	first := geometry.split_into_lines().filter(it.starts_with('First sector: '))
	if first.len != 1 { return error('cannot read partition ${index} offset') }
	sector := first[0].all_after('First sector: ').all_before(' ').u64()
	if sector == 0 || sector % 2048 != 0 { return error('expected a MiB-aligned partition') }
	return sector
}

fn export_evidence(state string, plan devcore.BuildPlan, arch string, kernel bool, desktop DesktopQualification) ! {
	vm := state + '/vm'
	evidence := state + '/evidence'
	for character in ['"', '\\', '\n', '\r'] {
		if evidence.contains(character) {
			return error('unsupported path for debugfs: ${evidence}')
		}
	}
	os.mkdir(evidence)!
	disk := vm + '/target.img'
	partition := state + '/system.raw'
	sector := partition_start(disk, '8', evidence + '/partition.txt')!
	defer { os.rm(partition) or {} }
	command(['dd', 'if=' + disk, 'of=' + partition, 'bs=1048576', 'skip=${sector / 2048}', 'conv=sparse'], evidence + '/partition-copy.log')!
	prepare_debugfs_view(partition)!
	debugfs := executable('debugfs', 'VINIX_DEBUGFS')!
	mut artifacts := map[string]string{}
	userland := plan.source.path == installedproof.userland_source
	output := if desktop != .none { installedproof.desktop_output } else if kernel { kernel_output }
		else if userland { installedproof.userland_output } else { guest_output }
	mut proof_files := if desktop != .none { installedproof.desktop_files.clone()
		} else if kernel { installedproof.kernel_files(package_arch(arch))
		} else if userland { installedproof.userland_files(package_arch(arch))
		} else { ['receipt.json', 'work/lscpu', 'test.log', 'compile.log', 'run.log'] }
	for name in [...proof_files, 'persisted.sha256'] {
		artifacts[name] = dump_artifact(debugfs, partition, output, name, evidence + '/' + os.file_name(name))!
	}
	if userland || 'package' in plan.tools {
		for name in installedproof.package_files(package_arch(arch), artifacts['work/lscpu']) {
			relative := name.trim_string_left('work/')
			artifacts[name] = dump_artifact(debugfs, partition, output, name, evidence + '/package/' + relative)!
			proof_files << name
		}
		verify_package(evidence, package_arch(arch), artifacts)!
	}
	plan_path := if userland { installedproof.userland_plan } else { guest_fixture +
		if desktop != .none { '/desktop-plan.json' } else if kernel { '/kernel-plan.json' } else { '/plan.json' } }
	plan_text := os.read_file(state + '/rootfs' + plan_path)!
	os.write_file(evidence + '/plan.json', plan_text)!
	receipt := json2.decode[devcore.BuildReceipt](os.read_file(evidence + '/receipt.json')!,
		strict: true
	)!
	if receipt.uid != 1000 || receipt.kernel != 'Vinix' || !receipt.complete || receipt.epoch != plan.epoch
		|| receipt.plan_sha256 != sha256.hexhash(plan_text) || receipt.source != plan.source
		|| receipt.tools != plan.tools || receipt.inputs != plan.inputs
		|| receipt.steps.map(it.name) != plan.steps.map(it.name)
		|| receipt.steps.any(it.exit_code != 0) {
		return error('unexpected installed development build receipt')
	}
	for i, step in receipt.steps {
		if step.artifacts.keys().sorted() != plan.steps[i].artifacts.sorted() {
			return error('unexpected installed build artifacts from ' + step.name)
		}
		for name, digest in step.artifacts {
			if artifacts['work/' + name] != digest {
				return error('installed build artifact differs from its receipt: ' + name)
			}
		}
	}
	persisted := os.read_file(evidence + '/persisted.sha256')!
	proof := proof_files.map(artifacts[it] + '  ' + it).join('\n') + '\n'
	if persisted != proof { return error('extracted files differ from the cold boot verification') }
	if desktop != .none {
		require_elf(evidence + '/vinix-desktop', arch)!
		if desktop == .seat {
			log := os.read_file(vm + '/disk-desktop-seat.log')!
			if !log.contains(installedproof.desktop_painted + ' ' + artifacts['work/vinix-desktop']) {
				return error('the verified desktop did not paint after the cold boot')
			}
		}
		return
	}
	if kernel {
		require_elf(evidence + '/vinix', arch)!
		if arch == 'amd64' {
			require_elf(evidence + '/' + os.file_name(installedproof.sampler_binary), arch)!
		}
		return
	}
	if userland {
		for name in installedproof.userland_programs { require_elf(evidence + '/' + name, arch)! }
		for probe in installedproof.userland_probes(package_arch(arch)) {
			if !os.read_file(evidence + '/' + probe.step + '.log')!.contains(probe.expected) {
				return error('unexpected installed output from ' + probe.step)
			}
		}
		return
	}
	tests := os.read_file(evidence + '/test.log')!
	run := os.read_file(evidence + '/run.log')!
	if !tests.contains('4 passed, 4 total') || !run.contains('CPU Count:        2\n') {
		return error('unexpected lscpu parser test or run result')
	}
	require_elf(evidence + '/lscpu', arch)!
}

fn boot_candidate(state string, runner string, qmp string, arch string) ! {
	evidence := state + '/evidence'
	disk := state + '/vm/target.img'
	candidate := state + '/candidate.img'
	kernel := evidence + '/vinix'
	digest := devcore.file_hash(kernel)!
	readelf := if arch == 'amd64' {
		executable('x86_64-linux-musl-readelf', 'READELF_AMD64')!
	} else {
		executable('aarch64-linux-musl-readelf', 'READELF_AARCH64')!
	}
	command([readelf, '-SW', kernel], evidence + '/kernel-sections.txt')!
	sections := os.read_file(evidence + '/kernel-sections.txt')!
	for name in ['.debug_info', '.debug_line', '.symtab'] {
		if !sections.split_any(' \t\n').contains(name) {
			return error('native installed kernel is missing ' + name)
		}
	}
	command(['dd', 'if=' + disk, 'of=' + candidate, 'bs=1048576', 'conv=sparse'], evidence + '/candidate-copy.log')!
	sector := partition_start(candidate, '4', evidence + '/candidate-esp.txt')!
	image := '${candidate}@@${sector * 512}'
	command(['mcopy', '-i', image, '::/limine.conf', evidence + '/candidate-limine.conf'], evidence + '/candidate-config.log')!
	config := os.read_file(evidence + '/candidate-limine.conf')!
	if !config.split_into_lines().any(it.trim_space() == 'kernel_path: boot():/boot/vinix') {
		return error('installed boot entry does not load /boot/vinix')
	}
	command(['mcopy', '-o', '-i', image, kernel, '::/boot/vinix'], evidence + '/candidate-install.log')!
	readback := evidence + '/candidate-esp-elf'
	command(['mcopy', '-i', image, '::/boot/vinix', readback], evidence + '/candidate-readback.log')!
	devcore.verify(devcore.Pin{readback, digest})!
	boot_state := state + '/candidate-boot'
	command([runner, '--verify-development-disk', arch, candidate, qmp, boot_state], evidence + '/candidate-boot.log')!
	log := os.read_file(boot_state + '/disk-verify.log')!
	if !log.contains('VINIX INSTALLED DEVELOPMENT: KERNEL ${digest}') {
		return error('candidate did not verify the installed build artifact')
	}
	os.write_file(evidence + '/candidate.sha256', '${digest}  candidate-esp-elf\n${digest}  vinix\n')!
}

fn qualify(arguments []string) ! {
	mut arch := 'arm64'
	mut package_input := devcore.Pin{}
	mut kernel_input := devcore.Pin{}
	mut desktop := DesktopQualification.none
	mut userland := false
	mut args := arguments.clone()
	if args.len > 0 && args[0] == '--arch' {
		if args.len < 2 || args[1] !in ['arm64', 'amd64'] { return error(usage) }
		arch = args[1]
		args = args[2..]
	}
	if args.len > 0 && args[0] == '--package' {
		if args.len < 3 || args[1] == '' { return error(usage) }
		package_input = devcore.Pin{os.real_path(args[1]), args[2]}
		args = args[3..]
	} else if args.len > 0 && args[0] == '--kernel' {
		if args.len < 3 || args[1] == '' { return error(usage) }
		kernel_input = devcore.Pin{os.real_path(args[1]), args[2]}
		devcore.verify(kernel_input)!
		args = args[3..]
	} else if args.len > 0 && args[0] in ['--desktop', '--desktop-seat'] {
		if arch != 'arm64' { return error(usage) }
		desktop = if args[0] == '--desktop-seat' { .seat } else { .readback }
		args = args[1..]
	} else if args.len > 0 && args[0] == '--userland' {
		userland = true
		args = args[1..]
	}
	if args.len != 7 { return error(usage) }
	state := os.abs_path(args[6])
	devcore.fresh_directory(state)!
	repo := os.dir(os.dir(os.dir(@FILE)))
	v := executable('v', 'VEXE')!
	println('Preparing the installation fixture in ${state}')
	kernel := kernel_input.path != ''
	plan := prepare(args, state, repo, v, arch, package_input, kernel_input, desktop, userland)!
	runner := state + '/partition-runner'
	command([v, '-cc', 'cc', '-o', runner, repo + '/tests/iso-partition-install/main.v'],
		state + '/build-runner.log')!
	println('Installing Vinix and starting the two cold disk boots')
	qmp := os.real_path(args[5])
	mode := if desktop == .seat { '--desktop-seat' } else if desktop == .readback { '--desktop-development' } else if kernel { '--kernel-development' } else { '--development' }
	command([runner, arch, state + '/fixture.iso', qmp, state + '/vm', mode], state + '/run.log')!
	export_evidence(state, plan, arch, kernel, desktop)!
	if userland {
		println('Installed Vinix rebuilt six shipped programs as UID/GID 1000 and packed its rebuilt lscpu. The exact outputs ran after a cold boot.')
		return
	}
	if desktop == .seat {
		println('Installed Vinix built the desktop as UID/GID 1000 and painted with the same ELF after a cold boot.')
		return
	}
	if desktop == .readback {
		println('Installed Vinix built the desktop as UID/GID 1000 and verified the exact ELF after a cold boot.')
		return
	}
	if kernel {
		boot_candidate(state, runner, qmp, arch)!
		println('Installed Vinix built the kernel as UID/GID 1000, retained the exact ELF across a cold boot and booted the candidate from the installed disk.')
		return
	}
	println('Installed V compiled and tested lscpu as UID/GID 1000. The output survived a cold boot.')
	if package_input.path != '' {
		println('Installed vinix-package packed the built lscpu. Its manifest, object and archive survived the cold boot.')
	}
}

fn main() {
	qualify(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
