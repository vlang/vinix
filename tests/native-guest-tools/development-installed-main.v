// SPDX-License-Identifier: GPL-2.0-or-later
module main

import crypto.sha256
import json2
import os
import tests.development.installedproof
import tools.development.devcore
import tools.packages.pkgcore

const guest_fixture = '/usr/share/vinix-installed-development'
const guest_output = '/home/developer/lscpu-build'
const guest_recipe = guest_fixture + '/' + installedproof.recipe
const usage = 'Usage: development-installed-main [--arch arm64|amd64] [--package NATIVE_CLI CLI_SHA256] BASE_ISO ISO_SHA256 SDK_ARCHIVE SDK_SHA256 SOURCE_REVISION QMP_CLIENT NEW_STATE'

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
		manifest := installedproof.manifest(architecture)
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
		inputs << pin(root, guest_recipe)!
		tools['package'] = pin(root, installedproof.package_cli)!
		tools['busybox'] = pin(root, '/bin/busybox')!
		steps << [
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
				argv:      ['{package}', 'pack', guest_recipe, 'payload', 'repository']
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

fn prepare(args []string, state string, repo string, v string, arch string, package_input devcore.Pin) !devcore.BuildPlan {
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
	command(['bsdtar', '-xpf', sdk, '-C', root, '--exclude=./source', '--exclude=./source.sha256',
		'--exclude=./sbin/init'], state + '/extract-sdk.log')!
	project := root + guest_fixture + '/lscpu'
	os.mkdir_all(project)!
	os.chmod(root + guest_fixture, 0o755)!
	os.chmod(project, 0o755)!
	source := state + '/lscpu-source.tar'
	revision := os.exec(['git', '-C', repo, 'rev-parse', '--verify', args[4] + '^{commit}'])
	if revision.exit_code != 0 || revision.output.trim_space() != args[4] {
		return error('supply the full Git commit ID for the lscpu source')
	}
	command(['git', '-C', repo, '-c', 'tar.umask=0022', 'archive', '--format=tar',
		'--output=' + source, args[4] + ':util-vinix/lscpu'], state + '/git-archive.log')!
	command(['bsdtar', '-xpf', source, '-C', project], state + '/extract-project.log')!
	if package_input.path != '' {
		target := root + installedproof.package_cli
		os.cp(package_input.path, target)!
		os.chmod(target, 0o755)!
		devcore.verify(devcore.Pin{target, package_input.sha256})!
	}
	plan := write_plan(root, arch, package_input.path != '')!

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
		'package_cli_path':            package_input.path
		'package_cli_sha256':          package_input.sha256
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

fn dump_artifact(debugfs string, partition string, name string, file string) !string {
	from := guest_output + '/' + name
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

fn export_evidence(state string, plan devcore.BuildPlan, arch string) ! {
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
	command(['sgdisk', '-i', '8', disk], evidence + '/partition.txt')!
	geometry := os.read_file(evidence + '/partition.txt')!
	first := geometry.split_into_lines().filter(it.starts_with('First sector: '))
	if first.len != 1 { return error('cannot read the installed system partition offset') }
	sector := first[0].all_after('First sector: ').all_before(' ').u64()
	if sector == 0 || sector % 2048 != 0 { return error('expected a MiB-aligned system partition') }
	defer { os.rm(partition) or {} }
	command(['dd', 'if=' + disk, 'of=' + partition, 'bs=1048576', 'skip=${sector / 2048}', 'conv=sparse'], evidence + '/partition-copy.log')!
	prepare_debugfs_view(partition)!
	debugfs := executable('debugfs', 'VINIX_DEBUGFS')!
	mut artifacts := map[string]string{}
	mut proof_files := ['receipt.json', 'work/lscpu', 'test.log', 'compile.log', 'run.log']
	for name in [...proof_files, 'persisted.sha256'] {
		artifacts[name] = dump_artifact(debugfs, partition, name, evidence + '/' + os.file_name(name))!
	}
	if 'package' in plan.tools {
		for name in installedproof.package_files(package_arch(arch), artifacts['work/lscpu']) {
			relative := name.trim_string_left('work/')
			artifacts[name] = dump_artifact(debugfs, partition, name, evidence + '/package/' + relative)!
			proof_files << name
		}
		verify_package(evidence, package_arch(arch), artifacts)!
	}
	plan_text := os.read_file(state + '/rootfs' + guest_fixture + '/plan.json')!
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
	tests := os.read_file(evidence + '/test.log')!
	run := os.read_file(evidence + '/run.log')!
	persisted := os.read_file(evidence + '/persisted.sha256')!
	proof := proof_files.map(artifacts[it] + '  ' + it).join('\n') + '\n'
	if persisted != proof || !tests.contains('4 passed, 4 total')
		|| !run.contains('CPU Count:        2\n') {
		return error('extracted files differ from the cold boot verification or expected output')
	}
	require_elf(evidence + '/lscpu', arch)!
}

fn qualify(arguments []string) ! {
	mut arch := 'arm64'
	mut package_input := devcore.Pin{}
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
	}
	if args.len != 7 { return error(usage) }
	state := os.abs_path(args[6])
	devcore.fresh_directory(state)!
	repo := os.dir(os.dir(os.dir(@FILE)))
	v := executable('v', 'VEXE')!
	println('Preparing the installation fixture in ${state}')
	plan := prepare(args, state, repo, v, arch, package_input)!
	runner := state + '/partition-runner'
	command([v, '-cc', 'cc', '-o', runner, repo + '/tests/iso-partition-install/main.v'],
		state + '/build-runner.log')!
	println('Installing Vinix and starting the two cold disk boots')
	command([runner, arch, state + '/fixture.iso', os.real_path(args[5]), state + '/vm', '--development'], state + '/run.log')!
	export_evidence(state, plan, arch)!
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
