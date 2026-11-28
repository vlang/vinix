// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os
import strconv
import tools.packages.pkgadmin
import tools.packages.pkglaunch
import tools.packages.pkgcore
import tools.packages.pkgprotocol
import tools.packages.audiopcm

const usage = 'usage: vinix-package [--root DIR] [--offline] [--json] [--progress] COMMAND [ARGS]\n' +
	'  capabilities (read-only JSON supported interface versions)\n' +
	'  update [REPOSITORY_ID [IDENTITY_SHA256]] | search [QUERY] | info ID | list | status | updates | view\n' +
	'  update-media REPOSITORY_ID RELEASE_DIRECTORY [REPOSITORY_ID RELEASE_DIRECTORY ...]\n' +
	'  update-media MEDIA_DIRECTORY\n' +
	'  update-media MEDIA_DIRECTORY ISO_RECEIPT.json RECEIPT_SHA256\n' +
	'  admin [--progress] [--offline] update|update-media|apply|cleanup-apply|repo-apply|deployment-apply|deployment-add-apply|policy-apply|mirror-apply|mirror-deployment-apply ...\n' +
	'  install ID... | remove ID... | upgrade | repair | rollback | gc | verify | health\n' +
	'  cleanup-review | cleanup-apply REVIEW_FINGERPRINT (obsolete generations only)\n' +
	'  plan install|remove|upgrade|repair|deploy [ID...] | deploy MANIFEST.json\n' +
	'  review install|remove|upgrade|repair|deploy|rollback [ID...]\n' +
	'  repo-list | repo-config | repo-enroll ID URL PUBLIC_KEY_HEX | repo-revoke ID\n' +
	'  repo-review enroll ID URL KEY | repo-review revoke ID\n' +
	'  repo-apply REVIEW_FINGERPRINT enroll ID URL KEY | repo-apply REVIEW_FINGERPRINT revoke ID\n' +
	'  apply REVIEW_FINGERPRINT OPERATION [ID...]\n' +
	'  policy | policy-review POLICY.json | policy-apply REVIEW_FINGERPRINT POLICY.json\n' +
	'  deployment-lock [ID...] | deployment-snapshot [INSTALLED_ID...]\n' +
	'  deployment-snapshot-save NEW_FILE [INSTALLED_ID...]\n' +
	'  deployment-media-save MEDIA_DIRECTORY NEW_FILE [EXPECTED_SHA256]\n' +
	'  deployment-audit FILE (read-only metadata drift; exit 0 match, 3 drift)\n' +
	'  deployment-add-audit FILE [EXPECTED_SHA256] (read-only release coverage; extra installed apps allowed)\n' +
	'  deployment-review FILE | deployment-apply REVIEW_FINGERPRINT FILE\n' +
	'  deployment-add-review LOCK.json [EXPECTED_SHA256]\n' +
	'  deployment-add-apply REVIEW_FINGERPRINT LOCK.json [EXPECTED_SHA256]\n' +
	'  run ID [ABSOLUTE_FILE...] | data-list | purge-data ID | mirror NEW_DIRECTORY ID...\n' +
	'  wine-prefix-review ID PRIVATE_DATA (JSON review; may create coordination files)\n' +
	'  wine-prefix-additions ID PRIVATE_DATA [--generation N] (create missing builtin links; never retarget)\n' +
	'  wine-prefix-migrate ID PRIVATE_DATA [--generation N] (explicit staged builtin retarget and additions)\n' +
	'  mirror-review NEW_DIRECTORY ID... | mirror-apply REVIEW_FINGERPRINT NEW_DIRECTORY ID...\n' +
	'  mirror-deployment-review NEW_DIRECTORY LOCK.json [EXPECTED_SHA256]\n' +
	'  mirror-deployment-apply REVIEW_FINGERPRINT NEW_DIRECTORY LOCK.json [EXPECTED_SHA256]\n' +
	'  run-terminal ID [ABSOLUTE_FILE...] (terminal standard input/output required)\n' +
	'  run-window ID [ABSOLUTE_FILE...] (declared native window broker protocol)\n' +
	'  run-args|run-terminal-args ID [--data-cwd] [--file ABSOLUTE_FILE]... -- [LITERAL_ARGUMENT...]\n' +
	'  keygen NEW_SEED_FILE | key-public SEED_FILE | pack MANIFEST.json SOURCE_DIR REPOSITORY_DIR\n' +
	'  pack-root RECIPE.json PREPARED_GUEST_ROOT REPOSITORY_DIR\n' +
	'  pack-catalog CATALOG.json PREPARED_ROOTS NEW_WORKSPACE\n' +
	'  pack-catalog-profiles CATALOG.json NEW_WORKSPACE PROFILE PREPARED_ROOTS [PROFILE PREPARED_ROOTS...]\n' +
	'  compose-catalog NEW_LOCK_DIRECTORY PROFILE CATALOG.json [PROFILE CATALOG.json...]\n' +
	'  compose-catalog-for ARCH NEW_LOCK_DIRECTORY PROFILE CATALOG.json [PROFILE CATALOG.json...]\n' +
	'  native-catalog VERSION PREPARED_ROOTS NEW_LOCK_DIRECTORY\n' +
	'  sqlite-catalog SQLITE_VERSION RUNTIME_VERSION PREPARED_ROOTS NEW_LOCK_DIRECTORY\n' +
	'  ffmpeg-catalog RUNTIME_VERSION PREPARED_ROOTS NEW_LOCK_DIRECTORY\n' +
	'  neovim-catalog RUNTIME_VERSION PREPARED_ROOTS NEW_LOCK_DIRECTORY\n' +
	'  wine-catalog RECIPE_DIRECTORY PREPARED_ROOTS NEW_LOCK_DIRECTORY\n' +
	'  apple-catalog RECIPE_DIRECTORY PREPARED_ROOTS NEW_LOCK_DIRECTORY\n' +
	'  publish REPOSITORY_DIR REPOSITORY_ID SEED_FILE SEQUENCE EXPIRES_UNIX\n' +
	'  publish-release REPOSITORY_DIR REPOSITORY_ID SEED_FILE SEQUENCE EXPIRES_UNIX NEW_DIRECTORY\n' +
	'  check-release-export RELEASE_DIRECTORY REPOSITORY_ID PUBLIC_KEY_HEX\n' +
	'  write-release-index-pins NEW_FILE RELEASE_DIRECTORY REPOSITORY_ID PUBLIC_KEY_HEX [RELEASE_DIRECTORY REPOSITORY_ID PUBLIC_KEY_HEX...]\n' +
	'  write-hosted-release-index-pins NEW_FILE RELEASE_DIRECTORY REPOSITORY_ID PUBLIC_KEY_HEX HTTPS_URL [RELEASE_DIRECTORY REPOSITORY_ID PUBLIC_KEY_HEX HTTPS_URL...]\n' +
	'  check-release-origin RELEASE_DIRECTORY REPOSITORY_ID PUBLIC_KEY_HEX HTTPS_URL\n'

