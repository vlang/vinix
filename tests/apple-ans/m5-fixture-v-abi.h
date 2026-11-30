/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_M5_FIXTURE_V_ABI_H
#define VINIX_M5_FIXTURE_V_ABI_H
#include <alloca.h>
#include "ans-fixture-v-abi.h"
/* Not among the declarations of the original C driver, which had no M5. */
void a_set_nvmmu(uint64_t base);
#endif
