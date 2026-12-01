# Btrfs on Vinix

Mount a single-device Btrfs filesystem read-only, with CRC32C checksums and
SINGLE or DUP chunks. With no selector, Vinix uses the Btrfs default subvolume.
Use either a path relative to the Btrfs top level or a numeric subvolume ID.

```sh
mount -t btrfs -o ro,subvol=@home /dev/vda-1 /mnt
mount -t btrfs -o ro,subvolid=5 /dev/vda-1 /mnt
```

The driver reads uncompressed files, sparse files and symbolic links. It
checks tree blocks and checksummed file data. Compressed extents, multi-device
layouts, and filesystems that need log replay are unsupported.

## Install in a subvolume

Boot the amd64 or arm64 ISO in UEFI mode. The installer uses a dedicated 64 MiB
EFI partition, **Vinix Boot**, and a Linux filesystem GPT partition named
**Vinix Btrfs** on the same disk. Use 512-byte logical disk sectors and a
standard 128-entry GPT. Start with an empty **Vinix Boot** partition. You can
use an existing Btrfs partition for **Vinix Btrfs**, including a partition with
other operating systems and subvolumes. Leave their EFI partitions in place.

Vinix uses a VJFS system image called `vinix-system.img` inside the
`@vinix` Btrfs subvolume. VJFS is Vinix's journaled Ext2 variant. The writable
system and installed apps live in this image. The ISO writes only to the
dedicated EFI partition and the validated data extents of that image.

1. From Linux, back up the target and mount the Btrfs top level with
   `subvolid=5`. The volume must have 4 KiB filesystem sectors, CRC32C, a
   SINGLE data profile, and enough free space to allocate the entire image.
   To format an empty target partition, use
   `mkfs.btrfs -s 4096 -d single -m dup /dev/DEVICE`.
   With Btrfs tools 6.19 and newer, add `-O ^block-group-tree` to create the
   extent layout supported by the installer. [Btrfs format options](https://btrfs.readthedocs.io/en/latest/mkfs.btrfs.html)
2. Create a fresh subvolume and image. With the Btrfs top level mounted at
   `/mnt`, run these commands as root. Use a larger count for more space,
   such as `count=1024` for 16 GiB.

   ```sh
   btrfs subvolume create /mnt/@vinix
   touch /mnt/@vinix/vinix-system.img
   chattr +C /mnt/@vinix/vinix-system.img
   dd if=/dev/zero of=/mnt/@vinix/vinix-system.img bs=16M count=256 conv=fsync status=progress
   umount /mnt
   ```

   Write the entire file with `dd` so Linux records initialized extents.
   Keep it unsnapshotted and unreflinked. Vinix checks for exclusive extents
   on every boot and refuses a target that can share them with another file
   or snapshot.
3. In the ISO menu, choose **Install Vinix in a Btrfs subvolume (UEFI)**.
   The installer requires one matching disk. If installation was interrupted,
   select the same entry with the same disk, EFI partition and image.
4. After the desktop starts, shut down and remove the ISO or USB. In the UEFI
   menu, select **Vinix Boot**, or start its `EFI/BOOT/BOOTX64.EFI` on amd64
   or `EFI/BOOT/BOOTAA64.EFI` on arm64.
