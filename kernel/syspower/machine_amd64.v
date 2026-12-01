// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module syspower

// No PC has a way of its own.
fn machine_transition(_ Action) bool {
	return false
}
