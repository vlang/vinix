// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Apple's System Management Controller: the battery, the charger, the
// temperatures and the fans of an Apple Silicon machine.
//
// One thread talks to the SMC. Ten times a second it takes what the firmware
// has sent unasked, and once a second it reads: the charge percentage and
// the telemetry the two device nodes are made of (/dev/battery,
// /dev/battery-power; docs/m1-battery.md), and then the keys of class.v --
// the battery and the charger for /sys/class/power_supply, the temperatures
// and fans for /sys/class/thermal and /sys/class/hwmon. Everybody else reads
// what that thread last published. The worker also handles lid polling,
// charge limit and GPIO writes, and the platform's final power-off request.
//
// The mailbox words, the keys and what they mean are in core/, which has no
// kernel in it and is tested on the build machine (tests/apple_smc/core).
// In a kernel built with -d applesmc_selftest a simulated SMC answers in
// place of the mailbox, on any machine, and a real one is never touched.
@[has_globals]
module smc

import aarch64.cpu
import apple.smc.core as smccore
import apple.mailbox
import devicetree
import errno
import event
import event.eventstruct
import file
import fs
import katomic
import klock
import memory
import resource
import sched
import stat
import time

#include "apple_smc.h"

fn C.vinix_smc_counter() u64

struct Snapshot {
mut:
	bytes  [128]u8
	length int
	// How much of it this open has been given.
	taken int
}

// One Resource is shared by all opens. Each Handle gets its own small text
// snapshot, retained across short reads and freed on the last close (including
// dup/fork). A status bar should reopen the device for each new sample.
//
// The place in the snapshot is kept here, with the snapshot: the kernel hands
// a character device no file offset (every read arrives with 0), so going by
// the offset gave the same text again for ever and never the end of it.
struct Battery {
mut:
	stat      stat.Stat
	refcount  int
	l         klock.Lock
	event     eventstruct.Event
	status    int
	can_mmap  bool
	mbox      mailbox.Mailbox
	state     voidptr // Protocol state: exclusively owned by service() after probe.
	sample    int = -7
	sampled_at u64
	frequency u64
	snapshots map[u64]Snapshot
	power_only bool
	power_flags u32
	voltage_mv int
	current_ma int
	power_mw int
}

__global (
	battery_device = &Battery(unsafe { nil })
	battery_power_device = &Battery(unsafe { nil })
)

fn send(context voidptr, word u64, endpoint u8) i32 {
	mut dev := unsafe { &Battery(context) }
	if dev.mbox.send(mailbox.MboxMsg{data0: word, data1: u64(endpoint)}) {
		return 1
	}
	return 0
}

fn recv(context voidptr, word &u64, endpoint &u8) i32 {
	mut dev := unsafe { &Battery(context) }
	msg := dev.mbox.recv() or { return 0 }
	unsafe {
		*word = msg.data0
		*endpoint = mailbox.msg_endpoint(&msg)
	}
	return 1
}

fn clock(_ voidptr) u64 {
	return C.vinix_smc_counter()
}

fn relax(_ voidptr) {
	// WFE could sleep indefinitely: the ASC mailbox has no interrupt handler
	// installed here. The protocol core supplies real deadlines and loop caps.
	cpu.isb()
}

fn enabled(node &devicetree.DTNode) bool {
	devicetree.get_property(node, 'status') or { return true }
	values := devicetree.get_string_list(node, 'status') or { return false }
	return values.len == 1 && (values[0] == 'okay' || values[0] == 'ok')
}

// Where the SMC is: its mailbox, and the SRAM its buffers and shared memory are in.
struct Place {
	mailbox   u64
	sram      u64
	sram_size u64
}

