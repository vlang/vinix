// SPDX-License-Identifier: GPL-2.0-or-later
// Render the desktop and each native application to PNG files, headless and
// without a VM, so a design change can be reviewed before and after. It is
// staged as the desktop's main by desktop/tools/screenshot-gallery.sh:
//
//   gallery OUTPUT-DIR [NAME...]
//
// It draws with the compositor's own code and baked fonts, at 200% on a
// 1280x800 desktop, with a fixed clock and a fixture home, so two revisions
// render the same scene.
module main

import compress.zlib
import hash.crc32
import os

const gallery_width = 1280
const gallery_height = 800
const gallery_scale = 2
// The pixels around a window that its shadow reaches.
const gallery_margin = 24
// 2026-11-29 10:30 UTC.
const gallery_epoch = i64(1795429800)

// The native applications, by their available_apps title.
const gallery_apps = ['Files', 'Calculator', 'Terminal', 'Settings', 'Activity Monitor', 'Text Editor',
	'Calendar', 'Clock', 'Notes', 'Reminders', 'Preview', 'Console', 'System Information',
	'Archive Utility', 'Disk Utility', 'Disk Usage', 'Backup', 'Grapher', 'Color Meter', 'Dictionary',
	'Software', capture_app_title]

fn main() {
	if os.args.len < 2 || os.args[1] in ['-h', '--help'] {
		eprintln('Usage: gallery OUTPUT-DIR [NAME...]')
		eprintln('Names: desktop, start-menu, ' + gallery_apps.map(gallery_slug(it)).join(', '))
		exit(2)
	}
	output := os.args[1]
	os.mkdir_all(output) or { panic(err) }
	wanted := os.args[2..]
	gallery_make_home(desktop_home) or { panic(err) }
	desktop_use_user_home(desktop_home)
	// VINIX_GFX draws with another device: `record` shows what a GPU would be
	// given, and must come out the same as without it.
	desktop_select_renderer(.software, false)
	mut failed := 0
	for name in ['desktop', 'start-menu'] {
		if wanted.len > 0 && name !in wanted {
			continue
		}
		gallery_desktop_shot(output, name) or {
			eprintln('gallery: ${name}: ${err}')
			failed++
		}
	}
	for title in gallery_apps {
		name := gallery_slug(title)
		if wanted.len > 0 && name !in wanted {
			continue
		}
		gallery_app_shot(output, title, name) or {
			eprintln('gallery: ${name}: ${err}')
			failed++
		}
	}
	if wanted.len == 0 || gallery_graphics in wanted {
		gallery_app_shot(output, 'Settings', gallery_graphics) or {
			eprintln('gallery: ${gallery_graphics}: ${err}')
			failed++
		}
	}
	if failed > 0 {
		exit(1)
	}
}

// Settings again, at its Graphics page and as an M1 would show it.
const gallery_graphics = 'settings-graphics'

fn gallery_renderer_status() RendererStatus {
	return RendererStatus{
		known:     true
		active:    .gfx
		device:    'Apple G13G (M1)'.clone()
		installed: true
	}
}

// gallery_slug is a file name for a title: "Activity Monitor" is activity-monitor.
fn gallery_slug(title string) string {
	return title.to_lower().replace(' ', '-')
}

fn gallery_new_desktop() Desktop {
	mut d := Desktop{
		canvas: new_screen_canvas(gallery_width, gallery_height, gallery_width * gallery_scale,
			gallery_height * gallery_scale, gallery_scale)
		fonts:  load_fonts_for_scale(gallery_scale)
	}
	d.settings.theme = match os.getenv('VINIX_GALLERY_THEME') {
		'macos' { ThemeKind.macos }
		'windows7' { ThemeKind.windows7 }
		'windowsxp' { ThemeKind.windows_xp }
		else { ThemeKind.default_ }
	}
	d.tray.preferences_loaded = true
	d.update_taskbar_clock_at(gallery_epoch)
	return d
}

