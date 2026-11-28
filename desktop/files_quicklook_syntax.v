// SPDX-License-Identifier: GPL-2.0-or-later
// Syntax colouring for source code in Quick Look, in Xcode's light colours.
// A file is split into coloured tokens once, when it is loaded; the panel
// draws each token as a label at its column in the fixed-width face, so the
// application protocol needs no rich-text runs.
module main

// Every glyph of the fixed-width face, RobotoMono at 13 px, advances 8
// logical pixels at both raster scales. files_quicklook_syntax_test checks it.
const files_quicklook_mono_advance = 8

const syntax_keyword = u32(0x9b2393)
const syntax_string = u32(0xc41a16)
const syntax_number = u32(0x1c00cf)
const syntax_comment = u32(0x5d6c79)
const syntax_type = u32(0x0b4f79)
const syntax_function = u32(0x326d74)
const syntax_directive = u32(0x643820)
const syntax_key = u32(0x0451a5)
const syntax_attribute = u32(0x836c28)
const syntax_added = u32(0x1a7f37)
const syntax_removed = u32(0xcf222e)
const syntax_hunk = u32(0x8250df)

enum FilesSyntaxFamily {
	none_
	code // C-like and script languages: comments, strings, numbers, words
	json
	markup // XML, HTML, SVG, property lists
	yaml
	ini // TOML, INI and other key = value files
	diff
}

// FilesSyntax describes how one language is read.
struct FilesSyntax {
	family        FilesSyntaxFamily
	line_comment  string
	line_comment2 string
	block_open    string
	block_close   string
	// Comments start with # (shells, Python, Ruby, Make...).
	hash_comment bool
	// # starts a C preprocessor directive.
	preprocessor bool
	// `...` is a string, which may run over several lines.
	backtick bool
	// """...""" and '''...''' are strings.
	triple_quotes bool
	// $name is a variable (shells, PHP, Make, Perl).
	dollar_variables bool
	// Keywords match whatever their case (SQL, Dockerfiles).
	ignore_case bool
	// Capitalised words are types (V, Go, Rust, Swift, Java...).
	capital_types bool
	// 'a is a lifetime or label, not a string, #[...] is an attribute and
	// name! a macro (Rust).
	lifetimes bool
	// A line that starts with `target:` names a Make target.
	make_targets bool
	// Keywords only count as a line's first word (Dockerfile instructions).
	leading_keywords bool
	keywords      []string
	types         []string
	literals      []string
}

const syntax_v_keywords = ['fn', 'mut', 'pub', 'struct', 'enum', 'interface', 'union', 'type',
	'const', 'module', 'import', 'return', 'if', 'else', 'for', 'in', 'match', 'or', 'defer', 'go',
	'spawn', 'unsafe', 'as', 'is', 'assert', 'break', 'continue', 'goto', 'lock', 'rlock', 'shared',
	'select', 'sizeof', 'typeof', 'isreftype', 'static', 'volatile', 'atomic', '__global', 'asm',
	'implements']
const syntax_v_types = ['int', 'i8', 'i16', 'i32', 'i64', 'u8', 'u16', 'u32', 'u64', 'f32', 'f64',
	'bool', 'string', 'rune', 'byte', 'voidptr', 'charptr', 'byteptr', 'isize', 'usize', 'any',
	'thread', 'chan', 'map']
const syntax_c_keywords = ['auto', 'break', 'case', 'const', 'continue', 'default', 'do', 'else',
	'enum', 'extern', 'for', 'goto', 'if', 'inline', 'register', 'restrict', 'return', 'sizeof',
	'static', 'struct', 'switch', 'typedef', 'union', 'volatile', 'while', '_Bool', '_Static_assert',
	'class', 'namespace', 'template', 'typename', 'public', 'private', 'protected', 'virtual',
	'override', 'final', 'new', 'delete', 'this', 'operator', 'using', 'friend', 'try', 'catch',
	'throw', 'noexcept', 'constexpr', 'consteval', 'static_cast', 'dynamic_cast',
	'reinterpret_cast', 'const_cast', 'explicit', 'mutable', 'decltype', 'concept', 'requires',
	'co_await', 'co_return', 'co_yield', 'alignas', 'alignof', 'static_assert', 'thread_local']
const syntax_c_types = ['void', 'char', 'short', 'int', 'long', 'float', 'double', 'signed',
	'unsigned', 'bool', 'size_t', 'ssize_t', 'int8_t', 'int16_t', 'int32_t', 'int64_t', 'uint8_t',
	'uint16_t', 'uint32_t', 'uint64_t', 'intptr_t', 'uintptr_t', 'ptrdiff_t', 'wchar_t', 'char8_t',
	'char16_t', 'char32_t', 'FILE', 'std', 'string', 'vector', 'map', 'auto']
const syntax_c_literals = ['true', 'false', 'NULL', 'nullptr']
const syntax_js_keywords = ['break', 'case', 'catch', 'class', 'const', 'continue', 'debugger',
	'default', 'delete', 'do', 'else', 'export', 'extends', 'finally', 'for', 'function', 'if',
	'import', 'in', 'instanceof', 'let', 'new', 'return', 'super', 'switch', 'this', 'throw', 'try',
	'typeof', 'var', 'void', 'while', 'with', 'yield', 'async', 'await', 'of', 'static', 'get', 'set',
	'from', 'as', 'interface', 'type', 'enum', 'implements', 'private', 'public', 'protected',
	'readonly', 'declare', 'namespace', 'abstract', 'keyof', 'satisfies']
