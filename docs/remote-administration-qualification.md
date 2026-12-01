# Remote work, administration and observability

This records the implementation and qualification for [roadmap section 18](../roadmap.md#18-remote-work-administration-and-system-observability).

| Area | Available workflow | Remaining qualification or implementation |
| --- | --- | --- |
| Remote desktop | An ordinary desktop account can approve one RFB viewer over SSH and can separately allow app and window control. Physical input returns the connection to view-only. In view-only mode the local user can consent to one-shot Latin-1 clipboard text transfers. Lock, blanking and exit revoke the share. [Screen sharing](remote-screen-sharing.md) | File and device redirection, and an end-to-end check from a separate machine with a third-party viewer. |
| Organization administration | Pin an OpenSSH user CA, bind exact certificate principals to local accounts, and revoke enrollment. Review and apply local resolver mappings. The existing signed package workflow supports reviewed deployment and policy changes over SSH. [Organization SSH](remote-organization.md), [managed hosts](managed-hosts.md) | Live directory integration, automatic certificate lifecycle, complete managed network profiles and fleet deployment orchestration. |
| Process observability | Activity Monitor shows cgroup membership and a bounded history of CPU, GPU, memory, network payload and event wakeups. Privilege-filtered kernel records capture final counters by process identity after exit. [Activity Monitor qualification](../tests/activity-monitor/README.md) | Per-process energy, physical wakeup attribution, persistent system-wide history, and physical GPU validation of the new workflow. |
| System diagnostics | Private, bounded JSON Lines journals cover graphical boot, supervised service exits and timeouts, and native GUI app crashes and response deadlines. An export contains aggregate event counts. `vinix-diagnostics inspect` samples scheduling state, thread count and a syscall number for an authorized process or thread. [System diagnostics](system-diagnostics.md) | Automated hang detection for hosted and unsupervised apps, stack and core reports, and broader system log coverage. |
| Administration | `vinix-admin help` exposes session service status and authenticated lifecycle control for user-managed services, plus accounts, storage, networking, package updates, application policy and diagnostics. `vinix-admin diagnostics inspect PID` uses the caller's process-inspection permissions. [Administration commands](administration.md) | System daemon lifecycle, unified storage writes and in-place system updates. |
| Releases | Stable and preview channels, deterministic inventories of final ISO contents, and byte matches to recorded Alpine APKs in the rebuilt network, toolchain and utility layers. The release driver can sign the asset checksums with an operator-supplied key. Release guidance covers migration and maintenance. [Release management](release-management.md), [Alpine userland provenance](alpine-userland-provenance.md) | Provenance for remaining package layers, byte-identical ISO builds and enrollment of a trusted project release signing key. |

## Remote desktop and diagnostics verification

The packaged OpenSSH and RFB transport fixture passed on AArch64 and x86-64.
It checked cross-account socket denial, silence before local consent,
framebuffer delivery, a remote key event and EOF after stopping the share.
On AArch64, the graphical QEMU replay also checked local consent in the
desktop UI, a composed frame over SSH, and Super+L returning to the greeter
and disconnecting the viewer, using the desktop build from `f2cfd1d2e`.
Separate compositor and guest fixtures exercised one-shot clipboard consent,
sensitive local paste and transfer revocation. [OpenSSH fixture](../tests/remote-screen-sharing/ssh/README.md) · [Clipboard verification](remote-screen-sharing.md#verification)

The diagnostics and process-inspection guest scenarios passed on both
architectures. They checked an authorized pipe-blocked process and thread,
a stopped process, and refusal for an exited, foreign-owned or non-dumpable
task. The snapshot and aggregate export checks verified their respective
privacy boundaries. [Diagnostic verification](system-diagnostics.md#verification)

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

## Signed release verification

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
