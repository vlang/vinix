// SPDX-License-Identifier: GPL-2.0-or-later
@[translated]
module persistfixture

fn C.access(&char, i32) i32
fn C.mkdir(&char, u32) i32
fn C.mount(&char, &char, &char, usize, voidptr) i32
fn C.lseek(i32, i64, i32) i64
fn C.mmap(voidptr, usize, i32, i32, i32, i64) voidptr
fn C.munmap(voidptr, usize) i32

fn btrfs_read(path &char, offset i64, wanted &char, length usize) bool {
	unsafe {
		fd := C.open(path, C.O_RDONLY)
		if fd < 0 { return false }
		defer { C.close(fd) }
		mut buffer := [16]char{}
		return C.lseek(fd, offset, 0) == offset && C.read(fd, &buffer[0], length) == isize(length)
			&& C.memcmp(&buffer[0], wanted, length) == 0
	}
}

fn check_btrfs() bool {
	unsafe {
		mut disk := &char(c'/dev/vda-7')
		if C.access(disk, 0) != 0 { disk = &char(c'/dev/sd0-7') }
		if C.access(disk, 0) != 0 { disk = &char(c'/dev/ata0-7') }
		for path in [&char(c'/btrfs'), &char(c'/btrfs-id'), &char(c'/btrfs-default')]! {
			if C.mkdir(path, 0o755) != 0 && C.errno != C.EEXIST { return false }
		}
		if C.mount(disk, c'/btrfs', c'btrfs', 0, c'subvol=@other') != 0
			|| C.mount(disk, c'/btrfs-id', c'btrfs', 1, c'subvolid=5') != 0
			|| C.mount(disk, c'/btrfs-default', c'btrfs', 1, nil) != 0 {
			C.printf(c'VINIX BTRFS: mount errno=%d\n', C.errno)
			return false
		}
		if !btrfs_read(c'/btrfs/keep', 0, c'neighbor', 8)
			|| !btrfs_read(c'/btrfs/link', 0, c'neighbor', 8)
			|| !btrfs_read(c'/btrfs/wide', 40957, c'end', 3)
			|| !btrfs_read(c'/btrfs/sparse', 7000, c'\0\0\0\0', 4)
			|| !btrfs_read(c'/btrfs-id/@other/keep', 0, c'neighbor', 8)
			|| !btrfs_read(c'/btrfs-default/keep', 0, c'neighbor', 8) {
			say(c'VINIX BTRFS: unexpected file content\n')
			return false
		}
		fd := C.open(c'/btrfs/wide', C.O_RDONLY)
		if fd < 0 { return false }
		mapped := C.mmap(nil, 40960, 1, 2, fd, 0)
		C.close(fd)
		if mapped == voidptr(-1) { return false }
		ok := C.memcmp(voidptr(u64(mapped) + 40957), c'end', 3) == 0
		C.munmap(mapped, 40960)
		if !ok { return false }
		if C.open(c'/btrfs/keep', C.O_WRONLY) >= 0 || C.errno != C.EROFS { return false }
		if btrfs_read(c'/.vinix-image-id', 0, c'vinix-iso-btrfs-', 16) {
			if C.open(disk, C.O_WRONLY) >= 0 || C.errno != C.EBUSY {
				say(c'VINIX BTRFS: backing block device accepts writes\n')
				return false
			}
			say(c'VINIX BTRFS: INSTALLED ROOT\n')
		} else {
			say(c'VINIX BTRFS: LIVE ROOT\n')
		}
		say(c'VINIX BTRFS: PASS\n')
		return true
	}
}
