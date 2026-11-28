# ext2 lazy directory loading

ext2 reads a directory's entries in when it is first looked in, not the whole
volume at mount (`kernel/fs/ext2/ext2.v`, `vfs.ensure_loaded`). This test
checks that a directory nothing has looked in yet behaves as if the volume
had been read whole:

- rmdir of it, and rename of an empty directory over it, fail with ENOTEMPTY;
- a name in it exists for O_EXCL, O_CREAT, mkdir and symlink;
- two names of one inode in different directories, read in at different
  times, are one file with one link count, including after the first name's
  resource was freed;
- a file kept open through a name since unlinked is the same file as its other
  name read in afterwards, and is freed once;
- listings, deep paths, renames and moves of unread directories, and openat
  through a descriptor of one, work;
- an overlay mounts over unread upper, work and lower directories whose work
  directory already holds `work/`, and merges them.

The host builds the volume with `mke2fs -d`, the guest (`guest.c`) runs on it
as the persistent `/root` volume of an arm64 QEMU boot, and `e2fsck -fn`
must then find it clean.

```sh
VINIX_QEMU_BIN=$(command -v qemu-system-aarch64) \
VINIX_AARCH64_SYSROOT=/path/to/musl-sysroot-with-libgcc \
build-support/run-v-tool.sh tests/ext2-lazy/run.v \
  --kernel-dir /path/to/worktree/kernel --state-dir /path/to/fresh-result
```

It passes on a kernel that reads the whole volume at mount too. A kernel
without the rmdir check or the hard-link index fails it.
