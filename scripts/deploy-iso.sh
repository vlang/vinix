#!/bin/bash
# Build the amd64 and arm64 Vinix ISOs, boot-test them, and publish them as a
# GitHub release.
#
# Usage: ./scripts/deploy-iso.sh [options]
#
#   --tag=TAG          release tag (default: first unused iso-YYYY-MM-DD, then -2, -3, ...)
#   --ref=REF          commit to release (default: HEAD); it must be pushed
#   --arch=LIST        amd64, arm64, or amd64,arm64 (default)
#   --draft            create the release as a draft
#   --channel=NAME    stable (default) or preview
#   --prerelease      select preview and accept legacy tag names
#   --no-test          do not boot-test the images first
#   --no-publish       build (and test) only
#   --prepare-only    build and save a handoff for later publication
#   --sign-with=KEY   sign release checksums with an OpenSSH signing key
#   --verify-prepared=TAG  check a saved handoff and report its asset digests
#   --publish-prepared=TAG  verify and publish a saved handoff
#   --prepared-review=FILE  require the exact reviewed JSON for --publish-prepared
#   --resume-draft=ID  continue an upload or confirm publication by release ID
#   --resume-create=TAG  recover a release by tag using local recovery records
#   --retry-create=TAG  retry a pending creation request when no release is found
#   --inspect-recovery=TAG  show local recovery records for the tag as JSON
#   --verify-draft=ID  verify the local assets for a saved draft as JSON
#   --inspect-draft=ID  compare a GitHub release with its saved record as JSON
#   --inspect-creation=TAG  inspect the GitHub release for a pending creation record
#   --verify-creation=TAG  verify the local assets for a pending creation record as JSON
#   --package-review=DIR  require a reviewed package plan (amd64.json or arm64.json) for each target
#   --whats-new=FILE   what changed since the previous release, in Markdown; it
#                      heads the release notes. Required to publish or prepare:
#                      "## What's new since TAG" sections ending in a link to
#                      https://github.com/OWNER/NAME/compare/TAG...NEW (AGENTS.md)
#   --migration-notes=FILE  additional release-specific migration steps in Markdown
#   --yes              publish without asking
#   --repo=OWNER/NAME  GitHub.com repository (default: the repository gh discovers)
#
# The images are built from a clean checkout of REF in build-release/work/src,
# so uncommitted changes in this tree never end up in a release. What is not
# source -- the Alpine package layers the arm64 desktop is assembled from,
# ui2, the V compiler -- comes from this checkout and the environment, as for
# the regular build scripts; set V to pick a compiler.
# Only one release may use a checkout's build-release workspace at a time.
# VINIX_IOS_RELEASE_RUNTIME may retain a previously published optional runtime.
# Set VINIX_IOS_RELEASE_RUNTIME_SHA256 and VINIX_IOS_RELEASE_RUNTIME_ORIGIN too;
# its static ARM64 ELF and checksum are verified and its origin is recorded.
#
# Outputs, in build-release/TAG:
#
#   vinix-amd64.iso   boots through BIOS or UEFI, from a CD or a disk
#   vinix-arm64.iso   boots through UEFI
#   SHA256SUMS
#   vinix-image-ARCH.json     image contents, source inputs and license notices
#   vinix-packages-ARCH.json  verified package selection (when inputs are selected)
#   vinix-x11-ARCH.tar.gz(.sha256)  the X11 that pkg installs with the first
#                     graphical application; the images leave it out
#   vinix-ios-runtime-arm64(.sha256)  the static iOS runtime the first-run app
#                     page installs on arm64 (desktop/app_selection_runtime.v)
#   RELEASE_NOTES.md  what the release page says
#   test/             serial logs and screenshots from scripts/test-iso.sh
#
# The asset names do not change between releases, so
# https://github.com/OWNER/NAME/releases/latest/download/vinix-arm64.iso always
# names the newest stable image. Preview images use iso-preview-YYYY-MM-DD tags
# and are published as GitHub prereleases.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TAG=''
REF=HEAD
ARCHES=amd64,arm64
DRAFT=0
PRERELEASE=0
CHANNEL=''
LEGACY_PRERELEASE=0
RUN_TESTS=1
PUBLISH=1
PREPARE_ONLY=0
RELEASE_SIGNING_KEY=''
VERIFY_PREPARED=''
PUBLISH_PREPARED=''
PREPARED_REVIEW=''
ASSUME_YES=0
REPO=''
PACKAGE_REVIEW=''
WHATS_NEW=''
WHATS_NEW_TEXT=''
MIGRATION_TEXT=''
RESUME_DRAFT=''
RESUME_CREATE=''
RETRY_CREATE=''
INSPECT_RECOVERY=''
VERIFY_DRAFT=''
INSPECT_DRAFT=''
INSPECT_CREATION=''
VERIFY_CREATION=''
BUILD_OPTIONS=0

usage() {
    sed -n '2,/^set -/s/^# \{0,1\}//p' "$0" | sed '$d'
}

