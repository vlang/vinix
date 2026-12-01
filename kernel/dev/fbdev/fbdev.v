@[has_globals]
module fbdev

import ioctl
import resource
import fs
import stat
import klock
import event.eventstruct
import dev.fbdev.api
import katomic
import errno
import lib
import memory.mmap
import usercopy

pub struct FramebufferNode {
pub mut:
	stat         stat.Stat
	refcount     int
	l            klock.Lock
	event        eventstruct.Event
	status       int
	can_mmap     bool
	node_lock    klock.Lock
	initialized  bool
	node_created bool
	info         api.FramebufferInfo
	box          &resource.Resource = unsafe { nil }
}

const fbdev_max_device_count = 32

__global (
	fbdev_lock  klock.Lock
	fbdev_nodes [fbdev_max_device_count]FramebufferNode
	fbdev_standby FramebufferNode
	// 0: fixed fb0, 1: switchable fb0 on its boot surface, 2: on standby.
	fbdev_route = u32(0)
)

// Pin each open description to one physical surface. An inherited mapping
// stays on its original buffer even if another task switches /dev/fb0.
fn (mut this FramebufferNode) open(_flags int) ?&resource.Resource {
	if voidptr(this) == voidptr(&fbdev_nodes[0]) && katomic.load(&fbdev_route) == 2 {
		return fbdev_standby.box
	}
	return this.box
}

pub fn configure_standby(info api.FramebufferInfo) bool {
	if fbdev_nodes[0].node_created || katomic.load(&fbdev_route) != 0 {
		return false
	}
	fbdev_standby.info = info
	fbdev_standby.can_mmap = true
	fbdev_standby.box = &resource.Resource(unsafe { &fbdev_standby })
	mmap.register_uncached_resource(voidptr(&fbdev_standby))
	katomic.store(mut &fbdev_route, u32(1))
	return true
}

pub fn show_standby(standby bool) {
	if katomic.load(&fbdev_route) != 0 {
		katomic.store(mut &fbdev_route, if standby { u32(2) } else { u32(1) })
	}
}

fn (mut this FramebufferNode) mmap(_handle voidptr, page u64, _flags int) voidptr {
	offset := page * page_size

	if offset >= this.info.size {
		return unsafe { nil }
	}

	phys := u64(this.info.base) + offset - higher_half

	unsafe {
		return voidptr(phys)
	}
}

fn (mut this FramebufferNode) read(_handle voidptr, buf voidptr, loc u64, count u64) ?i64 {
	if count == 0 {
		return i64(0)
	}

	vmem := &u8(this.info.base)
	mut actual_count := count

	if loc + count > this.info.size {
		actual_count = count - ((loc + count) - this.info.size)
	}

	unsafe { C.memcpy(buf, &vmem[loc], actual_count) }

	return i64(actual_count)
}

fn (mut this FramebufferNode) write(_handle voidptr, buf voidptr, loc u64, count u64) ?i64 {
	if count == 0 {
		return i64(0)
	}

	vmem := &u8(this.info.base)
	mut actual_count := count

	if loc + count > this.info.size {
		actual_count = count - ((loc + count) - this.info.size)
	}

	unsafe { C.memcpy(&vmem[loc], buf, actual_count) }

	return i64(actual_count)
}

fn (mut this FramebufferNode) ioctl(handle voidptr, request u64, argp voidptr) ?int {
	match request {
		ioctl.fbioget_vscreeninfo {
			route := katomic.load(&fbdev_route)
			if (route == 2 && voidptr(this) == voidptr(&fbdev_nodes[0]))
				|| (route == 1 && voidptr(this) == voidptr(&fbdev_standby)) {
				errno.set(errno.enodev)
				return none
			}
			if !usercopy.copy_to_user(u64(argp), voidptr(&this.info.variable), sizeof(api.FBVarScreenInfo)) {
				errno.set(errno.efault)
				return none
			}
			return 0
		}
		ioctl.fbioput_vscreeninfo {
			mut variable := api.FBVarScreenInfo{}
			if !usercopy.copy_from_user(voidptr(&variable), u64(argp), sizeof(api.FBVarScreenInfo)) {
				errno.set(errno.efault)
				return none
			}
			this.info.variable = variable
			return 0
		}
		ioctl.fbioget_fscreeninfo {
			if !usercopy.copy_to_user(u64(argp), voidptr(&this.info.fixed), sizeof(api.FBFixScreenInfo)) {
				errno.set(errno.efault)
				return none
			}
			return 0
		}
		ioctl.fbioblank {
			return 0
		}
		ioctl.fbiopan_display {
			errno.set(errno.einval)
			return none
		}
		ioctl.fbioputcmap, ioctl.fbiogetcmap {
			// Colormap operations are no-ops for TrueColor framebuffers
			return 0
		}
		else {
			panic('${request}')
			return resource.default_ioctl(handle, request, argp)
		}
	}
}

fn (mut this FramebufferNode) unref(_handle voidptr) ? {
	katomic.dec(mut &this.refcount)
}

fn (mut this FramebufferNode) link(_handle voidptr) ? {
	katomic.inc(mut &this.stat.nlink)
}

fn (mut this FramebufferNode) unlink(_handle voidptr) ? {
	katomic.dec(mut &this.stat.nlink)
}

fn (mut this FramebufferNode) grow(_handle voidptr, _new_size u64) ? {
}

fn create_device_node(index u64) ? {
	if index >= fbdev_max_device_count {
		println('device index out of range')
		return none
	}

	mut node := unsafe { &fbdev_nodes[index] }

	if node.node_created {
		return
	}

	node.stat.size = 0
	node.stat.blocks = 0
	node.stat.blksize = 4096
	node.stat.rdev = resource.create_dev_id()
	node.stat.mode = 0o666 | stat.ifchr
	node.can_mmap = true
	node.node_created = true
	node.box = &resource.Resource(unsafe { node })

	mmap.register_uncached_resource(voidptr(node))
	// The device node keeps the name.
	mut name := lib.new_text(8)
	name.add('fb')
	name.add_unsigned(index)
	fs.devtmpfs_add_device(node.box, name.str())
	if index == 0 && katomic.load(&fbdev_route) != 0 {
		fbdev_standby.stat = node.stat
	}
	C.kprintf(c'fbdev: created device node /dev/fb%llu\n', u64(index))
}

pub fn register_device(info api.FramebufferInfo) ? {
	mut index := u64(0)

	fbdev_lock.acquire()
	defer {
		fbdev_lock.release()
	}

	for index < fbdev_max_device_count {
		if fbdev_nodes[index].initialized {
			index += 1
			continue
		}

		fbdev_nodes[index].info = info
		fbdev_nodes[index].initialized = true
		break
	}

	if index >= fbdev_max_device_count {
		println('too many registered devices')
		return none
	}

	C.kprintf(c'fbdev: registered new framebuffer device (using driver %.*s and mode %llux%llux%llu)\n',
		i32(info.driver.name.len), info.driver.name.str, u64(info.variable.xres),
		u64(info.variable.yres), u64(info.variable.bits_per_pixel))

	return create_device_node(index)
}

pub fn register_driver(driver &api.FramebufferDriver) {
	unsafe {
		driver.register_device = register_device
		driver.init()
	}
}

pub fn initialise() {
}
