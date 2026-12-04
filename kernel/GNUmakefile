# Nuke built-in rules and variables.
MAKEFLAGS += -rR
.SUFFIXES:

# This is the name that our final executable will have.
# Change as needed.
override OUTPUT := vinix

# Install prefix; /usr/local is a good, standard default pick.
PREFIX := /usr/local

# Target architecture: x86_64 (default) or aarch64.
ARCH ?= x86_64
STACK_GUARD_TEST ?= 0
# Capture ordinary kernel diagnostics without disabling optimization.
SERIAL_LOG ?= 0
ifneq ($(filter $(SERIAL_LOG),0 1),$(SERIAL_LOG))
    $(error SERIAL_LOG must be 0 or 1)
endif

# Opt-in until the complete i915 kernel API surface is implemented. The
# imported Linux driver stays byte-for-byte upstream in third_party/.
LINUXKPI ?= 0
# Opt-in unchanged Intel e1000e driver. Its network facade uses the same
# original Linux declarations and configuration as the driver objects.
LINUXKPI_E1000E ?= 0
ifneq ($(filter $(LINUXKPI_E1000E),0 1),$(LINUXKPI_E1000E))
    $(error LINUXKPI_E1000E must be 0 or 1)
endif
ifeq ($(LINUXKPI_E1000E),1)
ifneq ($(LINUXKPI),1)
    $(error LINUXKPI_E1000E requires LINUXKPI=1)
endif
endif
LINUXKPI_COBJ := $(patsubst c/%.c,obj/c/%.c.o,$(wildcard c/linuxkpi*.c))
LINUXKPI_SOURCE_DIR ?= $(abspath ../third_party/linux-i915/linux-6.6.157)
LINUXKPI_ARCHIVE ?= $(abspath $(dir $(LINUXKPI_SOURCE_DIR))/linux-6.6.157.tar.xz)
ifneq ($(LINUXKPI),0)
ifneq ($(LINUXKPI),1)
    $(error LINUXKPI must be 0 or 1)
endif
ifneq ($(ARCH),x86_64)
    $(error LINUXKPI currently supports ARCH=x86_64 only)
endif
ifeq ($(wildcard $(LINUXKPI_SOURCE_DIR)/.vinix-upstream.json),)
    $(error Run ../build-support/run-v-tool.sh ../tests/linuxkpi/upstream_source.v fetch before enabling LINUXKPI)
endif
endif

# Optional ARM transport validation; ordinary/default kernels leave it off.
PCI_CONFIG_TEST ?= 0
ifneq ($(PCI_CONFIG_TEST),0)
ifneq ($(PCI_CONFIG_TEST),1)
    $(error PCI_CONFIG_TEST must be 0 or 1)
endif
ifneq ($(ARCH),aarch64)
    $(error PCI_CONFIG_TEST currently supports ARCH=aarch64 only)
endif
endif

# Optional read-only topology and allocation rollback fixture on either arch.
PCI_TOPOLOGY_TEST ?= 0
ifneq ($(filter $(PCI_TOPOLOGY_TEST),0 1),$(PCI_TOPOLOGY_TEST))
    $(error PCI_TOPOLOGY_TEST must be 0 or 1)
endif

# Optional independent fixture for the native ACPI synchronization gates.
ACPI_SYNC_TEST ?= 0
ifneq ($(filter $(ACPI_SYNC_TEST),0 1),$(ACPI_SYNC_TEST))
    $(error ACPI_SYNC_TEST must be 0 or 1)
endif

# User controllable C compiler command.
CC := cc

# User controllable archiver command. Apple's ar cannot archive the kernel's
# ELF objects, so macOS builds need LLVM even when clang is the host compiler.
AR := ar
ifeq ($(shell uname -s),Darwin)
    ifneq ($(strip $(VINIX_LLVM_AR)),)
        AR := $(VINIX_LLVM_AR)
    else
        AR := $(shell command -v llvm-ar 2>/dev/null || \
            for candidate in /opt/homebrew/opt/llvm/bin/llvm-ar /usr/local/opt/llvm/bin/llvm-ar; do \
                if test -x "$$candidate"; then printf '%s\n' "$$candidate"; break; fi; \
            done)
    endif
endif

# User controllable V command.
V := v

# User controllable C flags.
CFLAGS := -g -O2 -pipe

# User controllable C preprocessor flags. We set none by default.
CPPFLAGS :=

# User controllable V flags. We set none by default.
VFLAGS :=

# Emit Limine's multiprocessor request when the boot environment can start
# secondary CPUs safely. Generic direct builds stay conservative; the M1
# deployment selects this explicitly alongside its pinned Limine 12.8 loader.
LIMINE_MP ?= 0
ifneq ($(LIMINE_MP),0)
ifneq ($(LIMINE_MP),1)
    $(error LIMINE_MP must be 0 or 1)
endif
endif

# User controllable linker flags. We set none by default.
LDFLAGS :=

# Optional direct linker for cross-building x86_64 on a non-x86 host. Leave
# empty to retain the compiler-driver link used by native builds.
LD_X86_64 ?=

# LLD can shuffle the generated C object's individual function sections.
# Use a fixed layout when the build supplies a source date. Seed zero asks
# LLD for a fresh random seed in ordinary builds.
KERNEL_LINK_RANDOMIZE ?= 1
KERNEL_LINK_SEED ?= $(if $(strip $(SOURCE_DATE_EPOCH)),1,0)
ifneq ($(filter $(KERNEL_LINK_RANDOMIZE),0 1),$(KERNEL_LINK_RANDOMIZE))
    $(error KERNEL_LINK_RANDOMIZE must be 0 or 1)
endif

