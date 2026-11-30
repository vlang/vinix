// SPDX-License-Identifier: GPL-2.0-or-later
module main

import encoding.utf8
import ui2

fn test_terminal_gives_each_cyrillic_letter_one_cell() {
	mut terminal := TerminalApp{}
	terminal.set_geometry(3, 10)
	terminal.ingest_output('привет'.bytes())
	assert terminal.cursor_column == 6
	assert terminal.screen[0].ch == `п`
	assert terminal.screen[5].ch == `т`
	assert terminal.screen[6].ch == ` `
	assert terminal.row_string(0) == 'привет'

	// Autowrap counts letters, not bytes.
	terminal.ingest_output('\r\nабвгдежзийкл'.bytes())
	assert terminal.row_string(1) == 'абвгдежзий'
	assert terminal.row_string(2) == 'кл'
	assert terminal.cursor_row == 2
	assert terminal.cursor_column == 2
}

fn test_terminal_resumes_a_sequence_split_across_reads() {
	mut terminal := TerminalApp{}
	terminal.set_geometry(2, 20)
	// й, € and an emoji, split after every byte of the longer sequences.
	terminal.ingest_output([u8(0xd0)])
	assert terminal.cursor_column == 0
	terminal.ingest_output([u8(0xb9), 0xe2])
	terminal.ingest_output([u8(0x82)])
	terminal.ingest_output([u8(0xac), 0xf0, 0x9f])
	terminal.ingest_output([u8(0x98), 0x80])
	terminal.ingest_output('!'.bytes())
	assert terminal.row_string(0) == 'й€😀!'
	assert terminal.cursor_column == 4
}

fn test_terminal_edits_multibyte_text_by_cell() {
	mut terminal := TerminalApp{}
	terminal.set_geometry(2, 20)
	terminal.ingest_output('при\b\x1b[K'.bytes())
	assert terminal.row_string(0) == 'пр'
	assert terminal.cursor_column == 2

	// Canonical erase echo over a two-byte letter.
	terminal.ingest_output('и\b \b'.bytes())
	assert terminal.row_string(0) == 'пр'
	assert terminal.cursor_column == 2

	terminal.ingest_output('ивет\x1b[3DX'.bytes())
	assert terminal.row_string(0) == 'приXет'
	assert terminal.cursor_column == 4
	terminal.ingest_output('\x1b[1P'.bytes())
	assert terminal.row_string(0) == 'приXт'
	terminal.ingest_output('\x1b[2@'.bytes())
	assert terminal.row_string(0) == 'приX  т'
	terminal.ingest_output('\x1b[4h€\x1b[4l'.bytes())
	assert terminal.row_string(0) == 'приX€  т'
	assert terminal.cursor_column == 5
}

fn test_terminal_replaces_malformed_utf8_without_swallowing_text() {
	r := terminal_replacement_char
	mut terminal := TerminalApp{}
	terminal.set_geometry(2, 40)
	// A stray continuation byte, a byte that can never lead, and a lead cut
	// short by ASCII: each costs one cell and the following byte survives.
	terminal.ingest_output([u8(0x80), `a`, 0xff, `b`, 0xd0, `c`])
	assert terminal.row_string(0).runes() == [r, `a`, r, `b`, r, `c`]
	assert terminal.cursor_column == 6

	// Overlong, surrogate and past-U+10FFFF forms are rejected at the byte
	// that breaks them, each remaining byte then replaced on its own.
	terminal.ingest_output('\r\x1b[K'.bytes())
	terminal.ingest_output([u8(0xc0), 0xaf, 0xe0, 0x80, 0xaf, `x`])
	assert terminal.row_string(0).runes() == [r, r, r, r, r, `x`]
	terminal.ingest_output('\r\x1b[K'.bytes())
	terminal.ingest_output([u8(0xed), 0xa0, 0x80, 0xf4, 0x90, 0x80, 0x80, `y`])
	assert terminal.row_string(0).runes() == [r, r, r, r, r, r, r, `y`]

	// A sequence interrupted by an escape is replaced, and the escape still runs.
	terminal.ingest_output('\r\x1b[K'.bytes())
	terminal.ingest_output([u8(0xe2), 0x82, 0x1b, `[`, `C`, `z`])
	assert terminal.row_string(0).runes() == [r, ` `, `z`]
	assert terminal.escape_state == 0
	assert terminal.utf8_needed == 0

	// Encoded C1 controls have no glyph and take no cell.
	terminal.ingest_output('\r\x1b[K'.bytes())
	terminal.ingest_output([u8(`a`), 0xc2, 0x85, `b`])
	assert terminal.row_string(0) == 'ab'
	assert utf8.validate_str(terminal.row_string(0))
}

