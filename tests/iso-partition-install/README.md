# ISO partition installation test

Prepare the `/sbin/init` archive with `tests/reboot-persistence/run.sh --build-only`.
Pass `--arch x86_64` for amd64 and `--ssd-fixture` for arm64 so the archive
includes the reboot program. Replace the initramfs in a test copy of the new
desktop ISO, then pass the test ISO and the repository's QMP client to the host
runner:

```sh
gzip -n -c /path/to/initramfs.tar > /tmp/vinix-reboot-fixture.tar.gz
xorriso -return_with FAILURE 32 -indev vinix-arm64.iso -outdev /tmp/vinix-partition-fixture.iso \
    -map /tmp/vinix-reboot-fixture.tar.gz /boot/initramfs.tar.gz -boot_image any replay
build-support/source-tools/run install-qmp /tmp/vinix-qmp-client
build-support/run-v-tool.sh tests/iso-partition-install/main.v \
    arm64 /tmp/vinix-partition-fixture.iso /tmp/vinix-qmp-client /path/to/new-state-dir
```

Use `amd64` for the x86-64 ISO. The runner uses QEMU and `sgdisk` to prepare a
disposable disk. It selects the partition-install entry in Limine, rejects a
system partition containing data, then retries after that test data has been
cleared. The final boot uses only the installed disk and reads the file the
first boot wrote. The runner also compares both copies of the GPT and the
unrelated data partition byte for byte. The caller owns the retained state
directory. `VINIX_QEMU_FIRMWARE_DIR` can point to a nonstandard QEMU firmware
location.

Both architectures passed in QEMU with the partition installer applied to
source `dd52d6868`. The desktop ISOs reuse the November 28 desktop archives.
Checksums and serial logs are retained under
`/Users/alex/.local/state/vinix/iso-partition.S9LOCa/`.

## Btrfs fixture

On Linux with Btrfs tools, prepare a disposable filesystem image. These
commands require root for the loop mount and subvolume operations.

```sh
mkdir fixture-mount
truncate -s 5888M btrfs.raw
mkfs.btrfs -d single -m dup -s 4096 -O ^block-group-tree btrfs.raw
mount -o loop,subvolid=5 btrfs.raw fixture-mount
btrfs subvolume create fixture-mount/@vinix
btrfs subvolume create fixture-mount/@other
touch fixture-mount/@vinix/vinix-system.img
chattr +C fixture-mount/@vinix/vinix-system.img
dd if=/dev/zero of=fixture-mount/@vinix/vinix-system.img bs=16M count=256 conv=fsync
printf neighbor > fixture-mount/@other/keep
ln -s keep fixture-mount/@other/link
truncate -s 2M fixture-mount/@other/sparse
dd if=/dev/zero of=fixture-mount/@other/wide bs=4096 count=10
printf end | dd of=fixture-mount/@other/wide bs=1 seek=40957 conv=notrunc
btrfs subvolume set-default fixture-mount/@other
umount fixture-mount
cp --sparse=always btrfs.raw btrfs-shared.raw
mount -o loop,subvolid=5 btrfs-shared.raw fixture-mount
btrfs subvolume snapshot -r fixture-mount/@vinix fixture-mount/@snap
umount fixture-mount
```

Before compressing the reboot fixture archive, add an empty
`/vinix-test-btrfs` file to it. Use an ISO built with the new kernel and
boot template, then pass both volume images after the usual runner arguments.

```sh
build-support/run-v-tool.sh tests/iso-partition-install/main.v \
    arm64 /tmp/vinix-btrfs-fixture.iso /tmp/vinix-qmp-client /path/to/new-state-dir \
    /path/to/btrfs.raw /path/to/btrfs-shared.raw
```

The runner checks that the snapshot-sharing case leaves the EFI partition
empty. The installed guest checks mounts by subvolume name, ID, and default,
then reads a symlink, a sparse hole, and checksummed data. It also checks
private mmap, read-only permissions, write protection on the backing device,
and persistence after booting the installed EFI partition without the ISO.

The Btrfs and existing partition installation cases passed on arm64 and
amd64 using kernel source `c31812222` with the Btrfs change applied. Linux
`btrfs check --readonly --check-data-csum` passed on both installed volumes.
Checksums, fixture ISOs, and serial logs are retained in
`/Users/alex/.local/state/vinix/btrfs-qa/evidence/`.
