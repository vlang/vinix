// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// Desktop-wide integer display scaling shared by Settings and the compositor.
@[has_globals]
module main

const desktop_scale_100 = 1
const desktop_scale_200 = 2

// Vinix's simple framebuffer exposes pixel geometry but no panel DPI/model to
// userspace. Retina MacBooks use native modes above this threshold, while the
// normal QEMU/low-density modes stay below it.
const desktop_hidpi_min_width = 2300
const desktop_hidpi_min_height = 1400

__global (
	desktop_scale_factor = desktop_scale_100
	desktop_applied_scale = desktop_scale_100
	desktop_physical_width int
	desktop_physical_height int
)

fn desktop_scale_valid(scale int) bool {
	return scale == desktop_scale_100 || scale == desktop_scale_200
}

// Centralize scale state access so Settings, the compositor, the presenter and
// tests all use the same request/apply transition.
fn desktop_requested_scale() int {
	return desktop_scale_factor
}

fn desktop_current_scale() int {
	return desktop_applied_scale
}

fn desktop_request_scale(scale int) {
	desktop_scale_factor = scale
}

fn desktop_restore_requested_scale() {
	desktop_scale_factor = desktop_applied_scale
}

fn desktop_commit_scale(scale int) {
	desktop_applied_scale = scale
}

// A narrow, tall framebuffer has the shape of a phone. The framebuffer API
// exposes pixel geometry, so this policy also works when the panel has no DPI.
fn desktop_phone_display(width int, height int) bool {
	return width >= 320 && width <= 1440 && i64(height) * 5 >= i64(width) * 8
}

fn desktop_default_scale(width int, height int) int {
	if (width >= desktop_hidpi_min_width && height >= desktop_hidpi_min_height)
		|| (width >= 900 && desktop_phone_display(width, height)) {
		return desktop_scale_200
	}
	return desktop_scale_100
}

// A scaled canvas is the logical desktop. Round up so an odd final physical
// row/column is still represented in the native-resolution backing store.
fn desktop_scaled_extent(pixels int, scale int) int {
	if scale != desktop_scale_200 {
		return pixels
	}
	return (pixels + desktop_scale_200 - 1) / desktop_scale_200
}

fn desktop_scaled_physical_extents(scale int) (int, int) {
	return desktop_scaled_extent(desktop_physical_width, scale),
		desktop_scaled_extent(desktop_physical_height, scale)
}

fn desktop_configure_scale(width int, height int) int {
	scale := desktop_default_scale(width, height)
	desktop_physical_width = width
	desktop_physical_height = height
	desktop_scale_factor = scale
	desktop_applied_scale = scale
	return scale
}
