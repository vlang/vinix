/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_LINUX_JUMP_LABEL_H
#define VINIX_LINUX_JUMP_LABEL_H
#include <linux/atomic.h>
#include <linux/kconfig.h>
#include <linux/bug.h>
/* Equivalent branch semantics without Linux's text-patching optimization.
 * Boolean operations keep their native acquire/release ordering. */
struct static_key { atomic_t enabled; };
struct static_key_false { struct static_key key; };
struct static_key_true { struct static_key key; };
/* Atomic-backed keys need no text-patching initialization. Still diagnose
 * invalid callers without inventing a jump-label initialization service. */
#define STATIC_KEY_CHECK_USE(key) WARN_ON_ONCE((key) == NULL)
void static_key_slow_dec(struct static_key *key);
#define STATIC_KEY_FALSE_INIT { .key = { .enabled = ATOMIC_INIT(0) } }
#define STATIC_KEY_TRUE_INIT { .key = { .enabled = ATOMIC_INIT(1) } }
#define DEFINE_STATIC_KEY_FALSE(name) struct static_key_false name = STATIC_KEY_FALSE_INIT
#define DEFINE_STATIC_KEY_TRUE(name) struct static_key_true name = STATIC_KEY_TRUE_INIT
#define DECLARE_STATIC_KEY_FALSE(name) extern struct static_key_false name
#define DECLARE_STATIC_KEY_TRUE(name) extern struct static_key_true name
/* Pinned selector macros retain undefined CONFIG_ symbols as disabled. */
#define _DECLARE_STATIC_KEY_1(name) DECLARE_STATIC_KEY_TRUE(name)
#define _DECLARE_STATIC_KEY_0(name) DECLARE_STATIC_KEY_FALSE(name)
#define DECLARE_STATIC_KEY_MAYBE(cfg, name) \
    __PASTE(_DECLARE_STATIC_KEY_, IS_ENABLED(cfg))(name)
#define static_branch_likely(p) likely(atomic_read_acquire(&(p)->key.enabled) > 0)
#define static_branch_unlikely(p) unlikely(atomic_read_acquire(&(p)->key.enabled) > 0)
#define static_branch_maybe(config, x) \
    (IS_ENABLED(config) ? static_branch_likely(x) : static_branch_unlikely(x))
#define static_branch_enable(p) atomic_set_release(&(p)->key.enabled, 1)
#define static_branch_disable(p) atomic_set_release(&(p)->key.enabled, 0)
#endif
