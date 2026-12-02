/* SPDX-License-Identifier: GPL-2.0 */
#ifndef _LINUX_SCHED_RT_H
#define _LINUX_SCHED_RT_H

#include <linux/sched.h>

int rt_prio(int prio);
int vinix_linuxkpi_task_effective_realtime(const void *owner);
bool vinix_linuxkpi_task_realtime(const void *owner);
static inline int rt_task(struct task_struct *task)
{
    return vinix_linuxkpi_task_effective_realtime(task->vinix_thread);
}
static inline bool task_is_realtime(struct task_struct *task)
{
    return vinix_linuxkpi_task_realtime(task->vinix_thread);
}

/* The native profile has no Linux RT mutex runtime. */
#ifdef CONFIG_RT_MUTEXES
#error CONFIG_RT_MUTEXES requires a LinuxKPI RT mutex bridge
#endif
static inline struct task_struct *rt_mutex_get_top_task(struct task_struct *task)
{
    return NULL;
}
#define rt_mutex_adjust_pi(task) do { } while (0)

void normalize_rt_tasks(void);
#define RR_TIMESLICE (100 * HZ / 1000)

#endif
