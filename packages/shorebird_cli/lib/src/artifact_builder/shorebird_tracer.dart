import 'dart:convert';
import 'dart:io';

import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_build_trace/shorebird_build_trace.dart';

export 'package:shorebird_build_trace/shorebird_build_trace.dart'
    show
        BuildTraceEvent,
        BuildTracer,
        PhaseTracker,
        SetupPhase,
        TraceEnvironment,
        currentProcessId;

/// Perfetto row id for network (HTTP) spans within the shorebird_cli
/// process. Local tid; no cross-repo coordination.
const int _networkTid = 1;

/// Perfetto row id for shorebird_cli's own command-level phase spans
/// recorded via [ShorebirdTracer.span].
const int _shorebirdTid = 2;

/// Shorebird-specific wrapper around [BuildTracer]. Owns the pid +
/// tid layout for shorebird_cli's rows (network + shorebird_cli), adds
/// [span]/[addNetworkEvent]/[mergeInto] helpers keyed off that layout,
/// and emits `process_name` / `thread_name` metadata when merging into
/// Flutter's trace file.
///
/// For generic helpers (trace/timeSubprocess/recordNetworkSpan etc.)
/// see [BuildTracer] directly — this class is the shorebird_cli-shaped
/// facade, not a wire-format reimplementation.
class ShorebirdTracer {
  /// The underlying [BuildTracer] that holds the raw events.
  BuildTracer _tracer = BuildTracer();

  /// Real pid of the shorebird_cli process — captured at construction
  /// so every event emitted through this tracer is tagged with it.
  final int _pid = currentProcessId();

  /// Whether [_tracer] holds the process and thread names [mergeInto] adds.
  bool _labeled = false;

  /// Raw event buffer, for tests that need to inspect individual spans.
  List<Map<String, Object?>> get events => _tracer.events;

  /// Drops every event recorded so far, so the next [mergeInto] writes only
  /// what happens from now on. Called when a multi-platform command starts
  /// its next platform, whose trace mustn't carry the previous platform's
  /// spans.
  void reset() {
    _tracer = BuildTracer();
    _labeled = false;
  }

  /// Record a completed network span on the shorebird_cli row.
  void addNetworkEvent({
    required String name,
    required DateTime start,
    required Duration duration,
    Map<String, Object?>? args,
  }) {
    _tracer.addCompleteEvent(
      name: name,
      cat: 'network',
      pid: _pid,
      tid: _networkTid,
      start: start,
      end: start.add(duration),
      args: args,
    );
  }

  /// Run [body], time it, and record a span on the shorebird_cli row.
  /// Matches [BuildTracer.traceAsync] semantics but pre-fills pid/tid
  /// so commands don't have to know the layout.
  Future<T> span<T>({
    required String name,
    required String category,
    required Future<T> Function() body,
    Map<String, Object?>? args,
  }) => _tracer.traceAsync<T>(
    name: name,
    cat: category,
    pid: _pid,
    tid: _shorebirdTid,
    body: body,
    args: args,
  );

  /// Run [body], time it, and record a `setup`-category span for
  /// [phase] on the shorebird_cli row.
  ///
  /// Setup runs before `flutter build`, so these spans are the only
  /// thing that attributes cold-start cost; see [SetupPhase].
  Future<T> setupSpan<T>({
    required SetupPhase phase,
    required Future<T> Function() body,
    Map<String, Object?>? args,
  }) => span(
    name: '${TraceNames.setupNamePrefix}: ${phase.wireName}',
    category: TraceCategory.setup.wireName,
    body: body,
    args: args,
  );

  /// Appends the events a subprocess wrote to [file] (a Chrome Trace
  /// Event Format JSON array), so they reach the trace with this
  /// tracer's own on the next [mergeInto]. No-op if [file] is missing or
  /// malformed.
  void mergeEventsFromFile(File file) => _tracer.mergeEventsFromFile(file);

  /// Emits a flow-start event at [at] with id = [id]. Shorebird
  /// convention uses the child process's real pid as the flow id so
  /// the child emits the matching `ph: "f"` with the same id without
  /// any plumbing.
  void addSpawnFlowStart({
    required int id,
    required DateTime at,
    int fromTid = _shorebirdTid,
  }) {
    _tracer.addFlowStart(id: id, pid: _pid, tid: fromTid, at: at);
  }

  /// Append accumulated events to [traceFile] (a Chrome Trace Event
  /// Format JSON array, as written by Flutter). Also emits our
  /// process_name / thread_name metadata so Perfetto labels our rows.
  /// Creates the file when nothing else wrote to it (a Flutter whose
  /// tools don't trace). No-op if it exists and isn't a JSON array.
  ///
  /// Merging again replaces what an earlier merge wrote, so the file holds
  /// each of this process's events once.
  void mergeInto(File traceFile) {
    var existingEvents = <Map<String, Object?>>[];
    if (traceFile.existsSync()) {
      try {
        final decoded = jsonDecode(traceFile.readAsStringSync());
        if (decoded is! List) return;
        existingEvents = decoded
            .whereType<Map<String, Object?>>()
            .where((event) => event['pid'] != _pid)
            .toList();
      } on FormatException {
        return;
      }
    }
    if (!_labeled) {
      _labeled = true;
      _tracer
        ..addProcessNameMetadata(pid: _pid, name: 'shorebird_cli')
        ..addThreadNameMetadata(pid: _pid, tid: _networkTid, name: 'network')
        ..addThreadNameMetadata(
          pid: _pid,
          tid: _shorebirdTid,
          name: 'shorebird_cli',
        );
    }
    _tracer.writeToFile(traceFile, existingEvents: existingEvents);
  }
}

/// A reference to a [ShorebirdTracer] instance. One instance per `shorebird`
/// invocation, seeded in `main()`.
final shorebirdTracerRef = create<ShorebirdTracer>(ShorebirdTracer.new);

/// The [ShorebirdTracer] instance available in the current zone.
ShorebirdTracer get shorebirdTracer => read(shorebirdTracerRef);
