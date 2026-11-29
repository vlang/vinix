// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov

// The Apple GPU backend: AGX, from the M1's G13 to the M5's G17, through
// Vinix's Asahi DRM render node and nothing else. It opens the node, reads
// the GPU's parameters, makes one GPU address space for the process and hands
// out textures as GPU buffer objects that are mapped for the CPU and bound
// into that address space, so the CPU and the GPU see the same pixels.
//
// Commands still execute on the CPU over that shared memory
// (DeviceInfo.gpu_execution is false): the GPU kernels for fill, blend, copy,
// scale and mask come next and need the hardware to qualify them.
module gfx

#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

fn C.open(path &char, flags i32, mode ...i32) i32
fn C.close(fd i32) i32
fn C.ioctl(fd i32, request u64, arg voidptr) i32
fn C.mmap(address voidptr, length u64, protection i32, flags i32, fd i32, offset i64) voidptr
fn C.munmap(address voidptr, length u64) i32

// Linux ioctl request words: direction (1 write, 2 read), size, 'd', number.
fn drm_request(direction u32, size u64, number u32) u64 {
	return u64(direction << 30 | (u32(size) & 0x3fff) << 16 | u32(`d`) << 8 | number)
}

const ioc_write = u32(1)
const ioc_read = u32(2)
const drm_version_number = u32(0x00)
const drm_gem_close_number = u32(0x09)
// Asahi's driver commands start at DRM_COMMAND_BASE (0x40).
const asahi_get_params_number = u32(0x40)
const asahi_vm_create_number = u32(0x41)
const asahi_vm_destroy_number = u32(0x42)
const asahi_gem_create_number = u32(0x43)
const asahi_gem_mmap_offset_number = u32(0x44)
const asahi_gem_bind_number = u32(0x45)

const asahi_gem_writeback = u32(1) << 0
const asahi_gem_vm_private = u32(1) << 1
const asahi_bind_op_bind = u32(0)
const asahi_bind_op_unbind = u32(1)
const asahi_bind_read = u32(1) << 0
const asahi_bind_write = u32(1) << 1
const asahi_feat_vinix_fake_g17 = u64(1) << 63

// The process's kernel reservation inside its GPU address space, as Mesa
// makes it: at least 32 GiB at the top of the user range.
const agx_kernel_reservation = u64(32) << 30

// struct drm_version
struct DrmVersion {
mut:
	version_major      i32
	version_minor      i32
	version_patchlevel i32
	name_len           u64
	name               u64
	date_len           u64
	date               u64
	desc_len           u64
	desc               u64
}

struct DrmGemClose {
mut:
	handle u32
	pad    u32
}

// The Asahi UAPI Vinix's kernel implements for both the native G13 driver
// and the fake G17 backend (kernel/drm/ioctl/ioctl.v).
struct AsahiParamsGlobal {
mut:
	unstable_uabi_version       u32
	pad0                        u32
	feat_compat                 u64
	feat_incompat               u64
	gpu_generation              u32
	gpu_variant                 u32
	gpu_revision                u32
	chip_id                     u32
	num_dies                    u32
	num_clusters_total          u32
	num_cores_per_cluster       u32
	num_frags_per_cluster       u32
	num_gps_per_cluster         u32
	num_cores_total_active      u32
	core_masks                  [32]u64
	vm_page_size                u32
	pad1                        u32
	vm_user_start               u64
	vm_user_end                 u64
	vm_usc_start                u64
	vm_usc_end                  u64
	vm_kernel_min_size          u64
	max_syncs_per_submission    u32
	max_commands_per_submission u32
	max_commands_in_flight      u32
	max_attachments             u32
	timer_frequency_hz          u32
	min_frequency_khz           u32
	max_frequency_khz           u32
	max_power_mw                u32
	result_render_size          u32
	result_compute_size         u32
	firmware_version            [4]u32
	user_timestamp_frequency_hz u64
}

struct AsahiGetParams {
mut:
	extensions  u64
	param_group u32
	pad         u32
	pointer     u64
	size        u64
}

struct AsahiVmCreate {
mut:
	extensions   u64
	kernel_start u64
	kernel_end   u64
	vm_id        u32
	pad          u32
}

struct AsahiVmDestroy {
mut:
	extensions u64
	vm_id      u32
	pad        u32
}

struct AsahiGemCreate {
mut:
	extensions u64
	size       u64
	flags      u32
	vm_id      u32
	handle     u32
	pad        u32
}

