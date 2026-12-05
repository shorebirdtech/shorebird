#!/usr/bin/env bash
#
# Tests bin/flutter and bin/dart (bin/internal/flutter_shim.sh): which Flutter
# they run. Each case copies the shims into a throwaway Shorebird install,
# beside a fake `shorebird` that prints the Flutter directory it was asked
# for, with fake Flutters that print what ran them. No network, no real
# Flutter. flutter_shim_pin_test.dart (shorebird_cli) checks the pin is read
# as the CLI reads it.
#
# Usage: tool/flutter_shim_test.sh
set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp_root="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$tmp_root"' EXIT

# Only what the shims use, so no real flutter or dart on this machine is
# found.
system_path=/usr/bin:/bin
# What the shims read or set, from whatever ran this.
unset FLUTTER_ROOT FLUTTER_STORAGE_BASE_URL SHOREBIRD_DOWNLOAD_URL \
  SHOREBIRD_FLUTTER_SHIM_GUARD

failures=0
fail() {
  echo "  ❌ $*"
  failures=$((failures + 1))
}

# A fake Flutter SDK at $1 ([version] in its version file, or none) whose
# flutter and dart print "<label> <name> <args>" and the environment the
# shims set.
fake_flutter() {
  local root="$1" label="$2" version="${3:-}"
  mkdir -p "$root/bin" "$root/packages/flutter_tools"
  [[ -n "$version" ]] && echo "$version" > "$root/version"
  local name
  for name in flutter dart; do
    cat > "$root/bin/$name" <<EOF
#!/bin/sh
echo "$label $name \$*"
echo "FLUTTER_ROOT=\${FLUTTER_ROOT:-}"
echo "FLUTTER_STORAGE_BASE_URL=\${FLUTTER_STORAGE_BASE_URL:-}"
echo "GUARD=\${SHOREBIRD_FLUTTER_SHIM_GUARD:-}"
EOF
    chmod +x "$root/bin/$name"
  done
}

# A fresh Shorebird install at $sb (bin/flutter, bin/dart and what they
# source, from this checkout) whose `shorebird` logs its arguments, working
# directory and guard to $sb/shorebird.log, then prints $pinned_flutter.
# Neither its default Flutter nor anything else is installed. Also a project
# directory, $project, with no shorebird.yaml, and the working directory.
new_install() {
  local case_dir
  case_dir="$(mktemp -d "$tmp_root/case.XXXXXX")"
  sb="$case_dir/shorebird"
  mkdir -p "$sb/bin/internal"
  cp "$repo_root/bin/flutter" "$repo_root/bin/dart" "$sb/bin/"
  cp "$repo_root/bin/internal/flutter_shim.sh" "$sb/bin/internal/"
  echo "default-revision" > "$sb/bin/internal/flutter.version"
  pinned_flutter="$case_dir/pinned"
  fake_flutter "$pinned_flutter" pinned
  cat > "$sb/bin/shorebird" <<EOF
#!/bin/sh
echo "\$* in \$(pwd -P) guard=\${SHOREBIRD_FLUTTER_SHIM_GUARD:-}" >> "$sb/shorebird.log"
echo "Setting up..." >&2
echo "$pinned_flutter"
EOF
  chmod +x "$sb/bin/shorebird"
  default_flutter="$sb/bin/cache/flutter/default-revision"
  other="$case_dir/other"
  project="$case_dir/project"
  mkdir -p "$project"
  cd "$project" || exit 1
}

install_default() {
  fake_flutter "$default_flutter" default
}

# Runs `$1 [args]` (a path), keeping stdout, stderr and the exit code.
run() {
  local exe="$1"
  shift
  "$exe" "$@" > "$tmp_root/out" 2> "$tmp_root/err"
  code=$?
  out="$(cat "$tmp_root/out")"
  err="$(cat "$tmp_root/err")"
}

expect_ran() {
  local first_line
  first_line="$(head -n 1 <<< "$out")"
  [[ "$first_line" == "$1" ]] || fail "ran '$first_line', expected '$1' (stderr: $err)"
}

expect_env() {
  grep -qxF "$1" <<< "$out" || fail "expected $1, got: $(tail -n 3 <<< "$out" | tr '\n' ' ')"
}