for arg in "$@"; do
    case "$arg" in
        --tag=*) TAG="${arg#*=}"; BUILD_OPTIONS=1 ;;
        --ref=*) REF="${arg#*=}"; BUILD_OPTIONS=1 ;;
        --arch=*) ARCHES="${arg#*=}"; BUILD_OPTIONS=1 ;;
        --draft) DRAFT=1 ;;
        --channel=*|--prerelease)
            requested_channel="${arg#*=}"
            if [ "$arg" = --prerelease ]; then
                requested_channel=preview
                LEGACY_PRERELEASE=1
            fi
            case "$requested_channel" in
                stable|preview) ;;
                *) echo "ERROR: --channel requires stable or preview" >&2; exit 1 ;;
            esac
            if [ -n "$CHANNEL" ] && [ "$CHANNEL" != "$requested_channel" ]; then
                echo "ERROR: choose one ISO release channel" >&2
                exit 1
            fi
            CHANNEL="$requested_channel"
            BUILD_OPTIONS=1
            ;;
        --no-test) RUN_TESTS=0; BUILD_OPTIONS=1 ;;
        --no-publish) PUBLISH=0; BUILD_OPTIONS=1 ;;
        --prepare-only) PREPARE_ONLY=1; PUBLISH=0; BUILD_OPTIONS=1 ;;
        --sign-with=*)
            RELEASE_SIGNING_KEY="${arg#*=}"
            [ -f "$RELEASE_SIGNING_KEY" ] || { echo "ERROR: --sign-with requires a key file" >&2; exit 1; }
            case "$RELEASE_SIGNING_KEY" in
                /*) ;;
                *) RELEASE_SIGNING_KEY="$PWD/$RELEASE_SIGNING_KEY" ;;
            esac
            BUILD_OPTIONS=1
            ;;
        --verify-prepared=*)
            VERIFY_PREPARED="${arg#*=}"
            [ -n "$VERIFY_PREPARED" ] || { echo "ERROR: --verify-prepared requires a tag" >&2; exit 1; }
            ;;
        --publish-prepared=*)
            PUBLISH_PREPARED="${arg#*=}"
            [ -n "$PUBLISH_PREPARED" ] || { echo "ERROR: --publish-prepared requires a tag" >&2; exit 1; }
            ;;
        --prepared-review=*)
            PREPARED_REVIEW="${arg#*=}"
            [ -n "$PREPARED_REVIEW" ] || { echo "ERROR: --prepared-review requires a file" >&2; exit 1; }
            ;;
        --resume-draft=*)
            RESUME_DRAFT="${arg#*=}"
            case "$RESUME_DRAFT" in
                ''|0*|*[!0-9]*) echo "ERROR: --resume-draft requires a numeric draft ID" >&2; exit 1 ;;
            esac
            ;;
        --resume-create=*)
            RESUME_CREATE="${arg#*=}"
            [ -n "$RESUME_CREATE" ] || { echo "ERROR: --resume-create requires a tag" >&2; exit 1; }
            ;;
        --retry-create=*)
            RETRY_CREATE="${arg#*=}"
            [ -n "$RETRY_CREATE" ] || { echo "ERROR: --retry-create requires a tag" >&2; exit 1; }
            ;;
        --inspect-recovery=*)
            INSPECT_RECOVERY="${arg#*=}"
            [ -n "$INSPECT_RECOVERY" ] || { echo "ERROR: --inspect-recovery requires a tag" >&2; exit 1; }
            ;;
        --verify-draft=*)
            VERIFY_DRAFT="${arg#*=}"
            case "$VERIFY_DRAFT" in
                ''|0*|*[!0-9]*) echo "ERROR: --verify-draft requires a numeric draft ID" >&2; exit 1 ;;
            esac
            ;;
        --inspect-draft=*)
            INSPECT_DRAFT="${arg#*=}"
            case "$INSPECT_DRAFT" in
                ''|0*|*[!0-9]*) echo "ERROR: --inspect-draft requires a numeric draft ID" >&2; exit 1 ;;
            esac
            ;;
        --inspect-creation=*)
            INSPECT_CREATION="${arg#*=}"
            [ -n "$INSPECT_CREATION" ] || { echo "ERROR: --inspect-creation requires a tag" >&2; exit 1; }
            ;;
        --verify-creation=*)
            VERIFY_CREATION="${arg#*=}"
            [ -n "$VERIFY_CREATION" ] || { echo "ERROR: --verify-creation requires a tag" >&2; exit 1; }
            ;;
        --package-review=*)
            BUILD_OPTIONS=1
            PACKAGE_REVIEW="${arg#*=}"
            if [ ! -d "$PACKAGE_REVIEW" ]; then
                echo "ERROR: --package-review requires an existing directory" >&2
                exit 1
            fi
            PACKAGE_REVIEW="$(CDPATH= cd -- "$PACKAGE_REVIEW" && pwd)"
            ;;
        --whats-new=*)
            BUILD_OPTIONS=1
            WHATS_NEW="${arg#*=}"
            if [ ! -s "$WHATS_NEW" ]; then
                echo "ERROR: --whats-new requires a non-empty file" >&2
                exit 1
            fi
            # Read it now: the build takes an hour, and the notes must say
            # what was reviewed when it started.
            WHATS_NEW_TEXT="$(cat "$WHATS_NEW")"
            ;;
        --migration-notes=*)
            BUILD_OPTIONS=1
            migration_file="${arg#*=}"
            if [ ! -s "$migration_file" ]; then
                echo "ERROR: --migration-notes requires a non-empty file" >&2
                exit 1
            fi
            MIGRATION_TEXT="$(cat "$migration_file")"
            ;;
        --yes|-y) ASSUME_YES=1 ;;
        --repo=*) REPO="${arg#*=}" ;;
        --help|-h) usage; exit 0 ;;
        *) echo "ERROR: unknown option: $arg" >&2; exit 1 ;;
    esac
done

BUILD_AMD64=0
BUILD_ARM64=0
IFS=, read -r -a arch_list <<< "$ARCHES"
for arch in "${arch_list[@]}"; do
    case "$arch" in
        amd64|x86_64) BUILD_AMD64=1 ;;
        arm64|aarch64) BUILD_ARM64=1 ;;
        *) echo "ERROR: unknown architecture: $arch" >&2; exit 1 ;;
    esac
done

step() {
    echo
    echo "==> $*"
}

die() {
    echo "ERROR: $*" >&2
    exit 1
}

need() {
    local command_name
    for command_name in "$@"; do
        command -v "$command_name" >/dev/null 2>&1 || die "required command not found: $command_name"
    done
}

human_size() {
    "$SCRIPT_DIR/build-support/human-size" "$1"
}

file_size() {
    wc -c < "$1" | tr -d ' '
}

# ── What to build ──────────────────────────────────────────────────────────

need git cc
if [ -n "$PREPARED_REVIEW" ]; then
    [ -n "$PUBLISH_PREPARED" ] || die "--prepared-review requires --publish-prepared"
    case "$PREPARED_REVIEW" in
        /*) ;;
        *) PREPARED_REVIEW="$PWD/$PREPARED_REVIEW" ;;
    esac
fi
cd "$SCRIPT_DIR"
post_build=0
for action in "$RESUME_DRAFT" "$RESUME_CREATE" "$RETRY_CREATE" "$VERIFY_PREPARED" "$PUBLISH_PREPARED" \
    "$INSPECT_RECOVERY" "$VERIFY_DRAFT" "$VERIFY_CREATION" "$INSPECT_DRAFT" "$INSPECT_CREATION"; do
    if [ -n "$action" ]; then
        [ "$post_build" -eq 0 ] || die "choose one verification, publication or recovery action"
        post_build=1
    fi
done
if [ "$post_build" -eq 1 ]; then
    [ "$BUILD_OPTIONS" -eq 0 ] || die "build options cannot be used with verification, publication or recovery"
else
    need curl clang ld.lld xorriso rsync mformat mmd mcopy
    if [ -n "$RELEASE_SIGNING_KEY" ]; then need ssh-keygen; fi
    COMMIT="$(git rev-parse --verify "$REF^{commit}")" || die "no such commit: $REF"
    SHORT="$(git rev-parse --short=10 "$COMMIT")"
    if [ "$REF" = HEAD ] && [ -n "$(git status --porcelain --untracked-files=no)" ]; then
        echo "NOTE: this checkout has uncommitted changes; the release is built from $SHORT without them."
    fi
fi

WORK="$SCRIPT_DIR/build-release/work"
CACHE="$SCRIPT_DIR/build-release/cache"
SRC="$WORK/src"
mkdir -p "$WORK"
. "$SCRIPT_DIR/build-support/find-v.sh"
ASSET_WORK="$(mktemp -d "$WORK/release-assets.XXXXXX")"
ASSET_STAGE="$ASSET_WORK/upload"
trap 'rm -rf "$ASSET_WORK"' EXIT
"$V" -backend c -prod -cc cc -o "$ASSET_WORK/release-lock" \
    "$SCRIPT_DIR/build-support/isoboot/release-lock.v"
exec 9<"$WORK"
"$ASSET_WORK/release-lock" lock
cleanup_release() {
    # Release the lock even if a child inherited the workspace descriptor.
    "$ASSET_WORK/release-lock" unlock || true
    rm -rf "$ASSET_WORK"
}
trap cleanup_release EXIT

build_release_assets() {
    "$V" -backend c -prod -cc cc \
        -path "@vlib|@vmodules|$SCRIPT_DIR|$SCRIPT_DIR/tools/accounts" \
        -o "$ASSET_WORK/release-assets" "$SCRIPT_DIR/build-support/isoboot/release-assets.v"
}

if [ -n "$VERIFY_PREPARED" ]; then
    git check-ref-format "refs/tags/$VERIFY_PREPARED" || die "invalid prepared release tag: $VERIFY_PREPARED"
    build_release_assets
    "$ASSET_WORK/release-assets" verify-prepared "$SCRIPT_DIR/build-release/$VERIFY_PREPARED" "$VERIFY_PREPARED" "$REPO"
    exit 0
fi

if [ -n "$VERIFY_CREATION" ]; then
    git check-ref-format "refs/tags/$VERIFY_CREATION" || die "invalid recovery tag: $VERIFY_CREATION"
    build_release_assets
    "$ASSET_WORK/release-assets" verify-creation \
        "$SCRIPT_DIR/build-release/$VERIFY_CREATION" "$VERIFY_CREATION" "$REPO"
    exit 0
fi

if [ -n "$INSPECT_RECOVERY" ]; then
    git check-ref-format "refs/tags/$INSPECT_RECOVERY" || die "invalid recovery tag: $INSPECT_RECOVERY"
    build_release_assets
    "$ASSET_WORK/release-assets" inspect-recovery \
        "$WORK" "$SCRIPT_DIR/build-release/$INSPECT_RECOVERY" "$INSPECT_RECOVERY" "$REPO"
    exit 0
fi

prerelease=false
CHANNEL="${CHANNEL:-stable}"
if [ "$CHANNEL" = preview ]; then
    PRERELEASE=1
    prerelease=true
fi
if [ -n "$RESUME_DRAFT$RESUME_CREATE$RETRY_CREATE$PUBLISH_PREPARED$VERIFY_DRAFT$INSPECT_DRAFT$INSPECT_CREATION" ]; then
    build_release_assets
    if [ -n "$PUBLISH_PREPARED" ]; then
        git check-ref-format "refs/tags/$PUBLISH_PREPARED" || die "invalid prepared release tag: $PUBLISH_PREPARED"
        OUT="$SCRIPT_DIR/build-release/$PUBLISH_PREPARED"
        recovery="$("$ASSET_WORK/release-assets" restore-prepared "$OUT" "$PUBLISH_PREPARED" \
            "$ASSET_WORK" "$PREPARED_REVIEW")"
    elif [ -n "$INSPECT_CREATION$RETRY_CREATE" ]; then
        creation_tag="${INSPECT_CREATION:-$RETRY_CREATE}"
        git check-ref-format "refs/tags/$creation_tag" || die "invalid recovery tag: $creation_tag"
        OUT="$SCRIPT_DIR/build-release/$creation_tag"
        recovery="$("$ASSET_WORK/release-assets" restore-creation "$OUT" "$creation_tag" "$ASSET_WORK")"
    elif [ -n "$RESUME_CREATE" ]; then
        git check-ref-format "refs/tags/$RESUME_CREATE" || die "invalid recovery tag: $RESUME_CREATE"
        OUT="$SCRIPT_DIR/build-release/$RESUME_CREATE"
        recovery="$("$ASSET_WORK/release-assets" restore-recovery-tag \
            "$WORK" "$OUT" "$RESUME_CREATE" "$REPO" "$ASSET_WORK")"
        if [ -f "$ASSET_WORK/saved-draft-id" ]; then
            read -r RESUME_DRAFT < "$ASSET_WORK/saved-draft-id"
            RESUME_CREATE=''
        fi
    else
        saved_id="${RESUME_DRAFT:-${VERIFY_DRAFT:-$INSPECT_DRAFT}}"
        recovery="$("$ASSET_WORK/release-assets" restore-draft "$WORK" "$saved_id" "$ASSET_WORK")"
    fi
    IFS=$'\t' read -r recovery_repo TAG COMMIT prerelease <<< "$recovery"
    [ -z "$REPO" ] || [ "$REPO" = "$recovery_repo" ] || die "release $TAG belongs to $recovery_repo"
    REPO="$recovery_repo"
    SHORT="${COMMIT:0:10}"
fi

if [ -n "$VERIFY_DRAFT" ]; then
    git check-ref-format "refs/tags/$TAG" || die "invalid Git tag in recovery record: $TAG"
    "$ASSET_WORK/release-assets" verify-draft "$SCRIPT_DIR/build-release/$TAG" "$ASSET_WORK" "$VERIFY_DRAFT"
    exit 0
fi

if [ -n "$INSPECT_DRAFT" ]; then
    git check-ref-format "refs/tags/$TAG" || die "invalid Git tag in recovery record: $TAG"
fi

github_api() {
    gh api --hostname=github.com "$@"
}

if [ "$PUBLISH" -eq 1 ]; then
    need gh
    if [ -z "$REPO" ]; then
        repo_url="$(gh repo view --json url --jq .url)" || die "cannot determine the checkout's repository. Pass --repo=OWNER/NAME."
        case "$repo_url" in
            https://github.com/*) REPO="${repo_url#https://github.com/}" ;;
            *) die "the checkout's repository is on a different host. Pass --repo=OWNER/NAME for GitHub.com." ;;
        esac
    fi
elif [ "$PREPARE_ONLY" -eq 1 ]; then
    REPO="${REPO:-vlang/vinix}"
fi
if [ "$PUBLISH" -eq 1 ] || [ "$PREPARE_ONLY" -eq 1 ]; then
    if [[ ! "$REPO" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*/[A-Za-z0-9._-]+$ ]] ||
        [ "${REPO#*/}" = . ] || [ "${REPO#*/}" = .. ]; then
        die "expected a GitHub.com repository in OWNER/NAME form"
    fi
