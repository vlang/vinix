# Remote work, administration and observability

This records the implementation and qualification for [roadmap section 18](../roadmap.md#18-remote-work-administration-and-system-observability).

| Area | Available workflow | Remaining qualification or implementation |
| --- | --- | --- |
| Remote desktop | An ordinary desktop account can approve a single, view-only RFB viewer over SSH. The compositor revokes sharing on lock, blanking and exit. [Screen sharing](remote-screen-sharing.md) | Interactive remote control and authorized clipboard, file and device redirection. Full graphical consent and lock over a live SSH tunnel need a guest workflow check. |
| Organization administration | Pin an OpenSSH user CA, bind exact certificate principals to local accounts, and revoke enrollment. Review and apply local resolver mappings. The existing signed package workflow supports reviewed deployment and policy changes over SSH. [Organization SSH](remote-organization.md), [managed hosts](managed-hosts.md) | Live directory integration, automatic certificate lifecycle, complete managed network profiles and fleet deployment orchestration. |
| Process observability | Activity Monitor shows cgroup membership and a bounded history of CPU, GPU, memory, network payload and event wakeups. Privilege-filtered kernel records capture final counters by process identity after exit. [Activity Monitor qualification](../tests/activity-monitor/README.md) | Per-process energy, physical wakeup attribution, persistent system-wide history, and physical GPU validation of the new workflow. |
| System diagnostics | Private, bounded JSON Lines journals record graphical boot, supervised service exits, and timeouts. An export contains aggregate event counts. [System diagnostics](system-diagnostics.md) | General application hang detection, stack/core reports and broader system log coverage. |
| Administration | `vinix-admin help` exposes session service status, accounts, storage, networking, package updates, application policy and diagnostics. It uses the installed tools and their existing authentication and audit boundaries. [Administration commands](administration.md) | Unified service lifecycle and storage writes, and in-place system updates. |
| Releases | Stable and preview channels, deterministic inventories of final ISO contents, source and license evidence, migration guidance and a maintenance policy. [Release management](release-management.md) | Complete per-package provenance, byte-identical ISO builds and project release signatures. |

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
