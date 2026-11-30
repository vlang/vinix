// Copyright (c) 2026 Alexander Medvednikov. All rights reserved.
// Use of this source code is governed by a GPL v2 license
// that can be found in the LICENSE file.

// SPDX-License-Identifier: GPL-2.0-or-later
// Desktop preferences shared by Settings, the compositor and persistence.
// Keep this data model independent of the UI and POSIX backends.
module main

// Which end of the title bar the close, zoom and minimise buttons sit at.
// Right is what Windows does; left is what macOS does.
enum ButtonSide {
	right
	left
}

// How the taskbar lists what is open. `standard` gives every window its own
// entry, the way Windows XP did. `combined` gives each application one entry
// however many windows it has, the way Windows 7 did.
enum TaskbarMode {
	standard
	combined
}

enum ThemeKind {
	default_
	macos
	windows7
	windows_xp
}

// GlassColor is one of the colours Windows 7 offers for its window borders,
// Start menu and taskbar. `intensity` is that preset's own strength, 0..255:
// how much of the glass is the colour rather than what is behind it.
struct GlassColor {
	name      string
	color     u32
	intensity u32
}

// The sixteen presets of Windows 7's Window Color and Appearance page, in its
// order. The first, Sky, is what a new installation wears.
const glass_colors = [
	GlassColor{'Sky', 0x74b8fc, 0x6b},
	GlassColor{'Twilight', 0x0045ac, 0xa8},
	GlassColor{'Sea', 0x31cece, 0x80},
	GlassColor{'Leaf', 0x15a600, 0x66},
	GlassColor{'Lime', 0x98d937, 0x66},
	GlassColor{'Sun', 0xfadc0e, 0x54},
	GlassColor{'Pumpkin', 0xff9900, 0x80},
	GlassColor{'Ruby', 0xce0f0f, 0xa8},
	GlassColor{'Fuchsia', 0xff0099, 0x66},
	GlassColor{'Blush', 0xfcc7f8, 0x70},
	GlassColor{'Violet', 0x6f3ca2, 0x85},
	GlassColor{'Lavender', 0x8c5a94, 0x52},
	GlassColor{'Taupe', 0x95814a, 0x66},
	GlassColor{'Chocolate', 0x501b1b, 0xa8},
	GlassColor{'Slate', 0x555555, 0x80},
	GlassColor{'Frost', 0xfbfbfb, 0x54},
]

// The language the desktop and its own applications speak. Each has a
// translations/<code>.tr file; translations.v looks text up in it.
enum DesktopLanguage {
	en
	ru
	es
	fr
	ja
	zh
}

const desktop_languages = [DesktopLanguage.en, .ru, .es, .fr, .ja, .zh]

// code names the language in the preferences file and its translation file.
fn (l DesktopLanguage) code() string {
	return match l {
		.en { 'en' }
		.ru { 'ru' }
		.es { 'es' }
		.fr { 'fr' }
		.ja { 'ja' }
		.zh { 'zh' }
	}
}

// native_name is what a language calls itself. A language picker lists it
// that way, so someone who cannot read the current language still finds
// their own.
fn (l DesktopLanguage) native_name() string {
	return match l {
		.en { 'English' }
		.ru { 'Русский' }
		.es { 'Español' }
		.fr { 'Français' }
		.ja { '日本語' }
		.zh { '中文（简体）' }
	}
}

fn desktop_language_from_code(code string) ?DesktopLanguage {
	for language in desktop_languages {
		if language.code() == code {
			return language
		}
	}
	return none
}

struct Settings {
mut:
	button_side  ButtonSide
	taskbar_mode TaskbarMode
	// Optional taskbar navigation controls start hidden; shortcuts remain active.
	taskbar_show_overview   bool
	taskbar_show_workspaces bool
	theme        ThemeKind
	// Index into glass_colors: what the Windows 7 theme tints its glass with.
	glass_color int
	language    DesktopLanguage
	// Clock defaults preserve the desktop's existing taskbar presentation.
	clock_24_hour      bool = true
	clock_show_seconds bool = true
	clock_show_date    bool = true
	clock_show_weekday bool = true
	// Index into wallpaper_colors, used when no image is chosen.
	wallpaper_color int
	// Index into the wallpaper images, or -1 for the colour above.
	wallpaper_image int = -1
	// The input sources Ctrl-Space moves between, one KeyboardLayout.bit()
	// each, and the one typing uses now. The current one is always enabled.
	keyboard_layouts u32 = keyboard_layout_default_mask
	keyboard_layout  KeyboardLayout
	// Minutes without input before the display turns off and before the
	// machine sleeps; zero is never. See idle_timer.v.
	//
	// Both start at never. Turning the display off has only been run in host
	// tests, never in a virtual machine or on a machine, and a default that
	// can leave somebody in front of a black screen is not turned on until it
	// has been. Whoever chooses a time gets one.
	display_off_minutes int
	sleep_minutes       int
	// What closing the lid does and which performance profile the CPUs keep.
	// The kernel holds both while it runs, so the desktop puts them back from
	// here when it starts.
	lid_action    LidAction
	power_profile PowerProfile
	// How far a trackpad or mouse moves the pointer, as a percentage of what
	// the kernel's drivers do by themselves; one of pointer_speed_choices.
	// The kernel holds it only while it runs, as it does the two above.
	pointer_speed int = pointer_speed_default
	// What the desktop draws with. See renderer.v.
	renderer Renderer
}

