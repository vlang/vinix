/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_PCI_V_CONTRACT_H
#define VINIX_LINUXKPI_PCI_V_CONTRACT_H
#include "linuxkpi_network_dma_v_contract.h"
#include "stack_slots.h"
#define u64 vkh_linux_u64
#define timezone vkh_linux_timezone
#define ffs vkh_linux_ffs
#define fls vkh_linux_fls
#include <linux/pci.h>
#include <linux/interrupt.h>
#include <linux/kref.h>
#include <linux/mutex.h>
#include <linux/slab.h>
#include <linux/ioport.h>
typedef typeof(((struct device *)0)->driver_override) vnp_driver_override;
typedef struct module vnp_module;
typedef const struct pci_dev vnp_const_pci_dev;
typedef const struct pci_device_id vnp_const_pci_id;
typedef const struct pci_device_id *vnp_id_ptr;
typedef const char vnp_const_char;
typedef const void vnp_const_void;
typedef unsigned long vnp_ulong;
typedef resource_size_t vnp_resource_size;
typedef irq_handler_t vnp_irq_handler;
typedef irqreturn_t vnp_irq_return;
typedef pci_power_t vnp_power;
typedef pci_channel_state_t vnp_channel;
typedef enum dl_dev_state vnp_link_state;
#undef fls
#undef ffs
#undef timezone
#undef u64
#include "linuxkpi_pci_native.h"
#include "linuxkpi_pci_irq_native.h"
#if !defined(CONFIG_PCI) || !defined(CONFIG_PCI_MSI)
#error "native e1000e PCI facade requires the shared PCI/MSI runtime profile"
#endif
#if defined(CONFIG_PM) || defined(CONFIG_PM_SLEEP) || defined(CONFIG_PCI_IOV)
#error "native e1000e PCI facade has no PM or SR-IOV lifecycle"
#endif
_Static_assert(DEVICE_COUNT_RESOURCE == 11, "runtime PCI resource profile");
_Static_assert(sizeof(vnp_ulong) == 8 && sizeof(vnp_resource_size) == 8, "PCI scalar widths");
_Static_assert(sizeof(vnp_irq_handler) == 8 && sizeof(vnp_irq_return) == 4, "Linux IRQ ABI");
_Static_assert(sizeof(((struct msix_entry *)0)->vector) == 4 &&
               sizeof(((struct msix_entry *)0)->entry) == 2, "Linux MSI-X entry fields");
_Static_assert(sizeof(vnp_power) == 4 && sizeof(vnp_channel) == 4, "PCI state ABI");
int vinix_linuxkpi_dma_quarantine(struct device *);
int vinix_linuxkpi_network_device_activate(void *, void *, void *);
bool vinix_linuxkpi_network_device_prepare_remove(void *);
bool vinix_linuxkpi_network_device_quiesce(void *);
bool vinix_linuxkpi_network_device_drained(void *);
bool vinix_linuxkpi_network_device_released(void *);
bool vinix_linuxkpi_network_device_open_failed(void *);
#endif


