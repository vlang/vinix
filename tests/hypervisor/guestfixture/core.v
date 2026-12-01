// Independent public hypervisor ABI fixture; physical VMX remains conditional.
@[has_globals]
module guestfixture

#include <hypervisor-guest-native-abi.h>
@[typedef]
struct C.FILE {}
@[c_extern]
__global C.stdout &C.FILE
struct C.vinix_hv_create { memory_size u64 }
struct C.vinix_hv_registers { rax u64 rdx u64 }
struct C.vinix_hv_entry { rip u64 rsp u64 rflags u64 }
struct C.vinix_hv_exit { reason u32 instruction_length u32 qualification u64 }
fn C.open(&char, i32, ...) i32
fn C.ioctl(i32, usize, ...) i32
fn C.pwrite(i32, voidptr, usize, isize) isize
fn C.read(i32, voidptr, usize) isize
fn C.close(i32) i32
fn C.memcpy(voidptr, voidptr, usize) voidptr
fn C.memcmp(voidptr, voidptr, usize) i32
fn C.setvbuf(&C.FILE, &char, i32, usize) i32
fn C.fflush(&C.FILE) i32
fn C.printf(&char, ...) i32
fn C.puts(&char) i32
fn C.__errno_location() &i32
fn C._exit(i32)
fn C.pause() i32

fn check(condition bool, original_line i32) {
	if !condition {
		unsafe { C.printf(c'HYPERVISOR FAIL: line %d errno %d\n', original_line, *C.__errno_location()) }
		C.fflush(C.stdout)
		C._exit(1)
	}
}

fn run_to_guest_exit(fd i32, mut exit C.vinix_hv_exit, line i32) {
	unsafe {
		for _ in 0 .. 100 {
			check(C.ioctl(fd, usize(C.VINIX_HV_RUN), exit) == 0, line)
			if exit.reason != C.VINIX_HV_EXIT_EXTERNAL_INTERRUPT {
				return
			}
		}
		check(false, line)
	}
}

// Keep the new scenario separate from the original fixture's numbered checks.
fn check_irq(condition bool, line i32) {
	check(condition, line)
}

fn exercise_interrupt() {
	unsafe {
		fd := C.open(c'/dev/hypervisor', C.O_RDWR)
		mut create := C.vinix_hv_create{memory_size: 0x4000}
		check_irq(fd >= 0 && C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM), &create) == 0, 71)
		// mov dx, 0xe9; mov al, 0x20; sti; inc ax; hlt
		program := [u8(0xba), 0xe9, 0, 0xb0, 0x20, 0xfb, 0x40, 0xf4]!
		// out dx, al; iret
		handler := [u8(0xee), 0xcf]!
		// Vector 0x31 selects segment 0 and offset 0x1800.
		ivt := [u8(0), 0x18, 0, 0]!
		check_irq(C.pwrite(fd, &program[0], program.len, 0x1000) == program.len, 78)
		check_irq(C.pwrite(fd, &handler[0], handler.len, 0x1800) == handler.len, 79)
		check_irq(C.pwrite(fd, &ivt[0], ivt.len, 0x31 * 4) == ivt.len, 80)
		mut entry := C.vinix_hv_entry{rip: 0x1000, rsp: 0x3000, rflags: 2}
		check_irq(C.ioctl(fd, usize(C.VINIX_HV_SET_ENTRY), &entry) == 0, 82)
		mut vector := u32(0x31)
		check_irq(C.ioctl(fd, usize(C.VINIX_HV_QUEUE_INTERRUPT), &vector) == 0, 84)
		mut exit := C.vinix_hv_exit{}
		run_to_guest_exit(fd, mut exit, 86)
		check_irq(exit.reason == C.VINIX_HV_EXIT_INTERRUPT_WINDOW, 87)
		check_irq(C.ioctl(fd, usize(C.VINIX_HV_GET_ENTRY), &entry) == 0 && entry.rip == 0x1007, 88)
		run_to_guest_exit(fd, mut exit, 89)
		check_irq(exit.reason == C.VINIX_HV_EXIT_IO && u16(exit.qualification >> 16) == 0xe9, 90)
		mut registers := C.vinix_hv_registers{}
		check_irq(C.ioctl(fd, usize(C.VINIX_HV_GET_REGISTERS), &registers) == 0 && u8(registers.rax) == 0x21, 92)
		check_irq(C.ioctl(fd, usize(C.VINIX_HV_ADVANCE_RIP), &exit.instruction_length) == 0, 93)
		run_to_guest_exit(fd, mut exit, 94)
		check_irq(exit.reason == C.VINIX_HV_EXIT_HLT, 95)

		// mov ax, 0x300; mov ss, ax; nop; hlt. With SS base 0x3000,
		// SP 0x3000 makes the IRQ frame fault outside RAM. SP 0x800 fits.
		stack_setup := [u8(0xb8), 0, 3, 0x8e, 0xd0, 0x90, 0xf4]!
		check_irq(C.pwrite(fd, &stack_setup[0], stack_setup.len, 0x1100) == stack_setup.len, 100)
		entry = C.vinix_hv_entry{rip: 0x1100, rsp: 0x3000, rflags: 0x202}
		check_irq(C.ioctl(fd, usize(C.VINIX_HV_SET_ENTRY), &entry) == 0, 102)
		run_to_guest_exit(fd, mut exit, 103)
		check_irq(exit.reason == C.VINIX_HV_EXIT_HLT, 104)
		entry.rip = 0x1007
		check_irq(C.ioctl(fd, usize(C.VINIX_HV_SET_ENTRY), &entry) == 0, 106)
		check_irq(C.ioctl(fd, usize(C.VINIX_HV_QUEUE_INTERRUPT), &vector) == 0, 107)
		run_to_guest_exit(fd, mut exit, 108)
		check_irq(exit.reason == 48, 109) // EPT violation.
		check_irq(C.ioctl(fd, usize(C.VINIX_HV_QUEUE_INTERRUPT), &vector) == -1 && *C.__errno_location() == C.EBUSY, 110)
		entry.rsp = 0x800
		check_irq(C.ioctl(fd, usize(C.VINIX_HV_SET_ENTRY), &entry) == 0, 112)
		run_to_guest_exit(fd, mut exit, 113)
		check_irq(exit.reason == C.VINIX_HV_EXIT_IO && u16(exit.qualification >> 16) == 0xe9, 114)
		check_irq(C.ioctl(fd, usize(C.VINIX_HV_ADVANCE_RIP), &exit.instruction_length) == 0, 115)
		run_to_guest_exit(fd, mut exit, 116)
		check_irq(exit.reason == C.VINIX_HV_EXIT_HLT && C.close(fd) == 0, 117)
		C.puts(c'HYPERVISOR INTERRUPT EXECUTION PASS: STI shadow, one delivery, interrupted vectoring retry')
	}
}

