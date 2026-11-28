# Signed Wave Player qualification

The optional Wave Player publisher workspace builds one native app for each
target. Both manifests declare `audio/wav`, with `audio` and `files` as the
only permissions. The default native SDK build still produces Hello, Counter
and Memo on both targets. [Build and launch instructions](../../examples/package-catalog/README.md#publish-wave-player)

At `2f7ce810c9072254d55d2a5960e698e45e2fdcf5`, the host parser tests accepted
both ordinary and zero-extension PCM headers, skipped padded metadata, and
read back exact sample bytes. They refused malformed chunk order, lengths and
padding, duplicate streams, invalid format fields and truncated files. The
normal host run and the production ASan/UBSan run passed.

The guest controller signs a copy of the built workspace with a temporary
fixture key. Each guest installs the proper signed package from its local
repository and invokes it through the real ordinary-seat account service as
UID 1000. The same WAV path is refused as an ungranted argument and plays when
explicitly granted. The audio endpoint is removed when playback exits.

| QEMU TCG target | Sound device | Time |
| --- | --- | ---: |
| AArch64 | VirtIO sound | 15.933 s |
| x86-64 | HD Audio | 14.965 s |

Both finalized recordings passed checks for one audible 660 Hz interval and
its frequency, amplitude, duration and quiet background on both channels.
Both guests used initramfs roots, isolated package launches and no network
device. Both reported guest-initiated shutdown. Physical audio and graphical
Open With are outside this run's scope.

Build and run the controller with matching Vinix kernels, firmware and sandbox
executables for the target. [Controller](wave-player-runtime-check.v)

```sh
v -prod -no-skip-unused -enable-globals \
  -path '@vlib|@vmodules|.|tools/accounts|tests/hardware-platform|tests/packages' \
  -o /tmp/wave-player-runtime-check tests/packages/wave-player-runtime-check.v

VINIX_WAVE_WORKSPACE=/absolute/new-wave-player/workspace \
VINIX_WAVE_SANDBOX=/absolute/target/vinix-sandbox \
  /tmp/wave-player-runtime-check --arch aarch64 --kernel /absolute/kernel \
  --state-dir /absolute/new-wave-player-run
```

The archive contains the built and signed packages, exact guest inputs, source
patch, both recordings and the host and guest logs. The three boot media files
are stored as Zstandard streams and decoded to their original SHA-256 values.
An independent check verified all 264 sealed entries. The archive SHA-256 is
`4879110ecd6056bb36cf2264466e1f02fd21d36a92a545e75dca7a27ed98005c`.
[Qualification archive](/Users/alex/.local/state/vinix/wave-player.9F5KJ8/qualification-verified.tar.gz)
