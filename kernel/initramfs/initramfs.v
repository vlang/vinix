@[has_globals]
module initramfs

import lib
import limine
import fs
import stat
import memory

struct USTARHeader {
	name       [100]u8
	mode       [8]u8
	uid        [8]u8
	gid        [8]u8
	size       [12]u8
	mtime      [12]u8
	checksum   [8]u8
	filetype   u8
	link_name  [100]u8
	signature  [6]u8
	version    [2]u8
	owner      [32]u8
	group      [32]u8
	device_maj [8]u8
	device_min [8]u8
	prefix     [155]u8
}

enum USTARFileType {
	regular_file  = 0x30
	hard_link     = 0x31
	sym_link      = 0x32
	char_dev      = 0x33
	block_dev     = 0x34
	directory     = 0x35
	fifo          = 0x36
	gnu_long_path = 0x4c
}

fn octal_to_int(s string) u64 {
	mut ret := u64(0)
	for c in s {
		if c < `0` || c > `7` {
			break
		}
		ret *= 8
		ret += u64(c) - 0x30
	}
	return ret
}

// USTAR fields fill their complete fixed-width array when a value is exactly
// as long as the field, in which case there is no trailing NUL. tos2() would
// then continue into the following field (a 100-byte name became
// "name0000644" by reading its mode), so every header string must be bounded.
fn ustar_field_string(field &u8, capacity int) string {
	mut length := 0
	unsafe {
		for length < capacity && field[length] != 0 {
			length++
		}
		return tos(field, length)
	}
}

@[_linker_section: '.requests']
@[cinit]
__global (
	volatile module_req = limine.LimineModuleRequest{
		response: unsafe { nil }
	}
)

__global (
	// Set while the image is unpacked onto a disk for sysdisk. Its id entry
	// is then left for the installer to write once everything else is there.
	installing bool
	retain_source_marker bool
	// While an image is unpacked over an installed system to update it, the
	// entries under this directory that the system already has are left as
	// they are: the user's own files outlive the image they came with.
	keep_existing_under string
)

fn uart_puts(s string) {
	for c in s {
		uart_putc(c)
	}
}

fn uart_put_hex(v u64) {
	hex := '0123456789abcdef'
	for i := 60; i >= 0; i -= 4 {
		uart_putc(hex[int((v >> u64(i)) & 0xf)])
	}
}

fn uart_put_dec(n u64) {
	if n == 0 {
		uart_putc(`0`)
		return
	}
	mut buf := [20]u8{}
	mut i := 0
	mut v := n
	for v > 0 {
		buf[i] = u8(v % 10) + `0`
		v /= 10
		i++
	}
	for i > 0 {
		i--
		uart_putc(buf[i])
	}
}

// Check USTAR signature without allocating memory
fn check_ustar(hdr &USTARHeader) bool {
	return unsafe {
		hdr.signature[0] == `u` && hdr.signature[1] == `s` && hdr.signature[2] == `t`
			&& hdr.signature[3] == `a` && hdr.signature[4] == `r`
	}
}

