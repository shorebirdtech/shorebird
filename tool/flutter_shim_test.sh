#!/usr/bin/env bash
# cspell:words mmin precached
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
  SHOREBIRD_DOWNLOAD_TOKEN \
  SHOREBIRD_FLUTTER_SHIM_GUARD NO_COLOR
# A terminal that shows color, whatever this runs in; cases set TERM=dumb.
export TERM=xterm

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
[ -z "\${SHOREBIRD_DOWNLOAD_TOKEN:-}" ] || echo "TOKEN=\$SHOREBIRD_DOWNLOAD_TOKEN"
EOF
    chmod +x "$root/bin/$name"
  done
}

# A fresh Shorebird install at $sb (bin/flutter, bin/dart and what they
# source, from this checkout) whose `shorebird` logs its arguments, working
# directory and guard to $sb/shorebird.log, then prints $pinned_flutter; or,
# for `upgrade`, prints "upgraded" and exits 3; or, for `flutter path
# --upgrade-check`, prints $sb/upgrade_check.
# Neither its default Flutter nor anything else is installed. Also a project
# directory, $project, with no shorebird.yaml, and the working directory.
# The CLI's Flutter (bin/internal/flutter.version) of each install.
default_revision=fedcba9876543210fedcba9876543210fedcba98

new_install() {
  local case_dir
  case_dir="$(mktemp -d "$tmp_root/case.XXXXXX")"
  sb="$case_dir/shorebird"
  mkdir -p "$sb/bin/internal"
  cp "$repo_root/bin/flutter" "$repo_root/bin/dart" "$sb/bin/"
  cp "$repo_root/bin/internal/flutter_shim.sh" "$sb/bin/internal/"
  echo "$default_revision" > "$sb/bin/internal/flutter.version"
  pinned_flutter="$case_dir/pinned"
  fake_flutter "$pinned_flutter" pinned
  cat > "$sb/bin/shorebird" <<EOF
#!/bin/sh
echo "\$* in \$(pwd -P) guard=\${SHOREBIRD_FLUTTER_SHIM_GUARD:-}" >> "$sb/shorebird.log"
case "\$*" in
  upgrade)
    echo "upgraded"
    exit 3
    ;;
  *--upgrade-check*)
    cat "$sb/upgrade_check"
    exit 0
    ;;
esac
echo "Setting up..." >&2
echo "$pinned_flutter"
[ ! -e "$sb/token" ] || cat "$sb/token"
EOF
  chmod +x "$sb/bin/shorebird"
  default_flutter="$sb/bin/cache/flutter/$default_revision"
  other="$case_dir/other"
  project="$case_dir/project"
  mkdir -p "$project"
  cd "$project" || exit 1
}

install_default() {
  fake_flutter "$default_flutter" default
}

# A revision as the CLI writes one to the pin cache.
cached_revision=0123456789abcdef0123456789abcdef01234567

# Records in the pin cache that the pin $1 resolved to $cached_revision under
# the install's Flutter, as the CLI does, and installs that Flutter as
# `flutter path --install` leaves it (checked out and precached) at
# $cached_flutter.
cache_pin() {
  mkdir -p "$sb/bin/cache/flutter_pins"
  echo "$cached_revision $default_revision" > "$sb/bin/cache/flutter_pins/$1"
  cached_flutter="$sb/bin/cache/flutter/$cached_revision"
  fake_flutter "$cached_flutter" cached
  touch "$cached_flutter/.shorebird_precache"
}

# Sets the time of the file $1 to [$2] ago (a `date -v` offset, such as 2d),
# or to two hours ago.
age() {
  local offset="${2:-2H}" gnu
  case $offset in
    *d) gnu="${offset%d} days ago" ;;
    *H) gnu="${offset%H} hours ago" ;;
  esac
  touch -t "$(date -v-"$offset" +%Y%m%d%H%M 2>/dev/null || date -d "$gnu" +%Y%m%d%H%M)" "$1"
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

# Runs what run_tty asks for, its stdout to $TTY_OUT and its exit code to
# $TTY_CODE, so only stderr reaches the terminal.
tty_runner="$tmp_root/tty_runner"
# shellcheck disable=SC2016 # Expanded by the runner.
printf '#!/bin/sh\n"$@" > "$TTY_OUT"\necho $? > "$TTY_CODE"\n' > "$tty_runner"
chmod +x "$tty_runner"

