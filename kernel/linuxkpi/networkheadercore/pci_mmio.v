// SPDX-License-Identifier: GPL-2.0-only
// Linux MMIO leases borrow native boot-owned translations. Each outstanding
// lease pins the original PCI binding until its exact iounmap call.
@[has_globals]
@[translated]
module networkheadercore
#include "linuxkpi_network_mmio_v_contract.h"

@[typedef]
struct C.vnp_mmio_volatile_void {}

type PciMmioCallback = fn (voidptr)
fn C.vinix_linuxkpi_pci_mmio_direct(u64, u64) voidptr
fn C.vks_smp_ready() bool
fn C.on_each_cpu(PciMmioCallback, voidptr, i32)
fn C.wbinvd()

// The original inline emits the real serializing WBINVD instruction and
// compiler memory clobber. Native SMP delivery runs this on every online CPU.
fn pci_mmio_flush_cpu(_info voidptr) {
	C.wbinvd()
}

struct PciMmioLease {
mut:
	owner &PciBinding = unsafe { nil }
	address voidptr
	physical u64
	length u64
	bar u32
	preparing bool
}

__global pci_mmio_leases [16]PciMmioLease

fn pci_mmio_contains(slot &PciBinding, bar u32, physical u64, length u64) bool {
	unsafe {
	if bar >= 6 || length == 0 || length - 1 > ~u64(0) - physical
		|| slot.phase !in [.preparing, .active] || slot.config_poisoned
		|| slot.irq_quarantined || slot.enabled == 0
		|| slot.claims & (u32(1) << bar) == 0 {
		return false
	}
	resource := &slot.device.resource[bar]
	start := pci_resource_value(resource.start)
	end := pci_resource_value(resource.end)
	return pci_ulong(resource.flags) & 0x300 == 0x200
		&& start != 0 && end >= start && physical >= start
		&& physical + length - 1 <= end
	}
}

@[export: 'ioremap']
pub fn pci_ioremap(offset C.vnp_resource_size, size C.vnp_ulong) voidptr {
	unsafe {
	physical := pci_resource_value(offset)
	length := pci_ulong(size)
	if !C.vinix_linuxkpi_pci_native_may_wait() || !C.vks_smp_ready() || length == 0
		|| length > 0x1000000 || physical >= 0x100000000
		|| length > u64(0x100000000) - physical {
		return nil
	}
	flags := pci_enter()
	mut owner := &PciBinding(nil)
	mut bar := u32(0)
	mut free_index := -1
	for i in 0 .. 16 {
		if pci_mmio_leases[i].owner == nil { free_index = i; break }
	}
	if free_index < 0 { pci_leave(flags); return nil }
	for i in 0 .. 8 {
		slot := &pci_facade_bindings[i]
		for b := u32(0); b < 6; b++ {
			if !pci_mmio_contains(slot, b, physical, length) { continue }
			// Overlapping claimed BARs are ambiguous ownership, even if
			// firmware assigned the same physical aperture to two devices.
			if owner != nil { pci_leave(flags); return nil }
			owner = slot
			bar = b
		}
	}
	if owner == nil || owner.users == ~u32(0) {
		pci_leave(flags)
		return nil
	}
	first := physical & ~u64(4095)
	end := (physical + length + 4095) & ~u64(4095)
	for i in 0 .. 16 {
		existing := &pci_mmio_leases[i]
		if existing.owner == nil { continue }
		other_first := existing.physical & ~u64(4095)
		other_end := (existing.physical + existing.length + 4095) & ~u64(4095)
		if first < other_end && other_first < end
			&& (voidptr(existing.owner) != voidptr(owner) || existing.preparing) {
			// Closing owners remain represented here until their iounmap;
			// pending same-page maps have not finished cache synchronization.
			pci_leave(flags)
			return nil
		}
	}
	lease := &pci_mmio_leases[free_index]
	*lease = PciMmioLease{owner: owner, physical: physical, length: length,
		bar: bar, preparing: true}
	owner.users++
	pci_leave(flags)

	// Mapping may wait for native TLB acknowledgements, so it runs outside
	// the IRQ-safe PCI admission guard with an owner pin already published.
	address := C.vinix_linuxkpi_pci_mmio_direct(physical, length)
	// Changing PAT bits needs data-cache synchronization as well as the
	// native global TLB shootdown. Complete a real WBINVD on every online
	// CPU before every publication, even when a previous mapping left UC
	// PTEs. Flush a partial native failure too, so a retry cannot mistake
	// changed page-table bits for a completed cache-type transition.
	C.on_each_cpu(pci_mmio_flush_cpu, nil, i32(1))
	published := pci_enter()
	if address == nil || !pci_mmio_contains(owner, bar, physical, length) {
		owner.users--
		C.memset(lease, 0, sizeof(PciMmioLease))
		pci_leave(published)
		return nil
	}
	lease.address = address
	lease.preparing = false
	pci_leave(published)
	return address
	}
}

@[export: 'iounmap']
pub fn pci_iounmap(address &C.vnp_mmio_volatile_void) {
	unsafe {
	if address == nil { return }
	flags := pci_enter()
	for i in 0 .. 16 {
		lease := &pci_mmio_leases[i]
		if lease.owner == nil || lease.preparing || lease.address != voidptr(address) {
			continue
		}
		owner := lease.owner
		// Repeated or overlapping ioremap calls have independent leases,
		// including when the native direct-map pointer is identical.
		C.memset(lease, 0, sizeof(PciMmioLease))
		if owner.users == 0 { C.BUG() }
		owner.users--
		pci_reap_locked(owner)
		pci_leave(flags)
		// The boot map has other native users and owns no per-lease pages.
		// Releasing this lease must never unmap that shared translation.
		return
	}
	pci_leave(flags)
	C.WARN_ON_ONCE(true)
	}
}