const syntax_js_types = ['any', 'number', 'string', 'boolean', 'never', 'unknown', 'object',
	'symbol', 'bigint', 'void']
const syntax_js_literals = ['true', 'false', 'null', 'undefined', 'NaN', 'Infinity']
const syntax_go_keywords = ['break', 'case', 'chan', 'const', 'continue', 'default', 'defer',
	'else', 'fallthrough', 'for', 'func', 'go', 'goto', 'if', 'import', 'interface', 'map',
	'package', 'range', 'return', 'select', 'struct', 'switch', 'type', 'var']
const syntax_go_types = ['bool', 'byte', 'complex64', 'complex128', 'error', 'float32', 'float64',
	'int', 'int8', 'int16', 'int32', 'int64', 'rune', 'string', 'uint', 'uint8', 'uint16', 'uint32',
	'uint64', 'uintptr', 'any']
const syntax_go_literals = ['true', 'false', 'nil', 'iota']
const syntax_rust_keywords = ['as', 'async', 'await', 'break', 'const', 'continue', 'crate', 'dyn',
	'else', 'enum', 'extern', 'fn', 'for', 'if', 'impl', 'in', 'let', 'loop', 'match', 'mod', 'move',
	'mut', 'pub', 'ref', 'return', 'self', 'static', 'struct', 'super', 'trait', 'type', 'unsafe',
	'use', 'where', 'while', 'macro_rules']
const syntax_rust_types = ['i8', 'i16', 'i32', 'i64', 'i128', 'isize', 'u8', 'u16', 'u32', 'u64',
	'u128', 'usize', 'f32', 'f64', 'bool', 'char', 'str', 'Self']
const syntax_java_keywords = ['abstract', 'assert', 'break', 'case', 'catch', 'class', 'const',
	'continue', 'default', 'do', 'else', 'enum', 'extends', 'final', 'finally', 'for', 'goto', 'if',
	'implements', 'import', 'instanceof', 'interface', 'native', 'new', 'package', 'private',
	'protected', 'public', 'return', 'static', 'strictfp', 'super', 'switch', 'synchronized',
	'this', 'throw', 'throws', 'transient', 'try', 'volatile', 'while', 'var', 'val', 'fun', 'when',
	'object', 'companion', 'override', 'open', 'data', 'sealed', 'internal', 'is', 'as', 'in',
	'out', 'by', 'init', 'func', 'let', 'guard', 'struct', 'protocol', 'extension', 'self', 'Self',
	'async', 'await', 'yield', 'namespace', 'using', 'readonly', 'ref', 'virtual', 'def', 'lazy',
	'typealias', 'where', 'get', 'set', 'required', 'late', 'dynamic', 'record', 'sealed']
const syntax_java_types = ['void', 'boolean', 'byte', 'char', 'short', 'int', 'long', 'float',
	'double', 'string', 'object', 'decimal', 'uint', 'ulong', 'bool']
const syntax_java_literals = ['true', 'false', 'null', 'nil']
const syntax_python_keywords = ['and', 'as', 'assert', 'async', 'await', 'break', 'class',
	'continue', 'def', 'del', 'elif', 'else', 'except', 'finally', 'for', 'from', 'global', 'if',
	'import', 'in', 'is', 'lambda', 'nonlocal', 'not', 'or', 'pass', 'raise', 'return', 'try',
	'while', 'with', 'yield', 'match', 'case', 'self']
const syntax_python_types = ['int', 'float', 'str', 'bytes', 'bool', 'list', 'dict', 'set',
	'tuple', 'object', 'type']
const syntax_python_literals = ['True', 'False', 'None']
const syntax_ruby_keywords = ['alias', 'and', 'begin', 'break', 'case', 'class', 'def', 'defined?',
	'do', 'else', 'elsif', 'end', 'ensure', 'for', 'if', 'in', 'module', 'next', 'not', 'or', 'redo',
	'rescue', 'retry', 'return', 'self', 'super', 'then', 'undef', 'unless', 'until', 'when',
	'while', 'yield', 'require', 'attr_reader', 'attr_accessor', 'puts']
const syntax_ruby_literals = ['true', 'false', 'nil']
const syntax_shell_keywords = ['if', 'then', 'else', 'elif', 'fi', 'case', 'esac', 'for', 'while',
	'until', 'do', 'done', 'in', 'function', 'select', 'return', 'exit', 'export', 'local',
	'readonly', 'set', 'unset', 'shift', 'source', 'echo', 'printf', 'cd', 'exec', 'eval', 'trap',
	'break', 'continue', 'declare', 'alias', 'test', 'read']
const syntax_php_keywords = ['abstract', 'and', 'array', 'as', 'break', 'case', 'catch', 'class',
	'clone', 'const', 'continue', 'declare', 'default', 'do', 'echo', 'else', 'elseif', 'empty',
	'enddeclare', 'endfor', 'endforeach', 'endif', 'endswitch', 'endwhile', 'extends', 'final',
	'finally', 'fn', 'for', 'foreach', 'function', 'global', 'if', 'implements', 'include',
	'instanceof', 'interface', 'isset', 'list', 'match', 'namespace', 'new', 'or', 'print',
	'private', 'protected', 'public', 'require', 'require_once', 'return', 'static', 'switch',
	'throw', 'trait', 'try', 'unset', 'use', 'var', 'while', 'yield']