fi
if [ "$PUBLISH" -eq 1 ]; then
    gh auth status --hostname=github.com >/dev/null 2>&1 ||
        die "gh is not logged in to GitHub.com. Run gh auth login --hostname github.com."
    # A release is created at a commit GitHub already has. Pushing is left to
    # whoever runs this.
    if ! github_api "repos/$REPO/commits/$COMMIT" --silent >/dev/null 2>&1; then
        die "$SHORT is not on github.com/$REPO yet; push it first"
    fi
    "$V" -backend c -prod -cc cc -o "$ASSET_WORK/release-tag" \
        "$SCRIPT_DIR/build-support/isoboot/release-tag.v"
    release_api="repos/$REPO/releases"
fi

confirm_publish() {
    if [ "$ASSUME_YES" -ne 1 ]; then
        [ -t 0 ] || die "not a terminal; pass --yes to publish without asking"
        local answer
        read -r -p "Publish? [y/N] " answer
        case "$answer" in
            y|Y|yes|YES) ;;
            *) echo "Not published. Everything is in $OUT"; exit 0 ;;
        esac
    fi
}

verify_release() {
    local release_id="$1" response="$2" state="$3" release_url
    release_url="$("$ASSET_WORK/release-assets" verify-release "$ASSET_WORK" "$response" \
        "$REPO" "$release_id" "$TAG" "$prerelease" "$state")" || return
    "$ASSET_WORK/release-tag" verify "$REPO" "$TAG" "$COMMIT" || return
    echo "$release_url"
}

retire_resumed_creation() {
    "$ASSET_WORK/release-assets" retire-resumed-creation "$OUT" "$ASSET_WORK" || true
}

finish_draft() {
    local release_id="$1" response="$2" original="${3:-}" release_url outcome upload_status=0
    "$ASSET_WORK/release-assets" upload-draft "$ASSET_STAGE" "$ASSET_WORK" \
        "$response" "$REPO" "$release_id" "$TAG" "$prerelease" "$original" || upload_status=$?
    case "$upload_status" in
        0) ;;
        2) echo "Checking which assets GitHub saved for draft $release_id." >&2 ;;
        *) return "$upload_status" ;;
    esac
    github_api "$release_api/$release_id" > "$ASSET_WORK/draft.json" ||
        die "cannot read back draft $release_id; retry with --resume-draft=$release_id"
    release_url="$(verify_release "$release_id" "$ASSET_WORK/draft.json" draft)" ||
        die "cannot verify draft $release_id; retry with --resume-draft=$release_id"
    if [ "$DRAFT" -eq 1 ]; then
        outcome="Saved verified draft"
    else
        if ! github_api "$release_api/$release_id" --method PATCH -F draft=false --silent; then
            echo "Publish request failed. Checking GitHub for release $release_id." >&2
        fi
        github_api "$release_api/$release_id" > "$ASSET_WORK/published.json" ||
            die "cannot read back release $release_id; retry with --resume-draft=$release_id"
        release_url="$(verify_release "$release_id" "$ASSET_WORK/published.json" published)"
        outcome="Published"
    fi
    if [ -n "$original" ]; then retire_resumed_creation; fi
    step "$outcome"
    echo "$release_url"
}

confirm_published_release() {
    local release_id="$1" response="$2" release_url
    [ "$DRAFT" -eq 0 ] || die "GitHub release $release_id is already published"
    "$ASSET_WORK/release-assets" check "$OUT" "$ASSET_WORK/SHA256SUMS"
    release_url="$(verify_release "$release_id" "$response" published)"
    retire_resumed_creation
    step "Confirmed published release"
    echo "$release_url"
}

find_creation_candidate() {
    local kind="$1" action="${2:---resume-create}" selection='.[]' candidate_id candidate_tag release_id=''
    if [ "$kind" = draft ]; then selection='.[] | select(.draft == true)'; fi
    github_api "$release_api?per_page=100" --paginate \
        --jq "$selection | [.id, .tag_name] | @tsv" > "$ASSET_WORK/release-list" ||
        die "cannot list GitHub ${kind}s for $TAG. Retry with $action=$TAG"
    while IFS=$'\t' read -r candidate_id candidate_tag; do
        [ "$candidate_tag" = "$TAG" ] || continue
        case "$candidate_id" in
            ''|0*|*[!0-9]*) die "GitHub returned an invalid $kind ID for $TAG" ;;
        esac
        [ -z "$release_id" ] || die "multiple GitHub ${kind}s use $TAG"
        release_id="$candidate_id"
    done < "$ASSET_WORK/release-list"
    [ -n "$release_id" ] || die "no GitHub $kind found for $TAG. Retry with $action=$TAG"
    echo "$release_id"
}

if [ -n "$INSPECT_DRAFT$INSPECT_CREATION" ]; then
    "$ASSET_WORK/release-tag" verify "$REPO" "$TAG" "$COMMIT"
    candidate_id="$INSPECT_DRAFT"
    if [ -n "$INSPECT_CREATION" ]; then
        candidate_id="$(find_creation_candidate release --inspect-creation)"
    fi
    github_api "$release_api/$candidate_id" > "$ASSET_WORK/inspect-draft.json"
    saved_draft=true
    if [ -n "$INSPECT_CREATION" ]; then
        saved_draft="$("$ASSET_WORK/release-assets" has-saved-creation-draft \
            "$WORK" "$OUT" "$ASSET_WORK" "$TAG" "$candidate_id")"
    fi
    "$ASSET_WORK/release-assets" inspect-draft "$ASSET_WORK" "$ASSET_WORK/inspect-draft.json" \
        "$candidate_id" "$saved_draft"
    exit 0
