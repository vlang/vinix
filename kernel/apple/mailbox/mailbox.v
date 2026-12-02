@[has_globals]
module mailbox

// Apple ASC Mailbox
// 128-bit mailbox items: 64-bit data + 64-bit endpoint/flags
// MMIO-based send/receive for communication with coprocessors (GPU, DCP, etc.)

import aarch64.kio
import aarch64.aic
import aarch64.cpu
import aarch64.timer
import klock
import memory

// ASC mailbox v4 register offsets. The mailbox DT resource starts at the
// mailbox window (the combined ASC window used by m1n1 places this at
// ASC + 0x8000). A2I is the AP -> coprocessor inbox and I2A is the
// coprocessor -> AP outbox.
const mbox_a2i_ctrl = u32(0x110)
const mbox_i2a_ctrl = u32(0x114)
const mbox_a2i_send0 = u32(0x800)
const mbox_a2i_send1 = u32(0x808)
const mbox_i2a_recv0 = u32(0x830)
const mbox_i2a_recv1 = u32(0x838)

// Status bits
const mbox_empty = u32(1 << 17)
const mbox_full = u32(1 << 16)
const send_timeout_us = u64(500_000)
const send_poll_us = u64(100)

pub struct MboxMsg {
pub mut:
	data0 u64 // Lower 64 bits of message data
	data1 u64 // Second 64-bit word; endpoint is in its low byte
}

pub struct Mailbox {
pub mut:
	base u64
	lock klock.Lock
mut:
	send_irq_claimed bool
}

// The mailbox calls active with the FIFO lock held before each attempt.
// It must only inspect state. If supplied, the caller's lock is also held and
// an IRQ wait drops and reacquires it before the next attempt.
pub struct SendWait {
pub:
	irq     u32
	lock    &klock.Lock = unsafe { nil }
	context voidptr
	active  fn (voidptr) bool = unsafe { nil }
}

pub enum SendResult {
	sent
	timed_out
	cancelled
}

pub fn new_mailbox(base u64) Mailbox {
	return Mailbox{
		// Map the ASC mailbox aperture as Device memory (registers up to 0xc14).
		base: memory.map_mmio(base, 0x1000)
	}
}

fn (mbox &Mailbox) read_reg(offset u32) u32 {
	return kio.mmin32(unsafe { &u32(mbox.base + offset) })
}

fn (mbox &Mailbox) read_reg64(offset u32) u64 {
	return kio.mmin(unsafe { &u64(mbox.base + offset) })
}

fn (mbox &Mailbox) write_reg64(offset u32, value u64) {
	kio.mmout(unsafe { &u64(mbox.base + offset) }, value)
}

// Snapshot the FIFO status without consuming a firmware reply.
pub fn (mbox &Mailbox) control_status() (u32, u32) {
	return mbox.read_reg(mbox_a2i_ctrl), mbox.read_reg(mbox_i2a_ctrl)
}

fn (mbox &Mailbox) try_send_locked(msg MboxMsg) bool {
	if mbox.read_reg(mbox_a2i_ctrl) & mbox_full != 0 {
		return false
	}
	// The high-word MMIO write publishes the complete item to the IOP.
	cpu.dmb_sy()
	mbox.write_reg64(mbox_a2i_send0, msg.data0)
	mbox.write_reg64(mbox_a2i_send1, msg.data1)
	return true
}

// Send a message to the coprocessor (AP -> IOP)
pub fn (mut mbox Mailbox) send(msg MboxMsg) bool {
	mbox.lock.acquire()
	defer {
		mbox.lock.release()
	}

	// Wait for space in the send FIFO
	for i := 0; i < 1000000; i++ {
		if mbox.try_send_locked(msg) {
			return true
		}
		cpu.isb()
	}

	C.printf(c'mailbox: Send timeout\n')
	return false
}

// An inactive transport cancels the entire send. A full FIFO allows a retry.
fn (mut mbox Mailbox) try_send(msg MboxMsg, started ?u64, wait SendWait) ?bool {
	mbox.lock.acquire()
	defer { mbox.lock.release() }
	if wait.active != unsafe { nil } && !wait.active(wait.context) { return none }
	if start := started {
		// A retry can run out of time while acquiring the FIFO lock.
		if timer.get_us() - start > send_timeout_us { return false }
	}
	return mbox.try_send_locked(msg)
}

