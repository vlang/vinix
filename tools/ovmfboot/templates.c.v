// SPDX-License-Identifier: GPL-2.0-or-later
module ovmfboot

import crypto.rand
import crypto.sha256
import os

#include <sys/file.h>

fn C.flock(int, int) int
fn C.readlinkat(int, &char, voidptr, uint) int
fn C.renameat(int, &char, int, &char) int
fn C.symlinkat(&char, int, &char) int

const template_link_name = 'boot-vars.fd'
const template_prefix = 'vars-'
const template_suffix = '.fd'

pub struct BootTemplate {
pub:
	format      int = 1
	sha256      string
	default_esp string
	name        string
}

pub struct TemplateSelection {
pub:
	format          int = 1
	selected        BootTemplate
	previous_sha256 string
}

struct TemplateBank {
	fd     int
	path   string
	device u64
	inode  u64
}

struct TemplateLink {
	digest string
	device u64
	inode  u64
}

pub struct TemplatePromotion {
	bank_path   string
	bank_device u64
	bank_inode  u64
	source      TemplateLink
pub:
	review PromotionReview
}

fn valid_template_sha(sha string) bool {
	return sha.len == 64 && sha.bytes().all((it >= `0` && it <= `9`) || (it >= `a` && it <= `f`))
}

fn template_name(sha string) string {
	return template_prefix + sha + template_suffix
}

fn (bank TemplateBank) check_name() ! {
	mut info := C.stat{}
	if C.fstatat(C.AT_FDCWD, bank.path.str, &info, C.AT_SYMLINK_NOFOLLOW) != 0
		|| info.st_mode & 0o177777 != 0o040700 || info.st_uid != u32(C.geteuid())
		|| u64(info.st_dev) != bank.device || u64(info.st_ino) != bank.inode {
		return error('firmware template directory changed')
	}
}

