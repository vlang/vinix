// SPDX-License-Identifier: GPL-2.0-only
// Reference decrement for the native atomic-backed static-key fallback.
// C field views retain the exact type supplied by the compatibility header.
@[translated]
module networkheadercore
#include "linuxkpi_pci_v_contract.h"

struct C.static_key {
mut:
	enabled C.atomic_t
}
fn C.atomic_dec(&C.atomic_t)

@[export: 'static_key_slow_dec']
pub fn static_key_slow_dec(key &C.static_key) {
	unsafe {
		if key == nil { C.WARN_ON_ONCE(true); return }
		// This is the pinned !CONFIG_JUMP_LABEL operation: no text patching
		// or delayed work is required for a native atomic-backed branch.
		C.atomic_dec(&key.enabled)
	}
}
