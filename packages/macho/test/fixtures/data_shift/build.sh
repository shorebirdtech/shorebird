#!/bin/bash
# Builds the data_shift fixtures: one Swift program for iOS arm64, linked
# with 16 or 32 bytes of padding ahead of each data section.
#
#   base     PAD=16
#   shifted  PAD=32: the same code, every data address 16 bytes later
#   changed  PAD=16, built with -D CHANGED: one constant differs
#
# Run from this directory on a Mac with Xcode; commit the outputs.
set -euo pipefail
cd "$(dirname "$0")"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
target=arm64-apple-ios17.0
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

build() { # <name> <pad> [swiftc flags...]
  local name=$1 pad=$2
  shift 2
  xcrun clang -target $target -isysroot "$sdk" -O2 -DPAD="$pad" \
    -c pad.c -o "$tmp/pad.o"
  xcrun swiftc -target $target -sdk "$sdk" -O -parse-as-library "$@" \
    -c main.swift -o "$tmp/main.o"
  # pad.o goes first so its sections precede the Swift ones.
  xcrun swiftc -target $target -sdk "$sdk" "$tmp/pad.o" "$tmp/main.o" \
    -o "$name" -Xlinker -x
}

build base 16
build shifted 32
build changed 16 -D CHANGED
