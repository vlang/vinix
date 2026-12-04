/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_LINUX_KERNEL_H
#define VINIX_LINUX_KERNEL_H
#include <linux/types.h>
#include <linux/limits.h>
#include <linux/hex.h>
#include <linux/kstrtox.h>
#include <linux/typecheck.h>
#include <linux/bug.h>
#include <linux/build_bug.h>
#include <vinix/runtime.h>
#include <vinix/integer_policy.h>
#include <linux/string.h>
#include <linux/log2.h>
#include <linux/minmax.h>
#include <linux/math.h>
#include <linux/align.h>
#include <linux/jump_label.h>
#include <linux/container_of.h>
#include <linux/panic.h>
#include <linux/printk.h>
#include <linux/sprintf.h>
/* Original Linux generic I/O data-direction values. */
#define READ 0
#define WRITE 1
/* Original split shifts also accept a 32-bit operand without shifting by 32. */
#define upper_32_bits(n) ((u32)(((n) >> 16) >> 16))
#define lower_32_bits(n) ((u32)((n) & 0xffffffff))
#define u64_to_user_ptr(x) (		\
{					\
	typecheck(u64, (x));		\
	(void __user *)(uintptr_t)(x);	\
}					\
)
#define container_of_safe(ptr, type, member) \
    ((ptr) ? container_of((ptr), type, member) : NULL)
#define might_sleep() BUG_ON(!vinix_linuxkpi_may_sleep())
#define might_sleep_if vinix_might_sleep_if
/* Diagnostic annotations follow the pinned kernel's configuration.
 * Disabled diagnostics require no scheduler or fault-handling operation. */
#ifdef CONFIG_DEBUG_ATOMIC_SLEEP
void __cant_migrate(const char *file, int line);
#define cant_migrate() do { \
	if (IS_ENABLED(CONFIG_SMP)) __cant_migrate(__FILE__, __LINE__); \
} while (0)
#else
#define cant_migrate() do { } while (0)
#endif
#if defined(CONFIG_MMU) && \
	(defined(CONFIG_PROVE_LOCKING) || defined(CONFIG_DEBUG_ATOMIC_SLEEP))
void __might_fault(const char *file, int line);
#define might_fault() __might_fault(__FILE__, __LINE__)
#else
#define might_fault() do { } while (0)
#endif
/* Permissions on a sysfs file: you didn't miss the 0 prefix did you? */
#define VERIFY_OCTAL_PERMISSIONS(perms)						\
	(BUILD_BUG_ON_ZERO((perms) < 0) +					\
	 BUILD_BUG_ON_ZERO((perms) > 0777) +					\
	 /* USER_READABLE >= GROUP_READABLE >= OTHER_READABLE */		\
	 BUILD_BUG_ON_ZERO((((perms) >> 6) & 4) < (((perms) >> 3) & 4)) +	\
	 BUILD_BUG_ON_ZERO((((perms) >> 3) & 4) < ((perms) & 4)) +		\
	 /* USER_WRITABLE >= GROUP_WRITABLE */					\
	 BUILD_BUG_ON_ZERO((((perms) >> 6) & 2) < (((perms) >> 3) & 2)) +	\
	 /* OTHER_WRITABLE?  Generally considered a bad idea. */		\
	 BUILD_BUG_ON_ZERO((perms) & 2) +					\
	 (perms))
#endif
