// SPDX-License-Identifier: GPL-2.0-or-later
// Boot as /sbin/init with the built client at /usr/bin/vinix-airdrop.
module main

import encoding.binary
import os
import time

#include <sys/reboot.h>

fn C.reboot(i32) i32
fn C.waitpid(i32, &i32, i32) i32

fn main() {
	smoke() or {
		eprintln('AIRDROP-UI FAIL ${err.msg()}')
		C.reboot(C.RB_POWER_OFF)
		exit(1)
	}
	println('AIRDROP-UI PASS')
	C.reboot(C.RB_POWER_OFF)
}

struct Client {
	request  i32
	response i32
}

fn (client Client) reply() !string {
	header := read_exact(client.response, 144)!
	size := binary.little_endian_u32(header[140..])
	if header[..4] != [u8(`P`), `P`, `A`, `V`] || header[4] != 11 || header[5] != 0
		|| size > 1024 * 1024 {
		return error('Unexpected app wire response')
	}
	return read_exact(client.response, int(size))!.bytestr()
}

fn (client Client) send(command u8, text string) !string {
	mut message := []u8{len: 152, cap: 152 + text.len}
	binary.little_endian_put_u32(mut message, 0x56415050)
	message[4] = 11
	message[5] = command
	binary.little_endian_put_u32(mut message[8..], 600)
	binary.little_endian_put_u32(mut message[12..], 480)
	binary.little_endian_put_u32(mut message[148..], u32(text.len))
	message << text.bytes()
	if C.write(client.request, message.data, uint(message.len)) != message.len {
		return error('Could not send app wire request')
	}
	return client.reply()
}

fn read_exact(fd i32, count int) ![]u8 {
	data := []u8{len: count}
	mut offset := 0
	for offset < count {
		n := unsafe { C.read(fd, &u8(data.data) + offset, uint(count - offset)) }
		if n <= 0 {
			return error('App pipe closed')
		}
		offset += int(n)
	}
	return data
}

fn smoke() ! {
	mut request := [2]i32{}
	mut response := [2]i32{}
	if unsafe { C.pipe(&request[0]) != 0 || C.pipe(&response[0]) != 0 } {
		return error('Could not create app pipes')
	}
	pid := C.fork()
	if pid < 0 {
		return error('Could not fork')
	}
	if pid == 0 {
		C.close(request[1])
		C.close(response[0])
		os.setenv('VINIX_REQUEST_FD', request[0].str(), true)
		os.setenv('VINIX_RESPONSE_FD', response[1].str(), true)
		os.setenv('VINIX_USER_HOME', '/tmp/airdrop-ui', true)
		os.execvp('/usr/bin/vinix-airdrop', ['/usr/bin/vinix-airdrop']) or { eprintln(err) }
		exit(1)
	}
	C.close(request[0])
	C.close(response[1])
	client := Client{ request: request[1], response: response[0] }
	defer {
		C.close(client.request)
		C.close(client.response)
	}
	expect(client.reply()!, 'VEXT')!
	expect(client.send(1, '')!, 'Share files on the same Wi-Fi network')!
	client.send(2, 'receive-tab')!
	expect(client.send(1, '')!, '/tmp/airdrop-ui/Downloads')!
	client.send(2, 'visible')!
	poll_for(client, 'Visible as ')!
	client.send(2, 'cancel')!
	poll_for(client, 'Cancelled.')!
	client.send(6, '')!
	mut status := i32(0)
	if C.waitpid(pid, unsafe { &status }, 0) != pid || status != 0 {
		return error('App child exited abnormally')
	}
}

fn poll_for(client Client, text string) ! {
	for _ in 0 .. 20 {
		if client.send(4, '')! == '\x01' && client.send(1, '')!.contains(text) {
			return
		}
		time.sleep(50 * time.millisecond)
	}
	return error('Missing UI update ${text}')
}

fn expect(reply string, text string) ! {
	if !reply.contains(text) {
		return error('Missing app tree text ${text}')
	}
}
