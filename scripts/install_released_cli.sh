#!/usr/bin/env bash
# Installs released Shorebird CLI <version> (1.6.146 or v1.6.146) in <dir> as
# an install has it: its tag's commit on a local stable branch tracking
# origin/stable. Older CLIs read their version and check for updates through
# that branch, failing on a detached HEAD or a branch with no upstream.
# scripts/patch_e2e.dart --cli does the same.
#
# Usage: scripts/install_released_cli.sh <version> <dir>
set -euo pipefail

if [[ $# -ne 2 || ! "$1" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Usage: $0 <version, e.g. 1.6.146> <dir>" >&2
  exit 64
fi
tag="v${1#v}"
dir="$2"

git clone --depth 1 --branch "$tag" https://github.com/shorebirdtech/shorebird.git "$dir"
git -C "$dir" remote set-branches origin stable
git -C "$dir" fetch --depth 1 origin stable
git -C "$dir" checkout -b stable --no-track
git -C "$dir" branch --set-upstream-to=origin/stable
