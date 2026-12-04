// SPDX-License-Identifier: GPL-2.0-or-later
// Compile the unchanged, pinned Intel e1000e driver against Vinix LinuxKPI.
// This is an ABI inventory, not a claim that the driver links into or runs on Vinix.
module main

import crypto.sha256
import hosttest
import json2
import os

const driver = 'drivers/net/ethernet/intel/e1000e/'
const units = ['82571.c', 'ich8lan.c', '80003es2lan.c', 'mac.c', 'manage.c',
	'nvm.c', 'phy.c', 'param.c', 'ethtool.c', 'netdev.c', 'ptp.c']
const runtime_helpers = ['kernel/time/timecounter.c', 'lib/hexdump.c']
const helper_exports = ['timecounter_init', 'timecounter_read', 'timecounter_cyc2time',
	'print_hex_dump', 'hex_dump_to_buffer']
const local_headers = ['80003es2lan.h', '82571.h', 'defines.h', 'e1000.h',
	'e1000e_trace.h', 'hw.h', 'ich8lan.h', 'mac.h', 'manage.h', 'nvm.h',
	'phy.h', 'regs.h']

// These are Kbuild's genuine generic forwarding headers, not substitute types.
fn generate_ipc_headers(linux string, include string) ! {
	kbuild := (os.read_file(linux + '/include/uapi/asm-generic/Kbuild')!).split_into_lines()
	os.mkdir_all(include + '/asm')!
	for name in ['ipcbuf.h', 'msgbuf.h', 'sembuf.h', 'shmbuf.h'] {
		if os.is_file(linux + '/arch/x86/include/uapi/asm/' + name)
			|| os.is_file(linux + '/arch/x86/include/asm/' + name) {
			continue
		}
		if 'mandatory-y += ${name}' !in kbuild {
			return error('Pinned x86 Kbuild selection changed for ${name}')
		}
		os.write_file(include + '/asm/' + name, '#include <asm-generic/${name}>\n')!
	}
}

fn check_kbuild(text string) ! {
	marker := 'e1000e-objs :='
	if !text.contains(marker) {
		return error('Pinned e1000e Makefile has no object declaration')
	}
	objects := text.all_after(marker).replace('\\\n', ' ').trim_space().all_before('\n').fields()
	expected := units.map(it.all_before_last('.') + '.o')
	if objects != expected {
		return error('Pinned e1000e Kbuild object list differs from the audited 11 units')
	}
	if !text.contains('ccflags-y += -I$(src)') {
		return error('Pinned e1000e local include contract changed')
	}
}

// Preserve binding as well as name: lower-case w/v are optional weak imports.
// Per-object imports may resolve in another driver object; only the combined
// object removes those internal references. Neither list proves a missing
// Vinix implementation until compared with an actual complete kernel link.
fn imported_symbols(output string) []string {
	mut seen := map[string]bool{}
	mut imports := []string{}
	for line in output.split_into_lines() {
		fields := line.fields()
		if fields.len < 2 {
			continue
		}
		binding := fields[fields.len - 2]
		if binding !in ['U', 'w', 'v'] {
			continue
		}
		entry := binding + ' ' + fields.last()
		if entry !in seen {
			seen[entry] = true
			imports << entry
		}
	}
	imports.sort()
	return imports
}


// Compile the V facade separately against the same genuine Linux profile.
// Its public definitions meet the original prototypes through the included
// contract. Verify exported symbols so an empty/stale object cannot pass.
struct FacadeAudit {
	metadata map[string]json2.Any
	completed bool
}


// Use the production profile for both facade and runnable driver objects.
// Broad PM/PTP inventory flags must not redefine that profile.
fn e1000e_runtime_flags(base []string) []string {
	mut flags := base.filter(!it.starts_with('-DCONFIG_'))
	flags << ['-include', 'vinix/e1000e_profile.h']
	return flags
}

