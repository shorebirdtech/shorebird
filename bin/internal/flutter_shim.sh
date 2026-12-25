# shellcheck shell=sh
# shellcheck disable=SC2154 # shim_bin_dir is set by bin/flutter and bin/dart.
# cspell:words mmin precached subshell
#
# What bin/flutter and bin/dart run: they set shim_bin_dir (their own
# directory, symlinks resolved) and call shim_main with their name.
#
# Which Flutter runs:
# - A pin (flutter_version in the nearest checked-in shorebird.yaml): the
#   Flutter `shorebird flutter path --install` prints for it, or, without
#   starting the CLI, the one the pin cache says it printed last (see
#   shim_exec_cached).
# - No pin, and another flutter (or dart) later on PATH: that one, with a
#   warning on stderr at most once a day when it's a terminal. Pure sh: no
#   shorebird CLI, no download.
# - No pin and no other: the Flutter this Shorebird uses
#   (bin/internal/flutter.version), run directly when it is installed.
#
# The search for another flutter skips this directory and any other
# Shorebird's bin (a directory holding internal/flutter_shim.sh), comparing
# with symlinks resolved, so a shim never runs itself or another shim.
#
# SHOREBIRD_FLUTTER_SHIM_GUARD, when set, makes the shim run the next one on
# PATH and nothing else, also skipping each directory the variable lists
# (colon-separated): no pin, no CLI, no warning. The CLI sets it to ask for
# the `flutter` on PATH (--flutter-version=system), and the shim sets it for
# the CLI it runs, so the CLI and the shim never run each other in a loop.
# The other Flutter a shim runs doesn't get it: a `flutter` that one runs in
# turn (melos running `flutter pub get`) follows the pin where it runs.
#
# `flutter upgrade` and `flutter channel` never reach a Shorebird Flutter,
# which has no channel to upgrade on (see shim_intercept). Another Flutter
# gets them as it gets any command.

unset CDPATH
# An outer run's, which may be stale or for another download host. A Flutter
# that needs one gets its own (see shim_exec_resolved).
unset SHOREBIRD_DOWNLOAD_TOKEN

