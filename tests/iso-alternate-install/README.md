# Alternate system installation and rollback

The runner assembles two Vinix installer ISOs around different kernels with
the standard x86-64 image builder. It replays the generated installation
entry as the sole entry in each fixture ISO for unattended boots. Its
disposable GPT disk has an unrelated partition and two prepared EFI and ext2
pairs. The fixture installs the original root, refuses writing to an occupied
candidate root, and interrupts the candidate installer after the pending
marker and a partial EFI write. It boots the original root before retrying
the candidate installer.

After removing the optical media, QEMU boots each root from the
corresponding EFI partition on the same disk. Each guest reads its release and
demonstrates that its own persistent file survived. A byte comparison by digest
covers both original volumes across candidate installation and boot. Both GPT
copies and the neighboring partition are also compared across the whole test.

Provide original and candidate x86-64 kernel ELFs, QEMU's blank OVMF variable
template and a new workspace directory. The original kernel may predate the
alternate-slot feature. The fixture requires QEMU, `sgdisk`, `xorriso`, and the
standard Vinix AMD64 cross and ISO build tools.

```sh
v -cc cc -path '@vlib|@vmodules|.|tests/hardware-platform' run \
    tests/iso-alternate-install /path/to/original/kernel /path/to/candidate/kernel \
    /path/to/qemu/edk2-i386-vars.fd /path/to/new-workspace
```

An EFI boot option in a private OVMF variable image names the actual GPT
partition GUID and its `EFI/BOOT/BOOTX64.EFI`. The runner uses an EDK II
authenticated-format variable store with regular boot variables.
[EDK II variable record format](https://github.com/tianocore/edk2/blob/master/MdeModulePkg/Include/Guid/VariableFormat.h)
