// SPDX-License-Identifier: GPL-2.0-or-later
module airdrop

import encoding.binary
import os
import time

const offer_size = 8 + name_limit
const approval_ms = 90000
const visible_ms = 300000
const offer_record = u8(1)
const decision_record = u8(2)
const data_record = u8(3)
const end_record = u8(4)
const receipt_record = u8(5)

pub enum Phase {
	listening
	verify_sender
	verify_receiver
	offer
	waiting
	sending
	receiving
	progress
	finished
	failed
	discovered
}

pub struct Update {
pub:
	phase Phase
	text  string
	code  string
	name  string
	size  u64
	done  u64
	peers []Peer
}

pub struct Job {
pub:
	updates   chan Update
	decisions chan bool
}

pub fn new_job() Job {
	return Job{
		updates:   chan Update{cap: 16}
		decisions: chan bool{cap: 1}
	}
}

fn (job Job) result(msg string) {
	job.updates <- Update{ phase: .failed, text: msg }
}

pub fn discover(job Job) {
	peers := search('255.255.255.255', port, job.decisions) or {
		job.result(err.msg().clone())
		return
	}
	job.updates <- Update{ phase: .discovered, peers: peers }
}

pub fn send(job Job, path string, ip string) {
	send_to(job, path, ip, port) or {
		job.result(err.msg().clone())
		return
	}
	job.updates <- Update{ phase: .finished, text: 'File sent.' }
}

pub fn receive(job Job, folder string) {
	path := receive_on(job, folder, port) or {
		job.result(err.msg().clone())
		return
	}
	job.updates <- Update{ phase: .finished, text: path }
}

fn (job Job) approved(wire Wire) !bool {
	deadline := time.ticks() + approval_ms
	mut decision := false
	for !job.decisions.closed && time.ticks() < deadline {
		if job.decisions.try_pop(mut decision) == .success {
			return decision
		}
		// No application data is expected during a local approval. Early
		// traffic or EOF means the session can no longer be used.
		if poll_socket(wire.fd, C.POLLIN, 80)! {
			return error('The other device ended the request.')
		}
	}
	return false
}

fn (job Job) report_progress(done u64, size u64, last i64) i64 {
	now := time.ticks()
	if now - last >= 200 && job.updates.len < 4 {
		job.updates.try_push(Update{ phase: .progress, size: size, done: done })
		return now
	}
	return last
}

fn send_to(job Job, path string, ip string, port_number u16) ! {
	name := os.base(path)
	defer { unsafe { name.free() } }
	if !valid_filename(name) {
		return error('The file name contains unsupported characters or is too long.')
	}
	file, size := open_source(path)!
	defer { C.close(file) }
	fd := connect(ip, port_number, job.decisions)!
	defer { C.close(fd) }
	protect_pipe(fd)!
	mut wire := Wire{ fd: fd, decisions: job.decisions }
	keys := handshake(wire, true)!
	defer { keys.free() }
	job.updates <- Update{ phase: .verify_sender, code: keys.code.clone() }
	if !job.approved(wire)! {
		return error('The transfer was cancelled before sending.')
	}
	mut outgoing := Record{}
	outgoing.init(keys.sender)!
	defer { outgoing.free() }
	mut incoming := Record{}
	incoming.init(keys.receiver)!
	defer { incoming.free() }
	mut offer := []u8{len: offer_size}
	defer { unsafe { offer.free() } }
	binary.big_endian_put_u64(mut offer, size)
	copy(mut offer[8..], unsafe { name.str.vbytes(name.len) })
	outgoing.write(wire, offer_record, offer)!
	job.updates <- Update{ phase: .waiting }
	mut status := []u8{len: 1}
	defer { unsafe { status.free() } }
	wire.timeout_ms = approval_ms + 5000
	incoming.read(wire, decision_record, mut status)!
	if status[0] != 1 {
		return error('The recipient declined the file.')
	}
	wire.timeout_ms = 20000
	job.updates <- Update{ phase: .sending, size: size }
	mut plaintext := []u8{len: chunk_size}
	defer { unsafe { plaintext.free() } }
	mut last := time.ticks()
	for done := u64(0); done < size; {
		mut block := unsafe { plaintext[..block_length(size - done)] }
		read_file(file, mut block)!
		outgoing.write(wire, data_record, block)!
		done += u64(block.len)
		last = job.report_progress(done, size, last)
	}
	outgoing.write(wire, end_record, status)!
	incoming.read(wire, receipt_record, mut status)!
	if status[0] != 1 {
		return error('The recipient could not save the file.')
	}
}

