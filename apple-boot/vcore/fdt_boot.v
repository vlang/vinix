// SPDX-License-Identifier: GPL-2.0-or-later
@[translated]
module applecore

fn C.enter_fdt_kernel(entry u64, stack u64, sctlr u64, mair u64, tcr u64, ttbr0 u64, ttbr1 u64)
fn C.fdt_mmio_read32(address u64) u32
fn C.fdt_store_barrier()

const fdt_boot_hhdm = u64(0xffff000000000000)
const fdt_boot_workspace = u64(96 * 1024 * 1024)
const fdt_boot_page_mask = u64(0x3fff)

__global fdt_boot_info Fdt_boot_info
__global fdt_boot_memmap Memmap

fn fdt_boot_video(info &Fdt_boot_info) Boot_video {
	unsafe {
		mut video := info.video
		if video.depth == 0 && info.bluejay {
			// Google's stock Bluejay DT has no simple-framebuffer node.
			video = Boot_video{
				base:    0xfac00000
				display: 1080 * 2400 * 4
				width:   1080
				height:  2400
				stride:  1080 * 4
				depth:   32
			}
		}
		if video.base == 0 && info.video_region != 0 {
			for i := u32(0); i < info.carveout_cnt; i++ {
				range := info.carveouts[i]
				if range.phandle == info.video_region {
					video.base = range.base
					video.display = range.size
					break
				}
			}
		}
		if video.base == 0 || video.base & fdt_boot_page_mask != 0 || video.depth != 32
			|| video.width == 0 || video.width > 8192 || video.height == 0 || video.height > 8192
			|| video.stride & 3 != 0 || video.stride < video.width * 4 || video.stride > 32768
			|| video.stride * video.height > video.display {
			return Boot_video{}
		}
		return video
	}
}

fn fdt_boot_in_ram(info &Fdt_boot_info, start u64, end u64) bool {
	unsafe {
		for index := u32(0); index < info.ram.count; index++ {
			bank := info.ram.ranges[index]
			if start >= bank.base && end <= bank.end {
				return true
			}
		}
	}
	return false
}

fn fdt_boot_workspace_base(info &Fdt_boot_info) u64 {
	unsafe {
		for index := u32(0); index < info.ram.count; index++ {
			bank := info.ram.ranges[index]
			// Bluejay's firmware leaves various devices running in low DRAM.
			// Use the high banks that ABL explicitly exposes as general RAM.
			if info.bluejay && bank.base < 0x100000000 {
				continue
			}
			mut base := align_up(bank.base, 2097152)
			for pos := u32(0); pos < info.reserved.count; pos++ {
				range := info.reserved.ranges[pos]
				if range.end <= base {
					continue
				}
				if base + fdt_boot_workspace <= range.base {
					break
				}
				base = align_up(range.end, 2097152)
			}
			if base + fdt_boot_workspace <= bank.end {
				return base
			}
		}
	}
	return 0
}

fn fdt_boot_payload_ok(payload &Payload_header, bytes u64) bool {
	unsafe {
		return bytes >= sizeof(Payload_header) && memcmp(&payload.magic[0], c'VNXAPPL1', 8) == 0
			&& u64(payload.header_bytes) == sizeof(Payload_header) && payload.total_bytes == bytes
			&& payload.kernel_offset >= sizeof(Payload_header) && payload.kernel_offset <= bytes
			&& payload.kernel_bytes <= bytes - payload.kernel_offset
			&& payload.initramfs_offset <= bytes && payload.initramfs_bytes <= bytes - payload.initramfs_offset
			&& payload.cmdline_offset < bytes
			&& payload.cmdline_bytes < bytes - payload.cmdline_offset
			&& (&u8(payload))[payload.cmdline_offset + payload.cmdline_bytes] == 0
	}
}

fn fdt_boot_prepare_bluejay() {
	// Stop ABL's cluster watchdogs using the Samsung WTCON stop bits.
	for address := u64(0x10060000); address <= 0x10070000; address += 0x10000 {
		value := C.fdt_mmio_read32(address)
		C.apple_mmio_write32(address, value & ~u32(0x25))
	}
}

fn fdt_boot_enable_bluejay_scanout() {
	// ABL masks the command-mode trigger. Restore the DECON0 trigger used by
	// postmarketOS while leaving the firmware's panel and DMA setup in place.
	C.fdt_store_barrier()
	C.apple_mmio_write32(0x1c300030, 0x3061)
	C.fdt_store_barrier()
}