// ── Graphics ───────────────────────────────────────────────────────

// What draws the desktop. Automatic is the first of the others that works.
enum Renderer {
	automatic
	gfx
	mesa
	software
}

// In the order Settings offers them.
const renderers = [Renderer.automatic, .gfx, .mesa, .software]!

// code names the renderer in the preference file.
fn (r Renderer) code() string {
	return match r {
		.automatic { 'auto' }
		.gfx { 'gfx' }
		.mesa { 'mesa' }
		.software { 'software' }
	}
}

fn renderer_from_code(code string) ?Renderer {
	for renderer in renderers {
		if renderer.code() == code {
			return renderer
		}
	}
	return none
}

// ── Pointer ────────────────────────────────────────────────────────

// The speeds Settings offers. Each scales the Apple touchpad's gains exactly,
// and the kernel accepts 25..400.
const pointer_speed_choices = [50, 75, 100, 150, 200, 300, 400]!
const pointer_speed_default = 100

fn pointer_speed_offered(percent int) bool {
	for choice in pointer_speed_choices {
		if choice == percent {
			return true
		}
	}
	return false
}

// ── Power ──────────────────────────────────────────────────────────

// The idle timeouts Settings offers, in minutes. Zero is never.
const idle_timeout_choices = [0, 1, 2, 5, 10, 15, 30, 60]!

// What closing the lid does, in the kernel's words for /sys/power/lid/action.
enum LidAction {
	suspend
	ignore
}

fn (a LidAction) code() string {
	return match a {
		.suspend { 'suspend' }
		.ignore { 'ignore' }
	}
}

fn lid_action_from_code(code string) ?LidAction {
	if code == 'suspend' {
		return .suspend
	}
	if code == 'ignore' {
		return .ignore
	}
	return none
}

// The CPUs' performance profile. `automatic` leaves the choice to the kernel,
// which follows the power source; the others are the kernel's own three.
enum PowerProfile {
	automatic
	performance
	balanced
	power_saver
}

const power_profiles = [PowerProfile.automatic, .performance, .balanced, .power_saver]!

// code names the profile in the preference file. All but `auto` are also what
// /sys/devices/system/cpu/cpufreq/profile reads and takes.
fn (p PowerProfile) code() string {
	return match p {
		.automatic { 'auto' }
		.performance { 'performance' }
		.balanced { 'balanced' }
		.power_saver { 'power_saver' }
	}
}

fn power_profile_from_code(code string) ?PowerProfile {
	for profile in power_profiles {
		if profile.code() == code {
			return profile
		}
	}
	return none
}

fn idle_timeout_offered(minutes int) bool {
	for choice in idle_timeout_choices {
		if choice == minutes {
			return true
		}
	}
	return false
}

// The display is not left on by a machine that has gone to sleep: when both
// timeouts are set, the display's is not the later of the two.
fn idle_timeouts_valid(display_off int, sleep int) bool {
	return idle_timeout_offered(display_off) && idle_timeout_offered(sleep)
		&& (display_off == 0 || sleep == 0 || display_off <= sleep)
}

// Choosing one timeout moves the other when the pair would no longer hold:
// the one just chosen is the one the user meant.
fn (mut s Settings) set_display_off_minutes(minutes int) {
	if !idle_timeout_offered(minutes) {
		return
	}
	s.display_off_minutes = minutes
	if minutes != 0 && s.sleep_minutes != 0 && s.sleep_minutes < minutes {
		s.sleep_minutes = minutes
	}
}

fn (mut s Settings) set_sleep_minutes(minutes int) {
	if !idle_timeout_offered(minutes) {
		return
	}
	s.sleep_minutes = minutes
	if minutes != 0 && s.display_off_minutes > minutes {
		s.display_off_minutes = minutes
	}
}