// From the tree m1n1 writes for Linux, whose addresses and names are the M1's.
fn linux_place() ?Place {
	node := devicetree.find_compatible('apple,t8103-smc') or {
		println('apple-smc: no compatible M1 SMC; battery not registered')
		return none
	}
	if !enabled(node) {
		println('apple-smc: SMC node disabled in the device tree')
		return none
	}
	sram := devicetree.get_named_reg(node, 'sram') or {
		println('apple-smc: missing translated SRAM resource')
		return none
	}
	channels := devicetree.get_u32_array(node, 'mboxes') or {
		println('apple-smc: SMC node has no mboxes property')
		return none
	}
	defer { unsafe { channels.free() } }
	if channels.len != 1 {
		println('apple-smc: expected one zero-argument mailbox')
		return none
	}
	provider := devicetree.find_phandle(channels[0]) or {
		println('apple-smc: mailbox phandle resolves to no node')
		return none
	}
	if !enabled(provider) {
		println('apple-smc: mailbox provider disabled in the device tree')
		return none
	}
	cells := devicetree.get_u32(provider, '#mbox-cells') or {
		println('apple-smc: mailbox provider has no #mbox-cells')
		return none
	}
	compatible := devicetree.get_string_list(provider, 'compatible') or {
		println('apple-smc: mailbox provider has no compatible property')
		return none
	}
	defer { unsafe { compatible.free() } }
	if cells != 0 || 'apple,asc-mailbox-v4' !in compatible {
		println('apple-smc: unsupported mailbox provider')
		return none
	}
	regs := devicetree.get_translated_reg_ranges(provider) or {
		println('apple-smc: mailbox registers do not translate to an address')
		return none
	}
	defer { unsafe { regs.free() } }
	if regs.len != 1 || regs[0].base == 0 || regs[0].size < 0x1000
		|| regs[0].base > ~u64(0) - 0xfff {
		println('apple-smc: invalid mailbox register range')
		return none
	}

	return Place{
		mailbox:   regs[0].base
		sram:      sram.base
		sram_size: sram.size
	}
}

// The mailbox of an ASC of the kind the SMC is, from its first register.
const asc_mailbox = u64(0x8000)

// From iBoot's own tree, as on the M5. The protocol is the M1's, so this is all
// there is to it: Linux drives both with one driver (drivers/mfd/macsmc.c). The
// firmware runs already. Its SRAM is in the nub, as an address of the CPU's.
fn adt_place() ?Place {
	chip := devicetree.adt_chip_id()
	if chip != 0x6050 && chip != 0x8142 {
		C.kprintf(c'apple-smc: no known SMC in SoC 0x%llx; battery not registered\n', u64(chip))
		return none
	}
	node := devicetree.find_node('/arm-io/smc') or {
		println('apple-smc: no SMC in the Apple device tree')
		return none
	}
	role := devicetree.get_string_prop(node, 'role') or { '' }
	kinds := devicetree.get_string_list(node, 'compatible') or {
		println('apple-smc: SMC node has no compatible property')
		return none
	}
	defer { unsafe { kinds.free() } }
	if role != 'SMC' || 'iop,ascwrap-v6' !in kinds {
		println('apple-smc: unsupported SMC node')
		return none
	}
	regs := devicetree.get_translated_reg_ranges(node) or {
		println('apple-smc: SMC registers do not translate to an address')
		return none
	}
	defer { unsafe { regs.free() } }
	if regs.len == 0 || regs[0].base == 0 || regs[0].size < asc_mailbox + 0x1000
		|| regs[0].base > ~u64(0) - regs[0].size {
		println('apple-smc: invalid SMC register range')
		return none
	}
	for nub in node.children {
		base := devicetree.get_le_u64(nub, 'region-base') or { continue }
		size := devicetree.get_le_u64(nub, 'region-size') or { continue }
		if base == 0 || size < u64(shmem_bytes) || size > 0x1000000 || base > ~u64(0) - size {
			continue
		}
		return Place{
			mailbox:   regs[0].base + asc_mailbox
			sram:      base
			sram_size: size
		}
	}
	println('apple-smc: SMC node gives no SRAM')
	return none
}