fi

finish_creation() {
    local response="$1" candidate_id="$2" release_id
    release_id="$("$ASSET_WORK/release-assets" record-draft "$WORK" "$OUT" "$ASSET_WORK" "$response" \
        "$TAG" "$candidate_id")"
    echo "  Recovery record: $WORK/draft-$release_id.json"
    finish_draft "$release_id" "$response"
}

if [ -n "$RESUME_CREATE" ]; then
    step "Recovering GitHub draft creation for $TAG at $SHORT"
    "$ASSET_WORK/release-tag" verify "$REPO" "$TAG" "$COMMIT"
    candidate_id="$(find_creation_candidate release)"
    github_api "$release_api/$candidate_id" > "$ASSET_WORK/created-draft.json"
    saved_draft="$("$ASSET_WORK/release-assets" has-saved-creation-draft \
        "$WORK" "$OUT" "$ASSET_WORK" "$TAG" "$candidate_id")"
    release_state="$("$ASSET_WORK/release-assets" release-state "$ASSET_WORK/created-draft.json")"
    if [ "$release_state" = published ]; then
        [ "$saved_draft" = true ] || die "published GitHub release $candidate_id has no saved draft recovery record"
        confirm_published_release "$candidate_id" "$ASSET_WORK/created-draft.json"
        exit 0
    fi
    confirm_publish
    if [ "$saved_draft" = true ]; then
        finish_draft "$candidate_id" "$ASSET_WORK/created-draft.json" "$OUT"
    else
        "$ASSET_WORK/release-assets" stage "$OUT" "$ASSET_WORK/SHA256SUMS" "$ASSET_STAGE"
        finish_creation "$ASSET_WORK/created-draft.json" "$candidate_id"
    fi
    exit 0
fi

if [ -n "$RESUME_DRAFT" ]; then
    git check-ref-format "refs/tags/$TAG" || die "invalid Git tag in recovery record: $TAG"
    OUT="$SCRIPT_DIR/build-release/$TAG"
    step "Resuming GitHub draft $RESUME_DRAFT for $TAG at $SHORT"
    "$ASSET_WORK/release-tag" verify "$REPO" "$TAG" "$COMMIT"
    github_api "$release_api/$RESUME_DRAFT" > "$ASSET_WORK/resume-draft.json"
    release_state="$("$ASSET_WORK/release-assets" release-state "$ASSET_WORK/resume-draft.json")"
    if [ "$release_state" = published ]; then
        confirm_published_release "$RESUME_DRAFT" "$ASSET_WORK/resume-draft.json"
        exit 0
    fi
    confirm_publish
    finish_draft "$RESUME_DRAFT" "$ASSET_WORK/resume-draft.json" "$OUT"
    exit 0
fi

release_exists() {
    local status=0
    grep -Fqx -- "$1" "$ASSET_WORK/release-tags" || status=$?
    [ "$status" -le 1 ] || die "cannot read the GitHub release tag list"
    return "$status"
}

refresh_release_tags() {
    github_api "$release_api?per_page=100" --paginate \
        --jq 'if type != "array" then error("expected a release list")
              else .[] | .tag_name | if type != "string" then error("invalid release tag")
              elif index("\n") != null or index("\r") != null then error("invalid release tag")
              else . end end' > "$ASSET_WORK/release-tags" ||
        die "cannot list GitHub releases on $REPO"
}

check_pending_creation() {
    local tag="$1" record="$SCRIPT_DIR/build-release/$1/.draft-creation.json"
    if [ -e "$record" ] || [ -L "$record" ]; then
        die "draft creation record already exists. Recover it with --resume-create=$tag"
    fi
}

check_build_output() {
    local tag="$1" record="$SCRIPT_DIR/build-release/$1/.prepared-release.json"
    check_pending_creation "$tag"
    if [ -e "$record" ] || [ -L "$record" ]; then
        die "prepared release record already exists. Use --publish-prepared=$tag or choose another tag."
    fi
}

if [ -n "$TAG" ]; then
    if [ "$PUBLISH" -eq 1 ] || [ "$PREPARE_ONLY" -eq 1 ]; then
        git check-ref-format "refs/tags/$TAG" || die "invalid Git tag: $TAG"
    fi
    if [ -z "$PUBLISH_PREPARED$RETRY_CREATE" ]; then check_build_output "$TAG"; fi
fi
if [ "$PUBLISH" -eq 1 ]; then
    refresh_release_tags
fi

refuse_existing_release() {
    if release_exists "$TAG"; then
        die "release $TAG already exists on $REPO"
    fi
}

check_tag_commit() {
    local tag_commit
    tag_commit="$("$ASSET_WORK/release-tag" resolve "$REPO" "$TAG")"
    [ -z "$tag_commit" ] || [ "$tag_commit" = "$COMMIT" ] ||
        die "GitHub tag $TAG points to $tag_commit, expected $COMMIT"
}

create_staged_release() {
    local candidate_id response="$ASSET_WORK/created-draft.json"
    echo "  If draft creation is interrupted, retry with --resume-create=$TAG"
    if github_api "$release_api" --method POST -f "tag_name=$TAG" \
        -f "target_commitish=$COMMIT" -f "name=Vinix $TAG" -F "body=@$ASSET_WORK/RELEASE_NOTES.md" \
        -F draft=true -F "prerelease=$prerelease" > "$response" &&
        "$ASSET_WORK/release-assets" check-created-draft "$ASSET_WORK" "$response" "$TAG"; then
        finish_creation "$response" ''
        return
    fi
    echo "Draft creation response could not be verified. Looking for the draft on GitHub." >&2
    candidate_id="$(find_creation_candidate draft)"
    github_api "$release_api/$candidate_id" > "$response"
    "$ASSET_WORK/release-tag" verify "$REPO" "$TAG" "$COMMIT"
    finish_creation "$response" "$candidate_id"
}

publish_staged_assets() {
    refresh_release_tags
    refuse_existing_release
    "$ASSET_WORK/release-tag" prepare "$REPO" "$TAG" "$COMMIT"
    "$ASSET_WORK/release-assets" prepare-creation "$OUT" "$ASSET_WORK" "$REPO" \
        "$TAG" "$COMMIT" "$prerelease"
    # The prepared handoff retains the notes covered by its verification report.
    if [ -z "$PUBLISH_PREPARED" ]; then
        cp "$ASSET_WORK/RELEASE_NOTES.md" "$ASSET_WORK/public-notes"
        mv -f "$ASSET_WORK/public-notes" "$OUT/RELEASE_NOTES.md"
    fi
    create_staged_release
}

if [ -n "$RETRY_CREATE" ]; then
    refuse_existing_release
    "$ASSET_WORK/release-tag" verify "$REPO" "$TAG" "$COMMIT"
    step "Retrying GitHub draft creation for $TAG at $SHORT"
    confirm_publish
    "$ASSET_WORK/release-assets" stage "$OUT" "$ASSET_WORK/SHA256SUMS" "$ASSET_STAGE"
    refresh_release_tags
    refuse_existing_release
    "$ASSET_WORK/release-tag" verify "$REPO" "$TAG" "$COMMIT"
    "$ASSET_WORK/release-assets" check-creation-retry "$WORK" "$OUT" "$ASSET_WORK" "$TAG"
    create_staged_release
    exit 0
fi

if [ -n "$PUBLISH_PREPARED" ]; then
    check_pending_creation "$TAG"
    refuse_existing_release
    check_tag_commit
    step "Publishing prepared release $TAG from $SHORT to github.com/$REPO"
    confirm_publish
    cmp -s "$ASSET_WORK/SHA256SUMS" "$OUT/SHA256SUMS" || die "prepared SHA256SUMS changed"
    cmp -s "$ASSET_WORK/RELEASE_NOTES.md" "$OUT/RELEASE_NOTES.md" || die "prepared release notes changed"
    if [ -n "$PREPARED_REVIEW" ]; then
        "$ASSET_WORK/release-assets" stage-reviewed "$OUT" "$ASSET_WORK" "$ASSET_STAGE" \
            "$REPO" "$TAG" "$COMMIT" "$prerelease"
    else
        "$ASSET_WORK/release-assets" stage "$OUT" "$ASSET_WORK/SHA256SUMS" "$ASSET_STAGE"
    fi
    publish_staged_assets
    exit 0
