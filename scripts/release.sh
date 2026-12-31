#!/bin/bash
#
#  release.sh
#  NetworkVideo
#
#  Created by Larry Aasen on 2026-12-20.
#  Copyright © 2026 Larry Aasen.
#  SPDX-License-Identifier: MIT
#
# Cuts a Tingra Network Video release: a Developer ID signed, notarized zip on
# this repo's GitHub releases, and the tingra-network-video cask in the Homebrew
# tap (Tingra's docs/PLUGINS.md, Decision 66).
#
# What it does, in order:
#   1. Preflight: tools, and, to publish, authentication, branch, clean tree,
#      signing environment, and that the project uses the published SDK.
#   2. Choose the version, defaulting to MARKETING_VERSION without its -dev.
#   3. Set MARKETING_VERSION, close CHANGELOG.md's "# Next" under the version's
#      heading, and commit both. Nothing is pushed yet.
#   4. Run the tests, build the Release bundle, sign it, and verify it.
#   5. Notarize and staple the bundle, and zip it with its README, license, and NDI terms.
#   6. Push the branch and the tag v<version>, and create the GitHub release,
#      with the changelog's user-facing list as its notes.
#   7. Render packaging/homebrew/tingra-network-video.rb into the tap.
#   8. Optionally reopen the branch on the next -dev version.
#
# Everything that can go wrong with the build or with Apple happens before
# anything is public.
#
# Usage:
#   scripts/release.sh --rehearse       # build, sign ad hoc, verify, zip, render the cask
#   scripts/release.sh --dry-run        # preflight and the plan, change nothing
#   scripts/release.sh                  # prompt, build, publish
#   scripts/release.sh --version 0.1.0  # skip the version prompt
#   scripts/release.sh --no-dev-bump    # skip step 8
#   scripts/release.sh --yes            # never prompt (what the release workflow runs)
#
# --rehearse needs no credentials, no GitHub access, and no clean tree. It runs
# steps 4, 5, and 7 on the tree as it is, always signing ad hoc even when
# TINGRA_SIGN_ID is set, writes only to the git-ignored build/ and dist/, and
# never commits, notarizes, pushes, tags, or publishes.
#
# Resumable: run it again with the same version after a run stops partway. The
# version commit is skipped when it is in place, a tag that names HEAD is
# reused, an existing release gets its zip replaced, and an unchanged cask is
# not pushed. A tag that names another commit has shipped, and stops the run.
#
# Environment, needed only to publish:
#   TINGRA_SIGN_ID          "Developer ID Application: … (TEAMID)"
#   TINGRA_NOTARY_PROFILE   a notarytool keychain profile name
#   TINGRA_NOTARY_KEYCHAIN  the keychain holding that profile (optional)
#   TINGRA_NETWORK_VIDEO_REPO  default larryaasen/tingra-network-video
#   TINGRA_TAP_REPO            default larryaasen/homebrew-tingra
#   TINGRA_RELEASE_BRANCH      default main
set -euo pipefail

readonly ROOT="$(cd "$(dirname "$0")/.." && pwd)"
readonly PROJECT="${ROOT}/NetworkVideo.xcodeproj"
readonly PROJECT_FILE="${PROJECT}/project.pbxproj"
readonly RESOLVED="${PROJECT}/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
readonly CHANGELOG="${ROOT}/CHANGELOG.md"
readonly TEMPLATE="${ROOT}/packaging/homebrew/tingra-network-video.rb"
readonly ZIP_README="${ROOT}/packaging/README.txt"
readonly DERIVED_DATA="${ROOT}/build/release"
readonly DIST="${ROOT}/dist"
readonly BUNDLE_NAME="NetworkVideo.tingraplugin"
readonly BUNDLE_ID="com.moonwink.tingra.networkvideo"
readonly KITS=("TingraPlugInKit" "TingraEventBus")
readonly REPO="${TINGRA_NETWORK_VIDEO_REPO:-larryaasen/tingra-network-video}"
readonly TAP_REPO="${TINGRA_TAP_REPO:-larryaasen/homebrew-tingra}"
readonly TAP_CASK="Casks/tingra-network-video.rb"
readonly RELEASE_BRANCH="${TINGRA_RELEASE_BRANCH:-main}"

