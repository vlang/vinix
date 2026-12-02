// SPDX-License-Identifier: GPL-2.0-or-later
module boottools

import cachecli
import compress.gzip
import crypto.rand
import crypto.sha256
import encoding.hex
import hosttest
import math.big
import os
import strconv
import time

const pixel_partition_size = 0x04000000
const android_page = 4096
const avb_footer_size = 64
const avb_header_size = 256

fn pack_arm64_image(loader []u8, loader_end u64, kernel []u8, initramfs []u8, cmdline string, stamp u64) ![]u8 {
	if loader.len < 64 || loader[56..60].bytestr() != 'ARM\x64' {
		return error('expected a Linux arm64 Image loader')
	}
	if kernel.len < 64 || kernel[4] != 2 || kernel[5] != 1 || word(kernel, 18, 2, true)! != 183 {
		return error('expected a little-endian AArch64 kernel ELF')
	}
	if initramfs.len == 0 {
		return error('the Vinix initramfs is empty')
	}
	if cmdline.contains('\x00') {
		return error('kernel command line contains a NUL byte')
	}
	mut image := pack(loader, loader_end, kernel, initramfs, cmdline, 0, stamp)!
	put(mut image, 16, u64(image.len), 8, true)
	return image
}

fn ustar_header(name string, size int, kind u8) []u8 {
	mut header := []u8{len: 512}
	copy(mut header, name.bytes())
	copy(mut header[100..], '0000755'.bytes())
	copy(mut header[124..], '${size:011o}'.bytes())
	header[156] = kind
	copy(mut header[257..], 'ustar\x0000'.bytes())
	copy(mut header[148..], '        '.bytes())
	mut checksum := 0
	for value in header {
		checksum += int(value)
	}
	copy(mut header[148..], '${checksum:06o}\x00 '.bytes())
	return header
}

fn fdt_initramfs(init []u8) ![]u8 {
	mut archive := ustar_header('sbin/', 0, `5`)
	archive << ustar_header('sbin/init', init.len, `0`)
	archive << init
	archive << []u8{len: (512 - init.len % 512) % 512 + 1024}
	return gzip.compress(archive)
}

fn android_boot_v4(image []u8) ![]u8 {
	// A valid empty Android ramdisk for ABL. The Vinix root is in Image.
	mut newc := '070701' + '00000000'.repeat(11) + '0000000b00000000TRAILER!!!\x00'
	newc += '\x00'.repeat((4 - newc.len % 4) % 4)
	ramdisk := gzip.compress(newc.bytes())!
	ramdisk_at := android_page + int(align(u64(image.len), android_page)!)
	length := ramdisk_at + int(align(u64(ramdisk.len), android_page)!)
	// Match the maximum boot payload supported by AOSP's add_hash_footer.
	if length > pixel_partition_size - 64 * 1024 - android_page {
		return error('Image exceeds the Pixel 6a boot partition. Use a smaller or gzip-compressed Vinix initramfs.')
	}
	mut boot := []u8{len: length}
	copy(mut boot, 'ANDROID!'.bytes())
	put(mut boot, 8, u64(image.len), 4, true)
	put(mut boot, 12, u64(ramdisk.len), 4, true)
	put(mut boot, 16, (u64(12) << 25) | (u64(22) << 4) | 7, 4, true) // Android 12.0.0, 2022-07
	put(mut boot, 20, 1584, 4, true)
	put(mut boot, 40, 4, 4, true)
	copy(mut boot[44..], 'console=null'.bytes())
	copy(mut boot[android_page..], image)
	copy(mut boot[ramdisk_at..], ramdisk)
	return boot
}

fn rsa_key_blob(modulus []u8) ![]u8 {
	if modulus.len != 256 || modulus[0] < 0x80 || modulus.last() & 1 == 0 {
		return error('AVB requires a 2048-bit RSA key')
	}
	n := big.integer_from_bytes(modulus)
	word_base := big.one_int.left_shift(32)
	inverse, _ := (word_base - n.mod_inverse(word_base)!).bytes()
	r_squared := big.one_int.left_shift(4096) % n
	rr, _ := r_squared.bytes()
	mut blob := []u8{len: 520}
	put(mut blob, 0, 2048, 4, false)
	copy(mut blob[8 - inverse.len..], inverse)
	copy(mut blob[8..], modulus)
	copy(mut blob[blob.len - rr.len..], rr)
	return blob
}