fn open_template_bank(path string, lock_kind int) !TemplateBank {
	if path == '' || path.contains('\x00') { return error('expected a private firmware template directory') }
	absolute := os.abs_path(path)
	fd := C.open(absolute.str, C.O_RDONLY | C.O_DIRECTORY | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 { return error('cannot open firmware template directory: ${os.last_error()}') }
	mut opened := false
	defer { if !opened { C.close(fd) } }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_mode & 0o177777 != 0o040700
		|| info.st_uid != u32(C.geteuid()) {
		return error('firmware template directory must be mode 0700 and owned by the caller')
	}
	if C.flock(fd, lock_kind | C.LOCK_NB) != 0 {
		return error('cannot lock firmware template directory: ${os.last_error()}')
	}
	bank := TemplateBank{fd, absolute, u64(info.st_dev), u64(info.st_ino)}
	bank.check_name()!
	opened = true
	return bank
}

fn (bank TemplateBank) read_link() !TemplateLink {
	mut info := C.stat{}
	if C.fstatat(bank.fd, template_link_name.str, &info, C.AT_SYMLINK_NOFOLLOW) != 0 {
		if C.errno == C.ENOENT { return TemplateLink{} }
		return error('cannot inspect firmware template selection: ${os.last_error()}')
	}
	if info.st_mode & 0o170000 != 0o120000 || info.st_uid != u32(C.geteuid()) || info.st_nlink != 1 {
		return error('boot-vars.fd must be a firmware template link owned by the caller')
	}
	mut buffer := [96]u8{}
	count := C.readlinkat(bank.fd, template_link_name.str, unsafe { &buffer[0] }, uint(buffer.len))
	prefix_length := template_prefix.len
	if count != prefix_length + 64 + template_suffix.len {
		return error('invalid firmware template link target')
	}
	target := unsafe { tos(&buffer[0], count).clone() }
	digest := target[prefix_length..prefix_length + 64]
	if template_name(digest) != target || !valid_template_sha(digest) {
		return error('invalid firmware template link target')
	}
	return TemplateLink{digest.clone(), u64(info.st_dev), u64(info.st_ino)}
}

fn (bank TemplateBank) read_retained(name string, sha string) ![]u8 {
	fd := C.openat(bank.fd, name.str, C.O_RDONLY | C.O_NOFOLLOW | C.O_NONBLOCK | C.O_CLOEXEC)
	if fd < 0 { return error('cannot open retained firmware template: ${os.last_error()}') }
	defer { C.close(fd) }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || info.st_mode & 0o177777 != 0o100400
		|| info.st_uid != u32(C.geteuid()) || info.st_nlink != 1 {
		return error('retained firmware template must be a private read-only regular file')
	}
	data := read_image_fd(fd)!
	if sha256.hexhash(data.bytestr()) != sha { return error('retained firmware template SHA-256 differs') }
	return data
}

fn (bank TemplateBank) retain(name string, sha string, data []u8) ! {
	mut info := C.stat{}
	if C.fstatat(bank.fd, name.str, &info, C.AT_SYMLINK_NOFOLLOW) == 0 {
		bank.read_retained(name, sha)!
		return
	}
	if C.errno != C.ENOENT { return os.error_posix() }
	publish_at(bank.fd, name, data, 0o400, os.join_path(bank.path, name))!
}

fn (bank TemplateBank) switch_link(previous TemplateLink, name string) ! {
	temp := '.vinix-template-' + rand.bytes(16)!.hex()
	if C.symlinkat(name.str, bank.fd, temp.str) != 0 {
		return error('cannot create firmware template link: ${os.last_error()}')
	}
	mut renamed := false
	defer { if !renamed { C.unlinkat(bank.fd, temp.str, 0) } }
	if bank.read_link()! != previous { return error('firmware template selection changed') }
	bank.check_name()!
	if C.renameat(bank.fd, temp.str, bank.fd, template_link_name.str) != 0 {
		return error('cannot select firmware template: ${os.last_error()}')
	}
	renamed = true
	flush(bank.fd) or { return error('selected firmware template but directory flush failed: ${err.msg()}') }
}

fn (bank TemplateBank) select_bytes(previous TemplateLink, data []u8, sha string, esp string) !TemplateSelection {
	name := template_name(sha)
	bank.retain(name, sha, data)!
	if previous.digest != sha { bank.switch_link(previous, name)! }
	return TemplateSelection{
		selected: BootTemplate{sha256: sha, default_esp: esp, name: name}
		previous_sha256: previous.digest
	}
}

pub fn select_template(path string, expected string, source string, sha string, esp string) !TemplateSelection {
	if (expected != 'none' && !valid_template_sha(expected)) || !valid_template_sha(sha) {
		return error('expected a lowercase SHA-256 for each firmware template or none for the initial selection')
	}
	bank := open_template_bank(path, C.LOCK_EX)!
	defer { C.close(bank.fd) }
	previous := bank.read_link()!
	current := if previous.digest == '' { 'none' } else { previous.digest }
	if current != expected { return error('firmware template selection differs from the expected SHA-256') }
	data := read_image(source)!
	if sha256.hexhash(data.bytestr()) != sha { return error('source firmware template SHA-256 differs') }
	boot_esp := default_esp(read_variables(data)!)!
	if boot_esp != normalize_uuid(esp)! { return error('first BootOrder entry names a different EFI partition') }
	return bank.select_bytes(previous, data, sha, boot_esp)
}

fn (bank TemplateBank) selected(link TemplateLink) !(BootTemplate, []u8) {
	if link.digest == '' { return error('no firmware template selected') }
	name := template_name(link.digest)
	data := bank.read_retained(name, link.digest)!
	esp := default_esp(read_variables(data)!)!
	if bank.read_link()! != link { return error('firmware template selection changed') }
	bank.check_name()!
	return BootTemplate{sha256: link.digest, default_esp: esp, name: name}, data
}

pub fn selected_template(path string) !BootTemplate {
	bank := open_template_bank(path, C.LOCK_SH)!
	defer { C.close(bank.fd) }
	selected, _ := bank.selected(bank.read_link()!)!
	return selected
}

pub fn prepare_template(path string, expected string, output string) ! {
	if !valid_template_sha(expected) { return error('expected a lowercase firmware template SHA-256') }
	bank := open_template_bank(path, C.LOCK_SH)!
	defer { C.close(bank.fd) }
	link := bank.read_link()!
	if link.digest != expected { return error('firmware template selection differs from the expected SHA-256') }
	_, data := bank.selected(link)!
	publish(output, data)!
}

pub fn begin_template_promotion(path string, expected string, fingerprint string, current string,
	next string) !TemplatePromotion {
	if !valid_template_sha(expected) { return error('expected a lowercase firmware template SHA-256') }
	bank := open_template_bank(path, C.LOCK_SH)!
	defer { C.close(bank.fd) }
	link := bank.read_link()!
	if link.digest != expected { return error('firmware template selection differs from the expected SHA-256') }
	_, data := bank.selected(link)!
	plan := approved_promotion(data, fingerprint, current, next)!
	return TemplatePromotion{
		bank_path: bank.path
		bank_device: bank.device
		bank_inode: bank.inode
		source: link
		review: plan.review
	}
}

pub fn (pending TemplatePromotion) commit() !(StagedPromotion, TemplateSelection) {
	bank := open_template_bank(pending.bank_path, C.LOCK_EX)!
	defer { C.close(bank.fd) }
	previous := bank.read_link()!
	if bank.device != pending.bank_device || bank.inode != pending.bank_inode || previous != pending.source {
		return error('firmware template selection changed during health observation')
	}
	_, mut data := bank.selected(previous)!
	selection := pending.review.selection
	plan := approved_promotion(data, pending.review.fingerprint, selection.current_esp, selection.next_esp)!
	staged := apply_promotion(mut data, plan)
	selected := bank.select_bytes(previous, data, staged.sha256, selection.next_esp)!
	return staged, selected
}
