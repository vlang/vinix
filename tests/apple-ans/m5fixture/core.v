// SPDX-License-Identifier: GPL-2.0-or-later
// The SSD controller of an M5 Pro or Max (T6050) as iBoot leaves it, from what
// Linux's driver ("apple,t6050-nvme-ans2", SART version 4) and m1n1's src/nvme.c do to
// it: its firmware running and not yet spoken to, NVMe not set up, SART entries of the
// firmware's own. Anything they do not do to it ends the test.
@[has_globals; translated]
module m5fixture

#include "m5-fixture-v-abi.h"

struct C.ans_partition {
mut:
	start      u64
	blocks     u64
	attributes u64
	number     u32
	guid       [16]u8
	type_guid  [16]u8
}

struct C.ans_namespace {
mut:
	id           u32
	sector       u32
	blocks       u64
	nparts       u32
	gpt_complete u32
	gpt_hybrid   u32
	parts        [128]C.ans_partition
}

struct C.ans_queue {
mut:
	head  u32
	phase u32
}

type Read32 = fn (voidptr, u64) u32

type Read64 = fn (voidptr, u64) u64

type Write32 = fn (voidptr, u64, u32)

type Write64 = fn (voidptr, u64, u64)

type Now = fn (voidptr) u64

type Delay = fn (voidptr, u32)

type Sync = fn (voidptr, voidptr, usize, i32)

struct C.ans_ops {
mut:
	read32  Read32
	write32 Write32
	read64  Read64
	write64 Write64
	now     Now
	delay   Delay
	sync    Sync
}

struct C.ans {
mut:
	ops               C.ans_ops
	cookie            voidptr
	nvme              u64
	asc               u64
	mailbox           u64
	sart              u64
	reset             u64
	dma               &u8
	physical          u64
	queues            [2]C.ans_queue
	ns                [8]C.ans_namespace
	nns               u32
	max_transfer      u32
	shared_used       u32
	stage             u32
	last_status       u16
	sart_owned        u16
	shared_addr       [9]u64
	shared_request    [9]u64
	endpoints         [8]u32
	hello             u32
	mapped            u32
	ap_requested      u32
	iop_power         u32
	ap_power          u32
	error             i32
	dead              i32
	started           i32
	live              i32
	stopping          u32
	stopped           u32
	ioq_active        u32
	policy_set        u32
	write_enabled     u32
	write_fault       u32
	write_ns          u32
	write_part        u32
	root_selected     u32
	root_ns           u32
	root_part         u32
	write_start       u64
	write_blocks      u64
	writes_completed  u64
	flushes_completed u64
	dirty_namespaces  u16
	sart_pa           [16]u64
	sart_bytes        [16]u32
}

struct C.ans_policy {
mut:
	flags      u32
	write_guid [16]u8
	root_guid  [16]u8
}

fn C.assert(bool)
fn C.calloc(usize, usize) voidptr
fn C.malloc(usize) voidptr
fn C.aligned_alloc(usize, usize) voidptr
fn C.alloca(usize) voidptr
fn C.free(voidptr)
fn C.memset(voidptr, i32, usize) voidptr
fn C.memcpy(voidptr, voidptr, usize) voidptr
fn C.memcmp(voidptr, voidptr, usize) i32
fn C.printf(&char, ...) i32
fn C.a_le16(&u8) u16
fn C.a_le32(&u8) u32
fn C.a_le64(&u8) u64
fn C.a_put16(&u8, u16)
fn C.a_put32(&u8, u32)
fn C.a_put64(&u8, u64)
fn C.a_crc32(&u8, usize) u32
fn C.a_set_nvmmu(u64)
fn C.a_start(&C.ans) i32
fn C.a_pump(&C.ans) i32
fn C.a_read_bytes(&C.ans, u32, voidptr, u64, usize) i32
fn C.a_write_partition(&C.ans, u32, u32, voidptr, u64, usize) i32
fn C.a_flush_all(&C.ans) i32
fn C.a_shutdown(&C.ans) i32
fn C.a_guid_parse(&char, usize, &u8) i32
fn C.a_apply_policy(&C.ans, &C.ans_policy) i32
fn C.m5_fixture_read32(voidptr, u64) u32
fn C.m5_fixture_write32(voidptr, u64, u32)
fn C.m5_fixture_read64(voidptr, u64) u64
fn C.m5_fixture_write64(voidptr, u64, u64)
fn C.m5_fixture_now(voidptr) u64
fn C.m5_fixture_delay(voidptr, u32)
fn C.m5_fixture_sync(voidptr, voidptr, usize, i32)

