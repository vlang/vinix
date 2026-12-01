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
