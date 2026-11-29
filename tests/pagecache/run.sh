#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
v=${V:-v}
if ! command -v "$v" >/dev/null 2>&1; then
    echo "V compiler not found: set V=/path/to/v" >&2
    exit 127
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
mkdir -p "$tmp/modules/pagecache" "$tmp/modules/errno" "$tmp/modules/klock" "$tmp/modules/memory" "$tmp/modules/katomic" "$tmp/modules/cgcontrol" "$tmp/modules/proc"
cp "$root/kernel/cgcontrol/control.v" "$tmp/modules/cgcontrol/"
cp "$root/kernel/pagecache/"*.v "$tmp/modules/pagecache/"
cp "$root/tests/pagecache/pagecache_test.v" "$tmp/modules/pagecache/"
cp "$root/tests/pagecache/registry_test.v" "$tmp/modules/pagecache/"
cp "$root/tests/pagecache/group_test.v" "$tmp/modules/pagecache/"
# The block fence holds writers across a sleep; the host never sleeps.
mkdir -p "$tmp/modules/block/fence"
cat > "$tmp/modules/block/fence/fence.v" <<'VEOF'
module fence
pub fn wait_open() {}
VEOF
cat > "$tmp/v.mod" <<'MOD'
Module { name: 'pagecache_host_tests' }
MOD
cat > "$tmp/modules/proc/proc.v" <<'VEOF'
@[has_globals]
module proc
import cgcontrol
pub struct CGroupIOContext { pub: group &cgcontrol.Group = unsafe { nil } active bool }
__global (pub io_group &cgcontrol.Group = unsafe { nil })
pub fn current_cgroup_io() &cgcontrol.Group { return io_group }
pub fn begin_cgroup_io(group &cgcontrol.Group) CGroupIOContext {
    previous := CGroupIOContext{group: io_group, active: true}
    io_group = unsafe { group }
    return previous
}
pub fn end_cgroup_io(previous CGroupIOContext) { io_group = previous.group }
VEOF
# Kernel locks, page allocation, reclaimer registration and errno are replaced
# by host facilities. Both cache and global writeback code run unchanged.
# Every test runs twice: with 4 KiB pages, a page per cached block as on
# amd64, and with 16 KiB pages, four blocks to a page as on arm64 (blocks.v).
# The page allocator counts references to a page as the kernel's does.
write_page_fixtures() {
cat > "$tmp/modules/pagecache/host.v" <<VEOF
module pagecache
#include <alloca.h>
#define vinix_stack_alloc alloca
const page_size = u64($1)
const higher_half = u64(0)
VEOF
cat > "$tmp/modules/memory/memory.v" <<VEOF
@[has_globals]
module memory
import sync
const host_page = u64($1)
VEOF
cat >> "$tmp/modules/memory/memory.v" <<'VEOF'
fn C.aligned_alloc(alignment usize, size usize) voidptr
__global (pub packed_left int = -1 pub pmm_left int = -1 pub live_pmm int
    pmm_refs map[u64]u32 pmm_mutex sync.Mutex)
pub fn pmm_alloc_nozero_fallible(pages u64) voidptr {
    pmm_mutex.lock()
    defer { pmm_mutex.unlock() }
    if pmm_left == 0 { return unsafe { nil } }
    if pmm_left > 0 { pmm_left-- }
    live_pmm++
    page := C.aligned_alloc(usize(host_page), usize(pages * host_page))
    pmm_refs[u64(page)] = 1
    return page
}
pub fn pmm_retain(physical voidptr, _pages u64) bool {
    pmm_mutex.lock()
    defer { pmm_mutex.unlock() }
    count := pmm_refs[u64(physical)] or { return false }
    pmm_refs[u64(physical)] = count + 1
    return true
}
pub fn pmm_refcount(physical voidptr) u32 {
    pmm_mutex.lock()
    defer { pmm_mutex.unlock() }
    return pmm_refs[u64(physical)] or { u32(0) }
}
pub fn pmm_free(physical voidptr, _pages u64) {
    pmm_mutex.lock()
    defer { pmm_mutex.unlock() }
    count := pmm_refs[u64(physical)] or { panic('pmm_free of a page not allocated') }
    if count > 1 {
        pmm_refs[u64(physical)] = count - 1
        return
    }
    pmm_refs.delete(u64(physical))
    live_pmm--
    unsafe { free(physical) }
}
pub fn malloc_packed_fallible(bytes u64) voidptr {
    if packed_left == 0 { return unsafe { nil } }
    if packed_left > 0 { packed_left-- }
    return unsafe { calloc(usize(bytes), 1) }
}
pub fn register_reclaimer(_callback fn (u64) u64) bool { return true }
pub fn register_reclaimable(_callback fn () u64) {}
VEOF
}
cat > "$tmp/modules/katomic/katomic.v" <<'VEOF'
module katomic
pub fn load[T](value &T) T { return unsafe { *value } }
pub fn store[T](mut value T, new T) { unsafe { *value = new } }
pub fn inc[T](mut value T) T { unsafe { *value = *value + 1 } return unsafe { *value } }
VEOF
cat > "$tmp/modules/klock/klock.v" <<'VEOF'
module klock
import sync
pub struct Lock { mut: mutex sync.Mutex }
pub fn (mut l Lock) acquire() { l.mutex.lock() }
pub fn (mut l Lock) release() { l.mutex.unlock() }
pub fn (mut l Lock) test_and_acquire() bool { return l.mutex.try_lock() }
VEOF
cat > "$tmp/modules/errno/errno.v" <<'VEOF'
@[has_globals]
module errno
pub const eio = 5
pub const enomem = 12
pub const ebusy = 16
pub const einval = 22
__global (last_error int)
pub fn set(value int) { last_error = value }
pub fn get() int { return last_error }
VEOF
for page in 4096 16384; do
    echo "== $page-byte pages"
    write_page_fixtures "$page"
    VMODULES="$tmp/modules" "$v" -enable-globals -gc none test "$tmp/modules/pagecache"
done
