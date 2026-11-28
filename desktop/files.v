// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// A file browser, built into the desktop.
//
// Unlike the calculator it is not a ui2 example but Vinix's own, and it reads
// a real filesystem: the listing comes from the kernel's getdents64 through
// musl's readdir, and each entry is stat'd for its size. It satisfies the same
// NativeApp interface a ui2 application does, so its process speaks the same
// compositor protocol and the window manager knows nothing about files.
module main

import ui2

// Longer than any name the kernel's Dirent can hold, so a listing never
// truncates one.
const max_name_len = 256

// A directory with more entries than this is listed no further. Vinix has no
// directory that large, and the cap keeps one pathological read from stalling
// the compositor for a whole frame.
const max_entries = 4096

struct FileEntry {
mut:
	name     string
	is_dir   bool
	size     u64
	modified i64
	// Cached because these strings are stable until a new directory is
	// read, while the element tree is rebuilt whenever desktop state changes.
	row_action    string
	size_text     string
	modified_text string
	kind_text     string
}

// FileBrowser is the model: where it is, what is there, and how far down the
// list has been scrolled.
struct FileBrowser {
mut:
	path              string = '/'
	entries           []FileEntry
	show_hidden       bool
	action_prefix     string
	tz_offset_seconds i64
	sort_column       FilesListSortColumn
	sort_descending   bool
	scroll            int
	error             string
	// The directory error names, kept so the message can be made again in
	// another language. Owned; empty when there is no error to remake.
	error_path string
	// The language the entries' date, kind and size text and the error were
	// made in. follow_language remakes them when the desktop's differs.
	language DesktopLanguage = desktop_language
	// Row the pointer is over, or -1. Kept here rather than in the desktop's
	// hover state because rows are the application's, not the chrome's.
	hover_row    int = -1
	selected_row int = -1
}

// join builds a child path without the doubled slash that string concatenation
// would give at the root.
fn join_path(dir string, name string) string {
	return files_child_path(dir, name)
}

// Keep repeated row paths distinct from V3's os.join_path intrinsic, whose
// promoted builder header is not released by its manual-free implementation.
fn files_child_path(dir string, name string) string {
	if dir.ends_with('/') {
		return dir + name
	}
	return '${dir}/${name}'
}

fn parent_path(path string) string {
	trimmed := path.trim_right('/')
	index := trimmed.last_index('/') or { return '/' }
	if index == 0 {
		return '/'
	}
	return trimmed[..index]
}

fn file_path_name(path string) string {
	if path == '/' {
		return path
	}
	index := path.last_index('/') or { return path }
	if index + 1 >= path.len {
		return path
	}
	return path[index + 1..]
}

// read_file_entries is shared by the list and Miller-column views. The action
// prefix is part of the cached row ids, so every visible column can route a
// click without allocating an action string on each compositor rebuild.
fn read_file_entries(path string, action_prefix string) ?[]FileEntry {
	return read_file_entries_filtered(path, action_prefix, false, 0)
}

fn read_file_entries_filtered(path string, action_prefix string, show_hidden bool,
	tz_offset_seconds i64) ?[]FileEntry {
	dir := desktop_opendir(path)
	if dir == unsafe { nil } {
		return none
	}

	mut entries := []FileEntry{}
	unsafe { entries.flags |= .noslices }
	mut buffer := [max_name_len]u8{}
	mut names := unsafe { (&buffer[0]).vbytes(buffer.len) }
	for entries.len < max_entries {
		if !desktop_readdir(dir, mut names) {
			break
		}
		name := unsafe { cstring_to_vstring(&char(&buffer[0])) }
		// `.` says nothing, and `..` is the Up button's job.
		if name == '.' || name == '..' || (!show_hidden && name.starts_with('.')) {
			unsafe { name.free() }
			continue
		}
		mut size := u64(0)
		mut is_dir := false
		mut modified := i64(-1)
		full := join_path(path, name)
		if info := desktop_stat(full) {
			size = info.size
			is_dir = info.is_dir
			modified = info.modified
		}
		unsafe { full.free() }
		// Unreadable entries remain visible, with unknown type and size.
		entries << FileEntry{
			name:          name
			is_dir:        is_dir
			size:          size
			modified:      modified
			modified_text: files_list_modified_text(modified, tz_offset_seconds)
			kind_text:     files_list_kind_text(name, is_dir)
		}
	}
	desktop_closedir(dir)

	// Directories first, then by name — the order a listing is read in is
	// whatever the filesystem happens to store, which is no order at all.
	entries.sort_with_compare(fn (a &FileEntry, b &FileEntry) int {
		if a.is_dir != b.is_dir {
			return if a.is_dir { -1 } else { 1 }
		}
		return compare_strings(a.name, b.name)
	})
	prepare_file_rows(mut entries, action_prefix)
	return entries
}

// read replaces the listing with the contents of `path`. A directory it cannot
// open leaves the browser where it was and says so, rather than emptying the
// window and looking like the directory is empty.
fn (mut b FileBrowser) read(path string) {
	prefix := if b.action_prefix.len > 0 { b.action_prefix } else { files_action_row }
	entries := read_file_entries_filtered(path, prefix, b.show_hidden, b.tz_offset_seconds) or {
		unsafe {
			b.error.free()
			b.error_path.free()
		}
		b.error = tr_fill('files.cannot_open', path)
		b.error_path = path.clone()
		return
	}

	b.free_entries()
	unsafe {
		b.path.free()
		b.error.free()
		b.error_path.free()
	}
	b.path = path
	b.entries = entries
	b.scroll = 0
	b.error = ''
	b.error_path = ''
	// Freshly read entries are in the current language, and so is any
	// entry text relabel_entries would otherwise remake.
	b.language = desktop_language
	b.hover_row = -1
	b.selected_row = -1
	if b.sort_column != .name || b.sort_descending {
		b.apply_list_sort()
	}
}

fn prepare_file_rows(mut entries []FileEntry, action_prefix string) {
	for index in 0 .. entries.len {
		if entries[index].row_action.len == 0 {
			index_text := index.str()
			entries[index].row_action = action_prefix + index_text
			unsafe { index_text.free() }
		}
		if !entries[index].is_dir && entries[index].size_text.len == 0 {
			entries[index].size_text = human_size(entries[index].size)
		}
	}
}

fn (mut b FileBrowser) free_entries() {
	for index in 0 .. b.entries.len {
		unsafe {
			b.entries[index].name.free()
			b.entries[index].row_action.free()
			b.entries[index].size_text.free()
			b.entries[index].modified_text.free()
			b.entries[index].kind_text.free()
		}
	}
	if b.entries.cap > 0 {
		unsafe { b.entries.free() }
	}
}

fn (mut b FileBrowser) enter(index int) {
	if index < 0 || index >= b.entries.len {
		return
	}
	entry := b.entries[index]
	if !entry.is_dir {
		return
	}
	b.read(join_path(b.path, entry.name))
}

fn (mut b FileBrowser) go_up() {
	if b.path == '/' {
		return
	}
	// parent_path may be a slice of b.path. read() takes ownership of its
	// argument and releases the old b.path, so passing that slice directly
	// leaves the new path pointing into freed storage.
	b.read(parent_path(b.path).clone())
}

// human_size keeps a listing's last column narrow. Sizes are shown to three
// significant figures at most, which is as much as anyone reads at a glance.
// The units and the decimal separator are the desktop language's (1,5 МБ).
fn human_size(size u64) string {
	if size < 1024 {
		bytes := size.str()
		text := tr_fill('files.size.bytes', bytes)
		unsafe { bytes.free() }
		return text
	}
	mut value := f64(size) / 1024.0
	mut unit := 0
	for value >= 1024.0 && unit + 1 < file_size_unit_count {
		value /= 1024.0
		unit++
	}
	if value < 10.0 {
		tenths := int(value * 10.0 + 0.5)
		whole := (tenths / 10).str()
		fraction := (tenths % 10).str()
		text := tr_fill3('files.size.decimal', whole, fraction, file_size_unit(unit))
		unsafe {
			whole.free()
			fraction.free()
		}
		return text
	}
	whole := int(value).str()
	text := tr_fill2('files.size.whole', whole, file_size_unit(unit))
	unsafe { whole.free() }
	return text
}

