@[has_globals]
module main

import memory
import acpisync
import term
import lib.stubs
import aarch64.cpu
import aarch64.cpu.local as cpulocal
import aarch64.cpu.initialisation
import aarch64.exception
import aarch64.firmware
import aarch64.aic
import aarch64.gic
import aarch64.timer
import aarch64.smp
import aarch64.pmgr
import aarch64.wdt
import aarch64.uart
import aarch64.virtio_input
import aarch64.virtio_gpu
import aarch64.virtio_blk
import aarch64.virtio_net
import aarch64.virtio_snd
import dev.xhci
import apple.smc
import apple.ans
import apple.power
import apple.typec
import apple.typec.displaypolicy
import apple.speakers
import devicetree
import devcore
import fwload
import cpuidle
import cpufreq
import pci
import initramfs
import numa
import fs
import sched
import proc
import stat
import pipe
import futex
import socket
import socket.inet
import limine
import event
import gpu.agx.driver as agx_driver
import gpu.agx.fake as fake_agx
import gpu.dcp
import syscall as _
import syscall.table
import sysdisk
import block.verity
import dev.console
import dev.e1000
import dev.fbdev
import dev.fbdev.simple
import dev.pointerdev
import dev.procdev
import dev.pty
import dev.tty
import dev.random
import dev.streams
import thermal
import time
import userland
import syspower
import security

#include "pci_config_arm_test.h"

fn C.vinix_pci_config_arm_context_selftest() int

@[_linker_section: '.requests']
@[cinit]
__global (
	volatile                       dtb_req = limine.LimineDTBRequest{
		response: unsafe { nil }
	}
	enable_apple_gpu               = false
	enable_fake_g17                = false
	enable_apple_dcp               = false
	// The SMC client is read-only and safely declines non-Apple device trees.
	enable_apple_battery           = true
	enable_apple_display_hotplug   = false
	apple_display_coldplug_reboot  = false
	apple_display_reboot_attempted = false
	external_display_handoff       = false
	automatic_display_handoff      = false
	force_qemu_platform            = false
	aic_timer_irq                  = u32(3)
)

fn segfault_kill_process(gpr_state voidptr, status int) {
	// A fatal fault takes down the whole process, not just the faulting thread.
	userland.syscall_exit_group(gpr_state, status)
}

fn apple_display_hotplug(connected bool) {
	width, height := term.selected_framebuffer_dimensions()
	restart := apple_display_coldplug_reboot
		&& (!automatic_display_handoff || typec.restart_eligible())
	action := typec.hotplug_choose_action(i32(connected), i32(restart), i32(apple_display_reboot_attempted), width, height)
	if action == 2 {
		apple_display_reboot_attempted = true
		println('display: first post-boot Studio Display attach; rebooting once for firmware link training')
		if !syspower.transition(.restart) {
			println('display: cold-attach reboot cancelled; could not prepare for restart')
		}
		return
	}
	term.display_hotplug(connected)
}

fn be32(ptr voidptr) u32 {
	p := unsafe { &u8(ptr) }
	return unsafe {
		(u32(p[0]) << 24) | (u32(p[1]) << 16) | (u32(p[2]) << 8) | u32(p[3])
	}
}

// Read the AIC interrupt number for the virtual guest timer (CNTV) from
// the arm,armv8-timer node's "interrupts" property.
fn parse_aic_guest_virtual_timer_irq() ?u32 {
	timer_node := devicetree.find_compatible('arm,armv8-timer') or { return none }
	interrupts := devicetree.get_property(timer_node, 'interrupts') or { return none }
	if interrupts.len < 16 || interrupts.len % 4 != 0 {
		return none
	}

	total_cells := interrupts.len / 4
	if total_cells < 8 || total_cells % 4 != 0 {
		return none
	}

	cells_per_irq := total_cells / 4
	if cells_per_irq < 3 {
		return none
	}

	// Timer node encodes 4 interrupts in order:
	//   phys, virt, hyp-phys, hyp-virt.
	// The IRQ/FIQ number is the penultimate cell in each tuple.
	irq_cell_off := cells_per_irq - 2
	cell_index := cells_per_irq + irq_cell_off
	if cell_index >= total_cells {
		return none
	}

	return be32(unsafe { voidptr(u64(interrupts.data) + u64(cell_index * 4)) })
}

// The Apple architectural (virtual) timer is delivered as an FIQ, not an AIC
// hardware IRQ event, so it must be serviced from the FIQ dispatch path and
// gated on the timer's own ISTATUS rather than on an AIC IRQ number.
// Not named after the global it is registered in: in module main the compiler
// takes a bare name that is also a __global for the global.
fn apple_timer_fiq(gpr_state voidptr) {
	sched.gpu_exec_fiq_trace(0, 0)
	ctl := cpu.read_cntv_ctl_el0()
	sched.gpu_exec_fiq_trace(1, ctl)
	if ctl & 4 != 0 {
		sched.gpu_exec_fiq_trace(2, ctl)
		timer_handler := sched.get_timer_handler()
		timer_handler(gpr_state)
		sched.gpu_exec_fiq_trace(3, cpu.read_cntv_ctl_el0())
	} else {
		sched.gpu_exec_fiq_trace(4, ctl)
	}
}

fn bootstrap_cpu0() {
	print('bootstrapping CPU 0...\n')
	mut cpu_local := unsafe { &cpulocal.Local(memory.malloc(sizeof(cpulocal.Local))) }
	cpu_local.cpu_number = 0
	cpu_local.timer_freq = cpu.read_cntfrq_el0()
	cpu_locals << cpu_local
	cpu.write_tpidr_el1(0)
	sched.prepare_cpu_stacks(0)
	cpu.enable_el0_cache_access()
	initialisation.enable_user_guard(true)
	cpu.init_fpu_globals()
	print('CPU 0 bootstrap done\n')
}

