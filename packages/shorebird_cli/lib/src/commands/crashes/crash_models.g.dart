// GENERATED CODE - DO NOT MODIFY BY HAND

// ignore_for_file: implicit_dynamic_parameter, require_trailing_commas, cast_nullable_to_non_nullable, lines_longer_than_80_chars, strict_raw_type, unnecessary_lambdas

part of 'crash_models.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

CrashCapStatus _$CrashCapStatusFromJson(Map<String, dynamic> json) =>
    $checkedCreate(
      'CrashCapStatus',
      json,
      ($checkedConvert) {
        final val = CrashCapStatus(
          dailyCount: $checkedConvert('daily_count', (v) => (v as num).toInt()),
          dailyCap: $checkedConvert('daily_cap', (v) => (v as num).toInt()),
          monthlyCount: $checkedConvert(
            'monthly_count',
            (v) => (v as num).toInt(),
          ),
          monthlyCap: $checkedConvert('monthly_cap', (v) => (v as num).toInt()),
          isDailyCapReached: $checkedConvert(
            'is_daily_cap_reached',
            (v) => v as bool,
          ),
          isMonthlyCapReached: $checkedConvert(
            'is_monthly_cap_reached',
            (v) => v as bool,
          ),
          isCapReached: $checkedConvert('is_cap_reached', (v) => v as bool),
        );
        return val;
      },
      fieldKeyMap: const {
        'dailyCount': 'daily_count',
        'dailyCap': 'daily_cap',
        'monthlyCount': 'monthly_count',
        'monthlyCap': 'monthly_cap',
        'isDailyCapReached': 'is_daily_cap_reached',
        'isMonthlyCapReached': 'is_monthly_cap_reached',
        'isCapReached': 'is_cap_reached',
      },
    );

Map<String, dynamic> _$CrashCapStatusToJson(CrashCapStatus instance) =>
    <String, dynamic>{
      'daily_count': instance.dailyCount,
      'daily_cap': instance.dailyCap,
      'monthly_count': instance.monthlyCount,
      'monthly_cap': instance.monthlyCap,
      'is_daily_cap_reached': instance.isDailyCapReached,
      'is_monthly_cap_reached': instance.isMonthlyCapReached,
      'is_cap_reached': instance.isCapReached,
    };

CrashSummary _$CrashSummaryFromJson(
  Map<String, dynamic> json,
) => $checkedCreate(
  'CrashSummary',
  json,
  ($checkedConvert) {
    final val = CrashSummary(
      totalEvents: $checkedConvert('total_events', (v) => (v as num).toInt()),
      groupCount: $checkedConvert('group_count', (v) => (v as num).toInt()),
      symbolicatedEvents: $checkedConvert(
        'symbolicated_events',
        (v) => (v as num).toInt(),
      ),
      launchCount: $checkedConvert('launch_count', (v) => (v as num).toInt()),
      crashRateBasisPoints: $checkedConvert(
        'crash_rate_basis_points',
        (v) => (v as num?)?.toInt(),
      ),
      lastCrashAt: $checkedConvert(
        'last_crash_at',
        (v) => v == null ? null : DateTime.parse(v as String),
      ),
      capStatus: $checkedConvert(
        'cap_status',
        (v) => v == null
            ? null
            : CrashCapStatus.fromJson(v as Map<String, dynamic>),
      ),
    );
    return val;
  },
  fieldKeyMap: const {
    'totalEvents': 'total_events',
    'groupCount': 'group_count',
    'symbolicatedEvents': 'symbolicated_events',
    'launchCount': 'launch_count',
    'crashRateBasisPoints': 'crash_rate_basis_points',
    'lastCrashAt': 'last_crash_at',
    'capStatus': 'cap_status',
  },
);

Map<String, dynamic> _$CrashSummaryToJson(CrashSummary instance) =>
    <String, dynamic>{
      'total_events': instance.totalEvents,
      'group_count': instance.groupCount,
      'symbolicated_events': instance.symbolicatedEvents,
      'launch_count': instance.launchCount,
      'crash_rate_basis_points': instance.crashRateBasisPoints,
      'last_crash_at': instance.lastCrashAt?.toIso8601String(),
      'cap_status': instance.capStatus?.toJson(),
    };