# Runs `$1 [args]` as run does, but with stderr a terminal: a pseudo-terminal
# from script(1), whose BSD (macOS) and util-linux forms differ. Keeps
# stderr's trailing newlines. NO_COLOR is 1 unless the caller sets it (empty,
# for color).
run_tty() {
  local exe="$1" cmd
  shift
  rm -f "$tmp_root/out" "$tmp_root/code"
  export TTY_OUT="$tmp_root/out" TTY_CODE="$tmp_root/code" NO_COLOR="${NO_COLOR-1}"
  if [[ "$(uname)" == Darwin ]]; then
    script -q /dev/null "$tty_runner" "$exe" "$@" < /dev/null > "$tmp_root/tty" 2>&1
  else
    printf -v cmd '%q ' "$tty_runner" "$exe" "$@"
    SHELL=/bin/bash script -qec "$cmd" /dev/null < /dev/null > "$tmp_root/tty" 2>&1
  fi
  unset TTY_OUT TTY_CODE NO_COLOR
  code="$(cat "$tmp_root/code")"
  out="$(cat "$tmp_root/out")"
  # The terminal ends lines with \r\n, and script echoes the end of its
  # input (^D and two backspaces).
  err="$(tr -d '\r' < "$tmp_root/tty"; echo x)"
  err="${err%x}"
  err="${err//$'^D\b\b'/}"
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

# The line `flutter --version` prints first on pass-through, for the
# flutter at $1 with version [$2].
version_line() {
  echo "shorebird: flutter here is $1${2:+ ($2)}, passed through because no flutter_version pin was found."
}

# The warning, as run_tty keeps it (a blank line after), for the Flutter SDK
# at $1 with version [$2], found in the PATH directory [$3] (empty for one
# linked into a shared directory), after the --version line when there is
# one.
expect_warning() {
  local sdk="$1" version="${2:-}" bin_dir="${3:-}" rest="$err" advice="uninstall it"
  [[ "$rest" == "shorebird: flutter here is "* ]] && rest="${rest#*$'\n'}"
  [[ -n "$bin_dir" ]] && advice="remove $bin_dir from your PATH (or uninstall it)"
  local expected="Found Flutter at $sdk in addition to Shorebird. Shorebird can install Flutter for you and keep each project on the version it pins. This run used $sdk${version:+ ($version)}. To use Shorebird's Flutter, $advice, and optionally pin with flutter_version in shorebird.yaml. https://docs.shorebird.dev/flutter-version"
  [[ "$rest" == "$expected"$'\n\n' ]] || fail "stderr isn't the warning: $err"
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
  [[ "$(cat "$sb/shorebird.log")" == "flutter path --install --download-token in $project/lib guard=$sb/bin" ]] ||
    fail "ran shorebird as: $(cat "$sb/shorebird.log")"
  expect_env "FLUTTER_ROOT=$pinned_flutter"
  expect_env "FLUTTER_STORAGE_BASE_URL=https://download.shorebird.dev"
  expect_env "GUARD="
  [[ "$err" == "Setting up..." ]] || fail "stderr: $err"
}

# A second line from the CLI is a gated Flutter's download token.
case_pin_download_token() {
  local name
  new_install
  echo "flutter_version: 3.44-lts" > "$project/shorebird.yaml"
  echo "a.download-token" > "$sb/token"
  for name in flutter dart; do
    PATH="$sb/bin:$system_path" run "$sb/bin/$name" --version
    expect_ran "pinned $name --version"
    expect_env "FLUTTER_ROOT=$pinned_flutter"
    expect_env "TOKEN=a.download-token"
  done
  rm "$sb/token"
  # Nor does an outer run's token reach a Flutter that has none.
  PATH="$sb/bin:$system_path" SHOREBIRD_DOWNLOAD_TOKEN=outer \
    run "$sb/bin/flutter" --version
  expect_ran "pinned flutter --version"
  ! grep -q "^TOKEN=" <<< "$out" || fail "set a token the CLI didn't print"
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
    PATH="$sb/bin:$other/bin:$system_path" run_tty "$sb/bin/flutter" --version
    echo "  $text:"
    expect_ran "other flutter --version"
    expect_no_cli
    expect_warning "$other" 3.50.0 "$other/bin"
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
  PATH="$sb/bin:$other/bin:$system_path" run_tty "$sb/bin/flutter" doctor
  expect_ran "other flutter doctor"
  [[ "$code" == 0 ]] || fail "exited $code"
  expect_no_cli
  expect_env "FLUTTER_ROOT=$other"
  expect_env "FLUTTER_STORAGE_BASE_URL="
  expect_env "GUARD="
  expect_warning "$other" 3.50.0 "$other/bin"
  [[ -f "$sb/bin/cache/flutter_shim_warning.stamp" ]] || fail "wrote no stamp"
}

# On a terminal with NO_COLOR unset or empty: the first sentence bold yellow,
# the rest yellow.
case_other_color() {
  new_install
  fake_flutter "$other" other 3.50.0
  PATH="$sb/bin:$other/bin:$system_path" NO_COLOR='' run_tty "$sb/bin/flutter" doctor
  expect_ran "other flutter doctor"
  local bold=$'\033[1;33m' yellow=$'\033[0;33m' reset=$'\033[0m'
  [[ "$err" == "${bold}Found Flutter at $other in addition to Shorebird.${yellow} Shorebird can install Flutter for you and keep each project on the version it pins. This run used $other (3.50.0). "*"${reset}"$'\n\n' ]] ||
    fail "stderr isn't the colored warning: $(od -c <<< "$err" | head -n 3)"
}

# TERM=dumb (Emacs' shell) shows escapes as text: the warning without color.
case_other_term_dumb() {
  new_install
  fake_flutter "$other" other 3.50.0
  PATH="$sb/bin:$other/bin:$system_path" TERM=dumb NO_COLOR='' run_tty "$sb/bin/flutter" doctor
  expect_ran "other flutter doctor"
  expect_warning "$other" 3.50.0 "$other/bin"
}

# Not on a terminal (agents, scripts, CI, pipes): no warning, and the day's
# warning is still to come.
case_other_not_terminal() {
  new_install
  fake_flutter "$other" other 3.50.0
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" doctor
  expect_ran "other flutter doctor"
  expect_quiet
  [[ ! -e "$sb/bin/cache/flutter_shim_warning.stamp" ]] || fail "wrote the stamp"
}

# `flutter --version` on pass-through names the flutter every run on a
# terminal, also after the day's warning, in color with NO_COLOR empty; not
# off a terminal (`flutter --version 2>&1 | head -1` gets Flutter's line),
# with --machine, nor for dart.
case_other_version_line() {
  new_install
  fake_flutter "$other" other 3.50.0
  local line
  line="$(version_line "$other/bin/flutter" 3.50.0)"
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" --version
  expect_ran "other flutter --version"
  expect_quiet
  PATH="$sb/bin:$other/bin:$system_path" run_tty "$sb/bin/flutter" -v --version
  [[ "$err" == "$line"$'\n'* ]] || fail "stderr: $err"
  expect_warning "$other" 3.50.0 "$other/bin"
  PATH="$sb/bin:$other/bin:$system_path" run_tty "$sb/bin/flutter" --version
  [[ "$err" == "$line"$'\n' ]] || fail "stderr: $err"
  local bold=$'\033[1;33m' yellow=$'\033[0;33m' reset=$'\033[0m'
  PATH="$sb/bin:$other/bin:$system_path" NO_COLOR='' run_tty "$sb/bin/flutter" --version
  [[ "$err" == "${bold}shorebird:${yellow} ${line#shorebird: }${reset}"$'\n' ]] ||
    fail "stderr isn't the colored line: $(od -c <<< "$err" | head -n 3)"
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" --version --machine
  expect_ran "other flutter --version --machine"
  expect_quiet
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/dart" --version
  expect_quiet
  # Not a Flutter SDK: no version to name.
  rm -r "$other/packages"
  PATH="$sb/bin:$other/bin:$system_path" run_tty "$sb/bin/flutter" --version
  [[ "$err" == "$(version_line "$other/bin/flutter")"$'\n' ]] || fail "stderr: $err"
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
  PATH="$sb/bin:$tmp_root/linked-bin-$$:$system_path" run_tty "$sb/bin/dart" --version
  rm "$tmp_root/linked-bin-$$"
  expect_ran "other dart --version"
  expect_env "FLUTTER_ROOT=$other"
  expect_warning "$other" 3.49.1 "$tmp_root/linked-bin-$$"
}

# flutter.version.json on one line, as any JSON encoder might write it.
case_other_version_json_one_line() {
  new_install
  fake_flutter "$other" other
  mkdir -p "$other/bin/cache"
  printf '{"channel":"stable","frameworkVersion":"3.49.1"}' \
    > "$other/bin/cache/flutter.version.json"
  PATH="$sb/bin:$other/bin:$system_path" run_tty "$sb/bin/flutter" --version
  expect_ran "other flutter --version"
  expect_warning "$other" 3.49.1 "$other/bin"
}

# Any version as written, and none when the SDK has no version file.
case_other_not_release() {
  local version
  for version in 0.0.0-unknown 3.50.0-1.0.pre-289 ""; do
    new_install
    fake_flutter "$other" other "$version"
    PATH="$sb/bin:$other/bin:$system_path" run_tty "$sb/bin/flutter" doctor
    echo "  '$version':"
    expect_ran "other flutter doctor"
    expect_warning "$other" "$version" "$other/bin"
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
  PATH="$sb/bin:$shared:$system_path" run_tty "$sb/bin/flutter" doctor
  rm -rf "$shared"
  expect_ran "other flutter doctor"
  expect_env "FLUTTER_ROOT=$other"
  expect_warning "$other" 3.50.0 ""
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
  PATH="$sb/bin:$other/bin:$system_path" run_tty "$sb/bin/flutter" doctor
  [[ -n "$err" ]] || fail "didn't warn the first time"
  [[ -f "$sb/bin/cache/flutter_shim_warning.stamp" ]] || fail "wrote no stamp"
  PATH="$sb/bin:$other/bin:$system_path" run_tty "$sb/bin/dart" --version
  expect_ran "other dart --version"
  expect_quiet
  # A day later.
  age "$sb/bin/cache/flutter_shim_warning.stamp" 2d
  PATH="$sb/bin:$other/bin:$system_path" run_tty "$sb/bin/flutter" doctor
  expect_warning "$other" 3.50.0 "$other/bin"
}

case_machine() {
  local args
  for args in "run --machine" "--verbose daemon" "attach --machine"; do
    new_install
    fake_flutter "$other" other 3.50.0
    # shellcheck disable=SC2086 # Split into arguments.
    PATH="$sb/bin:$other/bin:$system_path" run_tty "$sb/bin/flutter" $args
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
  [[ "$(cat "$sb/shorebird.log")" == "flutter path --install --download-token in $project guard=$sb/bin" ]] ||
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

# A fresh pin cache entry for an installed Flutter: that Flutter runs, set
# up as the CLI runs it, with no CLI, and its use is recorded.
case_cache_hit() {
  new_install
  echo "flutter_version: 3.38" > "$project/shorebird.yaml"
  cache_pin 3.38
  fake_flutter "$other" other 3.50.0
  touch "$cached_flutter/.shorebird_last_used"
  age "$cached_flutter/.shorebird_last_used" 2d
  mkdir -p "$project/lib"
  cd "$project/lib" || return
  PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" --version
  expect_ran "cached flutter --version"
  [[ "$code" == 0 ]] || fail "exited $code"
  expect_no_cli
  expect_env "FLUTTER_ROOT=$cached_flutter"
  expect_env "FLUTTER_STORAGE_BASE_URL=https://download.shorebird.dev"
  expect_env "GUARD="
  expect_quiet
  [[ -n "$(find "$cached_flutter/.shorebird_last_used" -mmin -5)" ]] ||
    fail "didn't record the use"

  PATH="$sb/bin:$system_path" SHOREBIRD_DOWNLOAD_URL="http://mirror.example/" \
    run "$sb/bin/dart" run x
  expect_ran "cached dart run x"
  expect_env "FLUTTER_STORAGE_BASE_URL=http://mirror.example"
  expect_no_cli
}

# A full version, quoted, and an entry with no trailing newline.
case_cache_hit_version() {
  new_install
  echo "flutter_version: '3.47.9-sb.1'" > "$project/shorebird.yaml"
  cache_pin 3.47.9-sb.1
  printf '%s' "$cached_revision $default_revision" \
    > "$sb/bin/cache/flutter_pins/3.47.9-sb.1"
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" --version
  expect_ran "cached flutter --version"
  expect_no_cli
}

# A Flutter (or Shorebird install) that can't be written to still runs from
# the cache, quietly: recording the use is best effort.
case_cache_hit_read_only() {
  new_install
  echo "flutter_version: 3.38" > "$project/shorebird.yaml"
  cache_pin 3.38
  chmod a-w "$cached_flutter"
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" --version
  chmod u+w "$cached_flutter"
  expect_ran "cached flutter --version"
  [[ "$code" == 0 ]] || fail "exited $code"
  expect_no_cli
  expect_quiet
}

# A version's entry over an hour old: the CLI resolves the pin again.
case_cache_stale() {
  new_install
  echo "flutter_version: 3.38" > "$project/shorebird.yaml"
  cache_pin 3.38
  age "$sb/bin/cache/flutter_pins/3.38"
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" --version
  expect_ran "pinned flutter --version"
  [[ -e "$sb/shorebird.log" ]] || fail "didn't run shorebird"
}

# A commit always resolves to the same revision: its entry never expires.
case_cache_commit_never_stale() {
  local pin
  for pin in abcdef0 0123456789ABCDEF0123456789abcdef01234567; do
    new_install
    echo "flutter_version: $pin" > "$project/shorebird.yaml"
    cache_pin "$pin"
    age "$sb/bin/cache/flutter_pins/$pin" 400d
    PATH="$sb/bin:$system_path" run "$sb/bin/flutter" --version
    echo "  $pin:"
    expect_ran "cached flutter --version"
    expect_no_cli
  done
}

# The cached revision isn't installed, or isn't precached: the CLI installs
# it.
case_cache_not_installed() {
  local missing
  for missing in checkout flutter precache; do
    new_install
    echo "flutter_version: 3.38" > "$project/shorebird.yaml"
    cache_pin 3.38
    case $missing in
      checkout) rm -rf "$cached_flutter" ;;
      flutter) rm "$cached_flutter/bin/flutter" ;;
      precache) rm "$cached_flutter/.shorebird_precache" ;;
    esac
    PATH="$sb/bin:$system_path" run "$sb/bin/flutter" --version
    echo "  no $missing:"
    expect_ran "pinned flutter --version"
    [[ -e "$sb/shorebird.log" ]] || fail "didn't run shorebird"
  done
}

