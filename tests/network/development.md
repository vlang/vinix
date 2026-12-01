# Git development over SSH

The [OpenSSH smoke fixture](sshd-smoke.v) starts the packaged server on
guest loopback. It logs in with the key of an ordinary Vinix account and
pins the generated Ed25519 host key. The client pushes a V source file to
a bare repository in that account's home. The remote session checks out
the project, edits and commits the source, and pushes the second revision.
A fresh clone over SSH verifies the exact file and parent commit. The
fixture checks the session's nonzero UID and GID and mode 0700 on both
remote repositories.

The same run exercises PTY allocation, SFTP, password authentication
through `vinix-authd`, and denial with a missing key, a wrong password,
a stopped authentication service, and a locked account.

## Reproduce

Use a factory base staging tree with BusyBox and the packaged `sshd`
service account. Supply the matching network-tools layer, the staged
Vinix account commands, and a target kernel under `KERNEL-DIR/bin/vinix`.
Choose a fresh evidence directory outside those input trees.

```sh
build-support/build-validation-guest --arch "$arch" --sysroot "$sdk" \
    --static --source tests/network/sshd-smoke.v --output "$fixture"
build-support/run-v-tool.sh tests/native-guest-tools/ssh-main.v \
    "$arch" "$kernel_dir" "$base_root" "$network_root" \
    "$account_root" "$fixture" "$new_state"
```

The host runner boots a disposable image with no external NIC and records
the kernel, fixture, initramfs, ISO and serial hashes. It requires both
`VINIX SSH DEVELOPMENT: PASS` and `VINIX SSH SERVER: PASS`.

## Qualification on 1 December 2026

QEMU 11.1.3 passed both markers on AArch64 HVF and x86-64 TCG. The images
used the `4c53fc9c383982d78a559a64872101225b9cdec4` release kernels,
account tools from clean Vinix source `0ecab55c7`, Alpine Git 2.47.3-r0
and OpenSSH 9.9_p2-r1. Git and OpenSSH ran inside Vinix and both ends
of the connection used guest loopback. The workspace lived in the
disposable initramfs.

Receipts, serial transcripts, staged package lists and `SHA256SUMS` are
retained in `/Users/alex/.local/state/vinix/section17-ssh.LiCTbB`, with the
passing guests in `arm64/work2` and `amd64/work2`.

## Use a Vinix development host

With [incoming SSH](../../README.md#incoming-ssh-connections) configured,
authorize your client key in the ordinary developer account and verify the
server's host key. From a workstation with a Git project on branch `main`,
create a private bare repository and push the project.

```sh
ssh developer@vinix 'umask 077 && git init --bare --initial-branch=main "$HOME/project.git"'
git remote add vinix ssh://developer@vinix/home/developer/project.git
git push vinix main
```

You can clone that repository in an SSH session to work on Vinix and clone
the same URL from another authorized client.