CrashStackFrame _$CrashStackFrameFromJson(Map<String, dynamic> json) =>
    $checkedCreate('CrashStackFrame', json, ($checkedConvert) {
      final val = CrashStackFrame(
        imageKind: $checkedConvert('image_kind', (v) => v as String),
        pcOffset: $checkedConvert('pc_offset', (v) => (v as num).toInt()),
        symbol: $checkedConvert('symbol', (v) => v as String?),
      );
      return val;
    }, fieldKeyMap: const {'imageKind': 'image_kind', 'pcOffset': 'pc_offset'});

Map<String, dynamic> _$CrashStackFrameToJson(CrashStackFrame instance) =>
    <String, dynamic>{
      'image_kind': instance.imageKind,
      'pc_offset': instance.pcOffset,
      'symbol': instance.symbol,
    };

CrashGroupSummary _$CrashGroupSummaryFromJson(
  Map<String, dynamic> json,
) => $checkedCreate(
  'CrashGroupSummary',
  json,
  ($checkedConvert) {
    final val = CrashGroupSummary(
      id: $checkedConvert('id', (v) => (v as num).toInt()),
      releaseId: $checkedConvert('release_id', (v) => (v as num).toInt()),
      releaseVersion: $checkedConvert('release_version', (v) => v as String),
      platform: $checkedConvert('platform', (v) => v as String),
      patchNumber: $checkedConvert('patch_number', (v) => (v as num).toInt()),
      signature: $checkedConvert('signature', (v) => v as String),
      title: $checkedConvert('title', (v) => v as String),
      frames: $checkedConvert(
        'frames',
        (v) => (v as List<dynamic>)
            .map((e) => CrashStackFrame.fromJson(e as Map<String, dynamic>))
            .toList(),
      ),
      eventCount: $checkedConvert('event_count', (v) => (v as num).toInt()),
      firstSeenAt: $checkedConvert(
        'first_seen_at',
        (v) => DateTime.parse(v as String),
      ),
      lastSeenAt: $checkedConvert(
        'last_seen_at',
        (v) => DateTime.parse(v as String),
      ),
      exceptionClassId: $checkedConvert(
        'exception_class_id',
        (v) => (v as num?)?.toInt(),
      ),
    );
    return val;
  },
  fieldKeyMap: const {
    'releaseId': 'release_id',
    'releaseVersion': 'release_version',
    'patchNumber': 'patch_number',
    'eventCount': 'event_count',
    'firstSeenAt': 'first_seen_at',
    'lastSeenAt': 'last_seen_at',
    'exceptionClassId': 'exception_class_id',
  },
);

Map<String, dynamic> _$CrashGroupSummaryToJson(CrashGroupSummary instance) =>
    <String, dynamic>{
      'id': instance.id,
      'release_id': instance.releaseId,
      'release_version': instance.releaseVersion,
      'platform': instance.platform,
      'patch_number': instance.patchNumber,
      'signature': instance.signature,
      'title': instance.title,
      'exception_class_id': instance.exceptionClassId,
      'frames': instance.frames.map((e) => e.toJson()).toList(),
      'event_count': instance.eventCount,
      'first_seen_at': instance.firstSeenAt.toIso8601String(),
      'last_seen_at': instance.lastSeenAt.toIso8601String(),
    };

CrashGroupsPage _$CrashGroupsPageFromJson(Map<String, dynamic> json) =>
    $checkedCreate('CrashGroupsPage', json, ($checkedConvert) {
      final val = CrashGroupsPage(
        groups: $checkedConvert(
          'groups',
          (v) => (v as List<dynamic>)
              .map((e) => CrashGroupSummary.fromJson(e as Map<String, dynamic>))
              .toList(),
        ),
        nextCursor: $checkedConvert('next_cursor', (v) => v as String?),
      );
      return val;
    }, fieldKeyMap: const {'nextCursor': 'next_cursor'});

