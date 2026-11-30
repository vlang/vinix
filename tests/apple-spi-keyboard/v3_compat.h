/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_V3_COMPAT_H
#define VINIX_V3_COMPAT_H
#include <stddef.h>
/* V emits calls to this runtime helper before its own prelude definition in
   some host-tool builds. Declare it early so strict C hosts accept the call. */
static inline void *v3_aligned_memdup(void *src, ptrdiff_t sz, size_t alignment);
void *memdup(void *src, size_t sz);
#endif
