// SPDX-License-Identifier: GPL-2.0-or-later
module file

import x86.cpu

fn io_interrupts_enabled() bool { return cpu.interrupt_state() }