fi

if [ -z "$TAG" ]; then
    tag_prefix=iso
    [ "$CHANNEL" = stable ] || tag_prefix=iso-preview
    base_tag="$tag_prefix-$(date +%Y-%m-%d)"
    TAG="$base_tag"
    n=2
    while [ "$PUBLISH" -eq 1 ]; do
        if ! release_exists "$TAG"; then
            tag_commit="$("$ASSET_WORK/release-tag" resolve "$REPO" "$TAG")"
            [ -n "$tag_commit" ] || break
        fi
        TAG="$base_tag-$n"
        n=$((n + 1))
    done
    check_build_output "$TAG"
elif [ "$PUBLISH" -eq 1 ]; then
    refuse_existing_release
    check_tag_commit
fi

case "$CHANNEL:$TAG" in
    stable:iso-preview-*) die "iso-preview tags require the preview channel" ;;
    preview:iso-preview-*) ;;
    preview:*) [ "$LEGACY_PRERELEASE" -eq 1 ] || die "preview releases require a tag beginning with iso-preview-" ;;
esac

if [ "$PREPARE_ONLY" -eq 1 ] && [ "${VINIX_RELEASE-$TAG}" != "$TAG" ]; then
    die "prepared builds require VINIX_RELEASE to match the release tag"
fi
if [ "$PUBLISH" -eq 1 ] && [ "${VINIX_RELEASE-$TAG}" != "$TAG" ]; then
    die "published builds require VINIX_RELEASE to match the release tag"
fi
# Every published release says what changed since the one before it
# (AGENTS.md). Check before an hour of building, not after.
if [ "$PUBLISH" -eq 1 ] || [ "$PREPARE_ONLY" -eq 1 ]; then
    [ -n "$WHATS_NEW_TEXT" ] ||
        die "write what changed since the previous release and pass it with --whats-new=FILE (see AGENTS.md)"
fi
if [ -n "$WHATS_NEW_TEXT" ]; then
    [[ "$WHATS_NEW_TEXT" == "## What's new since "* ]] ||
        die "--whats-new must start with \"## What's new since <previous tag>\""
    [[ "$WHATS_NEW_TEXT" == *"/compare/"*"...$TAG)"* ]] ||
        die "--whats-new must link the source comparison with this release, ending in ...$TAG)"
fi
OUT="$SCRIPT_DIR/build-release/$TAG"
mkdir -p "$OUT" "$CACHE"

if [ -n "${VINIX_UI2_SOURCE:-}" ]; then
    UI2_SOURCE="$VINIX_UI2_SOURCE"
elif [ -f "$SCRIPT_DIR/../ui2/v.mod" ]; then
    UI2_SOURCE="$(cd "$SCRIPT_DIR/../ui2" && pwd)"
else
    UI2_SOURCE="$SCRIPT_DIR/third_party/ui2"
fi
[ -f "$UI2_SOURCE/v.mod" ] || die "ui2 not found at $UI2_SOURCE; clone it: git clone https://github.com/vlang/ui2 third_party/ui2"

echo "Release $TAG from $SHORT ($(git log -1 --format=%s "$COMMIT"))"
echo "  V:   $V ($("$V" version 2>/dev/null || echo 'version unknown'))"
echo "  ui2: $UI2_SOURCE"
echo "  out: $OUT"

# Freeze the expected selection before building. The receipt tool belongs to
# this release driver, including when --ref selects an older desktop source.
package_inputs_selected() {
    local variable target
    for variable in VINIX_PACKAGE_IMAGE_CONFIG VINIX_PACKAGE_IMAGE_REPOSITORIES VINIX_PACKAGE_IMAGE_APPLICATIONS VINIX_PACKAGE_IMAGE_INDEXES; do
        target="${variable}_$1"
        if [ -n "${!target:-}${!variable:-}" ]; then return 0; fi
    done
    return 1
}

plan_package_selection() {
    local target="$1" architecture="$2" plan reviewed
    plan="$PACKAGE_WORK/$target.plan"
    "$PACKAGE_WORK/receipt" plan "$architecture" > "$plan"
    if [ -n "$PACKAGE_REVIEW" ]; then
        reviewed="$PACKAGE_REVIEW/$target.json"
        [ -s "$plan" ] || die "$target has no package inputs to match its reviewed plan"
        [ -f "$reviewed" ] || die "$target is missing its reviewed package plan at $reviewed"
        cmp -s "$reviewed" "$plan" || die "$target package inputs differ from its reviewed plan at $reviewed"
    fi
}

PACKAGE_WORK=''
PACKAGE_RECEIPTS=()
if [ -n "$PACKAGE_REVIEW" ] ||
   { [ "$BUILD_AMD64" -eq 1 ] && package_inputs_selected X86_64; } ||
   { [ "$BUILD_ARM64" -eq 1 ] && package_inputs_selected AARCH64; }; then
    step "Preflighting selected release package inputs"
    PACKAGE_WORK="$ASSET_WORK"
    "$V" -backend c -prod -cc cc \
        -path "@vlib|@vmodules|$SCRIPT_DIR|$SCRIPT_DIR/build-support|$SCRIPT_DIR/tools/accounts" \
        -o "$PACKAGE_WORK/receipt" "$SCRIPT_DIR/build-support/isoboot/package-receipt.v"
    if [ "$BUILD_AMD64" -eq 1 ]; then
        plan_package_selection amd64 x86_64
    fi
    if [ "$BUILD_ARM64" -eq 1 ]; then
        plan_package_selection arm64 aarch64
    fi
fi

# ── A clean tree at the release commit ─────────────────────────────────────

step "Checking out $SHORT in $SRC"
if [ -e "$SRC/.git" ]; then
    git -C "$SRC" checkout --quiet --detach --force "$COMMIT"
else
    rm -rf "$SRC"
    git worktree prune
    git worktree add --quiet --detach "$SRC" "$COMMIT"
fi
# The kernel's pinned C dependencies. Start from this checkout's copies, if it
# has them, and let get-deps move them to whatever the release commit pins.
for dependency in freestnd-c-hdrs cc-runtime c/flanterm c/uacpi uacpi-repository \
    lwip-repository c/lwip; do
    if [ -d "$SCRIPT_DIR/kernel/$dependency" ]; then
        mkdir -p "$SRC/kernel/$dependency"
        rsync -a --delete "$SCRIPT_DIR/kernel/$dependency/" "$SRC/kernel/$dependency/"
    fi
done
cp -f "$SCRIPT_DIR"/kernel/c/nanoprintf* "$SRC/kernel/c/" 2>/dev/null || true
(cd "$SRC/kernel" && ./get-deps) > "$WORK/get-deps.log" 2>&1 || {
    tail -20 "$WORK/get-deps.log" >&2
    die "fetching the kernel's dependencies failed"
}

# Release kernels are production builds.
unset PROD
export V
# Each image records the release it is as /etc/vinix-release. At boot it asks
# vinix-os.org/version for the newest one and, when that is newer, the desktop
# tells the user to download it (build-support/vinix-version-check). A test
# build that is not to be published can set VINIX_RELEASE= (empty) to make
# development images instead, which take X11 and the iOS runtime from the newest
# release rather than from a tag that will never have them.
export VINIX_RELEASE="${VINIX_RELEASE-$TAG}"

IMAGES=()
# The X11 bundles and their checksum files, uploaded beside the images.
BUNDLES=()

# ── amd64 ──────────────────────────────────────────────────────────────────

# The desktops are assembled from package layers built by their own scripts.
# They hold Alpine's and upstream binaries rather than Vinix source, so this
# checkout's copies are used as they are.
layer_missing=0
check_layer() {
    if [ ! -e "$1" ]; then
        echo "  missing: $1 (build it with $2)" >&2
        layer_missing=1
    fi
}

