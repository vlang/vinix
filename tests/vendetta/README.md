# Vendetta native window smoke test

`native-window.v` is a guest init for an image built with `--with-vendetta`
and no X server. It starts the bundled `vendetta` command with a generated red
video, serves Vinix's native window protocol, and checks the decoded pixels
before and after providing a replacement framebuffer. It sends Vendetta's
fullscreen shortcut and checks that the player requests a maximized window.
It also checks that the player exits when the compositor closes its window.
Sound is disabled for this check.

Cross-compile the fixture for an arm64 guest with the same V compiler used by
the image build. Keep the generated files outside the checkout.

```sh
state=$(mktemp -d)
v -os linux -arch arm64 -gc none -d no_backtrace -d no_segfault_handler \
    -path '@vlib|.' -o "$state/native-window.c" tests/vendetta/native-window.v
aarch64-linux-musl-gcc -static -O2 "$state/native-window.c" \
    /path/to/v/vlib/os/execute_capture_nix.c -lpthread -lm -o "$state/native-window"
VINIX_INITRAMFS=/path/to/desktop-initramfs.tar \
    ./scripts/run-aarch64.sh --no-build --ephemeral --no-persist --serial \
    --guest-init="$state/native-window"
```

The serial console prints `VENDETTA NATIVE PASS` before the guest powers off.