fn block_length(remaining u64) int {
	return if remaining < chunk_size { int(remaining) } else { chunk_size }
}

fn receive_on(job Job, folder string, port_number u16) !string {
	os.mkdir_all(folder) or { return error('Could not create the receive folder.') }
	dir := C.open(&char(folder.str), C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC)
	if dir < 0 {
		return error('Could not open the receive folder.')
	}
	defer { C.close(dir) }
	listener := socket(C.SOCK_STREAM)!
	defer { C.close(listener) }
	socket_option(listener, C.SO_REUSEADDR)
	bind_socket(listener, port_number)!
	if C.listen(listener, 2) != 0 {
		return error('Could not start receiving.')
	}
	udp := socket(C.SOCK_DGRAM)!
	defer { C.close(udp) }
	bind_socket(udp, port_number)!
	name := device_name()
	defer { unsafe { name.free() } }
	job.updates <- Update{ phase: .listening, name: name.clone() }
	deadline := time.ticks() + visible_ms
	for !job.decisions.closed && time.ticks() < deadline {
		if poll_socket(listener, C.POLLIN, 0)! {
			fd := C.accept(listener, unsafe { nil }, unsafe { nil })
			if fd >= 0 {
				defer { C.close(fd) }
				if C.fcntl(fd, C.F_SETFL, C.O_NONBLOCK) < 0
					|| C.fcntl(fd, C.F_SETFD, C.FD_CLOEXEC) < 0 {
					return error('Could not open the incoming connection.')
				}
				protect_pipe(fd)!
				mut wire := Wire{ fd: fd, decisions: job.decisions, timeout_ms: 2500 }
				keys := handshake(wire, false) or {
					// A probe, stale client, or malformed handshake need not stop discovery.
					continue
				}
				defer { keys.free() }
				return receive_file(job, mut wire, keys, dir, folder)
			}
		}
		if poll_socket(udp, C.POLLIN, 80)! {
			advertise(udp, name)
		}
	}
	return error(if job.decisions.closed { 'Stopped receiving.' } else { 'Receiving timed out.' })
}

fn receive_file(job Job, mut wire Wire, keys SessionKeys, dir int, folder string) !string {
	mut outgoing := Record{}
	outgoing.init(keys.receiver)!
	defer { outgoing.free() }
	mut incoming := Record{}
	incoming.init(keys.sender)!
	defer { incoming.free() }
	job.updates <- Update{ phase: .verify_receiver, code: keys.code.clone() }
	wire.timeout_ms = approval_ms + 5000
	mut offer := []u8{len: offer_size}
	defer { unsafe { offer.free() } }
	incoming.read(wire, offer_record, mut offer)!
	size := binary.big_endian_u64(offer)
	field := unsafe { offer[8..] }
	end := field.index(u8(0))
	filename := unsafe { field[..if end < 0 { field.len } else { end }].bytestr() }
	defer { unsafe { filename.free() } }
	if size > max_file_size || !valid_filename(filename) {
		return error('The other device offered an invalid file.')
	}
	job.updates <- Update{ phase: .offer, name: filename.clone(), size: size }
	wire.timeout_ms = 20000
	mut status := []u8{len: 1}
	defer { unsafe { status.free() } }
	if !job.approved(wire)! {
		outgoing.write(wire, decision_record, status) or {}
		return error('File declined.')
	}
	file, partial := make_partial(dir)!
	defer {
		C.close(file)
		C.unlinkat(dir, &char(partial.str), 0)
		unsafe { partial.free() }
	}
	status[0] = 1
	outgoing.write(wire, decision_record, status)!
	job.updates <- Update{ phase: .receiving, size: size }
	mut plaintext := []u8{len: chunk_size}
	defer { unsafe { plaintext.free() } }
	mut last := time.ticks()
	for done := u64(0); done < size; {
		mut block := unsafe { plaintext[..block_length(size - done)] }
		incoming.read(wire, data_record, mut block)!
		write_file(file, block)!
		done += u64(block.len)
		last = job.report_progress(done, size, last)
	}
	incoming.read(wire, end_record, mut status)!
	if status[0] != 1 || job.decisions.closed || C.fsync(file) != 0 {
		return error('Could not finish saving the file.')
	}
	saved := save_partial(dir, partial, folder, filename)!
	outgoing.write(wire, receipt_record, status) or {}
	return saved
}