const nvme = u64(0x45dcc0000)
const nvme_bytes = u32(0x10000)
const nvmmu = u64(0x41dcc0000)
const nvmmu_bytes = u32(0x60010)
const asc = u64(0x419600000)
const mailbox = u64(0x419608000)
const sart = u64(0x41dc50000)
// Memory of an M5 begins at 1 TiB.
const memory_base = u64(0x10800000000)

const dma_bytes = u32(0x460000)
const asq = u32(0)
const acq = u32(0x4000)
const atcb = u32(0x8000)
const iosq = u32(0xc000)
const iocq = u32(0x10000)
const itcb = u32(0x14000)
const prpl = u32(0x18000)
const bounce = u32(0x20000)
const buffers = u32(0x60000)
const depth = u32(63) | (u32(63) << 16)

const sector = u32(4096)
const blocks = u32(1024)
const namespaces = u32(3)

// What the controller was told, in the order it must be.
const told_write = u32(1)
const told_flush = u32(2)
const told_shutdown = u32(3)
const told_disable = u32(4)

// The codes of the core's errors.
const ans_config = i32(1)
const ans_handoff = i32(2)
const ans_timeout = i32(3)
const ans_firmware = i32(5)
const ans_sart = i32(6)
const ans_capability = i32(8)
const ans_read_only = i32(12)

struct Message {
mut:
	data u64
	ep   u32
	due  u64
}

struct Machine {
mut:
	a            C.ans
	regs         [16384]u32
	mmu          [98308]u32
	flags        [16]u32
	addresses    [16]u32
	sizes        [16]u32
	cpu          u32
	messages     [256]Message
	head         u32
	tail         u32
	word         u64
	clock        u64
	disk         &u8
	cq_head      [2]u32
	cq_phase     [2]u32
	created_sq   u32
	half         u32 // the register whose upper word is awaited
	commands     u32
	writes       u32
	media        u32
	flushes      u32
	started      u32 // system endpoints, a bit each
	iop_on       u32
	ap_on        u32
	granted      u32 // buffers given to the firmware
	acknowledged u32
	told         [4096]u32
	ntold        u32
	slow         u64 // how long the firmware takes to answer, in microseconds
	stuck_depth  i32
	fail_write   i32
	enabled_at   u32
}

__global groups = u32(0)

fn message(kind u64) u64 {
	return kind << 52
}

fn tell(m &Machine, what u32) {
	unsafe {
		C.assert(m.ntold < 4096)
		m.told[m.ntold] = what
		m.ntold++
	}
}

fn post(m &Machine, ep u32, data u64, after u64) {
	unsafe {
		C.assert(m.tail - m.head < 256)
		m.messages[m.tail % 256] = Message{
			data: data
			ep:   ep
			due:  m.clock + after
		}
		m.tail++
	}
}

fn at(m &Machine, pa u64, bytes u32) &u8 {
	unsafe {
		C.assert(pa >= memory_base && pa - memory_base <= u64(dma_bytes))
		C.assert(u64(bytes) <= u64(dma_bytes) - (pa - memory_base))
		return m.a.dma + (pa - memory_base)
	}
}

fn pair(low u32, high u32) u64 {
	return u64(low) | u64(high) << 32
}

// The pages of a transfer, which are those of the bounce buffer.
fn page(m &Machine, c &u8, index u32, bytes u32) &u8 {
	unsafe {
		mut pa := C.a_le64(c + 24)
		if index > 0 && bytes <= 8192 {
			pa = C.a_le64(c + 32)
		} else if index > 0 {
			C.assert(C.a_le64(c + 32) == memory_base + prpl)
			pa = C.a_le64(m.a.dma + prpl + (index - 1) * 8)
		}
		C.assert(pa == memory_base + bounce + u64(index) * 4096)
		return at(m, pa, 4096)
	}
}

fn move(m &Machine, c &u8, media &u8, bytes u32, to_media bool) {
	unsafe {
		C.assert(bytes != 0 && bytes <= 0x10000 && bytes % 4096 == 0)
		for i := u32(0); i < bytes / 4096; i++ {
			if to_media {
				C.memcpy(media + i * 4096, page(m, c, i, bytes), 4096)
			} else {
				C.memcpy(page(m, c, i, bytes), media + i * 4096, 4096)
			}
		}
	}
}

