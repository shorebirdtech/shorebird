import 'dart:convert';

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
    client.checkSuccess(response);

    final decoded = json.decode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw CodePushException(
        message: 'Unexpected response format from ${uri.path}.',
        statusCode: response.statusCode,
      );
    }
    return decoded;
  }
}
