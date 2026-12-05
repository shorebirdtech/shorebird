# shellcheck shell=sh
# shellcheck disable=SC2154 # shim_bin_dir is set by bin/flutter and bin/dart.
#
# What bin/flutter and bin/dart run: they set shim_bin_dir (their own
# directory, symlinks resolved) and call shim_main with their name.
#
# Which Flutter runs:
# - A pin (flutter_version in the nearest checked-in shorebird.yaml): the
#   Flutter `shorebird flutter path --install` prints for it.
# - No pin, and another flutter (or dart) later on PATH: that one, with a
#   warning on stderr at most once a day. Pure sh: no shorebird CLI, no
#   download.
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

unset CDPATH

# Prints flutter_version from the nearest shorebird.yaml, walking up from the
# working directory with symlinks resolved, as the CLI's findFlutterPin
# (packages/shorebird_cli/lib/src/flutter_pin.dart) does. The nearest
# shorebird.yaml decides: one without the key means no pin, whatever is
# further up. The value is read as text from the top-level line, quotes and a
# trailing comment stripped, by the same pattern as the CLI's.
#
# Returns 0 with a pin, 1 with none, and 2 when the CLI has to say: the
# nearest shorebird.yaml can't be read, or sets flutter_version in a form the
# line doesn't match (which the CLI reports).
shim_find_pin() {
  shim_dir=$(pwd -P) || return 1
  while [ ! -f "$shim_dir/shorebird.yaml" ]; do
    [ "$shim_dir" = / ] && return 1
    shim_dir=${shim_dir%/*}
    [ -n "$shim_dir" ] || shim_dir=/
  done
  shim_yaml=$shim_dir/shorebird.yaml
  [ -r "$shim_yaml" ] || return 2
  # Without the UTF-8 byte order mark and carriage returns, as the CLI reads
  # it. `=` marks a match, so `flutter_version: ""` is a pin (that the CLI
  # rejects), as it is to the CLI.
  shim_bom=$(printf '\357\273\277')
  shim_pin=$(LC_ALL=C sed -e "1s/^$shim_bom//" "$shim_yaml" | tr -d '\r' |
    LC_ALL=C sed -n -E "s/^flutter_version:[[:blank:]]*(\"([^\"]*)\"|'([^']*)'|([^[:space:]#'\"]+))[[:blank:]]*(#.*)?\$/=\\2\\3\\4/p" |
    head -n 1)
  if [ -n "$shim_pin" ]; then
    printf '%s\n' "${shim_pin#=}"
    return 0
  fi
  # A top-level flutter_version key in another form: a space before the
  # colon, a quoted key, the value on the next line.
  if LC_ALL=C sed -e "1s/^$shim_bom//" "$shim_yaml" |
    LC_ALL=C grep -Eq "^(flutter_version|\"flutter_version\"|'flutter_version')[[:blank:]]*:"; then
    return 2
  fi
  return 1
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
  # An empty PATH entry is the working directory.
  # shellcheck disable=SC2086
  for shim_entry in $PATH; do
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
# running it.
shim_sdk_version() {
  if [ -f "$1/version" ]; then
    head -n 1 "$1/version"
  elif [ -f "$1/bin/cache/flutter.version.json" ]; then
    sed -n -E 's/^[[:blank:]]*"frameworkVersion":[[:blank:]]*"([^"]*)".*/\1/p' \
      "$1/bin/cache/flutter.version.json" | head -n 1
  fi
}

# Says, at most once a day, that the Flutter at $1 (on PATH in $2, an SDK
# rooted at $3) ran in place of Shorebird's.
shim_warn() {
  shim_stamp=$shim_bin_dir/cache/flutter_shim_warning.stamp
  if [ -f "$shim_stamp" ] && [ -n "$(find "$shim_stamp" -mtime -1 2>/dev/null)" ]; then
    return 0
  fi
  shim_version=$(shim_sdk_version "$3")
  echo "shorebird: you no longer need to install Flutter separately. Shorebird can install Flutter and keep each project on the version it pins, the same Flutter shorebird release and patch build with. This run used the Flutter at $1 (${shim_version:-unknown version}) because it's also on your PATH. To use Shorebird's Flutter: remove $2 from your PATH (or uninstall it), and optionally add flutter_version: <major.minor> to shorebird.yaml to pin. https://docs.shorebird.dev/flutter-version" >&2
  # Best effort: a read-only install warns every run.
  { mkdir -p "$shim_bin_dir/cache" && touch "$shim_stamp"; } 2>/dev/null || :
}

# Runs $1, the other $2 on PATH, with the rest of the arguments. Warns unless
# $3 is "quiet".
shim_exec_other() {
  shim_other=$1
  shim_name=$2
  shim_quiet=$3
  shift 3
  shim_other_dir=${shim_other%/*}
  shim_target=$(shim_resolve "$shim_other")
  shim_root=$(shim_physical_dir "${shim_target%/*}/..")
  # A Flutter SDK, not a standalone Dart SDK or a wrapper script.
  if [ -n "$shim_root" ] && [ -d "$shim_root/packages/flutter_tools" ]; then
    FLUTTER_ROOT=$shim_root
    export FLUTTER_ROOT
    if [ "$shim_quiet" != quiet ] && ! shim_is_machine "$@"; then
      shim_warn "$shim_other" "$shim_other_dir" "$shim_root"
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

# Runs `shorebird flutter path --install` from the working directory and runs
# $1 from the Flutter it prints.
shim_exec_resolved() {
  shim_name=$1
  shift
  shim_flutter_dir=$(SHOREBIRD_FLUTTER_SHIM_GUARD=$shim_bin_dir \
    "$shim_bin_dir/shorebird" flutter path --install) || exit $?
  if [ -z "$shim_flutter_dir" ] || [ ! -x "$shim_flutter_dir/bin/$shim_name" ]; then
    echo "shorebird: shorebird flutter path --install printed no Flutter ($shim_flutter_dir)." >&2
    exit 1
  fi
  shim_exec_shorebird "$shim_flutter_dir" "$shim_name" "$@"
}

# Runs $1 (flutter or dart) with the rest of the arguments.
shim_main() {
  shim_name=$1
  shift

  if [ -n "${SHOREBIRD_FLUTTER_SHIM_GUARD:-}" ]; then
    if shim_other=$(shim_find_other "$shim_name"); then
      shim_exec_other "$shim_other" "$shim_name" quiet "$@"
    fi
    echo "shorebird: no $shim_name on PATH other than Shorebird's." >&2
    exit 127
  fi

  shim_find_pin > /dev/null
  case $? in
    0 | 2) shim_exec_resolved "$shim_name" "$@" ;;
  esac

  if shim_other=$(shim_find_other "$shim_name"); then
    shim_exec_other "$shim_other" "$shim_name" warn "$@"
  fi

  shim_revision=$(cat "$shim_bin_dir/internal/flutter.version")
  shim_default=$shim_bin_dir/cache/flutter/$shim_revision
  if [ -f "$shim_default/bin/flutter" ]; then
    shim_exec_shorebird "$shim_default" "$shim_name" "$@"
  fi
  shim_exec_resolved "$shim_name" "$@"
}
