module kprint

import dev.serial
import term

pub fn kwrite(message charptr, msglen u64) {
	kprint_lock.acquire()
	bootlog.append(message, msglen)

	if serial_output_enabled() {
		unsafe {
			for i := 0; i < msglen; i++ {
				serial.out(u8(message[i]))
			}
		}
	}

	term.print(message, msglen)

	kprint_lock.release()
}
