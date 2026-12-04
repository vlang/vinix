/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_LINUX_SCHED_SIGNAL_H
#define VINIX_LINUX_SCHED_SIGNAL_H
#include <linux/sched.h>
/* Preserve the original signal record ABI without adding task storage. */
#include <linux/signal_types.h>
struct pid;
/* Borrowed PID ownership still requires a native signal/task bridge. */
struct pid *task_tgid(struct task_struct *task);
int signal_pending(struct task_struct *);
int fatal_signal_pending(struct task_struct *);
int signal_pending_state(unsigned int, struct task_struct *);
#endif
