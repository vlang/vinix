// SPDX-License-Identifier: GPL-2.0-or-later
@[has_globals]
module xhci

import klock
import socket.inet

const ecm_frame_bytes = u32(1514)
const ecm_rx_bytes = u32(2048)
const ecm_tx_slots = u32(2)

struct EcmEndpoint {
mut:
	dci      u32
	packet   u32
	interval u8
	ring     Ring
	phys     u64
	virt     u64
	last     u64
}

struct EcmConfig {
mut:
	control_iface u8
	data_iface    u8
	data_alt      u8
	mac_string    u8
	notify        EcmEndpoint
	rx            EcmEndpoint
	tx            EcmEndpoint
}

struct EcmDevice {
mut:
	slot       u32
	port       u32
	mac        [6]u8
	notify     EcmEndpoint
	rx         EcmEndpoint
	tx         EcmEndpoint
	ready      bool
	carrier    bool
	tx_head    u32
	tx_pending u32
	tx_length  [2]u32
}

__global (
	ecm      EcmDevice
	// The event consumer drops this lock before calling into the IP stack.
	// The stack may synchronously call send while processing RX or carrier.
	ecm_lock klock.Lock
)

fn ecm_endpoint(dev &Device, offset u64) EcmEndpoint {
	address := buf_u8(dev, offset + 2)
	if address & 0x0f == 0 || address & 0x70 != 0 {
		return EcmEndpoint{}
	}
	return EcmEndpoint{
		dci:      u32(address & 0x0f) * 2 + u32(address >> 7)
		packet:   u32(buf_u16(dev, offset + 4) & 0x7ff)
		interval: buf_u8(dev, offset + 6)
	}
}

fn ecm_config(dev &Device, total u64) ?EcmConfig {
	mut config := EcmConfig{}
	mut in_control := false
	mut union_found := false
	for offset := u64(9); offset + 2 <= total; {
		length := u64(buf_u8(dev, offset))
		if length < 2 || offset + length > total { return none }
		kind := buf_u8(dev, offset + 1)
		if kind == 4 && length >= 9 {
			if in_control { break }
			in_control = buf_u8(dev, offset + 3) == 0 && buf_u8(dev, offset + 5) == 2
				&& buf_u8(dev, offset + 6) == 6 && buf_u8(dev, offset + 7) == 0
			config.control_iface = buf_u8(dev, offset + 2)
		} else if in_control && kind == 0x24 && length >= 3 {
			subtype := buf_u8(dev, offset + 2)
			if subtype == 6 && length == 5 && buf_u8(dev, offset + 3) == config.control_iface {
				config.data_iface = buf_u8(dev, offset + 4)
				union_found = config.data_iface != config.control_iface
			} else if subtype == 0x0f && length >= 13 && buf_u16(dev, offset + 8) >= ecm_frame_bytes {
				config.mac_string = buf_u8(dev, offset + 3)
			}
		} else if in_control && kind == 5 && length >= 7 && buf_u8(dev, offset + 3) & 3 == 3 {
			endpoint := ecm_endpoint(dev, offset)
			if endpoint.dci & 1 == 1 && endpoint.packet >= 8 && endpoint.packet <= 1024
				&& endpoint.interval != 0 && (dev.speed < 3 || endpoint.interval <= 16) {
				config.notify = endpoint
			}
		}
		offset += length
	}
	if !union_found || config.mac_string == 0 || config.notify.dci == 0 { return none }

	// The union identifies the data interface. Its operating alternate
	// setting must contain both bulk endpoints at the same time.
	mut in_data := false
	for offset := u64(9); offset + 2 <= total; {
		length := u64(buf_u8(dev, offset))
		if length < 2 || offset + length > total { return none }
		kind := buf_u8(dev, offset + 1)
		if kind == 4 && length >= 9 {
			in_data = buf_u8(dev, offset + 2) == config.data_iface
				&& buf_u8(dev, offset + 5) == 0x0a && buf_u8(dev, offset + 6) == 0
				&& buf_u8(dev, offset + 7) == 0
			config.data_alt = buf_u8(dev, offset + 3)
			config.rx = EcmEndpoint{}
			config.tx = EcmEndpoint{}
		} else if in_data && kind == 5 && length >= 7 && buf_u8(dev, offset + 3) & 3 == 2 {
			endpoint := ecm_endpoint(dev, offset)
			if endpoint.dci != 0 && endpoint.dci != config.notify.dci
				&& endpoint.packet in [u32(8), 16, 32, 64, 512, 1024]! {
				if endpoint.dci & 1 == 1 { config.rx = endpoint } else { config.tx = endpoint }
			}
			if config.rx.dci != 0 && config.tx.dci != 0 { return config }
		}
		offset += length
	}
	return none
}

