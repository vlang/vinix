// SPDX-License-Identifier: GPL-2.0-only
// C interop field views only. Definitions/sizeof/layout come from Linux headers.
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"

@[typedef]
struct C.vnp_const_pci_dev {}
@[typedef]
struct C.vnp_const_pci_id {}
@[typedef]
struct C.vnp_id_ptr {}
@[typedef]
struct C.vnp_const_char {}
@[typedef]
struct C.vnp_const_void {}
@[typedef]
struct C.vnp_ulong {}
@[typedef]
struct C.vnp_resource_size {}
@[typedef]
struct C.vnp_irq_handler {}
@[typedef]
struct C.vnp_irq_return {}
@[typedef]
struct C.vnp_power {}
@[typedef]
struct C.vnp_channel {}
@[typedef]
struct C.vnp_link_state {}
@[typedef]
struct C.vnp_module {}
@[typedef]
struct C.vnp_driver_override {
mut:
	name &C.vnp_const_char
	@lock C.spinlock_t
}
struct C.kref {
mut:
	refcount C.refcount_t
}
struct C.kobject {
mut:
	name &C.vnp_const_char
	entry C.list_head
	parent &C.kobject
	kref C.kref
	state_initialized u32
}
struct C.dev_links_info {
mut:
	suppliers C.list_head
	consumers C.list_head
	defer_sync C.list_head
	status C.vnp_link_state
}
struct C.device_dma_parameters {
mut:
	max_segment_size u32
	segment_boundary_mask C.vnp_ulong
	min_align_mask u32
}
struct C.bus_type {
mut:
	name &C.vnp_const_char
}
struct C.device_driver {
mut:
	name &C.vnp_const_char
	bus &C.bus_type
	owner &C.vnp_module
	mod_name &C.vnp_const_char
}
struct C.device {
mut:
	kobj C.kobject
	parent &C.device
	init_name &C.vnp_const_char
	bus &C.bus_type
	driver &C.device_driver
	driver_data voidptr
	driver_override C.vnp_driver_override
	mutex C.mutex
	links C.dev_links_info
	dma_mask &C.vnd_u64
	coherent_dma_mask C.vnd_u64
	bus_dma_limit C.vnd_u64
	dma_parms &C.device_dma_parameters
	dma_pools C.list_head
	devres_lock C.spinlock_t
	devres_head C.list_head
	release fn (&C.device) = unsafe { nil }
}
struct C.resource {
mut:
	start C.vnp_resource_size
	end C.vnp_resource_size
	name &C.vnp_const_char
	flags C.vnp_ulong
	parent &C.resource
	sibling &C.resource
	child &C.resource
}
struct C.pci_device_id {
mut:
	vendor u32
	device u32
	subvendor u32
	subdevice u32
	class u32
	class_mask u32
	driver_data C.vnp_ulong
	override_only u32
}
struct C.pci_dynids {
mut:
	@lock C.spinlock_t
	list C.list_head
}
struct C.pci_driver {
mut:
	node C.list_head
	name &C.vnp_const_char
	id_table &C.vnp_const_pci_id
	probe fn (&C.pci_dev, &C.vnp_const_pci_id) i32 = unsafe { nil }
	remove fn (&C.pci_dev) = unsafe { nil }
	shutdown fn (&C.pci_dev) = unsafe { nil }
	driver C.device_driver
	dynids C.pci_dynids
}
struct C.pci_bus {
mut:
	node C.list_head
	parent &C.pci_bus
	children C.list_head
	devices C.list_head
	self &C.pci_dev
	slots C.list_head
	resources C.list_head
	number u8
	primary u8
	name [48]u8
	dev C.device
}
struct C.pci_dev {
mut:
	bus_list C.list_head
	bus &C.pci_bus
	devfn u32
	vendor u16
	device u16
	subsystem_vendor u16
	subsystem_device u16
	class u32
	revision u8
	hdr_type u8
	devcap u32
	pcie_cap u8
	msi_cap u8
	msix_cap u8
	pin u8
	pcie_flags_reg u16
	driver &C.pci_driver
	dma_mask C.vnd_u64
	dma_parms C.device_dma_parameters
	current_state C.vnp_power
	pm_cap u8
	error_state C.vnp_channel
	dev C.device
	cfg_size i32
	irq u32
	resource [11]C.resource
	is_busmaster u32
	msi_enabled u32
	msix_enabled u32
	state_saved u32
	enable_cnt C.atomic_t
	pcie_cap_lock C.spinlock_t
	saved_config_space [16]u32
}
struct C.msix_entry {
mut:
	vector u32
	entry u16
}
struct C.irq_affinity {}