fn publisher_reply[T](mut info T) {
	defer { info.close() }
	mut bytes := []u8{cap: 2048}
	unsafe { bytes.flags |= .noslices }
	defer { unsafe { bytes.free() } }
	json2.encode_append(info, mut bytes)
	text := bytes.bytestr()
	defer { unsafe { text.free() } }
	println(text)
}

fn checked(arguments []string) !int {
	mut args := arguments.clone()
	mut root := ''
	mut root_option := false
	mut offline := false
	mut as_json := false
	mut progress := false
	for args.len > 0 && args[0].starts_with('--') {
		match args[0] {
			'--root' {
				root_option = true
				if args.len < 2 || !args[1].starts_with('/') || args[1].contains('\x00') {
					return error('--root requires an absolute directory')
				}
				root = args[1].trim_right('/')
				args = args[2..].clone()
			}
			'--offline' {
				offline = true
				args = args[1..].clone()
			}
			'--json' {
				as_json = true
				args = args[1..].clone()
			}
			'--progress' { progress = true; args = args[1..].clone() }
			'--help' {
				print(usage)
				return 0
			}
			else { return error('unknown option: ${args[0]}') }
		}
	}
	if args.len == 0 {
		print(usage)
		return 2
	}
	command := args[0]
	if progress && ((as_json && command != 'health') || command !in ['update', 'update-media', 'install', 'remove', 'upgrade', 'repair', 'apply', 'deploy', 'deployment-apply', 'deployment-add-apply', 'rollback', 'verify', 'health', 'mirror', 'mirror-apply', 'mirror-deployment-apply']) {
		return error('--progress supports update/update-media, install/remove/upgrade/repair, apply, deploy/deployment-apply/deployment-add-apply, rollback, verify, health and mirror/mirror-apply/mirror-deployment-apply; only health also supports --json')
	}
	names := args[1..].clone()
	mut audio_portal := audiopcm.Portal{}
	mut audio_admission := pkgcore.AudioAdmission{}
	defer { audio_portal.close(); audio_admission.close() }
	if command in ['run', 'run-terminal', 'run-window', 'run-args', 'run-terminal-args'] && os.geteuid() != 0 {
		if root != '' { return error('application launch does not support an alternate installation root') }
		if offline || as_json || progress { return error('application launches use the real root without administration/output options') }
		if command in ['run-terminal', 'run-terminal-args'] && (C.isatty(0) != 1 || C.isatty(1) != 1) {
			return error('terminal launch requires terminal standard input and output')
		}
		pkglaunch.validate_arguments(args)!
		isolate := pkglaunch.needs_isolation()!
		// The outer launcher never adopts an ambient audio endpoint. Only the
		// explicit checked account transport passes one to a group-free child.
		if isolate { audiopcm.clear_environment() }
		audio_admission = (pkgcore.Service{}).audio_admission(args[1])!
		if audio_admission.allowed {
			mut incoming := audiopcm.environment()!
			defer { incoming.close() }
			if isolate {
				audio_portal = audiopcm.start(args[1], audio_admission.generation, audio_admission.manifest)!
				audio_portal.capability.export_environment()
			} else {
				if incoming.path == '' || incoming.generation != audio_admission.generation || incoming.manifest != audio_admission.manifest { return error('audio launch requires the exact admitted account-service handoff') }
				audiopcm.consume_bootstrap(incoming, args[1])!
			}
		} else {
			if !isolate { audiopcm.discard_bootstrap() }
			audiopcm.clear_environment()
		}
		if isolate { return pkglaunch.run(args) }
	}
	if command in ['admin', 'admin-authorize'] {
		if root != '' || offline || as_json || progress { return error('administrator transport options follow admin, and cannot select another root') }
		if command == 'admin' { return pkgadmin.run(names) }
		if names.len != 0 { return error('admin-authorize takes no command-line request') }
		return admin_authorize()
	}
	match command {
		'wine-prefix-review', 'wine-prefix-additions', 'wine-prefix-migrate' {
			mut expected_generation := u64(0)
			if names.len == 4 && command != 'wine-prefix-review' && names[2] == '--generation' {
				text := names[3]
				if text == '' || text[0] == `0` || !text.bytes().all(it >= `0` && it <= `9`) {
					return error('--generation requires a canonical positive generation number')
				}
				expected_generation = strconv.parse_uint(text, 10, 64) or { return error('--generation exceeds the generation number range') }
			} else if names.len != 2 {
				return error('${command} requires an installed application ID and absolute private data directory; write commands accept --generation N')
			}
			if root_option || offline { return error('${command} requires the real root without offline options') }
			if !pkgcore.identifier(names[0]) || !os.is_abs_path(names[1]) || names[1].contains('\x00') {
				return error('${command} requires a valid application ID and absolute private data directory')
			}
			mut owner := (pkgcore.Service{}).wine_prefix_review(names[0], names[1])!
			defer { owner.close() }
			// Write methods recheck admission under their retained reader lock.
			// The document refreshes admission again before serialization.
			if command == 'wine-prefix-additions' {
				if expected_generation != 0 { owner.complete_additions_at(expected_generation)! } else { owner.complete_additions()! }
			}
			if command == 'wine-prefix-migrate' {
				if expected_generation != 0 { owner.migrate_bindings_at(expected_generation)! } else { owner.migrate_bindings()! }
			}
			println(json2.encode(owner.document()!))
			return 0
		}
		'capabilities' {
			if names.len != 0 || root_option || offline || progress {
				return error('capabilities takes no arguments or installation/transport options')
			}
			mut supported := pkgcore.capabilities()
			publisher_reply(mut supported)
			return 0
		}
		'keygen' {
			if names.len != 1 { return error('keygen requires a new signing seed filename') }
			println(pkgcore.keygen(names[0])!)
			return 0
		}
		'key-public' {
			if names.len != 1 { return error('key-public requires a private signing seed filename') }
			println(pkgcore.key_public(names[0])!)
			return 0
		}
		'pack' {
			if names.len != 3 {
				return error('pack requires a manifest, payload directory and repository directory')
			}
			mut info := pkgcore.pack(names[0], names[1], names[2])!
			publisher_reply(mut info)
			return 0
		}
		'pack-root' {
			if names.len != 3 { return error('pack-root requires a recipe, prepared guest root and repository directory') }
			mut info := pkgcore.pack_root(names[0], names[1], names[2])!
			publisher_reply(mut info)
			return 0
		}
		'pack-catalog' {
			if names.len != 3 { return error('pack-catalog requires a catalog recipe, prepared roots and a new workspace directory') }
			mut info := pkgcore.pack_catalog(names[0], names[1], names[2])!
			publisher_reply(mut info)
			return 0
		}
		'pack-catalog-profiles' {
			if names.len < 4 || names.len > 130 || names.len % 2 != 0 {
				return error('pack-catalog-profiles requires a catalog recipe, new workspace and 1 to 64 PROFILE PREPARED_ROOTS pairs')
			}
			mut profiles := []pkgcore.CatalogProfileRoot{cap: (names.len - 2) / 2}
			defer { unsafe { (&array(&profiles)).free() } }
			for i := 2; i < names.len; i += 2 {
				profiles << pkgcore.CatalogProfileRoot{ id: names[i], directory: names[i + 1] }
			}
			mut info := pkgcore.pack_catalog_profiles(names[0], profiles, names[1])!
			publisher_reply(mut info)
			return 0
		}
		'compose-catalog' {
			if names.len < 3 || names.len % 2 != 1 || names.len > 129 {
				return error('compose-catalog requires a new lock directory and 1 to 64 PROFILE CATALOG.json pairs')
			}
			mut sources := []pkgcore.CatalogSource{}
			defer { unsafe { (&array(&sources)).free() } }
			for i := 1; i < names.len; i += 2 { sources << pkgcore.CatalogSource{ id: names[i], catalog: names[i + 1] } }
			mut info := pkgcore.compose_catalog(sources, names[0])!
			publisher_reply(mut info)
			return 0
		}
		'compose-catalog-for' {
			if names.len < 4 || names.len % 2 != 0 || names.len > 130 {
				return error('compose-catalog-for requires aarch64 or x86_64, a new lock directory and 1 to 64 PROFILE CATALOG.json pairs')
			}
			mut sources := []pkgcore.CatalogSource{}
			defer { unsafe { (&array(&sources)).free() } }
			for i := 2; i < names.len; i += 2 { sources << pkgcore.CatalogSource{ id: names[i], catalog: names[i + 1] } }
			mut info := pkgcore.compose_catalog_for(names[0], sources, names[1])!
			publisher_reply(mut info)
			return 0
		}
		'native-catalog' {
			if names.len != 3 { return error('native-catalog requires version, prepared roots and a new lock directory') }
			mut info := pkgcore.native_catalog(names[0], names[1], names[2])!
			publisher_reply(mut info)
			return 0
		}
		'sqlite-catalog' {
			if names.len != 4 { return error('sqlite-catalog requires SQLite version, runtime version, prepared roots and a new lock directory') }
			mut info := pkgcore.sqlite_catalog(names[0], names[1], names[2], names[3])!
			publisher_reply(mut info)
			return 0
		}
		'ffmpeg-catalog' {
			if names.len != 3 { return error('ffmpeg-catalog requires runtime version, prepared roots and a new lock directory') }
			mut info := pkgcore.ffmpeg_catalog(names[0], names[1], names[2])!
			publisher_reply(mut info)
			return 0
		}
		'neovim-catalog' {
			if names.len != 3 { return error('neovim-catalog requires runtime version, prepared roots and a new lock directory') }
			mut info := pkgcore.neovim_catalog(names[0], names[1], names[2])!
			publisher_reply(mut info)
			return 0
		}
		'wine-catalog' {
			if names.len != 3 { return error('wine-catalog requires a recipe directory, prepared roots and a new lock directory') }
			mut info := pkgcore.wine_catalog(names[0], names[1], names[2])!
			publisher_reply(mut info)
			return 0
		}
		'apple-catalog' {
			if names.len != 3 { return error('apple-catalog requires a recipe directory, prepared roots and a new lock directory') }
			mut info := pkgcore.apple_catalog(names[0], names[1], names[2])!
			publisher_reply(mut info)
			return 0
		}
		'check-release-export' {
			if names.len != 3 || root_option {
				return error('check-release-export requires a signed release directory, repository ID and public key without an installation root option')
			}
			mut info := pkgcore.check_release_export(names[0], names[1], names[2])!
			publisher_reply(mut info)
			return 0
		}
		'write-release-index-pins', 'write-hosted-release-index-pins' {
			hosted := command == 'write-hosted-release-index-pins'
			width := if hosted { 4 } else { 3 }
			if names.len <= width || (names.len - 1) % width != 0 || root_option || as_json || (hosted && offline) {
				if hosted {
					return error('write-hosted-release-index-pins requires a new file and RELEASE_DIRECTORY REPOSITORY_ID PUBLIC_KEY_HEX HTTPS_URL groups without --root, --json or --offline')
				}
				return error('write-release-index-pins requires a new file and RELEASE_DIRECTORY REPOSITORY_ID PUBLIC_KEY_HEX triples without --root or --json')
			}
			mut sources := []pkgcore.ReleaseIndexSource{cap: (names.len - 1) / width}
			defer { unsafe { sources.free() } }
			for i := 1; i < names.len; i += width {
				origin := if hosted { names[i + 3] } else { '' }
				if hosted && origin == '' { return error('release origin requires a valid HTTPS repository URL') }
				sources << pkgcore.ReleaseIndexSource{
					directory:  names[i]
					id:         names[i + 1]
					public_key: names[i + 2]
					origin:     origin
				}
			}
			pkgcore.write_release_index_pins(names[0], sources)!
			return 0
		}
		'check-release-origin' {
			if names.len != 4 || root_option || offline {
				return error('check-release-origin requires a signed release directory, repository ID, public key and HTTPS URL without installation root or offline options')
			}
			mut info := pkgcore.check_release_origin(names[0], names[1], names[2], names[3])!
			publisher_reply(mut info)
			return 0
		}
		'publish', 'publish-release' {
			count := if command == 'publish' { 5 } else { 6 }
			if names.len != count || names[3] == '' || names[4] == ''
				|| !names[3].bytes().all(it >= `0` && it <= `9`) || !names[4].bytes().all(it >= `0` && it <= `9`) {
				return error('${command} requires repository directory, ID, signing seed, sequence and expiry' + if count == 6 { ' and a new output directory' } else { '' })
			}
			sequence := strconv.parse_uint(names[3], 10, 64)!
			expires := strconv.parse_int(names[4], 10, 64)!
			if command == 'publish' {
				pkgcore.publish(names[0], names[1], names[2], sequence, expires)!
			} else {
				mut info := pkgcore.publish_release(names[0], names[1], names[2], sequence, expires, names[5])!
				publisher_reply(mut info)
			}
			return 0
		}
		else {}
	}
	service := pkgcore.Service{ root: root, offline: offline,
		progress: if progress && command == 'health' { print_health_progress } else if progress { print_progress } else { ignore_progress } }
	match command {
		'deployment-media-save' {
			if names.len !in [2, 3]! || (names.len == 3 && !pkgcore.digest_valid(names[2])) {
				return error('deployment-media-save requires an absolute media directory, new file and optional SHA-256 digest')
			}
			mut saved := service.save_media_deployment(names[0], names[1], if names.len == 3 { names[2] } else { '' })!
			defer { saved.close() }
			if as_json { println(json2.encode(saved)) }
			else { println('Media deployment saved: ${saved.destination}\nApplication roots: ${saved.roots}; packages: ${saved.packages}\nSHA-256: ${saved.sha256}') }
		}
		'deployment-snapshot-save' {
			if names.len == 0 { return error('deployment-snapshot-save requires a new destination file and optional installed IDs') }
			mut saved := service.save_deployment_snapshot(names[0], names[1..])!
			defer { saved.close() }
			if as_json { println(json2.encode(saved)) }
			else { println('Installed deployment snapshot saved: ${saved.destination}\nGeneration: ${saved.generation}; application roots: ${saved.roots}; packages: ${saved.packages}\nSHA-256: ${saved.sha256}') }
		}
		'deployment-audit', 'deployment-add-audit' {
			additions := command == 'deployment-add-audit'
			if names.len != 1 && !(additions && names.len == 2) {
				return error('${command} requires one exact deployment lock')
			}
			mut report := if names.len == 2 { service.audit_deployment_additions_with_digest(names[0], names[1])! }
				else if additions { service.audit_deployment_additions(names[0])! }
				else { service.audit_deployment(names[0])! }
			defer { report.close() }
			if as_json { println(json2.encode(report)) }
			else {
				scope := if additions { 'Deployment coverage' } else { 'Deployment metadata audit' }
				println('${scope} for generation ${report.generation}: ${if report.matches { 'match' } else { 'drift' }}')
				println('Captured lock SHA-256: ${report.deployment_sha256}')
				for row in report.rows {
					println('${row.id}: ${row.status}; expected ${if row.expected_version == '' { '(absent)' } else { row.expected_version }}, installed ${if row.installed_version == '' { '(absent)' } else { row.installed_version }}${if row.differences.len == 0 { '' } else { '; differences: ' + row.differences.join(', ') }}')
				}
				println('Metadata comparison only; use health for payload integrity and reviewed deployment for authorized changes.')
			}
			return if report.matches { 0 } else { 3 }
		}
		'deployment-lock', 'deployment-snapshot', 'deployment-review', 'deployment-add-review' {
			if (command == 'deployment-review' && names.len != 1)
				|| (command == 'deployment-add-review' && names.len !in [1, 2]!) {
				return error('${command} requires a deployment document')
			}
			text := if command == 'deployment-lock' {
				json2.encode(service.lock_deployment(names)!)
			} else if command == 'deployment-snapshot' {
				mut document := service.snapshot_deployment(names)!
				encoded := json2.encode(document)
				document.close()
				encoded
			} else {
				mut review := if names.len == 2 {
					service.review_deployment_additions_with_digest(names[0], names[1])!
				} else if command == 'deployment-add-review' {
					service.review_deployment_additions(names[0])!
				} else {
					service.review_deployment(names[0])!
				}
				encoded := json2.encode(review)
				review.close()
				encoded
			}
			defer { unsafe { text.free() } }
			if text.len > pkgcore.max_metadata { return error('deployment document/review exceeds metadata limit') }
			println(text)
		}
		'deployment-apply', 'deployment-add-apply' {
			additions := command == 'deployment-add-apply'
			if names.len != 2 && !(additions && names.len == 3) {
				return error('${command} requires a review fingerprint and deployment document')
			}
			mut state := if names.len == 3 {
				service.apply_deployment_additions_with_digest(names[1], names[0], names[2])!
			} else if additions {
				service.apply_deployment_additions(names[1], names[0])!
			} else {
				service.apply_deployment(names[1], names[0])!
			}
			state.close()
		}
		'policy' {
			if names.len != 0 { return error('policy takes no arguments') }
			mut document := service.policy()!
			defer { document.close() }
			println(json2.encode(document))
		}
		'policy-review' {
			if names.len != 1 { return error('policy-review requires an organization policy document') }
			mut review := service.review_policy(names[0])!
			defer { review.close() }
			println(json2.encode(review))
		}
		'policy-apply' {
			if names.len != 2 { return error('policy-apply requires a review fingerprint and organization policy document') }
			mut document := service.apply_policy(names[1], names[0])!
			defer { document.close() }
			println(json2.encode(document))
		}
		'repo-review', 'repo-apply' {
			applying := command == 'repo-apply'
			offset := if applying { 1 } else { 0 }
			if names.len <= offset { return error('repository review/apply requires enroll or revoke') }
			if applying && !pkgcore.digest_valid(names[0]) { return error('repository apply requires a review fingerprint') }
			operation := names[offset]
			if (operation == 'enroll' && names.len != offset + 4) || (operation == 'revoke' && names.len != offset + 2)
				|| operation !in ['enroll', 'revoke'] { return error('use repo-review/apply enroll ID URL KEY or revoke ID') }
			repository := pkgcore.Repository{ id: names[offset + 1],
				url: if operation == 'enroll' { names[offset + 2] } else { '' },
				public_key: if operation == 'enroll' { names[offset + 3] } else { '' } }
			if !applying {
				mut review := pkgcore.review_repository(root, operation, repository, offline)!
				defer { review.close() }
				text := json2.encode(review)
				defer { unsafe { text.free() } }
				println(text)
			} else if operation == 'enroll' {
				mut configuration := pkgcore.enroll_repository_reviewed(root, repository, offline, names[0])!
				configuration.close()
				println('Repository enrolled. Refresh repositories to load its authenticated catalog.')
			} else {
				mut configuration := pkgcore.revoke_repository_reviewed(root, repository.id, names[0])!
				configuration.close()
				println('Repository revoked; installed payloads, personal data and trust history were retained.')
			}
		}
		'repo-config' {
			if names.len != 0 { return error('repo-config takes no arguments') }
			mut configuration := pkgcore.repository_configuration(root)!
			defer { configuration.close() }
			if as_json {
				println(json2.encode(configuration))
			} else {
				println('Configured repositories; catalog and replay history have not been checked.')
				for repository in configuration.repositories {
					println('${repository.id} ${repository.url}\n  Publisher key: ${repository.public_key}')
				}
				if configuration.repositories.len == 0 { println('No repositories are configured.') }
			}
		}
		'repo-list' {
			if names.len != 0 { return error('repo-list takes no arguments') }
			mut status := pkgcore.repository_status(root)!
			defer { status.close() }
			if as_json {
				println(json2.encode(status))
			} else {
				for repository in status.repositories {
					println('${repository.id} ${repository.url}\n  Publisher key: ${repository.public_key}')
					for floor in status.history {
						if floor.id == repository.id && floor.public_key == repository.public_key {
							println('  Remembered sequence: ${floor.sequence}')
						}
					}
				}
				if status.repositories.len == 0 { println('No trusted repositories are enrolled.') }
			}
		}
		'repo-enroll' {
			if names.len != 3 { return error('repo-enroll requires ID, URL and an independently authenticated publisher key') }
			mut configuration := pkgcore.enroll_repository(root, pkgcore.Repository{ id: names[0], url: names[1], public_key: names[2] }, offline)!
			configuration.close()
			println('Enrolled repository ${names[0]}. Run update to load its verified catalog. A replaced key revokes launches and rollback of payloads signed with the old key.')
		}
		'repo-revoke' {
			if names.len != 1 { return error('repo-revoke requires one repository ID') }
			mut configuration := pkgcore.revoke_repository(root, names[0])!
			configuration.close()
			println('Revoked repository ${names[0]}; installed payloads and personal data were retained for inspection/removal. Trust history was retained.')
		}
		'update' {
			mut catalog := match names.len {
				0 { service.refresh()! }
				1 { service.refresh_repository(names[0])! }
				2 { service.refresh_repository_with_identity(names[0], names[1])! }
				else { return error('update takes a repository ID and optional identity fingerprint') }
			}
			catalog.close()
		}
		'update-media' {
			if names.len == 1 {
				mut catalog := service.import_repository_media_bundle(names[0])!
				catalog.close()
				return 0
			}
			if names.len == 3 {
				mut catalog, mut result := service.import_repository_media_bundle_result(names[0], names[1], names[2])!
				catalog.close()
				if progress {
					text := json2.encode(result)
					print(pkgprotocol.media_import_result_prefix)
					println(text)
					unsafe { text.free() }
				}
				result.close()
				return 0
			}
			if names.len == 0 || names.len % 2 != 0 {
				return error('update-media requires an absolute media directory with optional receipt and digest, or repository ID and release directory pairs')
			}
			mut sources := []pkgcore.RepositoryMediaSource{cap: names.len / 2}
			defer { unsafe { sources.free() } }
			for at := 0; at < names.len; at += 2 {
				sources << pkgcore.RepositoryMediaSource{ id: names[at], directory: names[at + 1] }
			}
			mut catalog := service.import_repository_media_batch(sources)!
			catalog.close()
		}
		'view', 'search', 'info', 'updates' {
			if command in ['view', 'updates'] && names.len != 0 { return error('${command} takes no arguments') }
			if command == 'info' && names.len != 1 { return error('info requires one package ID') }
			mut view := pkgcore.software_view(root, offline)!
			defer { view.close() }
			if command == 'view' {
				text := json2.encode(view)
				defer { unsafe { text.free() } }
				if text.len > pkgcore.max_metadata { return error('software catalog exceeds metadata limit') }
				println(text)
				return 0
			}
			query := names.join(' ').to_lower()
			mut found := false
			for row in view.rows {
				if command == 'updates' && !row.updatable { continue }
				if command == 'info' && row.id != query { continue }
				if command == 'search' && query != '' && !('${row.id} ${row.name} ${row.description}'.to_lower().contains(query)) {
					continue
				}
				found = true
				if as_json {
					println(json2.encode(row))
				} else {
					println('${row.id} ${row.version} (${row.architecture}) — ${row.description}')
					if command == 'info' {
						println('Repository: ${row.repository}\nPublisher key: ${row.public_key}\nLicense: ${row.license}\nPermissions: ${row.permissions.join(', ')}\nInstalled: ${row.installed_version}\n${row.diagnostic}')
					}
				}
			}
			if command == 'info' && !found { return error('package not found: ${query}') }
			if view.catalog_error != '' { return error(view.catalog_error.clone()) }
			if command == 'updates' && view.update_error != '' { return error(view.update_error.clone()) }
		}
		'status', 'list', 'verify' {
			if names.len != 0 { return error('${command} takes no arguments') }
			mut state := if command == 'verify' { service.verify()! } else { service.state()! }
			defer { state.close() }
			if as_json || command == 'status' {
				println(json2.encode(state))
				return 0
			}
			for installed in state.packages {
				p := installed.package
				println('${p.id} ${p.version} ${p.architecture} ${installed.repository}')
			}
			if command == 'verify' && progress { println('Installed package files and launchers verified.') }
		}
		'health' {
			if names.len != 0 { return error('health takes no package IDs') }
			mut report := service.health()!
			defer { report.close() }
			if as_json { println(json2.encode(report)) }
			else {
				println('Installed integrity report for generation ${report.generation}; trust and policy still apply at launch.')
				for row in report.rows {
					println('${row.id} ${row.version}: ${if row.issue == '' { 'verified' } else { row.issue }}${if row.diagnostic == '' { '' } else { ': ' + row.diagnostic }}')
				}
				println('Packages inspected: ${report.rows.len}; with issues: ${report.rows.filter(it.issue != '').len}. Use review repair to inspect recovery options.')
			}
		}
		'install', 'remove', 'upgrade', 'repair' {
			mut state := service.transact(command, names, pkgcore.TransactionOptions{})!
			state.close()
		}
		'plan' {
			if names.len < 1 { return error('plan requires an operation') }
			mut plan := service.plan(names[0], names[1..])!
			defer { plan.close() }
			text := json2.encode(plan)
			defer { unsafe { text.free() } }
			println(text)
		}
		'review' {
			if names.len < 1 { return error('review requires an operation') }
			mut review := service.review(names[0], names[1..])!
			defer { review.close() }
			text := json2.encode(review)
			defer { unsafe { text.free() } }
			if text.len > pkgcore.max_metadata { return error('package review exceeds metadata limit') }
			println(text)
		}
		'apply' {
			if names.len < 2 || !pkgcore.digest_valid(names[0]) || names[1] !in ['install', 'remove', 'upgrade', 'repair', 'deploy', 'rollback'] {
				return error('apply requires a review fingerprint and operation')
			}
			if names[1] == 'rollback' {
				if names.len != 2 { return error('rollback takes no package IDs') }
				mut state := service.rollback(names[0])!
				state.close()
			} else {
				mut state := service.transact(names[1], names[2..], pkgcore.TransactionOptions{ expected_review: names[0] })!
				state.close()
			}
		}
		'deploy' {
			if names.len != 1 { return error('deploy requires a deployment manifest') }
			mut state := service.deploy(names[0])!
			state.close()
		}
		'rollback' {
			if names.len != 0 { return error('rollback takes no arguments') }
			mut state := service.rollback('')!
			state.close()
		}
		'gc' {
			if names.len != 0 { return error('gc takes no arguments') }
			service.collect()!
		}
		'cleanup-review' {
			if names.len != 0 { return error('cleanup-review takes no arguments') }
			mut review := service.review_cleanup()!
			defer { review.close() }
			println(json2.encode(review))
		}
		'cleanup-apply' {
			if names.len != 1 { return error('cleanup-apply requires a review fingerprint') }
			service.apply_cleanup(names[0])!
			println('Obsolete generation cleanup completed; active, rollback and leased generations, cached downloads and personal data were retained.')
		}
		'mirror' {
			if names.len < 2 {
				return error('mirror requires a new destination directory and package IDs')
			}
			service.mirror(names[0], names[1..])!
		}
		'mirror-review' {
			if names.len < 2 { return error('mirror-review requires a new destination directory and package IDs') }
			mut review := service.review_mirror(names[0], names[1..])!
			defer { review.close() }
			text := json2.encode(review)
			if text.len > pkgcore.max_metadata { return error('offline mirror review exceeds metadata limit') }
			println(text)
		}
		'mirror-apply' {
			if names.len < 3 { return error('mirror-apply requires a review fingerprint, new destination directory and package IDs') }
			service.apply_mirror(names[1], names[2..], names[0])!
		}
		'mirror-deployment-review' {
			if names.len !in [2, 3]! { return error('mirror-deployment-review requires a new destination, format-2 deployment lock and optional SHA-256') }
			mut review := if names.len == 3 { service.review_deployment_mirror_with_digest(names[0], names[1], names[2])! }
				else { service.review_deployment_mirror(names[0], names[1])! }
			defer { review.close() }
			text := json2.encode(review)
			if text.len > pkgcore.max_metadata { return error('deployment mirror review exceeds metadata limit') }
			println(text)
		}
		'mirror-deployment-apply' {
			if names.len !in [3, 4]! { return error('mirror-deployment-apply requires a fingerprint, new destination, format-2 deployment lock and optional SHA-256') }
			if names.len == 4 { service.apply_deployment_mirror_with_digest(names[1], names[2], names[0], names[3])! }
			else { service.apply_deployment_mirror(names[1], names[2], names[0])! }
		}
		'run', 'run-terminal', 'run-window', 'run-args', 'run-terminal-args' {
			if root != '' {
				return error('application launch cannot use an alternate installation root')
			}
			if names.len < 1 { return error('run requires an application ID') }
			if command in ['run-args', 'run-terminal-args'] {
				mut input := pkgcore.command_launch(names[1..])!
				defer { input.close() }
				return service.run_command(names[0], input, command == 'run-terminal-args')
			}
			if command == 'run-terminal' { return service.run_terminal(names[0], names[1..]) }
			if command == 'run-window' { return service.run_window(names[0], names[1..]) }
			return service.run(names[0], names[1..])
		}
		'data-list' {
			if names.len != 0 { return error('data-list takes no arguments') }
			mut status := service.personal_data()!
			defer { status.close() }
			if as_json {
				text := json2.encode(status)
				if text.len > pkgcore.max_metadata { return error('personal data status exceeds metadata limit') }
				println(text)
			} else {
				for row in status.rows {
					println('${row.id}\t${if row.installed { 'installed' } else { 'uninstalled' }}\t${row.diagnostic}')
				}
			}
		}
		'purge-data' {
			if names.len != 1 {
				return error('purge-data requires an application ID and an ordinary user session')
			}
			service.purge_data(names[0])!
		}
		else { return error('unknown command: ${command}\n${usage}') }
	}
	return 0
}