# Retain debug information and give it a stable source root. The same
# compiler flags reach the C compiler runtime's recursive build.
ifneq ($(strip $(SOURCE_DATE_EPOCH)),)
    override CFLAGS += "-ffile-prefix-map=$(CURDIR)=/usr/src/vinix/kernel"
    KERNEL_C_NORMALIZER := ../build-support/kernel-reproducibility/normalize.v
    KERNEL_C_NORMALIZER_DEPS := $(KERNEL_C_NORMALIZER) ../build-support/run-v-tool.sh ../build-support/find-v.sh
endif

PROD :=

# Ensure the dependencies have been obtained.
ifneq ($(shell ( test '$(MAKECMDGOALS)' = clean || test '$(MAKECMDGOALS)' = distclean ); echo $$?),0)
    ifeq ($(strip $(AR)),)
        $(error LLVM llvm-ar is required on macOS; install LLVM or set AR/VINIX_LLVM_AR)
    endif
    ifeq ($(shell ( ! test -d freestnd-c-hdrs || ! test -d cc-runtime || ! test -d c/flanterm || ! test -f c/nanoprintf.h || ! test -f c/lwip/include/lwip/init.h ); echo $$?),0)
        $(error Please run the ./get-deps script first)
    endif
endif

# Check if CC is Clang.
override CC_IS_CLANG := $(shell ! $(CC) --version 2>/dev/null | grep 'clang' >/dev/null 2>&1; echo $$?)

# Architecture-specific configuration.
ifeq ($(ARCH),aarch64)

ARM64_MARCH ?= armv8.4-a
ARM64_C_CONFIG_STAMP := obj/.arm64-march-$(ARM64_MARCH)

# If the C compiler is Clang, set the target as needed.
ifeq ($(CC_IS_CLANG),1)
    override CC += \
        -target aarch64-unknown-none
endif

# Internal C flags for AArch64.
override CFLAGS += \
    -g \
    -Wall \
    -Wextra \
    -std=gnu99 \
    -nostdinc \
    -ffreestanding \
    -fno-omit-frame-pointer \
    -fstack-protector-strong \
    -mstack-protector-guard=global \
    -fno-stack-check \
    -fno-lto \
    -fno-PIC \
    -ffunction-sections \
    -fdata-sections \
    -fno-strict-aliasing \
    -march=$(ARM64_MARCH) \
    -mgeneral-regs-only

# On macOS, clang injects platform flags that break bare-metal ELF linking.
# Use ld.lld directly for AArch64 linking.
LD_AARCH64 ?= ld.lld

# Internal linker flags for AArch64 (passed directly to ld.lld, not via clang).
override LDFLAGS_DIRECT += \
    -m aarch64elf \
    --build-id=none \
    --nostdlib \
    --static \
    -z max-page-size=0x4000 \
    --gc-sections \
    -T linker-aarch64.ld

override CPPFLAGS += -D__AARCH64__

else # x86_64 (default)

# If the C compiler is Clang, set the target as needed.
ifeq ($(CC_IS_CLANG),1)
    override CC += \
        -target x86_64-unknown-none
endif

# Internal C flags for x86_64.
override CFLAGS += \
    -g \
    -Wall \
    -Wextra \
    -std=gnu99 \
    -nostdinc \
    -ffreestanding \
    -fno-omit-frame-pointer \
    -fstack-protector-strong \
    -mstack-protector-guard=global \
    -fno-stack-check \
    -fno-lto \
    -fno-PIC \
    -ffunction-sections \
    -fdata-sections \
    -fno-strict-aliasing \
    -m64 \
    -march=x86-64 \
    -mno-80387 \
    -mno-mmx \
    -mno-sse \
    -mno-sse2 \
    -mno-red-zone \
    -mcmodel=kernel

# Route every compiler-generated indirect call/jump through the same thunks
# as handwritten dispatches. GNU CC uses the compatible external ABI.
ifeq ($(CC_IS_CLANG),1)
    override CFLAGS += -mretpoline-external-thunk
else
    override CFLAGS += -mindirect-branch=thunk-extern -mindirect-branch-register
endif

# Internal linker flags for x86_64.
override LDFLAGS += \
    -Wl,-m,elf_x86_64 \
    -Wl,--build-id=none \
    -nostdlib \
    -static \
    -z max-page-size=0x1000 \
    -Wl,--gc-sections \
    -T linker.ld

override LDFLAGS_DIRECT_X86_64 += \
    -m elf_x86_64 \
    --build-id=none \
    --nostdlib \
    --static \
    -z max-page-size=0x1000 \
    --gc-sections \
    -T linker.ld

endif # ARCH

ifeq ($(KERNEL_LINK_RANDOMIZE),1)
ifeq ($(ARCH),aarch64)
override LDFLAGS_DIRECT += --shuffle-sections=.text.*=$(KERNEL_LINK_SEED)
else ifneq ($(strip $(LD_X86_64)),)
override LDFLAGS_DIRECT_X86_64 += --shuffle-sections=.text.*=$(KERNEL_LINK_SEED)
endif
endif

# Internal C preprocessor flags that should not be changed by the user.
override CPPFLAGS := \
    -I c \
    -I c/lwip/include \
    -isystem freestnd-c-hdrs \
    $(CPPFLAGS) \
    -MMD \
    -MP

obj/c/flanterm/backends/fb.c.o: override CPPFLAGS += \
    -DFLANTERM_FB_DISABLE_BUMP_ALLOC

override VFLAGS += \
    -os vinix \
    -enable-globals \
    -nofloat \
    -manualfree \
    -message-limit 10000 \
    -gc none \
    -target-libc-headers \
    -no-closures \
    -d no_backtrace \
    -exclude @vlib/builtin/backtraces_nix.c.v

# The disabled host backtrace implementation still includes POSIX headers.
# Exclude that builtin source from the freestanding kernel translation unit.

ifeq ($(ARCH),aarch64)
    override VFLAGS += -arch arm64 -d aarch64
    ifeq ($(LIMINE_MP),1)
        override VFLAGS += -d limine_mp
    endif
else
    override VFLAGS += -arch amd64
endif