struct AsahiGemMmapOffset {
mut:
	extensions u64
	handle     u32
	flags      u32
	offset     u64
}

struct AsahiGemBind {
mut:
	extensions u64
	op         u32
	flags      u32
	handle     u32
	vm_id      u32
	offset     u64
	range      u64
	addr       u64
}

// A free stretch of the GPU address space.
struct AgxRange {
	address u64
	size    u64
}

// AgxMemory is one buffer object, as the CPU and the GPU see it.
struct AgxMemory {
	handle      u32
	cpu         voidptr
	gpu_address u64
	bytes       u64
}

struct AgxDevice {
mut:
	fd           i32 = -1
	path         string
	params       AsahiParamsGlobal
	vm_id        u32
	page_size    u64
	next_address u64
	heap_end     u64
	free         []AgxRange
	buffers      int
}

fn (mut a AgxDevice) request(direction u32, size u64, number u32, argument voidptr) ! {
	if C.ioctl(a.fd, drm_request(direction, size, number), argument) != 0 {
		return error('gfx: ${a.path}: ioctl 0x${number:02x} failed (${C.errno})')
	}
}

// open_agx finds an Asahi render node and makes this process's address
// space on it.
fn open_agx() !AgxDevice {
	for minor in 128 .. 136 {
		path := '/dev/dri/renderD${minor}'
		fd := C.open(&char(path.str), C.O_RDWR | C.O_CLOEXEC)
		if fd < 0 {
			continue
		}
		mut device := AgxDevice{
			fd:   fd
			path: path
		}
		if device.driver_name() == 'asahi' {
			device.start() or {
				device.close()
				return err
			}
			return device
		}
		device.close()
	}
	return error('gfx: no Apple GPU render node')
}

fn (mut a AgxDevice) driver_name() string {
	mut name := [32]u8{}
	mut version := DrmVersion{
		name_len: u64(name.len - 1)
		name:     unsafe { u64(voidptr(&name[0])) }
	}
	a.request(ioc_write | ioc_read, sizeof(DrmVersion), drm_version_number, &version) or {
		return ''
	}
	length := if version.name_len < u64(name.len) { int(version.name_len) } else { name.len - 1 }
	return unsafe { tos(&name[0], length) }.clone()
}

fn (mut a AgxDevice) start() ! {
	mut get := AsahiGetParams{
		pointer: u64(voidptr(&a.params))
		size:    sizeof(AsahiParamsGlobal)
	}
	a.request(ioc_write | ioc_read, sizeof(AsahiGetParams), asahi_get_params_number, &get)!
	page := if a.params.vm_page_size == 0 { u64(0x4000) } else { u64(a.params.vm_page_size) }
	reservation := if a.params.vm_kernel_min_size > agx_kernel_reservation {
		a.params.vm_kernel_min_size
	} else {
		agx_kernel_reservation
	}
	kernel_end := a.params.vm_user_end & ~(page - 1)
	if a.params.vm_user_end <= a.params.vm_user_start || kernel_end < reservation
		|| kernel_end - reservation <= a.params.vm_user_start {
		return error('gfx: ${a.path}: unusable GPU address range')
	}
	kernel_start := (kernel_end - reservation) & ~(page - 1)
	mut create := AsahiVmCreate{
		kernel_start: kernel_start
		kernel_end:   kernel_end
	}
	a.request(ioc_write | ioc_read, sizeof(AsahiVmCreate), asahi_vm_create_number, &create)!
	a.vm_id = create.vm_id
	a.page_size = page
	a.next_address = (a.params.vm_user_start + page - 1) & ~(page - 1)
	// The shader (USC) window lives at the bottom of the user range; textures
	// go above it so a future shader heap can claim it whole.
	if a.params.vm_usc_end > a.next_address && a.params.vm_usc_end <= kernel_start {
		a.next_address = (a.params.vm_usc_end + page - 1) & ~(page - 1)
	}
	a.heap_end = kernel_start
}

fn (a &AgxDevice) info() DeviceInfo {
	generation := int(a.params.gpu_generation)
	variant := u8(a.params.gpu_variant)
	mut name := agx_name(generation, variant)
	if a.params.feat_compat & asahi_feat_vinix_fake_g17 != 0 {
		name += ', simulated'
	}
	return DeviceInfo{
		backend:        .agx
		name:           name
		generation:     generation
		variant:        variant
		cores:          int(a.params.num_cores_total_active)
		unified_memory: true
		gpu_execution:  false
	}
}

