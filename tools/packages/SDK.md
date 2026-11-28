# Application SDK 1

The public boundary is format-1 repositories/manifests, `vinix-package` commands
and versioned JSON, and the isolated launch contract below. Publishers do not
link desktop internals or write the database. Breaking changes require a new
`format`/`sdk` value; unknown versions are rejected. This does not freeze kernel,
Apple or internal compositor interfaces.

Call `vinix-package capabilities` to discover accepted package, application SDK,
native window and deployment versions before choosing an interface. The command
always emits JSON, reads no configuration and changes no package state. Match
versions by exact membership; compatibility still requires ordinary package,
architecture, policy and signature admission. The
[discovery contract](CAPABILITIES.md) includes a bounded V decoder, ownership
rules and qualification evidence. Runtime availability and publisher trust are
separate from interface support.

Installed `state.json` files are service-generated records, rather than publisher
templates. Every state envelope field is required; duplicate/unknown nested
fields, invalid provenance, orphaned packages and inconsistent runtime/root
closures are rejected. Generation names are canonical positive u64 values and
rollback links name earlier generations. Collection validates retained metadata
and admits regular-file leases before removal. Applications and publishers must
use the service instead of writing this state. See
[state validation qualification](../../tests/packages/state-validation-check.md).

Stored provenance and every nested manifest, dependency and payload declaration
must also be complete. False proprietary/firmware/executable flags, empty lists
and dependency bounds, and SDK values are explicit; null or coerced values do
not supply defaults. `window_protocol` remains optional at zero for format-1
compatibility. Canonical writer bytes are unchanged. Restore damaged records
from trusted retained state while holding the writer lock or stopping package
workers; do not reconstruct omitted declarations by guessing defaults. See
[stored-state schema qualification](../../tests/packages/state-schema-check.md).

Collection checks obsolete-generation leases with a bounded descriptor pair,
then reopens the same directory/lease identities and relocks before removal.
The writer lock excludes new launch admission throughout both phases; an already
admitted holder that becomes busy remains protected. See
[descriptor-limit qualification](../../tests/packages/collection-limit-check.md).

Collection also captures the generation parent identity and validates obsolete
roots as ordinary administrator-owned directories on that filesystem, without
write access for other accounts. Every root/lease passes preflight before any
stage, generation or cache removal. Removal inventories directories and reopens
components relative to captured descriptors without following aliases; it unlinks
leaf names without opening special files or changing hard-link targets. The named
lease remains until all other generation contents are retired. Earlier failures
can be retried after trusted entries are restored. If the final empty-directory
removal fails after lease unlink, inspect storage and restore an empty regular
lease under the writer lock before retrying. See
[collection retirement qualification](../../tests/packages/collection-retirement-check.md).

`Service.collect()` owns its loaded configuration and state-directory path for
the duration of the writer lock and retires them on success or refusal.
`collect(config, directory)` borrows both arguments. Cache enumeration names,
partial-digest scratch, removal/flush paths and failed-removal diagnostics have
explicit lifetimes under `-gc none -manualfree`; callers retire returned errors.
Collection still preserves active/rollback payload objects, busy generation
leases and unrecognized cache names. It does not authenticate a catalog or
rewrite retained metadata. See [complete request qualification](../../tests/packages/collection-request-check.md).

`cleanup-review` returns a format-1 `CleanupReview` with `architecture`, current
`generation`, retained `previous`, `fingerprint` and an ascending unique
`generations` list (at most 4096 IDs). Both retained IDs are excluded, as are busy
leases. A fresh image can return an empty review without creating package state.
`cleanup-apply FINGERPRINT` rechecks configuration, both states, the complete
eligible set and captured parent/root/lease identities under the writer lock.
Stale approvals refuse before removal. All directory inventories are admitted
before deleting the first target; later filesystem failures may leave partial
cleanup and require a new review. Cached objects, partial downloads, unpublished
stages and personal data are retained. This reviewed operation is available to
Software through `packages-change`; raw `gc` is excluded from that transport.
No publisher refresh, catalog authentication or permission/license admission is
needed for cleanup. See [qualification](../../tests/packages/reviewed-cleanup-check.md).

Software can stop and reap an unaccepted `cleanup-review` worker with Stop,
Cancel or Escape. Partial and complete-before-exit output and the confirmation
fingerprint are discarded; a fresh successful review is required to confirm.
Compact windows retain Back, reload, status and failure access, with no deletion
confirmation. Full-view resizing preserves the first visible generation. An
approved `cleanup-apply` keeps its administrator authorization and close guard;
navigation cannot interrupt it. Stopping or failing its subsequent review reload
preserves the completed cleanup result until a successful read displays it.
Service arguments, authorization, fingerprint and deletion semantics are unchanged.
See [navigation checks](../../tests/packages/software-cleanup-navigation-check.md).

State readers, writers and launch admission require ordinary regular lock/lease
files. Opens and advisory lock acquisition refuse malformed or busy entries
without waiting on FIFOs or exclusive holders. Read-only requests require the
state lock whenever active state, a catalog or trust history exists; a fresh
image can still report empty status without creating state. Invalid entries are
retained for administrator recovery. See
[coordination qualification](../../tests/packages/coordination-check.md).

Transactions admit the complete generation before recursive flushing, before
exclusive publication and after the final activation progress callback. Only
declared payloads, generated launchers, exact state bytes and an empty read-only
lease are allowed. Ordinary entries, ownership, single-link files and canonical
final modes are required. Cleanup removes an unpublished stage only while its
captured directory identity is still valid. Replacements are retained with a
diagnostic. Published failures preserve the active pointer and report the retained generation path;
retry builds a fresh generation. Rollback checks the same complete tree and
captured state bytes after progress, preserving format-1 whitespace compatibility.
See [generation admission qualification](../../tests/packages/generation-admission-check.md).

Verify, unchanged-manifest repair discovery and launch also admit each installed
package's complete `apps/ID` namespace. Only declared regular single-link files
and the directories implied by their paths are permitted. Directories use 0755;
files retain their signed executable/data modes. Ownership follows the captured
state administrator, including when an ordinary account reads root-owned
generations. Package paths are opened without following aliases and remain on
the generation filesystem. Launch checks its application/runtime/dependency
closure before preparing private data or executing a program. Repair stages a
fresh authenticated generation without mutating damaged installed entries.
Invalid state parents outside the generation require administrator restoration.
See [installed namespace qualification](../../tests/packages/installed-namespace-check.md).

Transactions and `gc` capture all abandoned stage roots before retiring any of
them. Aliases, special roots, foreign ownership/filesystems and roots writable
by other accounts refuse recovery. Cleanup checks captured directory identities,
walks components without following links and unlinks leaf entries relative to
captured directories. Incomplete metadata and missing leases are permitted in
unpublished stages. Nested aliases and FIFOs are unlinked without traversal or
opening. Unreadable or changed directories remain for inspection; restore trusted
entries while holding the writer lock or stopping package workers before retrying.
See [stage recovery qualification](../../tests/packages/stage-recovery-check.md).

Disk preflight converts `statvfs.f_bavail` using its fundamental allocation size
`f_frsize`, independently of the preferred I/O size. Zero allocation units and
u64 multiplication overflow fail with the filesystem path in the diagnostic.
Transactions, offline mirrors and publisher/catalog tools share this calculation.
See [space qualification](../../tests/packages/space-check.md).

Removal review and activation estimate downloads only for payloads without a
verified active-generation source or verified cached object. They always budget
the new staged generation, overhead and the configured reserve. Activation
recomputes under the writer lock, then verifies each copied payload; corruption
after review/preflight cannot authorize modified bytes. Install/upgrade/deploy
and the public `estimate_space` retain their cache/acquisition accounting. Size
and total arithmetic overflow is refused. See
[removal-space checks](../../tests/packages/removal-space-check.md).

## Administrator package transport

`vinix-package admin [--progress] [--offline] COMMAND ...` is the ordinary-account
client for authenticated package administration. The current account must be an
administrator and provide its own password through standard input (without echo
on a terminal). Software uses the same client with a masked, bounded password
screen; Enter/Approve submits and clears the credential, Escape/Cancel clears it
and retires the waiting unprivileged client. A submitted transaction must finish
before normal Software close. Forced client retirement closes its output stream
and leaves the approved worker to finish under the existing package journal.

The installed `packages-change` action is `auth = admin`, invokes only
`/usr/bin/vinix-package admin-authorize`, takes no caller arguments, and uses one
bounded input field. Its canonical format-1 request contains a fresh 128-bit
nonce and literal argument vector, at most 4,096 encoded bytes/69 arguments.
Unknown/duplicate keys and noncanonical transport are refused. Software accepts
single-line UTF-8 passwords, at most 256 bytes; the CLI reads a bounded single-line
secret. It is sent only to the authentication
service, separately from the action request. No password or authorization grant
is cached.

`pkgadmin.decode` returns an owned request; `Request.close()` releases its nonce
and argument strings/table and is repeatable. The bounded, nonrecursive reader
also retires partially decoded fields on refusal. Receipt construction and
validation release their SHA-256 context and scratch on every return. Canonical
bytes, 4,096-byte/69-argument limits and accepted command/status rules remain
unchanged; malformed envelopes receive bounded administrator-protocol
diagnostics. See [administrator envelope checks](../../tests/packages/admin-envelope-check.md).

`pkgadmin.run(arguments)` borrows the reviewed argument vector for a synchronous
call and owns its authentication frames, password input, nonce and listener.
Password scratch is explicitly erased on refusal; accepted input transfers to
an owned frame that wipes and frees it. Approval errors own their diagnostic
after the reply is retired, including service-provided refusal text. See
[administrator client checks](../../tests/packages/admin-client-check.md).

Allowed operations are `update`, `update-media`, reviewed `apply` for install/remove/upgrade/
repair/rollback, `repo-apply`, `deployment-apply`, `deployment-add-apply`,
`policy-apply`, `mirror-apply` and `mirror-deployment-apply`. Every operation
except refresh requires its exact 64-digit review fingerprint. The service
validates it again under the writer lock. IDs and absolute file/destination
paths are checked before authorization.
Raw install/remove/upgrade/repair/rollback, alternate roots, arbitrary executables,
publisher tooling, application launches and nested administration are refused.
Read-only review/status commands remain available directly to ordinary users.

The client listens at `/run/user/UID/pkg-NONCE.sock` in its existing private
0700 session runtime, with a 0600 socket. Runtime parents must be root-owned
directories without other-user write access; links are refused. Root connects
only to the authentication service's actual caller UID, and the client accepts
only a root peer. Authorization returns quickly after forking the worker into
its own session and clearing the inherited alarm. Transaction work is streamed
separately, so the authentication service's action output/time limits apply only
to approval. No long-lived privileged daemon, setuid executable, writable job
spool or caller-selected root executable is added.

The worker preserves standard progress frames and sends a final receipt binding
nonce, canonical request SHA-256 and exit code. The client requires that receipt
and EOF; mismatched/trailing/incomplete output is failure. Nonprotocol diagnostic
lines over 16 KiB are omitted with an explicit notice; progress/receipt lines
retain their strict bounds. A disconnect never becomes reported success. Check
package state and obtain a fresh review before retrying an uncertain outcome.
Authentication audit records approval by the real account; the worker's receipt
reports the package operation's result. Repository trust application and its
following refresh are separate approvals and retain their existing diagnostics.

The package stage installs the action while preserving existing administrator
overrides. Missing authentication service/action, non-administrator accounts,
bad/throttled passwords, private-runtime/peer failures and stale reviews reach
Software. [Administrator qualification](../../tests/packages/admin-check.md)
covers real signed ordinary-account workflows on both target architectures and
the actual Software prompt/progress/credential-retirement code.

## Release image configuration

`tools/packages/stage.v --arch ARCH --staging ROOT --config FILE` initializes a
fresh image with the release builder's reviewed format-1 `Config`. The existing
desktop/security staging path also reads `VINIX_PACKAGE_IMAGE_CONFIG`; an explicit
`--config` wins. Use an absolute source path. The desktop image cache key includes
both that selection and the source contents.

A paired ISO build can select package inputs independently. Append `_AARCH64`
or `_X86_64` to `VINIX_PACKAGE_IMAGE_CONFIG`, `VINIX_PACKAGE_IMAGE_REPOSITORIES`
or `VINIX_PACKAGE_IMAGE_APPLICATIONS` to supply an absolute path for that
target. The stager uses a nonempty target setting ahead of the shared setting.
Explicit stager options have the highest precedence. For example, a signed bundle
with both architectures can be shared across two reviewed configurations and
application locks.

```sh
VINIX_PACKAGE_IMAGE_CONFIG_AARCH64=/release/aarch64/config.json \
VINIX_PACKAGE_IMAGE_CONFIG_X86_64=/release/x86_64/config.json \
VINIX_PACKAGE_IMAGE_REPOSITORIES=/release/signed-repositories \
VINIX_PACKAGE_IMAGE_APPLICATIONS_AARCH64=/release/aarch64/applications.json \
VINIX_PACKAGE_IMAGE_APPLICATIONS_X86_64=/release/x86_64/applications.json \
./scripts/deploy-iso.sh --no-publish
```

The document uses the normal `architecture`, `repositories` (`id`, `url`,
`public_key`), `policy` and `launch_user` fields. Defaults are the existing
format-1 defaults; proprietary-license acceptance and firmware permission require
explicit policy entries. Review the exact public keys through your release's
trusted channel. New publisher keys must be canonical non-identity Ed25519
prime-order points. No key, repository, license acceptance or firmware permission
is supplied automatically. A selected launch account must be provisioned by the
image's account setup before application launch.

Staging captures one bounded regular input before compilation and holds its
validated canonical bytes until publication. Changed/deleted input cannot alter
that prepared configuration. The target architecture must match. Image roots and
configuration parents must be ordinary controlled directories. Publication opens
each configuration directory relative to the captured image root and refuses
aliases, shared write access or a replaced directory. It rechecks for retained
package state before creating trust. A flushed private temporary is published
with an exclusive atomic rename to a 0644 new file. Concurrently created
configuration is preserved.

Existing valid configuration is retained byte-for-byte and the release input is
ignored, including when that input is absent. Invalid or wrong-architecture
existing configuration refuses; it is never repaired by staging. A missing config
beside nonempty package state also refuses, so staging cannot reset retained trust
or policy. Restore that installation's trusted configuration instead. Package
state is never initialized or cleared by this operation.

V image builders can call `pkgcore.prepare_image_configuration(root, architecture,
source)` before compiling tools, then `plan.publish()` after successful staging.
It returns true only for a newly published configuration. Call `plan.close()`
after use; close is repeatable. Keep ancestor directories controlled throughout
the build. Staging updates other tool files individually and does not make the
whole image build transactional; publish the completed image only after success.

Tool compilation now uses a captured, exclusive mode-0700 workspace with random
names. All three static target executables are validated and captured before
any existing tool is replaced. Each must be an owned, ordinary single-link file
of at most 64 MiB. Publication checks the complete temporary-output disk budget,
opens controlled image parents without directory aliases on the image filesystem,
and flushes mode-0755 private temporaries before atomic per-file renames.
Existing `.new` entries are preserved. Compiler/validation failures preserve prior
tools; a later publication/flush failure reports incomplete staging and any saved
tool. Retrying a full build remains necessary before distribution. See
[tool staging qualification](../../tests/packages/image-tools-check.md).

Custom V image builders may use `configuration.prepare_tool_build()`, obtain an
owned workspace path with `build.directory()!`, and call `build.check()!` before
and after every compiler invocation. Write `vinix-package`, `vinix-session` and
`vinix-linux-runner` there, then call `build.publish()!` and checked
`build.retire()!`. Close on every path with `build.close()`; retirement and close
are repeatable. On compilation/publication refusal, return `build.failure(err)`
to combine the primary error with cleanup diagnostics and release the plan.

The stager also captures both required license notices and the package action
definitions before invoking compilers. These inputs must be ordinary controlled
single-link files of 1 byte to 64 KiB, reached without repository directory aliases.
Later source edits or removal do not change the captured bytes. Image integration
opens every destination directory component without following aliases, requires
controlled ownership and permissions on the image filesystem, and prepares every
notice/action file and launcher/registration link before publishing any of them.
Files use flushed mode-0644 temporaries; links use exclusive random temporary
names and atomic renames. Replacing a leaf alias never changes its target.
Existing action and application-registration overrides are retained, including
dangling aliases; an override appearing during publication refuses the build.
Before reporting success, the stager checks that every preserved override and
newly published integration entry still has the expected identity.
The Software launcher is atomically replaced. Existing controlled state-directory
permissions are retained, and no consumer package state is initialized.

Custom V builders can call `configuration.prepare_integration(repository)!`
before compilation, `integration.publish()!` after tool publication, and
`integration.close()` on every path. Close is repeatable. Publication failures
report an incomplete image build; previously saved entries remain saved, while
only matching owned temporaries are removed. Keep image ancestors controlled
throughout staging and distribute the image only after the entire build succeeds.
See [image integration qualification](../../tests/packages/image-integration-check.md).

After boot, the normal Refresh, review/install, updates, rollback and uninstall
flows use this configuration. Image seeding does not fetch catalogs or accept
unsigned metadata. See [qualification](../../tests/packages/image-configuration-check.md),
including real native applications maintained from a staged configuration without
guest-side trust-file edits. Production publisher selection and complete graphical
login/runtime acceptance remain release responsibilities.

`tests/packages/native-catalog-check.v --software` additionally exercises the
actual Software controller as ordinary administrator and standard accounts
against those staged services and real native applications. It requires headless
ui2 through `VINIX_PACKAGE_TEST_UI2`; see [the integration check](../../tests/packages/software-image-check.md).
Its UI trees and service transports are qualified separately from graphical
login, compositor presentation and foreign display/audio brokers.

The [ordinary-account session check](../../tests/packages/software-session-check.md)
adds native compositor execution, private readiness, broker peer checks and
external framebuffer acknowledgements on both architectures. The
[installed graphical Software check](../../tests/packages/software-graphical-check.md)
uses the production compositor and actual review/administrator dialogs to install
signed Counter and retain its private data across an installed-root reboot.
The [installed graphical maintenance check](../../tests/packages/software-maintenance-native-check.md)
adds visible refresh, update, rollback, uninstall and cache-only reinstall with
separate approvals on both architectures. Five independent complete proposals
preserve activation and approval state; two boots preserve private Counter data.
Its retained proof binds all frozen compositor inputs, screenshots and guest
shutdowns, with 50 altered-proof refusals per target.
These fixtures use their own publisher and account configuration; release builders
must still select reviewed production trust and catalogs. Graphical login,
foreign runtime services and broader device/crash acceptance remain open.

### Offline repository bundles in release images

Add `--repositories DIRECTORY` to the staging command, or set
`VINIX_PACKAGE_IMAGE_REPOSITORIES` to its absolute path in the desktop image
builder. The explicit option wins. With no input, staging retains its existing
configuration-only behavior. The desktop cache hashes the selected directory and
all its contents, including payload bytes; timestamp restoration cannot hide a
changed object.

The reviewed configuration must explicitly enroll each bundled publisher with
its ID and key at an HTTPS URL or at
`file:///usr/share/vinix-packages/repositories/ID`. Put its complete
`publish-release` export under `DIRECTORY/ID`, containing only `index.json`,
`index.sig` and `objects/HASH`. Include every configuration entry using the
fixed file prefix. HTTPS publishers can be included individually. Unconfigured
bundle entries refuse. Supply absolute paths to the builder. The fixed file
URLs refer to the target filesystem.

Inputs must be controlled by the builder: ordinary owned directories without
shared write access, release directories 0755, metadata/objects ordinary
single-link files 0644. Publisher workspaces, seeds, extra files, aliases and
special files refuse. Each bundled repository permits at most 16,384 distinct
objects. Index identity, signature, expiry, every advertised dependency/runtime
closure, payload sizes and hashes are checked. Every package in the full export
must pass the configured allowlist, version pins, permission, proprietary-license
and firmware policy. Supplying a bundle never accepts licenses, grants firmware
permission or invents a publisher key. Builders remain responsible for permission
to redistribute their selected payloads and notices.

Before compiling, staging captures the authenticated bytes in a private temporary
directory. Source changes or removal cannot redirect the capture. Both temporary
and destination space are checked with 64 MiB of build headroom, including the
two simultaneous copies when they share a filesystem. Staging holds the
destination ancestor used for the space check and opens any remaining directories
relative to it. It verifies and flushes the final bundle before an exclusive
atomic directory rename. Expiry is rechecked before publication. Failed copies
or validation retire the captured ordinary image stage and preserve any existing
bundle. An identical destination is verified and retained only while its
directory still matches the captured identity. Different or damaged contents
refuse. Retry with the same valid source or rebuild a fresh staging image.

For V image builders, call `configuration.prepare_repositories(source)` after
`prepare_image_configuration`, publish the returned `ImageRepositories` before
publishing configuration, and call `close()` on both plans on every path. Call
`image_repositories.retire()!` before reporting successful preparation/staging
when cleanup diagnostics must reach the caller; the production staging tool does
this in check and normal modes. Retirement always closes descriptors and metadata,
including when it refuses deletion. `close()` keeps its best-effort behavior;
both calls are repeatable. Publication binds the admitted image root and exact captured
configuration; changed trust/policy or a replaced root refuses. Keep image
ancestors controlled throughout staging. The complete tool/image build remains
per-file staging and must succeed before its output is distributed.

The private capture and publication stage retain their parent/root identities.
Capture checks reject even a byte-identical replacement before preflight,
application declaration or publication, and recheck after staging checkpoints.
Cleanup uses captured directories without following leaf aliases; replaced or
unsafe roots remain for inspection with a refusal diagnostic from checked
retirement or the failed export. Renamed parents cannot redirect deletion into
their replacements. A final directory-flush failure retains the published bundle
and reports its saved path. See [capture qualification](../../tests/packages/image-capture-check.md).

The [image input ownership qualification](../../tests/packages/image-owner-check.md)
measures 264 complete calls across 33 modes and both architecture declarations
after JSON initialization. Configuration encoding, copied repository paths,
directory creation and disk-query scratch are retired on success and refusal.
Checked retirement closes metadata even when cleanup preserves recovery data;
reports and saved declarations survive plan closure. Both guests exercise ten
selected modes. Target compilation and production catalog/graphical/runtime
acceptance remain separate.

After boot, refresh authenticates the bundled index in offline mode. Reviewed
installation creates the application generation. Signed updates and runtime
versions keep their existing review and rollback rules. File-only repositories
can receive newer releases from signed media or reviewed enrollment. See
[bundle qualification](../../tests/packages/image-repositories-check.md).

#### Use a bundled baseline with HTTPS updates

Enroll the publisher's HTTPS URL in the image configuration and include its
matching signed export in `--repositories`. The package tools use that bundle
when run with `--offline` or when the organization policy requires offline
operation. The cached catalog retains the configured HTTPS URL and publisher
key. The same configuration supports online refresh when the policy allows it.

```sh
vinix-package --offline update
vinix-package --offline deployment-review /usr/share/vinix-packages/applications.json
vinix-package --offline deployment-apply REVIEW_FINGERPRINT /usr/share/vinix-packages/applications.json
vinix-package update
```