expect_no_cli() {
  [[ ! -e "$sb/shorebird.log" ]] || fail "ran shorebird: $(cat "$sb/shorebird.log")"
}

# The warning for the Flutter at $1 ($2), saying to do $3, with Shorebird's
# default Flutter at [$4] (unnamed when not given).
expect_warning_advice() {
  local path="$1" version="$2" advice="$3" default="${4:-}"
  # Only a release (X.Y.Z) gets a major.minor to pin.
  local pin=flutter_version
  [[ "$version" =~ ^([0-9]+\.[0-9]+)\.[0-9]+$ ]] && pin="flutter_version: ${BASH_REMATCH[1]}"
  local expected="shorebird: you no longer need to install Flutter separately. Shorebird can install Flutter and keep each project on the version it pins. This run used the Flutter at $path ($version) because it's also on your PATH, but shorebird release builds with Shorebird's Flutter${default:+ $default}, so the two can differ. To use one Flutter for both: add $pin to shorebird.yaml, or $advice. https://docs.shorebird.dev/flutter-version"
  [[ "$err" == "$expected" ]] || fail "stderr isn't the warning: $err"
}

# The warning for the Flutter at $1 ($2) on PATH in $3, with Shorebird's
# default Flutter at [$4].
expect_warning() {
  expect_warning_advice "$1" "$2" "remove $3 from your PATH (or uninstall it)" "${4:-}"
}

expect_quiet() {
  [[ -z "$err" ]] || fail "printed to stderr: $err"
}

case_pin() {
  new_install
  echo "flutter_version: 3.38 # pinned" > "$project/shorebird.yaml"
  fake_flutter "$other" other 3.50.0
  mkdir -p "$project/lib"
  cd "$project/lib" || return
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" --version
  expect_ran "pinned flutter --version"
  [[ "$code" == 0 ]] || fail "exited $code"
  [[ "$(cat "$sb/shorebird.log")" == "flutter path --install in $project/lib guard=$sb/bin" ]] ||
    fail "ran shorebird as: $(cat "$sb/shorebird.log")"
  expect_env "FLUTTER_ROOT=$pinned_flutter"
  expect_env "FLUTTER_STORAGE_BASE_URL=https://download.shorebird.dev"
  expect_env "GUARD="
  [[ "$err" == "Setting up..." ]] || fail "stderr: $err"
}

case_pin_dart() {
  new_install
  echo "flutter_version: 3.38" > "$project/shorebird.yaml"
  PATH="$sb/bin:$system_path" SHOREBIRD_DOWNLOAD_URL="http://mirror.example/" \
    run "$sb/bin/dart" run x
  expect_ran "pinned dart run x"
  expect_env "FLUTTER_STORAGE_BASE_URL=http://mirror.example"
}

case_pin_cli_fails() {
  new_install
  echo "flutter_version: stable" > "$project/shorebird.yaml"
  printf '#!/bin/sh\necho "bad pin" >&2\nexit 78\n' > "$sb/bin/shorebird"
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" --version
  [[ "$code" == 78 ]] || fail "exited $code, not the CLI's 78"
  [[ -z "$out" ]] || fail "ran something: $out"
  [[ "$err" == "bad pin" ]] || fail "stderr: $err"
}

# A flutter_version the line doesn't match goes to the CLI, which says what's
# wrong, rather than running another Flutter.
case_pin_unreadable_form() {
  new_install
  printf 'flutter_version:\n  3.38\n' > "$project/shorebird.yaml"
  fake_flutter "$other" other 3.50.0
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" --version
  expect_ran "pinned flutter --version"
  [[ -e "$sb/shorebird.log" ]] || fail "didn't run shorebird"
}

# A flutter_version with no value is no pin, as it is to the CLI: the other
# Flutter runs, with no CLI.
case_empty_pin() {
  local text
  for text in 'app_id: x\nflutter_version:\n' 'flutter_version: # TODO\n' \
    'flutter_version:\r\napp_id: x\r\n'; do
    new_install
    # shellcheck disable=SC2059 # The text's escapes are the point.
    printf "$text" > "$project/shorebird.yaml"
    fake_flutter "$other" other 3.50.0
    PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" --version
    echo "  $text:"
    expect_ran "other flutter --version"
    expect_no_cli
    expect_warning "$other/bin/flutter" 3.50.0 "$other/bin"
  done
}

