#!/bin/bash
# A proposal job's version (AGENTS.md, "Versions"): the committed one, which
# is the next release's (the first Info.plist's CFBundleShortVersionString,
# kept the same as MODULE.bazel's module() and every other place by
# tools/ci/bump_version.swift, which CI's --check holds), MAJOR.MINOR.N with
# N from 1. The release's tag is cut at the commit its run built, so the
# tag's MODULE.bazel says the release's version. It fails, before anything
# is built, when that version is already taken at another commit: a tag
# v<version>, or a published release (pre-releases too). The next release
# moves the version on first, in a commit of its own (bump_version.swift
# <next>). A draft of the version at another commit (an earlier proposal
# never published) is fine: the proposal's draft replaces it
# (draft_release.sh). The same commit proposed again, or a published
# release's own job, keeps its version.
#
#   tools/ci/version_from_tags.sh <Info.plist>…
#
# From the job's environment: GH_TOKEN, the job's (drafts are listed only
# with `contents: write`), GITHUB_REPOSITORY and GITHUB_SHA. bash, awk and
# gh (gh_ready.sh, beside this file).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
fail() { echo "version_from_tags: $*" >&2; exit 1; }

[ $# -ge 1 ] || fail "usage: tools/ci/version_from_tags.sh <Info.plist>…"
repo="${GITHUB_REPOSITORY:?}"
commit="${GITHUB_SHA:?}"
: "${GH_TOKEN:?GH_TOKEN, the job token with contents: write}"
for plist in "$@"; do
  [ -f "$plist" ] || fail "no such file: $plist"
  grep -q '<key>CFBundleShortVersionString</key>' "$plist" || fail "$plist is no XML Info.plist with a CFBundleShortVersionString"
done

# An Info.plist's CFBundleShortVersionString: the first <string> after its
# key, on the key's line or a later one. Given a version: the file, with
# that string made the version and the rest as it was.
plist_version() {
  awk -v version="${2:-}" '
    BEGIN { key = "<key>CFBundleShortVersionString</key>" }
    !found && (at = index($0, key)) { found = 1; head = substr($0, 1, at + length(key) - 1); $0 = substr($0, at + length(key)) }
    found && !done && match($0, /<string>[^<]*<\/string>/) {
      done = 1
      if (version == "") { print substr($0, RSTART + 8, RLENGTH - 17); exit }
      $0 = substr($0, 1, RSTART - 1) "<string>" version "</string>" substr($0, RSTART + RLENGTH)
    }
    version != "" { print head $0; head = "" }
    END { exit done ? 0 : 1 }' "$1"
}

committed="$(plist_version "$1")" || fail "$1's CFBundleShortVersionString has no <string>"
printf '%s' "$committed" | grep -q -E '^[0-9]+\.[0-9]+\.[1-9][0-9]*$' ||
  fail "$1's CFBundleShortVersionString, \"$committed\", is not MAJOR.MINOR.N with N from 1 (the next release's: swift tools/ci/bump_version.swift <version>)"
version="$committed"
tag="v$version"

# shellcheck source=tools/ci/gh_ready.sh
. "$ROOT/tools/ci/gh_ready.sh"
# Apart, so a failed API call fails the script (set -e on a bare
# assignment): the version's tag's commit, and its releases' commits and
# whether each is a draft.
tagged="$(gh api --paginate "repos/$repo/tags?per_page=100" --jq ".[] | select(.name == \"$tag\") | .commit.sha")"
released="$(gh api --paginate "repos/$repo/releases?per_page=100" --jq ".[] | select(.tag_name == \"$tag\" and .draft == false) | .target_commitish")"
for taken in $tagged $released; do
  [ "$taken" = "$commit" ] ||
    fail "$tag is already taken at $taken, not this commit ($commit): move the version on first, in a commit of its own (swift tools/ci/bump_version.swift <next>)"
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
for plist in "$@"; do
  plist_version "$plist" "$version" > "$work/stamped" || fail "$plist's CFBundleShortVersionString was not stamped"
  cat "$work/stamped" > "$plist"
done
echo "version_from_tags: $version, the committed version, for $commit: stamped into $*"
