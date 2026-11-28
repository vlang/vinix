// SPDX-License-Identifier: GPL-2.0-or-later
// Quick Look's formats: every fixture is made here, so none is kept in Git.
module main

import encoding.base64
import ui2
import os
import desktop.workflowcore

// Two RGBA pixels: opaque red and half-transparent green.
const formats_png = 'iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAD0lEQVR4nGP4z8DwHwgbABB5A359Y87XAAAAAElFTkSuQmCC'

fn formats_root(name string) string {
	root := os.real_path(os.temp_dir()) + '/vinix-quicklook-formats-' + name
	os.rmdir_all(root) or {}
	os.mkdir_all(root) or { panic(err) }
	return root
}

fn formats_u16(mut bytes []u8, value int) {
	bytes << u8(value)
	bytes << u8(value >> 8)
}

fn formats_u32(mut bytes []u8, value u32) {
	for shift in 0 .. 4 {
		bytes << u8(value >> (shift * 8))
	}
}

fn formats_pixel(preview &FilesQuickLook, x int, y int) u32 {
	surface := open_vinix_surface(preview.surface_path) or { panic('no surface') }
	defer { surface.close() }
	return surface.pixel(x, y)
}

fn test_kinds_cover_what_finder_previews() {
	for name in ['a.png', 'b.JPG', 'c.tga', 'd.psd', 'e.hdr', 'f.ppm', 'g.pgm', 'h.ico', 'i.cur', 'j.gif', 'k.bmp'] {
		assert files_quicklook_kind(name) == .image, name
	}
	assert files_quicklook_kind('/x/data.csv') == .table
	assert files_quicklook_kind('/x/data.tsv') == .table
	assert files_quicklook_kind('/x/Font.TTF') == .font
	assert files_quicklook_kind('/x/font.otf') == .font
	assert files_quicklook_kind('/x/song.wav') == .audio
	assert files_quicklook_kind('/x/song.mp3') == .document
	for name in ['page.html', 'letter.rtf', 'main.rs', 'app.tsx', 'notes.markdown', '/x/Makefile',
		'/x/README', '/x/LICENSE', '/x/.gitignore', '/x/Dockerfile', '/x/drawing.svg'] {
		assert files_quicklook_kind(name) == .text, name
	}
	assert files_quicklook_kind('/x/archive.zip') == .document
	assert files_quicklook_kind('/x/program') == .none_
	assert files_quicklook_kind('/x.dir/program') == .none_
	assert files_quicklook_opens_in_preview('/x/a.png')
	assert !files_quicklook_opens_in_preview('/x/a.tga')
}

fn test_text_is_recognised_by_its_content() {
	assert files_quicklook_looks_like_text('plain words\n\tand a tab'.bytes())
	assert files_quicklook_looks_like_text('Привет, 世界'.bytes())
	// A multi-byte character cut by the end of the sample.
	cut := 'abc世'.bytes()
	assert files_quicklook_looks_like_text(cut[..cut.len - 1])
	assert !files_quicklook_looks_like_text([u8(0x7f), `E`, `L`, `F`, 0, 1])
	assert !files_quicklook_looks_like_text([u8(`a`), 0xff, `b`])
	assert !files_quicklook_looks_like_text([]u8{len: 100, init: 1})
	root := formats_root('sniff')
	defer { os.rmdir_all(root) or {} }
	os.write_file(root + '/CHANGES-notes', 'first line\nsecond line\n') or { panic(err) }
	os.write_file_array(root + '/blob', [u8(0), 1, 2, 3]) or { panic(err) }
	mut preview := FilesQuickLook{}
	preview.show(root + '/CHANGES-notes')
	assert preview.open && preview.kind == .text && preview.lines == ['first line', 'second line']
	preview.close()
	preview.show(root + '/blob')
	assert !preview.open
	// Anything else still gets the panel, with its kind, size and date.
	preview.show_any(root + '/blob')
	assert preview.open && preview.kind == .generic && !preview.is_directory
	assert preview.detail.ends_with('4 B') && preview.caption.len > 0
	preview.close()
}