# A carriage return alone ends a line, as it does to the CLI.
case_pin_cr_only() {
  new_install
  printf 'app_id: x\rflutter_version: 3.38\r' > "$project/shorebird.yaml"
  fake_flutter "$other" other 3.50.0
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" --version
  expect_ran "pinned flutter --version"
}

# The nearest shorebird.yaml decides, pinned or not.
case_nearest_unpinned() {
  new_install
  echo "flutter_version: 3.38" > "$project/shorebird.yaml"
  mkdir -p "$project/app"
  echo "app_id: x" > "$project/app/shorebird.yaml"
  install_default
  cd "$project/app" || return
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" --version
  expect_ran "default flutter --version"
  expect_no_cli
}

case_nearest_pinned() {
  new_install
  echo "flutter_version: 3.41" > "$project/shorebird.yaml"
  mkdir -p "$project/app"
  echo "flutter_version: 3.38" > "$project/app/shorebird.yaml"
  cd "$project/app" || return
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" --version
  expect_ran "pinned flutter --version"
}

case_other() {
  new_install
  fake_flutter "$other" other 3.50.0
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" --version
  expect_ran "other flutter --version"
  expect_no_cli
  expect_env "FLUTTER_ROOT=$other"
  expect_env "FLUTTER_STORAGE_BASE_URL="
  expect_env "GUARD="
  expect_warning "$other/bin/flutter" 3.50.0 "$other/bin"
}

# With Shorebird's default Flutter installed, the warning names its version,
# read from its version file.
case_other_default_installed() {
  new_install
  fake_flutter "$default_flutter" default 3.47.7
  fake_flutter "$other" other 3.38.5
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" --version
  expect_ran "other flutter --version"
  expect_no_cli
  expect_warning "$other/bin/flutter" 3.38.5 "$other/bin" 3.47.7
}

# The version from bin/cache/flutter.version.json when there is no version
# file, and the PATH entry the warning names when it's a symlink.
case_other_version_json() {
  new_install
  fake_flutter "$other" other
  mkdir -p "$other/bin/cache"
  printf '{\n  "frameworkVersion": "3.49.1",\n  "channel": "stable"\n}\n' \
    > "$other/bin/cache/flutter.version.json"
  ln -s "$other/bin" "$tmp_root/linked-bin-$$"
  PATH="$sb/bin:$tmp_root/linked-bin-$$:$system_path" run "$sb/bin/dart" --version
  rm "$tmp_root/linked-bin-$$"
  expect_ran "other dart --version"
  expect_env "FLUTTER_ROOT=$other"
  expect_warning "$tmp_root/linked-bin-$$/dart" 3.49.1 "$tmp_root/linked-bin-$$"
}

# flutter.version.json on one line, as any JSON encoder might write it.
case_other_version_json_one_line() {
  new_install
  fake_flutter "$other" other
  mkdir -p "$other/bin/cache"
  printf '{"channel":"stable","frameworkVersion":"3.49.1"}' \
    > "$other/bin/cache/flutter.version.json"
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" --version
  expect_ran "other flutter --version"
  expect_warning "$other/bin/flutter" 3.49.1 "$other/bin"
}

# An untagged clone (0.0.0-unknown) or a pre-release names no major.minor
# worth pinning, so the warning gives the key alone.
case_other_not_release() {
  local version
  for version in 0.0.0-unknown 3.50.0-1.0.pre-289; do
    new_install
    fake_flutter "$other" other "$version"
    PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" --version
    echo "  $version:"
    expect_ran "other flutter --version"
    expect_warning "$other/bin/flutter" "$version" "$other/bin"
  done
}

