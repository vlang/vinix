# Intel VT-x hypervisor

This is Vinix's native hardware virtualization backend. It exposes the
Vinix-specific `/dev/hypervisor` API, not Linux's `/dev/kvm` or `KVM_*` ioctls.
QEMU's KVM accelerator cannot use this device. For running Vinix as a guest
under Linux KVM, see [Virtualization and KVM support](virtualization.md).

Vinix enables Intel VT-x on every x86_64 CPU during SMP bring-up. If the CPU,
firmware, or outer hypervisor does not provide VMX, Vinix logs the reason and
continues booting normally. On supported systems an EPT-backed real-mode guest
is run as a boot-time self-test before `/dev/hypervisor` is registered.

The initial interface intentionally targets small firmware, boot-loader, and
device-model experiments. Each VM has one vCPU and up to 1 GiB of guest RAM,
backed by separate 4 KiB physical pages and a four-level EPT. Sizes are rounded
up to a page; creation fails with `ENOMEM` if the complete allocation cannot
be made. Guest execution stops for `HLT`, I/O,
CPUID, external interrupts, EPT faults, and the other architectural VM exits;
userspace decides how to emulate each exit.

## Userspace API

Include `<vinix/hypervisor.h>`, open `/dev/hypervisor` once per VM, then:

1. Check `VINIX_HV_GET_API_VERSION`.
2. Pass `struct vinix_hv_create` to `VINIX_HV_CREATE_VM`.
3. Load guest bytes with `write(2)` or a shared `mmap(2)` of the descriptor.
4. Set the initial RIP, RSP, and RFLAGS with `VINIX_HV_SET_ENTRY`.
5. Set general registers if needed with `VINIX_HV_SET_REGISTERS`.
6. Call `VINIX_HV_RUN` and emulate the returned `struct vinix_hv_exit`.
7. For an emulated instruction, pass its reported length to
   `VINIX_HV_ADVANCE_RIP` before running again.

Guest memory supports unaligned reads/writes across physical-page boundaries.
Only shared mappings within the rounded RAM size are accepted; private mappings
return `EINVAL`. A mapping retains the VM after its last descriptor is closed,
including across fork. Concurrent creation on one session returns `EBUSY`.

The VM and its pages are released after the final descriptor or mapping is
closed. When that release occurs under a kernel spinlock, the existing
maintenance reaper owns cleanup after its five-second retirement grace; a
large RAM tree is not freed under the caller's pagemap lock. VMCS ownership is
cleared after every exit, so a vCPU may resume on a different scheduler CPU.
The backend requires INVEPT support and flushes EPT translations before each
entry, including migration and reuse of an old EPT root's physical page.

### External interrupts

`VINIX_HV_GET_CAPABILITIES` returns a bitmask directly, even before VM creation.
When `VINIX_HV_CAP_EXTERNAL_INTERRUPT` is set, pass a pointer to a `uint32_t`
vector in the range 0–255 to `VINIX_HV_QUEUE_INTERRUPT` on a created VM.
Earlier API v1 kernels may return `ENOTTY` for the capability query. A kernel
without usable interrupt-window controls returns `EOPNOTSUPP` for queue requests.
Each VM has one pending slot. Queueing another vector returns `EBUSY` and
preserves the original vector. Queue requests serialize with `RUN` and take
effect on a subsequent entry.

On `RUN`, the backend injects a pending vector when guest IF is set and there
is no STI or MOV SS/POP SS interrupt shadow. If blocked, the guest can run
until it reports `VINIX_HV_EXIT_INTERRUPT_WINDOW`. At that exit, call `RUN`
again without advancing RIP. Other exits can occur while the interrupt is
pending. Failed entries and exits during delivery retain the vector for
retry. After successful delivery, the slot is available for a new vector.
Each entry programs the VMCS from the current slot. Hardware dispatch uses
the guest's interrupt table, so the VMM must install the table and handler first.
See [Intel SDM Volume 3C, chapters 26–28](https://cdrdv2-public.intel.com/825750/326019-sdm-vol-3c.pdf).

These controls deliver maskable external interrupts to the existing vCPU.
Userspace supplies the vector selection, timing, HLT scheduling and device
emulation. An interrupt controller, NMI and SIPI remain open.

The [memory checks](../tests/hypervisor/README.md) boot the production allocator
with a test-only device that disables VM entry. They qualify 1 GiB allocation,
rollback, I/O and mapping lifetimes; real VM entry still requires Intel VMX
hardware or a host exposing nested VT-x. This larger memory limit does not
provide additional vCPUs, AMD/ARM hardware backends or a complete device model.

This example executes an `OUT 0xe9, AL` followed by `HLT`:

```c
#include <fcntl.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <unistd.h>
#include <vinix/hypervisor.h>

int main(void) {
    static const uint8_t guest[] = {
        0xba, 0xe9, 0x00,       /* mov dx, 0xe9 */
        0xb0, 0x56,             /* mov al, 'V' */
        0xee,                   /* out dx, al */
        0xf4                    /* hlt */
    };
    int fd = open("/dev/hypervisor", O_RDWR);
    struct vinix_hv_create create = { .memory_size = 64 * 1024 };
    struct vinix_hv_entry entry = { .rip = 0x1000, .rsp = 0x8000, .rflags = 2 };
    struct vinix_hv_exit exit;

    if (fd < 0 || ioctl(fd, VINIX_HV_GET_API_VERSION) != VINIX_HV_API_VERSION)
        return 1;
    if (ioctl(fd, VINIX_HV_CREATE_VM, &create) ||
        lseek(fd, 0x1000, SEEK_SET) < 0 ||
        write(fd, guest, sizeof(guest)) != sizeof(guest) ||
        ioctl(fd, VINIX_HV_SET_ENTRY, &entry))
        return 1;

    for (;;) {
        if (ioctl(fd, VINIX_HV_RUN, &exit))
            return 1;
        if (exit.reason == VINIX_HV_EXIT_HLT)
            break;
        if (exit.reason != VINIX_HV_EXIT_IO)
            return 1;
        if (ioctl(fd, VINIX_HV_ADVANCE_RIP, &exit.instruction_length))
            return 1;
    }
    close(fd);
    return 0;
}
```

AMD SVM, ARM virtualization, multi-vCPU guests and a complete device model
remain open.
