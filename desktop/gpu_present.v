// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// The console mode switch and the startup trace, which desktop/gpucore
// exports in C. The desktop no longer presents through EGL: it draws and
// presents with gfx (canvas_gfx.v), so no binary needs Mesa.
module main

#flag -I @VMODROOT

#include "gpu_present.h"

fn C.vinix_gpu_present_startup_stage(stage &char)

fn C.vinix_desktop_set_console_mode(graphics int)

fn gpu_present_startup_stage(stage &char) {
	C.vinix_gpu_present_startup_stage(stage)
}

fn desktop_set_console_graphics(graphics bool) {
	C.vinix_desktop_set_console_mode(if graphics { 1 } else { 0 })
}
