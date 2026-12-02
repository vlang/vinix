// SPDX-License-Identifier: GPL-2.0-or-later
module sessioncore

fn services_fixture() Supervisor {
	mut s := Supervisor{ count: 3 }
	for i in 0 .. 3 {
		s.services[i] = Service{ name: text('service.${i}') or { panic(err) }, executable: text('/usr/bin/example') or { panic(err) }, restart: .on_failure }
	}
	s.services[1].dependencies = 1
	s.services[2].dependencies = 2
	s.validate() or { panic(err) }
	return s
}

fn test_dependency_start_and_reverse_shutdown() {
	mut s := services_fixture()
	mut commands := s.tick(1000)
	assert commands.count == 1 && commands.items[0].index == 0
	s.started(0, 10, 1000)
	commands = s.tick(1001)
	assert commands.count == 1 && commands.items[0].index == 1
	s.started(1, 11, 1001)
	commands = s.tick(1002)
	assert commands.count == 1 && commands.items[0].index == 2
	s.started(2, 12, 1002)
	s.stopping = true
	commands = s.tick(2000)
	assert commands.count == 1 && commands.items[0] == ServiceCommand{2, .terminate}
	s.exited(2, 0, 2000)
	commands = s.tick(2001)
	assert commands.items[0].index == 1
	s.exited(1, 0, 2001)
	commands = s.tick(2002)
	assert commands.items[0].index == 0
	s.exited(0, 0, 2002)
	assert s.finished()
}

fn test_provider_crash_stops_consumer_and_bounds_restarts() {
	mut s := services_fixture()
	for i in 0 .. 3 {
		_ = s.tick(1000 + i)
		s.started(i, 10 + i, 1000 + i)
	}
	assert s.exited(0, 9, 2000) == .scheduled
	commands := s.tick(2001)
	assert commands.count == 1 && commands.items[0].index == 2
	assert s.services[0].state == .backoff && s.services[0].deadline == 3000
	s.exited(2, 0, 2001)
	assert s.tick(2002).items[0].index == 1
	s.exited(1, 0, 2002)
	s.services[0].restart_limit = 1
	_ = s.tick(3000)
	s.started(0, 20, 3000)
	assert s.exited(0, 9, 3001) == .exhausted
	assert s.services[0].state == .failed
	s.enable(0, true) or { panic(err) }
	assert s.services[0].failures == 0 && s.services[0].state == .stopped
}

fn test_failed_spawns_after_uptime_threshold_exhaust_restart_limit() {
	mut s := services_fixture()
	s.services[0].restart_limit = 2
	assert s.tick(120_000).items[0] == ServiceCommand{0, .start}
	assert s.started(0, 0, 120_000) == .scheduled
	assert s.services[0].deadline == 121_000
	assert s.tick(120_999).count == 0
	assert s.tick(121_000).items[0] == ServiceCommand{0, .start}
	assert s.started(0, 0, 121_000) == .scheduled
	assert s.services[0].deadline == 123_000
	assert s.tick(123_000).items[0] == ServiceCommand{0, .start}
	assert s.started(0, 0, 123_000) == .exhausted
	assert s.services[0].failures == 3 && s.services[0].state == .failed
	assert s.tick(124_000).count == 0
}

fn test_a_running_service_recovers_its_budget_after_a_minute() {
	mut s := services_fixture()
	s.services[0].restart_limit = 1
	assert s.tick(120_000).items[0] == ServiceCommand{0, .start}
	assert s.started(0, 0, 120_000) == .scheduled
	assert s.tick(121_000).items[0] == ServiceCommand{0, .start}
	assert s.started(0, 20, 121_000) == .no_restart
	assert s.exited(0, 256, 181_000) == .scheduled
	assert s.services[0].failures == 1 && s.services[0].deadline == 182_000
}

fn test_invalid_graph_and_stop_timeout() {
	mut s := services_fixture()
	s.services[0].dependencies = 4
	if _ := s.validate() {
		assert false
	}
	s.services[0].dependencies = 8
	if _ := s.validate() {
		assert false
	}
	s.services[0].dependencies = 0
	s.validate() or { panic(err) }
	_ = s.tick(1000)
	s.started(0, 10, 1000)
	s.stopping = true
	_ = s.tick(2000)
	assert s.tick(7000).items[0].operation == .kill
}

fn test_service_run_override_respects_dependencies_and_is_not_persisted() ! {
	mut s := services_fixture()
	s.enable(0, false)!
	assert s.tick(1000).count == 0
	s.request_run(0, true)!
	assert s.tick(1010).items[0] == ServiceCommand{0, .start}
	s.started(0, 10, 1010)
	assert s.tick(1020).items[0] == ServiceCommand{1, .start}
	s.started(1, 11, 1020)
	assert s.tick(1030).items[0] == ServiceCommand{2, .start}
	s.started(2, 12, 1030)
	assert !s.services[0].enabled && s.services[0].requested()
	config := s.encode()
	defer { unsafe { config.free() } }
	mut reloaded := decode_services(config, false)!
	assert !reloaded.services[0].requested() && reloaded.tick(1040).count == 0
	s.request_run(0, false)!
	for i := 2; i >= 0; i-- {
		now := 1100 - i
		assert s.tick(now).items[0] == ServiceCommand{i, .terminate}
		s.exited(i, 0, now)
	}
	assert s.tick(1200).count == 0
	s.enable(0, true)!
	assert s.services[0].run_request == .configured
	assert s.tick(1201).items[0] == ServiceCommand{0, .start}
}
