// SPDX-License-Identifier: GPL-2.0-or-later
//
// Windows-style fast startup on a PC.
//
// The image is taken during boot, after the disk drivers are up and before
// anything is mounted or any user program runs. The pages saved are therefore
// the kernel and its drivers alone. On the next start resume_at_boot() enters
// that image; the processor returns from sleep_processor() here, and boot
// goes on to mount the disks and start a fresh userland.
//
// This is a suspend to disk taken at the other end of a session. The machine
// still loses power between taking the image and entering it, so everything
// a suspend-to-disk wake restores is restored here too.
@[has_globals]
module syspower

import acpisync
import devcore
import dma
import hibernate
import katomic
import lib
import proc
import sched
import time
import uacpi
import x86.apic
import x86.cpu
import x86.hpet as hpet_clock
import x86.rtc
import x86.wake

__global (
	syspower_fastboot_failure string
	syspower_fastboot_cycles  u64
)

fn fastboot_requested() bool {
	value := devcore.boot_option('vinix.fastboot=') or { return false }
	return value == '1' || value == 'on' || value == 'yes'
}

fn fastboot_fail(why string) {
	syspower_fastboot_failure = why
	C.kprintf(c'fastboot: %.*s\n', i32(why.len), why.str)
}

fn fastboot_on_boot_cpu(context voidptr) bool {
	me := unsafe { &proc.Thread(context) }
	return katomic.load(&me.running_on) == 0
}

// Called once in kmain_thread, before any disk is mounted. Returns normally
// both when no image was taken and when an image taken earlier was entered.
pub fn fastboot_at_boot() {
	if !fastboot_requested() {
		return
	}
	if hibernate.device_name().len == 0 {
		fastboot_fail('no device was named for the image (vinix.hibernate=)')
		return
	}
	if !hibernate.device_ready() {
		fastboot_fail(hibernate.failure())
		return
	}
	mut me := proc.current_thread()
	affinity := katomic.load(&me.affinity_mask)
	katomic.store(mut &me.affinity_mask, u64(1))
	sched.wake_cpu(0)
	defer {
		katomic.store(mut &me.affinity_mask, affinity)
	}
	if !devcore.sleep_until(fastboot_on_boot_cpu, voidptr(me), 2 * devcore.second, 1) {
		fastboot_fail('could not move to the boot processor')
		return
	}

	hibernate.set_kind(hibernate.kind_kernel_session)
	if !hibernate.prepare() {
		fastboot_fail(hibernate.failure())
		return
	}

	mut why := ''
	mut slept := false
	mut away_seconds := u64(0)
	mut paused := false
	mut suspended := false
	mut parked := false
	if !devcore.pause_pci_hotplug() {
		why = 'a PCI hot-plug operation would not finish'
	} else {
		paused = true
		devcore.freeze_bindings()
		refused := devcore.suspend_all()
		if refused != unsafe { nil } {
			why = 'a device would not stop'
		} else {
			suspended = true
			if !wake.park_secondaries() {
				why = 'a processor would not park'
			} else {
				parked = true
				if !devcore.sleep_until(events_quiet, unsafe { nil }, quiet_timeout_ns, 1) {
					why = 'firmware events would not fall quiet'
				} else if !deep_save_devices() {
					why = 'no memory to keep the PCI configuration in'
				} else {
					ints := cpu.interrupt_toggle(false)
					before_clock := rtc.now() or { u64(0) }
					if !uacpi.events_idle() {
						why = 'firmware events would not fall quiet'
					} else if !apic.io_apic_save() {
						why = 'no memory for the interrupt routes'
					} else {
						before_ns := hpet_clock.nanoseconds()
						hibernate.set_taken_at(before_clock)
						slept = wake.sleep_processor(hibernate.take_snapshot)
						if slept {
							// The image was taken by an earlier boot and the
							// machine has been without power since. Put back
							// what firmware and the devices lost, then let
							// boot continue into a fresh userland.
							acpisync.forbid_waiting()
							apic.io_apic_restore()
							time.pit_resume()
							after_clock := rtc.now() or { u64(0) }
							if before_clock != 0 && after_clock > before_clock {
								away_seconds = after_clock - before_clock
							}
							hpet_clock.resume(before_ns)
							uacpi.take_wake_status()
							acpisync.allow_waiting()
							dma.resume_units()
							hibernate.resumed()
							time.advance_realtime(away_seconds * devcore.second)
							devcore.set_power_lost(true)
							deep_restore_devices()
							uacpi.resume_events()
							syspower_fastboot_cycles++
							C.kprintf(c'fastboot: back from disk after about %llu s\n', away_seconds)
						} else if !hibernate.snapshot_taken() {
							why = hibernate.failure()
						}
					}
					cpu.interrupt_toggle(ints)
				}
			}
		}
	}
	if parked {
		wake.start_secondaries()
	}
	if suspended {
		devcore.resume_all()
		devcore.thaw_bindings()
	}
	if paused {
		devcore.resume_pci_hotplug()
	}
	if slept {
		return
	}
	if why.len == 0 {
		written := hibernate.write_image()
		if written == .nothing {
			why = hibernate.failure()
		}
		if written == .unknown {
			fastboot_fail('the image could not be confirmed on its device')
		}
	}
	hibernate.release()
	if why.len != 0 {
		fastboot_fail(why)
	}
}