fn kmain_thread(qemu_platform bool, acpi_platform bool) {
	acpisync.scheduler_ready()
	acpisync.test_native()
	boot_stage(11)
	print('kmain_thread: started\n')

	term.framebuffer_init()
	print('kmain_thread: framebuffer done\n')

	socket.initialise()
	print('kmain_thread: socket done\n')
	// Failure reports and removals are carried out by a thread of the core's.
	devcore.start_worker()
	if qemu_platform {
		virtio_net.initialise(memory.get_hhdm_offset())
	}
	pipe.initialise(voidptr(userland.signal_broken_pipe))
	print('kmain_thread: pipe done\n')
	futex.initialise()
	print('kmain_thread: futex done\n')
	fs.initialise()
	print('kmain_thread: fs done\n')

	fs.mount(vfs_root, '', '/', 'tmpfs') or {}
	print('kmain_thread: root mount done\n')
	fs.create(vfs_root, '/dev', 0o644 | stat.ifdir) or {}
	fs.mount(vfs_root, '', '/dev', 'devtmpfs') or {}
	fs.create(vfs_root, '/proc', 0o555 | stat.ifdir) or {}
	fs.mount(vfs_root, '', '/proc', 'procfs') or {}
	print('kmain_thread: devtmpfs done\n')
	if qemu_platform {
		virtio_blk.initialise(memory.get_hhdm_offset())
	}
	kernel_file := limine.kernel_file()
	disk_mode := sysdisk.mode()
	apple_ssd := disk_mode == .apple_ssd

	// A QEMU machine asked to keep its whole filesystem boots off the data
	// volume instead of unpacking the image into RAM. The initramfs stays in
	// the boot payload as the fallback for a volume that does not carry a
	// system, so an unusable disk still reaches a usable machine.
	//
	// A machine booted from an installer image does the same with a disk of
	// its own, installing the image onto a blank one first; see sysdisk.
	verified_root := verity.requested()
	if verified_root { verity.mount_root() }
	mut disk_root := verified_root || (qemu_platform && virtio_blk.mount_persistent_root())
	mut unpacked := false
	if apple_ssd {
		if disk_root || kernel_file == unsafe { nil } || kernel_file.cmdline == unsafe { nil } {
			panic('SSD boot requires an explicit ANS partition; choose Run Vinix from initramfs to recover')
		}
		device := apple_system_device(unsafe { cstring_to_vstring(kernel_file.cmdline) }, qemu_platform) or {
			panic('Could not authorize the SSD partition; choose Run Vinix from initramfs to recover')
		}
		outcome := sysdisk.install_or_mount_partition(device) or {
			panic('Could not boot the SSD partition; choose Run Vinix from initramfs to recover')
		}
		disk_root = true
		unpacked = outcome == .installed
	} else if !disk_root {
		outcome := sysdisk.mount_or_install(disk_mode)
		disk_root = outcome != .in_memory
		unpacked = outcome == .installed || outcome == .updated
	}
	if disk_root {
		// The image itself is already installed on the volume; the per-run
		// overlay modules after it are not, and still have to be applied.
		if !unpacked && !verified_root {
			initramfs.initialise_overlays()
		}
		print('kmain_thread: persistent root done\n')
	} else {
		initramfs.initialise()
		print('kmain_thread: initramfs done\n')
		if qemu_platform && !virtio_blk.mount_persistent_home() {
			panic('QEMU persistent storage was requested but could not be mounted')
		}
	}

	// Shared-memory files need tmpfs's paged backing. A regular file left on
	// devtmpfs grows as one contiguous allocation; Chromium creates segments
	// larger than that allocator can reliably extend. Mount this after the
	// disk-root handoff so both boot modes use the same /dev/shm.
	fs.create(vfs_root, '/dev/shm', 0o1777 | stat.ifdir) or {}
	fs.mount(vfs_root, '', '/dev/shm', 'tmpfs') or {}
	// The mounted tmpfs root replaces the covered directory's permissions.
	if mut shm := fs.get_node(vfs_root, '/dev/shm', true) {
		shm.resource.stat.mode = stat.ifdir | 0o1777
	}

	// /sys after the root is settled rather than alongside /dev and /proc: a
	// disk root replaces the tree those two are carried across into, and this
	// one has nothing in it that the block device was read through.
	fs.create(vfs_root, '/sys', 0o555 | stat.ifdir) or {}
	fs.mount(vfs_root, '', '/sys', 'sysfs') or {}
	// Devices and drivers so far, and every change from here on.
	devcore.publish()
	syspower.publish()
	fwload.publish()
	// The idle states of this machine's CPUs, which they use from here on.
	cpuidle.publish()
	// And how fast they run.
	cpufreq.publish()
	// The thermal zones drivers registered before /sys was there.
	thermal.publish()
	print('kmain_thread: sysfs done\n')

	if enable_fake_g17 {
		print('kmain_thread: init fake G17 DRM driver...\n')
		if !fake_agx.initialise() {
			print('kmain_thread: fake G17 DRM driver failed\n')
		}
	}

	// The SMC also handles platform power on supported Apple hardware.
	if enable_apple_battery {
		smc.configure_lid(syspower.lid_found, syspower.lid, syspower.lid_lost)
		smc.initialise()
	}
	// What restarts an M5 and switches it off, which is the SMC for the most part.
	power.initialise()

	if enable_apple_display_hotplug {
		width, height := term.selected_framebuffer_dimensions()
		typec.register_hotplug_handler(apple_display_hotplug)
		if !typec.initialise(automatic_display_handoff && displaypolicy.air_panel(width, height)) {
			println('apple-typec: display hot-plug unavailable')
		} else if automatic_display_handoff && term.firmware_display_switch_ready() {
			enable_apple_dcp = false
			println('display: preserving both firmware scanouts; native DCP probe disabled')
		}
	}

	// GPU and display bring-up are independent experiments. In particular,
	// probing a newly recognized GPU must not run an unrelated DCP sequence.
	if devicetree.is_available() {
		if enable_apple_gpu {
			print('kmain_thread: init GPU driver...\n')
			agx_driver.initialise()
			print('kmain_thread: GPU driver done\n')
		} else {
			print('kmain_thread: skipping GPU (not enabled)\n')
		}

		if enable_apple_dcp {
			print('kmain_thread: init DCP driver...\n')
			dcp.initialise()
			print('kmain_thread: DCP driver done\n')
		} else {
			print('kmain_thread: skipping DCP (not enabled)\n')
		}
	} else {
		print('kmain_thread: skipping GPU/DCP (no device tree)\n')
	}

	table.init_syscall_table()
	table.init_storage_syscalls()
	table.init_clock_control_syscalls()
	table.init_container_syscalls()
	// cgroup.kill sends a signal, which lives above fs; hand it the entry point.
	fs.set_cgroup_signal_hook(voidptr(userland.cgroup_kill_process))
	userland.initialise_oom()
	proc.register_cpu_signal_hook(voidptr(userland.cpu_signal_process))
	proc.register_job_orphan_hook(voidptr(userland.signal_orphaned_job_group))
	sched.register_user_signal_hook(voidptr(userland.interrupt_return))
	print('kmain_thread: syscall table done\n')

	// Register segfault handler so user-space crashes kill the process
	// instead of hanging the kernel
	exception.register_segfault_handler(segfault_kill_process)

	streams.initialise()
	print('kmain_thread: streams done\n')
	random.initialise()
	print('kmain_thread: random done\n')
	if qemu_platform {
		$if apple_speaker_drain_fixture ? {
			speakers.test_drain_faults()
			speakers.test_write_fault()
		}
		virtio_snd.initialise(memory.get_hhdm_offset())
	} else if devicetree.is_available() {
		// The MacBook Air's built-in speakers, with their protection model.
		if early_cmdline_contains('vinix.apple_speakers=0') {
			print('apple-speakers: off (vinix.apple_speakers=0)\n')
		} else {
			speakers.initialise()
		}
	}

	fbdev.initialise()
	fbdev.register_driver(simple.get_driver())
	print('kmain_thread: fbdev done\n')

	// A USB keyboard and pointer, before /dev/pointer takes the pointer's
	// range. They are all a VirtualBox VM has to type and point with. Its
	// network card is on PCIe too.
	if qemu_platform || acpi_platform {
		start_pci()
		// Cards that are put in and taken out while the machine runs.
		// Only an emulated machine's ports are watched unasked: what the
		// slot power of a port on real hardware feeds is not known here.
		devcore.start_pci_hotplug(qemu_platform)
	}
	if qemu_platform {
		virtio_gpu.initialise(memory.get_hhdm_offset())
	}
	pointerdev.initialise()
	print('kmain_thread: pointer done\n')

	procdev.initialise()
	print('kmain_thread: processes done\n')
	pty.initialise()
	print('kmain_thread: pty done\n')

	console.initialise()
	tty.initialise()
	print('kmain_thread: console done\n')
	// Every VirtIO driver has had its turn: list what is in the slots and
	// which of it has a working driver.
	if qemu_platform {
		devcore.enumerate_virtio_mmio(memory.get_hhdm_offset())
	}

	// ANS is independent of the GPU, and disabled unless explicitly requested.
	// Keep the initramfs root and recovery console even if storage bring-up fails.
	if !apple_ssd && kernel_file != unsafe { nil } && kernel_file.cmdline != unsafe { nil } {
		ans.initialise(unsafe { cstring_to_vstring(kernel_file.cmdline) })
	}
	if !ans.select_root() {
		panic('Requested ANS SSD root could not be selected safely')
	}
	if !ans.mount_persistent() {
		panic('Requested ANS persistent data filesystem could not be mounted safely')
	}
	boot_stage(12)

	sched.new_kernel_thread(voidptr(maintenance_thread), unsafe { nil }, true)
	sched.new_kernel_thread(voidptr(writeback_thread), unsafe { nil }, true)
	print('kmain_thread: writeback done\n')
	if early_cmdline_contains('vinix.hang_dump=1') {
		sched.new_kernel_thread(voidptr(hang_dump_thread), unsafe { nil }, true)
	}

	print('\n*** aarch64: Kernel initialisation complete ***\n')
	print('*** Starting /sbin/init ***\n')

	// The buttons the platform reports. A power button asks init first, which
	// the signal code -- above syspower -- does for it.
	syspower.set_init_signal(userland.signal_init_if_handled)
	syspower.start()
	typec.start()

	userland.start_program(false, vfs_root, '/sbin/init', ['/sbin/init'], [], '/dev/console', '/dev/console', '/dev/console') or { panic('Could not start init process') }

	sched.dequeue_and_die()
}

