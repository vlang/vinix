// SPDX-License-Identifier: GPL-2.0-only
@[has_globals]
module linuxkpi

#flag -I @VMODROOT/include

import devcore
import klock
import pci
import sched
import x86.apic
import x86.cpu.local as cpulocal
import x86.hpet as hpet_clock
import x86.idt

// Host output transport for the unchanged native diagnostic calls.
#include <stdio.h>
#define kprintf printf
fn C.kprintf(&char, ...) i32

__global (
	fixture_config [256]u8
	fixture_write_failure bool
	fixture_write_after_failure bool
	fixture_fail_offset i32
	fixture_ordinary_task bool
	fixture_callbacks u32
	fixture_enable_observed_handler bool
	fixture_handle u64
	fixture_irq u32
	fixture_control_status i32
	fixture_scheduled bool
)

fn smp_boot_context() bool { return fixture_ordinary_task }

fn fixture_get(offset u32, width u32) u32 {
	mut value := u32(0)
	for byte in u32(0) .. width {
		value |= u32(fixture_config[offset + byte]) << (byte * 8)
	}
	return value
}

fn fixture_put(offset u32, width u32, value u32) {
	for byte in u32(0) .. width {
		fixture_config[offset + byte] = u8(value >> (byte * 8))
	}
}

@[export: 'vinix_pci_config_read']
fn fixture_config_read(domain u32, bus u32, slot u32, function u32,
	offset u64, width u32, value &u32) i32 {
	if domain != 0 || bus != 0 || slot != 1 || function != 0 { return 2 }
	if (width != 1 && width != 2 && width != 4) || offset + width > 256
		|| offset & (width - 1) != 0 { return 1 }
	if offset == 0 && width == 4 {
		if fixture_identity_reads_until_failure == 0 { return 2 }
		if fixture_identity_reads_until_failure > 0 { fixture_identity_reads_until_failure-- }
	}
	unsafe { *value = fixture_get(u32(offset), width) }
	return 0
}

@[export: 'vinix_pci_config_write']
fn fixture_config_write(domain u32, bus u32, slot u32, function u32,
	offset u64, width u32, value u32) i32 {
	if domain != 0 || bus != 0 || slot != 1 || function != 0 { return 2 }
	if (width != 1 && width != 2 && width != 4) || offset + width > 256
		|| offset & (width - 1) != 0 { return 1 }
	// This observation is at the actual native transport boundary.
	assert idt.fixture_handler() != unsafe { nil }
	assert pci_irq_lock.fixture_held()
	if offset == 0x52 && value & 1 != 0 {
		vector := u8(fixture_get(0x5c, 2))
		state := &pci_irq_slots[vector]
		assert state.occupied && state.registered
		// Re-enable can publish accepting after its checked config write:
		// dispatch waits for the same native IRQ lock held above.
		assert state.accepting || state.disable_depth > 0
		assert state.callback != unsafe { nil }
		assert fixture_get(4, 2) & (1 << 10) != 0
		fixture_enable_observed_handler = true
	}
	if offset == 0x72 && value & 0x8000 != 0 {
		// Observe callback publication at actual function-enable transport.
		mut published := false
		for index in 32 .. 240 {
			state := &pci_irq_slots[index]
			if state.occupied && state.mode == .msix && state.registered {
				assert state.accepting && state.callback != unsafe { nil }
				published = true
			}
		}
		assert published
		for index in 0 .. 5 { assert fixture_msix_table[index * 4 + 3] & 1 != 0 }
		fixture_msix_enable_observed_handler = true
	}
	failing := fixture_write_failure && (fixture_fail_offset < 0 || u64(fixture_fail_offset) == offset)
	if !failing || fixture_write_after_failure { fixture_put(u32(offset), width, value) }
	return if failing { i32(2) } else { i32(0) }
}

@[export: 'vinix_pci_config_update_command']
fn fixture_command(domain u32, bus u32, slot u32, function u32, clear u16, set u16) i32 {
	if domain != 0 || bus != 0 || slot != 1 || function != 0 { return 2 }
	failing := fixture_write_failure && (fixture_fail_offset < 0 || fixture_fail_offset == 4)
	if failing && !fixture_write_after_failure { return 2 }
	fixture_put(4, 2, (fixture_get(4, 2) & ~u32(clear)) | u32(set))
	return if failing { i32(2) } else { i32(0) }
}

fn fixture_checked_remove(mut _dev devcore.Device) bool { return false }

