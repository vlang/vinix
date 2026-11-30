/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_APPLE_SPI_KEYBOARD_H
#define VINIX_APPLE_SPI_KEYBOARD_H

#include <stddef.h>
#include <stdint.h>

/* Called only after the V platform layer has validated and mapped the DT
 * resources, enabled their power domains, and configured the SPI pinmux.
 * All addresses are mapped virtual addresses, not physical addresses.
 * ready_reg == 0 selects timer-only polling. A successful init does not
 * establish that a keyboard has actually returned a valid input report. */
int vinix_apple_spi_keyboard_init(uint64_t spi_base, uint64_t enable_reg,
    int enable_active_low, uint64_t ready_reg, int ready_active_low,
    uint32_t input_hz, uint32_t maximum_hz);

/* Non-reentrant: the V wrapper serializes calls. At most one bounded SPI
 * transaction per call (a feature write includes its 4-byte status stage).
 * Returns bytes produced, -1 for a recoverable transfer/protocol error, -2
 * when repeated errors temporarily disable the device, or -3 after it has
 * been reset and recovered. */
int vinix_apple_spi_keyboard_poll(uint8_t *out, size_t capacity,
    int application_cursor);
uint64_t vinix_apple_spi_keyboard_reports(void);
/* Whether Caps Lock is on; the console answers KDGETLED with it. */
int vinix_apple_spi_keyboard_caps_lock(void);
uint64_t vinix_apple_spi_touchpad_reports(void);

/* Request touchpad mode, then snapshot: no SPI access in this function.
 * The shared poller performs mode setup. Nine words in /dev/pointer order.
 * Returns 0 until a valid touchpad report has arrived, 1 thereafter. This
 * consumes button edges and wheel deltas; serialize with keyboard_poll using
 * the V lock. */
int vinix_apple_spi_touchpad_read(int32_t out[9]);

/* Scale finger and boot-mouse motion by a percentage; 0 or 100 is the
 * default speed. Takes effect on the next report. */
void vinix_spi_core_tp_set_speed(int32_t percent);

#endif