fn audit_network_facade(state string, kernel string, compiler []string,
	flags []string, nm []string) !FacadeAudit {
	mut row := {
		'attempted': json2.Any(true)
		'generated': json2.Any(false)
		'compiled': json2.Any(false)
		'abi_and_inventory_completed': json2.Any(false)
		'runtime_tested': json2.Any(false)
	}
	facade_flags := e1000e_runtime_flags(flags)
	profile := os.join_path(kernel, 'linuxkpi/include/vinix/e1000e_profile.h')
	row['compiler_flags'] = json2.Any(hosttest.strings(facade_flags))
	row['runtime_profile'] = json2.Any('kernel/linuxkpi/include/vinix/e1000e_profile.h')
	row['runtime_profile_sha256'] = json2.Any(hosttest.file_digest(profile)!)
	source := os.join_path(kernel, 'linuxkpi/networkheadercore')
	generated := os.join_path(state, 'network-facade.c')
	generator_log := os.join_path(state, 'network-facade-generate.log')
	if !os.is_dir(source) {
		row['error'] = json2.Any('Missing networkheadercore source directory')
		println('FAILED native Ethernet facade: missing source directory')
		return FacadeAudit{row, false}
	}
	if result := hosttest.generate_module_capture(source, generated, 'amd64', ['nofloat']) {
		os.write_file(generator_log, result.stdout + result.stderr)!
		row['generated'] = json2.Any(true)
		row['generated_sha256'] = json2.Any(hosttest.file_digest(generated)!)
	} else {
		os.write_file(generator_log, err.msg())!
		row['generator_error'] = json2.Any(err.msg())
		println('FAILED native Ethernet facade generation: see ' + generator_log)
		return FacadeAudit{row, false}
	}
	object := os.join_path(state, 'network-facade.o')
	log := os.join_path(state, 'network-facade.log')
	args := [...compiler, ...facade_flags, '-DKBUILD_BASENAME="network"',
		'-DKBUILD_MODNAME="vinix_network"', '-D__KBUILD_MODNAME=kmod_vinix_network',
		'-Werror=return-type', '-ferror-limit=0', '-MD', '-MF', os.join_path(state, 'network-facade.d'),
		'-c', generated, '-o', object]
	if result := hosttest.capture(args, log, 120, os.environ()) {
		row['exit_code'] = json2.Any(result.code)
		if result.code != 0 {
			diagnostics := result.stderr.split_into_lines().filter(it.contains('error:'))
			first := diagnostics[0] or { 'see ' + log }
			row['first_error'] = json2.Any(first)
			println('FAILED native Ethernet facade: ' + first)
			for diagnostic in diagnostics { eprintln(diagnostic) }
			return FacadeAudit{row, false}
		}
		row['compiled'] = json2.Any(true)
		row['object_sha256'] = json2.Any(hosttest.file_digest(object)!)
	} else {
		row['tool_error'] = json2.Any(err.msg())
		println('FAILED native Ethernet facade: ' + err.msg())
		return FacadeAudit{row, false}
	}
	symbol_log := os.join_path(state, 'network-facade-symbols.log')
	symbols := hosttest.capture([...nm, object], symbol_log, 120, os.environ()) or {
		row['symbols_error'] = json2.Any(err.msg())
		return FacadeAudit{row, false}
	}
	row['symbols_exit_code'] = json2.Any(symbols.code)
	if symbols.code != 0 { return FacadeAudit{row, false} }
	mut exports := []string{}
	for line in symbols.stdout.split_into_lines() {
		fields := line.fields()
		if fields.len >= 2 && fields[fields.len - 2] == 'T' {
			exports << fields.last()
		}
	}
	required := ['vinix_linuxkpi_dma_attach', 'vinix_linuxkpi_dma_begin_close',
		'vinix_linuxkpi_dma_finish_close', 'dma_set_mask', 'dma_set_coherent_mask',
		'dma_map_single_attrs', 'dma_map_page_attrs', 'dma_unmap_page_attrs',
		'dma_sync_single_for_cpu', 'dma_sync_single_for_device', 'dma_alloc_attrs',
		'dma_free_attrs', 'vinix_linuxkpi_dma_quarantine',
		'device_initialize', 'get_device', 'put_device',
		'alloc_etherdev_mqs', 'alloc_netdev_mqs', 'register_netdev',
		'unregister_netdev', 'free_netdev', 'eth_type_trans', '__netdev_alloc_skb',
		'kfree_skb_reason', 'napi_gro_receive', 'netif_napi_add_weight',
		'napi_enable', 'napi_disable', 'napi_schedule_prep', '__napi_schedule',
		'napi_complete_done', 'vinix_linuxkpi_napi_synchronize', '__netif_napi_del',
		'vinix_linuxkpi_network_device_activate', 'vinix_linuxkpi_network_device_quiesce',
		'vinix_linuxkpi_network_device_drained', 'vinix_linuxkpi_network_device_released',
		'vinix_linuxkpi_network_device_open_failed',
		'__pci_register_driver', 'pci_unregister_driver', 'pci_enable_device_mem',
		'pci_disable_device', 'pci_request_selected_regions', 'pci_release_selected_regions',
		'pci_read_config_word', 'pci_write_config_word', 'pci_set_master', 'pci_clear_master',
		'pci_enable_msi', 'pci_disable_msi', 'request_threaded_irq', 'free_irq',
		'synchronize_irq', 'disable_irq_nosync', 'disable_irq', 'enable_irq',
		'vmalloc', 'vzalloc', 'vfree', '__alloc_pages', '__folio_put',
		'vinix_linuxkpi_page_to_pfn', 'ioremap', 'iounmap']
	missing := required.filter(it !in exports)
	imports := imported_symbols(symbols.stdout)
	allocator_imports := hosttest.allocation_symbols(imports.join('\n'))
	ok := missing.len == 0 && !allocator_imports
	row['missing_exports'] = json2.Any(hosttest.strings(missing))
	row['external_imports'] = json2.Any(hosttest.strings(imports))
	row['unowned_allocator_imports'] = json2.Any(allocator_imports)
	row['abi_and_inventory_completed'] = json2.Any(ok)
	println(if ok {
		'COMPILED native Ethernet facade against original Linux declarations; runtime untested'
	} else {
		'FAILED native Ethernet facade export/allocation inventory: see ' + symbol_log
	})
	return FacadeAudit{row, ok}
}