@[export: 'main']
pub fn run() i32 {
	unsafe {
		C.setvbuf(C.stdout, nil, C._IONBF, 0)
		mut fd := C.open(c'/dev/hypervisor', C.O_RDWR)
		if fd < 0 {
			check(*C.__errno_location() == C.ENOENT || *C.__errno_location() == C.ENODEV, 22)
			C.puts(c'HYPERVISOR UNAVAILABLE: device absent; VM entry was not exercised')
		} else {
			mut interrupt_capable := false
			for iteration := u32(0); iteration < 5; iteration++ {
				if iteration != 0 { fd = C.open(c'/dev/hypervisor', C.O_RDWR) }
				check(fd >= 0 && C.ioctl(fd, usize(C.VINIX_HV_GET_API_VERSION), nil) == C.VINIX_HV_API_VERSION, 29)
				mut create := C.vinix_hv_create{memory_size: 0x10000}
				check(C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM), &create) == 0, 31)
				code := [u8(0xba), 0xe9, 0, 0xb0, 0x56, 0xee, 0xf4]!
				check(C.pwrite(fd, &code[0], 7, 0x1000) == 7, 34)
				mut seed := [15]u64{}
				for i := u32(0); i < 15; i++ { seed[i] = u64(0x1234567800000000) | u64(i + iteration) }
				mut expected := C.vinix_hv_registers{}
				mut actual := C.vinix_hv_registers{}
				C.memcpy(&expected, &seed[0], sizeof(C.vinix_hv_registers))
				check(C.ioctl(fd, usize(C.VINIX_HV_SET_REGISTERS), &expected) == 0, 39)
				mut entry := C.vinix_hv_entry{rip: 0x1000, rsp: 0x8000, rflags: 2}
				check(C.ioctl(fd, usize(C.VINIX_HV_SET_ENTRY), &entry) == 0, 41)
				mut exit := C.vinix_hv_exit{}
				check(C.ioctl(fd, usize(C.VINIX_HV_RUN), &exit) == 0, 43)
				check(exit.reason == C.VINIX_HV_EXIT_IO && exit.instruction_length == 1, 44)
				check(u16(exit.qualification >> 16) == 0xe9, 45)
				expected.rax = (expected.rax & ~u64(0xff)) | 0x56
				expected.rdx = (expected.rdx & ~u64(0xffff)) | 0xe9
				check(C.ioctl(fd, usize(C.VINIX_HV_GET_REGISTERS), &actual) == 0, 48)
				check(C.memcmp(&actual, &expected, sizeof(C.vinix_hv_registers)) == 0, 49)
				check(C.ioctl(fd, usize(C.VINIX_HV_ADVANCE_RIP), &exit.instruction_length) == 0, 50)
				check(C.ioctl(fd, usize(C.VINIX_HV_RUN), &exit) == 0 && exit.reason == C.VINIX_HV_EXIT_HLT, 51)
				if iteration == 0 {
					capabilities := C.ioctl(fd, usize(C.VINIX_HV_GET_CAPABILITIES), nil)
					interrupt_capable = capabilities >= 0 && capabilities & C.VINIX_HV_CAP_EXTERNAL_INTERRUPT != 0
				}
				check(C.close(fd) == 0, 52)
			}
			C.puts(c'HYPERVISOR EXECUTION PASS: five guests, IO/HLT exits and all GPRs')
			if interrupt_capable {
				exercise_interrupt()
			}
		}
		fd = C.open(c'/proc/meminfo', C.O_RDONLY)
		mut memory := [128]char{}
		check(fd >= 0 && C.read(fd, &memory[0], 128) > 0 && C.close(fd) == 0, 59)
		C.puts(c'HYPERVISOR GUEST PASS')
		for { C.pause() }
		return 0
	}
}
