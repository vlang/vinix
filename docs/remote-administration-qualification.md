# Remote work, administration and observability

This records the implementation and qualification for [roadmap section 18](../roadmap.md#18-remote-work-administration-and-system-observability).

| Area | Available workflow | Remaining qualification or implementation |
| --- | --- | --- |
| Remote desktop | An ordinary desktop account can approve one RFB viewer over SSH and separately allow app and window control. Physical input returns the connection to view-only. In view-only mode the local user can consent to a one-shot clipboard or file transfer. Extended Clipboard supports UTF-8 and legacy viewers use Latin-1. An incoming file of up to 8 MiB stays in memory until the local user chooses a new destination. Lock, blanking and exit revoke the share. A third-party client outside the guest passed the consent and lock workflow. [Screen sharing](remote-screen-sharing.md) | Device redirection and qualification across separate physical machines. |
| Organization administration | Pin an OpenSSH user CA, bind an exact principal to an account, check a certificate's signature and validity, and revoke enrollment. An operator can review a principal through TLS-verified LDAP and issue or renew certificates on a workstation using the pinned CA key in their SSH agent. Review and apply local host mappings and DNS profiles. `vinix-fleet` reviews signed package additions across explicitly pinned SSH hosts and applies or audits one reviewed host at a time. Two-target fixtures exercised deployment over real SSH. [Organization SSH](remote-organization.md), [managed hosts](managed-hosts.md), [managed DNS](managed-dns.md), [fleet deployment](fleet-deployment.md) | Directory synchronization and deprovisioning, unattended issuance and renewal, managed addressing and routes, and fleet rollout across physical hosts. |
| Process observability | Activity Monitor shows cgroup membership and a bounded per-process history of CPU, GPU, memory, network payload, event wakeups and scheduler dispatches after an idle scan. Its Groups view totals process count, lifetime CPU and GPU time, and resident memory for sampled current members of each unified cgroup. The owner can opt in to private aggregate Resources chart history that continues in their desktop session while the app is closed. Privilege-filtered kernel records capture final counters by process identity after exit. [Activity Monitor qualification](../tests/activity-monitor/README.md) | Kernel-wide group accounting, per-process energy, physical wakeup attribution, and physical GPU validation. |
| System diagnostics | Private, bounded JSON Lines journals cover graphical boot, managed OpenSSH lifecycle, supervised user services, native GUI app crashes and response deadlines, abnormal hosted X11 exits, and X11 bridge and supported client responsiveness. An export contains aggregate event counts. `vinix-diagnostics inspect` samples scheduling state, thread count and a syscall number for an authorized process or thread. `stack` samples up to 16 user instruction addresses outside the journal. `failures` reports retained signal deaths and nonzero exits, including unsupervised processes. A workstation tool can resolve function names from the captured maps and pinned ELF bytes. [System diagnostics](system-diagnostics.md), [offline symbolization](user-stack-symbolization.md) | Hang detection for hosted clients without EWMH ping and unsupervised apps, automatic crash stack collection, core reports, and broader system log coverage. |
| Administration | `vinix-admin help` exposes authenticated lifecycle controls for user-managed services and the packaged OpenSSH listener, plus accounts, storage, networking, package updates, application policy and diagnostics. Reviewed storage actions create, grow or remove live mappings. Growth and removal bind the kernel boot identity, mapping generation and current geometry. The diagnostics commands use the caller's process-inspection permissions. A workstation command reviews a signed system ISO against the target's supplied architecture and release. [Administration commands](administration.md), [system update review](system-update-review.md) | Lifecycle control for other system daemons, in-place application of system updates, and rollback. |
| Releases | Stable and preview channels, deterministic inventories of final ISO contents, and byte matches to recorded Alpine minirootfs and APK inputs in the base, network tools, toolchain, utilities, X11, legacy GLX and AArch64 Ruby and Go layers. The ISO builders produce identical bytes from fixed inputs with `SOURCE_DATE_EPOCH`. The release driver can sign the asset checksums with an operator-supplied key. [Release management](release-management.md), [reproducible assembly](reproducible-iso-assembly.md), [Alpine provenance](alpine-userland-provenance.md) | Provenance for remaining package layers, independent reproducible production builds, and enrollment of a trusted project release signing key. |

## Remote desktop and diagnostics verification

The packaged OpenSSH and RFB transport fixture passed on AArch64 and x86-64.
It checked cross-account socket denial, silence before local consent,
framebuffer delivery, a remote key event and EOF after stopping the share.
On AArch64, the graphical QEMU replay also checked local consent in the
desktop UI, a composed frame over SSH, and Super+L returning to the greeter
and disconnecting the viewer, using the desktop build from `f2cfd1d2e`.
Separate compositor and guest fixtures exercised one-shot clipboard consent,
sensitive local paste and transfer revocation. [OpenSSH fixture](../tests/remote-screen-sharing/ssh/README.md) · [Clipboard verification](remote-screen-sharing.md#verification)

Extended Clipboard transferred UTF-8 in both directions on AArch64 and
x86-64 guests. Unmodified LibVNCClient 0.9.15 passed a native round trip.
The socket checks covered one-shot consent, bounds, and revocation.
[Unicode clipboard qualification](remote-screen-sharing.md#verification)

The stock LibVNCClient `ppmtest` client on the macOS QEMU host connected to
the AArch64 guest through packaged OpenSSH, waited for local consent,
matched the captured frame against the compositor, and saw EOF at Super+L
while SSH stayed connected. Host and guest used the same physical machine.
[Third-party viewer verification](../tests/remote-screen-sharing/ssh/README.md#third-party-client-outside-the-guest)

The outbound file offer also passed through packaged OpenSSH on AArch64
and x86-64. The ordinary account that owned the share downloaded the exact
binary once with curl. OpenSSH reported filesystem permission denial for the
other authenticated UID. Separate headless compositor tests exercised the
local file picker and approval controls. [File-offer verification](../tests/remote-screen-sharing/ssh/README.md)

The packaged OpenSSH and curl fixture also uploaded and saved a binary file
on AArch64 and x86-64. It checked the saved bytes, denial for a different UID,
and refusal to overwrite. Separate headless compositor tests exercised local
upload approval and saving through the picker. [Incoming file verification](remote-screen-sharing.md#verification)

The diagnostics and process-inspection guest scenarios passed on both
architectures. They checked an authorized pipe-blocked process and thread,
a stopped process, and refusal for an exited, foreign-owned or non-dumpable
task. The snapshot and aggregate export checks verified their respective
privacy boundaries. [Diagnostic verification](system-diagnostics.md#verification)

The AArch64 and x86-64 diagnostics guests also ran the explicit user-stack
command for a blocked process and thread. The reports matched the kernel's
address list, access to foreign and non-dumpable tasks was refused, and the
aggregate export stayed unchanged. [Stack sampling verification](system-diagnostics.md#verification)

Both architectures also passed tests for retained signal deaths and nonzero
exits. The report used the existing process-inspection checks to exclude
foreign and non-dumpable tasks, and journal export stayed private.
[Retained failure reports](system-diagnostics.md#review-recent-process-failures)

The offline symbolizer resolved an actual pipe-blocked PIE frame captured
on each architecture. Its report used the executable map's file offset
and the pinned ELF function range. Altered inputs failed their digest checks.
[Symbolization qualification](user-stack-symbolization.md#qualification)

The hosted X11 checks exercised exit statuses and the bridge's XSync
acknowledgement under desktop sanitizers. Native AArch64 and x86-64 guest
fixtures used the real bridge, Xvfb and `xclock` with a diagnostic entry
point into the desktop launcher. They observed one timeout while Xvfb was
stopped, recovery after resume, a correctly attributed `xclock` crash,
private-surface cleanup, and redacted export.
[Hosted X11 guest qualification](../tests/wine-host/README.md#native-guest-diagnostics)

The EWMH ping fixture passed on both guest architectures. It exercised a
valid reply, mismatched timestamp, one client-only timeout, recovery, window
replacement, and a temporary X server stop during the probe.
[Hosted application responsiveness](../tests/wine-host/README.md#hosted-application-responsiveness)

The Activity Monitor history changes passed 74 integrated host checks and
the AArch64 build published to the local guest-sync store. The tests cover
the history window, permission checks, clear and disable, and a second app
instance. [Activity Monitor verification](../tests/activity-monitor/README.md)

The Groups view passed 77 integrated host checks and four heap lifetime
checks, including repeated sampling and drawing with zero retained bytes.
The cases cover full cgroup paths, unavailable accounting, and changing
process identities and group membership. The AArch64 app built and published
to the local guest-sync store. [Groups verification](../tests/activity-monitor/README.md#groups)

The wider Activity runner passed after its fixtures released their owned
Startup Apps and preferences objects. It checked 77 integration cases,
four Activity lifetime cases, six Resources and Startup Apps heap cases,
and five preferences and history heap cases. [Activity Monitor verification](../tests/activity-monitor/README.md)

The session broker collected opt-in resource checkpoints every 15 seconds
under UID 1000 with Activity Monitor closed on both architectures. It stopped
when its desktop control connection closed. The host fixture also checked
handoff to the app, disabling retention, and zero retained bytes across 64 writes.
[Background resource history qualification](../tests/activity-monitor/README.md#private-resource-history)

Both architectures counted idle scheduler dispatches after 16 sleeps and
kept the counter steady across 128 runnable-process handoffs. The fixture
also checked fresh fork counters and cross-UID refusal. Generated code
confirmed the new hot path uses no allocations.
[Idle dispatch accounting](../tests/activity-monitor/README.md#idle-dispatch-qualification)

## Administration verification

The `admin` scenario in `tests/accounts/run` passed on AArch64 and x86_64. It
checked command discovery, argument arity, an ordinary account's read access and
denied mutation, authorized account and hostname changes, and audit attribution.
The admin command and account tools staged as static executables on both targets.
The command implementation is in revision `aa1e862a5`.

The test workspaces and their verified `.inventory.json` receipts are under
`~/.local/state/vinix`. Each receipt covers the complete workspace.

| Architecture | Workspace | Inventory SHA-256 |
| --- | --- | --- |
| x86_64 | `section18-admin-amd64` | `abf7d8415665e8d86f47adab7bfb3622284d545d13a98e59e1e7fc7f40f9e193` |
| AArch64 | `section18-admin-arm64-qualified` | `e07ce30e7ac480db6ed08cfc95b3ff2410706c3738356d8c3a5e3c428e9d60ab` |

The process-inspection scenario for revision `c717b1d02` also passed on
both architectures. It checked help discovery, sampling the caller's own
process and denial for a foreign-owned process through `vinix-admin`.

| Architecture | Workspace | Inventory SHA-256 |
| --- | --- | --- |
| x86_64 | `section18-admin-inspect-amd64` | `6612e596b552207b0ca727bc67d3a443561991c323d5f0340180b5a16f792ae2` |
| AArch64 | `section18-admin-inspect-arm64-final` | `beafb0ac2da26fb989398941f5576b16a483fbc956d3a83c95a25a3dbc9a2a68` |

The managed OpenSSH listener and the organization certificate preflight
passed packaged OpenSSH guest tests on both architectures. The listener
test checked the installed administrator actions and audit records, an
ordinary account's denied stop, startup refusals, and the listener's port
closing after stop. The organization test checked certificate validation,
live login, account locking and revocation with disposable keys.
[Managed listener fixture](../tests/network/managed-ssh/README.md) · [Organization fixture](remote-organization.md#qualification)

The workstation issuer signed initial and renewed certificates with a
disposable local SSH agent. Packaged OpenSSH on AArch64 and x86-64 accepted
both after Vinix preflight, allocated a terminal, and refused forwarding.
[Workstation issuance qualification](remote-organization.md#qualification)

The workstation LDAP client queried a disposable OpenLDAP directory over TLS
and produced an enrollment review for an exact account. It refused wrong
trust and server names, ambiguous entries and wrong account case.
[Live LDAP qualification](remote-organization.md#live-ldap-fixture)

The managed listener also passed system journal checks on both architectures.
The fixture observed an unexpected listener exit and a forced stop, checked
PID and wait status as root, and verified ordinary-account refusal and the
aggregate export. [Managed listener journal qualification](../tests/network/managed-ssh/README.md#system-journal-qualification)

Managed DNS passed on AArch64 and x86-64 with DHCP and a fixture DNS server.
Each guest preserved a preseeded static profile during DHCP publication,
rejected stale and unauthorized edits, checked libc resolution, and restored
the live DHCP source. A DNS-only pledged process could still read the normal
resolver path. The libc query used the existing `inet` and `dns` promises.
[Managed DNS verification](managed-dns.md#qualification)

The installed-root DNS fixture passed three boots on each architecture.
It applied a static profile on a disposable journaled ext2 root, kept the
same static file across fresh DHCP publication, restored the DHCP profile,
and verified the live resolver inode and authorization audit after reboot.
The fixture booted its kernel from separate test media. [Installed-root DNS qualification](managed-dns.md#installed-root-reboots)

Reviewed logical volume creation passed on AArch64 and x86-64. The fixture
issued read-only and writable mapping requests through the installed admin
command, denied an ordinary account, refused a changed review and occupied
slots, checked the audit results, and compared the backing disk bytes.
[Reviewed mapping fixture](../tests/storage-volumes/managed-map/README.md)

Reviewed growth and removal also passed on both architectures. Each guest
checked administrator authorization, successful and failed audit outcomes,
refusal of altered boot identity and stale mapping state even after slot reuse,
and unchanged backing disk bytes. The full storage host runner passed its
three test files with AddressSanitizer and UndefinedBehaviorSanitizer.
[Reviewed volume verification](../tests/storage-volumes/managed-map/README.md#reviewed-growth-and-removal)

The fleet fixture exercised pinned SSH options, a real host PTY, exact review
matching and read-only recovery audit after a simulated ambiguous apply. It
used local SSH stand-ins for target operations. [Fleet verification](fleet-deployment.md)

The packaged fleet fixture passed on AArch64 and x86-64. Each run staged
the lock through SFTP and applied signed packages through SSH and an
administrator PTY on two disposable targets.
It checked independent audit results and refusal of a wrong host key,
administrator password and modified lock. Each guest verified the payloads,
baseline package and audit attribution. [Packaged fleet verification](fleet-deployment.md#packaged-openssh-in-qemu)

## Release verification

Both ISO builders produced matching SHA-256 digests from two assemblies
with identical kernel, initramfs and pinned Limine bytes. The fixture varied
the input paths, file timestamps, time zone and clock, and checked the boot
catalogs. It used synthetic kernel and initramfs inputs.
[Fixed-input assembly verification](reproducible-iso-assembly.md)

Both pinned Alpine minirootfs archives passed receipt and ISO manifest
fixtures. The verifier reported regular files that still matched their
archive path and bytes. An older compact AArch64 image verified against its
original inventory. [Base minirootfs verification](alpine-userland-provenance.md#base-minirootfs)

Both X11 overlay builds staged separate receipts for their Alpine 3.21 and
legacy GLX Alpine 3.20 inputs. The ISO fixtures checked original regular
paths and bytes, including attribution of the older `libGL` payload where
it replaced the newer one. [X11 and legacy GLX](alpine-userland-provenance.md#x11-and-legacy-glx)

The AArch64 Ruby runtime builder recorded its 17 Alpine APKs. A small ISO
fixture matched the included Ruby executable, excluded the replaced Rake
file, and produced the same manifest on repeat capture. Earlier manifests
also verified. [Ruby runtime qualification](alpine-userland-provenance.md#ruby-runtime)

The AArch64 Go builder recorded its nine Alpine APKs. A small ISO fixture
matched the included Go executable, excluded the replaced `gofmt`, and
verified the same manifest on repeat capture. [Go toolchain qualification](alpine-userland-provenance.md#go-toolchain)

The system update reviewer passed for both signed fixture architectures.
It checked the exact release tag and source commit, matched the whole ISO and
inventory to signed checksums, and reproduced the review fingerprint.
[System update review qualification](system-update-review.md#qualification)

The signing implementation in revision `41d61ddf7` passed the signature and
asset tampering controls and the local prepared-release fixture. The fixture
verified the AArch64 and x86-64 ISO checksums, rejected a modified detached
signature, and checked the bytes handed off to the simulated GitHub release.
It used a disposable Ed25519 key and removed its private half before
publication. The workspace is `~/.local/state/vinix/section18-release-signatures-final`.
The verified adjacent `.inventory.json` has SHA-256
`23339339aacd35b80bbbdc2baf7f5c335f4442f435603cf5768b658dd9e075dc`.

The five unsigned package and release-note cases also passed. The workspace
`~/.local/state/vinix/section18-release-unsigned-regression` has a verified
adjacent inventory with SHA-256
`c8625f13ec91476d8d41ea6d7d6228dc14137b2565f3929485acd581c5688c3b`.