struct DriverAudit {
	rows []json2.Any
	combined map[string]json2.Any
	compiled int
	completed bool
}

fn audit_source_profile(state string, compiler []string, flags []string,
	nm []string, linker []string, prefix string, label string,
	sources []string, required_exports []string) !DriverAudit {
	mut rows := []json2.Any{}
	mut objects := []string{}
	mut compiled := 0
	mut inventory_failed := false
	for source in sources {
		name := os.file_name(source).all_before_last('.')
		object := os.join_path(state, prefix + name + '.o')
		log := os.join_path(state, prefix + name + '.log')
		mut row := {
			'source': json2.Any(source)
			'compiled': json2.Any(false)
			'log': json2.Any(prefix + name + '.log')
		}
		args := [...compiler, ...flags, '-DKBUILD_BASENAME="${name}"',
			'-DKBUILD_MODNAME="e1000e"', '-D__KBUILD_MODNAME=kmod_e1000e',
			'-DKBUILD_MODFILE="drivers/net/ethernet/intel/e1000e/e1000e"',
			'-ferror-limit=0', '-MD', '-MF', os.join_path(state, prefix + name + '.d'),
			'-c', os.join_path(state, source), '-o', object]
		if result := hosttest.capture(args, log, 120, os.environ()) {
			row['exit_code'] = json2.Any(result.code)
			if result.code == 0 {
				compiled++
				objects << object
				row['compiled'] = json2.Any(true)
				row['object_sha256'] = json2.Any(hosttest.file_digest(object)!)
				symbol_log := os.join_path(state, prefix + name + '.undefined.log')
				if symbols := hosttest.capture([...nm, '--undefined-only', object],
					symbol_log, 120, os.environ()) {
					row['symbols_exit_code'] = json2.Any(symbols.code)
					if symbols.code == 0 {
						row['undefined_symbols'] = json2.Any(hosttest.strings(imported_symbols(symbols.stdout)))
					} else {
						inventory_failed = true
					}
				} else {
					inventory_failed = true
					row['symbols_error'] = json2.Any(err.msg())
				}
				println('${label} COMPILED ${source}')
			} else {
				diagnostics := result.stderr.split_into_lines().filter(it.contains('error:'))
				first := diagnostics[0] or { 'see ${log}' }
				row['first_error'] = json2.Any(first)
				println('${label} FAILED ${source}: ${first}')
				for diagnostic in diagnostics { eprintln(diagnostic) }
			}
		} else {
			row['tool_error'] = json2.Any(err.msg())
			println('${label} FAILED ${source}: ${err.msg()}')
		}
		rows << json2.Any(row)
	}

	mut combined := map[string]json2.Any{}
	combined['attempted'] = json2.Any(compiled == sources.len)
	if compiled == sources.len {
		object := os.join_path(state, prefix + 'e1000e.o')
		if result := hosttest.capture([...linker, '-m', 'elf_x86_64', '-r', '-o',
			object, ...objects], os.join_path(state, prefix + 'driver-link.log'), 120, os.environ()) {
			combined['exit_code'] = json2.Any(result.code)
			if result.code == 0 {
				combined['object_sha256'] = json2.Any(hosttest.file_digest(object)!)
				if symbols := hosttest.capture([...nm, object],
					os.join_path(state, prefix + 'driver-undefined.log'), 120, os.environ()) {
					combined['symbols_exit_code'] = json2.Any(symbols.code)
					if symbols.code == 0 {
						imports := imported_symbols(symbols.stdout)
						combined['external_imports'] = json2.Any(hosttest.strings(imports))
						mut exports := []string{}
						for line in symbols.stdout.split_into_lines() {
							fields := line.fields()
							if fields.len >= 2 && fields[fields.len - 2] == 'T' {
								exports << fields.last()
							}
						}
						missing := required_exports.filter(it !in exports)
						combined['missing_exports'] = json2.Any(hosttest.strings(missing))
						if missing.len != 0 {
							inventory_failed = true
							println('${label} FAILED required exports: ' + missing.join(', '))
						}
						println('${label} combined driver has ${imports.len} external imports; kernel link and runtime are untested')
						if label == 'RUNTIME' { for symbol in imports { println('RUNTIME IMPORT ' + symbol) } }
					} else {
						inventory_failed = true
					}
				} else {
					inventory_failed = true
					combined['symbols_error'] = json2.Any(err.msg())
				}
			} else {
				inventory_failed = true
			}
		} else {
			inventory_failed = true
			combined['tool_error'] = json2.Any(err.msg())
		}
	}

	return DriverAudit{rows, combined, compiled, compiled == sources.len && !inventory_failed}
}