Map<String, dynamic> _$CrashGroupsPageToJson(CrashGroupsPage instance) =>
    <String, dynamic>{
      'groups': instance.groups.map((e) => e.toJson()).toList(),
      'next_cursor': ?instance.nextCursor,
    };

CrashEvent _$CrashEventFromJson(Map<String, dynamic> json) => $checkedCreate(
  'CrashEvent',
  json,
  ($checkedConvert) {
    final val = CrashEvent(
      id: $checkedConvert('id', (v) => (v as num).toInt()),
      releaseId: $checkedConvert('release_id', (v) => (v as num).toInt()),
      platform: $checkedConvert('platform', (v) => v as String),
      patchNumber: $checkedConvert('patch_number', (v) => (v as num).toInt()),
      arch: $checkedConvert('arch', (v) => v as String),
      rawFrames: $checkedConvert(
        'raw_frames',
        (v) => (v as List<dynamic>)
            .map((e) => CrashStackFrame.fromJson(e as Map<String, dynamic>))
            .toList(),
      ),
      isSymbolicated: $checkedConvert('is_symbolicated', (v) => v as bool),
      occurredAt: $checkedConvert(
        'occurred_at',
        (v) => DateTime.parse(v as String),
      ),
      createdAt: $checkedConvert(
        'created_at',
        (v) => DateTime.parse(v as String),
      ),
      exceptionClassId: $checkedConvert(
        'exception_class_id',
        (v) => (v as num?)?.toInt(),
      ),
      signal: $checkedConvert('signal', (v) => (v as num?)?.toInt()),
      symbolicatedFrames: $checkedConvert(
        'symbolicated_frames',
        (v) => (v as List<dynamic>?)
            ?.map((e) => CrashStackFrame.fromJson(e as Map<String, dynamic>))
            .toList(),
      ),
    );
    return val;
  },
  fieldKeyMap: const {
    'releaseId': 'release_id',
    'patchNumber': 'patch_number',
    'rawFrames': 'raw_frames',
    'isSymbolicated': 'is_symbolicated',
    'occurredAt': 'occurred_at',
    'createdAt': 'created_at',
    'exceptionClassId': 'exception_class_id',
    'symbolicatedFrames': 'symbolicated_frames',
  },
);

Map<String, dynamic> _$CrashEventToJson(CrashEvent instance) =>
    <String, dynamic>{
      'id': instance.id,
      'release_id': instance.releaseId,
      'platform': instance.platform,
      'patch_number': instance.patchNumber,
      'arch': instance.arch,
      'exception_class_id': instance.exceptionClassId,
      'signal': instance.signal,
      'raw_frames': instance.rawFrames.map((e) => e.toJson()).toList(),
      'symbolicated_frames': instance.symbolicatedFrames
          ?.map((e) => e.toJson())
          .toList(),
      'is_symbolicated': instance.isSymbolicated,
      'occurred_at': instance.occurredAt.toIso8601String(),
      'created_at': instance.createdAt.toIso8601String(),
    };

CrashGroupDetail _$CrashGroupDetailFromJson(Map<String, dynamic> json) =>
    $checkedCreate('CrashGroupDetail', json, ($checkedConvert) {
      final val = CrashGroupDetail(
        group: $checkedConvert(
          'group',
          (v) => CrashGroupSummary.fromJson(v as Map<String, dynamic>),
        ),
        recentEvents: $checkedConvert(
          'recent_events',
          (v) => (v as List<dynamic>)
              .map((e) => CrashEvent.fromJson(e as Map<String, dynamic>))
              .toList(),
        ),
      );
      return val;
    }, fieldKeyMap: const {'recentEvents': 'recent_events'});

Map<String, dynamic> _$CrashGroupDetailToJson(CrashGroupDetail instance) =>
    <String, dynamic>{
      'group': instance.group.toJson(),
      'recent_events': instance.recentEvents.map((e) => e.toJson()).toList(),
    };