# A flutter linked into a shared directory (Homebrew's /opt/homebrew/bin):
# the warning says to uninstall the SDK it names, not to take the shared
# directory off PATH.
case_other_symlinked() {
  new_install
  fake_flutter "$other" other 3.50.0
  local shared="$tmp_root/shared-$$"
  mkdir -p "$shared"
  ln -s "$other/bin/flutter" "$shared/flutter"
  PATH="$sb/bin:$shared:$system_path" run "$sb/bin/flutter" --version
  rm -rf "$shared"
  expect_ran "other flutter --version"
  expect_env "FLUTTER_ROOT=$other"
  expect_warning_advice "$other" 3.50.0 "uninstall it"
}

# An empty PATH entry, trailing, leading or in the middle, is the working
# directory.
case_empty_path_entry() {
  local form path
  for form in trailing leading middle; do
    new_install
    fake_flutter "$other" other 3.50.0
    cd "$other/bin" || return
    case $form in
      trailing) path="$sb/bin:$system_path:" ;;
      leading) path=":$sb/bin:$system_path" ;;
      middle) path="$sb/bin::$system_path" ;;
    esac
    PATH="$path" run "$sb/bin/flutter" --version
    echo "  $form:"
    expect_ran "other flutter --version"
    expect_no_cli
  done
}

# A Dart SDK that isn't Flutter's: no warning about Flutter, no FLUTTER_ROOT.
case_other_dart_sdk() {
  new_install
  mkdir -p "$other/bin"
  # shellcheck disable=SC2016 # Expanded by the fake dart.
  printf '#!/bin/sh\necho "plain dart $*"\necho "FLUTTER_ROOT=${FLUTTER_ROOT:-}"\n' > "$other/bin/dart"
  chmod +x "$other/bin/dart"
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/dart" --version
  expect_ran "plain dart --version"
  expect_env "FLUTTER_ROOT="
  expect_quiet
}

case_once_a_day() {
  new_install
  fake_flutter "$other" other 3.50.0
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" --version
  [[ -n "$err" ]] || fail "didn't warn the first time"
  [[ -f "$sb/bin/cache/flutter_shim_warning.stamp" ]] || fail "wrote no stamp"
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/dart" --version
  expect_ran "other dart --version"
  expect_quiet
  # A day later.
  touch -t "$(date -v-2d +%Y%m%d%H%M 2>/dev/null || date -d '2 days ago' +%Y%m%d%H%M)" \
    "$sb/bin/cache/flutter_shim_warning.stamp"
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" --version
  expect_warning "$other/bin/flutter" 3.50.0 "$other/bin"
}

case_machine() {
  local args
  for args in "run --machine" "--verbose daemon" "attach --machine"; do
    new_install
    fake_flutter "$other" other 3.50.0
    # shellcheck disable=SC2086 # Split into arguments.
    PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" $args
    echo "  flutter $args:"
    expect_ran "other flutter $args"
    expect_quiet
    [[ ! -e "$sb/bin/cache/flutter_shim_warning.stamp" ]] || fail "wrote the stamp"
  done
}

case_default_installed() {
  new_install
  install_default
  PATH="$sb/bin:$system_path" SHOREBIRD_DOWNLOAD_URL="" run "$sb/bin/flutter" doctor
  expect_ran "default flutter doctor"
  expect_no_cli
  expect_env "FLUTTER_ROOT=$default_flutter"
  expect_env "FLUTTER_STORAGE_BASE_URL=https://download.shorebird.dev"
  expect_quiet
}

case_default_not_installed() {
  new_install
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" doctor
  expect_ran "pinned flutter doctor"
  [[ "$(cat "$sb/shorebird.log")" == "flutter path --install in $project guard=$sb/bin" ]] ||
    fail "ran shorebird as: $(cat "$sb/shorebird.log")"
}

# Our bin reached through a symlinked PATH entry, a symlink to the shim
# itself, and a duplicate entry: all skipped, so the default runs.
case_own_dir_skipped() {
  new_install
  install_default
  ln -s "$sb/bin" "$tmp_root/sb-link-$$"
  mkdir -p "$other/bin"
  ln -s "$sb/bin/flutter" "$other/bin/flutter"
  PATH="$tmp_root/sb-link-$$:$sb/bin:$other/bin:$tmp_root/sb-link-$$:$system_path" \
    run "$tmp_root/sb-link-$$/flutter" --version
  rm "$tmp_root/sb-link-$$"
  expect_ran "default flutter --version"
  [[ "$code" == 0 ]] || fail "exited $code"
  expect_quiet
}

