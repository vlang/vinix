# AF_INET smoke test

`init.c` is a freestanding aarch64 guest test for the IPv4 socket path. It
checks TCP and UDP over `127.0.0.1`, Linux-compatible socket options, then
waits for QEMU's DHCP lease and sends a DNS query to the resolver advertised
by QEMU user networking.

Build it and place it at `/sbin/init` in a ustar initramfs:

```sh
clang -target aarch64-linux-none -nostdlib -ffreestanding -O2 \
  -Wl,-e,_start -Wl,-static -o /tmp/vinix-net-init tests/network/init.c
```

Boot through `scripts/run-aarch64.sh` with that archive selected through
`VINIX_INITRAMFS`. A successful serial log ends with `NET TEST PASSED`.

`guest-tools-boot.sh` is the integration test used by the network developer
tool image. It checks curl over local HTTP and public HTTPS, Git smart HTTPS,
an OpenSSH TCP handshake, and live APK/XBPS repository synchronization.

`ping-smoke.v` drops to UID 1000 and checks the packaged `/bin/ping` on IPv4
and IPv6 loopback and on QEMU's IPv4 gateway. It checks that raw sockets
still require `CAP_NET_RAW` and that echo sockets cannot send other ICMP
types or receive each other's replies.

```sh
build-support/build-validation-guest --arch aarch64 --static \
    --source tests/network/ping-smoke.v --output /tmp/vinix-ping-smoke
```

Boot a userland with the network-tools layer and `--guest-init=/tmp/vinix-ping-smoke`.
Look for `PING SMOKE PASS` in the serial log.

`sshd-smoke.v` checks the packaged server in a disposable Vinix guest. It
generates host and client keys, validates the default configuration, executes
a remote command over loopback, checks rejection without a key, allocates
a terminal and transfers a file using SFTP. It also enables password login,
checks a native account's password through `vinix-authd`, and checks rejection
for a wrong password, a stopped authentication service and a locked account.

```sh
build-support/build-validation-guest --arch aarch64 --static \
    --source tests/network/sshd-smoke.v --output /tmp/vinix-sshd-smoke
```

Use `--arch x86_64` for amd64. Boot a userland with the network-tools layer,
selecting the test executable with `--guest-init` on aarch64 or staging it
as `/sbin/init` on amd64. Look for `VINIX SSH SERVER: PASS` on the serial console.
