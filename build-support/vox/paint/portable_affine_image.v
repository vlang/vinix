// SPDX-License-Identifier: GPL-2.0-or-later
module main

import cpuraster
import gg
import layout
import painting

fn (mut app BrowserApp) draw_portable_affine_image(command &layout.PaintCommand,
	config gg.DrawImageConfig, rect painting.Rect, nearest bool, page_x f32, page_y f32, scroll_y f64) {
	image := config.img
	if image.data == unsafe { nil } || image.nr_channels != 4 || !image.ok {
		return
	}
	scale := f64(app.ctx.scale)
	transform := portable_device_transform(command.transform, page_x, page_y - f32(scroll_y), scale)
	visible := transform.map_rect(rect).intersection(app.portable_device_viewport(page_y))
	bounds := portable_pixel_bounds(visible)
	if bounds.is_empty() {
		return
	}
	pitch := image.width * 4
	bitmap := cpuraster.CanvasBitmap{
		pixels: unsafe { image.data.vbytes(pitch * image.height) }
		width:  image.width
		height: image.height
		pitch:  pitch
	}
	part := config.part_rect
	mut pixels := []u8{len: bounds.width * bounds.height * 4}
	if !cpuraster.draw_canvas_image(mut pixels, bounds.width, bounds.height, bounds.width * 4, 2,
		portable_svg_surface_matrix(transform, bounds), bitmap, [part.x, part.y, part.width,
			part.height]!,
		[f32(rect.x), f32(rect.y), f32(rect.width), f32(rect.height)]!, !nearest, 1, .src_over, []) {
		return
	}
	cpuraster.unpremultiply_rgba_in_place(mut pixels)
	app.draw_portable_raster_texture_with_alpha(gg.Rect{f32(f64(bounds.x) / scale), f32(f64(bounds.y) / scale), f32(f64(bounds.width) / scale), f32(f64(bounds.height) / scale)},
		bounds.width, bounds.height, pixels, config.color.a)
}
