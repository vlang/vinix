// SPDX-License-Identifier: GPL-2.0-or-later
module airdrop

import crypto.sha256
import encoding.binary
import os
import rand
import time

fn C.getsockname(int, voidptr, &u32) int
fn C.ntohs(u16) u16

fn fixture() !(string, u16) {
	fd := socket(C.SOCK_STREAM)!
	defer { C.close(fd) }
	bind_socket(fd, 0)!
	mut address := C.sockaddr_in{}
	mut len := u32(sizeof(C.sockaddr_in))
	if unsafe { C.getsockname(fd, voidptr(&address), &len) } != 0 {
		return error('Could not get the test port.')
	}
	path := os.join_path(os.temp_dir(), 'vinix-airdrop-test-' + rand.uuid_v4())
	os.mkdir(path)!
	port_number := C.ntohs(address.sin_port)
	assert port_number != 0
	return path, port_number
}

fn await_phase(job Job, phase Phase) !Update {
	deadline := time.ticks() + 4000
	mut update := Update{}
	for time.ticks() < deadline {
		if job.updates.try_pop(mut update) == .success {
			if update.phase == phase {
				return update
			}
			if update.phase == .failed {
				return error(update.text)
			}
		}
		time.sleep(5 * time.millisecond)
	}
	return error('No ${phase} event')
}

fn fixture_receiver(job Job, folder string, port_number u16) {
	path := receive_on(job, folder, port_number) or {
		job.updates <- Update{ phase: .failed, text: err.msg() }
		return
	}
	job.updates <- Update{ phase: .finished, text: path }
}

fn fixture_sender(job Job, source string, port_number u16) {
	send_to(job, source, '127.0.0.1', port_number) or {
		job.updates <- Update{ phase: .failed, text: err.msg() }
		return
	}
	job.updates <- Update{ phase: .finished }
}

fn test_discovery_and_verified_transfer_preserve_existing_file() ! {
	root, port_number := fixture()!
	defer { os.rmdir_all(root) or {} }
	dest := root + '/downloads'
	source := root + '/Résumé.bin'
	os.mkdir(dest)!
	os.write_file(dest + '/Résumé.bin', 'existing file')!
	data := []u8{len: 3 * chunk_size + 19, init: u8(index * 17)}
	os.write_file_array(source, data)!
	decisions := chan bool{cap: 1}
	receiver := new_job()
	recv_thread := spawn fixture_receiver(receiver, dest, port_number)
	defer {
		receiver.decisions.close()
		recv_thread.wait()
	}
	ready := await_phase(receiver, .listening)!
	peers := search('127.0.0.1', port_number, decisions)!
	assert peers.len == 1
	assert peers[0].ip == '127.0.0.1'
	assert peers[0].name == ready.name

	sender := new_job()
	send_thread := spawn fixture_sender(sender, source, port_number)
	defer {
		sender.decisions.close()
		send_thread.wait()
	}
	send_code := await_phase(sender, .verify_sender)!
	recv_code := await_phase(receiver, .verify_receiver)!
	assert send_code.code == recv_code.code
	assert send_code.code.len == 9
	assert os.ls(dest)! == ['Résumé.bin']
	sender.decisions <- true
	offer := await_phase(receiver, .offer)!
	assert offer.name == 'Résumé.bin'
	assert offer.size == u64(data.len)
	assert os.ls(dest)! == ['Résumé.bin']
	receiver.decisions <- true
	saved := await_phase(receiver, .finished)!
	await_phase(sender, .finished)!
	assert saved.text == dest + '/Résumé (1).bin'
	assert os.read_file(dest + '/Résumé.bin')! == 'existing file'
	assert sha256.sum(os.read_bytes(saved.text)!) == sha256.sum(data)
	mut files := os.ls(dest)!
	files.sort()
	assert files == ['Résumé (1).bin', 'Résumé.bin']
}

fn test_declining_an_empty_file_creates_nothing() ! {
	root, port_number := fixture()!
	defer { os.rmdir_all(root) or {} }
	dest := root + '/downloads'
	source := root + '/empty'
	os.write_file(source, '')!
	receiver := new_job()
	recv_thread := spawn fixture_receiver(receiver, dest, port_number)
	defer {
		receiver.decisions.close()
		recv_thread.wait()
	}
	await_phase(receiver, .listening)!
	sender := new_job()
	send_thread := spawn fixture_sender(sender, source, port_number)
	defer {
		sender.decisions.close()
		send_thread.wait()
	}
	await_phase(sender, .verify_sender)!
	sender.decisions <- true
	offer := await_phase(receiver, .offer)!
	assert offer.size == 0
	receiver.decisions <- false
	assert await_phase(sender, .failed)!.text == 'The recipient declined the file.'
	assert await_phase(receiver, .failed)!.text == 'File declined.'
	assert os.ls(dest)!.len == 0
}

fn test_destination_rejects_path_components_and_control_characters() {
	for name in ['', '.', '..', '../out', 'one/two', 'one\\two', 'hidden\x00name', 'line\nfeed',
		'a\u202eb'] {
		assert !valid_filename(name), name
	}
	assert valid_filename('Résumé.pdf')
}

fn test_incomplete_or_corrupted_transfer_leaves_no_file() ! {
	for corrupt in [false, true] {
		root, port_number := fixture()!
		interrupted_transfer(root, port_number, corrupt)!
		os.rmdir_all(root)!
	}
}

fn interrupted_transfer(root string, port_number u16, corrupt bool) ! {
	receiver := new_job()
	recv_thread := spawn fixture_receiver(receiver, root, port_number)
	defer {
		receiver.decisions.close()
		recv_thread.wait()
	}
	await_phase(receiver, .listening)!
	decisions := chan bool{cap: 1}
	fd := connect('127.0.0.1', port_number, decisions)!
	protect_pipe(fd)!
	wire := Wire{ fd: fd, decisions: decisions }
	keys := handshake(wire, true)!
	defer { keys.free() }
	mut outgoing := Record{}
	outgoing.init(keys.sender)!
	defer { outgoing.free() }
	mut incoming := Record{}
	incoming.init(keys.receiver)!
	defer { incoming.free() }
	mut offer := []u8{len: offer_size}
	binary.big_endian_put_u64(mut offer, chunk_size * 2)
	copy(mut offer[8..], 'partial.bin'.bytes())
	outgoing.write(wire, offer_record, offer)!
	await_phase(receiver, .offer)!
	receiver.decisions <- true
	mut status := []u8{len: 1}
	incoming.read(wire, decision_record, mut status)!
	assert status[0] == 1
	await_phase(receiver, .receiving)!
	data := []u8{len: chunk_size}
	outgoing.write(wire, if corrupt { end_record } else { data_record }, data)!
	C.close(fd)
	failed := await_phase(receiver, .failed)!
	if corrupt {
		assert failed.text == 'Transfer verification failed.'
	}
	assert os.ls(root)!.len == 0
}
