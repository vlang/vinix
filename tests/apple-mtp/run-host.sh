#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Alexander Medvednikov
#
# Host tests of the M5's keyboard: kernel/apple/mtp/mtpcore against the model in machine/
# of the MTP and what is between it and the CPU, which is written from the references and
# takes nothing of the kernel's.
#
# apple/mtp/mtpcore and apple/spi_keyboard/spicore, whose decoder of keys is the M1's, are
# links to the kernel's. The tests run with the address and undefined behaviour
# sanitizers; only the one that counts allocations runs without.
#
#   tests/apple-mtp/run-host.sh [TEST...]
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../../build-support/find-v.sh"
unset VEXE
cd "$here"
headers="-iquote $(CDPATH= cd -- "$here/../../kernel/c" && pwd)"
sanitizers='-O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize-recover=undefined'
export ASAN_OPTIONS=detect_leaks=0
if [ $# -ne 0 ]; then
    exec "$V" -enable-globals -gc none -cc clang -cflags "$headers $sanitizers" test "$@"
fi
"$V" -enable-globals -gc none -cc clang -cflags "$headers $sanitizers" test start_test.v transport_test.v keyboard_test.v fuzz_test.v
if [ "$(uname -s)" = Darwin ]; then
    "$V" -enable-globals -gc none -cc clang -cflags "$headers -O1" test allocation_test.v
fi