fn apple_system_device(cmdline string, qemu_platform bool) ?&fs.VFSNode {
	$if ssd_install_fixture ? {
		// QEMU exercises provisioning and reboot with an isolated VirtIO disk.
		if qemu_platform { return fs.get_node(vfs_root, '/dev/vda', true) }
	}
	ans.initialise(cmdline)
	return ans.installed_system_device()
}

// Map PCIe configuration space from the MCFG, scan it, and start the drivers
// for what is there: an xHCI controller for USB input, and an Intel e1000
// network card unless VirtIO networking already came up.
fn start_pci() {
	ecam := firmware.pcie_ecam() or {
		print('pci: no MCFG; skipping PCIe\n')
		return
	}
	buses := u64(ecam.end_bus) + 1
	bytes := buses << 20
	if ecam.start_bus != 0 || ecam.end_bus < ecam.start_bus || ecam.base == 0 ||
		(ecam.base & 0xfff) != 0 || ecam.base > (u64(1) << 48) - bytes ||
		bytes > u64(-1) - higher_half || ecam.base > u64(-1) - higher_half - bytes {
		print('pci: unsupported or invalid MCFG bus aperture; skipping PCIe\n')
		return
	}
	if !pci.set_ecam(memory.map_mmio(ecam.base, bytes), u32(buses)) {
		panic('Invalid or conflicting PCIe configuration aperture')
	}
	$if pci_config_test ? {
		if C.vinix_pci_config_arm_context_selftest() != 0 {
			panic('ARM PCI configuration context self-test failed')
		}
		C.kprintf(c'pci: ARM checked config widths, bounds and interrupt masks passed\n')
	}
	pci.initialise()
	// What the scan found becomes devices for drivers to be offered.
	devcore.enumerate_pci()
	e1000.initialise()
	if !xhci.initialise() {
		print('xhci: no USB controller\n')
	}
}