fn admin(m &Machine, c &u8) u32 {
	unsafe {
		if c[0] == 6 {
			mut p := &u8(C.alloca(4096))
			C.memset(p, 0, 4096)
			if C.a_le32(c + 40) == 1 {
				C.a_put16(p, 0x106b)
				p[77] = 8
				C.a_put32(p + 516, namespaces)
			} else {
				// The other namespaces are the firmware's.
				C.assert(C.a_le32(c + 40) == 0 && C.a_le32(c + 4) == 1)
				C.a_put64(p, blocks)
				C.a_put64(p + 8, blocks)
				p[130] = 12
			}
			C.memcpy(page(m, c, 0, 4096), p, 4096)
			return 0
		}
		// Create CQ, Create SQ. No Set Features, and no queue is ever deleted.
		C.assert(c[0] == 5 || c[0] == 1)
		C.assert(C.a_le16(c + 40) == 1 && C.a_le16(c + 42) == 63 && C.a_le16(c + 44) == 1)
		C.assert(C.a_le64(c + 24) == memory_base + (if c[0] == 5 { iocq } else { iosq }))
		if c[0] == 1 {
			C.assert(C.a_le16(c + 46) == 1)
			m.created_sq = 1
		}
		return 0
	}
}

fn io(m &Machine, c &u8) u32 {
	unsafe {
		// Their addresses come after they were created and before they are used.
		C.assert(pair(m.regs[0x1208 / 4], m.regs[0x120c / 4]) == memory_base + iocq)
		C.assert(pair(m.regs[0x1200 / 4], m.regs[0x1204 / 4]) == memory_base + iosq)
		C.assert(C.a_le32(c + 4) == 1)
		if c[0] == 0 {
			m.flushes++
			tell(m, told_flush)
			return 0
		}
		lba := C.a_le64(c + 40)
		count := u32(C.a_le16(c + 48)) + 1
		C.assert(lba < u64(blocks) && u64(count) <= u64(blocks) - lba)
		// Nothing but a length: no FUA.
		C.assert(C.a_le16(c + 50) == 0)
		if c[0] == 1 {
			if m.fail_write != 0 {
				return 2
			}
			move(m, c, m.disk + lba * sector, count * sector, true)
			m.media++
			tell(m, told_write)
			return 0
		}
		C.assert(c[0] == 2)
		move(m, c, m.disk + lba * sector, count * sector, false)
		return 0
	}
}

fn command(m &Machine, q u32, cid u32) {
	unsafe {
		m.commands++
		C.assert(m.regs[0x1c / 4] == 1 && cid < (if q != 0 { u32(64) } else { u32(2) }))
		c := at(m, memory_base + (if q != 0 { iosq } else { asq }) + cid * 64, 64)
		t := at(m, pair(m.mmu[(if q != 0 { 0x28110 } else { 0x28108 }) / 4], m.mmu[(if q != 0 {
			0x28114
		} else {
			0x2810c
		}) / 4]) + cid * 128, 128)
		C.assert(c[1] == 0 && u32(C.a_le16(c + 2)) == cid && u32(t[2]) == cid && t[0] == 0)
		C.assert(t[1] == (if C.a_le64(c + 24) == 0 {
			u8(0)
		} else if c[0] & 1 != 0 {
			u8(2)
		} else {
			u8(1)
		}))
		C.assert(C.a_le16(t + 4) == C.a_le16(c + 48))
		C.assert(C.a_le64(t + 24) == C.a_le64(c + 24) && C.a_le64(t + 32) == C.a_le64(c + 32))
		status := if q != 0 { io(m, c) } else { admin(m, c) }
		e := at(m, memory_base + (if q != 0 { iocq } else { acq }) + m.cq_head[q] * 16, 16)
		// What is usually the queue's number and head here is nothing.
		C.memset(e, 0xee, 12)
		C.a_put16(e + 12, u16(cid))
		C.a_put16(e + 14, u16((status << 1) | m.cq_phase[q]))
		m.cq_head[q]++
		if m.cq_head[q] == (if q != 0 { u32(64) } else { u32(2) }) {
			m.cq_head[q] = 0
			m.cq_phase[q] ^= 1
		}
	}
}

