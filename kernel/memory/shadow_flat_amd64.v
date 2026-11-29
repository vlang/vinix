module memory

// amd64 shadows keep their 4 KiB tables; see shadow_flat_arm64.v.
pub fn (pagemap &Pagemap) flat_active() bool {
	return false
}

fn (mut pagemap Pagemap) flat_free() {}

fn (pagemap &Pagemap) flat_bytes() u64 {
	return 0
}