// What iBoot's tree says of the memory types of physical addresses: in /defaults,
// "pmap-io-ranges", records of an address, a size, flags and four letters. The flags
// 8 in the top four bits mark what takes posted writes, as m1n1 has it: the memory
// of PCIe devices and, on the M5 though not on the M1, their configuration space.
fn declare_adt_posted_ranges() {
	defaults := devicetree.find_node('/defaults') or { return }
	records := devicetree.get_property(defaults, 'pmap-io-ranges') or {
		print('mmio: no pmap-io-ranges in the Apple device tree\n')
		return
	}
	mut declared := 0
	for offset := u32(0); offset + 24 <= records.len; offset += 24 {
		record := unsafe { &u32(u64(records.data) + offset) }
		flags := unsafe { record[4] }
		if flags >> 28 != 8 {
			continue
		}
		base := unsafe { u64(record[0]) | u64(record[1]) << 32 }
		size := unsafe { u64(record[2]) | u64(record[3]) << 32 }
		if !memory.declare_posted_range(base, size) {
			C.kprintf(c'mmio: posted range 0x%llx+0x%llx left out\n', base, size)
			continue
		}
		declared++
	}
	C.kprintf(c'mmio: %d ranges take posted writes\n', i32(declared))
}

// iBoot's tree names the controller by version under /arm-io and describes
// an AICv2/v3's layout in vendor properties.
fn find_adt_aic() ?(&devicetree.DTNode, u32) {
	if node := devicetree.find_compatible('aic,3') {
		return node, u32(3)
	}
	if node := devicetree.find_compatible('aic,2') {
		return node, u32(2)
	}
	if node := devicetree.find_compatible('aic,1') {
		return node, u32(1)
	}
	return none
}

fn initialise_adt_aic() bool {
	node, version := find_adt_aic() or {
		print('aic: no aic,1/2/3 node in the Apple device tree\n')
		return false
	}
	regs := devicetree.get_translated_reg_ranges(node) or {
		print('aic: unreadable reg\n')
		return false
	}
	defer {
		unsafe { regs.free() }
	}
	if regs.len == 0 {
		return false
	}
	if version == 1 {
		return aic.initialise(regs[0].base)
	}
	iack := devicetree.get_le_u64(node, 'aic-iack-offset') or {
		print('aic: no aic-iack-offset\n')
		return false
	}
	// AICv2 has these at fixed offsets and its config words at 0x2000;
	// AICv3 only says where they are.
	cap0 := devicetree.get_le_u32(node, 'cap0-offset') or {
		if version != 2 {
			print('aic: no cap0-offset\n')
			return false
		}
		u32(4)
	}
	maxnumirq := devicetree.get_le_u32(node, 'maxnumirq-offset') or {
		if version != 2 {
			print('aic: no maxnumirq-offset\n')
			return false
		}
		u32(0xc)
	}
	config := devicetree.get_le_u32(node, 'extint-baseaddress') or {
		if version != 2 {
			print('aic: no extint-baseaddress\n')
			return false
		}
		u32(0x2000)
	}
	layout := aic.V2Layout{
		version:             version
		base:                regs[0].base
		size:                regs[0].size
		event:               iack
		cap0:                cap0
		maxnumirq:           maxnumirq
		config:              config
		global_config:       devicetree.get_le_u32(node, 'aicglbcfg-offset') or {
			if version == 2 { u32(0x14) } else { u32(0) }
		}
		extintrcfg_stride:   devicetree.get_le_u32(node, 'extintrcfg-stride') or { u32(0) }
		intmaskset_stride:   devicetree.get_le_u32(node, 'intmaskset-stride') or { u32(0) }
		intmaskclear_stride: devicetree.get_le_u32(node, 'intmaskclear-stride') or { u32(0) }
	}
	return aic.initialise_v2(layout)
}

fn get_dt_base(compat string, default_base u64) u64 {
	node := devicetree.find_compatible(compat) or { return default_base }
	regs := devicetree.get_reg(node) or { return default_base }
	if regs.len >= 2 {
		return regs[0]
	}
	return default_base
}