if [ "$BUILD_AMD64" -eq 1 ]; then
    step "Building the amd64 image"
    for layer in x11 network-tools; do
        check_layer "$SCRIPT_DIR/build-amd64-$layer/staging" "./build-$layer-amd64.sh"
    done
    [ "$layer_missing" -eq 0 ] || die "build the missing layers in $SCRIPT_DIR first"
    rm -f "$OUT/vinix-amd64.iso"
    VINIX_UI2_SOURCE="$UI2_SOURCE" \
    VINIX_AMD64_X11_STAGING="$SCRIPT_DIR/build-amd64-x11/staging" \
    VINIX_AMD64_NETWORK_TOOLS_STAGING="$SCRIPT_DIR/build-amd64-network-tools/staging" \
    VINIX_AMD64_DESKTOP_BUILD_DIR="$WORK/amd64-desktop" \
    VINIX_AMD64_USERLAND_BUILD_DIR="$CACHE/amd64-userland" \
    VINIX_AMD64_BUILD_DIR="$SRC/build-amd64-kernel" \
    VINIX_AMD64_DESKTOP_ISO="$OUT/vinix-amd64.iso" \
    VINIX_AMD64_X11_BUNDLE="$OUT/vinix-x11-amd64.tar.gz" \
    VINIX_VENDETTA_CACHE="$CACHE/vendetta-x86_64" \
    VINIX_REQUIRE_VOX=1 \
        "$SRC/scripts/build-desktop-amd64.sh" --with-vendetta
    [ -f "$OUT/vinix-amd64.iso" ] || die "the amd64 build made no ISO"
    [ -s "$OUT/vinix-x11-amd64.tar.gz.sha256" ] || die "the amd64 build made no X11 bundle"
    IMAGES+=("$OUT/vinix-amd64.iso")
    BUNDLES+=("$OUT/vinix-x11-amd64.tar.gz" "$OUT/vinix-x11-amd64.tar.gz.sha256")
fi

# ── arm64 ──────────────────────────────────────────────────────────────────

if [ "$BUILD_ARM64" -eq 1 ]; then
    step "Building the arm64 image"
    check_layer "$SCRIPT_DIR/build-support/init-aarch64/initramfs.tar" ./scripts/build-aarch64.sh
    check_layer "$SCRIPT_DIR/build-aarch64-userland/staging" ./scripts/build-aarch64.sh
    check_layer "$SCRIPT_DIR/build-aarch64-x11/staging" ./scripts/build-x11-aarch64.sh
    check_layer "$SCRIPT_DIR/build-aarch64-network-tools/staging" ./scripts/build-network-tools-aarch64.sh
    [ "$layer_missing" -eq 0 ] || die "build the missing layers in $SCRIPT_DIR first"

    mkdir -p "$SRC/build-support/init-aarch64"
    ln -sf "$SCRIPT_DIR/build-support/init-aarch64/initramfs.tar" \
        "$SRC/build-support/init-aarch64/initramfs.tar"

    # Kernel generators resolve ../tests and ../build-support beside their
    # build directory. Keep both builds inside the clean release checkout.
    VINIX_AARCH64_BUILD_DIR="$SRC/build-arm64-kernel" \
        "$SRC/scripts/build-aarch64.sh" --no-userland --no-iso

    VINIX_UI2_SOURCE="$UI2_SOURCE" \
    VINIX_AARCH64_USERLAND_BUILD_DIR="$SCRIPT_DIR/build-aarch64-userland" \
    VINIX_AARCH64_APP_CACHE="$CACHE/arm64-desktop-apps" \
    VINIX_CODEX_BUILD_DIR="$CACHE/arm64-codex" \
    VINIX_NETWORK_TOOLS_STAGING="$SCRIPT_DIR/build-aarch64-network-tools/staging" \
    VINIX_X11_STAGING="$SCRIPT_DIR/build-aarch64-x11/staging" \
    VINIX_GPU_SYSROOT="$SCRIPT_DIR/build-aarch64-x11/sysroot" \
    VINIX_DESKTOP_INITRAMFS="$WORK/arm64-initramfs-desktop.tar" \
    VINIX_X11_BUNDLE="$OUT/vinix-x11-arm64.tar.gz" \
    VINIX_VENDETTA_CACHE="$CACHE/vendetta-aarch64" \
    VINIX_REQUIRE_VOX=1 \
        "$SRC/scripts/build-desktop-aarch64.sh" --compact-initramfs --with-vendetta
    [ -s "$OUT/vinix-x11-arm64.tar.gz.sha256" ] || die "the arm64 build made no X11 bundle"
    BUNDLES+=("$OUT/vinix-x11-arm64.tar.gz" "$OUT/vinix-x11-arm64.tar.gz.sha256")

    # The iOS runtime the first-run app page offers, which machines download
    # from their release rather than build: the images carry no V compiler.
    IOS_RUNTIME="$OUT/vinix-ios-runtime-arm64"
    if [ -n "${VINIX_IOS_RELEASE_RUNTIME:-}" ]; then
        : "${VINIX_IOS_RELEASE_RUNTIME_SHA256:?set the published iOS runtime checksum}"
        : "${VINIX_IOS_RELEASE_RUNTIME_ORIGIN:?set the published iOS runtime origin}"
        "$SRC/build-support/run-v-tool.sh" "$SRC/build-support/ios/stage-release-runtime.v" \
            "$VINIX_IOS_RELEASE_RUNTIME" "$IOS_RUNTIME" "$VINIX_IOS_RELEASE_RUNTIME_SHA256"
    else
        VINIX_IOS_BUILD_DIR="$WORK/ios" \
        VINIX_AARCH64_SYSROOT="$SCRIPT_DIR/build-aarch64-userland/staging" \
            "$SRC/scripts/build-ios-aarch64.sh" --runner-only
        install -m755 "$WORK/ios/staging/usr/bin/run-ios" "$IOS_RUNTIME"
    fi
    file "$IOS_RUNTIME" | grep -q 'ARM aarch64.*statically linked' ||
        die "the iOS runtime is not a static arm64 executable"
    if command -v sha256sum >/dev/null 2>&1; then
        (cd "$OUT" && sha256sum vinix-ios-runtime-arm64)
    else
        (cd "$OUT" && shasum -a 256 vinix-ios-runtime-arm64)
    fi > "$IOS_RUNTIME.sha256"
    BUNDLES+=("$IOS_RUNTIME" "$IOS_RUNTIME.sha256")

    rm -f "$OUT/vinix-arm64.iso"
    VINIX_AARCH64_KERNEL="$SRC/build-arm64-kernel/bin/vinix" \
    VINIX_AARCH64_INITRAMFS="$WORK/arm64-initramfs-desktop.tar" \
    VINIX_AARCH64_ISO="$OUT/vinix-arm64.iso" \
    VINIX_AARCH64_ISO_BUILD_DIR="$WORK/arm64-iso" \
        "$SRC/build-support/build-aarch64-iso.sh"
    IMAGES+=("$OUT/vinix-arm64.iso")
fi

[ "${#IMAGES[@]}" -gt 0 ] || die "nothing was built"
ASSET_DIRECTORY="$OUT"
build_release_assets
capture=capture-upload
if [ "$PUBLISH" -eq 0 ] && [ "$PREPARE_ONLY" -eq 0 ]; then
    capture=capture
    "$ASSET_WORK/release-assets" check-upload-sizes "$OUT" "${IMAGES[@]##*/}"
fi
if [ "$RUN_TESTS" -eq 1 ] || [ -n "$PACKAGE_WORK" ]; then
    step "Capturing release assets"
    "$ASSET_WORK/release-assets" "$capture" "$OUT" "$ASSET_STAGE" \
        "${IMAGES[@]##*/}" "${BUNDLES[@]##*/}"
    ASSET_DIRECTORY="$ASSET_STAGE"
elif [ "$PUBLISH" -eq 1 ] || [ "$PREPARE_ONLY" -eq 1 ]; then
    "$ASSET_WORK/release-assets" check-upload-sizes "$OUT" "${IMAGES[@]##*/}" "${BUNDLES[@]##*/}"
fi

staged_images=()
for image in "${IMAGES[@]}"; do
    name="${image##*/}"
    staged_images+=("$ASSET_STAGE/$name")
done

if [ -n "$PACKAGE_WORK" ]; then
    step "Checking package inputs embedded in the release ISOs"
    for arch in amd64 arm64; do
        plan="$PACKAGE_WORK/$arch.plan"
        if [ ! -s "$plan" ]; then continue; fi
        name="vinix-packages-$arch.json"
        "$PACKAGE_WORK/receipt" verify-staged "$ASSET_STAGE/vinix-$arch.iso" "$plan" > "$ASSET_STAGE/$name"
        cp "$ASSET_STAGE/$name" "$PACKAGE_WORK/public-receipt"
        mv -f "$PACKAGE_WORK/public-receipt" "$OUT/$name"
        PACKAGE_RECEIPTS+=("$OUT/$name")
        BUNDLES+=("$OUT/$name")
    done
fi

