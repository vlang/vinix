# Vinix roadmap to 1.0

Planning baseline: 9 October 2026. This roadmap is based on the current repository
implementation and its status documents. It proposes work and release criteria;
it does not certify the existing implementations or promise release dates.

## Goal and definition of parity

Vinix 1.0 should be a complete daily-use operating system with feature parity
with macOS, mainstream desktop Linux, and Windows. A user should be able to
install it, connect devices, work, develop software, play games, protect their
data, and maintain the machine without relying on another operating system.

Parity means comparable capabilities and complete workflows across the union
of those platforms' features. It includes the kernel, hardware, desktop,
applications, administration, accessibility, interoperability, and developer
tools. Matching the appearance of a desktop or launching a demonstration app
does not establish parity.

Before implementation is marked complete:

- Select named macOS, Windows, and Linux distribution/desktop releases as
  reference systems and record their versions. Update the comparison at each
  milestone so the target remains explicit as those platforms evolve.
- Turn the backlog below into a feature matrix. Each item needs an owner,
  dependencies, implementation status, supported architectures/devices,
  acceptance workflow, and links to reproducible evidence.
- Use `open`, `partial`, `implemented`, and `qualified` states. Only `qualified`
  closes a 1.0 requirement. Host tests, VM tests, and physical hardware results
  must remain distinguishable.
- Provide a native capability or an integrated, maintained port. Users should
  have coherent settings, permissions, file dialogs, clipboard, notifications,
  accessibility, and lifecycle behavior regardless of the application's origin.
- Track proprietary services, restricted APIs, firmware, DRM, and anti-cheat
  dependencies explicitly. Provide interoperable alternatives where possible;
  disclose unavailable workflows instead of claiming universal compatibility.

Full feature parity does not require copying every private kernel API, supporting
every peripheral ever made, or reproducing a vendor's account infrastructure.
Hardware coverage must be published, application compatibility must be measured,
and equivalent user capabilities must be demonstrated. macOS desktop application
compatibility is a separate project from the existing iOS runtime.

All workstreams below are pre-1.0 targets. The milestones order the work; they
do not defer difficult parity requirements until after 1.0. If the agreed
feature matrix remains incomplete, Vinix should remain pre-1.0.

## Starting point

The repository already contains substantial implementation. These foundations
need extension and qualification rather than replacement with another prototype.
Existing status documents are dated evidence and must be reconciled with current
code; this roadmap does not reclassify their historical test results.