// KB, MB, GB and TB, in that order.
const file_size_unit_count = 4

fn file_size_unit(unit int) string {
	return match unit {
		0 { tr('files.unit.kb') }
		1 { tr('files.unit.mb') }
		2 { tr('files.unit.gb') }
		else { tr('files.unit.tb') }
	}
}

// ── The native application ────────────────────────────────────────

const files_action_up = 'files.up'
const files_action_row = 'files.row.'
const files_action_view_list = 'files.view.list'
const files_action_view_columns = 'files.view.columns'
const files_action_view_commander = 'files.view.commander'
const files_action_pane_left = 'files.pane.left'
const files_action_pane_right = 'files.pane.right'
const files_action_pane_left_row = 'files.pane.left.row.'
const files_action_pane_right_row = 'files.pane.right.row.'
const files_action_settings = 'files.settings.open'
const files_action_tag_prefix = 'files.tag.'
const files_action_tag_row = 'files.tag.row.'
const files_action_column_row = 'files.column.row.'
const files_action_scrollbar = 'files.scrollbar'

// Whether this Files process looks like Finder in Catalina, as it does under
// the desktop's macOS theme. Every request carries the desktop's settings, and
// Files follows them before it lays itself out or reads a click, the way it
// follows desktop_language.
__global files_catalina = false

fn files_follow_theme(theme ThemeKind) {
	// A compositor that cannot draw Finder's toolbar keeps Files as it was.
	files_catalina = theme == .macos && app_compositor_features & app_feature_toolbar != 0
}

fn files_row_height() int {
	return if files_catalina { finder_row_height } else { 24 }
}

// files_header_height is the toolbar's. Finder's hangs below the title bar,
// which the compositor draws over the top of it.
fn files_header_height() int {
	return if files_catalina { finder_toolbar_height } else { 38 }
}

fn files_list_header_height() int {
	return if files_catalina { finder_list_header_height } else { 28 }
}

// files_sidebar_width is where the listing starts.
fn files_sidebar_width() int {
	return if files_catalina { finder_sidebar_width + 1 } else { 152 }
}

const files_pane_header_height = 27
const files_padding = 10
const files_column_min_width = 200
// The toolbar's borderless buttons, and the segments of its view switcher.
const files_toolbar_button_width = 28
const files_toolbar_button_height = 24
const files_toolbar_button_top = 7
const files_toolbar_back_x = 8
const files_toolbar_up_x = files_toolbar_back_x + 2 * files_toolbar_button_width + 4
const files_toolbar_gap = 8
const files_segment_width = 30
const files_segment_inset = 2
const files_segment_track_width = 3 * files_segment_width + 2 * files_segment_inset
const files_path_left = files_toolbar_up_x + files_toolbar_button_width + 8
const files_path_top = 8
const files_path_height = 22
const files_horizontal_bar_height = 20
const files_scrollbar_width = 8
const files_scrollbar_min_thumb = 20
const files_sidebar_min_window_width = 360
const files_sidebar_row_height = 29

struct FilesLocation {
	// English, like the folder's name; the sidebar shows display_title().
	title  string
	path   string
	icon   string
	action string
}

// The sidebar's folders are the user's, in /home/<user>: see
// desktop_use_user_home.
__global files_locations = []FilesLocation{}

fn files_locations_in(home string) []FilesLocation {
	return [
		FilesLocation{ title: 'Home', path: home, icon: 'builtin:home', action: 'files.location.home' },
		FilesLocation{ title: 'Desktop', path: '${home}/Desktop', icon: 'builtin:desktop', action: 'files.location.desktop' },
		FilesLocation{ title: 'Documents', path: '${home}/Documents', icon: 'builtin:documents', action: 'files.location.documents' },
		FilesLocation{ title: 'Downloads', path: '${home}/Downloads', icon: 'builtin:downloads', action: 'files.location.downloads' },
		FilesLocation{ title: 'Pictures', path: '${home}/Pictures', icon: 'builtin:folder', action: 'files.location.pictures' },
		FilesLocation{ title: 'Music', path: '${home}/Music', icon: 'builtin:folder', action: 'files.location.music' },
		FilesLocation{ title: 'Computer', path: '/', icon: 'builtin:drive', action: 'files.location.computer' },
	]
}

// display_title is the location's name in the desktop's language. The folders
// themselves keep their English names on disk; only the label is translated.
fn (l &FilesLocation) display_title() string {
	return match l.action {
		'files.location.home' { tr('files.location.home') }
		'files.location.desktop' { tr('files.location.desktop') }
		'files.location.documents' { tr('files.location.documents') }
		'files.location.downloads' { tr('files.location.downloads') }
		'files.location.pictures' { tr('files.location.pictures') }
		'files.location.music' { tr('files.location.music') }
		'files.location.computer' { tr('files.location.computer') }
		else { l.title }
	}
}

fn files_content_left(width int) int {
	return if width >= files_sidebar_min_window_width { files_sidebar_width() } else { 0 }
}

// files_toolbar_views_x is where the view switcher starts. Settings and Get
// Info follow it, the last ending as far from the edge as Back starts.
fn files_toolbar_views_x(width int) int {
	return width - files_toolbar_back_x - 2 * files_toolbar_button_width - files_toolbar_gap - files_segment_track_width
}

fn files_segment_x(views_x int, index int) int {
	return views_x + files_segment_inset + index * files_segment_width
}

fn files_path_width(width int) int {
	right := files_toolbar_views_x(width) - 12
	return if right > files_path_left { right - files_path_left } else { 1 }
}

enum FilesViewMode {
	list
	columns
	commander
}

// One retained directory listing in Miller-column mode. A stable id, rather
// than the array position, is embedded in every row action so truncating the
// columns to follow another branch never invalidates the remaining actions.
struct MillerColumn {
mut:
	id           int
	browser      FileBrowser
	selected_row int = -1
}

fn (mut c MillerColumn) release() {
	c.browser.free_entries()
	unsafe {
		c.browser.path.free()
		c.browser.error.free()
		c.browser.error_path.free()
	}
}

struct FileBrowserApp {
mut:
	browser        FileBrowser
	settings       FilesSettings
	active_tag_id  int = -1
	sidebar_scroll int
	// Rows the window last had space for, so scrolling can clamp against the
	// window as it actually is rather than as it was when it opened.
	visible_rows           int = 1
	view_mode              FilesViewMode
	tz_offset_seconds      i64
	dual_left              FileBrowser
	dual_right             FileBrowser
	dual_initialized       bool
	active_pane            int
	columns                []MillerColumn
	next_column_id         int = 1
	column_offset          int
	column_width           int
	viewport_width         int
	rows_top               int
	rows_height            int
	reveal_last_column     bool
	horizontal_drag        bool
	horizontal_drag_x      int
	horizontal_drag_offset int
	vertical_drag_id       int = -2 // -2: none, -1: list, otherwise a MillerColumn id
	vertical_drag_y        int
	vertical_drag_scroll   int
	path_offset            int
	path_content_width     int
	path_viewport_width    int
	path_drag              bool
	path_drag_x            int
	path_drag_offset       int
	reveal_path_end        bool
	// Finder's Back and Forward; see note_location. Owned paths, oldest first.
	history_back    []string
	history_forward []string
	history_path    string
	// Finder's search field, which narrows the folder being shown to the
	// names containing its text. See files_finder.v.
	search         []u8
	search_focused bool
	// What the search narrowed: a Miller column's id, -1 for the list, -3 and
	// -4 for the commander's panes, -2 for nothing.
	search_column int = -2
	// The horizontal scroller's track, as the last build laid it out.
	hbar_x      int
	hbar_width  int
	hbar_top    int
	hbar_bottom int
	// Finder's title for the folder, and the folder and language it is for.
	title          string
	title_path     string
	title_language DesktopLanguage
	tag_actions    map[int]string
	info           FilesInfoPanel
}

