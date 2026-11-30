// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

// Programs not built with `-d gfx_mesa` have no Mesa backend, and link nothing
// of it.
module gfx

struct GlDevice {}

const no_mesa = 'gfx: this program is built without the Mesa backend'

fn open_mesa() !&Device {
	return error(no_mesa)
}

fn (mut g GlDevice) close() {}

fn (mut g GlDevice) allocate(_ u64) !GpuMemory {
	return error(no_mesa)
}

fn (mut g GlDevice) release(_ GpuMemory) {}

fn (mut g GlDevice) run(_ u64, _ u64, _ u64, _ u64, _ int) ! {
	return error(no_mesa)
}
