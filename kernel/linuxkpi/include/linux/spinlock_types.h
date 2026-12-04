/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_LINUX_SPINLOCK_TYPES_H
#define VINIX_LINUX_SPINLOCK_TYPES_H
/* The original rwlock type header requires its public include owner. */
#define __LINUX_SPINLOCK_TYPES_H
#include <linux/spinlock_types_raw.h>
#include <linux/lockdep_types.h>
typedef raw_spinlock_t spinlock_t;
#define __SPIN_LOCK_UNLOCKED(name) { 0 }
#define DEFINE_SPINLOCK(name) spinlock_t name = __SPIN_LOCK_UNLOCKED(name)
/* Preserve the genuine x86 queued read/write lock record. Runtime read/write
 * locking services remain separate; no spinlock alias or implementation. */
#include <asm/spinlock_types.h>
#include <linux/rwlock_types.h>
#endif