/* fn open_files(mut _ Desktop) !NativeApp {
	mut app := &FileBrowserApp{}
	// Open on the home directory, the way every file manager does. It is also
	// the only writable, persistent part of this machine -- the rest of the
	// tree is the immutable system image -- so it is where a file the user
	// saves or edits actually is. Up still reaches `/`.
	app.browser.read(desktop_home)
	if app.browser.error != '' {
		// A system without the home directory is still browsable from the root.
		unsafe { app.browser.error.free() }
		app.browser.error = ''
		app.browser.read('/')
	}
	if app.browser.error != '' {
		return error(app.browser.error)
	}
	return app
} */

fn (mut a FileBrowserApp) new_miller_column(path string) MillerColumn {
	id := a.next_column_id
	a.next_column_id++
	id_text := id.str()
	row_prefix := '${files_action_column_row}${id_text}.'
	entries := read_file_entries_filtered(path, row_prefix, a.settings.show_hidden,
		a.tz_offset_seconds) or {
		error_text := tr_fill('files.cannot_open', path)
		unsafe {
			id_text.free()
			row_prefix.free()
		}
		return MillerColumn{
			id:      id
			browser: FileBrowser{
				path:       path
				error:      error_text
				error_path: path.clone()
			}
		}
	}
	unsafe {
		id_text.free()
		row_prefix.free()
	}
	return MillerColumn{
		id:      id
		browser: FileBrowser{
			path:              path
			entries:           entries
			tz_offset_seconds: a.tz_offset_seconds
		}
	}
}

fn (mut a FileBrowserApp) free_miller_columns_from(start int) {
	mut first := start
	if first < 0 {
		first = 0
	}
	if first >= a.columns.len {
		return
	}
	for index := a.columns.len - 1; index >= first; index-- {
		a.columns[index].release()
		a.columns.delete(index)
	}
}

fn (mut a FileBrowserApp) free_miller_columns() {
	a.free_miller_columns_from(0)
}

fn (mut a FileBrowserApp) find_miller_entry(column int, name string) int {
	if column < 0 || column >= a.columns.len {
		return -1
	}
	for index, entry in a.columns[column].browser.entries {
		if entry.is_dir && entry.name == name {
			return index
		}
	}
	return -1
}

// Rebuild the chain from the filesystem root to the current directory so a
// deep path has its full history available to the horizontal scrollbar.
fn (mut a FileBrowserApp) reset_miller_columns(path string) {
	a.free_miller_columns()
	a.column_offset = 0
	a.reveal_last_column = true
	a.reveal_path_end = true
	mut paths := []string{}
	mut ancestor := path.clone()
	for {
		paths << ancestor
		if ancestor == '/' {
			break
		}
		ancestor = parent_path(ancestor).clone()
	}
	for index := paths.len - 1; index >= 0; index-- {
		if a.columns.len > 0 {
			parent_index := a.columns.len - 1
			a.columns[parent_index].selected_row = a.find_miller_entry(parent_index,
				file_path_name(paths[index]))
		}
		// []string.free() releases its elements; columns keep separate copies.
		a.columns << a.new_miller_column(paths[index].clone())
	}
	unsafe { paths.free() }
}

fn (mut a FileBrowserApp) set_view_mode(mode FilesViewMode) {
	a.active_tag_id = -1
	if mode == a.view_mode {
		return
	}
	a.end_search()
	if a.view_mode == .commander {
		a.browser.read(a.current_path().clone())
	}
	if a.view_mode == .columns && a.columns.len > 0 {
		a.browser.read(a.columns.last().browser.path.clone())
	}
	a.free_miller_columns()
	if mode == .columns {
		a.reset_miller_columns(a.browser.path)
		a.view_mode = .columns
		return
	}
	if mode == .commander {
		if !a.dual_initialized {
			a.dual_left.action_prefix = files_action_pane_left_row
			a.dual_right.action_prefix = files_action_pane_right_row
			a.dual_left.show_hidden = a.settings.show_hidden
			a.dual_right.show_hidden = a.settings.show_hidden
			a.dual_left.tz_offset_seconds = a.tz_offset_seconds
			a.dual_right.tz_offset_seconds = a.tz_offset_seconds
			a.dual_left.read(a.browser.path.clone())
			a.dual_right.read(a.browser.path.clone())
			a.dual_initialized = true
		} else if (a.active_pane == 0 && a.dual_left.path != a.browser.path)
			|| (a.active_pane == 1 && a.dual_right.path != a.browser.path) {
			// A single-pane view may have navigated since commander was last shown.
			// Follow that location in the active pane and retain the other pane.
			a.navigate_commander_active_to(a.browser.path)
		}
		a.view_mode = .commander
		return
	}
	a.view_mode = .list
}

fn (a &FileBrowserApp) current_path() string {
	if a.view_mode == .commander && a.dual_initialized {
		return if a.active_pane == 0 { a.dual_left.path } else { a.dual_right.path }
	}
	if a.view_mode == .columns && a.columns.len > 0 {
		return a.columns.last().browser.path
	}
	return a.browser.path
}

fn (mut a FileBrowserApp) navigate_to(path string) {
	a.active_tag_id = -1
	if a.view_mode == .commander {
		a.navigate_commander_active_to(path)
		return
	}
	// read() takes ownership on success. Sidebar paths are shared constants.
	owned := path.clone()
	a.browser.read(owned)
	if a.browser.error != '' {
		unsafe { owned.free() }
		return
	}
	if a.view_mode == .columns {
		a.reset_miller_columns(path)
	}
}

fn (mut a FileBrowserApp) navigate_commander_active_to(path string) {
	owned := path.clone()
	if a.active_pane == 0 {
		a.dual_left.read(owned)
		if a.dual_left.error != '' { unsafe { owned.free() } }
	} else {
		a.dual_right.read(owned)
		if a.dual_right.error != '' { unsafe { owned.free() } }
	}
}