fn test_terminal_repeats_a_multibyte_character() {
	mut terminal := TerminalApp{}
	terminal.set_geometry(2, 20)
	terminal.ingest_output('ж\x1b[3b'.bytes())
	assert terminal.row_string(0) == 'жжжж'
	assert terminal.cursor_column == 4
	// REP defaults to one repeat, and may straddle two reads.
	terminal.ingest_output('€\x1b['.bytes())
	terminal.ingest_output('b'.bytes())
	assert terminal.row_string(0) == 'жжжж€€'
	assert terminal.last_printed == `€`
}

fn test_terminal_renders_multibyte_rows_as_valid_utf8() {
	mut terminal := TerminalApp{}
	terminal.set_geometry(3, 12)
	terminal.ingest_output('§ é € й'.bytes())
	terminal.ingest_output([u8(0xd0)])
	rendered := terminal.rendered_row(0)
	assert utf8.validate_str(rendered)
	assert rendered == '§ é € й_'
	assert rendered.runes().len == 8

	// The cursor replaces the letter under it, not one of its bytes.
	terminal.ingest_output([u8(0xb9)])
	terminal.ingest_output('\x1b[4D'.bytes())
	cursor_row := terminal.rendered_row(0)
	assert utf8.validate_str(cursor_row)
	assert cursor_row == '§ é _ йй'
}

fn test_terminal_keeps_multibyte_text_in_history_and_rebuild_snapshot() {
	mut terminal := TerminalApp{}
	terminal.set_geometry(2, 8)
	terminal.ingest_output('привет\r\nмир\r\n\$ ñ'.bytes())
	assert terminal.lines.len == 1
	assert terminal.lines[0] == 'привет'
	assert utf8.validate_str(terminal.lines[0])
	snapshot := terminal.rebuild_snapshot()
	assert snapshot == 'привет\r\nмир\r\n\$ ñ\r\n'

	// The replacement Terminal parses the snapshot back into the same cells.
	mut replacement := TerminalApp{}
	replacement.set_geometry(4, 8)
	replacement.ingest_output(snapshot.bytes())
	assert replacement.row_string(0) == 'привет'
	assert replacement.row_string(2) == '\$ ñ'

	// Resizing and the alternate screen keep code points intact.
	terminal.set_geometry(3, 4)
	assert terminal.row_string(0) == 'мир'
	terminal.ingest_output('\x1b[?1049hвим'.bytes())
	assert terminal.row_string(0) == 'вим'
	terminal.ingest_output('\x1b[?1049l'.bytes())
	assert terminal.row_string(0) == 'мир'
	assert terminal.row_string(1) == '\$ ñ'
}