@[export: 'fdt_loader_main']
pub fn fdt_loader_main(dtb_address u64, image_base u64) {
	unsafe {
		info := &fdt_boot_info
		if !fdt_boot_scan(&u8(usize(dtb_address)), info) {
			loader_fail(0x101, dtb_address)
		}
		if info.bluejay {
			fdt_boot_prepare_bluejay()
		}

		image_bytes := load_le64(voidptr(usize(image_base + 16)))
		payload := &Payload_header(&C.loader_end[0])
		payload_base := u64(usize(payload))
		loader_bytes := payload_base - image_base
		image_end := image_base + image_bytes
		if image_bytes <= loader_bytes || image_end <= image_base || image_end > fdt_boot_pa_limit
			|| !fdt_boot_in_ram(info, image_base, image_end)
			|| !fdt_boot_payload_ok(payload, image_bytes - loader_bytes) {
			loader_fail(0x301, image_bytes)
		}

		video := fdt_boot_video(info)
		fb_end := align_up(video.base + video.stride * video.height, 16384)
		if video.base != 0 {
			if (video.base < image_end && fb_end > image_base)
				|| (video.base < dtb_address + info.bytes && fb_end > dtb_address)
				|| (info.bluejay && !fdt_boot_in_ram(info, video.base, fb_end)) {
				loader_fail(0x102, video.base)
			}
			console_init(&video)
			console_stage(0)
			if info.bluejay {
				fdt_boot_enable_bluejay_scanout()
			}
			add_reserved(&info.reserved, video.base, fb_end, 0, fdt_boot_pa_limit)
		}
		add_reserved(&info.reserved, image_base, image_end, 0, fdt_boot_pa_limit)
		add_reserved(&info.reserved, dtb_address, dtb_address + info.bytes, 0, fdt_boot_pa_limit)
		if info.initrd_start != 0 && info.initrd_end > info.initrd_start && info.initrd_end <= fdt_boot_pa_limit {
			add_reserved(&info.reserved, info.initrd_start, info.initrd_end, 0, fdt_boot_pa_limit)
		}
		console_stage(1)

		window := fdt_boot_workspace_base(info)
		if window == 0 {
			loader_fail(0x504, fdt_boot_workspace)
		}
		allocator := Allocator{
			start: window
			next:  window
			end:   window + fdt_boot_workspace
		}
		kernel := Loaded_kernel{}
		kernel_file := payload_base + payload.kernel_offset
		if load_elf(&u8(usize(kernel_file)), payload.kernel_bytes, &allocator, &kernel) != 0 {
			loader_fail(0x302, payload.kernel_bytes)
		}
		dtb := alloc_pages(&allocator, info.bytes, 16384)
		memcpy(voidptr(usize(dtb)), voidptr(usize(dtb_address)), usize(info.bytes))
		stack := alloc_zeroed(&allocator, 262144, 16384)
		console_stage(3)

		// The kernel preserves the loader's stack, DTB and response arena
		// across its page-table switch. Exclude all other firmware carveouts.
		add_reserved(&info.reserved, window, allocator.end, 0, fdt_boot_pa_limit)
		map_ := &fdt_boot_memmap
		for index := u32(0); index < info.ram.count; index++ {
			bank := info.ram.ranges[index]
			if !info.bluejay || bank.base >= 0x100000000 {
				memmap_add(map_, bank.base, bank.end, 0, &info.reserved)
			}
		}
		insert(map_, image_base & ~fdt_boot_page_mask, align_up(image_end, 16384), 6)
		insert(map_, window, kernel.phys_base, 5)
		insert(map_, kernel.phys_base, kernel.phys_base + kernel.bytes, 6)
		insert(map_, kernel.phys_base + kernel.bytes, allocator.end, 5)
		if video.base != 0 {
			insert(map_, video.base, fb_end, 7)
		}
		console_stage(5)

		kernel_map := Pagemap{}
		identity := Pagemap{}
		pagemap_init(&kernel_map, &allocator)
		pagemap_init(&identity, &allocator)
		for index := u32(0); index < map_.count; index++ {
			entry := map_.entries[index]
			map_range(&kernel_map, fdt_boot_hhdm + entry.base, entry.base, entry.length,
				u32(if entry.type_ == 7 { 1 } else { 0 }), 1)
		}
		for index := u32(0); index < kernel.segment_count; index++ {
			segment := kernel.segments[index]
			virt := segment.virt & ~u64(4095)
			end := align_up(segment.virt + segment.bytes, 4096)
			map_range(&kernel_map, virt, kernel.phys_base + virt - kernel.virt_base,
				end - virt, 0, segment.flags)
		}
		start := image_base & ~u64(4095)
		map_range(&identity, start, start, align_up(payload_base, 4096) - start, 0, 3)
		console_stage(6)

		inputs := Limine_inputs{
			kernel:            &kernel
			kernel_file_phys:  kernel_file
			kernel_file_bytes: payload.kernel_bytes
			initramfs_phys:    payload_base + payload.initramfs_offset
			initramfs_bytes:   payload.initramfs_bytes
			cmdline:           &char(usize(payload_base + payload.cmdline_offset))
			dtb_phys:          dtb
			video:             &video
			memmap:            &map_.entries[0]
			memmap_count:      map_.count
			boot_time:         payload.build_time
			loader_name:       c'Vinix ARM64 FDT loader'
		}
		_ = limine_answer(&inputs, &allocator)
		console_stage(7)
		C.fdt_store_barrier()
		C.enter_fdt_kernel(kernel.entry, stack + 262144 + fdt_boot_hhdm, 0x30d01805,
			0x000444ff, tcr_value(), identity.root, kernel_map.root)
	}
}
