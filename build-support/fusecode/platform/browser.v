// SPDX-License-Identifier: MIT
module main

import os

fn vinix_browser_executable(id string) ?string {
	names := match id {
		'firefox' { ['run-firefox', 'firefox'] }
		'chrome' { ['run-chromium', 'chromium', 'google-chrome'] }
		'brave' { ['brave-browser'] }
		'msedge' { ['microsoft-edge'] }
		'vivaldi' { ['vivaldi'] }
		else { return none }
	}
	for name in names {
		if path := os.find_abs_path_of_executable(name) { return path }
	}
	return none
}

fn installed_web_browsers() []WebReviewBrowser {
	return known_web_browsers().filter(vinix_browser_executable(it.id) != none)
		.map(WebReviewBrowser{id: it.id, name: it.name})
}

fn default_web_browser_id() string { return '' }

fn open_url_in_browser_app(id string, url string) bool {
	executable := vinix_browser_executable(id) or { return false }
	mut process := os.new_process(executable)
	process.set_args([url])
	process.run()
	if process.pid <= 0 {
		process.close()
		return false
	}
	spawn vinix_wait_process(mut process)
	return true
}

fn windows_choose_web_review_browser() {
	browsers := installed_web_browsers()
	idx := windows_choose('Web review browser', web_review_browser_labels(browsers, '')) or {
		return
	}
	id := if idx == 0 { web_review_browser_system_default } else { browsers[idx - 1].id }
	save_setting(web_review_browser_setting, id)
}

fn windows_web_review_browser_label() string {
	id := web_review_browser_id()
	known := known_web_browser(id) or { return 'System default' }
	return known.name
}

fn show_reset_tweet_notification(text string, url string, _ bool) {
	if C.fc_confirm(c'Codex Usage Reset', text.str) != 0 { C.fc_open(url.str) }
}