# An entry that isn't one 40-character revision: the CLI resolves the pin.
case_cache_corrupt() {
  local text
  for text in '' 'garbage\n' '0123456789abcdef\n' \
    '0123456789ABCDEF0123456789ABCDEF01234567\n' \
    '0123456789abcdef0123456789abcdef012345678\n' \
    '../0123456789abcdef0123456789abcdef01234\n' \
    "$cached_revision\\n" \
    "$cached_revision  \\n" \
    "$cached_revision $default_revision extra\\n" \
    "$cached_revision FEDCBA9876543210FEDCBA9876543210FEDCBA98\\n" \
    "$cached_revision ${default_revision}0\\n" \
    "$cached_revision ../${default_revision:3}\\n" \
    "$cached_revision,$default_revision\\n" \
    "$default_revision\\n"; do
    new_install
    echo "flutter_version: 3.38" > "$project/shorebird.yaml"
    cache_pin 3.38
    # shellcheck disable=SC2059 # The text's escapes are the point.
    printf "$text" > "$sb/bin/cache/flutter_pins/3.38"
    PATH="$sb/bin:$system_path" run "$sb/bin/flutter" --version
    echo "  '$text':"
    expect_ran "pinned flutter --version"
    [[ -e "$sb/shorebird.log" ]] || fail "didn't run shorebird"
  done
}