// True when tmpfs files were left reading straight from the archive, which must
// then stay where it is for good.
@[manualfree]
fn unpack(initramfs_begin voidptr, initramfs_size u64, module_index u64) bool {
	C.kprintf(c'initramfs: Module:  %llu\n', u64(module_index + 1))
	C.kprintf(c'initramfs: Address: 0x%llx\n', u64(initramfs_begin))
	C.kprintf(c'initramfs: Size:    %llu\n', u64(u32(initramfs_size)))

	uart_puts('initramfs: Unpacking...\n')

	mut entry_count := u64(0)
	mut borrowed := false
	mut name_override := ''
	mut current_header := &USTARHeader(unsafe { nil })
	unsafe {
		current_header = &USTARHeader(initramfs_begin)
	}
	initramfs_end := u64(initramfs_begin) + initramfs_size

	for {
		// Bounds check
		if u64(current_header) >= initramfs_end {
			uart_puts('initramfs: past end of data\n')
			break
		}

		uart_putc(`>`)

		// Check signature without V string allocation
		if !check_ustar(current_header) {
			uart_puts('initramfs: no ustar sig at 0x')
			uart_put_hex(u64(current_header))
			uart_putc(`\n`)
			break
		}

		entry_count++
		uart_putc(`+`)

		name := if name_override == '' {
			ustar_field_string(&current_header.name[0], current_header.name.len)
		} else {
			name_override
		}

		// Prefix support for USTAR (paths >100 chars split into prefix + name)
		mut full_name := name
		mut joined := false
		prefix := ustar_field_string(&current_header.prefix[0], current_header.prefix.len)
		if prefix.len > 0 && name_override == '' {
			// Freed after the entry: the filesystem copies what it keeps.
			full_name = '${prefix}/${name}' @[freed]
			joined = true
		}

		link_name := ustar_field_string(&current_header.link_name[0], current_header.link_name.len)
		size := octal_to_int(ustar_field_string(&current_header.size[0], current_header.size.len))
		mut mode := octal_to_int(ustar_field_string(&current_header.mode[0], current_header.mode.len))

		// Debug: print first 20 and every 200th entry
		if entry_count <= 20 || entry_count % 200 == 0 {
			uart_puts(' [')
			uart_put_dec(entry_count)
			uart_puts('] ')
			uart_puts(full_name)
			uart_puts(' sz=')
			uart_put_dec(size)
			uart_putc(`\n`)
		}

		name_override = ''
		if full_name == './' {
			unsafe {
				goto next
			}
		}

		if installing {
			if retain_source_marker && (full_name == './.vinix-source-image-id'
				|| full_name == '.vinix-source-image-id') {
				unsafe { goto next }
			}
			if full_name == './.vinix-image-id' || full_name == '.vinix-image-id' {
				if !retain_source_marker || module_index != 0 || size == 0 || size > 256
					|| u64(current_header) + 512 + size > initramfs_end
					|| current_header.filetype != u8(USTARFileType.regular_file) {
					unsafe { goto next }
				}
				if joined {
					unsafe { full_name.free() }
					joined = false
				}
				full_name = '.vinix-source-image-id'
				mode = 0o644
			}
			if keep_existing_under.len > 0 {
				if kept_by_update(full_name) {
					unsafe {
						goto next
					}
				}
				if !clear_for_update(full_name, current_header.filetype, link_name) {
					unsafe {
						goto next
					}
				}
			}
		}

		match unsafe { USTARFileType(current_header.filetype) } {
			.gnu_long_path {
				if size >= 65536 {
					panic('initramfs: long file name exceeds 65536 characters.')
				}
				name_override = unsafe { tos(voidptr(u64(current_header) + 512), int(size)) }
			}
			.directory {
				fs.create(vfs_root, full_name, u32(mode | stat.ifdir)) or {}
			}
			.regular_file {
				// A name that is already there is not a failure. An archive
				// built by appending one staging tree to another repeats
				// whatever both supply, and the last copy is the one meant to
				// win — the same as unpacking the tar with any other tool.
				// This used to take the whole kernel down before init ran.
				mut new_node := fs.create(vfs_root, full_name, u32(mode | stat.ifreg)) or {
					fs.get_node(vfs_root, full_name, false) or {
						uart_puts('initramfs: FAIL create ')
						uart_puts(full_name)
						uart_putc(`\n`)
						panic('initramfs: failed to create file ${full_name}')
					}
				}
				mut new_resource := new_node.resource
				// Overwrite only what is already a plain file. A name that
				// arrives as a file over something that is not one — a
				// directory the earlier tree put there — is left alone.
				if stat.isreg(new_resource.stat.mode) {
					buf := voidptr(u64(current_header) + 512)
					// The archive, Limine module memory or the pages a
					// compressed module was inflated into, stays reserved and
					// mapped.  Let tmpfs read straight from it until a process
					// modifies the file, instead of duplicating the entire root
					// filesystem while the archive is still resident.
					if fs.tmpfs_borrow_storage(mut new_resource, buf, size) {
						borrowed = true
					} else {
						// Keep the generic path for a regular file supplied by some
						// other root filesystem implementation.
						new_resource.grow(unsafe { nil }, size) or {}
						if !write_archive_file(mut new_resource, buf, size) {
							panic('initramfs: failed to write file ${full_name}')
						}
					}
				}
			}
			.hard_link {
				fs.link(vfs_root, link_name, full_name) or {}
			}
			.sym_link {
				fs.symlink(vfs_root, link_name, full_name) or {}
			}
			else {}
		}

		uart_putc(`!`)

		next:
		if joined {
			unsafe { full_name.free() }
		}
		current_header = unsafe {
			&USTARHeader(uint(current_header) + uint(512) + uint(lib.align_up(size, 512)))
		}
	}

	uart_puts('initramfs: Done (')
	uart_put_dec(entry_count)
	uart_puts(' entries)\n')
	return borrowed
}

@[manualfree]
pub fn initialise() {
	unpack_modules(0)
}

// Unpack the image onto a disk that is now the root, for sysdisk: onto a
// blank volume, or over a system installed from an earlier image, leaving the
// entries under `keep` (the user's home; '' for none) that it already has.
// The image's own /.vinix-image-id is left out; the installer writes it last.
@[manualfree]
pub fn install(keep string) {
	installing = true
	keep_existing_under = keep
	unpack_modules(0)
	installing = false
	keep_existing_under = ''
}

