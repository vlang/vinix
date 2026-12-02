// SPDX-License-Identifier: GPL-2.0-or-later
@[translated]
module applecore

struct Fdt_boot_property {
	data &u8
	len  u64
}

struct Fdt_boot_node {
mut:
	name       &char
	addr_cells u32
	size_cells u32
	enabled    bool
	memory     bool
	simplefb   bool
	reg        Fdt_boot_property
	format     Fdt_boot_property
	phandle    u64
	region     u64
	video      Boot_video
}

struct Fdt_boot_region {
mut:
	phandle u64
	base    u64
	size    u64
}

struct Fdt_boot_info {
mut:
	bluejay      bool
	bytes        u64
	ram          Reserved_set
	reserved     Reserved_set
	video        Boot_video
	video_region u64
	carveouts    [48]Fdt_boot_region
	carveout_cnt u32
	initrd_start u64
	initrd_end   u64
}

const fdt_boot_pa_limit = u64(1) << 48

fn fdt_read_cells(data &u8, count u32) u64 {
	unsafe {
		high := u64(load_be32(data))
		if count == 2 {
			return high << 32 | u64(load_be32(data + 4))
		}
		return high
	}
}

fn fdt_number(prop Fdt_boot_property) u64 {
	if prop.len == 4 || prop.len == 8 {
		return fdt_read_cells(prop.data, u32(prop.len / 4))
	}
	return 0
}

fn fdt_name_is(name &char, wanted &char) bool {
	unsafe {
		n := strlen(wanted)
		return strlen(name) >= n && memcmp(name, wanted, n) == 0
			&& (name[n] == 0 || name[n] == `@`)
	}
}

fn fdt_has_string(prop Fdt_boot_property, wanted &char) bool {
	unsafe {
		n := strlen(wanted)
		mut offset := u64(0)
		for offset < prop.len {
			text := &char(prop.data + offset)
			length := u64(lib_strnlen(text, usize(prop.len - offset)))
			if length == prop.len - offset {
				return false
			}
			if length == n && memcmp(text, wanted, n) == 0 {
				return true
			}
			offset += length + 1
		}
	}
	return false
}

fn fdt_boot_property(info &Fdt_boot_info, node &Fdt_boot_node, depth int, name &char, prop Fdt_boot_property) {
	unsafe {
		if strcmp(name, c'#address-cells') == 0 {
			node.addr_cells = u32(fdt_number(prop))
		} else if strcmp(name, c'#size-cells') == 0 {
			node.size_cells = u32(fdt_number(prop))
		} else if strcmp(name, c'status') == 0 {
			node.enabled = fdt_has_string(prop, c'okay') || fdt_has_string(prop, c'ok')
		} else if strcmp(name, c'compatible') == 0 {
			if depth == 0 {
				info.bluejay = fdt_has_string(prop, c'google,GS101 BLUEJAY')
					|| fdt_has_string(prop, c'google,gs101-bluejay')
			}
			node.simplefb = fdt_has_string(prop, c'simple-framebuffer')
		} else if strcmp(name, c'device_type') == 0 {
			node.memory = fdt_has_string(prop, c'memory')
		} else if strcmp(name, c'reg') == 0 {
			node.reg = prop
		} else if strcmp(name, c'phandle') == 0 || strcmp(name, c'linux,phandle') == 0 {
			node.phandle = fdt_number(prop)
		} else if strcmp(name, c'memory-region') == 0 {
			node.region = fdt_number(prop)
		} else if strcmp(name, c'width') == 0 {
			node.video.width = fdt_number(prop)
		} else if strcmp(name, c'height') == 0 {
			node.video.height = fdt_number(prop)
		} else if strcmp(name, c'stride') == 0 {
			node.video.stride = fdt_number(prop)
		} else if strcmp(name, c'format') == 0 {
			node.format = prop
		} else if depth == 1 && fdt_name_is(node.name, c'chosen') {
			if strcmp(name, c'linux,initrd-start') == 0 {
				info.initrd_start = fdt_number(prop)
			} else if strcmp(name, c'linux,initrd-end') == 0 {
				info.initrd_end = fdt_number(prop)
			}
		}
	}
}

fn fdt_boot_region(node &Fdt_boot_node, parent &Fdt_boot_node, offset u64) Fdt_boot_region {
	a := parent.addr_cells
	s := parent.size_cells
	if a == 0 || a > 2 || s == 0 || s > 2 || offset + u64(a + s) * 4 > node.reg.len {
		return Fdt_boot_region{}
	}
	base := unsafe { fdt_read_cells(node.reg.data + offset, a) }
	size := unsafe { fdt_read_cells(node.reg.data + offset + u64(a) * 4, s) }
	if base >= fdt_boot_pa_limit || size > fdt_boot_pa_limit - base {
		return Fdt_boot_region{}
	}
	return Fdt_boot_region{
		phandle: node.phandle
		base:    base
		size:    size
	}
}

