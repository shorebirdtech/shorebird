// cspell:words symbolicated vmcode

import 'package:json_annotation/json_annotation.dart';
import 'package:meta/meta.dart';

part 'crash_models.g.dart';

/// Per-app UTC day and month crash ingestion cap counters.
@immutable
@JsonSerializable()
class CrashCapStatus {
  /// Creates a [CrashCapStatus].
  const CrashCapStatus({
    required this.dailyCount,
    required this.dailyCap,
    required this.monthlyCount,
    required this.monthlyCap,
    required this.isDailyCapReached,
    required this.isMonthlyCapReached,
    required this.isCapReached,
  });

  /// Parses a [CrashCapStatus] from a JSON object.
  factory CrashCapStatus.fromJson(Map<String, dynamic> json) =>
      _$CrashCapStatusFromJson(json);

  /// Crash events counted for the app on the current UTC day.
  final int dailyCount;

  /// Per-day crash event ceiling.
  final int dailyCap;

  /// Crash events counted for the app in the current UTC month.
  final int monthlyCount;

  /// Per-month crash event ceiling.
  final int monthlyCap;

  /// Whether the daily cap has been reached.
  final bool isDailyCapReached;

  /// Whether the monthly cap has been reached.
  final bool isMonthlyCapReached;

  /// Whether either the daily or monthly cap has been reached.
  final bool isCapReached;

  /// Serializes this [CrashCapStatus] to a JSON object.
  Map<String, dynamic> toJson() => _$CrashCapStatusToJson(this);
}

/// Aggregate crash summary and ingestion cap status for an app.
@immutable
@JsonSerializable()
class CrashSummary {
  /// Creates a [CrashSummary].
  const CrashSummary({
    required this.totalEvents,
    required this.groupCount,
    required this.symbolicatedEvents,
    required this.launchCount,
    this.crashRateBasisPoints,
    this.lastCrashAt,
    this.capStatus,
  });

  /// Parses a [CrashSummary] from a JSON object.
  factory CrashSummary.fromJson(Map<String, dynamic> json) =>
      _$CrashSummaryFromJson(json);

  /// Total crash events recorded in the window.
  final int totalEvents;

  /// Distinct crash groups seen in the window.
  final int groupCount;

  /// Crash events with resolved symbols in the window.
  final int symbolicatedEvents;

  /// Total launches counted in the window.
  final int launchCount;

  /// Crash rate in basis points (100 = 1.00%), or null when launch count is 0.
  final int? crashRateBasisPoints;

  /// Timestamp of the most recent crash event in the window.
  final DateTime? lastCrashAt;

  /// Per-app UTC day and month crash ingestion cap counters.
  final CrashCapStatus? capStatus;

  /// Serializes this [CrashSummary] to a JSON object.
  Map<String, dynamic> toJson() => _$CrashSummaryToJson(this);
}

/// One frame in a crash stack trace.
@immutable
@JsonSerializable()
class CrashStackFrame {
  /// Creates a [CrashStackFrame].
  const CrashStackFrame({
    required this.imageKind,
    required this.pcOffset,
    this.symbol,
  });

  /// Parses a [CrashStackFrame] from a JSON object.
  factory CrashStackFrame.fromJson(Map<String, dynamic> json) =>
      _$CrashStackFrameFromJson(json);

  /// Image kind containing this program counter offset (e.g. release, vmcode,
  /// engine).
  final String imageKind;

  /// Anonymous program counter offset within the image.
  final int pcOffset;

  /// Resolved Dart or native symbol name, when symbolicated.
  final String? symbol;

  /// Serializes this [CrashStackFrame] to a JSON object.
  Map<String, dynamic> toJson() => _$CrashStackFrameToJson(this);
}

/// A grouped crash stack trace for an app release and patch.
@immutable
@JsonSerializable()
class CrashGroupSummary {
  /// Creates a [CrashGroupSummary].
  const CrashGroupSummary({
    required this.id,
    required this.releaseId,
    required this.releaseVersion,
    required this.platform,
    required this.patchNumber,
    required this.signature,
    required this.title,
    required this.frames,
    required this.eventCount,
    required this.firstSeenAt,
    required this.lastSeenAt,
    this.exceptionClassId,
  });

  /// Parses a [CrashGroupSummary] from a JSON object.
  factory CrashGroupSummary.fromJson(Map<String, dynamic> json) =>
      _$CrashGroupSummaryFromJson(json);