fn sart_entry(m &Machine, p u64) &u32 {
	unsafe {
		offset := u32(p - sart)
		C.assert(offset & 3 == 0)
		if offset < 0x40 {
			return &m.flags[offset / 4]
		}
		if offset >= 0x60 && offset < 0xa0 {
			return &m.addresses[(offset - 0x60) / 4]
		}
		C.assert(offset >= 0xc0 && offset < 0x100)
		return &m.sizes[(offset - 0xc0) / 4]
	}
}

@[export: 'm5_fixture_read32']
pub fn read32(cookie voidptr, p u64) u32 {
	unsafe {
		m := &Machine(cookie)
		if p == asc + 0x44 {
			return m.cpu
		}
		if p == mailbox + 0x110 {
			return 0
		}
		if p == mailbox + 0x114 {
			empty := m.head == m.tail || m.messages[m.head % 256].due > m.clock
			return if empty { u32(1) << 17 } else { u32(0) }
		}
		if p >= sart && p < sart + 0x100 {
			return *sart_entry(m, p)
		}
		if p >= nvmmu && p < nvmmu + nvmmu_bytes {
			return m.mmu[(p - nvmmu) / 4]
		}
		C.assert(p >= nvme && p < nvme + nvme_bytes && p & 3 == 0)
		if p == nvme + 0x1300 {
			return if m.ap_on != 0 { u32(0xde71ce55) } else { u32(0) }
		}
		return m.regs[(p - nvme) / 4]
	}
}

// The halves of an address, the lower first.
fn halves(m &Machine, offset u32, low u32) bool {
	unsafe {
		if offset == low {
			C.assert(m.half == 0)
			m.half = low + 4
			return true
		}
		if offset == low + 4 {
			C.assert(m.half == offset)
			m.half = 0
			return true
		}
		return false
	}
}

fn configure(m &Machine, value u32) {
	unsafe {
		m.regs[0x14 / 4] = value
		if (value >> 14) & 3 == 1 {
			C.assert(value & 1 != 0)
			tell(m, told_shutdown)
			m.regs[0x1c / 4] = 1 | (2 << 2)
			return
		}
		if value & 1 == 0 {
			if m.regs[0x1c / 4] & 1 != 0 {
				tell(m, told_disable)
			}
			m.regs[0x1c / 4] &= ~u32(1)
			return
		}
		// Enabled: everything is set by now. Entries of 64 and 16 bytes.
		C.assert(value == u32(1) | (u32(6) << 16) | (u32(4) << 20))
		C.assert(m.regs[0x1210 / 4] == depth && m.mmu[0x28100 / 4] == 63)
		C.assert(m.regs[0x24 / 4] == u32(1) | (u32(1) << 16))
		C.assert(pair(m.regs[0x28 / 4], m.regs[0x2c / 4]) == memory_base + asq)
		C.assert(pair(m.regs[0x30 / 4], m.regs[0x34 / 4]) == memory_base + acq)
		C.assert(pair(m.mmu[0x28108 / 4], m.mmu[0x2810c / 4]) == memory_base + atcb)
		C.assert(pair(m.mmu[0x28110 / 4], m.mmu[0x28114 / 4]) == memory_base + itcb)
		m.enabled_at = m.writes
		m.regs[0x1c / 4] = 1
	}
}

@[export: 'm5_fixture_write32']
pub fn write32(cookie voidptr, p u64, value u32) {
	unsafe {
		m := &Machine(cookie)
		m.writes++
		// The firmware is neither started nor stopped nor reset: no write to the ASC.
		if p >= sart && p < sart + 0x100 {
			*sart_entry(m, p) = value
			return
		}
		if p >= nvmmu && p < nvmmu + nvmmu_bytes {
			offset := u32(p - nvmmu)
			if offset == 0x2490c {
				command(m, 0, value)
			} else if offset == 0x24910 {
				command(m, 1, value)
			} else if offset == 0x28118 {
				C.assert(value < 64)
			} else {
				C.assert(offset == 0x28100 || halves(m, offset, 0x28108)
					|| halves(m, offset, 0x28110))
				m.mmu[offset / 4] = value
			}
			return
		}
		C.assert(p >= nvme && p < nvme + nvme_bytes)
		offset := u32(p - nvme)
		match offset {
			0x14 {
				configure(m, value)
			}
			0x24 {
				m.regs[offset / 4] = value
			}
			0x1004 {
				C.assert(value < 2)
			}
			0x100c {
				C.assert(value < 64)
			}
			0x1210 {
				if m.stuck_depth == 0 {
					m.regs[offset / 4] = value
				}
			}
			else {
				queue := halves(m, offset, 0x28) || halves(m, offset, 0x30)
				data := !queue && (halves(m, offset, 0x1200) || halves(m, offset, 0x1208))
				C.assert(queue || data)
				C.assert(!data || m.created_sq != 0)
				m.regs[offset / 4] = value
			}
		}
	}
}

