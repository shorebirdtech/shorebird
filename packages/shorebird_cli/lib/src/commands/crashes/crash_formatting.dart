// cspell:words SIGABRT SIGBUS SIGFPE SIGHUP SIGILL SIGINT SIGKILL SIGPIPE
// cspell:words SIGQUIT SIGSEGV SIGSYS SIGTERM SIGTRAP symbolicated
// cspell:words unsymbolicated

import 'package:shorebird_cli/src/commands/crashes/crash_models.dart';

/// Formats a POSIX signal number as `<NAME> (<number>)` when recognized, or
/// `signal <number>` otherwise.
///
/// Signal numbers for `SIGBUS` and `SIGSYS` differ between Darwin (`ios`,
/// `macos`) and Linux (`android`, `linux`), so [platform] selects the table.
String formatPosixSignal(int signal, {String? platform}) {
  final isDarwin = platform == 'ios' || platform == 'macos';
  final name = switch (signal) {
    1 => 'SIGHUP',
    2 => 'SIGINT',
    3 => 'SIGQUIT',
    4 => 'SIGILL',
    5 => 'SIGTRAP',
    6 => 'SIGABRT',
    7 when !isDarwin => 'SIGBUS',
    8 => 'SIGFPE',
    9 => 'SIGKILL',
    10 when isDarwin => 'SIGBUS',
    11 => 'SIGSEGV',
    12 when isDarwin => 'SIGSYS',
    13 => 'SIGPIPE',
    15 => 'SIGTERM',
    31 when !isDarwin => 'SIGSYS',
    _ => null,
  };
  return name == null ? 'signal $signal' : '$name ($signal)';
}

/// Formats a crash rate in basis points (100 = 1.00%), or `n/a` when null.
String formatCrashRate(int? basisPoints) {
  if (basisPoints == null) return 'n/a';
  return '${(basisPoints / 100).toStringAsFixed(2)}%';
}

/// Formats a UTC timestamp as `YYYY-MM-DD HH:MM:SSZ`.
String formatCrashTimestamp(DateTime timestamp) {
  final utc = timestamp.toUtc().toIso8601String();
  return '${utc.substring(0, 19).replaceFirst('T', ' ')}Z';
}

/// Formats a patch number (`0` is the base release).
String formatPatchLabel(int patchNumber) =>
    patchNumber == 0 ? 'base' : 'patch $patchNumber';

/// Formats a single stack frame for text output.
String formatStackFrame(int index, CrashStackFrame frame) {
  final symbol = frame.symbol;
  final name = (symbol != null && symbol.isNotEmpty)
      ? symbol
      : '<unsymbolicated>';
  final offset = '0x${frame.pcOffset.toRadixString(16)}';
  return '  #$index  $name (${frame.imageKind}+$offset)';
}