# V build tags change the generated kernel C even though no source timestamp
# changes. Keep the selected configuration in the prerequisite name so moving
# between a QEMU SMP build and a hardware-safe Apple build cannot reuse a
# stale obj/blob.c.o.
V_CONFIG_STAMP := obj/.v-config-$(ARCH)-limine-mp-$(LIMINE_MP)-alloc-track-$(ALLOC_TRACK)-linuxkpi-$(LINUXKPI)-e1000e-$(LINUXKPI_E1000E)-pci-test-$(PCI_CONFIG_TEST)-pci-topology-$(PCI_TOPOLOGY_TEST)-acpi-test-$(ACPI_SYNC_TEST)-stack-guard-$(STACK_GUARD_TEST)-serial-log-$(SERIAL_LOG)

ifeq ($(ACPI_SYNC_TEST),1)
    override VFLAGS += -d acpi_sync_test
    ACPI_SYNC_OBJ := obj/acpi-sync/native.o
endif

ifeq ($(PCI_CONFIG_TEST),1)
    override VFLAGS += -d pci_config_test
    override CPPFLAGS += -DVINIX_PCI_CONFIG_TEST
endif

ifeq ($(PCI_TOPOLOGY_TEST),1)
    override VFLAGS += -d pci_topology_test
endif

ifneq ($(STACK_GUARD_TEST),0)
    override VFLAGS += -d kernel_stack_selftest
endif
ifeq ($(STACK_GUARD_TEST),2)
    override VFLAGS += -d kernel_stack_overflowtest
endif

ifeq ($(LINUXKPI),1)
    override VFLAGS += -d linuxkpi
    override CPPFLAGS += -DVINIX_LINUXKPI
    LINUXKPI_CPPFLAGS := -I obj/linuxkpi/include -D__KERNEL__ -include linux/kconfig.h -include $(LINUXKPI_SOURCE_DIR)/include/linux/compiler_types.h -I linuxkpi/include -I $(LINUXKPI_SOURCE_DIR)/include -I $(LINUXKPI_SOURCE_DIR)/include/uapi -I $(LINUXKPI_SOURCE_DIR)/arch/x86/include -I $(LINUXKPI_SOURCE_DIR)/arch/x86/include/uapi -I $(LINUXKPI_SOURCE_DIR)/drivers/gpu/drm/i915 -Wno-unused-parameter -fwrapv
    LINUXKPI_OBJ := obj/linuxkpi/list_sort.o obj/linuxkpi/sort.o obj/linuxkpi/rbtree.o obj/linuxkpi/find_bit.o obj/linuxkpi/hweight.o obj/linuxkpi/ctype.o obj/linuxkpi/siphash.o obj/linuxkpi/i915_config.o obj/linuxkpi/intel_qp_tables.o obj/linuxkpi/i915_memcpy.o obj/linuxkpi/i915_sw_fence.o
    LINUXKPI_OBJ += obj/linuxkpi/headercore.o obj/linuxkpi/exchangecore.o
    # Keep the native 128-bit helper dormant until a caller selects that width.
    LINUXKPI_LIB := obj/linuxkpi/exchange128.a
    LINUXKPI_ABI_HEADERS := obj/linuxkpi/include/vinix/spinlock_adapters.h obj/linuxkpi/include/vinix/atomic_exchange.h obj/linuxkpi/include/vinix/integer_policy.h
    # Match the generator's resolved -MQ target, including macOS /tmp aliases.
    LINUXKPI_BOUNDS_HEADER := $(realpath $(CURDIR))/obj/linuxkpi/include/generated/bounds.h
    LINUXKPI_SCHED_MM_HEADER := obj/linuxkpi/include/linux/sched/mm.h
    LINUXKPI_DRIVER_HEADERS := obj/linuxkpi/include/asm/elf.h obj/linuxkpi/include/linux/mm.h obj/linuxkpi/include/linux/ioprio.h obj/linuxkpi/include/net/sock.h obj/linuxkpi/include/linux/swap.h
    LINUXKPI_GENERATED_HEADERS := $(LINUXKPI_ABI_HEADERS) $(LINUXKPI_SCHED_MM_HEADER) $(LINUXKPI_DRIVER_HEADERS) $(LINUXKPI_BOUNDS_HEADER)
    LINUXKPI_FIXTURES := cachefixture i915policyfixture pciconfigfixture runtimefixture taskfixture timefixture timerfixture syncfixture rwsemfixture conststringfixture kasprintffixture wwfixture iofixture seqfixture srcufixture workerfixture workfixture usleepfixture waitbitfixture printkfixture smpfixture workirqfixture rcufixture rcufreefixture irqworkfixture dmafencefixture fencecontainerfixture resvfixture swfencefixture cpubugfixture migrationfixture tscfixture aggregatefixture
    LINUXKPI_FIXTURE_C := $(addprefix obj/linuxkpi/,$(addsuffix .c,$(LINUXKPI_FIXTURES)))
    LINUXKPI_FIXTURE_OBJ := $(LINUXKPI_FIXTURE_C:.c=.o)
    LINUXKPI_OBJ += $(LINUXKPI_FIXTURE_OBJ)
    $(LINUXKPI_COBJ): override CPPFLAGS += $(LINUXKPI_CPPFLAGS)
    ifeq ($(LINUXKPI_E1000E),1)
        override VFLAGS += -d linuxkpi_e1000e
        override CPPFLAGS += -DVINIX_LINUXKPI_E1000E
        E1000E_SOURCE := $(abspath obj/linuxkpi/e1000e-source)
        E1000E_DRIVER := $(E1000E_SOURCE)/drivers/net/ethernet/intel/e1000e
        E1000E_NAMES := 82571 ich8lan 80003es2lan mac manage nvm phy param ethtool netdev ptp
        E1000E_OBJ := $(addprefix obj/linuxkpi/e1000e/,$(addsuffix .o,$(E1000E_NAMES)))
        E1000E_CPPFLAGS := -include vinix/e1000e_profile.h -I $(E1000E_SOURCE)/include -I $(E1000E_SOURCE)/include/uapi -I $(E1000E_DRIVER)
        LINUXKPI_OBJ += obj/linuxkpi/networkheadercore.o obj/linuxkpi/e1000e_timecounter.o obj/linuxkpi/e1000e_hexdump.o $(E1000E_OBJ)
    endif
