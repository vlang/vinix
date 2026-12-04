// SPDX-License-Identifier: GPL-2.0-only
// Device barriers include a hardware fence and a compiler memory clobber.
// x86-64 has SSE2 unconditionally. DMA fences are deliberately stronger than
// Linux's compiler-only coherent-x86 DMA barriers. Posted PCI writes still
// require the driver's device readback when a flush, not ordering, is needed.
module linuxkpi

#include "linuxkpi_barrier_native.h"

@[export: 'vinix_linuxkpi_mb']
fn device_mb() {
	$if amd64 {
		asm volatile amd64 {
			mfence
			; ; ; memory
		}
	} $else $if arm64 {
		asm volatile aarch64 {
			dsb 15
			; ; ; memory
		} // SY
	} $else {
		$compile_error('LinuxKPI device barriers require a supported architecture')
	}
}

@[export: 'vinix_linuxkpi_rmb']
fn device_rmb() {
	$if amd64 {
		asm volatile amd64 {
			lfence
			; ; ; memory
		}
	} $else $if arm64 {
		asm volatile aarch64 {
			dsb 13
			; ; ; memory
		} // LD, full system
	} $else {
		$compile_error('LinuxKPI device barriers require a supported architecture')
	}
}

@[export: 'vinix_linuxkpi_wmb']
fn device_wmb() {
	$if amd64 {
		asm volatile amd64 {
			sfence
			; ; ; memory
		}
	} $else $if arm64 {
		asm volatile aarch64 {
			dsb 14
			; ; ; memory
		} // ST, full system
	} $else {
		$compile_error('LinuxKPI device barriers require a supported architecture')
	}
}

@[export: 'vinix_linuxkpi_dma_mb']
fn device_dma_mb() {
	$if amd64 {
		asm volatile amd64 {
			mfence
			; ; ; memory
		}
	} $else $if arm64 {
		asm volatile aarch64 {
			dmb 3
			; ; ; memory
		} // OSH
	} $else {
		$compile_error('LinuxKPI DMA barriers require a supported architecture')
	}
}

@[export: 'vinix_linuxkpi_dma_rmb']
fn device_dma_rmb() {
	$if amd64 {
		asm volatile amd64 {
			lfence
			; ; ; memory
		}
	} $else $if arm64 {
		asm volatile aarch64 {
			dmb 1
			; ; ; memory
		} // OSHLD
	} $else {
		$compile_error('LinuxKPI DMA barriers require a supported architecture')
	}
}

@[export: 'vinix_linuxkpi_dma_wmb']
fn device_dma_wmb() {
	$if amd64 {
		asm volatile amd64 {
			sfence
			; ; ; memory
		}
	} $else $if arm64 {
		asm volatile aarch64 {
			dmb 2
			; ; ; memory
		} // OSHST
	} $else {
		$compile_error('LinuxKPI DMA barriers require a supported architecture')
	}
}
