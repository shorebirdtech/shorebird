#!/bin/bash

# cspell:words cmdline sdkmanager Seekable

# Installs Android SDK packages, with an sdkmanager that checks its downloads.
#
# WORKAROUND: the sdkmanager on the runner images (cmdline-tools 20.0) takes a
# connection that closes early for a finished download. It checks neither the
# size nor the checksum, then fails with "Error reading Zip content from a
# SeekableByteChannel", which has failed CI jobs that tested nothing.
# cmdline-tools 24.0's sdkmanager hands the work to Google's "Android CLI",
# which compares each download with its SHA-1, so this puts 24.0 in place of
# the image's, where later steps (android-emulator-runner) use it too. 24.0
# ships only a launcher as bin/android, which downloads whatever Android CLI is
# latest on first use, so a pinned one replaces the launcher.
#
# Remove the replacement once the runner image's sdkmanager is this version or
# newer: the script then does nothing for it, and says so in a notice.
#
# Gradle has its own copy of the old downloader, so a package a build needs
# has to be installed here first (no_android_sdk_downloads.sh checks).
#
# Usage: ./install_android_sdk_packages.sh <package> [package...]
# e.g. ./install_android_sdk_packages.sh "ndk;28.2.13676358" "cmake;3.22.1"

set -euo pipefail

if [[ -z "${ANDROID_HOME:-}" ]]; then
    echo "❌ ANDROID_HOME is not set."
    exit 1
fi
if [[ $# -eq 0 ]]; then
    echo "❌ Usage: $0 <package> [package...]"
    exit 1
fi

tools_major=24
tools_url="https://dl.google.com/android/repository/commandlinetools-linux-17093898_latest.zip"
tools_sha256="c71a5ad028f8cd0ed744b0876beb0007f93d082a7ba3e215685bb2b6420da9d3"
cli_version="1.1.17205650"
cli_url="https://dl.google.com/android/cli/$cli_version/linux_x86_64/android-cli"
cli_sha256="b212fd14721f4d8eb384da72901230546bc67277a211eb1f41ef32f964896981"
tools="$ANDROID_HOME/cmdline-tools/latest"

# download <url> <sha256> <file>
download() {
    # curl fails on a short or stalled download, and --retry starts it again.
    curl --fail --silent --show-error --location \
        --retry 4 --retry-all-errors --connect-timeout 20 --max-time 120 \
        --speed-limit 100000 --speed-time 30 \
        --output "$3" "$1"
    echo "$2  $3" | sha256sum --check --quiet
}

installed_major=$(sed -n 's/^Pkg\.Revision *= *\([0-9]*\).*/\1/p' \
    "$tools/source.properties" 2>/dev/null || true)
if [[ "${installed_major:-0}" -ge "$tools_major" ]]; then
    if [[ ! -f "$tools/.installed-by-shorebird-ci" ]]; then
        echo "::notice::The runner image has cmdline-tools $installed_major, so the workaround in $0 can go."
    fi
else
    echo "Replacing cmdline-tools ${installed_major:-(none)} with $tools_major"
    scratch=$(mktemp -d "$ANDROID_HOME/.cmdline-tools.XXXXXX")
    trap 'rm -rf "$scratch"' EXIT
    download "$tools_url" "$tools_sha256" "$scratch/tools.zip"
    unzip -q "$scratch/tools.zip" -d "$scratch"
    download "$cli_url" "$cli_sha256" "$scratch/cmdline-tools/bin/android"
    touch "$scratch/cmdline-tools/.installed-by-shorebird-ci"
    mkdir -p "$(dirname "$tools")"
    rm -rf "$tools"
    mv "$scratch/cmdline-tools" "$tools"
fi

# sdkmanager exits 0 for a package it can't find, so what counts as installed
# is the package.xml it writes, at the path the package's id names.
missing=()
find_missing() {
    missing=()
    local package
    for package in "$@"; do
        if [[ ! -f "$ANDROID_HOME/${package//;//}/package.xml" ]]; then
            missing+=("$package")
        fi
    done
}

attempts=3
for attempt in $(seq 1 "$attempts"); do
    find_missing "$@"
    if [[ ${#missing[@]} -eq 0 ]]; then
        echo "✅ Installed: $*"
        exit 0
    fi
    # The slowest of 235 successful installs took 207 seconds.
    timeout --kill-after=10s 5m \
        "$tools/bin/sdkmanager" --install "${missing[@]}" </dev/null ||
        echo "⚠️ sdkmanager exited $? (attempt $attempt of $attempts)."
done

find_missing "$@"
if [[ ${#missing[@]} -gt 0 ]]; then
    echo "❌ Could not install ${missing[*]} after $attempts attempts."
    exit 1
fi
echo "✅ Installed: $*"