const syntax_sql_keywords = ['select', 'from', 'where', 'and', 'or', 'not', 'insert', 'into',
	'values', 'update', 'set', 'delete', 'create', 'table', 'drop', 'alter', 'add', 'index', 'view',
	'join', 'inner', 'left', 'right', 'outer', 'full', 'on', 'as', 'group', 'by', 'order', 'having',
	'limit', 'offset', 'union', 'all', 'distinct', 'primary', 'key', 'foreign', 'references',
	'unique', 'default', 'check', 'constraint', 'begin', 'commit', 'rollback', 'transaction', 'case',
	'when', 'then', 'else', 'end', 'in', 'is', 'like', 'between', 'exists', 'asc', 'desc', 'with',
	'returning', 'if', 'database', 'schema', 'grant', 'revoke', 'trigger', 'procedure', 'function']
const syntax_sql_types = ['int', 'integer', 'bigint', 'smallint', 'serial', 'text', 'varchar',
	'char', 'boolean', 'bool', 'date', 'time', 'timestamp', 'real', 'float', 'double', 'numeric',
	'decimal', 'blob', 'json', 'jsonb', 'uuid']
const syntax_sql_literals = ['null', 'true', 'false']
const syntax_lua_keywords = ['and', 'break', 'do', 'else', 'elseif', 'end', 'for', 'function',
	'goto', 'if', 'in', 'local', 'not', 'or', 'repeat', 'return', 'then', 'until', 'while']
const syntax_lua_literals = ['true', 'false', 'nil']
const syntax_docker_keywords = ['from', 'run', 'cmd', 'label', 'expose', 'env', 'add', 'copy',
	'entrypoint', 'volume', 'user', 'workdir', 'arg', 'onbuild', 'stopsignal', 'healthcheck',
	'shell', 'maintainer', 'as']
const syntax_make_keywords = ['ifeq', 'ifneq', 'ifdef', 'ifndef', 'else', 'endif', 'include',
	'define', 'endef', 'export', 'override', 'vpath', '.PHONY']
const syntax_css_keywords = ['important', 'inherit', 'initial', 'unset', 'none', 'auto']
const syntax_yaml_literals = ['true', 'false', 'null', 'yes', 'no', 'on', 'off', '~']
const syntax_v_literals = ['true', 'false', 'none', 'nil']
const syntax_rust_literals = ['true', 'false', 'None', 'Some', 'Ok', 'Err']
const syntax_zig_literals = ['true', 'false', 'null', 'undefined']
const syntax_php_literals = ['true', 'false', 'null', 'TRUE', 'FALSE', 'NULL']
const syntax_perl_keywords = ['my', 'our', 'sub', 'use', 'if', 'elsif', 'else', 'unless',
	'while', 'for', 'foreach', 'return', 'package', 'print', 'local', 'last', 'next']
const syntax_shell_literals = ['true', 'false']
const syntax_haskell_keywords = ['module', 'import', 'where', 'let', 'in', 'case', 'of', 'if',
	'then', 'else', 'data', 'type', 'newtype', 'class', 'instance', 'deriving', 'do']
const syntax_json_literals = ['true', 'false', 'null']
const syntax_ini_literals = ['true', 'false', 'yes', 'no', 'on', 'off']
const syntax_cmake_keywords = ['if', 'else', 'elseif', 'endif', 'foreach', 'endforeach', 'function',
	'endfunction', 'macro', 'endmacro', 'set', 'project', 'add_executable',
	'add_library', 'target_link_libraries', 'include', 'find_package']