fn test_long_lines_are_cut_between_characters() {
	mut preview := FilesQuickLook{}
	mut line := []u8{}
	for _ in 0 .. 150 {
		line << 'ж'.bytes()
	}
	preview.add_text(line)
	assert preview.lines.len == 1
	assert preview.lines[0].len == files_quicklook_max_line_bytes
	assert preview.lines[0].runes().len == files_quicklook_max_line_bytes / 2
}

fn test_more_image_formats_decode() {
	root := formats_root('images')
	defer { os.rmdir_all(root) or {} }
	// An uncompressed 2x1 TGA, stored bottom-up in BGR order.
	mut tga := []u8{len: 18}
	tga[2] = 2
	tga[12] = 2
	tga[14] = 1
	tga[16] = 24
	tga << [u8(0), 0, 255, 255, 0, 0]
	os.write_file_array(root + '/pixels.tga', tga) or { panic(err) }
	// A binary PPM with a green and a white pixel.
	mut ppm := 'P6\n2 1\n255\n'.bytes()
	ppm << [u8(0), 255, 0, 255, 255, 255]
	os.write_file_array(root + '/pixels.ppm', ppm) or { panic(err) }
	mut preview := FilesQuickLook{}
	preview.show(root + '/pixels.tga')
	assert preview.open && preview.message == '' && preview.image_width == 2
	assert formats_pixel(preview, 0, 0) == 0xff0000
	assert formats_pixel(preview, 1, 0) == 0x0000ff
	assert preview.caption.ends_with('2 × 1')
	preview.close()
	preview.show(root + '/pixels.ppm')
	assert preview.message == ''
	assert formats_pixel(preview, 0, 0) == 0x00ff00
	assert formats_pixel(preview, 1, 0) == 0xffffff
	preview.close()
}

fn test_icon_files_show_their_largest_picture() {
	root := formats_root('icons')
	defer { os.rmdir_all(root) or {} }
	png := base64.decode(formats_png)
	// A 32-bit 1x1 bitmap entry (blue), then a 2x1 PNG entry: the PNG is larger.
	mut dib := []u8{}
	formats_u32(mut dib, 40)
	formats_u32(mut dib, 1)
	formats_u32(mut dib, 2) // height counts the mask too
	formats_u16(mut dib, 1)
	formats_u16(mut dib, 32)
	for _ in 0 .. 6 {
		formats_u32(mut dib, 0)
	}
	dib << [u8(255), 0, 0, 255] // B, G, R, A
	formats_u32(mut dib, 0) // the mask row
	mut ico := []u8{}
	formats_u16(mut ico, 0)
	formats_u16(mut ico, 1)
	formats_u16(mut ico, 2)
	first := 6 + 2 * 16
	ico << [u8(1), 1, 0, 0]
	formats_u16(mut ico, 1)
	formats_u16(mut ico, 32)
	formats_u32(mut ico, u32(dib.len))
	formats_u32(mut ico, u32(first))
	ico << [u8(2), 1, 0, 0]
	formats_u16(mut ico, 1)
	formats_u16(mut ico, 32)
	formats_u32(mut ico, u32(png.len))
	formats_u32(mut ico, u32(first + dib.len))
	ico << dib
	ico << png
	os.write_file_array(root + '/app.ico', ico) or { panic(err) }
	mut preview := FilesQuickLook{}
	preview.show(root + '/app.ico')
	assert preview.open && preview.message == ''
	assert preview.image_width == 2 && preview.image_height == 1
	assert formats_pixel(preview, 0, 0) == 0xff0000
	preview.close()
	// Only the bitmap entry: its height is halved past the mask.
	mut single := []u8{}
	formats_u16(mut single, 0)
	formats_u16(mut single, 1)
	formats_u16(mut single, 1)
	single << [u8(1), 1, 0, 0]
	formats_u16(mut single, 1)
	formats_u16(mut single, 32)
	formats_u32(mut single, u32(dib.len))
	formats_u32(mut single, 22)
	single << dib
	os.write_file_array(root + '/one.ico', single) or { panic(err) }
	preview.show(root + '/one.ico')
	assert preview.message == '' && preview.image_width == 1 && preview.image_height == 1
	assert formats_pixel(preview, 0, 0) == 0x0000ff
	preview.close()
}