fn ecm_hex(ch u8) ?u8 {
	if ch >= `0` && ch <= `9` { return ch - `0` }
	lower := ch | 0x20
	if lower >= `a` && lower <= `f` { return lower - `a` + 10 }
	return none
}

fn ecm_read_mac(mut dev Device, index u8) ?[6]u8 {
	if !control(mut dev, 0x80, 6, 0x0300, 0, 4) || buf_u8(&dev, 0) < 4
		|| buf_u8(&dev, 1) != 3 {
		return none
	}
	lang := buf_u16(&dev, 2)
	unsafe { C.memset(voidptr(dev.buf_virt), 0, 26) }
	if !control(mut dev, 0x80, 6, 0x0300 | u16(index), lang, 26)
		|| buf_u8(&dev, 0) != 26 || buf_u8(&dev, 1) != 3 {
		return none
	}
	mut mac := [6]u8{}
	mut nonzero := u8(0)
	for i in 0 .. mac.len {
		address := u64(2 + i * 4)
		if buf_u8(&dev, address + 1) != 0 || buf_u8(&dev, address + 3) != 0 { return none }
		high := ecm_hex(buf_u8(&dev, address))?
		low := ecm_hex(buf_u8(&dev, address + 2))?
		mac[i] = high << 4 | low
		nonzero |= mac[i]
	}
	if nonzero == 0 || mac[0] & 1 != 0 { return none }
	return mac
}

fn (mut endpoint EcmEndpoint) configure(dev &Device, kind u32, payload u32) {
	endpoint.ring = new_ring()
	endpoint.phys, endpoint.virt = alloc_page()
	ep := ctx(dev.input_virt, u64(endpoint.dci) + 1)
	if kind == 7 {
		mem_wr(ep, endpoint_interval(dev.speed, endpoint.interval) << 16)
	}
	mem_wr(ep + 4, (3 << 1) | (kind << 3) | (endpoint.packet << 16))
	mem_wr64(ep + 8, endpoint.ring.phys | 1)
	mem_wr(ep + 16, payload | (if kind == 7 { endpoint.packet << 16 } else { u32(0) }))
}

// The xHCI rings are programmed before SET_INTERFACE activates the data
// alternate. The USB device sees individual Ethernet frames over bulk pipes.
fn ecm_probe(mut dev Device, total u64) bool {
	if ecm.slot != 0 { return false }
	mut config := ecm_config(&dev, total) or { return false }
	value := buf_u8(&dev, 5)
	if !ecm_configure(mut dev, mut config, value) {
		C.kprintf(c'usb-ecm: setup failed on port %u\n', dev.port)
	}
	return true
}

fn ecm_configure(mut dev Device, mut config EcmConfig, value u8) bool {
	mac := ecm_read_mac(mut dev, config.mac_string) or { return false }
	if !control(mut dev, 0, 9, u16(value), 0, 0) { return false }
	clear_input(dev)
	config.notify.configure(&dev, 7, config.notify.packet)
	config.rx.configure(&dev, 6, ecm_rx_bytes)
	config.tx.configure(&dev, 2, ecm_frame_bytes)
	add := u32(1) | u32(1) << config.notify.dci | u32(1) << config.rx.dci | u32(1) << config.tx.dci
	mut last := config.notify.dci
	if config.rx.dci > last { last = config.rx.dci }
	if config.tx.dci > last { last = config.tx.dci }
	mem_wr(dev.input_virt + 4, add)
	write_slot(dev, last)
	command(u32(dev.input_phys), u32(dev.input_phys >> 32), 0,
		(trb_configure_endpoint << 10) | (dev.slot << 24)) or { return false }
	if config.data_alt != 0 && !control(mut dev, 1, 11, u16(config.data_alt), u16(config.data_iface), 0) {
		return false
	}
	// Directed, broadcast, and all multicast (IPv6 neighbor discovery).
	if !control(mut dev, 0x21, 0x43, 0x0e, u16(config.control_iface), 0) { return false }
	ecm = EcmDevice{
		slot:   dev.slot
		port:   dev.port
		mac:    mac
		notify: config.notify
		rx:     config.rx
		tx:     config.tx
	}
	return true
}

fn (mut endpoint EcmEndpoint) queue(slot u32, bytes u32) {
	endpoint.last = endpoint.ring.push(u32(endpoint.phys), u32(endpoint.phys >> 32),
		bytes, (trb_normal << 10) | trb_ioc | trb_isp)
	ring_doorbell(slot, endpoint.dci)
}