fn (a &FileBrowserApp) sidebar(height int) ui2.Element {
	mut rows := frame_elements(files_locations.len + a.settings.tags.len + 4)
	rows << ui2.label('', tr('files.sidebar.favorites'), ui2.rect(14, f64(10 - a.sidebar_scroll), files_sidebar_width() - 28, 20), ui2.TextStyle{
		color: body_muted
		size:  11
		bold:  true
	})
	for index, location in files_locations {
		if index == files_locations.len - 1 {
			rows << ui2.label('', tr('files.sidebar.locations'), ui2.rect(14, f64(225 - a.sidebar_scroll), files_sidebar_width() - 28, 20), ui2.TextStyle{
				color: body_muted
				size:  11
				bold:  true
			})
		}
		y := (if index == files_locations.len - 1 {
			250
		} else {
			35 + index * files_sidebar_row_height
		}) - a.sidebar_scroll
		if y + files_sidebar_row_height > height || y < 0 {
			continue
		}
		selected := a.current_path() == location.path
		mut contents := frame_elements(2)
		contents << ui2.button_with_image('', '', location.icon, ui2.rect(16, 5, 18, 18), ui2.BoxStyle{
			transparent: true
		}, ui2.TextStyle{
			color: files_sidebar_icon
		})
		contents << ui2.label('', location.display_title(), ui2.rect(43, 0, files_sidebar_width() - 48, files_sidebar_row_height), ui2.TextStyle{
			color: body_text
			size:  12
		})
		rows << ui2.clickable_view(location.action, ui2.rect(0, f64(y), files_sidebar_width(), files_sidebar_row_height), ui2.BoxStyle{
			bg:          files_sidebar_selected
			transparent: !selected
		}, contents)
	}
	mut tag_row := 0
	for tag in a.settings.tags {
		if !tag.sidebar { continue }
		if tag_row == 0 {
			rows << ui2.label('', tr('files.settings.tags'), ui2.rect(14, f64(290 - a.sidebar_scroll), files_sidebar_width() - 28, 20), ui2.TextStyle{
				color: body_muted
				size:  11
				bold:  true
			})
		}
		y := 313 + tag_row * files_sidebar_row_height - a.sidebar_scroll
		tag_row++
		if y + files_sidebar_row_height > height || y < 0 { continue }
		mut contents := frame_elements(2)
		contents << ui2.view('', ui2.rect(20, 10, 9, 9), ui2.BoxStyle{ bg: tag.color, radius: 5 }, [])
		contents << ui2.label('', tag.display_name(), ui2.rect(42, 0, files_sidebar_width() - 47, files_sidebar_row_height), ui2.TextStyle{
			color: body_text
			size:  12
		})
		rows << ui2.clickable_view('${files_action_tag_prefix}${tag.id}', ui2.rect(0, f64(y), files_sidebar_width(), files_sidebar_row_height), ui2.BoxStyle{
			bg:          files_sidebar_selected
			transparent: a.active_tag_id != tag.id
		}, contents)
	}
	return ui2.clickable_view('files.sidebar', ui2.rect(0, files_header_height(), files_sidebar_width(), f64(height)), ui2.BoxStyle{
		bg: files_sidebar_bg
	}, rows)
}

fn (mut a FileBrowserApp) screen_with_sidebar(width int, height int, mut children []ui2.Element) ui2.Element {
	content_left := files_content_left(width)
	if content_left > 0 && files_catalina {
		children << a.finder_sidebar(height - files_header_height())
		children << ui2.view('', ui2.rect(finder_sidebar_width, f64(files_header_height()), 1,
			f64(height - files_header_height())), ui2.BoxStyle{
			bg: finder_sidebar_rule
		}, [])
		a.build_info_overlay(mut children, width, height)
		return ui2.screen(files_row_base, children)
	}
	if content_left > 0 {
		children << a.sidebar(height - files_header_height())
		children << ui2.view('', ui2.rect(f64(content_left), files_header_height(), 1,
			f64(height - files_header_height())), ui2.BoxStyle{
			bg: body_rule
		}, [])
	}
	a.build_info_overlay(mut children, width, height)
	return ui2.screen(app_surface, children)
}

// Finder stripes continue below the last file and keep their parity when the
// list scrolls. Paint them behind the interactive rows so hover still wins.
fn files_zebra_background(mut children []ui2.Element, x int, top int, width int, height int, first_row int) {
	if width <= 0 || height <= 0 {
		return
	}
	children << ui2.view('', ui2.rect(f64(x), f64(top), f64(width), f64(height)), ui2.BoxStyle{
		bg: files_row_base
	}, [])
	for slot := 0; slot * files_row_height() < height; slot++ {
		if (first_row + slot) % 2 == 0 {
			continue
		}
		remaining := height - slot * files_row_height()
		stripe_height := if remaining < files_row_height() { remaining } else { files_row_height() }
		children << ui2.view('', ui2.rect(f64(x), f64(top + slot * files_row_height()), f64(width), f64(stripe_height)), ui2.BoxStyle{
			bg: files_row_alt
		}, [])
	}
}

fn (mut a FileBrowserApp) go_up_miller() {
	if a.columns.len == 0 {
		a.reset_miller_columns(a.browser.path)
		return
	}
	if a.columns.len > 1 {
		a.free_miller_columns_from(a.columns.len - 1)
		a.columns[a.columns.len - 1].selected_row = -1
		a.reveal_path_end = true
		return
	}
	path := a.columns[0].browser.path
	if path == '/' {
		return
	}
	parent := parent_path(path).clone()
	a.free_miller_columns()
	a.columns << a.new_miller_column(parent)
	a.reveal_path_end = true
}

fn (mut a FileBrowserApp) clamp_column_scroll(index int) {
	if index < 0 || index >= a.columns.len {
		return
	}
	max_scroll := a.columns[index].browser.entries.len - a.visible_rows
	if a.columns[index].browser.scroll > max_scroll {
		a.columns[index].browser.scroll = max_scroll
	}
	if a.columns[index].browser.scroll < 0 {
		a.columns[index].browser.scroll = 0
	}
}

fn (mut a FileBrowserApp) select_miller_row(column_id int, row int) {
	mut column_index := -1
	for index, column in a.columns {
		if column.id == column_id {
			column_index = index
			break
		}
	}
	if column_index < 0 || row < 0 || row >= a.columns[column_index].browser.entries.len {
		return
	}

	entry := a.columns[column_index].browser.entries[row]
	a.columns[column_index].selected_row = row
	a.free_miller_columns_from(column_index + 1)
	if !entry.is_dir {
		return
	}
	child := join_path(a.columns[column_index].browser.path, entry.name)
	a.columns << a.new_miller_column(child)
	a.reveal_last_column = true
	a.reveal_path_end = true
}

struct MillerRowAction {
	column_id int
	row       int
}

fn parse_miller_row_action(event_id string) ?MillerRowAction {
	if !event_id.starts_with(files_action_column_row) {
		return none
	}
	rest := event_id[files_action_column_row.len..]
	dot := rest.index('.') or { return none }
	column_id := rest[..dot].int()
	row := rest[dot + 1..].int()
	if column_id <= 0 || row < 0 {
		return none
	}
	return MillerRowAction{
		column_id: column_id
		row:       row
	}
}

fn files_clamp(value int, maximum int) int {
	return if value < 0 {
		0
	} else if value > maximum {
		maximum
	} else {
		value
	}
}

// Returns the thumb's position and length within a track. The same geometry
// drives painting and pointer handling, so the visible thumb is the hit area.
fn files_scroll_thumb(track int, visible int, total int, offset int) (int, int) {
	if track <= 0 || total <= visible || visible <= 0 {
		return 0, 0
	}
	mut length := track * visible / total
	if length < files_scrollbar_min_thumb {
		length = files_scrollbar_min_thumb
	}
	if length > track {
		length = track
	}
	position := files_clamp(offset, total - visible) * (track - length) / (total - visible)
	return position, length
}

fn (a &FileBrowserApp) max_column_offset() int {
	content_width := a.columns.len * a.column_width
	return if content_width > a.viewport_width { content_width - a.viewport_width } else { 0 }
}

fn (a &FileBrowserApp) max_path_offset() int {
	return if a.path_content_width > a.path_viewport_width {
		a.path_content_width - a.path_viewport_width
	} else {
		0
	}
}

fn (a &FileBrowserApp) pointer_over_path(x int, y int) bool {
	return x >= files_path_left && x < files_path_left + a.path_viewport_width
		&& y >= files_path_top && y < files_path_top + files_path_height
}

