# Sleepable file I/O helper regression

On Linux, run `v run tests/file-sleepable-io/run.v`. `VEXE` selects the compiler,
`VINIX_KERNEL_DIR` selects the kernel source tree, and `VINIX_TEST_STATE` can
select a new external directory for generated fixture state.

The runner copies the complete production `kernel/file/io.v` unchanged and
extracts the production `SleepableIOResource` dispatcher. It tests the actual
helper against narrow resource, interrupt-state, metadata-lock and sleepable
gate boundaries. The hosted gate uses real host mutexes; interrupt masking is
thread-local fixture state, not a claim that hosted execution can exercise
privileged processor instructions.

Checks cover opt-in read/write/append/sync callback context, metadata-lock
restoration on callback errors, unchanged legacy and explicit-opt-out behavior,
atomic and recursive admission rejection, allocation/acquisition failures,
reusable gate lifetime, and the losing candidate in a deliberately interleaved
lazy-publication race. A two-thread case holds a callback until a second
operation is observed waiting on the same description, then verifies that the
second operation sees the first operation's completed position update. Each
blocking observation has a five-second failure deadline before joining the
completed worker threads.

The fixture does not replace the native VM regression. The e1000e guest's
sysfs write, original-driver teardown, checked unbind/rebind and resumed traffic
must still pass with the real architecture interrupt mask, native `acpisync`,
actual Handle lifetime and PCI context checks.