log()  { echo "release: $*"; }
warn() { echo "release: WARNING: $*" >&2; }
die()  { echo "release: ERROR: $*" >&2; exit 1; }

REHEARSE=false
DRY_RUN=false
DEV_BUMP=true
ASSUME_YES=false
REQUESTED_VERSION=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --rehearse)     REHEARSE=true; shift ;;
        --dry-run)      DRY_RUN=true; shift ;;
        --version)      [[ $# -ge 2 ]] || die "--version needs a value."; REQUESTED_VERSION="$2"; shift 2 ;;
        --version=*)    REQUESTED_VERSION="${1#*=}"; shift ;;
        --no-dev-bump)  DEV_BUMP=false; shift ;;
        -y|--yes)       ASSUME_YES=true; shift ;;
        -h|--help)      sed -n '10,54p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)              die "unknown argument '$1' (try --help)." ;;
    esac
done
if $REHEARSE && $DRY_RUN; then
    die "--rehearse and --dry-run are different runs — pass one of them."
fi

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# Prints MARKETING_VERSION, which every target and configuration must share.
current_version() {
    local versions
    versions="$(sed -nE 's/^[[:space:]]*MARKETING_VERSION = "?([^";]+)"?;$/\1/p' "$PROJECT_FILE" | sort -u)"
    [[ -n "$versions" && "$(wc -l <<<"$versions")" -eq 1 ]] \
        || die "MARKETING_VERSION is missing from the project, or differs between targets."
    echo "$versions"
}

# Writes MARKETING_VERSION everywhere it appears, and reads it back.
write_version() {
    sed -i '' -E "s/^([[:space:]]*MARKETING_VERSION = ).*;$/\\1\"$1\";/" "$PROJECT_FILE"
    [[ "$(current_version)" == "$1" ]] || die "the project did not take version $1."
}

# Increments the patch component: "0.1.0" -> "0.1.1".
next_patch() {
    local major minor patch
    IFS='.' read -r major minor patch <<< "${1%-dev}"
    echo "${major}.${minor}.$((patch + 1))"
}

# Prints the commit a tag names, locally or on the remote, or nothing.
tag_commit() {
    local commit
    commit="$(git -C "$ROOT" rev-parse -q --verify "refs/tags/$1^{commit}" 2>/dev/null || true)"
    if [[ -z "$commit" ]]; then
        # An annotated tag lists its object and, as `^{}`, the commit it names.
        commit="$(git -C "$ROOT" ls-remote --tags origin "refs/tags/$1" "refs/tags/$1^{}" 2>/dev/null \
            | awk -v tag="refs/tags/$1" '{sha[$2] = $1} END {print (sha[tag "^{}"] != "" ? sha[tag "^{}"] : sha[tag])}')"
    fi
    echo "$commit"
}

# Asks a yes/no question, defaulting to no. A missing terminal is an error, not
# a yes, unless --yes was passed.
confirm() {
    local reply
    if $ASSUME_YES; then
        log "--yes: $1 -> yes"
        return 0
    fi
    [[ -t 0 ]] || die "no terminal for the '$1' prompt — re-run interactively, or pass --yes."
    read -r -p "$1 [y/N]: " reply
    [[ "$reply" == "y" || "$reply" == "Y" ]]
}

# Prints the SDK version Package.resolved pins, or nothing while the project
# builds against the local development copy.
resolved_sdk_version() {
    [[ -f "$RESOLVED" ]] || return 0
    /usr/bin/python3 -I - "$RESOLVED" <<'PYTHON'
import json, sys
with open(sys.argv[1]) as file:
    pins = json.load(file).get("pins", [])
print(next((p["state"].get("version", "") for p in pins if p["identity"] == "tingra-plug-in-sdk"), ""))
PYTHON
}

# Prints the user-facing list of a changelog section: its first list, up to the
# blank line that separates it from the internal one.
release_notes() {
    awk -v heading="# $1" '
        index($0, heading " ") == 1 || $0 == heading { inside = 1; next }
        inside && /^# / { exit }
        inside && /^- / { print; printed = 1; next }
        inside && printed { exit }
    ' "$CHANGELOG"
}

# Reads a key from the bundle's Info.plist, or nothing.
info_value() {
    plutil -extract "${2//./\\.}" raw -o - "$1/Contents/Info.plist" 2>/dev/null || true
}

# Renders the cask with a version and a sha256, and reads both back.
render_cask() {
    local destination="$1"
    sed -E \
        -e "s/^  version \"[^\"]*\"/  version \"${VERSION}\"/" \
        -e "s/^  sha256 \"[^\"]*\"/  sha256 \"${SHA}\"/" \
        "$TEMPLATE" > "$destination"
    grep -q "^  version \"${VERSION}\"$" "$destination" || die "the rendered cask does not carry version ${VERSION}."
    grep -q "^  sha256 \"${SHA}\"$" "$destination" || die "the rendered cask does not carry the zip's sha256."
    ruby -c "$destination" >/dev/null || die "the rendered cask is not valid Ruby."
}

# Signs one path with the hardened runtime. A rehearsal signs ad hoc, which
# takes no timestamp.
sign() {
    if $REHEARSE; then
        codesign --force --options runtime --timestamp=none --sign - "$1"
    else
        codesign --force --options runtime --timestamp --sign "$TINGRA_SIGN_ID" "$1"
    fi
}

# Checks one path's signature is what notarization asks for. The identity is
# never printed, since its name carries the Team ID.
verify_signature() {
    local details
    codesign --verify --strict --deep "$1" || die "$(basename "$1")'s signature does not verify."
    details="$(codesign -dvv "$1" 2>&1)"
    grep -qE '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<<"$details" \
        || die "$(basename "$1") is not signed with the hardened runtime."
    if ! $REHEARSE; then
        grep -q '^Authority=Developer ID Application:' <<<"$details" \
            || die "$(basename "$1") is not signed by a Developer ID Application identity."
        grep -q '^Timestamp=' <<<"$details" || die "$(basename "$1")'s signature has no secure timestamp."
    fi
}

# Checks the bundle is what a release must be: the right plug-in, at the right
# version, for Apple silicon, with nothing of NDI's inside.
verify_contents() {
    local bundle="$1" binary="$1/Contents/MacOS/NetworkVideo" libraries load_commands kit
    [[ "$(info_value "$bundle" CFBundleIdentifier)" == "$BUNDLE_ID" ]] || die "the bundle's identifier is not ${BUNDLE_ID}."
    [[ "$(info_value "$bundle" com.moonwink.tingra.plug-in.id)" == "$BUNDLE_ID" ]] \
        || die "the bundle's plug-in id is not ${BUNDLE_ID}, so Tingra would refuse it."
    [[ "$(info_value "$bundle" CFBundleShortVersionString)" == "$VERSION" ]] \
        || die "the bundle carries version '$(info_value "$bundle" CFBundleShortVersionString)', not ${VERSION}."
    if [[ -n "$SDK_VERSION" ]]; then
        [[ "$(info_value "$bundle" com.moonwink.tingra.plug-in.kit-version)" == "$SDK_VERSION" ]] \
            || die "Info.plist names another plug-in kit version than the SDK it was built with, ${SDK_VERSION}."
    fi
    [[ "$(info_value "$bundle" LSMinimumSystemVersion)" == "15.0" ]] || die "the bundle's minimum macOS is not 15.0."
    cmp -s "${ROOT}/LICENSE" "${bundle}/Contents/Resources/LICENSE" || die "the bundle does not carry LICENSE."
    cmp -s "${ROOT}/NDI-TERMS.md" "${bundle}/Contents/Resources/NDI-TERMS.md" \
        || die "the bundle does not carry NDI-TERMS.md."

    [[ "$(lipo -archs "$binary")" == "arm64" ]] || die "the bundle is built for '$(lipo -archs "$binary")', not arm64."
    # Each tool's output is read whole before grep sees it: under pipefail a
    # grep that exits at its first match would look like a failed pipe.
    load_commands="$(otool -l "$binary")"
    if grep -q "sectname __llvm_prf_cnts" <<<"$load_commands"; then
        die "the bundle was built with coverage instrumentation."
    fi
    libraries="$(otool -L "$binary")"
    for kit in "${KITS[@]}"; do
        grep -q "@rpath/${kit}.framework/Versions/A/${kit} " <<<"$libraries" \
            || die "the bundle does not link ${kit} by the name Tingra loads it by."
    done
    if grep -qi "libndi" <<<"$libraries"; then
        die "the bundle links NDI's library; it must only load it at activation (Decision 58)."
    fi
    if [[ -n "$(find "$bundle" -iname '*libndi*')" ]]; then
        die "the bundle holds an NDI binary, which it must never ship (Decision 58)."
    fi
    # A public build must not carry a path from the Mac that built it.
    if grep -qF -- "$HOME/" <(strings -a "$binary"); then
        die "the binary carries a path from this Mac's home folder."
    fi
}

# ---------------------------------------------------------------------------
# 1. Preflight
# ---------------------------------------------------------------------------

for file in "$PROJECT_FILE" "$CHANGELOG" "$TEMPLATE" "$ZIP_README" "${ROOT}/LICENSE" "${ROOT}/NDI-TERMS.md"; do
    [[ -f "$file" ]] || die "not found: $file"
done
for tool in xcodebuild git ruby; do
    command -v "$tool" >/dev/null || die "${tool} is required."
done

SDK_VERSION="$(resolved_sdk_version)"
readonly SDK_VERSION

if ! $REHEARSE; then
    command -v gh >/dev/null || die "the GitHub CLI (gh) is required — 'brew install gh' then 'gh auth login'."
    gh auth status >/dev/null 2>&1 || die "gh is not authenticated — run 'gh auth login'."
    # Reading a public repo proves nothing about publishing to it, and a
    # refusal later would come after the release is already public.
    for repo in "$REPO" "$TAP_REPO"; do
        [[ "$(gh api "repos/${repo}" --jq .permissions.push 2>/dev/null)" == "true" ]] \
            || die "this GitHub account or token cannot write to ${repo}."
    done

    problems=()
    BRANCH="$(git -C "$ROOT" rev-parse --abbrev-ref HEAD)"
    [[ "$BRANCH" == "$RELEASE_BRANCH" ]] || problems+=("on branch '${BRANCH}', not '${RELEASE_BRANCH}'")
    [[ -z "$(git -C "$ROOT" status --porcelain)" ]] || problems+=("the working tree has uncommitted changes")
    git -C "$ROOT" fetch --quiet origin "$RELEASE_BRANCH" || die "could not fetch origin/${RELEASE_BRANCH}."
    behind="$(git -C "$ROOT" rev-list --count "HEAD..origin/${RELEASE_BRANCH}")"
    [[ "$behind" == "0" ]] || problems+=("${behind} commit(s) behind origin/${RELEASE_BRANCH}")
    # A release is built against the published SDK, never a local copy of it
    # (Decisions 28 and 29).
    [[ -n "$SDK_VERSION" ]] || problems+=("the project builds against the local development SDK, not the published one")
    for variable in TINGRA_SIGN_ID TINGRA_NOTARY_PROFILE; do
        [[ -n "${!variable:-}" ]] || problems+=("${variable} is not set")
    done
    for problem in "${problems[@]+"${problems[@]}"}"; do
        warn "$problem"
    done
    if [[ ${#problems[@]} -gt 0 ]] && ! $DRY_RUN; then
        die "fix the above before publishing. To try the build without credentials, run with --rehearse."
    fi
fi

# ---------------------------------------------------------------------------
# 2. Choose the version
# ---------------------------------------------------------------------------

CURRENT="$(current_version)"
DEFAULT="${CURRENT%-dev}"
if $REHEARSE; then
    # The tree is built as it is, so its own version is the only one there is.
    [[ -z "$REQUESTED_VERSION" ]] || die "--rehearse builds the project's own version; leave --version out."
    VERSION="$CURRENT"
else
    HEAD_COMMIT="$(git -C "$ROOT" rev-parse HEAD)"
    while existing="$(tag_commit "v${DEFAULT}")" && [[ -n "$existing" && "$existing" != "$HEAD_COMMIT" ]]; do
        DEFAULT="$(next_patch "$DEFAULT")"
    done
    if [[ -n "$REQUESTED_VERSION" ]]; then
        VERSION="$REQUESTED_VERSION"
    elif $DRY_RUN || $ASSUME_YES; then
        VERSION="$DEFAULT"
    else
        [[ -t 0 ]] || die "no terminal for the version prompt — pass --version <x.y.z>."
        read -r -p "Version [${DEFAULT}]: " reply
        VERSION="${reply:-$DEFAULT}"
    fi
    [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || die "version '${VERSION}' must be MAJOR.MINOR.PATCH with no suffix."
    tagged="$(tag_commit "v${VERSION}")"
    [[ -z "$tagged" || "$tagged" == "$HEAD_COMMIT" ]] \
        || die "tag v${VERSION} already names another commit — pick a version that has not shipped."
fi
readonly VERSION
readonly TAG="v${VERSION}"
readonly ZIP="${DIST}/Tingra-Network-Video-${VERSION}-arm64.zip"

# The notes come from the version's own section once it exists, else from Next.
if grep -qE "^# ${VERSION//./\\.} " "$CHANGELOG"; then
    CHANGELOG_READY=true
    NOTES="$(release_notes "$VERSION")"
else
    CHANGELOG_READY=false
    NOTES="$(release_notes "Next")"
fi
[[ -n "$NOTES" ]] || die "CHANGELOG.md has no user-facing entries for ${VERSION}."

echo
log "plan:"
echo "  version:   ${CURRENT}  ->  ${VERSION}"
echo "  SDK:       ${SDK_VERSION:-local development copy}"
echo "  artifact:  dist/$(basename "$ZIP")"
if $REHEARSE; then
    echo "  signing:   ad hoc"
    echo "  publish:   nothing"
else
    echo "  signing:   Developer ID Application, notarized"
    echo "  release:   ${TAG} on ${REPO}"
    echo "  cask:      ${TAP_REPO}, ${TAP_CASK}"
fi
echo "  notes:"
sed 's/^/    /' <<<"$NOTES"
echo

if $DRY_RUN; then
    log "dry run — nothing was changed."
    exit 0
fi
if ! $REHEARSE; then
    confirm "Build and publish Tingra Network Video ${VERSION}?" || die "aborted."
fi

# ---------------------------------------------------------------------------
# 3. The version and the changelog, committed but not pushed
# ---------------------------------------------------------------------------

if ! $REHEARSE; then
    [[ "$CURRENT" == "$VERSION" ]] || write_version "$VERSION"
    if ! $CHANGELOG_READY; then
        sed -i '' -E "s|^# Next\$|# ${VERSION} $(date '+%-m/%-d/%Y')|" "$CHANGELOG"
        [[ "$(release_notes "$VERSION")" == "$NOTES" ]] || die "CHANGELOG.md did not take the ${VERSION} heading."
    fi
    if [[ -n "$(git -C "$ROOT" status --porcelain)" ]]; then
        git -C "$ROOT" add "$PROJECT_FILE" "$CHANGELOG"
        git -C "$ROOT" commit -q -m "Tingra Network Video ${VERSION}"
        log "committed ${VERSION}; nothing is pushed yet."
    fi
fi

# ---------------------------------------------------------------------------
# 4. Test, build, sign, verify
# ---------------------------------------------------------------------------

readonly XCODEBUILD=(xcodebuild -quiet -project "$PROJECT" -scheme NetworkVideo
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED_DATA")
log "running the tests…"
"${XCODEBUILD[@]}" test || die "the tests did not pass; nothing was published."

log "building the Release bundle…"
# The scheme gathers coverage for its tests, which a release must not carry.
"${XCODEBUILD[@]}" build -configuration Release CLANG_COVERAGE_MAPPING=NO
readonly BUILT="${DERIVED_DATA}/Build/Products/Release/${BUNDLE_NAME}"
[[ -d "$BUILT" ]] || die "the build produced no ${BUNDLE_NAME}."

rm -rf "$DIST"
readonly STAGE="${DIST}/stage"
readonly BUNDLE="${STAGE}/${BUNDLE_NAME}"
mkdir -p "$STAGE"
ditto --norsrc "$BUILT" "$BUNDLE"
cp "$ZIP_README" "${STAGE}/README.txt"
cp "${ROOT}/LICENSE" "${STAGE}/LICENSE"
cp "${ROOT}/NDI-TERMS.md" "${STAGE}/NDI-TERMS.md"

# Inside out, so the bundle seals the signed copies of the kits Xcode embeds.
# Tingra never loads those copies (its Decision 51), but notarization checks
# every binary in the bundle.
for kit in "${KITS[@]}"; do
    [[ -d "${BUNDLE}/Contents/Frameworks/${kit}.framework" ]] || continue
    sign "${BUNDLE}/Contents/Frameworks/${kit}.framework/Versions/A"
    verify_signature "${BUNDLE}/Contents/Frameworks/${kit}.framework/Versions/A"
done
sign "$BUNDLE"
verify_signature "$BUNDLE"
verify_contents "$BUNDLE"
log "the bundle is signed and verified."

# ---------------------------------------------------------------------------
# 5. Notarize, staple, zip
# ---------------------------------------------------------------------------

if ! $REHEARSE; then
    log "notarizing…"
    submission="${DIST}/submission.zip"
    ditto -c -k --norsrc --keepParent "$BUNDLE" "$submission"
    notary_auth=(--keychain-profile "$TINGRA_NOTARY_PROFILE")
    [[ -z "${TINGRA_NOTARY_KEYCHAIN:-}" ]] || notary_auth+=(--keychain "$TINGRA_NOTARY_KEYCHAIN")
    output="$(xcrun notarytool submit "$submission" "${notary_auth[@]}" --wait 2>&1)" \
        || { echo "$output" >&2; die "notarytool could not submit the bundle."; }
    echo "$output"
    grep -qE '^ +status: Accepted$' <<<"$output" || die "Apple did not accept the bundle; read why with \
'xcrun notarytool log <id> --keychain-profile <profile>'."
    rm -f "$submission"
    # Stapled, so Tingra can check the bundle on a Mac with no internet.
    xcrun stapler staple "$BUNDLE"
fi

# --norsrc keeps extended attributes out: as `._` files they would break the
# bundle's seal once extracted.
( cd "$STAGE" && ditto -c -k --norsrc . "$ZIP" )

# What a user gets, read back from the zip.
readonly EXTRACTED="${DIST}/extracted"
mkdir -p "$EXTRACTED"
ditto -x -k "$ZIP" "$EXTRACTED"
[[ "$(ls "$EXTRACTED")" == "$(printf 'LICENSE\nNDI-TERMS.md\n%s\nREADME.txt' "$BUNDLE_NAME")" ]] \
    || die "the zip holds something other than the bundle, README.txt, LICENSE, and NDI-TERMS.md: $(ls "$EXTRACTED" | tr '\n' ' ')"
verify_signature "${EXTRACTED}/${BUNDLE_NAME}"
verify_contents "${EXTRACTED}/${BUNDLE_NAME}"
if ! $REHEARSE; then
    xcrun stapler validate "${EXTRACTED}/${BUNDLE_NAME}" >/dev/null || die "the zipped bundle carries no valid staple."
    # The requirement Tingra's loader holds a downloaded bundle to.
    codesign --verify --strict -R="notarized" "${EXTRACTED}/${BUNDLE_NAME}" \
        || die "the zipped bundle does not count as notarized, so Tingra would refuse it."
fi
rm -rf "$EXTRACTED"

SHA="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
readonly SHA
render_cask "${DIST}/$(basename "$TEMPLATE")"
log "wrote dist/$(basename "$ZIP")"
echo "  sha256: ${SHA}"

if $REHEARSE; then
    echo
    log "rehearsal done — nothing was committed, pushed, or published."
    echo "  bundle: dist/stage/${BUNDLE_NAME}"
    echo "  cask:   dist/$(basename "$TEMPLATE")"
    warn "this build is signed ad hoc and is not notarized — do not publish it."
    exit 0
fi

# ---------------------------------------------------------------------------
# 6. Push, tag, release
# ---------------------------------------------------------------------------

git -C "$ROOT" push -q origin "$BRANCH"
git -C "$ROOT" rev-parse -q --verify "refs/tags/${TAG}" >/dev/null || git -C "$ROOT" tag "$TAG"
git -C "$ROOT" push -q origin "refs/tags/${TAG}"
log "pushed ${BRANCH} and ${TAG}."

readonly INSTALL_COMMAND="brew install --cask ${TAP_REPO%/*}/${TAP_REPO#*homebrew-}/tingra-network-video"
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
    log "release ${TAG} exists — replacing its zip."
    gh release upload "$TAG" "$ZIP" --repo "$REPO" --clobber
else
    gh release create "$TAG" "$ZIP" --repo "$REPO" --verify-tag --title "Tingra Network Video ${VERSION}" \
        --notes "${NOTES}

Install with \`${INSTALL_COMMAND}\`, which also installs NDI's runtime, or download the zip and follow its README. \
For Apple silicon Macs with macOS 15 or later.

NDI® is a registered trademark of Vizrt NDI AB. Tingra Network Video is not affiliated with, sponsored by, or \
tested by Vizrt NDI AB."
fi

# ---------------------------------------------------------------------------
# 7. The tap
# ---------------------------------------------------------------------------

TAP_CLONE="$(mktemp -d)"
trap 'rm -rf "$TAP_CLONE"' EXIT
gh repo clone "$TAP_REPO" "$TAP_CLONE" -- --depth 1 >/dev/null 2>&1 || die "could not clone the tap ${TAP_REPO}."
mkdir -p "${TAP_CLONE}/$(dirname "$TAP_CASK")"
cp "${DIST}/$(basename "$TEMPLATE")" "${TAP_CLONE}/${TAP_CASK}"
if [[ -z "$(git -C "$TAP_CLONE" status --porcelain)" ]]; then
    log "the tap already has this cask."
else
    # The clone has no identity of its own, so it borrows this repo's.
    AUTHOR_NAME="$(git -C "$ROOT" config user.name || true)"
    AUTHOR_EMAIL="$(git -C "$ROOT" config user.email || true)"
    [[ -n "$AUTHOR_NAME" && -n "$AUTHOR_EMAIL" ]] \
        || die "git user.name or user.email is unset — set both and run this again; it resumes."
    git -C "$TAP_CLONE" add "$TAP_CASK"
    git -C "$TAP_CLONE" -c user.name="$AUTHOR_NAME" -c user.email="$AUTHOR_EMAIL" \
        commit -q -m "tingra-network-video ${VERSION}"
    git -C "$TAP_CLONE" push -q
    log "pushed the cask to ${TAP_REPO}."
fi

# ---------------------------------------------------------------------------
# 8. Reopen the branch on the next -dev version
# ---------------------------------------------------------------------------

if $DEV_BUMP; then
    DEV_VERSION="$(next_patch "$VERSION")-dev"
    if confirm "Reopen ${BRANCH} on ${DEV_VERSION}?"; then
        write_version "$DEV_VERSION"
        git -C "$ROOT" add "$PROJECT_FILE"
        git -C "$ROOT" commit -q -m "Bumped Tingra Network Video to ${DEV_VERSION}."
        git -C "$ROOT" push -q origin "$BRANCH"
        log "${BRANCH} is now on ${DEV_VERSION}."
    fi
fi

echo
log "released Tingra Network Video ${VERSION}."
echo "  install: ${INSTALL_COMMAND}"