@[export: 'm5_fixture_read64']
pub fn read64(cookie voidptr, p u64) u64 {
	unsafe {
		m := &Machine(cookie)
		if p == mailbox + 0x830 {
			C.assert(m.head != m.tail)
			return m.messages[m.head % 256].data
		}
		if p == mailbox + 0x838 {
			C.assert(m.head != m.tail)
			m.head++
			return m.messages[(m.head - 1) % 256].ep
		}
		C.assert(p == nvme)
		// 254 entries, 120 s to get ready, and a doorbell stride that is not used.
		return (u64(1) << 37) | (u64(1) << 32) | (u64(240) << 24) | 253
	}
}

// The firmware, of which iBoot asked nothing yet.
fn firmware(m &Machine, ep u32, msg u64) {
	unsafe {
		kind := u32(msg >> 52) & 255
		if ep == 0 && kind == 6 {
			C.assert(msg & 0xffff == 0x220)
			post(m, 0, message(1) | 11 | (u64(12) << 16), m.slow)
			return
		}
		if ep == 0 && kind == 2 {
			C.assert(msg & 0xffffffff == 0x000c000c)
			// Crash log, system log, debug, reports and the OS log; one at 0x20.
			post(m, 0, message(8) | 0x11f, m.slow)
			return
		}
		if ep == 0 && kind == 8 {
			if (msg >> 32) & 7 == 0 {
				C.assert(msg & 0xffffffff == 1 && msg & (u64(1) << 51) == 0)
				post(m, 0, message(8) | (u64(1) << 51) | (u64(1) << 32) | 1, 0)
			} else {
				C.assert(msg & (u64(1) << 51) != 0)
			}
			return
		}
		if ep == 0 && kind == 5 {
			started := u32(msg >> 32) & 255
			C.assert(msg & 0xffffffff == 2 && started < 32)
			m.started |= u32(1) << started
			if started == 8 {
				post(m, 8, (u64(1) << 56) | (u64(0x10000) << 36), 0)
			} else if started != 3 {
				post(m, started, message(1) | (u64(4) << 44), 0)
			}
			if m.started == 0x11e {
				m.iop_on = 1
				post(m, 0, message(7) | 0x20, m.slow)
			}
			return
		}
		if ep == 0 && kind == 11 {
			// Asked for only when it is on itself.
			C.assert(m.iop_on != 0 && m.head == m.tail && msg & 0xffff == 0x20)
			m.ap_on = 1
			post(m, 0, message(11) | 0x20, 0)
			return
		}
		if (ep == 2 && kind == 5) || (ep == 4 && (kind == 8 || kind == 12)) {
			m.acknowledged++
			return
		}
		// The address of a buffer, which the SART lets it reach.
		C.assert(ep == 1 || ep == 2 || ep == 4 || ep == 8)
		pa := if ep == 8 {
			(msg & ((u64(1) << 36) - 1)) << 12
		} else {
			msg & ((u64(1) << 42) - 1)
		}
		bytes := if ep == 8 { u32(msg >> 36) & 0xfffff } else { (u32(msg >> 44) & 255) << 12 }
		C.assert(pa >= memory_base + buffers && bytes != 0)
		mut allowed := false
		for i := u32(0); i < 16; i++ {
			base := u64(m.addresses[i]) << 12
			if m.flags[i] & 255 == 255 && pa >= base
				&& pa + bytes <= base + (u64(m.sizes[i]) << 12) {
				allowed = true
			}
		}
		C.assert(allowed)
		m.granted++
	}
}

@[export: 'm5_fixture_write64']
pub fn write64(cookie voidptr, p u64, value u64) {
	unsafe {
		m := &Machine(cookie)
		m.writes++
		// Nothing but the mailbox takes 64 bits.
		C.assert(p == mailbox + 0x800 || p == mailbox + 0x808)
		if p == mailbox + 0x800 {
			m.word = value
		} else {
			firmware(m, u32(value), m.word)
		}
	}
}

@[export: 'm5_fixture_now']
pub fn now(cookie voidptr) u64 {
	unsafe {
		m := &Machine(cookie)
		m.clock++
		return m.clock
	}
}

