// SPDX-License-Identifier: GPL-2.0-or-later
// Quick Look's syntax colouring.
module main

import os
import ui2

// syntax_colors colours lines one after another and returns the last line's
// colours.
fn syntax_colors(path string, lines []string) []u32 {
	syntax := files_quicklook_syntax(path)
	mut state := FilesSyntaxState{}
	mut colors := []u32{}
	for line in lines {
		colors = []u32{len: line.len}
		syntax.colors_for_line(line, mut state, mut colors)
	}
	return colors
}

// color_at is the colour of the first byte of `part` in the last line.
fn color_at(path string, lines []string, part string) u32 {
	colors := syntax_colors(path, lines)
	at := lines[lines.len - 1].index(part) or { panic('${part} not in the line') }
	return colors[at]
}

fn test_the_fixed_width_face_has_one_advance() {
	mut d := Desktop{
		canvas: new_scaled_canvas(100, 100, 200, 200, 2)
		fonts:  load_fonts()
	}
	defer { unsafe { free(d.canvas.pixels) } }
	style := ui2.TextStyle{
		size:        12
		font_family: 'mono'
	}
	for scale in [1, 2] {
		d.canvas.scale = scale
		face := d.face_for(style)
		assert face.mono && face.raster_scale == scale
		for ch in ['M', 'i', '.', 'W', '0', 'ж'] {
			glyph := face.glyph_for(u32(ch.runes()[0]))
			assert glyph.advance == files_quicklook_mono_advance * scale, ch
		}
	}
}

fn test_v_code() {
	line := "pub fn main() { name := 'Vinix' // greet"
	assert color_at('a.v', [line], 'pub') == syntax_keyword
	assert color_at('a.v', [line], 'fn') == syntax_keyword
	assert color_at('a.v', [line], 'main') == syntax_function
	assert color_at('a.v', [line], 'name') == 0
	assert color_at('a.v', [line], "'Vinix'") == syntax_string
	assert color_at('a.v', [line], '// greet') == syntax_comment
	typed := 'x := Point{ y: u32(42) } @[inline]'
	assert color_at('a.v', [typed], 'Point') == syntax_type
	assert color_at('a.v', [typed], 'u32') == syntax_type
	assert color_at('a.v', [typed], '42') == syntax_number
	assert color_at('a.v', [typed], '@[inline]') == syntax_directive
}

fn test_c_and_cpp() {
	assert color_at('m.c', ['#include <stdio.h>'], '#include') == syntax_directive
	assert color_at('m.c', ['#include <stdio.h>'], '<stdio.h>') == syntax_string
	line := 'static int count = 0x1F; char c = \'\\n\'; return NULL;'
	assert color_at('m.cpp', [line], 'static') == syntax_keyword
	assert color_at('m.cpp', [line], 'int') == syntax_type
	assert color_at('m.cpp', [line], '0x1F') == syntax_number
	assert color_at('m.cpp', [line], "'\\n'") == syntax_string
	assert color_at('m.cpp', [line], 'NULL') == syntax_keyword
	// A block comment runs over lines.
	lines := ['/* first', '   still a comment */ int x;']
	assert color_at('m.c', lines, 'still') == syntax_comment
	assert color_at('m.c', lines, 'int') == syntax_type
	assert color_at('m.c', lines, 'x;') == 0
}

fn test_json() {
	line := '  "name": "Vinix", "count": -12.5e3, "ok": true, "none": null'
	assert color_at('a.json', [line], '"name"') == syntax_key
	assert color_at('a.json', [line], '"Vinix"') == syntax_string
	assert color_at('a.json', [line], '-12.5e3') == syntax_number
	assert color_at('a.json', [line], 'true') == syntax_keyword
	assert color_at('a.json', [line], 'null') == syntax_keyword
}

fn test_scripts() {
	python := ['@dataclass', 'def area(self) -> float:', '    """Doc', '    string"""', '    return 3.14 # pi']
	assert color_at('a.py', python[..1], '@dataclass') == syntax_directive
	assert color_at('a.py', python[..2], 'def') == syntax_keyword
	assert color_at('a.py', python[..2], 'area') == syntax_function
	assert color_at('a.py', python[..4], 'string') == syntax_string
	assert color_at('a.py', python, 'return') == syntax_keyword
	assert color_at('a.py', python, '# pi') == syntax_comment
	shell := 'if [ -n "$HOME" ]; then echo \${PATH} # done'
	assert color_at('a.sh', [shell], 'if') == syntax_keyword
	assert color_at('a.sh', [shell], '"$HOME"') == syntax_string
	assert color_at('a.sh', [shell], '\${PATH}') == syntax_type
	assert color_at('a.sh', [shell], '# done') == syntax_comment
	// A hash inside a word is not a comment.
	assert color_at('a.sh', ['echo a#b'], 'a#b') == 0
	sql := "SELECT name FROM users WHERE id = 7 -- one"
	assert color_at('q.sql', [sql], 'SELECT') == syntax_keyword
	assert color_at('q.sql', [sql], 'users') == 0
	assert color_at('q.sql', [sql], '-- one') == syntax_comment
	assert color_at('/x/Makefile', ['all: $(OBJ) # build'], '$(OBJ)') == syntax_type
	assert color_at('/x/Dockerfile', ['FROM alpine:3.20'], 'FROM') == syntax_keyword
	assert color_at('/x/Dockerfile', ['RUN apk add gcc'], 'add') == 0
	assert color_at('/x/Dockerfile', ['FROM alpine AS build'], 'AS') == syntax_keyword
	assert color_at('a.toml', ['serde = { version = "1.0", default = true, n = 2 }'], 'version') == syntax_key
	assert color_at('a.toml', ['serde = { version = "1.0", default = true, n = 2 }'], '"1.0"') == syntax_string
	assert color_at('a.toml', ['serde = { version = "1.0", default = true, n = 2 }'], 'true') == syntax_keyword
	assert color_at('a.toml', ['serde = { version = "1.0", default = true, n = 2 }'], '2 }') == syntax_number
	assert color_at('a.yml', ['branches: [master, "dev"]'], '"dev"') == syntax_string
}