fn (mut a FileBrowserApp) build(size ui2.Rect) !ui2.Element {
	a.follow_language()
	prepare_file_rows(mut a.browser.entries, files_action_row)
	a.note_location()
	if files_catalina {
		return a.build_finder(size)
	}
	width := int(size.width)
	height := int(size.height)
	content_left := files_content_left(width)
	content_width := width - content_left
	inner := content_width - 2 * files_padding
	if a.view_mode == .columns && a.columns.len == 0 {
		a.reset_miller_columns(a.browser.path)
	}
	mut slot_count := 1
	if a.view_mode == .columns && content_width >= files_column_min_width {
		slot_count = content_width / files_column_min_width
	}
	a.viewport_width = content_width
	a.column_width = content_width / slot_count
	a.path_viewport_width = files_path_width(width)
	if a.view_mode == .columns {
		// The path is drawn untruncated inside a clipped strip. Give it a
		// conservative glyph width so even wide names fit its virtual label.
		path_pixels := a.current_path().len * 12
		visible_path := a.path_viewport_width
		a.path_content_width = if path_pixels > visible_path { path_pixels } else { visible_path }
		if a.reveal_path_end {
			a.path_offset = a.max_path_offset()
			a.reveal_path_end = false
		} else {
			a.path_offset = files_clamp(a.path_offset, a.max_path_offset())
		}
	}
	column_max := a.max_column_offset()
	if a.reveal_last_column {
		a.column_offset = column_max
		a.reveal_last_column = false
	} else {
		a.column_offset = files_clamp(a.column_offset, column_max)
	}
	a.rows_top = files_header_height()
	if a.view_mode == .commander {
		a.rows_top += files_pane_header_height
	} else if a.view_mode == .list && a.active_tag_id < 0 {
		a.rows_top += files_list_header_height()
	}
	bar_height := if a.view_mode == .columns && column_max > 0 {
		files_horizontal_bar_height
	} else {
		0
	}
	bottom_padding := if a.view_mode == .columns { files_padding } else { 0 }
	a.rows_height = height - a.rows_top - bar_height - bottom_padding
	if a.rows_height < files_row_height() {
		a.rows_height = files_row_height()
	}
	a.visible_rows = a.rows_height / files_row_height()
	if a.visible_rows < 1 {
		a.visible_rows = 1
	}
	a.hbar_x = content_left + files_padding
	a.hbar_width = a.viewport_width - 2 * files_padding
	a.hbar_top = height - files_horizontal_bar_height
	a.hbar_bottom = height - files_padding / 2
	if a.view_mode == .list {
		a.clamp_scroll()
	}
	mut children := frame_elements(a.visible_rows * (slot_count + 2) + 22)

	// Header: Back, Forward and Up, where we are, then the views as one
	// segmented control, the settings and Get Info.
	back_icon := files_toolbar_image('builtin:toolbar_back', 'builtin:arrow_left')
	forward_icon := files_toolbar_image('builtin:toolbar_forward', 'builtin:arrow_right')
	up_icon := files_toolbar_image('builtin:toolbar_up', 'builtin:arrow_up')
	children << files_toolbar_button(files_action_back, tr('files.toolbar.back'), back_icon,
		files_toolbar_back_x, a.history_back.len > 0)
	children << files_toolbar_button(files_action_forward, tr('files.toolbar.forward'),
		forward_icon, files_toolbar_back_x + files_toolbar_button_width, a.history_forward.len > 0)
	children << files_toolbar_button(files_action_up, tr('files.toolbar.up'), up_icon,
		files_toolbar_up_x, a.current_path() != '/' || a.active_tag_id >= 0)
	views_x := files_toolbar_views_x(width)
	selected := match a.view_mode {
		.commander { 0 }
		.list { 1 }
		.columns { 2 }
	}
	files_view_groove(mut children, views_x, selected)
	panes_icon := files_toolbar_image('builtin:toolbar_panes', 'builtin:dual_pane')
	list_icon := files_toolbar_image('builtin:toolbar_list', 'builtin:list_view')
	columns_icon := files_toolbar_image('builtin:toolbar_columns', 'builtin:column_view')
	children << files_view_button(files_action_view_commander, tr('files.toolbar.commander'),
		panes_icon, files_segment_x(views_x, 0), selected == 0)
	children << files_view_button(files_action_view_list, tr('files.toolbar.list'), list_icon,
		files_segment_x(views_x, 1), selected == 1)
	children << files_view_button(files_action_view_columns, tr('files.toolbar.columns'),
		columns_icon, files_segment_x(views_x, 2), selected == 2)
	settings_x := views_x + files_segment_track_width + files_toolbar_gap
	gear_icon := files_toolbar_image('builtin:toolbar_gear', 'builtin:finder_gear')
	children << files_toolbar_button(files_action_settings, tr('files.toolbar.settings'),
		gear_icon, settings_x, true)
	mut info := files_toolbar_button(files_action_info, tr('files.info.title'),
		files_toolbar_image('builtin:toolbar_info', ''), settings_x + files_toolbar_button_width,
		true)
	if info.image_path.len == 0 {
		// Such a compositor has no circled i: a lettered one, as Finder's.
		info = ui2.Element{
			...info
			text:       tr('files.info.symbol')
			text_style: ui2.TextStyle{
				color: files_toolbar_glyph
				size:  14
				bold:  true
				align: .center
			}
		}
	}
	children << info
	if a.view_mode != .columns {
		children << ui2.label('', a.current_path(), ui2.rect(files_path_left, files_path_top,
			f64(a.path_viewport_width), files_path_height), ui2.TextStyle{
			color: body_heading
			size:  13
			bold:  true
		})
	} else {
		// The path shares the toolbar with Up and the view buttons. Navigation
		// reveals its end; dragging or wheeling reaches earlier segments.
		mut path_children := frame_elements(1)
		path_children << ui2.label('', a.current_path(), ui2.rect(f64(-a.path_offset), 0,
			f64(a.path_content_width), files_path_height), ui2.TextStyle{
			color: body_heading
			size:  13
			bold:  true
		})
		children << ui2.Element{
			...ui2.view('', ui2.rect(files_path_left, files_path_top,
				f64(a.path_viewport_width), files_path_height), ui2.BoxStyle{
				transparent: true
			}, path_children)
			tooltip: a.current_path()
		}
	}
	children << ui2.view('', ui2.rect(0, f64(a.rows_top - 1), f64(width), 1), ui2.BoxStyle{
		bg: body_rule
	}, [])

	if a.view_mode == .columns {
		return a.build_miller_columns(width, height, mut children)
	}
	if a.view_mode == .commander {
		return a.build_commander(width, height, mut children)
	}
	if a.active_tag_id >= 0 {
		return a.build_tag_results(width, height, mut children)
	}
	layout := files_list_layout(content_width)
	files_list_header(mut children, content_left, content_width, layout, a.browser.sort_column,
		a.browser.sort_descending)
	files_zebra_background(mut children, content_left, a.rows_top, content_width, height - a.rows_top,
		a.browser.scroll)

	if a.browser.error != '' {
		children << ui2.label('', a.browser.error, ui2.rect(f64(content_left + files_padding), f64(a.rows_top + 8), f64(inner), 20), ui2.TextStyle{
			color: files_error
			size:  13
		})
		return a.screen_with_sidebar(width, height, mut children)
	}

	if a.browser.entries.len == 0 {
		children << ui2.label('', tr('files.empty_directory'), ui2.rect(f64(content_left + files_padding), f64(a.rows_top + 8), f64(inner), 20), ui2.TextStyle{
			color: body_muted
			size:  13
		})
		return a.screen_with_sidebar(width, height, mut children)
	}

	// Rows.
	mut row := 0
	for index := a.browser.scroll; index < a.browser.entries.len && row < a.visible_rows; index++ {
		entry := &a.browser.entries[index]
		entry_path := files_child_path(a.browser.path, entry.name)
		tag_color := a.settings.first_color(entry_path)
		y := a.rows_top + row * files_row_height()
		hovered := a.browser.hover_row == index || a.browser.selected_row == index
		row_children := files_list_row_children(entry, &a.settings, tag_color, layout)
		children << ui2.clickable_view(entry.row_action, ui2.rect(f64(content_left), f64(y), f64(content_width), f64(files_row_height())), ui2.BoxStyle{
			bg:          files_row_hover
			transparent: !hovered
		}, row_children)
		unsafe { entry_path.free() }
		row++
	}

	if a.browser.entries.len > a.visible_rows {
		children << files_vertical_scrollbar(width - files_scrollbar_width - 2, a.rows_top,
			a.rows_height, a.visible_rows, a.browser.entries.len, a.browser.scroll)
	}

	return a.screen_with_sidebar(width, height, mut children)
}

