// SPDX-License-Identifier: GPL-2.0-or-later
module winehost

const client_ping_deadline_ms = u64(5000)
const client_ping_interval_ms = u64(10000)
const client_ping_rescan_ms = u64(2000)
const client_ping_health_ms = u64(250)
const client_ping_max_gap_ms = u64(1000)

struct ClientPing {
mut:
	root        u64
	clock       u64
	clock_atom  u64
	protocols   u64
	ping_atom   u64
	target      u64
	stamp       u32
	next_probe  u64
	deadline    u64
	last_check  u64
	reported    bool
}

fn client_ping_requested() bool {
	unsafe {
		raw := C.getenv(c'VINIX_X11_CLIENT_PING')
		if is_null(raw) { return false }
		enabled := C.strcmp(raw, c'1') == 0
		C.unsetenv(c'VINIX_X11_CLIENT_PING')
		return enabled
	}
}

fn start_client_ping(display &C.Display) ClientPing {
	root := C.DefaultRootWindow(display)
	clock := C.XCreateSimpleWindow(display, root, 0, 0, 1, 1, 0, 0, 0)
	if clock == 0 { return ClientPing{} }
	C.XSelectInput(display, clock, C.PropertyChangeMask)
	C.XSelectInput(display, root, C.SubstructureNotifyMask)
	return ClientPing{
		root:       root
		clock:      clock
		clock_atom: C.XInternAtom(display, c'_VINIX_WM_PING_CLOCK', 0)
		protocols:  C.XInternAtom(display, c'WM_PROTOCOLS', 0)
		ping_atom:  C.XInternAtom(display, c'_NET_WM_PING', 0)
	}
}

fn (p &ClientPing) supported(display &C.Display, window u64) bool {
	unsafe {
		mut kind := u64(0)
		mut format := i32(0)
		mut count := u64(0)
		mut remaining := u64(0)
		mut property := &u8(nil)
		status := C.XGetWindowProperty(display, window, p.protocols, 0, 32, 0, u64(C.XA_ATOM),
			voidptr(&kind), voidptr(&format), voidptr(&count), voidptr(&remaining), voidptr(&property))
		if is_null(property) { return false }
		defer { C.XFree(property) }
		if status != C.Success || kind != u64(C.XA_ATOM) || format != 32 || count > 32 || remaining != 0 {
			return false
		}
		for i := u64(0); i < count; i++ {
			if (&u64(property))[i] == p.ping_atom { return true }
		}
		return false
	}
}

fn (mut p ClientPing) reset(next u64) {
	p.target = 0
	p.stamp = 0
	p.next_probe = next
	p.deadline = 0
	p.last_check = 0
	p.reported = false
}

fn (mut p ClientPing) check(display &C.Display, now u64) {
	if p.clock == 0 || now == 0 { return }
	if p.deadline == 0 {
		if now < p.next_probe { return }
		// A property change on an unmapped bridge-owned window yields an X
		// server timestamp without borrowing a client's event or a wall clock.
		p.reset(now + client_ping_rescan_ms)
		window := topmost_toplevel(display)
		if window == 0 || !p.supported(display, window) { return }
		p.target = window
		mut marker := u8(0)
		C.XChangeProperty(display, p.clock, p.clock_atom, u64(C.XA_INTEGER), 8,
			C.PropModeReplace, unsafe { &marker }, 1)
		C.XFlush(display)
		return
	}
	if now < p.last_check + client_ping_health_ms { return }
	// These queries make synchronous server round trips. An overdue poll
	// or round trip invalidates the timing evidence for an unreported ping.
	// Revalidate the selected window before each deadline decision.
	if topmost_toplevel(display) != p.target || !p.supported(display, p.target) {
		p.reset(monotonic_millis() + client_ping_rescan_ms)
		return
	}
	checked := monotonic_millis()
	if !p.reported && (checked < p.last_check || checked - p.last_check > client_ping_max_gap_ms) {
		p.reset(checked + client_ping_rescan_ms)
		return
	}
	p.last_check = checked
}

fn (mut p ClientPing) observe(display &C.Display, event &C.XEvent) {
	if (event.@type == C.UnmapNotify && event.xunmap.send_event == 0 && event.xunmap.window == p.target)
		|| (event.@type == C.DestroyNotify && event.xdestroywindow.send_event == 0
		&& event.xdestroywindow.window == p.target) {
		p.reset(monotonic_millis() + client_ping_rescan_ms)
		return
	}
	if p.deadline == 0 && event.@type == C.PropertyNotify && event.xproperty.send_event == 0
		&& event.xproperty.window == p.clock && event.xproperty.atom == p.clock_atom
		&& event.xproperty.time != 0 {
		if topmost_toplevel(display) != p.target || !p.supported(display, p.target) {
			p.reset(monotonic_millis() + client_ping_rescan_ms)
			return
		}
		p.send(display, u32(event.xproperty.time))
	} else if p.deadline != 0 && event.@type == C.ClientMessage && event.xclient.window == p.root
		&& event.xclient.message_type == p.protocols && event.xclient.format == 32
		&& u64(event.xclient.data.l[0]) == p.ping_atom && u32(event.xclient.data.l[1]) == p.stamp
		&& u32(event.xclient.data.l[2]) == u32(p.target) && event.xclient.data.l[3] == 0
		&& event.xclient.data.l[4] == 0 {
		p.reset(monotonic_millis() + client_ping_interval_ms)
	}
}

fn (mut p ClientPing) send(display &C.Display, timestamp u32) {
	unsafe {
		event := &C.XEvent(C.__builtin_alloca(sizeof(C.XEvent)))
		C.memset(event, 0, sizeof(C.XEvent))
		event.xclient.@type = C.ClientMessage
		event.xclient.window = p.target
		event.xclient.message_type = p.protocols
		event.xclient.format = 32
		event.xclient.data.l[0] = i64(p.ping_atom)
		event.xclient.data.l[1] = i64(timestamp)
		event.xclient.data.l[2] = i64(p.target)
		if C.XSendEvent(display, p.target, 0, 0, event) == 0 { return }
		C.XFlush(display)
		p.stamp = timestamp
		p.last_check = monotonic_millis()
		p.deadline = p.last_check + client_ping_deadline_ms
	}
}

// Called after draining queued X events so an available reply or a window
// close wins over reporting an expired probe. One notice per unanswered ping.
fn (p &ClientPing) overdue(now u64) bool {
	return !p.reported && p.last_check >= p.deadline && now >= p.last_check
		&& now - p.last_check <= client_ping_max_gap_ms
}
