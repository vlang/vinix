// SPDX-License-Identifier: GPL-2.0-only
// Reuse the existing SysV varargs capture and bounded owned printk records.
// Names and arguments are formatted synchronously; queued records retain
// no pointer to the original Linux device after this call returns.
@[translated]
module networkheadercore

#include "linuxkpi_network_net_v_contract.h"
#include "linuxkpi_pci_v_contract.h"

fn C._printk(&char, ...voidptr) i32

struct NetworkLogArguments {
mut:
	fmt &char
	va voidptr
}

fn network_log_level(level &char) i32 {
	unsafe {
		if level != nil && level[0] == char(1) && level[1] >= char(48) && level[1] <= char(55) {
			return i32(level[1]) - 48
		}
		return 4
	}
}

fn network_log_record(level i32, driver &char, name &char, fmt &char, args voidptr) i32 {
	unsafe {
		if fmt == nil || args == nil { return -22 }
		nested := &NetworkLogArguments(C.vinix_stack_alloc(sizeof(NetworkLogArguments)))
		nested.fmt = fmt
		nested.va = args
		return match level {
			0 { C._printk(c'\x01\x30%s %s: %pV', driver, name, nested) }
			1 { C._printk(c'\x01\x31%s %s: %pV', driver, name, nested) }
			2 { C._printk(c'\x01\x32%s %s: %pV', driver, name, nested) }
			3 { C._printk(c'\x01\x33%s %s: %pV', driver, name, nested) }
			4 { C._printk(c'\x01\x34%s %s: %pV', driver, name, nested) }
			5 { C._printk(c'\x01\x35%s %s: %pV', driver, name, nested) }
			6 { C._printk(c'\x01\x36%s %s: %pV', driver, name, nested) }
			7 { C._printk(c'\x01\x37%s %s: %pV', driver, name, nested) }
			else { i32(-22) }
		}
	}
}

fn network_log_driver(device &C.device) &char {
	unsafe {
		if device != nil {
			if device.driver != nil && device.driver.name != nil { return &char(device.driver.name) }
			if device.bus != nil && device.bus.name != nil { return &char(device.bus.name) }
		}
		return c'device'
	}
}

fn network_device_log(level i32, opaque voidptr, fmt &char, args voidptr) i32 {
	unsafe {
		device := &C.device(opaque)
		mut name := &char(c'(unnamed)')
		if device != nil {
			if device.init_name != nil { name = &char(device.init_name) }
			else if device.kobj.name != nil { name = &char(device.kobj.name) }
		}
		return network_log_record(level, network_log_driver(device), name, fmt, args)
	}
}

fn network_interface_log(level i32, opaque voidptr, fmt &char, args voidptr) i32 {
	unsafe {
		device := &C.net_device(opaque)
		if device == nil { return network_log_record(level, c'net', c'(unnamed)', fmt, args) }
		return network_log_record(level, network_log_driver(device.dev.parent), &char(&device.name[0]), fmt, args)
	}
}

@[export: 'vinix_linuxkpi_dev_printk_entry']
pub fn dev_printk_entry(level &char, device voidptr, fmt &char, args voidptr) {
	network_device_log(network_log_level(level), device, fmt, args)
}
@[export: 'vinix_linuxkpi_dev_printk_emit_entry']
pub fn dev_printk_emit_entry(level i32, device voidptr, fmt &char, args voidptr) i32 {
	return network_device_log(level, device, fmt, args)
}
@[export: 'vinix_linuxkpi_netdev_printk_entry']
pub fn netdev_printk_entry(level &char, device voidptr, fmt &char, args voidptr) {
	network_interface_log(network_log_level(level), device, fmt, args)
}

@[export: 'vinix_linuxkpi_dev_emerg_entry']
pub fn dev_emerg_entry(device voidptr, fmt &char, args voidptr) {
	network_device_log(0, device, fmt, args)
}

@[export: 'vinix_linuxkpi_netdev_emerg_entry']
pub fn netdev_emerg_entry(device voidptr, fmt &char, args voidptr) {
	network_interface_log(0, device, fmt, args)
}

@[export: 'vinix_linuxkpi_dev_alert_entry']
pub fn dev_alert_entry(device voidptr, fmt &char, args voidptr) {
	network_device_log(1, device, fmt, args)
}

@[export: 'vinix_linuxkpi_netdev_alert_entry']
pub fn netdev_alert_entry(device voidptr, fmt &char, args voidptr) {
	network_interface_log(1, device, fmt, args)
}

@[export: 'vinix_linuxkpi_dev_crit_entry']
pub fn dev_crit_entry(device voidptr, fmt &char, args voidptr) {
	network_device_log(2, device, fmt, args)
}

@[export: 'vinix_linuxkpi_netdev_crit_entry']
pub fn netdev_crit_entry(device voidptr, fmt &char, args voidptr) {
	network_interface_log(2, device, fmt, args)
}

@[export: 'vinix_linuxkpi_dev_err_entry']
pub fn dev_err_entry(device voidptr, fmt &char, args voidptr) {
	network_device_log(3, device, fmt, args)
}

@[export: 'vinix_linuxkpi_netdev_err_entry']
pub fn netdev_err_entry(device voidptr, fmt &char, args voidptr) {
	network_interface_log(3, device, fmt, args)
}

@[export: 'vinix_linuxkpi_dev_warn_entry']
pub fn dev_warn_entry(device voidptr, fmt &char, args voidptr) {
	network_device_log(4, device, fmt, args)
}

@[export: 'vinix_linuxkpi_netdev_warn_entry']
pub fn netdev_warn_entry(device voidptr, fmt &char, args voidptr) {
	network_interface_log(4, device, fmt, args)
}

@[export: 'vinix_linuxkpi_dev_notice_entry']
pub fn dev_notice_entry(device voidptr, fmt &char, args voidptr) {
	network_device_log(5, device, fmt, args)
}

@[export: 'vinix_linuxkpi_netdev_notice_entry']
pub fn netdev_notice_entry(device voidptr, fmt &char, args voidptr) {
	network_interface_log(5, device, fmt, args)
}

@[export: 'vinix_linuxkpi_dev_info_entry']
pub fn dev_info_entry(device voidptr, fmt &char, args voidptr) {
	network_device_log(6, device, fmt, args)
}

@[export: 'vinix_linuxkpi_netdev_info_entry']
pub fn netdev_info_entry(device voidptr, fmt &char, args voidptr) {
	network_interface_log(6, device, fmt, args)
}
