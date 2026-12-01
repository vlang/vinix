# Authenticated hosted X11 checks

Hosted X11 applications use a fresh private surface and a securely generated
MIT-MAGIC-COOKIE-1 authority. Ordinary accounts use
`/run/user/<uid>/vinix-hosted-x11/<exclusive-leaf>/Xauthority`; the surface is
0700 and the authority is 0600. The root legacy wrapper uses
`/run/vinix-hosted-x11/<exclusive-leaf>`. Xvfb receives `-auth`; the server,
bridge and child receive the same validated `DISPLAY` and `XAUTHORITY`.

The shared V `x11auth` module opens and checks directory chains without following
symlinks, refuses existing surface leaves, checks authority ownership and bounded
binary contents, and validates the selected socket beneath the trusted sticky
`/tmp/.X11-unix` directory. Init prepares that system directory. Package launch
allows only the exact selected socket and authority, after validating them for
the effective user; ambient authority paths are not forwarded.

Software routes display-capable foreign signed packages through the bridge with
literal arguments: `/usr/bin/vinix-package run ID [DOCUMENT]`. The signed launcher
still validates the installed generation and document, holds its launch lease,
and applies its sandbox. The account transport forwards only the validated
display/authority pair to the isolated child. Closing a signed hosted window
stops and reaps Xvfb first and waits briefly for the launcher without signaling
it. A child which continues running retains its lease until it exits naturally.
Generic signed hosting requires an ordinary compositor account; legacy root
wrappers remain available.

`auth-check.v` checks fresh/private surfaces, cookie independence, malformed
authority files, replaced or insecure parents, symlinks, hardlinks, ownership,
exact displays and permissive-umask socket-directory creation. The package
module tests cover exact unveil/environment grants, forged or missing pairs,
short embedded-NUL display strings, literal argument preservation and refusal
without mutation. `desktop-check.v` stages the real desktop and runs an
AddressSanitizer/UndefinedBehaviorSanitizer fixture for literal child arguments,
request ownership, Software routing, hosted exit and health diagnostics, and
translation and font coverage.

`status-check.v` exercises the production bridge's compiled status and health
functions with real child exits, a closed reader, a nonblocking socket, and an
instrumented `XSync`. On macOS, point `X11_HEADERS` at a directory that contains
the X11 headers and use a fresh external `WORK` directory.

```sh
mkdir "$WORK/include"
ln -s "$X11_HEADERS/X11" "$WORK/include/X11"
build-support/xorg-server/compile-v-host winehost "$WORK/bridge.c" --arch arm64 --no-main
clang -dynamiclib -Wl,-undefined,dynamic_lookup -I "$WORK/include" \
  -I build-support/xorg-server "$WORK/bridge.c" -o "$WORK/bridge.dylib"
v -cc clang -cflags -Wl,-export_dynamic run tests/wine-host/status-check.v "$WORK/bridge.dylib"
```

## Native guest diagnostics

The diagnostics controller stages the current desktop sources with a test
entry point, rebuilds the production bridge and diagnostics CLI, and boots
them with the staged Xvfb, `xclock`, and their runtime libraries. The guest
uses the desktop's real launcher and diagnostic polling as UID 1000, with
an authenticated Xvfb display and an actual painted `xclock` window.

```sh
v -cc clang -path '@vlib|@vmodules|tests/hardware-platform' \
  -o /tmp/vinix-x11-diagnostics-guest tests/wine-host/diagnostics-guest.v
/tmp/vinix-x11-diagnostics-guest aarch64 NEW_WORK KERNEL UI2_SOURCE \
  X11_STAGING X11_SYSROOT USERLAND_STAGING
```

Use `x86_64` and matching native inputs for the other architecture. The
userland staging includes BusyBox and the target Alpine GCC runtime. Set
`LLVM_BIN` to the host LLVM tool directory and put `ld.lld` on `PATH`.
[Hardware test setup](../hardware-platform/README.md)

The fixture waits for a successful XSync round trip. It stops its Xvfb
child to exercise the five-second reply deadline, checks that repeated
polling emits one timeout, then resumes the server and requires the late
reply to clear the deadline. It signals the observed `xclock` child with
SIGSEGV, checks the journal against its real PID and signal, and verifies
that the desktop reaps the bridge and the bridge removes its private display.
The actual CLI export must contain only the two event counts. The controller
requires a guest-initiated QEMU poweroff. This is a headless boot of the current
desktop diagnostic code, with installed-session menus and signed application
routing exercised by the separate Software X11 fixture.

### Hosted application responsiveness

