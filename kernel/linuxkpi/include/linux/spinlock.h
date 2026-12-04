/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_LINUX_SPINLOCK_H
#define VINIX_LINUX_SPINLOCK_H
#include <linux/kernel.h>
#include <vinix/runtime.h>
#include <linux/spinlock_types.h>
#include <asm/barrier.h>
/* The original x86 spinlock header exposes this real native spin hint. */
#include <asm/processor.h>
void spin_lock_init(spinlock_t *);
bool vinix_raw_spin_trylock(spinlock_t *);
void spin_lock(spinlock_t *);
bool spin_trylock(spinlock_t *);
void spin_unlock(spinlock_t *);
bool spin_is_locked(const spinlock_t *);
void spin_lock_irq(spinlock_t *);
void spin_unlock_irq(spinlock_t *);
#include <vinix/spinlock_adapters.h>
/* The pinned no-lockdep nested IRQ-save form discards subclass entirely.
 * Generated metadata retains its original unsigned-long flags witness. */
#ifndef CONFIG_DEBUG_LOCK_ALLOC
#define spin_lock_irqsave_nested vinix_spin_lock_irqsave_nested
#define raw_spin_lock_irqsave_nested spin_lock_irqsave_nested
/* Unlike irqsave_nested, the pinned ordinary no-lockdep form evaluates
 * subclass before taking the lock. Preserve that sequencing exactly. */
#define raw_spin_lock_nested(lock, subclass) \
    spin_lock(((void)(subclass), (lock)))
#define spin_lock_nested(lock, subclass) \
    do { raw_spin_lock_nested((lock), (subclass)); } while (0)
#endif
#define raw_spin_lock_init spin_lock_init
#define raw_spin_lock spin_lock
#define raw_spin_unlock spin_unlock
#define raw_spin_trylock spin_trylock
#define raw_spin_is_locked spin_is_locked
#define raw_spin_lock_irqsave spin_lock_irqsave
#define raw_spin_unlock_irqrestore spin_unlock_irqrestore
#define raw_spin_trylock_irqsave spin_trylock_irqsave
#define raw_spin_lock_irq spin_lock_irq
#define raw_spin_unlock_irq spin_unlock_irq
/* Required declarations for unchanged seqlock inlines. Native BH exclusion
 * is not implemented yet; callers of these APIs remain unresolved at link. */
void spin_lock_bh(spinlock_t *lock);
void spin_unlock_bh(spinlock_t *lock);
/* Original rwlock/BH operation signatures and public macro names. These
 * require their own native exclusion owner, not an ordinary spin lock. */
void _raw_write_lock_bh(rwlock_t *lock);
void _raw_write_unlock_bh(rwlock_t *lock);
#define write_lock_bh(lock) _raw_write_lock_bh(lock)
#define write_unlock_bh(lock) _raw_write_unlock_bh(lock)

#include <linux/cleanup.h>
DEFINE_LOCK_GUARD_1(spinlock, spinlock_t,
                    spin_lock(_T->lock), spin_unlock(_T->lock))
DEFINE_LOCK_GUARD_1_COND(spinlock, _try, spin_trylock(_T->lock))
DEFINE_LOCK_GUARD_1(spinlock_irqsave, spinlock_t,
                    spin_lock_irqsave(_T->lock, _T->flags),
                    spin_unlock_irqrestore(_T->lock, _T->flags),
                    unsigned long flags)
DEFINE_LOCK_GUARD_1_COND(spinlock_irqsave, _try,
                         spin_trylock_irqsave(_T->lock, _T->flags))
#endif