fn test_rust_lifetimes_are_not_strings() {
	line := "fn first<'a>(x: &'a str) -> char { 'x' }"
	assert color_at('a.rs', [line], "'a>") == syntax_type
	assert color_at('a.rs', [line], 'str') == syntax_type
	assert color_at('a.rs', [line], "'x'") == syntax_string
	assert color_at('a.rs', [line], 'char') == syntax_type
	assert color_at('a.rs', ['#[derive(Debug)]'], '#[derive') == syntax_directive
	assert color_at('a.rs', ['    assert_eq!(a, vec![1]);'], 'assert_eq') == syntax_function
	assert color_at('a.rs', ['    assert_eq!(a, vec![1]);'], 'vec') == syntax_function
}

fn test_make_targets() {
	assert color_at('/x/Makefile', ['all: $(OBJ)'], 'all') == syntax_function
	assert color_at('/x/Makefile', ['.PHONY: all clean'], '.PHONY') == syntax_function
	assert color_at('/x/Makefile', ['CC := cc'], 'CC') == 0
	assert color_at('/x/Makefile', ['	rm -rf build: x'], 'build') == 0
}

fn test_js_template_strings_span_lines() {
	lines := ['const page = `<p>', '\${title}</p>`; let n = 1']
	assert color_at('a.ts', lines, '\${title}') == syntax_string
	assert color_at('a.ts', lines, 'let') == syntax_keyword
	assert color_at('a.ts', lines, '1') == syntax_number
}

fn test_markup_and_configuration() {
	xml := '<item id="7" enabled>text &amp; more</item> <!-- note -->'
	assert color_at('a.xml', [xml], '<item') == syntax_keyword
	assert color_at('a.xml', [xml], 'id=') == syntax_attribute
	assert color_at('a.xml', [xml], '"7"') == syntax_string
	assert color_at('a.xml', [xml], 'text') == 0
	assert color_at('a.xml', [xml], '&amp;') == syntax_number
	assert color_at('a.xml', [xml], '<!--') == syntax_comment
	// A tag's attributes may continue on the next line.
	assert color_at('a.svg', ['<svg', '  width="10">'], 'width') == syntax_attribute
	yaml := ['# settings', 'name: Vinix', '  - count: 3', 'debug: false # off']
	assert color_at('a.yml', yaml[..1], '#') == syntax_comment
	assert color_at('a.yml', yaml[..2], 'name') == syntax_key
	assert color_at('a.yml', yaml[..2], 'Vinix') == 0
	assert color_at('a.yml', yaml[..3], 'count') == syntax_key
	assert color_at('a.yml', yaml[..3], '3') == syntax_number
	assert color_at('a.yml', yaml, 'false') == syntax_keyword
	assert color_at('a.yml', yaml, '# off') == syntax_comment
	assert color_at('a.toml', ['[package]'], '[package]') == syntax_keyword
	assert color_at('a.toml', ['version = "1.0"'], 'version') == syntax_key
	assert color_at('a.toml', ['version = "1.0"'], '"1.0"') == syntax_string
	assert color_at('a.diff', ['+added'], '+') == syntax_added
	assert color_at('a.diff', ['-gone'], '-') == syntax_removed
	assert color_at('a.diff', ['@@ -1 +1 @@'], '@@') == syntax_hunk
}

fn test_unknown_files_are_not_coloured() {
	assert files_quicklook_syntax('notes.txt').family == .none_
	assert files_quicklook_syntax('/x/README').family == .none_
}

fn test_a_source_file_is_drawn_in_coloured_columns() {
	root := os.real_path(os.temp_dir()) + '/vinix-quicklook-syntax'
	os.rmdir_all(root) or {}
	os.mkdir_all(root) or { panic(err) }
	defer { os.rmdir_all(root) or {} }
	os.write_file(root + '/hello.v', "// Привет\nfn main() {\n\tprintln('hi')\n}\n") or { panic(err) }
	mut preview := FilesQuickLook{}
	preview.show(root + '/hello.v')
	assert preview.open && preview.mono && preview.highlighted()
	assert preview.line_tokens.len == preview.lines.len + 1
	// The tab became four columns, so println starts in column 4.
	third := preview.tokens[preview.line_tokens[2]]
	assert third.text == 'println' && third.column == 4 && third.color == syntax_function
	// The comment is one token, counted in characters rather than bytes.
	first := preview.tokens[preview.line_tokens[0]]
	assert first.color == syntax_comment && first.column == 0
	view := preview.build(ui2.rect(0, 0, 700, 400))
	mut found := false
	for label in quicklook_syntax_labels(view) {
		if label.text == 'println' {
			assert label.frame.x == f64(4 * files_quicklook_mono_advance)
			assert label.text_style.color == syntax_function
			assert label.text_style.font_family == 'mono'
			found = true
		}
	}
	assert found
	free_tree(view)
	preview.close()
	assert preview.tokens.len == 0 && preview.line_tokens.len == 0
	// Prose stays plain.
	os.write_file(root + '/notes.txt', 'fn main() {}\n') or { panic(err) }
	preview.show(root + '/notes.txt')
	assert !preview.highlighted()
	preview.close()
}

fn quicklook_syntax_labels(element ui2.Element) []ui2.Element {
	mut out := []ui2.Element{}
	if element.text.len > 0 {
		out << element
	}
	for child in element.children {
		out << quicklook_syntax_labels(child)
	}
	return out
}
