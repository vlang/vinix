// SPDX-License-Identifier: GPL-2.0-or-later
module muslprovenance

import crypto.sha256
import json2

pub const receipt_path = '/usr/share/vinix/provenance/musl.json'
pub const copyright_path = '/usr/share/licenses/musl/COPYRIGHT'
pub const max_receipt_bytes = 16 * 1024

pub struct Source {
pub:
	version          string @[required]
	alpine_package   string @[required]
	archive_url      string @[required]
	archive_sha256   string @[required]
	copyright_sha256 string @[required]
}

pub struct Patch {
pub:
	name   string @[required]
	sha256 string @[required]
}

pub struct Receipt {
pub:
	format        int     @[required]
	architecture  string  @[required]
	source        Source  @[required]
	patches       []Patch @[required]
	retention     bool    @[required]
	max_page_size i64     @[required]
	loader_sha256 string  @[required]
}

pub struct Layer {
pub:
	receipt_sha256 string
	receipt        Receipt
}

pub fn pinned_source(version string) !Source {
	return match version {
		'1.2.5' {
			Source{
				version: version
				alpine_package: 'musl-1.2.5-r11'
				archive_url: 'https://musl.libc.org/releases/musl-1.2.5.tar.gz'
				archive_sha256: 'a9a118bbe84d8764da0ea0d28b3ab3fae8477fc7e4085d90102b8596fc7c75e4'
				copyright_sha256: 'f9bc4423732350eb0b3f7ed7e91d530298476f8fec0c6c427a1c04ade22655af'
			}
		}
		'1.2.6' {
			Source{
				version: version
				alpine_package: 'musl-1.2.6-r2'
				archive_url: 'https://musl.libc.org/releases/musl-1.2.6.tar.gz'
				archive_sha256: 'd585fd3b613c66151fc3249e8ed44f77020cb5e6c1e635a616d3f9f82460512a'
				copyright_sha256: 'b870108ec5e7790e9f9919064f1b9421d62d5f9b0e6c230c6adf7ea2da62e97b'
			}
		}
		else { return error('unsupported musl release') }
	}
}

pub fn loader_name(architecture string) string {
	return 'ld-musl-${architecture}.so.1'
}

pub fn loader_path(architecture string) string {
	return '/lib/' + loader_name(architecture)
}

pub fn alias_path(architecture string) string {
	return '/lib/libc.musl-${architecture}.so.1'
}

fn valid_digest(digest string) bool {
	return digest.len == 64 && digest.bytes().all((it >= `0` && it <= `9`) || (it >= `a` && it <= `f`))
}

pub fn encode(receipt Receipt) !string {
	if receipt.format != 1 || receipt.architecture !in ['aarch64', 'x86_64']!
		|| receipt.source != pinned_source(receipt.source.version)!
		|| !valid_digest(receipt.loader_sha256) {
		return error('invalid musl provenance identity')
	}
	page := receipt.max_page_size
	if page != 0 && (page < 4096 || (page & (page - 1)) != 0) {
		return error('invalid musl provenance page size')
	}
	mut names := map[string]bool{}
	for patch in receipt.patches {
		if patch.name in ['', '.', '..']! || patch.name.contains('/') || patch.name.contains('\x00')
			|| !valid_digest(patch.sha256) || patch.name in names {
			return error('invalid or duplicate musl provenance patch')
		}
		names[patch.name] = true
	}
	if 'malloc-retain.patch' !in names {
		return error('musl provenance is missing the Vinix allocator patch')
	}
	text := json2.encode(receipt) + '\n'
	if text.len > max_receipt_bytes { return error('oversized musl provenance receipt') }
	return text
}

pub fn match_image(text string, architecture string, files map[string]string, links map[string]string) !Layer {
	if text.len == 0 || text.len > max_receipt_bytes { return error('invalid musl receipt size') }
	receipt := json2.decode[Receipt](text)!
	if text != encode(receipt)! || receipt.architecture != architecture {
		return error('incorrect architecture or encoding in musl provenance receipt')
	}
	if files[loader_path(architecture)] != receipt.loader_sha256 {
		return error('musl loader differs from its provenance receipt')
	}
	if files[copyright_path] != receipt.source.copyright_sha256 {
		return error('musl copyright notice differs from its provenance receipt')
	}
	if links[alias_path(architecture)] != loader_name(architecture) {
		return error('musl loader alias differs from its provenance receipt')
	}
	return Layer{sha256.hexhash(text), receipt}
}