fn avb_signed_boot(boot []u8, key string, work string) ![]u8 {
	env := os.environ()
	modulus_text := hosttest.command(['openssl', 'rsa', '-in', key, '-noout', '-modulus'],
		'', 20, env)!.stdout.trim_space()
	if !modulus_text.starts_with('Modulus=') {
		return error('could not read the RSA modulus')
	}
	modulus := hex.decode(modulus_text.all_after('Modulus='))!
	public_key := rsa_key_blob(modulus)!

	salt := rand.bytes(32)!
	mut boot_hash := sha256.new()
	boot_hash.write(salt)!
	boot_hash.write(boot)!
	digest := boot_hash.sum([]u8{})

	// AvbHashDescriptor. The fixed header is followed by partition name,
	// salt, digest and padding to 8 bytes.
	mut descriptor := []u8{len: 200}
	put(mut descriptor, 0, 2, 8, false)
	put(mut descriptor, 8, u64(descriptor.len - 16), 8, false)
	put(mut descriptor, 16, u64(boot.len), 8, false)
	copy(mut descriptor[24..], 'sha256'.bytes())
	put(mut descriptor, 56, 4, 4, false)
	put(mut descriptor, 60, u64(salt.len), 4, false)
	put(mut descriptor, 64, u64(digest.len), 4, false)
	copy(mut descriptor[132..], 'boot'.bytes())
	copy(mut descriptor[136..], salt)
	copy(mut descriptor[168..], digest)

	aux_size := int(align(u64(descriptor.len + public_key.len), 64)!)
	mut signed := []u8{len: avb_header_size + aux_size}
	copy(mut signed, 'AVB0'.bytes())
	put(mut signed, 4, 1, 4, false)
	put(mut signed, 12, 320, 8, false)
	put(mut signed, 20, u64(aux_size), 8, false)
	put(mut signed, 28, 1, 4, false) // SHA256_RSA2048
	put(mut signed, 40, 32, 8, false)
	put(mut signed, 48, 32, 8, false)
	put(mut signed, 56, 256, 8, false)
	put(mut signed, 64, u64(descriptor.len), 8, false)
	put(mut signed, 72, u64(public_key.len), 8, false)
	put(mut signed, 80, u64(descriptor.len + public_key.len), 8, false)
	put(mut signed, 104, u64(descriptor.len), 8, false)
	copy(mut signed[128..], 'vinix pixel6a'.bytes())
	copy(mut signed[avb_header_size..], descriptor)
	copy(mut signed[avb_header_size + descriptor.len..], public_key)

	to_sign := os.join_path(work, 'vbmeta-to-sign')
	signature_path := os.join_path(work, 'vbmeta-signature')
	os.write_file_array(to_sign, signed)!
	hosttest.command(['openssl', 'dgst', '-sha256', '-sign', key, '-out', signature_path, to_sign],
		'', 20, env)!
	signature := os.read_bytes(signature_path)!
	hash := sha256.sum(signed)
	recovered, _ := big.integer_from_bytes(signature).mod_pow(65537,
		big.integer_from_bytes(modulus)).bytes()
	// Positive integer conversion removes the leading zero of EMSA-PKCS1-v1_5.
	prefix := hex.decode('003031300d060960864801650304020105000420')!
	if signature.len != 256 || recovered.len != 255 || recovered[0] != 1
		|| !recovered[1..203].all(it == 255) || recovered[203..223] != prefix
		|| recovered[223..] != hash {
		return error('AVB signing requires a SHA256 RSA key with exponent 65537')
	}

	mut result := []u8{len: pixel_partition_size}
	copy(mut result, boot)
	at := boot.len
	copy(mut result[at..], signed[..avb_header_size])
	copy(mut result[at + avb_header_size..], hash)
	copy(mut result[at + avb_header_size + 32..], signature)
	copy(mut result[at + avb_header_size + 320..], signed[avb_header_size..])
	mut footer := unsafe { result[result.len - avb_footer_size..] }
	copy(mut footer, 'AVBf'.bytes())
	put(mut footer, 4, 1, 4, false)
	put(mut footer, 12, u64(boot.len), 8, false)
	put(mut footer, 20, u64(at), 8, false)
	put(mut footer, 28, u64(avb_header_size + 320 + aux_size), 8, false)
	return result
}

pub fn pixel_cli(argv []string) ! {
	args := cachecli.arguments(argv, ['--kernel', '--initramfs', '--output', '--build-dir', '--key',
		'--cmdline', '--build-time'], []string{}, ['--raw'], 0, 0,
		'usage: pixel6a --kernel ELF --output FILE [--initramfs TAR[.gz]] [--raw] [--key PEM] [--build-dir DIR] [--cmdline TEXT] [--build-time SECONDS]')!
	output := path_value(args.required('--output')!)
	build := path_value(args.value('--build-dir', here() + '/build'))
	kernel_path := path_value(args.required('--kernel')!)
	initramfs_path := args.value('--initramfs', '')
	if '--raw' !in args.options {
		kernel_size := os.stat(kernel_path)!.size
		initramfs_size := if initramfs_path == '' { u64(0) } else { os.stat(initramfs_path)!.size }
		if kernel_size >= pixel_partition_size || initramfs_size >= pixel_partition_size - kernel_size {
			return error('Kernel and initramfs exceed the Pixel 6a boot partition')
		}
	}
	kernel := os.read_bytes(kernel_path)!
	initramfs := if initramfs_path != '' {
		os.read_bytes(initramfs_path)!
	} else {
		fdt_initramfs(os.read_bytes(os.join_path(build, 'vinix-fdt-init'))!)!
	}
	stamp := strconv.parse_uint(args.value('--build-time', time.now().unix().str()), 10, 64)!
	loader := os.read_bytes(os.join_path(build, 'vinix-fdt-loader.bin'))!
	elf := os.read_bytes(os.join_path(build, 'vinix-fdt-loader.elf'))!
	end := elf_symbol(elf, 'loader_end')!
	image := pack_arm64_image(loader, end, kernel, initramfs, args.value('--cmdline', ''), stamp)!
	if '--raw' in args.options {
		os.write_file_array(output, image)!
		return
	}
	boot := android_boot_v4(image)!
	work := hosttest.work_dir('', 'vinix-bluejay-sign-')!
	defer { hosttest.remove_work_dir(work) or { eprintln(err) } }
	mut key := args.value('--key', '')
	if key == '' {
		key = os.join_path(work, 'test-key.pem')
		hosttest.command(['openssl', 'genpkey', '-algorithm', 'RSA', '-pkeyopt', 'rsa_keygen_bits:2048',
			'-out', key], '', 30, os.environ())!
	} else {
		key = path_value(key)
	}
	os.write_file_array(output, avb_signed_boot(boot, key, work)!)!
}