// files_toolbar_image is a toolbar icon. A compositor from before the line
// glyphs, which Files can be published to on its own, gets the older glyph.
fn files_toolbar_image(glyph string, older string) string {
	return if app_compositor_extended & app_extended_toolbar_glyphs != 0 { glyph } else { older }
}

// files_toolbar_button is a borderless icon button. Native styling has the
// compositor tint it under the pointer; a disabled one is greyed out.
fn files_toolbar_button(action string, label string, icon string, x int, enabled bool) ui2.Element {
	return ui2.Element{
		...ui2.button_with_image(action, '', icon, ui2.rect(f64(x), files_toolbar_button_top,
			files_toolbar_button_width, files_toolbar_button_height), ui2.BoxStyle{
			transparent: true
			radius:      6
		}, ui2.TextStyle{
			color: if enabled { files_toolbar_glyph } else { files_toolbar_glyph_disabled }
		})
		native_style:        true
		enabled:             enabled
		tooltip:             label
		accessibility_label: label
	}
}

// files_segment_frame is a view segment's frame, inside the groove.
fn files_segment_frame(x int) ui2.Rect {
	return ui2.rect(f64(x), files_toolbar_button_top + files_segment_inset, files_segment_width,
		files_toolbar_button_height - 2 * files_segment_inset)
}

// files_view_groove lays the view switcher's groove, and the shadow under
// its chosen segment, behind the segments themselves.
fn files_view_groove(mut children []ui2.Element, views_x int, selected int) {
	children << ui2.view('', ui2.rect(f64(views_x), files_toolbar_button_top, files_segment_track_width,
		files_toolbar_button_height), ui2.BoxStyle{
		bg:     files_segment_groove
		radius: 7
	}, [])
	chosen := files_segment_frame(files_segment_x(views_x, selected))
	shadow := ui2.rect(chosen.x, chosen.y + 1, chosen.width, chosen.height)
	children << ui2.view('', shadow, ui2.BoxStyle{
		bg:     files_segment_shadow
		radius: 5
	}, [])
}

// files_view_button is one segment of the view switcher: the chosen one is a
// raised white tile, the others are borderless over the groove.
fn files_view_button(action string, label string, icon string, x int, selected bool) ui2.Element {
	face := ui2.BoxStyle{
		bg:          files_segment_selected
		transparent: !selected
		radius:      5
	}
	glyph := ui2.TextStyle{
		color: if selected { files_segment_glyph_selected } else { files_segment_glyph }
	}
	return ui2.Element{
		...ui2.button_with_image(action, '', icon, files_segment_frame(x), face, glyph)
		native_style:        !selected
		tooltip:             label
		accessibility_label: label
		accessibility_value: if selected { tr('settings.choice.selected') } else { '' }
	}
}

fn files_vertical_scrollbar(x int, y int, height int, visible int, total int, scroll int) ui2.Element {
	if files_catalina {
		return finder_vertical_scroller(x + files_scrollbar_width + 2 - finder_scroller_width, y,
			height, visible, total, scroll)
	}
	position, thumb_height := files_scroll_thumb(height, visible, total, scroll)
	mut bar_children := frame_elements(1)
	bar_children << ui2.view('', ui2.rect(1, f64(position), 6, f64(thumb_height)), ui2.BoxStyle{
		bg:     body_muted
		radius: 3
	}, [])
	return ui2.clickable_view(files_action_scrollbar, ui2.rect(f64(x), f64(y), files_scrollbar_width,
		f64(height)), ui2.BoxStyle{
		bg:     body_rule
		radius: 4
	}, bar_children)
}

fn (mut a FileBrowserApp) build_tag_results(width int, height int, mut children []ui2.Element) ui2.Element {
	content_left := files_content_left(width)
	content_width := width - content_left
	index := a.settings.tag_index(a.active_tag_id)
	if index < 0 {
		a.active_tag_id = -1
		return a.screen_with_sidebar(width, height, mut children)
	}
	tag := a.settings.tags[index]
	paths := a.settings.tagged_paths(tag.id)
	defer { unsafe { paths.free() } }
	children << ui2.label('', tag.display_name(), ui2.rect(f64(content_left + 14), f64(a.rows_top + 6), f64(content_width - 28), 20), ui2.TextStyle{
		color: body_heading
		size:  14
		bold:  true
	})
	if paths.len == 0 {
		children << ui2.label('', tr('files.tag_results.empty'), ui2.rect(f64(content_left + 14), f64(a.rows_top + 34), f64(content_width - 28), 20), ui2.TextStyle{
			color: body_muted
			size:  12
		})
		return a.screen_with_sidebar(width, height, mut children)
	}
	visible := if a.visible_rows > 1 { a.visible_rows - 1 } else { 1 }
	a.browser.scroll = files_clamp(a.browser.scroll, if paths.len > visible {
		paths.len - visible
	} else {
		0
	})
	files_zebra_background(mut children, content_left, a.rows_top + 26, content_width,
		height - a.rows_top - 26, a.browser.scroll)
	for slot := 0; slot < visible; slot++ {
		row := a.browser.scroll + slot
		if row >= paths.len { break }
		path := paths[row]
		info := desktop_lstat(path) or { continue }
		mut item := frame_elements(3)
		item << ui2.button_with_image('', '', if info.is_dir {
			'builtin:folder'
		} else {
			'builtin:file'
		}, ui2.rect(10, f64((files_row_height() - 16) / 2), 16, 16), ui2.BoxStyle{ transparent: true }, ui2.TextStyle{
			color: if info.is_dir && a.settings.tint_folders {
				tag.color
			} else if info.is_dir {
				files_folder_icon
			} else {
				files_file_icon
			}
		})
		item << ui2.label('', file_path_name(path), ui2.rect(34, 0, f64(content_width - 80), files_row_height()), ui2.TextStyle{
			color: body_text
			size:  12
		})
		item << ui2.view('', ui2.rect(f64(content_width - 25), f64(files_row_height() / 2 - 3), 7, 7), ui2.BoxStyle{ bg: tag.color, radius: 4 }, [])
		children << ui2.clickable_view('${files_action_tag_row}${row}', ui2.rect(f64(content_left), f64(a.rows_top + 26 + slot * files_row_height()), f64(content_width), files_row_height()), ui2.BoxStyle{
			transparent: true
		}, item)
	}
	if paths.len > visible {
		children << files_vertical_scrollbar(width - files_scrollbar_width - 2, a.rows_top + 26,
			a.rows_height - 26, visible, paths.len, a.browser.scroll)
	}
	return a.screen_with_sidebar(width, height, mut children)
}

