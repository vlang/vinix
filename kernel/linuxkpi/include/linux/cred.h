/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_LINUX_CRED_H
#define VINIX_LINUX_CRED_H
/* Preserve the original credential records, configuration and helpers. */
#include_next <linux/cred.h>

/* The native task view does not embed Linux credential pointers. These
 * declarations retain the original borrowed current/RCU ownership contracts.
 * No default credentials or authorization results are supplied: any emitted
 * call requires a native credential owner at link time. */
const struct cred *vinix_linuxkpi_current_cred(void);
const struct cred *vinix_linuxkpi_current_real_cred(void);
const struct cred *vinix_linuxkpi_task_real_cred_rcu(const struct task_struct *);

#undef current_cred
#define current_cred() vinix_linuxkpi_current_cred()
#undef current_real_cred
#define current_real_cred() vinix_linuxkpi_current_real_cred()
#undef __task_cred
#define __task_cred(task) vinix_linuxkpi_task_real_cred_rcu((task))
#endif
