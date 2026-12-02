/* SPDX-License-Identifier: GPL-2.0 */
#ifndef _LINUX_SCHED_IDLE_H
#define _LINUX_SCHED_IDLE_H

#include <linux/sched.h>

enum cpu_idle_type {
    CPU_IDLE,
    CPU_NOT_IDLE,
    CPU_NEWLY_IDLE,
    CPU_MAX_IDLE_TYPES
};

void wake_up_if_idle(int cpu);

/* Linux idle polling uses thread_info flags; Vinix owns that state in its
 * idle scheduler. Callers of these Linux polling operations need a bridge. */
void __current_set_polling(void);
void __current_clr_polling(void);
bool current_set_polling_and_test(void) __must_check;
bool current_clr_polling_and_test(void) __must_check;
void current_clr_polling(void);

#endif