// agx_name is how Apple's GPU generations are known to people: G13 is the
// M1 family, and each later generation the next M chip. The variant letter
// is the die: G base, S Pro, C Max, D Ultra.
pub fn agx_name(generation int, variant u8) string {
	chip := match variant {
		`G` { '' }
		`S` { ' Pro' }
		`C` { ' Max' }
		`D` { ' Ultra' }
		else { '' }
	}
	letter := if variant >= `A` && variant <= `Z` { [variant].bytestr() } else { '' }
	if generation >= 13 && generation <= 17 {
		return 'Apple G${generation}${letter} (M${generation - 12}${chip})'
	}
	return 'Apple G${generation}${letter}'
}

// reserve takes `size` bytes of GPU address space: an exact freed range
// first, then fresh space.
fn (mut a AgxDevice) reserve(size u64) !u64 {
	for i, range in a.free {
		if range.size == size {
			a.free.delete(i)
			return range.address
		}
	}
	if a.next_address + size > a.heap_end || a.next_address + size < a.next_address {
		return error('gfx: GPU address space exhausted')
	}
	address := a.next_address
	a.next_address += size
	return address
}

fn (mut a AgxDevice) allocate(bytes u64) !AgxMemory {
	size := (bytes + a.page_size - 1) & ~(a.page_size - 1)
	mut create := AsahiGemCreate{
		size:  size
		flags: asahi_gem_writeback | asahi_gem_vm_private
		vm_id: a.vm_id
	}
	a.request(ioc_write | ioc_read, sizeof(AsahiGemCreate), asahi_gem_create_number, &create)!
	handle := create.handle
	mut offset := AsahiGemMmapOffset{
		handle: handle
	}
	a.request(ioc_write | ioc_read, sizeof(AsahiGemMmapOffset), asahi_gem_mmap_offset_number,
		&offset) or {
		a.close_handle(handle)
		return err
	}
	cpu := C.mmap(unsafe { nil }, u64(create.size), C.PROT_READ | C.PROT_WRITE, C.MAP_SHARED,
		a.fd, i64(offset.offset))
	if cpu == voidptr(-1) || cpu == unsafe { nil } {
		a.close_handle(handle)
		return error('gfx: ${a.path}: cannot map a GPU buffer (${C.errno})')
	}
	address := a.reserve(create.size) or {
		C.munmap(cpu, u64(create.size))
		a.close_handle(handle)
		return err
	}
	mut bind := AsahiGemBind{
		op:     asahi_bind_op_bind
		flags:  asahi_bind_read | asahi_bind_write
		handle: handle
		vm_id:  a.vm_id
		range:  create.size
		addr:   address
	}
	a.request(ioc_write, sizeof(AsahiGemBind), asahi_gem_bind_number, &bind) or {
		a.free << AgxRange{address, create.size}
		C.munmap(cpu, u64(create.size))
		a.close_handle(handle)
		return err
	}
	a.buffers++
	return AgxMemory{
		handle:      handle
		cpu:         cpu
		gpu_address: address
		bytes:       create.size
	}
}

fn (mut a AgxDevice) release(memory AgxMemory) {
	mut unbind := AsahiGemBind{
		op:    asahi_bind_op_unbind
		vm_id: a.vm_id
		range: memory.bytes
		addr:  memory.gpu_address
	}
	unbound := C.ioctl(a.fd, drm_request(ioc_write, sizeof(AsahiGemBind), asahi_gem_bind_number),
		&unbind) == 0
	C.munmap(memory.cpu, u64(memory.bytes))
	a.close_handle(memory.handle)
	// A range the kernel would not unbind stays out of use.
	if unbound {
		a.free << AgxRange{memory.gpu_address, memory.bytes}
	}
	a.buffers--
}

fn (mut a AgxDevice) close_handle(handle u32) {
	mut close := DrmGemClose{
		handle: handle
	}
	C.ioctl(a.fd, drm_request(ioc_write, sizeof(DrmGemClose), drm_gem_close_number), &close)
}

fn (mut a AgxDevice) close() {
	if a.fd < 0 {
		return
	}
	if a.vm_id != 0 && a.buffers == 0 {
		mut destroy := AsahiVmDestroy{
			vm_id: a.vm_id
		}
		C.ioctl(a.fd, drm_request(ioc_write, sizeof(AsahiVmDestroy), asahi_vm_destroy_number),
			&destroy)
		a.vm_id = 0
	}
	C.close(a.fd)
	a.fd = -1
}