// gallery_render draws the frame twice: the first lays out what hover and
// flyouts depend on, the second is what a user would see.
fn gallery_render(mut d Desktop) {
	for _ in 0 .. 2 {
		begin_frame_elements()
		tree := d.build_tree()
		d.render(tree)
		free_tree(tree)
	}
}

fn gallery_desktop_shot(output string, name string) ! {
	mut d := gallery_new_desktop()
	if name == 'start-menu' {
		d.toggle_start_menu()
	}
	gallery_render(mut d)
	gallery_write_png('${output}/${name}.png', &d.canvas, 0, 0, gallery_width, gallery_height)!
	println('${name}.png')
}

fn gallery_app_shot(output string, title string, name string) ! {
	mut d := gallery_new_desktop()
	mut factory_index := -1
	for index, factory in available_apps {
		if factory.title == title {
			factory_index = index
			break
		}
	}
	if factory_index < 0 {
		return error('no application titled ${title}')
	}
	factory := available_apps[factory_index]
	// Activity Monitor reads the Vinix kernel's process table, which a
	// development host does not have: give it a plausible one instead.
	app := if title == 'Activity Monitor' {
		NativeApp(gallery_activity_app())
	} else {
		factory.open(mut d)!
	}
	if name == gallery_graphics {
		mut settings := unsafe { &SettingsApp(nil) }
		if app is SettingsApp {
			settings = unsafe { &SettingsApp(app) }
		}
		settings.category = .graphics
		settings.graphics_read = gallery_renderer_status
	}
	d.apps << app
	bar := d.taskbar_height()
	x := (gallery_width - factory.width) / 2
	mut y := (gallery_height - bar - factory.height) / 2
	if y < gallery_margin {
		y = gallery_margin
	}
	id := d.spawn(factory.title, .app, x, y, factory.width, factory.height)
	index := d.window_index(id) or { return error('the window did not open') }
	d.windows[index].app_index = d.apps.len - 1
	d.windows[index].factory_index = factory_index
	d.windows[index].icon = factory.icon
	gallery_render(mut d)
	window := d.windows[index]
	gallery_write_png('${output}/${name}.png', &d.canvas, window.x - gallery_margin, window.y - gallery_margin,
		window.width + 2 * gallery_margin, window.height + 2 * gallery_margin)!
	println('${name}.png')
}

// gallery_activity_app is Activity Monitor fed two kernel snapshots a second
// apart, through the same apply_snapshot the device read ends in.
fn gallery_activity_app() &ActivityApp {
	names := ['init', 'vinix-desktop', 'vinix-session', 'vinix-files', 'zsh', 'vinix-terminal',
		'pkg-service', 'timesyncd', 'vinix-activity', 'firefox']
	megabytes := [2, 96, 6, 38, 4, 21, 12, 3, 17, 412]
	busy_ms := [0, 180, 2, 35, 0, 9, 1, 0, 24, 310]
	mut app := &ActivityApp{}
	app.monitor.viewer_uid = int(C.getuid())
	mut records := []ActivitySample{len: names.len}
	for round in 0 .. 2 {
		header := ActivityTable{
			version:      activity_table_version
			record_size:  u32(sizeof(ActivitySample))
			count:        u32(names.len)
			total:        u32(names.len)
			sample_ns:    u64(round + 1) * 1_000_000_000
			total_memory: u64(4096) << 20
			free_memory:  u64(2730) << 20
		}
		for i, name in names {
			records[i].pid = i32(if i == 0 { 1 } else { 100 + i * 7 })
			records[i].ppid = i32(if i == 0 { 0 } else { 1 })
			records[i].threads = i32(if i in [1, 9] { 6 } else { 1 })
			records[i].memory_bytes = u64(megabytes[i]) << 20
			records[i].cpu_time_ns = u64(5_000 + i * 300 + round * busy_ms[i]) * 1_000_000
			records[i].name = [activity_name_len]u8{}
			for j, b in name.bytes() {
				if j < activity_name_len - 1 {
					records[i].name[j] = b
				}
			}
		}
		app.monitor.apply_snapshot(&header, unsafe { &records[0] }, names.len)
	}
	app.sample_panels()
	return app
}