| Area | Existing foundation | Work still needed for parity |
| --- | --- | --- |
| Kernel and userland | x86-64 and AArch64 builds; Linux-compatible interfaces; Alpine/musl userland; SMP, NUMA and real-time scheduling | Complete ABI semantics, paging, scalability, hardening, lifetime and long-running reliability checks. See [kernel comparison status](docs/macos-xnu-implementation-status.md) and [integrated gap status](docs/openbsd-feature-implementation.md). |
| Memory pressure | Cache reclaim, mapped-file aging/writeback, pressure reporting, allocation reserves, compressed anonymous memory, encrypted swap, process OOM recovery and bounded creator-charged kernel resources | Resource groups, pressure notification policy and continued lifetime/stress qualification. See [anonymous paging](docs/anonymous-paging.md), [kernel resource limits](docs/kernel-resources.md) and [OOM behavior and limits](tests/oom/README.md). |
| Storage and installation | ext2, persistent VM roots, block drivers, flush paths, optional verified root and an M1 installer | Crash-safe filesystem, encryption, snapshots, autonomous disk boot, recovery and physical storage qualification. See [image installation](README.md#download-an-image), [M1 installer](installer/macos/README.md) and [ANS limits](docs/apple-ans-rw-root.md). |
| Native desktop | Window management, tiling, overview, workspaces, taskbar, Settings, Files and 21 native utilities | Multiple displays, full desktop services, accessibility and remaining utility workflows. See [window experience](desktop/WINDOW_EXPERIENCE.md), [utility inventory](desktop/UTILITIES.md) and [Settings](desktop/SETTINGS.md). |
| Networking and peripherals | Ethernet networking, IPv4/IPv6, selected USB/input paths, sound playback, experimental M1 Wi-Fi and Apple drivers | General hotplug/classes, wireless IP connectivity, Bluetooth, recording, peripheral coverage and power management. See [networking status](docs/openbsd-feature-implementation.md#networking), [Wi-Fi limits](docs/apple-wifi.md) and [M1 audio](docs/m1-speakers.md). |
| Graphics | Native framebuffer composition, X11, an AArch64 Hyprland path, VirtIO graphics work and Apple/Intel bring-up | Qualified hardware GPU/display pipelines, complete driver integration, resets and interoperable composition. See [i915 integration](docs/linux-i915.md#remaining-driver-integration) and [M1 AGX](docs/m1-agx-bringup.md). |
| Applications | Package frontend, browsers, office/media ports, Wine, x86 translation and iOS/Android subsets | Broad compatibility qualification, consistent desktop integration and macOS desktop runtime work. See [packages](README.md#packages-on-aarch64), [Wine](docs/wine.md), [iOS](docs/ios.md) and [Android](docs/android.md). |
| Security and sessions | Capabilities, mount policies, confinement mechanisms, accounts with an authentication service and a session manager, a record of security decisions, a credential store, optional authenticated UEFI/root and a persistent desktop profile | A desktop that logs in and runs as the person at it, secure default launch policy, and a complete deployment lifecycle. See [security scope](docs/security.md), [accounts](docs/accounts.md) and [single-user registration](desktop/registration_store.v). |
| Virtualization | Running as a VM guest; a small experimental Intel VT-x host interface; QEMU software emulation | General VM hosting, multiple vCPUs, practical memory sizes, additional architectures and device/lifecycle support. See [virtualization limits](docs/virtualization.md). |

Unchecked items below identify unfinished capabilities or acceptance work. They
do not imply that every component mentioned is absent from the current code.

## Milestones and dependency order

| Milestone | Deliverable | Exit criterion |
| --- | --- | --- |
| M0: establish the parity baseline | Versioned reference feature matrix, supported hardware list, reproducible builds and an inventory of current failures | Every requirement has an acceptance workflow; existing passing tests and unresolved failures are recorded against exact revisions. |
| M1: make the system safe to keep | Durable storage, recoverable installation/updates, real user identities, memory/resource recovery and production security defaults | Install, save, reboot, update, interrupt an update and recover without losing user data on each initial reference machine. |
| M2: finish the hardware platform | GPU/display, networking, audio, input, USB/Bluetooth and power management | A reference PC and M1 laptop complete the hardware workflows on physical devices, including repeated hotplug and sleep/resume. |
| M3: complete the everyday desktop | Desktop services, multiple displays, Files/search, accessibility, international text, media/printing and core applications | The full everyday workflow suite works through the UI for keyboard, pointer and assistive-technology users. |
| M4: complete the software ecosystem | Linux/Windows/macOS compatibility, application distribution, development, containers, VM hosting, remote work and organization integration | The published application and developer workload suites install and complete real tasks on each supported architecture. |
| M5: qualify 1.0 | Complete feature matrix, release engineering, audits, migration and performance/reliability qualification | All 1.0 gates below pass on a release candidate; no unresolved requirement is hidden behind a launcher, stub or unavailable service. |

Independent work can proceed together, but shared foundations come first:
durability before automatic updates and snapshots; identity before privileged
desktop services; device enumeration before settings; audio capture before
calling/recording; accessibility and text services before app-wide qualification;
isolation before containers and general VM hosting. Graphics, networking and
memory work must support application qualification on both architectures.

## Required workstreams

### 1. Installation, boot, updates and recovery

- [ ] Provide a guided installer for supported PCs and ARM machines: disk and
  partition selection, dual boot, encryption, users, locale and network setup.
- [ ] Boot an installed system from its own disk without keeping the installer
  ISO attached; support clean UEFI installs and preserve neighboring boot entries.
- [ ] Qualify the existing M1 installer, firmware handling and recovery route;
  publish exact supported models and installation prerequisites.
- [ ] Implement atomic, authenticated system updates with staged activation,
  interruption recovery, previous-version boot and rollback preserving user data.
- [ ] Manage configuration/schema migrations and package updates together, with
  visible progress, restart requirements and an offline update path.
- [ ] Ship recovery media and a recovery environment for filesystem checks,
  backup restoration, boot repair, account recovery and diagnostic collection.
- [ ] Add migration from Linux, Windows and macOS for supported files, accounts
  and settings, with conflict previews and a reversible import.

Acceptance: fresh install, dual boot, disk-only boot, upgrade, interrupted
upgrade, rollback and recovery are repeatable from published images.

### 2. Memory, process management and kernel reliability

- [x] Add disk-backed anonymous paging, encrypted swap, memory compression and
  pageout/refault with correct shared/private mapping behavior. See
  [implementation and limits](docs/anonymous-paging.md) and [acceptance tests](tests/paging/README.md).
- [x] Finish dirty/reference tracking and reclaim for mapped file pages; retain
  correct writeback through unmap, unlink, truncation and storage failures. See
  [implementation and limits](docs/mapped-file-paging.md) and [acceptance tests](tests/mapped-writeback/README.md).
- [x] Extend current OOM recovery to bounded, charged kernel resources, including
  files, descriptors, sockets, IPC, mappings and process/thread creation. See
  [implementation and limits](docs/kernel-resources.md) and [acceptance tests](tests/kernel-resources/README.md).
- [x] Complete resource groups: memory/CPU/I/O/PID limits, pressure notifications,
  workload accounting and predictable recovery from quota exhaustion. See
  [implementation and limits](docs/resource-groups.md) and [acceptance tests](tests/resource-groups/README.md).
- [x] Qualify fork/exec/exit, vfork/clone semantics, signals, timers, futexes and
  job control under SMP, cancellation, rapid process churn and resource pressure.
  See [implementation and qualification limits](docs/process-smp.md) and
  [acceptance tests](tests/process-smp/README.md).
- [x] Improve run-queue and allocator scalability, priority inheritance, workload
  QoS, heterogeneous-core placement and deadline-driven idle/timer coalescing.
  See [implementation and limits](docs/scheduler-qos.md) and
  [acceptance tests](tests/scheduler-qos/README.md).
- [x] Complete architecture-specific address-space/TLB work and large-page
  support where useful; verify protection and teardown during concurrent access.
  See [implementation and limits](docs/address-space-tlb.md) and
  [qualification](tests/tlb/README.md).
- [x] Eliminate measured per-operation retention and close unresolved kernel
  stress failures; audit generated V-to-C allocations and every new lifetime.
  See [implementation and qualification limits](docs/memory-retention.md) and
  [retention acceptance tests](tests/memory-retention/README.md).

Acceptance: repeated workloads stop growing memory after warmup, resource abuse
does not panic the machine, and the desktop remains usable during pressure.

### 3. Filesystems, storage and data protection

- [x] Ship a crash-safe primary filesystem with journaled or copy-on-write
  recovery; cover metadata ordering, rename/replace and mapped write durability.
  See [VJFS recovery guarantees and limits](docs/primary-filesystem.md) and
  [crash and lifetime acceptance tests](tests/fs-journal/README.md).
- [ ] Add volume management, storage pools/RAID, full-disk encryption, key recovery,
  online capacity management, TRIM/discard and storage health/error reporting.
  - [x] [Boot-local linear block volumes, raw capacity growth and I/O counters](docs/storage-volumes.md).
  - [x] [Protected raw TRIM/discard through volumes and partitions](docs/storage-volumes.md#trimdiscard).
  - [x] [Checksummed saved volume plans with verified disk identity and idempotent restore](docs/storage-volumes.md#saved-volume-plans).
  - [x] [Identity-based disk discovery and opt-in volume-plan restore before boot applications](docs/storage-volumes.md#discovery-and-boot-restore).
  - [x] [Multi-disk plan sets with global slot/extent preflight and boot replay](docs/storage-volumes.md#multi-disk-plan-sets).
  - [x] [Read-only AHCI ATA SMART identity, raw attributes and threshold health queries](docs/storage-volumes.md#ata-smart-health).
  - [x] [Read-only PCI NVMe controller identity, SMART/Health logs and critical-warning reporting](docs/storage-volumes.md#nvme-smarthealth).
  - [x] [Read-only Apple ANS controller identity and SMART/Health queries with pinned DMA and serialized shutdown](docs/storage-volumes.md#apple-ans-smarthealth).
  - [x] [Apple ANS namespace/partition I/O counters, shared physical identity and offline/error reporting](docs/storage-volumes.md#apple-ans-block-status).
  - [x] [Periodic storage health/error monitoring with counter deltas and persistent session exit status](docs/storage-volumes.md#periodic-storage-monitoring).
  - [x] [Periodic NVMe/ANS thermal and wear telemetry, full 128-bit hardware counter deltas and new media-error detection](docs/storage-volumes.md#nvme-and-ans-telemetry).
  - [x] [Atomic checksummed multi-disk plan bundles, complete-set publication and preflighted boot replay](docs/storage-volumes.md#atomic-multi-disk-bundles).
  - [x] [Offline capacity planning and explicit preflighted growth replay with stable generations and open descriptors](docs/storage-volumes.md#planned-capacity-growth).
  - [x] [Offline bundle inspection and read-only complete-set preflight with create/keep/grow action previews](docs/storage-volumes.md#bundle-inspection-and-preflight).
  - [x] [Offline mapping additions/removal with complete-set validation, atomic publication and separate live application](docs/storage-volumes.md#offline-mapping-configuration).
  - [x] [Offline disk enrollment and empty-member removal preserving desired mappings, atomic publication and live descriptors](docs/storage-volumes.md#offline-disk-membership).
  - [x] [Bounded aligned free-extent inspection and first-fit allocation preserving desired mappings and separate live protection](docs/storage-volumes.md#bounded-extent-allocation).
  - [x] [Explicit adoption of observed physical capacity growth with pinned identity verification, preserved desired mappings and new-tail allocation/replay](docs/storage-volumes.md#adopting-physical-capacity-growth).
  - [x] [Persistent multi-disk allocation pools with atomic membership, full-width free-capacity reporting and ordered contiguous allocation/replay](docs/storage-volumes.md#persistent-allocation-pools).
  - [x] [Pool eligibility expansion preserving allocation priority and bounded in-place desired mapping growth with durable retries and stable live descriptors](docs/storage-volumes.md#pool-expansion-and-mapping-growth).
  - [x] [Atomic ordered pool allocation batches with complete read-only placement previews, rollback on later failures and durable matching-row retries](docs/storage-volumes.md#atomic-pool-allocation-batches).
  - [x] [Nonblocking saved-plan writer locks covering source reads and atomic publication, pinned directory identity and automatic owner-exit recovery](docs/storage-volumes.md#saved-plan-writer-locking).
  - [x] [Atomic pool growth batches with complete read-only action previews, rollback on later failures and durable equal-size retries](docs/storage-volumes.md#atomic-pool-growth-batches).
  - [x] [Atomic pool eligibility expansion batches with complete read-only previews, rollback on later failures, preserved allocation priority and durable equal-end retries](docs/storage-volumes.md#atomic-pool-expansion-batches).
  - [x] [Atomic multi-disk physical capacity adoption with complete previews, pinned read-only devices, final identity/geometry rechecks and durable equal-capacity retries](docs/storage-volumes.md#atomic-physical-capacity-adoption-batches).
  - [x] [Atomic pool membership additions/removals with complete previews, preserved allocation priority, whole-set rollback and durable matching/absent retries](docs/storage-volumes.md#atomic-pool-membership-batches).
  - [x] [Explicit pool allocation priority with complete permutation previews, preserved bounds/mappings, atomic publication, durable retries and boot persistence](docs/storage-volumes.md#explicit-pool-allocation-priority).
  - [x] [Atomic cross-disk desired mapping removal with complete action previews, stable row/pool order, rollback, durable absent-slot retries and boot persistence](docs/storage-volumes.md#atomic-desired-mapping-removal-batches).
  - [x] [Atomic multi-disk snapshot enrollment with complete previews, pinned source rechecks, exact matching retries, preserved desired state/indices/pool priority and boot persistence](docs/storage-volumes.md#atomic-disk-enrollment-batches).
  - [x] [Atomic identity-based empty-disk removal with complete previews, stable compaction, remapped pool references, whole-set rollback, durable absent retries and boot persistence](docs/storage-volumes.md#atomic-disk-forgetting).
  - [x] [Atomic identity-based explicit mapping additions with complete previews, whole-set rollback, preserved row/pool order, durable exact retries across disk compaction and boot persistence](docs/storage-volumes.md#atomic-explicit-mapping-additions).
  - [x] [Atomic identity-based explicit mapping growth with complete previews, whole-set rollback, preserved offsets/modes/row/pool order, durable equal-size retries and boot persistence](docs/storage-volumes.md#atomic-explicit-mapping-growth).
  - [x] [Atomic identity-based pool eligibility contraction with protected occupied intersections, complete previews, whole-set rollback, preserved mappings/priority, durable equal-end retries and boot persistence](docs/storage-volumes.md#atomic-pool-eligibility-contraction).
  - [x] [Atomic cross-pool window resizing with two-sided occupied-byte protection, order-independent unused-capacity transfers, complete previews, whole-set rollback, durable equal-bound retries and boot persistence](docs/storage-volumes.md#atomic-cross-pool-window-resizing).
  - [x] [Atomic identity-based observed physical capacity contraction with protected desired mappings/pool bounds, pinned read-only probes and final rechecks, complete previews, whole-set rollback, durable retries and boot persistence](docs/storage-volumes.md#atomic-physical-capacity-contraction-batches).
  - [x] [Atomic ordered multi-pool allocations with independent member priority, complete previews, whole-set rollback, preserved matching placements, durable retries and boot persistence](docs/storage-volumes.md#atomic-multi-pool-allocation-batches).
  - [x] [Atomic in-place multi-pool mapping growth with per-request member bounds, complete previews, whole-set rollback, preserved starts/modes/priority, durable retries and boot persistence](docs/storage-volumes.md#atomic-multi-pool-growth-batches).
  - [x] [SHA-256 manifests for desired volume data, read-only identity-pinned hashing, complete corruption verification and persistent references across device reordering](docs/storage-volumes.md#data-checksum-manifests).
  - [x] [Complete read-only volume data scrubbing with all-mapping corruption findings, reference fingerprints, atomic durable reports, failed-scan rollback and boot persistence](docs/storage-volumes.md#complete-data-scrubbing).
  - [x] [Keyfile-based AES-256-XTS block volumes with native-sector encryption, stable growth/reopen, erased key lifetimes and plain-plan exclusion](docs/storage-volumes.md#keyfile-encrypted-block-volumes).
  - [x] [Authenticated volume-key backups and exact private recovery with independent recovery keys, no-overwrite publication, erased secret workspaces and ciphertext reopen after key loss/reboot](docs/storage-volumes.md#authenticated-volume-key-recovery).
  - [x] [Passphrase-sealed volume keys with bounded salted scrypt, authenticated private unseal, direct RW/RO unlock without raw keyfiles, erased KDF workspaces and reboot persistence](docs/storage-volumes.md#passphrase-sealed-volume-keys).
  - [x] [Authenticated sealed-key credential changes with fresh salt/nonce, no plaintext keyfiles, preserved envelopes, erased credential buffer reuse and reboot persistence](docs/storage-volumes.md#changing-sealed-key-credentials).
  - [x] [Authenticated encrypted-volume configurations binding disk identity, native sectors, slot/extent/mode and wrapped keys, pinned-device rechecks, private recovery and reboot persistence](docs/storage-volumes.md#authenticated-encrypted-volume-configurations).
  - [x] [Authenticated encrypted-volume credential changes preserving disk/mapping metadata and readonly mode, fresh salt/nonce, erased credential reuse, no raw keyfile or device access and reboot persistence](docs/storage-volumes.md#changing-encrypted-volume-configuration-credentials).
  - [x] [Authenticated identity-based encrypted-volume unlock with bounded discovery, physical-alias acceptance, duplicate refusal, erased credentials, pinned import, readonly preservation and reboot persistence](docs/storage-volumes.md#automatic-encrypted-volume-discovery).
  - [x] [Authenticated encrypted-volume extent growth and physical capacity adoption preserving key/start/slot/readonly mode, fresh wrapping, pinned rechecks, separate live application and ciphertext/reboot persistence](docs/storage-volumes.md#authenticated-encrypted-volume-growth).
  - [x] [Opt-in authenticated encrypted data-volume boot unlock with private root-owned pinned inputs, plain-set conflict preflight, identity discovery, readonly preservation, controlled recovery and reboot persistence](docs/storage-volumes.md#opt-in-encrypted-boot-unlock).
  - [x] [Bounded encrypted boot sets with independent credentials/keys, sorted pinned private inputs, complete authentication and physical preflight before application, shared-disk extent protection and multi-disk reboot persistence](docs/storage-volumes.md#multiple-encrypted-boot-volumes).
  - [x] [Authenticated encrypted-volume configuration backups and lost-credential recovery under independent recovery keys, exact metadata/key preservation, fresh passphrase wrapping, private no-overwrite publication and reordered boot persistence](docs/storage-volumes.md#encrypted-volume-configuration-recovery).
  - [x] [Direct authenticated recovery-key volume unlock with identity discovery, preserved readonly mode, erased credentials, no configuration publication and ciphertext rescue after credential loss/reordered reboot](docs/storage-volumes.md#direct-recovery-key-unlock).
  - [x] [Authenticated recovery-backup credential changes preserving disk/mapping metadata, volume key and readonly mode, fresh nonces, erased credential reuse, private no-overwrite publication and ciphertext rescue after old-key loss/reordered reboot](docs/storage-volumes.md#changing-recovery-backup-credentials).
  - [x] [Authenticated recovery volume extent growth and explicit physical capacity adoption with preserved key/identity/start/slot/readonly mode, secrets erased before pinned read-only probes, private publication, stable live descriptors and ciphertext rescue after expansion/reordered reboot](docs/storage-volumes.md#recovery-volume-growth-and-capacity-adoption).
  - [x] [Authenticated offline recovery-backup inspection and identity-based read-only physical discovery with exact metadata reports, erased secrets before reports/probes, ambiguity and changed-disk refusal, stable live descriptors and reordered boot persistence](docs/storage-volumes.md#authenticated-recovery-inspection-and-discovery).
  - [x] [Authenticated passphrase-protected volume configuration inspection and read-only identity discovery with exact metadata reports, bounded real-KDF lifetimes, erased secrets before reports/probes, stable live descriptors and reordered boot persistence](docs/storage-volumes.md#authenticated-encrypted-volume-inspection-and-discovery).
  - [x] [Read-only authenticated encrypted/recovery growth previews with explicit candidate capacity, exact keep/grow geometry reports, signed/native-sector bounds, erased secrets before pinned probes/output, no publication and stable live descriptors through expanded/reordered reboot](docs/storage-volumes.md#read-only-encrypted-growth-previews).
  - [x] [Encrypted ciphertext checksum references and complete extent verification through passphrase or recovery credentials, exact geometry binding, erased secrets before read-only streaming, private no-overwrite publication, corruption detection and stable live views/reordered reboot](docs/storage-volumes.md#encrypted-ciphertext-checksum-references).
  - [x] [Persistent complete encrypted ciphertext scrub findings with expected/observed digests and exact reference fingerprints, clean/changed/operational results, private no-overwrite publication, validated offline views, stable live descriptors and historical reports across reordered reboot](docs/storage-volumes.md#persistent-encrypted-ciphertext-scrub-findings).
  - [x] [Offline encrypted ciphertext scrub history comparisons with exact reference binding, stable/new-change/restored/changed-again findings, complete private input validation, operational error precedence and bounded lifetimes across reordered reboot](docs/storage-volumes.md#comparing-encrypted-ciphertext-scrub-history).
  - [x] [Authenticated identity-based automatic ciphertext scrubbing with secrets/reference validation before read-only discovery, alias acceptance and ambiguity refusal, preserved physical pin identity/mode, exact manual/automatic reports, bounded real-KDF lifetimes and reordered reboot](docs/storage-volumes.md#identity-based-automatic-ciphertext-scrubbing).
  - [x] [Authenticated identity-based automatic ciphertext checksum creation and verification with erased secrets and exact reference validation before read-only discovery, retained physical pin identity/mode, complete manual/automatic reference equality, corruption detection, bounded real-KDF lifetimes and reordered reboot](docs/storage-volumes.md#identity-based-automatic-ciphertext-checksums).
  - [x] [Offline ciphertext checksum reference inspection and comparison with complete private validation, exact saved mapping metadata, full-width digest/fingerprint reports, stable/changed/error precedence, unchanged inputs/live views and bounded lifetimes across reordered reboot](docs/storage-volumes.md#offline-ciphertext-reference-inspection-and-comparison).
  - [x] [Identity-based automatic plain multi-disk checksum creation, verification and complete scrubbing with original read-only pins, selected physical identity/mode rechecks, exact manual/automatic manifests and reports, failure cleanup and bounded lifetimes across reordered reboot](docs/storage-volumes.md#identity-based-automatic-data-checksums-and-scrubbing).
  - [x] [Offline plain multi-disk checksum reference comparisons with exact saved disk/mapping/pool metadata, all-row stable/changed digests, full reference fingerprints, operational error precedence, unchanged inputs/live views and bounded lifetimes across reordered reboot](docs/storage-volumes.md#offline-multi-disk-data-reference-comparison).
  - [x] [Validated offline plain multi-disk scrub report inspection with canonical bounded syntax, complete extent/order/slot and digest/count consistency, no partial scrub reports, pinned ordinary inputs and unchanged live views across reordered reboot](docs/storage-volumes.md#offline-multi-disk-scrub-report-inspection).
  - [x] [Offline plain multi-disk scrub history comparisons with exact reference/ordered row/expected digest binding, complete stable/new-change/restored/changed-again findings, full report fingerprints, operational error precedence and bounded lifetimes across reordered reboot](docs/storage-volumes.md#comparing-multi-disk-data-scrub-history).
  - [x] [Offline plain-data scrub binding to complete checksum references with exact native geometry, ordered rows and expected digests, full input fingerprints, historical findings, operational error precedence and bounded lifetimes across reordered reboot](docs/storage-volumes.md#binding-data-scrub-reports-to-checksum-references).
  - [x] [Offline ciphertext scrub binding to supplied checksum references with complete embedded reference equality, private inputs pinned through output, full binary input fingerprints, historical findings, operational error precedence and bounded lifetimes across reordered reboot](docs/storage-volumes.md#binding-ciphertext-scrubs-to-checksum-references).
  - [x] [Periodic complete plain-data checksum monitoring with one validated session reference, original read-only identity pins across intervals, restored-data status retention, late operational error precedence and bounded lifetimes across reordered reboot](docs/storage-volumes.md#periodic-pinned-data-checksum-monitoring).
  - [x] [Periodic authenticated ciphertext monitoring in passphrase/recovery domains with one authentication, secrets erased before reference/discovery, original private reference and read-only physical pins across intervals, restored-data status retention, late-error precedence and bounded real-KDF lifetimes across reordered reboot](docs/storage-volumes.md#periodic-authenticated-ciphertext-monitoring).
  - [x] [Offline complete plain-data monitor transcript verification with canonical sample/counter/latch checks, full reference binding and input fingerprints, per-mapping transition counts, no partial findings and bounded lifetimes across reordered reboot](docs/storage-volumes.md#offline-data-monitor-transcript-verification).
  - [x] [Offline complete ciphertext monitor transcript verification in both recorded source domains with canonical frame/source/counter binding, exact private reference geometry, full input hashes, transition summaries, fault precedence and bounded lifetimes across reordered reboot](docs/storage-volumes.md#offline-ciphertext-monitor-transcript-verification).
- [ ] Implement filesystem snapshots, clones/reflinks, version restoration and
  incremental backup primitives with explicit consistency guarantees.
  - [x] [Durable full and changed-chunk regular-file archives, exact full-base binding and no-overwrite content/mode/ownership/mtime restoration with explicit quiescence and consistency limits](docs/file-backups.md).
- [ ] Complete persistent permissions, ACLs, xattrs, ownership and disk quotas,
  with compatible behavior across normal, removable and shared filesystems.
- [ ] Support interoperable removable media, including FAT32/exFAT and NTFS;
  provide macOS data import/access paths and document APFS format/encryption limits.
- [ ] Add network filesystems and shares, including SMB and NFS, with reconnect,
  credential handling and consistent file-locking semantics.
- [ ] Complete mount/unmount/eject, removable-device discovery, partition tools,
  filesystem checking/repair and disk-image workflows in Disk Utility.
- [ ] Qualify AHCI/NVMe/VirtIO/Apple ANS with controller failures, device removal,
  cache flushes, reboot persistence and controlled power-loss tests.

Acceptance: recovery preserves acknowledged durable writes and produces a
consistent filesystem; backup restoration preserves content and metadata.

### 4. Hardware platform and power management

- [ ] Publish a qualification matrix for Intel and AMD PCs, base M1 machines,
  AArch64 VMs and x86-64 VMs; expand Apple Silicon and ARM coverage by actual model.
  - [x] [Matrix by machine and by device family, vendor dependencies and the
    physical checklist](docs/hardware-qualification.md). No machine is qualified
    yet: no checklist has been completed.
- [ ] Provide common device enumeration, driver binding/removal, firmware loading,
  DMA mappings, IOMMU isolation and safe timeout/reset infrastructure.
  - [x] [Device core, bounded waits and failure recovery, DMA domains, Intel VT-d
    and AMD-Vi (opt-in), firmware loader](docs/hardware-platform.md), tested in
    [QEMU guests](tests/hardware-platform/README.md) on both architectures.
  - [x] [PCI hotplug and rescan](docs/hardware-platform.md#pci-hotplug-and-rescan):
    PCI Express ports the kernel watches, devices firmware announces through
    ACPI, and addresses for what arrives. Only the e1000 can be taken out again.
  - [x] [USB keyboards and pointers on x86-64 as on AArch64](docs/hardware-platform.md#usb-keyboards-and-pointers):
    the root ports of one xHCI controller, polled, through every kind of
    sleep. Tested with QEMU's controller only.
  - [ ] A USB core -- hubs, hotplug, storage; Apple's drivers in the device
    list and behind the DMA layer; an IOMMU on by default once a PC has been
    tried; hotplug of bridges, and drivers other than the e1000 that let go
    of a device.
- [ ] Support the common storage, Ethernet, wireless, graphics and audio device
  families needed by the reference PC/laptop set; identify vendor dependencies.
  - [x] [What each machine class needs, the driver that is or is not there, and
    the vendor dependencies](docs/hardware-qualification.md#device-families-by-machine).
  - [ ] The drivers themselves: release-fit NVMe, the Ethernet and wireless cards
    PCs have, USB beyond a keyboard and a pointer, qualified graphics and
    audio.
- [ ] Implement CPU idle/frequency control, thermal management, fan/sensor APIs,
  battery/charging policy and accurate remaining-time/energy reporting.
  - [x] [Idle states and frequency policies with Intel, AMD and Apple drivers;
    thermal zones with the processor's sensors and energy counters; ACPI battery
    and charger with a smoothed time-left estimate and low/critical
    policy](docs/hardware-platform.md#power-supplies). Hardware registers are
    covered by host tests only.
  - [x] [ACPI thermal zones and the fans their active trips
    drive](docs/hardware-platform.md#thermal), tested against a scripted zone in
    QEMU.
  - [x] [An ACPI embedded controller
    driver](docs/hardware-platform.md#the-embedded-controller), tested against a
    simulated controller on the host and in QEMU. No physical controller has
    been tried.
  - [x] [Apple's SMC battery and charger as power supplies, its temperatures and
    fans in the thermal and hwmon classes, and the `CHWA` charge
    limit](docs/m1-battery.md), tested against a simulated SMC on the host and
    in QEMU. No physical run: nothing of this driver has been tried on a Mac.
  - [ ] Apple's SMC on the machine itself
    ([what to check first](docs/m1-battery.md#on-an-m1)); the `CHLS` charge
    limit of firmware without `CHWA`; a wake for the SMC's notifications, so
    that a battery running out during a sleep is noticed; the SoC's own
    temperature and the SMC's power sensors.
- [ ] Add reliable suspend/resume, lid behavior, wake sources, screen sleep,
  hibernation and shutdown/reboot that flushes storage and quiesces devices.
  - [x] [Suspend to idle with wake sources, an alarm and a rehearsal mode; lid
    and power button; power off and restart that flush storage and stop every
    device](docs/hardware-platform.md#sleep).
  - [x] [The screen dark for a sleep](docs/hardware-platform.md#sleep) where it is
    the boot framebuffer.
  - [x] [A backlight class, and the panels firmware can dim](docs/hardware-platform.md#sleep)
    (ACPI `_BCL`/`_BCM`): dimmest for a sleep, brightness keys acted on in
    the kernel. Tested against scripted panels in QEMU; none real.
  - [x] [PCI devices put into D3hot for a sleep](docs/hardware-platform.md#pci-power-states)
    and given their configuration again, where the driver can bring the
    device back from nothing. Tested with the one card QEMU powers down.
  - [x] [The lid, the buttons and the keyboard armed to end a suspend to
    RAM](docs/hardware-platform.md#suspend-to-ram-x86-64) as firmware describes
    them (`_PRW`). No machine has been woken that way: QEMU's cannot be.
  - [x] [Suspend to RAM on x86-64 (ACPI S3)](docs/hardware-platform.md#suspend-to-ram-x86-64):
    the processors, interrupt controllers, clocks, PCI configuration, IOMMUs
    and the display mode put back, tested in QEMU only and offered only where
    the kernel can bring the display back.
  - [x] [Suspend to disk on x86-64](docs/hardware-platform.md#suspend-to-disk-x86-64):
    an image of memory written to a device named on the kernel command line,
    the machine switched off, and the image gone back into at the next start
    before any filesystem is mounted -- or refused, with the reason, and
    discarded. Tested in QEMU only; the image is not encrypted.
  - [x] [The desktop's side](desktop/SETTINGS.md): battery state and time left
    from `/sys/class/power_supply`, Sleep and Restart in the Start menu, and
    Settings > Power with the lid action, the performance profile and two idle
    timeouts. Tested on the host only; the display is not turned off by default
    until that has run in a machine.
  - [ ] Suspend to RAM and suspend to disk on a physical machine, and for the
    drivers that cannot yet come back from a loss of power; an image that is
    encrypted, and one that is compressed; ACPI's S4; a suspend to disk on
    AArch64; a `disk` entry in the desktop; a backlight that needs the
    graphics driver, Apple's panel in the same class, the desktop using the
    class, and display power control; a screen lock, and a way for an
    application to keep the display on.
- [ ] Restore all device and security state after sleep, firmware errors and
  hotplug; keep recovery possible when a driver fails.
  - [x] [CPU protection registers compared across every sleep; e1000 and AHCI
    resumed and reset in place; a failing device reset, probed again or set
    aside without taking the machine down](docs/hardware-platform.md#waiting-and-recovery).
  - [x] [State after a sleep that powers devices down](docs/hardware-platform.md#suspend-to-ram-x86-64),
    for what QEMU's PC has: every processor's protection registers compared,
    PCI configuration and IOMMU units restored before a driver runs.
  - [x] [Suspend and resume in `nvme`, `ata` and `hda`](docs/hardware-platform.md#devices-and-drivers),
    so that no PCI driver an x86-64 kernel has refuses a machine a suspend to
    RAM; sound and an IDE disk are taken through all three kinds of sleep in
    QEMU, an NVMe disk on a debug kernel.
  - [ ] Suspend and resume in `xhci` and Apple's drivers.

Acceptance: each advertised machine completes a physical hardware checklist;
passing synthetic fixtures alone does not qualify a driver.

### 5. Graphics, displays and composition

- [ ] Finish Intel i915/Linux compatibility integration and qualify a real GPU;
  develop additional Intel/AMD/NVIDIA support with explicit supported-device scope.
- [ ] Finish Apple AGX firmware/submission and native DCP/KMS scanout integration;
  qualify command execution, display handoff and teardown on physical hardware.
- [ ] Provide usable OpenGL/Vulkan acceleration, synchronization, buffer sharing,
  GPU memory accounting, reset recovery and secure access for multiple clients.
- [ ] Complete X11 and Wayland integration: native windows, input, clipboard,
  display configuration, capture and application isolation.
- [ ] Support multiple displays, hotplug, mirroring/extension, rotation, resolution,
  refresh rate, mixed DPI, per-display scaling and arrangement recovery.
- [ ] Add color-managed rendering, ICC profiles, HDR and variable refresh on
  devices that advertise them, with accurate capability reporting.
- [ ] Provide accelerated video decode/encode and presentation without requiring
  a separate experimental image or an oversized RAM-backed runtime.

Acceptance: graphics workloads, monitor reconnects and GPU resets preserve a
responsive desktop; advertised APIs and display modes pass real-device tests.

### 6. Input, USB, Bluetooth and peripherals

- [ ] Finish general USB enumeration, hubs, hotplug, power and device classes:
  HID, storage, audio, cameras, printers, serial devices and mobile-device access.
- [ ] Support docks, USB-C/USB4/Thunderbolt and PCIe hotplug on advertised hardware,
  including display, charging, data paths and DMA isolation for external devices.
- [ ] Complete keyboards and pointer devices across native, X11 and Wayland apps,
  including modifiers, media keys, configurable shortcuts and remapping.
- [ ] Extend touchpads with scrolling, tap/secondary click, palm rejection,
  gestures, momentum and device settings; qualify Apple SPI input on hardware.
- [ ] Add Bluetooth controller support, pairing, reconnect, HID, audio and file
  transfer, with credentials protected by the system credential store.
- [ ] Add touch, stylus/tablet and game-controller support, mapping, calibration,
  hotplug and consistent access from native and compatibility applications.
- [ ] Provide camera/scanner import, mobile-device file transfer and peripheral
  status/configuration through discoverable desktop interfaces.

Acceptance: devices can be connected, configured, disconnected and reconnected
without restarting the desktop or requiring unsafe global device access.

### 7. Networking and connected operation

- [ ] Complete wireless data-plane/IP integration, including M1 Wi-Fi; support
  saved networks, WPA2/WPA3, enterprise authentication, roaming and reconnect.
- [ ] Finish network configuration services and Settings for DHCP/static IP,
  IPv6, DNS, routes, proxy, captive portals and connectivity diagnostics.
- [ ] Complete socket compatibility needed by mainstream applications, including
  ancillary/error queues, multicast extensions and interface administration.
- [ ] Add stateful firewalling, NAT, VPN interfaces/clients, per-app permission
  policy and network namespaces with meaningful traffic/accounting isolation.
- [ ] Support Ethernet/Wi-Fi transitions, hotspot/tethering, service discovery
  and reconnect after suspend without stale routes or lost credential state.
- [ ] Provide secure remote login and file transfer, file/printer sharing and
  consistent name resolution across local and organization networks.

Acceptance: browser downloads, calls, large transfers, VPN and local shares
continue or recover correctly across network changes and sleep.

### 8. Accounts, authentication and security

- [ ] Replace the single-user registration model with real users/groups,
  unprivileged desktop sessions, login/logout, locking and user switching.
  - [x] [Users, groups and passwords, the registered person imported as the
    first administrator, and homes only their owners can
    read](docs/accounts.md#accounts), tested in
    [QEMU guests](tests/accounts/README.md) on both architectures.
  - [x] [Sessions that are not root's, logins the kernel knows, and a seat
    that the display and input devices follow](docs/accounts.md#sessions).
  - [x] [A session manager: a login screen's own account, login, a logout
    that ends every process of the login, and switching by stopping the
    session that leaves](docs/accounts.md#the-session-manager), tested with
    stand-ins for the login screen and the desktop.
  - [ ] The desktop itself: a login screen and a lock screen, the compositor
    and its applications running as the person logged in, and init starting
    the session manager. Until then the desktop is root's and nothing above
    protects it.
- [ ] Provide authenticated privilege elevation through narrow services; move
  routine applications and desktop operations out of unrestricted root contexts.
  - [x] [An authentication service that runs listed actions as root for an
    administrator who gives their own password; no set-user-id
    programs](docs/accounts.md#the-authentication-service). Ten actions:
    power, the host name, accounts.
  - [ ] The desktop and its applications using it instead of being root, and
    actions for what they do as root today: packages, disks, the network,
    the clock.
- [ ] Apply measured default sandbox profiles to native apps, browsers, ports
  and compatibility runtimes; mediate files, network, devices and IPC.
  - [x] [Display, input and sound devices refused to whatever is not the
    session at the machine; disks, the console and serial lines refused to
    every account](docs/accounts.md#what-the-kernel-refuses-an-ordinary-account).
  - [ ] The profiles: nothing is measured and nothing is confined by default
    beyond Calculator. Network and IPC are not mediated per application.
- [ ] Add a permission UI for camera, microphone, location, screen capture,
  notifications and sensitive filesystem access, with revocation and auditing.
  - [ ] Not started. It needs applications that are not root and that the
    system can tell apart.
- [ ] Ship an encrypted credential/key store, certificate management, secure
  unlock, password changes/recovery and hardware-backed credentials where available.
  - [x] [A per-account credential store, opened at login with the password
    that was typed, with password change and a recovery
    key](tools/keyring/README.md).
  - [ ] Certificate management; keys held in hardware (there is no TPM or
    secure-enclave driver); the login and store passwords changed in one
    step; a place in the desktop for any of it.
- [ ] Complete production verified boot/root policy, executable/package trust,
  signing-key enrollment/revocation, antirollback and recovery-key lifecycle.
  - [ ] Not started beyond [what was there](docs/security.md#authenticated-uefi-images):
    an administrator's own key, no revocation, no antirollback, unsigned
    release images.
- [ ] Complete architecture hardening and mitigation coverage, including x86
  isolation/speculation gaps and ARM PAC/BTI where supported; document residual risk.
  - [x] [What not having pointer authentication and BTI leaves
    open](docs/security.md#arm-pointer-authentication-and-branch-target-identification),
    written down; the x86 gaps are those
    [already listed](docs/x86-cpu-mitigations.md).
  - [ ] Pointer authentication and BTI themselves, for the kernel and for
    programs; the x86 gaps closed.
- [ ] Extend mandatory policy and audit coverage to general IPC/network/security
  decisions, with session attribution, durable collection and retention controls.
  - [x] [A kernel record of security decisions attributed to the login,
    reports from trusted services, and a collector with exact loss accounting
    and retention settings](tools/security-events/README.md).
  - [ ] Mandatory policy for the network and for IPC in general; a record
    root cannot alter; the collector started at boot.
- [ ] Review kernel/userland parsers, drivers, privileged services and isolation
  boundaries; establish fuzzing, vulnerability reporting and a security-update process.
  - [x] [A fuzzer for the parsers that build on the host](tests/fuzz/README.md),
    [how to report a vulnerability](SECURITY.md), and
    [the process](docs/security-process.md), which also lists what has had no
    second reader.
  - [ ] The reviews themselves; fuzzing of the kernel's parsers of hostile
    input and of the system call interface; private reporting switched on
    for the repository; an update mechanism to deliver a fix with.

Acceptance: an ordinary desktop user cannot administer the machine or read
another user's private data; revoked permissions and failed confinement take effect.

### 9. Desktop shell, windows and session services

- [x] Extend existing tiling/overview/workspaces with configurable workspace
  management, coordinated layouts, app groups and multiple-display window policy.
- [x] Persist window placement and session restoration; recover gracefully from
  display changes, compositor restarts and crashed or hung applications.
- [x] Implement system notifications, notification history, quiet/focus modes,
  progress/status integration and alarms that continue after an app closes.
- [x] Provide supervised system/user services with dependency ordering, restart
  policy, logs, clean shutdown and reliable clock/time synchronization.
- [x] Provide shared file/folder dialogs, MIME associations, Open With, URI handlers,
  drag-and-drop, rich clipboard/history and secure app-to-app data exchange.
- [x] Complete system settings for sound, Bluetooth, printers, users, network,
  privacy, storage, updates, accessibility, clock/timezone and power policies.
- [x] Add consistent shortcut customization, gestures/hot corners, help,
  startup/session services, recent items and an application/service action API.

Acceptance: native and hosted applications share the same everyday workflows;
settings control real services and report unavailable capabilities accurately.

Implementation and API: [Desktop session services](desktop/SESSION.md). Device
controls use installed backends and accurately report missing drivers/tools.
Physical display hotplug and device/hosted-application workflows require guest
qualification with the corresponding hardware and applications.

### 10. Files, search and document workflows

- [x] Extend Files with tabs, multiple selection, batch operations, file-operation
  undo, drag-and-drop, permission editing and network/removable-volume navigation.
- [x] Complete per-volume Trash, recursive removal, restoration of metadata and
  safe behavior when destinations conflict or devices disappear.
- [x] Add cancellable background file operations with progress, retry, conflict
  choices, resumable large copies and clear failure results.
- [x] Implement indexed file/content/metadata search with permission-aware results,
  removable/network-volume policy and a system-wide launcher/search interface.
- [x] Extend Quick Look and previews to PDFs, office documents, media and common
  archives; integrate thumbnails, tags, recent documents and default apps.
- [x] Provide autosave, recovery, document versions and safe atomic saving through
  shared document services instead of independent application-specific hacks.

Acceptance: organize, find, preview, edit, copy, undo, delete and restore a real
mixed document tree across local, removable and network storage.

Implementation, provider requirements and tests:
[Files and document workflows](desktop/FILE_WORKFLOWS.md). Automated checks
include real cross-filesystem moves and undo. Physical removable-media removal,
network disconnects and external preview providers require guest qualification
with those devices and providers installed.

### 11. Accessibility, internationalization and text

- [ ] Expose accessible roles, names, values, focus, actions and live changes
  through the native UI protocol and bridges for hosted applications.
- [ ] Ship screen reading/speech, magnification, high contrast, scalable text,
  reduced motion, captions and complete keyboard-only navigation.
- [ ] Add sticky/filter keys, pointer alternatives, switch/voice control and
  configurable accessibility shortcuts with persistent per-user settings.
- [ ] Implement runtime font discovery/install, shaping, fallback, ligatures,
  combining marks, emoji, bidirectional text and correct wide-character layout.
- [ ] Support input methods, composition, dead keys, international layouts and
  selection/editing that respect grapheme boundaries across applications.
- [ ] Complete locale-aware date/time, timezone/DST, number/currency formatting,
  sorting/search and translated UI/help/error messages.
- [ ] Provide spelling, text services and dictation through shared interfaces;
  qualify Terminal text width, reflow and selection with international content.

Acceptance: a keyboard-only or screen-reader user completes installation and
daily work; multilingual documents retain correct text, layout and editing behavior.

### 12. Audio, media, capture and printing

- [ ] Provide an audio service with device discovery, mixing, per-app volume,
  routing, low-latency playback/capture and device switching.
- [ ] Add microphone/headset, USB/Bluetooth audio and Apple input/jack support;
  preserve speaker protection and restore device state after suspend.
- [ ] Support common media/container formats, streaming, subtitles, playlists,
  codec packaging and accelerated decode/encode on supported GPUs.
- [ ] Extend Capture with window/region selection, hotkeys, clipboard capture,
  destination selection, compressed recording and microphone/system audio.
- [ ] Provide webcam capture, camera permissions, video calls and screen sharing
  through consistent native/X11/Wayland/compatibility interfaces.
- [ ] Implement printer discovery/setup, spooling, job control, IPP/network and
  USB printing, print preview, PDF output and scanner integration.
- [ ] Add audio recording/editing utilities, MIDI devices/routing and color/font
  management utilities backed by real platform services.

Acceptance: join a call, switch a headset, share a window, record playback plus
microphone, print a document and scan/import a page without leaving Vinix.

### 13. Core applications and personal workflows

- [ ] Qualify Firefox/Chromium or equivalent browsers with sandboxing, downloads,
  accelerated media, WebRTC, password services, printing and default-browser handling.
- [ ] Complete office workflows with interoperable documents/spreadsheets/slides,
  clipboard, file dialogs, printing and accessibility in integrated suites.
- [ ] Extend Preview to PDF navigation/annotations, printing, metadata, additional
  image formats and color profiles; complete Editor rich text and recovery.
- [ ] Complete Calendar/Reminders with recurrence, timezones, notifications,
  multiple lists/calendars, imports, invitations and interoperable account sync.
- [ ] Add contacts and mail/account integration; integrate conferencing,
  messaging, cloud/network file sync and remote collaboration through usable clients.
- [ ] Complete scheduled/incremental Backup with retention, encrypted/network
  destinations, metadata preservation, snapshots and full-system restoration.
- [ ] Finish remaining utility gaps: compressed/encrypted archives, font management,
  credential management, automation, world clocks/alarms and persistent timers.
- [ ] Provide integrated photo/music/video organization, import, playback and
  editing; cover remaining reference-system capabilities in the feature matrix.

Acceptance: complete the published personal/office/media workflow set with real
files and accounts; local data remains usable when accounts or networking are offline.

### 14. Packages and application distribution

The [native V application store and Software manager](docs/application-distribution.md)
implement signed repositories, dependency planning, staged generations, rollback,
download recovery, atomic offline mirror exports, organization policy, authenticated repository
enrollment/revocation with retained replay history, and
[package/launch SDK 1](tools/packages/SDK.md). The original Alpine frontend still
manages system ports. Installed apps integrate with Start, Quick Launch and
shared MIME choices; an administrator-selected `launch_user` runs them through
an isolated ordinary account session. The default graphical manager and bounded
authenticated X11 hosting are implemented below. Release publisher enrollment,
catalog migration, broader installed-system acceptance, audio services and
broader guest/runtime qualification remain required before this acceptance gate
is complete. Host lifecycle/UI
fixtures and both target builds are available in
[the V qualification driver](tests/packages/distribution-check.v).

The [native SDK catalog](examples/package-catalog/README.md) now builds and pins
Hello, Counter and Memo for both architectures in one publisher workspace,
retaining their permissions, protocol versions and notices. Its
[qualification](tests/packages/native-catalog-check.md) exercises signed native
application maintenance; the broader catalog and graphical acceptance gate
above remains open.

Release builders can now seed reviewed repository trust, policy and a launch
account through [image configuration staging](tools/packages/SDK.md#release-image-configuration).
The [clean-image native catalog check](tests/packages/image-configuration-check.md)
boots production-staged tools and maintains Hello, Counter and Memo without
rewriting the staged configuration. Production publisher selection, catalog
migration and full graphical/runtime acceptance remain open.

The [ordinary Software image check](tests/packages/software-image-check.md)
joins the real UI controller with staged trust, authenticated maintenance and
isolated native launches under administrator/standard accounts on both targets.
It covers separate private data, updates, rollback and cached reinstall; full
graphical login/presentation and full installed-system acceptance remain open.

The [Software cold-boot check](tests/packages/software-persistence-check.md)
retains package state, replay history, trust, accounts and native application data
on one ext2 volume across four boots. Ordinary Software installs, reopens,
upgrades, rolls back, removes and reinstalls the native catalog from cache.
Installed OS boot, graphical presentation and broader device/crash acceptance
remain open.

The [installed-system Software check](tests/packages/software-installed-check.md)
uses the real blank-disk installer and reboots the installed VJFS root to maintain
the native SDK catalog. It checks staged tools, accounts, trust, package state
and private data across install, upgrade, rollback, removal and cached reinstall.
Autonomous firmware boot, graphical presentation, production catalog migration
and broader runtime/device acceptance remain open.

The [ordinary-account session check](tests/packages/software-session-check.md)
qualifies the production compositor's broker and external framebuffer transport
on both architectures. Account-derived homes and child identities, inherited
console access and private readiness allow the compositor to run without root.
The [installed graphical Software check](tests/packages/software-graphical-check.md)
then installs the signed Counter example through visible Software controls and
administrator approval, saves its private data and reopens it after an installed
root reboot. The [production-init Software check](tests/normal-init-software/check.md)
joins installation, registration, ordinary login and signed Software operations
across two cold boots on both targets, including real guest shutdown. Production
catalog migration, foreign runtimes and broader device/crash acceptance remain open.

Release image builders can now [bundle signed offline repositories](tools/packages/SDK.md#offline-repository-bundles-in-release-images)
through the production staging tool. The bundle retains the reviewed publisher
and target URLs, checks complete closures and organization/license/firmware policy,
and publishes atomically without initializing consumer state. The
[bundle check](tests/packages/image-repositories-check.md) covers both target
architectures; broader release/catalog/runtime acceptance remains open.

- [ ] Harden the existing package frontend with trusted repositories, dependency
  resolution, reproducible metadata and consistent architecture support.
  - [x] [Packaged ELF dependency admission](tests/packages/elf-closure-check.md)
    checks SQLite and FFmpeg direct/transitive libraries, loader aliases and
    bounded dynamic metadata before catalog publication. Missing or ambiguous
    libraries and ambient search paths refuse with an exact restored retry;
    both architectures' real payload catalogs remain byte-identical. ABI,
    plugin and broader application qualification remain separate gates.
  - [x] [Captured catalog publication](tests/packages/catalog-export-check.md)
    protects workspace construction and strict/selected-host composition with
    checked staging identities, bounded cleanup and captured-parent publication.
    Replacement recovery, source pins, canonical retry, saved-output failures
    and signed offline consumption have explicit regression checks.
  - [x] [Catalog declaration signing guard](tests/packages/catalog-publication-check.md)
    makes both publication APIs compare a present catalog lock with every signed
    manifest field before replacing indexes or reserving a release sequence.
    Strict bounded file admission, normal/production refusals, exact retry and
    measured ownership pass on the host; lock-free workspaces remain supported.
    Human review, publisher enrollment and target execution remain separate gates.
  - [x] [Captured publisher profile staging](tests/packages/profile-export-check.md)
    protects native SDK, SQLite, FFmpeg, Wine and Apple inventories and locks.
    Root/child/parent replacements retain recovery data; exclusive publication
    keeps canonical output after directory flush or private cleanup failure.
  - [x] [Owned native profile metadata](tests/packages/native-profile-ownership-check.md)
    retires templates, partial packed inventories and canonicalization scratch,
    returns an independently closeable reply and preserves canonical locks.
    [Complete native builder ownership](tests/packages/native-builder-check.md)
    also covers source/ELF preflight, disk budgeting, all six partial imports,
    publication, retirement and reply/error disposal after JSON metadata
    initialization, with zero retained tracked V allocations across 256 calls.
    Other complete profile/catalog/release builders remain separate boundaries.
  - [x] [Owned complete SQLite profile construction](tests/packages/sqlite-builder-check.md)
    retires templates, partial imports, canonicalization, filesystem budgets,
    wrapped errors and independently closeable replies. After JSON metadata
    initialization, 256 complete calls and 896 metadata cycles retain zero
    tracked allocations while preserving canonical locks, compatible runtime
    updates and saved-output/recovery diagnostics. Other complete publisher,
    catalog/release and broader graphical/runtime acceptance remain open.
  - [x] [Owned FFmpeg profile construction](tests/packages/ffmpeg-owner-check.md)
    retires templates, six partial inventories, canonicalization, filesystem
    budgets and independently closeable replies. After JSON initialization,
    76 host calls and 1,152 metadata cycles retain zero tracked allocations;
    both guests check metadata and eight selected complete-call cases using
    the full reviewed source archive. Source pins, canonical locks and explicit
    licenses/runtime bounds are preserved. Other profile/catalog/release owners
    and broader graphical/runtime acceptance remain open.
  - [x] [Owned Wine profile construction](tests/packages/wine-owner-check.md)
    retires decoded declarations, PE/native launcher preflight, partial imports,
    comparison/canonicalization scratch and independently closeable replies.
    After JSON initialization, 368 host calls and 896 metadata cycles retain
    zero tracked allocations; both guests check metadata and twelve selected
    complete-call cases. Captured declarations, licenses/runtime bounds and
    canonical retries survive; real Wine/translation execution, other complete
    publishers and broader catalog/graphical acceptance remain open.
  - [x] [Owned Apple profile construction](tests/packages/apple-owner-check.md)
    retires captured declarations, partial imports, canonicalization, filesystem
    budgets and independently closeable replies. After JSON initialization,
    384 complete host calls, 640 metadata cycles and 1,920 Mach-O/XML/binary
    bundle-admission cycles retain zero tracked allocations. Both guests check
    metadata, admission and twelve selected complete-call cases, preserving
    canonical retries, explicit runtime/license bounds and recovery data.
    Broader catalog/release ownership, graphical acceptance and real application
    compatibility remain separate; section 14 stays open.
  - [x] [Owned complete catalog construction](tests/packages/catalog-builder-check.md)
    retires temporary paths, partial imports, manifest verification names,
    object-map key copies and wrapped errors. After JSON initialization,
    280 host calls across 35 cases, 192 recursive flush cycles and 1,792 planning
    attempts retain zero tracked allocations. Both guests check ten selected
    complete-call cases, preserving canonical locks, deduplicated objects and
    saved/recovery data. Release builder ownership is qualified separately below;
    production catalog migration and broader graphical/application acceptance
    remain open.
  - [x] [Owned signed release publication](tests/packages/release-owner-check.md)
    retires decoded manifests, canonicalization buffers, signing/index scratch,
    stage paths and wrapped errors; replies own independently closeable metadata.
    After JSON initialization, 304 host calls across 38 cases and 448 canonical
    index cycles retain zero tracked allocations. Both guests check twelve
    selected complete-call cases and canonicalization, preserving exact signed
    retries, captured seeds, reserved sequence floors and recovery data. Production
    publisher/catalog migration and graphical/runtime acceptance remain open.
  - [x] [Owned offline release-image inputs](tests/packages/image-owner-check.md)
    retire configuration encoding, capture/copy paths, directory creation,
    filesystem queries and cleanup diagnostics. After JSON initialization,
    264 host calls across 33 modes and both architecture declarations retain
    zero tracked allocations. Both guests check ten selected modes, preserving
    exact application locks, policy refusals, replacements and recovery data.
    Production publisher/catalog migration and graphical/runtime acceptance
    remain open.
  - [x] [Captured image tool builds](tests/packages/image-tools-check.md)
    compile and validate all three static target tools before replacing prior
    versions. Private workspaces and destination temporaries preserve unrelated
    aliases and report replacement/flush recovery. Host and native guest checks
    cover both architectures; complete image publication remains per-file, and
    production catalog/graphical/runtime acceptance remains open.
  - [x] [Captured image integration](tests/packages/image-integration-check.md)
    binds license/action bytes before compilation and publishes notices,
    Software/registration links and default actions through controlled image
    directories. Atomic leaf replacement preserves outside targets, existing
    administrator overrides and private state-directory permissions. Host and
    native checks cover both architectures; complete image distribution and
    production catalog/graphical/runtime acceptance remain open.
  - [x] [Owned packing inventories and replies](tests/packages/pack-ownership-check.md)
    retire discarded template inventories, partial walked files and copy scratch
    across cold/cache success and late refusal. Independently closeable pack/root
    replies preserve manifest bytes; digest-slot directories refuse publication
    without losing recovery data.
  - [x] [Owned publisher filesystem checks](tests/packages/publisher-io-ownership-check.md)
    retire workspace admission, containment, lock and durability scratch across
    success and refusal. Cached packing in an initialized workspace releases all
    measured call storage after reply close; complete prepared-root/profile
    construction remains a separate ownership boundary.
  - [x] [Owned first workspace creation](tests/packages/workspace-creation-ownership-check.md)
    retires export-parent, recursive directory and fresh workspace construction
    scratch, including cold first packing and late refusal. Parent aliases,
    filesystem dotdot, umask, existing modes and partial-parent retry are checked;
    complete prepared-root/profile construction remains a separate boundary.
  - [x] [Explicit catalog host selection](tests/packages/composition-target-check.md)
    combines complete single-host and dual-host profiles for a declared target,
    preserving shared packages, pinned declarations and full-input provenance.
    Unsupported hosts and invalid omitted variants refuse publication.
    The composed lock can pack directly from independent prepared profile
    directories. A signed Native SDK and SQLite catalog passed preflight and
    reviewed offline installation for both targets.
  - [x] [Advertised image application requirements](tests/packages/image-applications-check.md)
    gate check and normal staging on jointly installable target applications
    from the selected signed bundle. Reports include exact deployment locks;
    missing hosts, nonapplication substitutes and conflicting runtimes refuse
    before compilation or publication. Production catalog migration remains open.
    [Reviewed requirements files](tests/packages/image-requirements-check.md)
    carry that set through desktop staging, retaining exact source digests and
    invalidating cached images when the selected file or its contents change.
    [Explicit deployment export](tests/packages/image-export-check.md) saves the
    resolved lock atomically outside the image for normal reviewed deployment,
    retaining output digests and preserving existing/concurrent files.
    [Reviewed deployment locks](tests/packages/image-requirements-check.md)
    can also drive image staging. The gate checks every version, publisher,
    manifest digest, minimum signed sequence and dependency against the
    bundled catalog and retains the approved pins in the image declaration.
    Paired ISO builds accept separate configurations, signed bundles and locks
    for each target. The AArch64 image caches use the effective AArch64 inputs.
    [Paired desktop ISO qualification](tests/packages/image-requirements-check.md#paired-desktop-iso-qualification)
    verified both sets of signed test inputs in the final ISOs and on the
    installed disks after firmware boot with the installation media detached.
    [Release ISO package receipts](tests/packages/image-requirements-check.md#release-iso-package-receipts)
    bind finished ISOs with selected package inputs to their configuration,
    authenticated offline bundles and deployment declaration before publication.
    [Verified upload staging](tests/packages/image-requirements-check.md#verified-upload-staging)
    keeps the complete verified asset set independent of the build output
    during upload.
    [Image catalog declarations](tests/packages/image-catalog-check.md) carry the
    exact lock into normal staging. Software discovers it for a full-set review
    with separate confirmation; matching trust and signed offline bundles remain
    mandatory, and existing declarations are preserved or refused.
    [Installed release audits](tests/packages/release-audit-check.md) compare
    that baseline without administrator approval. Both targets retain the exact
    declaration through blank-disk installation and four installed-root boots,
    reporting missing/matching apps and update drift through rollback and
    cached reinstall. Production catalog and graphical acceptance remain open.
  - [x] [Bounded prepared-root materialization](tests/packages/import-limits-check.md)
    checks aggregate entries across selectors/aliases and output directory depth
    during import, including empty-directory trees and nested selector parents.
    Failure cleanup and retry preserve the source and canonical metadata.
  - [x] [Prepared-root source consistency](tests/packages/import-capture-check.md)
    rechecks file/directory identity, size, executable bits and directory names
    in the captured guest namespace. Unpinned hash/copy comparison and pinned
    inventory checks reject changed payloads before packing, with cleanup/retry.
    [Owned lookups and rechecks](tests/packages/import-lookup-check.md) retire
    temporary path storage on success, parent/link restart and late refusal.
    [Owned materialization](tests/packages/import-materialization-ownership-check.md)
    retires ancestry, parent creation and file-opening scratch across complete
    copies, recursive aliases and late/native refusals, preserving modes and
    exact retry.
  - [x] [Captured, owned private import workspaces](tests/packages/import-workspace-check.md)
    retire complete cold/pinned/refused imports after JSON metadata initialization,
    preserving canonical retries under a 32-descriptor limit. Captured roots,
    payloads and manifests reject substitutions and retain unadmitted recovery
    data with explicit diagnostics, including failure after package publication.
    Complete profile construction is qualified separately for the native SDK
    builder above; other profiles and broader release/runtime acceptance remain open.
- [ ] Add transactional install/remove/upgrade, rollback, disk-space checks,
  interrupted-download recovery and coherent persistent package state.
  - [x] [Space-aware Software confirmation](tests/packages/software-space-check.md)
    reports exact shortfalls before approval, preserves readable/cancellable
    proposals and blocks known insufficient or overflowing budgets. Shared and
    separate offline export caches retain service accounting and no-op
    exemptions; the service repeats its final disk check before changes.
  - [x] [Owned review construction](tests/packages/review-construction-check.md)
    retires counter scans, failed presentation rows and ordinary/deployment
    fingerprint encoding/comparison storage. Returned fingerprints are
    independent, with unchanged approval identities; measured construction and
    refusal loops are qualified independently of request preparation below.
  - [x] [Owned complete review requests](tests/packages/review-request-check.md)
    retire configuration, active/rollback states, deployment documents,
    authenticated catalogs and solver buffers on success/refusal. Both public
    review entry points preserve independent replies, lock ordering, signed
    state and approval identities across 64 calls in each of 43 cases per
    architecture declaration. Other complete service operations and broader
    production/catalog, graphical and runtime release gates remain open.
  - [x] [Owned public plan observations](tests/packages/plan-observation-check.md)
    return independently closeable roots, publisher identities and complete
    nested manifests, retiring request configuration/state/catalog/solver storage
    on success/refusal. Both public APIs preserve exact plan JSON, installed
    preference and signed state across 64 calls in each of 48 cases per
    architecture declaration; 1,000 nested-copy cycles retain independent
    fields. Resolver/transaction plans and broader release gates remain separate.
  - [x] [Owned complete collection requests](tests/packages/collection-request-check.md)
    retire service configuration and cache enumeration, partial-name, removal
    and durability scratch on success/refusal. Both public APIs preserve
    active/rollback payloads, busy leases, recovery preflight and borrowed
    configuration across 64 host calls in each of 24 cases per architecture
    declaration. [Full native repetition](tests/packages/collection-stress-check.md)
    also measures 64 calls per case with eight warmups and settled creator
    reservations between fixtures, covering all six retirement controls.
    Broader release gates remain open.
  - [x] [Owned catalog refresh requests](tests/packages/refresh-request-check.md)
    return independently closeable publisher identities and nested manifests,
    retiring configuration, fetched metadata, paths and captured workspace
    inventories on success/refusal. Both APIs preserve signed cache/history and
    writer-lock ordering across 64 calls in each of 72 file-repository/offline
    cases. Late publication failures retire decoded replies; abandoned nested
    work retires without following aliases or shared writable roots.
    Native TLS is qualified separately below; broader release acceptance remains open.
  - [x] [Owned activation, rollback and deployment requests](tests/packages/activation-request-check.md)
    return independent complete states retired with `State.close()`, including
    no-ops. Configuration, source states, prepared plans, deployment documents,
    staging paths and file-download scratch retire on success/refusal. Repeated
    requests preserve writer-lock ordering, stale-review and disk preflight,
    interrupted stages and retained failed publications. Production catalog
    migration and broader graphical/runtime gates remain open.
  - [x] [Owned complete HTTPS acquisition](tests/packages/https-owner-check.md)
    retires argument construction and Range-fallback messages across complete
    success, transport failure and captured-output refusal paths. Repeated
    process cases check child/descriptor retirement on both native targets;
    host TLS repetition checks public fetch, signed refresh and installation,
    certificate/hostname refusal, bounded recovery and independent replies.
    Public repositories/proxy fleets and broader release gates remain open.
  - [x] [Real native HTTPS acquisition](tests/packages/https-runtime-check.md)
    uses target `/usr/bin/curl` and OpenSSL on both architectures against a local
    signed repository. All 23 cases preserve authenticated state, certificate
    and hostname refusal, exact interrupted-prefix retries, bounded recovery,
    child retirement and zero scoped parent request/reply allocations across
    200 measured calls per guest. Creator file reservations settle between
    cases; ordinary and ASan/UBSan host runs cover the same case list.
    Public repository/proxy qualification and production catalog rollout remain open.
- [ ] Provide a graphical software manager with search, descriptions, provenance,
  permissions, progress, uninstall, updates and useful failure diagnostics.
  - [x] [Native release first-run review](tests/packages/software-first-run-native-check.md)
    offers ordinary accounts the staged
    complete application set without requiring legacy registration or `pkg`.
    Review opens Software's read-only deployment proposal; confirmation and
    administrator approval remain separate. A saved per-home skip choice
    prevents the prompt returning after reboot. Both native targets exercise
    the actual first-run card, read-only proposal, separate signed install and
    saved Review choice across two installed-root boots; host checks also cover
    saved Skip and failed choice publication. Production publisher selection
    and migration of the legacy catalog remain open.
    [Generic release routing](tests/packages/signed-legacy-routing-check.md)
    admits any nonempty protected root set with complete exact locks through
    the compositor's fixed review action. Production and sanitizer host checks
    and [both compositor builds](tests/packages/section14-target-build.md) pass.
    The [native generic routing check](tests/packages/software-release-routing-native-check.md)
    also passes on both targets: real Skip, refused ordinary broker actions,
    rendered signed Counter proposals, separate confirmation/administrator
    approval and persisted application data across two cold boots. Each target
    rejects all 106 evidence corruptions. This qualifies the retained six-source
    compositor; the later combined Launch options compositor remains separate.
  - [x] [Admitted PCM launch portal host checks](tests/packages/audio-portal-host-check.md)
    bind output-only 48 kHz stereo streams to the signed generation lease,
    package identity, exact private endpoint and immutable active-seat login
    labels before account isolation. Applications receive no raw sound-device
    path. The retained host run passed 52 checks, including allocation ownership,
    refusal and production C generation for both targets. The
    [paired QEMU checks](tests/packages/audio-portal-native-check.md#finalized-qemu-waveform-capture)
    pass exact stereo waveforms, seat switching and cleanup on both targets.
    The [interrupted-wait checks](tests/packages/audio-portal-native-check.md#pcm-portal-signal-interruption)
    verify that handled signals preserve acknowledgements, deadlines and lease
    closure.
    The [HD Audio stall check](tests/packages/audio-portal-native-check.md#hd-audio-stall-and-close-recovery)
    verifies bounded write and drain failures and successful reuse after close.
    The [VirtIO stall check](tests/packages/audio-portal-native-check.md#virtio-sound-stall-recovery)
    verifies playback recovery after an acknowledged device reset. The
    Apple speaker [drain](tests/packages/audio-portal-native-check.md#apple-speaker-drain-fault-reporting)
    and [write checks](tests/packages/audio-portal-native-check.md#apple-speaker-write-fault-reporting)
    verify `EIO`, exact partial writes and a latched protection shutdown in
    QEMU. Independently reviewed audio kernel seals and physical Apple speaker
    validation remain open.
  - [x] [Ordinary-account graphical sessions](tests/packages/software-session-check.md)
    use the effective account's home and child environment, inherited console
    descriptors, private readiness and shared numeric broker/framebuffer paths.
    Both native targets check actual external frame acknowledgements, broker
    peer identity and refusal from a second ordinary account. Complete installed
    login acceptance and foreign audio services remain separate gates.
  - [x] [Graphical registration, login and session switching](tests/graphical-login/check.md)
    start the manager from normal desktop init, use an exclusive first-account
    registration screen and an ordinary greeter, and expose Switch user and
    Log out in the managed desktop. The inherited root-peer-checked channel
    keeps passwords off arguments and explicitly retires secret input. Both
    targets drive the actual manager/compositor through refusal, stopped-session
    switching, same-session resume, complete logout and fresh login with retained
    home data. This direct-manager fixture does not qualify complete normal-init
    or installed-system login acceptance.
  - [x] [Installed graphical acquisition and persistence](tests/packages/software-graphical-check.md)
    run the production compositor and Software as an ordinary administrator on
    both targets. Pointer and keyboard input confirm a signed Counter install
    through the real approval dialog, reopen its saved data and verify it after
    an installed-root reboot. Retained screenshots, exact state/ownership checks
    and sealed source/artifact receipts qualify this native example; whole-catalog,
    complete installed login and device/crash acceptance remain open.
  - [x] [Installed graphical maintenance](tests/packages/software-maintenance-native-check.md)
    uses visible Software controls and separate administrator approvals to
    refresh, update, roll back, uninstall and reinstall signed Counter from
    cache on both architectures. Two installed-root boots preserve private data;
    five independent complete proposals leave activation and approvals unchanged.
    Exact signed state, 32 screenshots per target, all frozen compositor inputs
    and boot-bound guest shutdowns are retained, with 50 altered-proof refusals
    per architecture. Production catalogs and broader runtime acceptance remain open.
  - [x] [Production-init installed login and Software](tests/normal-init-software/check.md)
    boot the real ARM PID 1 and x86 production init script, install an ext2 root,
    register the initial administrator and reach an ordinary authenticated desktop.
    Both targets use visible Software controls and separate password approvals for
    signed install, uninstall and cached reinstall. Two cold boots preserve exact
    accounts, trust, package state and private Counter data. Actual child reaping,
    30 screenshots per target and guest-initiated shutdowns are retained; independent
    admission rejects 32 altered proofs per architecture. Autonomous firmware boot,
    other root/volume configurations and broader catalog/device acceptance remain open.
  - [x] [Reviewed permission changes](tests/packages/review-permissions-check.md)
    compare frozen installed and target declarations across dependencies,
    updates, repair, rollback and removal. Format 2 carries owned prior facts;
    full/compact readers preserve approval state and explicit legacy uncertainty.
    [Action/version validation](tests/packages/review-actions-check.md) refuses
    contradictory installed-state claims in both formats and nested exports
    before confirmation; unavailable history stays explicitly unknown.
  - [x] [Owned live progress rejection](tests/packages/software-progress-memory-check.md)
    retires ignored decoder errors, preserving admitted progress, bounded stream
    recovery and human diagnostics. Fragmented valid/invalid/oversized streams
    and rendering have repeated allocation and sanitizer checks.
  - [x] [Owned catalog observations](tests/packages/software-view-owner-check.md)
    give V callers independently closeable rows and nested metadata, retiring
    configuration, catalogs, installed state and resolution scratch. Tracked
    public reads and refusal paths preserve locks, activation and stored bytes;
    CLI and native checks retain existing presentation and maintenance behavior.
  - [x] [Actionable HTTPS failures](tests/packages/https-diagnostics-check.md)
    preserve transport status and add recovery guidance for connection, DNS,
    proxy, timeout, interruption, HTTP/TLS, size-limit and missing-tool errors.
    Service replies retain the explanation without depending on daemon stderr;
    existing partial recovery and retry rules remain enforced. Host TLS and
    native output checks qualify the change; broader release gates stay open.
  - [x] [Installed dependency inspection](tests/packages/software-dependencies-check.md)
    shows installed requirements, version bounds and actual versions separately
    from update previews. A bounded graph walk names a requiring requested app
    through shared dependencies/cycles; older services report incomplete facts.
    Inspection preserves review/approval state. Full graphical-session and
    production catalog/runtime acceptance remain open.
  - [x] [Installed publisher provenance](tests/packages/software-provenance-check.md)
    keeps the installed generation's repository/key separate from a displayed
    update, including key rotation, revocation and unavailable catalogs. Complete
    and compact details show both identities or explicit legacy unavailability;
    malformed replies preserve the previous view. Graphical-session and broader
    catalog/runtime release acceptance remain open.
  - [x] [Deployment file selection](tests/packages/software-deployment-chooser-check.md)
    uses the session file dialog for organization manifests and exported locks,
    preserves drafts on cancellation/failure, and discards late selections after
    editing, navigation or review. Selection requires a separate review and
    confirmation; full graphical-session acceptance remains open.
    [Compact Deployment forms](tests/packages/software-deployment-form-check.md)
    retain literal editing and paged file/release/management actions at 320×240,
    complete help and diagnostics, with approval on the full reviewed plan.
    [Compact Save installed](tests/packages/software-snapshot-compact-check.md)
    also retains filename editing and saving at 320×240, protects active writers
    through real child exit and keeps drafts/receipts across smaller windows.
    Host production, sanitizer and render-allocation checks qualify this UI;
    native graphical acceptance remains separate.
    [Compact offline export](tests/packages/software-mirror-compact-check.md)
    supports destination editing, selected/installed/deployment scopes and
    source navigation at 320×240. Saved sources retain their fixed digest;
    live reviews offer Stop and publication keeps its full approval gates.
    Five host modes, both target C-generation checks and the historical
    Software fixture pass. Each tracked mode retains zero V bytes and records
    across 12,000 draft/navigation trees; native graphical acceptance remains open.
    [Compact policy recovery](tests/packages/software-policy-recovery-check.md)
    exposes Reload after stopped, failed or invalid reads without losing the
    literal filename. Real-child production and sanitizer checks cover recovery;
    repeated compact rendering retains no tracked V allocations.
    [Compact repository recovery](tests/packages/software-repository-recovery-check.md)
    offers Reload list after stopped, failed or invalid reads, preserving literal
    repository drafts and the previous valid list. Recovery controls stay bounded
    at small sizes, and protected enrollment/revocation/refresh writers retain
    their navigation and close guards.
    [Compact audit recovery](tests/packages/software-audit-search-check.md#compact-recovery-2026-10-26)
    retains Reload, complete diagnostics and report readers at 320×240, with
    Stop while running and frozen-path retries. Combined host checks also cover
    [installed-name search](tests/packages/software-view-owner-check.md#installed-name-search-2026-10-26)
    across renamed updates. Normal, production, sanitizer and tracked rendering
    checks pass; each tracked audit render mode retains zero V bytes and records
    across 18,000 trees. Guest graphical acceptance remains open.
  - [x] [Compact Launch entry](tests/packages/software-launch-navigation-check.md#compact-entry-follow-up-2026-10-26)
    opens Launch options for the selected eligible installed application at
    320×240 and 180×220, preserving catalog selection and worker guards.
    Normal, production and sanitizer host checks and both static desktop target
    builds pass; native graphical and broader runtime acceptance remain open.
- [ ] Package native, Linux, Windows and Apple-compatible apps with isolated
  runtimes, launcher/association registration and clean uninstall behavior.
  - [x] [Bare MIME association admission](tests/packages/mime-association-check.md)
    applies one bounded grammar to signed manifests and decoded registrations,
    preserving literal case, vendor names and structured suffixes. Four
    old-validator controls and nine fixed normal/production/sanitizer profiles
    pass on the host, with zero retained allocations during repeated scans.
    Guest Open With and broader runtime acceptance remain separate.
  - [x] [Lossless XDG launcher labels](tests/packages/desktop-entry-check.md)
    preserve signed names and comments containing literal backslashes or boundary
    spaces. Exact encoding, signed install/repair/update/remove/rollback,
    installed-health refusals, sanitizers and repeated zero-retention checks
    pass on the host. Guest graphical interoperability remains separate.
  - [x] [Signed Neovim terminal packages](tests/packages/neovim-check.md)
    retain the real 0.12.5 static editor, complete upstream runtime, pinned
    sources and redistribution notices for both architectures. Ordinary-user
    PTY input/resize/save, live leases through uninstall/reinstall, signed
    runtime update/rollback and offline cached document reopen pass on both
    guests, with twelve altered-evidence refusals per target. Lua/LPeg and
    Vimscript syntax are qualified; grammar DSOs, LuaJIT, external providers
    and release catalog selection remain open.
  - [x] [Declared Neovim acquisition routing](tests/packages/signed-legacy-routing-check.md)
    sends explicit setup installs and stale legacy requests to Software's
    read-only signed release review when the protected target declaration
    selects `org.neovim.editor` as a locked root. Invalid declarations or
    unavailable review delivery refuse fallback. The
    [paired native routing check](tests/packages/signed-legacy-routing-check.md#paired-native-neovim-setup-routing)
    shows the complete signed proposal on both targets from the real Neovim
    setup command. The [approval check](tests/packages/signed-legacy-routing-check.md#approved-neovim-install-through-software)
    verifies the installed lock and launches Neovim under the ordinary account
    on both targets, including the [1 GiB approval replay](tests/packages/signed-legacy-routing-check.md#approved-neovim-install-with-1-gib).
    Production publisher selection and other legacy applications remain open.
  - [x] [Mixed signed release approval](tests/packages/signed-legacy-routing-check.md#mixed-signed-release-approval)
    composes the native SDK, Neovim, SQLite and FFmpeg profiles into one
    signed offline candidate. Both 1 GiB guests approve seven roots through
    Software, verify the ten-package closure, and exercise native document
    grants, Neovim, SQLite database persistence and FFmpeg/FFprobe isolation.
    The [installed maintenance check](tests/packages/signed-legacy-routing-check.md#mixed-catalog-maintenance-on-an-installed-disk)
    passes on both architectures across three cold boots of a VJFS disk. It
    checks graphical approval, a reviewed runtime-only upgrade and rollback,
    uninstall, cached reinstall and exact retention of private data.
  - [x] [Authenticated hosted X11 launches](tests/wine-host/README.md)
    create a private per-account authority and fresh random cookie, grant only
    its exact socket/authority, and forward the validated pair through the
    isolated package-account transport. Software routes signed display packages
    through the bridge with literal arguments. Both guests check correct-cookie
    presentation, wrong/missing-cookie and second-account refusals, and generation
    lease retention until natural child exit after the display server is reaped.
    Host sanitizer routing and both compositor builds supplement the native CLI
    fixture; audio and arbitrary catalog apps remain open.
  - [x] [Native Software hosted X11 interaction](tests/software-hosted-x11/README.md)
    launches a locally signed Xlib client through visible Software controls as
    an ordinary account on both installed guests. Actual child painting and
    pointer repaint, bridge/server reap and private-object cleanup after window
    close, and generation lease retention through natural child exit pass.
    Eight screenshots, guest shutdowns and forty altered-evidence refusals per
    target are retained. Acquisition, production publishers and arbitrary foreign
    applications remain separate gates.
  - [x] [A Win64 publisher profile](tools/packages/SDK.md#wine-win64-publisher-profile)
    pins publisher-supplied application/runtime closures for both hosts, checks
    PE32+ payloads and native launchers, and retains explicit licensing and
    runtime bounds. [Publisher lifecycle checks](tests/packages/wine-profile-check.md)
    cover signed offline install, registration, removal and rollback.
  - [x] [Pinned Win64 probe production](tests/packages/wine-pe-check.md) compiles
    a real Windows API program through V/MinGW and retains the AMD64 PE32+
    console executable, source/C, build commands and input/output inventories.
    Production-mode source binding and fourteen independent refusal controls
    qualify the local producer; Wine execution and hermetic builds are not claimed.
  - [x] [Local Win64 receipt admission](tests/packages/wine-pe-admission-check.md)
    binds runtime qualification inputs to exact producer commands/environment,
    complete compiler/MinGW inventories, source copies and fourteen declared
    output files. Header/digest agreement, resealed refusals, repeated zero V
    retention and descriptor cleanup pass with host sanitizers and a real
    producer receipt. Publisher authentication and PE execution remain separate.
  - [x] [A V Win64 calculator probe](tests/packages/wine-calculator-check.md)
    builds real USER32 controls through the pinned PE producer. Arithmetic,
    bounded input, formatting and 10,000 zero-retained V allocation cycles pass
    normal/production/sanitizer host checks; a production arithmetic mutation
    refuses and the real PE receipt is admitted. A subsequent
    [signed x86 graphical qualification](tests/packages/wine-gui-check.md)
    passes real painting, pointer arithmetic and natural close; ARM graphical
    startup and desktop embedding remain open.
  - [x] [Wine adapter host boundaries](tests/packages/wine-prefix-check.md)
    qualify private per-account prefix/IPC preparation and exact pinned Wine
    and AArch64 translator patches with measured ownership and sanitizers.
    Translation requires separate writable/executable mappings, with no W+X
    exception. [Bounded local source evidence](tests/packages/local-source-evidence-check.md)
    checks exact inventories/hashes but accepts only explicitly incomplete,
    local-qualification records. Complete corresponding source, redistribution
    authority and real Wine/translation execution remain open.
    [Native startup diagnostics](tests/packages/wine-startup-check.md) also pass
    the x86_64 ownership control for Windows-only metadata permission: private
    socket mode changes succeed; protected root-owned payload descriptors
    refuse chmod, explicit timestamps and access ACL changes. Signed execution
    and detached-server lease qualification remain open.
  - [ ] Qualified isolated Wine/translation and Apple runtime catalogs, including
    ordinary-user graphical execution and their required IPC/device services.
    The retained [translated fork regression](tests/packages/wine-translation-fork-check.md)
    records an ARM failure after the first fork with split RW/RX mappings. An
    A/B boot traces this to the translator, not the kernel: QEMU shares its
    memfd JIT buffer between parent and child, while the stock translator with
    W+X passes all 32 forks. The source-built translator now carries
    `splitwx-fork.patch`, and with it all 32 forks pass as uid 1000 without W+X.
    Local runtime construction can now select the source-built translator.
    The [Wine pledge continuation](tests/packages/wine-pledge-check.md) passes
    the signed ARM Win64 console probe after admitting four file-query ioctls
    under `rpath`; both architectures pass 20 focused controls and the full
    security suite. A [fresh fork-safe producer and independent ARM retainer](tests/packages/wine-forksafe-retention-check.md)
    now pass all 55 evidence refusal controls, including resealed translator
    changes and omitted hidden compiler inputs. The original historical
    attempts remain refused. [Private NLS discovery](tests/packages/wine-nls-check.md)
    now uses the bridge's admitted absolute identity and passes fresh ARM signed
    execution. The subsequent [PE loading under W^X](tests/packages/wine-pe-wx-check.md)
    fixes initial writable/executable image requests: fresh signed Win64 console
    execution and independent retention pass on both architectures. Native x86
    also passes RW-to-RX execution, W+X refusal and all 49 evidence controls.
    Its [trampoline unwind metadata](tests/packages/wine-unwind-check.md) now
    preserves all 701 original frame programs and adds the loader hook's frame.
    A native GCC test recovers the caller and six saved registers, rejects the
    missing-frame control and checks retirement; both signed Win64 runs and
    independent retainers pass, with 51 x86 evidence refusals.
    [Vectored exception continuation](tests/packages/wine-exception-check.md)
    now passes signed software exceptions, protected-page read-fault recovery,
    handler ordering and removal on both architectures, with independent
    receipt admission and all 55 x86/64 ARM evidence refusals. Stack-based SEH
    and broader signal coverage remain open.
    [Graphics dependency construction](tests/packages/wine-graphics-check.md)
    now includes pinned dlopen-only FreeType/Fontconfig and complete font
    provenance. Fresh signed console runs pass on both architectures with
    59 x86/68 ARM evidence refusals.
    Its [private XImage fallback](tests/packages/wine-ximage-check.md) now
    avoids a forbidden SysV allocation without changing sandbox permissions.
    Fresh signed console runs and all 61 x86/70 ARM evidence refusals pass.
    [Signed x86 graphical calculator qualification](tests/packages/wine-gui-check.md)
    now passes authenticated paint, real pointer arithmetic, natural close,
    fixture retirement and independent signature/pixel/runtime admission,
    with eleven targeted evidence refusals. A subsequent
    [ARM shared-page diagnostic](tests/packages/wine-shared-pages-check.md)
    passes twelve native/translated cases and measures unsupported 4 KiB
    shared views on its 16 KiB host; ARM graphical startup remains open.
    [Offline prefix bootstrap](tests/packages/wine-bootstrap-check.md) now
    selects Wineboot's literal-hostname fallback without requesting DNS or
    widening package permissions. Fresh signed console runs pass on both
    architectures, with all 63 x86/72 ARM evidence refusals, and x86 graphical
    paint/input/close still passes with eleven GUI refusals. The ARM
    retry removes the socket abort but retains shared-user-data mapping and
    services startup failures; ARM graphical acceptance remains open.
    The subsequent [host-page-compatible shared-data qualification](tests/packages/wine-shared-user-check.md)
    enlarges the private KUSER section to 16 KiB and moves Wine's private
    dispatcher to a separate host page, updating all 663 generated syscall
    stubs. Real signed console execution, coherent aliases and private child
    isolation pass on both architectures, with 73 x86/82 ARM evidence refusals.
    A syscall trace identifies the remaining child startup failure in the
    1 GiB ARM test guest as `fork` returning `ENOMEM`. With an explicit 3 GiB
    ARM guest, the signed graphical calculator now passes real paint, pointer
    arithmetic to `42`, natural close and process retirement too. This qualifies
    that local calculator/runtime closure; general partial-page shared mapping
    support and broader Windows application acceptance remain open.
    Desktop embedding, detached-server lease coverage, complete source and
    redistribution acceptance remain open.
    [Deterministic parent-publication checks](tests/packages/wine-lease-supervision-plan.md#deterministic-publication-interleavings-2026-11-13)
    now force parent retirement before clone/adoption publication on both
    architectures; fixed test kernels pass and both unsafe-order controls
    refuse at their intended wait-ownership gates. Default kernels exclude the
    hooks and pass ordinary subreaper regressions. Production Wine lease
    supervision remains open.
    A [standalone lease holder](tests/packages/wine-lease-supervision-plan.md#standalone-holder-primitive-2026-11-13)
    now passes native ARM/x86 lifecycle, caller-death, resource-refusal and
    signal-window controls. It remains disconnected from package launches;
    foreground Wine server ownership and production integration remain open.
    An [owned prefix launch guard](tests/packages/wine-lease-supervision-plan.md#standalone-prefix-launch-guard-2026-11-13)
    now passes ARM/x86 contention, close-on-exec, replacement and descriptor
    checks, plus host heap/sanitizer controls. Managed Wine server admission
    and generation lease integration remain open.
    [Server identity checks](tests/packages/wine-lease-supervision-plan.md#server-identity-prerequisite-2026-11-13)
    now verify the owned unreaped child, POSIX lock owner and connected Unix
    peer in both native guests, preserving protocol bytes and child status.
    [Server directory capture](tests/packages/wine-lease-supervision-plan.md#server-directory-capture-2026-11-13)
    now passes ARM/x86 and host checks for private directory/lock identity,
    busy-lock and existing-endpoint refusal, replacement and allocation cleanup.
    [Endpoint metadata capture](tests/packages/wine-lease-supervision-plan.md#endpoint-metadata-capture-2026-11-13)
    now retains socket/parent identities in both native guests, rejects
    replacements and leaves live/retired listener behavior intact across
    metadata closure/retention.
    [Authenticated retained connections](tests/packages/wine-lease-supervision-plan.md#authenticated-retained-connection-2026-11-13)
    now pass native long-path, forced path-replacement, foreign-peer, backlog
    timeout and protocol/descriptor checks. Signed foreground startup, actual
    client handoff and production lease integration remain open.
    An [owned server child primitive](tests/packages/wine-lease-supervision-plan.md#owned-server-child-primitive-2026-11-13)
    now passes ARM/x86 exec reporting, exact wait/termination, descriptor and
    signal controls, and connects an execed fixture through the authenticated
    socket path. A [bounded readiness wait](tests/packages/wine-lease-supervision-plan.md#bounded-server-readiness-2026-11-13)
    now joins exec, namespace, lock and peer checks while preserving child
    ownership on timeout/refusal. Native success and timeout loops retain no V
    allocations or descriptors. The [bridge environment boundary](tests/packages/wine-lease-supervision-plan.md#bridge-environment-boundary-2026-11-13)
    now clears inherited server-socket overrides at top-level entry while
    preserving nested alias handoff; host sanitizer checks and both runner
    target builds pass. [Authenticated client descriptor handoff](tests/packages/wine-lease-supervision-plan.md#authenticated-client-descriptor-handoff-2026-11-13)
    now passes real client exec, explicit environment, parent-copy closure,
    failure/status and signal controls on both native architectures. Actual
    Wine bootstrap through this path now passes a
    [retained x86 Wine diagnostic](tests/packages/wine-lease-supervision-plan.md#retained-x86-wine-startup-diagnostic-2026-11-13):
    the owned foreground server, authenticated handoff and real Win64 probe
    complete successfully. [Captured client working directories](tests/packages/wine-lease-supervision-plan.md#captured-client-working-directory-2026-11-13)
    now pass native relative-file and replacement controls on both architectures,
    plus real Wine relative executable startup on retained x86. A
    [real Wine lease diagnostic](tests/packages/wine-lease-supervision-plan.md#real-wine-lease-composition-2026-11-13)
    now keeps a diagnostic lease busy after manager and caller death while
    the adopted x86 Wine server lives, then releases it after retirement.
    The unheld control detects early release. A standalone
    [Win64 cwd API diagnostic](tests/packages/wine-lease-supervision-plan.md#windows-relative-file-apis-2026-11-13)
    now passes current-directory, relative read/write and child-inheritance
    checks through owned x86 Wine, including space-containing paths and an
    incorrect-directory control. An
    [owned Wine sandbox diagnostic](tests/packages/wine-lease-supervision-plan.md#owned-wine-under-package-sandbox-policy-2026-11-13)
    now passes foreground startup and the Win64 cwd probe under the current
    Windows process promises and grant classes, with unveil and pledge refusal
    controls. [Real Wine prefix relaunch checks](tests/packages/wine-lease-supervision-plan.md#prefix-contention-and-post-manager-relaunch-2026-11-13)
    now refuse a competing guard and a surviving server after manager death,
    then pass a same-prefix launch after retirement. The SDK entrypoint now has
    an [opt-in owned x86 mode](tests/packages/wine-lease-supervision-plan.md#opt-in-owned-sdk-entrypoint-2026-11-13)
    that passes actual SDK loading, real Win64 execution through the retained
    sandbox and application-path refusal. Default ARM/x86 builds still pass.
    [Opt-in package dispatch](tests/packages/wine-lease-supervision-plan.md#opt-in-generation-lease-dispatch-2026-11-13)
    now threads verified generation leases from ordinary and prepared-service
    launches into the private holder for Windows. Native adoption/lifetime,
    status and missing-lease controls pass. [Concurrent native holders](tests/packages/wine-lease-supervision-plan.md#concurrent-native-holders-2026-11-13)
    now preserve independent leases and exit statuses on both architectures
    while an unrelated fixture child remains waitable. A [concurrent caller-death case](tests/packages/wine-lease-supervision-plan.md#concurrent-native-caller-death-2026-11-13)
    also retains the orphaned holder's lease through the other launch's
    retirement and preserves both original statuses. A [native descendant burst](tests/packages/wine-lease-supervision-plan.md#native-descendant-burst-2026-11-13)
    now retains the lease through 64 new descendants and a final adopted
    survivor on both architectures, preserving the initial status.
    [Low-descriptor handling](tests/packages/wine-lease-supervision-plan.md#low-numbered-generation-leases-2026-11-13)
    now preserves a verified lease occupying a stdio slot without passing it
    to the workload. A [fresh locally signed x86 console launch](tests/packages/wine-lease-supervision-plan.md#fresh-signed-owned-x86-launch-2026-11-13)
    now passes publishing, installation and the current CLI-to-owned-SDK path,
    with a busy generation lease at readiness and observed Wine processes gone
    at CLI return. [Installed-generation collection](tests/packages/wine-lease-supervision-plan.md#collection-after-initial-client-exit-2026-11-13)
    now retains an obsolete generation through three collection attempts after
    the initial client exits with a live Windows child/server, then removes it
    after natural retirement while preserving initial status 37. This is a local
    x86 console check. A [signed caller-death case](tests/packages/wine-lease-supervision-plan.md#signed-caller-death-2026-11-13)
    now kills the ordinary package caller while its private holder and Wine
    workload survive, retains the obsolete generation through collection, then
    collects the holder's original status 37 and retires the generation after
    natural workload exit. A [zero-live-client idle-server case](tests/packages/wine-lease-supervision-plan.md#idle-server-after-client-retirement-2026-11-13)
    also retains that generation through collection after caller death and
    client retirement, while the server and holder remain live, then removes
    it after natural retirement. The caller-death and idle-server modes require
    [competing-prefix refusal](tests/packages/wine-lease-supervision-plan.md#signed-prefix-contention-after-caller-death-2026-11-14)
    through the actual package CLI, preserving the original live workload and
    lease. A separate [signed SDK-manager death case](tests/packages/wine-lease-supervision-plan.md#signed-sdk-manager-death-2026-11-14)
    now retains the generation through manager SIGKILL, server adoption and
    foreign-server refusal, then collects the holder with manager status 137
    after natural Wine retirement. A [same-generation signed relaunch](tests/packages/wine-lease-supervision-plan.md#signed-prefix-relaunch-2026-11-14)
    now reuses the private prefix after that retirement, preserving private
    data, returning 37 and releasing the new lease. Runtime-generation prefix
    migration and holder death remain separate gates. A [read-only builtin
    binding review](tests/packages/wine-lease-supervision-plan.md#runtime-binding-review-2026-11-14)
    now reports current/prior generation links and refuses structurally unsafe
    inputs. An [idle binding review capture](tests/packages/wine-lease-supervision-plan.md#idle-binding-review-coordination-2026-11-14)
    now retains managed-launch exclusion and rechecks server admission and
    binding rows. [Both-architecture real-root CLI qualification](tests/packages/wine-lease-supervision-plan.md#both-architecture-prefix-command-refusals-2026-11-14)
    now passes signed marker-package installation, ordinary-account review,
    exclusive missing-link additions, competing-launch and personal-file refusals,
    and repetition in guests. [Staged runtime migration](tests/packages/wine-lease-supervision-plan.md#staged-migration-in-both-guests-2026-11-14)
    now retargets signed marker-runtime links and adds missing links under
    real-root admission in both guests. [Migration-owner SIGKILL recovery](tests/packages/wine-lease-supervision-plan.md#migration-owner-death-in-both-guests-2026-11-14)
    retains the live owner's guard/lease, releases both on death and resumes via
    fresh admission in both guests. The explicit [public migration command](tests/packages/wine-lease-supervision-plan.md#public-migration-command-2026-11-14)
    also passes CLI-owner SIGKILL/resume and repetition in both guests.
    [Public staging controls](tests/packages/wine-lease-supervision-plan.md#public-migration-staging-controls-2026-11-14)
    preserve unknown files, directories and links at the staging path and
    resume a valid retained stage first in both guests.
    [Bounded migration payload hashing](tests/packages/wine-lease-supervision-plan.md#bounded-migration-payload-hashing-2026-11-14)
    now avoids full-payload rehashing for every link while retaining per-write
    structural and target checks; host scaling and both guest suites pass.
    The initial [real Wine migration probe](tests/packages/wine-lease-supervision-plan.md#real-wine-migration-budget-refusal-2026-11-14)
    exposed a resource-budget refusal after 128 of 741 links.
    [Resource-bounded migration](tests/packages/wine-lease-supervision-plan.md#resource-bounded-migration-and-real-wine-relaunch-2026-11-14)
    now completes all 741 links and passes a real Win64 relaunch from the new
    generation, preserving private data and releasing the lease. Full checks
    bracket migration, with fresh per-link admission before replacement.
    [Signed generation rollback](tests/packages/wine-lease-supervision-plan.md#signed-generation-rollback-and-post-collection-review-2026-11-14)
    also passes a second 741-link migration, real Win64 relaunch and full public
    prefix review after collection in a fresh signed-package x86 run. The Wine
    payload remains unchanged across these generation transitions.
    [Removed-builtin rollback controls](tests/packages/wine-lease-supervision-plan.md#removed-builtin-rollback-refusal-and-recovery-2026-11-14)
    now pass in both signed marker guests: all public prefix commands preserve
    obsolete links on refusal; explicit fixture-owner cleanup permits migration
    to the restored inventory. Actual Wine-version compatibility remains open.
    [Measured adapter allocation cleanup](tests/packages/wine-lease-supervision-plan.md#measured-binding-adapter-allocation-cleanup-2026-11-14)
    releases filename/digest temporaries and the captured-owner shell. Selected
    741-row host review/recheck/capture/migration phases now retain zero
    V-managed allocations; both guest regression suites pass. Whole-launch and
    broader kernel/mapping lifetime qualification remain open.
    [Measured refusal cleanup](tests/packages/wine-lease-supervision-plan.md#measured-binding-refusal-cleanup-2026-11-14)
    also passes 100 attempts per selected error path with zero retained V heap
    allocations and unchanged descriptor availability under a 32-FD host limit,
    including the full 741-row AddressSanitizer probe.
    [Public service heap cleanup](tests/packages/wine-lease-supervision-plan.md#public-service-review-heap-and-decoded-state-cleanup-2026-11-14)
    now eliminates measured service-owner/decoder retention: both signed marker
    guests complete 100 ordinary-account review/recheck/close cycles with zero
    retained V allocations and correct generation-lease release. Host truncated-
    input cleanup and both migration/recovery suites also pass.
    [Public service refusal lifetimes](tests/packages/wine-lease-supervision-plan.md#public-service-refusal-heap-and-coordination-cleanup-2026-11-14)
    also pass 100 attempts per selected error in both signed marker guests,
    retaining zero measured V allocations, releasing failed-admission leases
    and reader locks, and preserving a live migration owner's guard and data.
    [Public service write lifetimes](tests/packages/wine-lease-supervision-plan.md#public-service-generation-retarget-heap-cleanup-2026-11-14)
    now pass 100 cycles each of idempotent migration, missing-link additions
    and prior-generation retargeting in both signed marker guests, with distinct
    signed payload bytes, zero retained tracked V allocations and released
    generation leases/store reader locks after close.
    A [paced 741-row service probe](tests/packages/wine-lease-supervision-plan.md#paced-741-row-public-service-probe-and-x86-checkpoint-2026-11-14)
    passes 10 cycles per write phase on ARM with zero retained tracked V
    allocations. [Unchanged final x86 binaries now also pass](tests/packages/wine-lease-supervision-plan.md#unchanged-final-x86-service-probe-requalification-2026-11-14)
    the paced 741-row and 100-cycle two-row checks within their original bounds.
    Unpaced ARM owner-budget refusals and earlier x86 timeouts remain retained.
    [Reported directory-sync failure recovery](tests/packages/wine-lease-supervision-plan.md#reported-directory-sync-failure-recovery-2026-11-14)
    now passes eight migration and one additions `EIO` boundary cases in both
    native guests, requiring exact partial state and fresh-capture recovery;
    host ASan and a missing-interception control also pass.
    [VJFS acknowledged-sync VM-cut recovery](tests/packages/wine-lease-supervision-plan.md#vjfs-prefix-recovery-across-acknowledged-sync-vm-cuts-2026-11-14)
    now passes three adapter cut points in both guests with clean filesystem
    inspection; plain-ext2 post-rename allocation failures remain retained.
    [Signed real-root service recovery](tests/packages/wine-lease-supervision-plan.md#signed-real-root-service-recovery-across-vjfs-vm-cuts-2026-11-14)
    also passes those cuts on both architectures with persistent signed state,
    fresh public admission and generation/store coordination release.
    [Public CLI VM-cut recovery](tests/packages/wine-lease-supervision-plan.md#public-cli-recovery-across-vjfs-vm-cuts-2026-11-14)
    now passes those three points on both architectures using a byte-identical
    dispatcher entrypoint with test-only sync interception, cold public-command
    migration/repetition/review JSON checks and clean filesystem inspection.
    The [full small-fixture sync matrices](tests/packages/wine-lease-supervision-plan.md#all-mode-small-fixture-sync-boundary-matrices-2026-11-14)
    extend coverage to all eight boundaries through direct adapter, signed-service
    and public CLI entrypoints, including completed writes before return;
    exact cold namespace checks precede idempotent recovery.
    [741-row public CLI recovery](tests/packages/wine-lease-supervision-plan.md#selected-741-row-public-cli-vm-cuts-2026-11-15)
    now passes four sampled cuts on both architectures with prepared baselines,
    plus the original x86 installation/recovery workflow. Every public reply
    validates all 741 targets; earlier failed timing checkpoints remain retained.
    Broader power-loss recovery and Wine version-upgrade/GUI compatibility
    remain open; ARM owned Wine execution is not qualified.
    [Owned-build receipt admission](tests/packages/wine-lease-supervision-plan.md#owned-build-receipt-preflight-2026-11-13)
    now has a read-only preflight and rejects 32 receipt mutations through both
    preflight and full controller startup before signing or guest setup.
    [Explicit x86 holder-death retention](tests/packages/wine-owned-retain-check.md)
    now passes real and unchanged copied evidence baselines, signed Wine
    collection and forty-four resealed refusal cases. Selected
    [V source-generation host admission](tests/packages/wine-v-host-check.md)
    also binds closed child environments and observed ordinary V image bytes
    alongside the C/header/linker and Clang/LLD image checks. The
    [host controller/producer/retainer builder](tests/packages/wine-host-build.md)
    now retains and admits selected V/C inputs, explicit SDK/resource selection
    and observed tool images for real host executables, with eighty-four exact
    admission refusals and real entrypoint checks.
    [Required host receipts](tests/packages/wine-host-required-check.md) now bind
    all three qualification roles and their retained input graphs, including
    producer admission before signing and both bindings after guest execution.
    A fresh signed x86 holder-death/collection run, sixty-five retention refusals
    and eighteen startup/pre-sign refusals pass. Format-10 host receipts require
    captured Mach-O inputs, identical replay and observed file-load coverage for
    every running qualification role. The separate [Mach-O link check](tests/packages/wine-mach-link.md)
    also passes thirty-one refusal controls. The [SDK declaration audit](tests/packages/wine-sdk-check.md)
    now requires graph validation, source pins and retained bytes for all
    qualification roles, with declared reexport coverage across all targets.
    Required [installed-SDK read-denied replay](tests/packages/wine-host-required-check.md)
    reproduces all four host-role executables, with sixteen runtime denial
    controls and eighty-four host admission refusals. Its complete record is
    mandatory in producer/controller/retainer graphs, including after the guest.
    The [standalone audit](tests/packages/wine-sdk-denied-replay.md) keeps its
    historical format-4 contract. Required
    [ordinary file-data capability replay](tests/packages/wine-host-required-check.md)
    reproduces all four host roles with exact captured/tool-file literals,
    twenty runtime denial controls and four allowed-read controls. Its recomputed
    permissions and full control graph are mandatory in all qualification host
    records; consistently resealed extra permissions refuse. The original
    [standalone qualifier](tests/packages/wine-read-closed-replay.md) retains its
    format-5 contract. An additive
    [directory-read qualifier](tests/packages/wine-directory-closed-replay.md)
    reproduces all four roles with exact ancestor-directory permissions, thirty-two
    runtime denials and eight allowed controls. The
    [required directory-policy integration](tests/packages/wine-lease-supervision-plan.md#required-host-replay-directory-permissions-2026-11-16)
    now binds that restriction, its exact directory list and full control graph
    into every format-8 host receipt. A fresh signed x86 run and all sixty-one
    retention refusals pass, including both retained directory-policy omissions.
    A separate
    [metadata-read qualifier](tests/packages/wine-metadata-closed-replay.md)
    now reproduces all four roles with exact file/ancestor metadata permissions
    and rechecked metadata-only aliases to pinned images. Its combined policy
    passes sixty runtime denials and sixteen allowed controls, including
    direct/symlink/Data-volume `stat` refusals. Twenty-six policy and three
    admission refusals also pass. Its
    [required metadata-policy integration](tests/packages/wine-lease-supervision-plan.md#required-host-replay-metadata-permissions-2026-11-16)
    now requires the exact metadata list, bounded image-alias graph and full
    control records in every format-8 host receipt. A fresh signed x86 run and
    all sixty-one retention refusals pass, including both metadata-alias input
    omissions. The standalone qualifier keeps its original format-7 contract.
    An additive [existence/xattr query qualifier](tests/packages/wine-query-closed-replay.md)
    now passes all four roles with 144 denial controls, 24 allowed controls and
    sixteen counterfactual/isolation/output controls. It demonstrates and closes
    unlisted `access(F_OK)` and named `getxattr` reads during that replay, with
    88 policy and three admission refusals. Explicit existence exceptions cover
    fixed execution records and a bounded linker temporary-name family.
    [Required query-policy integration](tests/packages/wine-lease-supervision-plan.md#required-host-replay-existence-and-xattr-queries-2026-11-17)
    now binds the query declarations, partial policies, temporary fixtures and
    all 27 query control records into every format-9 host receipt. A fresh signed
    x86 run and all sixty-three retention refusals pass, including both query
    input omissions. The standalone qualifier keeps its format-8 contract.
    A separate [native xattr-content inventory](tests/packages/wine-xattr-content.md)
    now captures and rechecks 110 canonical metadata targets for each of the
    four original host roles, including compression attributes hidden by the
    default API. All 35 native/declaration/publication refusals and three
    production/source guards pass.
    [Required native-content integration](tests/packages/wine-lease-supervision-plan.md#required-host-native-xattr-content-2026-11-17)
    now binds those canonical targets and live attribute values in format-10
    host receipts. A fresh signed x86 run and all sixty-five retention refusals
    pass, including both native-content input omissions. Three live mutations
    use a freshly built private fixture and restore admission without changing
    ordinary file bytes. An additive
    [symlink-node attribute inventory](tests/packages/wine-link-xattr-content.md)
    now captures and rechecks 21 canonical-parent alias nodes for each original
    host role, including each link's literal body and own native attributes.
    Binary/empty, dangling/cyclic/FIFO-link and restored baselines, 38 exact
    refusals and four production/source guards pass.
    [Required symlink-node integration](tests/packages/wine-lease-supervision-plan.md#required-host-symlink-node-xattr-content-2026-11-17)
    now binds the declared link nodes, literal bodies and native attributes into
    format-11 host receipts. All four roles pass; 96 admission/control refusals
    comprise 92 host admissions and four private live production-helper cases.
    A fresh signed x86 holder-death/collection run, 32 receipt mutations,
    18 startup refusals and all 67 retention refusals pass. An additive
    [directory entry-name inventory](tests/packages/wine-directory-content.md)
    now captures and rechecks 50 canonical declared directories per original
    host role. All 37 refusals, three production/source guards, restored live
    baselines and exact native count/byte limits pass.
    [Required directory-name integration](tests/packages/wine-lease-supervision-plan.md#required-host-directory-entry-names-2026-11-17)
    now binds immediate names on 54 canonical directories per role into format-12
    host receipts. All 107 admission/control cases, 32 receipt mutations,
    18 startup refusals, a fresh signed x86 run and 69 retention refusals pass.
    Observed ancestor names must remain stable; later output uses a preexisting
    sibling namespace. Final evidence sealing is blocked: the resumed checkpoint
    lacks required host executables and its pinned compiler executable. The
    original inventory remains required; retained success logs alone do not
    requalify the incomplete bundle. Complete
    xattr/sandbox coverage remains open, along with
    other query/search/metadata operations and OS-loader reads. Complete
    Mach-O linker/library closure, OS shared-cache bytes
    and complete hermetic toolchain admission remain separate gates. Default
    activation, ARM owned Wine, fresh owned graphical acceptance and broader
    lifetime/mapping controls remain open.
  - [x] [An AArch64 iOS publisher profile](tools/packages/SDK.md#apple-ios-arm64-publisher-profile)
    validates thin Mach-O headers/maps, XML/binary bundle identity, static native
    launchers and explicit licensed runtime closures before pinning a catalog.
    [Publisher checks](tests/packages/apple-profile-check.md) cover host refusals
    and signed guest maintenance; broader catalog qualification remains open.
  - [x] [An AArch64 Apple package launch/container boundary](tests/packages/apple-runtime-check.md)
    executes ARM64 iOS Mach-O instructions through a signed static runtime in
    the real sandbox. Private Documents/keychain overrides, user separation,
    upgrade, rollback, tamper refusal and cached reinstall are checked. The
    Mach-O also exercises Foundation container paths/file writes and Security
    generic-password persistence, CRUD errors and access-group refusal. Wider
    Apple framework/application and graphical coverage remain open.
- [ ] Establish a supported application SDK/protocol, stable public interfaces,
  package format, signing/publishing process and developer documentation.
  - [x] [Native SDK contract execution](tests/packages/sdk-contract-check.md)
    passes in both AArch64 and x86_64 guests: interface discovery, deployment
    encoding, repository URL admission and policy authoring retain twelve exact
    markers and six matching native executables per target. Complete archived
    evidence, unchanged selected inputs and child cleanup pass independent
    checks. Publisher enrollment, policy apply and broader SDK acceptance
    remain separate gates.
  - [x] [Read-only package-tool interface discovery](tools/packages/CAPABILITIES.md)
    reports exact supported package, SDK, native window and deployment versions
    without configuration or state access. A strict owned decoder, repeated
    zero-retention checks, sanitizers, real normal/production CLI refusals and
    both target CLI builds qualify this contract. Runtime availability,
    publisher enrollment and broader SDK acceptance remain separate gates.
  - [x] [Exact deployment document encoding](tools/packages/DEPLOYMENT.md)
    preserves both public schemas, borrowed inputs and owned output, with
    explicit production format/UTF-8/size refusals. Normal/production CLI
    consumers, repeated zero-retention cycles, sanitizers and both target
    consumer builds pass. Semantic authority stays in the service; target guest
    execution and broader SDK acceptance remain separate gates.
  - [x] [Shared repository URL admission](tests/packages/repository-url-check.md)
    preserves literal identities while applying the same bounded HTTPS/file
    syntax to SDK proposals and service configuration. Normal/production CLI
    round trips and refusals, exact length boundaries, 1,000 repeated matrices,
    zero retained tracked allocations and host sanitizers pass. Both target
    CLIs compile; resolution, TLS and publisher authority remain separate gates.
  - [x] [Early observation operand admission](tests/packages/observation-arity-check.md)
    rejects unexpected arguments before configuration/state reads and requires
    one ID for `info`. Actual normal/production CLIs preserve complete fixture
    trees across missing, corrupt and valid roots; combined target builds pass.
    These read-only checks grant no mutation or publisher authority.
  - [x] [Complete policy document authoring](tests/packages/policy-writer-check.md)
    writes the existing format-1 input schema with borrowed fields, owned output
    and production UTF-8/size limits. Arbitrary list order reaches canonical
    service review; semantic refusals preserve configuration, state and proposal
    bytes. Normal/production CLI consumers, measured ownership, sanitizers and
    both target builds pass; policy apply and target execution remain separate.
- [ ] Support offline repositories/caches and organization-managed deployment;
  keep firmware, proprietary payload licensing and runtime updates explicit.
  - [x] [Installed payload disclosure](tests/packages/software-payload-check.md)
    separates installed licenses, proprietary/firmware declarations and runtime
    IDs from update previews, including policy/trust failures and legacy replies.
    Full and compact inspectors retain complete version-labelled facts;
    reviewed targets retain their scope. Production catalog and graphical/runtime
    acceptance remain open.
  - [x] [Owned image repository captures](tests/packages/image-capture-check.md)
    bind preparation, preflight, application declarations and publication to
    captured directories. Checked retirement preserves replaced recovery trees,
    closes metadata/descriptors and reports refusal; export flush errors retain
    saved bundles, and fresh captures permit explicit retry.
  - [x] [Captured mirror/release staging](tests/packages/export-retirement-check.md)
    preserves replaced roots/parents during failed-export cleanup, inventories
    owned trees without alias traversal and publishes through the captured
    parent. Checkpoint substitutions, retained publisher reservations, cached
    retry and saved output after flush failure have explicit regression checks.
  - [x] [Owned offline mirror preparation](tests/packages/mirror-ownership-check.md)
    retires catalog/snapshot/plan/path/hash scratch and preserves independent
    reviews, exact ordinary/deployment fingerprints and signed offline retries.
    Tracked components and both target suites qualify the cleanup; complete
    service allocation freedom and broader release acceptance remain open.
  - [x] [Release-image package preflight](tests/packages/image-input-check.md)
    validates selected trust/policy and signed bundles without changing the
    image or requiring target compilers. Reproducible reports include provenance,
    architecture/licensing counts, deduplicated bytes and publish/preserve decisions.

Acceptance: a clean installed system can acquire and maintain the advertised
application catalog without host-side image rebuilds or manual runtime surgery.

### 15. Linux and POSIX compatibility

- [x] Build an ABI coverage matrix for both architectures, including syscalls,
  ioctls, signals, threading, filesystem behavior, proc/sysfs and runtime expectations.
  See [the behavior matrix](docs/linux-posix-compatibility.md) and the generated
  [native syscall inventory](docs/linux-syscall-coverage.md); dispatch coverage
  is separate from semantic qualification.
- [ ] Complete missing semantics required by mainstream musl and glibc software;
  use real error behavior and conformance tests rather than placeholder success.
- [ ] Support ordinary Linux desktop and CLI application installation, including
  service integration, sandbox/portal requirements and required packaging runtimes.
- [ ] Qualify native/translated x86-64 and 32-bit application paths on AArch64,
  including atomics, SIMD, TLS, JITs, debugging and memory/page-size assumptions.
- [x] Run application-driven regression suites for browsers, office/media tools,
  language runtimes, databases, servers and games; publish unsupported dependencies.
  See the [generated application results and dependency limits](docs/linux-application-coverage.md).
  Browser failures and unsupported runtime paths remain visible; running the
  regression catalog does not close the installation/sandbox acceptance gate.

- [x] Integrate a bounded Linux foreground-service unit subset with the native
  Services chooser and qualify HTTP start/restart/configuration restore/removal
  plus authorization and unsupported-directive refusals on both architectures.
  See [the unit contract and receipts](docs/linux-posix-qualification.md#linux-service-unit-integration).

- [x] Replace placeholder BPF/openat2 success with explicit errors and enforce
  faccessat2 empty-path permissions, with regression checks on both architectures.
- [x] Implement bounded futex REQUEUE/CMP_REQUEUE transfers, shared word keys,
  wake counts, bitsets and exact argument/timeout errors; qualify both native
  architectures plus real Go/OpenJDK threading workloads. See the
  [futex qualification receipts](docs/linux-posix-qualification.md#futex-requeue-and-shared-word-offsets).
- [x] Establish V build/guest/application qualification tools and publish native
  and translated x86-64 TLS/atomic/SIMD/JIT/page-size results plus SQLite/HTTP
  workload receipts and unsupported dependencies. See the
  [qualification report](docs/linux-posix-qualification.md).
- [x] Enforce openat2 NO_SYMLINKS, NO_MAGICLINKS and NO_XDEV, including bind
  mount identities, creation and procfs descriptor jumps; qualify O_PATH link
  handles, trailing-slash errors and exclusive creation on both architectures.
- [x] Qualify AArch64 Go compilation/execution and OpenJDK compilation,
  threaded file/network workloads and JAR execution with recorded runtime
  hashes and the required privileged Java launch policy. Installation, updates
  and desktop integration remain unqualified.
- [x] Retain the original open description through complete readv/writev calls;
  qualify blocked pipe close/dup2 races, untouched replacement data and final
  reference release as root/UID 1000 on both native architectures, with flat
  storage measurements. See [the vector lifetime receipts](docs/linux-posix-qualification.md#vectored-io-descriptor-lifetime).
- [x] Import readv/writev headers once, retaining the original addresses/lengths
  through concurrent header mutation/protection; qualify stack/heap vector
  storage, error cleanup and flat retention on both native architectures.
  See [the immutable iovec receipts](docs/linux-posix-qualification.md#immutable-iovec-imports).
- [x] Validate native readv/writev signed lengths and all canonical ranges
  before I/O, including invalid zero tails; enforce page-size transfer-count
  clamping and qualify EOF boundaries, unchanged file/pipe/socket data and
  flat error-path retention on both architectures. See [the range/count receipts](docs/linux-posix-qualification.md#native-vector-ranges-and-transfer-counts).
- [x] Preserve native 64-bit positioned-vector offsets, ignore pos_h, reject
  negative v1 offsets and reserve the current-position -1 sentinel for v2;
  qualify sparse data above 4 GiB/across 8 GiB, negative error precedence,
  file/pipe cursor behavior and flat retention on both architectures.
  See [the positioned-offset receipts](docs/linux-posix-qualification.md#native-positioned-vector-offsets).
- [x] Import native positioned vectors once and retain one open description;
  validate descriptor/access/pipe/socket errors before headers and complete
  original ranges and signed positions before I/O. Qualify readonly headers,
  unchanged data/cursors/queues, copied prefixes and flat retention on both
  architectures, with independent lifetime review. See [the positioned-import receipts](docs/linux-posix-qualification.md#native-positioned-vector-imports-and-errors).
- [x] Validate native preadv2/pwritev2 access, imported vectors and explicit
  positions before unknown flag errors; preserve valid empty transfers and
  low-32-bit flag decoding without changing data, cursors or pipe/socket queues.
  Qualify both credential groups and flat storage on both architectures. See
  [the vector-flag receipts](docs/linux-posix-qualification.md#native-vector-flags-and-error-precedence).
- [x] Decode lower-32-bit descriptors in all six native vector syscalls while
  preserving full-width counts and the existing single descriptor owner.
  Qualify real data/cursors/pipe queues, import/seek/access errors and negative
  positions as root/UID1000, with flat retention on both architectures. See
  [the descriptor-width receipts](docs/linux-posix-qualification.md#native-vector-descriptor-words).
- [x] Scatter one available pipe/socket receive across native readv and v2
  current-position vectors; qualify UNIX record boundaries, truncation, next
  messages and 1 MiB payloads as root/UID1000 on both architectures, with flat
  retention and published destination-fault limits. See
  [the stream-vector receipts](docs/linux-posix-qualification.md#native-stream-vector-receives).
- [x] Retire selected native UNIX datagram/seqpacket records on vector copy
  faults and return EFAULT even after copied prefixes; qualify empty queues,
  empty/short records, import refusals and flat storage on both architectures.
  See [the record-fault receipts](docs/linux-posix-qualification.md#native-unix-record-vector-copy-faults).
- [x] Refuse lseek on O_PATH handles and aliases before policy/type/argument
  errors; qualify metadata, private permissions and ordinary sparse seeks as
  root/UID1000 on both architectures, with flat descriptor cleanup storage.
  See [the pathname-seek receipts](docs/linux-posix-qualification.md#native-o_path-seek-access).
- [x] Decode native scalar read/write/pread64/pwrite64/lseek/close descriptor
  and seek-selector words while retaining full-width counts and signed offsets;
  qualify real bytes/cursors/queues, closure, sparse data and flat storage on
  both architectures. See [the scalar-word receipts](docs/linux-posix-qualification.md#native-scalar-syscall-argument-words).
- [x] Return native lseek invalid-selector errors after descriptor validation
  and before pipe/socket/device type errors; qualify unchanged aliases,
  metadata, bytes/cursors/queues/readiness and flat storage on both architectures.
  See [the selector-error receipts](docs/linux-posix-qualification.md#native-seek-selector-error-precedence).
- [x] Support generic native SEEK_DATA/SEEK_HOLE reporting and real ENXIO
  boundaries; qualify signed64 sparse positions, shared aliases, retained
  bytes/metadata/blocks, bounded backup-style copies and flat storage on both
  architectures. See [the DATA/HOLE receipts](docs/linux-posix-qualification.md#generic-native-data-and-hole-seeks).
- [x] Validate native ftruncate descriptor eligibility before policy/growth;
  enforce O_PATH EBADF and nonregular/readonly/mode3 EINVAL, qualifying real
  shrink/grow bytes, metadata, aliases, queued data and flat storage on both
  architectures. See [the ftruncate receipts](docs/linux-posix-qualification.md#native-ftruncate-descriptor-eligibility).
- [x] Decode native ftruncate descriptors from the lower 32 register bits;
  preserve signed64 lengths and existing ownership, qualifying real resizing,
  access/type/negative errors, bytes, aliases, queued data and flat storage on
  both architectures. See [the descriptor-word receipts](docs/linux-posix-qualification.md#native-ftruncate-descriptor-words).
- [x] Reject native truncate nonregular pathname targets before policy/growth,
  preserving directory EISDIR and other-type EINVAL independently of prior
  errors; qualify symlink targets, real resizing, aliases, metadata, queued
  bytes and flat storage on both architectures. See [the pathname receipts](docs/linux-posix-qualification.md#native-pathname-truncate-type-errors).
- [x] Decode native readlink/readlinkat sizes as signed32 and reject nonpositive
  sizes before lookup/copying; qualify exact target prefixes, musl zero-size
  scratch behavior, real errors, retained descriptor state and flat storage on
  both architectures. See [the readlink receipts](docs/linux-posix-qualification.md#native-readlink-size-words).
- [x] Read symlink targets through empty-path readlinkat handles, including
  unlinked and private O_PATH descriptions; retain descriptor ownership through
  real lookup/copy errors and qualify aliases, metadata, queues and flat storage
  on both architectures. See [the empty-path receipts](docs/linux-posix-qualification.md#native-empty-path-readlink).
- [x] Return relative procfs self/thread-self targets for each reading process
  and thread; qualify inherited handles, alternate mounts, chroot resolution
  and flat native storage on both architectures. See [the procfs link receipts](docs/linux-posix-qualification.md#relative-procfs-self-and-thread-self-links).
- [x] Report selected task Pid/NSpid with process Tgid; qualify main/pthread
  readers, inherited root and own PID views, namespace columns and flat storage
  on both native architectures. See [the task-status receipts](docs/linux-posix-qualification.md#selected-task-status-identities).
- [x] Report selected task stat identity and scheduling fields; qualify FIFO/RR
  workers, named/numeric paths, root/own PID views and flat native storage on
  both architectures. See [the task-stat receipts](docs/linux-posix-qualification.md#selected-task-stat-identity-and-scheduling).
- [x] Report selected task stat CPU/minor-fault accounting using real counters
  and live snapshots; qualify positive demand faults, CPU work, process totals
  and flat native storage. See [the accounting receipts](docs/linux-posix-qualification.md#selected-task-stat-cpu-and-fault-accounting).
- [x] Report the selected task's procfs state even while a sibling runs; qualify
  real pipe-backed sleeping readers, stopped/zombie controls and flat native
  storage on both architectures. See [the state receipts](docs/linux-posix-qualification.md#selected-procfs-task-states).
- [x] Report selected task names, including empty names and status escapes;
  implement bounded prctl name copies and qualify fork/exec inheritance,
  exact native bytes/errors and flat storage. See [the name receipts](docs/linux-posix-qualification.md#selected-procfs-task-names).
- [x] Serialize native exec name/path replacement with procfs readers;
  qualify concurrent old/new records, real child execs and flat observer
  retention on both architectures. See [the exec receipts](docs/linux-posix-qualification.md#procfs-metadata-publication-during-exec).
- [x] Validate native statx requests and argument words before lookup/output;
  qualify real metadata, NULL descriptors, exact errors and flat retention
  against Linux on both architectures. See [the statx receipts](docs/linux-posix-qualification.md#native-statx-requests-and-error-precedence).
- [x] Correct native fstat/newfstatat descriptor words, flag errors and NULL queries;
  qualify metadata, libc/legacy controls and flat retention against Linux
  on both architectures. See [the stat receipts](docs/linux-posix-qualification.md#native-stat-descriptor-words-and-flag-errors).
- [x] Validate native dup/dup3 argument words and reject unknown flags;
  preserve x86 dup2 self calls and qualify alias/target state, real errors
  and flat retention against Linux. See [the duplicate receipts](docs/linux-posix-qualification.md#native-descriptor-duplication-errors-and-words).
- [x] Finalize duplicate descriptor flags before publication; qualify concurrent
  flag observers, fork snapshots and close/reuse with isolated scheduling controls
  on both architectures. See [the publication receipts](docs/linux-posix-qualification.md#descriptor-flags-before-publication).
- [x] Decode native fcntl words and scalar arguments without narrowing pointers;
  preserve EINVAL for invalid duplicate minima, EBADF for invalid sources and
  EMFILE for valid exhausted requests. See [the fcntl receipts](docs/linux-posix-qualification.md#native-fcntl-words-and-duplicate-minima).
- [x] Refuse non-pathname fcntl commands on O_PATH handles before pointer copies
  or state changes; qualify allowed operations, aliases, exact errors and flat
  retention on both architectures. See [the command receipts](docs/linux-posix-qualification.md#o_path-fcntl-command-refusals).
- [x] Implement F_DUPFD_QUERY using real open-description identity and exact
  invalid-descriptor errors; qualify aliases, reopened files, native argument
  words and flat retention on both architectures. See [the identity receipts](docs/linux-posix-qualification.md#fcntl-duplicate-description-queries).
- [x] Implement F_CREATED_QUERY with the actual per-open creation result shared
  by aliases and fork; qualify reopens, symlinks, unlink/recreation, ignored
  arguments and flat retention on both architectures. See [the creation receipts](docs/linux-posix-qualification.md#fcntl-file-creation-queries).
- [x] Preserve open-time O_SYNC/O_DSYNC across F_SETFL changes; qualify shared
  append/nonblocking state, native words, exact refusals, descriptor replacement
  and flat retention on both architectures. See [the status receipts](docs/linux-posix-qualification.md#fcntl-synchronization-status-preservation).

- [x] Implement real native open-description record locks, including POSIX
  conflicts, own-lock queries, range conversion and final-alias/fork lifetime;
  qualify blocking unlock/downgrade/EINTR and flat storage on both architectures.
  See [the lock receipts](docs/linux-posix-qualification.md#native-open-description-record-locks).

- [x] Accept native record-lock ranges through INT64_MAX and preserve Linux
  normalized endpoint/query/error behavior; qualify all six POSIX/OFD commands,
  boundary splits/merges, aliases, unchanged file state and flat storage.
  See [the range receipts](docs/linux-posix-qualification.md#native-signed-record-lock-ranges).

- [x] Enforce native advisory-lock access and exact flock operations, including
  mode3/O_PATH errors and low32 descriptor/operation words; qualify all six
  record commands, aliases, retained locks/file state and flat storage.
  See [the access receipts](docs/linux-posix-qualification.md#native-advisory-lock-access-and-words).

- [x] Preserve same-kind flock ownership without release/reacquisition; qualify
  queued contenders, regular/directory aliases, real conversions/final close,
  ordinary/private scheduling-window kernels and flat storage on both architectures.
  See [the repetition receipts](docs/linux-posix-qualification.md#same-kind-flock-ownership).

- [x] Qualify native F_SETSIG/F_GETSIG configuration against Linux, including
  signal boundaries, upper words, aliases, ignored arguments, descriptor
  limits/replacement, retained file/queue state and flat storage.
  See [the signal-control receipts](docs/linux-posix-qualification.md#native-fcntl-signal-configuration).

- [x] Correct native F_SETOWN/F_GETOWN command mapping and reject invalid owner
  targets with Linux errors before state changes; qualify raw/musl aliases,
  getters, descriptor limits/replacement and flat storage on both architectures.
  See [the owner-control receipts](docs/linux-posix-qualification.md#native-fcntl-owner-commands-and-target-errors).

- [x] Map native fcntl owner getters to attached task kinds and caller PID
  namespaces; qualify reaped/joined targets, surviving groups, aliases and flat
  storage on both architectures. See
  [the getter receipts](docs/linux-posix-qualification.md#native-fcntl-owner-task-kinds-and-namespaces).

- [x] Invalidate selected cached procfs task paths after thread removal/reaping;
  qualify live siblings, zombie leaders, aliases, one-level PID views and flat
  repeated lookup storage on both architectures. See
  [the task-path receipts](docs/linux-posix-qualification.md#cached-procfs-task-path-invalidation).

- [x] Invalidate cached numeric procfs process roots after reap while keeping
  live/zombie and static/dot paths reachable; qualify aliases, one-level PID
  views, exact errors and flat repeated lookup storage on both architectures.
  See [the process-root receipts](docs/linux-posix-qualification.md#cached-procfs-process-root-invalidation).

- [x] Decode native faccessat2 flag words and assign anonymous pipe creator
  ownership before publication; qualify real permission/errors, aliases and
  retained state as root/UID1000 with flat storage on both architectures.
  See [the access receipts](docs/linux-posix-qualification.md#native-faccessat2-flag-words-and-pipe-owners).

- [x] Decode native pipe2 flag words, reject unknown bits before pointers and
  refuse unimplemented packet/notification modes; qualify ordinary pipe aliases,
  transfers, errors and flat storage as root/UID1000 on both architectures.
  See [the pipe receipts](docs/linux-posix-qualification.md#native-pipe2-flag-words-and-errors).

- [x] Construct native pipe endpoints privately and publish both descriptor slots
  together; qualify EMFILE cleanup, lowest-slot selection, transfers and retained
  state under descriptor pressure, with flat storage on both architectures.
  See [the construction receipts](docs/linux-posix-qualification.md#native-pipe-construction-under-descriptor-pressure).

- [x] Return native pipe2 descriptor-limit errors before nil-output faults;
  qualify exact EMFILE/EFAULT precedence, untouched descriptor state, ordinary
  transfers and flat pressure-cohort storage on both architectures.
  See [the error receipts](docs/linux-posix-qualification.md#native-pipe2-null-output-error-precedence).

- [x] Return native EBADF for pipe-only fcntl commands on nonpipe
  descriptions; qualify real pipe/FIFO capacities, aliases, words, descriptor
  limits/reuse, retained data and flat storage on both architectures.
  See [the type-error receipts](docs/linux-posix-qualification.md#native-pipe-only-fcntl-type-errors).

- [x] Normalize native pipe capacities to the architecture page size, reject
  overflowing unsigned requests with EINVAL, and apply the growth ceiling
  using effective CAP_SYS_RESOURCE; qualify aliases, retained bytes, errors
  and flat resize storage on both architectures and same-ELF Linux.
  See [the rounding and capability receipts](docs/linux-posix-qualification.md#native-pipe-capacity-rounding-and-capability-ceilings).

- [x] Decode signed32 native legacy scheduler PID/policy words and match
  parameter error precedence; qualify guarded buffers, retained policy/priority,
  real transitions and flat storage on both architectures and same-ELF Linux.
  Publish musl wrapper refusals and the AArch64 multi-CPU QoS blocker.
  See [the scheduler receipts](docs/linux-posix-qualification.md#native-scheduler-scalar-words-and-error-precedence).

- [x] Report native SCHED_EXT priority bounds as Linux metadata while retaining
  real errors for invalid policies; qualify raw/libc words, unchanged policy
  and priority, and flat query storage on both architectures and same-ELF Linux.
  Keep SCHED_EXT/BPF class installation and runtime support explicitly separate.
  See [the priority metadata receipts](docs/linux-posix-qualification.md#native-sched_ext-priority-metadata).

- [x] Decode native RR interval PID words and resolve targets before output
  faults; qualify guarded raw/musl calls, real RR intervals, retained state
  and flat query storage on both architectures and identical-ELF Linux.
  Keep scheduler-dependent durations and remaining policy/foreign gaps explicit.
  See [the interval receipts](docs/linux-posix-qualification.md#native-rr-interval-pid-words-and-output-errors).

- [x] Match native scheduling-attribute query PID words, input errors and exact
  short-buffer prefixes; validate full advertised user ranges before copying.
  Qualify RR/BATCH state, native page bounds, guarded outputs and flat storage
  on both architectures and identical-ELF Linux; publish reference setup limits.
  See [the attribute-query receipts](docs/linux-posix-qualification.md#native-scheduling-attribute-query-prefixes-and-errors).

- [x] Match native scheduling-attribute input layouts, PID words and real errors,
  including size-zero compatibility, exact short imports, zero extensions and
  best-effort E2BIG size writebacks. Qualify root/UID1000 state, guarded inputs
  and flat storage on both architectures and identical-ELF Linux; retain setup
  and oracle failures separately. See [the import receipts](docs/linux-posix-qualification.md#native-scheduling-attribute-import-contract).

- [x] Match native affinity PID/length words, short CPU masks and stable-peer
  owner/CAP_SYS_NICE permissions with real errors and retained state. Qualify
  guarded raw/musl calls, worker/peer targets and flat storage on both architectures
  and identical-ELF Linux; measure bitmap widths and retain placement/security/race/foreign gaps.
  See [the affinity receipts](docs/linux-posix-qualification.md#native-affinity-masks-argument-words-and-stable-peer-permissions).

- [x] Normalize native sched_attr nice, enforce target RLIMIT_NICE and effective
  CAP_SYS_NICE admission, preserve nonfair nice and default nice limits to zero.
  Qualify 29,310 single-thread process-leader checks per architecture with Linux
  references, real state/restoration, flat storage and independent lifetime review.
  See [the bounded nice contract](docs/linux-posix-qualification.md#native-scheduling-attribute-nice-normalization-and-admission).

- [x] Enforce native target RLIMIT_RTPRIO admission, retain/lower existing RT
  priority and require privilege for a zero-limit RT policy switch. Qualify
  31,118 process-leader controls per architecture against identical-ELF Linux,
  with real errors/state/restoration, flat storage and independent lifetime review.
  See [the realtime admission contract](docs/linux-posix-qualification.md#native-realtime-scheduling-admission).

- [x] Enforce target current-nice/RLIMIT_NICE admission before leaving IDLE,
  including ordinary, batch and realtime destinations with real owner/capability
  permissions. Qualify 25,008 leader controls per architecture against identical-ELF
  Linux, guarded inputs, actual state/restoration and flat storage; retain setup gaps.
  See [the idle scheduling contract](docs/linux-posix-qualification.md#native-idle-scheduling-exit-permissions).

- [x] Return zero scheduling-attribute nice for FIFO/RR while retaining actual
  task nice and ordinary/IDLE query values. Qualify 24,016 leader controls per
  architecture against identical-ELF Linux, guarded prefixes, peer queries,
  exact errors/state and flat repeated-query storage, with independent review.
  See [the realtime query contract](docs/linux-posix-qualification.md#native-realtime-scheduling-attribute-queries).

- [x] Decode native process-priority selector/target/nice words as signed32
  and return ESRCH for missing/negative process targets. Qualify 13,214 leader
  controls per architecture against identical-ELF Linux, real raw/musl state,
  exact errors and flat repeated-call storage, with independent lifetime review.
  See [the priority-word contract](docs/linux-posix-qualification.md#native-priority-argument-words-and-missing-target-errors).

- [x] Implement native PRIO_PGRP/PRIO_USER getpriority across live threads,
  selecting by process group or real UID with zero selectors, signed32 words,
  actual musl errno and empty-selection ESRCH. Qualify 6,199 checks against
  identical Linux ELFs and seven maintained suites on both architectures.
  See [the priority-query receipts and limits](docs/linux-posix-qualification.md#native-process-group-and-real-user-priority-queries).

- [x] Implement native PRIO_PGRP/PRIO_USER setpriority across live threads,
  selecting by process group or real UID and preserving permitted partial
  updates. Qualify signed32 words, clamping, actual musl permission/limit
  errors and empty selections on both architectures and same-ELF Linux.
  See [the priority-update receipts and limits](docs/linux-posix-qualification.md#native-process-group-and-real-user-priority-updates).

- [x] Retain native leader nice after thread retirement until process reaping,
  including process/group/real-user queries and updates. Qualify three exit
  paths, signed32 words, clamping, actual musl permission errors and post-reap
  ESRCH with 1,728 checks and eight maintained suites per architecture.
  See [the zombie-priority receipts and limits](docs/linux-posix-qualification.md#native-zombie-priority-retention).

- [x] Enforce PRIO_PROCESS setpriority using effective CAP_SYS_NICE and the
  target's RLIMIT_NICE; qualify UID0/no-capability restrictions, non-root
  capability grants, owner/error ordering, genuine musl calls, retained state,
  upper argument words and flat repeated-path storage against Linux on
  both native architectures. See the
  [capability/limit receipts](docs/linux-posix-qualification.md#native-priority-capability-and-target-limit-admission).

- [x] Reject incompatible getrandom RANDOM/INSECURE flags with EINVAL before
  zero-count handling or user copies; qualify raw/musl calls, guarded buffers,
  exact errors and valid controls against identical-ELF Linux on both native
  architectures, with flat repeated-path storage. See the
  [random-flag receipts](docs/linux-posix-qualification.md#native-getrandom-flag-validation).

- [x] Return positive getrandom short counts after partial output faults;
  qualify guarded PROT_NONE/read-only/unmapped suffixes, raw/musl calls, root
  and UID1000, native page/chunk boundaries and exact repeated native copying
  on both architectures against identical-ELF Linux references. See the
  [partial-copy receipts](docs/linux-posix-qualification.md#native-getrandom-partial-copy-faults).

- [x] Cap getrandom requests and reject complete out-of-userspace ranges
  before output, including invalid zero-count addresses; qualify guarded
  low/high arenas, raw/musl calls, real errors/partial data and flat storage
  on both native architectures against identical-ELF Linux. See the
  [request-range receipts](docs/linux-posix-qualification.md#native-getrandom-request-ranges).

- [x] Return completed page prefixes when signals interrupt large seeded
  getrandom transfers, give cooperative timers a scheduling point, and honor
  blocked signals, SA_RESTART and complete small requests. Qualify both native
  architectures against identical-ELF Linux references; retain the initial
  AArch64 failure and flat repeated-call storage. See the
  [signal-interruption receipts](docs/linux-posix-qualification.md#native-getrandom-signal-interruption).

- [x] Normalize signed 32-bit process/group arguments and return Linux negative
  getpgid/getsid/setpgid errors with correct precedence; qualify both native
  architectures against identical-ELF Linux, including real group changes,
  retained sessions, zombie/reaped queries and flat repeated-call storage. See
  [the group/session receipts](docs/linux-posix-qualification.md#native-process-group-and-session-argument-words).

- [x] Resolve live worker TIDs in native getpgid/getsid and reject nonleader
  setpgid targets with EINVAL; qualify independently retired TID errors, actual
  child group changes and worker callers as root/UID1000 in initial and one-level
  PID namespaces on both architectures, with flat storage and lifetime review.
  See [the task-lookup receipts](docs/linux-posix-qualification.md#native-worker-process-group-and-session-lookup).

- [x] Check native setpgid child-session eligibility before executed-child
  refusal; qualify real exec, child/grandchild error ordering, group mutations
  and retained identities as root/UID1000 in initial and one-level PID namespaces
  on both architectures, with identical-ELF Linux references and flat storage.
  See [the session/exec receipts](docs/linux-posix-qualification.md#native-process-group-session-and-exec-error-precedence).

- [x] Admit completed zombie setpgid targets and zombie-only destination groups
  until reap, preserving incomplete-teardown exclusion and exact errors. Qualify
  real mutations, wait-group selection, live joins and reaped identities as
  root/UID1000 in initial/one-level PID namespaces on both architectures, with
  flat storage and lifetime review. See [the zombie-group receipts](docs/linux-posix-qualification.md#native-completed-zombie-process-groups).

- [x] Import native wait4/waitid scalar arguments from low32 register words;
  preserve option-error priority and reject wait4 INT_MIN with ESRCH. Qualify
  live/zombie selection, WNOWAIT, ignored outputs and reaped errors as root/UID1000
  in initial/one-level PID namespaces on both architectures, with flat storage.
  See [the wait ABI receipts](docs/linux-posix-qualification.md#native-wait-selectors-and-scalar-argument-words).

- [x] Match native waitid empty/error siginfo writes, preserving padding/tail
  and giving output EFAULT priority over selector errors. Qualify NULL/unused
  pointers, mapped and split-field guard output, WNOWAIT/reaped controls as
  root/UID1000 in initial/one-level PID namespaces on both architectures.
  See [the empty/error output receipts](docs/linux-posix-qualification.md#native-waitid-empty-and-error-siginfo-output).

- [x] Report the child real UID in native waitid stop, continuation, exit and
  signal-death results. Qualify distinct real/effective/saved identities, high
  unsigned UIDs, selectors, raw/musl calls, WNOWAIT/consuming controls and flat
  storage for root/ordinary callers in initial/one-level PID namespaces.
  See [the child real-UID receipts](docs/linux-posix-qualification.md#native-waitid-child-real-uid).

- [x] Match native waitid child-event siginfo field writes and preserve padding
  and unused payload. Qualify aligned/unaligned and guard-page results, ordered
  field faults, NULL/valid outputs, four child states and credential profiles,
  raw/musl calls and flat storage in initial/one-level PID namespaces.
  See [the child-event output receipts](docs/linux-posix-qualification.md#native-waitid-child-event-siginfo-writes).

- [x] Copy native waitid rusage before siginfo, preserving Linux output and
  EFAULT ordering. Qualify untouched siginfo after rusage faults, preceding
  rusage after siginfo faults, overlapping layouts, four child states, raw/musl
  calls and flat storage as root/ordinary callers in both PID namespace views.
  See [the rusage/siginfo order receipts](docs/linux-posix-qualification.md#native-waitid-rusage-and-siginfo-copyout-order).

- [x] Consume native wait4/waitid child events after copyout faults, retaining
  waitid WNOWAIT events. Qualify four states, bad status/siginfo/rusage pointers,
  raw/musl calls, selectors and flat fork/fault/reap/close storage as root and
  ordinary callers in both PID namespace views, with independent lifetime review.
  See [the consuming-fault receipts](docs/linux-posix-qualification.md#native-wait-copyout-fault-event-consumption).

- [x] Preserve native wait4 status bytes on stable split-page EFAULT, with valid
  cross-page stores, unaligned outputs, NULL/valid rusage and unused bad pointers.
  Qualify four child states, raw/musl calls, selectors and flat fork/store/reap
  storage as root/ordinary callers in both PID namespace views.
  See [the scalar-status receipts](docs/linux-posix-qualification.md#native-wait4-scalar-status-copyout).

- [x] Match native get_robust_list low32 PID imports and length-before-head
  scalar stores, including overlaps, NULL and stable split-page faults. Qualify
  self/leader/worker and retired targets, root/UID1000 in two PID namespace views,
  identical-ELF Linux comparisons and flat pipe-blocked-worker query storage.
  See [the robust-list query receipts](docs/linux-posix-qualification.md#native-robust-list-query-pid-words-and-ordered-scalar-output).

- [x] Complete pending non-PI robust unlock wakes and select one ordinary exit
  waiter while preserving PI queue separation and unchanged ownerless words.
  Qualify confirmed queues, real musl recovery and flat fork/requeue/exit cleanup
  as root/UID1000 in both PID namespace views, with identical-ELF Linux controls.
  See [the robust exit receipts](docs/linux-posix-qualification.md#native-robust-futex-pending-unlock-and-selective-exit-wakes).

- [x] Use real IDs and permitted capability subsets for native robust-list
  inspection, requiring effective CAP_SYS_PTRACE for privileged overrides.
  Qualify split credentials, target dumpability, process_vm payload/error
  behavior and flat caller/target cleanup in both credential/PID namespace views.
  See [the inspection receipts](docs/linux-posix-qualification.md#native-robust-list-and-process-memory-inspection-credentials).

- [x] Wake one shared futex waiter after a native thread clears its TID;
  qualify registration replacement/disable/aliasing, exact remaining queues,
  untouched guards, real musl joins and flat owner/worker cleanup as root/UID1000
  in both PID namespace views, with identical-ELF Linux controls.
  See [the TID exit receipts](docs/linux-posix-qualification.md#native-clear-child-tid-selective-exit-wakes).

- [x] Preserve one shared clear-child-tid wake when its zero store faults on
  a readable MAP_SHARED word; retain inaccessible/unmapped and read-only private
  anonymous queues. Qualify real access faults, guarded data, admitted waiters
  and flat three-waiter cleanup in both credential/PID namespace views.
  See [the TID fault receipts](docs/linux-posix-qualification.md#native-clear-child-tid-store-fault-notifications).

- [x] Suppress clear-child-tid stores and wakes for stable last-map-user exits,
  preserving one-waiter notification with a surviving thread or CLONE_VM
  process; qualify replacement/read-only aliases, queue isolation and cleanup
  on both native architectures against the identical ELF on Linux.
  See [the last-user receipts](docs/linux-posix-qualification.md#native-clear-child-tid-last-address-space-user).

- [x] Validate clone3 exit-signal words and reject forbidden thread/parent
  combinations before later admission errors; qualify import faults, protected
  layouts, SIGCHLD fork/reap and flat cleanup on both native architectures
  against identical probe ELFs on Linux.
  See [the clone3 signal receipts](docs/linux-posix-qualification.md#native-clone3-exit-signal-validation).

- [x] Reject clone3 cgroup descriptor words above INT_MAX with Linux EINVAL;
  preserve in-range EBADF, input-fault precedence and ignored-field fork/reap,
  with protected layouts and flat cleanup on both native architectures against
  identical probe ELFs on Linux.
  See [the cgroup descriptor receipts](docs/linux-posix-qualification.md#native-clone3-cgroup-descriptor-range).

- [x] Validate clone3 stack ranges before stack-pointer arithmetic; qualify
  wrapping/kernel intervals, valid-range admission without page access, input
  faults, inherited-stack forks and flat cleanup on both native architectures
  against identical probe ELFs on Linux.
  See [the stack range receipts](docs/linux-posix-qualification.md#native-clone3-stack-range-admission).

- [x] Validate clone3 flag words, rejecting unknown high bits, reserved legacy
  bits and conflicting shared/cleared handlers; stop unrequested child creation
  and qualify import precedence, recognized admission, fork/reap and flat
  cleanup on both native architectures against identical probe ELFs on Linux.
  See [the flag receipts](docs/linux-posix-qualification.md#native-clone3-flag-word-validation).

- [x] Honor clone3 CLONE_CLEAR_SIGHAND on both native architectures; qualify
  caught/default/ignored dispositions, cleared action metadata, ordinary
  inheritance, parent isolation, blocked masks, actual delivery and flat cleanup
  against identical probe ELFs on Linux.
  See [the disposition receipts](docs/linux-posix-qualification.md#native-clone3-cleared-signal-dispositions).

- [x] Import zero-filled clone3 argument extensions up to the native page limit;
  qualify exact nonzero/fault precedence, all older prefix lengths, protected
  layouts, real extended forks and flat cleanup on both native architectures
  against identical probe ELFs on Linux.
  See [the extensible import receipts](docs/linux-posix-qualification.md#native-clone3-extensible-argument-import).

- [x] Validate clone3 selected-TID pointer/count pairs before later admission;
  reject mismatched/oversized pairs, stop unintended children, and qualify
  counts 1–32 reaching permission checks, argument-import precedence, ordinary
  forks and flat cleanup on both native architectures against identical Linux
  probe ELFs. Requested-TID allocation remains separate.
  See [the pair validation receipts](docs/linux-posix-qualification.md#native-clone3-selected-tid-pair-validation).

- [x] Import clone3 selected-TID vectors with bounded four-byte entries and Linux
  fault ordering on both architectures; qualify 1,728 controls, exact Linux
  references, direct refusal/fork behavior and identical-input cleanup cohorts.
  Requested-PID allocation and the broad libc/installation/translation gates
  remain open. See [the qualification](docs/linux-posix-qualification.md#native-clone3-selected-tid-vector-import).

- [x] Reject CLONE_PARENT from global and PID-namespace init in clone/clone3;
  preserve ordinary parent reuse, ABI/import error ordering and real supervised
  child reaping. Qualify 888 controls and identical-input cleanup on both native
  architectures against identical Linux probe ELFs.
  See [the init-parent receipts](docs/linux-posix-qualification.md#native-clone-and-clone3-init-parent-admission).

- [x] Reject CLONE_FS with NEWNS/NEWUSER using Linux EINVAL through clone
  and clone3; preserve earlier import/ABI errors, no-FS permission admission and
  real fork/reap. Qualify 1,872 controls and identical-input cleanup on both
  native architectures against identical Linux probe ELFs.
  See [the FS/namespace receipts](docs/linux-posix-qualification.md#native-clone-fs-and-namespace-conflicts).

- [x] Reject CLONE_THREAD with NEWPID/NEWUSER using Linux EINVAL through
  clone and clone3; preserve earlier import/ABI errors, no-THREAD permission
  admission, real fork/reap and runtime pthread creation. Qualify 1,872 controls
  and identical-input cleanup on both native architectures against identical
  Linux probe ELFs. See [the thread/namespace receipts](docs/linux-posix-qualification.md#native-clone-thread-and-namespace-conflicts).

- [x] Validate contradictory clone3 sharing before cgroup descriptor lookup;
  preserve valid-sharing EBADF admission, earlier ABI/import errors, ignored
  cgroup words, held descriptors and real fork/reap. Qualify 1,872 controls and
  identical-input cleanup on both native architectures against identical Linux
  probe ELFs. See [the sharing/cgroup receipts](docs/linux-posix-qualification.md#native-clone3-sharing-and-cgroup-descriptor-ordering).

- [x] Reject clone3 CLONE_PARENT from global and namespace init before cgroup
  descriptor lookup; preserve ordinary EBADF admission, earlier ABI/import
  errors, held descriptors and real fork/reap. Qualify 1,896 controls and
  identical-input cleanup on both native architectures against identical Linux
  probe ELFs; retain initial namespace-permission expectation failures. See
  [the init-parent/cgroup receipts](docs/linux-posix-qualification.md#native-clone3-init-parent-and-cgroup-descriptor-ordering).

- [x] Check clone3 namespace capability permissions before cgroup descriptor
  lookup, preserving earlier admission errors and NEWUSER separation. Qualify
  effective CAP_SYS_ADMIN off/on for root/UID1000, exact EPERM/EBADF errors,
  ignored cgroup words, held descriptors and real fork/reap in 1,872 controls
  per native architecture against identical Linux probe ELFs, with flat
  identical-input cleanup. See [the namespace/cgroup receipts](docs/linux-posix-qualification.md#native-clone3-namespace-permissions-and-cgroup-descriptor-ordering).

- [x] Reject clone/clone3 threads when birth and future-child PID namespaces
  differ; qualify unshare/setns entry, genuine musl pthread refusals, namespace
  restoration, successful joins, fork/reap and flat identical-input cleanup in
  1,880 controls per architecture against identical Linux ELFs. Nested callers
  remain separate. See [the future-PID receipts](docs/linux-posix-qualification.md#native-clone-thread-admission-with-a-future-pid-namespace).

- [x] Reject legacy clone PIDFD/DETACHED and parent-TID output conflicts;
  reject equal clone3 pidfd/parent_tid slots before later admission. Preserve
  earlier errors, distinct-output namespace EPERM, ignored-pidfd cgroup EBADF
  and real fork/reap. Qualify 1,872 controls and identical-input cleanup on both
  native architectures against identical Linux ELFs. Actual pidfd construction,
  output writes and rollback remain separate. See [the pidfd conflict receipts](docs/linux-posix-qualification.md#native-clone-pidfd-conflicts-and-output-aliasing).

- [x] Reject NEWIPC/SYSVSEM clone conflicts with capability-first EPERM/EINVAL;
  preserve earlier errors, bit-absent cgroup admission, queue visibility and
  caller IPC identity.
  Qualify 1,872 controls per native architecture against identical Linux ELFs,
  supervise/reap the originals' unwanted children and keep identical refusal/fork
  cleanup flat. NEWUSER, full SEM_UNDO/isolation and repeated IPC namespace
  construction remain separate; proc identity retention is qualified below.
  See [the IPC clone receipts](docs/linux-posix-qualification.md#native-clone-ipc-namespace-and-semaphore-undo-conflicts).

- [x] Reclaim retired procfs process subtrees and empty retirement buffers,
  preserving held O_PATH links, cwd/parent and inherited-cwd lifetimes. Qualify
  stable reads, fork/reap, child namespace reads and concurrent exit lookups
  with four 200-cycle cohorts on both architectures: all slab classes and
  big-heap pages stay flat, with zero unexpected errors or writes after free.
  Identical native probe ELFs pass Linux reference checks; original retention
  failures remain visible. The existing timed reader grace and mount pins
  remain bounded assumptions. See [the procfs receipts and limits](docs/linux-posix-qualification.md#procfs-process-subtree-reclamation).

- [x] Replace placeholder System V semaphore wait counts with atomic pending
  vectors and private waiter events; preserve granted results across removal,
  signals and timeout. Qualify native semantics against identical Linux ELFs,
  80 queued waiters, forced exits and four flat storage cohorts on both
  architectures, with generated-C lifetime review and desktop regressions.
  SEM_UNDO, permissions/namespaces and foreign paths remain separate.
  See [the semaphore receipts](docs/linux-posix-qualification.md#native-semaphore-wait-queues).

- [x] Match native semaphore operation-count and SETVAL word widths, vector
  fault/count errors, ignored operation flags and timeout error precedence.
  Qualify 175 controls against identical Linux probe ELFs on both architectures
  and repeat the wait/storage regression on the same candidate kernels.
  The 32-operation ceiling and remaining IPC semantics stay explicit.
  See [the ABI receipts](docs/linux-posix-qualification.md#native-semaphore-argument-abi).

- [x] Match signed native semaphore IDs, semget counts/flags and semctl
  indices/commands, including upper register bits and count validation before
  key lookup. Qualify 276 controls against identical Linux ELFs on both
  architectures and repeat the existing 175-check ABI regression on the same
  candidate kernels. Set-size and remaining IPC limits stay explicit.
  See [the signed-argument receipts](docs/linux-posix-qualification.md#native-semaphore-signed-integer-arguments).

- [x] Track semaphore operation PIDs per index, including SETVAL, successful
  zero/net-zero vectors and queued grants by the original caller; preserve
  metadata after refusal, timeout and interruption. Qualify 261 controls on
  both architectures against identical Linux ELFs and repeat the maintained
  276/175-check ABI suites. Remaining IPC and foreign paths stay explicit.
  See [the PID receipts](docs/linux-posix-qualification.md#per-index-semaphore-operation-pids).

- [x] Implement native semaphore GETALL/SETALL with exact ushort array copies,
  whole-array validation, per-index PID updates and queued waiter progress.
  Qualify 457 controls against identical Linux ELFs on both architectures;
  originals fail 304 each, and the maintained 261/276/175-check suites pass.
  Remaining IPC/libc and foreign paths stay explicit.
  See [the array receipts](docs/linux-posix-qualification.md#native-semaphore-array-controls).

- [x] Match native semaphore SETVAL error precedence: reject negative IDs
  first, then invalid signed low-32 values before ID lookup/index validation.
  Qualify 4,200 state/error checks against identical Linux ELFs on both
  architectures; originals fail 240 each. Repeat the maintained
  457/261/276/175-check semaphore suites and retain evidence and limits.
  See [the SETVAL receipts](docs/linux-posix-qualification.md#native-semaphore-setval-error-order).

- [x] Enforce native semaphore creation modes and credential/capability
  permissions for existing-key lookup, controls, operation vectors and removal.
  Qualify all 512 modes with 256,552 checks against identical Linux ELFs on
  both architectures; originals fail 95,772 each. Repeat the maintained
  4200/457/261/276/175-check regressions and publish failed attempts and limits.
  See [the permission receipts](docs/linux-posix-qualification.md#native-semaphore-permissions).

- [x] Implement native semaphore IPC_STAT/IPC_SET layouts, creator/owner
  mutation rights and operation/change timestamps with Linux error precedence.
  Qualify 28,713 checks against identical Linux ELFs on both architectures;
  originals fail 19,480 each. Repeat all seven maintained semaphore suites,
  retain unsuccessful attempts and publish explicit remaining IPC/libc limits.
  See [the metadata receipts](docs/linux-posix-qualification.md#native-semaphore-metadata).

- [x] Implement native semaphore IPC_INFO/SEM_INFO limits and live usage,
  plus stable-index SEM_STAT/SEM_STAT_ANY enumeration with Linux permissions
  and user-copy errors. Qualify 11,965 checks against identical Linux ELFs on
  both architectures; originals fail 11,130 each. Repeat all eight maintained
  semaphore suites and retain external build/reference/regression evidence.
  See [the inspection receipts and limits](docs/linux-semaphore-inspection.md).

- [x] Scope native semaphore keys, IDs, enumeration and usage to IPC namespaces,
  and destroy sets when their last namespace reference closes. Qualify fork,
  unshare, setns and descriptor-held lifetimes against identical Linux ELFs on
  both architectures, with 445 Linux / 446 native checks and 36 original failures
  each. Repeat all 12 maintained namespace/semaphore suites and measure flat
  storage after warmed teardown of 200 arrays. Preserve failures and limits in
  [the namespace qualification](docs/linux-semaphore-namespaces.md).

- [x] Refuse value-changing native SEM_UNDO vectors with EOPNOTSUPP instead of
  silently accepting operations without exit-time restoration. Preserve earlier
  index/access errors, unchanged state and ordinary zero waits. Both production
  architectures pass 1,643 controls; identical Linux ELFs pass 71 reference checks
  and original kernels fail 12 each. Full undo semantics remain unsupported.
  See [the refusal qualification](docs/linux-semaphore-undo.md).

- [x] Reject null and SHM_RND-rounded-null native SHM_REMAP addresses with
  EINVAL before segment lookup/access checks. Preserve metadata, ordinary
  automatic attachments and fixed RW/RO/RX replacements. Identical musl ELFs
  pass 1,101 checks on both production architectures and Linux; original
  kernels fail 876 each. All six maintained suites pass per architecture.
  See [the remap qualification](docs/linux-shared-memory-remap.md).

- [x] Ignore unused native shmat flag bits while retaining active protections,
  address validation and permission errors. Identical musl ELFs pass 1,763
  checks on both production architectures and Linux; original kernels fail
  1,085 each. All seven maintained suites pass per architecture. See
  [the flag qualification](docs/linux-shared-memory-flags.md).

- [x] Use Linux 32-bit native shared-memory IDs, commands and flags while
  preserving 64-bit sizes and addresses. Identical musl ELFs pass 243 checks
  on both production architectures and Linux; original kernels fail 104 each.
  All eight maintained suites pass per architecture. See
  [the ABI qualification](docs/linux-shared-memory-abi.md).

- [x] Reject all-ones native shared-memory IPC_SET owner IDs with EINVAL before
  changing metadata. Qualify valid large IDs, immutable fields, preserved
  contents/counts and retained EFAULT/EINVAL/EPERM errors. Identical musl ELFs
  pass 398 checks on both production architectures and Linux; originals fail
  180 each. All nine maintained suites pass per architecture. See
  [the ownership qualification](docs/linux-shared-memory-ownership.md).

- [x] Report native shared-memory creation/control, attachment and final mapping
  detach/exit timestamps with the responsible PID; keep temporary fault and
  inspection pins from changing them. Identical musl ELFs pass 175 checks on
  both production architectures and Linux; originals fail 46 each. All ten
  maintained suites pass per architecture. Inherited/split mappings remain
  unqualified. See [the timestamp qualification](docs/linux-shared-memory-timestamps.md).

- [x] Expose SHM_DEST and clear the key after native shared-memory IPC_RMID,
  preserving attached contents/ID access until final detach. Qualify key reuse,
  repeated removal and IPC_SET preservation. Identical musl ELFs pass 301
  checks on both production architectures and Linux; originals fail 60 each.
  All eleven maintained suites pass per architecture. See
  [the removal qualification](docs/linux-shared-memory-removal.md).

- [x] Import native shared-memory IPC_SET metadata before ID lookup and
  authorization, returning EFAULT for unreadable input while preserving the
  negative-argument EINVAL guard and metadata on failure. Identical musl ELFs
  pass 218 checks on both production architectures and Linux; originals fail
  33 each. All twelve maintained suites pass per architecture. See
  [the input-import qualification](docs/linux-shared-memory-import.md).

- [x] Accept native rt_sigpending output prefixes of zero through eight bytes,
  ignore zero-length pointers and preserve EINVAL/EFAULT precedence and the
  pending set. Identical musl ELFs pass 428 checks on both production
  architectures and Linux; originals fail 256 each. All eight maintained
  suites pass per architecture. See
  [the output-prefix qualification](docs/linux-pending-signal-output.md).

- [x] Consume the selected native rt_sigtimedwait signal on output EFAULT and
  acknowledge consumed POSIX timer notifications, allowing later periodic
  delivery without rearming. Qualify blocked bystanders, mask preservation,
  empty waits and successful output controls. Identical musl ELFs pass 1,488
  checks on both production architectures and Linux; originals fail 244 each.
  All nine maintained suites pass per architecture. See
  [the signal-copy qualification](docs/linux-signal-wait-copy.md).

- [x] Select native rt_sigtimedwait thread-directed signals before shared
  process signals, then synchronous signal numbers before numeric fallback.
  Qualify filtered wanted sets, independent same-number pending signals,
  bystanders and preserved masks/output. Identical musl ELFs pass 27,968 checks
  on both production architectures and Linux; originals fail 4,160 each.
  All ten maintained suites pass per architecture; the first x86-64 timeout
  and complete passing retry are retained. See
  [the selection qualification](docs/linux-signal-wait-order.md).

- [x] Commit valid native sigaltstack updates before old-record output,
  retaining the change on EFAULT and preserving state/output on input errors.
  Qualify enabled/disabled transitions, bad output pointers, unaligned/aliased
  records, page boundaries and guards. Identical musl ELFs pass 560 checks on
  both production architectures and Linux; originals fail 36 each. All eleven
  maintained suites pass per architecture; the first x86-64 randomsignal
  failure and unchanged passing retry are retained. See
  [the alternate-stack qualification](docs/linux-signal-stack-copy.md).

- [x] Commit valid native rt_sigprocmask updates before old-mask output,
  retaining the change on EFAULT while input errors, invalid operations and
  invalid sizes preserve state/output. Qualify mask/operation combinations,
  bad pointers, unaligned/aliased records, page boundaries and guards.
  Identical musl ELFs pass 3,984 checks on both production architectures and
  Linux; originals fail 324 each. All twelve maintained suites pass per
  architecture. See [the mask qualification](docs/linux-signal-mask-copy.md).

- [x] Commit valid native rt_sigaction disposition updates before old-record
  output, retaining the change on EFAULT while input faults and invalid sizes
  preserve state/output. Qualify action combinations, bad pointers,
  unaligned/aliased records, page boundaries and guards. Identical musl ELFs
  pass 4,440 checks on both production architectures and Linux; originals fail
  432 each. All thirteen maintained suites pass per architecture. See
  [the action qualification](docs/linux-signal-action-copy.md).

- [x] Permit native rt_sigaction queries for SIGKILL/SIGSTOP and validate
  sigset size, new-action import, signal/update validity and old-action output
  in Linux order. Qualify signal/size/pointer combinations, return values,
  errno, state, page boundaries and guards. Identical musl ELFs pass 56,000
  checks on both production architectures and Linux; originals fail 908 each.
  All fourteen maintained suites pass per architecture. See
  [the action ABI qualification](docs/linux-signal-action-abi.md).

- [x] Match native sigaltstack mode validation and architecture minimum sizes,
  accepting SS_ONSTACK input off-stack and retaining valid updates after output
  EFAULT. Qualify flags, size boundaries, pointers, aliases, state and guards.
  Identical musl ELFs pass 38,880 checks on both production architectures and
  Linux; originals fail 2,628 on AArch64 and 2,268 on x86-64. All fifteen
  maintained suites pass per architecture. See
  [the alternate-stack ABI qualification](docs/linux-alternate-stack-abi.md).

- [x] Import native sigaltstack input before active-handler EPERM; qualify
  unreadable-input EFAULT, readable-input EPERM, null-input queries, state,
  output and guards inside a real alternate-stack handler. Identical musl ELFs
  pass 19,444 checks on both production architectures and Linux; originals fail
  2,160 each. Sixteen maintained suites pass on AArch64, fifteen on x86-64;
  randomsignal and its identical replay fail and remain unresolved. See
  [the handler fault-precedence qualification](docs/linux-alternate-stack-handler.md).

- [x] Use the live syscall-entry user stack pointer for native sigaltstack
  queries and updates, with Linux base-exclusive/end-inclusive bounds. Ordinary
  execution and real alternate-stack handlers pass 388 checks on both production
  architectures and Linux; originals fail 60 on AArch64 and 40 on x86-64.
  Seventeen maintained suites pass on each architecture; earlier intermittent
  failures remain unresolved. See [the live-pointer qualification](docs/linux-alternate-stack-pointer.md).

- [x] Save configured alternate-stack base, flags and size in native signal
  frame uc_stack records. Outer/nested handler probes pass 272 checks on both
  production architectures and Linux; originals fail 48 on AArch64 and four
  on x86-64. Maintained suites pass 18/18 on AArch64 and 17/18 on x86-64;
  its randomsignal failure and passing identical replay remain unresolved.
  See [the signal-frame qualification](docs/linux-alternate-stack-frame.md)
  and the repeated-nesting and stack-restoration follow-ups below.

- [x] Preserve the outer native alternate-stack frame across three sequential
  nested signals by using the interrupted AArch64 user SP. Enabled/disabled
  stacks and both SA_ONSTACK flags pass 592 checks on both production
  architectures and Linux; original AArch64 loses two children and reports
  520 checks/two failures, while original x86-64 passes. All nineteen maintained
  cases pass per architecture; earlier intermittent failures remain unresolved.
  See [the repeated-nesting qualification](docs/linux-alternate-stack-nesting.md).

- [x] Restore handler-modified native uc_stack records at each architecture's
  Linux sigreturn stage and preserve configured SS_ONSTACK flags. Guarded
  keep/replace/disable/invalid/undersized/live-change probes pass 952 checks
  on both production architectures and Linux; originals fail 130 on AArch64
  and 100 on x86-64. All twenty maintained cases pass per architecture;
  earlier intermittent failures remain unresolved. See
  [the restoration qualification](docs/linux-alternate-stack-restoration.md).

- [x] Inherit the caller's native alternate signal stack through fork/clone,
  clearing it for CLONE_VM unless CLONE_VFORK is also set. Guarded child and
  parent probes pass 1,440 checks on both production architectures and Linux;
  originals fail 120 each. Maintained cases pass 25/25 on AArch64 and 24/25 on
  x86-64, with the complete randomsignal failure retained. See
  [the inheritance qualification](docs/linux-alternate-stack-inheritance.md).

- [x] Implement native SS_AUTODISARM registration/query flags, handler-entry
  disarming and sigreturn restoration, including nested handlers, replacement
  stacks and changed uc_stack. Guarded probes pass 1,560 checks on both
  production architectures and Linux; originals fail 640 each. All 22 selected
  maintained cases pass per architecture. Context switching and broader
  integration remain separate. See
  [the autodisarm qualification](docs/linux-alternate-stack-autodisarm.md).

- [x] Normalize native rt_sigaction flags to Linux UAPI bits, clearing
  SA_UNSUPPORTED, internal and unknown flags. Guarded queries, aliases and
  copy faults pass 6,480 checks on both production architectures and Linux;
  originals fail 870 each. All 23 selected maintained cases pass per
  architecture. Individual flag delivery requires separate tests.
  See [the flag-probing qualification](docs/linux-signal-action-flags.md).

- [x] Consume native Linux SA_RESETHAND process-wide before handler entry,
  preserving action metadata and sibling-installed replacements. Sibling/new
  thread queries, fork inheritance and fatal/ignored defaults pass 420 checks
  on both production architectures and Linux; originals fail 84 on AArch64
  and 30 on x86-64. See [the one-shot qualification](docs/linux-signal-one-shot.md).

- [x] Preserve a masked wait's live mask during native handler entry while
  saving the original mask for sigreturn. Five waits, recursive SA_NODEFER,
  action masks and timeout restoration pass 1,256 checks on both architectures
  and Linux; original x86-64 fails 160. Eight maintained suites pass per
  architecture. See [the handler-mask qualification](docs/linux-masked-wait-handlers.md).

- [x] Sleep in native select/pselect6 with empty descriptor sets and no
  timeout; preserve temporary masks, ignored-signal sleep and handled EINTR.
  Raw and musl paths pass 2,176 AArch64 and 2,752 x86-64 checks against Linux;
  originals fail 576 and 704 respectively. Repeated cleanup stays flat and
  eight of nine maintained suites pass per architecture, with the existing
  JIT slab double-free reproduced on both original kernels. See
  [the empty-wait qualification](docs/linux-empty-select-waits.md).

- [x] Count native select/pselect6 ready bits across all returned sets. Qualify
  5,040 AArch64 and 6,720 x86-64 UNIX socket checks against identical Linux
  ELFs, with flat repeated cleanup. Retain the separate regular-file readiness
  failure in the complete probes and keep broad compatibility gates open.
  See [the ready-bit qualification](docs/linux-select-ready-counts.md).

- [x] Resolve the recorded native JIT exec double-free and the subsequent
  error-cleanup interface-box leak. The original failing JIT ELFs and all nine
  selected maintained suites pass on both architectures. Native exec/script
  checks pass against identical Linux ELFs; both 200-cycle privilege cohorts
  retain every slab class and large-page count flat. Complete generated-C scope
  and independent lifetime review pass; the unchanged global allocation-policy
  failures remain visible. See [the exec ownership qualification](docs/linux-exec-ownership.md).

- [x] Reject selected closed native select/pselect6 descriptors with EBADF before
  output, and preserve Linux O_PATH readiness in every requested set. Identical
  native/Linux ELFs pass 54,252 AArch64 / 72,336 x86-64 checks, including readonly
  error buffers and restored masks. Both 200-cycle credential cohorts retain
  flat storage; nine selected regression cases pass per architecture. See
  [the descriptor qualification](docs/linux-select-descriptors.md).

- [x] Decode native select/pselect6 nfds as signed32 and publish empty result
  words, including ignored bits in the last word and read-only output errors.
  Identical native/Linux ELFs pass 45,780 AArch64 / 91,560 x86-64 checks;
  originals fail 9,612 / 19,224. Both credential cohorts retain flat storage,
  with generated-C scope and independent lifetime review. See
  [the nfds/output qualification](docs/linux-select-nfds.md).

- [x] Restore fresh empty/masked-wait fixture builds with explicit child-entry
  State storage and direct C-width atomics. Newly compiled native/Linux ELFs
  pass 7,440 checks, with unchanged oracles, flat cleanup, generated-C scope
  and independent lifetime review. Historical compiler failures remain
  archived. See [the fresh-build qualification](docs/linux-wait-fixture-builds.md).

- [x] Match native pselect6 argument-pack/timeout/mask/count/bitmap error order
  and raw x86-64 select timeout-before-count errors. Identical native/Linux
  ELFs pass 9,720 AArch64 / 11,340 x86-64 checks; originals fail 210 / 222.
  Both credential cohorts retain flat storage; fresh wait/descriptor
  regressions, generated-C scope and lifetime review pass. See
  [the argument-order qualification](docs/linux-select-argument-order.md).

- [x] Return Linux remaining time from native raw pselect6/x86-64 select,
  including expiry, handled signals and core errors; preserve results with
  read-only timeouts and libc pselect const inputs. Identical native/Linux
  ELFs pass 1,536 AArch64 / 2,208 x86-64 checks; originals fail 24 / 46.
  Both credential cohorts retain flat 200-cycle storage; generated-C and
  independent lifetime audits pass. See
  [the timeout qualification](docs/linux-select-timeout.md).

- [x] Normalize native raw x86-64 select timevals before validation, with
  Linux negative-remainder rules and explicit signed64 seconds wrapping.
  Identical native/Linux ELFs pass 10,368 x86-64 checks and 5,184 unchanged
  AArch64 pselect6 controls; original x86-64 fails 480. Both credential
  cohorts retain flat 200-cycle storage; generated-C and independent
  lifetime/arithmetic audits pass. See
  [the timeval qualification](docs/linux-select-timeval.md).

- [x] Match native raw ppoll unsigned32 counts, full-width mask sizes and
  timeout/mask/count/buffer validation order. Identical native/Linux ELFs
  pass 19,600 checks per architecture, including high register words,
  guarded/refused output and restored masks; originals fail 1,004 each.
  Both credential cohorts retain flat 200-cycle storage; generated-C and
  independent lifetime/ABI audits pass. See
  [the ppoll argument qualification](docs/linux-ppoll-arguments.md).

- [x] Correct select timeout-fixture bounds for coincident kernel clock samples,
  with noncanonical raw-select inputs that keep fast-path writeback observable.
  A qualification-only trace proves unchanged remainders are valid. Fresh
  native/Linux ELFs pass 1,536 AArch64 / 2,208 x86-64 checks, 26 bounds controls
  and flat cleanup; selecttimeout/ppollargs/maskwait/selectfds pass 4/4 on both
  unchanged production kernels. Earlier strict refusals remain archived. See
  [the clock-bound qualification](docs/linux-select-time-bounds.md).

- [x] Decode native x86-64 poll counts as unsigned32 before validation. Identical
  native/Linux ELFs pass 350 guarded count-register checks; the original kernel
  fails 84. Both credential cohorts retain flat repeated cleanup. See
  [the poll count qualification](docs/linux-poll-count.md).

- [x] Return remaining time from native raw ppoll after expiry and core poll
  errors, preserving libc inputs and results with read-only timeouts. Identical
  native/Linux ELFs pass 360 checks per architecture; originals fail ten each.
  Both credential cohorts retain flat cleanup. See
  [the ppoll timeout qualification](docs/linux-ppoll-timeout.md).

- [x] Publish native poll/ppoll revents after handled-signal interruption and
  qualify ppoll handler-visible timeout output, temporary masks, pending and
  observed waits, read-only timeouts and SA_RESTART. Identical native/Linux
  ELFs pass 672 checks per architecture; originals fail twenty each. Earlier
  Linux-oracle and memory-guard refusals remain retained. See
  [the interrupted-poll qualification](docs/linux-poll-signal-output.md).

- [x] Attribute the reproduced 320-byte ARM signal-fixture guard growth to
  initial futex-table capacity and warm it explicitly before measurement.
  Exact-ELF kernel tracing names both size-64 buffers and size-192 metadata;
  warmed native/Linux probes retain all 672 checks and flat strict cohorts.
  The older additional size-64 object remains unattributed. See
  [the warmup qualification](docs/linux-poll-signal-warmup.md).

- [x] Publish only native poll/ppoll revents fields in array order, accepting
  read-only input headers and preserving completed outputs before later EFAULT.
  Identical native/Linux probes pass 10,368 AArch64 / 13,824 x86-64 checks;
  originals fail 1,296 / 1,728. Both credential cohorts retain flat storage.
  See [the copyout qualification](docs/linux-poll-copyout.md).

- [x] Keep native exception-only select/pselect6 waits asleep on pipe HUP/ERR
  while preserving relevant read/write sets and ordinary poll readiness.
  Identical native/Linux probes cover observed finite/indefinite waits,
  SA_RESTART, masks and low/high aliases with 5,040 AArch64 / 6,720 x86-64 checks;
  original kernels fail 1,260 / 1,680. See
  [the wakeup qualification](docs/linux-select-wakeups.md).

- [x] Compute native anonymous-pipe readiness for the open description's access
  mode, including normal read/write bits and epoll forwarding. Empty, queued,
  full, hung-up and broken endpoints with aliases pass 24,180 AArch64 / 30,960
  x86-64 checks against identical Linux ELFs; matching originals fail 2,616 /
  3,342. Repeated cleanup stays flat. See
  [the endpoint qualification](docs/linux-pipe-readiness.md).

- [x] Match native epoll registrations by descriptor number and retained open
  description across close/reuse, duplicates and separately reopened same-inode
  descriptions. Identical native/Linux ELFs pass 5,760 checks per architecture;
  originals fail 840 each. Stable-description registration cleanup stays flat.
  See [the registration-key qualification](docs/linux-epoll-registration-key.md)
  for the original full-churn failure and its follow-up below.

- [x] Resolve the recorded full-churn size-48 growth by consuming anonymous
  procfs descriptor-text builders as values. Live tracking attributes all 7,200
  old headers per 200-cycle cohort; corrected fresh-endpoint/reopen/epoll churn
  stays flat on both architectures. All 5,760 semantic checks and 3/3 registered
  suites pass per architecture, with complete C scope and independent lifetime
  review. See [the builder-lifetime qualification](docs/linux-procfd-builder-lifetime.md)
  for the retained broader performance-harness blockers.

- [x] Restore the performance host report suite and retained native initializer
  builds with strict format/type checks. Qualify initializer failure handling
  and shell arguments with 11 native cases per architecture; preserve the next
  sampler-build and ARM schema gates. See [the harness build receipts](docs/linux-performance-harness-builds.md).

- [x] Restore production slab observer/consumer builds with explicit LP64 libc
  types and run normal/production controls in the public host suite. Qualify
  strict static links with the verified compiler and byte-identical before/after
  samplers on both architectures. See [the sampler build receipts](docs/linux-performance-sampler-builds.md)
  for the separate current-compiler precision defect and remaining runtime/schema gates.

- [x] Add an explicitly selected 16 KiB/eighteen-class ARM slab observation
  profile while retaining the strict default 4 KiB/fourteen-class contract.
  Qualify complete medium-class deltas, foreign-schema refusals and native
  200-read cleanup with flat object/pages/large storage on both architectures.
  See [the ARM schema receipts](docs/linux-performance-arm-schema.md); full
  performance and broader application acceptance remain open.

- [x] Select and pin initializer and sampler compilers independently in both
  retained performance adapters, refusing invalid explicit selections. Qualify
  hostile inherited compiler variables, strict initializer links and complete
  ARM boot-media preparation. See [the compiler selection receipts](docs/linux-performance-compiler-selection.md)
  for the earlier failed host attempts and runtime disk admission limits.

- [x] Carry separate payload compilers through typed supervisor profiles,
  complete compiler-tree inventories and isolated generator environments.
  Qualify host controls and strict payload links, then complete the fixed
  six-scenario ARM guest workload with input integrity and process cleanup.
  See [the supervised ARM receipts](docs/linux-performance-supervised-compilers.md)
  for all 40 observed heap cohorts and the four backing-page deltas that still
  fail strict flatness. Allocation allowances and broader acceptance remain open.

- [x] Add a separate native slab-reader placement diagnostic with effective CPU
  checks, affinity restoration and complete observation/refusal controls.
  Reproduce an ARM backing-page increase without a workload and compare warmed
  cross-CPU and same-CPU readers on both architectures. See
  [the placement receipts](docs/linux-performance-reader-placement.md); this
  does not qualify the four deltas in the fixed six-scenario run.

- [x] Warm the slab observer on each allowed CPU while restoring its entry
  placement and affinity mask; preserve measured probe counts and grace waits.
  Qualify native restricted-mask, pending-migration and failed-read restoration
  plus strict cross-CPU cleanup on both architectures. Add complete warm-proof
  controls in both host build modes. See [the warmup receipts](docs/linux-performance-reader-warmup.md)
  for the incomplete workload, strict page failure and observer timing blockers.

- [x] Stage verified adapter source closures with preserved internal module
  links and typed receipts; refuse changed, escaping or overwritten snapshots.
  Qualify normal/production owners and adapters from the smaller tree, then
  complete all six ARM scenarios within the original observer/resource bounds.
  See [the source snapshot receipts](docs/linux-performance-source-snapshot.md)
  for all 40 warmup proofs and the five page deltas still refusing flatness.

- [x] Read native slab statistics with caller-stack class storage and bounded
  decimal/range formatting, preserving the text schema without formatter
  allocations. Qualify partial/EOF/guarded reads and flat repeated cleanup as
  root and UID1000 on both architectures, with full generated-C and independent
  lifetime review. See [the observer qualification](docs/linux-slabinfo-observer.md)
  for cold-reader results, full-workload checks and remaining section 15 gates.

- [x] Generate the native syscall inventory from the boot-time registration
  order, so later per-architecture tables replace the generic ones as they do
  in the kernel. The corrected inventory found 13 AArch64 and 8 x86-64 calls
  published as vacant that were wired. See [the inventory](docs/linux-syscall-coverage.md).

- [x] Implement kcmp for all eight types with READ_REALCREDS permission, a
  randomized total order and Linux's error order, including epoll targets and
  the undo list a CLONE_SYSVSEM thread creates. The same probe ELF passes 66 + 8
  checks on Vinix and Linux 6.12 on both architectures. See
  [the kcmp receipts](docs/linux-kcmp.md).

- [x] Implement ioprio_get/ioprio_set with Linux 6.12's validation, 16-bit
  per-thread contexts, fork/thread/exec inheritance, group/user aggregation of
  effective priorities and unprivileged limits, and compare the contexts in
  KCMP_IO. The same probe ELF passes 45 + 63 + 13 checks on Vinix and Linux
  6.12 on both architectures. See [the ioprio receipts](docs/linux-ioprio.md).

- [x] Implement personality with Linux 6.12's value handling, per-thread
  inheritance and exec rules, fixed exec layouts under ADDR_NO_RANDOMIZE,
  READ_IMPLIES_EXEC protections and UNAME26/PER_LINUX32 uname answers. The
  same probe ELF passes 39 AArch64 / 40 x86-64 checks on Vinix and Linux 6.12.
  See [the personality receipts](docs/linux-personality.md).

- [x] Implement pidfd_getfd: close-on-exec copies of another process's
  descriptor with Linux's argument words and error order, exited-process
  ESRCH, ptrace-style permission and EMFILE. The same probe ELF passes
  20 + 3 checks on Vinix and Linux 6.12 on both architectures. See
  [the pidfd_getfd receipts](docs/linux-pidfd-getfd.md).

- [x] Implement fchmodat2 (glibc 2.39's lchmod) and readahead with Linux 6.12's
  flags, symlink refusal order, AT_EMPTY_PATH targets, descriptor and file-kind
  errors and argument words. The same probe ELFs pass 33 + 3 and 22 checks on
  Vinix and Linux 6.12 on both architectures. See
  [the receipts](docs/linux-fchmodat2-readahead.md).

- [x] Implement syslog (klogctl, busybox dmesg) over the retained kernel output
  with Linux 6.12's dmesg_restrict order, record reads, unread counts and
  CLEAR, and restart_syscall's EINTR. The same probe ELF passes 35 + 10
  checks on Vinix and Linux 6.12 on both architectures. See
  [the syslog receipts](docs/linux-syslog.md).

- [x] Record and report signal senders (kill, tkill/tgkill, pidfd) and implement
  rt_sigqueueinfo, rt_tgsigqueueinfo and pidfd_send_signal siginfo payloads with
  Linux's error order, through handlers, sigtimedwait and signalfd. The same
  probe ELF passes on Vinix and Linux 6.12 on both architectures; real-time
  signals still keep one pending instance, refusing another with EAGAIN. See
  [the signal sender receipts](docs/linux-signal-senders.md).

- [x] Add filesystem ids that follow the effective ids and drive file permission
  checks and new-file owners, and implement setfsuid/setfsgid with Linux 6.12's
  permitted ids, capability fixups, dumpability and setresuid no-op rule. The
  same probe ELF passes 20 + 22 checks on Vinix and Linux 6.12 on both
  architectures. See [the filesystem id receipts](docs/linux-fsuid.md).

- [x] Implement POSIX message queues (mq_open, mq_unlink, mq_timedsend,
  mq_timedreceive, mq_notify, mq_getsetattr) with Linux 6.12's names, limits,
  RLIMIT_MSGQUEUE accounting, message priority order, scheduling-priority
  handoffs, restartable timeouts, status text, poll, signal and netlink-cookie
  notifications and IPC namespaces. The same probe ELF passes 221 + 16 checks
  on Vinix and Linux 6.12 on both architectures. See
  [the message queue receipts](docs/linux-mqueue.md).

- [x] Mount the POSIX queue registry as mqueuefs, scoped to the IPC namespace
  at mount time. Share queue identity, permissions, and unlink behavior
  between pathname access and queue syscalls. See
  [the mounted queue directory](docs/linux-mqueue.md#mounted-queue-directory).

- [x] Preserve existing mqueue names through IPC namespace exit, directory
  binds, namespace copies and lazy detach with a held directory description.
  Reclaim queue quota after the final view is released. See
  [the mount lifetime receipts](docs/linux-mqueue.md#mounts-that-outlive-their-ipc-namespace).

- [x] Preserve unlinked queues through file bind mounts, copied mount
  namespaces and lazy detach with a held description. Reclaim queue quota
  after the final bind or description goes away. See
  [the file bind receipts](docs/linux-mqueue.md#bind-mounts-of-individual-queues).

- [x] Match Linux's `SIGEV_SIGNAL` registration lifetime across failed and
  successful `execve` calls with a retained queue descriptor. See
  [the exec notification receipts](docs/linux-mqueue.md#signal-notifications-across-exec).

- [x] Reserve netlink receive space for `SIGEV_THREAD` cookies. Qualify
  delivery after receive-buffer reduction, waiting for room, and release on
  failed registration. See
  [the cookie reservation receipts](docs/linux-mqueue.md#receive-space-for-thread-notification-cookies).

- [x] Account for `RLIMIT_MSGQUEUE` in the creating user namespace and its
  ancestors. Qualify independent leaf allowances, inherited ceilings,
  effective UID attribution, and reuse after the last queue reference. See
  [the queue quota receipts](docs/linux-mqueue.md#queue-quota-across-user-namespaces).

- [x] Reserve the open file's kernel memory before publishing a new `mq_open`
  name. Qualify `ENOMEM`, directory visibility and inotify delivery under a
  cgroup memory limit on both native architectures. See
  [the descriptor budget receipts](docs/linux-mqueue.md#descriptor-budget-during-queue-creation).

- [x] Implement native futex2 vector waits, masked waits and wakes, and
  compare-requeue. Qualify 128-entry waits, shared and private keys, absolute
  deadlines, signal restart, and legacy futex interoperability on AArch64 and
  x86-64. See [the futex2 receipts](docs/linux-futex2.md).

- [x] Implement x86-64 expedited instruction synchronization with
  `membarrier`. Qualify cross-CPU JIT publication, concurrent TLB changes,
  and fork and exec registration on both native architectures. See
  [the instruction synchronization receipts](docs/linux-membarrier-sync-core.md).

- [x] Implement the global, global expedited, and private expedited
  `membarrier` commands and registration queries. Qualify cross-CPU memory
  ordering between threads and processes on both native architectures. See
  [the data-memory barrier receipts](docs/linux-membarrier-memory.md).

- [x] Support `MFD_EXEC` and Linux's memfd name and descriptor error ordering.
  Qualify concurrent descriptor lookup and executing a copied ELF with
  `execveat` on both native architectures. See
  [the memfd creation receipts](docs/linux-memfd-create.md).

- [x] Support `MFD_NOEXEC_SEAL` and enforce execute-bit seals in tmpfs.
  Qualify mode changes, seal access, normal mappings, and ELF execution
  refusal on both native architectures. See
  [the execute-sealed memfd receipts](docs/linux-memfd-noexec.md).

- [x] Implement `vm.memfd_noexec` for active PID namespaces, including
  inherited policy floors and live ancestor updates. Qualify all three
  policies, joins of the active namespace, and ancestor rejection on both
  native architectures.
  See [the memfd policy receipts](docs/linux-memfd-policy.md).

- [x] Enforce memfd write and future-write seals across writable shared
  mappings, and apply the seals implied by `F_SEAL_EXEC` on executable inodes.
  Qualify fork, remap, protection changes and mmap/seal races on both native
  architectures. See [the write seal receipts](docs/linux-memfd-write-seals.md).

- [x] Implement native `cachestat` for tmpfs, memfds and cacheless kernel
  files. Qualify sparse ranges, shared faults, permission checks and the
  fixed-width result on both architectures. See [the cachestat receipts](docs/linux-cachestat.md).

- [x] Implement native `remap_file_pages` for shared regular-file mappings.
  Qualify offset replacement, adjacent mappings, protection checks and
  concurrent unmap on both architectures. See [the remap receipts](docs/linux-remap-file-pages.md).

- [x] Implement the native `process_madvise` paging subset. Qualify pidfd
  lifetime, filesystem credentials, partial vector returns, and anonymous
  paging on both architectures. See [the advice receipts](docs/linux-process-madvise.md).

- [x] Implement native `move_pages` location queries. Qualify credentials,
  resident and absent pages, and partial user copies on both architectures.
  See [the page-location receipts](docs/linux-move-pages.md).

- [x] Implement native `get_mempolicy` address queries. Qualify mapped
  addresses, demand paging, and nodemask copy boundaries on both
  architectures. See [the address policy receipts](docs/linux-mempolicy.md).

- [x] Implement native `mbind` for private anonymous mappings. Qualify
  per-range queries, fault placement, strict checks and policy inheritance
  on both architectures. See [the binding receipts](docs/linux-mbind.md).

- [x] Make native `set_mempolicy` thread-local. Qualify independent placement
  within a shared address space, policy inheritance through clone, fork and
  exec, and nodemask validation on both architectures.
  See [the task policy receipts](docs/linux-task-mempolicy.md).

- [x] Support native `MPOL_PREFERRED_MANY` in thread and private anonymous
  range policies. Qualify placement on two preferred nodes and fallback
  under pressure on both architectures.
  See [the preferred-many receipts](docs/linux-preferred-many.md).

- [x] Implement native `set_mempolicy_home_node` for private anonymous bind
  and preferred-many ranges. Qualify ordered updates, range splitting, fork
  inheritance, and fault placement on both architectures.
  See [the home-node receipts](docs/linux-mempolicy-home-node.md).

- [x] Support native `MPOL_WEIGHTED_INTERLEAVE` for indexed private anonymous
  allocations and publish per-node weights through sysfs. Qualify live weight
  changes, out-of-order faults, and range overrides on both architectures.
  See [the weighted interleave receipts](docs/linux-weighted-interleave.md).

- [x] Bound NUMA weight stores before copying their payloads. Qualify scalar
  and vector stores with guarded buffers, fault-before-store behavior, and
  positioned offsets on both architectures.
  See [the guarded-write receipts](docs/linux-weighted-interleave.md#guarded-write-buffers).

- [x] Apply weighted task policies to sparse tmpfs and memfd pages. Qualify
  inode-relative placement, shared aliases, and sparse writes with live
  weights on both architectures.
  See [the shared-memory receipts](docs/linux-weighted-interleave.md#sparse-shared-memory).

- [x] Place shared anonymous pages using the backing object and page offset.
  Qualify weighted placement across fork and moving remap, with matching
  identities and offsets in proc maps on both architectures.
  See [the shared anonymous receipts](docs/linux-weighted-interleave.md#shared-anonymous-placement).

- [x] Use a per-thread weighted cursor for cold mapped ext2 pages. Qualify
  next-node queries, cache hits, and weight updates on both architectures.
  See [the file allocation receipts](docs/linux-weighted-interleave.md#allocation-order-for-mapped-file-pages).

- [x] Apply explicit `mbind` policies to shared anonymous backing ranges.
  Qualify fork aliases, overlapping policy edits, and placement after clearing
  an interval on both architectures.
  See [the shared range receipts](docs/linux-weighted-interleave.md#shared-anonymous-range-policies).

- [x] Apply shared `mbind` policies by inode offset to tmpfs and memfd.
  Qualify independent remaps, overlapping and cleared ranges, sparse file
  writes, and task fallback on both architectures.
  See [the shared file receipts](docs/linux-weighted-interleave.md#shared-tmpfs-and-memfd-range-policies).

- [x] Apply private ext2 mapping policies when writes copy a cache page.
  Qualify file-relative placement, read-first and write-first faults, and
  independent cache aliases on both architectures.
  See [the private file receipts](docs/linux-weighted-interleave.md#private-file-copy-on-write-policies).

- [x] Apply tmpfs and memfd inode policies to private page copies. Qualify
  offset views, shared alias visibility, and placement under the updated
  policy after fork on both architectures.
  See [the private shmem receipts](docs/linux-weighted-interleave.md#private-tmpfs-and-memfd-range-policies).

- [x] Map tmpfs and memfd cache pages for private reads. Qualify the first
  write under a changed inode policy and refaults after discard and
  descriptor close on both architectures.
  See [the private read receipts](docs/linux-weighted-interleave.md#private-tmpfs-and-memfd-read-faults).

- [x] Report `SIGBUS` on missing tmpfs and memfd mapping pages beyond EOF.
  Qualify partial last pages, private and shared faults, protection
  precedence, and changes in the available extent on both architectures.
  See [the EOF fault receipts](docs/linux-tmpfs-eof.md).

- [x] Revoke resident tmpfs and memfd pages on shrink. Qualify offset aliases,
  inherited private copies, retained partial pages, and zero-filled regrowth
  on both architectures.
  See [the resident truncation receipts](docs/linux-tmpfs-eof.md#truncation-of-resident-tmpfs-and-memfd-mappings).

- [x] Preserve shared tmpfs and memfd futex keys across shrink and regrowth.
  Qualify wake through an offset alias, inode and word isolation, and `EFAULT`
  past EOF on both architectures.
  See [the shared futex receipts](docs/linux-tmpfs-eof.md#shared-futex-keys-across-shrink-and-regrowth).

- [x] Make private mappings of borrowed initramfs files follow tmpfs cache
  updates. Qualify partial-page shrink, zero-filled regrowth, and clean page
  reclamation on both architectures.
  See [the initramfs mapping receipts](docs/linux-tmpfs-eof.md#mappings-of-borrowed-initramfs-files).

- [x] Match native `fadvise64` descriptor and range validation. Qualify
  error ordering, signed ranges, argument widths, and libc return values
  on both architectures. See [the file advice receipts](docs/linux-fadvise.md).

- [x] Report native `statx` mount IDs and mount-root attributes. Qualify bind
  aliases, inherited descriptors, mount namespace copies, and lazy detach on
  both architectures. See [the mount identity receipts](docs/linux-statx-mount-id.md).

- [x] Implement native `listmount` for the caller's mount namespace. Qualify
  subtree enumeration, pagination in both directions, and mount moves and
  detach on both architectures. See [the listmount receipts](docs/linux-listmount.md).

- [x] Implement native `statmount` for the caller's mount namespace. Qualify
  attachment metadata, bind roots and mountpoints, and the effects of moves,
  detach, and chroot on both architectures. See [the statmount receipts](docs/linux-statmount.md).

- [x] Report tmpfs superblock options through `statmount`. Qualify option
  formatting, output boundaries, and shared configuration across bind mounts
  on both architectures. See [the tmpfs option receipts](docs/linux-statmount.md#tmpfs-options-qualification).

- [x] Implement native `open_tree` path references. Qualify mount identity,
  descriptor reservation, and metadata-only pipe and terminal references on
  both architectures. See [the open_tree receipts](docs/linux-open-tree.md).

- [x] Implement native `move_mount` for attached trees. Qualify descriptor and
  pathname endpoints, retained mount identities, and namespace and mount-stack
  checks on both architectures. See [the move_mount receipts](docs/linux-move-mount.md).

- [x] Implement native `mseal` with range validation, permanent mapping
  metadata protection, discard rules, fork inheritance and exec teardown.
  Qualify concurrent fixed remap and seal-and-exit storage on both
  architectures. See [the memory sealing receipts](docs/linux-mseal.md).

- [x] Clear set-ID mode bits on unprivileged writes and truncation on tmpfs,
  ext2 and VJFS. Qualify capability and group exceptions, `fallocate` growth
  and persistence after remount on both native architectures. See
  [the set-ID write receipts](docs/linux-setid-write.md).

- [x] Implement native `ETXTBSY` between executable images and writable
  descriptions or truncations. Qualify descriptor and mapping lifetimes,
  replacement, fork and ext2 hard links after remount on both architectures.
  See [the executable write-exclusion receipts](docs/linux-etxtbsy.md).

- [x] Share ext2 and VJFS inode state across persisted hard links in one mounted
  tree. Qualify mapped data, metadata and inode reuse after the last link to a
  running executable is removed. See [the lifetime receipts](docs/linux-ext2-hardlinks.md).

- [x] Enforce executable write exclusion across independent ext2 and VJFS
  mounts of the same block backend. See [the cross-mount receipts](docs/linux-etxtbsy.md#independent-mounts).

Acceptance: published Linux workloads install, run, save, update and integrate
with the desktop on the advertised architecture/runtime combination.

### 16. Windows, macOS and mobile application compatibility

- [ ] Expand Wine support across Win32/Win64 and supported ARM/x86 paths;
  qualify installers, runtime libraries, fonts, COM, audio and document handling.
- [ ] Integrate Windows apps with file dialogs, clipboard, associations, printing,
  accessibility, permissions, process diagnostics and per-app runtime management.
- [ ] Qualify Direct3D translation and game workloads with GPU acceleration,
  controllers, networking, sound and save persistence; track DRM/anti-cheat blockers.
- [ ] Design and implement a macOS desktop compatibility path: Mach-O/dynamic
  linking, Darwin interfaces, Objective-C/Swift/C++ runtimes and required frameworks.
- [ ] Build AppKit/Foundation, graphics/text, audio, event/lifecycle and document
  integration from measured macOS application requirements; UIKit examples alone
  cannot satisfy this desktop target.
- [ ] Qualify representative macOS CLI and GUI applications on supported CPU
  architectures, including resources/bundles, permissions and desktop integration.
- [ ] Expand existing iOS/Android subsets with graphics, input, storage, lifecycle,
  notifications and platform APIs; measure them as additional compatibility tracks.
- [ ] Publish a versioned compatibility database with reproducible install/task
  results, performance, known failures and external-service restrictions.

Acceptance: compatibility is recorded per application/version/workflow, beyond
startup screenshots. Coverage must meet the agreed matrix before claiming parity.

### 17. Development, containers and virtualization

The [development qualification matrix](docs/development-containers-virtualization.md#qualification-matrix)
records the native workflows and the remaining acceptance gates.

- [ ] Make Vinix self-hosting: build the kernel, desktop, userland and packages
  inside an installed Vinix system with documented, reproducible tooling.
  The [native build tools](tools/development/README.md) stage pinned inputs,
  and the [desktop guest test](tests/vlang/guest-init.sh) rebuilt and reloaded
  the desktop inside Vinix.
  [Native ARM64 builds](tests/development/native-kernel.md#reproducible-builds-with-the-staged-compiler)
  and [native x86-64 builds](tests/development/native-kernel.md#reproducible-x86-64-builds)
  produced byte-identical kernel ELFs in two ordinary-account workspaces
  per architecture. All four originals booted with their debug information
  intact.
  The [installed ARM64 kernel build](tests/development/installed-system.md#aarch64-installed-kernel-run-on-2-december-2026)
  rebuilt the same ELF as UID/GID 1000 on VJFS, verified it after a cold boot,
  and booted that exact ELF from the installed disk.
  The [installed ARM64 desktop build](tests/development/installed-system.md#aarch64-installed-desktop-qualification-on-2-december-2026)
  rebuilt the compositor as UID/GID 1000 and verified the exact ELF after a
  second disk-only boot. The authorized launch reached display initialization
  and crashed during tray startup before the first frame.
  [Installed-system builds](tests/development/installed-system.md) compiled
  and tested the shipped `lscpu` as UID/GID 1000 on both architectures.
  Each system ran its persisted executable after a second disk-only boot.
  Both installed systems also packaged their built ELF and verified the
  exact package payload after the cold boot.
  The installed [ARM64](tests/development/installed-system.md#aarch64-installed-userland-qualification-on-2-december-2026)
  and [x86-64](tests/development/installed-system.md#x86-64-installed-userland-qualification-on-2-december-2026)
  userland builds rebuilt four utilities, `init` and `vinix-package` on VJFS.
  The rebuilt package CLI packaged `lscpu`, and a cold boot verified the six
  built ELFs and package payload on each architecture.
- [ ] Qualify C/C++/V, Python, JavaScript/TypeScript, Rust, Go, Java and other
  reference toolchains, package managers, debuggers, IDEs and build systems.
  [Native x86-64 C and C++](tests/development/c-cpp.md#2-december-2026-qualification)
  compiled and ran both threaded projects as UID/GID 1000.
  [Native Node.js, TypeScript and offline npm](tests/development/node.md)
  passed on both architectures. [Native Rust and offline Cargo](tests/development/rust.md)
  passed in two fresh ordinary-account workspaces per architecture with
  matching artifacts.
  [Native CMake and Ninja](tests/development/cmake.md#2-december-2026-aarch64-qualification)
  built and ran the same C project in two fresh workspaces on ARM64 and
  [x86-64](tests/development/cmake.md#2-december-2026-x86-64-qualification),
  with matching executables and readbacks on each architecture.
  [Native OpenJDK](tests/development/java.md#2-december-2026-x86-64-qualification)
  compiled, packaged and ran a Java project twice on x86-64 with matching
  artifacts and administrator-scoped JIT approval and revocation.
- [ ] Complete tracing/debugging interfaces, core dumps, symbols, profiling,
  process stack sampling and hang/crash reports without bypassing authorization.
  Both native architectures passed authorized
  [blocked-syscall snapshots](tests/process-inspection/README.md#blocked-syscall-snapshots)
  and [blocked user-stack samples](tests/process-inspection/README.md#blocked-user-stack-samples)
  for processes and individual threads.
  [Offline symbolization](docs/user-stack-symbolization.md#qualification)
  resolved saved instruction addresses to function names and source locations
  from pinned PIE fixtures on both architectures.
  [Retained crash symbolization](docs/user-stack-symbolization.md#retained-crash-qualification)
  matched the crash to the saved process accounting ID and resolved the
  faulting instruction to source on ARM64 and x86-64.
  [Blocked-stack profiles](docs/user-stack-symbolization.md#profile-the-captured-stacks)
  count repeated stacks and leaf and inclusive locations from those captures.
  [Software task-clock counters](tests/perf-task-clock/README.md) measure
  the calling thread's CPU time on both architectures, with enable, disable,
  reset and a retained count across exec and exit. The
  [read format qualification](tests/perf-task-clock/README.md#read-format-and-event-id-qualification)
  verified enabled and running times and stable event IDs on both architectures
  and on Linux. The
  [context-switch counter](tests/perf-task-clock/README.md#context-switch-qualification)
  tracked per-thread scheduler accounting during sleeps and retained its count
  across exec and exit on both architectures and on Linux. The
  [page-fault counters](tests/perf-task-clock/README.md#page-fault-qualification)
  tracked minor and major faults during anonymous and physical file mappings
  on both Vinix architectures and on Linux.
- [ ] Finish namespaces, resource groups, overlay storage and security semantics
  needed by OCI containers; qualify a mainstream runtime and rootless workflows.
  Both native architectures passed
  [user-namespace file ownership](docs/linux-posix-qualification.md#user-namespace-file-ownership)
  and [confined `openat2` lookup](docs/linux-posix-qualification.md#confined-openat2-beneath-paths)
  checks against Linux.
  [Rootful `crun`](tests/development/oci.md) created, inspected, deleted and
  ran offline OCI containers on both architectures. The payload observed
  PID 1, the container hostname, a separate root and `EROFS` on root writes.
  With the standard cgroup v2 manager, the
  [PID limit check](tests/development/oci.md#cgroup-v2-pid-limit-qualification)
  hit the two-task ceiling and admitted another child after reaping on both
  architectures. The
  [memory limit check](tests/development/oci.md#cgroup-v2-memory-limit-qualification)
  charged allocations, killed a child that exceeded its limit, and kept PID 1
  running on both architectures and Linux. The
  [CPU quota check](tests/development/oci.md#cgroup-v2-cpu-quota-qualification)
  applied the standard OCI quota and verified throttling on both architectures
  and Linux. The
  [namespace checks](tests/development/oci.md#network-and-ipc-namespace-qualification)
  verified independent abstract Unix sockets and POSIX message queues on both
  architectures, with Linux controls that detected each omitted namespace.
  The [AArch64 rootless run](tests/development/oci.md#aarch64-rootless-attempt)
  stopped at libcrun's memory-file re-execution before namespace setup.
  The same rootless bundle passed on Linux.
- [ ] Expand VM hosting beyond the small VT-x interface: practical memory sizes,
  multiple vCPUs, interrupts/devices, Intel/AMD and ARM virtualization backends.
  Native Intel now supports [queued maskable interrupts](docs/hypervisor.md#external-interrupts).
  Hardware delivery requires nested VT-x or a physical Intel host.
- [ ] Provide a maintained QEMU/backend integration or compatible host API,
  guest tools, snapshots, networking, shared folders and VM lifecycle management.
  [Offline snapshot recovery](tools/development/virtual-machines.md#offline-snapshot-flush-qualification)
  flushes the journal, disk and firmware in transaction order. Installed
  ARM64 Vinix passed create, restore, cold readback and delete as UID/GID 1000.
  The [VM manager's installer workflow](tools/development/virtual-machines.md#install-from-an-iso)
  booted Alpine installers on both architectures in host QEMU and installed
  and rebooted the AArch64 guest from its provisioned disk. An ordinary account
  on [AArch64 Vinix](tools/development/virtual-machines.md#vinix-hosted-aarch64-installer)
  also installed Alpine under native QEMU TCG and verified file persistence
  across two cold boots from the managed qcow2 disk. A
  [disk-installed ARM64 Vinix host](tests/development/vm-installed-host.md#qualification-on-2-december-2026)
  installed Alpine as UID/GID 1000 and reused the same managed disk across
  two cold boots of the Vinix host. On
  [disk-installed x86-64 Vinix](tests/development/vm-installed-host.md#x86-64-native-qualification-on-2-december-2026),
  UID/GID 1000 provisioned a qcow2 disk and reached QMP readiness and Alpine's
  optical GRUB menu with signed QEMU. An
  [early-console replay](tests/development/vm-installed-host.md#early-console-replay)
  ran Alpine's initramfs, detected both devices and stopped during discovery
  of the boot media. The
  [ARM64 guest integration check](tests/development/vm-installed-host.md#guest-integration-on-2-december-2026)
  verified the Alpine guest agent, a loopback-only forward and SSH that
  refused connections without a key and accepted the pinned key. The
  [Alpine guest integration check](tools/development/virtual-machines.md#alpine-guest-integration-check)
  passed read-only 9p, guest-agent queries and authenticated loopback SSH on
  both guest architectures in macOS-hosted QEMU. The
  [Vinix guest share check](tools/development/virtual-machines.md#vinix-guest-share-check)
  verified read-only enforcement and in-place host edits through a retained
  descriptor with the native 9p driver on both architectures.
- [ ] Qualify local databases, web/server workloads, SSH development and CI;
  provide automation/scheduled jobs with credentials and permissions under control.
  [Loopback HTTPS](tests/development/tls.md#2-december-2026-qualification)
  served the expected application response over TLS 1.2 and 1.3 as
  UID/GID 1000 on both architectures and rejected untrusted certificates
  and the wrong hostname.
  [Git over SSH](tests/network/development.md) passed as an ordinary account
  in Vinix guests on both architectures. [Scheduled native Go CI](tests/development/README.md#scheduled-go-ci-on-x86-64)
  passed two fresh builds and preserved an existing output on x86-64.

Acceptance: develop, debug, test and package a real project; run an isolated
container and a practical hardware-accelerated guest OS on supported hosts.

### 18. Remote work, administration and system observability

The [implementation and qualification notes](docs/remote-administration-qualification.md)
record available workflows and the remaining acceptance gates.

- [ ] Provide authenticated remote desktop and screen sharing, explicit consent,
  session locking and controlled clipboard/file/device redirection.
- [ ] Support organization identities/directories, certificate enrollment, policy,
  managed network configuration and remote application/update deployment.
- [ ] Complete Activity Monitor's per-process network/GPU/energy/wakeup accounting,
  historical diagnostics, exited-process accounting and resource-group visibility.
- [ ] Add structured system logs, crash/hang reports, bounded retention, boot/service
  diagnostics and export that protects sensitive data.
- [ ] Provide an administrative CLI/API for services, users, storage, networking,
  updates and policy, with discoverable help and auditable privilege boundaries.
- [ ] Establish release channels, reproducible image/package manifests, source and
  license provenance, migration notes, hardware documentation and maintenance policy.

Acceptance: a machine can be diagnosed, maintained and used remotely while
preserving the same identity, permission and data-protection guarantees.

## Qualification workflows

Every workflow must have automated checks where possible and a recorded manual
check for physical hardware, accessibility and third-party services. Use original
documents, real application behavior and independently checked outputs.

| Workflow | Required result |
| --- | --- |
| Install and maintain | Install to disk, boot without installer media, create users, update, interrupt an update, roll back and recover while preserving data. |
| Work all day | Browse, download, edit office/PDF documents, print, join a video call, share a window, receive reminders and back up the resulting files. |
| Use a laptop | Battery boot, Wi-Fi/VPN, Bluetooth headset, lid close/open, repeated sleep/resume and external-display reconnect restore usable devices and windows. |
| Manage documents | Import files from each reference OS; search, preview, copy between volumes/shares, resolve conflicts, undo, trash/restore and recover earlier versions. |
| Develop software | Clone, build and debug a project locally; run a container and VM; rebuild Vinix from the installed system. |
| Run existing apps | Install representative Linux, Windows and macOS applications and complete their documented tasks; exercise translated and mobile runtimes separately. |
| Use assistive technology | Install, log in, configure devices and complete document/browser work using keyboard-only navigation, screen reading and magnification. |
| Survive failure | Exhaust memory/disk/resources, kill apps/services, disconnect devices, reset a GPU and interrupt scratch-disk writes; recover without a machine panic or silent data loss. |
| Protect multiple users | Try unauthorized file/process/device/network access, permission revocation, elevation, confinement escape and untrusted package/update installation. |

## 1.0 release gates

These are proposed minimum qualification budgets. M0 should pin the exact
machines, workload sizes and performance targets; weakening a gate requires a
visible scope decision, not relabeling a failing test as completed.

- [ ] Every requirement in the agreed parity matrix is qualified with current
  evidence. All reference workflows above pass on each applicable platform.
- [ ] Both architecture production builds, userland/images, relevant kernel guest
  suites and desktop behavior suites pass against the exact release revision.
  Optional or unavailable features cannot substitute success markers for execution.
- [ ] A 72-hour mixed-workload soak completes on each reference machine without
  unexplained panic, deadlock, unbounded growth or lost durable data.
- [ ] At least 100 suspend/resume and display/device hotplug cycles complete on
  each applicable physical reference machine, preserving function and permissions.
- [ ] At least 100 controlled interruption/fault cycles on disposable test disks
  qualify storage, update and recovery behavior; verified durable data is preserved.
- [ ] Kernel repeated-path measurements are flat after explicit cache warmup or
  have a demonstrated finite bound. Run the existing `ops,churn,cache` measurements,
  allocation-site audit and desktop `idle,apps,drag` checks from isolated builds;
  track existing allowance/stress failures until resolved. See [kernel workflow](AGENTS.md#finding-memory-leaks-in-the-kernel)
  and [performance harness](tests/desktop-perf/README.md).
- [ ] Publish matched reference-system benchmarks for boot/login, idle CPU/memory,
  input/frame latency, app startup, storage, networking, builds, translation and
  battery life. Meet hardware-specific budgets, including a usable 4 GiB baseline
  desktop; large compatibility workloads have their own published requirements.
- [ ] Default installations use unprivileged user sessions, authenticated updates,
  working confinement and recovery. Security review has no unresolved critical or
  high-severity release blockers, and the vulnerability/update process is operational.
- [ ] No known blocker remains for data integrity, installation/recovery, advertised
  hardware, supported app workflows or accessibility; publish all lesser known issues.
- [ ] Release images, package sources, checksums/signatures, manuals, support matrix,
  migration guidance and rollback/recovery instructions are available and reproducible.

## First implementation priorities

1. Reconcile the existing kernel/desktop audits with current code and turn the
   feature matrix plus unresolved regression failures into tracked work.
2. Finish data durability, independent disk boot, recovery and atomic updates.
3. Introduce real unprivileged accounts/sessions and narrow privileged services.
4. Finish swap/reclaim and resource exhaustion handling; remove measured leaks.
5. Qualify M1 Wi-Fi IP connectivity, GPU/display, input, audio and suspend/resume,
   alongside a fully supported Intel/AMD PC hardware configuration.
6. Build shared accessibility, text, dialogs, clipboard, notifications and device
   services so remaining applications can integrate with one coherent platform.
7. Complete ordinary daily-use workflows, then broaden application/runtime,
   container and VM coverage against the same acceptance matrix.

Update this roadmap as requirements become qualified. Link each completed item
to its implementation and evidence; keep partial features and external blockers
visible until their acceptance workflows are satisfied.