fn test_exif_orientation_maps_to_the_stored_pixel() {
	// A 3x2 picture: orientation 6 is turned a quarter clockwise, so the
	// upright top-left pixel is the stored bottom-left one.
	x6, y6 := files_quicklook_oriented(0, 0, 3, 2, 6)
	assert x6 == 0 && y6 == 1
	x8, y8 := files_quicklook_oriented(0, 0, 3, 2, 8)
	assert x8 == 2 && y8 == 0
	x3, y3 := files_quicklook_oriented(0, 0, 3, 2, 3)
	assert x3 == 2 && y3 == 1
	x1, y1 := files_quicklook_oriented(1, 1, 3, 2, 1)
	assert x1 == 1 && y1 == 1
	// Publishing a rotated picture swaps its sides.
	pixels := [u8(255), 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255]
	mut preview := FilesQuickLook{}
	assert preview.publish_rgba(pixels.data, 3, 1, 6)
	assert preview.image_width == 1 && preview.image_height == 3
	assert formats_pixel(preview, 0, 0) == 0xff0000
	assert formats_pixel(preview, 0, 2) == 0x0000ff
	preview.close()
}

fn test_wav_files_show_a_waveform_and_their_format() {
	root := formats_root('wave')
	defer { os.rmdir_all(root) or {} }
	rate := 8000
	frames := rate * 2
	mut wav := 'RIFF'.bytes()
	formats_u32(mut wav, u32(36 + frames * 4))
	wav << 'WAVEfmt '.bytes()
	formats_u32(mut wav, 16)
	formats_u16(mut wav, 1)
	formats_u16(mut wav, 2)
	formats_u32(mut wav, u32(rate))
	formats_u32(mut wav, u32(rate * 4))
	formats_u16(mut wav, 4)
	formats_u16(mut wav, 16)
	wav << 'data'.bytes()
	formats_u32(mut wav, u32(frames * 4))
	for index in 0 .. frames {
		// Loud in the first second, silent in the second.
		value := if index < rate { if index % 2 == 0 { 30000 } else { -30000 } } else { 0 }
		formats_u16(mut wav, value & 0xffff)
		formats_u16(mut wav, value & 0xffff)
	}
	os.write_file_array(root + '/tone.wav', wav) or { panic(err) }
	mut preview := FilesQuickLook{}
	preview.show(root + '/tone.wav')
	assert preview.open && preview.kind == .audio && preview.message == ''
	assert preview.image_width == files_quicklook_wave_width
	assert preview.caption == '0:02 · 8 kHz · ${tr('files.quicklook.stereo')} · 16-bit'
	// A loud column reaches near the top; a silent one stays on the line.
	assert formats_pixel(preview, 10, 20) == 0x2f7cf6
	assert formats_pixel(preview, files_quicklook_wave_width - 10, 20) == 0xffffff
	preview.close()
	os.write_file(root + '/broken.wav', 'RIFFxxxxWAVE') or { panic(err) }
	preview.show(root + '/broken.wav')
	assert preview.open && preview.cannot_preview
	preview.close()
}

fn test_sample_rates_read_like_finder() {
	assert files_quicklook_rate(44100) == '44.1 kHz'
	assert files_quicklook_rate(22050) == '22.05 kHz'
	assert files_quicklook_rate(48000) == '48 kHz'
	assert files_quicklook_rate(11025) == '11.025 kHz'
}