The deployment commands use the application lock staged with the bundle.
Offline refresh applies the same signature, expiry and replay checks as
HTTPS refresh. After a newer index is accepted, an older bundled index is
refused and the current cache and trust history stay intact. Offline acquisition
can still use verified cached objects and bundled objects that match the current
signed manifests. See [installed guest qualification](../../tests/packages/release-origin-check.md#bundled-https-publisher).

Online refresh reads metadata from the configured HTTPS origin. During an
online install or upgrade, a missing cache object can be copied from the
image bundle when its length and SHA-256 match the current signed manifest.
An unavailable or invalid bundled object is fetched over HTTPS. A retained
download prefix continues through the HTTPS resume path. See
[online upgrade qualification](../../tests/packages/release-origin-check.md#bundled-payload-reuse-during-online-upgrades).

#### Refresh one repository

Pass an enrolled repository ID to refresh only that source. This is useful
when a local repository has new signed metadata and the system already has a
newer cached HTTPS index than the one bundled with the image.

In Software, open **Repositories**, select the source, choose **Go offline**
if needed, and choose **Refresh selected**. Confirm the administrator prompt.

```sh
vinix-package --offline update field
vinix-package admin --offline update field
```

To bind the command to a previously displayed repository, supply its identity
fingerprint as the second operand after `update field`. Use
`pkgprotocol.repository_refresh_fingerprint` or compute lowercase SHA-256
over these UTF-8 lines, each followed by a newline. The first line is
`vinix-package repository refresh 1`, followed by the literal repository ID,
URL and publisher key. The service checks the fingerprint under the writer
lock and refuses a changed or removed identity before fetching metadata.
Software uses this form for **Refresh selected** and the refresh after
enrollment.

Every other configured repository must already have an authenticated cached
index for its exact configured URL and publisher key. A missing, expired,
invalid or replayed index prevents publication of the combined catalog.
Use `update` without an ID to refresh all configured repositories.
See [installed guest qualification](../../tests/packages/release-origin-check.md#targeted-offline-refresh).

#### Move a bundled publisher to its HTTPS repository

After the initial offline install, use the **Repositories** page in Software to
review enrollment with the existing repository ID and independently verified
publisher key at the publisher's HTTPS URL. The review shows the previous and
proposed URLs and the signed index sequence. Confirm the change and approve
catalog refresh separately. The organization policy must allow online access.

The same reviewed workflow is available from the CLI.

```sh
vinix-package repo-review enroll REPOSITORY_ID HTTPS_URL PUBLIC_KEY_HEX
vinix-package repo-apply REVIEW_FINGERPRINT enroll REPOSITORY_ID HTTPS_URL PUBLIC_KEY_HEX
vinix-package update
vinix-package review upgrade
vinix-package apply UPGRADE_FINGERPRINT upgrade
```

The HTTPS source must serve an index signed by that same key. A sequence already
recorded on the installed system requires identical signed index bytes. A newer
sequence can offer new package versions. If the signed index changes between
review and apply, review the origin again before approving. Enrollment preserves
the installed generation and leaves catalog refresh as a separate operation.

The shipped application lock still describes the versions and manifest digests
selected for the image. An upgrade can therefore appear as drift in **Check
release apps**. A reviewed package rollback can restore that baseline from
retained payloads while the newer publisher sequence remains recorded. See the
[release origin qualification](../../tests/packages/release-origin-check.md).

### Check release image package inputs

Pass `--check` anywhere among `stage.v`'s options to validate the selected
configuration and optional signed repository bundle before compiling services:

```sh
v run tools/packages/stage.v --check --arch aarch64 --staging /build/fresh-root \
  --config /release/reviewed-packages.json --repositories /release/bundle
```

The target directory must exist. Configuration/bundle environment variables and
explicit-option precedence are the same as staging. The check uses the normal
admission, signatures, complete dependency/runtime closure, policy, payload and
space checks, including a private authenticated temporary capture. Captured
contents are verified again before reporting. That capture is removed on exit.
The image, its configuration, consumer history and package state are unchanged.
Target compilers are neither looked up nor invoked, and remote repository URLs
are not fetched. Run normal staging afterward to compile and publish tools and
inputs; a successful check is a point-in-time input validation, not a completed
image build or authorization to skip later validation.

Standard output is one newline-terminated format-1 JSON document. Diagnostics go
to standard error with a nonzero exit status. Reports are reproducible for the
same captured inputs and target path; the current time, free-space observations
and random capture names are excluded.

| Field | Meaning |
| --- | --- |
| `format`, `architecture`, `root` | Report version 1, selected host architecture and canonical image root. |
| `configuration_path`, `configuration_action` | Target configuration path; `initialize` or `preserve`. |
| `configuration_sha256`, `configuration` | Digest of the exact bytes that will be initialized or preserved, plus the complete effective trust, launch-account and organization-policy settings. Existing configuration keeps its literal bytes. |
| `bundle_supplied`, `bundle_action` | Whether a bundle was selected; `publish`, `preserve` for an identical verified destination, or `none` with no selected bundle. |
| `bundle_required_bytes`, `bundle_reserve_bytes` | Existing conservative bundle-publication budget and 64 MiB build headroom; both zero without a bundle. These exclude the yet-unbuilt service binaries. |
| `bundled_repositories` | Only the authenticated bundled repositories, sorted by ID. Other configured repositories remain visible in `configuration` but are not acquired. |
| `applications_checked` | True only when explicit application requirements were jointly resolved against the selected signed bundle. |
| `application_requirements_sha256` | Digest of the exact reviewed requirements-file bytes when a file was selected; empty for inline IDs or no requirements. |
| `application_deployment` | Format-2 deployment lock for the resolved application roots and their complete closure. Without requirements, this is an empty lock for the target architecture and `applications_checked` is false. |
| `application_deployment_destination`, `application_deployment_sha256` | Canonical saved destination and digest of the exact newline-terminated lock when explicitly exported; both empty without export. |

Each bundled row records `id`, `sequence`, `expires`, `index_sha256`, `packages`,
`aarch64_packages`, `x86_64_packages`, `shared_packages`, `proprietary_packages`,
`firmware_packages`, `objects` and `payload_bytes`. Object count and bytes are
deduplicated within that repository. Counts cover the full signed export,
including other host variants. The configuration records the publisher key/URL
and explicit license/firmware policy; this summary does not accept new terms or
grant permissions. Private seeds and temporary capture paths are excluded.

An existing configuration is validated and reported as preserved, even when a
different `--config` was supplied. A fresh plan refuses if its configuration
appears before reporting. Selected bundles must match any existing destination;
damaged, different, linked, special or shared-write destinations refuse. Retained
state without its trusted configuration and replaced roots retain their normal
recovery/refusal rules.

V image builders can call `configuration.check_repositories(&repositories)`
between preparation and publication. It returns owned JSON text, independent of
both plans. Free the text and close both plans on every path. Neither the method
nor `--check` publishes a bundle/configuration or creates consumer package state.
See [preflight qualification](../../tests/packages/image-input-check.md).

### Pin a reviewed repository index

Pass the repository ID and lowercase `index_sha256` from a reviewed
`check-release-export` receipt to both preflight and normal staging.

```sh
v run tools/packages/stage.v --check --arch aarch64 --staging /build/fresh-root \
  --config /release/reviewed-packages.json --repositories /release/bundle \
  --require-index company INDEX_SHA256
```

Repeat `--require-index` for each publisher you want to pin. Staging requires
each selected publisher to be present in the bundle and compares the exact
authenticated index bytes before copying the bundle or looking up any compiler.
A newer release signed by the same publisher has a different digest and fails
the pin. The privately captured bundle carries the admitted bytes into publication.
The normal preflight report already includes the verified digest for each bundle.

For desktop and ISO builds, set `VINIX_PACKAGE_IMAGE_INDEXES` to an absolute
pin file path. `VINIX_PACKAGE_IMAGE_INDEXES_AARCH64` and
`VINIX_PACKAGE_IMAGE_INDEXES_X86_64` override the generic file for their
respective targets. Write one repository ID and its lowercase SHA-256 digest
per line. Hosted pins include the reviewed HTTPS base URL as a third field.
Separate fields with a single space. The file supports 1–4096 distinct IDs,
up to 8 MiB total, and LF or CRLF line endings. A final newline is optional.

Use `vinix-package write-release-index-pins` to produce this file from the
[signed release exports](#write-image-index-pins-from-signed-exports).

Explicit `--require-index` flags replace the environment file in direct
staging. Otherwise a selected file must be readable and valid. Desktop cache
keys include the effective file path and bytes. ISO preflight applies the same
pins before building and checks the finished ISO against the admitted selection.

### Require an advertised application catalog

Repeat `--require-app ID` for every application an image release advertises:

```sh
v run tools/packages/stage.v --check --arch aarch64 --staging /build/fresh-root \
  --config /release/reviewed-packages.json --repositories /release/bundle \
  --require-app org.vinix.counter --require-app org.vinix.memo
```

Requirements work in both check and normal staging modes. They are evaluated
before target compiler lookup or any image publication. There must be a selected
signed bundle; a configured remote URL alone cannot satisfy a requirement.
Input supports 1–4096 distinct valid package IDs. Order does not affect the
report. An advertised root must have a `native`, `linux`, `windows` or `apple`
candidate for the selected host. A `runtime` or `data` candidate with the same
ID cannot substitute for an application, including when its version is newer.

All required applications resolve **together**, through the normal fresh-install
solver and the effective image policy. Their complete dependency/runtime closure
must coexist in one transaction. Bundled target/shared candidates retain the
normal aggregate resolver limit of 32,768. Missing host variants, conflicting
versions and policy refusals fail with normal dependency diagnostics. The full
bundle's existing signature, expiry, payload, license and firmware checks still
apply, including to versions outside the requested closure.

On success, `applications_checked` is true and `application_deployment` is a
canonical format-2 lock with sorted roots and closure, exact versions/architectures,
publisher IDs/keys, minimum signed sequences and complete manifest digests.
Reviewers can save that field as a deployment document and distribute it with
the release or organization policy. Ordinary Software deployment review, or
`vinix-package deployment-review FILE` followed by its approved apply, still
authenticates the current catalog, checks current policy and requires fresh
authorization. The report does not install or authorize applications, save a
deployment file, or change the image's configuration/state.

V builders use `configuration.check_applications(&repositories, required_ids)`
instead of `check_repositories`. The method requires a nonempty set and returns
independently owned JSON with the same text/plan cleanup contract. A successful
check establishes metadata installability for those exact bundled inputs; real
runtime, graphical and device compatibility must still be qualified. See
[application catalog qualification](../../tests/packages/image-applications-check.md).

### Application requirements files in desktop builds

Use `--applications FILE`, or set `VINIX_PACKAGE_IMAGE_APPLICATIONS` to an
absolute file path, to carry the release's advertised application set through
the existing desktop/security package staging path. A **format-1 deployment
root manifest** names the applications to resolve from the signed bundle:

```json
{"format":1,"architecture":"aarch64","packages":["org.vinix.counter","org.vinix.memo"]}
```

Select the matching architecture for each build. The set must contain 1–4096
distinct valid application IDs. The bounded regular-file reader and strict
deployment decoder reject leaf links, special/oversized files, duplicate or
unknown keys, missing/wrongly typed fields, trailing documents, wrong hosts and
invalid or empty sets.

Supply a **format-2 deployment lock**, such as one saved by `--export-deployment`,
to build from a previously reviewed set. The signed bundle must contain every
pinned version, architecture, publisher key and manifest digest. Each signed
index must meet the reviewed minimum sequence. The stage checks the complete
dependency and runtime closure against current organization policy and carries
the reviewed pins and sequence floors into the canonical image declaration.

An explicit `--applications FILE` wins over the environment file. Repeated
`--require-app ID` options also override the environment file and use inline IDs.
The two explicit forms are alternatives: combining `--applications` and
`--require-app` refuses in either order. An absent environment selection keeps
the existing behavior; an invalid selected file fails instead of disabling the
release gate. Unset the environment variable to remove that selection.

The stager reads the selected file once before compiler lookup or image writes.
The same captured bytes supply the roots or lock pins and
`application_requirements_sha256` in the report. Reordering fields/roots or
changing whitespace can retain the same resolved deployment while changing
that source digest. Inline requests and calls without requirements report an
empty source digest. V builders call
`configuration.check_application_file(&repositories, source)` with the same
owned-result and plan cleanup contract as `check_applications`.

The native desktop image cache includes the selected path and file contents,
including same-size edits with restored timestamps. Changing the selection,
creating/removing its file or selecting identical bytes at another path changes
the cache key. The AArch64 builder also keys its assembled image root from the
effective target configuration, bundle and requirements so an input change can
stage into a fresh root. The existing desktop/security stager inherits this
environment and applies the normal signed-bundle gate on either target.
Requirements still apply when existing image configuration/bundles are
preserved, and the retained trust and policy govern the check.

`scripts/deploy-iso.sh` preflights the selected inputs before building and
compares them with the package configuration, signed bundles and declaration
inside private copies of the finished ISOs. The receipt hashes the same copy
the verifier extracts. The check reauthenticates the complete embedded
bundles and verifies their payloads. It streams the POSIX USTAR initramfs from
one gzip member, checks the CRC and uncompressed size, and requires EOF after
the trailer. Package directories must be readable and searchable by ordinary
accounts and appear before the files they contain. Each checked ISO
has a `vinix-packages-ARCH.json` receipt with the ISO and package metadata hashes,
bundled publisher keys and sequences, and selected application IDs. The release
notes link to the receipts and list their reviewed HTTPS origins by target
when present. `SHA256SUMS` covers the receipt bytes used to produce that list.
The check also runs with `--no-test` and `--no-publish`. The host helper uses
`xorriso` and links libarchive and zlib.

The verifier checks the exact repository member names in the archive before
creating the host scratch tree. Publisher IDs, index and signature filenames,
and lowercase object digests follow the existing signed repository layout.
Initramfs hard links must name earlier regular files outside the protected
package paths. The verifier refuses archive entries under symbolic-link parents.

Build the local verification helper with V:

```sh
v -backend c -prod -cc cc -path '@vlib|@vmodules|.|build-support|tools/accounts' \
    -o /tmp/vinix-package-receipt build-support/isoboot/package-receipt.v
```

Downloaders can repeat package verification with the ISO and its published
receipt. First compare both files with the release's trusted `SHA256SUMS`.
Then run the host helper against the two local files:

```sh
/tmp/vinix-package-receipt verify-receipt vinix-arm64.iso vinix-packages-arm64.json
```

The helper checks the captured ISO's digest before extracting it. It then
checks the embedded configuration, signed indexes and payloads, reviewed
HTTPS origins, and application declaration offline. Successful verification
prints the resulting receipt. Bundled signed indexes must still be current.

For a historical audit, obtain the release timestamp from a trusted release
record and supply it as Unix seconds:

```sh
/tmp/vinix-package-receipt verify-archive vinix-arm64.iso vinix-packages-arm64.json RELEASE_UNIX_TIME
```

Archive verification checks the same ISO digest, signatures, payloads and
package inputs, and evaluates index expiry at the supplied release time.
The result records that time alongside the verified receipt. Use trusted
release checksums and a trusted timestamp. Normal image staging, receipt
verification and package operations evaluate expiry at the current time.

To check release coverage from another machine, save the installed system's
complete metadata and keep the saved receipt with it:

```sh
vinix-package --json deployment-snapshot-save installed.json > installed-receipt.json
/tmp/vinix-package-receipt verify-installed vinix-arm64.iso vinix-packages-arm64.json \
    installed.json installed-receipt.json
```

Use the ISO and package receipt from the trusted release checksums, and the
snapshot and saved receipt from the installed system. The verifier checks
the ISO and its embedded release lock, then checks the snapshot's exact
bytes, architecture and counts against the saved receipt. The snapshot
and saved receipt can be copied under new filenames.

The JSON result includes the verified ISO receipt, snapshot SHA-256,
recorded generation and release coverage rows. Extra installed apps are
allowed. Exit status 0 means all release pins and roots are present, 3
reports missing or changed metadata, and 1 indicates input or verification
failure. An optional final `RELEASE_UNIX_TIME` checks bundled index expiry
at the trusted historical release time and includes it in the result.
Use payload health checks to verify the installed files themselves.

To recover the exact release lock from the verified ISO for a new review:

```sh
/tmp/vinix-package-receipt export-deployment vinix-arm64.iso vinix-packages-arm64.json release.json
vinix-package deployment-add-review release.json
```

The exporter saves the embedded format-2 lock to a new file and prints its
destination, architecture, ISO digest and lock digest. Existing destinations
are preserved. An optional final `RELEASE_UNIX_TIME` enables historical
verification. The installed system checks current publisher trust and policy
when reviewing the exported lock. Applying the proposal requires separate
confirmation and administrator approval.

For a disconnected installation, export the verified repositories and lock
together. This copies every repository bundled in the ISO, including its
original signed index, signature and authenticated objects. The new directory
contains those repositories under their publisher IDs and the exact lock as
`_deployment.json`.

```sh
/tmp/vinix-package-receipt export-offline vinix-arm64.iso vinix-packages-arm64.json /media/usb/release-apps
```

The command needs current indexes and a release application declaration. It
publishes a new directory atomically and prints the destination and verified
ISO package receipt. Choose a filesystem that supports exclusive atomic rename.
Use `TMPDIR` for verifier scratch space. The export also needs room for the
complete bundle on the output filesystem.

After copying the exported directory, verify the copy against the ISO package
receipt from the trusted release checksums. Keep the original file modes and
use a copy whose directories are owned by the account running the check.

```sh
/tmp/vinix-package-receipt verify-offline /media/usb/release-apps vinix-packages-arm64.json
```

This read-only check needs only the copied directory and the trusted receipt.
It compares the lock and application list and verifies each bundled publisher's
index, signature, sequence, expiry and complete object inventory. Each listed
application must have a lock record, and each locked record must match the
corresponding signed index in the copy. The exact locked set must resolve
every requested application and all of its dependencies, including runtime
entrypoints. Success reports the ISO digest named by the receipt,
architecture, deployment digest, application IDs and repository IDs.
Enrollment and deployment still require their own reviews on the destination
system.

For a retained copy whose indexes have expired, pass the independently
established Unix release timestamp as the last operand. The checker verifies
the copy at that time and adds `release_time` to the report. Release export,
media import, and consumer refresh still require current signed indexes.

```sh
/tmp/vinix-package-receipt verify-offline /archive/release-apps vinix-packages-arm64.json RELEASE_UNIX_TIME
```

For already enrolled publishers, import an entire exported directory into the
installed system's catalog and object cache. Its publisher subdirectories
must match the enrolled IDs. A bundle may also contain `_deployment.json`.
Import keeps the configured URLs and uses the existing keys and replay
history. Any enrolled publisher absent from the directory needs a current
cached snapshot.

A deployment mirror carries complete signed indexes and payloads for its
locked closure. If an indexed object is missing from both the bundle and the
local cache, plain bundle import validates the nonempty format-2 lock against
the delivered signed indexes and caches the locked closure allowed by policy.
A required payload still missing from both sources prevents publication. The
catalog retains the signed indexes for later reviews. Complete bundles,
explicit publisher-directory pairs and ISO-receipt imports keep their full
payload acquisition checks.

```sh
vinix-package admin update-media /media/usb/release-apps
vinix_deployment="$PWD/release-lock.json"
vinix-package --offline deployment-media-save /media/usb/release-apps "$vinix_deployment"
vinix-package --offline deployment-add-review "$vinix_deployment"
vinix-package admin --offline deployment-add-apply DEPLOYMENT_FINGERPRINT "$vinix_deployment"
```

To bind the import itself to the reviewed release, pass the absolute path to
its ISO package receipt and the receipt's SHA-256 from the trusted release
checksums. The import checks the exact receipt bytes, target architecture,
deployment lock, publisher set and enrolled keys. Before acquiring payloads,
it matches every locked package version, architecture, publisher, metadata
SHA-256 and minimum sequence against the bundled signed indexes and resolves
the complete dependency closure from those exact records. Acquisition and
deployment use the installed system's policy. Use the receipt's
`deployment_sha256` again when saving the lock and reviewing its deployment
on the installed system.

```sh
vinix-package admin update-media /media/usb/release-apps /review/vinix-packages-arm64.json RECEIPT_SHA256
```

With `--progress`, a receipt-bound import also emits a
`VINIX-PACKAGE-MEDIA-RESULT` line followed by a format-1 JSON object with
`receipt_sha256` and `deployment_sha256`. The JSON body is limited to 512
bytes, including when using the administrator transport. Use the result
after the command exits successfully.

`deployment-media-save MEDIA_DIRECTORY NEW_FILE [EXPECTED_SHA256]` checks the
bundle's nonempty format-2 lock against the current authenticated catalog and
saves its exact bytes to a new file outside the bundle. Supply
`deployment_sha256` from the trusted release receipt to verify and save the
complete release lock even when local policy or installed packages block its
deployment. Without a digest, saving requires a valid additive plan under the
current policy and installed state. `--json` reports the destination,
architecture, digest and root and package counts. Run it directly as the owner
of the destination. After it succeeds you can disconnect the media and review
the local file.
In Software, open **Deployment → Offline media…** and enter the media
directory. **Import media** uses the enrolled keys and asks for administrator
approval. Choose **Import with receipt…** to bind the import to a reviewed ISO
release. Enter the absolute receipt path and **Receipt SHA-256** from the
trusted release checksums, then approve **Import media**. After a successful
import, Software reloads its catalog in offline mode. If the bundle includes a
deployment lock, choose **Save media lock** and enter a new local filename.
After a receipt-bound import, Software remembers the approved directory while
the window stays open. Returning to **Offline media** fills in that directory
and saving from it requires the verified deployment SHA-256. A successful
subsequent import supersedes this selection. When saving from another
directory, enter `deployment_sha256` from its trusted release receipt into
**Expected SHA-256** to require the exact lock. The save receipt shows the saved
digest.
**Check coverage**, **Review additions**, and the separately approved apply
carry that digest forward. The Deployment form can keep one saved media file
bound to its digest while Software is open. It offers the additive actions
when that path is selected, including on retry after a failed review. In a
new Software window, choose the saved file in **Deployment**, select **Use
lock SHA-256…**, and enter the digest from the save receipt or
`deployment_sha256` from the trusted release receipt. This restores **Check
coverage** and **Review additions** for that file. Applying a reviewed
change still requires separate administrator approval.

To package that lock and its payloads for another drive, choose **Export
offline…** from its save receipt or from **Deployment** while the lock's
trusted digest is set. Choose a new destination directory. Software refuses
an export review if the lock's bytes have changed. The reviewed fingerprint
binds the same bytes at apply. The export includes the exact lock, current
signed repository metadata, and payloads for the locked applications and
runtimes. Publication requires separate administrator approval. Verification
against the original ISO receipt also requires its exact publisher set and
index digests.

The equivalent CLI commands `deployment-add-audit FILE`, `deployment-add-review
FILE` and `deployment-add-apply REVIEW_FINGERPRINT FILE` each accept an optional
trailing `EXPECTED_SHA256`. With that argument, the service verifies the exact
bytes it decodes. If the review used a digest, apply must include the same digest
alongside the review fingerprint.

Use explicit repository and directory pairs to select individual publishers
or import from several locations:

```sh
vinix-package admin update-media PUBLISHER /media/usb/release-apps/PUBLISHER SUPPORT /media/usb/release-apps/SUPPORT
```

`update-media` works offline independently of the configured URL. It caches
the verified payloads for this architecture and architecture-independent
packages allowed by current organization policy. It checks space for the
complete batch and publishes one refreshed catalog after acquisition. Use
absolute paths to controlled ordinary directories. The bundle directory must
be owned by the importing administrator.
If acquisition fails, verified cache objects remain available for retry.
Enrollment and installed generations keep their existing state during import.

On the destination system, use the verified publisher ID and independently
trusted public key to review any publisher that still needs enrollment at its
local media URL.
Apply the reviewed repository changes, refresh offline and review the copied
lock. For example, with one publisher:

```sh
vinix-package --offline repo-review enroll PUBLISHER file:///media/usb/release-apps/PUBLISHER PUBLIC_KEY_HEX
vinix-package admin --offline repo-apply REPO_FINGERPRINT enroll PUBLISHER file:///media/usb/release-apps/PUBLISHER PUBLIC_KEY_HEX
vinix-package admin --offline update PUBLISHER
vinix-package --offline deployment-add-review /media/usb/release-apps/_deployment.json
vinix-package admin --offline deployment-add-apply DEPLOYMENT_FINGERPRINT /media/usb/release-apps/_deployment.json
```

The destination enforces its current trust, replay history and organization
policy. An older ISO can be audited or used to export its lock at the trusted
release time. Offline acquisition requires currently valid signed indexes.

For a release that advertises the same catalog on both architectures, generate
both plans with the candidate package input environment:

```sh
/tmp/vinix-package-receipt plan-pair reviewed-package-plans
```

Select an application requirements file or deployment lock for each target.
The command checks both signed bundles and requires the same nonempty set of
application IDs on both targets. It writes `amd64.json` and `arm64.json` into
a new directory as one atomic publication. Each file has the same bytes as
its standalone `plan` output, with its own target-specific configuration,
publisher and dependency resolution. Existing destinations are preserved.

For a single target, a catalog that varies by target, or a review without
application requirements, generate one plan per target:

```sh
mkdir reviewed-package-plans
/tmp/vinix-package-receipt plan x86_64 > reviewed-package-plans/amd64.json
/tmp/vinix-package-receipt plan aarch64 > reviewed-package-plans/arm64.json
```

Review the application IDs, configuration and deployment digests, and each
publisher's public key, signed index digest and sequence. When a hosted pin
selects a publisher, review its `reviewed_origin` as well. Final verification
checks this exact URL against the embedded configuration and includes it in
the public receipt. Keep the reviewed plan files as emitted. Pass the directory
to the release driver with
`--package-review=reviewed-package-plans`. It requires a populated, identical
plan for every requested target before it checks out the release source.
Before boot testing, the driver records `SHA256SUMS` for the complete asset
list, including X11 and iOS payloads and their checksum sidecars. It checks
each sidecar against its payload and carries the verified ISO and package
receipt digests into the list. The driver rechecks the assets after boot
testing. Package verification, boot testing, and publication use the same
private ISO copies. The driver rechecks the public assets and checksum list
before publication. When both package verification and boot testing are
skipped, the driver prepares verified copies at publication. GitHub reads the
verified assets, the recorded checksum list, and the generated release notes
from the private directory. Before capture or upload staging, the driver
compares the bytes it needs to copy with the space available under
`build-release/work`. Keep additional free space for filesystem overhead,
package receipt verification and boot testing. Copy and flush errors still
stop the release if available space changes during staging.
Each GitHub release asset must be smaller than 2 GiB. The driver checks
initial asset sizes before capture or checksum generation and checks
the staged payloads before creating the tag and draft. Draft recovery
applies the same limit to assets that still need to be sent.
The driver holds an exclusive lock on `build-release/work` through publication
or build-only completion. A second invocation in the same workspace exits
before creating its tag output directory. Use a workspace filesystem that
supports directory `flock`.
For publication, the driver checks that an existing GitHub tag resolves to the
built commit. It reads every page of the release list before building.
Automatic tag selection skips names reserved by a tag, draft or published
release. Before creating a tag or draft, it refreshes the release list.
A failed lookup or an occupied release name stops publication. After
confirmation and asset verification the driver creates any missing tag
at the built commit and checks the resulting ref. The driver
creates a draft and checks the upload URL returned for its repository and draft
ID. The driver streams the assets to that URL, then reads the draft by its
numeric ID. It checks the tag name, title, notes, prerelease setting, and exact
set of uploaded assets against the local SHA-256 digests, including
`SHA256SUMS`.
It rechecks the tag's commit after upload and publishes that draft by ID.
`--draft` keeps the verified release as a draft. An upload or verification
failure leaves the draft available for inspection.

To separate building and publishing, run
`./scripts/deploy-iso.sh --prepare-only --tag=TAG --repo=OWNER/NAME`.
The driver runs the selected checks and saves the commit, repository, tag,
prerelease setting, checksums and notes in
`build-release/TAG/.prepared-release.json`. The saved destination defaults
to `vlang/vinix` on GitHub.com. The embedded release tag must match the
selected tag.

Run `./scripts/deploy-iso.sh --verify-prepared=TAG` for a local check before
publication. It verifies the saved metadata and reads each asset in place.
The JSON report includes the repository, tag, commit, prerelease setting,
hashes of the checksum list and notes, and the name, byte count and SHA-256
of each asset. Use `--repo=OWNER/NAME` to check the recorded destination.
For older handoffs, verification recognizes one trailing draft attempt
marker with the recorded manifest digest and reports the digest of the
original notes. It leaves the local notes file as it found it. Resume an
existing release attempt with `--resume-create` or `--resume-draft`.

Run `./scripts/deploy-iso.sh --publish-prepared=TAG` from the same checkout.
The driver verifies the saved metadata and original assets and checks
the recorded commit and tag on GitHub. It uploads private copies of the
verified assets and uses the original release notes. Pass `--draft` to
keep the verified release as a draft. The saved record protects the
output directory from a second build with that tag. The local notes keep
their reviewed bytes through publication and recovery. GitHub's notes and
the recovery records also carry the draft attempt marker. You can rerun
`--verify-prepared=TAG` after a publication attempt to verify the same handoff.

To require a reviewed handoff, save the JSON from `--verify-prepared=TAG`
and pass `--prepared-review=FILE` when publishing it. The driver captures
the supplied file at startup and compares its exact bytes with a report
for the verified upload staging files. Keep the original JSON, including
its final newline. Any difference stops the run before tag or draft
creation.

To resume an interrupted upload, run
`./scripts/deploy-iso.sh --resume-draft=ID` from the same checkout. Before the
first upload the driver saves the repository, tag, commit, checksum manifest,
and notes in `build-release/work/draft-ID.json`. Keep that record and the
original asset files under `build-release/TAG`. Resume verifies those files
against the saved manifest and checks the draft and tag again. It skips
already uploaded assets with matching digests when making private upload
copies and stages the missing files for the same draft ID. A complete draft
requires only checksum reads of the original files. An unexpected asset, an
incomplete upload, or a digest mismatch stops the run for inspection.
If an upload command fails, the driver reads back the draft. It continues
when the entire recorded asset set and the tag verify. Otherwise the
saved draft remains available for recovery with `--resume-draft=ID`.
Use `--draft` to finish the uploads
while keeping the release unpublished. A complete draft can also be published
with the same resume command.

After the publish request, the driver reads the release by ID and checks its
published state, metadata, asset digests and tag before reporting success. If
the confirmation is interrupted, run `--resume-draft=ID` again with the same
recovery record and original assets. The driver verifies an already published
release without uploading files or sending another publish request.
Successful ID recovery also removes a leftover `.draft-creation.json` when
its bytes exactly match the creation record reconstructed from the saved
draft. A different or unreadable file is kept and reported for inspection.

Before creating a GitHub draft, the driver saves
`build-release/TAG/.draft-creation.json` with the verified manifest and
notes. An HTML comment in the notes ties the draft to that creation attempt
and manifest. If the creation response is lost or cannot be verified, the
driver looks for the draft by exact tag and reads it by ID before adopting
it. If the lookup is interrupted or the draft is temporarily missing, use
`--resume-create=TAG` from the same checkout. Keep the creation record and
original assets. This command finds a single release with matching metadata
and a verified tag commit. With an exact ID-based recovery record, it
verifies uploaded assets and stages only missing files. Otherwise the draft
must be empty before the driver writes an ID-based record and starts the
upload. A conflicting ID-based record stops recovery. The creation record
protects the original assets by blocking a fresh build for the same tag.
If GitHub already published the release, tag recovery requires the matching
ID-based record, verifies the original and uploaded assets, and confirms the
release without another publish request. Use this without `--draft`.
If the creation record has already been removed, `--resume-create=TAG`
looks for a single valid saved ID record for that exact tag and resumes by
ID. Pass `--repo=OWNER/NAME` to narrow the lookup. If multiple records match,
use `--resume-draft=ID`.
Run `./scripts/deploy-iso.sh --inspect-recovery=TAG` to see the local choices
without contacting GitHub or changing records and assets. Its JSON lists the
pending creation record first, with an empty `draft_id` string, then saved
records in numeric ID order. Each record has the repository, commit,
prerelease setting, and the SHA-256 digests of the recorded checksum manifest
and notes. An empty `records` array means there are no matching local records.
`--repo=OWNER/NAME` filters the report. Recovery still verifies
the original files and remote release.
Run `./scripts/deploy-iso.sh --verify-draft=ID` to check the original files
against a saved draft ID record before resuming. Its JSON includes the
`draft_id` string and a `release` report with the saved destination, commit,
metadata digests, and verified asset names, sizes and digests. It uses the
manifest and notes from the saved record and leaves the local files untouched.
Use `--repo=OWNER/NAME` to check the recorded destination. Remote checks run
during recovery.
Run `./scripts/deploy-iso.sh --inspect-draft=ID` to check the GitHub release
against the saved record. The JSON reports whether it is a `draft` or
`published` and lists verified `uploaded` and `missing` asset names in
sorted order, including `SHA256SUMS`. Inspection verifies the remote tag
and refuses unexpected assets, digest mismatches, or missing assets on a
published release. On a draft, it puts empty GitHub `starter` assets in the
`incomplete` list with their names and asset IDs. These entries block upload
recovery until removed from GitHub. See the
[GitHub release asset documentation](https://docs.github.com/en/rest/releases/assets#upload-a-release-asset).
Inspection makes read requests only. Use `--verify-draft=ID`
to check the local files.
While `.draft-creation.json` is present, `--inspect-creation=TAG` can find
the release by tag and produce the same report without adopting it. It
checks the recorded destination and metadata, requires a unique match, and
requires a matching saved ID record if the release is published or has
uploads. After the creation record has been removed, use `--inspect-draft=ID`.
If a draft ID has yet to be saved, run
`./scripts/deploy-iso.sh --verify-creation=TAG`. It checks the local assets
against `.draft-creation.json` and reports the recorded destination, commit,
metadata digests, and verified asset names, sizes and digests as JSON.
It uses the manifest and notes in the creation record. Pass
`--repo=OWNER/NAME` to check the destination. Once the creation record has
been removed, use `--verify-draft=ID`.
Draft adoption uses the exact creation record captured before the GitHub
request or lookup. If that record changes during the attempt, the driver
stops and preserves the changed file for inspection.
If GitHub has no release for a pending creation record, use
`./scripts/deploy-iso.sh --retry-create=TAG` to explicitly resend the
creation request. It uses the original notes and attempt marker, verifies
the original assets and remote tag, and rechecks release availability
before sending the request. A release already visible on GitHub or a
matching saved draft ID blocks the retry. Use `--draft` to keep the
resulting release unpublished.

Release publication targets GitHub.com. The driver checks the host of the
repository inferred by `gh`. In a checkout that defaults to another host,
pass `--repo=OWNER/NAME` to select the GitHub.com repository explicitly.
Authentication, tag and draft operations, and asset uploads all use the
GitHub.com selection even when `GH_HOST` names another host.

Set `TMPDIR` to a filesystem with room for ISO extraction and signed bundle
verification when the system temporary filesystem is small. Standalone
`package-receipt verify` also keeps its private ISO copy in that filesystem.

The staged format-2 declaration is available for ordinary Software review
after boot. Installation still requires confirmation and administrator approval.
See [file/cache qualification](../../tests/packages/image-requirements-check.md).

### Export an image application deployment

Add `--export-deployment NEW_FILE` to a check with selected file or inline app
requirements to save the exact result as an ordinary format-2 deployment lock:

```sh
v run tools/packages/stage.v --check --arch aarch64 --staging /build/fresh-root \
  --config /release/reviewed-packages.json --repositories /release/bundle \
  --applications /release/native-apps.json \
  --export-deployment /release/new-native-deployment.json
```

This explicit write requires `--check` and a nonempty application requirement
selection. Environment-selected requirements work too. Default checks still
write no report/deployment file. Export runs the same signature, payload, policy,
target and joint dependency/runtime admission, then saves the canonical lock
from that captured result. It requires no target compiler and changes no image,
consumer state, trust or policy.

Choose a **new file outside the target image** in an existing controlled parent
directory. Relative filenames resolve through their actual parent. The export
keeps that directory open through lock preparation and refuses if the parent
or image root has been replaced before publication. Directory
identity checks reject image descendants reached directly or through aliases,
including alias/parent traversal; a path that resolves outside the image remains
usable. Parent aliases resolve once. Keep image and output ancestors controlled
throughout the call, as with the other publisher/image operations.

The common metadata writer uses a private temporary, flushes complete contents,
publishes exclusively at mode 0644, and flushes the captured parent directory.
Existing files, links, FIFOs, directories and hard links are preserved. Handled
failures before publication remove the temporary. An error after publication
explicitly reports that the file was saved; inspect it before retrying. Retrying
an existing name refuses, so a retry cannot overwrite a concurrent writer or
previous successful export.

Successful JSON output records `application_deployment_destination` and
`application_deployment_sha256`; the digest covers the saved newline too.
`application_requirements_sha256` independently identifies a selected source
manifest. The saved file exactly encodes `application_deployment`, including
sorted roots, full closure, versions, target/shared architecture, publisher
IDs/keys, minimum signed sequences and complete manifest digests. Without an
export, both output-receipt fields are empty.

Distribute the file with the authenticated repository bundle or organization
deployment. In Software, open **Deployment**, use **Choose file…** or enter its
absolute installed/media path, then **Review deployment**. Selection fills the
path without starting a review or changes. Cancellation preserves the draft;
intervening editing, navigation or review discards late dialog results. Missing
session services leave manual entry available. See
[chooser qualification](../../tests/packages/software-deployment-chooser-check.md).
CLI users run `deployment-review FILE` and the
approved `deployment-apply`. Both workflows authenticate the pinned manifests
with current enrolled keys and policy and review the entire resulting set,
including removals; export grants no permission to apply it automatically.

V builders use `configuration.export_applications(&repositories, ids, destination)`
or `configuration.export_application_file(&repositories, source, destination)`.
Each returns the same independently owned report after successful publication;
free the text and close both image plans. See
[export qualification](../../tests/packages/image-export-check.md).

### Declare release applications in an image

Normal staging with selected `--applications FILE`,
`VINIX_PACKAGE_IMAGE_APPLICATIONS` or repeated `--require-app ID` now publishes
the jointly resolved format-2 lock at
`/usr/share/vinix-packages/applications.json`. It captures the exact lock before
compiler lookup and publishes it after the matching authenticated bundle and
configuration. Changing or removing the original input files cannot redirect
that plan. Staging creates no installed application generation or deployment
authorization.

`--check` remains read-only and adds `image_application_deployment_path`,
`image_application_deployment_action` (`none`, `publish`, `preserve`),
`image_application_deployment_sha256` and `image_application_deployment_bytes`
to the input report. The digest includes the canonical lock's final LF. These
fields are separate from an explicit outside-image export receipt. With no
selected requirements, the path/digest are empty, bytes are zero, and existing
image declarations remain untouched.

The new file is published atomically with exclusive creation and mode 0644.
An identical controlled ordinary single-link file is preserved. Different
contents, aliases, special files, shared-write parents or unexpected modes
refuse before replacement. Publication rechecks the captured root, unchanged
configuration, current signed bundle and payloads, and available space with
64 MiB headroom. It holds the declaration parent and published repository
directory open during verification and refuses a replacement before writing
or reporting preservation. If a later step fails after publication, the error
reports the saved file. A retry preserves its complete bytes. A changed release
set requires a fresh staging root.

In Software, **Deployment → Review release apps** discovers this optional file
and starts the ordinary read-only review. It discloses the full resulting set,
including removals; applying it still needs explicit confirmation and normal
administrator approval. Current publisher trust, policy and exact metadata pins
remain mandatory. Missing declarations leave manual/file-dialog workflows
available. This does not enroll a production publisher or migrate the legacy
Alpine/vendor catalog.

On an ordinary account's first desktop start, a staged declaration also enables
the **Review release applications / Skip for now** choice without requiring
legacy registration or `/usr/bin/pkg`. A saved per-home decision prevents the
prompt returning after reboot. Review hands the exact complete set to Software
after its initial catalog read; it cannot apply changes or request approval
until the user confirms the resulting proposal. Images without the declaration
retain the legacy first-run picker.

On an existing installation, **Deployment → Add release apps** uses the same
signed release declaration and keeps all currently selected application roots.
Review the release versions, shared dependencies and any unused dependencies
the transaction would remove. Applications and dependencies outside the lock
retain their installed versions and publisher provenance when still required.
If the combined set conflicts, or a required retained version is unavailable
from the authenticated catalog, the review refuses.

Use a nonempty format-2 lock for the equivalent CLI operation.

```sh
vinix-package deployment-add-review /usr/share/vinix-packages/applications.json
vinix-package admin deployment-add-apply REVIEW_FINGERPRINT /usr/share/vinix-packages/applications.json
```

The additive review binds approval to the installed state, authenticated plan
and lock. If those inputs change, review again. Use the matching additive
fingerprint when applying. **Review release apps** remains the full-set
deployment workflow for an administrator who intends to replace the installed
set.

**Deployment → Check release coverage** compares the pinned release records
with the active generation. Every release root must still be explicitly
requested. Installed dependencies may also be explicit selections, and apps
outside the lock are allowed. Choose **Review release additions** from the
report to open a fresh additive review with separate confirmation and approval.

```sh
vinix-package --json deployment-add-audit /usr/share/vinix-packages/applications.json
```

The command accepts a nonempty format-2 lock and returns the deployment audit
JSON schema. Rows cover the supplied pins. Exit status 0 means coverage,
3 means missing or changed records, and 1 means the request failed. The
comparison reads recorded installed metadata as an ordinary user. Payload
health, current publisher trust and permission to install have their own checks.

The [native first-run check](../../tests/packages/software-first-run-native-check.md)
drives this flow on both installed target systems without legacy registration
or `pkg`. It checks the real proposal plus an independent production CLI review,
unchanged package state and approval audit before confirmation, the signed
Counter install after password approval, and the private Review choice across
reboot. Host checks additionally cover saved Skip and failed publication.

**Deployment → Check release apps** compares recorded installed metadata with
the same exact image lock as an ordinary user, without administrator approval
or catalog/payload access. Missing apps, matching releases and drift after an
update are shown in the existing deployment audit. Its digest identifies the
captured declaration. Checking preserves trust, catalog, installed generation
and the declaration; it does not pin subsequent updates to the image release.
Payload health and current trust remain separate checks. See the
[installed-release qualification](../../tests/packages/release-audit-check.md).

At 320×240 and larger, compact Deployment forms retain the literal path field
and page through file selection, deployment review, installed checks, snapshots,
organization policy and available release actions. Use **Previous**/**Next**, or
Left/Right and Page Up/Page Down after leaving the path field. **Status** opens
the complete diagnostic; **Failure details** is an additional action when a
failure is retained. Each action explains its effect. Paging and resizing
preserve the draft and selected action; tiny windows retain Back. Confirmation
still requires the full reviewed plan. See
[compact form qualification](../../tests/packages/software-deployment-form-check.md).

V builders use `configuration.prepare_applications(&repositories, ids)` or
`configuration.prepare_application_file(&repositories, source)` to own an
`ImageApplications` plan. `plan.report()` returns independently owned JSON.
Publish the matching repositories and configuration, call
`plan.publish(&repositories)`, and close all three plans. `publish` returns true
only for a newly created file. See
[release declaration qualification](../../tests/packages/image-catalog-check.md).

## Build and publish

```sh
v -path '@vlib|@vmodules|.|tools/accounts' -o /tmp/vinix-package tools/packages/main.v
/tmp/vinix-package keygen /secure/publisher.seed
/tmp/vinix-package pack manifest.json /build/payload /build/new-repository
/tmp/vinix-package publish-release /build/new-repository company /secure/publisher.seed 1 2000000000 /srv/releases/company-1
```

`pack` captures an ordinary source directory before creating repository output.
Empty/NUL paths and leaf directory symlinks, including aliases with trailing
separators, refuse. Its sorted traversal opens every child relative to the
captured parent without following symlinks; special files refuse without waiting
on FIFOs. Each regular file supplies its length, executable mode, hash and copied
bytes through one descriptor. Identity, length and executable mode are rechecked
against that parent around hashing, cache reuse and copying; copied objects must
also match the hash before publication.

Source traversal allows at most 128 descendant directory levels, 32,768 entries
(directories and files, including empty directories), 16,384 entries within any
one directory, 16,384 regular files, 4 GiB per file and 64 GiB total payload.
Oversized file/total lengths refuse before reading that file. Ordinary/slashed
roots, sorted paths, empty files and shared read-only source files retain
canonical metadata. Root parent aliases keep ordinary path semantics.
Keep contents stable and repository parents controlled. Publisher commands share
the workspace lock described below. Output inside the captured source tree is
refused before creating output parents, including through aliases and `alias/..`.
Capture does not freeze same-user writes or authenticate upstream inputs.
A failed walk can retain verified objects/partial object temporaries but does
not replace the package manifest; inspect its diagnostic and correct the input
before retrying. See [source qualification](../../tests/packages/pack-source-check.md).

Local payload output must be an ordinary file with exactly one hard link. This
applies to fresh/resumed `file://` transfers, cache-to-generation copies and
`pack` object temporaries. A shared output refuses before truncation or writing;
remove the unintended extra name or select a new destination after inspecting
the retained data. Shared read-only sources remain supported. Destination
identity, size and link count are checked around progress callbacks and the
captured descriptor's flush, with interrupted flushes retried. Controlled parents
and serialization of other writers remain required; these checks do not freeze
arbitrary same-user in-place edits or make a failed copy transactional. See
[output qualification](../../tests/packages/copy-output-check.md).

`keygen` prints the lowercase-hex public key and creates a mode-0600, 32-byte
signing seed encoded as 64 lowercase hex digits and a newline. Its parent must
already be an ordinary directory owned by the publisher, without group/other
write access. Empty/NUL paths, invalid leaf names and a symlink at the parent
directory's final component (including redundant trailing separators) refuse
before creation. Keep the seed outside repositories/deployment images.

The service captures that directory, exclusively creates a private temporary
file, handles short/interrupted writes, checks its identity/type/owner/mode/link
count/length, and retries interrupted flushes. It then publishes with exclusive
atomic rename and flushes the captured parent. An existing or raced destination
is never replaced, including aliases and special files. Normal failures before
publication remove only the still-matching temporary; cleanup cannot remove a
replacement. Storage failure or abrupt termination can leave an unpublished
mode-0600 `.package-key-*.tmp`; inspect the owned directory before retrying.

A failure after publication explicitly says **signing seed saved**. Preserve
that seed and inspect its path and storage before retrying. After verifying
the ordinary private file, `vinix-package key-public SEED_FILE` prints its existing
public key without creating a new key or modifying the seed. It uses the same
captured, private, bounded seed admission as publishing; it accepts no public,
aliased, foreign-owned or hard-linked seed. No administrative transport exposes
these publisher commands. Controlled ancestors remain required, and arbitrary
same-user in-place edits and physical-device write-cache loss are not frozen or
qualified. See [key creation qualification](../../tests/packages/keygen-check.md).

Distribute the public key through an authenticated channel. Upload objects first,
then switch the web server to the complete new repository directory. Never change
content at an existing hash. Increase sequence for every index change, including
expiry. Administrators explicitly enroll, replace or revoke publisher keys using
the repository commands below; publishers cannot authorize their own keys.

Publisher admission requires a canonical, non-identity Ed25519 point in the
prime-order subgroup. The check applies to enrollment, index verification,
application/runtime launch and rollback. An old key record stays readable for
reviewed revocation and uninstall; no replay history is discarded. Normal
`keygen`/`key-public` output and SDK-1 signature bytes are unchanged. See
[publisher-key qualification](../../tests/packages/publisher-key-check.md).

Publisher and consumer use the [pinned V signing dependency](signing/README.md),
with its MIT license, source blob/digest ledger and reproducible V regeneration
tool. It preserves SDK-1 Ed25519 bytes and removes a compiler-sensitive variadic
point-initialization check. Upgrades require renewed source, reference-vector,
sanitizer and both-target qualification; compiler updates do not silently replace
this signing implementation. Standard-library hashing/entropy dependencies are
still part of the qualified toolchain closure.

`publish-release REPOSITORY_DIR ID SEED SEQUENCE EXPIRES NEW_DIRECTORY` builds a
complete consumer release without changing workspace indexes. It returns one
format-1 JSON object with `repository`, `public_key`, `sequence`, `expires`,
`index_sha256`, absolute `directory`, `package_count` and unique `object_count`.
The output contains only `index.json`, `index.sig` and `objects/`; publisher
manifests, state, locks and seeds are excluded. The seed must be an ordinary
private file owned by the publisher. Workspaces and destination ancestors must
be controlled by that administrator; sticky shared directories are supported.
Do not modify the workspace or seed while publishing.
An object whose digest matches the signing seed file is refused, catching an
accidentally packed seed; keep all credentials out of payload sources as well.

The V API returns independently owned reply strings:

```v
mut info := pkgcore.publish_release(workspace, id, seed, sequence, expires, destination)!
defer { info.close() }
```

`ReleaseInfo.close()` is idempotent and preserves the signed release, private
seed and sequence floor. Caller ID/path storage may be retired before reading
the reply. Publication owns decoded manifests, canonicalization buffers, signing
scratch and verified indexes; legacy `publish` also retires its tuple. The
[ownership qualification](../../tests/packages/release-owner-check.md) measures
304 calls across 38 cases and 448 canonicalization cycles after JSON metadata
initialization, preserving exact signed retries and reservation/recovery behavior.
Both guests qualify twelve selected complete-call cases and all canonical cycles.

Both `publish` and `publish-release` capture the seed through one nonblocking,
no-follow descriptor. The captured file must belong to the invoking publisher,
have no group/other permissions or additional hard links, and contain exactly
64 hexadecimal digits with optional surrounding ASCII whitespace, within a
128-byte file limit. Uppercase hex and CRLF are accepted. Restore a private
ordinary file (normally mode 0600) before retrying a refusal; publication does
not repair permissions or remove the input. The raw-file digest used by
`publish-release` to exclude an accidentally packed seed comes from the same
bytes that select its signing key. See [qualification](../../tests/packages/signing-seed-check.md).

Every advertised version must have a complete dependency closure within this
workspace for its declared host architecture. An `all` data package must resolve
on both hosts. Runtime entrypoints and version bounds use the consumer solver;
a newer working version cannot hide an older broken version. The complete check
has the resolver's shared 100,000-step budget, counting processed constraints and
candidate checks across every version and host. Exhaustion reports the search
limit without falling back to a misleading missing-package diagnosis.
This checks structural installability;
it does not execute apps, qualify foreign APIs, accept consumer licenses or
authorize firmware use. Proprietary/firmware declarations stay in signed metadata.

The consumer resolver uses an iterative worklist and bounded backtracking, with
at most 4,096 requested roots, 32,768 authenticated catalog variants, 4,096 selected
packages and 128 dependencies per package. Late constraints, shared dependencies,
cycles and runtime entrypoint fallback use the same search. Equal versions prefer
the host architecture over `all`; a non-upgrade install first tries an exact
installed variant still present with its authenticated provenance. Package
identities remain bound to their installed repository. These limits supplement
the signed metadata bounds; they do not truncate an accepted closure. See
[resolver qualification](../../tests/packages/resolver-check.md).

Failed resolution reports the encountered requirement, its version bounds and a
dependency path from the requested application. Skipped policy refusals do not
replace a later missing dependency's cause. Deep paths retain their root and
failing suffix, with omitted middle hops marked explicitly; diagnostics are
bounded to 4,096 UTF-8 bytes. Release closure checks include the fixed advertised
version's root. Search-budget exhaustion remains a direct limit error. See
[diagnostic qualification](../../tests/packages/resolver-diagnostics-check.md).

Installed preference moves the exact authenticated variant to the front of its
identity group without copying it into the candidate list twice. Other variants
retain their sorted version/architecture order. A late dependency constraint can
therefore replace a preferred installed version without retrying unrelated
single-version packages. Current sequence metadata comes from the catalog;
different package metadata, repository or key does not match. Explicit upgrades
continue to try the newest version first. See
[preference qualification](../../tests/packages/resolver-preference-check.md).

The command verifies and deduplicates objects, checks destination space with a
64 MiB reserve, creates a private `.vinix-release-*` sibling tree, verifies copied
bytes and flushes the tree. Exclusive atomic rename publishes the complete new
directory and refuses every existing destination, including one created during
the export. Output objects/metadata are 0644 and directories 0755. Filesystems
without exclusive atomic rename support fail closed. A post-publication flush
failure reports that the complete directory exists but its durability is uncertain.
Upload this complete release to a new remote directory, then switch the server's
release route. Serving a mutable workspace can expose a torn metadata pair.

#### Check a local release export

```sh
vinix-package check-release-export RELEASE_DIRECTORY REPOSITORY_ID PUBLIC_KEY_HEX
```

Use the independently verified publisher key to verify a saved export before
uploading it or including it in an image. The command checks the signed index,
expiry, complete dependency closures and exact object inventory, including each
payload's size and digest. It emits the same format-1 JSON fields as
`publish-release`, so the index digest and publisher identity can be compared
with the reviewed publication receipt. A copy reports its own absolute directory.
The check runs locally without a signing seed, an installed package system or
network access.

#### Write image index pins from signed exports

```sh
vinix-package --offline write-release-index-pins /release/reviewed-indexes.txt \
  /release/bundle/company company COMPANY_PUBLIC_KEY_HEX \
  /release/bundle/tools tools TOOLS_PUBLIC_KEY_HEX
```

Supply one release directory, repository ID and independently verified public
key per publisher. The command verifies every complete export locally and then
publishes the new pin file atomically. The destination's parent must already
exist outside the release directories. The command keeps the same captured
output directory throughout verification and publication and refuses a
replacement directory. Repository IDs are unique and sorted,
so repeating the command with the same signed inputs produces identical bytes.

Point `VINIX_PACKAGE_IMAGE_INDEXES` or its target-specific override at the
saved file. The file pins the exact authenticated index bytes. Publisher trust
and image policy still come from the reviewed staging configuration.

#### Check the hosted release

Run `check-release-origin` with the reviewed `publish-release` directory, the
repository ID, and an independently verified publisher public key.

```sh
vinix-package check-release-origin RELEASE_DIRECTORY REPOSITORY_ID PUBLIC_KEY_HEX HTTPS_URL
```

The command authenticates the local export and verifies its complete dependency
closure and payloads. It compares the hosted index and signature byte for byte,
downloads each distinct signed object once, and checks its length and SHA-256.
It reads the hosted index and signature again after the last object to detect a
release switch during the downloads. The HTTPS requests use the normal package
transport and certificate checks.

Success emits format-1 JSON with `url` and `release`. The latter matches the
`publish-release` receipt for those signed bytes. Transfers use a private
temporary directory and retain at most one response at a time. The command
preserves the export, publisher history, consumer configuration and installed
state. See [released repository readback qualification](../../tests/packages/release-origin-readback-check.md).

To require HTTPS readback before saving the pins used by a release build, supply
each reviewed export and its intended origin in one command:

```sh
vinix-package write-hosted-release-index-pins /release/reviewed-indexes.txt \
  /release/bundle/company company COMPANY_PUBLIC_KEY_HEX https://packages.example.org/company \
  /release/bundle/tools tools TOOLS_PUBLIC_KEY_HEX https://packages.example.org/tools
```

Each origin must pass the same complete readback as `check-release-origin`.
The command writes sorted rows with the repository ID, index digest and exact
HTTPS URL only after every origin passes. A readback refusal leaves the new
destination absent, and a directory flush failure after publication reports
the saved file. Set `VINIX_PACKAGE_IMAGE_INDEXES` to the pin file. Preflight
and staging require each URL to match the effective image configuration
exactly, including the path and trailing slash. Previously saved two-field
rows still pin the index digest. Each HTTPS check verifies the bytes served
during that run.

#### Publication and recovery

Complete-stage verification runs before directory flushing/sequence reservation
and again after reservation immediately before publication. It requires the exact
captured signed metadata, root/object namespace, authenticated payload lengths
and hashes, ordinary single-link files and final modes. An early refusal preserves
the prior publisher floor. A late refusal keeps the intended reserved floor and
requires an exact retry or a newer sequence; it never publishes the changed stage.
These additional scans share offline mirror admission and add object reads.
See [release admission qualification](../../tests/packages/release-admission-check.md).

Mirror and release publication retain no-follow parent/root descriptors and
recheck their identities after checkpoints. Failure cleanup removes only the
captured ordinary stage through its captured parent. Replaced or unsafe roots
are retained with the original failure and a cleanup diagnostic; inspect that
recovery data before removing it. A renamed parent cannot redirect cleanup into
its replacement. Exclusive rename and the final flush use the captured parent,
and post-publication failures keep the saved output. See
[export retirement qualification](../../tests/packages/export-retirement-check.md).

Keep `.publisher/history.json` with the workspace and back it up. `pack`, legacy
`publish` and `publish-release` share the private `.publisher/lock`; prepared-root
and catalog imports take it when packing their materialized payloads. Busy
writers fail without waiting or changing payloads, manifests, indexes or release
history. Retry after the writer finishes. `pack` holds the lock through object
verification and manifest publication; both signing commands hold it throughout
their publication. Process exit releases it; preserve the lock file rather than
removing it to bypass a busy writer.

Workspace roots must be ordinary directories owned by the publisher, without
group/other write access. Empty/NUL/over-4096-byte roots and leaf aliases refuse,
including aliases with trailing separators. Parent aliases resolve once to controlled
physical ancestors; ordinary roots with redundant separators remain supported.
`pack` creates missing roots beneath controlled parents. Object/manifest folders
must also be ordinary owned directories. Locks require an owned private regular
file with one hard link and matching named identity before/after acquisition.
Neither admission nor locking freezes manual writes by the same administrator.
See [workspace qualification](../../tests/packages/publisher-workspace-check.md).

Before release publication, durable history
reserves the index sequence/digest for the repository ID and public key. Lower
sequences or changed metadata at the same sequence are refused. After a failure
or abrupt termination, retry the same seed, metadata, sequence and expiry into
the same absent destination or another new directory, or choose a higher sequence.
Never restore an older history to reuse a signed sequence. Normal failures remove
staging; an abrupt stop can leave a hidden tree that the administrator may remove
after the publisher process has stopped. Retry builds from the workspace, never
from abandoned staging. Keep client enrollment/replay checks in place as well.

`publish REPOSITORY_DIR ID SEED SEQUENCE EXPIRES` remains the workspace metadata
command for development and existing callers. It replaces the signature and
index separately and does not maintain publisher release history or check a
self-contained dependency closure. Use `publish-release` for distribution.

Both commands check a present workspace `catalog.json` before signing. Its
complete package declarations must match the manifest set, including payload
hashes, lengths, executable flags and launch metadata. Package, architecture,
file, dependency, permission and association order and JSON formatting do not
change the comparison. Launch argument order remains significant.
Extra, missing or changed rows refuse before index replacement or release-sequence
reservation. Rebuild the reviewed catalog workspace after changing declarations.

The lock is captured through a nonblocking, no-follow descriptor and bounded to
8 MiB. It must be a regular single-link file owned by the effective publisher,
without group/other write access; final identity, size and permission checks
refuse replacement or removal. An absent lock preserves plain `pack`/`pack-root`
workspaces; other unsafe or unreadable entries refuse. The lock is not shipped
in the consumer release. This detects declaration drift, without authenticating
human review or preventing its owner from deliberately changing/removing it.
Keep publisher inputs stable. See [host publication qualification](../../tests/packages/catalog-publication-check.md)
for both APIs, unchanged signed bytes, explicit production refusals and measured
reader/comparison ownership; target application execution remains separate.

`pack` inventories ordinary payload files with paths, lengths, SHA-256 and
executable bits, and copies verified content into the repository. It replaces the
template's `files`. Symlinks/devices/sockets/path collisions are rejected. Include
upstream copyright/license documents. Packages, paths, dependencies, permissions
and MIME types are sorted, and JSON field order is fixed. Identical payload bytes,
sequence, expiry and seed produce identical index bytes and Ed25519 signature.
Binary build reproducibility remains the compiler/upstream build's responsibility.

V callers own the `Package` returned by `pkgcore.pack` and `pkgcore.pack_root`.
Call `package.close()` after use; repeated close is safe and leaves published
manifests and objects available. These replies survive retirement of caller
arguments, decoded templates, sibling replies and private materialization roots.
Package records borrowed from states, catalogs or plans must be retired through
their owning object instead. Both CLI commands encode and release their reply.

Packing retires replaced template inventories, partial walked inventories and
encoding/path scratch on success and failure. Copied objects use literal path
replacement, so a directory occupying a digest slot refuses publication instead
of receiving a nested object. Existing verified objects and retained partials
keep their existing recovery behavior. See
[packing ownership qualification](../../tests/packages/pack-ownership-check.md)
for cold/cache walks and failure/retry. The subsequent
[publisher filesystem qualification](../../tests/packages/publisher-io-ownership-check.md)
also measures admission, containment, locking and durability. Repeated cached
packing into an initialized workspace releases all measured storage after reply
close, including locked and late-walk refusals. This does not establish ownership
for first-time workspace creation or complete prepared-root/profile construction.
The subsequent [first workspace creation qualification](../../tests/packages/workspace-creation-ownership-check.md)
also covers new parents, publisher roots and private directories, plus cold first
packing and late refusals. Measurements initialize immutable JSON field metadata
before creating any output. Parent aliases and `alias/..` preserve filesystem
semantics; umask applies to new parents and explicit directory modes remain
enforced. Complete prepared-root/profile construction remains separate.

### Import a prepared guest root

`pack-root recipe.json /build/guest-root /build/new-repository` imports an explicit
selection from a prepared upstream root. Verify upstream signatures and obtain
redistribution permission before preparing that root. This command does not
authenticate upstream packages, solve their dependencies, run install scripts or
infer licenses. Record the complete app/runtime dependency closure in the Vinix
manifest and include the upstream copyright/license files among the selectors.

```json
{
  "format": 1,
  "manifest": {
    "id": "org.example.musl-runtime",
    "version": "1.0.0",
    "architecture": "aarch64",
    "name": "Example Linux runtime",
    "license": "GPL-2.0-or-later AND MIT",
    "kind": "runtime"
  },
  "entries": [
    {"source": "bin/vinix-linux-runner", "path": "bin/vinix-linux-runner"},
    {"source": "lib", "path": "lib"},
    {"source": "usr/lib", "path": "usr/lib"},
    {"source": "licenses", "path": "licenses"}
  ]
}
```

Both selector paths are relative; destinations cannot overlap. The input root
must be an ordinary directory and remain unchanged during import. File and
directory aliases are materialized into regular files in a private workspace;
absolute links resolve inside the captured **guest** root, never the publisher's
host filesystem. Relative parents are resolved after intermediate links and
cannot traverse above that root. Broken links, cycles, more than 40 link hops,
special files and oversized payloads fail. Input files/links are untouched.
Executable modes become 0755 and other file modes become 0644, with no inherited
setuid bits. The existing `pack` canonical inventory/signing rules then apply.
Identical materialized bytes produce identical metadata, regardless of selector
order or the upstream aliases. Do not select account databases, host settings,
devices or unrelated applications. Proprietary and firmware flags stay explicit
publisher declarations, subject to administrator policy.

Materialization is bounded before the final pack walk: at most 32,768 selected
or traversed entries per package, shared across every selector. Selected roots,
empty directories and each visit through an alias consume that same budget.
Directory enumeration stops at the smaller of 16,384 names and the remaining
budget, retiring partial name lists on refusal. A directory subtree cannot hide
unlimited empty-directory work behind a small regular-file inventory.

Destination directories have at most 128 levels, including parents named in a
selector destination. A file may sit beneath exactly 128 directories; a 129th
directory refuses before materialization. These are the final packer's depth
rules, applied during import. The final walk still checks the complete output,
including implicit destination parents, against its own entry limit. Existing
16,384-file, 4 GiB-per-file, 64 GiB-per-package and 40-link-hop limits remain.

Handled failures remove the private import workspace; its randomized name
includes the publisher process ID for diagnostics. A new import gets a fresh
budget. Source files, aliases and consumer state are untouched. See
[import traversal qualification](../../tests/packages/import-limits-check.md)
for exact boundaries, alias/selector accounting, descriptor cleanup and retry.

During materialization, each file and directory is resolved again through the
captured guest root and compared with its open descriptor. Changed identity,
length or executable bits refuse before packing. Directory names are compared
again after copying the subtree, so added, removed or renamed entries also
refuse. Guest-absolute aliases keep their guest meaning during these checks.

Unpinned `pack-root` imports hash each admitted regular file before copying and
compare the materialized bytes with that digest. Catalog imports use their
locked inventory digest instead. Same-size rewrites between hashing and
copying therefore refuse, as do changed pinned contents. A source refusal retires
the admitted private workspace before packing; retry after stabilizing the source.
If staging identities change or cleanup fails, the diagnostic identifies recovery
data to retain for inspection. These checks detect changes during traversal; they do
not take an atomic filesystem snapshot. Keep prepared contents stable throughout
publishing. See [source consistency qualification](../../tests/packages/import-capture-check.md).

Source lookup and its consistency rechecks retire pending paths, split components,
borrowed prefix buffers and link targets on success, restart and refusal. Expanded
restart paths are limited to 4096 bytes before allocating their output. Repeated
lookups therefore do not retain path scratch under the manual-free toolchain;
returned descriptors remain independent of that scratch. Guest-root, parent and
40-link rules stay unchanged. See [lookup ownership qualification](../../tests/packages/import-lookup-check.md).
This measures resolver/recheck storage, not complete import or packer retention.

Materialization also retires its directory ancestry, parent-construction and
file-opening scratch. Directory cycles compare captured device/inode values;
new parents retain the original umask behavior, and files still receive only
ordinary executable/data modes after source checks. Multiblock copying and
materialized digest comparison retain their checks on complete and refused
calls. See [materialization ownership qualification](../../tests/packages/import-materialization-ownership-check.md).

Private workspace creation and retirement now share a captured owner for the
temporary parent, private root, payload directory and manifest descriptor.
Checks refuse root/payload/manifest substitutions, manifest content changes and
unexpected root entries, retaining the tree for inspection. Each enumeration
opens a fresh directory description, so repeated checks cannot miss entries
through an exhausted cursor. Retirement uses the held parent even after a parent
rename, closes all descriptors and releases owned storage. If packing succeeded
before a later check or cleanup refusal, the diagnostic explicitly reports the
published package and its repository; published objects and manifests remain.
See [private import workspace qualification](../../tests/packages/import-workspace-check.md)
for 128 complete cold/pinned/refused imports with zero tracked retained V
allocations after JSON field metadata initialization, captured recovery cases
and both guest architectures. Complete publisher-profile construction remains
a separate ownership boundary.

`pack-root`, `pack-catalog` and the Native, SQLite and FFmpeg profile builders
share input-root admission. Empty and NUL-containing paths refuse. Redundant
trailing separators are stripped while preserving `/`, so a symlink at the
root's final component refuses even with trailing slashes. Each admitted root
is captured with directory, no-follow, nonblocking and close-on-exec flags and
checked as a directory before any destination parents are created. Parent
aliases retain ordinary path semantics. Subsequent pathname replacement cannot
redirect the captured namespace; source contents still need to stay stable.
Ordinary paths with trailing separators preserve canonical package/catalog
metadata. See [prepared-root qualification](../../tests/packages/prepared-root-check.md).

Prepared-root recipes reject unknown or duplicate fields (including escaped
spellings), null collections and mismatched JSON types before opening the input
root or creating an import workspace. `manifest`, `entries`, and each selector's
`source`/`path` are explicit. The omitted format still defaults to 1, and manifest
templates retain the same omitted-field defaults as `pack`.

The bounded recipe reader admits at most 8 MiB, 1,024 selectors and 1,024 bytes
per selector source/destination, with the existing manifest field/count bounds.
It owns the decoded template and selector fields and retires partial results on
refusal. Selector validation preserves equal/parent/child destination refusals
without allocating temporary path prefixes. Canonical output and source-root
admission are unchanged. See
[recipe decoding qualification](../../tests/packages/root-recipe-decode-check.md).

### Build a pinned application catalog

Pinned catalog decoding bounds metadata to 8 MiB, imports to 4,096, target names
to two 16-byte strings and import sources to 1,024 bytes. Existing selector and
manifest bounds apply within each import. Catalog recipes, manifests, dependencies
and payloads require complete declarations; source-template defaults cannot
silently fill a lock. Only omitted `window_protocol` retains its legacy zero.
The decoder owns its result and retires partial imports on failure. Architecture,
coverage, dependency and source-path validation still run before construction;
canonical locks and signatures retain their existing bytes. See
[catalog decoding qualification](../../tests/packages/catalog-decode-check.md).

`pack-catalog catalog.json /build/prepared-roots /build/new-workspace` builds an
entire publisher workspace in one operation. Prepare authenticated upstream
sources and their redistribution notices first. Inventory them with `pack-root`,
review its returned package metadata and complete file records, then retain those
records in the catalog lock. The builder never guesses libraries, architecture,
permissions, licenses or publisher trust from an upstream installation.

| Field | Meaning |
| --- | --- |
| `format` | Required integer `1`. |
| `architectures` | Required nonempty list of distinct `aarch64`/`x86_64` targets. |
| `packages` | Required nonempty list of at most 4,096 imports. |
| `packages[].source` | `aarch64`, `x86_64` or `shared`, optionally preceded by profile directories such as `media/aarch64`, beneath the prepared-roots directory. |
| `packages[].recipe` | A format-1 prepared-root recipe, with its complete manifest and explicit selectors. |
| `recipe.manifest.files` | Required, nonempty pinned inventory: every file has explicit `path`, `sha256`, `bytes` and `executable`. |
| `recipe.manifest.proprietary`, `firmware` | Required booleans, including explicit `false` declarations. |

Each target-specific import's final source component must match its manifest
architecture. Data declared `all` uses a final `shared` component. Optional
profile components are valid package identifiers; source paths have at most eight
components and retain the normal relative-path byte limit. Every ID/version must
cover every declared target;
duplicate identities and mixed shared/target-specific versions fail. Explicit
runtime runners and every dependency must resolve for each advertised version.
As in release publication, `all` data must resolve on both supported hosts.
The recipe rejects unknown fields, duplicate fields (including escaped spelling),
missing disclosures and missing file pins. The existing 8 MiB metadata limit
applies, and normal package/selector bounds still apply.

Catalog locks require complete manifest, dependency and payload declarations,
using the same fields as signed indexes; only legacy `window_protocol` may be
omitted at zero. All fields have their declared JSON types. Null collections,
quoted counters, fractional/overflowing integers and unknown/duplicate fields
are refused before importing, staging or composing a lock. Canonical output for
valid existing complete locks is unchanged. See
[publisher schema qualification](../../tests/packages/publisher-schema-check.md).

The builder captures every selected source directory before copying any package.
Every profile/source component must be an ordinary directory; ancestor and final
symlinks are refused. Replacing a captured profile path cannot redirect the import.
Guest symlinks resolve beneath that captured architecture root using `pack-root`
rules. Unexpected files, wrong sizes or changed executable status fail before
copying those files; changed bytes and missing pins also fail. There is no
fallback to an unpinned source, another architecture or a host library.

Imports remain in a private staging directory. Space checks cover unique objects,
metadata, the largest materialized package and a 64 MiB reserve, with a separate
check of the temporary filesystem. Before publication, the builder verifies all
manifests, objects and canonical recipe again. Success atomically publishes a
new 0700 workspace containing `objects`, `manifests` and `catalog.json`; an
existing destination is never replaced. Failed builds retire their captured
ordinary staging directory. An abrupt process kill can leave an unpublished private
`.vinix-catalog-*` directory; inspect/remove that owned directory and retry with
a new destination. A reported parent-directory flush failure means the workspace
is already visible and needs storage verification before signing.

Workspace construction, strict composition and explicit-host composition retain
no-follow parent/root descriptors and recheck their identities after checkpoints.
Cleanup inventories the captured tree through its held parent before unlinking;
replaced or unsafe roots remain for inspection with the original failure and a
cleanup-refusal diagnostic. Renaming the parent cannot redirect cleanup into a
replacement. Exclusive rename and its final flush use that same parent; failures
after publication retain the complete artifact, including when the visible
parent has changed. Inspect the captured directory and restore stable paths
before retrying. See [catalog export qualification](../../tests/packages/catalog-export-check.md).

Success emits one format-1 JSON object with `directory`, sorted `architectures`,
`package_count`, `object_count` and `catalog_sha256`. The digest covers the exact
canonical `catalog.json` bytes. Package/selector/file ordering and input JSON
whitespace do not change canonical output. Identical pinned inputs produce
identical workspace manifests; the normal release publisher then produces the
same index/signature for the same sequence, expiry and seed.

The V API returns owned `CatalogInfo` metadata. Its directory, digest and
architecture strings remain valid after the builder retires its decoded plan:

```v
mut info := pkgcore.pack_catalog(recipe_file, prepared_roots, destination)!
defer { info.close() }
```

`close()` is idempotent, resets the reply and leaves the published workspace
available. Metadata admission, canonical encoding and disk-budget planning finish
before opening prepared roots or creating destination parents. The plan owns
its decoded catalog and deduplication map; handled refusals retire partial state.
Budget estimates retain the original unique-object accounting, largest-package
scratch space, 8 KiB per budgeted entry and 64 MiB reserve. Catalog import also
retires each independently packed manifest after checking it against the lock.
See [workspace ownership qualification](../../tests/packages/catalog-plan-check.md)
for measured planning lifetimes and publication/result checks.

Complete catalog construction also retires temporary-filesystem paths, manifest
verification names, object-map key copies and wrapped importer errors. Recursive
publisher flushing owns its names, child paths and stack inspection records on
success and refusal. After JSON initialization, the
[complete builder checks](../../tests/packages/catalog-builder-check.md) measure
280 calls across 35 cases, exact canonical retries and preserved recovery data;
both guests cover ten selected cases. These checks preserve the package format,
deduplication and existing directory traversal/durability rules. Release builder
ownership has its [separate check](../../tests/packages/release-owner-check.md);
broader application acceptance remains open.

```sh
vinix-package pack-catalog catalog.json /build/prepared-roots /build/new-workspace
vinix-package publish-release /build/new-workspace company /secure/publisher-seed 1 EXPIRES_UNIX /build/new-release
```

Expose the release directory to consumers and enroll its authenticated public key
through the existing repository workflow. Catalog construction emits no signed
index, generates no key and accepts no license on behalf of consumers. The
canonical workspace lock records that import; later manual `pack`/`pack-root`
changes must still match its declarations before either publication command can
sign. Rebuild the reviewed lock/workspace for a changed catalog.
This publisher workflow does not authenticate upstream archives or qualify the
applications' executable/runtime ABI or graphical sessions.

### Compose application catalogs

`compose-catalog NEW_LOCK_DIRECTORY PROFILE CATALOG.json [PROFILE CATALOG.json...]`
combines between one and 64 complete reviewed catalog locks. Each profile ID must
be distinct and valid. All inputs must cover exactly the same architecture set;
duplicate package ID/architecture/version identities are refused, even if their
metadata matches. Package count, source depth, file pins, disclosures, target
coverage and complete runtime dependency closures are checked again on the
combined catalog. Composition retains every manifest and selector unchanged.

Sources acquire the profile prefix: `aarch64` from `sqlite` becomes
`sqlite/aarch64`. This keeps unrelated loaders and libraries in separate prepared
roots, even when they share filenames. Existing scoped sources can be composed
again within the eight-component bound. For a grouped `pack-catalog` import,
prepare ordinary directories matching these prefixes. Guest payload aliases
inside each captured architecture root retain `pack-root` rules.

`compose-catalog-for ARCH NEW_LOCK_DIRECTORY PROFILE CATALOG.json [PROFILE CATALOG.json...]`
explicitly builds a single-host catalog from complete inputs with different
architecture sets. `ARCH` is exactly `aarch64` or `x86_64`. Every input must
declare that host; unsupported profiles are refused, never silently omitted.
The composer validates each entire input before selection, including metadata,
coverage, pins and dependency closures for the other host. It then retains the
requested host's variants and all shared (`architecture: "all"`) packages,
prefixes their source paths and validates the combined closure. Each selected
manifest and selector remains unchanged. Missing payload roots for the omitted
host do not need to be staged for `pack-catalog`.

The existing strict command still requires identical input architecture sets.
The explicit command returns the same format-1 result and provenance schema:
`architectures` contains only the requested host, and `sources` binds the full
canonical input locks, including omitted variants. Changing an omitted variant
therefore changes provenance even when the output catalog digest stays the same.
Shared package identity collisions still refuse composition. Neither command
provides binary translation or creates missing application/runtime variants.

For example, prepare native roots at `/build/roots/native/{aarch64,x86_64}` and
Apple roots at `/build/roots/apple/aarch64`, then use:

```sh
vinix-package native-catalog 1.0.0 /build/roots/native /build/native-lock
vinix-package apple-catalog /build/apple-recipes /build/roots/apple /build/apple-lock
vinix-package compose-catalog-for aarch64 /build/arm-lock native /build/native-lock/catalog.json apple /build/apple-lock/catalog.json
vinix-package pack-catalog /build/arm-lock/catalog.json /build/roots /build/arm-workspace
```

This release contains the AArch64 native apps and Apple runtime closure. The
same composition request for `x86_64` refuses the Apple input. See
[target selection qualification](../../tests/packages/composition-target-check.md).

For the qualified SQLite and FFmpeg profiles, prepare this layout (copy the
prepared roots into these directories while preserving their file modes):

```text
/build/roots/sqlite/aarch64/...
/build/roots/sqlite/x86_64/...
/build/roots/media/aarch64/...
/build/roots/media/x86_64/...
```

```sh
vinix-package sqlite-catalog 3.53.4 1.0.0 /build/roots/sqlite /build/sqlite-lock
vinix-package ffmpeg-catalog 1.0.0 /build/roots/media /build/media-lock
vinix-package compose-catalog /build/combined-lock sqlite /build/sqlite-lock/catalog.json media /build/media-lock/catalog.json
vinix-package pack-catalog /build/combined-lock/catalog.json /build/roots /build/combined-workspace
vinix-package publish-release /build/combined-workspace company /secure/publisher.seed 1 EXPIRES_UNIX /build/combined-release
```

#### Pack from independent profile directories

`pack-catalog-profiles CATALOG.json NEW_WORKSPACE PROFILE PREPARED_ROOTS...`
packs a composed lock directly from the existing prepared roots. Supply one
directory for each outer profile prefix in the lock. For example, if `sqlite`
and `media` already have prepared roots in different directories, use the
combined lock from `compose-catalog` with the following command.

```sh
vinix-package pack-catalog-profiles /build/combined-lock/catalog.json /build/combined-workspace \
  sqlite /build/sqlite-inputs/base media /build/ffmpeg-inputs/roots
```

`sqlite/aarch64` resolves to `aarch64` inside the supplied `sqlite` directory.
Nested names such as `media/ffmpeg/x86_64` resolve under `media` and still require
ordinary directories for each remaining component. A selected-host lock requires
only its selected architecture and any shared sources. Missing, duplicate or
unused profile mappings and unscoped sources refuse. Packing captures the roots,
verifies the same inventory pins and publishes the same canonical workspace as
the grouped import. Review and sign it through the existing publisher workflow.

V callers use `pkgcore.pack_catalog_profiles` with an array of
`pkgcore.CatalogProfileRoot` values. `CatalogInfo.close()` retires the owned
reply. See [composition and packing qualification](../../tests/packages/composition-target-check.md).

#### Composition receipts and ownership

The composer checks destination space plus a 64 MiB reserve and atomically
publishes a new private 0700 directory with `catalog.json` and `composition.json`.
The latter records sorted profile IDs, canonical input-lock SHA-256 digests,
combined catalog digest, architectures and package count, without host input
filenames. Input order and JSON formatting do not change these bytes. The CLI
returns format-1 JSON with `directory`, `catalog`, `catalog_sha256`,
`architectures`, `package_count` and `sources` (`id`, `catalog_sha256`).
Keep the provenance file with the reviewed lock; `pack-catalog` imports the
combined lock through its existing pinned workflow.

The V APIs `pkgcore.compose_catalog` and `pkgcore.compose_catalog_for` return
owned `CompositionInfo` metadata. Retire it after its last use:

```v
mut info := pkgcore.compose_catalog_for('aarch64', sources, destination)!
defer { info.close() }
```

Its strings, architecture list and source records are independent of caller
arguments and temporary plans. `close()` is idempotent and only releases metadata;
the published directory remains available. Each complete input catalog is
validated and retired before the next is read. Selected records accumulate as
bounded JSON bytes, then undergo the same combined validation and canonical
encoding. Format-1 catalog, provenance and CLI result bytes remain unchanged.
See [composition ownership qualification](../../tests/packages/composition-ownership-check.md)
for tracked planning/refusal lifetimes and target checks.

An existing destination is never replaced. Failures remove the private staging
directory; an abrupt kill can leave an unpublished `.vinix-composition-*`
directory. A parent-flush diagnostic after publication requires storage
verification. No payload acquisition, consumer state/trust changes, signing or
license acceptance occur. A composed release uses its publisher's one key;
composition does not merge independently signed repositories or authenticate
upstream inputs. See [qualification](../../tests/packages/composition-check.md).

### Publisher profile staging

The native SDK, SQLite, FFmpeg, Wine and Apple publisher profiles capture their
private root, payload inventory and catalog-lock directories. They recheck those
identities after creation, each imported package and readiness. A replaced child
prevents cleanup of the private tree; the diagnostic retains both the original
error and the recovery path. Publication moves only the reviewed lock from the
held root into the held parent using exclusive rename. Temporary inventories
are retired separately. A flush, changed parent or inventory cleanup failure
after rename reports that the catalog was published and retains it. Inspect
that saved lock before retrying to a new destination. Source validation,
license/runtime declarations, host coverage and canonical pins still apply. See
[publisher profile export qualification](../../tests/packages/profile-export-check.md).

### Native SDK publisher profile

`native-catalog VERSION PREPARED_ROOTS NEW_LOCK_DIRECTORY` emits a pinned catalog
for the existing Hello, Counter and Memo applications. `VERSION` is a canonical
three-component package version applied to all three apps in this fixed profile.

V callers of `pkgcore.native_catalog` own the returned `NativeProfileInfo` and
should call `info.close()` after use. Its version, paths, digest and architecture
names survive retirement of the caller's arguments. Close is idempotent and
does not delete the published lock. The CLI releases its reply after encoding.
One internal owner retires fixed templates, partial packed inventories and
canonicalization metadata on success and refusal. See
[native profile ownership qualification](../../tests/packages/native-profile-ownership-check.md)
for the measured metadata boundary. The subsequent
[complete native builder qualification](../../tests/packages/native-builder-check.md)
covers all call storage after one-time JSON metadata initialization: source/ELF
admission, disk budgeting, all six partial inventories, publication, retirement
and reply/error disposal. Repeated successes and refusals retain zero tracked V
allocations under a 32-descriptor limit, with exact canonical retries and saved
locks after publication errors. First-call JSON metadata, other complete profile
builders and broader release/runtime qualification remain separate.

Each of `PREPARED_ROOTS/aarch64` and `PREPARED_ROOTS/x86_64` must contain:

```text
bin/package-hello
bin/counter
bin/memo
licenses/application-sdk-MIT.txt
licenses/v-MIT.txt
licenses/musl-MIT.txt
```

Executables must be ordinary, executable, static ELF64 images for the declared
host, without an ELF interpreter. ELF headers must declare the supported 64-byte
header and 56-byte program entries. Nonempty segment file ranges must fit the
captured file; load segments need valid memory sizes and alignment. Static and
PIE entries must point into file-backed executable load segments. PIE images
need exactly one absolute, NUL-terminated interpreter of at most 4096 bytes
including the terminator; shared libraries and static images cannot declare one.
The checks admit target/format structure; they do not prove every instruction,
syscall, library function or application behavior. See
[ELF admission qualification](../../tests/packages/elf-profile-check.md).
Notices must be nonempty ordinary files of at most 1 MiB. Root directories
cannot be aliases; the importer captures both target directories before copying.
Imported executable bytes and notice sizes are checked again before publication.
All fixed profiles require their exact declared file inventory after import;
see [inventory qualification](../../tests/packages/profile-inventory-check.md).

The six manifests retain the example contracts: Hello has `files` permission,
`text/plain` association and no window protocol; Counter has only `display` and
protocol 1; Memo has only `display` and protocol 2. All use SDK 1, license MIT,
no shared runtime and explicit false proprietary/firmware flags. Each app carries
its three redistribution notices. This profile grants no additional capability.
Updating statically linked SDK, V or musl code requires a newly reviewed
application build/version; these apps have no independently updated runtime.

The service preflights destination and temporary-filesystem space, inventories
payload hashes, canonicalizes complete target coverage and atomically publishes
only `catalog.json` to a new private lock directory. Failures remove the private
staging workspace; abrupt termination can leave an unpublished
`.vinix-native-profile-*` directory. A directory-flush error after publication
requires checking the named published destination before retrying.

Use the [combined V builder](../../examples/package-catalog/README.md) to compile
all six applications and produce prepared roots, the reviewed lock, a private
publisher workspace and an artifact receipt. For separately prepared roots:

```sh
vinix-package native-catalog 1.0.0 PREPARED_ROOTS NEW_NATIVE_LOCK
vinix-package pack-catalog NEW_NATIVE_LOCK/catalog.json PREPARED_ROOTS NEW_WORKSPACE
```

The lock also works with `compose-catalog` alongside SQLite and FFmpeg profiles;
place roots under matching profile subdirectories when importing a composed
lock. Publishing, authenticated key enrollment, installation review and account
selection remain explicit. The examples' local builders and manifests remain
supported. See [native catalog qualification](../../tests/packages/native-catalog-check.md).

### SQLite CLI publisher profile

`sqlite-catalog SQLITE_VERSION RUNTIME_VERSION PREPARED_ROOTS NEW_LOCK_DIRECTORY`
inventories a specific Linux application closure and emits its reviewed catalog
lock. Both `PREPARED_ROOTS/aarch64` and `PREPARED_ROOTS/x86_64` must exist, each
with these ordinary payloads and redistribution notices:

```text
bin/sqlite3                 musl PIE command-line executable
bin/vinix-linux-runner      static SDK 1 runner
lib/libc.so                musl shared loader/libc
lib/libsqlite3.so.0         shared SQLite library
licenses/sqlite-COPYRIGHT
licenses/musl-COPYRIGHT
licenses/vinix-COPYING
```

The profile applies the same ELF64 target, segment, entry and interpreter
checks as the native profile, with an interpreter on the PIE CLI and none on
the static runner or shared libraries. It checks imported object bytes again.
Executable payloads are limited to 512 MiB each; notices must be nonempty and
at most 1 MiB.
The imported inventory must contain every declared file at its exact path, with
notice sizes checked again. A directory substituted after preflight cannot
replace a required notice, executable or library in the catalog lock.
SQLite and FFmpeg additionally check every packaged `DT_NEEDED` dependency
against the application and its declared runtime's library directories. Missing
or ambiguous basenames/SONAMEs, invalid dynamic metadata, differing musl loader
aliases and ambient search paths refuse publication. Only bounded `$ORIGIN`
paths into those same packaged directories are accepted. See
[ELF dependency admission](../../tests/packages/elf-closure-check.md) for limits,
both-target real-input checks and ownership measurements.
This structural check does not identify an arbitrary file as genuine SQLite,
authenticate its source or certify its library ABI. The publisher declares the
numeric SQLite version and a runtime version in `>=1.0.0,<2.0.0`, and must build
and qualify that closure before signing it.

The lock contains four pinned packages: `org.sqlite.cli` and
`org.vinix.sqlite-runtime` for each architecture. The application contains the
CLI and SQLite notice. Its separate runtime contains the runner, library, musl
loader/libc and all three notices; the same musl bytes are also installed at
`lib/ld-musl-ARCH.so.1`. The application declares a runtime dependency in
`>=1.0.0,<2.0.0`, so a qualified compatible library update can leave the CLI
package unchanged. Changes outside that range require a revised application
contract. Licenses remain visible in package metadata and payloads; proprietary
and firmware disclosures are explicitly false for this profile.

The CLI requests no optional permissions or associations. In Software, select
the installed SQLite application and choose **Launch in Terminal**. From an
existing Terminal, use `vinix-package run-terminal org.sqlite.cli`; it opens
`@DATA@/database.sqlite3` in the ordinary account's private app data directory.
SQLite WAL, journals and temporary files stay inside the existing sandbox
contract. The baseline file operations include advisory locks (`flock`), which
operate on open file descriptors and grant no additional paths. The launcher's
descriptor-closing rules still apply. Arbitrary home-directory databases,
document arguments and extension loading are outside this profile. Uninstall
removes the app/runtime closure and registrations while retaining the database;
rollback also retains it.

Success atomically publishes a new 0700 directory containing only `catalog.json`
and returns format-1 JSON with `profile: "sqlite-cli"`, `directory`, `catalog`,
`catalog_sha256`, both versions and `architectures`. No key, signed index or
consumer enrollment is created. The usual captured-root import, free-space
checks, canonical metadata and no-overwrite rules apply. Handled failures remove
temporary payloads; an abrupt kill can leave a private `.vinix-sqlite-profile-*`
directory for inspection and removal. Keep prepared roots stable and review the
lock; `pack-catalog` rejects changes to its pinned inputs.

V API callers own the returned `SqliteProfileInfo` and release it with
`info.close()`. Its strings and architecture list are independent of the caller
arguments; repeated close is safe and leaves the published lock available.
The CLI closes its reply after encoding. The
[complete SQLite builder qualification](../../tests/packages/sqlite-builder-check.md)
measures templates, partial imports, canonicalization, preflight, publication,
retirement and reply/error disposal after one-time JSON metadata initialization.
Other complete publisher/catalog/release builders remain separate boundaries.

```sh
vinix-package sqlite-catalog 3.53.4 1.0.0 /build/sqlite-roots /build/sqlite-lock
vinix-package pack-catalog /build/sqlite-lock/catalog.json /build/sqlite-roots /build/sqlite-workspace
vinix-package publish-release /build/sqlite-workspace company /secure/publisher-seed 1 EXPIRES_UNIX /build/sqlite-release
```

The maintained [SQLite qualification](../../tests/packages/sqlite-profile-check.md)
builds unmodified, hash-pinned upstream SQLite using V orchestration, then checks
real database, library upgrade, rollback and offline reinstall behavior on both
hosts. The fixture publisher key is for testing; it is not a supported public
repository or an enrollment decision for users.

## Manifest

```json
{
  "id": "org.example.editor",
  "version": "1.0.0",
  "architecture": "aarch64",
  "name": "Example Editor",
  "description": "A text editor for project documents",
  "homepage": "https://example.org/editor",
  "license": "MIT",
  "proprietary": false,
  "firmware": false,
  "kind": "native",
  "runtime": "",
  "entrypoint": "bin/editor",
  "arguments": [],
  "permissions": ["files"],
  "associations": ["text/plain"],
  "dependencies": [],
  "files": [],
  "sdk": 1
}
```

IDs begin with lowercase ASCII and contain lowercase letters, digits, dot, dash
or underscore, at most 128 bytes. Versions have three numeric components without
leading zeros/prereleases. Architecture is the **Vinix host target**, `aarch64` or
`x86_64`. Only data declares `all`; publish binaries for the actual qualified
host/runtime combination. No implicit architecture aliases/fallback exist.

Generated file records are
`{"path":"bin/editor","sha256":"64 lowercase hex characters","bytes":1234,"executable":true}`.
There are no setuid bits, device nodes, link instructions, absolute output paths
or package scripts. Limits: 16,384 files, 4 GiB/file, 64 GiB/package, 8 MiB per
index/combined cached snapshot/state record. Relative paths have no dot/parent or
empty components, backslashes or controls, and are at most 1,024 bytes.

`permissions` is an explicit set of at most five distinct SDK-1 grants:
`audio`, `display`, `files`, `network` and `process`. Empty sets are valid; order
does not change access. Duplicate, unknown or excess entries are refused during
manifest preflight, signed catalog admission and stored-state validation. They
are also refused in package reviews, Software views and launcher registration.
Readers preserve the authenticated declarations rather than dropping repeats.
Correct source manifests and publish a newer signed sequence; damaged retained
state follows the existing administrator recovery procedure.

The MIT SDK's `appsdk.valid_permissions(values)` checks this borrowed list
without allocating or changing it. Publication, package admission, presentation
and `Context.validate()` share that predicate. Context environment output keeps
its existing canonical grant order. See
[permission-contract qualification](../../tests/packages/permission-contract-check.md).

Dependencies are
`{"id":"org.example.runtime","minimum":"2.0.0","before":"3.0.0"}`.
Minimum is inclusive, before exclusive; either may be empty. Each ID appears once.
Encode runtime/API compatibility in these bounds. Virtual providers, optional
dependencies and external solver hooks are outside format 1.

### FFmpeg local media publisher profile

`ffmpeg-catalog RUNTIME_VERSION PREPARED_ROOTS NEW_LOCK_DIRECTORY` inventories
the pinned FFmpeg **8.0.1** local media profile on AArch64 and x86_64. Its three
packages are `org.ffmpeg.cli`, `org.ffmpeg.probe` and
`org.vinix.ffmpeg-runtime`. Both applications declare only `files`, share the
runtime in the compatible `>=1.0.0,<2.0.0` range, and use the packaged static
Linux runner and musl loader. Firmware/proprietary flags remain false.

Each `PREPARED_ROOTS/aarch64` and `PREPARED_ROOTS/x86_64` contains:

```text
bin/ffmpeg, bin/ffprobe                 ELF64 musl PIE applications
bin/vinix-linux-runner                  static target V SDK runner
lib/libc.so                            target musl loader/library
lib/libavcodec.so.62, libavdevice.so.62
lib/libavfilter.so.11, libavformat.so.62
lib/libavutil.so.60, libswresample.so.6, libswscale.so.9
licenses/ffmpeg-LICENSE.md, ffmpeg-COPYING.LGPLv2.1
licenses/musl-COPYRIGHT, vinix-COPYING, v-COPYRIGHT
sources/ffmpeg.tar.xz                   exact pinned upstream source archive
sources/build.json                     retained build command vectors
sources/linux-runner.v, ffmpeg-build.v, ffmpeg-source.json
```

The source archive's length and SHA-256 must match
[ffmpeg-source.json](../../tests/packages/ffmpeg-source.json). ELF format,
architecture, load/entry structure, bounded interpreter path and ordinary
executable metadata are checked before import and again on captured payload
objects. All notices/build sources
are required, nonempty and bounded, including in the imported inventory. Every
declared file must retain its exact path: substituting a directory for the
source archive cannot skip the archive's length, hash and mode checks.
Symlinks are materialized within captured
guest roots. The output is a canonical `catalog.json` only; temporary payload
copies are removed. Both architectures, closure, source pin, disk reserve and
new destination requirements are enforced before publication. `pack-catalog`
subsequently rechecks the exact inventory pins.

The V builder [ffmpeg-build.v](../../tests/packages/ffmpeg-build.v) checks the
archive pin, snapshots and extracts the unmodified upstream source, invokes its
configure/make build with target musl compilers, and compiles the V SDK runner.
It disables automatic external dependencies, GPL/nonfree options, network,
hardware acceleration and assembler optimizations. The enabled local media
subset includes AVI/MPEG-4, WAV/PCM, raw video, generated test video/sine audio,
scale/format and audio resampling. This profile is deliberately narrower than
an unrestricted Alpine FFmpeg installation. The upstream
[license description](https://ffmpeg.org/doxygen/trunk/md_LICENSE.html) explains
the LGPL/GPL configuration split. LGPL notices and corresponding
upstream source are retained with the runtime; runtime versions are an explicit
publisher compatibility declaration, not inferred ABI certification.

V callers own the dynamic metadata returned in `FfmpegProfileInfo` and release it
with `info.close()`. Replies are independent of caller inputs; repeated close is
safe and preserves the published lock. The CLI closes its reply after encoding.
The [ownership qualification](../../tests/packages/ffmpeg-owner-check.md) covers
templates, partial imports, canonicalization, preflight, publication, retirement
and reply/error disposal after JSON metadata initialization. Both guests check
the metadata boundary and an explicit subset of complete-call cases using the
full reviewed source archive. Other profile/catalog/release owners remain separate.

```sh
ffmpeg-build /secure/ffmpeg-8.0.1.tar.xz /build/new-ffmpeg-inputs
vinix-package ffmpeg-catalog 1.0.0 /build/new-ffmpeg-inputs/roots /build/new-ffmpeg-lock
vinix-package pack-catalog /build/new-ffmpeg-lock/catalog.json /build/new-ffmpeg-inputs/roots /build/new-ffmpeg-workspace
vinix-package publish-release /build/new-ffmpeg-workspace company /secure/publisher.seed 1 EXPIRES_UNIX /srv/new-ffmpeg-release
```

The source pin records exact bytes from the official upstream HTTPS archive;
it does not verify the upstream PGP signature or enroll a consumer publisher.
Authenticate upstream delivery and review the configuration before public
publication. [Qualification](../../tests/packages/ffmpeg-profile-check.md)
covers the retained compiler/kernel tuple and enabled media subset.

### Neovim terminal publisher profile

`neovim-catalog RUNTIME_VERSION PREPARED_ROOTS NEW_LOCK_DIRECTORY` pins Neovim
**0.12.5** as `org.neovim.editor` and its separately versioned
`org.vinix.neovim-runtime` on AArch64 and x86_64. The application declares
`files` and `process`, requires runtime `>=1.0.0,<2.0.0`, and requests no network
or display access. Both editor and V adapter must be static target ELF files;
the profile checks their captured load/entry structure and refuses dynamic
metadata before and after import.

The [V builder](neovim-build.v) acquires eight SHA-pinned upstream archives,
extracts fresh target source trees and builds with host generators and target
musl tools. It retains source inventories, literal build commands and licenses,
including the GCC runtime exception. Each prepared architecture root contains
`bin/nvim`, `bin/vinix-neovim-runner`, the complete installed
`share/nvim/runtime`, redistribution notices and the pinned sources/build tools.
The profile checks required runtime data, nonexecutable data modes, bounded
notices and exact archive pins through the captured importer. `pack-catalog`
then rechecks the resulting lock's complete file inventory.

The signed manifest supplies generation-specific runtime data and editor paths
to the adapter. It sets `VIMRUNTIME`, removes ambient `VIM` and executes the
editor directly with literal user arguments, preserving `/proc/self/exe` for
the TUI subprocess. The build selects libuv's existing no-io_uring fallback
through one exact, drift-checked branch change without changing sandbox grants.
Lua 5.1, LPeg, Vimscript syntax and tree-sitter core are included; grammar DSOs,
LuaJIT, external providers and language servers are not bundled.

See [build, publication and qualification commands](../../tests/packages/neovim-check.md).
The paired native check covers real ordinary-user terminal input, resize and
save, live generation leases, signed runtime update/rollback and offline cached
reinstall with retained documents. Its kernels require the PTY epoll correction
in `a83652ec9`. Retained source/tool/output pins do not establish a hermetic
toolchain build, and these raw-initramfs fixtures do not qualify release-image
boot or the whole advertised catalog. Publisher enrollment remains separate.

An explicit `org.neovim.editor` root and matching lock in the protected format-2
target release declaration selects signed acquisition for legacy `neovim` setup
requests. The explicit installer and pending-request execution both recheck it
and ask Software to show its existing read-only release review. The fixed
same-account broker action accepts no package, path, confirmation or apply
argument. Invalid declarations and failed delivery refuse fallback; absent
declarations and unrelated legacy choices keep their existing behavior. The
service validates the signed closure and still requires confirmation and
administrator approval. See [routing qualification](../../tests/packages/signed-legacy-routing-check.md)
for host behavior, sanitizer coverage and both target builds; this does not
enroll a publisher or qualify a new native routing UI workflow.

The compositor admits that review action for any nonempty protected release
set whose advertised roots all have exact locks, including native applications
without a legacy picker mapping. It checks the complete captured declaration
and rejects additional action fields before opening it. This read-only route
does not extend the legacy `neovim` mapping or grant install approval.

### Wine Win64 publisher profile

`wine-catalog RECIPE_DIRECTORY PREPARED_ROOTS NEW_LOCK_DIRECTORY` inventories a
publisher-supplied Win64 application and a separately versioned Wine runtime for
both hosts. It produces the same canonical lock consumed by `pack-catalog`,
`compose-catalog` and `publish-release`. It does not download Wine, select a
publisher, accept proprietary terms or turn a host-wide Wine installation into
an isolated runtime.

V callers own the dynamic metadata returned in `WineProfileInfo` and release it
with `info.close()`. Replies are independent of decoded templates and caller
paths; repeated close is safe and preserves the published lock. The CLI closes
its reply after encoding. The [ownership qualification](../../tests/packages/wine-owner-check.md)
covers complete successful/refused calls, partial templates/imports, PE/native
launcher preflight, canonicalization and publication after JSON initialization.
Both guests check metadata ownership and twelve selected complete-call cases;
real Wine/translation execution remains a separate qualification boundary.

Supply four ordinary bounded prepared-root recipe files:

```text
recipes/aarch64/application.json     roots/aarch64/...
recipes/aarch64/runtime.json
recipes/x86_64/application.json      roots/x86_64/...
recipes/x86_64/runtime.json
```

Each application template must declare `kind: "windows"`, its exact host
`architecture`, `runtime`, `entrypoint: "bin/wine-runner"`, and a first argument
of `"@APP@/bin/program.exe"`. Its sole dependency names that runtime and provides
both `minimum` and `before` version bounds. Select individual source files for
`bin/program.exe` and `licenses/application-LICENSE.txt`, plus any resources and
additional notices. The program must be an ordinary x86-64 PE32+ GUI or console
application with a file-backed executable entrypoint; DLLs, PE32/i386, ARM64 PE,
EFI images, truncated headers and out-of-file sections refuse. Unix executable
permission on the PE payload is unnecessary.

Each runtime template declares `kind: "runtime"`, its exact host architecture,
version and license. It selects a statically linked **native host ELF** at
`bin/wine-runner`, `licenses/runtime-LICENSE.txt`, and every loader, translator,
Wine binary, library and resource needed by its launcher. Enumerate individual
files, not recursive directories, with at most 1024 selectors per recipe.
Runtime dependencies, app-launch metadata and
permissions are empty: the application's declared grants control execution.
The AArch64 launcher must supply its own x86-64 translation path. No architecture
alias or automatic host/guest substitution exists. The profile checks the native
launcher and PE structure, not arbitrary runtime library formats or API coverage.

For example, an application recipe can use:

```json
{
  "manifest": {
    "id": "org.example.editor", "version": "1.0.0",
    "architecture": "aarch64", "name": "Example editor",
    "license": "Example-EULA", "proprietary": true, "kind": "windows",
    "runtime": "org.example.wine", "entrypoint": "bin/wine-runner",
    "arguments": ["@APP@/bin/program.exe"],
    "permissions": ["files", "process", "display"], "associations": ["text/plain"],
    "dependencies": [{"id":"org.example.wine","minimum":"1.0.0","before":"2.0.0"}]
  },
  "entries": [
    {"source":"app/editor.exe","path":"bin/program.exe"},
    {"source":"licenses/editor.txt","path":"licenses/application-LICENSE.txt"}
  ]
}
```

The corresponding runtime recipe starts with:

```json
{
  "manifest": {
    "id": "org.example.wine", "version": "1.0.0", "architecture": "aarch64",
    "name": "Example isolated Wine runtime", "license": "LGPL-2.1-or-later",
    "kind": "runtime"
  },
  "entries": [
    {"source":"runtime/wine-runner","path":"bin/wine-runner"},
    {"source":"licenses/wine.txt","path":"licenses/runtime-LICENSE.txt"}
  ]
}
```

Add the complete reviewed runtime closure to `entries`; these two selectors
alone are not a usable Wine runtime. Duplicate both templates for x86_64 with
that explicit architecture and its matching native launcher. All other manifest
declarations must agree across hosts, including licenses, proprietary flags,
permissions, arguments and dependency ranges. Source selectors and payload bytes
may differ. Templates have no `files` pins: the profile records exact imported
hashes, lengths and executable flags. All `licenses/` payloads must be nonempty
and at most 1 MiB. The runtime's license expression and notices must cover its
complete closure; the profile cannot determine redistribution rights.

```sh
vinix-package wine-catalog /build/recipes /build/roots /build/new-wine-lock
vinix-package pack-catalog /build/new-wine-lock/catalog.json /build/roots /build/new-wine-workspace
vinix-package publish-release /build/new-wine-workspace company /secure/publisher.seed 1 EXPIRES_UNIX /srv/new-wine-release
```

Success returns format-1 JSON with `profile: "wine-win64"`, `directory`,
`catalog`, `catalog_sha256`, `application`, `version`, `runtime`,
`runtime_version` and `architectures`. Inputs remain unchanged. Both targets,
file selectors, space and required notices are checked before staging. Imported
PE/launcher bytes and complete inventories are checked again before canonical
lock publication. A handled failure removes private staging and leaves no new
lock; existing/concurrently created destinations are preserved. An abrupt kill
can leave a private `.vinix-wine-profile-*` staging directory for inspection.

The runtime remains an ordinary signed dependency. Updating its version within
the declared compatibility interval need not change the application; normal
review, rollback, policy, provenance and launcher/removal rules apply. Publishing
never grants consumer license acceptance. Wine prefix state uses the existing
per-user `WINEPREFIX` under private app data and follows the normal retained-data
contract. The launcher must keep generation leases valid while child processes
use runtime files and must not depend on host-global paths or unrequested grants.
Wine IPC, display, process lifetime, translated execution and real upstream
applications still require target qualification. See [profile checks](../../tests/packages/wine-profile-check.md).

The [local Win64 probe producer](../../tests/packages/wine-pe-check.md) compiles
an actual Windows API program using the pinned V Windows C backend and MinGW.
It checks the AMD64 PE32+ console header and retains source, generated C, PE,
link map, literal build commands and before/after V-library and MinGW inventories.
Its production-mode source binding and [refusal checks](../../tests/packages/wine-pe-refusals.md)
qualify the producer boundary. A produced executable is an input to a separate
signed runtime check, not evidence that Wine executes it. Host system libraries
and transitive tools are not a hermetic compiler closure.

`wineadapter.admit_local_pe_proof(directory, program_source, producer_source)`
checks a producer receipt before a runtime qualification uses its executable.
The [local admission check](../../tests/packages/wine-pe-admission-check.md)
verifies the exact canonical receipt, literal environment/commands, complete
compiler/MinGW inventories and all fourteen declared output files. It checks
the PE header on the bytes it hashes and refuses altered, aliased, overlapping
or resealed inconsistent inputs. The returned executable path and artifact map
are independently owned; read them before calling repeatable `close()`.
Measured host checks, sanitizers and admission of the real producer receipt
qualify this local provenance boundary. They do not authenticate a publisher,
freeze every concurrent filesystem mutation or execute the PE.

The [V Win64 calculator probe](../../tests/packages/wine-calculator-check.md)
adds real USER32 display/button controls using fixed application storage and
the producer's existing linker inputs. Host arithmetic, bounded input and
formatting checks pass in normal/production/sanitizer builds, with 10,000
zero-retained V allocation cycles and an altered-arithmetic refusal. The real
PE build and receipt admission pass. Generated-C stack/callback lifetime review
supplements these checks; Windows resources, Wine painting, input and window
close still require guest execution.

For runtime adapter authors, `wineadapter.prepare_prefix()` admits a nonroot
identity's private SDK data directory through captured no-follow ancestors and
prepares private prefix/server directories and fixed builtins. The
[host prefix/patch checks](../../tests/packages/wine-prefix-check.md) also cover
exact pinned Wine IPC-path patches and an AArch64 QEMU patch that requires
separate writable/executable translation mappings. Wrong, altered, duplicate or
already-patched inputs refuse; no W+X exception is granted. Normal, tracked and
sanitizer checks cover these helpers only, without Wine execution qualification.

The SDK `wine-runner` has an opt-in `-d wine_owned_manager` staging build for
the x86_64 top-level entrypoint. It captures the application's initial working
directory, holds a private prefix launch guard, refuses existing servers,
starts/authenticates a direct foreground server and transfers its connected
socket to the client with an explicit environment snapshot. It returns the
initial client's status after direct server retirement. Nested aliases remain
exec bridges; an enabled top-level entry on other architectures refuses.
Default builds retain the existing bridge. This mode alone does not retain a
generation lease or establish descendant retirement: an outer qualified holder
is still required. Package core built with the same flag passes its verified
Windows generation lease to that holder from both ordinary and prepared-service
launches. Missing leases refuse; non-Windows dispatch keeps its existing path.
If a verified close-on-exec lease occupies FD 0–2, package dispatch retains a
private close-on-exec duplicate above stdio for the holder; the caller's
descriptor and lock stay intact. An inheritable low descriptor still refuses.
Both components remain opt-in. Local x86 qualification can pass
`--owned-manager` to both `wine-build` and `wine-native-check`; the producer
records the build mode and the controller refuses mismatched/unmarked runtime
inputs before signing. This rebuilds and locally signs the runtime/application
and exercises the current owned package-to-SDK path. Pin the same V compiler
with `V` for the native controller. Append `--collection-probe` after
`--owned-manager` on `wine-native-check` for the separate local console lifetime
check: an initial Windows client exits 37 while its child/server survive, real
remove/rollback makes its installed generation obsolete, and three `gc` calls
retain it until natural retirement. A fourth collection removes it afterward.
This check uses 3 GiB to stage another complete runtime generation in tmpfs;
the ordinary Win64 API check remains separate. Default enablement, ARM owned
execution, fresh owned graphics, broader lifetime/refusal controls and holder
SIGKILL retention remain open. See the [owned launch qualification](../../tests/packages/wine-lease-supervision-plan.md#fresh-signed-owned-x86-launch-2026-11-13)
and [collection qualification](../../tests/packages/wine-lease-supervision-plan.md#collection-after-initial-client-exit-2026-11-13).

`--owned-manager --caller-death-probe` on `wine-native-check` selects the local
signed x86 caller-death check. It identifies the ordinary package caller and
private holder by credentials, argv and parent relationships, then ties the
holder to the actual SDK manager/server chain before killing the caller.
Collection must retain the obsolete generation while that holder and Wine
survive. After natural retirement, fixture PID1 collects only the adopted
holder and requires its saved status 37; the outer caller reports SIGKILL (137).
This uses the same 3 GiB fixture and is mutually exclusive with
`--collection-probe`. The [caller-death report](../../tests/packages/wine-lease-supervision-plan.md#signed-caller-death-2026-11-13)
records its scope; holder SIGKILL, full session teardown and broader lifetime
guarantees remain open.

Package frontends may additionally opt into `-d wine_kernel_lease` alongside
`-d wine_owned_manager`. Before forking its client, the private generation
holder requires Vinix's kernel-owned shared lease. Unsupported kernels and
invalid source locks fail at setup stage 9 before client exec, without a
userspace-only fallback. The caller remains outside the workload, and its
borrowed descriptor stays intact. Descendants inherit membership across exec,
double-fork and new sessions; holder `SIGKILL` returns status 137 to its caller
while a surviving member still retains the generation. Final member retirement
releases the kernel lock. Ordinary holder completion still returns the initial
client's saved status.

The [native holder integration](../../tests/packages/workload-holder-check.md)
qualifies this primitive on both architectures and the opt-in package dispatch
on x86_64, including low descriptors. It does not qualify a signed Wine workload
under holder death or change default enablement. The existing `wine-build` and
`wine-native-check` owned-mode receipts do not imply this additional flag.

`--owned-manager --holder-death-probe` on `wine-native-check` selects the
[signed kernel-lease holder-death check](../../tests/packages/wine-holder-death-check.md).
The controller builds the package frontend with `wine_kernel_lease`. After
authenticating the ordinary caller/holder/manager/server chain, the fixture
kills and reaps caller and holder, makes the running generation obsolete, and
requires three collections to preserve its bytes while Wine remains live.
After the Windows child handshake completes, PID1 collects identified adopted
runtime processes, requires manager status 37 and a free lease, then checks
that collection removes the obsolete generation. This remains an explicit
x86_64 qualification mode; it shares the existing 3 GiB collection fixture
and selects one lifetime probe per invocation.

The [full owned holder-death retainer](../../tests/packages/wine-owned-retain-check.md)
uses `wine-native-retain RUN PREPARED_BUILD x86_64 OUTPUT --owned-holder-death`.
It requires the complete recorded producer/native evidence and emits a receipt
scoped to that lifetime case. Ordinary console and fork-safe receipts keep
their separate contracts. The bridge/native producers and retainer now admit the
[explicit Clang resource-header selection and complete include tree](../../tests/packages/wine-resource-headers-check.md).
Both guest and package native C builds retain separate snapshots and select
the recorded resource directory explicitly. Original and copied evidence
baselines and forty-nine resealed refusal cases
exercise this explicit mode. The [observed C input check](../../tests/packages/wine-c-inputs-check.md)
binds matching discovery/actual include observations, resolved targets and hashes
for bridge, guest and package builds. Their
[captured linker inputs](../../tests/packages/wine-link-inputs-check.md) retain
transient objects/startup files/library archives and must replay to identical
executable bytes using the explicitly selected linker. Their
[host image/environment check](../../tests/packages/wine-host-images-check.md)
binds observed ordinary non-system Clang/LLD images and closed child environments;
OS shared-cache bytes remain unadmitted. The selected
[V source-generation children](../../tests/packages/wine-v-host-check.md) also
use closed environments and observed image admission. Host controller, producer
and retainer qualification executables now require
[host-build receipts](../../tests/packages/wine-host-required-check.md) and retain
their selected V/C/input/image graphs. Complete host linker/library closure,
full dependency/hermetic admission, default
activation and owned ARM/GUI remain open.

The `--caller-death-probe` and `--idle-server-probe` cases also attempt a second
actual package launch before remove/rollback. It must return 126 within fifteen
seconds at the managed-prefix guard while the original caller stays gone, holder/server/worker
remain live, generation bytes survive and the lease stays busy. See the
[signed contention check](../../tests/packages/wine-lease-supervision-plan.md#signed-prefix-contention-after-caller-death-2026-11-14).
The separate manager-death case below covers refusal of a surviving server.

`--owned-manager --idle-server-probe` extends the signed x86 caller-death
case through zero live Wine clients. A positive control first matches the
known live worker. After release, the observer excludes retired Z/X processes
and requires zero live clients, a live server/holder, the caller gone, and a
busy lease before and after another actual collection. Generation bytes must
survive; after natural retirement, holder status 37 and final removal are
required. Retired zombies can still await their owner during the idle check.
The runtime's server command is unchanged, with no persistence extension or
pause. All five lifetime probe flags are mutually exclusive and require owned
mode; this case also uses 3 GiB. See the [idle-server qualification](../../tests/packages/wine-lease-supervision-plan.md#idle-server-after-client-retirement-2026-11-13)
for the bounded local result and remaining lifetime gates.

`--owned-manager --manager-death-probe` selects a separate signed x86 case:
after caller SIGKILL it verifies and kills the SDK manager, requires the live
server adopted by the holder, then requires a second package launch to return
126 at the surviving server's lock-owner gate. This end-to-end recovery check
uses a sixty-second refusal bound and the same 3 GiB fixture. Existing prefix
contention modes retain fifteen seconds. Collection must retain the obsolete
generation until natural Wine retirement; the holder then returns the killed
manager's status 137. This case does not preserve initial application status 37
across manager death. See the [manager-death qualification](../../tests/packages/wine-lease-supervision-plan.md#signed-sdk-manager-death-2026-11-14)
for exact inputs, earlier failed attempts and remaining lifetime gates.

`--owned-manager --relaunch-probe` separately qualifies same-generation prefix
reuse after the killed manager's surviving workload retires. It requires the
old holder's status 137 and released lease, then a fresh real package launch
returning 37 with private sentinel data preserved, no runtime processes left
and the lease free again. Generation 1 remains active until both launches
retire; remove/rollback and final collection follow. This case uses 3 GiB and
a 180-second positive-launch bound. See the [signed relaunch report](../../tests/packages/wine-lease-supervision-plan.md#signed-prefix-relaunch-2026-11-14).
Runtime-generation builtin-link migration remains a separate open gate.

`wine-prefix-review PACKAGE_STORE PRIVATE_DATA NEW_BUILTINS` runs as the prefix
owner and prints format-1 JSON describing existing builtin links and proposed
targets. Build its source at `tools/packages/wine-prefix-review.v` with the
repository module path. The selected builtin directory must use the canonical
package-store generation/runtime layout. A review accepts selected-generation
links plus at most one prior generation of the same runtime; `prior_generation`
is zero when no existing reviewed link selects a prior generation. Each row's
`operation` is `keep` for the selected generation, `replace` for a prior
generation, or `create` for an absent prefix entry. A `create` row has empty
`observed` text and the proposed `replacement`; review does not create it.
Zero `prior_generation` can therefore accompany pending additions. Linked
directory components, linked new assets, ordinary files replacing prefix links,
foreign stores/runtimes and inconsistent target basenames are refused.
The prefix's system32 inventory is bounded to 4096 entries. Extra absolute
links into the selected store's generation namespace are refused when their
names are absent from the selected builtin inventory, including dangling links
to removed DLLs. Ordinary private additions and links outside that namespace
remain intact. This does not classify arbitrary user links as signed builtins.

This is a read-only structural review: it creates no prefix directories and
rewrites no bindings. It neither authenticates runtimes nor authorizes migration,
and provides no snapshot against concurrent mutation. Library callers own the
`wineadapter.review_prefix_bindings()` result and release it with repeatable
`close()`. Applying migration still requires authenticated inputs, idle-server
admission, lease/launch serialization, fresh rechecks and interruption recovery.
See the [binding review qualification](../../tests/packages/wine-lease-supervision-plan.md#runtime-binding-review-2026-11-14)
for host controls and cross-build limits.

`wine-prefix-review PACKAGE_STORE PRIVATE_DATA NEW_BUILTINS --idle` opts into
managed-launch coordination. It requires an existing private prefix, acquires
its launch guard, captures the private Wine server namespace and requires no
server lock owner or socket entry before and after review. Unlike the default
inspection command, this mode may create coordination files and directories.
It changes no builtin links and starts no Wine processes. Its guard is released
when the command exits; printed JSON does not retain admission for a later tool.

Library callers can retain `wineadapter.capture_idle_binding_review()` while
working, call its `recheck()` to require the same binding rows and an idle,
unchanged server namespace, then call repeatable `close()`. The capture retains
system32 and builtin directory descriptors and checks their device/inode
identities around review, refusing replacement even with identical contents.
It also records SHA-256 digests through no-follow asset opens and rechecks byte
continuity, with limits of 64 MiB per nonempty file and 1 GiB per inventory.
This detects observed changes since capture; it does not authenticate initial
bytes, retain individual asset descriptors or freeze concurrent writes. The capture has one
owner: do not copy it, close it concurrently, or transfer its borrowed `review`.
It excludes cooperating managed launches while held, and does not exclude
arbitrary same-account writers or establish runtime authenticity. As with server
startup admission, the caller must hold no POSIX locks on the server lock file;
F_GETLK cannot report the caller's own locks. This remains a migration prerequisite;
binding application, fresh authentication and interruption recovery remain open.

`capture.require_builtin_inventory(runtime, generation, expected)` rechecks the
capture and compares an exact inventory of `BuiltinExpectation{name, sha256,
bytes}` entries. Names must be unique and match every selected builtin, with
matching SHA-256 and byte counts. Expectations are borrowed only during the
call. The caller must authenticate their source and retain the generation lease;
comparison alone does not establish provenance or authorize migration.

`pkgcore.Service.wine_admission(application_id)` requires the installed real
root and an ordinary account, selects the Windows application's explicit runtime
dependency and performs the same policy, publisher-key, namespace and payload
checks as launch. Its single-owner `WineAdmission` retains the prepared state
and shared generation lease until repeatable `close()`. The exposed runtime
manifest borrows that state: do not copy the admission or use metadata after
close. Admission does not lock a prefix, start Wine or authorize migration;
combining it with idle review and recovery remains required.

`Service.wine_prefix_review(application_id, private_data)` combines runtime
admission and idle prefix capture in a single-owner `WinePrefixReview`. It
derives the selected builtin path and exact expectations from the admitted
runtime manifest, refusing empty/nested inventories and digest mismatches.
The owner retains the generation lease and prefix guard together; `close()`
releases prefix coordination before admission. Its `review` is borrowed until
close. This API changes no links; signed installed-state qualification,
migration application and interruption recovery remain required.

Call `WinePrefixReview.recheck()` for service-level freshness: under a package
reader lock it reloads configuration, requires the retained generation to remain
active, repeats launch payload/publisher/policy verification, and rechecks prefix
continuity. Canonical encodings of decoded active and retained state must match,
so same-generation metadata changes refuse while JSON whitespace is immaterial.
Construction performs this check before returning. Calling only
`owner.review.recheck()` checks the adapter capture and does not refresh package
trust or activation. Successful recheck supplies no authority for a later write;
application and interruption recovery remain separate requirements.

`vinix-package wine-prefix-review ID PRIVATE_DATA` exposes this combined review
for an installed Windows application, as the ordinary prefix owner. It always
prints JSON (`--json` is also accepted), rejects `--root`, `--offline` and
`--progress`, and repeats service-level recheck before output. Private data must
be an absolute existing account-owned directory. The command may create launch
and server coordination files/directories, but changes no builtin links and
starts no Wine process. Exit releases the generation lease and prefix guard;
the JSON report carries no retained admission for a later command.

`WinePrefixReview.document()` repeats service-level recheck and returns a borrowed
JSON view, valid until its owner closes or mutates the review. Do not free the
view independently. The three public prefix commands serialize this view with
the existing format-1 fields plus `runtime_version`: the selected runtime's
authenticated manifest version, not the application's version. It does not infer
the previous runtime version from old link paths. The added field preserves
structural consumers that ignore unknown JSON fields; it supplies no authority
for a later write.

The service document's `scope` identifies an authenticated current-runtime
review with no retained admission or later-write authorization. The lower-level
adapter report keeps its structural-only scope because it does not authenticate
package trust or runtime payloads. Consumers must not treat either scope string
as an authorization token; service freshness checks still run for every write.

The write commands accept trailing `--generation N`, where N is a canonical
positive decimal generation from the review JSON. A mismatch refuses before
any binding write. The library counterparts are `complete_additions_at(N)` and
`migrate_bindings_at(N)`; both reject zero. The comparison and fresh admission
checks run under the package reader lock retained throughout the operation, so
an intervening activation cannot silently select an unreviewed generation.
Without the option the commands retain their current-generation behavior.
This pins the selected generation only: prefix contents must still pass fresh
checks, and no previously observed link set or old runtime version is authorized.

A package rollback restores the old runtime version into a new generation.
Obtain a fresh prefix review and use its generation for pinned writes; the
original generation number for that version is stale. If the newer runtime
introduced builtin links absent from the restored inventory, review refuses
and preserves them. An owner must inspect those entries before explicitly
removing known obsolete links; migration never deletes personal or unknown data.
The signed-repository host regression covers this package/prefix workflow with
marker payloads, including stale pins and preserved private files. It does not
establish compatibility of an actual Wine prefix across runtime downgrades.

`WinePrefixReview.complete_additions()` is an explicit library write operation
for additions-only captures. It retains package reader/lease and prefix guards,
rechecks service admission, refuses any existing link needing replacement, and
creates missing symlinks exclusively through the captured system32 descriptor.
It never overwrites or deletes an entry. The directory is synchronized before
success. A failure or interruption may leave a subset created; a fresh review
recognizes matching links as `keep` and can finish the remainder. This is not an
atomic multi-link transaction. The lower-level adapter method requires the
caller to authenticate its inventory and retain the generation lease.
The additions-only operation refuses existing-link retargeting.
Full inventory checks bracket creation and synchronization. Before each link,
the operation checks idle/namespace continuity and that target's digest rather
than rehashing the whole inventory. Changes to other entries during creation
may be detected at the final full check, leaving resumable partial additions.

`vinix-package wine-prefix-additions ID PRIVATE_DATA` explicitly applies this
additions-only operation to an installed application's existing private prefix.
It uses the same real-root/ordinary-account admission as review and prints the
resulting JSON report. Existing links requiring retargeting cause refusal before
creation. Existing files are never overwritten. On partial failure, inspect a
fresh `wine-prefix-review` and rerun additions to finish matching missing links.
The review command continues to perform inspection without creating builtin links.

`WinePrefixReview.migrate_bindings()` explicitly retargets reviewed old-generation
links, then completes additions. It retains package reader/lease and prefix
guards and repeats admission. Each replacement stages a selected-runtime symlink
at `wine/.vinix-builtin-next`, synchronizes it, rechecks the old binding, and
atomically renames the staged link into captured system32. Both directories are
synchronized. A fresh capture can resume mixed old/current links and a matching
pending stage; unknown stage files/targets are preserved and refused. Repeated
completed calls are supported. This library operation requires cooperating
prefix writers to honor the guard: it cannot make check-and-rename atomic
against arbitrary same-account writes. It is not atomic across all bindings.
Full structural and payload checks bracket migration. Before each replacement,
the exact old link, captured directory identities, idle-server admission and
that replacement's target bytes are rechecked. Unrelated inventory, binding or
payload changes are detected by the final full check and may therefore refuse
after recoverable partial progress. Cooperating writers must honor the retained
prefix guard throughout.
Automatic launch migration remains disabled. Host tests cover
signed upgrade, simulated staged recovery and actual adapter-writer SIGKILL
with partial retargets. Signed marker-runtime migrations also pass under ordinary
real-root service admission in x86_64 and AArch64 guests, including subsequent
public review and prefix preparation. Both guests also pass migration-owner
SIGKILL recovery: the live owner retains its prefix guard and generation lease,
death releases both, and fresh admitted migration resumes partial work. A local
owned x86 Wine console check also passes generation-path relocation and Win64
relaunch. Broader Wine version-upgrade/GUI and power-loss qualification remain
required.

`vinix-package wine-prefix-migrate ID PRIVATE_DATA` explicitly invokes staged
retargeting and additions under fresh real-root service admission. It shares
the review command's ordinary-account, path and option restrictions and prints
the completed JSON report. Interrupted work is resumed by invoking the command
again against the same selected runtime; unknown staging data is preserved and
refused. Cooperating prefix writers must honor the guard throughout migration.
This is not an atomic multi-link transaction or a power-loss durability claim.

If a runtime rollback removes a builtin, its old package-generation link in the
prefix makes review, additions and migration refuse before changing bindings.
Migration does not delete that entry automatically. The signed marker fixture
checks this on both architectures, then explicitly removes its own obsolete
link and verifies migration to the restored inventory and repetition. This
tests safe refusal and controlled recovery with marker assets; Wine-version
compatibility and general cleanup of user prefixes remain separate work.

`tests/packages/wine-binding-heap.v` measures V-managed adapter allocations with
the compiler's `-d track_heap` hooks. Build with `-gc none -manualfree
-enable-globals -prod`, then run `HEAP FRESH_ROOT [ROWS]` (1–900 rows). Its fixed
tracker checks allocation/free hooks, 100 structural reviews, 100 idle rechecks,
100 capture/idempotent-migration/close cycles and one complete retarget/close.
It also checks 100 refusals each for personal DLLs, empty assets, competing
captures and personal stage files, releasing each returned error. These phases
require zero retained objects/bytes, unchanged descriptor availability under a
verified process-local 32-FD soft limit, preserved personal contents and a
successful fresh capture afterward. A held-descriptor control calibrates the
descriptor counter. This single-thread host probe excludes fixture setup, libc
allocations, package-service admission and kernel memory. It does not establish
whole-launch leak freedom or cover every error path.

The probe also sweeps every initially available descriptor headroom, including
zero, by retaining its own `/dev/null` descriptors around capture. It clears
`errno` before each operation and requires `EMFILE` on refusal, zero retained
V allocations, unchanged descriptor availability and successful fresh capture
after restoring the budget. Both refusal and success controls must occur.

A second sweep keeps an existing owner live while rechecking at every available
headroom. After each attempt it requires a successful retry on that same owner
and a competing capture refusal. Closing the owner must restore descriptor
availability and permit fresh capture. Thus a temporary resource refusal must
preserve the existing guard as well as release temporary allocations and FDs.

`tests/packages/wine-service-heap.v` adds a PID1-only guest probe for the public
real-root service boundary. Built with `-d track_heap -gc none -manualfree -prod
-enable-globals`, it publishes/installs signed marker packages, enters UID/GID
1000 and measures 100 review/recheck/close cycles after warmup. Run it with
`wine-service-heap-check FRESH_WORK ARCH KERNEL COMPILED_GUEST`. The controller
requires zero retained V objects/bytes and a generation lease that is busy while
an owner lives and available after close, under a 120-second guest bound. A
one-cycle diagnostic build cannot satisfy its required 100-cycle marker. Marker
code is never executed; setup, cold startup, libc/kernel heap and Wine execution
remain outside this measurement.

For refused operations, add `-d wine_service_heap_refusals` to the guest build
and `--refusals` to the controller invocation. This separate mode requires 100
attempts each for missing applications, runtime/application kind mismatch,
personal DLL collisions and personal stage migration refusal. Each phase must
retain zero measured V allocations. Coordination probes require temporary store
reader locks and failed-admission leases to be released, while failed migration
keeps the live owner's lease and guard. Explicit fixture cleanup must permit
retry and fresh capture; personal contents must survive. All modes keep the
120-second bound and their own required completion markers.

For successful writes, build with `-d wine_service_heap_writes` and run the
controller with `--writes`. It installs a signed marker-runtime upgrade with
distinct builtin bytes, then requires 100 idempotent public migration cycles,
100 additions cycles that recreate two fixture-owned missing links, and 100
retarget cycles from the retained prior generation. Each retarget capture must
report two replacements and the exact prior generation; after migration both
links must select the upgraded signed bytes while prior bytes remain intact.
Every cycle must produce the selected signed targets, pass full recheck and
release the generation lease and store reader lock after owner close. All three
phases must retain zero measured V allocations, preserve a private sentinel and leave no
stage. Write/refusal guest modes and controller options are mutually exclusive;
the write mode also keeps the 120-second bound.

For a 741-row public-service workload, also build with
`-d wine_service_heap_scaled` and select `--scaled-writes`. This separate mode
requires 10 cycles per write phase, all 741 bindings on each cycle, and zero
retained tracked V allocations. After each fixture reset it waits six seconds
outside the measured operation for deferred kernel reclamation. This is a
paced row-count probe; unpaced ARM resets can exhaust the unchanged owner
budget. Its explicit bound is 600 seconds; two-row modes retain their 100-cycle
requirements and 120-second bound. The scaled
define requires write mode. Both inventories contain signed marker bytes;
this measures row-count scaling and does not execute Wine or model its full
payload size.

`tests/packages/wine-prefix-sync-fault.v` checks synchronous directory-sync
failure recovery in the adapter. Build with `-enable-globals` and
`-cflags -Dfsync=vinix_wine_probe_fsync`; run the host binary with a fresh root.
For a guest, also define `wine_sync_guest` and pass the same `-Dfsync` alias to
the final C compiler. The fixture injects one `EIO` at each of eight migration
sync calls and at the direct additions sync. Other calls reach the OS through
the real fsync syscall. Every refusal must leave the exact expected links and
stage, then fresh capture must resume, repeat and preserve private data.
`wine-prefix-sync-check.v FRESH_WORK ARCH KERNEL SYNC_GUEST` requires all nine
case markers, input hash rechecks and completion within 120 seconds. The
uninstrumented fixture must fail its injection assertion. These reconstructed
adapter cases do not exercise signed service admission or actual power loss.

`tests/packages/wine-prefix-powercut.v` instead runs across two VM boots on a
prepared disk. Compile with `-enable-globals` and the test-only
`-Dfsync=vinix_wine_cut_fsync` alias at the final C compile. The wrapper pauses
after a real successful sync at the first stage, destination-after-rename or
source-directory boundary. The controller kills QEMU with `SIGKILL`, reboots
the same image, and requires ordinary-account inspection, fresh capture,
idempotent completion, private-data preservation and final guest poweroff.
Recovery includes a six-second deferred-unlink grace before final sync/shutdown;
the interrupted boot never performs that grace or an orderly shutdown.

Build `tests/native-disk-tools/wine-prefix-image.v` with the native-disk-tools
directory on the module path for the established journal formatter and clean
inspection exporter. Set `VINIX_WINE_IMAGE_HELPER` to that binary, then invoke
`wine-prefix-powercut-check.v FRESH_WORK ARCH KERNEL POWERCUT_GUEST --vjfs`.
It runs three fresh-disk cases with 120 seconds per two-boot case, verifies
selected input hashes, exports recovered VJFS to a separate inspection image
only when its commit marker is clear, and requires read-only `e2fsck -f -n`
to exit zero. `VINIX_MKE2FS` and `VINIX_E2FSCK` select the host utilities.
Without `--vjfs`, it runs the plain-ext2 comparison: observed post-rename cuts
leave allocated orphan inodes/blocks and fail the same strict filesystem check.
No disk repair is performed. A guest compiled without interception must fail
before its requested cut. Image creation refuses an existing output; export
refuses source/destination identity aliases.

For signed-service recovery, additionally compile the guest with
`-d wine_cut_service`, including the repository/account modules on the V path,
and add `--service` after `--vjfs` on the controller. Root setup locally signs,
installs and upgrades marker packages, seeds the old prefix as UID 1000, and
persists the configuration, trust/catalog metadata and both generations on
VJFS. Each boot bind-mounts those trees at the normal package paths; the service
uses no alternate root. The fixture checks that configuration, active state
and private data have the persistent volume's device identity. After reboot,
fresh `Service.wine_prefix_review()` admission must recover migration, retain
the generation lease while live and release lease/reader coordination on close.
The controller requires both fresh/cold signed-store markers and signed-service
completion; an adapter-only guest cannot satisfy that mode. The packages contain
marker bytes, so this does not execute Wine or establish Wine-version compatibility.

For public-command recovery, run `wine-prefix-cli-cut-build.v ORIGINAL_MAIN.v
FRESH_CLI_SOURCE` with `tools/packages/main.v` as the original. It copies that
entry point byte-for-byte beside a test-only hook and records source hashes;
existing build directories are refused. Compile the copied directory for the
guest architecture with `-enable-globals` and the normal manual-free profile,
using `-Dfsync=vinix_wine_cli_cut_fsync` at the final C compile. The dispatcher
source remains unchanged; the resulting CLI is a test build with interception.
Compile the guest with both `wine_cut_cli` and `wine_cut_service`, retaining
its separate `vinix_wine_cut_fsync` alias, then append
`--vjfs --service --cli COMPILED_CLI` to the controller arguments.

The interrupted ordinary child closes its preliminary owner and execs the
actual `wine-prefix-migrate` command. A tmpfs arm file activates the CLI hook
only in that boot; the hook waits for a migration stage before counting syncs.
After reboot, public review must first report the exact interrupted namespace:
each old/current/missing target and its `replace`/`keep`/`create` operation,
generation 2, the expected prior generation, runtime `wine` and version `2.0.0`.
If old bindings remain, public additions must refuse. Neither command may
change any builtin target, pending stage or private sentinel. Migration,
repeated migration, public review and idempotent additions must then return exit
zero and JSON with prior generation zero and all three exact current `keep`
targets, retaining the same runtime version. Replies are retained in serial output.
The fixture also invokes both write commands with generation 1 while generation
2 is active, requiring refusal and unchanged interrupted state. Successful cold
write replies use `--generation 2`; the interrupted warm migration retains the
original unpinned command, covering both interfaces.
Independent service admission, lease/reader probes and filesystem inspection
still follow. CLI-specific markers reject a service-only guest, while a CLI
compiled without interception is rejected for ending before the requested cut.

Append `--all-syncs` after the selected mode's arguments to run all eight sync
boundaries in this two-replacement/one-addition fixture. Points 1–3 bracket the
first rename, 4–6 bracket the second, 7 follows the additions sync and 8 follows the final
prefix-directory sync. The cold guest requires the exact count of replaced
links, presence or absence of the addition, and exact pending stage or its
absence before it invokes recovery. Points 7 and 8 cover completed filesystem
writes whose command has not yet returned; public retry must remain idempotent.
Each case uses a fresh disk and the same 120-second cap. Omitting this option
retains the original three-case mode. This option works with the direct adapter,
signed-service and public CLI modes; each still requires its matching guest build.

For selected large-prefix cuts, compile the adapter guest with
`-d wine_cut_scaled` and pass trailing `--scaled` instead of `--all-syncs`.
This creates 740 old builtin links and one missing addition (741 selected rows),
then cuts after the middle replacement's destination sync (1112), the last
replacement's destination sync (2219), the additions sync (2221) and the final
prefix-directory sync (2222). Cold inspection requires exactly 371 or 740
replaced links, the expected addition state and no pending stage before fresh
capture and idempotent recovery. The 32 MiB home, 4 MiB VJFS journal and
120-second case limit remain unchanged. For signed-service scale, additionally
compile with `-d wine_cut_service` and use `--vjfs --service --scaled`. The
fixture signs, installs and upgrades all marker rows at the real package paths,
then requires fresh public service admission, exact cold state, recovery and
lease/reader coordination release. For scaled public-command checks, also compile
the guest with `wine_cut_cli`, build the copied dispatcher with the current CLI
cut hook, and use `--vjfs --service --cli COMPILED_CLI --scaled`. Migration,
repetition and review must return JSON with all 741 exact current `keep` targets;
the independent signed-service and lease/reader checks still follow.
Optional trailing `--prepared` (after `--scaled`, in service or CLI mode) installs
and verifies the signed baseline in one separate boot, capped at 120 seconds,
then cleanly exports/checks it before cloning its disk for each cut. Each
writer/recovery case still has its own 120-second two-boot cap and full signed
admission, exact namespace and coordination checks. The template hash must remain
unchanged. This separates baseline installation from migration timing; its
preparation boot is additional work, and the original per-case installation mode
remains available. It is not a claim that installation plus recovery fits one cap.
It samples four boundaries, not all 2222 syncs or a real Wine payload upgrade.

For a focused diagnostic, append `--point=N` last. The point must be a canonical
member of the selected matrix (for example `--scaled --prepared --point=2222`);
the default three-point matrix does not admit point 4 unless `--all-syncs` is set.
The controller records `selection.json`, verifies it as an input and reports
`FOCUSED PASS` separately from a full matrix pass. Compile the guest with
`-d wine_cut_timing` for optional per-phase monotonic timestamps, then use
`wine-prefix-powercut-timing.v SERIAL_LOG...` to report within-boot deltas. These
guest timings are diagnostic; the host's case deadline remains authoritative.

These tests qualify selected acknowledged-sync boundaries on journaled VJFS
with QEMU writeback caching. Host storage caches survive the VM kill. They do
not establish physical power-loss/torn-write handling, every interruption point
or actual Wine execution compatibility. Signed-service and CLI admission are
covered only by their explicit modes described above.

The experimental `wine-native-check ... --owned-manager --migration-probe`
requires x86_64 and attempts a real Win64 relaunch after explicit public-command
migration to a newly installed generation of the same signed Wine payload.
This is a generation-path relocation check, not a Wine version-upgrade check.
The local x86 case passes migration of 741 builtin links, Win64 status 37,
private-data preservation, process retirement and generation-lease release.
The smaller `wine-prefix-migration-scale.v`
probe can be built with `-d wine_scale_guest` for x86 PID1 execution and run with
`wine-prefix-scale-check FRESH_WORK X86_KERNEL COMPILED_GUEST`. It drops to
UID/GID 1000, migrates 741 one-byte assets and records resource-budget counters
on refusal. Its 741-link migration and repetition now pass without budget
denials in the retained 1 GiB guest. Both runners require actual completion;
see the [acceptance report](../../tests/packages/wine-lease-supervision-plan.md#resource-bounded-migration-and-real-wine-relaunch-2026-11-14)
and [earlier refusal checkpoint](../../tests/packages/wine-lease-supervision-plan.md#real-wine-migration-budget-refusal-2026-11-14).

`wine-native-check ... --owned-manager --rollback-probe` extends that case through
a real remove/rollback transition, a second explicit prefix migration and another
Win64 relaunch. It requires status 37, preserved private data, retired runtime
processes, a free restored-generation lease and a full public review after
collection. The Wine payload stays unchanged: this tests package-generation
rollback rather than compatibility between Wine versions. This longer mode has
a 900-second guest bound; existing modes and per-command deadlines retain their
established bounds.

For a local macOS/APFS diagnostic without rebuilding a large signed image,
`wine-rollback-check FRESH_WORK BASELINE_ISO ISO_SHA256 KERNEL KERNEL_SHA256 SYSROOT GCC_INSTALL`
builds the same observer and patches only the original init member in a fresh
copy-on-write image clone. It checks explicit image/kernel pins, the embedded
kernel, parsed guest sources and complete logical-byte equality outside that
member before and after execution. It reuses the pinned image's signed package
state; it does not replace fresh signing/install qualification.
`wine-rollback-refusal-check FRESH_WORK CONTROLLER [BASELINE_ISO ISO_SHA256]`
checks early usage/path/pin refusals and, with an image, embedded-kernel mismatch
before building a guest or changing an image.

`wine-native-check --check-owned-build x86_64 PREPARED_BUILD` runs read-only
ownership receipt admission before the full controller creates build/signing
output. It checks the current runner-source hash, separate compiler ownership
flag, marker/output binding and actual runner digest. Receipt files and their
parent directories are opened from a captured prepared-directory descriptor
without following symlinks. Mode JSON is capped at 8 KiB, outputs JSON at 1 MiB,
compiler argv at 64 KiB/512 elements, and the ordinary runner file at 32 MiB.
Only the producer's three mode fields are accepted. This checks ownership
bindings; complete payload, producer, signing and guest checks remain required.
The [receipt controls](../../tests/packages/wine-owned-receipt-check.v) take
`FRESH_OUTPUT CONTROLLER V OWNED_PREPARED`, generate stale/non-production
controller variants, and require exact exits and messages for refusals. See the
[preflight report](../../tests/packages/wine-lease-supervision-plan.md#owned-build-receipt-preflight-2026-11-13).

`pkgprotocol.decode_local_source_offer()` and
`wineadapter.admit_local_source_offer()` support only format-1
`local-qualification-only` evidence with `source_closure_complete: false`.
The [bounded admission contract](../../tests/packages/local-source-evidence-check.md)
covers strict metadata, at most 256 flat artifacts, 16 MiB per file and 64 MiB
total, captured directory-relative opens, exact inventories and hashes, and
required application/runtime notices. Reference URLs are recorded, not fetched.
Callers own the decoded/admitted reply and retire it with repeatable `close()`.
Admission does not freeze concurrent in-place writes: capture/recheck inputs
before publication or use. It supplies no complete corresponding-source offer,
redistribution permission or publisher enrollment. Wine/translation and graphical
catalog acceptance remain open.

### Apple iOS ARM64 publisher profile

`apple-catalog RECIPE_DIRECTORY PREPARED_ROOTS NEW_LOCK_DIRECTORY` pins one
publisher-supplied iOS application and its separately versioned runtime. Supply
`recipes/aarch64/application.json`, `recipes/aarch64/runtime.json` and prepared
files under `roots/aarch64/`. The format-1 result has `profile: "apple-ios-arm64"`,
`directory`, `catalog`, `catalog_sha256`, `application`, `version`, `runtime`,
`runtime_version` and `architectures: ["aarch64"]`. Running this publisher tool
on x86-64 does not produce an x86-64 application variant. The profile supplies
no translation runtime, Apple SDK, signing entitlement or proprietary payload.

V callers own the returned dynamic metadata and release it with idempotent
`AppleProfileInfo.close()`. Replies survive retirement of decoded templates and
caller paths; closing a reply preserves the published lock. The CLI releases its
reply after format-1 JSON encoding. The
[ownership qualification](../../tests/packages/apple-owner-check.md) measures
complete publication/refusal paths, partial imports, metadata and XML/binary
bundle admission after JSON initialization. It preserves captured declarations,
canonical locks, explicit license/runtime bounds and compatible runtime updates.
Broader catalog/release ownership and graphical/runtime acceptance remain open.

The application template declares `kind: "apple"`, `architecture: "aarch64"`,
`entrypoint: "bin/run-ios"` and a first argument
`"@APP@/BUNDLE.app/EXECUTABLE"`. Use one top-level `.app` directory and a direct
executable filename. Additional literal arguments, explicit permissions and MIME
associations retain their normal package semantics. The sole dependency names
`runtime` and provides both `minimum` and exclusive `before` version bounds.

Select the executable, its sibling `Info.plist`,
`licenses/application-LICENSE.txt`, and every needed bundle resource/notice as
individual ordinary files. Templates have no `files` pins. Each recipe has at
most 1024 selectors; every selected `licenses/` file is nonempty and at most
1 MiB. Guest-root aliases retain the normal captured-root import semantics;
architecture-root directory aliases are refused.

The main executable must be a thin, unencrypted, plain ARM64 `MH_EXECUTE` with
`MH_PIE`, an iOS deployment-platform command and one `LC_MAIN` without a custom
stack size. The file is at most 512 MiB; the command area is at most 1 MiB with
4096 commands and 128 mapped segments. The header check enforces segment/section
ranges, a span of at most 512 MiB, no writable executable mappings, no overlapping
segments, alignment for 4K/16K hosts and an aligned, file-backed executable entry.
Universal binaries, ARM64e/PAC, macOS, simulator and x86 images refuse. Mach-O
Unix executable mode is optional: the runtime reads and maps the image.

`Info.plist` may be XML or binary, is at most 1 MiB and must be a dictionary.
`CFBundleIdentifier` equals the package ID, `CFBundleExecutable` equals the
declared executable filename, and `CFBundlePackageType` is `APPL`. These fields
are strings. The package version remains the publisher's package version; the
profile does not infer releases or permissions from other bundle properties.

For example, the application recipe can contain:

```json
{
  "manifest": {
    "id": "org.example.counter", "version": "1.0.0", "architecture": "aarch64",
    "name": "Example counter", "license": "GPL-2.0-or-later", "kind": "apple",
    "runtime": "org.example.ios-runtime", "entrypoint": "bin/run-ios",
    "arguments": ["@APP@/Example.app/Example"], "permissions": ["files"],
    "dependencies": [{"id":"org.example.ios-runtime","minimum":"1.0.0","before":"2.0.0"}]
  },
  "entries": [
    {"source":"app/Example","path":"Example.app/Example"},
    {"source":"app/Info.plist","path":"Example.app/Info.plist"},
    {"source":"licenses/app.txt","path":"licenses/application-LICENSE.txt"}
  ]
}
```

The runtime recipe declares `kind: "runtime"`, `architecture: "aarch64"`, its
version and complete license expression. Select a native static ELF64 AArch64
launcher at `bin/run-ios`, `licenses/runtime-LICENSE.txt`, and every binary,
library, framework, resource and additional notice it needs. The launcher has
Unix executable mode. Runtime dependencies, entrypoint, arguments, permissions
and associations are empty; application grants control execution. The launcher
accepts the bundle executable as its first argument, uses the admitted private
Documents/keychain paths and keeps its generation lease alive while runtime files
are used. It may delegate to another explicitly packaged runtime executable.

```json
{
  "manifest": {
    "id": "org.example.ios-runtime", "version": "1.0.0", "architecture": "aarch64",
    "name": "Example iOS runtime", "license": "GPL-2.0-or-later AND MIT", "kind": "runtime"
  },
  "entries": [
    {"source":"runtime/run-ios","path":"bin/run-ios"},
    {"source":"licenses/runtime.txt","path":"licenses/runtime-LICENSE.txt"}
  ]
}
```

Add the entire reviewed runtime closure and its notices. Neither template may
declare firmware. Proprietary flags and licenses remain explicit for both
packages; publishing cannot establish redistribution rights or consumer consent.

```sh
vinix-package apple-catalog /build/recipes /build/roots /build/new-apple-lock
vinix-package pack-catalog /build/new-apple-lock/catalog.json /build/roots /build/new-apple-workspace
vinix-package publish-release /build/new-apple-workspace company /secure/publisher.seed 1 EXPIRES_UNIX /srv/new-apple-release
```

The profile captures both recipes, checks source files and disk budgets, imports
into private staging, then rechecks copied Mach-O/plist/launcher bytes and the
complete inventory before publishing a canonical lock atomically. Later source
changes cause `pack-catalog` to refuse its reviewed pins. Handled failures clean
staging without replacing an existing or concurrently created destination; an
abrupt kill may leave `.vinix-apple-profile-*` for inspection. Normal signing,
trust, offline caching, policy, review, runtime upgrades, rollback and retained
private-data/uninstall rules apply. Use `compose-catalog-for aarch64` to combine
this lock with reviewed dual-host profiles. The strict `compose-catalog` command
still requires the same architecture list, and no x86-64 Apple variant is implied.

Header admission does not bind imports/fixups, inspect every runtime resource,
verify Apple code signatures or qualify arbitrary framework/API behavior. Use
the [publisher checks](../../tests/packages/apple-profile-check.md) and retain
target execution receipts before advertising each app/runtime tuple. The package
fixture exercises the profile with real Mach-O Foundation/keychain operations;
broader applications and graphical services remain separate acceptance gates.

## Runtimes and launch

### Native window protocol 1

Set `"window_protocol":1` and declare `"display"` in a **native** manifest.
The field defaults to zero and is omitted at zero, preserving existing canonical
manifest bytes and deployment-lock digests. Unknown protocol values, nonnative
kinds and missing display permission are refused. The signed value participates
in reviews, update detection and deployment locks. Software's view exposes
`installed_window_protocol`, so a pending candidate cannot change how installed
code launches. Start, Quick Launch, document launch and Software's Launch action
use the installed declaration. Older clients require a package-tools/Software
update to present these apps.

`run-window ID [ABSOLUTE_DOCUMENT...]` is the broker/client stream boundary.
It repeats current policy/trust/payload validation and holds the normal generation
lease until the child exits. Root delegates through `launch_user`; the ordinary
process gets `VINIX_WINDOW_PROTOCOL=1` alongside its normal SDK context. This mode
does not unveil X11 sockets or add TTY/display-device access. The separate
`process` grant still permits local Unix IPC. Documents
still require declared `files` permission and ordinary-account accessibility.
Do not combine this stream with terminal mode or shell commands.

Use `appsdk.WindowFrame`, `WindowElement`, `publish_window_frame`,
`read_window_event` and `WindowEvent`. A frame is one stdout line prefixed by
`VINIX-WINDOW-FRAME ` followed by JSON. Human diagnostics use stderr. The maximum
JSON frame is 65,536 bytes; publishers send complete frames with increasing,
positive u64 `sequence`. Every field below is required:

```json
{"format":1,"sequence":1,"title":"Counter","width":320,"height":160,"background":16777215,"elements":[{"kind":"button","id":"increase","text":"Increase","x":16,"y":60,"width":128,"height":32,"color":1118481,"background":14673407}]}
```

Frames have at most 128 elements and logical dimensions 64–2048. Element kinds
are `label`, `button` and `rect`. Bounds must fit the frame; coordinates are
nonnegative and extents positive. RGB colors are unsigned 24-bit values.
Titles hold at most 128 UTF-8 bytes and element text 2,048, without control
characters. Buttons require distinct ASCII IDs of at most 64 bytes using the
package identifier alphabet. Labels/rectangles have empty IDs; rectangles also
have empty text. JSON fields, numbers, escapes, duplicate/unknown keys and
Unicode surrogate pairs are checked without recursive schema values. There are
no image/resource paths, executable actions, desktop settings or service requests.

The broker scales the logical frame into its application area. It prefixes UI
action IDs internally and sends only admitted button IDs. Each stdin event is
one JSON line of at most 512 bytes:

```json
{"format":1,"kind":"click","sequence":1,"id":"increase"}
{"format":1,"kind":"close","sequence":1,"id":""}
```

Ignore stale click sequences. A close request may use sequence zero before the
first frame. The SDK treats EOF as close; retire owned decoded events with
`.close()`. Publishers construct borrowed frames, while decoded frames own fields
and require `.close()`. Encoding returns an owned string. Software accepts
fragmented lines with bounded buffering, freezes presentation on protocol failure,
and keeps service diagnostics visible. Writes are nonblocking and atomic; a full
input pipe reports that a click was not sent. Normal close waits for the app and
its service lease holder. Forced broker retirement closes streams and leaves
the service alive until the app exits.

[The signed counter](../../examples/package-counter/README.md) demonstrates
button input, private data and close/EOF behavior. Protocol 1 supports
labels/buttons/rectangles; protocol 2 adds bounded text entry below. Neither supplies
arbitrary graphics, clipboard, file pickers, audio, X11 or a full ordinary-user desktop login. Qualify
those runtimes separately. [Window qualification](../../tests/packages/window-check.md)
records the host renderer/codec/ownership checks and both native guest tuples.

### Native window protocol 2: text entry

Declare signed `"window_protocol":2` with native kind and display permission.
The launch service sets `VINIX_WINDOW_PROTOCOL=2`; Software admits only format-2
frames for that installed declaration. SDK/context and package-format versions
remain 1. Protocol 1 keeps its original encoding, event limit and reader.
Publishers using protocol 2 must require a package-tools/Software release that
supports it; older clients refuse these manifests.

Format-2 frames use the same complete frame/element schema and limits as format
1. They additionally admit `kind:"input"`: a single-line field with valid UTF-8
`text` of at most **256 bytes**, without ASCII control characters or DEL. Its ID
uses the button alphabet/64-byte limit and is unique across both buttons and
inputs. No application receives raw keys, clipboard access or compositor APIs.

Clicking a field starts a local edit of its displayed value. Ctrl+A selects all,
Backspace deletes a complete UTF-8 character, Enter sends the complete replacement,
and Escape discards it. Pasted controls/invalid UTF-8 and oversized replacements
leave the field intact. Buttons, changing fields and normal close require the
pending edit to be sent or discarded first. A newer application frame discards
the old edit and reports that change; stale UI control identities cannot activate
the new frame. Protocol errors disable editing. The app remains responsible for
explicit saving and for reporting persistence failures.

Every format-2 event has **five required fields**, including `text` even when it
is empty. Click/close events require empty text; `text` events require a positive
sequence and the current input ID. Each JSON line including newline is at most
2,048 bytes, retaining atomic nonblocking pipe writes.

```json
{"format":2,"kind":"text","sequence":1,"id":"memo","text":"replacement"}
{"format":2,"kind":"text","sequence":2,"id":"memo","text":""}
{"format":2,"kind":"click","sequence":3,"id":"save","text":""}
{"format":2,"kind":"close","sequence":4,"id":"","text":""}
```

Use `WindowEvent.encode()` for serialization and
`read_window_event_for(appsdk.window_text_protocol)` for negotiated input. The
reader rejects another protocol and translates EOF to a format-2 close at sequence
zero. `WindowFrame.accepts(event)` checks protocol, frame sequence, control ID and
kind before an app applies input; it accepts EOF close and current-frame close.
`validate_window_input(text)` exposes the shared UTF-8/size check. Ownership and
explicit `.close()` rules remain the same. Window fields/events cannot invoke
package-manager operations: their IDs remain inside the broker's own namespace.

[The signed memo example](../../examples/package-memo/README.md) builds static
payloads with SDK/V/musl notices for both targets, commits typed replacements and
explicitly saves private data. [Text-entry qualification](../../tests/packages/window-input-check.md)
records host codec/broker checks, repeated heap measurements and actual signed
ordinary-account guest execution. This adds a bounded native interface; broader
foreign runtime compatibility and complete installed login acceptance remain open.

| Kind | Requirements |
| --- | --- |
| `native` | Executable entrypoint in its own payload or explicit runtime. Static V is the initial portable case. |
| `linux` | Explicit target loader/library runtime and executable runner, qualified against Vinix's syscall/ABI subset. |
| `windows` | Explicit target Wine/translation runtime and runner; executable/resources remain in the app payload. |
| `apple` | Explicit target Mach-O compatibility runtime and runner for its qualified API subset; no general AppKit promise. |
| `runtime` | Target-specific immutable runtime files, updated as a normal dependency, with no app launcher. |
| `data` | Assets/docs or explicitly licensed firmware payloads; no app launcher. |

`runtime` names a declared dependency of kind `runtime`; `entrypoint` then names
an executable **inside that runtime**. For example, a Windows app uses
`"entrypoint":"bin/wine-runner"` and `"arguments":["@APP@/program.exe"]`.
Runners must use packaged loaders/libraries rather than host-global installations.
Use `pack-root` to materialize a verified prepared runtime's symlinks, or supply
ordinary files directly to `pack`.

For a dynamically linked **musl** Linux application, package the target static
[`vinix-linux-runner`](linux-runner.v) inside its runtime. Package staging builds
the SDK artifact at `/usr/libexec/vinix/vinix-linux-runner`; the installed app
must declare its signed runtime copy as the entrypoint. For an AArch64 example:

```json
{
  "kind": "linux",
  "runtime": "org.example.musl-runtime",
  "entrypoint": "bin/vinix-linux-runner",
  "arguments": ["@RUNTIME@/lib/ld-musl-aarch64.so.1", "@APP@/bin/application"],
  "dependencies": [{"id":"org.example.musl-runtime","minimum":"1.0.0","before":"2.0.0"}]
}
```

The runner execs that absolute loader with `--library-path`, the service's
`LD_LIBRARY_PATH`, the application and literal arguments/documents. The ELF's
host-global PT_INTERP path is not used. Library directories include `lib` and
`usr/lib` in the app, runtime and transitive dependency payloads. The production
sandbox hides host loader/library paths; missing packaged libraries fail with
the loader's diagnostic and exit status. No shell or runtime download occurs.
The process inherits the ordinary identity, permissions and service generation
lease. This runner targets musl's loader protocol; other Linux loaders need an
explicit qualified runner. Bundling libraries alone does not supply every Linux
syscall, service, plugin/data search path or graphics API.

The explicit environment includes `HOME`, `TMPDIR`, `WINEPREFIX`, `PATH`,
`LD_LIBRARY_PATH`, `LANG`, and, for hosted X11, the validated `DISPLAY` and
`XAUTHORITY`. Argument substitutions
`@APP@`, `@DATA@`, `@RUNTIME@` are literal paths, never shell evaluation. Supplied
document paths follow those arguments. Apps receive read/execute payload/runtime
access and write/create private-data access, including advisory file locking.
`files` grants supplied documents, not the entire home. `process` grants child
creation (`proc`) and local Unix IPC (`unix`), including socket pairs and local
RPC used by multiprocess applications. It adds no filesystem paths, network
promises, display authority or devices. Pathname sockets remain subject to
unveil; abstract Unix sockets have no filesystem path. `network` and `display`
request their corresponding sandbox promises or IPC paths. `audio` selects the
admitted PCM portal described below; it grants no raw sound-device path.
Organization policy can refuse requests.
See [actual enforcement limits](../sandbox/README.md).

For `apple` packages, the service also supplies
`VINIX_IOS_DOCUMENTS=@DATA@/Documents` and
`VINIX_IOS_KEYCHAIN=@DATA@/Keychains` (expanded absolute paths). These override
ambient settings in normal, literal-command and terminal launches. The existing
iOS compatibility runtime uses them for Foundation's container/home/search and
temporary-directory APIs and its private keychain files. The bundle stays in
the immutable generation; these locations stay under the ordinary user's
existing private-data grant. No extra paths, devices or promises are granted.
The normal service prepares private `tmp`; Foundation creates Documents when
needed. Keychain storage retains its existing ownership, mode and no-follow
checks. Records use the runtime's authenticated encryption with a separate local
0600 key file. They have no hardware key protection, device lock-state service
or shared-access-group entitlement service; see the [runtime limits](../../docs/ios.md).

The existing Foundation path profile remains bounded to 1023 bytes. Ordinary
uninstall retains this app data; deliberate data removal uses the normal
separate purge operation.

The [Apple package check](../../tests/packages/apple-runtime-check.md) executes
V-generated ARM64 iOS Mach-O images through a signed copy of the real static
runtime under the production sandbox. Its packaged native launcher checks the
admitted context before exec. The Mach-O itself checks Foundation's home,
Documents and temporary paths, writes files there and maintains a generic-password
keychain counter across user-separated launches, upgrade, rollback and cached
reinstall. Duplicate/delete/not-found and unsupported access-group behavior are
also checked. This qualifies that API subset and the maintenance lifecycle;
broader Apple frameworks and applications remain open. The current runner
executes on AArch64; no x86-64 translation, macOS/AppKit or graphical compatibility
is implied.

Apps must handle denied access/missing services and save in private data or a
supplied document. Keep on-disk data compatible with version rollback. A service
lease preserves the generation until the launched process exits; runners must
remain alive while children use runtime files.

Installed apps register automatically in Start and Quick Launch. A declared
`associations` MIME type plus the `files` permission makes an app available in
the shared Open With chooser. Associations are bare `type/subtype` names, at
most 128 ASCII bytes in total. Both components start with a letter or digit;
remaining characters may also be `!#$&-^_.+`. Vendor names, structured suffixes
and `x-scheme-handler/https` are supported. Parameters, whitespace, wildcards,
backslashes and additional slashes are refused. Literal case is preserved.
Documents are appended as literal arguments;
install/upgrade never changes user defaults. Uninstall removes active handlers,
with user preferences retained for rollback/reinstall. Desktop launches use a
Software output/diagnostic window and the same `run` contract; terminal input
requires CLI execution. Execution requires an ordinary user identity with no
supplementary groups. An administrator may configure `launch_user` for the root
desktop: the session runner drops credentials before re-executing the service,
and the ordinary service rechecks trust and acquires its own generation lease.
The chosen account cannot come from a package, an argument or an environment
variable. This profile does not acquire the hardware seat. An ordinary caller
uses its own identity. Display-capable foreign packages can use the
[authenticated X11 bridge](../../tests/wine-host/README.md); audio and broader
runtime compatibility remain separate qualification boundaries.

For hosted X11, Software creates an exclusive 0700 surface beneath
`/run/user/UID/vinix-hosted-x11/` and a 0600 `Xauthority` with a fresh kernel-random
MIT cookie. Xvfb receives `-auth`; the launcher validates the authority and
selected local display socket before granting those exact paths. The isolated
account request uses format 2 only for `run`/`run-args` with a canonical local
display and account-owned authority; format 1 retains its existing byte contract
and clears ambient display variables. The authorization worker and isolated
package CLI both revalidate the pair. Closing the hosted window reaps Xvfb and
waits briefly for the launcher; it does not terminate a surviving package child,
which keeps its generation lease until natural exit.

The [native Software interaction check](../../tests/software-hosted-x11/README.md)
qualifies visible Launch and pointer input against a real signed Xlib client on
both installed targets. Actual framebuffer colors distinguish initial painting
from ButtonPress repaint. Window close must reap the bridge and Xvfb and remove
the private authority/socket while the deliberately surviving child retains its
lease; natural child exit and actual reap must release it. The check retains
four screenshots and forty altered-evidence refusals per target, plus independent
guest-shutdown/QEMU-exit records. Its application is preinstalled from a local
test publisher and its ordinary session starts directly. It does not establish
acquisition, arbitrary foreign runtime compatibility or production enrollment.

Ordinary login sessions retain their account memberships. If the package CLI
finds supplementary groups, every launch mode automatically uses the fixed
`packages-launch` action with `auth = account`. The authentication service checks
the kernel peer's ordinary account without requesting a password. The root-only
`vinix-session package-launch` helper loads that same account from the trusted
database and accepts only `run`, `run-terminal`, `run-window`, `run-args` or
`run-terminal-args` for a valid installed-package ID. No selected identity,
executable, environment, root directory or administrative operation is accepted.
The root-desktop `launch_user` setting never overrides an ordinary caller.

A random 128-bit invitation connects both sides through the existing private
runtime transport, with root/caller peer checks. The canonical bounded request
travels on that socket; its 512 KiB encoded limit preserves the full 64 KiB
literal-command contract, including JSON escaping. The fixed action's input is
only the 32-digit invitation. Three SCM_RIGHTS descriptors carry the caller's
existing stdin/stdout/stderr, without combining diagnostics and native frames or
replacing a terminal with a pipe. Additional/missing rights fail and are closed.
The child starts the ordinary isolated session before package admission; the
completion supervisor also drops root and all account groups before waiting.
The helper reads only protected public passwd/group metadata; no shadow records
enter the application session or the supervisor that sheds root.
Its final receipt binds the nonce, canonical request digest and exit code, with
EOF required. Missing/malformed completion is failure. No launcher grant is
cached, and a missing/refused action fails closed with account-tool diagnostics.
Callers already without supplementary groups retain the direct launch path.
See [ordinary-account launch qualification](../../tests/packages/isolated-launch-check.md).

Launch reads trust/policy under the package reader lock and acquires its generation
lease before releasing that lock. The ordinary child repeats this admission check
after the credential handoff. Later revocation prevents new launches; an already
admitted process retains its validated snapshot and lease until exit.

After trust, payload and document admission, launch prepares private data through
captured directory descriptors. The account home and every `.local/share/vinix-apps`
component must be ordinary caller-owned directories without write access for
other accounts. Missing data parents are created with mode `0700`; the existing
home and parent modes are retained. App data and its `tmp` child must also be
ordinary, caller-owned, and on the same filesystem as their respective parents.
Both receive mode `0700` through captured descriptors after validation. Links,
special files, foreign ownership and shared writable modes refuse launch before
the application starts. Correcting the entry permits retry with existing contents
retained. See [launch-data qualification](../../tests/packages/launch-data-check.md).

The built-in `NativeApp` V interface and VAPP version 11 remain internal desktop
contracts. Third-party ui2 clients need compositor adapter qualification. Importing
`desktop/app_process.v` is not a supported standalone UI SDK protocol.

### PCM audio interface

Signed applications requesting `audio` can use `tools.packages.audiopcm` for
output-only S16LE stereo PCM at 48 kHz. Organization policy must also allow the
permission. Each nonempty write contains complete four-byte stereo frames and
at most 4096 bytes. The client waits for the worker's acknowledgement before
returning; `drain()` sends a zero-length frame and waits for hardware drain.

```v
import tools.packages.audiopcm

fn play(chunk []u8) ! {
    mut output := audiopcm.connect()!
    defer { output.close() }
    output.write(chunk)!
    output.drain()!
}
```

The normal ordinary-account launch creates a fresh private socket while holding
the selected signed generation lease. The account service checks the active
seat, immutable cached kernel login labels, and the exact worker/socket identity,
then passes a one-use authenticated bootstrap to the isolated launcher. Package
ID, generation and canonical manifest digest bind the stream. Applications use
`connect()` rather than constructing environment authority or opening `/dev/dsp`.
An unsupported `SO_PEERLOGIN` kernel, missing permission, direct already-isolated
launch or manually supplied ambient endpoint refuses admission.

`Client.close()` is idempotent. Invalid local chunks return an error; transport
or refusal errors close that client. The portal serves one client stream at a
time and retires its worker and recorded endpoint before releasing the launch
lease. It supplies no mixing, recording, ALSA/Pulse compatibility or Wine audio
translation. Socket waits and nonblocking DSP retries have five-second deadlines
and observe the caller lease. Handled signals interrupting a socket wait consume
time from its original deadline. Hardware drain and final close retain the
driver's interruption semantics. Stalled hardware is not qualified. A forced
startup kill before endpoint identity capture can leave a private nonce socket.

The [52 host checks](../../tests/packages/audio-portal-host-check.md) cover
authority, framing, refusal, allocation ownership and production C generation
for both targets. Actual device playback, seat switching and launch cleanup
remain separate native qualification gates.

### Personal data cleanup

Personal data survives uninstall and rollback. An ordinary account can use
`vinix-package purge-data ID` after uninstall, or the additive SDK 1 method
`Service.purge_data(id) !`, to erase only its own data. Root and alternate
installation roots are refused. Cleanup holds the package reader lock and
checks all retained generations containing the ID for live leases; any app
using one of those generations blocks purge until it exits. This prevents
deleting an uninstalled app's still-active data or racing reinstall/collection.

The home and `.local/share/vinix-apps` parents must be ordinary caller-owned
directories without write access for other accounts. Cleanup opens every
component without following links, walks captured descriptors and refuses
filesystem crossings. Nested links are unlinked without touching their targets;
an aliased/special top-level data directory is refused. Missing data is a no-op.
Cleanup is not transactional: storage errors or concurrent changes may require
a retry, and nested directory depth is bounded at 64. See the
[purge qualification](../../tests/packages/purge-data-check.md).

The additive SDK 1 method `Service.personal_data() !pkgprotocol.PersonalDataStatus`
and CLI `--json data-list` return `{format:1,rows:[{id,installed,diagnostic}]}` for
the calling ordinary account. Root, alternate roots and extra positional
arguments are refused. Rows are sorted by ID; all fields are present. The list
comes from captured, caller-owned `~/.local/share/vinix-apps` descriptors and
installed state, so repository availability does not affect retained-data
discovery. Valid package IDs absent from the catalog are included. Names that
are not valid package IDs are ignored, but count towards the 4096-directory-entry
limit. Missing data parents return an empty list; unsafe parents fail the whole
request. Aliased, special, shared, foreign-owned or filesystem-crossing app
entries carry diagnostics. Inventory never follows links or opens app entries.

`pkgprotocol.decode_personal_data` requires the complete format-1 schema and
rejects unknown/duplicate fields, duplicate IDs, incorrect types, missing fields,
trailing input, invalid UTF-8 and excessive bounds. Replies are limited to 8 MiB,
4096 rows, 128-byte IDs and 512-byte diagnostics. Produced/decoded statuses own
their rows and strings; call `.close()` after use. Its bounded parser releases
partial rows on failure and uses arrays that release replaced buffers under
`-gc none`. Neither an `installed:false` row nor an empty diagnostic authorizes
deletion: `purge-data` repeats all live checks at execution time.

Software exposes this inventory through **Personal data** and requires explicit
confirmation of permanent deletion for a frozen ID. Purge failures retain the
confirmation for retry/cancel; success reloads the list. Personal-data commands
run as the caller, without the package administrator transport or a password.
The root desktop cannot redirect cleanup through `launch_user`. Forced process
termination or storage errors can leave partial cleanup; reload and retry after
resolving the diagnostic. See the
[manager qualification](../../tests/packages/personal-data-check.md).

Stopping a Software inventory read with Stop/Cancel/Escape discards partial or
complete output received before worker exit. A fresh successful inventory is
required before selecting another deletion, including after a
stopped post-purge reload. Completed purge results survive that stop. Compact
windows retain navigation, reload, cancellation and failure access; permanent
confirmation requires the full view. Escape cancels an idle confirmation or
returns to the catalog. Approved purge workers remain protected until exit;
their command arguments and own-account authorization are unchanged. See
[navigation checks](../../tests/packages/software-data-navigation-check.md).

### Interactive terminal execution

`run-terminal ID [ABSOLUTE_FILE...]` is an additive SDK 1 command. Standard input
and output must both be terminals; redirected streams fail before launch. It
uses the same package state lock, payload/trust/policy verification, ordinary
identity transition and immutable-generation lease as `run`. The explicit
terminal launch adds the `tty` promise and `TERM=linux`. Filesystem grants and
package permissions remain the normal declared closure/private-data/document
grants; it unveils no device directory. Plain `run` retains its existing promise
set and batch behavior. Manifests, signatures and metadata digests are unchanged.

Software exposes **Launch in Terminal** for installed applications. Its trusted
Terminal implementation starts `/usr/bin/vinix-package run-terminal ID` on a
new PTY through literal `execve` arguments, with an explicit environment and no
shell. The child claims the controlling terminal and receives only descriptors
0, 1 and 2. Linux/Vinix closes all higher descriptors with `close_range`; host
fixtures enumerate their open descriptors before fork. Geometry is set before
execution, reads are nonblocking, and ordinary Terminal input/paste, resizing,
UTF-8/VT rendering and bounded scrollback apply.

The application occupies Software until it exits, then **Back to Software**
refreshes the catalog. Normal close/return is refused while it runs. Forced
desktop retirement closes the PTY and lets terminal hangup reach its process
group; it does not kill a package lease holder independently of its sandbox
child. Applications that ignore hangup may remain alive with their leases.
The existing Start/Quick Launch requests retain their launch behavior; this
terminal action is an explicit choice within Software. This provides CLI
interaction, not a graphical display broker or an arbitrary application runtime.
See [qualification](../../tests/packages/terminal-check.md).

### Literal command arguments

```text
vinix-package run-args ID [--data-cwd] [--file ABSOLUTE_FILE]... -- [LITERAL_ARGUMENT...]
vinix-package run-terminal-args ID [--data-cwd] [--file ABSOLUTE_FILE]... -- [LITERAL_ARGUMENT...]
```

These additive SDK 1 commands keep the signed entrypoint and fixed manifest
arguments, then append the supplied literal argument vector. Values after `--`
are never parsed as service options, evaluated by a shell or substituted with
package/data/runtime paths. Empty arguments, spaces, newlines, leading options
and shell punctuation retain their bytes; NUL and arguments exceeding 4,096
bytes are refused. The input permits at most 256 arguments and 256 documents,
with at most 64 KiB total including terminators.

`--file` is an access grant, separate from the argument vector. Each document
must be an existing absolute regular file and the application must declare
`files`; grants retain the normal read/write semantics. Symbolic links remain
usable when their resolved target is a regular file. Directories, devices,
FIFOs, sockets, missing paths and links to those targets are refused before
application data is created or the executable starts. The diagnostic identifies
the refused path. Update a granted file without `O_CREAT`; the grant adds no
create/remove permission. Documents are **not**
automatically appended in this mode. A path appearing in an argument grants
no access by itself. New output files can be created in private application
data; outside that directory, an existing file requires an explicit grant.
`--data-cwd` selects that private data directory as the working folder, so
relative outputs are retained there. It adds no paths, permissions or argument
substitutions. Without the flag, the working folder remains the installed app.
The ordinary child validates the request again after the credential handoff.
For example, after installing the FFmpeg profile as an administrator:

```sh
vinix-package run-args org.ffmpeg.cli -- -version
vinix-package run-args org.ffmpeg.cli --data-cwd -- -f lavfi -i testsrc2=size=64x48:duration=1 -c:v mpeg4 -threads 2 "example with spaces.avi"
vinix-package run-args org.ffmpeg.cli -- -f lavfi -i testsrc2=size=64x48:rate=10:duration=1 -c:v mpeg4 -threads 2 /home/alex/.local/share/vinix-apps/org.ffmpeg.cli/example.avi
vinix-package run-args org.ffmpeg.probe --file /home/alex/.local/share/vinix-apps/org.ffmpeg.cli/example.avi -- -v error -show_streams /home/alex/.local/share/vinix-apps/org.ffmpeg.cli/example.avi
```

Use the ordinary account's own private-data path. The root caller uses only the
administrator-configured `launch_user`, reconstructs literal `--file`/`--`
arguments for the isolated child, and the child rechecks limits, trust, policy,
files and payloads before sandboxing. Generation locking/leases and declared
permissions remain the usual launch contract. Terminal mode additionally checks
terminal input/output and supplies `tty`/`TERM=linux`. `run`/`run-terminal` keep
their existing document-appending behavior. Manifest/index/signature formats
and digest encoding are unchanged.

V SDK callers use `command_launch(argv) !CommandLaunch` to parse the service
prefix and `Service.run_command(id, input, terminal) !int` to execute it;
`command_launch_plan` exposes the same validated sandbox plan for inspection.
Parsed requests own both vectors and every string. Keep the parsed request in a
mutable variable and call `input.close()` after use, including when launch fails;
repeated close is safe and resets `data_cwd`. The CLI closes its parsed request
after the run call. `Service.run_command` and `command_launch_plan` borrow their
input, so manually assembled inputs may continue to borrow caller fields and
must not close those borrowed values.

Parsing uses a bounded temporary vector of borrowed document paths, validates
the complete request before cloning strings, and retires prefix scratch on every
refusal. The ordinary-user isolation transport also validates borrowed prefix
paths without retaining clones or growth buffers. Its 772-value envelope and
diagnostics remain unchanged. The 256-argument/document, 4096-byte value and
64 KiB aggregate limits, literal ordering and error precedence remain unchanged. See
[command request ownership checks](../../tests/packages/command-ownership-check.md).

The sandbox planners (`launch_plan`, `terminal_launch_plan`,
`command_launch_plan`) and `launch_session` return independently owned `Launch`
values. Keep each result in a mutable variable and call `plan.close()` after
inspection or after the child finishes. Close releases the argument strings,
vector and paths, resets every field and can be repeated. Source requests,
decoded state, account names and directory strings may be retired as soon as
planning returns. Planner inputs remain borrowed; manually assembled `Launch`
values with borrowed fields must not close those borrowed values. Do not close
copies of the same owned result as separate owners.

Planning retires dependency traversal, intermediate paths, environment and
template substitutions on success and refusal. The synchronous application and
account-session runners close their plan after the child has finished, including
pre-execution failures. This ownership contract preserves the sandbox argument
order, generation context, document grants and literal command tail. See
[launch-plan ownership qualification](../../tests/packages/launch-ownership-check.md).

The service also owns its loaded launch configuration, installed-state snapshot,
state-directory path and generation lease as one private preparation object.
Preparation closes partial ownership after configuration/state/lease refusal;
the runner closes the complete owner after validation or synchronous child
completion. Repeated close does not close a subsequently reused descriptor.
The reader still retires immediately after admission, while the generation lease
remains held through execution. No new public interface or serialized field is
introduced. See [launch-service lifecycle checks](../../tests/packages/launch-service-check.md).

The synchronous runners borrow their plan through child completion and retire
their argument-pointer vector and launch-status descriptors on return. They
inherit the existing environment, identity and separate standard streams; closed
standard descriptors remain closed. Exit codes, including 126 and 127, and
`128 + signal` statuses are returned unchanged. Failure to enter the planned
working directory or execute its program returns a diagnostic with the path,
stage and numeric OS error instead. The process never executes after a failed
directory change. A private close-on-exec status channel distinguishes setup
failure from an application's own exit code. The parent retains the generation
lease until the child is reaped. See
[launch-process checks](../../tests/packages/launch-process-check.md).

The isolated launch envelope keeps its existing canonical JSON and receipt
bytes. Its bounded reader owns the decoded nonce and argument strings and
releases partial records after malformed input; call `Request.close()` on a
decoded result. Receipt hashing and completion reads also release their scratch
on success and refusal. The 772-value, 512 KiB envelope and existing command
limits are unchanged, including literal non-NUL argument bytes. See
[launch-transport checks](../../tests/packages/launch-transport-check.md).

On Vinix, a peer's write shutdown remains readable after buffered input drains,
so a partial launch frame reports interruption without waiting for its input
deadline. See [socket EOF and resource recovery](../../tests/packages/launch-socket-check.md)
for both-architecture regression coverage and the deferred socket-budget limit.

The account authentication framing used for package actions keeps its VAUT
version-1 bytes and bounds. Its V `text_frame`, `decode` and `read_frame` results
own their fields and support wiping, repeatable `Frame.close()` cleanup.
Borrowed requests retain the existing wipe-only contract. Stream writes erase
and release their encoded scratch; failed receives erase and release partial
fields. See [authentication frame qualification](../../tests/packages/auth-frame-check.md).

The isolated-launch client also closes its owned authentication requests and
checks approval bytes without allocating text copies. Its caller-owned argv
remains borrowed throughout the handoff. Tests exercise a real root peer,
ordinary callers, protected stream transfer and complete cleanup after failed
approval or completion; see [launch client qualification](../../tests/packages/launch-client-check.md).

On Linux, account-session launch reads its executable identity directly from
`/proc/self/exe` with bounded stack storage. An unavailable, empty or oversized
identity refuses with a diagnostic before the session helper starts.

Software's **Launch options…** form exposes these commands for installed apps.
Enter arguments using single/double quotes to group values and backslash to
escape the following character outside single quotes. Empty quoted arguments
are preserved. Variables, wildcards, substitutions, redirection and pipelines
remain literal; incomplete quotes/escapes fail before starting the service.
The fields retain UTF-8 text exactly and reject invalid/control-character pastes
and edits beyond 4,096 bytes instead of silently truncating them.

Add each document's absolute path to **Allowed files**, then use its path
explicitly among the app arguments. Duplicate paths are refused, files can be
paged and removed, and an unfinished file entry must be added or cleared before
launch. **Working folder: private app data** is the default in this form; its
relative outputs are saved under the ordinary account's
`~/.local/share/vinix-apps/ID`. Choose **installed app** for apps needing their
packaged assets as the working folder. **Run** opens installed display apps
through the private authenticated X11 session and captures diagnostics for
other apps. The display route is frozen from the installed permissions when
the form opens; update candidates cannot select it. **Run in Terminal**
transfers the exact vector to Software's PTY. Input, grants
and working-folder choice cannot change while a worker is active. Returning to
the catalog or closing clears the draft; failed batch execution retains it for
correction. The service performs the actual file/access/trust/policy checks.
The [hosted Launch options checks](../../tests/packages/software-hosted-options-check.md)
cover literal forwarding and refusal in production, sanitizer and allocation
builds; [both target builds](../../tests/packages/section14-target-build.md)
also cross-link the compositor and actual bridge. Native guest interaction is
qualified separately.

Compact Software views retain Back, status and failure access. Editor and
launch controls appear in the full form; resize preserves arguments, explicit
grants, working folder, field focus and file-page selection. Escape leaves a
focused field and clears its selection; from an idle form it returns to the
catalog and discards the draft. Pasted control bytes, including Escape and
Enter, are rejected as text without navigating or replacing the field. Active
batch workers retain their runtime leases and close guard, ignoring Back,
Escape, editor and repeated launch actions until exit. This is a UI change;
literal vectors, installed permission checks, ordinary-account handoff and
the Terminal command contract are unchanged. See
[navigation checks](../../tests/packages/software-launch-navigation-check.md).

`pkgprotocol.command_words(text)` implements this bounded quoting grammar and
returns owned strings; `command_vector` validates and builds owned CLI arguments.
Release either with `free_command_values`. SDK vectors accepted by `run-args`
remain literal and never pass through this editor grammar again.

### Application context interface

Every package launch supplies these additive SDK-1 environment fields from the
admitted installed manifest and generation. They are the same for ordinary,
literal-argument and terminal launches, including the root-to-account handoff.
The sandbox starts with an empty environment and the service supplies these
values explicitly; ambient `VINIX_APP_*` values from the caller are discarded.

| Variable | Meaning |
| --- | --- |
| `VINIX_APP_SDK` | Context interface version, currently `1`. |
| `VINIX_APP_ID`, `VINIX_APP_VERSION` | Installed application ID and numeric three-component version. |
| `VINIX_APP_ARCHITECTURE`, `VINIX_APP_KIND` | Host target (`aarch64`/`x86_64`) and installed `native`/`linux`/`windows`/`apple` kind. |
| `VINIX_APP_GENERATION` | Canonical positive decimal generation counter. |
| `VINIX_APP_REPOSITORY`, `VINIX_APP_PUBLIC_KEY`, `VINIX_APP_SEQUENCE` | The application's admitted publisher ID, lowercase Ed25519 key and positive index sequence. |
| `VINIX_APP_DIR` | Absolute immutable app directory in the admitted generation. |
| `VINIX_APP_DATA` | Absolute ordinary-account private data directory; equals `HOME`, with `TMPDIR` at its `tmp` child. |
| `VINIX_APP_RUNTIME_ID` | Explicit runtime dependency ID, or empty for a self-contained app. |
| `VINIX_APP_RUNTIME_VERSION`, `VINIX_APP_RUNTIME_DIR` | Installed runtime version and directory in the same generation; for a self-contained app these equal its own version and directory. |
| `VINIX_APP_PERMISSIONS` | Sorted, space-separated declared permission names; empty when none are declared. |

The context reports the admitted snapshot. Upgrade/rollback/removal changes the
context of new launches. A running process retains its original fields and
generation lease, including when it reads the environment again after those
operations. It does not query a newer active state. The application index
sequence can differ from its runtime's sequence; the application fields describe
the application record. Determine the actual process identity with the normal
OS user/group interfaces.

The MIT-licensed [V application module](appsdk/context.v) exposes `Context`,
`Fields`, `load`, `decode`, `Context.validate`, `Context.declares`,
`Context.environment`, `Context.close` and `free_values`. It depends on V's
standard `os` module and does not import the package manager or signing library.

```v
import tools.packages.appsdk

mut context := appsdk.load()!
defer { context.close() }
println(context.id + ' ' + context.version)
println(context.data_directory)
```

`load` reads the current process environment and verifies `HOME`/`TMPDIR`.
`decode(Fields)` borrows input fields and returns an independently owned context.
It refuses missing/unsupported SDK values, malformed IDs/versions/key, zero,
noncanonical or overflowing counters, paths with controls/parent traversal,
mixed generation directories and unknown/duplicate permissions. Paths are at
most 4,096 bytes; IDs 128 bytes; numeric version components nine digits;
permission text 64 bytes and five distinct names. No shell expansion occurs.
`environment` returns owned literal `NAME=VALUE` strings; free them with
`free_values`. Close decoded/loaded contexts when done under manual memory
management. Older services without this interface produce a load error.

`declares` reports manifest permissions. Paths, document access, network,
process and device operations still use the actual sandbox and account policy.
These environment values are metadata, not an authentication token for another
process; applications can change their own environment. See
[native SDK qualification](../../tests/packages/sdk-context-check.md).

## Repository and JSON interfaces

Signed format-1 indexes require all five envelope fields (`format`, `repository`,
`sequence`, `expires`, `packages`). Each package requires all 18 base fields in
the `Package` model, including empty description/homepage/runtime strings, false
proprietary and firmware declarations, empty argument/permission/association/
dependency lists and `sdk`. Only the legacy `window_protocol` field may be
omitted, meaning zero. Each dependency declares `id`, `minimum` and `before`;
each payload declares `path`, `sha256`, `bytes` and `executable`, including
zero/false values.

The consumer verifies the signature over the original bytes before decoding.
JSON object/array/string/boolean/number types must match their fields. Null
collections, quoted counters, fractional/overflowing integers and unknown or
duplicate keys are refused, including duplicates written with Unicode escapes.
Unique escaped keys, arbitrary object field order and ordinary JSON whitespace
remain valid. Existing canonical publisher bytes and signatures are unchanged.

`pack` source templates retain documented omitted-field defaults but reject
unknown/duplicate fields and mismatched types. Packed inventory manifests require
complete declarations before `publish` or `publish-release` signs them. A failed
consumer refresh or enrollment leaves cached metadata, replay floors,
configuration and activation unchanged. See
[signed metadata qualification](../../tests/packages/index-schema-check.md).

Source templates and packed inventories use the bounded stored-manifest reader.
Source omissions keep their decoder defaults, including nested dependency and
payload fields; inventory declarations remain complete. `pack` still substitutes
the captured source inventory for template `files`. Both paths enforce manifest
field/count bounds before output creation, keep canonical publication bytes and
retire partial decoder storage. Full package validation remains in the publisher.
See [publisher manifest qualification](../../tests/packages/manifest-decode-check.md).

`pkgprotocol.decode_metadata_key` decodes one quoted JSON key into an owned
string, with 32 UTF-8 bytes and 194 input bytes as limits. It handles Unicode
escapes and surrogate pairs, rejects invalid UTF-8/escapes and trailing data, and
allows surrounding JSON whitespace. Free the returned string when finished.

```text
index.json                       format, repository, sequence, expires, packages[]
index.sig                        hex Ed25519 signature of exact index.json bytes
objects/SHA256                   immutable content
manifests/ID-ARCH-VERSION.json    publisher input, not consumer trust input
```

Expiry is UTC Unix seconds; sequence is a positive increasing integer. The signed
index embeds full manifests/hashes; consumers never acquire unsigned side metadata.

`repo-enroll ID URL PUBLIC_KEY_HEX` authenticates a current index with the supplied,
independently authenticated Ed25519 key before enabling that repository. Run
`update` to publish its catalog. Reusing an ID replaces the URL/key and preserves
architecture, launch account and policy. Local `file://` repositories support
offline enrollment. `repo-revoke ID` disables that publisher without fetching
metadata or deleting installed payloads/personal data; uninstall remains available.
Key replacement also revokes launch/rollback trust for old-key installations.

V callers own the configuration returned by `pkgcore.load_config()`,
`enroll_repository()`, `revoke_repository()` and the reviewed apply variants.
Call `Config.close()` when finished. It releases the returned identities and
policy fields. Caller-assembled configurations still follow the lifetimes of
their source fields.

`--json repo-list` emits `{format:1,architecture,repositories,history}`.
Repositories contain `{id,url,public_key}`; history contains
`{id,public_key,sequence,index_sha256}` for enrolled, revoked and replaced keys.
Listing takes a shared lock once a package store exists; an active writer gives
a busy diagnostic. A fresh image can be listed without initializing its store.

`--json repo-config` emits the separate
`{format:1,scope:"configuration",architecture,repositories}` document. It reads
only configured ID/URL/key identities under the package reader lock, without
fetching or inspecting catalog/history. Configuration errors and unsafe/busy
coordination still fail. It creates no package state on a fresh image. This
read API allows Software to select and review revocation even when maintenance
metadata is damaged; the existing `repo-list` contract remains unchanged.
Plain-text output explicitly says catalog/history have not been checked.
Neither result authorizes trust changes or proves that a repository is usable.

`pkgprotocol.decode_repository_configuration` requires the explicit scope and
all typed fields, validates up to 4096 unique repository identities, bounds the
reply to 8 MiB and owns its returned text/arrays until `close()`. Unknown,
duplicate/escaped duplicate, missing, null/coerced and incomplete fields are
refused. Configuration and full-history documents cannot substitute for each
other. Software requires this new read API from its paired package service;
unavailable or malformed responses preserve the previous valid list. Reviewed
revocation still reloads current configuration and uses the authenticated
administration transport. See [configuration-list checks](../../tests/packages/repository-config-check.md).

`repo-review enroll ID URL KEY` and `repo-review revoke ID` emit a read-only
format-1 `RepositoryReview`: `operation`, `architecture`, `id`, `url`,
`public_key`, `previous_url`, `previous_public_key`, `fingerprint`,
`index_sha256`, `sequence`, `expires`, `package_count` and `remembered_sequence`.
Enrollment verifies a current signed index with the supplied key and checks
retained replay/equivocation floors. No objects are downloaded and neither trust
nor persistent package state changes. A private metadata workspace is removed
on ordinary completion. Revocation needs only current configuration; its index
digest, sequence, expiry, count and remembered-sequence fields are empty/zero.
Its previous/current URL and key identify the exact configuration to disable.

Call `repo-apply FINGERPRINT enroll ID URL KEY` or
`repo-apply FINGERPRINT revoke ID` with the reviewed operation/arguments. Under
the writer lock, the service reloads configuration and compares the complete
intent; enrollment also re-verifies the signed index and sequence history.
Changed metadata, policy, launch account, repository/key or remembered floors
fail as stale before publishing trust/history. Review again. The fingerprint is
an opaque freshness check and grants no administrator authority. After successful
enrollment call `update` to load the combined catalog; a refresh failure does not
undo the trust change. Revocation retains payloads, personal data and history.

Software can stop the read-only `repo-config` and `repo-review` workers with
Stop, Cancel or Escape before publication. It kills and reaps the child,
discards partial or complete-but-unaccepted output and retires any trust
proposal/fingerprint. The previous valid list and literal entered ID/URL/key
survive for retry. Enrollment, revocation and their following authenticated
catalog refresh cannot be stopped through these controls and retain their
normal close guard. The subsequent configuration listing is read-only again.
Compact windows retain Back/Stop/Cancel, status, progress and failure access;
they expose no confirmation and preserve URL paging/review state across resize.
An idle Escape blurs the editor first, then returns to Software. See
[navigation checks](../../tests/packages/software-repository-navigation-check.md).

Idle compact repository forms from 180×130 also offer **Reload list**, including
after stopped, failed or invalid reads. Reload preserves the entered ID, URL,
key and previous valid list. Optional diagnostics require a complete row and
status space. At 180×220, **Browse repositories** pages through configured
identities and opens the compact administrator prompt for a selected refresh.
The request uses the displayed identity fingerprint and preserves the
repository editor's entered values. At widths of 320 pixels or more,
**Go offline** is available beside **Reload list**. See
[compact recovery checks](../../tests/packages/software-repository-recovery-check.md).

The lightweight [`pkgprotocol` repository module](pkgprotocol/repositories.v)
provides bounded `decode_repositories`, `decode_repository_review`, input/response
validation and explicit `close()` methods for consumers with manual memory
management. Status has at most 4096 repository/history records and encoded
responses are bounded to 8 MiB. Unknown formats and incomplete intents fail closed.

`pkgprotocol.valid_repository_url(url)` is the shared borrowed syntax check for
service configuration and repository proposals. HTTPS bases require a nonempty
authority, balanced nonempty host brackets, complete `%HH` escapes and an optional
decimal port in 0..65535. Credentials, whitespace, backslashes, queries and
fragments refuse; host resolution and certificate verification occur during
acquisition. HTTPS bases are bounded to 4096 bytes. Literal `file:///` paths keep
their 1024-byte suffix limit, reject empty/dot/parent components and preserve
spaces, percent signs and Unicode without decoding. The check never normalizes
the accepted identity. See [URL agreement checks](../../tests/packages/repository-url-check.md).

V callers of `pkgcore.repository_configuration(root)` receive independently
owned architecture/repository fields. Call `RepositoryConfiguration.close()`
after use; repeated close of the same owner is harmless. The reader transfers
only the public projection and retires unused policy/launch-account storage and
its directory path. `Service.policy()` similarly retires source configuration
and paths while returning the existing owned canonical `PolicyDocument`; keep
calling its `.close()`. Neither reader opens catalog/history or creates fresh
state, and both retain reader locking and their existing wire formats. Policy
reads report stored settings independently of the service's offline overlay.
See [configuration observation qualification](../../tests/packages/configuration-observation-check.md).

`pkgcore.repository_status(root)` returns an owned strict `RepositoryStatus`:
call `.close()` after use. Its architecture, configured repositories and replay
floors remain valid independently of source files and other observations. The
reader retires unused configuration fields and paths, including complete source
configuration on refusal. Format, wire ordering, reader locking and authenticated
legacy-floor recovery are unchanged. Synthetic documents can borrow fields and
must keep their caller-managed lifetime. See
[strict repository observation qualification](../../tests/packages/repository-status-ownership-check.md)
for the original measured scope. The subsequent
[bounded signed-index qualification](../../tests/packages/index-decode-check.md)
removes the decoder residual and requires zero retained bytes on authenticated
status paths. Indexes use the stored-manifest reader's field bounds while keeping
signature-first verification, complete declarations, exact publisher bytes and
the full unsigned sequence/signed expiry ranges.

History is keyed by ID/key, independent of mirror URL, and records exact signed
index bytes. Reject lower sequences and changed bytes at an existing sequence;
increase sequence for expiry renewals too. Revocation and empty refreshes retain
floors. History is durable before configuration/catalog publication: retry an
interrupted enrollment/refresh with the same or a newer signed index. An older
cache is refused until refreshed. The administrator owns this local history;
it is not a hardware trust anchor. See the
[administration and recovery contract](../../docs/application-distribution.md#trust-and-configuration).

After explicit revocation/key replacement, migration can retire a cached
snapshot whose key fails current curve admission only if existing history pins
the exact ID/key, SHA-256 of index bytes and decoded sequence. The pinned text
must still have a complete valid index shape. No floor is synthesized, lowered
or removed. A valid key always requires signature verification, even when its
cached bytes already match history. Missing/different history, altered text,
ambiguous cache records and still-enabled invalid identities fail closed.
Enrollment review/apply evaluate the proposed configuration consistently, so a
verified replacement can recover before the old cache is refreshed. Read-only
review/status and enrollment leave that cache unchanged; successful refresh
publishes the replacement catalog. The original invalid key remains unusable
for enrollment, launch and rollback. No wire/schema changes are required. See
[recovery checks](../../tests/packages/publisher-recovery-check.md).

Consumer `trust-history.json` and `publish-release`'s `.publisher/history.json` are complete
durable records. Their format-1 envelopes require `format` and respectively
`repositories` or `indexes`. Every floor requires `id`, `public_key`, positive
`sequence` and `index_sha256`. Unknown/duplicate fields, escaped duplicate names,
null collections and invalid JSON value types are refused, including a root
`null`. Explicit empty arrays remain valid for a fresh store; an absent file
still follows initial/legacy migration rules. Canonical writer bytes are unchanged.
Present malformed files are never normalized into empty history or overwritten
by a failed refresh/enrollment/publication. Restore the retained history under
the appropriate writer lock before retrying; revocation requires no history.
See [history qualification](../../tests/packages/history-schema-check.md).

Both history envelopes use the internal bounded stored-metadata reader. It
enforces the 8 MiB input and 4,096-identity limits while parsing, preserves the
full u64 sequence range and exact writer bytes, and retires partial fields on
refusal. Only `ENOENT` permits initial empty history; other path errors, leaf
aliases and special files refuse. Decode diagnostics keep their consumer or
publisher prefix while retiring the original error. See
[complete decode and file-reader checks](../../tests/packages/history-decode-check.md).

The local `catalog.json` cache is an array of complete
`{repository:{id,url,public_key},text,signature}` snapshots, with at most 4,096
distinct repository IDs. Configuration has the same repository limit and shares
identity/source validation. The signed text is nonempty and signatures are
nonempty strings of at most 256 bytes, including permitted legacy whitespace;
signature authentication, expiry and replay-floor checks still follow decoding.
Exact signed bytes are preserved. Missing/unknown/duplicate fields, null or
coerced values, invalid identities and a root null refuse admission. An absent
cache or explicit empty array remains valid; a dangling cache link is an error.
Restore damaged cache/history under the package writer lock instead of resetting
them to empty records. See [cache qualification](../../tests/packages/snapshot-schema-check.md).

Cached wrappers use the internal bounded stored-metadata reader. It enforces
field bounds and the 4,096-record/8-MiB limits during parsing, retires partial
owned records and keeps signed text and legacy signature whitespace exact.
Cache-file reads retire source/path/error scratch and treat only `ENOENT` as an
initial empty cache. Restoring trusted ordinary metadata permits retry without
rewriting a damaged cache. See [complete snapshot decode checks](../../tests/packages/snapshot-decode-check.md).

`view` emits one `{format:1,generation,architecture,offline,catalog_error,update_error,rows,launch_user}`
JSON object. Rows include ID/name/description, available/installed version, target,
kind, repository/key, license/proprietary/firmware flags, permissions, explicit
install/update flags and policy diagnostic. Additive `installed_name`,
`installed_kind` and `installed_permissions` fields describe the actual installed
manifest for launch controls; an explicitly empty installed permission set must
not inherit the planned candidate's permissions. Older consumers may ignore
these fields; older services retain the previous presentation fallback.
`installed_window_protocol` adds the installed native-window declaration.
For an installed row, `diagnostic` gives the first trust/policy blocker in the
active installed dependency closure, including a revoked or cryptographically
invalid runtime publisher. A pending candidate cannot hide that blocker until
activation. If the installed closure has no blocker, the field checks the
displayed candidate's own trust/policy. It does not resolve a new application's
complete closure or promise a successful launch. Catalog expiry, payload
integrity and sandbox/device/runtime failures are separate checks. Uninstall
remains available. See [diagnostic checks](../../tests/packages/diagnostics-check.md).
Pending rows include `update_action`
(`install`, `update`, `remove`; otherwise empty), with `updatable:true`. They
come from one complete `upgrade` resolution and include runtime/data additions,
updates and removals, even if no application version increases. `version` is the
planned target; removals retain the installed version/provenance. Constraints,
policy and installed publisher ownership determine this plan. Manifest/key
changes and pin-required downgrades also count; index sequence renewal alone
does not. Call `review upgrade`, then `apply` with that review to maintain this
whole set. Installing an individual dependency makes it an explicit root and
has different semantics.

Expired/missing catalogs set `catalog_error`; resolution failures set
`update_error`, leave all update flags false, and retain installed metadata.
`updates` returns nonzero for either error, so an empty successful result means
no advertised package changes. New catalog applications show available publisher
metadata; full installation resolution occurs during review. The view is read
under a shared package lock and rejects more than 4096 rows or 8 MiB of encoded
metadata. `status` emits format-1 installed
state; `plan` emits `{requested,packages}`; `--json search/info/updates` emits one
row per line. Consumers ignore additional fields and reject unknown formats.
Success is exit 0; failures are nonzero with stderr diagnostics. Human progress
text is not a machine protocol.

`view`, `updates`, `status`, `list` and `verify` take no operands; `info` requires
exactly one package ID. Operand-count errors are reported before configuration
or state reads, after global option parsing. `verify` checks the complete
installed closure. `search` continues to accept multiple literal query words.
See [CLI operand checks](../../tests/packages/observation-arity-check.md).

V clients receive independently owned snapshots from `Service.state()` and
`Service.verify()`, including the fresh empty state. Retire each result with
`State.close()`; repeated close of the same owner is harmless. Configuration and
directory scratch retire before returning, and verification failures release
their captured state before returning the caller-owned error. For example:

```v
mut installed := service.state()!
defer { installed.close() }
println(installed.generation)
```

This close contract also applies to public transaction, rollback and deployment
replies, including no-ops: `Service.transact`, `transact`, `Service.rollback`,
`rollback`, `rollback_reviewed`, `Service.deploy` and `Service.apply_deployment`.
They own every requested ID, publisher identity, architecture and nested manifest
independently of configuration, preparation and other replies. Retire each with
`State.close()`; CLI maintenance commands do so after success. Configuration,
decoded states, deployment documents, prepared plans and staging/download scratch
retire on success or refusal. See
[activation request qualification](../../tests/packages/activation-request-check.md).
HTTPS request arguments and Range-fallback messages also retire on completion
or refusal. Repeated public fetch, signed refresh and install operations against
local TLS retain zero scoped V request/reply storage while preserving certificate,
redirect, size, resume and activation checks. The
[native TLS qualification](../../tests/packages/https-runtime-check.md) repeats
these public calls using real target curl/OpenSSL on both architectures,
including retrying an interrupted transfer from its exact retained prefix.
Curl/OpenSSL process memory remains outside the scoped parent allocation
measurement. See
[HTTPS ownership qualification](../../tests/packages/https-owner-check.md).
Internal activation states, low-level fresh `read_state` values and caller-built
states can borrow metadata and retain their existing lifetimes. Public preview
plans have their separate `Plan.close()` contract. Status skips payload
scanning; verify holds its reader lock through completion. Returned metadata is a
captured observation, rather than a continuing lease on installed files. Wire
fields and output bytes are unchanged. See
[status ownership qualification](../../tests/packages/status-ownership-check.md).

`pkgcore.software_view(root, offline)` also returns an independently owned
`SoftwareView`. Call `.close()` after rendering, encoding or replacing it;
repeated close of one owner is harmless. Headers, rows, permissions and installed
requirements survive configuration/catalog/state retirement and closing another
view. Reader locks, fresh-image behavior, field ordering and JSON contracts are
unchanged. The observation grants no lease or maintenance authority. Caller-built
values may borrow data and keep their caller-managed lifetime. See
[catalog observation ownership](../../tests/packages/software-view-owner-check.md).

Presentation clients can use `pkgprotocol.disk_budget(available, needed, reserve)`
to compute an allocation-free `DiskBudget`: `required`, exact `shortfall` and an
`overflow` flag. `.fits()` is false on overflow; wrapped totals are never used.
`Review.space_sufficient()` applies the ordinary zero-cost no-op exemption;
mirror destination checks always enforce the reserve. A complete
`MirrorReview.cache_space_sufficient()` checks a separate cache only when it
needs acquisition. On a shared filesystem, destination `disk_needed` already
includes cache acquisition. These helpers interpret existing SDK-1 counters;
they add no wire fields or installation authority. The service repeats its
disk check under the transaction lock before making changes. See
[space review qualification](../../tests/packages/software-space-check.md).

[`pkgprotocol.decode_software_view`](pkgprotocol/view_reader.v) returns an owned
`SoftwareView`; call `.close()` on cancellation, replacement or retirement.
All eight header fields and eighteen base row fields are required, including
empty diagnostics/strings/arrays, zero counters and false flags. Duplicate known
keys (including escaped spellings), null/coerced fields, invalid UTF-8/Unicode,
noncanonical/overflowing counters and trailing input are refused. Row identities
must be unique, architectures must match the header (or `all` for data), and
update flags/actions must agree with installed versions and error status.

Installed launch columns support three complete shapes: none (legacy),
name/kind/permissions, or all four including window protocol. Partial groups and
empty installed name/kind in a supplied group are refused. Explicitly empty
installed permissions remain empty; they never inherit the displayed candidate's
grants. Unknown additive fields are ignored after bounded JSON syntax/Unicode
checking, with an extension recursion limit of 32. Known field bounds still
apply: 8 MiB per reply, 4096 rows, five permissions per set, and the existing
package text limits. Partial records, arrays and temporary extension buffers
are freed on refusal under manual memory management. Software publishes only a
complete valid view and frees refusal errors. See
[catalog metadata qualification](../../tests/packages/view-metadata-check.md).

Software rows also carry the additive `installed_repository` and
`installed_public_key` pair. These identify the installed generation's recorded
source, independently of `repository`/`public_key` for the displayed catalog or
update candidate. Both fields must be present together or omitted together.
An omitted or explicitly empty pair means unavailable; a nonempty pair requires
an installed version, valid repository ID and canonical 64-character key.
Partial, duplicate, coerced or invalid pairs refuse the entire reply. Historical
provenance remains visible after revocation or key rotation and does not grant
trust. Both strings belong to the owned view and are freed by `.close()`.
Existing SDK-1 readers ignore the additive fields. See
[installed provenance checks](../../tests/packages/software-provenance-check.md).

The additive `installed_dependencies_known`/`installed_dependencies` pair
describes requirements from the installed generation, independently of the
displayed update. A known list requires an installed version; an empty known
list means no declared requirements. Omitted pairs, or `false` with an empty
list, mean unavailable information. Partial pairs and unknown nonempty lists
refuse the view. Each of at most 128 requirements has explicit `id`, `minimum`
and `before` strings. IDs are unique; optional bounds use canonical package
versions, with inclusive minimum and exclusive before. Two supplied bounds
must form a nonempty range. Duplicate/escaped keys, coerced values and malformed
records refuse the complete response and retire partial storage.

These facts grant no installation or removal authority. Software's Diagnostics
inspector shows complete requirements and installed dependency versions, plus
one deterministic requested package that needs the selection, including through
shared dependencies and cycles. It warns when legacy rows leave the usage graph
incomplete. Review inspectors retain their reviewed-target scope. See
[installed dependency checks](../../tests/packages/software-dependencies-check.md).

The additive `installed_license`, `installed_proprietary`, `installed_firmware`
and `installed_runtime` group records payload declarations from the installed
generation. The displayed `license`, `proprietary`, `firmware` and `runtime`
continue to describe the catalog/update candidate. All four installed fields
must be supplied together or omitted together. An omitted group, or an empty
license with false flags and an empty runtime, means unavailable information;
Software reports that explicitly instead of borrowing the candidate's facts.
A nonempty license requires an installed version and a printable identifier of
at most 256 bytes. A runtime is empty or a valid package ID of at most 128 bytes;
known installed Linux/Windows/Apple kinds require one. Partial, duplicate,
coerced and malformed groups refuse the entire response. The two strings are
owned and retired by `.close()`. Existing SDK-1 readers ignore these additions.

Software's License inspector labels the displayed and installed versions,
licenses, proprietary/firmware declarations and runtime IDs, preserving complete
values in full and compact pages. These are historical declarations, not license
acceptance, firmware authorization or runtime-update approval. Reviewed-target
details retain their reviewed scope. See
[installed payload checks](../../tests/packages/software-payload-check.md).

`pkgprotocol.decode_registration(text)` reads the desktop presentation projection
of a format-1 installed generation. Its owned `RegistrationSnapshot` contains
`format`, positive `generation`, `architecture` and `packages`; each
`RegisteredPackage` contains `id`, `name`, `description`, `architecture`, `kind`,
`permissions` and `associations`. Input packages retain the stored state's
`{"package":{...},...}` envelope. Call `.close()` on the returned snapshot.

Every projected field is explicit, typed and unique, including escaped key
spellings. Empty strings/arrays remain explicit; null, malformed Unicode,
trailing input, duplicate package IDs and fractional/overflowing generation
numbers are refused. Bounds are 8 MiB, 4096 packages, five permissions and 128
MIME associations per package, with the existing ID/text limits.
Association names follow the same bare MIME grammar and 128-byte total limit
used for package manifests; JSON escapes are decoded before validation.
Other stored state fields are syntax-checked with at most 32 extension nesting levels and
retired without building a payload/provenance tree. Partial input releases its
owned fields and arrays on refusal. The compositor also requires a canonical
positive u64 activation target and matching snapshot generation/architecture.
The package service remains authoritative for complete state, trust, policy and
launch admission. See [registration qualification](../../tests/packages/registration-check.md).

For live operation progress, pass `--progress` to `update`, `update-media`, `install`, `remove`,
`upgrade`, `repair`, `apply`, `deploy`, `deployment-apply`, `deployment-add-apply`,
`rollback`, `verify`, `mirror` or `mirror-apply`. Health supports a separate stderr channel described
below. Other progress commands refuse `--json`. Ordinary human output/diagnostics are retained;
presentation records occupy complete stdout lines prefixed by
`VINIX-PACKAGE-PROGRESS ` followed by a format-1 JSON object. The producer flushes
each frame. Readers must handle frames split across pipe reads and multiple
frames in one read. These events neither authorize changes nor replace exit
status, payload verification or the installed-state protocol.

Every record explicitly contains `format`, `phase`, `package`, `repository`,
`path`, `current` and `total`. Phases are `resolve` (resolved reviewed inputs),
`metadata` (signed catalog transfer), `download`, `verify`, `copy` (staged payload),
`stage` (staged package count), `activate` and `complete`. Package/repository IDs
may be empty when a phase covers the entire operation. Paths are safe relative
payload/metadata paths. Download/copy counters use bytes; stage counters use
packages. A zero total is indeterminate. A byte counter reaching its total
does not mean the transaction completed. `resolve`, `verify` and `activate`
have zero counters; `complete` has `current:1,total:1` and is emitted only after
the relevant durable publication/activation succeeded, including unchanged
transactions. Failures may leave a partial phase and emit no completion event.

Downloads preserve bounded partial files for transport retries and promote only
verified bytes. If a completed resumed transfer fails its signed size/hash check,
the service discards that partial and retries once from byte zero at the same
source. Invalid complete/oversized partials start fresh directly. Fresh-transfer
integrity failures stop; transport failures retain their new partial. Progress
may reset to zero during recovery, and completion still requires activation.
Metadata, payload verification and offline sources require ordinary regular
files; directories/FIFOs in partial cache paths refuse before transfer. See
[download recovery qualification](../../tests/packages/download-recovery-check.md).

Existing partials must have exactly one hard link, even when already complete
or invalid/oversized. Unsafe shared partials are retained for inspection without
changing the other file's bytes or permissions. Retire only the partial alias
under the writer lock or with workers stopped; an ordinary verified partial can
then retry without its upstream object. Promotion captures the object directory
and partial, verifies length/hash on that descriptor, checks named identity/link
count before mutation/publication, and uses captured `fchmod`/`fsync` and
directory-relative atomic rename. Interrupted flushes retry. A post-publication
storage failure reports **cached payload saved**; it does not report transaction
completion. See [cache-promotion checks](../../tests/packages/cache-promotion-check.md).

An HTTPS server's explicit byte-range refusal (curl exit 33) permits one fresh
transfer, replacing the prefix only when fresh bytes arrive. A completed fresh
fallback is classified as fresh, so an integrity failure cannot trigger another transfer. Certificate,
hostname, access-denial and redirect failures preserve the prefix. The existing
HTTPS-only, TLS, size and retry/time bounds apply to both attempts. See
[real TLS transport qualification](../../tests/packages/https-check.md).

HTTPS output rechecks captured size, named identity and the single-link rule
after admission/progress callbacks and before writing each body chunk. A changed
file stops further writes, including when only an empty response remains; final
progress cannot change it and still produce transport success. Flushes retry
`EINTR`; other storage errors retain bounded data for inspection and retry.
These checks require controlled package directories and the writer lock; they
do not freeze concurrent administrator changes between system calls. See
[callback/recovery qualification](../../tests/packages/https-output-guard-check.md).

HTTPS failures retain the `download failed (N)` status prefix and repository URL,
and now include a local explanation and next step. DNS/proxy/connection errors,
timeouts, interrupted responses, HTTP refusal, TLS handshake/identity/CA-bundle
failures, size limits and missing transport tools have distinct guidance. The
explanation uses curl's exit status, so it also reaches administrator-service
clients without access to the transport's stderr. HTTP exit 22 identifies an HTTP
error without guessing an exact response status. Unknown codes retain their
number and generic diagnostic guidance. These messages do not alter certificate
verification, authenticated bounds, automatic retry rules or transaction state.
See [diagnostic qualification](../../tests/packages/https-diagnostics-check.md).

Frames are bounded to 8192 bytes. Identifiers/paths, phase-specific counter
limits, JSON field types and formats are validated by
[`pkgprotocol.decode_progress`](pkgprotocol/progress.v). The nonrecursive reader
also rejects unknown/escaped-duplicate fields, invalid UTF-8 and noncanonical
numbers, and retires partial results on refusal. Decoded events own their
strings; `.close()` releases them under manual memory management. A rejected
decode returns an owned error: consumers that discard it must free it too.
Software retires those errors while leaving the last admitted progress and
human diagnostic stream intact. Its fragmented stream, size-limit recovery,
phase rendering and repeated retirement have
[allocation checks](../../tests/packages/software-progress-memory-check.md).
Operation consumers ignore unsupported/malformed frames and continue to report human diagnostics
and process exit status. Counter progress is sampled approximately every 200 ms
during HTTPS transfers and local copies, plus initial/final transfer counters;
package and verification boundaries may emit additional frames.

Software's dedicated Verify worker exposes Stop/Cancel/Escape in full and
compact views. Cancellation kills/reaps only that read-only scan, discards its
unaccepted progress, pending bytes and human output, and preserves catalog
query/filter/selection for a fresh retry. Search focus is left when starting
the scan; pasted Escape does not trigger cancellation. A `complete` frame keeps
a waiting status until the worker exits, including when subsequent human output
claims success. Late failure output remains available for final diagnostics.
Only successful exit with final completion admits success. Transactions and
running applications can emit `verify` frames without acquiring these stop
controls. Service arguments, authorization, scan behavior and progress format
are unchanged. See [navigation checks](../../tests/packages/software-verify-navigation-check.md).

V administrative clients set `Service.progress` to an optional observer.
Config-taking transaction fixtures use `TransactionOptions.progress`; the service
uses its own configured observer when forwarding transaction options. Callbacks
receive borrowed event strings valid for the call: clone any retained fields,
and do not close borrowed events. Observers are presentation hooks, outside the
review identity; current trust, policy and resolved inputs are still checked
under the package lock. No observer enables an installation cancellation mode.

Maintenance commands load configuration under the package writer lock; read-only
review/plan/status/verification use its reader lock. The command's startup cannot
retain an older policy or publisher after a completed administration change.

State locks and generation leases require one hard link and the same named
regular inode at admission and after acquiring the nonblocking lock. Writers
change lock permissions only after exclusion. Collection and data purge recheck
the lease relative to its captured generation directory; a shared or replaced
lease refuses. Stop workers/applications before restoring trusted coordination
files. These checks do not freeze later administrator namespace changes. See
[coordination identity checks](../../tests/packages/coordination-identity-check.md).

`verify`, including `--json verify`, checks all installed payloads before reporting
success. Readers and launches return a busy-transaction diagnostic promptly.
`--progress verify` uses the existing format-1 indeterminate `verify` frames:
one scan-start event, an event identifying each payload and application launcher,
and `complete` only after all checks pass. It remains read-only under one reader
lock. Plain and JSON Verify output retain their existing shapes; `--progress`
cannot be combined with `--json`. A failed scan emits its diagnostic and no
completion or partial JSON state. Status does not scan or emit verification
progress. Empty/fresh installations report a completed empty scan without
creating package state. Integrity verification does not authorize launch or
require a working catalog, repository history, network or publisher enrollment.

Software's **Verify installed** starts this read-only worker without an
administrator prompt or catalog refresh. It preserves the current package list,
filter and selection, shows streamed check paths, and retains failures in
**Failure details** with repair guidance. Success stays visible instead of being
replaced by a catalog reload. Exit failure or a missing/finally superseded
completion frame cannot report success. The window may close during a scan;
closing stops only its verification reader. Review confirmation screens do not
offer verification. See [verification checks](../../tests/packages/verify-progress-check.md).

`health` inspects every installed package even when earlier packages have issues.
It takes no IDs and returns exit 0 when the complete report was produced,
including reports with integrity issues. Configuration/state/lock failures still
return nonzero. Scripts use `--json health` and inspect the rows, or use `verify`
when they need a nonzero exit for damaged installed files. `--progress health`
emits flushed format-1 progress records on stderr, leaving the human report on
stdout. It also supports `--json --progress health`: stdout contains exactly the
same complete JSON snapshot as `--json health`, and stderr carries progress or
fatal diagnostics. Consumers must drain both pipes, including after process
exit, and require exit 0 plus a valid complete report; a completion frame alone
does not establish success. Other commands retain their stdout progress format
and continue to refuse `--json --progress`.

The owned SDK 1 `pkgprotocol.HealthReport` contains required `format:1`,
`generation`, `architecture` and `rows`. Rows are sorted by unique ID and require
`id`, `name`, `version`, `kind`, `repository`, `public_key`, `issue` and
`diagnostic`. `issue` is empty for verified files/registration, or `namespace`,
`payload`, or `registration` for the first issue in that package. Every package
gets a row; a clean application row does not assert that its dependencies are
healthy. Counts are derived from the rows. These are installed provenance
records, not a current publisher/trust claim or repair approval.

`Service.health()` holds one reader lock, loads configuration/state without
loading catalogs, and returns independent owned presentation fields. Its optional
observer emits indeterminate `verify` frames for packages and `complete` when
the report is finished, even if issues exist. It writes no health cache or state.
Missing, expired, damaged or revoked repository metadata does not prevent an
integrity observation. The report does not relax trust or policy for repair or
launch, and it does not inspect personal data or extraneous generation-global
names. Existing controlled-parent and same-authority mutation limits apply.

`decode_health` rejects missing/unknown/escaped-duplicate fields, wrong types,
invalid UTF-8, noncanonical/overflowed counters, unsorted/duplicate IDs and
incoherent issue/diagnostic pairs. Responses are bounded to 8 MiB and 4,096 rows;
diagnostics are at most 384 UTF-8 bytes. The scanner escapes unsafe filesystem
bytes and visibly marks truncation. `HealthReport.close()` retires service-created
or decoded rows. Software's **Health report** lists problems first and pages the
complete retained provenance and diagnostic; **Review all repairs** obtains a fresh
version-preserving repair review before administrator confirmation. See
[health report qualification](../../tests/packages/health-report-check.md).

Software shows the currently inspected package and indeterminate progress. It
accepts one initial `verify` frame, bounded package/repository `verify` frames,
then one `complete` frame. It requires the number of package frames to match the
decoded report rows, drains stderr independently of the 8 MiB stdout snapshot,
and refuses malformed, partial, out-of-order or oversized progress and any
stderr diagnostic, including after completion. Failure details retain the bounded
stderr tail. **Stop inspection** or Escape kills and reaps only this read-only
worker, discards partial results and leaves Reload available; compact windows
also offer Stop. Closing the window uses the same read-only worker retirement.
See [progress/cancellation checks](../../tests/packages/health-progress-check.md).

Software also accepts Cancel for the pending health read. Stop clears buffered
stdout, pending stderr, errors, package counts, report pages and truncation
state; the query/filter and prior diagnostics remain for a fresh Reload.
Compact views expose Reload, status/progress, failure access and the generation
summary when space permits, while retaining selection and detail paging across
resizes. A complete progress frame shows a waiting status until process exit;
the existing strict report/count/progress/exit admission remains unchanged. See
[health navigation checks](../../tests/packages/software-health-navigation-check.md).

On a fresh image, status/verification do not initialize package state. Direct
administrator edits to configuration must honor the same lock or quiesce package
operations; arbitrary root filesystem writes are outside this contract.

Changed install/remove/upgrade/deployment reviews also preflight the exact future
generation's serialized state, including its generation and previous counters.
The persistent state must fit the existing 8 MiB metadata limit even when every
signed repository and individual manifest is valid. Apply repeats this check
under its writer lock before retiring abandoned stages, acquiring objects or
creating a generation. Oversized state returns a diagnostic asking for a smaller
requested set or less package metadata; the active state, caches and recovery
work survive. A successful apply writes the same bytes it preflighted. No-op
reviews and rollback retain their existing behavior. See
[generation metadata checks](../../tests/packages/state-preflight-check.md).

Catalog reads authenticate each selected signed index once and check retained
sequence/digest floors before exposing its manifests. Temporary decoded cache
wrappers, histories and index envelopes retire after the read; returned package
fields remain valid. Configured publisher identity strings retain their existing
borrowed lifetime. A later repository's signature, schema, expiry, identity or
replay failure returns no partial catalog. Revoked snapshots remain ignored by
catalog admission, without weakening enrolled publisher checks. The
[catalog ownership qualification](../../tests/packages/catalog-ownership-check.md)
records that initial reduction and its remaining allocations.

Model admission now checks identifiers, digests, printable fields, relative paths
and version components directly from their bytes. Manifest, dependency,
configuration and organization-policy validators release their duplicate maps
on success and rejection. Path collision checks borrow a prefix only for map
membership. These functions preserve their borrowed inputs and existing error
messages. `version_parts` still returns an owned three-element array; clients
using manual memory management must free it, and rejected calls return only an
owned diagnostic. The [validation memory qualification](../../tests/packages/validation-memory-check.md)
measures model scratch separately from decoded metadata, returned errors and
whole-service memory.

Refresh incrementally encodes authenticated snapshot wrappers in their existing
JSON array format. After each repository passes signature, schema, expiry and
retained sequence/digest checks, its serialized prefix must fit the 8 MiB cache
limit, including commas, JSON escaping and the final closing bracket. A prefix
that cannot fit fails before later repositories are fetched or the new catalog
is decoded. The existing cache and replay history remain unchanged; refresh's
temporary workspace is removed. A smaller set of metadata can retry normally.
Fetched signed text, its decoded indexes and encoder buffers retire on
success and failure; returned catalog manifests remain independently owned.
See [cache preflight qualification](../../tests/packages/cache-preflight-check.md).

Replay-history updates and legacy-cache migration return independent identity,
key and digest fields. Their internal consumers retire the superseded history
and temporary authenticated indexes instead of keeping borrowed snapshots alive.
Repository status transfers those owned history records to its result; reviewed
enrollment and publisher release retire their private copies after use. Sorting,
identity limits, rollback/equivocation checks, retired-key recovery and persistent
JSON stay compatible. The [history ownership qualification](../../tests/packages/history-ownership-check.md)
separates history/hash scratch from remaining reader and whole-service memory.

Configuration and consumer/publisher replay-history serialization use owned
buffers that retire after writing or refusal. The 8 MiB persisted-document limit
includes the trailing newline, and overflow preserves the previous document.
Repository review identities keep their exact existing JSON and SHA256 digest;
their combined hash input does not acquire a persisted-document size limit or
newline. Enrollment/revocation retire temporary comparison digests after use.
See [administration metadata qualification](../../tests/packages/administration-metadata-check.md)
for byte compatibility, boundaries and measured serializer/hash ownership.

Signature decoding scans the caller's string with fixed scratch and returns an
owned 64-byte result only for a valid hex representation. It preserves the six
ASCII outer whitespace bytes, optional `0x`/`0X`, mixed hex case and a 127-digit
form with an implicit leading zero. Invalid hex retains its first-byte/index
diagnostic before wrong-length refusal. Scanning remains linear in input size;
the verifier still checks index size, publisher key, cryptographic signature,
metadata identity and expiry in the same order. See
[signature decoding qualification](../../tests/packages/signature-decoding-check.md).

Enrollment transfers loaded signed text only after signature and metadata
admission; every earlier failure retires those inputs. Temporary proposals own
their array and cloned new publisher identity, while retained identities and
policy borrow the current configuration. Read-only reviews retire these
proposals and their decoded configuration after cloning the returned review
fields. Rejected review construction retires its partial owned fields too.
Metadata descriptor reads keep synchronous `stat` scratch on the stack.
See [enrollment ownership qualification](../../tests/packages/enrollment-ownership-check.md)
for failure/retry, ownership and persistent-trust checks.

Configuration JSON preserves legacy omitted-field defaults, including partial
policy objects. Present fields must have the declared JSON types; null values,
unknown keys and duplicate keys (including escaped equivalent spellings) are
rejected at the envelope, repository, policy and version-pin levels. Explicit
empty arrays, false booleans and zero reserves keep their meaning. This prevents
a policy typo from silently selecting default permissions or an unrestricted
allowlist. Rejection happens before transaction cleanup or acquisition and
preserves configuration bytes, cached metadata and installed generations. Restore
valid configuration under the same package lock before retrying. See
[configuration qualification](../../tests/packages/configuration-check.md).

V administrative clients can use [`pkgcore.Service`](pkgcore/service.v) with
`root` and a per-command `offline` flag. It retains no configuration snapshot.
Its `refresh`, `transact`, `deploy`, `plan`, `review`, `rollback`, `collect`,
`mirror`, `review_mirror`, `apply_mirror`, `state`, `verify`, `health` and `run` methods acquire the appropriate lock before
loading configuration. Config-taking core functions remain explicit snapshot
operations for isolated fixtures; they do not reload administrator configuration.
Production clients should use the service or the versioned CLI protocol.

`deployment-lock [ID...]` emits a format-2 `{format,architecture,packages,locked}`
document. `packages` contains sorted explicit roots; `locked` contains the entire
resolved dependency/runtime closure, sorted by ID. No IDs selects the current
requested roots; explicit IDs replace them. Resolution prefers authenticated
installed versions, otherwise the latest compatible candidates. Each locked
record requires `id`, `version`, `architecture`, `repository`, `public_key`,
`minimum_sequence` (positive unsigned 64-bit) and `metadata_sha256` (lowercase
SHA-256). Roots and records are unique and bounded to 4096 each.

`pkgprotocol.decode_deployment_document` reads either deployment format into an
owned `DeploymentDocument`; call `close()` when finished, including under
`-gc none`. The JSON schema, 8 MiB input limit, 128-byte IDs, 29-byte versions,
16-byte architecture fields, 64-byte key/digest fields and 4096-entry arrays are
enforced during parsing. Unknown/duplicate/escaped duplicate, missing, null,
coerced, truncated and trailing fields fail with partial storage released. Field
order and unique escaped keys remain valid; format 1 forbids `locked`, while
format 2 requires it. This wire decoder checks structure and bounds. The service
also validates IDs, canonical versions, digests, positive sequences, target
architecture and uniqueness, then authenticates catalog provenance and policy.
Decoding alone grants no trust or deployment authority. See
[decoder qualification](../../tests/packages/deployment-decoder-check.md).

Use `DeploymentDocument.encode() !string` to write the exact schema for its
declared format. Format 1 emits only `format`, `architecture` and `packages` and
refuses nonempty pins; format 2 also emits `locked`, including an empty array,
with all seven pin fields and the full `u64` sequence range. A general struct
JSON encoder would add `locked` to format 1 and produce a refused document.

The method borrows every input field and returns owned UTF-8 JSON without a
trailing newline, preserving array order. It checks supported format, UTF-8,
the decoder's field/count limits and the fully escaped 8 MiB output limit in
normal and production builds. It does not sort, deduplicate or establish semantic
authority; service identity, version, closure, provenance, policy and confirmation
checks still apply. Do not close a caller-assembled document containing borrowed
fields. See [the wire API](DEPLOYMENT.md) for ownership examples, measured
encode/decode/refusal cycles, sanitizer checks, real normal/production CLI
admission without state mutation, and both target consumer builds. That host
qualification does not boot a target guest or claim a hermetic toolchain.

The metadata digest is SHA-256 of SDK-1 JSON encoding of the complete `Package`
struct, plus a terminating LF. Fields follow the order in [`model.v`](pkgcore/model.v),
including empty/default fields; files sort by path, dependencies by ID,
permissions and MIME associations lexically. Launch arguments retain their order.
`package_metadata_digest` is the supported V implementation. Repository identity,
key and minimum sequence are separate lock fields; index expiry/sequence renewal
does not change the manifest digest. Every selected package must match exact
ID/version/architecture/publisher/digest in the current authenticated catalog,
whose signed sequence must meet the lock floor and persistent replay history.
The regular resolver still checks policy, installed publisher ownership, version
ranges, runtime entrypoints and full closure; unused/missing records fail.
Exact matching indexes pin IDs and scans the authenticated catalog once, using
storage proportional to the number of pins. Candidate results borrow catalog
manifest fields, and matching/digest scratch is retired after use. More than one
exact identity refuses as ambiguous even if one record has the approved digest.
Canonical metadata digest bytes retain their SDK-1 definition above. See
[matching qualification](../../tests/packages/deployment-candidates-check.md).

`deployment-snapshot [INSTALLED_ID...]` emits the same format-2 document from
installed metadata alone. Without IDs it records every explicitly installed
root; explicit IDs select installed roots and their complete transitive
dependency/runtime closure. Missing, invalid or duplicate IDs fail. Roots and
records are sorted; versions, architecture, publisher identity, original sequence
floor and canonical manifest digest come directly from the captured generation.
It cannot substitute newer catalog versions. The reader lock protects the
snapshot, and a fresh empty system returns an empty document without creating
package state. It requires no repository, catalog, cached object or replay-history
access and remains available after publisher revocation or a policy change.

This exports historical metadata, rather than backup payloads or evidence that
the recorded apps are healthy or currently authorized. Deployment review/apply
and offline mirror export still require the exact manifests in an authenticated
catalog, current publisher keys, replay floors and policy admission. If a version
has been withdrawn, restore it in approved repository media before deployment.
Snapshotting does not enroll a key, accept a license or bypass an expired index.
Use `Service.snapshot_deployment(names)` from V. Both this method and
`Service.lock_deployment(names)` return independently owned `DeploymentLock`
fields; `.close()` retires the returned document. See
[installed snapshot qualification](../../tests/packages/deployment-snapshot-check.md).

Construction borrows installed manifests only until the independent lock is
built. Selection and JSON encoding scratch, including buffer growth, retire on
success or refusal. Saved receipts and audit input digests retire hash scratch
while preserving exact bytes. Stored configuration/state readers also retire
partial fields on refusal, bound nested collections during parsing and preserve
legacy defaults. Stored integer fields require canonical unsigned decimal
spelling. Native tracking and sanitizers cover 100 repeated public snapshot,
save, audit and existing-file-refusal cycles in an isolated store, alongside
the construction fixtures. This does not qualify every service operation or
system-root caller. See [construction qualification](../../tests/packages/deployment-observation-check.md)
and [stored metadata qualification](../../tests/packages/stored-decode-check.md).

`deployment-snapshot-save NEW_FILE [INSTALLED_ID...]` saves that same sorted
format-2 snapshot plus one terminating LF. The reader lock covers generation
capture and publication. Catalogs, replay history, cache objects, payload health
and current repository/policy admission are not consulted. Invalid/missing roots
or malformed state refuse before a temporary file is created. A fresh store
produces an empty file/document without initializing package state. The
destination is a literal absolute or relative path in the caller's filesystem;
`--root` selects only the installed package store, not the export location.
Parents must already exist. Paths are nonempty printable UTF-8 up to 4096 bytes.

The snapshot captures an ordinary output parent descriptor before reading
installed state. It refuses a final parent symlink or a replacement directory
and preserves the literal destination in its receipt. Publication uses that
descriptor to create an exclusive random 0600 sibling temporary, handles short
and interrupted writes, sets 0644, flushes the file and atomically renames it with
exclusive creation. Existing ordinary/special files, dangling aliases and
directories fail before writing; destinations created during capture/write also
refuse at publication. Directory flushing and final parent/file identity,
size/link-count/mode admission complete before success. Filesystems lacking
exclusive atomic rename report failure. Normal prepublication errors clean only
the owned temporary and leave the final name absent or the racing name intact.
Postpublication failures retain the saved name and explicitly say it was saved;
inspect that file and storage before retrying. Abrupt termination may leave a
hidden `.package-*.tmp` sibling. After the process has stopped, its owner may
inspect/remove that specific leftover; retry never imports or sweeps it. Keep
destination ancestors controlled; simultaneous same-user in-place content edits
are not frozen by this API.

With `--json`, success returns a format-1 receipt requiring `format`, `generation`,
`architecture`, `destination`, `sha256`, `roots`, `packages`. The digest identifies
the exact saved bytes including LF; it is not a signature. Counts are unsigned,
at most 4096, roots cannot exceed packages, and zero roots/packages agree. A
generation-zero receipt is empty. CLI errors return 1 without a success receipt;
`--progress` is unsupported. V clients use
`Service.save_deployment_snapshot(path, names)` and
`pkgprotocol.decode_deployment_saved(text)`; returned receipts own their strings
and `.close()` retires them. The bounded 32 KiB reader requires complete typed
fields, canonical unsigned numbers and coherent counts; duplicate/unknown keys,
bad UTF-8/paths/digests and trailing data refuse with partial cleanup.

`atomic_write_new(path, text)` exposes the same bounded new-file writer to V
clients. Existing `atomic_write` replacement semantics remain unchanged. Saving
metadata does not enroll publishers, export payloads, accept licenses or bypass
authenticated deployment/mirror admission. It is outside the administrator
mutation transport and can run under an ordinary identity into an owned
destination. See [snapshot-save qualification](../../tests/packages/deployment-save-check.md).

Software's **Deployment → Save installed…** invokes this command without installed
IDs, using ordinary literal argv and a newly entered absolute destination. It
buffers at most 32 KiB and admits a receipt only after exit 0 and complete output,
with `destination` equal to the independently captured argument. Error exits,
partial/oversized documents and destination mismatches cannot expose success.
The worker blocks navigation and ordinary closing until it finishes, because
publication can occur before a receipt is returned. Receipt strings and paged
details are retired on Back, Save another or application retirement. Full
destination, digest, architecture, generation and both counts remain inspectable.
Fresh audit/review actions reuse the captured filename, never the editable form
or receipt as authorization. Diagnostics retain postpublication failures; no
automatic retry or overwrite is attempted. See
[Software save qualification](../../tests/packages/software-deployment-save-check.md).

The compact Save form retains the literal filename field and Save action from
320×240 upward, along with status and idle failure access. While the writer is
active, input, navigation and closing remain guarded until the child exits.
Smaller windows show status and idle Back/failure controls and ask to enlarge
for details; they preserve the draft and accepted receipt. See the
[compact Save checks](../../tests/packages/software-snapshot-compact-check.md).

For a nonempty receipt, Software's **Export offline…** action transfers owned
copies of the captured filename and saved bytes' SHA-256 into an exact locked
export intent, retires the receipt, and clears the destination field. It invokes
no service until the user chooses a new directory and requests review. Source
and scope controls are fixed for this flow; mutable form storage cannot redirect
the captured filename. Software supplies the saved digest to
`mirror-deployment-review`, which checks the source bytes before resolving the
export. Software also checks the source, digest, and destination in the reply
before exposing confirmation. It retains the source pin on refusal and passes
it again alongside the fingerprint at administrator-approved apply.

The existing path/digest disclosure, authenticated package/license review,
administrator confirmation, stale-input admission and atomic mirror publication
still apply. Canceling review retains the export intent; Back, opening a general
export, leaving for maintenance, or application retirement frees its owned source
and digest. Publication does not change installed applications. See
[saved export qualification](../../tests/packages/software-snapshot-export-check.md).

Software treats export review and approved publication as separate worker phases.
Only an active read-only `mirror-review` or `mirror-deployment-review` worker can
be stopped. Stop, Cancel and Escape kill and reap it, close its pipes, clear the
pending review and buffered response, and retain the destination and optional
saved-source/digest intent. Even a complete JSON document is discarded if the
worker has not exited. Retrying creates a fresh review with no old fingerprint
or path-page approval. Approved apply workers ignore these cancellation actions
and keep the existing close guard until they finish.

Compact export screens expose Stop, Cancel, Back, or Back to review according to
the active phase and nested package-details mode, plus current status, progress
and failure-detail access. They expose no confirmation button. Resizing preserves
the review and its page-disclosure state. See
[navigation qualification](../../tests/packages/software-mirror-navigation-check.md).

`[--json] deployment-audit FILE` compares an exact format-2 document with one
reader-locked installed generation. It does not resolve against a catalog, read
objects/replay history, verify installed payloads or apply policy/trust admission.
It works offline and after publisher revocation, and observes a fresh store
without initializing it. Format-1 root requests cannot specify exact desired
metadata and are refused. Every requested root must have a locked record.

The format-1 report has required `format`, `generation`, `architecture`,
`deployment_sha256`, `matches` and `rows` fields. The digest identifies the exact
captured file bytes, including whitespace. Rows are the sorted union of target
and installed IDs, with required `id`, `status`, `expected_version`,
`installed_version` and `differences`. Status is `match`, `missing`, `unexpected`
or `changed`. Absent versions are empty only for missing/unexpected rows, whose
differences are empty. Changed rows name every differing field, sorted:
`architecture`, `metadata_sha256`, `public_key`, `repository`, `requested`,
`sequence`, `version`. `sequence` means the installed sequence is below the lock's
minimum; a higher sequence satisfies that floor. Requested-root changes count
even when the complete package set is otherwise identical. Missing/unexpected
packages remain visible when auditing a subset or an empty deployment.

The CLI emits a complete report with exit 0 for a match or 3 for drift. Errors
return 1 without a report. `--json` preserves the complete structured report on
stdout for both 0 and 3; `--progress` is unsupported. V clients use
`Service.audit_deployment(path)` and `pkgprotocol.decode_deployment_audit(text)`.
Returned reports own their fields and support repeated `.close()`. Decoding
requires complete typed fields, canonical unsigned integers, coherent versions,
status/differences/result, sorted unique IDs/field names, at most 8192 union rows
and at most 8 MiB. Unknown/duplicate keys and trailing input fail with partial
allocation cleanup. The maintained signed CLI probe exercises audit as well as
snapshot export; see [qualification](../../tests/packages/deployment-audit-check.md).

A match is metadata drift detection. It does not authenticate the supplied lock,
attest filesystem health, reauthorize a revoked package, or prove that current
repositories can reproduce it. Use `health` for installed integrity and the
existing authenticated deployment review/apply flow for changes.

Software's Deployment form offers **Check installed** for format-2 documents.
It calls `--json deployment-audit FILE` directly, buffers the complete bounded
reply, waits for process exit and accepts only coherent 0/match or 3/drift pairs.
Other exits, malformed/incomplete/oversized replies and contradictory results
produce failure diagnostics without accepting a partial report. The read-only
worker can be stopped or closed without transaction authorization.

The report retains its own source filename, generation, architecture, exact input
digest and all package rows. Paged details include every changed field, expected
and installed versions, requested-root differences and sequence-floor meaning.
Reload retires the previous report before starting and uses the captured filename;
editing the deployment form cannot redirect it. The compact view retains Back or
Stop. **Review deployment** retires the observation and calls `deployment-review`
on that same filename, reading current bytes and obtaining a fresh authenticated
proposal. Confirm and administrator authorization remain separate actions. See
[Software audit qualification](../../tests/packages/software-deployment-audit-check.md).

Software projects deployment audit rows into a difference-first list of canonical
row indices. Search matches IDs, raw result status, expected/installed versions
and changed field names without case sensitivity; an independent differences-only
filter excludes matching rows. The selected row keeps its report identity when
still visible and moves to the first visible row otherwise. No visible row means
no package selection; global source/digest/generation details remain available.
Filtering keeps the selected row on a visible page, and resizing recomputes that
page without undoing deliberate paging on ordinary redraw.

Audit query text accepts at most 256 UTF-8 bytes without controls. Invalid or
oversized edits leave the query intact; Backspace retires a complete character.
Reload and Stop preserve query/filter choices while retiring the old observation.
Back, fresh reconciliation and application retirement release query, projection,
result-count and detail storage. The filters never change the captured document,
the report's full totals or the arguments to a new deployment review. See
[search qualification](../../tests/packages/software-audit-search-check.md).

`deployment-review FILE` emits the existing format-1 `pkgprotocol.Review`, with
operation `deploy`, complete target/removal rows and disk requirements. Its opaque
fingerprint binds a deployment-specific domain, canonical document, configuration,
installed state and exact authenticated plan. `deployment-apply FINGERPRINT FILE`
rechecks these under the writer lock before stage cleanup, acquisition or
activation. File-specific and generic `review/apply deploy IDs` fingerprints are
not interchangeable. Whitespace and root/record ordering do not change identity;
changed lock floors, format, policy, state or selected metadata require review.
An unchanged successful proposal can reuse its fingerprint. Installed payload
health also binds the fingerprint as described below. Apply progress is
human text by default; `--progress` adds the bounded presentation events described
above. Authorization remains administrator access.

Both file commands also accept format-1 `{format,architecture,packages}` root
documents, which resolve the latest satisfiable closure. `deploy FILE` supports
both formats without a review fingerprint for existing administration scripts.
Inputs require explicit fields and JSON types, matching architecture, bounded
regular files and unique roots/records; null, unknown/duplicate keys and malformed
digests/versions fail. An explicit empty root set in either format removes the
complete installed application/runtime/data closure; format 2 must also have an
empty `locked` array. Generic `review deploy` / `apply FINGERPRINT deploy` with
no IDs has the same empty target, using its own review domain. Empty targets
require validated configuration and coherent installed state, but no catalog,
replay history or cached payloads, so removal remains available offline or after
publisher revocation and policy tightening. Reviews disclose every removed
package's historical provenance, permissions, license and firmware flags.
Confirmation still checks review identity, writer exclusion, disk reserve and
transactional staging/recovery. Personal data and retained generations remain;
rollback retains current publisher/policy and retained-generation integrity
checks. Reviewed rollback needs its own approval. An already empty target
creates no new generation.
See [empty deployment qualification](../../tests/packages/deployment-empty-check.md).
No deployment changes trust/policy or refreshes implicitly. URLs are intentionally
unbound: approved signed mirrors work offline with the same publisher and lock,
subject to normal expiry/replay checks and availability of every locked object.
Rollback/data retention use the standard transaction contract.

Install, upgrade and both deployment formats verify unchanged target payloads
before treating a plan as a no-op. Missing, wrong-length, corrupt or nonregular
files trigger a new generation using verified cache/approved repository objects.
Software's **Repair installed** opens `review repair` for the entire installed
closure, including runtimes and data dependencies. This operation takes no IDs
and preserves exact installed manifests, provenance/sequence, versions,
permissions and requested roots. Each installed manifest must remain in the
authenticated current cached catalog with the same repository and key, and pass
current policy. A withdrawn or changed manifest fails explicitly with guidance
to refresh or review updates; repair never selects a newer version. No implicit
refresh occurs. Offline repair requires unexpired authenticated metadata and
usable objects. `repair` is also available directly to administrator scripts,
or as `apply FINGERPRINT repair` through reviewed administration.

Format-1 review admits the additive `repair` operation with empty `names`, zero
`target_generation`, and only `keep`/`update` rows whose installed and target
versions match. Older clients that do not support the operation reject it.
Software displays these update rows as repairs. The protocol uses the
existing `update` row action for each affected package, including unchanged
versions, and budgets the full transaction. It adds no protocol fields or row actions.
The opaque fingerprint binds sorted affected IDs; healthy fingerprints retain
their previous shape. Apply checks health under the writer lock and again after
the resolve observer, before cleanup/acquisition. A changed repair set requires a
fresh review. Matching damage can reuse its prior review; successful repair makes
that review stale. Healthy identical targets remain a no-op.

Repair grants no repository authority, permissions or license exceptions and
does not refresh catalogs implicitly. The normal signed source, space, cache,
staging and activation checks still apply, including offline operation. Personal
data remains outside the generation. Previous generations remain available for
inspection, but rollback still refuses broken payloads. Payload health checks
retain no scratch allocations under manual memory management; this does not
claim whole-service allocation freedom. See
[repair checks](../../tests/packages/repair-check.md).
See also [explicit repair checks](../../tests/packages/explicit-repair-check.md).

Installation health includes the canonical payload modes: 0755 when the signed
`executable` flag is true, otherwise 0644, with no setuid/setgid/sticky bits.
Verification checks the captured descriptor before/after hashing and its final
named identity/mode. Object caches and publisher sources keep their separate
mode rules. Non-runtime/data packages also require a regular desktop launcher
at mode 0644, with leaf symlinks refused and the exact service-generated Name, Comment,
Exec, MIME and package/runtime fields derived from installed metadata. Canonical
launcher bytes are unchanged, and staging sets their mode independently of umask.

Verify, rollback and ordinary launch enforce payload modes and desktop registration.
Launch completes these checks before executing the application closure. Repair uses
the existing affected-package IDs and `update` rows for these faults, so its
space, stale-confirmation, trust/policy and offline behavior remains the same.
Checks are read-only: repair stages fresh files rather than chmodding installed
files or launcher aliases. A healthy hard-linked regular launcher is readable;
a changed alias is never repaired in place. Per-user MIME defaults and personal
data remain outside this projection. See
[installation health checks](../../tests/packages/installation-health-check.md).

Launcher verification captures the generation, `share` and `applications`
directories without following aliases, requires the generation administrator’s
ownership, one filesystem and final 0755 directory modes, then opens the 0644
launcher relative to the captured parent. File type, owner, size, canonical bytes
and named identity are checked through that descriptor, and all parent identities
and modes are checked again after reading. Runtime/data packages retain their
no-launcher contract. Private stages admit their pre-flush directory modes before
the existing full publication checks. Parent faults appear as `registration`
health findings for affected applications and produce exact-version repair rows;
repair builds fresh directories without touching alias targets. Ordinary launch
refuses these faults before creating personal data or executing a runtime. See
[launcher parent qualification](../../tests/packages/launcher-parent-check.md).

V clients use `Service.lock_deployment`, `Service.review_deployment`,
`Service.apply_deployment`, `DeploymentLock`, `DeploymentPackage` and
`package_metadata_digest`. Returned reviews own presentation fields and use the
usual `Review.close()` contract. Configuration is loaded after taking the lock.

Software's Deployment form uses these file-specific review/apply commands. It
retains the complete decoded review, freezes the literal file path, and closes the
snapshot on cancellation, failed review or handoff to apply. Other SDK clients
should preserve that same intent: the returned `names` describe roots read from
the document and must not replace the reviewed file in a generic `apply deploy`
call. Keep the path available for retry and preserve the nonzero service exit and
diagnostic tail separately from progress events.
The [Software deployment checks](../../tests/packages/deployment-ui-check.md)
cover this workflow and snapshot retirement independently of the service tests.

Software can stop only the pending read-only `deployment-review` worker, with
Stop review, Cancel or Escape. It kills and reaps that child, closes its pipes,
discards all unaccepted output and retires the proposal and fingerprint. Even
complete JSON received before exit is discarded. The literal form filename
survives, so retry obtains a fresh proposal. Approved `deployment-apply` workers
keep their existing close guard and ignore these cancellation actions.

Compact deployment screens retain phase-appropriate Back/Stop/Cancel controls,
Back to review from nested package details, current status, progress and failure
access. They expose no confirmation control. Snapshot saving and installed-audit
subflows retain their own routing and lifecycle rules. The same protection
applies to empty deployments with complete removals. See
[navigation qualification](../../tests/packages/software-deployment-navigation-check.md).

`policy` emits a canonical format-1 `{format,architecture,policy}` document from
persistent configuration. `policy-review FILE` emits
`{format:1,architecture,generation,fingerprint,previous,proposed,rows}` without
modifying configuration or fetching metadata. Input files must contain the format,
matching host architecture and all policy fields: `offline`, `allowed`, `pins`,
`permissions`, `licenses`, `allow_firmware`, `reserve_bytes`. Boolean/number fields
use their JSON types; null/missing fields and type coercion are refused. Unknown
and duplicate object keys fail, including duplicate escaped spellings, at the root,
policy and each pin record. Unique escaped keys have the same canonical identity.
Policy sets contain unique entries; pin IDs appear once and version ranges use the
dependency contract. Allowlists/pins/licenses have at most 4096 entries, licenses
are nonempty printable strings up to 256 bytes, permissions use the five named
grants and disk reserve is at most 1 TiB. Sets/pins are sorted in output.

Review rows cover every installed package with ID/name/version/kind, license,
proprietary/firmware flags, publisher ID/key, requested-root flag and
`diagnostic_before`/`diagnostic_after`. Every row field is required with its JSON
type, including false flags and empty diagnostics. Empty diagnostics mean the complete
dependency closure is allowed by current trust and the corresponding policy.
Runtime restrictions consequently appear on dependent application rows too.
Key admission includes the same canonical non-identity prime-order check used
by launch; relaxing policy cannot repair an invalid publisher key. Diagnostic
reads validate each distinct enrolled key once per graph, with no persistent
validation cache. Configuration/state decoding stays readable for revocation.
Review needs neither a usable catalog nor a live publisher.

`policy-apply FINGERPRINT FILE` loads the complete configuration, installed state
and canonical proposed document under the writer lock, refuses stale reviews and
atomically saves only organization policy. Whitespace/list ordering does not
change proposed-policy identity; changed settings, trust, account selection or
installed state do. Successful unchanged proposals may reuse a fingerprint: it
is a freshness check, not a one-time authorization token. Both `policy` and apply
return a format-1 document. `--offline` never implicitly changes persistent policy.
Existing applications/data/generations/trust are retained; restrictive policy
still allows uninstall. Explicit administrator-owned configuration is required.

V clients use `Service.policy`, `Service.review_policy`, `Service.apply_policy`,
`PolicyDocument` and `PolicyReview`. `decode_policy_review` checks bounded complete
responses and installed provenance. Returned documents/reviews and decoded
reviews own their presentation fields; call `.close()` after use under manual
memory management. Unknown/duplicate keys in review roots, policies, pins and
installed rows are refused; formats other than 1 are
refused. See [organization administration](../../docs/application-distribution.md#offline-and-organization-deployment).

Core policy-file and review decoding use bounded readers that own every returned
string/array and retire partial values on failure. Admission enforces the 8 MiB
envelope, 4096 rows and 4096-byte diagnostics before retaining oversized values.
All seven settings remain required in administration documents/reviews; legacy
configuration defaults are unchanged. Pin `id` is required and omitted range
endpoints retain their empty defaults. `.close()` may be repeated and releases
independent previous/proposed settings. Borrowed `PolicyReview.validate()` uses
the same version diagnostics without allocating an unused version array. Writer
bytes, ordering rules and fingerprint identity are unchanged. See
[policy decoding checks](../../tests/packages/policy-decode-check.md).

`Service.review_policy` and `Service.apply_policy` retire loaded configuration,
installed state, identity buffers and paths on success/refusal. Fresh state borrows
the configuration architecture internally; installed state owns its decoded
fields. Returned documents/reviews remain independent owners. The CLI retires
review/apply results after serialization. Fingerprints still hash the original
typed JSON without a persisted newline or a new combined-input limit. Full
review output retains the existing 8 MiB bound, and an unchanged apply does not
rewrite configuration. A conservative minimum-output preflight refuses responses
already certain to exceed that bound before canonicalizing/cloning their output;
apply uses the same preflight before canonicalizing or fingerprinting its
proposal, including with a well-formed stale confirmation. Such proposals fail
with `organization policy review exceeds metadata limit` without changing
configuration or installed state. The final review encoded-size check remains
authoritative for other overflows. See
[policy lifecycle checks](../../tests/packages/policy-lifecycle-check.md).
The [apply admission checks](../../tests/packages/policy-admission-check.md)
retain the x86_64 metadata-budget diagnosis and both native guest results.

The lightweight `pkgprotocol` presentation module also supplies `PolicyDocument`,
`PolicySettings`, `PolicyPin`, `PolicyReview`, `PolicyImpact`,
`decode_policy_document` and `decode_policy_review` for the existing format-1
CLI responses. This decoder consumes **canonical service output**, requiring
sorted unique sets/pins/rows, complete typed fields, valid ranges/provenance,
unsigned integer bounds and UTF-8. It rejects unknown/duplicate keys (including
escaped spellings), missing/null/coerced fields and trailing input. Reply bounds
remain 8 MiB, 4096 allowed IDs/pins/licenses/installed rows, five permissions and
1 TiB reserve. The schema reader releases partial strings/arrays on failure and
replaced buffers under `-gc none`; presentation instances own their fields and
must be `.close()`d. Input policy files still use the service’s authoring contract,
which accepts arbitrary list order and canonicalizes it for review.

Use `pkgprotocol.PolicyDocument.encode() !string` to author that complete
format-1 policy file, including every setting and both pin range endpoints.
It borrows caller fields, preserves list order and returns owned JSON without
a trailing newline. Format, UTF-8, field/count and escaped 8 MiB limits remain
enabled in production. Semantic validation, sorting and approval stay in the
service. Do not close a caller-assembled document containing borrowed fields;
decoded documents own their fields and must be closed. The
[policy writer check](../../tests/packages/policy-writer-check.md) covers exact
schema/ownership, repeated zero-retention cycles, sanitizers, actual normal and
production CLI review acceptance/refusal with unchanged state, and both target
consumer builds. It does not qualify target execution or policy apply.

Software’s **Deployment → Organization policy** workflow freezes the literal
path and complete review, discloses all previous/proposed settings and installed
effects, and sends `policy-apply FINGERPRINT FILE` without a shell or progress
option. Ordinary callers use the existing peer-bound administrator/password
transport. Read/review are public operations; mutation retains the exact reviewed
arguments during approval. The UI checks the administrator request’s encoded
4096-byte bound before requesting credentials; an oversized escaped path requires
a shorter path and fresh review. A handed-off or failed review cannot be
confirmed again without fresh review. Apply errors invalidate cached policy; success
reloads persistent settings. The approval prompt remains responsible for masked,
bounded credential input and wiping. This UI never synthesizes a deployment,
accepts a license implicitly or changes firmware permission outside the reviewed
policy file. See [qualification](../../tests/packages/policy-ui-check.md).

Software can stop pending public `policy` and `policy-review` workers with Stop,
Cancel or Escape. It kills and reaps the child, closes its pipes, discards partial
or complete-but-unaccepted output and retires the proposal/fingerprint. A stopped
review returns to known current settings. A stopped reload leaves policy
unavailable for review until a fresh read succeeds: its cached document may
predate a completed save. The literal entered filename and any saved result
survive for retry. Completed reviews accept Escape or Cancel; idle Escape blurs
the editor first, then returns to Deployment.

Compact policy screens retain Back/Stop/Cancel, status, progress and failure
access, preserve review section/page state across resize and expose no
confirmation. Approved `policy-apply` ignores these cancellation controls and
retains its close guard; administrator approval remains separately cancellable
before submission. The subsequent read-only reload can be stopped without
discarding the saved result. Existing progress frames are displayed when
emitted; command arguments and administrator transport are unchanged. See
[navigation checks](../../tests/packages/software-policy-navigation-check.md).

When a compact policy read is stopped, fails or returns invalid output, an idle
window from 180×130 offers **Reload policy** and preserves the literal filename.
Smaller windows preserve the draft until enlarged. Reload, diagnostics and
progress require enough room to avoid overlapping status or controls. See
[compact recovery checks](../../tests/packages/software-policy-recovery-check.md).

`mirror-review NEW_DIRECTORY ID...` emits a format-1
[`pkgprotocol.MirrorReview`](pkgprotocol/mirror.v) envelope. Every envelope field
is required: `format`, the literal `input_destination`, canonical absolute
`destination`, nested `review`, `cache_needed`, `cache_available`, and
`shared_disk`. Its nested format-1 `Review` has `operation:"mirror"`,
`generation:0`, `target_generation:0`, the requested names, resolved roots,
complete sorted closure and `action:"export"` on every row. Rows include the
same descriptions, publisher keys, permissions, license and explicit runtime
information as maintenance reviews. `disk_needed`/`disk_available` refer to the
destination filesystem; when `shared_disk:true`, the requirement includes
missing source-cache objects. Otherwise `cache_needed`/`cache_available` describe
the separate source disk. The nested `disk_reserve` applies to each affected
filesystem. These counters are conservative budgets and may change before apply.

Call `mirror-apply FINGERPRINT NEW_DIRECTORY ID...` with the original literal
destination and names. Its fingerprint has a separate domain from maintenance
reviews and binds configuration, exact signed indexes, resolved closure,
destination argument/canonical path and existing ancestor inode/device. Review
does not create destination parents or transfer payloads. Apply checks freshness
under the writer lock before destination creation/acquisition, then rechecks
space, verifies every exported object and publishes the new directory atomically.
Cache recovery and free-space changes do not stale a review; altered media,
catalog metadata, policy or trust does. Progress emits `resolve`, transfer/copy
and verification phases, then `complete` after durable publication; it does not
emit installed-generation activation. The installed state is preserved.

Complete-stage admission runs before directory flushing and again immediately
before publication, after the final staging checkpoint. It requires the exact
reviewed repository/metadata/object namespace, original signed metadata and
captured deployment-lock bytes, ordinary single-link files, authenticated object
lengths/hashes and final modes 0755/0644. Directory enumeration is bounded by the
expected entries and refuses aliases. These read-only scans rehash unique
exported objects; they never import abandoned staging data. A failure emits no
completion, cleans the unpublished stage and retains verified cache for retry.
Controlled ancestors and stable administrative inputs remain required. See
[mirror admission qualification](../../tests/packages/mirror-admission-check.md).

For a locked organization deployment use
`mirror-deployment-review NEW_DIRECTORY LOCK.json [EXPECTED_SHA256]`, followed by
`mirror-deployment-apply FINGERPRINT NEW_DIRECTORY LOCK.json [EXPECTED_SHA256]`.
Supply a trusted digest on both commands to check the exact captured bytes
before decoding or resolving the deployment. The lock must use nonempty
format 2 to pin a reproducible closure.
The format-1 `DeploymentMirrorReview` envelope requires `format`, literal
`deployment` filename, `deployment_sha256` and a nested `mirror` with all fields
of `MirrorReview`. The nested rows describe the exact authenticated versions,
permissions, licenses and runtimes in the lock. Its fingerprint has the separate
`vinix-deployment-mirror-review-1` domain and additionally binds the original
filename and exact document digest. Whitespace edits also require a fresh review.
The input is captured once; its parsed pins, digest and exported bytes describe
one snapshot. Cache recovery does not stale that snapshot.

The atomically published media includes `_deployment.json` (mode 0644) alongside
the original signed repository directories. `pkgprotocol.deployment_mirror_filename`
names this case-sensitive file. Its leading underscore avoids collisions with
repository identifiers. The destination disk budget includes the document and
its metadata overhead. Consumers still authenticate/enroll the original publisher
keys, refresh local indexes and review/apply the copied lock; the document grants
no new trust or license acceptance. Expiry and replay floors remain enforced.
This export preserves installed state and supports `--progress` on apply.

V clients use `Service.review_deployment_mirror`, `Service.apply_deployment_mirror`,
their `_with_digest` variants, and `pkgprotocol.decode_deployment_mirror_review`.
Returned and decoded envelopes own their presentation fields. `.close()` also
retires the nested mirror and package rows.
Catalog mirrors and Software's existing export action continue to resolve current
catalog versions; choose the deployment-specific commands for exact lock media.

V clients use `Service.review_mirror`, `Service.apply_mirror` and
`pkgprotocol.decode_mirror_review`. Service-produced and decoded envelopes own
their presentation fields; `MirrorReview.close()` also retires the nested review.
Use the direct `Service.mirror`/`mirror` command for authorized automation that
does not need a presentation review. Mirror media retains the original signed
catalogs and expiry, and supplies payloads only for the exported closure.

`review install|remove|upgrade|repair|deploy|rollback [ID...]` emits a format-1 review
without downloading payloads or changing installed state. It includes the active
generation, rollback source generation (`target_generation`), operation/IDs, target requested roots,
and every package in the target closure plus removed packages. Rows contain
`action` (`install`, `update`, `keep`, `remove`), previous/target versions, runtime,
publisher/key, license/proprietary/firmware flags and declared permissions.
`disk_needed`, `disk_available` and `disk_reserve` are byte counts; estimates
include the complete next generation, missing cached objects and metadata.
Removal uses installed provenance and remains available after publisher expiry
or revocation; rollback verifies retained payloads and current trust/policy.

Blocked dependency removals name one retained requested package that needs the
target, including transitive dependencies and cycles. Batch names are excluded
from the retained roots. Implicit dependencies still cannot be removed directly;
review removal of the requested applications first. Guidance reads installed
state without authenticating a catalog or fetching metadata. See
[removal guidance checks](../../tests/packages/removal-guidance-check.md).

Rollback restores the source's exact manifests, provenance and requested roots
in a fresh generation, with `previous` pointing to the set it replaced. It copies
verified retained files without downloads or cache access, rebuilds registration,
and uses the same disk reserve, staging, flush, publication and activation checks
as installation. It requires space for the complete restored generation, even
when both package sets are identical or empty. The source remains immutable.
Cleanup before or after rollback preserves a usable previous generation; another
rollback undoes the restoration. Personal data is not restored or removed.

SDK 1 response fields and command arguments are unchanged. `target_generation`
identifies the retained source, not the newly activated generation. Read the
returned `State`/`status` for the fresh generation identity; scripts must not
assume rollback decreases that counter or walks older ancestors. Reviews issued
by the earlier pointer-only implementation must be obtained again. See
[transactional rollback qualification](../../tests/packages/rollback-check.md).

After review, call `apply FINGERPRINT OPERATION [ID...]` with the returned
`fingerprint`, operation and IDs. The service resolves again under its writer
lock and compares the complete manifests/payload hashes, provenance, requested
roots, active state, configuration/policy and rollback target. Changed inputs
fail with a stale-review diagnostic before cleanup, downloads or activation;
obtain a fresh review. Free-space/cache changes are checked again at apply time.
The fingerprint is an opaque freshness check, not an authorization credential;
administrator access is still required. Ordinary install/remove/upgrade/deploy
and rollback commands remain available for existing scripts.

Software can stop a pending read-only `review install|remove|upgrade|repair|rollback`
with Stop review, Cancel or Escape. It kills and reaps that child, closes its
pipes and discards the unaccepted proposal/fingerprint and output, including a
complete document received before exit. Catalog query, filter, selection and
scroll survive for fresh retry. Completed reviews can be canceled with Escape
or Cancel; Escape from nested details returns to the unchanged review first.
Search input stays inactive throughout a review or approved operation.

Compact package screens retain Stop/Cancel, details Back, catalog reload,
status, progress and failure access. They expose no confirmation control;
enlarging preserves the reviewed package selection and proposal. Approved
`apply` and repository `update` workers ignore these cancellation actions and
retain their close guard. Other Software subflows keep their own lifecycle
controls. See [navigation checks](../../tests/packages/software-package-navigation-check.md).

The lightweight [`pkgprotocol` V module](pkgprotocol/review.v) provides `Review`,
`ReviewPackage`, bounded `decode_review`, validation and explicit `Review.close()`
for consumers with manual memory management. Service-created and decoded reviews
own their presentation fields. Renderers should retain the snapshot while it
is on screen, pass literal arguments to `apply`, then close it on cancellation,
replacement or handoff. The service emits review format 2; the reader also
accepts legacy format 1. Both require every original root and row field,
including empty strings/arrays, zero counters and false proprietary, firmware and
requested flags. Missing/null/coerced fields, unknown or duplicate keys (including
escaped spellings), invalid UTF-8/Unicode, noncanonical or overflowing integers
and trailing input are refused before a review is presented for confirmation.
Future schema extensions require a new supported format.

Both formats require row actions to agree with installed versions: `install`
and `export` have no installed version, `update` has one, and `keep`/`remove`
have the same installed and displayed version. Updates may retain a version
(repair or changed provenance) or lower it (rollback). A remove operation contains
only keep/remove rows; repair still preserves every version. Contradictory rows
refuse before confirmation, including inside either offline-export envelope.
Missing permission history never makes an existing-package action a new install.
See [action validation checks](../../tests/packages/review-actions-check.md).

Review construction borrows its internal inputs and returns independent owned
presentation fields, including the fingerprint. Generation/disk observations
finish before row allocation; rejected final validation closes the partial
result. Ordinary/deployment identity encoding and comparison fingerprints have
explicit retirement without changing their bytes or stale-review semantics.
See [construction ownership checks](../../tests/packages/review-construction-check.md).
Complete `Service.review()`/`review_deployment()` requests also retire loaded
configuration, decoded active/rollback states, deployment documents, authenticated
catalogs and solver buffers on success/refusal. `review_operation()` borrows its
configuration and retires its own preparation. Replies remain independently
closeable; internal resolver/activation plans retain their borrowed lifetime.
See [complete request checks](../../tests/packages/review-request-check.md).

Public `Service.plan()` and `preview_plan()` observations own their complete
roots and manifests independently of request preparation, configuration and
caller IDs. Retire these replies with `Plan.close()`; repeated close is harmless.
The explicit-configuration API borrows its configuration and directory. The CLI
closes public plan replies after presentation, with unchanged JSON fields and
values. Low-level `resolve()` and transaction plans still borrow manifests and
must not be closed through this method. See
[plan observation checks](../../tests/packages/plan-observation-check.md).

`Service.refresh()` and `pkgcore.refresh(config, directory)` return independent
`Catalog` replies. Every manifest field and publisher identity belongs to that
reply; call `catalog.close()` when finished. Repeated close of the same owner
is harmless. Explicit refresh borrows its configuration and directory. Service
refresh retires its loaded configuration after the reply becomes independent,
preserving lock-before-configuration ordering. The CLI closes its update reply.
Low-level `load_catalog()`/`snapshots_catalog()` and caller-built catalogs retain
their existing borrowed identities; do not close them through this method.
Refresh cleanup captures its workspace and refuses aliases, shared writable
roots and filesystem crossings before retiring abandoned work. Publication
still records authenticated replay floors before replacing the catalog. See
[refresh request checks](../../tests/packages/refresh-request-check.md).

Review format 2 adds the optional paired row fields
`installed_permissions_known`/`installed_permissions`. They describe the active
generation's declarations before the reviewed transaction, independently of
the target `permissions`; a known empty set is explicit. Both fields must be
present together or omitted together. Omission means unavailable. A false flag
requires an empty array. Nonempty/known facts require an installed version and
format 2 and are forbidden for mirror exports. Keep/removal/repair facts must
match the package's unchanged declarations; an install action cannot claim an
existing known set. Permissions remain bounded unique SDK grants. The current
SDK's inert false/empty pair is also accepted when serializing legacy format-1
values, and carries no prior facts. Other unknown fields remain refused.

Software counts additions/removals across the complete plan and discloses
previous/added/removed/unchanged declarations in each package's Permissions
reader. Unknown prior facts are counted separately, including legacy reviews.
Removals compare against an empty target; exports do not change installed
access. These are declarations, not additional authority over policy/isolation.
Both sets are independently owned and released by `Review.close()`. The review
fingerprint already binds current and target manifests, so admission does not
change. Deploy updated consumers with the package service: older strict
readers refuse format 2 before approval. See
[permission review qualification](../../tests/packages/review-permissions-check.md).

The same bounded reader covers `decode_repositories`, `decode_repository_review`,
`decode_mirror_review` and `decode_deployment_mirror_review`, including repository
identities/history and every nested review. Replies are at most 8 MiB; package
reviews contain at most 8192 rows, 4096 intent/requested IDs and five permissions
per row; repository and history lists contain at most 4096 entries. Strings are
bounded while decoding according to their public field contracts. Timestamps
fit nonnegative signed 64-bit seconds; package counts are at most 4096. Partial
records and replaced array buffers are released on failure under manual memory
management. Valid decoded instances retain their existing explicit `.close()`
ownership contract. Software releases refusal errors and never enables
confirmation or requests administrator credentials for malformed metadata. See
[review metadata qualification](../../tests/packages/review-metadata-check.md).

Software's **Package details…** inspector renders complete selected catalog or
review fields in six paged sections. Pages own their copied text, titles and
page labels; Back, Escape, service start, view replacement, review retirement
and close release them. UTF-8 is validated and field bounds checked before
pagination. Control bytes are escaped as `\xHH`; each page has at most fourteen
lines, with chunks of at most 48 bytes ending at UTF-8 boundaries. Page caches
can grow without retaining replaced buffers under `-gc none -manualfree`.

Catalog/update pages distinguish displayed permissions from installed launch
permissions/kind/window protocol. The Publisher section separately shows the
installed repository/key when available, including after key rotation; it never
substitutes candidate provenance for missing installed provenance. A service
without installed fields reports them as unavailable. Review pages retain the decoded snapshot and
literal deployment/export inputs without enabling actions through the inspector;
returning preserves the fingerprint, selected package and review scroll. This
inspector changes no package state or repository trust. See the
[package-details qualification](../../tests/packages/details-ui-check.md).

[The V example](../../examples/package-hello/main.v) and target manifests show a
native payload. `v run examples/package-hello/build.v /build/new-example-repository`
cross-compiles and packs both ELF targets using the matching musl compilers.
Sign/enroll the repository, then install/verify/run/remove
on an ordinary Vinix session. Run [the V fixtures](../../tests/packages/distribution-check.v)
before publishing, and advertise only host/runtime/app tuples with retained guest
qualification receipts.

For the native launch contract, run the
[production-sandbox qualification](../../tests/packages/runtime-check.md) against
both target kernels. It checks real permissions, explicit immutable runtime
dependencies, tamper refusal and generation leases through update/uninstall/GC;
retained passing runs record hashes of the kernel, sandbox, payload, service,
session runner and serial output. These fixtures qualify package mechanics,
not the API coverage of a Linux, Windows, Apple or graphical runtime.

The [dynamic Linux check](../../tests/packages/linux-runtime-check.md) exercises
`pack-root`, this runner, a target musl loader and a shared V library under the
production sandbox on both architectures. Its receipts qualify this narrow
loader/package tuple; qualify actual upstream applications separately.

The current dynamic Linux fixture uses a position-independent executable. The
explicit loader is itself mapped as an executable, so a fixed-address program
can collide with its randomized image on the qualified kernel. Qualify that
address layout separately; the current PIE fixture is not evidence that every
fixed-address binary works. The dynamic-check documentation retains the observed
collision and the passing PIE reruns.

[Persistent package recovery](../../tests/packages/persistence-check.md) tests
abrupt QEMU termination and recovery on the same ext2 disk at the staged,
published and activated checkpoints on both architectures. It checks cached
partial-object recovery, offline upgrade, rollback, launcher removal and retained
personal-file metadata. Its receipts cover those checkpoints; publishers must
still qualify app data migrations, underlying filesystem/device crash behavior
and their runtime's API coverage.