// Apple Silicon GPU/DCP bring-up is still experimental; keep each subsystem
// disabled by default to avoid hard resets on real hardware. Use kernel
// cmdline "vinix.apple_gpu=1" and/or "vinix.apple_dcp=1". The legacy
// "vinix.minimal_apple=0" spelling explicitly enables both.
fn configure_apple_bringup_from_cmdline(automatic_display bool) {
	kernel_file := limine.kernel_file()
	if kernel_file == unsafe { nil } {
		print('boot cmdline: unavailable, Apple GPU/DCP disabled\n')
		return
	}
	if kernel_file.cmdline == unsafe { nil } {
		print('boot cmdline: empty, Apple GPU/DCP disabled\n')
		return
	}

	cmdline := unsafe { cstring_to_vstring(kernel_file.cmdline) }
	if cmdline.len == 0 {
		print('boot cmdline: empty, Apple GPU/DCP disabled\n')
		return
	}

	automatic_display_handoff = automatic_display
	enable_apple_display_hotplug = automatic_display
	apple_display_coldplug_reboot = automatic_display

	// Exact token matching avoids enabling a probe for '=10' or for a
	// different parameter containing this name. Last explicit option wins.
	mut option_start := 0
	for index := 0; index <= cmdline.len; index++ {
		if index != cmdline.len && !is_cmdline_space(cmdline[index]) {
			continue
		}
		// Compare in place: command-line parsing does not allocate.
		option := unsafe { tos(cmdline.str + option_start, index - option_start) }
		if option == 'vinix.apple_battery=1' {
			enable_apple_battery = true
		} else if option == 'vinix.apple_battery=0' {
			enable_apple_battery = false
		} else if option == 'vinix.apple_gpu=1' {
			enable_apple_gpu = true
		} else if option == 'vinix.apple_gpu=0' {
			enable_apple_gpu = false
		} else if option == 'vinix.fake_g17=1' {
			enable_fake_g17 = true
		} else if option == 'vinix.fake_g17=0' {
			enable_fake_g17 = false
		} else if option == 'vinix.apple_dcp=1' {
			enable_apple_dcp = true
		} else if option == 'vinix.apple_dcp=0' {
			enable_apple_dcp = false
		} else if option == 'vinix.display_hotplug=1' {
			enable_apple_display_hotplug = true
		} else if option == 'vinix.display_hotplug=0' {
			enable_apple_display_hotplug = false
		} else if option == 'vinix.display_coldplug=reboot' {
			apple_display_coldplug_reboot = true
		} else if option == 'vinix.display_coldplug=off' {
			apple_display_coldplug_reboot = false
		} else if option == 'vinix.display=external' {
			external_display_handoff = true
		}
		option_start = index + 1
	}

	if cmdline.contains('vinix.minimal_apple=0') {
		enable_apple_gpu = true
		enable_apple_dcp = true
	}
	if cmdline.contains('vinix.minimal_apple=1') {
		enable_apple_gpu = false
		enable_apple_dcp = false
	}
	if cmdline.contains('vinix.qemu_platform=1') {
		force_qemu_platform = true
	}
	if automatic_display {
		apple_display_coldplug_reboot = apple_display_coldplug_reboot && enable_apple_display_hotplug
	} else if apple_display_coldplug_reboot {
		enable_apple_display_hotplug = true
	}
	// The current DCP driver binds the M1 Air's internal panel. Starting it
	// while an external framebuffer inherited from firmware is scanning out can
	// reset the display fabric and blank the only usable output. Handoff mode
	// therefore owns the selected GOP surface and leaves DCP untouched.
	width, height := term.selected_framebuffer_dimensions()
	if external_display_handoff || (automatic_display && !displaypolicy.air_panel(width, height)) {
		enable_apple_dcp = false
		print('display: external GOP handoff active; native DCP probe disabled\n')
	}

	C.printf(c'apple bring-up: GPU=%s DCP=%s battery=%s display-hotplug=%s cold-attach=%s\n', if enable_apple_gpu {
		c'enabled'
	} else {
		c'disabled'
	}, if enable_apple_dcp { c'enabled' } else { c'disabled' }, if enable_apple_battery {
		c'enabled'
	} else {
		c'disabled'
	}, if enable_apple_display_hotplug { c'enabled' } else { c'disabled' }, if apple_display_coldplug_reboot {
		c'firmware reboot'
	} else {
		c'disabled'
	})
}

// Power off at a chosen stage. On a machine with no console and no usable
// framebuffer, "did it power off?" is the only bit of information available,
// so vinix.halt_at=N turns each stage marker into an observable event.
__global (
	halt_at_stage = int(-1)
)

fn boot_stage(stage u32) {
	term.early_stage_mark(stage)
	if halt_at_stage >= 0 && int(stage) == halt_at_stage {
		cpu.psci_call(cpu.psci_system_off)
		cpu.psci_call(cpu.psci_system_reset)
		// Both conduits returned, so PSCI is unavailable: nothing more can be
		// signalled from here.
		for {
		}
	}
}

// Read a decimal value from the boot cmdline. Like the scan above this runs
// before pmm_init, so it parses digits in place rather than allocating.
fn early_cmdline_value(prefix string) int {
	kernel_file := limine.kernel_file()
	if kernel_file == unsafe { nil } {
		return -1
	}
	if kernel_file.cmdline == unsafe { nil } {
		return -1
	}
	text := unsafe { &u8(kernel_file.cmdline) }
	for i := 0; unsafe { text[i] } != 0; i++ {
		mut j := 0
		for j < prefix.len && unsafe { text[i + j] } == prefix[j] {
			j++
		}
		if j != prefix.len {
			continue
		}
		mut value := 0
		mut digits := 0
		for k := i + prefix.len; unsafe { text[k] } >= `0` && unsafe { text[k] } <= `9`; k++ {
			value = value * 10 + int(unsafe { text[k] } - `0`)
			digits++
		}
		if digits == 0 {
			return -1
		}
		return value
	}
	return -1
}