fn run(keep string) !int {
	pin := hosttest.upstream_pin()!
	release := 'linux-' + pin['version']!.str()
	linux := hosttest.resolve_path(hosttest.env_default('LINUXKPI_SOURCE_DIR',
		os.join_path(hosttest.upstream_default(), release)))!
	archive := os.join_path(os.dir(linux), release + '.tar.xz')
	if hosttest.file_digest(archive)! != pin['sha256']!.str() {
		return error('Linux archive differs from upstream.json')
	}
	hosttest.verify_upstream(linux, pin)!
	state := hosttest.work_dir(keep, 'vinix-e1000e-audit-')!
	println('Retaining compiler inputs and logs in ${state}')
	revision := hosttest.run(['git', '-C', hosttest.root(), 'rev-parse', 'HEAD'],
		os.join_path(state, 'revision.log'))!.stdout.trim_space()
	hosttest.run(['git', '-C', hosttest.root(), 'status', '--porcelain'],
		os.join_path(state, 'worktree.log'))!

	prefix := release + '/'
	mut files := [driver + 'Makefile', 'drivers/net/ethernet/intel/Kconfig']
	files << units.map(driver + it)
	files << local_headers.map(driver + it)
	files << runtime_helpers
	members := hosttest.archive_members(archive, files.map(prefix + it))!
	mut input_hashes := map[string]string{}
	for file in files {
		bytes := members[prefix + file] or { return error('Missing upstream file ${file}') }
		path := os.join_path(state, file)
		os.mkdir_all(os.dir(path))!
		os.write_file_array(path, bytes)!
		input_hashes[file] = sha256.sum(bytes).hex()
	}
	check_kbuild(os.read_file(os.join_path(state, driver, 'Makefile'))!)!

	// The shared i915 import deliberately omits the netfilter UAPI family. Supply
	// its exact authenticated bytes privately; never extend or modify the
	// verified import or its manifest merely to audit a networking driver.
	uapi_prefix := prefix + 'include/uapi/linux/netfilter'
	uapi := hosttest.archive_ascii_members(archive, [uapi_prefix], [])!
	if uapi.len == 0 {
		return error('Pinned archive has no netfilter UAPI headers')
	}
	for member, bytes in uapi {
		if !member.starts_with(uapi_prefix) {
			return error('Unexpected UAPI archive member')
		}
		file := member[prefix.len..]
		if file.split('/').any(it == '..' || it == '.' || it == '') {
			return error('Unexpected UAPI archive pathname')
		}
		path := os.join_path(state, file)
		os.mkdir_all(os.dir(path))!
		os.write_file_array(path, bytes)!
		input_hashes[file] = sha256.sum(bytes).hex()
	}

	// Original x86 headers need declaration-only syscall number inventories.
	for file, bytes in hosttest.e1000e_unistd64_inputs(archive, release)! {
		if file in input_hashes { return error('Duplicate syscall compiler input: ' + file) }
		path := os.join_path(state, file)
		os.mkdir_all(os.dir(path))!
		os.write_file_array(path, bytes)!
		input_hashes[file] = sha256.sum(bytes).hex()
	}

	include := os.join_path(state, 'include')
	kernel := os.join_path(hosttest.root(), 'kernel')
	hosttest.audit_headers_from_source(include, linux)!
	generate_ipc_headers(linux, include)!
	compiler_text := hosttest.env_default('CC', 'clang')
	compiler := hosttest.shell_split(compiler_text)!
	nm := hosttest.shell_split(hosttest.env_default('NM', 'llvm-nm'))!
	linker := hosttest.shell_split(hosttest.env_default('LD', 'ld.lld'))!
	hosttest.run([...compiler, '--version'], os.join_path(state, 'compiler.log'))!
	hosttest.run([...nm, '--version'], os.join_path(state, 'nm.log'))!
	hosttest.run([...linker, '--version'], os.join_path(state, 'linker.log'))!

	// The broad inventory additionally compiles optional PM and PTP users.
	// The production profile is compiled separately below with the same
	// source bytes and its authoritative configuration header.
	flags := ['--target=x86_64-unknown-none', '-std=gnu11', '-O2', '-ffreestanding',
		'-fwrapv', '-fno-strict-aliasing', '-fno-common', '-fno-pic', '-mno-red-zone',
		'-mno-mmx', '-mno-sse', '-mno-sse2', '-mcmodel=kernel', '-nostdinc',
		'-Werror=implicit-function-declaration', '-Werror=incompatible-pointer-types',
		'-D__KERNEL__', '-DCONFIG_PCI=1', '-DCONFIG_PCI_MSI=1', '-DCONFIG_HAS_DMA=1',
		'-DCONFIG_NET=1',
		'-DCONFIG_NETDEVICES=1', '-DCONFIG_ETHERNET=1', '-DCONFIG_INET=1',
		'-DCONFIG_NET_VENDOR_INTEL=1', '-DCONFIG_E1000E=1', '-DCONFIG_CRC32=1',
		'-DCONFIG_PM=1', '-DCONFIG_PM_SLEEP=1', '-DCONFIG_PTP_1588_CLOCK=1',
		'-DCONFIG_E1000E_HWTS=1', '-include', 'linux/kconfig.h', '-include',
		linux + '/include/linux/compiler_types.h', '-isystem', kernel + '/freestnd-c-hdrs',
		'-I', include, '-I', kernel + '/linuxkpi/include', '-I', kernel + '/c',
		'-I', linux + '/include', '-I', include + '/uapi', '-I', linux + '/include/uapi',
		'-I', linux + '/arch/x86/include', '-I', linux + '/arch/x86/include/uapi',
		'-I', os.join_path(state, driver)]
	bounds := os.join_path(include, 'generated/bounds.h')
	hosttest.generate_bounds(linux, archive, bounds, bounds + '.d', bounds + '.json',
		compiler_text, flags)!

	facade := audit_network_facade(state, kernel, compiler, flags, nm)!

	inventory := audit_source_profile(state, compiler, flags, nm, linker, '', 'INVENTORY',
		units.map(driver + it), []string{})!
	runtime_flags := e1000e_runtime_flags(flags)
	runtime := audit_source_profile(state, compiler, runtime_flags, nm, linker, 'runtime-', 'RUNTIME',
		units.map(driver + it), []string{})!
	// Helpers use the same runtime configuration. Require the real entry points
	// as well as compilation: CONFIG_PRINTK controls print_hex_dump itself.
	helpers := audit_source_profile(state, compiler, runtime_flags, nm, linker, 'helper-', 'HELPERS',
		runtime_helpers, helper_exports)!

	for file, expected in input_hashes {
		if hosttest.file_digest(os.join_path(state, file))! != expected {
			return error('Upstream audit input changed during compilation: ${file}')
		}
	}
	// Detect modification of the shared import too; do not report results
	// from an unauthenticated mixture of source/header revisions.
	hosttest.verify_upstream(linux, pin)!
	ok := inventory.completed && runtime.completed && facade.completed && helpers.completed
	hosttest.write_json(os.join_path(state, 'audit.json'), json2.Any({
		'format': json2.Any(1)
		'scope': json2.Any('unchanged e1000e compilation and external-import inventory')
		'revision': json2.Any(revision)
		'linux_version': pin['version']!
		'archive_sha256': pin['sha256']!
		'upstream_manifest_sha256': json2.Any(hosttest.file_digest(linux + '/.vinix-upstream.json')!)
		'upstream_inputs': json2.Any(hosttest.string_map(input_hashes))
		'compiler_flags': json2.Any(hosttest.strings(flags))
		'compiled_units': json2.Any(inventory.compiled)
		'total_units': json2.Any(units.len)
		'compilation_and_inventory_completed': json2.Any(ok)
		'kernel_link_tested': json2.Any(false)
		'device_probe_tested': json2.Any(false)
		'packet_io_tested': json2.Any(false)
		'i219_hardware_tested': json2.Any(false)
		'network_facade': json2.Any(facade.metadata)
		'runtime_helpers': json2.Any({
			'compiled_units': json2.Any(helpers.compiled)
			'total_units': json2.Any(runtime_helpers.len)
			'required_exports': json2.Any(hosttest.strings(helper_exports))
			'compilation_and_inventory_completed': json2.Any(helpers.completed)
			'units': json2.Any(helpers.rows)
			'helper_link': json2.Any(helpers.combined)
		})
		'runtime_driver': json2.Any({
			'profile': json2.Any('kernel/linuxkpi/include/vinix/e1000e_profile.h')
			'profile_sha256': json2.Any(hosttest.file_digest(kernel + '/linuxkpi/include/vinix/e1000e_profile.h')!)
			'compiler_flags': json2.Any(hosttest.strings(runtime_flags))
			'compiled_units': json2.Any(runtime.compiled)
			'total_units': json2.Any(units.len)
			'compilation_and_inventory_completed': json2.Any(runtime.completed)
			'units': json2.Any(runtime.rows)
			'driver_link': json2.Any(runtime.combined)
		})
		'units': json2.Any(inventory.rows)
		'driver_link': json2.Any(inventory.combined)
	}))!
	println('Inventory compiled ${inventory.compiled}/${units.len}; runtime profile compiled ${runtime.compiled}/${units.len} unchanged ${release} e1000e units')
	println('Runtime helper compilation and export inventory completed: ${helpers.completed} (${helpers.compiled}/${runtime_helpers.len} compiled)')
	println('Compilation is not driver support: PCI registration, kernel linking, packet I/O and I219 hardware remain unqualified')
	return if ok { 0 } else { 1 }
}

fn main() {
	mut keep := ''
	if os.args.len == 3 && os.args[1] == '--state-dir' {
		keep = os.args[2]
	} else if os.args.len != 1 {
		eprintln('Usage: audit_e1000e.v [--state-dir NEW_DIRECTORY]')
		eprintln('Optional environment: CC, NM, LD, LINUXKPI_SOURCE_DIR')
		exit(2)
	}
	exit(run(keep) or {
		eprintln(err.msg())
		exit(2)
	})
}
