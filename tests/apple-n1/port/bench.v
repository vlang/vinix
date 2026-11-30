// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// Models as far on as a test needs them.
module port

fn opened_model() &Model {
	mut m := new_model()
	ok := m.port.open()
	assert ok, m.told()
	assert m.violations == [], m.told()
	return m
}

// Control may reach memory, as it does once its ROM runs.
fn mastering_model() &Model {
	mut m := opened_model()
	assert m.port.master(0, true)
	assert m.violations == [], m.told()
	m.trace.clear()
	return m
}

// And runs its firmware on the second link.
fn running_model(wide bool, plain bool) &Model {
	mut m := new_model()
	m.wide = wide
	m.plain = plain
	m.endpoint_defaults()
	assert m.port.open(), m.told()
	assert m.port.master(0, true)
	assert m.port.cycle(), m.told()
	assert m.violations == [], m.told()
	m.trace.clear()
	return m
}

// A bring-up during which a register of the SSD changes, once, in a stage.
fn disturbed(stage Stage, address u64, value u32) &Model {
	mut m := new_model()
	m.disturb_stage = stage
	m.disturb_address = address
	m.disturb_value = value
	m.port.hw.read32 = fn (context voidptr, where u64) u32 {
		mut m := unsafe { &Model(context) }
		if !m.disturb_done && m.port.stage == m.disturb_stage {
			m.disturb_done = true
			m.regs[m.disturb_address] = m.disturb_value
		}
		return model_read32(context, where)
	}
	return m
}

fn written(m &Model, place Where, offset u64) int {
	return m.trace.filter(it.place == place && it.offset == offset).len
}
