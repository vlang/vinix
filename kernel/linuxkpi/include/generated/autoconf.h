/* SPDX-License-Identifier: GPL-2.0-or-later */
/* This compatibility build has an explicit, fixed x86-64 target. */
#ifndef VINIX_LINUX_AUTOCONF_H
#define VINIX_LINUX_AUTOCONF_H
#define CONFIG_64BIT 1
#define CONFIG_X86 1
#define CONFIG_X86_64 1
/* x86 supplies its own module architecture record even in built-in headers. */
#define CONFIG_HAVE_MOD_ARCH_SPECIFIC 1
/* Original x86 Kconfig always selects the architecture encryption headers.
 * Native AMD/X86 encryption services remain disabled; their original absent
 * configuration supplies the zero SME/SEV masks used by page-table types. */
#define CONFIG_ARCH_HAS_MEM_ENCRYPT 1
/* Original x86 Kconfig selects its genuine special-PTE bit helpers. */
#define CONFIG_ARCH_HAS_PTE_SPECIAL 1
/* Exact x86 Kconfig selection avoids the generic duplicate frame helper.
 * FRAME_POINTER/HARDENED_USERCOPY remain disabled: this declares no native
 * Linux stack-bound validation service. */
#define CONFIG_HAVE_ARCH_WITHIN_STACK_FRAMES 1
/* Native user mappings use hardware page tables. This selects the genuine
 * MMU header layout; Linux page ownership and GPU mappings remain separate. */
#define CONFIG_MMU 1
/* Native x86 paging supports Limine's four- and five-level modes. Select the
 * genuine five-level-capable type ABI; Linux page ownership and runtime
 * geometry bindings remain separate dependencies. */
#define CONFIG_X86_5LEVEL 1
#define CONFIG_PGTABLE_LEVELS 5
#define CONFIG_SMP 1
#define CONFIG_NR_CPUS 256
/* Match the ordinary Linux base profile. BASE_SMALL is an integer selector
 * used by genuine IDR/radix records; it must have an explicit value. */
#define CONFIG_BASE_FULL 1
#define CONFIG_BASE_SMALL 0
/* Native non-RT IRQ work uses a real local-APIC interrupt on its target CPU.
 * NMI enqueue, hotplug and tickless idle are separate unsupported contexts. */
#define CONFIG_IRQ_WORK 1
#define CONFIG_X86_LOCAL_APIC 1
/* Ordinary process/IRQ capture uses a native owned-byte logger. NMI entry,
 * panic bypass and device log metadata are separate pending services. */
#define CONFIG_PRINTK 1
#define CONFIG_MESSAGE_LOGLEVEL_DEFAULT 4
#define CONFIG_CONSOLE_LOGLEVEL_DEFAULT 7
#define CONFIG_CONSOLE_LOGLEVEL_QUIET 4
/* Select the genuine SMP, non-PREEMPT_RCU reader/declaration ABI. Native grace
 * periods use immutable boot CPUs; no Linux tree/hotplug implementation is
 * imported. SRCU retains its independent reader/grace-period state. */
#define CONFIG_TREE_RCU 1
#define CONFIG_TREE_SRCU 1
/* Do not alias NMI entrypoints to readers using the native per-CPU registry. */
#define CONFIG_NEED_SRCU_NMI_SAFE 1
/* Task identity and ordinary waits are backed by the native Thread. */
#define CONFIG_THREAD_INFO_IN_TASK 1
/* Tiger Lake has 64-byte cache lines; there is no NUMA configuration here. */
#define CONFIG_X86_L1_CACHE_SHIFT 6
#define CONFIG_X86_INTERNODE_CACHE_SHIFT 6
/* Native tick frequency and Linux timeout conversion units. */
#define CONFIG_HZ 1000
/* Pinned i915 Kconfig.profile default; no fence execution is implied. */
#define CONFIG_DRM_I915_FENCE_TIMEOUT 10000
#if defined(VINIX_LINUXKPI_HOST_TEST) && defined(__APPLE__)
/* Mach-O has no ELF .data..cacheline_aligned section. Keep its alignment. */
#define __cacheline_aligned __attribute__((__aligned__(64)))
#endif
#endif