fn test_top_down_bitmaps_decode() {
	// A 1x2 top-down 24-bit BMP: red above blue.
	mut bmp := 'BM'.bytes()
	formats_u32(mut bmp, 62)
	formats_u32(mut bmp, 0)
	formats_u32(mut bmp, 54)
	formats_u32(mut bmp, 40)
	formats_u32(mut bmp, 1)
	formats_u32(mut bmp, u32(-2))
	formats_u16(mut bmp, 1)
	formats_u16(mut bmp, 24)
	for _ in 0 .. 6 {
		formats_u32(mut bmp, 0)
	}
	bmp << [u8(0), 0, 255, 0, 255, 0, 0, 0]
	mut preview := FilesQuickLook{ kind: .image }
	assert preview.decode_image(bmp, 1)
	assert preview.image_width == 1 && preview.image_height == 2
	assert formats_pixel(preview, 0, 0) == 0xff0000
	assert formats_pixel(preview, 0, 1) == 0x0000ff
	preview.close()
}

fn test_tables_parse_quotes_and_separators() {
	rows, truncated := files_quicklook_parse_table('Name,Note,Count\r\n"Smith, J","said ""hi""",3\nLee,,4'.bytes(), false)
	assert !truncated
	assert rows.len == 3
	assert rows[0] == ['Name', 'Note', 'Count']
	assert rows[1] == ['Smith, J', 'said "hi"', '3']
	assert rows[2] == ['Lee', '', '4']
	semi, _ := files_quicklook_parse_table('a;b;c\n1;2;3\n'.bytes(), false)
	assert semi[1] == ['1', '2', '3']
	tabs, _ := files_quicklook_parse_table('a\tb\n1\t2'.bytes(), true)
	assert tabs[1] == ['1', '2']
	widths := files_quicklook_columns(rows)
	assert widths.len == 3 && widths[1] > widths[2]
	root := formats_root('table')
	defer { os.rmdir_all(root) or {} }
	mut csv := 'City,Population\n'
	for index in 0 .. 60 {
		csv += 'Town ${index},${index * 1000}\n'
	}
	os.write_file(root + '/towns.csv', csv) or { panic(err) }
	mut preview := FilesQuickLook{}
	preview.show(root + '/towns.csv')
	assert preview.open && preview.kind == .table && preview.rows.len == 61
	view := preview.build(ui2_rect(700, 400))
	free_tree(view)
	preview.scroll_by(1000, 400)
	assert preview.scroll == 60 - preview.visible_rows(400)
	preview.close()
}

fn ui2_rect(width int, height int) ui2.Rect {
	return ui2.rect(0, 0, f64(width), f64(height))
}

fn test_html_reads_as_text() {
	html := '<html><head><title>T</title><style>p{color:red}</style></head><body>
<h1>Hello &amp; welcome</h1><p>First   paragraph<br>next line</p>
<script>alert("x")</script><!-- note --><ul><li>One</li><li>Two &#x263A;</li></ul>
<table><tr><td>a</td><td>b</td></tr></table><pre>  keep   spaces</pre></body></html>'
	text := files_quicklook_html_text(html.bytes()).bytestr()
	assert !text.contains('alert') && !text.contains('color:red') && !text.contains('note')
	assert text.contains('Hello & welcome\n')
	assert text.contains('First paragraph\nnext line')
	assert text.contains('• One\n• Two ☺')
	assert text.contains('a   b')
	assert text.contains('  keep   spaces')
}

fn test_rtf_reads_as_text() {
	rtf := '{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Times;}}{\\colortbl;\\red0\\green0\\blue0;}
{\\*\\generator Writer;}\\f0\\fs24 Hello \\b bold\\b0  world.\\par
Caf\\\'e9 \\u8364? costs \\\'80 5\\tab done\\par
{\\field{\\*\\fldinst HYPERLINK "x"}{\\fldrslt link}}\\line end \\{braces\\}}'
	text := files_quicklook_rtf_text(rtf.bytes()).bytestr()
	assert !text.contains('Times') && !text.contains('Writer') && !text.contains('HYPERLINK')
	assert text.contains('Hello bold world.\n')
	assert text.contains('Café € costs € 5\tdone\n')
	assert text.contains('link\nend {braces}')
}

