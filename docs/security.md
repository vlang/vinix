# Privileged operation policy

Vinix uses a small part of [SBP's selector-based design](https://github.com/okTurtles/sbp): privileged operations have stable, human-readable `domain/action` names. The kernel's [policy](../kernel/security/policy.v) lists the selectors it recognizes and denies unknown selectors. Syscall handlers check permission before reading userspace arguments or changing system state.

| Selector | Syscall operations | Current rule |
| --- | --- | --- |
| `filesystem/mount` | `mount` | Effective UID 0 and `CAP_SYS_ADMIN` |
| `filesystem/unmount` | `umount2` | Effective UID 0 and `CAP_SYS_ADMIN` |
| `system/hostname/set` | `sethostname` | Effective UID 0 and `CAP_SYS_ADMIN` |
| `system/domainname/set` | `setdomainname` | Effective UID 0 and `CAP_SYS_ADMIN` |
| `system/reboot` | `reboot` | Effective UID 0 and `CAP_SYS_BOOT` |
| `system/clock/set` | `settimeofday`, `clock_settime`, `adjtimex` | Effective UID 0 and `CAP_SYS_TIME` |
| `system/securelevel/set` | `/proc/sys/kernel/securelevel` writes | Effective UID 0 and `CAP_SYS_ADMIN` in the initial user namespace; cannot lower the boot floor |
| `system/seat/set` | `/proc/sys/kernel/seat_session` writes | Effective UID 0 and `CAP_SYS_ADMIN` in the initial user namespace |

Host selectors also require trusted mandatory domain 0. The rule applies to
both architecture ABIs where those operations exist. A denied call returns `EPERM`. The AArch64 syscall smoke test checks full and effective-only privilege drops, invalid userspace pointers, authorized calls with a nonzero real UID, and unchanged host and domain names after denials.

`tests/security-policy/run.sh` exercises the production allowlist with a controlled credential source, including unknown selectors presented by an effective-root caller and a root caller whose capability was dropped, as a container runtime does.

For `mount` and `umount2`, authorization precedes all argument reads. Authorized calls copy the source, target, and filesystem type from userspace into bounded kernel-owned strings, checking each mapped page and requiring a NUL byte within 4096 bytes. Invalid pointers return `EFAULT`; unterminated strings return `ENAMETOOLONG`. A NULL source or target is an invalid pointer. The filesystem type may be NULL, as on Linux, for a remount, bind, move, or propagation change. This keeps a root caller's bad pointer from becoming an unchecked kernel dereference.

Both architectures map mount and unmount directly to the shared VFS syscall handlers. Kernel boot and storage code uses `mount_at_root()` with kernel-created arguments; it is not a userspace entry path.

For an authorized caller, `umount2` detaches the mount at its target, and returns `EINVAL` when nothing is mounted there.

This policy is a starting point for more specific permissions, not an isolation boundary between processes that still run as root. Init and what it starts run with UID 0 and every capability; the capability sets are what let a container runtime take some of them away, and a [session](accounts.md#sessions) gives all of them up. There are no per-process selector grants. Applications that drop their credentials cannot perform the listed operations. The policy does not install or use the JavaScript SBP runtime in the kernel.

Every decision on a selector, allowed or refused, is [recorded](#security-decisions) with who asked.

## Accounts and sessions

[`docs/accounts.md`](accounts.md) describes users and groups, the
authentication service through which an account gets something done as
root, sessions that are not root's, logins the kernel knows, and the seat:
which login session the display and the input devices belong to.

## Desktop selector worlds

The desktop compositor has a separate selector boundary for pointer actions. It records whether each hit target came from compositor UI or a decoded application tree. The compositor interprets its own selectors only for compositor targets; application selectors are opaque and are routed to the app window under the pointer through that app's RPC pipe. An app can use any action name, including one that resembles a window or Start-menu command, without gaining that command. This is a per-application dynamic fallback similar to SBP's star selector, not a shared global selector registry. The optional `vinix-desktop --trace-selectors` switch logs routed pointer selectors with their world for runtime inspection.

The compositor has narrow, explicit bridges to the Files context menu and Capture service. Other application selectors do not trigger desktop commands. This boundary applies to desktop UI actions; it does not mediate arbitrary system calls or provide per-process capabilities.

## Session selector filters

The session broker uses a pure V [constant selector registry](../desktop/sessioncore/selectors.v),
adapting SBP's domain locks and layered deny filters. Its application and
compositor domains are fixed at compilation: requests cannot register, replace,
unregister or retrieve handlers. Unknown names, wildcard names and invalid
argument counts are rejected. Existing wire command names remain compatible;
canonical `application/...` and `compositor/...` names identify domain and
clipboard policy denials in broker diagnostics without logging arguments.

An exact-key map finds the authorization rule. After authorization and bounded
decoding, a private fixed table maps the operation directly to its typed handler;
there is no second chain of operation comparisons. Tests check that every
operation has exactly one rule and one handler at its corresponding table index.

Every request passes the global same-account peer identity check, the domain's
compositor requirement when applicable, and current selector-specific privacy
checks before argument values are decoded or handlers run. A more specific
filter cannot override a denial. The broker supplies caller identity from kernel
peer credentials; UID 0 has no special bypass. Compositor authority comes only
from the private socket pair created before the compositor launches the broker.
Public requests never receive that authority, even when their PID and UID equal
the compositor's. This includes `attach`, which only confirms private access,
and clipboard offers, which require the private connection to publish directly.
Queued application actions still require the compositor's existing gesture and
Settings ownership checks when consumed.

At startup the broker validates the inherited stream's same-account parent peer
and sets close-on-exec before launching services. The compositor's endpoint is
also close-on-exec and is never published in the environment or filesystem.
Only the broker's descriptor number crosses its startup arguments; no secret is
passed on a command line. The private startup-ready frame keeps initialization
asynchronous without timing out a request before the broker is listening.
Public attachment cannot race for ownership, and PID reuse does not recreate
possession of the connection. EOF, transport failure or
a partial-frame timeout retires the connection and starts orderly broker/service
shutdown. A new compositor must launch a new broker with a fresh socket pair;
there is no public reconnect or takeover operation. The capability assumes the
OS protects process memory and file descriptors from other applications.

Disabling application clipboard access blocks offers, requests, grant retrieval,
grant creation, promotion and reads, including reads using an already issued
token. A successful `policy.set` also clears offers, clipboard contents, history
and grants when access is disabled; enabling it again does not restore old
tokens. Disabling history alone clears retained history while preserving the
current copy. These checks protect the broker API; they do not add general IPC
mediation or isolate arbitrary code running inside the broker process.

Run `V=/path/to/v v run desktop/tools/test-session-selectors.v` for the selector
rules and allocation checks. The latter measures 1,000 iterations through
successful lookup and every denial layer with `-gc none -manualfree` and heap
tracking. The session integration suite also checks denial before decoding and
clipboard token revocation through the real broker socket.

The service integration suite also checks public denials before and after a
trusted attach with identical PID/UID credentials, application exec isolation,
connection-loss shutdown, and fresh-capability restart. PID-based owner tags
still identify application clipboard offers and dialog requests; they no longer
grant the compositor domain.

`V=/path/to/v v run desktop/tools/test-services.v` additionally measures the
production receive/authorize/decode/log/reply path over Unix socket pairs. The
rejection regression sends 1,200 requests, including malformed encoded arguments,
and requires zero retained bytes with `-gc none -manualfree -d track_heap`.
Logging prints error messages directly, releases owned errors after use, and
preserves shared selector denials; interpolating an error would allocate again.

## Authenticated UEFI images

[`tools/verified-boot`](../tools/verified-boot/README.md) builds a Limine 12.9
UEFI boot tree using an administrator-supplied signing key and certificate.
The configuration hash is embedded in the loader before its PE signature is
made. That configuration pins the command line, kernel, initramfs overlays and
optional device tree. Firmware Secure Boot must be enabled and trust the
signing certificate for the loader itself to be authenticated. Verification
uses a trusted certificate supplied separately from the image.

The default profile starts from the authenticated initramfs; the resulting
tmpfs is writable at runtime. The optional
[`verified block root`](../tools/verified-root/README.md) profile pins an exact
device, data-block count and SHA-256 Merkle root in the signed command line.
The kernel verifies each block and its complete hash path before returning
the same verified bytes, using the headerless, unsalted dm-verity v1 format.
Short reads or mismatches fail with `EIO`. Malformed or conflicting root
policy, unavailable storage or a failed root mount stops boot without falling
back to an archive or ordinary disk root.

The ext2 view remains read-only through descriptors, bind mounts, second
mounts and remounts; writes are refused before changing its coherent cache.
Verified cached bytes may remain readable after backing storage changes;
subsequent storage reads are verified again. `/dev`, `/proc` and `/sys` are
kernel mounts, and `/tmp`, `/run` and optional `/var` and `/root` use writable
RAM outside that integrity boundary. The bootstrap archives do not overwrite
the verified root. Writable authenticated storage, antirollback and attestation
remain separate work.

The normal image builders remain development paths, and unsigned mode
explicitly reports that boot is unauthenticated. Apple m1n1 and BIOS boot are
outside this UEFI trust chain. Key enrollment, revocation and protection of the
signing infrastructure remain deployment choices.

## Application confinement

[`vinix-sandbox`](../tools/sandbox/README.md) launches a command only after
installing its required restrictions. It sets `no_new_privs`, drops capability
sets and privileged identities, restricts inherited descriptors/environment,
locks explicitly unveiled paths, and installs pledge exec promises. Setup
failure prevents execution. Filesystem and syscall permissions are explicit;
the launcher does not silently retry an unconfined command.

The native calculator applies a smaller profile after loading its initial
model: anonymous credentials, no capabilities or privilege gains, an empty
locked filesystem view, and the `stdio` promise. Its existing compositor RPC
descriptors remain available. Startup fails if any restriction cannot be
installed. Other application profiles need their own measured access needs;
the privileged compositor and general Files/Settings applications do not gain
this calculator profile. These application restrictions also apply when a
launcher installs mandatory filesystem policy.

## Mandatory filesystem domains

[`vinix-mac`](../tools/security-mac/README.md) configures a fixed matrix of
15 confined domains and 32 object types. Inode labels use the `security.vinix`
xattr; anonymous pipes/sockets, devices and other kernel resources have fixed
types. Policy and manual labels become immutable after sealing. Installation
requires trusted domain 0, effective root, `CAP_MAC_ADMIN` and the initial user
namespace. A single-threaded launcher can activate a confined domain only on
successful exec after sealing; fork and subsequent exec retain it.

Mandatory checks precede discretionary capability grants and apply to path
operations, inherited or transferred descriptors, metadata, positioned I/O,
file transfers, ioctls and file-backed mappings. Mapping ceilings prevent
later `mprotect` changes from adding denied execution or shared writes. New
files inherit the parent type before publication. The executable loader also
checks interpreters in the destination domain. Root capabilities do not bypass
cross-domain memory inspection, signals, resource limits or scheduling controls.
Confined domains cannot administer host policy, make device nodes or access
raw block storage.

This is an initial filesystem and process-domain policy. Network policy,
general IPC mediation, information-flow control, a policy language and a
persistent MAC audit stream remain work ahead. Boot starts in trusted domain 0;
production launchers must install and seal the intended policy. Public process
metadata remains readable when its kernel-resource type is granted. Integrity of
persisted labels depends on the authenticated root and deployment trust chain.

## Durable selected seccomp records

The kernel retains 128 selected seccomp decisions in its bounded allocation-free
producer ring. `/proc/security_audit` requires trusted domain 0,
initial-user-namespace effective root and `CAP_AUDIT_READ` on every read. Its
header includes a stable 128-bit
boot identity to distinguish sequence domains across collector restarts.
That identifier is not an authentication token.

[`vinix-security-audit`](../tools/security-audit/README.md) collects snapshots
into a root-owned append log, fsyncs changed batches, records delayed syscall
completions separately, and reports exact missing sequence ranges. It refuses
unsafe log ownership, writable ancestors, symlinks and hardlinks. Userland and
desktop builds package both utilities, including compact and cached desktop
roots. Desktop init starts the collector supervisor before applications.
Logs survive reboot when `/var/log` is backed by
persistent storage. An initramfs-only root has volatile logs.

The ring can overwrite events before collection; persistence does not make it
lossless. Privileged software can alter the local log. Linux's audit ABI and
remote tamper-resistant collection remain separate work.

## Security decisions

A second ring holds what the kernel itself decided, not what a filter asked
to have recorded: every privileged operation above, a mandatory domain
refused an object, a device of the seat refused, a login beginning, the seat
changing hands, and refused identity changes, signals to other accounts'
processes, low ports and hard links -- and what trusted services report of
their own decisions, which the authentication service does for every one.
Each record names the process, its ids, and the login it belongs to, which
no later change of ids alters.

[`vinix-security-events`](../tools/security-events/README.md) keeps the
stream in an append log synced before a record counts as kept, writes a gap
as a gap with its exact numbers, and sets logs aside and deletes them by
three settings an administrator can read. The same page lists what is not
recorded -- ordinary permission failures, pledge and unveil violations and
what a confined domain was allowed. Administrators can inspect collection
progress and flush the latest snapshot through `vinix-admin services`.
Desktop boot starts continuous collection on the packaged image.

## x86 speculation controls

The kernel uses external retpolines for compiler and handwritten dispatches,
fences entry and return paths, and overwrites the return predictor on user
entry and thread restore. Each CPU selects only advertised Intel or AMD
controls: legacy or enhanced IBRS, IBPB, STIBP, SSBD, supervisor BHI and RRSBA
protection, and supported late VERW buffer clearing. An actual thread switch
marks IBPB pending until that CPU next returns to userspace; an ordinary
syscall by the same thread does not request another flush. Applications
cannot turn these controls off.

[`tests/cpu-mitigations`](../tests/cpu-mitigations/README.md) checks the active
capability/MSR decisions, exact assembly, linked thunks and guest compatibility.
See [the mitigation contract](x86-cpu-mitigations.md) for coverage and remaining
scope. KPTI, model-specific return and sampling coverage, software BHI sequences,
VMX/idle/NMI windows, lifecycle re-evaluation and physical hardware effects
remain unverified or unimplemented. See [Intel's enumeration](https://www.intel.com/content/www/us/en/developer/articles/technical/software-security-guidance/technical-documentation/cpuid-enumeration-and-architectural-msrs.html)
and [Linux's mitigation guidance](https://docs.kernel.org/admin-guide/hw-vuln/spectre.html)
for the hardware distinctions.

## ARM pointer authentication and branch target identification

Neither is used. The AArch64 kernel is built without
`-mbranch-protection`, does not turn on the pointer authentication keys or
BTI for itself, and does not offer them to programs: the hardware
capability bits for both are never set, an EL0 read of the ID registers
does not show them, there are no per-process keys, and `mmap` has no
`PROT_BTI`. A program built with pointer authentication still runs -- its
instructions are in the space that does nothing on a processor without the
feature enabled -- and is exactly as protected as one built without.

What that leaves: on AArch64 a corrupted return address or function pointer
is not caught by the processor, in the kernel or in a program. What stands
in the way is what is there on both architectures -- the kernel's stack
protector, kernel text and read-only data that cannot be written, signed
signal frames, address-space randomisation, and for programs whatever they
were built with ([`docs/openbsd-security.md`](openbsd-security.md)). The M1
has pointer authentication and not BTI; nothing here has been tried on it.

Turning them on needs keys made at exec and switched with the thread, the
capability bits, `PROT_BTI` and the guarded-page attribute, a kernel built
with branch protection, and a decision about Apple's processors under a
hypervisor. None of it is started.

[`tests/verified-root`](../tools/verified-root/README.md#validation-and-limits)
checks the authenticated root and read-only mapping lifetimes;
[`tests/security-mac`](../tests/security-mac/README.md) checks the mandatory
policy, retained descriptors, executable loaders and process controls. These
complement the existing OpenBSD security regressions on both architectures.

Vinix remains pre-alpha. These tested mechanisms narrow specific gaps; they
do not establish security parity with a maintained, well-configured Linux
system or prove every kernel and application path secure.