# Build the inventory from the same captured images and receipts as the checksums.
step "Recording image contents and source provenance"
"$V" -backend c -prod -cc cc \
    -path "@vlib|@vmodules|$SCRIPT_DIR|$SCRIPT_DIR/build-support|$SCRIPT_DIR/tools/accounts" \
    -o "$ASSET_WORK/image-manifest" "$SCRIPT_DIR/build-support/isoboot/imagemanifest/main.v"
IMAGE_MANIFESTS=()
for image in "${IMAGES[@]}"; do
    arch="${image##*/vinix-}"
    arch="${arch%.iso}"
    architecture=x86_64
    [ "$arch" = amd64 ] || architecture=aarch64
    name="vinix-image-$arch.json"
    receipt=()
    if [ -n "$PACKAGE_WORK" ] && [ -s "$PACKAGE_WORK/$arch.plan" ]; then
        receipt=("$ASSET_DIRECTORY/vinix-packages-$arch.json")
    fi
    "$ASSET_WORK/image-manifest" record "$ASSET_DIRECTORY/${image##*/}" "$architecture" "$TAG" \
        "$CHANNEL" "${REPO:-vlang/vinix}" "$SRC" "$COMMIT" "$UI2_SOURCE" "$V" \
        ${receipt[@]+"${receipt[@]}"} > "$ASSET_WORK/$name"
    mv -f "$ASSET_WORK/$name" "$ASSET_DIRECTORY/$name"
    if [ "$ASSET_DIRECTORY" != "$OUT" ]; then
        cp "$ASSET_DIRECTORY/$name" "$ASSET_WORK/$name"
        mv -f "$ASSET_WORK/$name" "$OUT/$name"
    fi
    IMAGE_MANIFESTS+=("$name")
    BUNDLES+=("$OUT/$name")
done

# Capture the complete upload list before boot tests can change an output.
step "Recording checksums for release assets"
: > "$ASSET_WORK/package-pins"
PACKAGE_ORIGINS=()
for receipt in ${PACKAGE_RECEIPTS[@]+"${PACKAGE_RECEIPTS[@]}"}; do
    name="${receipt##*/}"
    pins="$("$PACKAGE_WORK/receipt" checksums "$ASSET_STAGE/$name")"
    printf '%s\n' "$pins" >> "$ASSET_WORK/package-pins"
    digest="$(awk -v name="$name" '$2 == name { print $1 }' <<< "$pins")"
    origins="$("$PACKAGE_WORK/receipt" origins "$ASSET_STAGE/$name" "$digest")"
    if [ -n "$origins" ]; then PACKAGE_ORIGINS+=("$origins"); fi
done
"$ASSET_WORK/release-assets" record "$ASSET_DIRECTORY" "$ASSET_WORK/package-pins" \
    "${IMAGES[@]##*/}" "${BUNDLES[@]##*/}" > "$ASSET_WORK/SHA256SUMS"
for name in "${IMAGE_MANIFESTS[@]}"; do
    "$ASSET_WORK/image-manifest" check-checksums "$ASSET_DIRECTORY/$name" "$ASSET_WORK/SHA256SUMS"
done

# ── Boot tests ─────────────────────────────────────────────────────────────

TEST_SUMMARY=''
if [ "$RUN_TESTS" -eq 1 ]; then
    step "Boot-testing the images"
    rm -rf "$OUT/test"
    if ! "$SRC/scripts/test-iso.sh" --out="$OUT/test" "${staged_images[@]}" | tee "$OUT/test.log"; then
        die "the boot tests failed; nothing was published (logs in $OUT/test)"
    fi
    "$ASSET_WORK/release-assets" check "$ASSET_STAGE" "$ASSET_WORK/SHA256SUMS"
    TEST_SUMMARY="$(sed -n 's/^  PASS  //p' "$OUT/test.log")"
fi

# ── Checksums and notes ────────────────────────────────────────────────────

step "Writing checksums and release notes"
"$ASSET_WORK/release-assets" check "$OUT" "$ASSET_WORK/SHA256SUMS"
if [ -n "$RELEASE_SIGNING_KEY" ]; then
    "$V" -backend c -prod -cc cc -path "@vlib|@vmodules|$SCRIPT_DIR|$SCRIPT_DIR/tools/accounts" \
        -o "$ASSET_WORK/release-signature" "$SCRIPT_DIR/build-support/isoboot/releasesignature/main.v"
    "$ASSET_WORK/release-signature" sign "${REPO:-vlang/vinix}" "$TAG" "$COMMIT" \
        "$ASSET_WORK/SHA256SUMS" "$RELEASE_SIGNING_KEY" "$ASSET_WORK/SHA256SUMS.sig"
    : > "$ASSET_WORK/signature-pins"
    "$ASSET_WORK/release-assets" record "$ASSET_WORK" "$ASSET_WORK/signature-pins" SHA256SUMS.sig \
        >> "$ASSET_WORK/SHA256SUMS"
    if [ "$ASSET_DIRECTORY" != "$OUT" ]; then
        cp "$ASSET_WORK/SHA256SUMS.sig" "$ASSET_DIRECTORY/SHA256SUMS.sig"
    fi
    mv -f "$ASSET_WORK/SHA256SUMS.sig" "$OUT/SHA256SUMS.sig"
    BUNDLES+=("$OUT/SHA256SUMS.sig")
else
    rm -f "$OUT/SHA256SUMS.sig"
fi
cp "$ASSET_WORK/SHA256SUMS" "$ASSET_WORK/public-checksums"
mv -f "$ASSET_WORK/public-checksums" "$OUT/SHA256SUMS"
cat "$OUT/SHA256SUMS"

describe_boot() {
    case "$1" in
        qemu-amd64-bios) echo "QEMU, BIOS (i440fx, no HPET, one CPU: VirtualBox's defaults)" ;;
        qemu-amd64-uefi) echo "QEMU, UEFI (q35), installing onto a blank SATA disk" ;;
        qemu-amd64-uefi-disk) echo "QEMU, UEFI (q35), again, from the system on that disk" ;;
        qemu-amd64-nvme) echo "QEMU, UEFI (q35), erasing a partitioned NVMe disk and installing onto it" ;;
        qemu-amd64-nvme-disk) echo "QEMU, UEFI (q35), again, from the system on that NVMe disk" ;;
        qemu-arm64-virtio) echo "QEMU, UEFI (virt, virtio keyboard and tablet), installing onto a blank virtio disk" ;;
        qemu-arm64-virtio-disk) echo "QEMU, UEFI (virt), again, from the system on that disk" ;;
        qemu-arm64-usb) echo "QEMU, UEFI (virt, USB keyboard and tablet)" ;;
        virtualbox-amd64) echo "VirtualBox, BIOS, installing onto a blank SATA disk" ;;
        virtualbox-arm64) echo "VirtualBox, EFI" ;;
        *) echo "$1" ;;
    esac
}