# Only another pin's entry, or a pin that would name a file outside the
# cache: the CLI resolves the pin (and rejects that one).
case_cache_other_entries() {
  local pin
  for pin in 3.38 ../x .x; do
    new_install
    echo "flutter_version: '$pin'" > "$project/shorebird.yaml"
    cache_pin 3.41
    echo "$cached_revision" > "$sb/bin/cache/x"
    echo "$cached_revision" > "$sb/bin/cache/flutter_pins/.x"
    PATH="$sb/bin:$system_path" run "$sb/bin/flutter" --version
    echo "  $pin:"
    expect_ran "pinned flutter --version"
    [[ -e "$sb/shorebird.log" ]] || fail "didn't run shorebird"
  done
}

# An entry from another CLI Flutter (before `shorebird upgrade`, or another
# checkout of a dev tree): its refs answered the pin, so the CLI resolves it
# again. As does an entry when flutter.version can't be read.
case_cache_other_cli_flutter() {
  local change
  for change in upgraded missing; do
    new_install
    echo "flutter_version: 3.38" > "$project/shorebird.yaml"
    cache_pin 3.38
    case $change in
      upgraded)
        echo 0000000000000000000000000000000000000000 \
          > "$sb/bin/internal/flutter.version"
        ;;
      missing) rm "$sb/bin/internal/flutter.version" ;;
    esac
    PATH="$sb/bin:$system_path" run "$sb/bin/flutter" --version
    echo "  $change:"
    expect_ran "pinned flutter --version"
    [[ -e "$sb/shorebird.log" ]] || fail "didn't run shorebird"
  done
}