endif

# ALLOC_TRACK=1 records the call chain of every live slab allocation, for
# hunting leaks; see alloctrack/track_d_alloc_track.v. It costs a 7 MiB table and a lock on
# every allocation, so it is off unless asked for.
ifeq ($(ALLOC_TRACK),1)
    override VFLAGS += -d alloc_track
    override CPPFLAGS += -DVINIX_ALLOC_TRACK
endif

ifeq ($(PROD),false)
    override VFLAGS += -warn-about-allocs
else
    override VFLAGS += -prod
    override CPPFLAGS += -DPROD
endif

ifeq ($(SERIAL_LOG),1)
    override VFLAGS += -d serial_log
endif

# V's -os vinix sets __vinix__ in the V layer but does NOT emit #define __vinix__
# in the generated C. The C runtime (builtin__print, write_buf_to_fd) needs it to
# route output through write() -> kwrite() instead of being a no-op.
override CPPFLAGS += -D__vinix__

# Use "find" to glob all *.v, *.c, and *.S files in the tree and obtain the
# object and header dependency file names.
# Exclude arch-specific modules not matching the target architecture.
ifeq ($(ARCH),aarch64)
override VFILES := $(shell find -L * -type f -name '*.v' \
    ! -path 'obj/*' \
    ! -path 'x86/*' \
    ! -path 'acpi/*' \
    ! -path 'uacpi/*' \
    ! -path 'dev/ata/*' \
    ! -path 'dev/hda/*' \
    ! -path 'dev/mouse/*' \
    ! -path 'dev/nvme/*' \
    ! -path 'dev/serial/*' \
    ! -path 'time/pit.v' \
    ! -path 'syscall/syscall.v' \
    ! -path 'userland/userland.v' \
    ! -name 'katomic.v' \
    ! -name 'klock.v' \
    ! -name '*_amd64.v' \
    | LC_ALL=C sort)
override ASFILES := $(shell cd asm && find -L * -type f -name '*.S' \
    ! -name 'int_thunks_asm.S' \
    ! -path 'x86_64/*' \
    | LC_ALL=C sort)
else
override VFILES := $(shell find -L * -type f -name '*.v' \
    ! -path 'obj/*' \
    ! -path 'aarch64/*' \
    ! -path 'apple/*' \
    ! -path 'devicetree/*' \
    ! -path 'drm/*' \
    ! -path 'gpu/*' \
    ! -path 'dev/pointerdev/*' \
    ! -path 'syscall/common.v' \
    ! -name '*_aarch64.v' \
    ! -name '*_arm64.v' \
    | LC_ALL=C sort)
override ASFILES := $(shell cd asm && find -L * -type f -name '*.S' \
    ! -path 'aarch64/*' \
    | LC_ALL=C sort)
endif

override CFILES := $(shell cd c && find -L * -type f -name '*.c' | LC_ALL=C sort)
# Keep generated C and assembly objects below distinct subdirectories. In
# particular, c/uacpi used to create obj/uacpi, which V then mistook for the
# imported `uacpi` package while compiling obj/vsrc.
override COBJ := $(addprefix obj/c/,$(CFILES:.c=.c.o))
override ASOBJ := $(addprefix obj/asm/,$(ASFILES:.S=.S.o))
override OBJ := $(COBJ) $(ASOBJ) $(LINUXKPI_OBJ) $(LINUXKPI_LIB) $(ACPI_SYNC_OBJ)
override OBJ += obj/nanoprintf.o
ifeq ($(ARCH),x86_64)
override OBJ += obj/heap_benchmark.c.o
endif
override HEADER_DEPS := $(addprefix obj/c/,$(CFILES:.c=.c.d)) $(addprefix obj/asm/,$(ASFILES:.S=.S.d))

# Default target. This must come first, before header dependencies.
.PHONY: all
all: bin/$(OUTPUT)
$(LINUXKPI_COBJ): $(V_CONFIG_STAMP)

# A source date changes compiler and linker inputs even when the source
# timestamps stay fixed. GNU Make 3.81 only observes whole seconds, so a
# replacement stamp needs to be newer than objects from the previous build.
.PHONY: kernel-source-date
obj/.kernel-source-date: kernel-source-date
	@mkdir -p obj
	@printf '%s\n' "$$SOURCE_DATE_EPOCH" > $@.tmp
	@if cmp -s $@.tmp $@; then \
		rm -f $@.tmp; \
	else \
		sleep 1 && touch $@.tmp && mv -f $@.tmp $@; \
	fi

ifeq ($(ACPI_SYNC_TEST),1)
ACPI_SYNC_V_ARCH := $(if $(filter aarch64,$(ARCH)),arm64,amd64)
obj/acpi-sync/native.c: ../tests/acpi-sync/nativefixture/core.v ../tests/acpi-sync/native-abi.h ../tests/acpi-sync/compile-v-native ../tests/acpi-sync/compile-v-native.v ../tests/apple-protocols/fixturecompiler/controller.v ../tests/linuxkpi/hosttest/module.v $(V_CONFIG_STAMP)
	mkdir -p "$(@D)"
	../tests/acpi-sync/compile-v-native $@ --arch $(ACPI_SYNC_V_ARCH)

obj/acpi-sync/native.o: obj/acpi-sync/native.c GNUmakefile $(V_CONFIG_STAMP)
	$(CC) $(CFLAGS) $(CPPFLAGS) -I ../tests/acpi-sync -Wno-unused-function -std=gnu11 -c $< -o $@

