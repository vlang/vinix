// SPDX-License-Identifier: GPL-2.0-only
#ifndef VINIX_LINUXKPI_NETWORK_NATIVE_ABI_H
#define VINIX_LINUXKPI_NETWORK_NATIVE_ABI_H
#include <stdbool.h>
#include <stdint.h>

/* Scalar native boundaries only. Original Linux records stay in their headers.
 * Function addresses are passed as void * across the V boundary; the facade
 * supplies wrappers with exactly these callback signatures. */
typedef bool (*vinix_network_create_fn)(void *, uint64_t, uint32_t, uint64_t,
                                       void *, uint32_t, uint32_t, uint32_t);
typedef bool (*vinix_network_ready_fn)(void *);
typedef bool (*vinix_network_submit_fn)(void *, uint64_t, uint32_t, uint64_t);
typedef void (*vinix_network_discard_fn)(void *, uint64_t, uint32_t, uint64_t);
typedef void (*vinix_network_fence_fn)(void *);
typedef int32_t (*vinix_network_poll_fn)(void *, int32_t);
typedef void (*vinix_network_publish_fn)(void *, uint64_t);
_Static_assert(sizeof(void *) == 8 && sizeof(vinix_network_create_fn) == 8 &&
               sizeof(vinix_network_poll_fn) == 8, "native callback width");

bool vinix_linuxkpi_network_random_ready(void);
bool vinix_linuxkpi_network_rss_key_fill(void *, uint32_t);
uint64_t vinix_linuxkpi_network_begin(void *, void *, void *, void *, void *, void *);
bool vinix_linuxkpi_network_attach(uint64_t, uint8_t *);
bool vinix_linuxkpi_network_carrier(uint64_t, bool);
bool vinix_linuxkpi_network_tx_wake(uint64_t);
int32_t vinix_linuxkpi_network_send(void *, uint64_t);
bool vinix_linuxkpi_network_close_begin(uint64_t);
bool vinix_linuxkpi_network_tx_drain(uint64_t);
bool vinix_linuxkpi_network_close_finish(uint64_t);
bool vinix_linuxkpi_network_failed(uint64_t);
bool vinix_linuxkpi_network_backing_drained(uint64_t);

uint32_t vinix_linuxkpi_network_packet_capacity(void);
void *vinix_linuxkpi_network_packet_allocate(uint64_t, uint32_t, uint32_t,
                                            uint32_t *, uint64_t *);
bool vinix_linuxkpi_network_packet_span(uint64_t, uint32_t, uint64_t, uint32_t, uint32_t);
bool vinix_linuxkpi_network_packet_retain(uint64_t, uint32_t, uint64_t);
bool vinix_linuxkpi_network_packet_release(uint64_t, uint32_t, uint64_t);
bool vinix_linuxkpi_network_packet_input(uint64_t, uint32_t, uint64_t, uint32_t, uint32_t);

bool vinix_linuxkpi_network_napi_add(uint64_t, void *, void *, void *, int32_t,
                                    uint64_t, uint32_t *, uint64_t *);
bool vinix_linuxkpi_network_napi_enable(uint64_t, uint32_t, uint64_t);
bool vinix_linuxkpi_network_napi_prepare(uint64_t, uint32_t, uint64_t);
bool vinix_linuxkpi_network_napi_enqueue(uint64_t, uint32_t, uint64_t);
bool vinix_linuxkpi_network_napi_complete(uint64_t, uint32_t, uint64_t, int32_t);
bool vinix_linuxkpi_network_napi_disable(uint64_t, uint32_t, uint64_t);
bool vinix_linuxkpi_network_napi_synchronize(uint64_t, uint32_t, uint64_t);
bool vinix_linuxkpi_network_napi_remove(uint64_t, uint32_t, uint64_t);
#endif
