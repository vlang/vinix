/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_LINUXKPI_MEMORY_MODEL_H
#define VINIX_LINUXKPI_MEMORY_MODEL_H
#include_next <asm-generic/memory_model.h>
#ifndef __ASSEMBLY__
/* Vinix does not select Linux's FLATMEM or SPARSEMEM descriptor ownership.
 * Keep the original page record and conversion macros. Any executed conversion
 * must resolve to a real descriptor service; there is no synthetic mem_map or
 * direct-map approximation at this declaration boundary. */
struct page;
#ifndef __pfn_to_page
struct page *vinix_linuxkpi_pfn_to_page(unsigned long pfn);
#define __pfn_to_page(pfn) vinix_linuxkpi_pfn_to_page(pfn)
#endif
#ifndef __page_to_pfn
unsigned long vinix_linuxkpi_page_to_pfn(const struct page *page);
#define __page_to_pfn(page) vinix_linuxkpi_page_to_pfn(page)
#endif
#endif
#endif
