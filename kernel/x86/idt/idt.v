@[has_globals]
module idt

import klock
import katomic
import x86.idt.vectorpool

@[packed]
struct IDTPointer {
	size    u16
	address voidptr
}

@[packed]
struct IDTEntry {
pub mut:
	offset_low u16
	selector   u16
	ist        u8
	flags      u8
	offset_mid u16
	offset_hi  u32
	reserved   u32
}

__global (
	idt_pointer     IDTPointer
	idt_entries     [256]IDTEntry
	idt_vectors     vectorpool.Pool
	// A managed bank uses one permanent dispatcher for its entire lifetime.
	idt_managed_handler voidptr
	idt_lock        klock.Lock
)

pub fn allocate_vector() u8 {
	idt_lock.acquire()
	ret := idt_vectors.allocate_permanent() or {
		idt_lock.release()
		panic('IDT exhausted')
	}
	idt_lock.release()
	return ret
}

// The assembly interrupt thunks address this table by its linker symbol.
@[export: 'interrupt_table']
__global interrupt_table [256]voidptr

pub fn initialise() {
	reload()
}

pub fn reload() {
	idt_pointer = IDTPointer{
		size:    u16((sizeof(IDTEntry) * 256) - 1)
		address: &idt_entries
	}

	asm volatile amd64 {
		lidt ptr
		; ; m (idt_pointer) as ptr
		; memory
	}
}

pub fn set_ist(vector u16, ist u8) {
	idt_entries[vector].ist = ist
}

pub fn register_handler(vector u16, handler voidptr, ist u8, flags u8) {
	address := u64(handler)

	idt_entries[vector] = IDTEntry{
		offset_low: u16(address)
		selector:   kernel_code_seg
		ist:        ist
		flags:      flags
		offset_mid: u16(address >> 16)
		offset_hi:  u32(address >> 32)
		reserved:   0
	}
}

// Publish a permanent dispatcher before the caller can enable an IRQ source.
// Managed vectors keep that dispatcher even after release, so a late interrupt
// never jumps through freed code or an unrelated driver's handler.
pub fn allocate_managed_vector(handler voidptr) ?vectorpool.Lease {
	if handler == unsafe { nil } { return none }
	idt_lock.acquire()
	defer { idt_lock.release() }
	if idt_managed_handler != unsafe { nil } && idt_managed_handler != handler {
		return none
	}
	lease := idt_vectors.allocate_managed() or { return none }
	idt_managed_handler = handler
	idt_entries[lease.vector].ist = 0
	// Use the explicitly sized integer view: assembly reads an aligned 64-bit
	// entry, and the publication must not tear or race an interrupt thunk.
	unsafe {
		// Keep a named scalar pointer: a cast in a mutable call argument can
		// make the pinned V compiler pass a temporary instead of this slot.
		mut entry := &u64(&interrupt_table[lease.vector])
		katomic.store(mut entry, u64(handler))
	}
	return lease
}

// The owner must first disable the hardware source and drain accepted
// callbacks. Releasing this lease does not itself synchronize an interrupt.
// The static dispatcher and its idle per-vector slot must remain valid forever.
pub fn release_managed_vector(lease vectorpool.Lease, handler voidptr) bool {
	idt_lock.acquire()
	defer { idt_lock.release() }
	if handler == unsafe { nil } || handler != idt_managed_handler
		|| interrupt_table[lease.vector] != handler {
		return false
	}
	return idt_vectors.release(lease)
}