// files_quicklook_syntax picks the language of a source file by its
// extension or, for files known by name, by its name.
fn files_quicklook_syntax(path string) FilesSyntax {
	lower := path.to_lower()
	defer { unsafe { lower.free() } }
	extension := files_quicklook_extension(lower)
	defer { unsafe { extension.free() } }
	slash := lower.last_index('/') or { -1 }
	name := lower[slash + 1..]
	defer { unsafe { name.free() } }
	c_like := FilesSyntax{
		family:       .code
		line_comment: '//'
		block_open:   '/*'
		block_close:  '*/'
	}
	match extension {
		'.v', '.vsh', '.vv' {
			return FilesSyntax{
				...c_like
				capital_types: true
				keywords:      syntax_v_keywords
				types:         syntax_v_types
				literals: syntax_v_literals
			}
		}
		'.c', '.h', '.cc', '.cpp', '.cxx', '.hh', '.hpp', '.hxx', '.m', '.mm', '.ino' {
			return FilesSyntax{
				...c_like
				preprocessor: true
				keywords:     syntax_c_keywords
				types:        syntax_c_types
				literals:     syntax_c_literals
			}
		}
		'.js', '.mjs', '.cjs', '.jsx', '.ts', '.tsx', '.vue', '.svelte' {
			return FilesSyntax{
				...c_like
				backtick:      true
				capital_types: true
				keywords:      syntax_js_keywords
				types:         syntax_js_types
				literals:      syntax_js_literals
			}
		}
		'.go' {
			return FilesSyntax{
				...c_like
				backtick:      true
				capital_types: true
				keywords:      syntax_go_keywords
				types:         syntax_go_types
				literals:      syntax_go_literals
			}
		}
		'.rs' {
			return FilesSyntax{
				...c_like
				lifetimes:     true
				capital_types: true
				keywords:      syntax_rust_keywords
				types:         syntax_rust_types
				literals: syntax_rust_literals
			}
		}
		'.zig', '.d', '.nim' {
			return FilesSyntax{
				...c_like
				capital_types: true
				keywords:      syntax_rust_keywords
				types:         syntax_rust_types
				literals: syntax_zig_literals
			}
		}
		'.java', '.kt', '.kts', '.scala', '.groovy', '.gradle', '.cs', '.swift', '.dart' {
			return FilesSyntax{
				...c_like
				triple_quotes: extension in ['.kt', '.kts', '.scala', '.swift', '.dart', '.groovy']!
				capital_types: true
				keywords:      syntax_java_keywords
				types:         syntax_java_types
				literals:      syntax_java_literals
			}
		}
		'.php' {
			return FilesSyntax{
				...c_like
				hash_comment:     true
				dollar_variables: true
				keywords:         syntax_php_keywords
				literals: syntax_php_literals
			}
		}
		'.css', '.scss', '.sass', '.less' {
			return FilesSyntax{
				family:       .code
				line_comment: if extension == '.css' { '' } else { '//' }
				block_open:   '/*'
				block_close:  '*/'
				keywords:     syntax_css_keywords
			}
		}
		'.py', '.pyw', '.pyi' {
			return FilesSyntax{
				family:        .code
				hash_comment:  true
				triple_quotes: true
				capital_types: true
				keywords:      syntax_python_keywords
				types:         syntax_python_types
				literals:      syntax_python_literals
			}
		}
		'.rb' {
			return FilesSyntax{
				family:        .code
				hash_comment:  true
				capital_types: true
				keywords:      syntax_ruby_keywords
				literals:      syntax_ruby_literals
			}
		}
		'.pl', '.pm' {
			return FilesSyntax{
				family:           .code
				hash_comment:     true
				dollar_variables: true
				keywords: syntax_perl_keywords
			}
		}
		'.sh', '.bash', '.zsh', '.ksh', '.fish', '.bats' {
			return FilesSyntax{
				family:           .code
				hash_comment:     true
				dollar_variables: true
				keywords:         syntax_shell_keywords
				literals: syntax_shell_literals
			}
		}
		'.sql' {
			return FilesSyntax{
				family:       .code
				line_comment: '--'
				block_open:   '/*'
				block_close:  '*/'
				ignore_case:  true
				keywords:     syntax_sql_keywords
				types:        syntax_sql_types
				literals:     syntax_sql_literals
			}
		}
		'.lua' {
			return FilesSyntax{
				family:       .code
				line_comment: '--'
				block_open:   '--[['
				block_close:  ']]'
				keywords:     syntax_lua_keywords
				literals:     syntax_lua_literals
			}
		}
		'.hs' {
			return FilesSyntax{
				family:        .code
				line_comment:  '--'
				block_open:    '{-'
				block_close:   '-}'
				capital_types: true
				keywords: syntax_haskell_keywords
			}
		}
		'.json', '.jsonc', '.json5', '.ndjson', '.geojson', '.webmanifest' {
			return FilesSyntax{
				family:       .json
				line_comment: '//'
				block_open:   '/*'
				block_close:  '*/'
				literals: syntax_json_literals
			}
		}
		'.xml', '.svg', '.plist', '.xsl', '.xaml', '.xib', '.storyboard', '.csproj', '.html', '.htm',
		'.xhtml' {
			return FilesSyntax{
				family: .markup
			}
		}
		'.yml', '.yaml' {
			return FilesSyntax{
				family:   .yaml
				literals: syntax_yaml_literals
			}
		}
		'.toml', '.ini', '.cfg', '.conf', '.config', '.properties', '.env', '.desktop', '.service',
		'.editorconfig', '.gitconfig', '.npmrc' {
			return FilesSyntax{
				family:   .ini
				literals: syntax_ini_literals
			}
		}
		'.diff', '.patch' {
			return FilesSyntax{
				family: .diff
			}
		}
		'.mk', '.cmake' {
			return FilesSyntax{
				family:           .code
				hash_comment:     true
				dollar_variables: true
				make_targets:     true
				keywords:         syntax_make_keywords
			}
		}
		else {}
	}
	if name in ['makefile', 'gnumakefile'] {
		return FilesSyntax{
			family:           .code
			hash_comment:     true
			dollar_variables: true
			make_targets:     true
			keywords:         syntax_make_keywords
		}
	}
	if name in ['dockerfile', 'containerfile'] || name.starts_with('dockerfile.') {
		return FilesSyntax{
			family:           .code
			hash_comment:     true
			dollar_variables: true
			ignore_case:      true
			leading_keywords: true
			keywords:         syntax_docker_keywords
		}
	}
	if name in ['.bashrc', '.zshrc', '.profile', 'pkgbuild', 'apkbuild'] {
		return FilesSyntax{
			family:           .code
			hash_comment:     true
			dollar_variables: true
			keywords:         syntax_shell_keywords
		}
	}
	if name == 'cmakelists.txt' {
		return FilesSyntax{
			family:           .code
			hash_comment:     true
			dollar_variables: true
			ignore_case:      true
			keywords: syntax_cmake_keywords
		}
	}
	return FilesSyntax{}
}

// FilesQuickLookToken is a run of one colour on a line, at its column.
struct FilesQuickLookToken {
	text   string
	column int
	color  u32
}

// FilesSyntaxState is what carries over from one line to the next.
struct FilesSyntaxState {
mut:
	block_comment bool
	// The quote that closes a string still open at the end of the line.
	string_close string
	// Inside a markup tag that continues on the next line.
	in_tag bool
}

