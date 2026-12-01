// SPDX-License-Identifier: MIT
module gfx

pub fn is_valid() bool { return false }

// The canvas module also compiles its GPU cleanup against the CPU renderer.
// No GPU objects are created by this backend.
pub struct Image {
pub:
	id u32
}

pub struct Sampler {
pub:
	id u32
}

pub struct Attachments {
pub:
	id u32
}

pub struct Buffer {
pub:
	id u32
}

pub struct Shader {
pub:
	id u32
}

pub struct Pipeline {
pub:
	id u32
}

pub fn destroy_image(_ Image) {}
pub fn destroy_sampler(_ Sampler) {}
pub fn destroy_attachments(_ Attachments) {}
pub fn destroy_buffer(_ Buffer) {}
pub fn destroy_shader(_ Shader) {}
pub fn destroy_pipeline(_ Pipeline) {}
pub fn shutdown() {}

pub enum PixelFormat {
	rgba8
	bgra8
}

pub enum Wrap {
	clamp_to_edge
	repeat
	mirrored_repeat
}

pub enum Filter {
	nearest
	linear
}
