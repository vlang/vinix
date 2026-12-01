# Remote work, administration and observability

This records the implementation and qualification for [roadmap section 18](../roadmap.md#18-remote-work-administration-and-system-observability).

| Area | Available workflow | Remaining qualification or implementation |
| --- | --- | --- |
| Remote desktop | An ordinary desktop account can approve one RFB viewer over SSH and can separately allow app and window control. Physical input returns the connection to view-only. Lock, blanking and exit revoke the share. [Screen sharing](remote-screen-sharing.md) | Authorized clipboard, file and device redirection. Full graphical consent and lock over a live SSH tunnel need a guest workflow check. |
| Organization administration | Pin an OpenSSH user CA, bind exact certificate principals to local accounts, and revoke enrollment. Review and apply local resolver mappings. The existing signed package workflow supports reviewed deployment and policy changes over SSH. [Organization SSH](remote-organization.md), [managed hosts](managed-hosts.md) | Live directory integration, automatic certificate lifecycle, complete managed network profiles and fleet deployment orchestration. |
| Process observability | Activity Monitor shows cgroup membership and a bounded history of CPU, GPU, memory, network payload and event wakeups. Privilege-filtered kernel records capture final counters by process identity after exit. [Activity Monitor qualification](../tests/activity-monitor/README.md) | Per-process energy, physical wakeup attribution, persistent system-wide history, and physical GPU validation of the new workflow. |
| System diagnostics | Private, bounded JSON Lines journals cover graphical boot, supervised service exits and timeouts, and native GUI app crashes and response deadlines. An export contains aggregate event counts. [System diagnostics](system-diagnostics.md) | Hang diagnosis for hosted and unsupervised apps, stack/core reports and broader system log coverage. |
| Administration | `vinix-admin help` exposes session service status and authenticated lifecycle control for user-managed services, plus accounts, storage, networking, package updates, application policy and diagnostics. [Administration commands](administration.md) | System daemon lifecycle, unified storage writes and in-place system updates. |
| Releases | Stable and preview channels, deterministic inventories of final ISO contents, and byte matches to recorded Alpine APKs in the rebuilt network-tools layer. Release guidance covers migration and maintenance. [Release management](release-management.md) | Provenance for remaining package layers, byte-identical ISO builds and project release signatures. |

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
