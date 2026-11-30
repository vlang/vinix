#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Alexander Medvednikov
#
# Host tests of the M5's power chip client: kernel/apple/pmu without the kernel, against
# a model of the bus and the chip.
#
#   tests/apple-pmu/run-host.sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../../build-support/find-v.sh"
exec env -u VEXE "$V" -cc cc -cflags '-fsanitize=address,undefined' test "$here/pmu"