// ── Keyboard ───────────────────────────────────────────────────────

// KeyboardLayout is an input source. keyboard_layout.v holds what each one
// types; this is what Settings, the preference file and the protocol name.
enum KeyboardLayout {
	us
	russian
	spanish
	french
	german
	portuguese
}

const keyboard_layouts = [KeyboardLayout.us, .russian, .spanish, .french, .german, .portuguese]
// English (US) alone: typing is exactly what the console delivers.
const keyboard_layout_default_mask = u32(1)
const keyboard_layout_all_mask = u32((1 << 6) - 1)

fn (l KeyboardLayout) title() string {
	return match l {
		.us { 'English (US)' }
		.russian { 'Russian' }
		.spanish { 'Spanish' }
		.french { 'French' }
		.german { 'German' }
		.portuguese { 'Portuguese' }
	}
}

// code names the layout in the preference file.
fn (l KeyboardLayout) code() string {
	return match l {
		.us { 'us' }
		.russian { 'ru' }
		.spanish { 'es' }
		.french { 'fr' }
		.german { 'de' }
		.portuguese { 'pt' }
	}
}

// badge is the short name the input-source panel shows.
fn (l KeyboardLayout) badge() string {
	return match l {
		.us { 'EN' }
		.russian { 'RU' }
		.spanish { 'ES' }
		.french { 'FR' }
		.german { 'DE' }
		.portuguese { 'PT' }
	}
}

fn (l KeyboardLayout) bit() u32 {
	return u32(1) << int(l)
}

fn keyboard_layout_from_code(code string) ?KeyboardLayout {
	for layout in keyboard_layouts {
		if layout.code() == code {
			return layout
		}
	}
	return none
}

// keyboard_layout_count says how many input sources a mask enables.
fn keyboard_layout_count(mask u32) int {
	mut count := 0
	for layout in keyboard_layouts {
		if mask & layout.bit() != 0 {
			count++
		}
	}
	return count
}

// keyboard_next_layout is the input source after `current` among the enabled
// ones, in the order Settings lists them.
fn keyboard_next_layout(mask u32, current KeyboardLayout) KeyboardLayout {
	for step in 1 .. keyboard_layouts.len + 1 {
		candidate := keyboard_layouts[(int(current) + step) % keyboard_layouts.len]
		if mask & candidate.bit() != 0 {
			return candidate
		}
	}
	return current
}

fn keyboard_first_layout(mask u32) KeyboardLayout {
	for layout in keyboard_layouts {
		if mask & layout.bit() != 0 {
			return layout
		}
	}
	return .us
}

fn keyboard_settings_valid(mask u32, current KeyboardLayout) bool {
	return mask != 0 && mask & ~keyboard_layout_all_mask == 0
		&& int(current) >= int(KeyboardLayout.us) && int(current) <= int(KeyboardLayout.portuguese)
		&& mask & current.bit() != 0
}

// ── Wallpaper ──────────────────────────────────────────────────────

// WallpaperColor is a flat backdrop. Each is a pair, because the desktop
// paints a vertical gradient; a colour that wants to be flat names itself
// twice.
struct WallpaperColor {
	name   string
	top    u32
	bottom u32
}

// Preferences and the wire name a colour by its place here, so a place keeps
// its colour: new ones join the end. The first is the default. Black took that
// place from Midnight, which moved to the end, so that everyone who had not
// chosen a colour gets the new one. Black, Ink, Carbon and Eclipse stay darker
// than the body of a dark window, which would otherwise melt into them.
const wallpaper_colors = [
	WallpaperColor{'Black', 0x000000, 0x171a20},
	WallpaperColor{'Slate', 0x2b3038, 0x4d545e},
	WallpaperColor{'Forest', 0x11301f, 0x2f6b46},
	WallpaperColor{'Plum', 0x2a1533, 0x5d3a70},
	WallpaperColor{'Ember', 0x33190f, 0x8a4426},
	WallpaperColor{'Graphite', 0x6e6e73, 0x6e6e73},
	WallpaperColor{'Midnight', 0x141d33, 0x3c5a86},
	WallpaperColor{'Ink', 0x02040a, 0x0d1830},
	WallpaperColor{'Carbon', 0x070707, 0x19191b},
	WallpaperColor{'Eclipse', 0x171a21, 0x000000},
]
const wallpaper_midnight = 6
// How many colours a desktop had before Black, the first of them Midnight.
const wallpaper_colors_older = 6