fn ignore_progress(_ pkgprotocol.Progress) {}

fn write_progress(event pkgprotocol.Progress, mut stream os.File) {
	event.validate() or { unsafe { err.free() }; return }
	// A deployment can emit several frames per file. Encode straight into a
	// single owned buffer so the package worker retires each frame after writing.
	mut frame := []u8{cap: pkgprotocol.progress_limit}
	defer { unsafe { frame.free() } }
	for byte in pkgprotocol.progress_prefix { frame << byte }
	json2.encode_append(event, mut frame)
	frame << `\n`
	stream.write(frame) or { unsafe { err.free() }; return }
	stream.flush()
}

fn print_progress(event pkgprotocol.Progress) {
	mut stream := os.stdout()
	write_progress(event, mut stream)
}

// Keep the complete health snapshot on stdout, including with --json. Health
// is read-only, so its separate progress channel never needs admin transport.
fn print_health_progress(event pkgprotocol.Progress) {
	mut stream := os.stderr()
	write_progress(event, mut stream)
}

#include <sys/wait.h>
#include <signal.h>
fn C.fork() int
fn C.setsid() int
fn C.dup2(int, int) int
fn C._exit(int)
fn C.alarm(u32) u32

fn admin_authorize() !int {
	if os.geteuid() != 0 { return error('admin-authorize is an authentication-service action') }
	identity := os.getenv('VINIX_AUTH_UID')
	defer { unsafe { identity.free() } }
	if identity.len == 0 || identity.len > 10 || !identity.bytes().all(it >= `0` && it <= `9`)
		|| identity[0] == `0` || identity.u64() > 0xffffffff { return error('the authentication service supplied no ordinary caller identity') }
	uid := u32(identity.u64())
	mut bytes := [pkgadmin.request_limit + 1]u8{}
	mut used := 0
	for used < bytes.len {
		count := C.read(0, unsafe { &bytes[used] }, uint(bytes.len - used))
		if count < 0 && C.errno == C.EINTR { continue }
		if count < 0 { return error('administrator package request is unavailable') }
		if count == 0 { break }
		used += int(count)
	}
	mut request := pkgadmin.decode(unsafe { tos(&bytes[0], used) })!
	defer { request.close() }
	directory := pkgadmin.runtime_directory(uid)!
	defer { unsafe { directory.free() } }
	fd := pkgadmin.connect_private(directory, uid, request.nonce)!
	defer { C.close(fd) }
	child := C.fork()
	if child < 0 { return error('cannot start administrator package worker') }
	if child == 0 {
		C.alarm(0)
		if C.setsid() < 0 { C._exit(126) }
		stdin := C.open(c'/dev/null', C.O_RDONLY)
		if stdin < 0 || C.dup2(stdin, 0) != 0 || C.dup2(fd, 1) != 1 || C.dup2(fd, 2) != 2 { C._exit(126) }
		for descriptor in 3 .. 1024 { C.close(descriptor) }
		// The caller may close Software while the transaction completes. Ignore
		// a broken output stream; the normal state journal still owns recovery.
		unsafe { C.signal(C.SIGPIPE, C.SIG_IGN) }
		code := checked(request.arguments) or { eprintln('vinix-package: ' + err.msg()); 1 }
		receipt := request.receipt(code)
		println(receipt); flush_stdout()
		C._exit(code)
	}
	println(request.nonce)
	return 0
}

fn main() {
	code := checked(os.args[1..]) or {
		eprintln('vinix-package: ${err}')
		exit(1)
	}
	exit(code)
}
