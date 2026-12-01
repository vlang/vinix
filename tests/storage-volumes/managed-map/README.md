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
