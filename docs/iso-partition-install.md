# Install Vinix alongside another OS from the ISO

For a system image inside an existing Btrfs filesystem, see [Install in a
Btrfs subvolume](btrfs.md#install-in-a-subvolume).

Use an amd64 or arm64 Vinix ISO whose boot menu includes **Install Vinix on an
SSD partition (UEFI)**. Boot the ISO in 64-bit UEFI mode. The destination can
be an SSD or another disk supported by Vinix with 512-byte logical sectors
and a standard 128-entry GPT partition table.

1. Back up the destination disk. Using your current OS's partitioning tool,
   create two new partitions in unallocated space on the same disk:

   | GPT partition name | GPT type | Size |
   | --- | --- | --- |
   | `Vinix Boot` | EFI System (`EF00` in `sgdisk`) | Exactly 64 MiB |
   | `Vinix System` | Linux filesystem data (`8300` in `sgdisk`) | At least 4 GiB, or 16 GiB for apps |

   Enter the names in the GPT partition name field. Leave both partitions
   unformatted and empty. Keep any existing EFI System Partition used by
   another OS. If a newly created partition still contains old data, the
   installer refuses it until that partition has been cleared.
2. Boot the Vinix ISO or USB and choose **Install Vinix on an SSD partition
   (UEFI)** in Limine. The installer writes boot files to `Vinix Boot` and
   installs the writable system on `Vinix System`. It checks both GPT copies
   and requires one matching disk. If the install was interrupted, choose
   the same entry again using the original partitions.
3. When the desktop starts, shut down and detach the installer. In the UEFI
   boot menu, select the Vinix EFI partition or boot
   `EFI/BOOT/BOOTX64.EFI` (amd64) or `EFI/BOOT/BOOTAA64.EFI` (arm64) from
   `Vinix Boot`. Some firmware needs a boot entry added through its setup
   screen. The existing OS keeps its own boot files.

**Try Vinix (run from initramfs)** remains the default. Choose it for a
temporary session. Limine waits 15 seconds before starting it automatically.
Press an arrow key while the menu is visible to stop the countdown.
