// Original independent public ABI checks; native layouts remain compiler checks.
module abifixture

#include <abi-fixture-native-abi.h>

@[export: 'main']
pub fn run() i32 {
	return if usize(C.VINIX_HV_GET_API_VERSION) != 0x48560000
		|| usize(C.VINIX_HV_CREATE_VM) != 0x48560001
		|| usize(C.VINIX_HV_RUN) != 0x48560006
		|| usize(C.VINIX_HV_GET_CAPABILITIES) != 0x48560008
		|| usize(C.VINIX_HV_QUEUE_INTERRUPT) != 0x48560009
		|| u32(C.VINIX_HV_CAP_EXTERNAL_INTERRUPT) != 1
		|| u32(C.VINIX_HV_EXIT_INTERRUPT_WINDOW) != 7 { i32(1) } else { i32(0) }
}