fn ecm_notify_length() u32 {
	return if ecm.notify.packet < 16 { u32(16) } else { ecm.notify.packet }
}

fn ecm_start() {
	if ecm.slot == 0 || !inet.attach_if_idle(&ecm.mac, inet.driver_usb_ecm) { return }
	ecm_lock.acquire()
	ecm.ready = true
	ecm.rx.queue(ecm.slot, ecm_rx_bytes)
	ecm.notify.queue(ecm.slot, ecm_notify_length())
	ecm_lock.release()
	C.kprintf(c'usb-ecm: Ethernet attached on port %u\n', ecm.port)
}

fn ecm_stop() {
	ecm_lock.acquire()
	ecm = EcmDevice{}
	ecm_lock.release()
	inet.detach_owned(inet.driver_usb_ecm)
}

fn ecm_link_down() {
	ecm_lock.acquire()
	ecm.ready = false
	ecm.carrier = false
	ecm_lock.release()
	inet.set_link(inet.driver_usb_ecm, false)
}

fn ecm_check_port() {
	if ecm.slot != 0 && rd(port_register(ecm.port)) & portsc_connected == 0 {
		ecm_stop()
	}
}

// At most one frame is handed to the controller at a time. If its length
// ends on a packet boundary, a separate zero-length TD terminates the frame.
fn ecm_tx_start() {
	length := ecm.tx_length[ecm.tx_head]
	phys := ecm.tx.phys + u64(ecm.tx_head) * ecm_rx_bytes
	ecm.tx.last = ecm.tx.ring.push(u32(phys), u32(phys >> 32), length, (trb_normal << 10) | trb_ioc)
	if length % ecm.tx.packet == 0 {
		ecm.tx.last = ecm.tx.ring.push(0, 0, 0, (trb_normal << 10) | trb_ioc)
	}
	ring_doorbell(ecm.slot, ecm.tx.dci)
}

@[export: 'vinix_usb_ecm_send']
fn ecm_send(frame voidptr, length u64) i32 {
	if frame == unsafe { nil } || length < 14 || length > ecm_frame_bytes { return -1 }
	ecm_lock.acquire()
	defer { ecm_lock.release() }
	if !ecm.ready || !ecm.carrier || ecm.tx_pending == ecm_tx_slots { return -1 }
	index := (ecm.tx_head + ecm.tx_pending) % ecm_tx_slots
	unsafe { C.memcpy(voidptr(ecm.tx.virt + u64(index) * ecm_rx_bytes), frame, length) }
	ecm.tx_length[index] = u32(length)
	ecm.tx_pending++
	if ecm.tx_pending == 1 { ecm_tx_start() }
	return 0
}

fn ecm_event(ev Event) bool {
	if !ecm.ready || event_slot(ev) != ecm.slot { return false }
	dci := event_endpoint(ev)
	if dci != ecm.rx.dci && dci != ecm.tx.dci && dci != ecm.notify.dci { return false }
	code := event_code(ev)
	if code != cc_success && code != cc_short_packet {
		C.kprintf(c'usb-ecm: endpoint %u stopped with xHCI status %u\n', dci, code)
		ecm_link_down()
		return true
	}
	residual := ev.status & 0xffffff
	if dci == ecm.tx.dci {
		ecm_lock.acquire()
		if ecm.tx_pending > 0 && ev.param == ecm.tx.last {
			ecm.tx_head = (ecm.tx_head + 1) % ecm_tx_slots
			ecm.tx_pending--
			if ecm.tx_pending > 0 { ecm_tx_start() }
		}
		ecm_lock.release()
	} else if dci == ecm.rx.dci && ev.param == ecm.rx.last {
		if residual <= ecm_rx_bytes {
			length := ecm_rx_bytes - residual
			if ecm.carrier && length >= 14 && length <= ecm_frame_bytes {
				inet.receive_owned(inet.driver_usb_ecm, voidptr(ecm.rx.virt), length)
			}
		}
		ecm.rx.queue(ecm.slot, ecm_rx_bytes)
	} else if dci == ecm.notify.dci && ev.param == ecm.notify.last {
		if residual <= ecm_notify_length() - 8 {
			notification := mem_rd(ecm.notify.virt)
			value := notification >> 16
			if notification & 0xffff == 0x00a1 && value <= 1 && mem_rd(ecm.notify.virt + 4) >> 16 == 0 {
				up := value == 1
				if ecm.carrier != up {
					ecm_lock.acquire()
					ecm.carrier = up
					ecm_lock.release()
					inet.set_link(inet.driver_usb_ecm, up)
				}
			}
		}
		ecm.notify.queue(ecm.slot, ecm_notify_length())
	}
	return true
}