# The CLI asking for the flutter on PATH (--flutter-version=system): the next
# one, never the pin, the pin cache, the CLI or the default.
case_guard() {
  new_install
  echo "flutter_version: 3.38" > "$project/shorebird.yaml"
  cache_pin 3.38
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

# `flutter upgrade` with no pin and no other Flutter, outside a project or in
# an unpinned one: shorebird upgrade, whose exit code is the result.
case_upgrade_unpinned() {
  local where
  for where in outside unpinned; do
    new_install
    install_default
    [[ $where == unpinned ]] && echo "app_id: x" > "$project/shorebird.yaml"
    PATH="$sb/bin:$system_path" run "$sb/bin/flutter" upgrade --force -f
    echo "  $where:"
    [[ "$code" == 3 ]] || fail "exited $code, not shorebird upgrade's 3"
    [[ "$out" == upgraded ]] || fail "stdout: $out"
    [[ "$err" == "shorebird: flutter upgrade runs shorebird upgrade, which also moves Shorebird's default Flutter." ]] ||
      fail "stderr: $err"
    [[ "$(cat "$sb/shorebird.log")" == "upgrade in $project guard=$sb/bin" ]] ||
      fail "ran shorebird as: $(cat "$sb/shorebird.log")"
  done
}

# `flutter upgrade` in a pinned project, even with a fresh pin cache entry:
# says what the pin resolves to and what's newest, and runs no Flutter.
case_upgrade_pinned() {
  local state
  for state in current behind; do
    new_install
    echo "flutter_version: 3.38" > "$project/shorebird.yaml"
    cache_pin 3.38
    if [[ $state == current ]]; then
      printf '3.38.5\n3.38.5\n' > "$sb/upgrade_check"
    else
      printf '3.38.5\n3.41.2\n' > "$sb/upgrade_check"
    fi
    mkdir -p "$project/lib"
    cd "$project/lib" || return
    PATH="$sb/bin:$system_path" run "$sb/bin/flutter" upgrade
    echo "  $state:"
    [[ -z "$out" ]] || fail "ran something: $out"
    [[ "$(cat "$sb/shorebird.log")" == "flutter path --upgrade-check in $project/lib guard=$sb/bin" ]] ||
      fail "ran shorebird as: $(cat "$sb/shorebird.log")"
    local newest=3.38.5 last="shorebird: Flutter is up to date. To pin another version, edit flutter_version in $project/shorebird.yaml." want=0
    if [[ $state == behind ]]; then
      newest=3.41.2
      last="shorebird: nothing was upgraded. To upgrade, edit flutter_version in $project/shorebird.yaml."
      want=1
    fi
    [[ "$code" == "$want" ]] || fail "exited $code, not $want"
    [[ "$err" == "shorebird: this project pins Flutter 3.38 (flutter_version in $project/shorebird.yaml), which resolves to 3.38.5. The newest Flutter Shorebird serves is $newest."$'\n'"$last" ]] ||
      fail "stderr: $err"
  done
}

# `flutter upgrade --help` (or -h), pinned (even with a fresh pin cache entry)
# or not: what flutter upgrade does here, exit 0, no CLI.
case_upgrade_help() {
  local where flag
  for where in pinned unpinned; do
    for flag in --help -h; do
      new_install
      if [[ $where == pinned ]]; then
        echo "flutter_version: 3.38" > "$project/shorebird.yaml"
        cache_pin 3.38
      else
        install_default
      fi
      PATH="$sb/bin:$system_path" run "$sb/bin/flutter" upgrade --force "$flag"
      echo "  $where, $flag:"
      [[ "$code" == 0 ]] || fail "exited $code"
      expect_no_cli
      expect_quiet
      [[ "$out" == "Usage: flutter upgrade [--verify-only]"$'\n'* ]] || fail "stdout: $out"
      if [[ $where == pinned ]]; then
        [[ "$out" == *"This project pins Flutter 3.38 (flutter_version in $project/shorebird.yaml)."* ]] ||
          fail "doesn't report the pin: $out"
      else
        [[ "$out" == *"flutter upgrade runs shorebird upgrade"* ]] || fail "stdout: $out"
      fi
    done
  done
}

# `flutter upgrade --verify-only` upgrades nothing and exits 0. Unpinned: says
# to run shorebird upgrade, with no CLI call. Pinned and behind: the report.
case_upgrade_verify_only() {
  new_install
  install_default
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" upgrade --verify-only
  echo "  unpinned:"
  [[ "$code" == 0 ]] || fail "exited $code"
  [[ -z "$out" ]] || fail "ran something: $out"
  expect_no_cli
  [[ "$err" == "shorebird: nothing was upgraded. With Shorebird, flutter upgrade runs shorebird upgrade, which upgrades Shorebird and its default Flutter; run shorebird upgrade to check for a newer version and install it." ]] ||
    fail "stderr: $err"

  new_install
  echo "flutter_version: 3.38" > "$project/shorebird.yaml"
  cache_pin 3.38
  printf '3.38.5\n3.41.2\n' > "$sb/upgrade_check"
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" upgrade --verify-only
  echo "  pinned, behind:"
  [[ "$code" == 0 ]] || fail "exited $code"
  [[ -z "$out" ]] || fail "ran something: $out"
  [[ "$(cat "$sb/shorebird.log")" == "flutter path --upgrade-check in $project guard=$sb/bin" ]] ||
    fail "ran shorebird as: $(cat "$sb/shorebird.log")"
  [[ "$err" == "shorebird: this project pins Flutter 3.38 (flutter_version in $project/shorebird.yaml), which resolves to 3.38.5. The newest Flutter Shorebird serves is 3.41.2."$'\n'"shorebird: To upgrade, edit flutter_version in $project/shorebird.yaml." ]] ||
    fail "stderr: $err"
}

# Any other argument to `flutter upgrade`, pinned or not: a usage error (64)
# naming it, and no upgrade or CLI call.
case_upgrade_unknown_arg() {
  local where arg
  for where in pinned unpinned; do
    for arg in --continue --working-directory=x now; do
      new_install
      if [[ $where == pinned ]]; then
        echo "flutter_version: 3.38" > "$project/shorebird.yaml"
        cache_pin 3.38
      else
        install_default
      fi
      PATH="$sb/bin:$system_path" run "$sb/bin/flutter" upgrade "$arg"
      echo "  $where, $arg:"
      [[ "$code" == 64 ]] || fail "exited $code"
      [[ -z "$out" ]] || fail "ran something: $out"
      expect_no_cli
      [[ "$err" == "shorebird: flutter upgrade doesn't take $arg with Shorebird; nothing was upgraded. See flutter upgrade --help." ]] ||
        fail "stderr: $err"
    done
  done
}

# The CLI can't check the pin: its exit code, and nothing else.
case_upgrade_pinned_cli_fails() {
  new_install
  echo "flutter_version: 3.99" > "$project/shorebird.yaml"
  printf '#!/bin/sh\necho "no such Flutter" >&2\nexit 70\n' > "$sb/bin/shorebird"
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" upgrade
  [[ "$code" == 70 ]] || fail "exited $code, not the CLI's 70"
  [[ -z "$out" ]] || fail "ran something: $out"
  [[ "$err" == "no such Flutter" ]] || fail "stderr: $err"
}

# `flutter channel`, with or without a channel, pinned (even with a fresh pin
# cache entry) or on Shorebird's default Flutter: fails, pointing at pinning.
case_channel() {
  local where args
  for where in pinned default; do
    for args in "channel" "channel stable"; do
      new_install
      if [[ $where == pinned ]]; then
        echo "flutter_version: 3.38" > "$project/shorebird.yaml"
        cache_pin 3.38
      else
        install_default
      fi
      # shellcheck disable=SC2086 # Split into arguments.
      PATH="$sb/bin:$system_path" run "$sb/bin/flutter" $args
      echo "  $where, flutter $args:"
      [[ "$code" == 1 ]] || fail "exited $code"
      [[ -z "$out" ]] || fail "ran something: $out"
      expect_no_cli
      [[ "$err" == "shorebird: Shorebird's Flutter has no channels; pin a version with flutter_version in shorebird.yaml. https://docs.shorebird.dev/flutter-version" ]] ||
        fail "stderr: $err"
    done
  done
}

# The subcommand is the first argument that isn't a flag: after global flags,
# and not an argument of another command (`flutter pub upgrade`), nor dart's.
case_subcommand() {
  new_install
  echo "flutter_version: 3.38" > "$project/shorebird.yaml"
  cache_pin 3.38
  printf '3.38.5\n3.41.2\n' > "$sb/upgrade_check"
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" -v upgrade
  [[ "$code" == 1 && -z "$out" ]] || fail "flutter -v upgrade exited $code: $out"
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" --verbose channel
  [[ "$code" == 1 && -z "$out" ]] || fail "flutter --verbose channel exited $code: $out"
  # A global option's value isn't the subcommand, given apart or with `=`.
  local args
  for args in "--local-engine host_debug upgrade" "-d emulator-5554 upgrade" \
    "--device-id=x upgrade" "--wrap-column 80 channel" \
    "--local-engine-src-path /e --local-engine-host host channel"; do
    # shellcheck disable=SC2086 # Split into arguments.
    PATH="$sb/bin:$system_path" run "$sb/bin/flutter" $args
    [[ "$code" == 1 && -z "$out" ]] || fail "flutter $args exited $code: $out"
  done
  rm "$sb/shorebird.log"
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" pub upgrade
  expect_ran "cached flutter pub upgrade"
  PATH="$sb/bin:$system_path" run "$sb/bin/flutter" -- upgrade
  expect_ran "cached flutter -- upgrade"
  PATH="$sb/bin:$system_path" run "$sb/bin/dart" channel
  expect_ran "cached dart channel"
  expect_no_cli
}

# Another Flutter on PATH gets upgrade and channel, as any command.
case_upgrade_channel_other() {
  local args
  for args in "upgrade" "channel beta"; do
    new_install
    fake_flutter "$other" other 3.50.0
    # shellcheck disable=SC2086 # Split into arguments.
    PATH="$sb/bin:$other/bin:$system_path" run "$sb/bin/flutter" $args
    echo "  flutter $args:"
    expect_ran "other flutter $args"
    [[ "$code" == 0 ]] || fail "exited $code"
    expect_no_cli
  done
}

run_case() {
  local before=$failures
  echo "• $1"
  "$2"
  [[ $failures == "$before" ]] && echo "  ✅"
}

run_case "runs the pinned Flutter from a subdirectory" case_pin
run_case "gives a gated Flutter its download token" case_pin_download_token
run_case "runs the pinned Dart with SHOREBIRD_DOWNLOAD_URL's storage URL" case_pin_dart
run_case "exits with the CLI's code when it can't resolve the pin" case_pin_cli_fails
run_case "asks the CLI about a flutter_version it can't read" case_pin_unreadable_form
run_case "runs no CLI for a flutter_version with no value" case_empty_pin
run_case "ends a line at a carriage return alone" case_pin_cr_only
run_case "takes no pin from a parent when the nearest shorebird.yaml has none" case_nearest_unpinned
run_case "takes the nearest pin" case_nearest_pinned
run_case "runs another Flutter on PATH, with the warning" case_other
run_case "colors the warning on a terminal" case_other_color
run_case "doesn't color the warning with TERM=dumb" case_other_term_dumb
run_case "doesn't warn off a terminal, nor write the stamp" case_other_not_terminal
run_case "names the passed-through flutter for --version" case_other_version_line
run_case "reads its version from flutter.version.json" case_other_version_json
run_case "reads one-line flutter.version.json" case_other_version_json_one_line
run_case "names any version, or none" case_other_not_release
run_case "names the SDK, not a shared PATH entry linking to it" case_other_symlinked
run_case "searches empty PATH entries as the working directory" case_empty_path_entry
run_case "runs a plain Dart SDK quietly" case_other_dart_sdk
run_case "warns at most once a day" case_once_a_day
run_case "doesn't warn with --machine or daemon" case_machine
run_case "runs the installed default directly" case_default_installed
run_case "installs the default through the CLI" case_default_not_installed
run_case "skips its own directory through symlinks and duplicates" case_own_dir_skipped
run_case "skips another Shorebird's shims" case_other_shorebird_skipped
run_case "runs a pin's cached Flutter without the CLI" case_cache_hit
run_case "runs a full version's cached Flutter" case_cache_hit_version
run_case "runs a cached Flutter it can't record the use of" case_cache_hit_read_only
run_case "asks the CLI when a version's entry is over an hour old" case_cache_stale
run_case "never expires a commit's entry" case_cache_commit_never_stale
run_case "asks the CLI when the cached Flutter isn't installed" case_cache_not_installed
run_case "asks the CLI when the entry isn't a revision" case_cache_corrupt
run_case "reads only the pin's own entry" case_cache_other_entries
run_case "asks the CLI when the entry is from another CLI Flutter" case_cache_other_cli_flutter
run_case "with the guard, runs only the next Flutter on PATH" case_guard
run_case "ignores an exported CDPATH" case_cdpath
run_case "runs shorebird upgrade for an unpinned flutter upgrade" case_upgrade_unpinned
run_case "reports the pin for flutter upgrade in a pinned project" case_upgrade_pinned
run_case "explains flutter upgrade for --help, upgrading nothing" case_upgrade_help
run_case "upgrades nothing for flutter upgrade --verify-only" case_upgrade_verify_only
run_case "refuses an argument flutter upgrade doesn't know" case_upgrade_unknown_arg
run_case "exits with the CLI's code when it can't check the pin" case_upgrade_pinned_cli_fails
run_case "refuses flutter channel on Shorebird's Flutter" case_channel
run_case "finds the subcommand after global flags, for flutter only" case_subcommand
run_case "passes upgrade and channel to another Flutter on PATH" case_upgrade_channel_other

if [[ $failures != 0 ]]; then
  echo "❌ $failures check(s) failed."
  exit 1
fi
echo "✅ All flutter shim checks passed."
