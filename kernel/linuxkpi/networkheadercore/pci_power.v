// SPDX-License-Identifier: GPL-2.0-only
// The shared runtime profile has no platform wake routing or PM transitions.
// Expose that limitation while still allowing checked hardware PME shutdown.
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"

@[export: 'pci_dev_run_wake']
pub fn pci_dev_run_wake(device &C.pci_dev) bool {
	unsafe {
		slot := pci_acquire(voidptr(device)) or { return false }
		defer { pci_put(slot) }
		// No native PCIe PME service, platform wake route, or upstream
		// wake-capable bridge is registered by this root-function transport.
		return false
	}
}

fn pci_disable_pme_locked(slot &PciBinding) i32 {
	unsafe {
		capability := u32(slot.device.pm_cap)
		if capability == 0 { return 0 }
		if capability < 0x40 || capability > 0xf8 || capability & 3 != 0 { return -22 }
		control, status := pci_raw_read(slot, capability + 4, 2)
		if status != 0 { return status }
		// PMCSR.PME_Status is RW1C. Acknowledge it explicitly, preserve
		// the existing power-state/control fields, and clear PME_Enable.
		value := (control & ~u32(0x100)) | 0x8000
		written := C.vinix_linuxkpi_pci_native_write(slot.token, capability + 4, 2, value)
		if written != 0 { return written }
		observed, read_status := pci_raw_read(slot, capability + 4, 2)
		if read_status != 0 { return read_status }
		// Status can change independently; never require RW1C readback
		// equality. PME admission must be off and power state unchanged.
		if observed & 0x100 != 0 || (observed & 3) != (control & 3) { return -5 }
		return 0
	}
}

@[export: 'pci_enable_wake']
pub fn pci_enable_wake(device &C.pci_dev, state C.vnp_power, enable bool) i32 {
	unsafe {
		slot := pci_acquire(voidptr(device)) or { return -19 }
		defer { pci_put(slot) }
		// Matches the original device_may_wakeup rejection: this profile
		// never registers a system wake source or enables CONFIG_PM_SLEEP.
		if enable { return -22 }
		flags := pci_enter()
		status := pci_disable_pme_locked(slot)
		if status != 0 && slot.error == 0 { slot.error = status }
		pci_leave(flags)
		if status != 0 {
			pci_network_fence(voidptr(slot))
			pci_poison_dma(slot)
		}
		return status
	}
}

@[export: 'pci_prepare_to_sleep']
pub fn pci_prepare_to_sleep(device &C.pci_dev) i32 {
	unsafe {
		slot := pci_acquire(voidptr(device)) or { return -19 }
		defer { pci_put(slot) }
		// No sleep transition is implemented or advertised. In particular,
		// do not update current_state or report success while still in D0.
		return -95
	}
}