The bridge also monitors the current visible top-level window when the
window advertises `_NET_WM_PING` in `WM_PROTOCOLS`. It sends a server-timestamped
ping and checks the timestamp and window in the response routed to the X11
root. Regular X server round trips and revalidation of the window guard the
five-second deadline. A missed reply adds one `application_response_timeout`
for the hosted component, with PID zero. A reply resumes monitoring. Window
closure, replacement, and interrupted server progress cancel an unreported
probe. The journal notification is negotiated separately from the XSync
heartbeat. [EWMH window manager protocols](https://specifications.freedesktop.org/wm/latest/ar01s06.html)

The native fixture also starts a small Xlib client that replies to normal
pings, sends a mismatched timestamp while suppressing a valid reply, and
replaces its probed window with a window that omits support. It pauses Xvfb
mid-probe to verify cancellation, checks one client timeout when only the
client withholds a reply, and then verifies recovery through a late reply.

### Retained guest results

The expanded application ping fixture at revision `aa15c93d4` passed on
AArch64 HVF in 80.5 seconds and x86-64 TCG in 122.3 seconds. Both guests
powered off through QMP guest shutdown. The generated bridge status checks
and the desktop AddressSanitizer and UndefinedBehaviorSanitizer suite
also passed.

The complete guest build and boot workspaces and host check logs are in
`~/.local/state/vinix/section18-x11-client-ping/x11-client-ping.tar.zst`.
The archive has SHA-256
`a8a9ed33df666aa5d2e2245e520f95dc07da0e688765ab2306c5f364d59b4f96`.
The checker compared the decompressed tar stream against the original
workspaces for every byte, path, type, mode and link target. Use
`zstd --long=28 -dc` to decode it.

Revision `18bad6a7d` passed on AArch64 HVF in 26.5 seconds and x86-64 TCG
in 55.8 seconds. The final boots used separate scratch directories with the
same fixture binaries and staged root files. Both QMP transcripts recorded
guest-initiated shutdown. The fixture source hash matched both staged
desktop entry points.

The complete build and boot workspaces are retained as
`~/.local/state/vinix/section18-x11-diagnostics-native/x11-diagnostics-workspaces.tar.zst`.
The destination archive was checked against the original workspaces for
file bytes, paths, types, modes and link targets. Its SHA-256 is
`f37e0c704ffc3ab1b4bc1ed5cea909deb698f5d9ff8751be3b52eeb0b6db7084`.
The adjacent inventory receipt has SHA-256
`fa79856a32162fad5b00ded5273ea051fd0bf80b2f1ec8c393819d5b550e48a9`.

## Signed package and account qualification

Build V tools with the C backend, `-gc none -manualfree`, and an explicit module
path containing the repository, `tools/accounts` and `tests/hardware-platform`.
The native controller, retainer and corruption controls require `-prod` so their
source admission uses embedded bytes. Disable compiler fallback and compiler
error reports during qualification. The native commands are:

```text
native-check --arch=ARCH --out=NEW_RUN --kernel=KERNEL --rootfs=STAGED_ROOT \
  --sysroot=X11_SYSROOT --userland=USERLAND_STAGING --x11=X11_STAGING \
  --shell=BUSYBOX --host-tool=COMPAT_TOOL
retain RUN ARCH KERNEL CONTROLLER COMPAT_TOOL NEW_RETAINED_DIRECTORY
evidence-check RETAINER RUN ARCH KERNEL CONTROLLER COMPAT_TOOL NEW_PROOF_DIRECTORY
```

The compatibility tool is built from `build-support/native-compat-tools/main.v`.
Its `x11-build` command compiles the V bridge against the staged target X11 and
userland libraries. The native controller builds fresh account, session,
authorization, package and fixture executables from frozen account/package
sources; stages Xvfb, its libraries, XKB data/compiler and a shell; and publishes
a locally signed fixture package. The signing seed remains outside the guest.

The real QEMU guest checks an ordinary account with supplementary groups, the
isolated signed child with no supplementary groups, a literal document containing
spaces and shell metacharacters, correct-cookie access, wrong/missing-cookie
refusal, a second-account refusal, live colored-window framebuffer damage,
server reaping on bridge closure, and lease retention until natural child exit.
The final seven exact markers are emitted only after the client and authorization
service have been reaped. The host stops QEMU after these markers; this scenario
does not claim guest shutdown. The native fixture exercises the bridge, account
transport and actual signed package CLI. Software compositor routing is covered
by the host sanitizer fixture and both target desktop builds, without a native
compositor click in this fixture.

Receipts retain input/output hashes, exact compiler and image commands, generated
C, ELF bindings, boot media and serial output. The validator requires a passing
uninterrupted outcome, each exact native marker once and no forbidden marker.
The corruption runner accepts the real baseline and refuses twelve private,
resealed corruptions before creating any retained output. It does not mutate the
real run. The V executable and relevant runtime helper headers are pinned; the
entire imported vlib/thirdparty tree is not inventoried, and source additions
during compilation are not inventoried a second time. Generated C and ELFs are
bound before boot. This is a runtime qualification, not a reproducible build or
complete toolchain qualification.

The x86 fixture uses the existing `plainiso` V helper with raw USTAR initramfs and
the admitted older kernel, Limine and xorriso. It does not qualify the release
gzip image path. Audio, arbitrary foreign applications and a full supported
application catalog remain separate gates.

Retained results live in `tests/packages/results/2026-10-22/hosted-x11-*`.
Focused host checks and both architecture bridge/desktop builds passed. An
earlier broader desktop launcher runner stopped in the existing mirror-details
expectation (`package_launcher_test.v:558`); that invocation is retained as a
failure and is not counted as a full-suite pass.