// vinix.hang_dump=1, set for M1 desktop deployments: if nothing has put the
// console in graphics mode a minute after init starts, the kernel prints the
// task dump itself, and again a minute later. The userland watchdog's dump
// goes through /proc, which a wedged boot can block; this one needs nothing
// but the console. Silent once the desktop draws.
fn hang_dump_thread() {
	for round := 1; round <= 2; round++ {
		devcore.sleep_ms(60000)
		if term.graphics_mode() {
			break
		}
		if round == 1 {
			print('\nkernel: no desktop frame 60 s after init started; task dump:\n')
		} else {
			print('\nkernel: no desktop frame 120 s after init started; task dump:\n')
		}
		proc.dump_tasks()
	}
	for {
		devcore.sleep_ms(3600000)
	}
}

// Scan the boot cmdline without building a V string: this runs before
// pmm_init, so the allocator is not available yet.
fn early_cmdline_contains(needle string) bool {
	kernel_file := limine.kernel_file()
	if kernel_file == unsafe { nil } {
		return false
	}
	if kernel_file.cmdline == unsafe { nil } {
		return false
	}
	text := unsafe { &u8(kernel_file.cmdline) }
	for i := 0; unsafe { text[i] } != 0; i++ {
		mut j := 0
		for j < needle.len && unsafe { text[i + j] } == needle[j] {
			j++
		}
		if j == needle.len {
			return true
		}
	}
	return false
}

// What separates command-line options. Compared one by one: `!in` a list
// literal built the list on the heap.
fn is_cmdline_space(c u8) bool {
	return c == ` ` || c == `\t` || c == `\r` || c == `\n`
}

// Allocation-free exact token lookup for decisions made before _vinit. Unlike
// a substring search, `vinix.display=external-test` must not change scanout.
fn early_cmdline_has_token(token string) bool {
	kernel_file := limine.kernel_file()
	if kernel_file == unsafe { nil } || kernel_file.cmdline == unsafe { nil } {
		return false
	}
	text := unsafe { &u8(kernel_file.cmdline) }
	mut start := 0
	for index := 0; true; index++ {
		value := unsafe { text[index] }
		if value != 0 && !is_cmdline_space(value) {
			continue
		}
		length := index - start
		if length == token.len {
			mut matches := true
			for offset := 0; offset < length; offset++ {
				if unsafe { text[start + offset] } != token[offset] {
					matches = false
					break
				}
			}
			if matches {
				return true
			}
		}
		if value == 0 {
			return false
		}
		start = index + 1
	}
	return false
}

