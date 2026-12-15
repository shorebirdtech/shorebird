import 'dart:io';

import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/artifact_builder/build_trace_summary.dart';

/// Process-wide state for the build-trace feature. Populated by
/// `release_command` / `patch_command` at the start of a build so that
/// `ArtifactBuilder`, `AotTools`, and the HTTP client can emit events
/// into the same trace without threading a trace-file path through
/// every API.
class BuildTraceSession {
  /// {@macro build_trace_session}
  BuildTraceSession({required this.commandStartedAt})
    : windowStartedAt = commandStartedAt;

  /// The wall-clock time at which the current `shorebird` invocation began.
  final DateTime commandStartedAt;

  /// Start of the current platform's trace window: [commandStartedAt] for
  /// the first platform a command builds, and the moment
  /// `ArtifactBuilder.prepareBuildTrace` began the next one for each later
  /// platform of a multi-platform release or patch. Shorebird's overhead in
  /// a platform's summary is measured from here, so it doesn't count the
  /// time spent building the platforms before it.
  DateTime windowStartedAt;

  /// The Chrome Trace Event Format JSON file that producers
  /// (`flutter build --shorebird-trace`, `aot_tools --trace`, and
  /// shorebird_cli's own spans) append to. Null until tracing is set up.
  /// Set on every Flutter: on one whose tools can't trace
  /// ([flutterTraces] false), it holds only shorebird_cli's spans.
  ///
  /// Set once by `ArtifactBuilder.prepareBuildTrace`; read by build
  /// methods, `AotTools._exec`, and `ArtifactBuilder.writeBuildTraceSummary`.
  File? traceFile;

  /// Whether the pinned Flutter's tools (`flutter build`, `aot_tools`)
  /// write their own spans into [traceFile]. False on Flutter pins older
  /// than `buildTraceSupportConstraint`, whose tools don't take the trace
  /// flags; the trace and its summary then hold only shorebird_cli's side.
  bool flutterTraces = false;

  /// Platform identifier ("android", "ios", "linux", "macos", "windows")
  /// used to name the trace and summary files and to pick
  /// platform-specific accumulators in the summary.
  String? platform;

  /// The [BuildTraceSummary] produced by the most recent
  /// `writeBuildTraceSummary` call, or null if no summary was written
  /// (unsupported Flutter pin, trace file malformed, etc.).
  ///
  /// Read by `release_command.finalizeRelease` / `patch_command.createPatch`
  /// to attach the summary to the outgoing metadata blob.
  BuildTraceSummary? summary;
}

/// A reference to a [BuildTraceSession] instance. The default factory is
/// called at first read; `main()` overrides it with the real command start
/// time so ArtifactBuilder can read an accurate value.
final buildTraceSessionRef = create<BuildTraceSession>(
  () => BuildTraceSession(commandStartedAt: DateTime.now()),
);

/// The [BuildTraceSession] instance available in the current zone.
BuildTraceSession get buildTraceSession => read(buildTraceSessionRef);
