// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
//
// The firmware of Apple's N1 as its boot ROM takes it: the image macOS has, with the
// ticket of the Mac model behind it and named in its header. Nothing of one particular
// Mac is in it. As asahi_firmware/centauri.py of Aurora Silicon's installer does (MIT).
module ftab

pub const image_name = 'ftab.bin'

const magic = 'rkosftab'
const header_bytes = 0x30

// What the driver loads at most, and more than a ticket ever is.
const image_limit = 64 << 20
const ticket_limit = 1 << 20

pub fn ticket_name(model string) string {
	return 'centauri.${model}ap.im4m'
}

// Where the kernel looks for it, below the firmware directories.
pub fn firmware_name(model string) string {
	return 'apple/centauri/${model}-ftab.bin'
}

// A Mac's model as these names have it: j716c.
pub fn valid_model(model string) bool {
	if model.len < 2 || model.len > 8 || model[0] !in [`j`, `k`] || !model[1].is_digit() {
		return false
	}
	mut letters := false
	for c in model[1..].bytes() {
		if c.is_digit() && !letters {
			continue
		}
		if c < `a` || c > `z` {
			return false
		}
		letters = true
	}
	return true
}

fn little(data []u8, at int) u32 {
	return u32(data[at]) | u32(data[at + 1]) << 8 | u32(data[at + 2]) << 16 | u32(data[at + 3]) << 24
}

fn put(mut data []u8, at int, value u32) {
	for i in 0 .. 4 {
		data[at + i] = u8(value >> u32(8 * i))
	}
}

// The content of the DER element at `at`, and where it begins.
fn element(data []u8, at int) !(int, int) {
	if at + 2 > data.len {
		return error('the ticket ends early')
	}
	first := int(data[at + 1])
	if first < 0x80 {
		return first, at + 2
	}
	count := first & 0x7f
	if count < 1 || count > 4 || at + 2 + count > data.len || data[at + 2] == 0 {
		return error('the ticket has a length that is none')
	}
	mut length := u32(0)
	for i in 0 .. count {
		length = length << 8 | u32(data[at + 2 + i])
	}
	if length < 0x80 {
		return error('the ticket has a length written too long')
	}
	return int(length), at + 2 + count
}

// One sequence that is the whole file and begins with the name IM4M.
fn check_ticket(ticket []u8) ! {
	if ticket.len == 0 || ticket.len > ticket_limit || ticket[0] != 0x30 {
		return error('the ticket is not a manifest')
	}
	length, content := element(ticket, 0)!
	if content + length != ticket.len {
		return error('the ticket is not one manifest and nothing else')
	}
	if content >= ticket.len || ticket[content] != 0x16 {
		return error('the ticket is not a manifest')
	}
	name, at := element(ticket, content)!
	if name != 4 || at + 4 > ticket.len || ticket[at..at + 4].bytestr() != 'IM4M' {
		return error('the ticket is not a manifest')
	}
}

// The entries of the image, each inside of it.
fn check_image(image []u8) ! {
	if image.len < header_bytes || image.len > image_limit {
		return error('the image is too short or too long')
	}
	if image[0x20..0x28].bytestr() != magic {
		return error('the image is not a firmware table')
	}
	count := int(little(image, 0x28))
	if count < 1 || count > 256 || header_bytes + 16 * count > image.len {
		return error('the image has no table of entries')
	}
	mut names := map[string]bool{}
	for i in 0 .. count {
		at := header_bytes + 16 * i
		offset := u64(little(image, at + 4))
		length := u64(little(image, at + 8))
		if offset + length > u64(image.len) {
			return error('entry ${i} of the image lies outside of it')
		}
		names[image[at..at + 4].bytestr()] = true
	}
	// What the driver hands to the chip by name.
	if '2ftb' !in names {
		return error('the image has no second table')
	}
}

// The image with the ticket behind it.
pub fn personalize(image []u8, ticket []u8) ![]u8 {
	check_image(image)!
	for c in image[0x10..0x18] {
		if c != 0 {
			return error('the image has a ticket already')
		}
	}
	check_ticket(ticket)!
	if image.len + ticket.len > image_limit {
		return error('the image and the ticket are too long')
	}
	mut out := []u8{cap: image.len + ticket.len}
	out << image
	out << ticket
	put(mut out, 0x10, u32(image.len))
	put(mut out, 0x14, u32(ticket.len))
	return out
}
