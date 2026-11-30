#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Alexander Medvednikov
#
# Host tests of the Wi-Fi of Apple's N1: kernel/apple/n1/radio against the model of the
# chip in chip/, which is written from the Linux driver and takes nothing of the
# kernel's but the interface between the two (kernel/apple/n1/bus).
#
# apple/n1/bus, apple/n1/radio, wpapsk and the files in inside/ are links to the
# kernel's. The tests run with the address and undefined behaviour sanitizers, for which
# every piece of memory the chip is given is exactly as large as it was asked for; only
# the one that counts allocations runs without.
#
#   tests/apple-n1/radio/run-host.sh [TEST...]
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../../../build-support/find-v.sh"
unset VEXE
cd "$here"
sanitizers='-O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize-recover=undefined'
export ASAN_OPTIONS=detect_leaks=0
if [ $# -ne 0 ]; then
    exec "$V" -gc none -cc clang -cflags "$sanitizers" test "$@"
fi
"$V" -gc none -cc clang -cflags "$sanitizers" test boot_test.v scan_test.v join_test.v data_test.v faults_test.v inside
if [ "$(uname -s)" = Darwin ]; then
    "$V" -gc none -cc clang -cflags -O1 test allocation_test.v
fi