@[inline]
fn syntax_is_word_start(ch u8) bool {
	return (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || ch == `_` || ch >= 0x80
}

@[inline]
fn syntax_is_word(ch u8) bool {
	return syntax_is_word_start(ch) || (ch >= `0` && ch <= `9`)
}

// syntax_quote is a one-character closing quote, without allocating it.
fn syntax_quote(ch u8) string {
	return match ch {
		`"` { '"' }
		`'` { "'" }
		else { '`' }
	}
}

// syntax_slice borrows line[from..to]; it lives as long as the line.
@[inline]
fn syntax_slice(line string, from int, to int) string {
	return unsafe { tos(line.str + from, to - from) }
}

@[inline]
fn syntax_starts(line string, at int, prefix string) bool {
	if prefix.len == 0 || at + prefix.len > line.len {
		return false
	}
	for k in 0 .. prefix.len {
		if line[at + k] != prefix[k] {
			return false
		}
	}
	return true
}

// syntax_paint colours bytes from..to.
@[inline]
fn syntax_paint(mut colors []u32, from int, to int, color u32) {
	end := if to > colors.len { colors.len } else { to }
	for k in from .. end {
		colors[k] = color
	}
}

// syntax_find returns where needle starts at or after from, or -1.
fn syntax_find(line string, from int, needle string) int {
	mut at := from
	for at + needle.len <= line.len {
		if syntax_starts(line, at, needle) {
			return at
		}
		at++
	}
	return -1
}

// syntax_string_end scans a string's body from `from` to its closing quote,
// stepping over backslash escapes. It returns the index after the quote, or
// -1 when the line ends first.
fn syntax_string_end(line string, from int, close string) int {
	mut at := from
	for at < line.len {
		if line[at] == `\\` && close.len == 1 {
			at += 2
			continue
		}
		if syntax_starts(line, at, close) {
			return at + close.len
		}
		at++
	}
	return -1
}

fn syntax_word_matches(list []string, word string, ignore_case bool) bool {
	if !ignore_case {
		return word in list
	}
	lower := word.to_lower()
	defer { unsafe { lower.free() } }
	return lower in list
}

// colors_for_line colours one line of code. A byte left 0 is plain text.
fn (s &FilesSyntax) colors_for_line(line string, mut state FilesSyntaxState, mut colors []u32) {
	match s.family {
		.code { s.code_colors(line, mut state, mut colors) }
		.json { s.json_colors(line, mut state, mut colors) }
		.markup { s.markup_colors(line, mut state, mut colors) }
		.yaml { s.yaml_colors(line, mut colors) }
		.ini { s.ini_colors(line, mut colors) }
		.diff { s.diff_colors(line, mut colors) }
		.none_ {}
	}
}

// continue_open colours what a block comment or string left open on the
// previous line still covers, and returns where ordinary text resumes.
fn (s &FilesSyntax) continue_open(line string, mut state FilesSyntaxState, mut colors []u32) int {
	if state.block_comment {
		end := syntax_find(line, 0, s.block_close)
		if end < 0 {
			syntax_paint(mut colors, 0, line.len, syntax_comment)
			return line.len
		}
		state.block_comment = false
		syntax_paint(mut colors, 0, end + s.block_close.len, syntax_comment)
		return end + s.block_close.len
	}
	if state.string_close.len > 0 {
		end := syntax_string_end(line, 0, state.string_close)
		if end < 0 {
			syntax_paint(mut colors, 0, line.len, syntax_string)
			return line.len
		}
		state.string_close = ''
		syntax_paint(mut colors, 0, end, syntax_string)
		return end
	}
	return 0
}

// string_at colours a string that starts at `at`, if one does, and returns
// the index after it; it returns `at` when there is none.
fn (s &FilesSyntax) string_at(line string, at int, mut state FilesSyntaxState, mut colors []u32) int {
	ch := line[at]
	if ch != `"` && ch != `'` && !(ch == `\`` && s.backtick) {
		return at
	}
	if s.lifetimes && ch == `'` && !(at + 2 < line.len && (line[at + 2] == `'` || line[at + 1] == `\\`)) {
		// A lifetime or loop label: 'a, 'static.
		mut end := at + 1
		for end < line.len && syntax_is_word(line[end]) { end++ }
		syntax_paint(mut colors, at, end, syntax_type)
		return if end > at + 1 { end } else { at + 1 }
	}
	mut close := syntax_quote(ch)
	mut open_len := 1
	if s.triple_quotes && (ch == `"` || ch == `'`) && at + 2 < line.len && line[at + 1] == ch
		&& line[at + 2] == ch {
		close = if ch == `"` { '"""' } else { "'''" }
		open_len = 3
	}
	end := syntax_string_end(line, at + open_len, close)
	if end < 0 {
		syntax_paint(mut colors, at, line.len, syntax_string)
		// Only strings that may span lines stay open.
		if open_len == 3 || ch == `\`` {
			state.string_close = close
		}
		return line.len
	}
	syntax_paint(mut colors, at, end, syntax_string)
	return end
}

fn syntax_number_end(line string, at int) int {
	mut end := at
	for end < line.len && (syntax_is_word(line[end]) || line[end] == `.`
		|| ((line[end] == `+` || line[end] == `-`) && end > at
		&& (line[end - 1] == `e` || line[end - 1] == `E`) && line[at] != `0`)) {
		end++
	}
	return end
}

fn (s &FilesSyntax) code_colors(line string, mut state FilesSyntaxState, mut colors []u32) {
	mut at := s.continue_open(line, mut state, mut colors)
	// A C preprocessor directive or a line that starts with a decorator.
	mut first := at
	for first < line.len && line[first] == ` ` { first++ }
	if s.preprocessor && first < line.len && line[first] == `#` {
		mut end := first + 1
		for end < line.len && line[end] == ` ` { end++ }
		for end < line.len && syntax_is_word(line[end]) { end++ }
		syntax_paint(mut colors, first, end, syntax_directive)
		at = end
		// #include <file> names a file.
		for at < line.len && line[at] == ` ` { at++ }
		if at < line.len && line[at] == `<` {
			close := syntax_find(line, at, '>')
			if close > 0 {
				syntax_paint(mut colors, at, close + 1, syntax_string)
				at = close + 1
			}
		}
	}
	if s.lifetimes && (syntax_starts(line, first, '#[') || syntax_starts(line, first, '#![')) {
		close := syntax_find(line, first, ']')
		end := if close > 0 { close + 1 } else { line.len }
		syntax_paint(mut colors, first, end, syntax_directive)
		at = end
	}
	if s.make_targets && at == 0 && line.len > 0 && line[0] !in [u8(` `), `\t`, `#`] {
		// target: prerequisites, but not NAME := value.
		colon := syntax_find(line, 0, ':')
		if colon > 0 && !(colon + 1 < line.len && line[colon + 1] == `=`)
			&& syntax_find(syntax_slice(line, 0, colon), 0, "=") < 0 {
			syntax_paint(mut colors, 0, colon, syntax_function)
			at = colon + 1
		}
	}
	mut previous_word := ''
	for at < line.len {
		ch := line[at]
		if ch == ` ` {
			at++
			continue
		}
		if syntax_starts(line, at, s.line_comment) || syntax_starts(line, at, s.line_comment2)
			|| (s.hash_comment && ch == `#` && (at == 0 || line[at - 1] == ` `
			|| line[at - 1] == `\t`)) {
			syntax_paint(mut colors, at, line.len, syntax_comment)
			break
		}
		if syntax_starts(line, at, s.block_open) {
			end := syntax_find(line, at + s.block_open.len, s.block_close)
			if end < 0 {
				syntax_paint(mut colors, at, line.len, syntax_comment)
				state.block_comment = true
				break
			}
			syntax_paint(mut colors, at, end + s.block_close.len, syntax_comment)
			at = end + s.block_close.len
			continue
		}
		after_string := s.string_at(line, at, mut state, mut colors)
		if after_string != at {
			at = after_string
			continue
		}
		// Attributes and decorators: @[inline], @Override, @property.
		if ch == `@` && at + 1 < line.len && (syntax_is_word_start(line[at + 1]) || line[at + 1] == `[`) {
			mut end := at + 1
			if line[end] == `[` {
				close := syntax_find(line, end, ']')
				end = if close > 0 { close + 1 } else { line.len }
			} else {
				for end < line.len && (syntax_is_word(line[end]) || line[end] == `.`) { end++ }
			}
			syntax_paint(mut colors, at, end, syntax_directive)
			at = end
			continue
		}
		if s.dollar_variables && ch == `$` && at + 1 < line.len {
			mut end := at + 1
			if line[end] == `{` || line[end] == `(` {
				closer := if line[end] == `{` { '}' } else { ')' }
				close := syntax_find(line, end, closer)
				end = if close > 0 { close + 1 } else { line.len }
			} else {
				for end < line.len && (syntax_is_word(line[end]) || line[end] in [`@`, `?`, `#`, `*`, `!`, `<`, `^`]) {
					end++
					if !syntax_is_word(line[end - 1]) { break }
				}
			}
			syntax_paint(mut colors, at, end, syntax_type)
			at = end
			continue
		}
		if (ch >= `0` && ch <= `9`) || (ch == `.` && at + 1 < line.len && line[at + 1] >= `0`
			&& line[at + 1] <= `9` && (at == 0 || !syntax_is_word(line[at - 1]))) {
			end := syntax_number_end(line, at)
			syntax_paint(mut colors, at, end, syntax_number)
			at = end
			continue
		}
		if syntax_is_word_start(ch) || (ch == `$` && !s.dollar_variables) {
			mut end := at + 1
			for end < line.len && syntax_is_word(line[end]) { end++ }
			word := syntax_slice(line, at, end)
			mut next := end
			for next < line.len && line[next] == ` ` { next++ }
			// FROM image AS stage names a build stage.
			color := if (!s.leading_keywords || at == first || word == 'AS' || word == 'as')
				&& syntax_word_matches(s.keywords, word, s.ignore_case) {
				syntax_keyword
			} else if syntax_word_matches(s.literals, word, s.ignore_case) {
				syntax_keyword
			} else if syntax_word_matches(s.types, word, s.ignore_case)
				|| (s.capital_types && word[0] >= `A` && word[0] <= `Z` && word.len > 1) {
				syntax_type
			} else if (next < line.len && line[next] == `(`)
				|| (s.lifetimes && end < line.len && line[end] == `!`)
				|| previous_word in ['fn', 'def', 'func', 'function', 'fun', 'sub']! {
				syntax_function
			} else {
				u32(0)
			}
			syntax_paint(mut colors, at, end, color)
			previous_word = word
			at = end
			continue
		}
		at++
	}
}

fn (s &FilesSyntax) json_colors(line string, mut state FilesSyntaxState, mut colors []u32) {
	mut at := s.continue_open(line, mut state, mut colors)
	for at < line.len {
		ch := line[at]
		if syntax_starts(line, at, '//') {
			syntax_paint(mut colors, at, line.len, syntax_comment)
			return
		}
		if syntax_starts(line, at, '/*') {
			end := syntax_find(line, at + 2, '*/')
			if end < 0 {
				syntax_paint(mut colors, at, line.len, syntax_comment)
				state.block_comment = true
				return
			}
			syntax_paint(mut colors, at, end + 2, syntax_comment)
			at = end + 2
			continue
		}
		if ch == `"` {
			end := syntax_string_end(line, at + 1, '"')
			stop := if end < 0 { line.len } else { end }
			mut next := stop
			for next < line.len && (line[next] == ` ` || line[next] == `\t`) { next++ }
			// A string followed by a colon is a member's name.
			syntax_paint(mut colors, at, stop, if next < line.len && line[next] == `:` {
				syntax_key
			} else {
				syntax_string
			})
			at = stop
			continue
		}
		if (ch >= `0` && ch <= `9`) || ch == `-` {
			end := syntax_number_end(line, at + 1)
			syntax_paint(mut colors, at, end, syntax_number)
			at = end
			continue
		}
		if syntax_is_word_start(ch) {
			mut end := at + 1
			for end < line.len && syntax_is_word(line[end]) { end++ }
			if syntax_slice(line, at, end) in s.literals {
				syntax_paint(mut colors, at, end, syntax_keyword)
			}
			at = end
			continue
		}
		at++
	}
}

fn (s &FilesSyntax) markup_colors(line string, mut state FilesSyntaxState, mut colors []u32) {
	mut at := 0
	if state.block_comment {
		end := syntax_find(line, 0, '-->')
		if end < 0 {
			syntax_paint(mut colors, 0, line.len, syntax_comment)
			return
		}
		state.block_comment = false
		syntax_paint(mut colors, 0, end + 3, syntax_comment)
		at = end + 3
	}
	for at < line.len {
		ch := line[at]
		if state.in_tag {
			if ch == `>` || syntax_starts(line, at, '/>') || syntax_starts(line, at, '?>') {
				width := if ch == `>` { 1 } else { 2 }
				syntax_paint(mut colors, at, at + width, syntax_keyword)
				state.in_tag = false
				at += width
				continue
			}
			if ch == `"` || ch == `'` {
				end := syntax_string_end(line, at + 1, syntax_quote(ch))
				stop := if end < 0 { line.len } else { end }
				syntax_paint(mut colors, at, stop, syntax_string)
				at = stop
				continue
			}
			if syntax_is_word_start(ch) {
				mut end := at + 1
				for end < line.len && (syntax_is_word(line[end]) || line[end] in [`-`, `:`, `.`]) { end++ }
				syntax_paint(mut colors, at, end, syntax_attribute)
				at = end
				continue
			}
			at++
			continue
		}
		if syntax_starts(line, at, '<!--') {
			end := syntax_find(line, at + 4, '-->')
			if end < 0 {
				syntax_paint(mut colors, at, line.len, syntax_comment)
				state.block_comment = true
				return
			}
			syntax_paint(mut colors, at, end + 3, syntax_comment)
			at = end + 3
			continue
		}
		if ch == `<` {
			mut end := at + 1
			for end < line.len && line[end] in [`/`, `?`, `!`] { end++ }
			for end < line.len && (syntax_is_word(line[end]) || line[end] in [`-`, `:`, `.`]) { end++ }
			syntax_paint(mut colors, at, end, syntax_keyword)
			state.in_tag = true
			at = end
			continue
		}
		if ch == `&` {
			end := syntax_find(line, at, ';')
			if end > at && end - at < 12 {
				syntax_paint(mut colors, at, end + 1, syntax_number)
				at = end + 1
				continue
			}
		}
		at++
	}
}

// syntax_scalar colours a YAML or INI value: quoted strings, numbers and
// the literals.
fn (s &FilesSyntax) syntax_scalar(line string, from int, mut colors []u32) {
	mut at := from
	for at < line.len && (line[at] == ` ` || line[at] == `\t`) { at++ }
	if at >= line.len {
		return
	}
	ch := line[at]
	if ch == `"` || ch == `'` {
		end := syntax_string_end(line, at + 1, syntax_quote(ch))
		syntax_paint(mut colors, at, if end < 0 { line.len } else { end }, syntax_string)
		return
	}
	mut end := line.len
	comment := syntax_find(line, at, ' #')
	if comment >= 0 {
		end = comment
		syntax_paint(mut colors, comment + 1, line.len, syntax_comment)
	}
	mut stop := end
	for stop > at && (line[stop - 1] == ` ` || line[stop - 1] == `\t`) { stop-- }
	if stop <= at {
		return
	}
	// An inline table or a list: colour what is inside it.
	if ch == `{` || ch == `[` {
		s.syntax_inline(line, at, stop, mut colors)
		return
	}
	value := syntax_slice(line, at, stop)
	lower := value.to_lower()
	defer { unsafe { lower.free() } }
	if lower in s.literals {
		syntax_paint(mut colors, at, at + value.len, syntax_keyword)
	} else if (value[0] >= `0` && value[0] <= `9`) || (value[0] == `-` && value.len > 1
		&& value[1] >= `0` && value[1] <= `9`) {
		if syntax_number_end(value, 1) == value.len {
			syntax_paint(mut colors, at, at + value.len, syntax_number)
		}
	}
}

// syntax_inline colours an inline table or list, { a = "x", b = 1 } or
// [1, "two"]: its keys, strings, numbers and literals.
fn (s &FilesSyntax) syntax_inline(line string, from int, to int, mut colors []u32) {
	mut at := from
	for at < to {
		ch := line[at]
		if ch == `"` || ch == `'` {
			end := syntax_string_end(line, at + 1, syntax_quote(ch))
			stop := if end < 0 || end > to { to } else { end }
			syntax_paint(mut colors, at, stop, syntax_string)
			at = stop
			continue
		}
		if (ch >= `0` && ch <= `9`) || (ch == `-` && at + 1 < to && line[at + 1] >= `0` && line[at + 1] <= `9`) {
			end := syntax_number_end(line, at + 1)
			syntax_paint(mut colors, at, end, syntax_number)
			at = end
			continue
		}
		if syntax_is_word_start(ch) {
			mut end := at + 1
			for end < to && (syntax_is_word(line[end]) || line[end] == `-`) { end++ }
			mut next := end
			for next < to && line[next] == ` ` { next++ }
			word := syntax_slice(line, at, end)
			if next < to && (line[next] == `=` || line[next] == `:`) {
				syntax_paint(mut colors, at, end, syntax_key)
			} else if word in s.literals {
				syntax_paint(mut colors, at, end, syntax_keyword)
			}
			at = end
			continue
		}
		at++
	}
}

fn (s &FilesSyntax) yaml_colors(line string, mut colors []u32) {
	mut at := 0
	for at < line.len && (line[at] == ` ` || line[at] == `\t`) { at++ }
	if at >= line.len {
		return
	}
	if line[at] == `#` {
		syntax_paint(mut colors, at, line.len, syntax_comment)
		return
	}
	if syntax_starts(line, at, '---') || syntax_starts(line, at, '...') {
		syntax_paint(mut colors, at, line.len, syntax_directive)
		return
	}
	if syntax_starts(line, at, '- ') {
		syntax_paint(mut colors, at, at + 1, syntax_keyword)
		at += 2
	}
	// key: value
	mut colon := at
	for colon < line.len && line[colon] != `:` && line[colon] != `#` && line[colon] != `"`
		&& line[colon] != `'` {
		colon++
	}
	if colon < line.len && line[colon] == `:` && (colon + 1 == line.len || line[colon + 1] == ` `) {
		syntax_paint(mut colors, at, colon, syntax_key)
		s.syntax_scalar(line, colon + 1, mut colors)
		return
	}
	s.syntax_scalar(line, at, mut colors)
}

fn (s &FilesSyntax) ini_colors(line string, mut colors []u32) {
	mut at := 0
	for at < line.len && (line[at] == ` ` || line[at] == `\t`) { at++ }
	if at >= line.len {
		return
	}
	if line[at] == `#` || line[at] == `;` {
		syntax_paint(mut colors, at, line.len, syntax_comment)
		return
	}
	if line[at] == `[` {
		syntax_paint(mut colors, at, line.len, syntax_keyword)
		return
	}
	mut equals := at
	for equals < line.len && line[equals] != `=` && line[equals] != `:` { equals++ }
	if equals < line.len {
		syntax_paint(mut colors, at, equals, syntax_key)
		s.syntax_scalar(line, equals + 1, mut colors)
	}
}

fn (s &FilesSyntax) diff_colors(line string, mut colors []u32) {
	if line.len == 0 {
		return
	}
	color := if line.starts_with('+++') || line.starts_with('---') || line.starts_with('diff ')
		|| line.starts_with('index ') {
		syntax_directive
	} else if line.starts_with('@@') {
		syntax_hunk
	} else if line[0] == `+` {
		syntax_added
	} else if line[0] == `-` {
		syntax_removed
	} else {
		u32(0)
	}
	syntax_paint(mut colors, 0, line.len, color)
}

// highlight splits the preview's lines into coloured tokens, when the file
// is code in a language it knows. Spaces separate tokens and are not drawn.
fn (mut p FilesQuickLook) highlight() {
	syntax := files_quicklook_syntax(p.path)
	if syntax.family == .none_ || p.lines.len == 0 {
		return
	}
	mut state := FilesSyntaxState{}
	mut colors := []u32{cap: files_quicklook_max_line_bytes}
	defer { unsafe { colors.free() } }
	p.line_tokens = []int{cap: p.lines.len + 1}
	p.tokens = []FilesQuickLookToken{cap: p.lines.len * 6}
	unsafe {
		p.tokens.flags |= .noslices
	}
	for line in p.lines {
		p.line_tokens << p.tokens.len
		colors.clear()
		for _ in 0 .. line.len {
			colors << u32(0)
		}
		syntax.colors_for_line(line, mut state, mut colors)
		mut start := 0
		mut column := 0
		for start < line.len {
			if line[start] == ` ` {
				start++
				column++
				continue
			}
			mut end := start + 1
			for end < line.len && line[end] != ` ` && colors[end] == colors[start] {
				end++
			}
			// Keep a multi-byte character whole.
			for end < line.len && line[end] & 0xc0 == 0x80 {
				end++
			}
			p.tokens << FilesQuickLookToken{
				text:   line[start..end]
				column: column
				color:  colors[start]
			}
			for k in start .. end {
				if line[k] & 0xc0 != 0x80 {
					column++
				}
			}
			start = end
		}
	}
	p.line_tokens << p.tokens.len
}

fn (mut p FilesQuickLook) free_tokens() {
	if p.tokens.cap > 0 {
		for token in p.tokens {
			unsafe { token.text.free() }
		}
		unsafe { p.tokens.free() }
	}
	if p.line_tokens.cap > 0 {
		unsafe { p.line_tokens.free() }
	}
	p.tokens = []FilesQuickLookToken{}
	p.line_tokens = []int{}
}
