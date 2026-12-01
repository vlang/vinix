// SPDX-License-Identifier: GPL-2.0-or-later
module networkhosts

import crypto.sha256

const begin_marker = '# BEGIN VINIX MANAGED HOSTS v1'
const end_marker = '# END VINIX MANAGED HOSTS v1'
const file_limit = 128 * 1024
const entry_limit = 64

struct Entry {
	host    string
	address string
}

struct Profile {
	before  string
	after   string
	entries []Entry
}

pub struct Review {
pub:
	host        string
	old_address string
	new_address string
	fingerprint string
mut:
	content string
}

fn hostname(input string) !string {
	if input.len == 0 || input.len > 253 { return error('invalid host name') }
	for label in input.split('.') {
		if label.len == 0 || label.len > 63 || label[0] == `-` || label[label.len - 1] == `-` {
			return error('invalid host name')
		}
		for ch in label {
			if (ch < `0` || ch > `9`) && (ch < `A` || ch > `Z`) && (ch < `a` || ch > `z`) && ch != `-` {
				return error('invalid host name')
			}
		}
	}
	// All-numeric names (including IPv4 presentation) are treated as addresses
	// by resolvers even when present in a hosts file.
	if !input.bytes().any((it >= `A` && it <= `Z`) || (it >= `a` && it <= `z`)) {
		return error('host name must contain a letter')
	}
	return input.to_lower_ascii()
}

fn parse(text string) !Profile {
	if text.len > file_limit || text.contains('\x00') { return error('invalid hosts file') }
	mut entries := []Entry{}
	mut seen := map[string]bool{}
	mut start := -1
	mut finish := -1
	mut offset := 0
	for line in text.split('\n') {
		if line == begin_marker {
			if start >= 0 { return error('duplicate managed hosts section') }
			start = offset
		} else if line == end_marker {
			if start < 0 || finish >= 0 { return error('unmatched managed hosts delimiter') }
			finish = if offset + line.len < text.len { offset + line.len + 1 } else { text.len }
		} else if start >= 0 && finish < 0 {
			parts := line.split('\t')
			if parts.len != 2 || entries.len >= entry_limit {
				return error('invalid managed hosts entry')
			}
			host := hostname(parts[1])!
			address := canonical_address(parts[0])!
			if host != parts[1] || address != parts[0] || host in seen {
				return error('noncanonical or repeated managed hosts entry')
			}
			seen[host] = true
			entries << Entry{host, address}
		}
		offset += line.len + 1
	}
	if start < 0 { return Profile{ before: text } }
	if finish < 0 { return error('unclosed managed hosts section') }
	return Profile{ before: text[..start], after: text[finish..], entries: entries }
}

fn (profile Profile) unmanaged_host(host string) bool {
	for part in [profile.before, profile.after] {
		for line in part.split('\n') {
			fields := line.all_before('#').fields()
			for field in fields[if fields.len > 0 { 1 } else { 0 }..] {
				if field.trim_right('.').to_lower_ascii() == host { return true }
			}
		}
	}
	return false
}

fn (profile Profile) render(entries []Entry) string {
	if entries.len == 0 { return profile.before + profile.after }
	mut lines := [begin_marker]
	for entry in entries { lines << '${entry.address}\t${entry.host}' }
	lines << end_marker
	separator := if profile.before != '' && !profile.before.ends_with('\n') { '\n' } else { '' }
	return profile.before + separator + lines.join('\n') + '\n' + profile.after
}

// An empty new address means removal. The fingerprint binds the request to
// the complete old and resulting files, including unmanaged lines.
fn plan(current string, input_host string, input_address string) !Review {
	host := hostname(input_host)!
	address := if input_address == '' { '' } else { canonical_address(input_address)! }
	profile := parse(current)!
	if address != '' && (profile.unmanaged_host(host) || host == 'localhost' || host.ends_with('.localhost')) {
		return error('host name is reserved or already present outside the managed section')
	}
	mut entries := profile.entries.clone()
	mut old := ''
	for i, entry in entries {
		if entry.host == host {
			old = entry.address
			entries.delete(i)
			break
		}
	}
	if address == '' && old == '' { return error('host name is not managed') }
	if address != '' {
		if entries.len >= entry_limit { return error('managed hosts limit reached') }
		entries << Entry{host, address}
		entries.sort(a.host < b.host)
	}
	content := if address == old { current } else { profile.render(entries) }
	if content.len > file_limit { return error('resulting hosts file is too large') }
	fingerprint := sha256.hexhash('vinix-managed-hosts-v1\x00' + current + '\x00' + content +
		'\x00' + host + '\x00' + address)
	return Review{ host: host, old_address: old, new_address: address, fingerprint: fingerprint, content: content }
}

pub fn (review Review) text() string {
	return 'vinix-hosts-review\t1\nhost\t${review.host}\nold\t${review.old_address}\nnew\t${review.new_address}\nfingerprint\t${review.fingerprint}\n'
}