// Called only after DT parsing, scheduler/timer initialization and /dev mount.
// Never guess register addresses on a missing or incompatible device tree.
// Every path out of here says why. A machine that reaches the desktop and
// shows `--%` has nothing else to go on: the battery is simply absent, and
// which of the eight steps below declined to register it is not otherwise
// recoverable without a serial port this machine does not have.
pub fn initialise() {
	if battery_device != unsafe { nil } {
		return
	}
	$if applesmc_selftest ? {
		// The SMC of this kernel is its own; see the top of this file.
		selftest_initialise()
		return
	}
	if !devicetree.is_available() {
		println('apple-smc: no device tree; battery not registered')
		return
	}
	place := if devicetree.is_apple_adt() {
		adt_place() or { return }
	} else {
		linux_place() or { return }
	}
	mut dev := &Battery{
		mbox: mailbox.new_mailbox(place.mailbox)
		state: memory.malloc(u64(smccore.vinix_smc_state_size()))
		snapshots: map[u64]Snapshot{}
	}
	start(mut dev, send, recv, place.sram, place.sram_size, false)
}

// Start the client on a transport and publish what its SMC has. `dev` is
// freed here when the SMC does not answer.
fn start(mut dev Battery, to_smc smccore.Vinix_smc_send_fn, from_smc smccore.Vinix_smc_recv_fn, sram_base u64, sram_size u64, simulated bool) {
	result := smccore.vinix_smc_boot(dev.state, voidptr(dev), to_smc, from_smc, clock, relax,
		cpu.read_cntfrq_el0(), sram_base, sram_size)
	if result < 0 {
		C.kprintf(c'apple-smc: probe failed: %s\n', smccore.vinix_smc_error(result))
		// No DMA allocations were made and no firmware buffer points at dev.
		unsafe {
			free(dev.state)
			free(dev)
		}
		return
	}

	initial := smccore.vinix_smc_refresh(dev.state)
	dev.sample = initial
	dev.sampled_at = smccore.vinix_smc_sample_time(dev.state)
	dev.frequency = cpu.read_cntfrq_el0()
	battery_device = dev
	// The keys behind the power supply and thermal classes, before anything
	// can ask for them and before the thread that reads them exists.
	class_probe(mut dev, simulated, initial)
	if initial == -4 { // VINIX_SMC_NO_KEY: no supported battery on this machine.
		println('apple-smc: BUIC/BRSC unavailable; battery not registered')
		class_register(false)
		spawn service()
		return
	}

	dev.stat.size = 0
	dev.stat.blksize = 4
	dev.stat.rdev = resource.create_dev_id()
	dev.stat.mode = 0o444 | stat.ifchr
	dev.status = file.pollin
	fs.devtmpfs_add_device(dev, 'battery')
	mut power := &Battery{
		power_only: true
		frequency: dev.frequency
	}
	power.stat.blksize = 128
	power.stat.rdev = resource.create_dev_id()
	power.stat.mode = 0o444 | stat.ifchr
	power.status = file.pollin
	battery_power_device = power
	fs.devtmpfs_add_device(power, 'battery-power')
	class_register(true)
	// Publish all Resource fields before starting the polling worker.
	// System endpoint traffic must be serviced even without userspace readers.
	spawn service()
	if initial >= 0 {
		C.kprintf(c'apple-smc: /dev/battery: %d%%\n', initial)
	} else {
		C.kprintf(c'apple-smc: /dev/battery: %s\n', smccore.vinix_smc_error(initial))
	}
}