fn (mut a FileBrowserApp) build_miller_columns(width int, height int, mut children []ui2.Element) !ui2.Element {
	column_width := a.column_width
	content_left := width - a.viewport_width
	for column_index := 0; column_index < a.columns.len; column_index++ {
		local_x := column_index * column_width - a.column_offset
		if local_x + column_width <= 0 || local_x >= a.viewport_width {
			continue
		}
		x := content_left + local_x
		a.clamp_column_scroll(column_index)
		column := &a.columns[column_index]
		rows_top := a.rows_top
		if column.browser.error != '' {
			children << ui2.label('', column.browser.error, ui2.rect(f64(x + files_padding), f64(rows_top + 8), f64(column_width - 2 * files_padding), 36), ui2.TextStyle{
				color: files_error
				size:  12
				lines: 2
			})
		} else if column.browser.entries.len == 0 {
			children << ui2.label('', tr('files.column.empty'), ui2.rect(f64(x + files_padding), f64(rows_top + 8), f64(column_width - 2 * files_padding), 20), ui2.TextStyle{
				color: body_muted
				size:  12
			})
		} else {
			mut row_slot := 0
			for entry_index := column.browser.scroll; entry_index < column.browser.entries.len && row_slot < a.visible_rows; entry_index++ {
				entry := &column.browser.entries[entry_index]
				entry_path := files_child_path(column.browser.path, entry.name)
				tag_color := a.settings.first_color(entry_path)
				y := rows_top + row_slot * files_row_height()
				selected := column.selected_row == entry_index
				mut row_children := frame_elements(3)
				row_children << ui2.button_with_image('', '', if entry.is_dir {
					'builtin:folder'
				} else {
					'builtin:file'
				}, ui2.rect(f64(files_padding), 4, 16, 16), ui2.BoxStyle{
					transparent: true
				}, ui2.TextStyle{
					color: if entry.is_dir && a.settings.tint_folders && tag_color != 0 {
						tag_color
					} else if entry.is_dir {
						files_folder_icon
					} else {
						files_file_icon
					}
				})
				row_children << ui2.label('', entry.name, ui2.rect(f64(files_padding + 24), 0, f64(column_width - 2 * files_padding - 24 - 34), f64(files_row_height())), ui2.TextStyle{
					color: if entry.is_dir { body_heading } else { body_text }
					size:  12
				})
				row_children << ui2.label('', if entry.is_dir { '>' } else { entry.size_text }, ui2.rect(f64(column_width - files_padding - 30), 0, 30, f64(files_row_height())), ui2.TextStyle{
					color: body_muted
					size:  11
					align: .right
				})
				if tag_color != 0 {
					row_children << ui2.view('', ui2.rect(f64(column_width - files_padding - 42), 9, 7, 7), ui2.BoxStyle{
						bg:     tag_color
						radius: 4
					}, [])
				}
				children << ui2.clickable_view(entry.row_action, ui2.rect(f64(x), f64(y), f64(column_width), f64(files_row_height())), ui2.BoxStyle{
					bg:          files_row_hover
					transparent: !selected
				}, row_children)
				unsafe { entry_path.free() }
				row_slot++
			}
		}
		if column.browser.entries.len > a.visible_rows {
			children << files_vertical_scrollbar(x + column_width - files_scrollbar_width - 2,
				rows_top, a.rows_height, a.visible_rows, column.browser.entries.len,
				column.browser.scroll)
		}
		if column_index > 0 {
			children << ui2.view('', ui2.rect(f64(x), f64(rows_top), 1, f64(a.rows_height)), ui2.BoxStyle{
				bg: body_rule
			}, [])
		}
	}
	max_offset := a.max_column_offset()
	if max_offset > 0 {
		track_width := a.viewport_width - 2 * files_padding
		thumb_x, thumb_width := files_scroll_thumb(track_width, a.viewport_width,
			a.columns.len * column_width, a.column_offset)
		bar_y := height - files_horizontal_bar_height + 5
		children << ui2.view('', ui2.rect(f64(content_left + files_padding), f64(bar_y), f64(track_width), 8), ui2.BoxStyle{
			bg:     body_rule
			radius: 4
		}, [])
		children << ui2.view('', ui2.rect(f64(content_left + files_padding + thumb_x), f64(bar_y),
			f64(thumb_width), 8), ui2.BoxStyle{
			bg:     body_muted
			radius: 4
		}, [])
	}
	return a.screen_with_sidebar(width, height, mut children)
}

fn (mut a FileBrowserApp) clamp_scroll() {
	max_scroll := a.browser.entries.len - a.visible_rows
	if a.browser.scroll > max_scroll {
		a.browser.scroll = max_scroll
	}
	if a.browser.scroll < 0 {
		a.browser.scroll = 0
	}
}

fn (mut a FileBrowserApp) horizontal_scroll_at(x int, y int, steps int, width int) {
	if steps == 0 || a.view_mode != .columns || x < width - a.viewport_width
		|| x >= width || y < a.rows_top || y >= a.rows_top + a.rows_height + files_horizontal_bar_height {
		return
	}
	// REL_HWHEEL is positive toward later columns. Move in small increments
	// so swiping over any column pans the whole strip without changing rows.
	a.column_offset = files_clamp(a.column_offset + steps * 48, a.max_column_offset())
}

fn (mut a FileBrowserApp) scroll_at(x int, y int, steps int, width int) {
	content_left := width - a.viewport_width
	if steps == 0 {
		return
	}
	if x < content_left && content_left > 0 {
		mut count := 0
		for tag in a.settings.tags { if tag.sidebar { count++ } }
		contents := if files_catalina {
			a.finder_sidebar_height()
		} else {
			313 + count * files_sidebar_row_height
		}
		row := if files_catalina { finder_sidebar_row_height } else { files_sidebar_row_height }
		maximum := if contents > a.rows_height { contents - a.rows_height } else { 0 }
		a.sidebar_scroll = files_clamp(a.sidebar_scroll - steps * row, maximum)
		return
	}
	if a.view_mode == .columns && a.pointer_over_path(x, y) {
		a.path_offset = files_clamp(a.path_offset - steps * 48, a.max_path_offset())
		return
	}
	if x < content_left {
		return
	}
	if a.view_mode == .columns && y >= a.rows_top + a.rows_height {
		a.column_offset = files_clamp(a.column_offset - steps * a.column_width,
			a.max_column_offset())
		return
	}
	if y < a.rows_top || y >= a.rows_top + a.rows_height {
		return
	}
	if a.view_mode == .list {
		if a.active_tag_id >= 0 {
			paths := a.settings.tagged_paths(a.active_tag_id)
			visible := if a.visible_rows > 1 { a.visible_rows - 1 } else { 1 }
			a.browser.scroll = files_clamp(a.browser.scroll - steps * 2,
				if paths.len > visible { paths.len - visible } else { 0 })
			unsafe { paths.free() }
			return
		}
		maximum := if a.browser.entries.len > a.visible_rows {
			a.browser.entries.len - a.visible_rows
		} else {
			0
		}
		a.browser.scroll = files_clamp(a.browser.scroll - steps * 2, maximum)
		return
	}
	if a.column_width <= 0 {
		return
	}
	index := (x - content_left + a.column_offset) / a.column_width
	if index < 0 || index >= a.columns.len {
		return
	}
	maximum := if a.columns[index].browser.entries.len > a.visible_rows {
		a.columns[index].browser.entries.len - a.visible_rows
	} else {
		0
	}
	a.columns[index].browser.scroll = files_clamp(a.columns[index].browser.scroll - steps * 2,
		maximum)
}

fn (mut a FileBrowserApp) begin_vertical_drag(id int, y int, total int, current int) {
	a.vertical_drag_id = id
	a.vertical_drag_y = y
	a.vertical_drag_scroll = current
	visible := if id == -1 && a.active_tag_id >= 0 && a.visible_rows > 1 {
		a.visible_rows - 1
	} else {
		a.visible_rows
	}
	top := if id == -1 && a.active_tag_id >= 0 { a.rows_top + 26 } else { a.rows_top }
	height := if id == -1 && a.active_tag_id >= 0 { a.rows_height - 26 } else { a.rows_height }
	position, thumb := files_scroll_thumb(height, visible, total, current)
	if y < top + position || y >= top + position + thumb {
		maximum := total - visible
		travel := height - thumb
		if travel > 0 && maximum > 0 {
			a.vertical_drag_scroll = files_clamp((y - top - thumb / 2) * maximum / travel,
				maximum)
			if id == -1 {
				a.browser.scroll = a.vertical_drag_scroll
			} else {
				for index, column in a.columns {
					if column.id == id {
						a.columns[index].browser.scroll = a.vertical_drag_scroll
						break
					}
				}
			}
		}
	}
}

