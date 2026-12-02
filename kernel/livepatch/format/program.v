// SPDX-License-Identifier: GPL-2.0-or-later
module format

pub const echo_target = 'icmp-echo/v1'
pub const max_write = 512
const max_instructions = 16

enum Opcode {
	constant
	length
	ipv6
	le
	eq
	and_
	or_
	not_
}

struct Instruction {
	opcode Opcode
	value  u16
}

pub struct Program {
mut:
	code [max_instructions]Instruction
	size int
}

pub struct Command {
pub:
	generation u64
	rollback   bool
	program    Program
}

fn whitespace(ch u8) bool {
	return ch == ` ` || ch == `\t` || ch == `\n` || ch == `\r`
}

// Borrow a token from the write buffer. The parsed program retains only values.
fn token(text string, mut cursor &int) string {
	for *cursor < text.len && whitespace(text[*cursor]) {
		unsafe { *cursor += 1 }
	}
	start := *cursor
	for *cursor < text.len && !whitespace(text[*cursor]) {
		unsafe { *cursor += 1 }
	}
	return unsafe { tos(text.str + start, *cursor - start) }
}

fn number(value string, limit u64) ?u64 {
	if value.len == 0 { return none }
	mut result := u64(0)
	for ch in value {
		if ch < `0` || ch > `9` { return none }
		digit := u64(ch - `0`)
		if result > (limit - digit) / 10 { return none }
		result = result * 10 + digit
	}
	return result
}

fn instruction(word string) ?Instruction {
	return match word {
		'length' { Instruction{ opcode: .length } }
		'ipv6' { Instruction{ opcode: .ipv6 } }
		'le' { Instruction{ opcode: .le } }
		'eq' { Instruction{ opcode: .eq } }
		'and' { Instruction{ opcode: .and_ } }
		'or' { Instruction{ opcode: .or_ } }
		'not' { Instruction{ opcode: .not_ } }
		else { Instruction{ value: u16(number(word, 65535)?) } }
	}
}

pub fn parse(text string) ?Command {
	if text.len == 0 || text.len > max_write { return none }
	mut cursor := 0
	if token(text, mut &cursor) != echo_target { return none }
	generation := number(token(text, mut &cursor), ~u64(0))?
	mut word := token(text, mut &cursor)
	if word == 'rollback' {
		if token(text, mut &cursor).len != 0 { return none }
		return Command{ generation: generation, rollback: true }
	}
	mut program := Program{}
	mut depth := 0
	for word.len > 0 {
		if program.size == max_instructions { return none }
		step := instruction(word)?
		consumed := match step.opcode {
			.constant, .length, .ipv6 { 0 }
			.not_ { 1 }
			else { 2 }
		}
		if depth < consumed { return none }
		depth += 1 - consumed
		program.code[program.size] = step
		program.size++
		word = token(text, mut &cursor)
	}
	if depth != 1 { return none }
	return Command{ generation: generation, program: program }
}

pub fn (program &Program) active() bool {
	return program.size != 0
}

// Verified programs are straight-line, use at most sixteen stack entries,
// and consume only scalar inputs. Zero means denied.
pub fn (program &Program) allow(length u32, ipv6 bool) bool {
	if !program.active() { return true }
	mut stack := [max_instructions]u32{}
	mut depth := 0
	for index in 0 .. program.size {
		step := program.code[index]
		match step.opcode {
			.constant, .length, .ipv6 {
				stack[depth] = match step.opcode {
					.length { length }
					.ipv6 { u32(ipv6) }
					else { u32(step.value) }
				}
				depth++
			}
			.not_ { stack[depth - 1] = u32(stack[depth - 1] == 0) }
			else {
				depth--
				left := stack[depth - 1]
				right := stack[depth]
				stack[depth - 1] = u32(match step.opcode {
					.le { left <= right }
					.eq { left == right }
					.and_ { left != 0 && right != 0 }
					else { left != 0 || right != 0 }
				})
			}
		}
	}
	return stack[0] != 0
}