fn fixture_reset() {
	fixture_msix_reset_state()
	pci_irq_slots = [256]PciIrqSlot{}
	pci_irq_lock = klock.Lock{}
	pci_irq_diagnostic_reports = 0
	fixture_config = [256]u8{}
	fixture_write_failure = false
	fixture_write_after_failure = false
	fixture_fail_offset = -1
	fixture_ordinary_task = true
	fixture_callbacks = 0
	fixture_enable_observed_handler = false
	fixture_handle = 0
	fixture_irq = 0
	fixture_control_status = 0
	fixture_scheduled = false
	idt.fixture_reset()
	apic.fixture_reset()
	cpulocal.fixture_reset()
	hpet_clock.fixture_reset()
	sched.fixture_hook(unsafe { nil })
	// 64-bit MSI with per-vector masking, one supported message.
	fixture_put(0, 4, 0x12348086)
	fixture_put(4, 2, 7)
	fixture_put(6, 2, 0x10)
	fixture_put(0x34, 1, 0x50)
	fixture_put(0x50, 2, 0x05)
	fixture_put(0x52, 2, 0x180)
	fixture_put(0x54, 4, 0xfee03000)
	fixture_put(0x58, 4, 0x12345678)
	fixture_put(0x5c, 2, 0x4020)
	fixture_put(0x60, 4, 0xa)
	devcore.fixture_reset(&devcore.Device{
		bus: .pci
		vendor: 0x8086
		device: 0x1234
		pci: &pci.PCIDevice{ slot: 1 }
		driver: &devcore.Driver{ remove_checked: fixture_checked_remove }
	})
}

fn fixture_owner() voidptr { return voidptr(devcore.device_at(0)) }

fn fixture_allocate() {
	assert pci_msi_allocate(fixture_owner(), &fixture_handle, &fixture_irq) == 0
	assert fixture_handle != 0
	assert fixture_irq >= 32 && fixture_irq < 0xf0
	assert fixture_get(0x52, 2) & 1 == 0
	assert fixture_get(0x58, 4) == 0
	assert fixture_get(0x5c, 2) == (0x4000 | fixture_irq)
}

fn fixture_callback(irq u32, context voidptr) i32 {
	assert irq == fixture_irq
	assert context == voidptr(0x9876)
	assert !pci_irq_lock.fixture_held()
	fixture_callbacks++
	return 1
}

fn fixture_callback_disable(irq u32, context voidptr) i32 {
	fixture_callback(irq, context)
	assert pci_msi_disable(fixture_handle) == 0
	// Waiting inside the real callback is refused before taking ownership.
	assert pci_msi_free_irq(fixture_handle, context, 0) == pci_irq_deadlock
	return 1
}

fn fixture_deliver() {
	mut frame := cpulocal.GPRState{}
	fixture_ordinary_task = false
	pci_irq_interrupt(fixture_irq, unsafe { &frame })
	fixture_ordinary_task = true
}

fn fixture_request(callback voidptr) {
	assert pci_msi_request(fixture_handle, callback, voidptr(0x9876), 0) == 0
	assert fixture_enable_observed_handler
	assert fixture_get(0x52, 2) & 1 != 0
}

// A wait-yield hook represents the continuation of an already admitted
// callback. Admission/dispatch itself is exercised separately above; this
// deterministic schedule tests stop/wait ownership without claiming SMP.
fn fixture_finish_during_synchronize() {
	assert !pci_irq_lock.fixture_held()
	assert pci_irq_slots[fixture_irq].busy
	assert !pci_irq_slots[fixture_irq].detaching
	fixture_ordinary_task = false
	fixture_control_status = pci_msi_disable(fixture_handle)
	fixture_ordinary_task = true
	assert fixture_control_status == 0
	pci_irq_slots[fixture_irq].active = 0
	fixture_scheduled = true
	sched.fixture_hook(unsafe { nil })
}

fn fixture_finish_during_free() {
	assert !pci_irq_lock.fixture_held()
	assert pci_irq_slots[fixture_irq].busy
	assert pci_irq_slots[fixture_irq].detaching
	assert !pci_irq_slots[fixture_irq].accepting
	fixture_ordinary_task = false
	assert pci_msi_enable(fixture_handle) == pci_irq_busy
	assert pci_msi_disable(fixture_handle) == pci_irq_busy
	fixture_ordinary_task = true
	pci_irq_slots[fixture_irq].active = 0
	fixture_scheduled = true
	sched.fixture_hook(unsafe { nil })
}


