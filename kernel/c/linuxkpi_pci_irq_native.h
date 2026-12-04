/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_PCI_IRQ_NATIVE_H
#define VINIX_LINUXKPI_PCI_IRQ_NATIVE_H

#include <stdint.h>

/*
 * All operations return zero or a negative errno. Handles are generation-
 * checked ownership tokens; IRQ numbers are native vectors. The ordinary-task
 * operations reject IRQ/preemption-disabled contexts.
 *
 * allocate borrows a devcore Device pointer whose driver has remove_checked.
 * On failure a NONZERO handle still owns quarantined native state: retain it in
 * driver_data and return false from remove_checked until release succeeds.
 * Neither a failed disable nor a timed-out free permits dev_id storage to die.
 *
 * The bridge serializes driver lifecycle operations. It does not treat these
 * errors as successful void Linux operations, discard a retained token, or
 * change interrupt modes while an MSI token or MSI-X group survives.
 */
int32_t vinix_linuxkpi_pci_msi_allocate(void *native_owner,
                                     uint64_t *handle, uint32_t *irq);
/* Nonwaiting variant: caller holds its lifecycle mutex and IRQ-safe admission
 * lock after validating ordinary task context before lock entry. */
int32_t vinix_linuxkpi_pci_msi_request_atomic(uint64_t handle, void *handler,
                                           void *dev_id, uint64_t flags);
int32_t vinix_linuxkpi_pci_msi_request(uint64_t handle, void *handler,
                                    void *dev_id, uint64_t flags);
/* Non-waiting nested disable/enable. Only successful disables add a level. */
int32_t vinix_linuxkpi_pci_msi_disable(uint64_t handle);
int32_t vinix_linuxkpi_pci_msi_enable(uint64_t handle);
/* timeout_ns may be zero for a poll; at most 60 seconds. */
int32_t vinix_linuxkpi_pci_msi_synchronize(uint64_t handle, uint64_t timeout_ns);
int32_t vinix_linuxkpi_pci_msi_free_irq(uint64_t handle, void *dev_id,
                                     uint64_t timeout_ns);
/* Requires a detached callback. Restores config, then releases the lease. */
int32_t vinix_linuxkpi_pci_msi_release(uint64_t handle);

/*
 * A group owns one to three managed vectors. The MSI-X table has at most eight
 * entries; all advertised entries are masked, including unrequested entries.
 * The facade owns a claimed BAR and a UC/NX mapping of exactly table_count*16
 * bytes beginning at table_physical. Keep that mapping until release returns 0.
 * Table and PBA must share this BAR. The native layer revalidates the actual
 * capability, BIR, BAR address, both extents, and direct-map pointer. It never
 * sizes a BAR while the device is enabled, nor reads or writes the PBA.
 *
 * On error, nonzero group_handle retains the group and its output vector
 * handles. Zero means this allocation attempt retained nothing. Entries is
 * read-only despite the nonconst ABI required by the pinned V export.
 * Per-vector request/disable/enable/synchronize/free/quarantine functions above
 * accept these handles. Only msix_release may release the group/vector leases.
 */
int32_t vinix_linuxkpi_pci_msix_allocate(void *native_owner,
    uint64_t bar_start, uint64_t bar_length, uint64_t table_physical,
    void *table_mapping, uint64_t table_length, uint32_t *entries, uint32_t count,
    uint64_t *group_handle, uint64_t *irq_handles, uint32_t *irqs);
int32_t vinix_linuxkpi_pci_msix_release(uint64_t group_handle);

/* Zero revokes dev_id after failed hardware stop; vector ownership remains.
 * Caller poisons DMA before allowing destructive Linux unwind. */
int32_t vinix_linuxkpi_pci_msi_quarantine_detach(uint64_t, void *, uint64_t);
#endif