{
    if [ -n "$WHATS_NEW_TEXT" ]; then
        printf '%s\n\n' "$WHATS_NEW_TEXT"
        echo "## Downloads and installation"
        echo
    fi
    echo "Vinix built from $COMMIT ($(git log -1 --format=%cs "$COMMIT")). Each image starts the Vinix desktop."
    echo
    echo "Release channel is **$CHANNEL**. See the [release and maintenance policy](https://github.com/${REPO:-vlang/vinix}/blob/$COMMIT/docs/release-management.md)."
    echo
    echo "| Image | Size | Runs on |"
    echo "|---|---|---|"
    for image in "${IMAGES[@]}"; do
        name="$(basename "$image")"
        size="$(human_size "$(file_size "$image")")"
        case "$name" in
            *amd64*) echo "| [$name](https://github.com/${REPO:-vlang/vinix}/releases/download/$TAG/$name) | $size | x86-64: QEMU, VirtualBox on Intel and AMD hosts, PCs (BIOS or UEFI) |" ;;
            *arm64*) echo "| [$name](https://github.com/${REPO:-vlang/vinix}/releases/download/$TAG/$name) | $size | arm64: QEMU, VirtualBox on Apple Silicon Macs (UEFI) |" ;;
        esac
    done
    echo
    echo "Give the VM **at least 4 GiB** of memory and one **writable disk of 4 GiB or more**"
    echo "(16 GiB leaves room for apps). Choose **Install Vinix on an empty disk** at"
    echo "the ISO boot menu. To reuse a disk, back it up, disconnect other drives,"
    echo "and use **Erase a disk and install Vinix**. This replaces all partitions"
    echo "and files on the target disk. Once the desktop starts, shut down, detach the ISO or"
    echo "remove the USB stick, and boot the installed disk. Users, files and apps"
    echo "persist on that disk. **Try Vinix** starts a temporary session in memory."
    echo
    echo "Vinix drives IDE, SATA and NVMe disks on amd64 and VirtIO block devices on arm64."
    echo
    echo "### Migration and recovery"
    echo
    echo "Back up your files before changing the installed system. Test this image in"
    echo "a VM or live session, and keep the previous boot media and backup available."
    echo "Use the installer to replace the base system and restore from your backup"
    echo "if you need to return to the previous release."
    echo "[Installation guide](https://github.com/${REPO:-vlang/vinix}/blob/$COMMIT/README.md#install-vinix-on-a-disk)"
    if [ -n "$MIGRATION_TEXT" ]; then
        echo
        printf '%s\n' "$MIGRATION_TEXT"
    fi
    echo
    echo "### QEMU"
    echo
    echo '```sh'
    echo '# amd64 (use -accel kvm -cpu host on Linux, -accel hvf on an Intel Mac)'
    echo 'qemu-img create -f qcow2 vinix-amd64.qcow2 16G'
    echo 'qemu-system-x86_64 -machine q35 -m 4096 -smp 2 -cdrom vinix-amd64.iso \'
    echo '    -drive file=vinix-amd64.qcow2,format=qcow2 -nic user,model=e1000'
    echo
    echo '# arm64 (use -accel kvm on an arm64 Linux host)'
    echo 'qemu-img create -f qcow2 vinix-arm64.qcow2 16G'
    echo 'qemu-system-aarch64 -machine virt -accel hvf -cpu host -m 4096 -smp 4 \'
    echo '    -bios "$(brew --prefix qemu)/share/qemu/edk2-aarch64-code.fd" \'
    echo '    -device virtio-scsi-pci -device scsi-cd,drive=cd \'
    echo '    -drive if=none,id=cd,media=cdrom,file=vinix-arm64.iso \'
    echo '    -drive if=none,id=hd,file=vinix-arm64.qcow2,format=qcow2 \'
    echo '    -device virtio-blk-device,drive=hd \'
    echo '    -device ramfb -device qemu-xhci -device usb-kbd -device usb-tablet \'
    echo '    -netdev user,id=net0 -device virtio-net-device,netdev=net0'
    echo '```'
    echo
    if [ "${#PACKAGE_RECEIPTS[@]}" -gt 0 ]; then
        echo "### Signed packages from the images"
        echo
        echo "Each receipt records the bundled publisher keys, signed indexes and any"
        echo "release applications selected for review in Software."
        for receipt in "${PACKAGE_RECEIPTS[@]}"; do
            echo "- [$(basename "$receipt")](https://github.com/${REPO:-vlang/vinix}/releases/download/$TAG/$(basename "$receipt"))"
        done
        echo
        if [ "${#PACKAGE_ORIGINS[@]}" -gt 0 ]; then
            echo "**Reviewed HTTPS repositories**"
            echo
            printf '%s\n' "${PACKAGE_ORIGINS[@]}"
            echo
        fi
    fi
    echo "Optional apps offered by legacy setup use \`pkg install\` and need networking."
    echo "Vinix drives VirtIO and Intel e1000 cards. The images leave out"
    echo "X11: the first graphical Linux application brings it, from the"
    echo "\`vinix-x11-*.tar.gz\` files of this release. Python is a \`pkg install python3\`"
    echo "away; the V compiler and Oh My Zsh are left out too. The iOS runtime the first"
    echo "launch offers on arm64 is \`vinix-ios-runtime-arm64\`, prebuilt."
    if [ "$BUILD_ARM64" -eq 1 ] && [ -n "${VINIX_IOS_RELEASE_RUNTIME:-}" ]; then
        echo
        echo "The optional iOS runtime is retained from $VINIX_IOS_RELEASE_RUNTIME_ORIGIN."
        echo "Its verified SHA-256 is \`$VINIX_IOS_RELEASE_RUNTIME_SHA256\`."
    fi
    echo
    echo "### VirtualBox"
    echo
    echo "VirtualBox runs guests of its host's architecture: the amd64 image on Intel and"
    echo "AMD machines, the arm64 image on Apple Silicon Macs."
    echo
    echo "Create a VM of type **Other/Unknown (64-bit)** or **Other/Unknown (ARM 64-bit)**,"
    echo "give it **4096 MB** of memory and two CPUs, and attach the ISO to its optical"
    echo "drive. For amd64, add a new **16 GB** hard disk on a **SATA** controller; Vinix"
    echo "has no driver for the disk controllers VirtualBox gives an arm64 VM, so that one"
    echo "runs from memory. For the network, set the adapter type to **Intel PRO/1000 MT"
    echo "Desktop (82540EM)**. Everything else can stay as VirtualBox sets it; the amd64"
    echo "image boots with EFI switched on or off. From a checkout of this repository,"
    echo "\`./scripts/run-iso-virtualbox.sh vinix-amd64.iso\` creates and starts such a VM, disk"
    echo "included."
    echo
    echo "### Image inventory and provenance"
    echo
    for name in "${IMAGE_MANIFESTS[@]}"; do
        echo "- [$name](https://github.com/${REPO:-vlang/vinix}/releases/download/$TAG/$name)"
    done
    echo
    echo "Check the tested machines, VM configurations and outstanding hardware checks."
    echo "[Hardware qualification matrix](https://github.com/${REPO:-vlang/vinix}/blob/$COMMIT/docs/hardware-qualification.md)"
    if [ -n "$TEST_SUMMARY" ]; then
        echo
        echo "### Tested before release"
        echo
        echo "Booted from the images above to the desktop, with typing and the pointer checked:"
        echo
        while IFS= read -r boot; do
            [ -n "$boot" ] && echo "- $(describe_boot "$boot")"
        done <<< "$TEST_SUMMARY"
    fi
    echo
    echo "SHA-256 checksums are in \`SHA256SUMS\`."
    if [ -n "$RELEASE_SIGNING_KEY" ]; then
        echo "Use \`SHA256SUMS.sig\` and a trusted release key to authenticate the checksum list."
        echo "[Verification steps](https://github.com/${REPO:-vlang/vinix}/blob/HEAD/docs/release-management.md#verify-a-signed-release)"
    fi
} > "$ASSET_WORK/RELEASE_NOTES.md"
cp "$ASSET_WORK/RELEASE_NOTES.md" "$ASSET_WORK/public-notes"
mv -f "$ASSET_WORK/public-notes" "$OUT/RELEASE_NOTES.md"

if [ "$PREPARE_ONLY" -eq 1 ]; then
    "$ASSET_WORK/release-assets" save-prepared "$OUT" "$ASSET_WORK" "$REPO" "$TAG" "$COMMIT" "$prerelease"
    step "Saved prepared release $TAG"
    echo "Publish these assets with --publish-prepared=$TAG"
    exit 0
fi
if [ "$PUBLISH" -eq 0 ]; then
    step "Done; not publishing (--no-publish)"
    echo "Images and notes are in $OUT"
    exit 0
fi

# ── Publish ────────────────────────────────────────────────────────────────

step "Preparing $TAG for github.com/$REPO"
kind=release
[ "$PRERELEASE" -eq 1 ] && kind=pre-release
[ "$DRAFT" -eq 1 ] && kind="draft $kind"
echo "  $kind $TAG at $SHORT, with:"
for image in "${IMAGES[@]}"; do
    echo "    $(basename "$image") ($(human_size "$(file_size "$image")"))"
done
echo "    SHA256SUMS"
for bundle in ${BUNDLES[@]+"${BUNDLES[@]}"}; do
    echo "    $(basename "$bundle") ($(human_size "$(file_size "$bundle")"))"
done
confirm_publish

cmp -s "$ASSET_WORK/SHA256SUMS" "$OUT/SHA256SUMS" ||
    die "SHA256SUMS changed after verification"
if [ "$ASSET_DIRECTORY" = "$ASSET_STAGE" ]; then
    "$ASSET_WORK/release-assets" check-upload-sizes "$ASSET_STAGE" "${IMAGES[@]##*/}" "${BUNDLES[@]##*/}"
    "$ASSET_WORK/release-assets" check "$OUT" "$ASSET_WORK/SHA256SUMS"
else
    step "Preparing verified release copies"
    "$ASSET_WORK/release-assets" stage "$OUT" "$ASSET_WORK/SHA256SUMS" "$ASSET_STAGE"
fi
publish_staged_assets