  /// Unique crash group ID.
  final int id;

  /// Release ID associated with this group.
  final int releaseId;

  /// Human-readable release version string.
  final String releaseVersion;

  /// Target platform name (e.g. `android`, `ios`).
  final String platform;

  /// Patch number (0 for base release).
  final int patchNumber;

  /// Grouping signature hash.
  final String signature;

  /// Summary title for the crash group.
  final String title;

  /// Dart exception class ID, when applicable.
  final int? exceptionClassId;

  /// Representative stack frames for this group.
  final List<CrashStackFrame> frames;

  /// Total crash events attributed to this group.
  final int eventCount;

  /// Timestamp of the first event seen in this group.
  final DateTime firstSeenAt;

  /// Timestamp of the most recent event seen in this group.
  final DateTime lastSeenAt;

  /// Serializes this [CrashGroupSummary] to a JSON object.
  Map<String, dynamic> toJson() => _$CrashGroupSummaryToJson(this);
}

/// A cursor-paginated page of crash groups for an app.
@immutable
@JsonSerializable()
class CrashGroupsPage {
  /// Creates a [CrashGroupsPage].
  const CrashGroupsPage({required this.groups, this.nextCursor});

  /// Parses a [CrashGroupsPage] from a JSON object.
  factory CrashGroupsPage.fromJson(Map<String, dynamic> json) =>
      _$CrashGroupsPageFromJson(json);

  /// Crash groups on this page.
  final List<CrashGroupSummary> groups;

  /// Opaque cursor for fetching the next page, or null on the last page.
  @JsonKey(includeIfNull: false)
  final String? nextCursor;

  /// Serializes this [CrashGroupsPage] to a JSON object.
  Map<String, dynamic> toJson() => _$CrashGroupsPageToJson(this);
}

/// A single recorded crash event within a crash group.
@immutable
@JsonSerializable()
class CrashEvent {
  /// Creates a [CrashEvent].
  const CrashEvent({
    required this.id,
    required this.releaseId,
    required this.platform,
    required this.patchNumber,
    required this.arch,
    required this.rawFrames,
    required this.isSymbolicated,
    required this.occurredAt,
    required this.createdAt,
    this.exceptionClassId,
    this.signal,
    this.symbolicatedFrames,
  });

  /// Parses a [CrashEvent] from a JSON object.
  factory CrashEvent.fromJson(Map<String, dynamic> json) =>
      _$CrashEventFromJson(json);

  /// Unique crash event ID.
  final int id;

  /// Release ID associated with this event.
  final int releaseId;

  /// Target platform name.
  final String platform;

  /// Patch number (0 for base release).
  final int patchNumber;

  /// CPU architecture (e.g. `arm64`, `aarch64`).
  final String arch;

  /// Dart exception class ID, when applicable.
  final int? exceptionClassId;

  /// POSIX signal number for native crashes, or null for Dart exceptions or
  /// when no signal was recorded.
  final int? signal;

  /// Raw stack frames captured on device.
  final List<CrashStackFrame> rawFrames;

  /// Symbolicated stack frames, when symbolication has completed.
  final List<CrashStackFrame>? symbolicatedFrames;

  /// Whether this event has been symbolicated.
  final bool isSymbolicated;

  /// Client-reported timestamp when the crash occurred.
  final DateTime occurredAt;

  /// Server timestamp when the event was stored.
  final DateTime createdAt;

  /// Serializes this [CrashEvent] to a JSON object.
  Map<String, dynamic> toJson() => _$CrashEventToJson(this);
}

/// A crash group alongside its most recent crash events.
@immutable
@JsonSerializable()
class CrashGroupDetail {
  /// Creates a [CrashGroupDetail].
  const CrashGroupDetail({required this.group, required this.recentEvents});

  /// Parses a [CrashGroupDetail] from a JSON object.
  factory CrashGroupDetail.fromJson(Map<String, dynamic> json) =>
      _$CrashGroupDetailFromJson(json);

  /// The crash group summary.
  final CrashGroupSummary group;

  /// Most recent crash events belonging to [group].
  final List<CrashEvent> recentEvents;

  /// Serializes this [CrashGroupDetail] to a JSON object.
  Map<String, dynamic> toJson() => _$CrashGroupDetailToJson(this);
}
