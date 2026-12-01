# FuseCode native window test

The guest fixture opens the packaged desktop app over Vinix's framebuffer
socket, checks its composer and Settings dialog, and types a prompt using the
desktop's keyboard protocol. Local Claude and Codex CLI fixtures return streamed replies.
The test checks the prompt that reaches each CLI and the reply saved by FuseCode,
then closes each window and checks the exit status.

Compile the fixture for the guest architecture with the same V compiler used
by the image build. Put the generated files in an external state directory.
The V checkout needs the SQLite amalgamation in `thirdparty/sqlite`.

```sh
state=$(mktemp -d)
vroot=$(dirname "$(command -v v)")
PKG_CONFIG_LIBDIR="$state" v -os linux -arch arm64 -gc none \
    -d no_backtrace -d no_segfault_handler -path '@vlib|.' \
    -o "$state/native-window.c" tests/fusecode/native-window.v
aarch64-linux-musl-gcc -static -O1 -I"$vroot/thirdparty/sqlite" \
    "$state/native-window.c" "$vroot/thirdparty/sqlite/sqlite3.c" \
    "$vroot/vlib/os/execute_capture_nix.c" -lpthread -lm -o "$state/native-window"
VINIX_INITRAMFS=/path/to/desktop-initramfs.tar \
    ./scripts/run-aarch64.sh --no-build --ephemeral --no-persist --serial \
    --guest-init="$state/native-window"
```

For amd64, use `-arch amd64` and `x86_64-linux-musl-gcc`. To test through
the ISO builders, place the fixture at `/sbin/init` in the test initramfs
and boot the resulting ISO with QEMU and serial logging.

A passing run prints `FUSECODE NATIVE PASS` and powers off. The Codex fixture
uses model index 9, the first Codex entry at the tested FuseCode revision.
