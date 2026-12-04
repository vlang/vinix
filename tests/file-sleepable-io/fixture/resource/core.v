// SPDX-License-Identifier: GPL-2.0-or-later
module resource

pub interface Resource {
mut:
	read(handle voidptr, buf voidptr, loc u64, count u64) ?i64
	write(handle voidptr, buf voidptr, loc u64, count u64) ?i64
}

pub struct AppendResult {
pub:
	written i64
	end     u64
}

// Boundary adapters expose the helper's append/sync callback context. Their
// underlying filesystem implementations are outside this focused fixture.
pub fn append_write(mut res Resource, handle voidptr, buf voidptr, count u64, _limit u64) ?AppendResult {
	written := res.write(handle, buf, 0, count)?
	return AppendResult{ written: written, end: u64(written) }
}

pub fn sync_resource(mut res Resource, handle voidptr) ? {
	res.read(handle, unsafe { nil }, 0, 0)?
}