fn (mut a FileBrowserApp) pointer_event(phase AppPointerPhase, button AppPointerButton, scroll int, x int, y int, width int, _ int) {
	if a.info.open { return }
	if phase == .horizontal_scroll {
		a.horizontal_scroll_at(x, y, scroll, width)
		return
	}
	if phase == .down {
		// A press anywhere takes the keyboard from the search field; one on
		// the field gives it back as the press's action.
		a.search_focused = false
	}
	if a.view_mode == .commander {
		a.commander_pointer_event(phase, button, scroll, x, y, width)
		return
	}
	content_left := width - a.viewport_width
	if phase == .scroll {
		a.scroll_at(x, y, scroll, width)
		return
	}
	if phase == .up {
		a.path_drag = false
		a.horizontal_drag = false
		a.vertical_drag_id = -2
		return
	}
	if phase == .move {
		if a.path_drag {
			a.path_offset = files_clamp(a.path_drag_offset - (x - a.path_drag_x),
				a.max_path_offset())
		} else if a.horizontal_drag {
			maximum := a.max_column_offset()
			track := a.hbar_width
			_, thumb := files_scroll_thumb(track, a.viewport_width, a.columns.len * a.column_width,
				a.column_offset)
			travel := track - thumb
			if travel > 0 {
				a.column_offset = files_clamp(a.horizontal_drag_offset + (x - a.horizontal_drag_x) * maximum / travel,
					maximum)
			}
		} else if a.vertical_drag_id != -2 {
			mut total := a.browser.entries.len
			mut visible := a.visible_rows
			mut track_height := a.rows_height
			if a.vertical_drag_id == -1 && a.active_tag_id >= 0 {
				paths := a.settings.tagged_paths(a.active_tag_id)
				total = paths.len
				unsafe { paths.free() }
				visible = if a.visible_rows > 1 { a.visible_rows - 1 } else { 1 }
				track_height -= 26
			}
			if a.vertical_drag_id >= 0 {
				for column in a.columns {
					if column.id == a.vertical_drag_id {
						total = column.browser.entries.len
						break
					}
				}
			}
			_, thumb := files_scroll_thumb(track_height, visible, total,
				a.vertical_drag_scroll)
			travel := track_height - thumb
			maximum := total - visible
			if travel > 0 && maximum > 0 {
				next := files_clamp(a.vertical_drag_scroll + (y - a.vertical_drag_y) * maximum / travel,
					maximum)
				if a.vertical_drag_id == -1 {
					a.browser.scroll = next
				} else {
					for index, column in a.columns {
						if column.id == a.vertical_drag_id {
							a.columns[index].browser.scroll = next
							break
						}
					}
				}
			}
		}
		return
	}
	if phase != .down || button != .left {
		return
	}
	if a.view_mode == .columns && a.pointer_over_path(x, y) {
		a.path_drag = true
		a.path_drag_x = x
		a.path_drag_offset = a.path_offset
		return
	}
	if x < content_left {
		return
	}
	if a.view_mode == .columns && a.max_column_offset() > 0
		&& y >= a.hbar_top && y < a.hbar_bottom {
		track := a.hbar_width
		position, thumb := files_scroll_thumb(track, a.viewport_width, a.columns.len * a.column_width,
			a.column_offset)
		maximum := a.max_column_offset()
		if x >= a.hbar_x && x < a.hbar_x + track {
			if x < a.hbar_x + position || x >= a.hbar_x + position + thumb {
				travel := track - thumb
				if travel > 0 {
					a.column_offset = files_clamp((x - a.hbar_x - thumb / 2) * maximum / travel,
						maximum)
				}
			}
			a.horizontal_drag = true
			a.horizontal_drag_x = x
			a.horizontal_drag_offset = a.column_offset
		}
		return
	}
	if y < a.rows_top || y >= a.rows_top + a.rows_height {
		return
	}
	if a.view_mode == .list {
		if a.active_tag_id >= 0 {
			paths := a.settings.tagged_paths(a.active_tag_id)
			visible := if a.visible_rows > 1 { a.visible_rows - 1 } else { 1 }
			if paths.len > visible && x >= width - files_scrollbar_width - 4 {
				a.begin_vertical_drag(-1, y, paths.len, a.browser.scroll)
			}
			unsafe { paths.free() }
			return
		}
		if a.browser.entries.len > a.visible_rows && x >= width - files_scrollbar_width - 4 {
			a.begin_vertical_drag(-1, y, a.browser.entries.len, a.browser.scroll)
		}
		return
	}
	for index, column in a.columns {
		bar_x := content_left + index * a.column_width - a.column_offset + a.column_width - files_scrollbar_width - 2
		if column.browser.entries.len > a.visible_rows && x >= bar_x - 2
			&& x < bar_x + files_scrollbar_width + 2 {
			a.begin_vertical_drag(column.id, y, column.browser.entries.len, column.browser.scroll)
			return
		}
	}
}

fn (mut a FileBrowserApp) handle(event_id string) ! {
	if a.info.open {
		if event_id == files_action_info_close { a.info.close() }
		return
	}
	if event_id == files_action_info {
		a.open_info()
		return
	}
	if column := files_list_sort_column_for_action(event_id) {
		if a.view_mode == .list && a.active_tag_id < 0 {
			a.browser.set_list_sort(column)
		}
		return
	}
	if event_id.starts_with(files_action_tag_row) {
		paths := a.settings.tagged_paths(a.active_tag_id)
		index := event_id[files_action_tag_row.len..].int()
		if index >= 0 && index < paths.len {
			path := paths[index]
			a.navigate_to(parent_path(path))
			for row, entry in a.browser.entries {
				if entry.name == file_path_name(path) {
					a.browser.selected_row = row
					break
				}
			}
		}
		return
	}
	if event_id.starts_with(files_action_tag_prefix) {
		id := event_id[files_action_tag_prefix.len..].int()
		if a.settings.tag_index(id) >= 0 {
			a.active_tag_id = id
			if a.view_mode != .list {
				a.set_view_mode(.list)
				a.active_tag_id = id
			}
			a.browser.scroll = 0
		}
		return
	}
	for location in files_locations {
		if event_id == location.action {
			a.navigate_to(location.path)
			return
		}
	}
	match event_id {
		files_action_up {
			if a.active_tag_id >= 0 {
				a.active_tag_id = -1
				return
			}
			if a.view_mode == .columns {
				a.go_up_miller()
			} else if a.view_mode == .commander {
				if a.active_pane == 0 {
					a.dual_left.go_up()
				} else {
					a.dual_right.go_up()
				}
			} else {
				a.browser.go_up()
			}
			return
		}
		files_action_back {
			a.go_back()
			return
		}
		files_action_forward {
			a.go_forward()
			return
		}
		files_action_view_list {
			a.set_view_mode(.list)
			return
		}
		files_action_view_columns {
			a.set_view_mode(.columns)
			return
		}
		files_action_view_commander {
			a.set_view_mode(.commander)
			return
		}
		files_action_pane_left {
			a.active_pane = 0
			return
		}
		files_action_pane_right {
			a.active_pane = 1
			return
		}
		else {}
	}
	if event_id.starts_with(files_action_pane_left_row) {
		a.active_pane = 0
		a.dual_left.enter(event_id[files_action_pane_left_row.len..].int())
		return
	}
	if event_id.starts_with(files_action_pane_right_row) {
		a.active_pane = 1
		a.dual_right.enter(event_id[files_action_pane_right_row.len..].int())
		return
	}
	if row := parse_miller_row_action(event_id) {
		a.select_miller_row(row.column_id, row.row)
		return
	}
	if event_id.starts_with(files_action_row) {
		a.browser.enter(event_id[files_action_row.len..].int())
	}
}
