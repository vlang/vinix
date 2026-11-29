// SPDX-License-Identifier: GPL-2.0-or-later
// Write a page that shows two screenshot-gallery runs side by side:
//   gallery_compare.v BEFORE-DIR AFTER-DIR
// The page is AFTER-DIR/../compare.html and links the images where they are.
import os

fn main() {
	if os.args.len != 3 {
		eprintln('Usage: gallery_compare.v BEFORE-DIR AFTER-DIR')
		exit(2)
	}
	before := os.real_path(os.args[1])
	after := os.real_path(os.args[2])
	mut names := os.ls(after) or { panic(err) }
	names = names.filter(it.ends_with('.png'))
	names.sort()
	// The desktop first, then the applications in name order.
	for first in ['start-menu.png', 'desktop.png'] {
		if first in names {
			names = names.filter(it != first)
			names.prepend(first)
		}
	}
	page := os.join_path(os.dir(after), 'compare.html')
	mut html := '<!doctype html>\n<meta charset="utf-8">\n<title>Vinix design: before and after</title>\n'
	html += '<style>body{font:14px system-ui;margin:24px;background:#f4f5f7}h2{margin:32px 0 8px}'
	html += '.pair{display:grid;grid-template-columns:1fr 1fr;gap:16px}figure{margin:0}'
	html += 'img{width:100%;border:1px solid #d6dae1;background:#fff}figcaption{color:#667;margin:4px 0}</style>\n'
	html += '<h1>Vinix design: before and after</h1>\n'
	for name in names {
		title := name.all_before_last('.png')
		before_image := os.join_path(before, name)
		html += '<h2>${title}</h2>\n<div class="pair">\n'
		if os.exists(before_image) {
			html += '<figure><figcaption>Before</figcaption><img src="file://${before_image}"></figure>\n'
		} else {
			html += '<figure><figcaption>Before: not rendered</figcaption></figure>\n'
		}
		html += '<figure><figcaption>After</figcaption><img src="file://${os.join_path(after, name)}"></figure>\n</div>\n'
	}
	os.write_file(page, html) or { panic(err) }
	println(page)
}