# Prints flutter_version from the nearest shorebird.yaml, walking up from the
# working directory with symlinks resolved, as the CLI's findFlutterPin
# (packages/shorebird_cli/lib/src/flutter_pin.dart) does. The nearest
# shorebird.yaml decides: one without the key means no pin, whatever is
# further up. The value is read as text from the top-level line, quotes and a
# trailing comment stripped, by the same pattern as the CLI's.
#
# Also sets shim_pin_value to the pin, so shim_main reads it without a
# subshell.
#
# Returns 0 with a pin, 1 with none, and 2 when the CLI has to say: the
# nearest shorebird.yaml can't be read, or sets flutter_version to a value in
# a form the line doesn't match (which the CLI reports). A key with no value
# (`flutter_version:`, or only a comment after it) is no pin, as YAML's null
# is to the CLI, unless the value continues on the next line.
shim_find_pin() {
  shim_pin_value=
  shim_dir=$(pwd -P) || return 1
  while [ ! -f "$shim_dir/shorebird.yaml" ]; do
    [ "$shim_dir" = / ] && return 1
    shim_dir=${shim_dir%/*}
    [ -n "$shim_dir" ] || shim_dir=/
  done
  shim_yaml=$shim_dir/shorebird.yaml
  [ -r "$shim_yaml" ] || return 2
  # Without the UTF-8 byte order mark, and with a carriage return (CRLF or
  # CR alone) ending a line, as the CLI reads it.
  shim_bom=$(printf '\357\273\277')
  shim_text=$(LC_ALL=C sed -e "1s/^$shim_bom//" "$shim_yaml" | tr '\r' '\n')
  # `=` marks a match, so `flutter_version: ""` is a pin (that the CLI
  # rejects), as it is to the CLI.
  shim_pin=$(printf '%s\n' "$shim_text" |
    LC_ALL=C sed -n -E "s/^flutter_version:[[:blank:]]*(\"([^\"]*)\"|'([^']*)'|([^[:space:]#'\"]+))[[:blank:]]*(#.*)?\$/=\\2\\3\\4/p" |
    head -n 1)
  if [ -n "$shim_pin" ]; then
    shim_pin_value=${shim_pin#=}
    printf '%s\n' "$shim_pin_value"
    return 0
  fi
  # A top-level flutter_version key in another form (a space before the
  # colon, a quoted key, a value the line doesn't match) is the CLI's to
  # read. One with no value is no pin, unless the next line that isn't blank
  # or a comment continues the value: indented, or a `-` list item.
  printf '%s\n' "$shim_text" | LC_ALL=C awk \
    -v keys="^(flutter_version|\"flutter_version\"|'flutter_version')[ \t]*:" '
    !key && $0 ~ keys {
      rest = $0
      sub(/^[^:]*:/, "", rest)
      if (rest !~ /^[ \t]*(#.*)?$/) { found = 2; exit }
      key = 1
      next
    }
    key && !/^[ \t]*(#.*)?$/ {
      if (/^[ \t-]/) found = 2
      exit
    }
    END { exit found == 2 ? 2 : 1 }
  '
}

# Prints the path of the file $1 names, every symlink followed.
shim_resolve() {
  shim_file=$1
  while [ -L "$shim_file" ]; do
    shim_link=$(readlink "$shim_file") || break
    case $shim_link in
      /*) shim_file=$shim_link ;;
      *) shim_file=${shim_file%/*}/$shim_link ;;
    esac
  done
  printf '%s\n' "$shim_file"
}

# Prints the directory $1 with symlinks resolved, or nothing.
shim_physical_dir() {
  (cd -P "$1" 2>/dev/null && pwd)
}

# Prints the first $1 on PATH that isn't a shim, nor in a directory the guard
# names, comparing directories with symlinks resolved (the PATH entry and the
# file itself). Returns 1 when there is none.
shim_find_other() {
  shim_skip=":$shim_bin_dir:"
  shim_saved_ifs=$IFS
  IFS=:
  set -f
  # shellcheck disable=SC2086 # Split on IFS, not globbed (set -f).
  for shim_entry in ${SHOREBIRD_FLUTTER_SHIM_GUARD:-}; do
    shim_real=$(shim_physical_dir "$shim_entry")
    [ -n "$shim_real" ] && shim_skip="$shim_skip$shim_real:"
  done
  # An empty PATH entry (leading, trailing or `::`) is the working directory.
  # Splitting drops a trailing empty field, so one more `:` keeps it.
  shim_path_list=$PATH:
  # shellcheck disable=SC2086
  for shim_entry in $shim_path_list; do
    [ -n "$shim_entry" ] || shim_entry=.
    shim_candidate=$shim_entry/$1
    [ -f "$shim_candidate" ] && [ -x "$shim_candidate" ] || continue
    shim_target=$(shim_resolve "$shim_candidate")
    shim_real=$(shim_physical_dir "${shim_target%/*}")
    case $shim_skip in
      *":$shim_real:"*) continue ;;
    esac
    [ -f "$shim_real/internal/flutter_shim.sh" ] && continue
    IFS=$shim_saved_ifs
    set +f
    printf '%s\n' "$shim_candidate"
    return 0
  done
  IFS=$shim_saved_ifs
  set +f
  return 1
}

# Whether a run with these arguments is read by a program (an IDE), which a
# warning must not disturb.
shim_is_machine() {
  for shim_arg in "$@"; do
    case $shim_arg in
      --machine | daemon) return 0 ;;
    esac
  done
  return 1
}

# Prints the version of the Flutter SDK at $1, read from its files without
# running it, as the CLI's readFlutterSdkVersion
# (packages/shorebird_cli/lib/src/path_flutter.dart) reads it. The JSON is
# read as one line, so any layout of it works; the last frameworkVersion
# wins, as it does when the CLI decodes it.
shim_sdk_version() {
  if [ -f "$1/version" ]; then
    head -n 1 "$1/version"
  elif [ -f "$1/bin/cache/flutter.version.json" ]; then
    tr '\n\r' '  ' < "$1/bin/cache/flutter.version.json" |
      sed -n -E 's/.*"frameworkVersion"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p'
  fi
}

# Prints the root of the Flutter SDK whose bin/ holds $1 (a flutter or dart,
# symlinks followed), as the CLI's findPathFlutter finds it. Returns 1 when
# $1 isn't in a Flutter SDK: a standalone Dart SDK or a wrapper script.
shim_sdk_root() {
  shim_sdk_target=$(shim_resolve "$1")
  shim_sdk_dir=$(shim_physical_dir "${shim_sdk_target%/*}/..")
  [ -n "$shim_sdk_dir" ] && [ -d "$shim_sdk_dir/packages/flutter_tools" ] ||
    return 1
  printf '%s\n' "$shim_sdk_dir"
}

# Whether the shim's messages get color: stderr is a terminal that isn't
# TERM=dumb (Emacs' shell), and NO_COLOR (https://no-color.org) is unset or
# empty.
shim_color() {
  [ -t 2 ] && [ "${TERM:-}" != dumb ] && [ -z "${NO_COLOR:-}" ]
}

# Prints $1 to stderr after a "shorebird:" prefix, in yellow (the prefix
# bold) when shim_color says so.
shim_say() {
  if shim_color; then
    printf '\033[1;33m%s\033[0;33m %s\033[0m\n' shorebird: "$1" >&2
  else
    printf 'shorebird: %s\n' "$1" >&2
  fi
}

# Says that the Flutter SDK at $1 ran in place of Shorebird's, and how to stop
# that: by taking $2, the PATH directory it was found in, off PATH, or, when
# $2 is empty, by uninstalling it. Only on a terminal, so agents, scripts, CI
# and pipes neither see it nor use up the day's warning, and there at most
# once a day. A blank line parts it from Flutter's output.
shim_warn() {
  [ -t 2 ] || return 0
  shim_stamp=$shim_bin_dir/cache/flutter_shim_warning.stamp
  if [ -f "$shim_stamp" ] && [ -n "$(find "$shim_stamp" -mtime -1 2>/dev/null)" ]; then
    return 0
  fi
  shim_version=$(shim_sdk_version "$1")
  shim_advice="uninstall it"
  [ -n "$2" ] && shim_advice="remove $2 from your PATH (or uninstall it)"
  shim_first="Found Flutter at $1 in addition to Shorebird."
  shim_rest="Shorebird can install Flutter for you and keep each project on the version it pins. This run used $1${shim_version:+ ($shim_version)}. To use Shorebird's Flutter, $shim_advice, and optionally pin with flutter_version in shorebird.yaml. https://docs.shorebird.dev/flutter-version"
  if shim_color; then
    printf '\033[1;33m%s\033[0;33m %s\033[0m\n\n' "$shim_first" "$shim_rest" >&2
  else
    printf '%s %s\n\n' "$shim_first" "$shim_rest" >&2
  fi
  # Best effort: a read-only install warns every run.
  { mkdir -p "$shim_bin_dir/cache" && touch "$shim_stamp"; } 2>/dev/null || :
}

# Whether these arguments ask flutter for its version: `flutter --version`,
# with no subcommand (shim_command, which shim_main sets).
shim_is_version() {
  [ -z "$shim_command" ] || return 1
  for shim_arg in "$@"; do
    [ "$shim_arg" = --version ] && return 0
  done
  return 1
}

# Runs $1, the other $2 on PATH, with the rest of the arguments. Says which
# Flutter it is unless $3 is "quiet" or a program reads the output: for
# `flutter --version` every run on a terminal, else in shim_warn's warning.
# Off a terminal, as with the warning, nothing: a script reading
# `flutter --version 2>&1` gets Flutter's first line.
shim_exec_other() {
  shim_other=$1
  shim_name=$2
  shim_quiet=$3
  shift 3
  shim_other_dir=${shim_other%/*}
  shim_target=$(shim_resolve "$shim_other")
  shim_root=
  if shim_root=$(shim_sdk_root "$shim_other"); then
    FLUTTER_ROOT=$shim_root
    export FLUTTER_ROOT
  fi
  if [ "$shim_quiet" = quiet ] || shim_is_machine "$@"; then
    exec "$shim_other" "$@"
  fi
  if [ "$shim_name" = flutter ] && [ -t 2 ] && shim_is_version "$@"; then
    shim_version=
    [ -n "$shim_root" ] && shim_version=$(shim_sdk_version "$shim_root")
    shim_say "flutter here is $shim_other${shim_version:+ ($shim_version)}, passed through because no flutter_version pin was found."
  fi
  if [ -n "$shim_root" ]; then
    # A link from a shared directory (Homebrew's /opt/homebrew/bin,
    # /snap/bin) into the SDK: taking that directory off PATH would break
    # everything else in it, so the warning says to uninstall.
    if [ "$(shim_physical_dir "$shim_other_dir")" = \
      "$(shim_physical_dir "${shim_target%/*}")" ]; then
      shim_warn "$shim_root" "$shim_other_dir"
    else
      shim_warn "$shim_root" ""
    fi
  fi
  exec "$shim_other" "$@"
}

# Runs $2 (flutter or dart) of the Shorebird Flutter in $1 with the rest of
# the arguments, set up as the CLI runs it.
shim_exec_shorebird() {
  shim_flutter_dir=$1
  shim_name=$2
  shift 2
  # As ShorebirdEnv.downloadUrl: SHOREBIRD_DOWNLOAD_URL without a trailing
  # slash, else the default. ShorebirdProcess sets it for every Flutter run.
  shim_download_url=${SHOREBIRD_DOWNLOAD_URL:-https://download.shorebird.dev}
  FLUTTER_STORAGE_BASE_URL=${shim_download_url%/}
  FLUTTER_ROOT=$shim_flutter_dir
  export FLUTTER_STORAGE_BASE_URL FLUTTER_ROOT
  exec "$shim_flutter_dir/bin/$shim_name" "$@"
}

# Whether $1 is a revision as the CLI writes one: 40 lowercase hex
# characters.
shim_is_revision() {
  case $1 in
    *[!0-9a-f]*) return 1 ;;
  esac
  [ ${#1} -eq 40 ]
}

# Runs $2 (flutter or dart) with the rest of the arguments from the Flutter
# the pin cache holds for the pin $1, when the entry is fresh and that
# Flutter is installed: no CLI start. Returns otherwise, for the CLI to
# resolve the pin.
#
# The CLI writes the pin cache: each time `shorebird flutter path --install`
# resolves a pin, bin/cache/flutter_pins/<pin> gets one line, by a rename, so
# a read sees one whole line: the 40-character revision the pin resolved to,
# a space, and the CLI's Flutter revision (bin/internal/flutter.version) it
# resolved under. An entry from another CLI Flutter (`shorebird upgrade`, or
# another checkout of a dev tree) is a miss: that one's refs answer the pin.
# The CLI also empties the cache when it fetches or clones Flutter's refs,
# after which a version may resolve to a newer revision. A commit pin always
# resolves to the same revision, so its entry never expires. A version's
# (X.Y, the newest X.Y.Z Shorebird serves; or X.Y.Z, whose revision moves
# when Shorebird ships a fix to it) is trusted for an hour after the CLI
# wrote it. (`find -mmin -60` also matches a time in the future, written
# while the clock ran ahead; such an entry is still for this CLI's Flutter.)
shim_exec_cached() {
  shim_cache_pin=$1
  shim_name=$2
  shift 2
  # Only what a pin the CLI accepts is made of, so the pin names a file in
  # the cache and nothing else (a temporary file starts with a dot).
  case $shim_cache_pin in
    '' | [!0-9A-Za-z]* | *[!0-9A-Za-z.+-]*) return 0 ;;
  esac
  shim_cache_entry=$shim_bin_dir/cache/flutter_pins/$shim_cache_pin
  [ -f "$shim_cache_entry" ] || return 0
  case $shim_cache_pin in
    *[!0-9a-fA-F]*)
      [ -n "$(find "$shim_cache_entry" -mmin -60 2>/dev/null)" ] || return 0
      ;;
  esac
  shim_cache_revision=
  shim_cache_cli_revision=
  shim_cli_revision=
  # No trailing newline still reads the line, with status 1. A third field
  # stays in the second, which then fails the check.
  { read -r shim_cache_revision shim_cache_cli_revision < "$shim_cache_entry"; } 2>/dev/null
  shim_is_revision "$shim_cache_revision" &&
    shim_is_revision "$shim_cache_cli_revision" || return 0
  { read -r shim_cli_revision < "$shim_bin_dir/internal/flutter.version"; } 2>/dev/null
  [ "$shim_cache_cli_revision" = "$shim_cli_revision" ] || return 0
  shim_cache_flutter=$shim_bin_dir/cache/flutter/$shim_cache_revision
  # Installed as `shorebird flutter path --install` leaves it: checked out
  # and precached.
  [ -x "$shim_cache_flutter/bin/$shim_name" ] &&
    [ -f "$shim_cache_flutter/.shorebird_precache" ] || return 0
  # Records the use, as the CLI does, so pruning keeps this Flutter. The
  # stamp is empty, so truncating it (no process, unlike touch) only sets
  # its time. Best effort, as the warning's stamp. `true`, not `:`: a
  # failed redirection on a special builtin would end the shell.
  { true > "$shim_cache_flutter/.shorebird_last_used"; } 2>/dev/null
  shim_exec_shorebird "$shim_cache_flutter" "$shim_name" "$@"
}

# Runs `shorebird flutter path --install` from the working directory and runs
# $1 from the Flutter it prints. For a gated Flutter, a second line is
# the token its downloads need: the CLI never puts one in the pin cache, so
# every run comes here for a token.
shim_exec_resolved() {
  shim_name=$1
  shift
  shim_printed=$(SHOREBIRD_FLUTTER_SHIM_GUARD=$shim_bin_dir \
    "$shim_bin_dir/shorebird" flutter path --install --download-token) || exit $?
  shim_newline='
'
  shim_flutter_dir=${shim_printed%%"$shim_newline"*}
  case $shim_printed in
    *"$shim_newline"*)
      SHOREBIRD_DOWNLOAD_TOKEN=${shim_printed#*"$shim_newline"}
      export SHOREBIRD_DOWNLOAD_TOKEN
      ;;
  esac
  if [ -z "$shim_flutter_dir" ] || [ ! -x "$shim_flutter_dir/bin/$shim_name" ]; then
    shim_say "shorebird flutter path --install printed no Flutter ($shim_flutter_dir)."
    exit 1
  fi
  shim_exec_shorebird "$shim_flutter_dir" "$shim_name" "$@"
}

# Sets shim_command to the subcommand of a flutter run with these
# arguments, and shim_command_index to its position (from 1), without a
# subshell: the first argument that isn't a flag nor a global option's value,
# as flutter takes global options (-v, -d <device>) before it. The options
# that take a separate value are flutter_tools' global ones
# (FlutterGlobalOptions in flutter_command_runner.dart); `--option=value`
# is one argument.
shim_subcommand() {
  shim_command=
  shim_command_index=0
  shim_value_next=
  for shim_arg in "$@"; do
    shim_command_index=$((shim_command_index + 1))
    if [ -n "$shim_value_next" ]; then
      shim_value_next=
      continue
    fi
    case $shim_arg in
      --) return 0 ;;
      -d | --device-id | --wrap-column | --packages | --local-engine | \
        --local-engine-src-path | --local-engine-host | --local-web-sdk | \
        --debug-logs-dir)
        shim_value_next=1
        ;;
      -*) ;;
      *)
        shim_command=$shim_arg
        return 0
        ;;
    esac
  done
}

# Sets shim_upgrade_mode from the arguments of `flutter upgrade` (after the
# subcommand): "help" for -h or --help, else "verify" for --verify-only, else
# "upgrade". Flutter's --force (-f), and -v, mean nothing here and are
# ignored. Anything else fails with a usage error (64), so no argument this
# doesn't know runs an upgrade.
shim_upgrade_args() {
  shim_upgrade_mode=upgrade
  shim_upgrade_help=
  for shim_arg in "$@"; do
    case $shim_arg in
      -h | --help) shim_upgrade_help=1 ;;
      --verify-only) shim_upgrade_mode=verify ;;
      -f | --force | -v | --verbose | --) ;;
      *)
        shim_say "flutter upgrade doesn't take $shim_arg with Shorebird; nothing was upgraded. See flutter upgrade --help."
        exit 64
        ;;
    esac
  done
  [ -z "$shim_upgrade_help" ] || shim_upgrade_mode=help
}

# Prints, for `flutter upgrade --help`, what flutter upgrade does here: with
# $1 = 1 (no pin), runs shorebird upgrade; else reports the pin.
shim_upgrade_help() {
  echo "Usage: flutter upgrade [--verify-only]"
  echo
  if [ "$1" = 1 ]; then
    echo "With Shorebird, flutter upgrade runs shorebird upgrade, which upgrades Shorebird and its default Flutter. In a project that pins flutter_version in shorebird.yaml, it reports the pinned version and the newest Flutter Shorebird serves instead, and upgrades nothing."
  else
    echo "This project pins Flutter${shim_pin_value:+ $shim_pin_value} (flutter_version in $shim_yaml). flutter upgrade reports the version the pin resolves to and the newest Flutter Shorebird serves, and upgrades nothing; it exits 1 when a newer Flutter exists. To move the pin, edit flutter_version in $shim_yaml. https://docs.shorebird.dev/flutter-version"
  fi
  echo
  printf '%-21s%s\n' "    --verify-only" "Upgrade nothing; only report (exits 0)." \
    "-f, --force" "Accepted and ignored." \
    "-h, --help" "Print this usage information."
}

# Handles `flutter upgrade` and `flutter channel` (shim_command, which
# shim_main sets with shim_command_index) when they would reach a Shorebird
# Flutter, and returns for any other. $1 is the status of shim_find_pin: 0 or
# 2 for a pin, 1 for Shorebird's default Flutter. The rest are the flutter
# arguments.
shim_intercept() {
  case $shim_command in
    channel)
      shim_say "Shorebird's Flutter has no channels; pin a version with flutter_version in shorebird.yaml. https://docs.shorebird.dev/flutter-version"
      exit 1
      ;;
    upgrade) ;;
    *) return 0 ;;
  esac
  shim_status=$1
  shift
  shift "$shim_command_index"
  shim_upgrade_args "$@"
  if [ "$shim_upgrade_mode" = help ]; then
    shim_upgrade_help "$shim_status"
    exit 0
  fi
  if [ "$shim_status" = 1 ]; then
    if [ "$shim_upgrade_mode" = verify ]; then
      shim_say "nothing was upgraded. With Shorebird, flutter upgrade runs shorebird upgrade, which upgrades Shorebird and its default Flutter; run shorebird upgrade to check for a newer version and install it."
      exit 0
    fi
    shim_say "flutter upgrade runs shorebird upgrade, which also moves Shorebird's default Flutter."
    SHOREBIRD_FLUTTER_SHIM_GUARD=$shim_bin_dir exec "$shim_bin_dir/shorebird" upgrade
  fi
  # The CLI reports a pin it can't read, and a failed fetch of the version
  # list (rather than answer from the refs on disk); its exit code is ours.
  shim_versions=$(SHOREBIRD_FLUTTER_SHIM_GUARD=$shim_bin_dir \
    "$shim_bin_dir/shorebird" flutter path --upgrade-check) || exit $?
  shim_current=$(printf '%s\n' "$shim_versions" | sed -n 1p)
  shim_newest=$(printf '%s\n' "$shim_versions" | sed -n 2p)
  shim_say "this project pins Flutter $shim_pin_value (flutter_version in $shim_yaml), which resolves to $shim_current. The newest Flutter Shorebird serves is $shim_newest."
  if [ "$shim_current" = "$shim_newest" ]; then
    shim_say "Flutter is up to date. To pin another version, edit flutter_version in $shim_yaml."
    exit 0
  fi
  if [ "$shim_upgrade_mode" = verify ]; then
    shim_say "To upgrade, edit flutter_version in $shim_yaml."
    exit 0
  fi
  shim_say "nothing was upgraded. To upgrade, edit flutter_version in $shim_yaml."
  exit 1
}

# Runs $1 (flutter or dart) with the rest of the arguments.
shim_main() {
  shim_name=$1
  shift

  if [ -n "${SHOREBIRD_FLUTTER_SHIM_GUARD:-}" ]; then
    if shim_other=$(shim_find_other "$shim_name"); then
      shim_exec_other "$shim_other" "$shim_name" quiet "$@"
    fi
    shim_say "no $shim_name on PATH other than Shorebird's."
    exit 127
  fi

  shim_find_pin > /dev/null
  shim_pin_status=$?
  shim_command=
  shim_command_index=0
  [ "$shim_name" = flutter ] && shim_subcommand "$@"
  case $shim_pin_status in
    0 | 2) shim_intercept "$shim_pin_status" "$@" ;;
  esac
  case $shim_pin_status in
    0)
      shim_exec_cached "$shim_pin_value" "$shim_name" "$@"
      shim_exec_resolved "$shim_name" "$@"
      ;;
    2) shim_exec_resolved "$shim_name" "$@" ;;
  esac

  if shim_other=$(shim_find_other "$shim_name"); then
    shim_exec_other "$shim_other" "$shim_name" warn "$@"
  fi

  shim_intercept 1 "$@"
  shim_revision=$(cat "$shim_bin_dir/internal/flutter.version")
  shim_default=$shim_bin_dir/cache/flutter/$shim_revision
  if [ -f "$shim_default/bin/flutter" ]; then
    shim_exec_shorebird "$shim_default" "$shim_name" "$@"
  fi
  shim_exec_resolved "$shim_name" "$@"
}