// On prepared ext2 the installer writes a GPT slot marker at the original
// path. Keep the selected ISO's exact bytes at a separate, reserved path.
pub fn install_prepared_ext2() {
	retain_source_marker = true
	install('')
	retain_source_marker = false
}

// Whether an entry of the image is one an update keeps: something below the
// kept directory that the installed system already has. The directory itself
// is not an entry to skip; its contents are decided one by one.
fn kept_by_update(name string) bool {
	start := if name.starts_with('./') { 2 } else { 0 }
	prefix := keep_existing_under
	if name.len <= start + prefix.len + 1 || name[start + prefix.len] != `/` {
		return false
	}
	for i in 0 .. prefix.len {
		if name[start + i] != prefix[i] {
			return false
		}
	}
	if _ := fs.get_node(vfs_root, name, false) {
		return true
	}
	return false
}

// Make way for an entry of the image that an update cannot simply write over
// what the installed system has there: a file where there is something else,
// a symlink that now points elsewhere, a hard link to another file. A
// directory is never removed; what is in it is decided entry by entry. False
// when what is there could not be removed, and the entry is to be skipped: an
// ext2 unlink can fail having half happened, and the name then leads to an
// inode that is no longer there to write.
fn clear_for_update(name string, filetype u8, link_name string) bool {
	existing := fs.get_node(vfs_root, name, false) or { return true }
	if existing.resource == unsafe { nil } || stat.isdir(existing.resource.stat.mode) {
		return true
	}
	// Only what is on the disk itself: not the device nodes and processes
	// of the /dev and /proc carried over onto it.
	if voidptr(existing.filesystem) != voidptr(vfs_root.filesystem) {
		return true
	}
	mode := existing.resource.stat.mode
	match unsafe { USTARFileType(filetype) } {
		.regular_file {
			// Written over in place, unless another name shares the file:
			// a hard link in the old image need not be one in the new.
			if stat.isreg(mode) && existing.resource.stat.nlink <= 1 {
				return true
			}
		}
		.sym_link {
			if stat.islnk(mode) && existing.symlink_target == link_name {
				return true
			}
		}
		.hard_link {
			target := fs.get_node(vfs_root, link_name, false) or { return true }
			if target.resource != unsafe { nil } && target.resource.stat.ino == existing.resource.stat.ino {
				return true
			}
		}
		else {
			return true
		}
	}
	fs.unlink(vfs_root, name, false) or { return false }
	return true
}

// The image's identity: the contents of its /.vinix-image-id, or '' when it
// has none. Only the archive's headers are read, which takes a moment where
// unpacking takes seconds. A system installed on a disk from this image keeps
// the same file, which is how a boot tells whether the disk is up to date.
pub fn image_id() string {
	if module_req.response == unsafe { nil } || module_req.response.module_count < 1 {
		return ''
	}
	image := unsafe { module_req.response.modules[0] }
	if image == unsafe { nil } || image.size < 512 {
		return ''
	}
	if !is_gzip(&u8(image.address), image.size) {
		return archive_image_id(image.address, image.size)
	}
	id := gzip_image_id(&u8(image.address), image.size)
	if id.len > 0 {
		return id
	}
	// A compressed image without the header comment: inflate it to look.
	archive := module_archive(0)
	defer {
		archive.release()
	}
	return archive_image_id(archive.address, archive.size)
}

// The id in the archive's own /.vinix-image-id entry, or empty.
fn archive_image_id(address voidptr, archive_size u64) string {
	end := u64(address) + archive_size
	mut header := unsafe { &USTARHeader(address) }
	for u64(header) + 512 <= end && check_ustar(header) {
		size := octal_to_int(ustar_field_string(&header.size[0], header.size.len))
		name := ustar_field_string(&header.name[0], header.name.len)
		if header.filetype == u8(USTARFileType.regular_file)
			&& (name == './.vinix-image-id' || name == '.vinix-image-id')
			&& u64(header) + 512 + size <= end && size > 0 && size < 256 {
			text := unsafe { &u8(u64(header) + 512) }
			mut length := int(size)
			for length > 0 && unsafe { text[length - 1] } <= ` ` {
				length--
			}
			return unsafe { tos(text, length) }.clone()
		}
		header = unsafe { &USTARHeader(uint(header) + uint(512) + uint(lib.align_up(size, 512))) }
	}
	return ''
}

