/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_LINUX_SCHED_TASK_STACK_H
#define VINIX_LINUX_SCHED_TASK_STACK_H
#include <linux/sched.h>
#include <linux/magic.h>

/* The native task view does not contain Linux stack storage or stack
 * reference counts. Preserve the pinned CONFIG_THREAD_INFO_IN_TASK API
 * as declarations: stack lookup, bounds and lifetime operations require
 * native owners and remain unresolved when an executed path needs them. */
#ifndef CONFIG_THREAD_INFO_IN_TASK
#error "The native task stack boundary requires CONFIG_THREAD_INFO_IN_TASK"
#endif

void *task_stack_page(const struct task_struct *task);
unsigned long *end_of_stack(const struct task_struct *task);
void *try_get_task_stack(struct task_struct *tsk);
void put_task_stack(struct task_struct *tsk);
void exit_task_stack_account(struct task_struct *tsk);
int object_is_on_stack(const void *obj);
void thread_stack_cache_init(void);
void set_task_stack_end_magic(struct task_struct *tsk);

/* Original configured-in THREAD_INFO_IN_TASK metadata operation. */
#define setup_thread_stack(new, old) do { } while (0)
#define task_stack_end_corrupted(task) \
    (*(end_of_stack(task)) != STACK_END_MAGIC)

#ifdef CONFIG_DEBUG_STACK_USAGE
unsigned long stack_not_used(struct task_struct *task);
#endif
#ifndef __HAVE_ARCH_KSTACK_END
int kstack_end(void *addr);
#endif
#endif
