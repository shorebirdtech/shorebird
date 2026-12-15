import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/crashes/crash_models.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// A reference to a [CrashApiClient] instance.
final crashApiClientRef = create(CrashApiClient.new);

/// The [CrashApiClient] instance available in the current zone.
CrashApiClient get crashApiClient => read(crashApiClientRef);

/// Client for Shorebird's crash reporting API endpoints.
class CrashApiClient {
  /// Creates a [CrashApiClient].
  const CrashApiClient();

  static const _maxUnknownErrorBodyLength = 200;

  /// Fetches the aggregate crash summary for [appId].
  Future<CrashSummary> getSummary({
    required String appId,
    int? releaseId,
    String? platform,
    DateTime? since,
  }) async {
    final json = await _getJson(
      ['apps', appId, 'crashes', 'summary'],
      queryParameters: {
        if (releaseId != null) 'release_id': '$releaseId',
        'platform': ?platform,
        if (since != null) 'since': since.toUtc().toIso8601String(),
      },
    );
    return CrashSummary.fromJson(json);
  }

  /// Fetches a cursor-paginated page of crash groups for [appId].
  Future<CrashGroupsPage> getGroups({
    required String appId,
    int? releaseId,
    String? platform,
    int? patchNumber,
    int? perPage,
    String? cursor,
  }) async {
    final json = await _getJson(
      ['apps', appId, 'crashes', 'groups'],
      queryParameters: {
        if (releaseId != null) 'release_id': '$releaseId',
        'platform': ?platform,
        if (patchNumber != null) 'patch_number': '$patchNumber',
        if (perPage != null) 'per_page': '$perPage',
        'cursor': ?cursor,
      },
    );
    return CrashGroupsPage.fromJson(json);
  }

  /// Fetches crash group [groupId] and its recent events for [appId].
  Future<CrashGroupDetail> getGroup({
    required String appId,
    required int groupId,
    int? eventsLimit,
  }) async {
    final json = await _getJson(
      ['apps', appId, 'crashes', 'groups', '$groupId'],
      queryParameters: {
        if (eventsLimit != null) 'events_limit': '$eventsLimit',
      },
    );
    return CrashGroupDetail.fromJson(json);
  }

  Future<Map<String, dynamic>> _getJson(
    List<String> pathSegments, {
    Map<String, String> queryParameters = const {},
  }) async {
    final client = codePushClientWrapper.codePushClient;
    final baseUri = client.apiBaseUri;
    final uri = baseUri.replace(
      pathSegments: [
        ...baseUri.pathSegments.where((s) => s.isNotEmpty),
        ...pathSegments,
      ],
      queryParameters: queryParameters.isEmpty ? null : queryParameters,
    );

    final streamed = await client.send(http.Request('GET', uri));
    final response = await http.Response.fromStream(streamed);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final decoded = json.decode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw CodePushException(
        message: 'Unexpected response format from ${uri.path}.',
        statusCode: response.statusCode,
      );
    }
    return decoded;
  }

  CodePushException _parseErrorResponse(int statusCode, String body) {
    final builder = switch (statusCode) {
      HttpStatus.conflict => CodePushConflictException.new,
      HttpStatus.notFound => CodePushNotFoundException.new,
      HttpStatus.upgradeRequired => CodePushUpgradeRequiredException.new,
      HttpStatus.forbidden => CodePushForbiddenException.new,
      _ => CodePushException.new,
    };

    try {
      final decoded = json.decode(body);
      if (decoded is Map<String, dynamic>) {
        final error = ErrorResponse.fromJson(decoded);
        return builder(
          message: error.message,
          details: error.details,
          statusCode: statusCode,
          response: error,
        );
      }
    } on Exception {
      // Fall through to generic HTTP status error below.
    }
    return builder(
      message: 'An unknown error occurred. (HTTP $statusCode)',
      details: _truncateBody(body),
      statusCode: statusCode,
    );
  }

  static String? _truncateBody(String body) {
    final collapsed = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (collapsed.isEmpty) return null;
    if (collapsed.length <= _maxUnknownErrorBodyLength) return collapsed;
    return '${collapsed.substring(0, _maxUnknownErrorBodyLength)}...';
  }
}