// Unpack every module except the first. The first is the system image, which a
// machine booted from its disk already has installed; the ones after it are the
// small per-run overlays the runner injects -- the package frontend and its
// configuration among them -- and those still have to be applied, or a disk
// root would silently lose them.
@[manualfree]
pub fn initialise_overlays() {
	if module_req.response == unsafe { nil } || module_req.response.module_count < 2 {
		return
	}
	unpack_modules(1)
}

pub fn has_system_archive() bool {
	return module_req.response != unsafe { nil } && module_req.response.module_count > 0
}

@[manualfree]
fn unpack_modules(first u64) {
	if module_req.response == unsafe { nil } {
		panic('Modules bootloader response missing')
	}

	if module_req.response.module_count < 1 {
		panic('No initramfs')
	}

	for module_index := first; module_index < module_req.response.module_count; module_index++ {
		if is_disk_boot_module(unsafe { module_req.response.modules[module_index] }) {
			continue
		}
		archive := module_archive(module_index)
		// An inflated archive that tmpfs reads from is kept; one copied onto
		// a disk is given back.
		if !unpack(archive.address, archive.size, module_index) {
			archive.release()
		}
	}
}

fn is_disk_boot_module(file &limine.LimineFile) bool {
	return file != unsafe { nil } && file.cmdline != unsafe { nil }
		&& unsafe { cstring_to_vstring(file.cmdline) } == 'vinix-install-disk'
}

// The ISO's disk boot files travel as a separate module. Check its size
// before inflation and leave its lifetime with the installer.
pub fn disk_boot_archive(expected_size u64) ?Archive {
	if module_req.response == unsafe { nil } {
		return none
	}
	for index in u64(1) .. module_req.response.module_count {
		file := unsafe { module_req.response.modules[index] }
		if !is_disk_boot_module(file) {
			continue
		}
		data := &u8(file.address)
		member := gzip_member(data, file.size) or { return none }
		if member.size != expected_size {
			return none
		}
		return module_archive(index)
	}
	return none
}

// A module's tar archive: the bootloader's bytes, or, for a gzip-compressed
// module (a release ISO's image), the archive inflated into pages of its own,
// which release() gives back unless tmpfs files still read from it.
pub struct Archive {
pub:
	address  voidptr
	size     u64
mut:
	physical voidptr
	pages    u64
}

pub fn (archive Archive) release() {
	if archive.pages != 0 {
		memory.pmm_free(archive.physical, archive.pages)
	}
}

@[manualfree]
fn module_archive(module_index u64) Archive {
	archive_module := unsafe { module_req.response.modules[module_index] }
	if archive_module == unsafe { nil } {
		panic('Invalid initramfs module')
	}
	data := &u8(archive_module.address)
	size := archive_module.size
	if !is_gzip(data, size) {
		// A tar archive is at least one 512-byte header. A compressed one can
		// be far smaller (an image of empty directories gzips to a few hundred
		// bytes); its inflated size is checked below instead.
		if size < 512 {
			panic('Invalid initramfs module')
		}
		return Archive{
			address: archive_module.address
			size:    size
		}
	}
	member := gzip_member(data, size) or { panic('initramfs: malformed gzip module') }
	if member.size < 512 {
		panic('initramfs: the compressed module holds no archive')
	}
	uart_puts('initramfs: inflating ')
	uart_put_dec(size)
	uart_puts(' bytes into ')
	uart_put_dec(member.size)
	uart_putc(`\n`)
	pages := lib.div_roundup(member.size, page_size)
	physical := memory.pmm_alloc_nozero_fallible(pages)
	if physical == unsafe { nil } {
		panic('initramfs: not enough memory to inflate the image')
	}
	output := unsafe { &u8(u64(physical) + higher_half) }
	mut inflater := &Inflater{}
	ok := inflater.gunzip(data, size, member, output)
	unsafe { free(inflater) }
	if !ok {
		memory.pmm_free(physical, pages)
		panic('initramfs: the compressed image is corrupt')
	}
	return Archive{
		address:  voidptr(output)
		size:     member.size
		physical: physical
		pages:    pages
	}
}

// The image id a release ISO's scripts put in its gzip header's comment, as
// `vinix-image-id=<id>`, so that a machine booting its installed system does
// not inflate the whole image to learn it. Empty when there is none.
fn gzip_image_id(data &u8, size u64) string {
	member := gzip_member(data, size) or { return '' }
	prefix := 'vinix-image-id='
	if member.comment_length <= u64(prefix.len) || member.comment_length > 256 {
		return ''
	}
	comment := unsafe { tos(&u8(u64(data) + member.comment_offset), int(member.comment_length)) }
	if !comment.starts_with(prefix) {
		return ''
	}
	return unsafe {
		tos(&u8(u64(data) + member.comment_offset + u64(prefix.len)), int(member.comment_length) - prefix.len)
	}.clone()
}
