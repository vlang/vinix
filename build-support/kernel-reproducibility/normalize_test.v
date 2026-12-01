// SPDX-License-Identifier: GPL-2.0-or-later
module main

fn test_path_hash_replacement_retains_spans_and_references() {
	expected := 'i64 __discard_1_10_11 = 0; __discard_1_10_11++; i64 __discard_2_10_11; i64 __discard_1_32_33;'
	assert normalize_discard_names('i64 __discard_4843_10_11 = 0; __discard_4843_10_11++; i64 __discard_17_10_11; i64 __discard_4843_32_33;') == expected
	assert normalize_discard_names('i64 __discard_10_10_11 = 0; __discard_10_10_11++; i64 __discard_77159_10_11; i64 __discard_10_32_33;') == expected
}

fn test_only_generated_identifiers_are_changed() {
	source := r'// __discard_3_4_5
/* __discard_3_4_5 */
char* s = "quoted \" __discard_3_4_5";
' + "int c = '\\'';\n" + 'int __discard_synthetic_3_4_5, prefix__discard_3_4_5, __discard_3_4_5_suffix;
int __discard_3_4_5;'
	assert normalize_discard_names(source) == source.all_before_last('3_4_5') + '1_4_5;'
}