fn kmain() {
	// Before anything that returns: see lib/stack_protector.v.
	C.vinix_stack_guard_init()
	memory.configure_page_size()
	$if warmboot_selftest ? {
		memory.capture_warm_registers()
	}
	// Read the cmdline before touching anything else. The framebuffer used to
	// be written first, which made it impossible to tell a kernel that never
	// ran from one that faulted on the very first pixel: both leave the black
	// screen Limine hands over, and neither reaches the code that could say
	// otherwise. The cmdline only walks a Limine response, so it is the
	// cheapest thing that can run before the answer is needed.
	halt_at_stage = early_cmdline_value('vinix.halt_at=')
	skip_early_term := early_cmdline_contains('vinix.no_early_term=1')
	external_display := early_cmdline_has_token('vinix.display=external')
	automatic_display := !external_display && early_cmdline_has_token('vinix.display=auto')
	term.select_framebuffer(external_display || automatic_display)

	// Stage 0 deliberately precedes every access to hardware state, so its
	// halt asks one question and no other: was the kernel entered at all?
	// Powering off here means Limine's handoff worked and V's globals are
	// readable, before any assumption about the display can interfere.
	if halt_at_stage == 0 {
		cpu.psci_call(cpu.psci_system_off)
		cpu.psci_call(cpu.psci_system_reset)
		for {
		}
	}

	// From here on a fault resets the machine instead of dying quietly, so the
	// three outcomes a stage halt can produce stay distinguishable: power off
	// means the stage was reached, reboot means something faulted before it,
	// and a black screen means a hang or no entry at all. Only armed while
	// diagnosing, since a normal boot wants a panic message, not a reset.
	if halt_at_stage >= 0 {
		cpu.install_early_fault_reset()
	}

	// Prove the signal channel itself works before trusting what it reports.
	// A deliberate null store should reboot the machine; if it does not, PSCI
	// reset is unavailable here and a quiet machine means nothing.
	if early_cmdline_contains('vinix.serror=report') {
		exception.tolerate_serrors(8)
	}
	if early_cmdline_contains('vinix.force_fault=1') {
		fault_probe := unsafe { &u64(nil) }
		unsafe {
			*fault_probe = 0
		}
	}

	// Can we drive this display at all? A whole-screen fill cannot be confused
	// with a dark panel or with leftover bootloader text the way a 16-row bar
	// can. Limine clears the framebuffer before handoff, so black is its work,
	// not evidence about ours; green is. In normal boot flanterm's clear
	// immediately replaces it, so this costs one frame.
	term.early_screen_fill(1)

	// Stage 1 sits after the fill to report whether that fill survived, so
	// halting on it has to happen here rather than in boot_stage.
	if halt_at_stage == 1 {
		cpu.psci_call(cpu.psci_system_off)
		cpu.psci_call(cpu.psci_system_reset)
		for {
		}
	}

	// Do not hard-stop on base revision mismatch. Some real-hardware boot
	// chains may provide an older Limine build; continue and rely on feature
	// checks for individual requests.
	if limine_base_revision.revision != 0 {
		C.printf(c'limine: base revision negotiation mismatch (value=%llu), continuing\n', limine_base_revision.revision)
	}

	// Initialize the memory allocator.
	memory.pmm_init()
	boot_stage(2)

	// Call Vinit to initialise the runtime
	C._vinit(0, 0)
	boot_stage(3)
	// Bring up terminal as early as possible to surface boot progress
	// before we switch to kernel-owned page tables.
	if !skip_early_term {
		term.initialise()
		// 13 proves flanterm_fb_init returned; 14 proves it can render.
		// Both are drawn after its clear, so they survive on screen.
		boot_stage(13)
		print('\n=== Vinix aarch64 (early) ===\n')
		term.report_framebuffer_selection(automatic_display)
		boot_stage(14)
	}

	configure_apple_bringup_from_cmdline(automatic_display)

	// QEMU's virt machine names itself in its ACPI tables, so an image booted
	// in QEMU without vinix.qemu_platform=1 -- a release ISO, say -- still gets
	// its keyboard, tablet and interrupt controller. Apple hardware has no ACPI.
	// vinix.platform=acpi skips this, so the path other UEFI machines take can
	// be exercised in QEMU.
	if !force_qemu_platform && firmware.is_qemu()
		&& !early_cmdline_contains('vinix.platform=acpi') {
		force_qemu_platform = true
	}

	// Optional QEMU virt MMIO path (PL011/GIC/Virtio-input). Keep this opt-in
	// so missing DTB on real hardware does not trigger invalid MMIO accesses.
	if force_qemu_platform {
		uart.initialise(memory.get_hhdm_offset() + 0x09000000)
		uart.puts(c'\n=== Vinix aarch64 booting (qemu mode) ===\n')
	}
	security.initialise_boot_policy()

	// Set up exception vectors (replaces x86 GDT/IDF/ISR)
	exception.initialise()
	boot_stage(4)

	_ = stubs.toupper(0)

	// Parse device tree (replaces ACPI on Apple Silicon)
	mut have_dt := false
	mut use_aic := false
	if dtb_req.response != unsafe { nil } {
		dtb_addr := dtb_req.response.dtb_addr
		if devicetree.parse(voidptr(dtb_addr)) {
			have_dt = true
		}
	}
	if have_dt {
		if psci := devicetree.find_compatible('arm,psci-0.2') {
			if devicetree.get_string_prop(psci, 'method') or { '' } == 'smc' {
				cpu.configure_psci_smc()
			}
		}
	}
	boot_stage(if have_dt { u32(5) } else { u32(6) })

	// The framebuffer must survive the page-table switch: it is the first thing
	// written afterwards and the only place a panic can be shown. Map it from
	// its own span so a memory map without a FRAMEBUFFER entry cannot lose it.
	fb_phys, fb_len := term.framebuffer_phys_span()
	memory.declare_framebuffer(fb_phys, fb_len)
	memory.vmm_init()
	exception.install_guarded_stack(0)
	boot_stage(7)
	$if warmboot_selftest ? {
		if force_qemu_platform && firmware.is_qemu() && !smp.available()
			&& early_cmdline_has_token('vinix.warmboot_selftest=1') {
			if memory.arrived_from_warmboot() {
				uart.puts(c'WARMBOOT PASS replacement ARM64 kernel reached its own page tables\n')
			} else {
				uart.puts(c'WARMBOOT START resident ARM64 kernel\n')
				memory.warmboot_entry_selftest() or {
					panic('ARM64 warmboot self-test could not prepare its handoff')
				}
			}
		}
	}

	// Init terminal (after vmm_init so page tables are active and framebuffer is mapped)
	if !skip_early_term {
		term.initialise()
	}
	if have_dt && !force_qemu_platform {
		if serial := devicetree.find_compatible('arm,pl011') {
			if regs := devicetree.get_translated_reg_ranges(serial) {
				if regs.len > 0 && regs[0].base != 0 && regs[0].size >= 0x1000 {
					uart.initialise(memory.map_mmio(regs[0].base, 0x1000))
				}
				unsafe { regs.free() }
			}
		}
	}
	print('\n=== Vinix aarch64 ===\n')
	if !have_dt {
		print('WARNING: No usable device tree blob\n')
	}

	// Apple-specific hardware init (only with device tree / Apple Silicon)
	if have_dt {
		// Apple Interrupt Controller: from m1n1's Linux tree, or from iBoot's
		// own when the Apple loader started us.
		apple_adt := devicetree.is_apple_adt()
		mut aic_phys := u64(0)
		if apple_adt {
			declare_adt_posted_ranges()
		} else {
			aic_phys = get_dt_base('apple,aic2', 0)
			if aic_phys == 0 {
				aic_phys = get_dt_base('apple,aic', 0)
			}
		}
		if apple_adt || aic_phys != 0 {
			print('init aic...\n')
			// Two channels around the call: a red bar (row 40) and a line with
			// the CPU state, so "nothing after init aic" can be pinned to the
			// call itself, to the callee, or to the text path.
			term.early_stage_mark(40)
			C.kprintf(c'aic.0 calling initialise, CurrentEL=%llu DAIF=0x%llx\n', u64(cpu.read_currentel()),
				u64(cpu.read_daif()))
			started := if apple_adt { initialise_adt_aic() } else { aic.initialise(aic_phys) }
			if started {
				if timer_irq := parse_aic_guest_virtual_timer_irq() {
					aic_timer_irq = timer_irq
				}
				// Timer is FIQ-delivered on Apple Silicon: service it from the FIQ
				// dispatch path instead of unmasking it as an AIC hardware IRQ.
				aic.register_fiq_handler(apple_timer_fiq)
				use_aic = true
				C.kprintf(c'aic: timer via FIQ (dt irq hint %llu)\n', u64(aic_timer_irq))
				print('aic done\n')
			} else {
				// Keep going on CPU 0 without an interrupt controller: the rest of
				// bring-up (PMGR, timer, scheduler) still tells us how far the
				// hardware gets, and the timer is FIQ-delivered regardless.
				print('aic: unusable, continuing without it\n')
			}
			term.early_stage_mark(47) // gray: back in kmain after the AIC
			print('aic.10 back in kmain\n')
		} else {
			print('no Apple AIC node found in device tree\n')
		}

		// Apple Power Manager
		pmgr_addr := get_dt_base('apple,pmgr', 0)
		if pmgr_addr != 0 {
			print('init pmgr...\n')
			pmgr.initialise(pmgr_addr)
			print('pmgr done\n')
		}

		// Apple watchdog: U-Boot leaves it armed with about a minute on the
		// clock, which is why a working boot reset into macOS at the shell.
		// iBoot's, which the loader switched off, is there to restart by.
		wdt_addr := get_dt_base('apple,wdt', 0)
		if apple_adt {
			power.find_watchdog()
		} else if wdt_addr != 0 {
			print('init wdt...\n')
			wdt.initialise(wdt_addr)
			print('wdt done\n')
		} else {
			print('no Apple watchdog node in device tree\n')
		}
	} else {
		print('skipping Apple-specific HW init (no device tree)\n')
	}
	boot_stage(8)

	// A UEFI machine other than QEMU -- VirtualBox's, say -- describes its
	// console UART and interrupt controller in ACPI instead of putting them at
	// QEMU's addresses. Apple hardware has no ACPI and took the path above.
	acpi_platform := !use_aic && !force_qemu_platform && firmware.has_acpi()
	if acpi_platform {
		// VirtualBox has no SPCR; its UART is only in the DSDT.
		uart_phys := firmware.console_uart() or { firmware.dsdt_pl011() or { u64(0) } }
		if uart_phys != 0 {
			uart.initialise(memory.map_mmio(uart_phys, 0x1000))
			uart.puts(c'\n=== Vinix aarch64 booting (ACPI) ===\n')
		}
	}

	// Virtio-input keyboard probe/GIC setup is for the QEMU virt machine.
	if !use_aic && force_qemu_platform {
		print('init virtio-input...\n')
		virtio_input.initialise(memory.get_hhdm_offset())
		print('virtio-input done\n')
	} else if use_aic {
		print('skipping virtio-input (Apple bring-up path)\n')
	} else {
		print('skipping qemu MMIO init (set vinix.qemu_platform=1 to enable)\n')
	}

	// ARM Generic Timer (works on both QEMU virt and Apple Silicon)
	print('init timer...\n')
	timer.initialise()
	print('timer done\n')
	boot_stage(9)

	// Interrupt controller: GIC for QEMU virt, AIC for Apple Silicon
	if !use_aic && force_qemu_platform {
		print('init gic (QEMU virt)...\n')
		gic.initialise(memory.get_hhdm_offset())
		print('gic done\n')
	} else if !use_aic && have_dt && initialise_fdt_gic() {
		cpuidle.configure_platform_wfi()
		print('gic done (FDT)\n')
	} else if acpi_platform {
		if g := firmware.gic() {
			C.kprintf(c'init gic (ACPI: GICD 0x%llx, GICR 0x%llx)...\n', u64(g.dist), u64(g.redist))
			gic.initialise_at(g.dist, g.redist, g.redist_len, false)
			print('gic done\n')
		} else {
			print('no GIC in the MADT\n')
		}
	}

	// ARM64 PCI ECAM setup is not wired yet; skip to avoid unsafe probing.
	print('skipping PCI (ARM64 ECAM setup not implemented)\n')

	// The machine's memory topology. Read after the higher half is live, since
	// the ACPI tables a UEFI machine describes it in are reached through it, and
	// before smp, which hands out the logical CPU numbers the nodes are then
	// matched against.
	print('init numa...\n')
	numa.initialise()
	print('numa done\n')

	sched.configure_virtual_idle(!use_aic && force_qemu_platform,
		early_cmdline_has_token('vinix.hvf_fast_idle=1'))
	// Limine 12.8's VHE-aware trampoline can safely park Apple APs at EL2. Use
	// four logical CPUs on Apple hardware while retaining the existing all-CPU
	// behaviour in virtual machines (currently configured with four vCPUs).
	// Limine leaves every AP above the limit parked.
	if smp.available() {
		if use_aic {
			print('init smp (Apple hardware, 4 CPU limit)...\n')
		} else {
			print('init smp...\n')
		}
		smp.initialise(if use_aic { u64(4) } else { u64(0) })
		print('smp done\n')
	} else if use_aic {
		print('skipping SMP (no bootloader MP response)\n')
		bootstrap_cpu0()
	} else if have_dt {
		print('skipping SMP (no bootloader MP response; build with -d limine_mp)\n')
		bootstrap_cpu0()
	} else {
		print('skipping SMP (no device tree)\n')
		bootstrap_cpu0()
	}

	// Every logical CPU now exists, so each can be told which node it sits on.
	numa.attach_cpus()

	print('init time...\n')
	acpisync.test_boot()
	time.initialise()
	print('time done\n')

	print('init sched...\n')
	sched.initialise()
	// Wire scheduler timer callback for the active interrupt controller.
	if !use_aic && gic.is_initialised() {
		gic.set_timer_handler(sched.get_timer_handler())
	}
	print('sched done\n')
	boot_stage(10)

	print('spawning kmain_thread via scheduler...\n')
	// Capture the early platform decision before the scheduler handoff. Limine's
	// response storage is bootloader-owned and must not be re-read later.
	spawn kmain_thread(force_qemu_platform, acpi_platform)
	print('spawn done, calling await...\n')

	sched.enter_idle()
}

fn initialise_fdt_gic() bool {
	node := devicetree.find_compatible('arm,gic-v3') or { return false }
	regs := devicetree.get_translated_reg_ranges(node) or { return false }
	defer { unsafe { regs.free() } }
	if regs.len < 2 || regs[0].base == 0 || regs[0].size < 0x10000
		|| regs[1].base == 0 || regs[1].size < 0x20000 {
		return false
	}
	gic.initialise_at(regs[0].base, regs[1].base, regs[1].size, true)
	return true
}
