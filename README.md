# Vinix

**Website:** [vinix-os.org](https://vinix-os.org/)

Vinix is an effort to write a modern, fast, and useful operating system in [the V programming language](https://vlang.io).

[![Sponsor][SponsorBadge]][SponsorUrl]

Join the [Discord chat](https://discord.gg/S5Nm6ZDU38).

## What is Vinix all about?

- Keeping the code as simple and easy to understand as possible, while not sacrificing
performance and prioritising code correctness.
- Making a *usable* OS which can *run on real hardware*, not just on emulators or
virtual machines.
- Targeting modern 64-bit amd/arm architectures, CPU features, and multi-core computing.
- Maintaining good source-level compatibility with Linux to allow to easily port programs over. On arm64 Vinix runs Alpine binaries.
- Running on Apple Silicon Macbooks. Only M1 for now.
- Exploring V capabilities in bare metal programming and improving the compiler in response to the uncommon needs of bare metal programming.
- Having fun.

**Note: Vinix is still pre-alpha software not meant for daily or production usage!**

<img width="600" alt="image" src="https://github.com/user-attachments/assets/d2277e43-e088-4b8c-a9aa-c688c07bd439" />
<img width="600" alt="image" src="https://github.com/user-attachments/assets/60d421d7-664b-4249-b084-d4417bed8522" />

![Screenshot 0](/docs/screenshots/screenshot0.png?raw=true "Screenshot 0")
![Screenshot 1](/docs/screenshots/screenshot1.png?raw=true "Screenshot 1")

## Download an image

The latest release has a bootable desktop image for each architecture:

- [vinix-amd64.iso](https://github.com/vlang/vinix/releases/latest/download/vinix-amd64.iso):
  x86-64 PCs and VMs, BIOS or UEFI
- [vinix-arm64.iso](https://github.com/vlang/vinix/releases/latest/download/vinix-arm64.iso):
  arm64 VMs, UEFI (QEMU, VirtualBox on Apple Silicon Macs)

Older and nightly images are at https://github.com/vlang/vinix/releases.

The Google Pixel 6a has an experimental RAM boot image with a software
framebuffer console. [Build and test the Pixel 6a image](apple-boot/README.md#google-pixel-6a-bluejay).

For a quick amd64 desktop session, QEMU's default PC, keyboard and PS/2 mouse
work with:

```sh
qemu-system-x86_64 -m 2048 -cdrom vinix-amd64.iso
```

Click inside the QEMU window to capture the mouse. No USB tablet or custom
machine options are required. Without a disk, changes are lost on restart.

### Run FuseCode

Open **FuseCode** from the desktop or Start menu. The app uses your installed
Claude Code and Codex CLIs inside Vinix. Use the app's Settings to set either
executable path if the CLI is installed outside your search path.

The arm64 and amd64 desktop image builders include FuseCode when they find
the Git checkout beside Vinix or at `~/code/fusecode`. Set
`VINIX_FUSECODE_SOURCE` to build from a different checkout. The builders
package the committed source and record its revision in the image.
M1 desktop deployments check the native launcher and payload in the boot
image and print the included FuseCode revision.

### Install Vinix on a disk

1. Boot the ISO or USB installer with one writable disk of at least
   4 GiB. Use 16 GiB or more for apps and at least 4 GiB of RAM in a VM.
2. For a blank disk, select **Install Vinix on an empty disk**. To replace an
   older OS, back up the target and disconnect other drives. Select **Erase a
   disk and install Vinix**, then **Confirm erase of the only target disk**.
   This replaces all partitions and files on the target.
3. Wait for the desktop to start, then shut down and remove the USB stick or
   eject the ISO. Start from the installed disk to keep users, settings, files
   and installed apps across boots.

The installer uses the whole target disk and requires 512-byte logical sectors.
It supports IDE, SATA or NVMe disks on amd64 (BIOS or UEFI) and VirtIO block
disks on arm64 (UEFI). **Try Vinix** is the default
and runs a temporary session in memory. For a disk created by an older ISO,
choose **Boot or update a legacy Vinix disk** and keep the ISO attached.

```sh
qemu-img create -f qcow2 vinix-amd64.qcow2 16G
qemu-system-x86_64 -machine q35 -accel kvm -cpu host -m 4096 -smp 2 -cdrom vinix-amd64.iso \
    -drive file=vinix-amd64.qcow2,format=qcow2 -nic user,model=e1000

qemu-img create -f qcow2 vinix-arm64.qcow2 16G
qemu-system-aarch64 -machine virt -accel hvf -cpu host -m 4096 -smp 4 \
    -bios "$(brew --prefix qemu)/share/qemu/edk2-aarch64-code.fd" \
    -device virtio-scsi-pci -device scsi-cd,drive=cd \
    -drive if=none,id=cd,media=cdrom,file=vinix-arm64.iso \
    -drive if=none,id=hd,file=vinix-arm64.qcow2,format=qcow2 \
    -device virtio-blk-device,drive=hd \
    -device ramfb -device qemu-xhci -device usb-kbd -device usb-tablet \
    -netdev user,id=net0 -device virtio-net-device,netdev=net0
```

To boot the installed QEMU systems, rerun the commands with the ISO and its
virtual CD drive removed.

In VirtualBox, create a VM of type *Other/Unknown (64-bit)* or *Other/Unknown
(ARM 64-bit)* with 4096 MB of memory, attach the ISO, and set the network
adapter type to *Intel PRO/1000 MT Desktop (82540EM)*. For amd64, add a new
16 GB hard disk on a SATA controller; Vinix has no driver for the disk
controllers VirtualBox gives an arm64 VM, so that one runs from memory.
`./scripts/run-iso-virtualbox.sh vinix-amd64.iso` creates such a VM, disk included.
VirtualBox only runs guests of its host's architecture.

Both images carry the same software: the desktop, GCC, git, curl and `pkg`.
Firefox, Chromium and the other larger apps are not on the image; the first
launch offers them and `pkg install` downloads them, which is why the commands
above give the VM a network card. X11 comes with the first graphical Linux
application, and Python with `pkg install python3`. Vinix drives VirtIO and
Intel e1000 network cards.

### Virtualization and KVM

Vinix can run as a QEMU guest accelerated by KVM on Linux. Vinix also has an
experimental Intel VT-x hypervisor exposed through `/dev/hypervisor`, with
one vCPU and up to 2 MiB of memory per VM. Its API is specific to Vinix;
Linux's `/dev/kvm` API is not implemented. See
[Virtualization and KVM support](docs/virtualization.md) for host requirements,
launch commands, and the current limits.

### PowerPC G4 bring-up

The experimental [PowerPC G4 port](docs/powerpc.md) boots a native PPC32 kernel
and a protected V userspace shell under QEMU `mac99`. Build and enter the
serial shell with `v run tools/powerpc run`; exit QEMU with Ctrl-A then X.
`v run tools/powerpc test-shell` checks commands and the syscall boundary.
The shared Vinix kernel, desktop and physical iMac G4 boot remain unported
or unverified; this is an initial development system.

## Roadmap

See [the roadmap to 1.0](roadmap.md) for the full feature-parity plan for macOS,
Linux and Windows, implementation milestones, and release acceptance criteria.

- [x] Alpine Linux/musl userland
- [x] bash
- [x] zsh + Oh My Zsh
- [x] gcc/g++
- [x] V
- [x] nano
- [x] storage drivers
- [x] ext2
- [x] X.org
- [x] X window manager
- [x] Networking
- [x] Wayland (Hyprland on aarch64)
- [x] Hypervisor (Intel VT-x; see [documentation](docs/hypervisor.md))
- [x] NUMA / multi-socket memory topology (see [documentation](docs/numa.md))
- [x] Real-time scheduling: SCHED_FIFO/RR/DEADLINE (see [documentation](docs/realtime.md))
- [x] V-UI 2
- [ ] iOS application compatibility ([ARM64 Objective-C/UIKit calculator milestone](docs/ios.md))
- [ ] Intel HD graphics driver (Linux port; [compatibility layer status](docs/linux-i915.md))
## Build instructions

### Distro-agnostic build prerequisites

The following is a distro-agnostic list of packages needed to build Vinix.

Skip to a paragraph for your host distro if there is any.

`GNU make`, `findutils`, `curl`, `git`, `file`, `xz`, `rsync`, `xorriso`, `mtools`,
`qemu` to test it, Python 3, Clang/LLVM/LLD, and a current V compiler need to
be present.

### Selecting the V compiler

The build checks that `v version` succeeds and reports a V compiler version.
It tries `v` on `PATH`, then `~/code/v/v` and `~/v/v`. An unrelated program
or a broken wrapper named `v` is skipped during automatic discovery. Set `V`
or `VINIX_V_COMPILER` to choose a compiler executable or checkout explicitly;
an invalid explicit choice stops the build before compilation.

For example, with a V checkout at `~/code/v`:

```sh
make -C "$HOME/code/v"
"$HOME/code/v/v" version
VINIX_V_COMPILER="$HOME/code/v" ./scripts/run-desktop-aarch64.sh
```

If a build reports `/opt/homebrew/bin/v: ... .viminfo: No such file or directory`,
point it at the V compiler as above. That error comes from the selected `v`
wrapper before it compiles the kernel.

### Build prerequisites for Ubuntu, Debian, and derivatives
```bash
sudo apt install -y clang llvm lld make findutils curl git file xz-utils rsync xorriso mtools qemu-system-x86 python3
```

### Build prerequisites for Arch Linux and derivatives
```bash
sudo pacman -S --needed clang llvm lld make findutils curl git file xz rsync xorriso mtools qemu python
```

### Build prerequisites for Red Hat Linux and derivatives
```bash
sudo yum install -y clang llvm lld make findutils curl git file xz rsync xorriso mtools qemu python3
```
### Build prerequisites for Void Linux and derivatives
```bash
sudo xbps-install -Suv clang llvm lld make findutils curl git file xz rsync xorriso mtools qemu python3
```

### Building Vinix with Docker

The build prerequisites are a moving target of host packages, so the repository
carries a `Dockerfile` that has them and both V compilers already pinned:

```bash
docker build -t vinix .
docker run --rm -it -v "$PWD":/src -w /src vinix make all
```

The image has two V compilers, because Vinix needs two:

| Compiler | Built from | Use it for |
| --- | --- | --- |
| `/opt/vinix-tools/v-kernel/v` | the pin in `tools/m1-wifi/get-v.sh` | the kernel |
| `/opt/vinix-tools/v-util/v` | the release named by the `V_UTIL_VERSION` build arg (0.5.2) | `util-vinix` |

`v` on `PATH` is the kernel compiler, so the build's own compiler discovery
finds a working one with nothing set. Point the build at the other one with `V`
or `VINIX_V_COMPILER`, exactly as above:

```bash
docker run --rm -it -v "$PWD":/src -w /src vinix sh -c '
  cd kernel
  make PROD=false V=/opt/vinix-tools/v-kernel/v
  cd ../util-vinix
  make PROD=false VFLAGS="-os vinix -gc none" VEXE=/opt/vinix-tools/v-util/v
'
```

The image runs as UID 1000, so files the build writes into a mounted source tree
stay owned by you. `git config --global --add safe.directory /src` is not needed
for the build itself, but a build that runs `git` inside the mount will want it.

Podman works identically and needs no daemon:
```bash
podman build -t vinix .
podman run --rm -it -v "$PWD":/src -w /src vinix make all
```

Note that running the resulting ISO still needs a VM: `qemu-system-x86_64` is in
the image, but a container cannot use KVM unless `/dev/kvm` is passed in with
`--device /dev/kvm`.

### Building the distro

The build downloads Alpine's pinned minirootfs, builds the kernel directly
with the host compiler, and assembles a UEFI ISO. Nothing is bootstrapped from
source -- there is no binutils, GCC, or mlibc toolchain to build first:

```bash
make all
# Or build the ARM64 image instead of the default AMD64 image:
make ARCHITECTURE=aarch64 all
```

Set `VINIX_ALPINE_DEVTOOLS=1` to include Alpine's prebuilt C/C++ toolchain in
the guest image:

```bash
VINIX_ALPINE_DEVTOOLS=1 make all
```

Distro builds, aggregate image builds, desktop runs and performance tests
automatically remove experimental initramfs archives and benchmark ISOs in
`build/` after seven days. The normal desktop caches,
current image overrides and archives open in another process are preserved;
download caches, staging trees and persistent VM disks are kept. ISO assembly
removes its staging copy after use, and performance tests keep logs while
removing their temporary VM disks.

Preview or run the same cleanup explicitly:

```sh
make prune-build-dry-run
make prune-build
```

Set `VINIX_PRUNE_BUILD=0` to disable automatic cleanup. To keep an experimental
archive, create a marker beside it, such as
`touch build/minecraft-desktop-initramfs.tar.keep`. Reuse a fixed
`VINIX_DESKTOP_INITRAMFS` filename for repeated builds. For guest-only changes,
`VINIX_QEMU_OVERLAY=/path/to/overlay ./scripts/run-desktop-aarch64.sh --no-build`
adds a small overlay without copying the whole image.

### Zsh and Oh My Zsh

Both Alpine userland images include Zsh and a pinned, local Oh My Zsh
installation at `/root/.oh-my-zsh`. Vinix boots into a Zsh login shell, and
the native desktop Terminal and Hyprland's Foot terminal also launch Zsh by
default. The root `.zshrc` loads the bundled `robbyrussell` theme without guest
network access. The compact and amd64 desktop images leave Oh My Zsh out unless
built with `--with-oh-my-zsh`; their `.zshrc` is `build-support/zshrc`, which
keeps the same prompt. Where it is installed, run the following inside Vinix to
verify the shell setup:

```sh
/root/zsh-smoke.sh
```

### Native desktop on amd64

The framebuffer-native desktop has an amd64 build and QEMU launcher matching
the aarch64 workflow. After checking out ui2, run:

```sh
git clone https://github.com/vlang/ui2 third_party/ui2
./scripts/run-desktop-amd64.sh
```

For local development, a sibling `../ui2` checkout (for example
`~/code/ui2` beside `~/code/vinix`) is selected automatically. Set
`VINIX_UI2_SOURCE` to choose another checkout explicitly.

This stages Alpine's prebuilt musl development packages, compiles
`vinix-desktop` with Clang, and creates `vinix-desktop-amd64.iso`, whose init
starts the desktop directly. The runner uses KVM when available and otherwise
falls back to QEMU TCG; `--no-build`, `--monitor`, and `--mem=MB` are supported.
The same build works on Apple Silicon and cross-compiles the amd64 executable.

### Default software image on aarch64

To build and boot the native desktop from a fresh checkout:

```sh
./scripts/run-desktop-aarch64.sh
```

The launcher fetches the pinned kernel and firmware dependencies and ui2,
then builds the required Alpine userland, package tools and X11 layers before
compiling the desktop. Firefox is not preinstalled: the first-run app page
installs it with `pkg`. Subsequent runs reuse those layers.
The host needs a current V compiler with V3 support, LLVM/LLD,
`aarch64-linux-musl-gcc`, `pkg-config`, QEMU, mtools and e2fsprogs, in addition
to the general build prerequisites above.

Build the languages, developer tools, X11 applications and alternate desktop
into one image with a single command:

```sh
./scripts/build-all-aarch64.sh
```

The resulting `build-support/init-aarch64/initramfs-desktop.tar` contains
Python, Ruby, Go, the latest V compiler, network and native developer
tools, X11, Hyprland, x86 translation, Codex and Claude Code, in addition
to the native Vinix desktop. Firefox, Java, Minecraft and Wine are deliberately
left out of this default image so users can install them on demand with `pkg`.
It is the image booted by:

```sh
./scripts/run-desktop-aarch64.sh --no-desktop
```

The aggregate builder rebuilds every owned layer and refuses to publish a
partial image. Use `--reuse-layers` to validate and reassemble existing layer
outputs during image work. Asahi Mesa and the native Blender backend require
their dedicated, mutually different ARM64 Linux build environments. The desktop
builder includes the native Blender backend automatically when its staging tree
is present, but Asahi Mesa only with `--with-asahi-gpu`, because that Mesa is
built for a real Apple GPU and carries no llvmpipe: on any other machine it
replaces a software renderer good for OpenGL 4.5 with one that stops at 3.3.
The M1 deployment scripts pass the flag; a QEMU image should not. Wi-Fi
firmware and proprietary Office media remain explicit inputs and are never
downloaded by the aggregate build.

The desktop runner splits the writable `/root` seed from the immutable image.
For the RAM-system layouts, it caches the uncompressed QEMU image on a separate
ISO9660 disk. Limine loads it from there, even when the tar exceeds FAT32's
single-file limit. The FAT volume still boots UEFI and carries a small boot
payload. Without `xorriso`, the runner uses smaller uncompressed FAT modules.

The individual layer builders described below remain available for iterating
on one component, but are not required for a normal default-image build.

Valve's Linux Steam client, an x86 glibc program, runs through the same
translators from a Debian root of its own. Stage it with
`./scripts/build-steam-aarch64.sh` and pass `--with-steam` to the desktop builder;
see [docs/steam.md](docs/steam.md).

Vinix can also boot another AArch64 Vinix instance through native QEMU system
emulation. See [docs/qemu-nested.md](docs/qemu-nested.md) for the build, image,
and launch commands.

Android APKs can run on the ARM64 desktop through Android Translation Layer.
See [docs/android.md](docs/android.md) for the optional runtime, calculator APK,
and QEMU screenshot test.

### Develop Vinix desktop inside Vinix

The full AArch64 desktop image, and a compact or amd64 one built with
`--with-v`, contains the native V compiler and its matching
`vlib`, TCC, the editable staged desktop sources in `/root/desktop`, and the
headless ui2 module in `/root/vmodules`. QEMU also shares the checkout from
which it was launched at `/mnt/host/vinix`. The share is a read-only mirror
refreshed from macOS immediately before each build, so edits made after QEMU
started are included without rebuilding the image or restarting the VM.

Verify the compiler or rebuild and hot-reload the desktop from a Vinix
Terminal with:

```sh
/root/v-smoke.sh
vinix-desktop-build
```

`vinix-desktop-build` refreshes the host mirror, stages the desktop and ui2
sources exactly as the image builder does, translates the desktop with V,
links a static AArch64 binary with TCC, keeps a copy at
`/root/vinix-desktop`, atomically replaces
`/usr/bin/vinix-desktop`, and sends SIGHUP to PID 1. The supervisor lets the
old compositor close its applications and release the framebuffer, then starts
the new binary without rebooting the OS. Pass `--no-reload` to build only. The
editable source and module tree carries an image-generation marker. If an older
persistent home is missing either tree or belongs to another image generation,
the helper automatically builds the coherent copy in
`/usr/share/vinix/desktop-dev`. Pass both `--source=DIR` and `--modules=DIR` to
deliberately build a different source generation.

Kernel patches for supported hooks can also be applied and rolled back from
the running system. See [kernel live patches](docs/kernel-livepatch.md).

The runner shares its own checkout by default. Set
`VINIX_QEMU_HOST_SOURCE=/path/to/vinix` to select another checkout, or set it
to `0` to disable the host source service. `vinix-host-sync` can be run by
itself to refresh `/mnt/host/vinix` for inspection. The VirGL runner remains
offline and therefore uses the image's staged source copy.

The compiler layer is pinned to the newest V revision qualified by this tree.
Build it separately with `./scripts/build-v-aarch64.sh`; set `VINIX_V_SOURCE` to a V
checkout when qualifying a newer revision without downloading another copy.
The layer includes the matching compiler sources, so `v self` rebuilds and
replaces `/usr/lib/vlang/v` inside Vinix. Ordinary V builds use the native TCC
package from Alpine Linux 3.24, and `v self` uses that same TCC toolchain. V's
worker passes run with `-no-parallel` until their threading is qualified on
Vinix. `VJOBS=1` and synchronous compiler helper passes keep that contract
intact. It remains a Linux/musl program that runs on Vinix and continues to
target Vinix applications by default.

### Python 3 on aarch64

The aarch64 image can include Alpine's musl CPython 3.12 runtime and its native
standard-library dependencies. Stage it before assembling the userland:

```sh
./scripts/build-python-aarch64.sh
./scripts/build-userland-aarch64.sh
```

Both aarch64 userland builders automatically merge
`build-aarch64-python/staging` when it is present. Set
`VINIX_PYTHON_STAGING=/path/to/staging` to use another tree. The staging script
also installs the native V `/root/python3-smoke` executable; the ARM64 VM image
runs it during its boot suite, and it can be rerun directly. It checks the
interpreter and extensions through their C API.

### Ruby on aarch64

Ruby 3.3, RubyGems, Bundler, Rake, and the native standard-library dependencies
can be staged and merged into the same aarch64 image:

```sh
./scripts/build-ruby-aarch64.sh
./scripts/build-userland-aarch64.sh
```

The userland builders merge `build-aarch64-ruby/staging` when present. Set
`VINIX_RUBY_STAGING=/path/to/staging` to override it. The runtime includes
`/root/ruby-smoke.rb`, which the ARM64 VM boot suite runs automatically and
which can also be invoked manually with `ruby`.

### Go on aarch64

The Go compiler, linker, formatter and standard library can be staged for
native development inside Vinix:

```sh
./scripts/build-go-aarch64.sh
./scripts/build-userland-aarch64.sh
```

Both aarch64 userland builders merge `build-aarch64-go/staging` when present.
Set `VINIX_GO_STAGING=/path/to/staging` to use another tree. The ARM64 VM boot
suite compiles `/root/go-smoke.go` with the native Go compiler, then runs it to
exercise goroutines, filesystem operations, subprocesses, cryptography and TCP
loopback networking. It also builds a cgo program through the native GCC
toolchain when GCC is installed.

### OpenJDK on aarch64

The aarch64 image supports the complete OpenJDK 25 JDK and JRE from Alpine
Linux 3.24, the latest stable Alpine branch:

```sh
./scripts/build-java-aarch64.sh
./scripts/build-userland-aarch64.sh
```

Both userland builders merge `build-aarch64-java/staging` when present. Set
`VINIX_JAVA_STAGING=/path/to/staging` to override it. The VM boot suite uses
`javac` and `jar`, then runs the compiled smoke program with `java` to exercise
the HotSpot runtime, threads, files, cryptography and loopback sockets.
`JAVA_HOME` is `/usr/lib/jvm/java-25-openjdk`.

### Codex CLI

Vinix includes Codex CLI 0.172.0 by default on arm64 and amd64. Image builds
verify OpenAI's musl release package and use Alpine's `ripgrep`, `zsh`, and
CA certificates. Run `codex` in Terminal or select Codex in FuseCode.

For arm64 layer development, `scripts/build-codex-aarch64.sh` stages Codex
with a native `/root/codex-smoke` test. Set `VINIX_CODEX_STAGING` to the layer's
staging directory when assembling an arm64 image to use that layer.

Vinix does not yet implement Linux namespaces, so interactive and non-interactive
Codex sessions must currently opt out of the upstream sandbox:

```sh
codex --dangerously-bypass-approvals-and-sandbox
codex exec --dangerously-bypass-approvals-and-sandbox "your task"
```

### Claude Code CLI on aarch64

The aarch64 image can also include Anthropic's native ARM64/musl Claude Code
CLI. The staging layer supplies the Alpine `libgcc`, `libstdc++`, and `ripgrep`
dependencies required by the musl build:

```sh
./scripts/build-claude-aarch64.sh
./scripts/build-userland-aarch64.sh
```

Both userland builders merge `build-aarch64-claude/staging` when present. Set
`VINIX_CLAUDE_STAGING=/path/to/staging` to use another tree. When Python is
also installed, the VM boot suite runs `/root/claude-smoke.py`, which drives
`claude --print` against a local Messages API server without requiring
credentials or Internet access. Start an authenticated session with:

```sh
claude
claude --print "your task"
```

### Packages on aarch64

Vinix uses Alpine 3.21's aarch64/musl repositories for optional software. Build
the network-tools layer before the userland (the desktop's compact image already
requires this layer):

```sh
./scripts/build-network-tools-aarch64.sh
./scripts/build-userland-aarch64.sh
```

The desktop builder also overlays the current network-tools layer directly,
so rebuilding the desktop refreshes `pkg` even when its base userland archive
was created before package support was added.

Inside Vinix, use `pkg` to search, install, remove, and upgrade Alpine packages.
The friendly `gtk` name installs GTK 3, its two demonstration programs, the
Adwaita icons, and DejaVu fonts:

```sh
pkg update
pkg search gtk
pkg install gtk
./gtk-package-smoke.sh
```

FFmpeg is installed directly from Alpine together with its codec-library
dependency closure. The package frontend restores the command modes that apk
cannot currently apply on Vinix:

```sh
pkg install ffmpeg
ffmpeg -version
```

On a clean image, the packaged smoke test installs FFmpeg, performs an actual
encode, and probes the result:

```sh
./ffmpeg-package-smoke.sh
```

Gnumeric is also installed on demand with its GTK theme and fonts:

```sh
pkg install gnumeric
./gnumeric-package-smoke.sh
```

GIMP 2.10 runs through the desktop's private X11 window bridge. Install it on
demand, then launch it from the wallpaper/Start menu or run its guest smoke
test:

```sh
pkg install gimp
run-gimp
./gimp-package-smoke.sh
```

OBS Studio runs in a native desktop window through the same private X11 host.
Install its Alpine AArch64 package and Qt X11 runtime, then open **OBS Studio**
from Start or the wallpaper:

```sh
pkg install obs-studio
```

To record the Vinix desktop, add a **Display Capture (XSHM)** source in OBS and
select **Display 1**. The private display's screen 0 contains OBS's controls;
screen 1 receives the final native compositor frame at 1280×900, including
windows, pointer, and taskbar. Capture stays available independently of OBS.

VOffice Writer and Calc are native ui2 clients of the desktop rather than X11
programs, and they are not part of the image either. Right after a new user is
created, the first-run app picker offers them along with Firefox, Chromium and
Minecraft and installs the chosen apps in a Terminal. From a shell:

```sh
pkg install voffice
```

`pkg` downloads `VOffice-vinix-aarch64.tar.gz` from the latest `vlang/office`
release and checks it against the published `.sha256`.
`./scripts/build-voffice-aarch64.sh` cross-compiles that asset from a VOffice checkout
(`VINIX_OFFICE_SOURCE` or `../office`). Publish it from the commit the release
was built from, so it matches the release's other binaries:

```sh
./scripts/build-voffice-aarch64.sh --ref=release-0.0.3-build --publish
```

`--publish` uploads with `gh` and refuses uncommitted source or a `VERSION`
that is not the latest release's tag.

LibreOffice Writer and Calc run through the same private X11 window bridge,
drawn by the GTK 3 VCL plugin. Install the suite on demand, then launch it from
the wallpaper/Start menu or from a shell:

```sh
pkg install libreoffice
run-libreoffice
```

A bootable image can carry it already installed, which is what the office
regression test boots:

```sh
./scripts/build-libreoffice-aarch64.sh
./scripts/build-desktop-aarch64.sh --compact-initramfs --with-libreoffice
./tests/office/run.sh
```

Alpine builds the toolkit's runtime indexes from package triggers, which a
staged image never runs. `run-libreoffice` rebuilds the ones VCL needs on its
first start — the MIME database, the GDK-Pixbuf loader cache, the compiled
GSettings schemas and the icon-theme caches. Without them GTK cannot load a
single icon, and the suite exits before it maps a window rather than saying so.
It also seeds a profile: the hosted display has no window manager, so nothing
would size the document window to the surface, and a first run would open the
Tip of the Day dialog on top of the document.

The suite is much heavier on the kernel than the browsers are — its start-up
alone builds those indexes, then runs a UNO service manager over several
hundred shared objects — and the machine under it is not reliable there yet.
The same image reaches a drawn page in 15 s in one run and, in another, loses
the whole hosted process tree without a message, or stops in
`scheduler_timer_handler` with *Attempted to get current CPU struct without
disabling ints*: interrupts are enabled inside the scheduler's timer handler,
which is a pre-existing SMP fault this workload is simply the first to reach
often.

Blender's shared data and runtime libraries are installed directly from
Alpine's aarch64 package. The desktop launcher uses a native Vinix GHOST build:
it renders through surfaceless EGL into the Vinix compositor's shared-surface
ABI, without Xorg or Wayland. Build that executable once on Alpine/aarch64 and
then rebuild the desktop image:

```sh
./scripts/build-blender-native-aarch64.sh
./scripts/build-desktop-aarch64.sh
pkg install blender
./blender-package-smoke.sh
```

The `blender` shell command remains useful for the background smoke test; the
desktop's Blender entry starts `/usr/libexec/vinix-blender-native` with audio
disabled until the remaining PulseAudio threading primitives are available.

Sublime Text is available through the same package frontend. This installs its
Alpine `gcompat`/GTK dependencies and a checksum-verified official ARM64 build,
including an application-menu entry:

```sh
pkg install sublime-text
subl
./sublime-package-smoke.sh
```

`pkg` disables Alpine maintainer scripts that assume a complete Alpine init
system.
On an initramfs-root machine started with `scripts/run-aarch64.sh`, successful package
changes are saved in a fixed archive under `boot-image/` and layered over the
initramfs on every later launch. Thus `pkg install gtk`, shutting down QEMU,
and starting it again keeps GTK installed. The shell store is
`boot-image/boot.img.packages.tar`; the desktop store is
`boot-image/boot-desktop-4096.img.packages.tar`. Override its path with
`VINIX_QEMU_PACKAGE_STORE`, or delete it to reset installed packages.
The default desktop boots from a persistent system volume instead: package
changes are already on that disk. A saved overlay from an older RAM-root run
is merged into the volume when it is installed or rebuilt, rather than copied
to the boot image and loaded into guest RAM.
Ephemeral runs use a private package store that is removed at shutdown unless
the variable explicitly selects a long-lived store.
Boot methods that do not use the QEMU runner retain package changes only in the
running root filesystem. Direct Alpine package names also work, for example
`pkg install nano`.

### Incoming SSH connections

The network-tools layer includes the OpenSSH server on arm64 and amd64.
Run `ssh-keygen -A` as root before starting the server for the first time.
Password login is disabled by default. To let ordinary users sign in with
their Vinix account password, set `PasswordAuthentication yes` in
`/etc/ssh/sshd_config.d/90-vinix.conf` and start or restart `sshd`. The
server uses the desktop's authentication service (`vinix-authd`), including
its password retry limits. On a system without a graphical session, run
`vinix-account init` and start `vinix-authd` as root first.

To allow root login, copy your client public key into Vinix as
`/tmp/client.pub`. Run these commands as root to authorize the key and start
the server.

```sh
mkdir -p /root/.ssh
chmod 700 /root/.ssh
cat /tmp/client.pub >> /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys
ssh-keygen -A
/usr/sbin/sshd -D -e
```

Connect from the client with `ssh root@VINIX_IP`. Stop the server with Ctrl+C
in its terminal. `scp` and `sftp` use the same server. On a RAM-root boot,
`/etc/ssh` is temporary, so keep the generated host keys on persistent storage
if the machine should present the same identity after reboot.

For an audited background listener, use `vinix-admin services ssh-start`
after generating the host keys. The same service group provides `ssh-status`
and `ssh-stop`. [Manage the OpenSSH listener](docs/administration.md#administer-vinix-from-a-terminal)

### Persistent files in aarch64 QEMU

The QEMU runner keeps the base system in its initramfs-backed tmpfs and mounts
a separate persistent ext2 disk at `/root` by default:

```sh
./scripts/run-aarch64.sh
```

The generic runner creates one fixed `boot-image/boot.img.root.ext2` volume
(1 GiB by default). Use `--persist=4096` for a 4 GiB new disk, `--no-persist`
for a disposable RAM-backed `/root`, or set
`VINIX_QEMU_PERSIST_DISK` and `VINIX_QEMU_PERSIST_SIZE_MB` to choose its path
and initial size. Existing disks are never reformatted. Creating a disk needs
`mke2fs` from e2fsprogs; on macOS, install it with `brew install e2fsprogs`.
The system files and package overlay continue to use their existing boot-image
paths; only `/root` is persistent. As with other writable ext2 experiments,
shut down the VM cleanly and use `e2fsck` from the host after an interrupted
run.

The desktop launcher enables whole-system persistence by default. It installs
the desktop once on `boot-image/desktop-system.ext2`; `/tmp` and `/run` are
ordinary directories on that volume too. The boot image contains only Limine,
the kernel, a small runtime update and a recovery initramfs. Use
`--no-disk-root` for the older RAM-system/persistent-`/root` split, or
`--no-persist` for a fully disposable RAM-backed image. `--ephemeral` creates
private storage for a concurrent test and removes it when QEMU exits. Other
newly created boot images under the host temporary directory are also removed
unless `VINIX_KEEP_TEMP_BOOT_DISK=1` is set.

`tmux` is included in the optional native developer-tools overlay. Build that
overlay before the userland to have tmux and its terminal definitions available
from first boot:

```sh
./scripts/build-developer-tools-aarch64.sh
./scripts/build-userland-aarch64.sh
tmux
```

### Sound in aarch64 QEMU

The QEMU runners attach a VirtIO sound card, which Vinix publishes as the OSS
`/dev/dsp`, with `/dev/mixer` for its volume. SDL programs play through it with
`SDL_AUDIODRIVER=dsp`; that is how Chocolate Doom gets its music and sound
effects. On macOS the guest plays through the host's default output. Set
`VINIX_QEMU_AUDIO` to another QEMU audio backend, to `wav:PATH` to record
everything the guest plays, or to `off` to leave the card out:

```sh
VINIX_QEMU_AUDIO=wav:/tmp/vinix.wav ./scripts/run-desktop-aarch64.sh --no-build
```

Only playback is supported. On the base M1 MacBook Air, `/dev/dsp` is the
built-in speakers instead, with a speaker protection model; see
[docs/m1-speakers.md](docs/m1-speakers.md). `tests/sound/run.sh` boots a
test program that drives `/dev/dsp` the way SDL does and checks the
recording: the pitch and length of each tone, no dropouts, and writes that
block at the playback rate.

### Minecraft: Java Edition on aarch64

Vinix runs Mojang's own Minecraft client on AArch64 through X11 and Mesa.
The game is not part of this repository. From the
default Vinix desktop image, install it on demand:

```sh
pkg install minecraft
minecraft --check
```

This installs Alpine's OpenJDK 21 and native runtime packages, then downloads
the newest official Minecraft release compatible with that JVM from Mojang's
distribution endpoints. Client, library and asset hashes are verified, and
the large game data remains outside the base image. To stage the current
release with OpenJDK 25 directly into a custom image instead, run:

```sh
./scripts/build-x11-aarch64.sh
./scripts/build-java-aarch64.sh
./scripts/build-minecraft-aarch64.sh
./scripts/build-desktop-aarch64.sh
./scripts/run-desktop-aarch64.sh --no-desktop
```

`VINIX_MINECRAFT_VERSION` selects an exact version or release channel;
`VINIX_MINECRAFT_ASSETS=none` stages the code without the ~500 MiB of assets.
The package install constrains the release channel to Java 21, while the custom
image builder uses its staged Java 25 runtime and therefore takes the current
release without that constraint.

Open **Minecraft** from the desktop or run `minecraft` in a terminal. With no
account signed in it starts Mojang's free demo. `minecraft --login` signs in to
a Microsoft account that owns the game with the standard OAuth device-code
flow, after which `minecraft` plays the full game; `--demo`, `--play`,
`--logout` and a display-free `--check` are also accepted. Worlds and options
live under `$HOME/.minecraft`.

For the QEMU desktop, give the preinstalled game layer 10 GiB of RAM and use
one virtual CPU while running Minecraft:

```sh
VINIX_QEMU_MEM=10240 VINIX_QEMU_SMP=1 ./scripts/run-desktop-aarch64.sh
```

The launcher uses HotSpot's interpreter and reports one active processor. This
avoids the generated-code and SMP races that Vinix still needs to resolve; the
tradeoff is a slow first client startup.

Microsoft requires every launcher to use its own registered application, so set
`VINIX_MINECRAFT_MSA_CLIENT_ID` to the application id of an Azure registration
approved for Minecraft sign-in before using `--login`. The demo needs no
account and no application id.

Two things make the stock Linux build work on Vinix. Mojang ships no AArch64
Linux natives, so the LWJGL natives come from the same LWJGL release on Maven
Central; and those are glibc objects, so they load through `gcompat`, with
Alpine's native OpenAL and jemalloc substituted for the bundled copies that do
not survive that translation. The generic VM uses Mesa's llvmpipe. A GPU VM
with the GLX-enabled Asahi/VirGL Mesa runtime uses hardware OpenGL when the
game starts through direct Xorg. Build that runtime with `./scripts/build-asahi-aarch64.sh`
in the ARM64 build VM, copy its staging tree back, then boot with
`./scripts/run-desktop-aarch64.sh gpuvm --no-build`. Run `minecraft` from a guest console
without an existing `DISPLAY` so `startx` creates the DRI3 display. The
launcher checks the GLX renderer and stops if it falls back to software.
Minecraft opened from the desktop icon uses a private Xvfb display and remains
on software rendering. Set `VINIX_MINECRAFT_HARDWARE_GL=0` to force software
or `VINIX_MINECRAFT_HARDWARE_GL=1` to require hardware on an existing display.

GTK and Gnumeric are deliberately not included in the base or network-tools
package layer. GTK is downloaded only when it or an application that needs it
is requested. The GTK smoke test first checks that the base image is GTK-free,
installs it, then opens both `gtk3-demo` and `gtk3-widget-factory` against the
Vinix Xorg server. Gnumeric is likewise absent until explicitly installed.

### Firefox on aarch64

Firefox ESR can run as a stock Alpine musl application on Vinix's existing
framebuffer-backed Xorg server. Firefox draws its own interface with Gecko/XUL;
GTK 3 is staged as a userspace dependency for Linux window-system integration,
not implemented in the kernel or in `vinix-desktop`.

Images do not carry Firefox: the first-run app page and `pkg install firefox`
fetch it from Alpine with its GTK runtime. To build it into an image instead,
build the X server and stage Firefox before assembling the full userland:

```sh
./scripts/build-x11-aarch64.sh
./scripts/build-firefox-aarch64.sh
VINIX_WITH_FIREFOX=1 ./scripts/build-userland-aarch64.sh
```

Boot with at least 8 GiB of RAM, then launch the browser. The first command
creates a 2 GiB sparse boot disk when one does not already exist. With no URL,
Firefox opens the bundled smoke page; pass a URL to browse normally:

```sh
./scripts/run-aarch64.sh --mem=8192 --disk=2048
run-firefox
run-firefox https://example.com
```

After rebuilding the desktop image, its wallpaper and Start menu contain a
Firefox launcher. Clicking it opens Firefox in a normal movable Vinix window;
the native desktop and taskbar remain visible around its private Xvfb display:

```sh
./scripts/build-desktop-aarch64.sh --with-firefox
./scripts/run-desktop-aarch64.sh --no-build --mem=8192
```

The X11 session uses a small Vinix-specific input bridge for the native
absolute pointer packets and console keyboard. This keeps Linux evdev and udev
out of the system while giving Firefox normal X11 mouse and keyboard events.
The desktop builder overlays the current bridge and Firefox configuration onto
the full userland too, so an older base image cannot contain `startx` without
its required input bridge. If the compiled bridge is absent, rebuild X11 first.

`scripts/build-firefox-aarch64.sh` resolves and stages the complete Alpine runtime
dependency closure, including GTK/X11, fonts, TLS certificates, and media
libraries. It defaults to Alpine 3.22's Firefox 140 ESR: newer Alpine builds
currently link Scudo, whose virtual-memory contract Vinix does not yet provide.
Firefox uses the system GTK installation directly, without launcher-local GTK
backend or accessibility overrides. Running `run-firefox` directly still starts
the browser on the physical Xorg display for command-line debugging.
Set `VINIX_FIREFOX_STAGING` to merge a different completed staging tree, or
`ALPINE_BRANCH`/`VINIX_FIREFOX_PACKAGE` to select another compatible build.
The compact desktop image used by the default M1 deployment and the release
ISOs carries Git and GCC without the much larger complete userland image.
Python, the V compiler with TCC and Oh My Zsh are left out unless it is built
with `--with-python`, `--with-v` or `--with-oh-my-zsh`, and so is X11: X11
serves only the Linux applications the desktop hosts on Xvfb, while native
applications, and OpenGL through a GPU driver's EGL, do without it. `pkg`
installs it with the first graphical application, from the
`vinix-x11-ARCH.tar.gz` bundle `scripts/deploy-iso.sh` publishes with each
release (`pkg install x11` installs it alone). `--with-x11` keeps it in the
image, as does any option for an application that needs it, such as
`--with-firefox`, which adds the Firefox tree too.

On M1 and in a VirGL VM, Firefox automatically enables WebRender over X11 EGL
when a render node and the matching Mesa runtime are present. Xorg imports the
GPU buffers through DRI3 and uses glamor. Other targets keep the software
renderer, as does `VINIX_FORCE_SOFTWARE_GL=1`. Firefox's Linux namespace and
seccomp sandboxes remain disabled because Vinix does not implement those
kernel facilities yet, so the browser displays its reduced-protection warning.

### Chromium on aarch64

Chromium runs as a stock Alpine musl application on the same framebuffer-backed
X11 stack Firefox uses. It is not in the image: the browser and its runtime are
232 MiB, so they are fetched on demand from the Alpine repositories.

```sh
pkg install chromium
run-chromium                     # the bundled start page
run-chromium https://example.com
```

The desktop's Start menu and wallpaper have a Chromium launcher beside the
Firefox one. Until the package is installed the window says so rather than
starting an X server for a browser that is not there.

A bootable image can carry the browser already installed, which is what the
Chromium regression test boots:

```sh
./scripts/build-chromium-aarch64.sh
./scripts/build-desktop-aarch64.sh --compact-initramfs --with-chromium
```

Chromium, Firefox and LibreOffice staging builders reuse their extracted
package trees when their package archives and build inputs are unchanged.
Repeated desktop builds reuse the compiled compositor.
Use `./scripts/build-all-aarch64.sh --reuse-layers` to assemble a new
image from the existing language and desktop layers.

Chromium is a much heavier guest than Firefox, and four kernel facilities were
added or repaired for it:

- **procfs.** Chromium finds its own program through `/proc/self/exe` and
  re-executes it to start every child process, and each child checks that it is
  still single-threaded by reading the link count of `/proc/self/task` through a
  descriptor it opened on `/proc`. Vinix now mounts a small procfs: a directory
  per live process with `cmdline`, `comm`, `stat`, `statm`, `status`, an `exe`
  link, `task/` and `fd/`, plus `meminfo`, `uptime`, `version` and the
  `/proc/sys` entries that are read at startup. The tree is rebuilt from the
  process table when a directory is looked up or read, so nothing in the clone
  or exit path has to take a filesystem lock and a directory can never describe
  a process that has already gone.
- **`SO_PASSCRED` and `SCM_CREDENTIALS`.** Chromium's crash handler sets up a
  socket pair that carries the peer's identity with each message, and treated a
  refusal as fatal. Unix sockets now accept the option and deliver the record.
- **Userspace faults end the process, not the machine.** A `BRK` instruction —
  which is how `__builtin_trap()` and the `CHECK` macros of large C++ programs
  abort — used to reach the kernel's fatal exception handler. It is now
  delivered as `SIGTRAP`, and any userspace fault with no handler terminates
  that process the way Linux does.
- **Sockets are open for writing.** Every anonymous descriptor — socket,
  socketpair, accepted connection, eventfd, timerfd, epoll, signalfd — was
  created without an access mode, so it looked read-only and `write(2)` on it
  was refused with `EBADF`. An X server answers its clients with `writev(2)`, so
  it accepted each connection and then dropped it: no application on the machine
  could open a window, Firefox included. They now carry `O_RDWR`, which is what
  Linux gives them.

Vinix implements neither user namespaces nor seccomp-bpf, so `run-chromium`
turns off both layers of Chromium's Linux sandbox and starts child processes
directly instead of through the zygote. With no GPU driver present, ANGLE falls
back to the CPU Vulkan device in `chromium-swiftshader`; `VINIX_FORCE_SOFTWARE_GL=1`
forces that path, and `VINIX_CHROMIUM_SINGLE_PROCESS=1` collapses the browser
into one process, which is what separates an IPC failure from a rendering one.

![Chromium in a Vinix window](/docs/screenshots/chromium-vinix-qemu.png?raw=true "Chromium on the Vinix desktop")

Both browsers render their full interface on the desktop's hosted X11 display.
The bring-up tests boot QEMU, start a browser through the same bridge the
compositor uses, and wait for a viewable top-level window:

```sh
tests/browsers/run_vm              # Chromium
tests/browsers/run_vm --firefox    # Firefox
tests/browsers/run_vm --desktop    # Firefox inside a desktop window
tests/browsers/run_vm --package    # pkg install chromium, then run it
```

The Chromium, Firefox and package profiles run the browser through the X11
bridge with no compositor, which is not the arrangement anyone uses. `--desktop` starts the
real compositor, has it open the browser (`vinix-desktop --open=Firefox`), and
holds the result to the same deadline: a window in about 25 seconds with the
page drawn as soon as it appears.

Two things to know about the images. A persistent `/root` volume shadows the
copy of a file the image ships there, so the launchers take their start page
from `/usr/share/vinix` instead. And inspect a hosted surface by *mapping* it,
the way the compositor does: reading the framebuffer file with `read(2)` did
not reflect what the compositor was displaying, so a checker built on it calls
a working browser blank. The general case — a sparse file filled only through
a shared mapping, read back by another process — is covered by
`tests/qemu-core`, and passes, so whatever the surface hits is narrower than
that; until it is pinned down, map it.

`pkg install chromium` takes roughly half an hour in QEMU: 204 packages and
698 MiB through the emulated network, unpacked on an emulated CPU.

### VirtIO-GPU acceleration with KekVM

The ARM64 QEMU platform has a render-only VirtIO-GPU DRM driver for VirGL. It
uses the MMIO transport, so it does not depend on the still-unimplemented ARM64
PCI ECAM path. The firmware `ramfb` remains the visible framebuffer while Mesa
submits rendering to `/dev/dri/renderD128` and copies completed frames to
`/dev/fb0`.

Build the shared Asahi/VirGL Mesa runtime in the Debian ARM64 build VM, copy
`build-aarch64-asahi/staging` back to this checkout, then assemble and boot the
desktop through KekVM's Metal-enabled QEMU:

```sh
./scripts/build-asahi-aarch64.sh
./scripts/build-desktop-aarch64.sh
./scripts/run-desktop-aarch64.sh gpuvm --no-build
```

Inside Vinix, the hardware smoke test prints the selected renderer and rejects
software rasterizers:

```sh
run-gl-triangle-agx --rebuild
run-virgl-smoke
run-firefox
```

`gpuvm` is the desktop shortcut for `--virgl`; run
`./scripts/run-desktop-aarch64.sh gpuvm` to build and boot in one command once the
staged Mesa runtime is available. It defaults to 12 GiB of guest RAM for the
RAM-backed image; `--mem=MB` or `VINIX_QEMU_MEM` overrides that.

The shortcut selects KekVM's `kekvm-qemu-system-aarch64` copy, linked to its
patched virglrenderer, and supplies the staged VirGL Mesa runtime. The default
macOS display backend is `cocoa,gl=core`. Override the QEMU path with
`VINIX_VIRGL_QEMU` or select a display backend with `QEMU_DISPLAY_BACKEND`.
The simpler `--virtio-gpu` option exposes the unaccelerated MMIO device and is
useful for transport probing, but it does not create a render node. KekVM's
compact QEMU omits libslirp, so the VirGL runner uses stock `qemu-system-aarch64`
as a local network bridge. This gives the guest DHCP, DNS, package downloads,
and the host source share. Set `VINIX_NETWORK_QEMU` if stock QEMU is elsewhere.

The VirGL desktop uses a RAM system with its own persistent `/root` volume so
the Mesa overlay reaches applications. This volume is separate from the usual
persistent system disk; other system changes from a VirGL session do not
persist.

### Hyprland on aarch64

Vinix can boot Hyprland 0.54.3 on QEMU and Apple Silicon. Aquamarine uses a
Vinix backend that presents rendered GBM buffers through `/dev/fb0` and feeds
Hyprland from `/dev/pointer` plus the raw console keyboard. On M1 it renders
with AGX; QEMU uses Mesa's `kms_swrast` through Vinix's render-only dumb-buffer
DRM node. This does not pretend the firmware framebuffer is a KMS display.

Build the musl runtime and patched Aquamarine library on an ARM64 Linux or
macOS host. If using the Debian ARM64 build VM, copy its staging directory back
to the checkout used to assemble the desktop image:

```sh
./scripts/build-hyprland-aarch64.sh
# copy build-aarch64-hyprland/staging to the macOS checkout when needed
./scripts/build-desktop-aarch64.sh
./scripts/run-hyprland-aarch64.sh --no-build
```

`scripts/run-hyprland-aarch64.sh` selects Hyprland for that boot; the ordinary desktop
launcher always starts the native Vinix desktop. In Hyprland, `Super`+`Return`
opens Foot, `Super`+`Q` closes a window, and `Super`+`M` exits to the native
Vinix desktop. The runtime smoke check is available inside the guest as
`/root/hyprland-smoke.sh`. Press `Super`+`D` for a full-screen, dependency-free
dashboard intended for live demonstrations and screenshots.

### Apple M1 GPU test image

Vinix has an experimental native AGX path for the base M1 (`t8103`/G13G). It
uses the Mesa Omarchy packages, `omacom/mesa` at a pinned 26.3 development
commit, built for Vinix's musl userland: the Asahi Gallium driver for desktop
OpenGL and GLES through EGL, with surfaceless, GBM and X11 platform support,
and the Honeykrisp Vulkan driver. The native desktop uses a
surfaceless GPU presenter, while Xorg/Firefox share GPU buffers through PRIME
and DRI3. Both still copy the completed image to the Limine framebuffer because
Vinix does not yet have a native DCP/KMS scanout driver. The private G13 GPU
firmware structures cover Apple firmware ABIs 12.3.0 and 13.5.0; the driver
refuses other firmware ABIs before touching GPU hardware.

Before assembling a hardware image, run the
[G13 reference audit](docs/m1-agx-reference-audit.md) to compare the firmware
contract with the local m1n1 checkout (and an Asahi Linux checkout when
available):

```sh
make -C tools/agx-re check-g13-reference
```

Build Mesa in the Debian ARM64 VM (install `clang`, `lld`, `meson`, `ninja`,
`pkg-config`, `bison`, `flex`, `python3-mako`, `python3-yaml`,
`libclang-19-dev`, `libclc-19-dev`, `libllvmspirvlib-19-dev`, and
`spirv-tools` there):

```sh
./scripts/build-asahi-aarch64.sh
```

Copy `build-aarch64-asahi/staging` back to the same path in the macOS checkout,
then build the full ARM64 userland and kernel. The userland build needs the
Homebrew LLVM tools and linker (`brew install llvm lld`):

```sh
./scripts/build-userland-aarch64.sh
make -C kernel ARCH=aarch64 CC=clang
```

The userland builder is host-independent: it extracts Alpine's AArch64
minirootfs and prebuilt `build-base` packages rather than compiling musl,
BusyBox, or GCC. The old VM entry point remains as a compatibility wrapper:

```sh
VINIX_ASAHI_STAGING="$PWD/build-aarch64-asahi/staging" \
    ./scripts/build-userland-aarch64-vm.sh
```

This produces `build-support/init-aarch64/initramfs.tar`; copy that file and
`kernel/bin/vinix` back to the macOS checkout before deploying.

To build the accelerated desktop for the standard M1 EFI partition, use the
compact image after copying the Asahi staging tree:

```sh
./scripts/build-desktop-aarch64.sh --compact-initramfs --without-vendetta --with-asahi-gpu
./scripts/deploy-m1-efi.sh --apple-gpu --desktop-initramfs /Volumes/EFI
```

The compact build publishes both the uncompressed tar used by QEMU and a
deterministic `.tar.gz` used on Apple hardware. Limine expands the latter
before handing the module to Vinix. This is required because the Asahi EFI
System Partition is only 500 MiB; free space reported for the macOS APFS data
volume is unrelated to ESP capacity.

The M1 desktop image includes Codex CLI. The M1 build omits the optional
Vendetta player to leave room for Codex, the kernel, and the bootloader on the
EFI partition. Deployment checks the compressed archive for the launcher and
runtime before copying it to the partition.

The installed M1 deployment helper enables the GPU in its default desktop mode,
alongside Wi-Fi, so the normal hardware test is simply:

```sh
sudo ~/code/kek.sh
```

Use `sudo ~/code/kek.sh gpu` to isolate the driver with the shell test image,
or `sudo ~/code/kek.sh desktop-wifi` to boot the same desktop with AGX disabled
if the experimental probe resets before reaching userspace.

GPU deployments now run an archive preflight before touching the ESP. It
checks the native AArch64 kernel, the Mesa Asahi loader and the Gallium library
of the release the image names (with Honeykrisp for Omarchy's Mesa),
the in-guest test source, and—in desktop mode—the accelerated compositor and
Firefox/X11 closure. Use `sudo ~/code/kek.sh gpu-probe` only when deliberately
testing the kernel/RTKit probe without a complete Mesa image.

Deploy to an already-mounted M1 EFI system partition with the explicit GPU
opt-in, then boot through m1n1 so Vinix receives the patched device tree:

```sh
./scripts/deploy-m1-efi.sh --apple-gpu /Volumes/EFI
```

After the desktop starts, open Terminal and run the hardware-only demo below.
It rebuilds against the libraries in the booted image, rejects software,
validates a rendered pixel, and reserves this pass marker for Mesa's real
`Apple M1` renderer (VirGL and fake G17 cannot produce it):

```text
VINIX M1 AGX RENDER TEST: PASS
```

To run it or collect the renderer output again:

```sh
ls -l /dev/dri/renderD128
run-gl-triangle-agx --rebuild
```

The demo prints the EGL and GL renderer strings, rejects software renderers,
validates a rendered pixel, and reports when the frame reaches `/dev/fb0`.
The base M1 Air (`t8103`/G13G, including its 7-core fuse configuration) is the
first hardware target. The M5 Max (`t6050`/G17C) work remains separate and is
still fail-closed until its firmware command ABI is complete. The
[fake G17 backend](docs/g17-fake-backend.md) can already validate encoded
HAL300 3D register streams and drive synthetic workqueue/fence completions on
the host or in a VM, without claiming to emulate G17 firmware.

### Apple Studio Display on an M1 Air

Vinix can preserve a Studio Display scanout that the Apple firmware and
m1n1/U-Boot chain established before the kernel starts. This is deliberately a
single-output framebuffer handoff. Both USB-C ports are monitored, so an
inherited output reconnects live. If Vinix booted on the M1 Air panel, a first
post-boot connection performs one ANS-ordered warm reboot so firmware can
establish the external scanout.

```sh
./scripts/build-desktop-aarch64.sh --compact-initramfs --without-vendetta
make -C kernel ARCH=aarch64 CC=clang
./scripts/deploy-m1-efi.sh --apple-studio-display --desktop-initramfs /Volumes/EFI
```

The deploy flag keeps the firmware's native mode, selects the largest GOP
surface when multiple outputs are present, prevents the internal-panel DCP
experiment from resetting the inherited external scanout, and enables the
post-boot recovery. Vinix does not yet switch the output in place because it
lacks native ATC/external-DCP modesetting. The Studio Display's
audio/camera/USB devices are not included. See
[docs/apple-studio-display.md](docs/apple-studio-display.md) for the boot
procedure, expected log lines, and failure diagnosis.

### Release images

`./scripts/deploy-iso.sh` builds both desktop ISOs from a clean checkout of a commit,
boots each of them to the desktop in QEMU (and in VirtualBox, when it can run
that architecture here), and publishes them with checksums as a GitHub release:

```sh
./scripts/deploy-iso.sh --whats-new=changes.md  # release HEAD, which must already be pushed
./scripts/deploy-iso.sh --no-publish   # build and test only; see build-release/<tag>/
./scripts/deploy-iso.sh --prepare-only --channel=preview --tag=iso-preview-YYYY-MM-DD \
    --whats-new=preview-changes.md
```

Stable releases are the default downloads. Preview images are published as
GitHub prereleases. Both channels include a verifiable `vinix-image-ARCH.json`
inventory, source and license digests, and migration guidance.
[Release management](docs/release-management.md)

To retain a published optional iOS runtime while rebuilding both desktop images,
set `VINIX_IOS_RELEASE_RUNTIME` to its local executable,
`VINIX_IOS_RELEASE_RUNTIME_SHA256` to its published checksum, and
`VINIX_IOS_RELEASE_RUNTIME_ORIGIN` to its release download URL. Deployment verifies
the checksum and static ARM64 ELF headers and records the origin in the notes.

When a build selects package configuration, repository or application inputs,
`deploy-iso.sh` records the preflight selection before building and checks the
package files inside the finished ISO before release. Each checked image gets a
`vinix-packages-ARCH.json` receipt in the release assets and `SHA256SUMS`.
See [release package configuration](tools/packages/SDK.md#release-image-configuration).

`./scripts/test-iso.sh vinix-amd64.iso vinix-arm64.iso` runs the same checks on
ISOs with the installer. It checks live boots, installation, and boots with the
ISO detached through amd64 BIOS and UEFI and arm64 UEFI. A boot passes when the
desktop is on screen and answers the keyboard and the pointer. The arm64 desktop
is assembled from the package layers the aarch64 build scripts leave in this
checkout, so build those first (see *Default software image on aarch64*).

### To test

In Linux, if KVM is available, run with

```
make run-kvm
```

In macOS, if hvf is available, run with

```
make run-hvf
```

To run without any acceleration, run with

```
make run
```

```
  === Vinix aarch64 booting ===
  vinit → exceptions → term → vmm → timer → gic → sched
  → scheduler spawns kmain_thread
  → polling mode timer fires, scheduler switches context via
  eret
  → kmain_thread: framebuffer, socket, pipe, futex, fs,
  initramfs
  → *** aarch64: Kernel initialisation complete ***
```

[SponsorBadge]: https://img.shields.io/github/sponsors/medvednikov?style=flat&logo=github&logoColor=white
[SponsorUrl]: https://github.com/sponsors/medvednikov