fn test_fonts_draw_a_sample_in_the_worker() {
	mut font := os.getenv('VINIX_TEST_FONT')
	if font == '' {
		for candidate in ['/System/Library/Fonts/Supplemental/Arial.ttf',
			'/usr/share/fonts/TTF/DejaVuSans.ttf', '/usr/share/fonts/dejavu/DejaVuSans.ttf',
			'/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'] {
			if os.is_file(candidate) {
				font = candidate
				break
			}
		}
	}
	if font == '' {
		eprintln('skipping the font sample: no TrueType font on this host')
		return
	}
	root := formats_root('font')
	defer { os.rmdir_all(root) or {} }
	work := files_quicklook_font_work(font, root)
	assert work.error == ''
	assert work.caption.len > 0
	assert os.is_file(work.result.image)
	mut preview := FilesQuickLook{
		kind: .font
		path: work.result.image.clone()
	}
	assert preview.load_image()
	assert preview.image_width == 760
	// Dark letters on white.
	surface := open_vinix_surface(preview.surface_path) or { panic('no surface') }
	mut dark := 0
	for y in 0 .. preview.image_height {
		for x in 0 .. preview.image_width {
			if surface.pixel(x, y) & 0xff < 80 { dark++ }
		}
	}
	surface.close()
	assert dark > 1000
	preview.close()
	bad := root + '/bad.ttf'
	os.write_file(bad, 'not a font at all') or { panic(err) }
	assert files_quicklook_font_work(bad, root).error != ''
}

fn test_media_probes_become_a_caption() {
	probe := '[STREAM]
index=0
codec_name=mjpeg
codec_type=video
width=600
height=600
DISPOSITION:attached_pic=1
[/STREAM]
[STREAM]
index=1
codec_name=mp3
codec_type=audio
sample_rate=44100
channels=2
[/STREAM]
[FORMAT]
duration=225.400000
bit_rate=192000
TAG:title=Blue Hour
TAG:artist=The Quiet
[/FORMAT]'
	info := workflowcore.parse_media(probe)
	assert info.width == 0 && info.codec == 'mp3' && info.sample_rate == 44100
	assert files_quicklook_media_caption(info, false) == 'The Quiet – Blue Hour · 3:45 · MP3 · 44.1 kHz · ${tr('files.quicklook.stereo')} · 192 kbps'
	video := workflowcore.parse_media('[STREAM]\ncodec_type=video\ncodec_name=h264\nwidth=1920\nheight=1080\n[/STREAM]\n[STREAM]\ncodec_type=audio\ncodec_name=aac\nsample_rate=48000\nchannels=2\n[/STREAM]\n[FORMAT]\nduration=62.5\n[/FORMAT]\n')
	assert files_quicklook_media_caption(video, true) == '1:02 · 1920 × 1080 · H264'
	assert files_quicklook_media_caption(workflowcore.MediaInfo{}, false) == ''
}

fn test_office_markup_keeps_paragraphs_and_cells() {
	xml := '<w:document><w:body><w:p><w:r><w:t>Revenue grew </w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t>8.1%</w:t></w:r><w:r><w:t> this quarter.</w:t></w:r></w:p><w:p><w:r><w:t>Tom &amp; Ann</w:t><w:tab/><w:t>next</w:t></w:r></w:p></w:body></w:document>'
	assert workflowcore.readable_markup(xml) == 'Revenue grew 8.1% this quarter.\nTom & Ann\tnext\n'
	sheet := '<sheetData><row><c><v>1</v></c><c><v>2</v></c></row><row><c><v>3</v></c></row></sheetData>'
	assert workflowcore.readable_markup(sheet) == '1\t2\n3\n'
}
