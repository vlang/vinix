# Reviewed volume mapping

The guest builds the installed volume and account tools, boots a
disposable disk with a known MBR signature, and exercises the normal
`vinix-admin storage` commands. It checks the occupied slot, geometry,
read-only and writable modes, the review digest, the authentication audit,
and denial for an ordinary account. The host checks the backing disk's bytes.

```sh
v -path '@vlib|@vmodules|tests/hardware-platform' \
    run tests/storage-volumes/managed-map/run.v aarch64 KERNEL NEW_STATE_DIR
```

Use `x86_64` with an x86-64 kernel and the matching compiler.
[Hardware-platform test setup](../../hardware-platform/README.md)

## Retained results

Revision `0870873cc` passed on AArch64 HVF and x86-64 TCG. The host
fingerprint and path tests passed with AddressSanitizer and
UndefinedBehaviorSanitizer. The freestanding C allocation audit passed on
both targets. The retained workspace contains the staged binaries, generated
C, source patch, kernel digests and serial logs.

The workspace is `~/.local/state/vinix/section18-reviewed-mapping`. The
verified adjacent `section18-reviewed-mapping.inventory.json` has SHA-256
`47e60297112207ad6de56eeb41e969613f53dfb465f307332c6b8ed835b3d35c`.