// Use the polled ASC timeout when the caller cannot wait on a send-empty IRQ.
// Each poll holds the mailbox lock only for the FIFO attempt.
pub fn (mut mbox Mailbox) send_timed(msg MboxMsg) bool {
	return mbox.send_timed_irq(msg, 0)
}

fn wait_send_irq(irq u32, interval u64) {
	started := timer.get_us()
	for !aic.deferred_send_irq_pending(irq) {
		elapsed := timer.get_us() - started
		if elapsed >= interval { break }
		remaining := interval - elapsed
		timer.busywait_us(if remaining < 10 { remaining } else { u64(10) })
	}
}

// The caller owns the transmit line while issuing the message.
pub fn (mut mbox Mailbox) send_timed_irq(msg MboxMsg, irq u32) bool {
	return mbox.send_timed_wait(msg, SendWait{irq: irq}) == .sent
}

fn (mut mbox Mailbox) claim_send_irq(irq u32) bool {
	mbox.lock.acquire()
	defer { mbox.lock.release() }
	if mbox.send_irq_claimed || !aic.arm_deferred_send_irq(irq) { return false }
	mbox.send_irq_claimed = true
	return true
}

fn (mut mbox Mailbox) release_send_irq(irq u32) {
	mbox.lock.acquire()
	aic.mask_irq(irq)
	mbox.send_irq_claimed = false
	mbox.lock.release()
}

// An IRQ prompts an early FIFO check, with a bounded poll if delivery is delayed.
// One sender owns the line. Concurrent senders continue to poll the FIFO
// without changing that sender's interrupt mask or pending state.
pub fn (mut mbox Mailbox) send_timed_wait(msg MboxMsg, wait SendWait) SendResult {
	sent := mbox.try_send(msg, none, wait) or { return .cancelled }
	if sent {
		return .sent
	}
	started := timer.get_us()
	irq := wait.irq
	mut guard := unsafe { wait.lock }
	guarded := guard != unsafe { nil }
	interrupts := if guarded { guard.ints } else { cpu.interrupt_state() }
	wait_for_irq := irq != 0 && interrupts && mbox.claim_send_irq(irq)
	defer {
		if wait_for_irq { mbox.release_send_irq(irq) }
	}
	for {
		elapsed := timer.get_us() - started
		if elapsed >= send_timeout_us {
			break
		}
		remaining := send_timeout_us - elapsed
		interval := if remaining < send_poll_us { remaining } else { send_poll_us }
		if wait_for_irq {
			if guarded { guard.release() }
			wait_send_irq(irq, interval)
			if guarded { guard.acquire() }
		} else {
			timer.busywait_us(interval)
		}
		if timer.get_us() - started > send_timeout_us { break }
		retried := mbox.try_send(msg, started, wait) or { return .cancelled }
		if retried {
			return .sent
		}
		if wait_for_irq && aic.deferred_send_irq_pending(irq)
			&& timer.get_us() - started < send_timeout_us {
			aic.arm_deferred_send_irq(irq)
		}
	}
	C.printf(c'mailbox: Send timeout\n')
	return .timed_out
}

// Receive a message from the coprocessor (IOP -> AP)
pub fn (mut mbox Mailbox) recv() ?MboxMsg {
	mbox.lock.acquire()
	defer {
		mbox.lock.release()
	}

	status := mbox.read_reg(mbox_i2a_ctrl)
	if status & mbox_empty != 0 {
		return none
	}

	data := mbox.read_reg64(mbox_i2a_recv0)
	flags := mbox.read_reg64(mbox_i2a_recv1)
	// The message may advertise data the IOP just wrote to shared memory.
	// Prevent later consumers from observing that memory before the FIFO read.
	cpu.dmb_sy()

	return MboxMsg{
		data0: data
		data1: flags
	}
}

// Blocking receive with timeout (in iterations)
pub fn (mut mbox Mailbox) recv_blocking(timeout int) ?MboxMsg {
	for i := 0; i < timeout; i++ {
		msg := mbox.recv() or {
			cpu.wfe()
			continue
		}
		return msg
	}
	return none
}

// Extract endpoint from the low byte of the mailbox's second word.
pub fn msg_endpoint(msg &MboxMsg) u8 {
	return u8(msg.data1 & 0xff)
}