# Another Shorebird install's shims later on PATH: skipped too.
case_other_shorebird_skipped() {
  new_install
  local first="$sb"
  install_default
  new_install
  PATH="$first/bin:$sb/bin:$system_path" run "$first/bin/flutter" --version
  expect_ran "default flutter --version"
  expect_quiet
}

# The CLI asking for the flutter on PATH (--flutter-version=system): the next
# one, never the pin, the CLI or the default.
case_guard() {
  new_install
  echo "flutter_version: 3.38" > "$project/shorebird.yaml"
  install_default
  fake_flutter "$other" other 3.50.0
  local skipped="$tmp_root/skipped-$$"
  fake_flutter "$skipped" skipped
  PATH="$sb/bin:$skipped/bin:$other/bin:$system_path" \
    SHOREBIRD_FLUTTER_SHIM_GUARD="$skipped/bin" run "$sb/bin/flutter" --version
  rm -rf "$skipped"
  expect_ran "other flutter --version"
  expect_no_cli
  expect_env "FLUTTER_ROOT=$other"
  expect_quiet

  PATH="$sb/bin:$system_path" SHOREBIRD_FLUTTER_SHIM_GUARD="$sb/bin" \
    run "$sb/bin/flutter" --version
  [[ "$code" == 127 ]] || fail "exited $code with no other flutter"
  [[ -z "$out" ]] || fail "ran something: $out"
  expect_no_cli
}

# An exported CDPATH doesn't send the shim's `cd` elsewhere when it's run
# through a relative PATH entry.
case_cdpath() {
  new_install
  install_default
  local cdpath="$tmp_root/cdpath-$$"
  mkdir -p "$cdpath/bin"
  cd "$sb" || return
  CDPATH="$cdpath" PATH="bin:$system_path" run flutter --version
  rm -rf "$cdpath"
  expect_ran "default flutter --version"
  [[ "$code" == 0 ]] || fail "exited $code"
  expect_quiet
}

run_case() {
  local before=$failures
  echo "• $1"
  "$2"
  [[ $failures == "$before" ]] && echo "  ✅"
}

run_case "runs the pinned Flutter from a subdirectory" case_pin
run_case "runs the pinned Dart with SHOREBIRD_DOWNLOAD_URL's storage URL" case_pin_dart
run_case "exits with the CLI's code when it can't resolve the pin" case_pin_cli_fails
run_case "asks the CLI about a flutter_version it can't read" case_pin_unreadable_form
run_case "runs no CLI for a flutter_version with no value" case_empty_pin
run_case "ends a line at a carriage return alone" case_pin_cr_only
run_case "takes no pin from a parent when the nearest shorebird.yaml has none" case_nearest_unpinned
run_case "takes the nearest pin" case_nearest_pinned
run_case "runs another Flutter on PATH, with the warning" case_other
run_case "names Shorebird's default Flutter when it's installed" case_other_default_installed
run_case "reads its version from flutter.version.json" case_other_version_json
run_case "reads one-line flutter.version.json" case_other_version_json_one_line
run_case "gives no major.minor for an untagged clone or a pre-release" case_other_not_release
run_case "names the SDK, not a shared PATH entry linking to it" case_other_symlinked
run_case "searches empty PATH entries as the working directory" case_empty_path_entry
run_case "runs a plain Dart SDK quietly" case_other_dart_sdk
run_case "warns at most once a day" case_once_a_day
run_case "doesn't warn with --machine or daemon" case_machine
run_case "runs the installed default directly" case_default_installed
run_case "installs the default through the CLI" case_default_not_installed
run_case "skips its own directory through symlinks and duplicates" case_own_dir_skipped
run_case "skips another Shorebird's shims" case_other_shorebird_skipped
run_case "with the guard, runs only the next Flutter on PATH" case_guard
run_case "ignores an exported CDPATH" case_cdpath

if [[ $failures != 0 ]]; then
  echo "❌ $failures check(s) failed."
  exit 1
fi
echo "✅ All flutter shim checks passed."