fn test_terminal_preserves_color_and_cell_positions_across_pty_reads() {
	mut terminal := TerminalApp{exited: true}
	defer { terminal.close_app() }
	terminal.set_geometry(2, 5)
	terminal.ingest_output('\x1b[?25l\x1b[31;44m─\x1b[38;2;18;'.bytes())
	terminal.ingest_output('52;86;48;5;16m⣶\x1b[39;49mX'.bytes())
	assert terminal.row_string(0) == '─⣶X'
	assert terminal.rendered_row(0) == '─⣶X'
	runs := terminal.rendered_rows[0].runs
	assert runs.len == 3
	assert runs[0].style.foreground == terminal_palette(1)
	assert runs[0].style.background == terminal_palette(4)
	assert runs[1].column == 1 && runs[1].width == 1
	assert runs[1].start_byte == 3 && runs[1].end_byte == 6
	assert runs[1].style.foreground == 0x123456
	assert runs[1].style.background == 0
	assert runs[2].style == TerminalCellStyle{}

	terminal.ingest_output('\x1b[38:2::9:8:7;48:5:244;7mY\x1b[27;39m\x1b[K'.bytes())
	assert terminal.screen[3].style.foreground == terminal_palette(244)
	assert terminal.screen[3].style.background == 0x090807
	assert terminal.screen[4].style.background == terminal_palette(244)
	assert terminal.rendered_row(0) == '─⣶XY '
	assert terminal.row_string(0) == '─⣶XY'

	// An invalid RGB command consumes its components without turning a zero
	// component into a reset or a one into bold.
	terminal.ingest_output('\x1b[31m\x1b[38;2;999;0;1m\x1b[2;1HZ'.bytes())
	assert terminal.screen[5].style.foreground == terminal_palette(1)
	assert !terminal.screen[5].style.bold
}

fn test_terminal_moves_color_with_cells_and_restores_it_after_the_alternate_screen() {
	mut terminal := TerminalApp{exited: true}
	defer { terminal.close_app() }
	terminal.set_geometry(2, 5)
	terminal.ingest_output('\x1b[32mab\r\x1b[@\x1b[2;1H\x1b[94mcd'.bytes())
	assert terminal.screen[1].ch == `a`
	assert terminal.screen[1].style.foreground == terminal_palette(2)
	terminal.ingest_output('\r\x1b[P\x1b[1S'.bytes())
	assert terminal.screen[0].ch == `d`
	assert terminal.screen[0].style.foreground == terminal_palette(12)
	terminal.ingest_output('\x1b[?1049h\x1b[31mX'.bytes())
	terminal.set_geometry(3, 6)
	terminal.ingest_output('\x1b[?1049lZ'.bytes())
	assert terminal.screen[0].ch == `d`
	assert terminal.screen[0].style.foreground == terminal_palette(12)
	assert terminal.screen[6].ch == `Z`
	assert terminal.screen[6].style.foreground == terminal_palette(12)
}

fn test_terminal_paints_connected_borders_and_graph_cells_with_wire_colors() {
	for scale in [1, 2]! {
		mut desktop := Desktop{
			canvas: new_scaled_canvas(40, 16, 40 * scale, 16 * scale, scale)
			fonts: load_fonts_for_scale(scale)
		}
		defer {
			free_fonts(mut desktop.fonts)
			unsafe { free(desktop.canvas.pixels) }
		}
		desktop.canvas.clear(terminal_bg)
		style := TerminalCellStyle{foreground: 0x123456, background: 0}
		label := terminal_run_label('─┐⢀▗', 0, 4, 0, style, true)
		mut wire := []u8{cap: 512}
		encode_app_element(label, mut wire) or { panic(err) }
		mut reader := WireReader{data: wire}
		decoded := decode_app_element(mut reader, 0) or { panic(err) }
		desktop.draw_label(&decoded, 8, 0, 32, 16)
		assert desktop.canvas.logical_pixel(15, 8) == style.foreground
		assert desktop.canvas.logical_pixel(16, 8) == style.foreground
		assert desktop.canvas.logical_pixel(20, 15) == style.foreground
		assert desktop.canvas.logical_pixel(29, 13) == style.foreground
		assert desktop.canvas.logical_pixel(25, 13) == 0
		assert desktop.canvas.logical_pixel(38, 12) == style.foreground
		assert desktop.canvas.logical_pixel(34, 12) == 0
		free_tree(decoded)
		unsafe { wire.free() }
	}
}