-include obj/acpi-sync/native.d
endif

ifeq ($(LINUXKPI),1)
.PHONY: linuxkpi-verify
linuxkpi-verify:
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/upstream_source.v verify --base "$(dir $(LINUXKPI_SOURCE_DIR))"
all: linuxkpi-verify

$(LINUXKPI_OBJ) $(LINUXKPI_COBJ): | linuxkpi-verify

# Native argument/lvalue adapters are generated from exported V signatures and
# structured ABI metadata. Their headers contain no maintained algorithms.
$(LINUXKPI_COBJ) $(LINUXKPI_OBJ) obj/linuxkpi/exchange128core.o obj/blob.c.o: $(LINUXKPI_GENERATED_HEADERS)

LINUXKPI_V_TOOL_HELPERS := $(wildcard ../tests/linuxkpi/hosttest/*.v ../tests/linuxkpi/hosttest/*.h) ../build-support/run-v-tool.sh ../build-support/find-v.sh
LINUXKPI_ABI_GENERATOR := ../tests/linuxkpi/generate_abi.v $(LINUXKPI_V_TOOL_HELPERS)
LINUXKPI_BOUNDS_GENERATOR := ../tests/linuxkpi/generate_bounds.v $(LINUXKPI_V_TOOL_HELPERS)
LINUXKPI_DRIVER_HEADER_GENERATOR := ../tests/linuxkpi/generate_driver_header.v $(LINUXKPI_V_TOOL_HELPERS) linuxkpi/upstream.json GNUmakefile

obj/linuxkpi/include/vinix/spinlock_adapters.h: linuxkpi/abi/spinlock.json $(LINUXKPI_ABI_GENERATOR) linuxkpi/headercore/primitive.v
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/generate_abi.v $< $@

obj/linuxkpi/include/vinix/atomic_exchange.h: linuxkpi/abi/atomic-exchange.json $(LINUXKPI_ABI_GENERATOR) linuxkpi/exchangecore/core.v linuxkpi/exchange128core/core.v
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/generate_abi.v $< $@

obj/linuxkpi/include/vinix/integer_policy.h: linuxkpi/abi/overflow.json $(LINUXKPI_ABI_GENERATOR) linuxkpi/headercore/policy.v
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/generate_abi.v $< $@

# Keep unsupported task/MM operations as their exact original declarations.
# The generator checks the pinned header and preserves every other original
# byte and configuration branch; it supplies no address-space runtime.
obj/linuxkpi/include/linux/sched/mm.h: $(LINUXKPI_SOURCE_DIR)/include/linux/sched/mm.h ../tests/linuxkpi/generate_sched_mm.v $(LINUXKPI_V_TOOL_HELPERS) linuxkpi/upstream.json GNUmakefile
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/generate_sched_mm.v $< $@
# A successful build validation also updates dependency ordering when the
# generator changed but its pinned output bytes remained identical.
	touch $@

obj/linuxkpi/include/asm/elf.h: $(LINUXKPI_SOURCE_DIR)/arch/x86/include/asm/elf.h $(LINUXKPI_DRIVER_HEADER_GENERATOR)
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/generate_driver_header.v elf $< $@
	touch $@

obj/linuxkpi/include/linux/mm.h: $(LINUXKPI_SOURCE_DIR)/include/linux/mm.h $(LINUXKPI_DRIVER_HEADER_GENERATOR)
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/generate_driver_header.v mm $< $@
	touch $@

obj/linuxkpi/include/linux/ioprio.h: $(LINUXKPI_SOURCE_DIR)/include/linux/ioprio.h $(LINUXKPI_DRIVER_HEADER_GENERATOR)
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/generate_driver_header.v ioprio $< $@
	touch $@

# Preserve original socket/reclaim records while requiring native ownership
# for the task-local operations this runtime does not provide.
obj/linuxkpi/include/net/sock.h: $(LINUXKPI_SOURCE_DIR)/include/net/sock.h $(LINUXKPI_DRIVER_HEADER_GENERATOR)
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/generate_driver_header.v sock $< $@
	touch $@

obj/linuxkpi/include/linux/swap.h: $(LINUXKPI_SOURCE_DIR)/include/linux/swap.h $(LINUXKPI_DRIVER_HEADER_GENERATOR)
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/generate_driver_header.v swap $< $@
	touch $@

# Compiler-derived bounds use the actual native MMU/config/header profile.
# Reevaluate the command stamp on every invocation, preserving its timestamp
# when flags are unchanged. Header dependencies include all discovered inputs.
.PHONY: linuxkpi-bounds-command
obj/linuxkpi/.bounds-command: linuxkpi-bounds-command
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/generate_bounds.v --source-dir "$(LINUXKPI_SOURCE_DIR)" --archive "$(LINUXKPI_ARCHIVE)" --command-stamp $@ --cc "$(CC)" -- $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) -std=gnu11

$(LINUXKPI_BOUNDS_HEADER): $(LINUXKPI_ABI_HEADERS) $(LINUXKPI_SCHED_MM_HEADER) $(LINUXKPI_DRIVER_HEADERS) obj/linuxkpi/.bounds-command $(LINUXKPI_BOUNDS_GENERATOR) linuxkpi/upstream.json linuxkpi/include/generated/autoconf.h $(LINUXKPI_ARCHIVE) GNUmakefile $(V_CONFIG_STAMP)
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/generate_bounds.v --source-dir "$(LINUXKPI_SOURCE_DIR)" --archive "$(LINUXKPI_ARCHIVE)" --output $@ --cc "$(CC)" -- $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) -std=gnu11
# Native consumers must recompile after a compiler/config change even when
# numeric bounds are equal. Mark successful validation newer than its inputs;
# the standalone generator still preserves unchanged bytes and timestamps.
	touch $@

-include $(LINUXKPI_BOUNDS_HEADER).d

obj/linuxkpi/exchangecore.c obj/linuxkpi/exchange128core.c: obj/linuxkpi/%.c: linuxkpi/%/core.v ../tests/linuxkpi/generate_module.v $(LINUXKPI_V_TOOL_HELPERS) $(V_CONFIG_STAMP)
	mkdir -p "$(@D)"
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/generate_module.v linuxkpi/$* $@ --arch amd64 -d nofloat

obj/linuxkpi/exchangecore.o obj/linuxkpi/exchange128core.o: obj/linuxkpi/%.o: obj/linuxkpi/%.c GNUmakefile $(V_CONFIG_STAMP)
	$(CC) $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) -Wno-unused-function -Wno-atomic-alignment -std=gnu11 -c $< -o $@

obj/linuxkpi/exchange128.a: obj/linuxkpi/exchange128core.o
	$(AR) rcs $@ $<

-include obj/linuxkpi/exchange128core.d

ifeq ($(LINUXKPI_E1000E),1)
E1000E_IMPORTER := ../tests/linuxkpi/e1000e_source.v $(LINUXKPI_V_TOOL_HELPERS) linuxkpi/upstream.json
E1000E_MANIFEST := $(E1000E_SOURCE)/.vinix-e1000e.json

$(E1000E_MANIFEST): $(E1000E_IMPORTER) $(LINUXKPI_ARCHIVE)
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/e1000e_source.v prepare "$(LINUXKPI_SOURCE_DIR)" "$(LINUXKPI_ARCHIVE)" "$(E1000E_SOURCE)"
	touch $@

.PHONY: linuxkpi-e1000e-verify
linuxkpi-e1000e-verify: $(E1000E_MANIFEST)
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/e1000e_source.v verify "$(LINUXKPI_SOURCE_DIR)" "$(LINUXKPI_ARCHIVE)" "$(E1000E_SOURCE)"

$(E1000E_OBJ) obj/linuxkpi/networkheadercore.o obj/linuxkpi/e1000e_timecounter.o obj/linuxkpi/e1000e_hexdump.o: | linuxkpi-e1000e-verify

obj/linuxkpi/networkheadercore.c: $(wildcard linuxkpi/networkheadercore/*.v) $(wildcard c/linuxkpi_network*_v_contract.h c/linuxkpi_pci*_v_contract.h) ../tests/linuxkpi/generate_module.v $(LINUXKPI_V_TOOL_HELPERS) $(V_CONFIG_STAMP)
	mkdir -p "$(@D)"
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/generate_module.v linuxkpi/networkheadercore $@ --arch amd64 -d nofloat

obj/linuxkpi/networkheadercore.o: obj/linuxkpi/networkheadercore.c GNUmakefile $(V_CONFIG_STAMP) $(E1000E_MANIFEST)
	$(CC) $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) $(E1000E_CPPFLAGS) -DKBUILD_BASENAME='"network"' -DKBUILD_MODNAME='"vinix_network"' -D__KBUILD_MODNAME=kmod_vinix_network -Werror=implicit-function-declaration -Werror=incompatible-pointer-types -Werror=return-type -ferror-limit=0 -Wno-unused-function -std=gnu11 -c $< -o $@

# Reuse the driver's original clock conversion helper without a local C port.
obj/linuxkpi/e1000e_timecounter.o: GNUmakefile $(V_CONFIG_STAMP) $(E1000E_MANIFEST)
	mkdir -p "$(@D)"
	$(CC) $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) $(E1000E_CPPFLAGS) -Werror=implicit-function-declaration -Werror=incompatible-pointer-types -std=gnu11 -DKBUILD_BASENAME='"timecounter"' -DKBUILD_MODNAME='"e1000e"' -D__KBUILD_MODNAME=kmod_e1000e -c "$(E1000E_SOURCE)/kernel/time/timecounter.c" -o $@

# Reuse original bounded hex formatting and printk dispatch for driver dumps.
obj/linuxkpi/e1000e_hexdump.o: GNUmakefile $(V_CONFIG_STAMP) $(E1000E_MANIFEST)
	mkdir -p "$(@D)"
	$(CC) $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) $(E1000E_CPPFLAGS) -Werror=implicit-function-declaration -Werror=incompatible-pointer-types -std=gnu11 -DKBUILD_BASENAME='"hexdump"' -DKBUILD_MODNAME='"e1000e"' -D__KBUILD_MODNAME=kmod_e1000e -c "$(E1000E_SOURCE)/lib/hexdump.c" -o $@

obj/linuxkpi/e1000e/%.o: GNUmakefile $(V_CONFIG_STAMP) $(E1000E_MANIFEST)
	mkdir -p "$(@D)"
	$(CC) $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) $(E1000E_CPPFLAGS) -Werror=implicit-function-declaration -Werror=incompatible-pointer-types -std=gnu11 -DKBUILD_BASENAME='"$*"' -DKBUILD_MODNAME='"e1000e"' -D__KBUILD_MODNAME=kmod_e1000e -DKBUILD_MODFILE='"drivers/net/ethernet/intel/e1000e/e1000e"' -c "$(E1000E_DRIVER)/$*.c" -o $@
endif

# The original SipHash translation unit expects Kbuild export declarations.
obj/linuxkpi/siphash.o: override CPPFLAGS += -include linux/export.h

# This isolated V module uses the unchanged upstream inline/header primitives.
# Its generated C is a build artifact and does not join the main kernel blob.
obj/linuxkpi/headercore.c: $(wildcard linuxkpi/headercore/*.v) $(wildcard c/linuxkpi_*_v_contract.h) ../tests/linuxkpi/compile_primitives.v $(wildcard ../tests/linuxkpi/hosttest/*.v) ../build-support/run-v-tool.sh ../build-support/find-v.sh $(V_CONFIG_STAMP)
	mkdir -p "$$(dirname $@)"
	../build-support/run-v-tool.sh ../tests/linuxkpi/compile_primitives.v --arch amd64 $@

obj/linuxkpi/headercore.o: obj/linuxkpi/headercore.c GNUmakefile $(V_CONFIG_STAMP)
	$(CC) $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) -Wno-unused-function -std=gnu11 -c $< -o $@

# Independent diagnostic V fixtures call the actual upstream header ABI in
# separate objects. The frozen original C goldens remain in Git history.
$(LINUXKPI_FIXTURE_C): obj/linuxkpi/%.c: linuxkpi/%/core.v $(wildcard c/linuxkpi_*_v_contract.h) ../tests/linuxkpi/compile_v_fixture.v $(LINUXKPI_V_TOOL_HELPERS) $(V_CONFIG_STAMP)
	mkdir -p "$$(dirname $@)"
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/linuxkpi/compile_v_fixture.v $* $@

$(LINUXKPI_FIXTURE_OBJ): obj/linuxkpi/%.o: obj/linuxkpi/%.c GNUmakefile $(V_CONFIG_STAMP)
	$(CC) $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) -Wno-unused-function -std=gnu11 -c $< -o $@

obj/linuxkpi/%.o: $(LINUXKPI_SOURCE_DIR)/lib/%.c GNUmakefile $(V_CONFIG_STAMP)
	mkdir -p "$(@D)"
	$(CC) $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) -std=gnu11 -c $< -o $@

obj/linuxkpi/i915_config.o: $(LINUXKPI_SOURCE_DIR)/drivers/gpu/drm/i915/i915_config.c GNUmakefile $(V_CONFIG_STAMP)
	mkdir -p "$(@D)"
	$(CC) $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) -std=gnu11 -c $< -o $@

obj/linuxkpi/intel_qp_tables.o: $(LINUXKPI_SOURCE_DIR)/drivers/gpu/drm/i915/display/intel_qp_tables.c GNUmakefile $(V_CONFIG_STAMP)
	mkdir -p "$(@D)"
	$(CC) $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) -std=gnu11 -c $< -o $@

obj/linuxkpi/i915_memcpy.o: $(LINUXKPI_SOURCE_DIR)/drivers/gpu/drm/i915/i915_memcpy.c GNUmakefile $(V_CONFIG_STAMP)
	mkdir -p "$(@D)"
	$(CC) $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) -std=gnu11 -c $< -o $@

# Preserve the four object/module identities supplied by the pinned i915 Kbuild.
obj/linuxkpi/i915_sw_fence.o: $(LINUXKPI_SOURCE_DIR)/drivers/gpu/drm/i915/i915_sw_fence.c GNUmakefile $(V_CONFIG_STAMP)
	mkdir -p "$(@D)"
	$(CC) $(CFLAGS) $(CPPFLAGS) $(LINUXKPI_CPPFLAGS) -std=gnu11 -DKBUILD_BASENAME='"i915_sw_fence"' -DKBUILD_MODNAME='"i915"' -D__KBUILD_MODNAME=kmod_i915 -DKBUILD_MODFILE='"drivers/gpu/drm/i915/i915"' -c $< -o $@
endif

# Compile the maintained V sampler separately so benchmark callers can use
# identical GCC flags for this object on Vinix and XNU.
ifeq ($(ARCH),x86_64)
obj/heap_benchmark.c: $(wildcard heapbench/*.v) ../tests/native-generators/main.v $(wildcard ../tests/native-generators/generators/*.v) c/heap_benchmark_v.h
	mkdir -p obj
	V="$(V)" sh ../build-support/run-v-tool.sh ../tests/native-generators/main.v sampler $@

obj/heap_benchmark.c.o: obj/heap_benchmark.c c/heap_benchmark_v.h GNUmakefile $(V_CONFIG_STAMP)
	$(CC) $(CFLAGS) $(CPPFLAGS) -c $< -o $@
endif

# Include header dependencies.
-include obj/blob.c.d obj/heap_benchmark.c.d $(HEADER_DEPS) $(LINUXKPI_OBJ:.o=.d)

# Link rules for building the C compiler runtime.
cc-runtime-$(ARCH)/cc-runtime.a: GNUmakefile cc-runtime/*
	rm -rf cc-runtime-$(ARCH)
	cp -r cc-runtime cc-runtime-$(ARCH)
	$(MAKE) -C cc-runtime-$(ARCH) -f cc-runtime.mk \
		CC="$(CC)" \
		AR="$(AR)" \
		CFLAGS="$(CFLAGS)" \
		CPPFLAGS='-isystem ../freestnd-c-hdrs -DCC_RUNTIME_NO_FLOAT'

# Link rules for the final executable.
bin/$(OUTPUT): GNUmakefile $(if $(filter aarch64,$(ARCH)),linker-aarch64.ld,linker.ld) obj/blob.c.o $(OBJ) cc-runtime-$(ARCH)/cc-runtime.a
	mkdir -p "$$(dirname $@)"
ifeq ($(ARCH),aarch64)
	$(LD_AARCH64) $(LDFLAGS_DIRECT) obj/blob.c.o $(OBJ) cc-runtime-$(ARCH)/cc-runtime.a -o $@
else
ifneq ($(strip $(LD_X86_64)),)
	$(LD_X86_64) $(LDFLAGS_DIRECT_X86_64) obj/blob.c.o $(OBJ) cc-runtime-$(ARCH)/cc-runtime.a -o $@
else
	$(CC) $(CFLAGS) $(LDFLAGS) obj/blob.c.o $(OBJ) cc-runtime-$(ARCH)/cc-runtime.a -o $@
endif
endif

$(V_CONFIG_STAMP):
	mkdir -p obj
	rm -f obj/.v-config-*
	touch $@

ifeq ($(ARCH),aarch64)
$(ARM64_C_CONFIG_STAMP):
	mkdir -p obj
	rm -f obj/.arm64-march-*
	touch $@
$(OBJ) obj/blob.c.o cc-runtime-$(ARCH)/cc-runtime.a: $(ARM64_C_CONFIG_STAMP)
endif

# The native capture entry follows the same switch as its V implementation.
obj/asm/aarch64/alloc_track.S.o obj/asm/x86_64/alloc_track.S.o: $(V_CONFIG_STAMP)
obj/asm/aarch64/printf_abi.S.o: asm/aarch64/varargs.inc
obj/asm/x86_64/printf_abi.S.o: asm/x86_64/varargs.inc
obj/asm/aarch64/linuxkpi_varargs.S.o: asm/aarch64/varargs.inc $(V_CONFIG_STAMP)
obj/asm/x86_64/linuxkpi_varargs.S.o: asm/x86_64/varargs.inc $(V_CONFIG_STAMP)
obj/asm/aarch64/linuxkpi_storage.S.o obj/asm/x86_64/linuxkpi_storage.S.o: $(V_CONFIG_STAMP)
obj/asm/x86_64/linuxkpi_fixture_abi.S.o: $(V_CONFIG_STAMP)
obj/asm/x86_64/linuxkpi_irq_probe.S.o: $(V_CONFIG_STAMP)
obj/asm/int_thunks_asm.S.o: $(V_CONFIG_STAMP)
obj/asm/aarch64/linuxkpi_printk_fixture_abi.S.o: asm/aarch64/varargs.inc $(V_CONFIG_STAMP)
obj/asm/x86_64/linuxkpi_printk_fixture_abi.S.o: asm/x86_64/varargs.inc $(V_CONFIG_STAMP)
obj/asm/aarch64/linuxkpi_workqueue_abi.S.o: asm/aarch64/varargs.inc $(V_CONFIG_STAMP)
obj/asm/x86_64/linuxkpi_workqueue_abi.S.o: asm/x86_64/varargs.inc $(V_CONFIG_STAMP)

# Compile the unchanged upstream implementation header directly. Its C source
# remains third-party; all first-party output policy and ABI bridges are V/asm.
obj/nanoprintf.o: c/nanoprintf.h GNUmakefile
	mkdir -p "$$(dirname $@)"
	$(CC) $(CFLAGS) $(CPPFLAGS) -x c -DNANOPRINTF_IMPLEMENTATION \
		-DNANOPRINTF_USE_FIELD_WIDTH_FORMAT_SPECIFIERS=1 \
		-DNANOPRINTF_USE_PRECISION_FORMAT_SPECIFIERS=1 \
		-DNANOPRINTF_USE_FLOAT_FORMAT_SPECIFIERS=0 \
		-DNANOPRINTF_USE_LARGE_FORMAT_SPECIFIERS=1 \
		-DNANOPRINTF_USE_BINARY_FORMAT_SPECIFIERS=1 \
		-DNANOPRINTF_USE_WRITEBACK_FORMAT_SPECIFIERS=1 -c $< -o $@

obj/blob.c.o: GNUmakefile $(VFILES) $(V_CONFIG_STAMP) $(KERNEL_C_NORMALIZER_DEPS)
	mkdir -p "$$(dirname $@)"
	rm -rf obj/vsrc
	for f in $(VFILES); do mkdir -p "obj/vsrc/$$(dirname $$f)" && ln -sf "$(CURDIR)/$$f" "obj/vsrc/$$f"; done
# The modules live beside main.v, so V looks them up under the nearest v.mod.
# Give the filtered tree its own v.mod, or that root would be $(CURDIR) and the
# arch-specific files this build deliberately left out of VFILES would be read
# back from the originals.
	cp v.mod obj/vsrc/v.mod
	$(V) $(VFLAGS) -o obj/blob.c obj/vsrc
	sed 's/call 0(/call *(/g;/Wimplicit-function-declaration/d' < obj/blob.c > obj/blob.c.tmp
ifneq ($(KERNEL_C_NORMALIZER),)
	V="$(V)" sh ../build-support/run-v-tool.sh $(KERNEL_C_NORMALIZER) obj/blob.c.tmp obj/blob.c
	rm -f obj/blob.c.tmp
else
	mv obj/blob.c.tmp obj/blob.c
endif
	$(CC) $(CFLAGS) $(CPPFLAGS) -DVINIX_V_RUNTIME -w -c obj/blob.c -o $@

# Compilation rules for *.c files.
obj/c/%.c.o: c/%.c GNUmakefile
	mkdir -p "$$(dirname $@)"
	$(CC) $(CFLAGS) $(CPPFLAGS) -c $< -o $@

# Compilation rules for *.S files.
obj/asm/%.S.o: asm/%.S GNUmakefile
	mkdir -p "$$(dirname $@)"
	$(CC) $(CFLAGS) $(CPPFLAGS) -c $< -o $@

$(OBJ) obj/blob.c.o cc-runtime-$(ARCH)/cc-runtime.a: obj/.kernel-source-date
ifeq ($(ARCH),x86_64)
obj/heap_benchmark.c: obj/.kernel-source-date
endif

# Remove object files and the final executable.
.PHONY: clean
clean:
	rm -rf bin obj cc-runtime-x86_64 cc-runtime-aarch64

# Remove everything built and generated including downloaded dependencies.
.PHONY: distclean
distclean: clean
	rm -rf freestnd-c-hdrs cc-runtime c/flanterm c/nanoprintf* c/uacpi uacpi-repository c/lwip lwip-repository

# Install the final built executable to its final on-root location.
.PHONY: install
install: all
	install -d "$(DESTDIR)$(PREFIX)/share/$(OUTPUT)"
	install -m 644 bin/$(OUTPUT) "$(DESTDIR)$(PREFIX)/share/$(OUTPUT)/"

# Try to undo whatever the "install" target did.
.PHONY: uninstall
uninstall:
	rm -f "$(DESTDIR)$(PREFIX)/share/$(OUTPUT)/$(OUTPUT)"
	-rmdir "$(DESTDIR)$(PREFIX)/share/$(OUTPUT)"
