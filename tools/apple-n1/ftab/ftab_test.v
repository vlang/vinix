// SPDX-License-Identifier: GPL-2.0-only
module ftab

fn image() []u8 {
	mut data := []u8{len: 0x100}
	for i, c in 'rkosftab'.bytes() {
		data[0x20 + i] = c
	}
	put(mut data, 0x28, 2)
	for i, name in ['aciw', '2ftb'] {
		for j, c in name.bytes() {
			data[0x30 + 16 * i + j] = c
		}
		put(mut data, 0x34 + 16 * i, u32(0x80 + 0x40 * i))
		put(mut data, 0x38 + 16 * i, 0x40)
	}
	return data
}

fn ticket(extra int) []u8 {
	mut content := [u8(0x16), 4]
	content << 'IM4M'.bytes()
	content << []u8{len: extra, init: 0x5a}
	mut out := [u8(0x30)]
	if content.len < 0x80 {
		out << u8(content.len)
	} else {
		out << [u8(0x82), u8(content.len >> 8), u8(content.len)]
	}
	out << content
	return out
}

fn refused(data []u8, manifest []u8) bool {
	personalize(data, manifest) or { return true }
	return false
}

fn test_the_ticket_goes_behind_the_image_and_into_its_header() {
	for extra in [0, 100, 300] {
		source := image()
		manifest := ticket(extra)
		out := personalize(source, manifest)!
		assert out.len == source.len + manifest.len
		assert little(out, 0x10) == u32(source.len)
		assert little(out, 0x14) == u32(manifest.len)
		assert out[source.len..] == manifest
		for i, c in source {
			assert out[i] == c || (i >= 0x10 && i < 0x18)
		}
		assert source[0x10..0x18] == []u8{len: 8}
		// One that has it is left alone.
		assert refused(out, manifest)
	}
}

fn test_what_is_no_image_is_refused() {
	assert refused([]u8{len: 0x20}, ticket(0))
	mut data := image()
	data[0x20] = `x`
	assert refused(data, ticket(0))
	data = image()
	put(mut data, 0x28, 0)
	assert refused(data, ticket(0))
	data = image()
	put(mut data, 0x28, 257)
	assert refused(data, ticket(0))
	data = image()
	put(mut data, 0x38, 0x81)
	assert refused(data, ticket(0))
	data = image()
	put(mut data, 0x44, 0xffffffff)
	put(mut data, 0x48, 2)
	assert refused(data, ticket(0))
	data = image()
	data[0x40] = `3`
	assert refused(data, ticket(0))
}

fn test_what_is_no_ticket_is_refused() {
	good := ticket(300)
	assert refused(image(), [])
	assert refused(image(), good[..good.len - 1])
	mut longer := good.clone()
	longer << u8(0)
	assert refused(image(), longer)
	for at in [0, 1, 4, 6] {
		mut bad := good.clone()
		bad[at] ^= 0xff
		assert refused(image(), bad)
	}
	// A length that says it has more bytes than there are.
	assert refused(image(), [u8(0x30), 0x84, 1])
	assert refused(image(), [u8(0x30), 0x81, 0x7f])
}

fn test_models() {
	for name in ['j716c', 'j714s', 'j813', 'k114s', 'j873g'] {
		assert valid_model(name)
	}
	for name in ['', 'j', 'j716C', 'j71c6', '../j716c', 'x716', 'j716c/', 'jjj'] {
		assert !valid_model(name)
	}
	assert ticket_name('j716c') == 'centauri.j716cap.im4m'
	assert firmware_name('j716c') == 'apple/centauri/j716c-ftab.bin'
}
