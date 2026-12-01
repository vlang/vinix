// SPDX-License-Identifier: GPL-2.0-or-later
module main

import desktop.sessioncore as desktopcore
import desktop.sessionipc
import os
import time

#include <sys/wait.h>

fn C.waitpid(i32, &i32, i32) i32

const admin_program = '/usr/bin/vinix-admin'
const service_cli_broker = '/usr/bin/vinix-session'
const service_cli_name = 'fixture.service'
const service_cli_worker_record = '/home/sam/service-admin-worker-owner'

fn run(argv []string, input string) os.Result {
	mut child := os.new_process(argv[0])
	defer { child.close() }
	child.set_args(argv[1..])
	child.set_redirect_stdio()
	child.run()
	if input != '' { child.stdin_write(input) }
	output := child.stdout_slurp() + child.stderr_slurp()
	child.wait()
	return os.Result{ exit_code: child.code, output: output }
}

fn service_admin_wait(state string, configured bool, requested bool) ! {
	expected := '${service_cli_name}\t${state}\t${int(configured)}\t${int(requested)}\t'
	for _ in 0 .. 150 {
		reply := sessionipc.session_call('service.status', []) or {
			time.sleep(20 * time.millisecond)
			continue
		}
		if reply.contains(expected) { return }
		time.sleep(20 * time.millisecond)
	}
	return error('service did not enter ${state} with enabled=${configured} and requested=${requested}')
}

fn service_admin_cli(verb string, password string) ! {
	result := run([admin_program, 'services', verb, service_cli_name], password + '\n')
	if result.exit_code != 0 || !result.output.starts_with('ok\n') {
		return error('service ${verb} failed (${result.exit_code}): ${result.output}')
	}
}

fn service_admin_stop_broker(pid int) ! {
	if !sessionipc.session_call_ok('shutdown', []) { return error('broker rejected shutdown') }
	sessionipc.session_close_control()
	mut status := i32(0)
	if C.waitpid(i32(pid), &status, 0) != pid || status != 0 {
		return error('broker did not shut down cleanly')
	}
}

fn service_admin_as_owner(home string, uid u32, password string) ! {
	mut service := desktopcore.Service{
		name:           desktopcore.text(service_cli_name)!
		executable:     desktopcore.text('/sbin/init')!
		argument_count: 1
		enabled:        false
	}
	service.arguments[0].set('service-admin-worker')!
	mut supervisor := desktopcore.Supervisor{ count: 1 }
	supervisor.services[0] = service
	desktopcore.save(home + '/.vinix-services', supervisor.encode())!
	mut broker := sessionipc.session_start_broker_at(home, service_cli_broker) or {
		return error('could not start service broker as ordinary account')
	}
	defer { sessionipc.session_close_control() }
	service_admin_wait('stopped', false, false)!
	status := run([admin_program, 'services', 'status'], '')
	if status.exit_code != 0 || !status.output.contains('${service_cli_name}\tstopped\t0\t0\t0') {
		return error('service status failed: ${status.output}')
	}
	for operation in ['service.enable', 'service.authorized'] {
		params := if operation == 'service.enable' {
			['0', '1']
		} else {
			['start', service_cli_name]
		}
		denial := run([service_cli_broker, '--session-control', operation, ...params], '')
		if denial.exit_code == 0 { return error('public IPC accepted ${operation}') }
	}
	if _ := sessionipc.session_authorized_service(uid, 'start', service_cli_name) {
		return error('same-UID direct helper call managed a service')
	}
	service_admin_cli('start', password)!
	service_admin_wait('running', false, true)!
	for _ in 0 .. 100 {
		if (os.read_file(service_cli_worker_record) or { '' }) == uid.str() { break }
		time.sleep(20 * time.millisecond)
	}
	if (os.read_file(service_cli_worker_record) or { '' }) != uid.str() {
		return error('service worker did not run as the authenticated ordinary account')
	}
	service_admin_cli('stop', password)!
	service_admin_wait('stopped', false, false)!
	service_admin_cli('enable', password)!
	service_admin_wait('running', true, true)!
	service_admin_cli('stop', password)!
	service_admin_wait('stopped', true, false)!
	service_admin_stop_broker(broker)!
	broker = sessionipc.session_start_broker_at(home, service_cli_broker) or {
		return error('could not restart service broker')
	}
	service_admin_wait('running', true, true)!
	service_admin_cli('disable', password)!
	service_admin_wait('stopped', false, false)!
	service_admin_stop_broker(broker)!
	broker = sessionipc.session_start_broker_at(home, service_cli_broker) or {
		return error('could not verify disabled service after restarting the broker')
	}
	service_admin_wait('stopped', false, false)!
	result := run([admin_program, 'services', 'start', service_cli_name], 'incorrect\n')
	if result.exit_code == 0 { return error('service start succeeded with an incorrect password') }
	service_admin_wait('stopped', false, false)!
	service_admin_stop_broker(broker)!
}

fn main() {
	service_admin_as_owner(os.home_dir(), u32(C.getuid()), os.get_line().trim_space()) or {
		eprintln(err.msg())
		exit(1)
	}
}