@[export: 'm5_fixture_delay']
pub fn delay(cookie voidptr, us u32) {
	unsafe {
		m := &Machine(cookie)
		m.clock += us
	}
}

@[export: 'm5_fixture_sync']
pub fn sync(cookie voidptr, p voidptr, count usize, cpu i32) {
	unsafe {
		m := &Machine(cookie)
		C.assert(usize(p) >= usize(m.a.dma) && usize(p) + count <= usize(m.a.dma) + dma_bytes)
	}
}

fn seal(p &u8) {
	unsafe {
		C.a_put32(p + 16, 0)
		C.a_put32(p + 16, C.a_crc32(p, C.a_le32(p + 12)))
	}
}

// One Linux partition, 00000001-..., of blocks 64 to 255.
fn partition(disk &u8) {
	unsafe {
		C.memset(disk, 0, 6 * sector)
		disk[510] = 0x55
		disk[511] = 0xaa
		disk[450] = 0xee
		C.a_put32(disk + 454, 1)
		C.a_put32(disk + 458, blocks - 1)
		table := disk + 2 * sector
		C.a_guid_parse(c'0fc63daf-8483-4772-8e79-3d69d8477de4', 36, table)
		table[16] = 1
		C.a_put64(table + 32, 64)
		C.a_put64(table + 40, 255)
		backup := blocks - 5
		C.memcpy(disk + backup * sector, table, 4 * sector)
		for i := u32(0); i < 2; i++ {
			h := disk + (if i != 0 { blocks - 1 } else { u32(1) }) * sector
			C.memset(h, 0, sector)
			C.memcpy(h, c'EFI PART', 8)
			C.a_put32(h + 8, 0x10000)
			C.a_put32(h + 12, 92)
			C.a_put64(h + 24, if i != 0 { u64(blocks - 1) } else { u64(1) })
			C.a_put64(h + 32, if i != 0 { u64(1) } else { u64(blocks - 1) })
			C.a_put64(h + 40, 34)
			C.a_put64(h + 48, u64(blocks - 34))
			h[56] = 0x42
			C.a_put64(h + 72, if i != 0 { u64(backup) } else { u64(2) })
			C.a_put32(h + 80, 128)
			C.a_put32(h + 84, 128)
			C.a_put32(h + 88, C.a_crc32(table, 128 * 128))
			seal(h)
		}
	}
}

fn machine() &Machine {
	unsafe {
		m := &Machine(C.calloc(1, sizeof(Machine)))
		C.assert(m != nil)
		m.disk = &u8(C.malloc(usize(blocks) * sector))
		for i := u32(0); i < blocks * sector; i++ {
			m.disk[i] = u8(i % 251)
		}
		partition(m.disk)
		m.a.dma = &u8(C.aligned_alloc(0x4000, dma_bytes))
		C.memset(m.a.dma, 0xcc, dma_bytes)
		m.a.physical = memory_base
		m.a.cookie = m
		m.a.ops = C.ans_ops{
			read32:  C.m5_fixture_read32
			write32: C.m5_fixture_write32
			read64:  C.m5_fixture_read64
			write64: C.m5_fixture_write64
			now:     C.m5_fixture_now
			delay:   C.m5_fixture_delay
			sync:    C.m5_fixture_sync
		}
		m.a.nvme = nvme
		m.a.asc = asc
		m.a.mailbox = mailbox
		m.a.sart = sart
		C.a_set_nvmmu(nvmmu)
		m.cpu = 0x10
		m.cq_phase[0] = 1
		m.cq_phase[1] = 1
		// The firmware's own memory, let through by iBoot.
		m.flags[0] = 0xff
		m.addresses[0] = 0x11fd9a60
		m.sizes[0] = 0x2580
		m.flags[2] = 0x8f
		m.addresses[2] = 0x10000028
		m.sizes[2] = 0x28
		return m
	}
}

fn away(m &Machine) {
	unsafe {
		C.free(m.a.dma)
		C.free(m.disk)
		C.free(m)
	}
}

fn writable() &Machine {
	unsafe {
		m := machine()
		C.assert(C.a_start(&m.a) == 0)
		mut policy := &C.ans_policy(C.alloca(sizeof(C.ans_policy)))
		C.memset(policy, 0, sizeof(C.ans_policy))
		policy.flags = 3
		C.assert(C.a_guid_parse(c'00000001-0000-0000-0000-000000000000', 36, &policy.write_guid[0]) != 0)
		C.assert(C.a_apply_policy(&m.a, policy) == 0)
		return m
	}
}

