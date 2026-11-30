#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (c) 2026 Alexander Medvednikov
#
# Host tests of what drives the M5's N1: each directory here is a module of
# kernel/apple/n1 without the kernel, as links to its files, beside a model of the
# hardware and the tests.
#
#   tests/apple-n1/run-host.sh [directory...]
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../../build-support/find-v.sh"
if [ "$#" -eq 0 ]; then
	set -- "$here"/*/
fi
for directory in "$@"; do
	env -u VEXE "$V" -cc cc test "$directory"
done