fn service() {
	mut dev := battery_device
	mut c := smc_class
	// Reuse the timer rather than allocating one ten times per second.
	// event.await consumes a pending timer event before sleep.
	mut timer := time.new_timer(time.TimeSpec{tv_nsec: 100_000_000})
	for {
		event.await_one(mut timer.event, true) or {}
		timer.disarm()
		if katomic.cas(mut &c.power_off_state, power_off_requested, power_off_started) {
			c.issue_power_off(dev.state)
			katomic.store(mut &c.power_off_state, power_off_done)
			break
		}
		c.poll_lid(dev.state)
		if smccore.vinix_smc_failure(dev.state) < 0 {
			C.kprintf(c'apple-smc: battery service stopped: %s\n', smccore.vinix_smc_error(smccore.vinix_smc_failure(dev.state)))
			break
		}
		// Park telemetry and requests, with lid polling still available.
		if c.stay_parked() {
			timer.when = time.TimeSpec{tv_nsec: 100_000_000}
			timer.arm()
			continue
		}
		// No Resource spinlock during firmware waits: Vinix spinlocks mask
		// interrupts. This worker alone owns the mutable protocol state.
		if katomic.load(&c.parked) != 0 {
			smccore.invalidate_telemetry(dev.state)
		}
		mut result := smccore.vinix_smc_poll(dev.state, 64)
		capacity := if result >= 0 { smccore.vinix_smc_refresh(dev.state) } else { result }
		sampled_at := smccore.vinix_smc_sample_time(dev.state)
		dev.l.acquire()
		dev.sample = capacity
		dev.sampled_at = sampled_at
		dev.l.release()
		mut flags := u32(0)
		mut voltage := i32(0)
		mut current := i32(0)
		if battery_power_device != unsafe { nil } && result >= 0 {
			mut watts := i32(0)
			power_result := smccore.vinix_smc_refresh_power(dev.state, &flags, &voltage, &current, &watts)
			power_at := smccore.vinix_smc_power_time(dev.state)
			mut power := battery_power_device
			power.l.acquire()
			power.sample = power_result
			power.sampled_at = power_at
			power.power_flags = flags
			power.voltage_mv = voltage
			power.current_ma = current
			power.power_mw = watts
			power.l.release()
			if power_result < 0 {
				flags = 0
			}
		}
		if result >= 0 {
			result = c.round(dev.state, capacity, flags, voltage, current)
		}
		if result < 0 {
			C.kprintf(c'apple-smc: battery service stopped: %s\n', smccore.vinix_smc_error(result))
			break
		}
		timer.when = time.TimeSpec{tv_nsec: 100_000_000}
		timer.arm()
	}
	c.gone()
	unsafe { free(timer) }
	sched.dequeue_and_die()
}

fn (mut this Battery) read(handle voidptr, buf voidptr, _loc u64, count u64) ?i64 {
	if count == 0 {
		return 0
	}
	if handle == unsafe { nil } {
		errno.set(errno.einval)
		return none
	}
	this.l.acquire()
	defer { this.l.release() }
	key := u64(handle)
	mut sample := this.snapshots[key] or {
		percent := this.sample
		if percent < 0 {
			errno.set(u64(if percent == -4 { errno.enodev } else { errno.eio }))
			return none
		}
		if C.vinix_smc_counter() - this.sampled_at >= 2 * this.frequency {
			errno.set(errno.eio)
			return none
		}
		mut value := Snapshot{}
		value.length = if this.power_only {
			smccore.vinix_smc_format_power(this.power_flags, i32(this.voltage_mv), i32(this.current_ma), i32(this.power_mw), &value.bytes[0])
		} else {
			smccore.vinix_smc_format_capacity(i32(percent), &value.bytes[0])
		}
		if value.length < 0 {
			errno.set(errno.eio)
			return none
		}
		this.snapshots[key] = value
		value
	}
	if sample.taken >= sample.length {
		return 0
	}
	remaining := u64(sample.length - sample.taken)
	n := if count < remaining { count } else { remaining }
	unsafe { C.memcpy(buf, voidptr(&sample.bytes[sample.taken]), n) }
	sample.taken += int(n)
	this.snapshots[key] = sample
	return i64(n)
}

fn (mut this Battery) write(_handle voidptr, _buf voidptr, _loc u64, _count u64) ?i64 {
	errno.set(errno.eperm)
	return none
}

fn (mut this Battery) ioctl(_handle voidptr, _request u64, _argp voidptr) ?int {
	errno.set(errno.enotty)
	return none
}

fn (mut this Battery) mmap(_handle voidptr, _page u64, _flags int) voidptr {
	return unsafe { nil }
}

fn (mut this Battery) grow(_handle voidptr, _size u64) ? {
	errno.set(errno.eperm)
	return none
}

fn (mut this Battery) unref(handle voidptr) ? {
	this.l.acquire()
	this.snapshots.delete(u64(handle))
	this.l.release()
	katomic.dec(mut &this.refcount)
}

fn (mut this Battery) link(_handle voidptr) ? {
	katomic.inc(mut &this.stat.nlink)
}

fn (mut this Battery) unlink(_handle voidptr) ? {
	katomic.dec(mut &this.stat.nlink)
}
