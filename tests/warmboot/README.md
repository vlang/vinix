# ARM64 warm kernel entry

The opt-in entry test loads a second copy of the ARM64 Vinix ELF into a
separate physical range. It builds the replacement memory map and page tables,
passes through the retained Limine responses, and branches from the running
kernel to the replacement entry point. The test needs to reach PID 1 using the
replacement's own page tables. QEMU runs with reset disabled.

Run the V loader tests and build the entry-test kernel in a separate checkout.

```sh
v -gc none test kernel/warmboot/image
make -C kernel ARCH=aarch64 CC=clang LIMINE_MP=0 VFLAGS='-d warmboot_selftest'
v -path '@vlib|@vmodules|tests/hardware-platform' run tests/warmboot/run.v \
  --arch aarch64 --kernel kernel/bin/vinix
```

Set `VINIX_AARCH64_SYSROOT` if the musl sysroot is outside the default
repository location. To exercise the ELF parser and staging against the
linked kernel, set `VINIX_WARMBOOT_TEST_KERNEL` to its absolute path when
running the V tests.

The test runs before device initialization on a one-CPU QEMU machine. A
handoff from an SSH session on Apple Silicon also needs to park the other CPUs
and ensure that storage, display, GPU and networking controllers have finished
using the old kernel's memory.

The entry test passed on ARM64 QEMU with the changes tested against
`c316ea6ef`. The resident kernel ran at physical address `0x77120000` and the
second instance ran at `0x40940000`. The serial log records one firmware
startup and the second kernel starting PID 1. The standard ARM64 build also
passed the ICMP live patch test. The builds, loader tests, QEMU logs and
checksums are under `/Volumes/V17KernelX86/warmboot.iPtkw6/`.