fn fdt_boot_close(info &Fdt_boot_info, node &Fdt_boot_node, parent &Fdt_boot_node, depth int) {
	if !node.enabled || !parent.enabled {
		return
	}
	unsafe {
		in_ram := depth == 1 && (node.memory || fdt_name_is(node.name, c'memory'))
		is_reserved := depth == 2 && fdt_name_is(parent.name, c'reserved-memory')
		if in_ram || is_reserved {
			cells := parent.addr_cells + parent.size_cells
			if cells == 0 || cells > 4 {
				return
			}
			for offset := u64(0); offset + u64(cells) * 4 <= node.reg.len; offset += u64(cells) * 4 {
				region := fdt_boot_region(node, parent, offset)
				if region.size == 0 {
					continue
				}
				if in_ram {
					// Edge pages are available only when wholly inside a bank.
					add_reserved(&info.ram, align_up(region.base, 16384),
						(region.base + region.size) & ~u64(0x3fff), 0, fdt_boot_pa_limit)
				} else {
					add_reserved(&info.reserved, region.base, region.base + region.size, 0, fdt_boot_pa_limit)
					if offset == 0 && region.phandle != 0 && info.carveout_cnt < 48 {
						info.carveouts[info.carveout_cnt] = region
						info.carveout_cnt++
					}
				}
			}
		} else if node.simplefb && (depth == 1 || (depth == 2 && fdt_name_is(parent.name, c'chosen')))
			&& info.video.depth == 0 && (fdt_has_string(node.format, c'a8r8g8b8')
			|| fdt_has_string(node.format, c'x8r8g8b8')) {
			region := fdt_boot_region(node, parent, 0)
			info.video = node.video
			info.video_region = node.region
			info.video.base = region.base
			info.video.display = region.size
			info.video.depth = 32
		}
	}
}

fn fdt_boot_scan(dtb &u8, info &Fdt_boot_info) bool {
	unsafe {
		if dtb == nil || u64(usize(dtb)) & 7 != 0 || load_be32(dtb) != 0xd00dfeed {
			return false
		}
		total := u64(load_be32(dtb + 4))
		body := u64(load_be32(dtb + 8))
		names := u64(load_be32(dtb + 12))
		reservations := u64(load_be32(dtb + 16))
		names_len := u64(load_be32(dtb + 32))
		body_len := u64(load_be32(dtb + 36))
		if total < 40 || total > 2 * 1024 * 1024 || body < 40 || names < 40 || reservations < 40
			|| body & 3 != 0 || reservations & 7 != 0 || body + body_len > total
			|| names + names_len > total || reservations + 16 > body {
			return false
		}
		info.bytes = total
		mut reservation_end := false
		for pos := reservations; pos + 16 <= body; pos += 16 {
			base := fdt_read_cells(dtb + pos, 2)
			size := fdt_read_cells(dtb + pos + 8, 2)
			if base == 0 && size == 0 {
				reservation_end = true
				break
			}
			if base >= fdt_boot_pa_limit || size > fdt_boot_pa_limit - base {
				return false
			}
			if size != 0 {
				add_reserved(&info.reserved, base, base + size, 0, fdt_boot_pa_limit)
			}
		}
		if !reservation_end {
			return false
		}

		nodes := [3]Fdt_boot_node{}
		stack := &Fdt_boot_node(&nodes[0])
		mut depth := -1
		mut root_closed := false
		end := body + body_len
		mut pos := body
		for pos + 4 <= end {
			token := load_be32(dtb + pos)
			pos += 4
			match token {
				u32(1) {
					if root_closed || depth == 63 {
						return false
					}
					name := &char(dtb + pos)
					len := u64(lib_strnlen(name, usize(end - pos)))
					if len == end - pos || (depth == -1 && len != 0) {
						return false
					}
					depth++
					if depth <= 2 {
						stack[depth] = Fdt_boot_node{
							name:       name
							enabled:    true
							addr_cells: 2
							size_cells: 1
						}
					}
					pos = align_up(pos + len + 1, 4)
				}
				u32(2) {
					if depth < 0 {
						return false
					}
					if depth > 0 && depth <= 2 {
						fdt_boot_close(info, stack + depth, stack + depth - 1, depth)
					}
					root_closed = depth == 0
					depth--
				}
				u32(3) {
					if depth < 0 || pos + 8 > end {
						return false
					}
					len := u64(load_be32(dtb + pos))
					name_off := u64(load_be32(dtb + pos + 4))
					pos += 8
					if pos + len > end || name_off >= names_len {
						return false
					}
					name := &char(dtb + names + name_off)
					if u64(lib_strnlen(name, usize(names_len - name_off))) == names_len - name_off {
						return false
					}
					if depth <= 2 {
						fdt_boot_property(info, stack + depth, depth, name, Fdt_boot_property{dtb + pos, len})
					}
					pos = align_up(pos + len, 4)
				}
				u32(4) {} // NOP
				u32(9) { return root_closed && info.ram.count != 0 }
				else { return false }
			}
		}
	}
	return false
}
