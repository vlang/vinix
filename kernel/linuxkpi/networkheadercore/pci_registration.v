// SPDX-License-Identifier: GPL-2.0-only
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"

fn pci_supported_builtin(driver &C.pci_driver) bool {
	unsafe {
	if driver ==  nil  || driver.name ==  nil  || driver.id_table ==  nil 
		|| driver.probe ==  nil  || driver.remove ==  nil  { return false }
	expected := c'e1000e'
	for i in 0 .. 7 {
		if  (&u8(driver.name))[i]  !=  expected[i]  { return false }
	}
	return true

	}
}

@[export: '__pci_register_driver']
pub fn pci_register_driver(driver &C.pci_driver, owner &C.vnp_module, module_name &C.vnp_const_char) i32 {
	unsafe {
	// Probe/failed-probe ownership contracts below are audited for this
	// unchanged built-in driver. Dynamic modules are not advertised.
	if owner !=  nil  || !pci_supported_builtin(driver) { return -95 }
	flags := pci_enter()
	if pci_facade_driver !=  nil  { pci_leave(flags); return -16 }
	
		pci_facade_driver = driver
		pci_facade_bus_type.name = &C.vnp_const_char(c'pci')
		driver.driver.name = driver.name
		driver.driver.bus = &pci_facade_bus_type
		driver.driver.owner = owner
		driver.driver.mod_name = module_name
		C.INIT_LIST_HEAD(&driver.node)
		C.INIT_LIST_HEAD(&driver.dynids.list)
		C.spin_lock_init(&driver.dynids.@lock)
	
	pci_leave(flags)
	status := C.vinix_linuxkpi_pci_native_register(voidptr(driver), voidptr(pci_foreign_match),
		voidptr(pci_foreign_probe), voidptr(pci_foreign_remove))
	if status != 0 {
		undo := pci_enter()
		pci_facade_driver =  nil 
		pci_leave(undo)
	}
	return status

	}
}

@[export: 'pci_unregister_driver']
pub fn pci_unregister_driver(driver &C.pci_driver) {
	unsafe {
	flags := pci_enter()
	matches := driver !=  nil  && pci_facade_driver == driver
	pci_leave(flags)
	if !matches { C.WARN_ON_ONCE(true); return }
	status := C.vinix_linuxkpi_pci_native_unregister(voidptr(driver))
	if status != 0 { C.WARN_ON_ONCE(true); return }
	finish := pci_enter()
	pci_facade_driver =  nil 
	pci_leave(finish)

	}
}
