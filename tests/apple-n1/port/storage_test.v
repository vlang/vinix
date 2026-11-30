// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The SSD hangs on the same controller: whatever changes of it ends the bring-up.
module port

// What m1n1 holds to: the boot status, CC, the target and automatic bits of its power
// domains, and every word of its SART.
fn forbidden_changes() [][]u64 {
	mut list := [][]u64{}
	list << [mw_nvme + 0x1300, u64(0)]
	list << [mw_nvme + 0x14, u64(0x460000)]
	list << [mw_ans + 0x44, u64(0)]
	list << [mw_nvme + 0x1c, u64(3)]
	for i in 0 .. 6 {
		list << [mw_ps + u64(4 * i), if i == 4 { u64(0x0f0003ff) } else { u64(0x100000ff) }]
		list << [mw_ps + u64(4 * i), if i == 4 { u64(0x1f0003f0) } else { u64(0xf4) }]
	}
	// The automatic state of a domain that is not under automatic power management.
	list << [mw_ps + 4, u64(0x010000ff)]
	list << [mw_ps + 20, u64(0x080000ff)]
	for i in 0 .. 16 {
		for kind in 0 .. 3 {
			list << [mw_sart + u64(0x60 * kind + 4 * i), u64(0x8000)]
		}
	}
	return list
}

fn test_storage_that_changes_ends_it_at_each_stage() {
	for stage in [Stage.power, .shared, .link, .numbers] {
		for change in forbidden_changes() {
			mut m := disturbed(stage, change[0], u32(change[1]))
			assert !m.port.open(), '${stage} ${change[0]:x}'
			assert m.disturb_done
			assert m.port.stop.stage == .storage && m.port.stop.address == change[0], '${stage} ${m.told()}'
			assert m.violations == [], m.told()
			assert m.dma_off()
			// The stage that did it is the last one.
			if stage == .power {
				assert m.trace.len == 0
			}
			if stage == .shared {
				assert m.trace.len == want_shared().len && m.levels.len == 0
			}
			assert m.trace.filter(it.place in [.endpoint, .dart]).len == 0
		}
	}
}

// What may move: what a domain actually is, and a domain under automatic power
// management its state; the mailbox, and status that is not an error.
fn test_storage_that_may_move() {
	for change in [[mw_ps, u64(0x3cf)], [mw_ps + 12, u64(0x0f)], [mw_ps + 16, u64(0x1000030f)],
		[mw_ans + 0x8110, u64(1)], [mw_ans + 0x8114, u64(7)], [mw_ans + 0x48, u64(0)],
		[mw_ans + 0x44, u64(0x30)], [mw_nvme + 0x1c, u64(0x0)]] {
		for stage in [Stage.power, .shared, .link, .numbers] {
			mut m := disturbed(stage, change[0], u32(change[1]))
			assert m.port.open(), '${change[0]:x} ${m.told()}'
			assert m.disturb_done && m.violations == [], m.told()
		}
	}
}

fn test_an_ssd_that_is_not_as_iboot_leaves_it() {
	for change in [[mw_nvme + 0x1300, u64(0)], [mw_ans + 0x44, u64(0)], [mw_nvme + 0x1c, u64(2)]] {
		mut m := new_model()
		m.regs[change[0]] = u32(change[1])
		assert !m.port.open()
		assert m.port.stop.stage == .storage && m.port.stop.address == change[0]
		assert m.trace.len == 0 && m.powered.len == 0 && m.settled.len == 0
	}
}

fn test_the_ssd_is_never_written() {
	mut m := running_model(true, false)
	assert m.port.enumerate()
	m.port.park()
	assert m.trace.filter(it.place in [.storage, .power, .other_port]).len == 0
	assert m.violations.filter(it.contains('SSD')).len == 0
}
