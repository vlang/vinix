/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_LINUXKPI_REALTIME_NATIVE_H
#define VINIX_LINUXKPI_REALTIME_NATIVE_H
#include <stdint.h>
/* One locked native clock snapshot. Both outputs are synchronous borrows.
 * The native clock includes boot epoch, discipline and realtime changes. */
void vinix_linuxkpi_realtime_snapshot(int64_t *seconds, int64_t *nanoseconds);
#endif
