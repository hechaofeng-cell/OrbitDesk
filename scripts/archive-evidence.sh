#!/usr/bin/env bash
set -euo pipefail
umask 077
[[ $# == 1 && "$1" == /* ]] || { echo "Provide a new absolute directory outside the repository" >&2; exit 2; }
cd "$(dirname "$0")/.."
root=$(pwd -P)
[[ -z "$(git status --porcelain)" && "$(git rev-parse HEAD)" == "$(git rev-parse refs/heads/main)" ]] || { echo "Use a clean checkout of main" >&2; exit 1; }
dest="$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")"
[[ "$dest" != "$root"/* ]] || exit 2
mkdir "$dest"
git bundle create "$dest/history.bundle" refs/heads/main --tags
git bundle verify "$dest/history.bundle"
git log HEAD --format='%H %T %aI %s' > "$dest/history.txt"
git archive --format=zip --output="$dest/source.zip" HEAD
git rev-parse HEAD > "$dest/commit.txt"
cp LICENSE BRAND.md THIRD_PARTY_NOTICES.txt "$dest/"
cd "$dest"
shasum -a 256 ./* > SHA256SUMS
shasum -a 256 -c SHA256SUMS