fn t_start() {
	unsafe {
		m := machine()
		C.assert(C.a_start(&m.a) == 0)
		C.assert(m.a.live != 0 && m.a.stage == 7 && m.cpu == 0x10)
		C.assert(m.a.nns == 1 && m.a.ns[0].id == 1 && m.a.ns[0].sector == sector)
		C.assert(m.a.ns[0].nparts == 1 && m.a.ns[0].parts[0].blocks == 192)
		// Every endpoint it must have, its four buffers, and iBoot's entries whole.
		C.assert(m.started == 0x11e && m.granted == 4 && m.ap_on != 0)
		C.assert(m.flags[0] == 0xff && m.addresses[0] == 0x11fd9a60 && m.sizes[0] == 0x2580)
		C.assert(m.flags[2] == 0x8f && m.addresses[2] == 0x10000028 && m.sizes[2] == 0x28)
		C.assert(m.a.sart_owned == 0x3a && m.half == 0)
		away(m)
	}
}

fn t_slow() {
	unsafe {
		m := machine()
		m.slow = 2900000
		C.assert(C.a_start(&m.a) == 0 && m.clock > 8700000)
		away(m)
	}
}

// Nothing is said to a controller that is not as iBoot leaves it.
fn t_handoff() {
	unsafe {
		for kind := u32(0); kind < 6; kind++ {
			m := machine()
			mut expected := ans_handoff
			match kind {
				0 {
					m.cpu = 0
				}
				1 {
					m.mmu[0x28108 / 4] = 0x4000
				}
				2 {
					m.mmu[0x2810c / 4] = 0x100
				}
				3 {
					m.regs[0x1210 / 4] = depth
				}
				4 {
					m.a.reset = 0x500000
					expected = ans_config
				}
				else {
					C.a_set_nvmmu(nvmmu + 4)
					expected = ans_config
				}
			}
			C.assert(C.a_start(&m.a) == -expected && m.writes == 0 && m.a.dead != 0)
			away(m)
		}
	}
}

// One that was left enabled is disabled before it is set up.
fn t_enabled() {
	unsafe {
		m := machine()
		m.regs[0x14 / 4] = 0x460001
		m.regs[0x1c / 4] = 1
		C.assert(C.a_start(&m.a) == 0 && m.ntold == 1 && m.told[0] == told_disable)
		away(m)
	}
}

fn t_refused() {
	unsafe {
		mut m := machine()
		m.stuck_depth = 1
		C.assert(C.a_start(&m.a) == -ans_capability && m.commands == 0)
		away(m)
		m = machine()
		for i := u32(0); i < 16; i++ {
			m.flags[i] = 0xff
		}
		C.assert(C.a_start(&m.a) == -ans_sart && m.granted == 0 && m.commands == 0)
		for i := u32(0); i < 16; i++ {
			C.assert(m.flags[i] == 0xff)
		}
		away(m)
		m = machine()
		m.slow = 20000000
		C.assert(C.a_start(&m.a) == -ans_timeout && m.commands == 0)
		away(m)
	}
}

fn t_bytes() {
	unsafe {
		m := writable()
		mut out := &u8(C.malloc(200000))
		mut expected := &u8(C.malloc(200000))
		sizes := [u32(1), 511, 4096, 8192, 8193, 65536, 100003]!
		for size in sizes {
			offset := u64(70) * sector + 17
			C.assert(C.a_read_bytes(&m.a, 0, out, offset, size) == 0)
			C.assert(C.memcmp(out, m.disk + offset, size) == 0)
		}
		for size in sizes {
			for i := u32(0); i < size; i++ {
				expected[i] = u8(i * 7 + size)
			}
			at_byte := u64(5) * sector + 33
			C.assert(C.a_write_partition(&m.a, 0, 0, expected, at_byte, size) == 0)
			C.assert(C.memcmp(m.disk + 64 * sector + at_byte, expected, size) == 0)
			C.assert(m.told[m.ntold - 1] == told_flush)
			C.memset(out, 0, size)
			C.assert(C.a_read_bytes(&m.a, 0, out, u64(64) * sector + at_byte, size) == 0)
			C.assert(C.memcmp(out, expected, size) == 0)
		}
		// Every write of every one is followed by a Flush.
		mut dirty := false
		for i := u32(0); i < m.ntold; i++ {
			if m.told[i] == told_write {
				dirty = true
			}
			if m.told[i] == told_flush {
				dirty = false
			}
		}
		C.assert(!dirty && m.media >= 7 && m.flushes == 7)
		// Past the partition nothing is written.
		C.assert(C.a_write_partition(&m.a, 0, 0, expected, u64(192) * sector - 1, 2) < 0)
		C.assert(C.a_write_partition(&m.a, 0, 1, expected, 0, 1) == -ans_read_only)
		C.free(out)
		C.free(expected)
		away(m)
	}
}