// gallery_make_home gives the fixture account the folders and files a new
// user has, so Files and the open dialogs show a lived-in home.
fn gallery_make_home(home string) ! {
	if home == '' || !home.starts_with('/') {
		return error('VINIX_GALLERY_HOME must name an absolute scratch directory')
	}
	for folder in ['Desktop', 'Documents', 'Downloads', 'Music', 'Pictures', 'Videos', 'Projects',
		'Documents/Invoices', 'Documents/Notes'] {
		os.mkdir_all('${home}/${folder}')!
	}
	files := {
		'notes.md':               18432
		'budget.csv':             3123
		'presentation.odp':       912384
		'Documents/todo.txt':     31
		'Documents/report.pdf':   48213
		'Pictures/beach.jpg':     2389120
		'Pictures/mountains.png': 1873011
		'Music/track01.mp3':      5242880
	}
	for path, size in files {
		mut data := []u8{len: size}
		for i in 0 .. size {
			data[i] = u8((i * 31 + path.len) & 0xff)
		}
		os.write_file_array('${home}/${path}', data)!
		os.utime('${home}/${path}', int(gallery_epoch - 86400), int(gallery_epoch - 86400))!
	}
	// zsh reads its prompt from the fixture home, not the host's dotfiles.
	os.write_file('${home}/.zshrc', "PROMPT='vinix% '\n")!
}

// gallery_write_png writes the canvas's backing pixels for a logical
// rectangle, clipped to the canvas, as a compressed RGB PNG.
fn gallery_write_png(path string, canvas &Canvas, x int, y int, w int, h int) ! {
	left := if x < 0 { 0 } else { x * canvas.scale }
	top := if y < 0 { 0 } else { y * canvas.scale }
	mut right := (x + w) * canvas.scale
	mut bottom := (y + h) * canvas.scale
	if right > canvas.physical_width {
		right = canvas.physical_width
	}
	if bottom > canvas.physical_height {
		bottom = canvas.physical_height
	}
	width := right - left
	height := bottom - top
	if width <= 0 || height <= 0 {
		return error('empty capture rectangle')
	}
	mut raw := []u8{cap: height * (1 + 3 * width)}
	for row in top .. bottom {
		raw << 0 // filter: none
		for column in left .. right {
			pixel := unsafe { canvas.pixels[row * canvas.stride + column] }
			raw << u8(pixel >> 16)
			raw << u8(pixel >> 8)
			raw << u8(pixel)
		}
	}
	mut header := []u8{}
	gallery_put_be32(mut header, u32(width))
	gallery_put_be32(mut header, u32(height))
	header << [u8(8), 2, 0, 0, 0] // 8-bit RGB, deflate, no filter, no interlace
	mut png := [u8(0x89), `P`, `N`, `G`, `\r`, `\n`, 0x1a, `\n`]
	gallery_chunk(mut png, 'IHDR', header)
	gallery_chunk(mut png, 'IDAT', zlib.compress(raw)!)
	gallery_chunk(mut png, 'IEND', []u8{})
	os.write_file_array(path, png)!
}

fn gallery_chunk(mut out []u8, kind string, data []u8) {
	gallery_put_be32(mut out, u32(data.len))
	mut body := kind.bytes()
	body << data
	out << body
	gallery_put_be32(mut out, crc32.sum(body))
}

fn gallery_put_be32(mut out []u8, value u32) {
	out << u8(value >> 24)
	out << u8(value >> 16)
	out << u8(value >> 8)
	out << u8(value)
}