fn t_wrap() {
	unsafe {
		m := writable()
		mut out := [4096]u8{}
		for i := u32(0); i < 300; i++ {
			C.assert(C.a_read_bytes(&m.a, 0, &out[0], u64(64 + i % 192) * sector, 4096) == 0)
			C.assert(C.memcmp(&out[0], m.disk + (64 + i % 192) * sector, 4096) == 0)
		}
		C.assert(m.a.queues[1].head == m.cq_head[1] && m.a.queues[1].phase == m.cq_phase[1])
		away(m)
	}
}

// A write that failed may be half there: none follows it.
fn t_failed_write() {
	unsafe {
		m := writable()
		mut data := [4096]u8{}
		m.fail_write = 1
		C.assert(C.a_write_partition(&m.a, 0, 0, &data[0], 0, 4096) < 0 && m.a.write_fault != 0)
		m.fail_write = 0
		C.assert(C.a_write_partition(&m.a, 0, 0, &data[0], 0, 4096) < 0 && m.media == 0)
		away(m)
	}
}

fn t_shutdown() {
	unsafe {
		m := writable()
		mut data := [4096]u8{}
		C.assert(C.a_write_partition(&m.a, 0, 0, &data[0], 0, 4096) == 0)
		from := m.ntold
		commands := m.commands
		C.assert(C.a_shutdown(&m.a) == 0 && m.a.stopped != 0 && m.a.live == 0)
		// A Flush, the notice, then disabled; no queue deleted, and the firmware left
		// running with what it was given.
		C.assert(m.commands == commands + 1 && m.ntold == from + 3)
		C.assert(m.told[from] == told_flush && m.told[from + 1] == told_shutdown
			&& m.told[from + 2] == told_disable)
		C.assert(m.cpu == 0x10 && m.a.sart_owned == 0x3a && m.flags[1] == 0xff)
		C.assert(C.a_read_bytes(&m.a, 0, &data[0], 0, 1) < 0)
		C.assert(C.a_shutdown(&m.a) == 0 && m.ntold == from + 3)
		away(m)
	}
}

fn t_crash() {
	unsafe {
		m := writable()
		mut data := [512]u8{}
		post(m, 2, message(5) | 7, 0)
		post(m, 4, message(8), 0)
		post(m, 8, u64(3) << 56, 0)
		post(m, 3, message(1) | 5, 0)
		C.assert(C.a_read_bytes(&m.a, 0, &data[0], 0, 512) == 0)
		for m.head != m.tail {
			C.assert(C.a_pump(&m.a) == 1)
		}
		C.assert(m.acknowledged == 2)
		// A second request of the crash log's is the crash.
		post(m, 1, message(1) | (u64(4) << 44), 0)
		C.assert(C.a_read_bytes(&m.a, 0, &data[0], 0, 512) == -ans_firmware && m.a.dead != 0)
		away(m)
	}
}

fn run(test fn (), name &char) {
	unsafe {
		test()
		groups++
		C.printf(c'ok %u - M5: %s\n', groups, name)
	}
}

@[export: 'main']
pub fn main_entry() i32 {
	unsafe {
		run(t_start, c"iBoot's firmware taken over, SART v4, split NVMMU, GPT to block views")
		run(t_slow, c'firmware that takes three seconds to answer each time')
		run(t_handoff, c'a controller not as iBoot leaves it, and invalid resources, get no write')
		run(t_enabled, c'a controller left enabled is disabled first')
		run(t_refused, c'queue size refused, SART full, firmware silent')
		run(t_bytes, c'reads and writes of every PRP form, no FUA, a Flush after each write')
		run(t_wrap, c'300 I/O completions across CQ phase wraps')
		run(t_failed_write, c'no write after one that failed')
		run(t_shutdown, c'Flush, shutdown notice, disabled; the firmware left running')
		run(t_crash, c'runtime system messages and firmware crash')
		C.printf(c'PASS: %u M5 test groups\n', groups)
		return 0
	}
}
