import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:shorebird_code_push_client/src/version.dart';

/// {@template code_push_exception}
/// Base class for all CodePush exceptions.
/// {@endtemplate}
class CodePushException implements Exception {
  /// {@macro code_push_exception}
  const CodePushException({
    required this.message,
    this.details,
    this.statusCode,
    this.response,
  });

  /// The message associated with the exception.
  final String message;

  /// The details associated with the exception.
  final String? details;

  /// The HTTP status code of the failed response, or null when the failure
  /// did not come from an HTTP response.
  final int? statusCode;

  /// The server's [ErrorResponse], or null when the response body was not
  /// one.
  final ErrorResponse? response;

  /// The machine-readable error code from the server's [ErrorResponse]
  /// (e.g. `shorebird_plan_insufficient_tier`), or null when the response
  /// body was not an [ErrorResponse].
  String? get code => response?.code;

  /// A page documenting the API and its errors, from the server's
  /// [ErrorResponse], or null when the server did not send one.
  Uri? get documentationUrl => response?.documentationUrl;

  @override
  String toString() => '$message${details != null ? '\n$details' : ''}';
}

/// {@template code_push_forbidden_exception}
/// Exception thrown when a 403 response is received.
/// {@endtemplate}
class CodePushForbiddenException extends CodePushException {
  /// {@macro code_push_forbidden_exception}
  CodePushForbiddenException({
    required super.message,
    super.details,
    super.statusCode,
    super.response,
  });
}

/// {@template code_push_conflict_exception}
/// Exception thrown when a 409 response is received.
/// {@endtemplate}
class CodePushConflictException extends CodePushException {
  /// {@macro code_push_conflict_exception}
  const CodePushConflictException({
    required super.message,
    super.details,
    super.statusCode,
    super.response,
  });
}

/// {@template code_push_not_found_exception}
/// Exception thrown when a 404 response is received.
/// {@endtemplate}
class CodePushNotFoundException extends CodePushException {
  /// {@macro code_push_not_found_exception}
  CodePushNotFoundException({
    required super.message,
    super.details,
    super.statusCode,
    super.response,
  });
}

/// {@template code_push_upgrade_required_exception}
/// Exception thrown when a 426 response is received.
/// {@endtemplate}
class CodePushUpgradeRequiredException extends CodePushException {
  /// {@macro code_push_upgrade_required_exception}
  const CodePushUpgradeRequiredException({
    required super.message,
    super.details,
    super.statusCode,
    super.response,
  });
}

/// {@template code_push_upload_exception}
/// Exception thrown when uploading an artifact's bytes to storage fails.
///
/// [statusCode] is the storage service's, not the Shorebird API's, so this is
/// never one of the API status exceptions (a storage 409 is not an API
/// conflict).
/// {@endtemplate}
class CodePushUploadException extends CodePushException {
  /// {@macro code_push_upload_exception}
  const CodePushUploadException({required super.message, super.statusCode});
}

/// A wrapper around [http.Client] that ensures all outbound requests
/// are consistent.
/// For example, all requests include the standard `x-version` header.
///
/// Every response from [_apiHost] carrying a [CodePushClient.noticeHeader] is
/// passed to [_onNotice]. Other hosts, such as signed storage URLs, are not
/// ours to speak for.
class _CodePushHttpClient extends http.BaseClient {
  _CodePushHttpClient(
    this._client,
    this._headers,
    this._onNotice,
    this._apiHost,
  );

  final http.Client _client;

  final Map<String, String> _headers;

  final void Function(String notice)? _onNotice;

  final String _apiHost;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    request.headers.addAll(_headers);
    final response = await _client.send(request);
    final notice = response.headers[CodePushClient.noticeHeader];
    if (notice != null && notice.isNotEmpty && request.url.host == _apiHost) {
      parseNotices(notice).forEach((n) => _onNotice?.call(n));
    }
    return response;
  }

  @override
  void close() {
    _client.close();
    super.close();
  }
}

/// {@template code_push_client}
/// Dart client for the Shorebird CodePush API.
/// {@endtemplate}
class CodePushClient {
  /// {@macro code_push_client}
  CodePushClient({
    http.Client? httpClient,
    Uri? hostedUri,
    Map<String, String>? customHeaders,
    void Function(String notice)? onNotice,
    @visibleForTesting
    Duration uploadRetryBaseDelay = const Duration(seconds: 1),
  }) : this._(
         httpClient: httpClient,
         hostedUri: hostedUri ?? Uri.https('api.shorebird.dev'),
         customHeaders: customHeaders,
         onNotice: onNotice,
         uploadRetryBaseDelay: uploadRetryBaseDelay,
       );

  CodePushClient._({
    required http.Client? httpClient,
    required this.hostedUri,
    required Map<String, String>? customHeaders,
    required void Function(String notice)? onNotice,
    required Duration uploadRetryBaseDelay,
  }) : _httpClient = _CodePushHttpClient(
         httpClient ?? http.Client(),
         {...standardHeaders, ...?customHeaders},
         onNotice,
         hostedUri.host,
       ),
       _uploadRetryBaseDelay = uploadRetryBaseDelay;

  /// The response header carrying notices for the customer, such as a warning
  /// that patches are near the account's install limit. Its value is an
  /// RFC 9651 Structured Field List of Strings, one sentence per notice, to
  /// show as is; `onNotice` receives each (see [parseNotices]).
  ///
  /// A header, rather than a field on each response, so any response can
  /// carry one and clients that predate it ignore it: the way Heroku's CLI
  /// shows `Warning-Message` and npm shows `npm-notice`. Lowercase, as
  /// `package:http` reports header names.
  static const noticeHeader = 'shorebird-notice';

  /// The standard headers applied to all requests.
  @visibleForTesting
  static const standardHeaders = <String, String>{'x-version': packageVersion};

  /// The default error message to use when an unknown error occurs.
  @visibleForTesting
  static const unknownErrorMessage = 'An unknown error occurred.';

  /// The message used when the server returns a non-2xx response whose body is
  /// not a JSON [ErrorResponse] -- typically an HTML or plain-text error page
  /// served by Cloud Run or the load balancer rather than by our API. The
  /// status code is the only thing that distinguishes these failures from one
  /// another, so it belongs in the message.
  @visibleForTesting
  static String unknownErrorMessageFor(int statusCode) =>
      '$unknownErrorMessage (HTTP $statusCode)';

  /// The maximum number of characters of an unparseable error body to surface
  /// as exception details.
  static const _maxUnknownErrorBodyLength = 200;

  /// The status GCS returns ("Resume Incomplete") between resumable chunks.
  static const _resumeIncompleteStatus = 308;

  /// The maximum number of consecutive failures tolerated while uploading a
  /// single resumable session before the upload is abandoned.
  static const _maxUploadFailures = 5;

  final http.Client _httpClient;

  /// The base delay for exponential backoff between resumable upload retries.
  /// Doubles with each consecutive failure.
  final Duration _uploadRetryBaseDelay;

  /// The hosted uri for the Shorebird CodePush API.
  final Uri hostedUri;

  Uri get _v1 => apiBaseUri;

  /// The base URI of every API route: [hostedUri] followed by `/api/v1`.
  Uri get apiBaseUri => Uri.parse('$hostedUri/api/v1');

  /// Sends [request] as-is, with the headers and authentication every other
  /// method on this client uses, and returns the response unchecked.
  ///
  /// For callers that build their own requests, such as `shorebird api`.
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _httpClient.send(request);

  /// Fetches the currently logged-in user.
  Future<PrivateUser?> getCurrentUser() async {
    final uri = Uri.parse('$_v1/users/me');
    final response = await _httpClient.get(uri);

    if (response.statusCode == HttpStatus.notFound) {
      return null;
    } else if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return PrivateUser.fromJson(json);
  }

  /// Fetches the plan level for the currently logged-in user, e.g. `free`,
  /// `pro`, `business` or `enterprise`.
  ///
  /// The plan itself is a server-local model with billing fields that are
  /// deliberately not part of this package, so only the level is read here.
  /// Returns null if the server does not report one.
  Future<String?> getPlanLevel() async {
    final response = await _httpClient.get(Uri.parse('$_v1/plan'));

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return json['level'] as String?;
  }

  /// The plan the currently logged-in user's own account is on, with its
  /// overage settings.
  Future<Plan> getPlan() async {
    final response = await _httpClient.get(Uri.parse('$_v1/plan'));

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return Plan.fromJson(json.decode(response.body) as Map<String, dynamic>);
  }

  /// Changes the overage settings on the billing account the currently
  /// logged-in user owns. A null argument leaves that setting unchanged;
  /// [removeOverageSpendCap] removes the spending cap.
  Future<void> updateOverageSettings({
    bool? patchOverageEnabled,
    bool? appOverageEnabled,
    int? overageSpendCapCents,
    bool removeOverageSpendCap = false,
  }) async {
    final response = await _httpClient.patch(
      Uri.parse('$_v1/users/me'),
      body: json.encode(
        UpdateUserRequest(
          patchOverageEnabled: patchOverageEnabled,
          appOverageEnabled: appOverageEnabled,
          overageSpendCapCents: overageSpendCapCents,
          removeOverageSpendCap: removeOverageSpendCap ? true : null,
        ).toJson(),
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Creates a Stripe billing portal session on the currently logged-in
  /// user's own Stripe customer and returns its URL. Stripe sends the
  /// person to [returnUrl] when they leave. With [paymentMethodUpdate], the
  /// portal opens straight on the payment method form.
  Future<Uri> createBillingPortalSession({
    required Uri returnUrl,
    bool paymentMethodUpdate = false,
  }) async {
    final response = await _httpClient.post(
      Uri.parse('$_v1/users/me/billing/portal'),
      body: json.encode(
        CreateBillingPortalSessionRequest(
          returnUrl: returnUrl,
          flow: paymentMethodUpdate
              ? CreateBillingPortalSessionRequest.flowValue
              : null,
        ).toJson(),
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return CreateBillingPortalSession200Response.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    ).url;
  }

  /// Sets the currently logged-in user's display name to [displayName].
  Future<void> updateCurrentUser({required String displayName}) async {
    final response = await _httpClient.patch(
      Uri.parse('$_v1/users/me'),
      body: json.encode({'display_name': displayName}),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Whether the currently logged-in user receives email notifications.
  Future<bool> getEmailNotificationsEnabled() async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/users/me/notification_preferences'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final body = json.decode(response.body) as Map<String, dynamic>;
    final preferences = body['preferences'] as Map<String, dynamic>;
    return preferences['are_email_notifications_enabled'] as bool;
  }

  /// Turns the currently logged-in user's email notifications on or off.
  Future<void> setEmailNotificationsEnabled({required bool enabled}) async {
    final response = await _httpClient.patch(
      Uri.parse('$_v1/users/me/notification_preferences'),
      body: json.encode({'are_email_notifications_enabled': enabled}),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Create a new artifact for a specific [patchId].
  Future<void> createPatchArtifact({
    required String artifactPath,
    required String appId,
    required int patchId,
    required String arch,
    required ReleasePlatform platform,
    required String hash,
    String? hashSignature,
    String? podfileLockHash,
    String? packageResolvedHash,
    String? pluginSwiftPackageHash,
  }) async {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$_v1/apps/$appId/patches/$patchId/artifacts'),
    );
    final file = await http.MultipartFile.fromPath('file', artifactPath);
    request.fields.addAll({
      'arch': arch,
      'platform': platform.name,
      'hash': hash,
      'size': '${file.length}',
      'hash_signature': ?hashSignature,
      'podfile_lock_hash': ?podfileLockHash,
      'package_resolved_hash': ?packageResolvedHash,
      'plugin_swift_package_hash': ?pluginSwiftPackageHash,
    });
    final response = await _httpClient.send(request);
    final body = await response.stream.bytesToString();

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, body);
    }

    final decoded = CreatePatchArtifactResponse.fromJson(
      json.decode(body) as Map<String, dynamic>,
    );

    await _uploadArtifact(
      artifactPath: artifactPath,
      multipartFile: file,
      url: decoded.url,
      uploadMethod: decoded.uploadMethod,
    );
  }

  /// Create a new artifact for a specific [releaseId].
  Future<void> createReleaseArtifact({
    required String artifactPath,
    required String appId,
    required int releaseId,
    required String arch,
    required ReleasePlatform platform,
    required String hash,
    required bool canSideload,
    required String? podfileLockHash,
    String? packageResolvedHash,
    String? pluginSwiftPackageHash,
    ArtifactSigningRequest? signing,
  }) async {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$_v1/apps/$appId/releases/$releaseId/artifacts'),
    );
    final file = await http.MultipartFile.fromPath('file', artifactPath);

    // `toJson` returns proper JSON types; multipart fields are always
    // strings on the wire. Drop null-valued keys so absent-optional
    // fields don't send the literal string "null" (previously handled
    // by `@JsonKey(includeIfNull: false)` in the handwritten model).
    // An object-valued field (`signing`) travels as one JSON-encoded field.
    final payload = <String, String>{
      for (final entry in CreateReleaseArtifactRequest(
        arch: arch,
        platform: platform,
        hash: hash,
        size: file.length,
        canSideload: canSideload,
        filename: p.basename(artifactPath),
        podfileLockHash: podfileLockHash,
        packageResolvedHash: packageResolvedHash,
        pluginSwiftPackageHash: pluginSwiftPackageHash,
        signing: signing,
      ).toJson().entries)
        if (entry.value case final Map<String, dynamic> value)
          entry.key: json.encode(value)
        else if (entry.value != null)
          entry.key: '${entry.value}',
    };
    request.fields.addAll(payload);

    final response = await _httpClient.send(request);
    final body = await response.stream.bytesToString();

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, body);
    }

    final decoded = CreateReleaseArtifactResponse.fromJson(
      json.decode(body) as Map<String, dynamic>,
    );

    await _uploadArtifact(
      artifactPath: artifactPath,
      multipartFile: file,
      url: decoded.url,
      uploadMethod: decoded.uploadMethod,
    );
  }

  /// Uploads an artifact's bytes to storage using the method the server
  /// selected in the create response.
  Future<void> _uploadArtifact({
    required String artifactPath,
    required http.MultipartFile multipartFile,
    required String url,
    required ArtifactUploadMethod? uploadMethod,
  }) async {
    if (uploadMethod == ArtifactUploadMethod.resumable) {
      await _resumableUpload(
        sessionUri: Uri.parse(url),
        artifactPath: artifactPath,
      );
      return;
    }

    // Legacy single multipart POST. Remove once the server no longer returns
    // ArtifactUploadMethod.multipart (i.e. all supported clients are new
    // enough to receive a resumable session).
    final uploadRequest = http.MultipartRequest('POST', Uri.parse(url))
      ..files.add(multipartFile);
    final uploadResponse = await _httpClient.send(uploadRequest);
    if (!uploadResponse.isSuccess) {
      throw _uploadFailed(uploadResponse);
    }
  }

  /// Uploads [artifactPath] to a GCS resumable session at [sessionUri] by
  /// PUTing the bytes in fixed-size chunks with a `Content-Range` header,
  /// resuming from the last byte GCS acknowledged if a chunk fails. The
  /// session was initiated (and size-bound) server-side.
  Future<void> _resumableUpload({
    required Uri sessionUri,
    required String artifactPath,
  }) async {
    // GCS requires chunk sizes to be a multiple of 256 KiB (except the last).
    const chunkSize = 8 * 1024 * 1024;

    final file = File(artifactPath);
    final total = await file.length();
    final raf = await file.open();
    var failures = 0;
    try {
      var offset = 0;
      while (offset < total || total == 0) {
        final List<int> chunk;
        final String contentRange;
        if (total == 0) {
          chunk = const [];
          contentRange = 'bytes */0';
        } else {
          final end = offset + chunkSize < total ? offset + chunkSize : total;
          await raf.setPosition(offset);
          chunk = await raf.read(end - offset);
          contentRange = 'bytes $offset-${end - 1}/$total';
        }

        final http.StreamedResponse response;
        try {
          response = await _httpClient.send(
            http.Request('PUT', sessionUri)
              ..bodyBytes = chunk
              ..headers['content-range'] = contentRange,
          );
        } on Exception {
          // Network failure mid-chunk: back off, ask GCS how far it got, and
          // resume from there.
          if (++failures > _maxUploadFailures) rethrow;
          await _backoff(failures);
          if (total > 0) {
            offset = await _queryResumeOffset(sessionUri, total);
          }
          continue;
        }

        final status = response.statusCode;
        await response.stream.drain<void>();

        if (status == HttpStatus.ok || status == HttpStatus.created) return;

        if (status == _resumeIncompleteStatus) {
          // A 308 reports GCS's stored byte count in the `range` header. Its
          // absence means GCS has no bytes yet, so we must restart from 0
          // (per the resumable upload status-check docs). Treat a lack of
          // forward progress as a failure so a stuck session can't spin
          // forever.
          final next = _parseRangeEnd(response.headers['range']) ?? 0;
          if (next > offset) {
            failures = 0;
          } else if (++failures > _maxUploadFailures) {
            throw _uploadFailed(response);
          } else {
            await _backoff(failures);
          }
          offset = next;
        } else if (status >= HttpStatus.internalServerError) {
          // Transient server error (5xx): recover the same way as a mid-chunk
          // network failure — back off, then resume from where GCS left off
          // rather than re-sending bytes it has already persisted.
          if (++failures > _maxUploadFailures) throw _uploadFailed(response);
          await _backoff(failures);
          if (total > 0) {
            offset = await _queryResumeOffset(sessionUri, total);
          }
        } else {
          throw _uploadFailed(response);
        }
      }
    } finally {
      await raf.close();
    }
  }

  /// Waits with exponential backoff before retrying a resumable upload,
  /// doubling [_uploadRetryBaseDelay] with each consecutive [failures].
  Future<void> _backoff(int failures) =>
      Future<void>.delayed(_uploadRetryBaseDelay * (1 << (failures - 1)));

  /// Queries a resumable [sessionUri] for the number of bytes GCS has received
  /// so far, returning the offset to resume from.
  Future<int> _queryResumeOffset(Uri sessionUri, int total) async {
    final response = await _httpClient.send(
      http.Request('PUT', sessionUri)
        ..headers['content-range'] = 'bytes */$total',
    );
    final status = response.statusCode;
    await response.stream.drain<void>();
    if (status == HttpStatus.ok || status == HttpStatus.created) return total;
    if (status == _resumeIncompleteStatus) {
      return _parseRangeEnd(response.headers['range']) ?? 0;
    }
    throw _uploadFailed(response);
  }

  /// Parses the next byte offset from a GCS `Range: bytes=0-X` header,
  /// returning `X + 1`, or null if the header is absent/malformed.
  int? _parseRangeEnd(String? range) {
    if (range == null) return null;
    final dash = range.lastIndexOf('-');
    if (dash == -1) return null;
    final last = int.tryParse(range.substring(dash + 1));
    return last == null ? null : last + 1;
  }

  /// The exception thrown when an artifact upload request fails.
  CodePushUploadException _uploadFailed(http.BaseResponse response) {
    final reason = response.reasonPhrase;
    return CodePushUploadException(
      message: 'Failed to upload artifact ($reason ${response.statusCode})',
      statusCode: response.statusCode,
    );
  }

  /// Create a new app with the provided [displayName].
  /// Returns the newly created app.
  Future<App> createApp({
    required int organizationId,
    required String displayName,
  }) async {
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps'),
      body: json.encode(
        CreateAppRequest(
          organizationId: organizationId,
          displayName: displayName,
        ).toJson(),
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
    final body = json.decode(response.body) as Map<String, dynamic>;
    return App.fromJson(body);
  }

  /// Create a new channel for the app with the provided [appId].
  Future<Channel> createChannel({
    required String appId,
    required String channel,
  }) async {
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps/$appId/channels'),
      body: json.encode({'channel': channel}),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
    final body = json.decode(response.body) as Map<String, dynamic>;
    return Channel.fromJson(body);
  }

  /// Create a new patch for the given [releaseId].
  ///
  /// Patches for other platforms created on the release with the same
  /// [linkKey] can share its number. [gitSha] and [gitDirty] record the commit
  /// the patch was built from.
  Future<CreatePatchResponse> createPatch({
    required String appId,
    required int releaseId,
    required Json metadata,
    ReleasePlatform? platform,
    String? linkKey,
    String? gitSha,
    bool? gitDirty,
  }) async {
    final request = CreatePatchRequest(
      releaseId: releaseId,
      metadata: metadata,
      platform: platform,
      linkKey: linkKey,
      gitSha: gitSha,
      gitDirty: gitDirty,
    );
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps/$appId/patches'),
      body: json.encode(request.toJson()),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final body = json.decode(response.body) as Map<String, dynamic>;
    return CreatePatchResponse.fromJson(body);
  }

  /// Registers one architecture's symbol file for [releaseId] and uploads
  /// the compressed bytes at [symbolsPath].
  Future<void> createReleaseSymbols({
    required String appId,
    required int releaseId,
    required ReleasePlatform platform,
    required String arch,
    required SymbolsFormat format,
    required SymbolsCompression compression,
    required String symbolsPath,
  }) => _createSymbols(
    uri: Uri.parse('$_v1/apps/$appId/releases/$releaseId/symbols'),
    platform: platform,
    arch: arch,
    format: format,
    compression: compression,
    symbolsPath: symbolsPath,
  );

  /// Registers one architecture's symbol file for [patchId] and uploads the
  /// compressed bytes at [symbolsPath].
  Future<void> createPatchSymbols({
    required String appId,
    required int patchId,
    required ReleasePlatform platform,
    required String arch,
    required SymbolsFormat format,
    required SymbolsCompression compression,
    required String symbolsPath,
  }) => _createSymbols(
    uri: Uri.parse('$_v1/apps/$appId/patches/$patchId/symbols'),
    platform: platform,
    arch: arch,
    format: format,
    compression: compression,
    symbolsPath: symbolsPath,
  );

  /// POSTs a [CreateSymbolsRequest] to [uri] and PUTs [symbolsPath] to the
  /// session the server opens.
  ///
  /// A symbol file has no artifact row, so the response carries only the
  /// session URI: the server addresses the object by the platform, arch and
  /// format declared here, and a second upload of the same three replaces
  /// the first.
  Future<void> _createSymbols({
    required Uri uri,
    required ReleasePlatform platform,
    required String arch,
    required SymbolsFormat format,
    required SymbolsCompression compression,
    required String symbolsPath,
  }) async {
    final request = CreateSymbolsRequest(
      platform: platform,
      arch: arch,
      format: format,
      compression: compression,
      size: await File(symbolsPath).length(),
    );
    final response = await _httpClient.post(
      uri,
      body: json.encode(request.toJson()),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final decoded = CreateSymbolsResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );

    await _resumableUpload(
      sessionUri: Uri.parse(decoded.url),
      artifactPath: symbolsPath,
    );
  }

  /// Requests resumable upload sessions for the patch asset [blobs] belonging
  /// to [patchId].
  Future<CreatePatchAssetUploadsResponse> createPatchAssetUploads({
    required String appId,
    required int patchId,
    required List<PatchAssetBlobUploadRequest> blobs,
  }) async {
    final request = CreatePatchAssetUploadsRequest(blobs: blobs);
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps/$appId/patches/$patchId/assets/uploads'),
      body: json.encode(request.toJson()),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final body = json.decode(response.body) as Map<String, dynamic>;
    return CreatePatchAssetUploadsResponse.fromJson(body);
  }

  /// Uploads the asset blob file at [path] to [upload], the resumable session
  /// returned by [createPatchAssetUploads].
  Future<void> uploadPatchAssetBlob({
    required PatchAssetBlobUpload upload,
    required String path,
  }) => _resumableUpload(sessionUri: Uri.parse(upload.url), artifactPath: path);

  /// Commits the Flutter asset manifest [assets] for [patchId].
  ///
  /// When the release uses customer signing, pass the base64-encoded
  /// [hashSignature] over the canonical manifest SHA-256 hash.
  Future<CommitPatchAssetManifestResponse> commitPatchAssets({
    required String appId,
    required int patchId,
    required Map<String, PatchAssetManifestEntry> assets,
    String? hashSignature,
  }) async {
    final request = CommitPatchAssetManifestRequest(
      assets: assets,
      hashSignature: hashSignature,
    );
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps/$appId/patches/$patchId/assets/commit'),
      body: json.encode(request.toJson()),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final body = json.decode(response.body) as Map<String, dynamic>;
    return CommitPatchAssetManifestResponse.fromJson(body);
  }

  /// Records a `shorebird release` or `shorebird patch` run of the app with
  /// the provided [appId] in its build history.
  Future<CreateBuildRunResponse> createBuildRun({
    required String appId,
    required CreateBuildRunRequest request,
  }) async {
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps/$appId/runs'),
      body: json.encode(request.toJson()),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return CreateBuildRunResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Links the run [runId] of the app with the provided [appId], recorded
  /// when its build ended (see [createBuildRun]), to [releaseId], the
  /// release its build was published as.
  ///
  /// The run must be a `release` run that succeeded outside a dry run, and
  /// the release must already have the run's platform, so call this once
  /// the release is published on it. Linking the release the run already
  /// names succeeds. The server refuses with a 409 (a [CodePushException]
  /// carrying its code) when the run can't be linked
  /// (`build_run_not_linkable`), already names another release
  /// (`build_run_already_linked`), or the release lacks the run's platform
  /// (`build_run_platform_mismatch`).
  Future<void> updateBuildRun({
    required String appId,
    required int runId,
    required int releaseId,
  }) async {
    final response = await _httpClient.patch(
      Uri.parse('$_v1/apps/$appId/runs/$runId'),
      body: json.encode(UpdateBuildRunRequest(releaseId: releaseId).toJson()),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Uploads the file at [path] to [upload], the session the server opened
  /// for one of a run's artifacts in [CreateBuildRunResponse.artifactUploads].
  Future<void> uploadRunArtifact({
    required RunArtifactUpload upload,
    required String path,
  }) => _resumableUpload(sessionUri: upload.uploadUrl, artifactPath: path);

  /// Create a new release for the app with the provided [appId].
  Future<Release> createRelease({
    required String appId,
    required String version,
    required String flutterRevision,
    String? flutterVersion,
    String? displayName,
    List<String>? patchGroups,
  }) async {
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps/$appId/releases'),
      body: json.encode({
        'version': version,
        'flutter_revision': flutterRevision,
        'flutter_version': ?flutterVersion,
        'display_name': ?displayName,
        'patch_groups': ?patchGroups,
      }),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
    final body = json.decode(response.body) as Map<String, dynamic>;
    final createReleaseResponse = CreateReleaseResponse.fromJson(body);
    return createReleaseResponse.release;
  }

  /// Updates the specified release's status to [status].
  Future<void> updateReleaseStatus({
    required String appId,
    required int releaseId,
    required ReleasePlatform platform,
    required ReleaseStatus status,
    Json? metadata,
    List<String>? patchGroups,
  }) async {
    final response = await _httpClient.patch(
      Uri.parse('$_v1/apps/$appId/releases/$releaseId'),
      body: json.encode(
        UpdateReleaseRequest(
          status: status,
          platform: platform,
          metadata: metadata,
          patchGroups: patchGroups,
        ).toJson(),
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Lists all patch groups for [appId], newest first, following every page.
  Future<List<PatchGroup>> getPatchGroups({required String appId}) =>
      _getEveryPage(
        Uri.parse('$_v1/apps/$appId/patch-groups'),
        (json) {
          final page = GetPatchGroupsResponse.fromJson(json);
          return (items: page.patchGroups, nextCursor: page.nextCursor);
        },
      );

  /// Fetches a single patch group named [groupName] for [appId].
  Future<PatchGroup> getPatchGroup({
    required String appId,
    required String groupName,
  }) async {
    final encodedGroupName = Uri.encodeComponent(groupName);
    final response = await _httpClient.get(
      Uri.parse('$_v1/apps/$appId/patch-groups/$encodedGroupName'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
    final body = json.decode(response.body) as Map<String, dynamic>;
    return GetPatchGroupResponse.fromJson(body).patchGroup;
  }

  /// Adds releases by [releaseIds] or [releaseVersions] to [groupName] in
  /// [appId], creating the patch group if it does not yet exist.
  Future<PatchGroup> addReleasesToPatchGroup({
    required String appId,
    required String groupName,
    List<int>? releaseIds,
    List<String>? releaseVersions,
  }) async {
    final encodedGroupName = Uri.encodeComponent(groupName);
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps/$appId/patch-groups/$encodedGroupName/releases'),
      body: json.encode(
        AddPatchGroupReleasesRequest(
          releaseIds: releaseIds,
          releaseVersions: releaseVersions,
        ).toJson(),
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
    final body = json.decode(response.body) as Map<String, dynamic>;
    return AddPatchGroupReleasesResponse.fromJson(body).patchGroup;
  }

  /// Removes [releaseId] from patch group [groupName] in [appId].
  Future<void> removeReleaseFromPatchGroup({
    required String appId,
    required String groupName,
    required int releaseId,
  }) async {
    final encodedGroupName = Uri.encodeComponent(groupName);
    final response = await _httpClient.delete(
      Uri.parse(
        '$_v1/apps/$appId/patch-groups/$encodedGroupName/releases/$releaseId',
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Promotes each active member release's latest uploaded patch in
  /// [groupName] to [channel].
  Future<PromotePatchGroupResponse> promotePatchGroup({
    required String appId,
    required String groupName,
    required String channel,
    double? rolloutPercentage,
    List<ReleasePlatform>? platforms,
    String? breakGlassReason,
  }) async {
    final encodedGroupName = Uri.encodeComponent(groupName);
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps/$appId/patch-groups/$encodedGroupName/promote'),
      body: json.encode(
        PromotePatchGroupRequest(
          channel: channel,
          rolloutPercentage: rolloutPercentage,
          platforms: platforms,
          breakGlassReason: breakGlassReason,
        ).toJson(),
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
    final body = json.decode(response.body) as Map<String, dynamic>;
    return PromotePatchGroupResponse.fromJson(body);
  }

  /// Raises the rollout percentage for each active member release's latest
  /// patch in [groupName].
  Future<SetPatchGroupRolloutResponse> setPatchGroupRollout({
    required String appId,
    required String groupName,
    required double rolloutPercentage,
    List<ReleasePlatform>? platforms,
    String? breakGlassReason,
  }) async {
    final encodedGroupName = Uri.encodeComponent(groupName);
    final response = await _httpClient.put(
      Uri.parse('$_v1/apps/$appId/patch-groups/$encodedGroupName/rollout'),
      body: json.encode(
        SetPatchGroupRolloutRequest(
          rolloutPercentage: rolloutPercentage,
          platforms: platforms,
          breakGlassReason: breakGlassReason,
        ).toJson(),
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
    final body = json.decode(response.body) as Map<String, dynamic>;
    return SetPatchGroupRolloutResponse.fromJson(body);
  }

  /// Rolls back each patched member release's latest patch in [groupName].
  Future<RollbackPatchGroupResponse> rollbackPatchGroup({
    required String appId,
    required String groupName,
    List<ReleasePlatform>? platforms,
  }) async {
    final encodedGroupName = Uri.encodeComponent(groupName);
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps/$appId/patch-groups/$encodedGroupName/rollback'),
      body: platforms == null
          ? null
          : json.encode(
              RollbackPatchGroupRequest(platforms: platforms).toJson(),
            ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
    final body = json.decode(response.body) as Map<String, dynamic>;
    return RollbackPatchGroupResponse.fromJson(body);
  }

  /// Rolls forward each active member release's latest patch in [groupName].
  Future<RollforwardPatchGroupResponse> rollforwardPatchGroup({
    required String appId,
    required String groupName,
    List<ReleasePlatform>? platforms,
    String? breakGlassReason,
  }) async {
    final encodedGroupName = Uri.encodeComponent(groupName);
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps/$appId/patch-groups/$encodedGroupName/rollforward'),
      body: platforms == null && breakGlassReason == null
          ? null
          : json.encode(
              RollforwardPatchGroupRequest(
                platforms: platforms,
                breakGlassReason: breakGlassReason,
              ).toJson(),
            ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
    final body = json.decode(response.body) as Map<String, dynamic>;
    return RollforwardPatchGroupResponse.fromJson(body);
  }

  /// Deletes the release with the provided [releaseId], along with every
  /// platform's artifacts and every patch belonging to it.
  Future<void> deleteRelease({
    required String appId,
    required int releaseId,
  }) async {
    final response = await _httpClient.delete(
      Uri.parse('$_v1/apps/$appId/releases/$releaseId'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Deletes the [platform] artifacts of the release with the provided
  /// [releaseId], removing [platform] from the release.
  ///
  /// The release and its other platforms are left in place.
  Future<void> deleteReleaseArtifacts({
    required String appId,
    required int releaseId,
    required ReleasePlatform platform,
  }) async {
    final response = await _httpClient.delete(
      Uri.parse(
        '$_v1/apps/$appId/releases/$releaseId/artifacts',
      ).replace(queryParameters: {'platform': platform.value}),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Gets whether the release with [releaseId] is production on each of its
  /// iOS and Android platforms, and why.
  ///
  /// Platforms the release does not have are absent from the answer.
  Future<ReleaseProduction> getReleaseProduction({
    required String appId,
    required int releaseId,
  }) async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/apps/$appId/releases/$releaseId/production'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return ReleaseProduction.fromJson(
      json.decode(response.body) as Json,
    );
  }

  /// Sets the production [setting] of the [platform] of the release with
  /// [releaseId].
  ///
  /// Returns the platform's production answer with the new setting applied.
  /// The server answers 404 when the release has no [platform].
  Future<ReleasePlatformProduction> setReleasePlatformProduction({
    required String appId,
    required int releaseId,
    required ReleasePlatform platform,
    required ReleaseProductionSetting setting,
  }) async {
    final response = await _httpClient.put(
      Uri.parse(
        '$_v1/apps/$appId/releases/$releaseId/production/${platform.value}',
      ),
      body: json.encode(
        SetReleasePlatformProductionRequest(setting: setting.value).toJson(),
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return ReleasePlatformProduction.fromJson(
      json.decode(response.body) as Json,
    );
  }

  /// Delete the app with the provided [appId].
  Future<void> deleteApp({required String appId}) async {
    final response = await _httpClient.delete(Uri.parse('$_v1/apps/$appId'));

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Rename the app with the provided [appId] to [displayName].
  Future<void> updateApp({
    required String appId,
    required String displayName,
  }) async {
    final response = await _httpClient.patch(
      Uri.parse('$_v1/apps/$appId'),
      body: json.encode({'name': displayName}),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Archive the app with the provided [appId], stopping it serving patches
  /// and taking it out of its account's app quota.
  ///
  /// Idempotent: archiving an already archived app succeeds and changes
  /// nothing.
  Future<void> archiveApp({required String appId}) async {
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps/$appId/archive'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Unarchive the app with the provided [appId], putting it back to serving
  /// patches and counting against its account's app quota.
  ///
  /// Idempotent, as [archiveApp] is.
  Future<void> unarchiveApp({required String appId}) async {
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps/$appId/unarchive'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Move the app with the provided [appId] into [organizationId].
  ///
  /// Requires permission to transfer apps in both the source and destination
  /// organizations.
  Future<void> transferApp({
    required int organizationId,
    required String appId,
  }) async {
    final response = await _httpClient.post(
      Uri.parse('$_v1/organizations/$organizationId/apps'),
      body: json.encode({'app_id': appId}),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Delete the channel with the provided [channelId] from [appId].
  Future<void> deleteChannel({
    required String appId,
    required int channelId,
  }) async {
    final response = await _httpClient.delete(
      Uri.parse('$_v1/apps/$appId/channels/$channelId'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Fetches the app with the provided [appId], or `null` if no such app is
  /// visible to the current account.
  ///
  /// Prefer this over filtering [getApps] when the app id is already known:
  /// [getApps] returns every app on the account, which is unbounded.
  Future<AppMetadata?> getApp({required String appId}) async {
    final response = await _httpClient.get(Uri.parse('$_v1/apps/$appId'));

    if (response.statusCode == HttpStatus.notFound) return null;
    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return AppMetadata.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// List all apps for the current account.
  ///
  /// The server leaves archived apps out unless [includeArchived] asks for
  /// them.
  Future<List<AppMetadata>> getApps({bool includeArchived = false}) async {
    var uri = Uri.parse('$_v1/apps');
    if (includeArchived) {
      uri = uri.replace(queryParameters: {'includeArchived': 'true'});
    }

    final response = await _httpClient.get(uri);

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final decoded = GetAppsResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
    return decoded.apps;
  }

  /// List all channels for the provided [appId].
  Future<List<Channel>> getChannels({required String appId}) async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/apps/$appId/channels'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final channels = json.decode(response.body) as List;
    return channels
        .map((channel) => Channel.fromJson(channel as Map<String, dynamic>))
        .toList();
  }

  /// List all release for the provided [appId].
  Future<List<Release>> getReleases({
    required String appId,
    bool sideloadableOnly = false,
  }) async {
    var uri = Uri.parse('$_v1/apps/$appId/releases');
    if (sideloadableOnly) {
      uri = uri.replace(queryParameters: {'sideloadable': 'true'});
    }

    final response = await _httpClient.get(uri);

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final decoded = GetReleasesResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
    return decoded.releases;
  }

  /// Gets [ReleasePatch]es associated with [appId]'s [releaseId].
  Future<List<ReleasePatch>> getPatches({
    required String appId,
    required int releaseId,
  }) async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/apps/$appId/releases/$releaseId/patches'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return GetReleasePatchesResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    ).patches;
  }

  /// Fetches the managed patch-signing key a new build of [appId] embeds.
  ///
  /// The server creates the organization's key on the first fetch.
  Future<SigningKey> getSigningKey({required String appId}) async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/apps/$appId/signing-key'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return GetSigningKeyResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    ).signingKey;
  }

  /// Get all release artifacts for a specific [releaseId]
  /// and optional [arch] and [platform].
  Future<List<ReleaseArtifact>> getReleaseArtifacts({
    required String appId,
    required int releaseId,
    String? arch,
    ReleasePlatform? platform,
  }) async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/apps/$appId/releases/$releaseId/artifacts').replace(
        queryParameters: {
          'arch': ?arch,
          if (platform != null) 'platform': platform.name,
        },
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final decoded = GetReleaseArtifactsResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
    return decoded.artifacts;
  }

  /// Promote the [patchId] to the [channelId].
  ///
  /// Promoting starts a new rollout on the channel at [rolloutPercentage], a
  /// multiple of 0.01 from 0.01 to 100. When it is omitted the server rolls
  /// the patch out to every device on the channel.
  ///
  /// [rolloutSteps] instead starts a timed rollout schedule, which the server
  /// advances through on its own. It holds each step for its duration, and
  /// holds over weekends in [rolloutTimezone] when [rolloutPauseWeekends] is
  /// set. Schedules and [rolloutPercentage] are mutually exclusive, and the
  /// server answers 403 when the app's plan does not include schedules.
  ///
  /// [platforms] limits the promotion to those platforms' patches under the
  /// patch's number; without it the server promotes every platform's.
  Future<void> promotePatch({
    required String appId,
    required int patchId,
    required int channelId,
    double? rolloutPercentage,
    List<RolloutStep>? rolloutSteps,
    bool? rolloutPauseWeekends,
    String? rolloutTimezone,
    List<ReleasePlatform>? platforms,
  }) async {
    final response = await _httpClient.post(
      Uri.parse('$_v1/apps/$appId/patches/promote'),
      body: json.encode(
        PromotePatchRequest(
          patchId: patchId,
          channelId: channelId,
          rolloutPercentage: rolloutPercentage,
          rolloutSteps: rolloutSteps,
          rolloutPauseWeekends: rolloutPauseWeekends,
          rolloutTimezone: rolloutTimezone,
          platforms: platforms,
        ).toJson(),
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Raises the share of its channel's devices that the patch with [patchId]
  /// under [releaseId] for [appId] is offered to, to a
  /// [SetPatchRolloutPercentageRequest]'s percentage, or puts it on a
  /// [SetPatchRolloutScheduleRequest]'s timed rollout schedule.
  ///
  /// Rollouts only go up: the server answers 409 when the new percentage, or
  /// a schedule's first step, is lower than the current one, and when the
  /// patch is on no channel. Setting the current percentage again succeeds
  /// and changes nothing.
  ///
  /// A schedule holds each step for its duration, and holds over weekends in
  /// its timezone when it pauses on weekends. The server answers
  /// 403 when the app's plan does not include schedules.
  Future<void> setPatchRollout({
    required String appId,
    required int releaseId,
    required int patchId,
    required SetPatchRolloutRequest request,
  }) async {
    final response = await _httpClient.put(
      Uri.parse(
        '$_v1/apps/$appId/releases/$releaseId/patches/$patchId/rollout',
      ),
      body: json.encode(request.toJson()),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Rolls back the patch with [patchId] under [releaseId] for [appId].
  ///
  /// Devices on the affected release_version that next call the patch-check
  /// endpoint will receive the patch number in `rolled_back_patch_numbers`,
  /// which signals the updater to revert to the prior patch (or the base
  /// release if none).
  ///
  /// Idempotent. Returns whether the server changed the patch: `false` when it
  /// answers `304 Not Modified` because the patch was already rolled back,
  /// `true` when it changed the patch. The server is the only authority on
  /// this, since another actor may roll the patch back between a read and this
  /// call.
  ///
  /// [platforms] limits the change to those platforms' patches under the
  /// patch's number; without it the server changes every platform's.
  Future<bool> rollbackPatch({
    required String appId,
    required int releaseId,
    required int patchId,
    List<ReleasePlatform>? platforms,
  }) async {
    final response = await _httpClient.post(
      Uri.parse(
        '$_v1/apps/$appId/releases/$releaseId/patches/$patchId/rollback',
      ),
      body: platforms == null
          ? null
          : json.encode(RollbackPatchRequest(platforms: platforms).toJson()),
    );

    if (response.statusCode == HttpStatus.notModified) return false;
    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
    return true;
  }

  /// Rolls forward (un-rolls-back) the patch with [patchId] under [releaseId]
  /// for [appId]. The server flips `is_rolled_back` from `true` to `false`
  /// on the same patch row, so the same patch artifact (same hash) becomes
  /// active again.
  ///
  /// Idempotent. Returns whether the server changed the patch: `false` when it
  /// answers `304 Not Modified` because the patch was already active, `true`
  /// when it changed the patch. The server is the only authority on this, since
  /// another actor may roll the patch forward between a read and this call.
  ///
  /// [platforms] limits the change to those platforms' patches under the
  /// patch's number; without it the server changes every platform's.
  Future<bool> rollforwardPatch({
    required String appId,
    required int releaseId,
    required int patchId,
    List<ReleasePlatform>? platforms,
  }) async {
    final response = await _httpClient.post(
      Uri.parse(
        '$_v1/apps/$appId/releases/$releaseId/patches/$patchId/rollforward',
      ),
      body: platforms == null
          ? null
          : json.encode(RollforwardPatchRequest(platforms: platforms).toJson()),
    );

    if (response.statusCode == HttpStatus.notModified) return false;
    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
    return true;
  }

  /// Gets the list of organizations the user is a member of, along with the
  /// user's role in each organization.
  Future<List<OrganizationMembership>> getOrganizationMemberships() async {
    final response = await _httpClient.get(Uri.parse('$_v1/organizations'));

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return GetOrganizationsResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    ).organizations;
  }

  /// Creates an organization named [name], owned by the current user.
  Future<Organization> createOrganization({required String name}) async {
    final response = await _httpClient.post(
      Uri.parse('$_v1/organizations'),
      body: json.encode(CreateOrganizationRequest(name: name).toJson()),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return Organization.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Renames organization [organizationId] to [name].
  Future<void> updateOrganization({
    required int organizationId,
    required String name,
  }) async {
    final response = await _httpClient.patch(
      Uri.parse('$_v1/organizations/$organizationId'),
      body: json.encode(UpdateOrganizationRequest(name: name).toJson()),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Gets the members of organization [organizationId] and their roles.
  Future<List<OrganizationUser>> getOrganizationUsers({
    required int organizationId,
  }) async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/organizations/$organizationId/users'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return GetOrganizationUsersResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    ).users;
  }

  /// Gets the pending invitations to organization [organizationId], most
  /// recently sent first, following every page.
  Future<List<InvitationSummary>> getOrganizationInvitations({
    required int organizationId,
  }) async {
    final invitations = <InvitationSummary>[];
    String? cursor;
    do {
      final response = await _httpClient.get(
        Uri.parse('$_v1/organizations/$organizationId/invitations').replace(
          queryParameters: {'per_page': '100', 'cursor': ?cursor},
        ),
      );

      if (!response.isSuccess) {
        throw _parseErrorResponse(response.statusCode, response.body);
      }

      final page = GetInvitationsResponse.fromJson(
        json.decode(response.body) as Map<String, dynamic>,
      );
      invitations.addAll(page.invitations);
      // An empty page ends the list even if it carries a cursor, so a
      // misbehaving server cannot keep this loop going.
      cursor = page.invitations.isEmpty ? null : page.nextCursor;
    } while (cursor != null);
    return invitations;
  }

  /// Invites [email] to organization [organizationId] with [role].
  ///
  /// The server adds an account its enterprise directory already has as a
  /// member at once, and says so with an [AddedMemberResponse]; anyone else
  /// gets an emailed invitation ([CreateInvitationResponse]).
  Future<CreateOrganizationInvitation201Response> createOrganizationInvitation({
    required int organizationId,
    required String email,
    required Role role,
  }) async {
    final response = await _httpClient.post(
      Uri.parse('$_v1/organizations/$organizationId/invitations'),
      body: json.encode(
        CreateOrganizationInvitationRequest(email: email, role: role).toJson(),
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return CreateOrganizationInvitation201Response.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Cancels the pending invitation [invitationId] to organization
  /// [organizationId].
  Future<void> revokeOrganizationInvitation({
    required int organizationId,
    required String invitationId,
  }) async {
    final response = await _httpClient.delete(
      Uri.parse(
        '$_v1/organizations/$organizationId/invitations/'
        '${Uri.encodeComponent(invitationId)}',
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Sets member [userId]'s role in organization [organizationId] to [role].
  Future<void> updateOrganizationUser({
    required int organizationId,
    required int userId,
    required Role role,
  }) async {
    final response = await _httpClient.patch(
      Uri.parse('$_v1/organizations/$organizationId/users/$userId'),
      body: json.encode(UpdateOrganizationUserRequest(role: role).toJson()),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Removes member [userId] from organization [organizationId].
  Future<void> removeOrganizationUser({
    required int organizationId,
    required int userId,
  }) async {
    final response = await _httpClient.delete(
      Uri.parse('$_v1/organizations/$organizationId/users/$userId'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Gets one page of organization [organizationId]'s audit log.
  ///
  /// [cursor] is the `nextCursor` of the previous page. The other arguments
  /// filter the entries; null leaves a filter off.
  Future<GetOrganizationAuditLogsResponse> getOrganizationAuditLogs({
    required int organizationId,
    int? perPage,
    String? cursor,
    AuditLogOrder? order,
    DateTime? startDate,
    DateTime? endDate,
    String? appId,
    int? actorId,
    String? operation,
  }) async {
    final queryParameters = {
      'per_page': ?perPage?.toString(),
      'cursor': ?cursor,
      'order': ?order?.value,
      'startDate': ?startDate?.toUtc().toIso8601String(),
      'endDate': ?endDate?.toUtc().toIso8601String(),
      'appId': ?appId,
      'actorId': ?actorId?.toString(),
      'operation': ?operation,
    };
    final response = await _httpClient.get(
      Uri.parse('$_v1/organizations/$organizationId/audit-logs').replace(
        // An empty map would leave a bare "?" on the URL.
        queryParameters: queryParameters.isEmpty ? null : queryParameters,
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return GetOrganizationAuditLogsResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Gets patch-install usage this allotment period for the account that
  /// owns organization [organizationId].
  Future<GetUsageResponse> getOrganizationUsage({
    required int organizationId,
  }) async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/organizations/$organizationId/usage'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return GetUsageResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Gets every service account organization [organizationId] owns, oldest
  /// first.
  Future<List<ServiceAccount>> getServiceAccounts({
    required int organizationId,
  }) async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/organizations/$organizationId/service-accounts'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return GetServiceAccountsResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    ).serviceAccounts;
  }

  /// Creates a service account named [name] in organization
  /// [organizationId], with [role] (the server's default when null).
  Future<ServiceAccount> createServiceAccount({
    required int organizationId,
    required String name,
    ServiceAccountRole? role,
  }) async {
    final response = await _httpClient.post(
      Uri.parse('$_v1/organizations/$organizationId/service-accounts'),
      body: json.encode(
        CreateServiceAccountRequest(name: name, role: role).toJson(),
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return ServiceAccount.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Sets the role of service account [serviceAccountId] in organization
  /// [organizationId] to [role].
  Future<ServiceAccount> updateServiceAccount({
    required int organizationId,
    required int serviceAccountId,
    required ServiceAccountRole role,
  }) async {
    final response = await _httpClient.patch(
      Uri.parse(
        '$_v1/organizations/$organizationId/service-accounts/'
        '$serviceAccountId',
      ),
      body: json.encode(UpdateServiceAccountRequest(role: role).toJson()),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return ServiceAccount.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Deletes service account [serviceAccountId] from organization
  /// [organizationId], with its keys and trust rules.
  Future<void> deleteServiceAccount({
    required int organizationId,
    required int serviceAccountId,
  }) async {
    final response = await _httpClient.delete(
      Uri.parse(
        '$_v1/organizations/$organizationId/service-accounts/'
        '$serviceAccountId',
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Gets the unrevoked keys of service account [serviceAccountId] in
  /// organization [organizationId], newest first.
  Future<List<ServiceAccountKey>> getServiceAccountKeys({
    required int organizationId,
    required int serviceAccountId,
  }) async {
    final response = await _httpClient.get(
      Uri.parse(
        '$_v1/organizations/$organizationId/service-accounts/'
        '$serviceAccountId/keys',
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return GetServiceAccountKeysResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    ).keys;
  }

  /// Revokes key [keyId] of service account [serviceAccountId] in
  /// organization [organizationId].
  Future<void> revokeServiceAccountKey({
    required int organizationId,
    required int serviceAccountId,
    required int keyId,
  }) async {
    final response = await _httpClient.delete(
      Uri.parse(
        '$_v1/organizations/$organizationId/service-accounts/'
        '$serviceAccountId/keys/$keyId',
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Gets the trust rules of service account [serviceAccountId] in
  /// organization [organizationId], oldest first.
  Future<List<ServiceAccountTrustRule>> getServiceAccountTrustRules({
    required int organizationId,
    required int serviceAccountId,
  }) async {
    final response = await _httpClient.get(
      Uri.parse(
        '$_v1/organizations/$organizationId/service-accounts/'
        '$serviceAccountId/trust-rules',
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return GetServiceAccountTrustRulesResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    ).trustRules;
  }

  /// Adds trust rule [rule] to service account [serviceAccountId] in
  /// organization [organizationId].
  Future<ServiceAccountTrustRule> createServiceAccountTrustRule({
    required int organizationId,
    required int serviceAccountId,
    required CreateServiceAccountTrustRuleRequest rule,
  }) async {
    final response = await _httpClient.post(
      Uri.parse(
        '$_v1/organizations/$organizationId/service-accounts/'
        '$serviceAccountId/trust-rules',
      ),
      body: json.encode(rule.toJson()),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return ServiceAccountTrustRule.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Deletes trust rule [ruleId] of service account [serviceAccountId] in
  /// organization [organizationId].
  Future<void> deleteServiceAccountTrustRule({
    required int organizationId,
    required int serviceAccountId,
    required int ruleId,
  }) async {
    final response = await _httpClient.delete(
      Uri.parse(
        '$_v1/organizations/$organizationId/service-accounts/'
        '$serviceAccountId/trust-rules/$ruleId',
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Gets the apps in organization [organizationId] that the user can see.
  Future<List<AppMetadata>> getOrganizationApps({
    required int organizationId,
  }) async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/organizations/$organizationId/apps'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return GetOrganizationAppsResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    ).apps;
  }

  /// Gets the enterprises the current user belongs to, with the user's role
  /// in each.
  Future<List<EnterpriseMembership>> getEnterprises() => _getEveryPage(
    Uri.parse('$_v1/enterprises'),
    (json) {
      final page = GetEnterprises200Response.fromJson(json);
      return (items: page.enterprises, nextCursor: page.nextCursor);
    },
  );

  /// Gets enterprise [enterpriseId]: its name and domains.
  Future<Enterprise> getEnterprise({required int enterpriseId}) async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/enterprises/$enterpriseId'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return Enterprise.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Gets every organization in enterprise [enterpriseId], including ones
  /// the user isn't a member of.
  Future<List<EnterpriseTeam>> getEnterpriseOrganizations({
    required int enterpriseId,
  }) => _getEveryPage(
    Uri.parse('$_v1/enterprises/$enterpriseId/organizations'),
    (json) {
      final page = GetEnterpriseOrganizations200Response.fromJson(json);
      return (items: page.organizations, nextCursor: page.nextCursor);
    },
  );

  /// Gets every app in every organization of enterprise [enterpriseId].
  Future<List<EnterpriseApp>> getEnterpriseApps({required int enterpriseId}) =>
      _getEveryPage(Uri.parse('$_v1/enterprises/$enterpriseId/apps'), (json) {
        final page = GetEnterpriseApps200Response.fromJson(json);
        return (items: page.apps, nextCursor: page.nextCursor);
      });

  /// Gets enterprise [enterpriseId]'s directory: its members, each with
  /// their enterprise role and the organizations they're in.
  Future<List<EnterpriseMember>> getEnterpriseMembers({
    required int enterpriseId,
  }) => _getEveryPage(
    Uri.parse('$_v1/enterprises/$enterpriseId/members'),
    (json) {
      final page = GetEnterpriseMembers200Response.fromJson(json);
      return (items: page.members, nextCursor: page.nextCursor);
    },
  );

  /// Gets the guests of enterprise [enterpriseId]: people in its
  /// organizations who aren't in its directory.
  Future<List<EnterpriseGuest>> getEnterpriseGuests({
    required int enterpriseId,
  }) => _getEveryPage(
    Uri.parse('$_v1/enterprises/$enterpriseId/guests'),
    (json) {
      final page = GetEnterpriseGuests200Response.fromJson(json);
      return (items: page.guests, nextCursor: page.nextCursor);
    },
  );

  /// Sets member [userId]'s enterprise role in enterprise [enterpriseId] to
  /// [role].
  Future<void> setEnterpriseMemberRole({
    required int enterpriseId,
    required int userId,
    required EnterpriseRole role,
  }) async {
    final response = await _httpClient.patch(
      Uri.parse('$_v1/enterprises/$enterpriseId/members/$userId'),
      body: json.encode(SetEnterpriseMemberRoleRequest(role: role).toJson()),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }
  }

  /// Gets the service accounts of every organization in enterprise
  /// [enterpriseId].
  Future<List<EnterpriseServiceAccount>> getEnterpriseServiceAccounts({
    required int enterpriseId,
  }) => _getEveryPage(
    Uri.parse('$_v1/enterprises/$enterpriseId/service-accounts'),
    (json) {
      final page = GetEnterpriseServiceAccounts200Response.fromJson(json);
      return (items: page.serviceAccounts, nextCursor: page.nextCursor);
    },
  );

  /// Gets one page of enterprise [enterpriseId]'s audit log, which covers
  /// every organization in it.
  ///
  /// [cursor] is the `nextCursor` of the previous page. The other arguments
  /// filter the entries; null leaves a filter off.
  ///
  /// With [AuditLogOrder.asc] the server returns a cursor even on an empty
  /// page, so a caller can poll for new entries; stop on an empty page
  /// rather than on a null cursor.
  Future<GetOrganizationAuditLogsResponse> getEnterpriseAuditLogs({
    required int enterpriseId,
    int? perPage,
    String? cursor,
    AuditLogOrder? order,
    DateTime? startDate,
    DateTime? endDate,
    String? appId,
    int? actorId,
    String? operation,
  }) async {
    final queryParameters = {
      'per_page': ?perPage?.toString(),
      'cursor': ?cursor,
      'order': ?order?.value,
      'startDate': ?startDate?.toUtc().toIso8601String(),
      'endDate': ?endDate?.toUtc().toIso8601String(),
      'appId': ?appId,
      'actorId': ?actorId?.toString(),
      'operation': ?operation,
    };
    final response = await _httpClient.get(
      Uri.parse('$_v1/enterprises/$enterpriseId/audit-logs').replace(
        // An empty map would leave a bare "?" on the URL.
        queryParameters: queryParameters.isEmpty ? null : queryParameters,
      ),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return GetOrganizationAuditLogsResponse.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Gets enterprise [enterpriseId]'s plan and its installs this period,
  /// across every organization the plan covers.
  Future<EnterpriseBilling> getEnterpriseBilling({
    required int enterpriseId,
  }) async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/enterprises/$enterpriseId/billing'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return EnterpriseBilling.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Gets each organization on enterprise [enterpriseId]'s plan with its
  /// installs this period.
  Future<List<EnterpriseBillingOrganization>>
  getEnterpriseBillingOrganizations({
    required int enterpriseId,
  }) => _getEveryPage(
    Uri.parse('$_v1/enterprises/$enterpriseId/billing/organizations'),
    (json) {
      final page = GetEnterpriseBillingOrganizations200Response.fromJson(json);
      return (items: page.organizations, nextCursor: page.nextCursor);
    },
  );

  /// Gets every item of the paged list at [uri], 100 to a page, reading
  /// each page's items and next cursor with [readPage].
  Future<List<T>> _getEveryPage<T>(
    Uri uri,
    ({List<T> items, String? nextCursor}) Function(Map<String, dynamic> json)
    readPage,
  ) async {
    final items = <T>[];
    String? cursor;
    do {
      final response = await _httpClient.get(
        uri.replace(queryParameters: {'per_page': '100', 'cursor': ?cursor}),
      );

      if (!response.isSuccess) {
        throw _parseErrorResponse(response.statusCode, response.body);
      }

      final page = readPage(json.decode(response.body) as Map<String, dynamic>);
      items.addAll(page.items);
      // An empty page ends the list even if it carries a cursor, so a
      // misbehaving server cannot keep this loop going.
      cursor = page.items.isEmpty ? null : page.nextCursor;
    } while (cursor != null);
    return items;
  }

  /// Gets the pending invitations sent to the current user, most recently
  /// sent first, following every page.
  Future<List<ReceivedInvitation>> getReceivedInvitations() async {
    final invitations = <ReceivedInvitation>[];
    String? cursor;
    do {
      final response = await _httpClient.get(
        Uri.parse('$_v1/invitations').replace(
          queryParameters: {'per_page': '100', 'cursor': ?cursor},
        ),
      );

      if (!response.isSuccess) {
        throw _parseErrorResponse(response.statusCode, response.body);
      }

      final page = GetReceivedInvitationsResponse.fromJson(
        json.decode(response.body) as Map<String, dynamic>,
      );
      invitations.addAll(page.invitations);
      // An empty page ends the list even if it carries a cursor, so a
      // misbehaving server cannot keep this loop going.
      cursor = page.invitations.isEmpty ? null : page.nextCursor;
    } while (cursor != null);
    return invitations;
  }

  /// Accepts the invitation with [invitationId], which must have been sent
  /// to the current user.
  Future<void> acceptInvitation({required String invitationId}) =>
      _respondToInvitation(invitationId: invitationId, response: 'accept');

  /// Declines the invitation with [invitationId], which must have been sent
  /// to the current user.
  Future<void> declineInvitation({required String invitationId}) =>
      _respondToInvitation(invitationId: invitationId, response: 'decline');

  Future<void> _respondToInvitation({
    required String invitationId,
    required String response,
  }) async {
    final httpResponse = await _httpClient.post(
      Uri.parse(
        '$_v1/invitations/${Uri.encodeComponent(invitationId)}/$response',
      ),
    );

    if (!httpResponse.isSuccess) {
      throw _parseErrorResponse(httpResponse.statusCode, httpResponse.body);
    }
  }

  /// Returns a GCP upload link for measuring upload speed.
  Future<Uri> getGCPUploadSpeedTestUrl() async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/diagnostics/gcp_upload'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final jsonBody = json.decode(response.body) as Map<String, dynamic>;
    return Uri.parse(jsonBody['upload_url'] as String);
  }

  /// Returns a GCP download link for measuring download speed.
  Future<Uri> getGCPDownloadSpeedTestUrl() async {
    final response = await _httpClient.get(
      Uri.parse('$_v1/diagnostics/gcp_download'),
    );

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    final jsonBody = json.decode(response.body) as Map<String, dynamic>;
    return Uri.parse(jsonBody['download_url'] as String);
  }

  /// Fetches patch installs for [appId] over a time window.
  ///
  /// [start] and [end] bound the window (server defaults: the 28 days ending
  /// now). [granularity] (`hour`, `day` or `week`) adds a `time_series`;
  /// [groupBy] (`release`) adds a per-release `breakdown`.
  Future<GetPatchMetricResponse> getAppPatchInstalls({
    required String appId,
    DateTime? start,
    DateTime? end,
    String? granularity,
    String? groupBy,
  }) => _getPatchMetric(
    path: 'apps/$appId/metrics/patch-installs',
    start: start,
    end: end,
    granularity: granularity,
    groupBy: groupBy,
  );

  /// Fetches patch installs for release [releaseId] of [appId] over a time
  /// window.
  ///
  /// Parameters are as for [getAppPatchInstalls], except that [groupBy]
  /// accepts `patch`.
  Future<GetPatchMetricResponse> getReleasePatchInstalls({
    required String appId,
    required int releaseId,
    DateTime? start,
    DateTime? end,
    String? granularity,
    String? groupBy,
  }) => _getPatchMetric(
    path: 'apps/$appId/releases/$releaseId/metrics/patch-installs',
    start: start,
    end: end,
    granularity: granularity,
    groupBy: groupBy,
  );

  /// Fetches patch downloads for [appId] over a time window.
  ///
  /// Parameters are as for [getAppPatchInstalls].
  Future<GetPatchMetricResponse> getAppPatchDownloads({
    required String appId,
    DateTime? start,
    DateTime? end,
    String? granularity,
    String? groupBy,
  }) => _getPatchMetric(
    path: 'apps/$appId/metrics/patch-downloads',
    start: start,
    end: end,
    granularity: granularity,
    groupBy: groupBy,
  );

  /// Fetches patch downloads for release [releaseId] of [appId] over a time
  /// window.
  ///
  /// Parameters are as for [getReleasePatchInstalls].
  Future<GetPatchMetricResponse> getReleasePatchDownloads({
    required String appId,
    required int releaseId,
    DateTime? start,
    DateTime? end,
    String? granularity,
    String? groupBy,
  }) => _getPatchMetric(
    path: 'apps/$appId/releases/$releaseId/metrics/patch-downloads',
    start: start,
    end: end,
    granularity: granularity,
    groupBy: groupBy,
  );

  Future<GetPatchMetricResponse> _getPatchMetric({
    required String path,
    required DateTime? start,
    required DateTime? end,
    required String? granularity,
    required String? groupBy,
  }) => _getMetric(
    path,
    queryParameters: {
      ..._windowParameters(start: start, end: end),
      'granularity': ?granularity,
      'group_by': ?groupBy,
    },
    fromJson: GetPatchMetricResponse.fromJson,
  );

  /// Fetches the number of unique users (devices) of [appId] over a time
  /// window.
  ///
  /// [start] and [end] bound the window (server defaults: the 28 days ending
  /// now). [granularity] (`hour`, `day` or `week`) adds a `time_series`;
  /// [groupBy] (`platform` or `release_version`) adds a `breakdown`.
  Future<GetUniqueUsersResponse> getUniqueUsers({
    required String appId,
    DateTime? start,
    DateTime? end,
    String? granularity,
    String? groupBy,
  }) => _getMetric(
    'apps/$appId/metrics/unique-users',
    queryParameters: {
      ..._windowParameters(start: start, end: end),
      'granularity': ?granularity,
      'group_by': ?groupBy,
    },
    fromJson: GetUniqueUsersResponse.fromJson,
  );

  /// Fetches how [appId]'s currently-active devices are distributed across
  /// release versions.
  Future<GetVersionDistributionResponse> getVersionDistribution({
    required String appId,
  }) => _getMetric(
    'apps/$appId/metrics/version-distribution',
    fromJson: GetVersionDistributionResponse.fromJson,
  );

  /// Fetches the number of devices first seen running [appId] recently,
  /// compared with the preceding window.
  Future<GetNewDevicesResponse> getNewDevices({required String appId}) =>
      _getMetric(
        'apps/$appId/metrics/new-devices',
        fromJson: GetNewDevicesResponse.fromJson,
      );

  /// Fetches per-patch adoption for release [releaseVersion] of [appId] (the
  /// app's latest release when null).
  ///
  /// [start] and [end] bound the window (server defaults: the 28 days ending
  /// now). [granularity] (`hour`, `day` or `week`) returns one point per
  /// bucket instead of a single full-window value.
  Future<GetPatchAdoptionResponse> getPatchAdoption({
    required String appId,
    String? releaseVersion,
    DateTime? start,
    DateTime? end,
    String? granularity,
  }) => _getMetric(
    'apps/$appId/metrics/patch-adoption',
    queryParameters: {
      'release_version': ?releaseVersion,
      ..._windowParameters(start: start, end: end),
      'granularity': ?granularity,
    },
    fromJson: GetPatchAdoptionResponse.fromJson,
  );

  /// Fetches the average number of active devices of [appId] for each UTC
  /// hour of the day, with a recommended low-activity release window.
  Future<GetActiveHoursResponse> getActiveHours({required String appId}) =>
      _getMetric(
        'apps/$appId/metrics/active-hours',
        fromJson: GetActiveHoursResponse.fromJson,
      );

  /// Fetches the average number of active devices of [appId] for each
  /// (UTC day of week, UTC hour of day) pair.
  Future<GetActivityHeatmapResponse> getActivityHeatmap({
    required String appId,
  }) => _getMetric(
    'apps/$appId/metrics/activity-heatmap',
    fromJson: GetActivityHeatmapResponse.fromJson,
  );

  /// The `start`/`end` query parameters for a metrics window, as UTC ISO 8601
  /// timestamps. Omitted when null so the server applies its defaults.
  static Map<String, String> _windowParameters({
    required DateTime? start,
    required DateTime? end,
  }) => {
    if (start != null) 'start': start.toUtc().toIso8601String(),
    if (end != null) 'end': end.toUtc().toIso8601String(),
  };

  Future<T> _getMetric<T>(
    String path, {
    required T Function(Map<String, dynamic>) fromJson,
    Map<String, String> queryParameters = const {},
  }) async {
    var uri = Uri.parse('$_v1/$path');
    if (queryParameters.isNotEmpty) {
      uri = uri.replace(queryParameters: queryParameters);
    }
    final response = await _httpClient.get(uri);

    if (!response.isSuccess) {
      throw _parseErrorResponse(response.statusCode, response.body);
    }

    return fromJson(json.decode(response.body) as Map<String, dynamic>);
  }

  /// Closes the client.
  void close() => _httpClient.close();

  CodePushException _parseErrorResponse(int statusCode, String response) {
    // No idea why, but Dart 3.3.0 claims this line is not covered by tests.
    // coverage:ignore-start
    final exceptionBuilder = switch (statusCode) {
      // coverage:ignore-end
      HttpStatus.conflict => CodePushConflictException.new,
      HttpStatus.notFound => CodePushNotFoundException.new,
      HttpStatus.upgradeRequired => CodePushUpgradeRequiredException.new,
      HttpStatus.forbidden => CodePushForbiddenException.new,
      _ => CodePushException.new,
    };

    final ErrorResponse error;
    try {
      final body = json.decode(response) as Map<String, dynamic>;
      error = ErrorResponse.fromJson(body);
    } on Exception {
      throw exceptionBuilder(
        message: unknownErrorMessageFor(statusCode),
        details: _truncateBody(response),
        statusCode: statusCode,
      );
    }
    return exceptionBuilder(
      message: error.message,
      details: error.details,
      statusCode: statusCode,
      response: error,
    );
  }

  /// Returns a single-line, length-capped form of [body], or `null` if there is
  /// nothing useful to show.
  static String? _truncateBody(String body) {
    final collapsed = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (collapsed.isEmpty) return null;
    if (collapsed.length <= _maxUnknownErrorBodyLength) return collapsed;
    return '${collapsed.substring(0, _maxUnknownErrorBodyLength)}...';
  }
}

extension on http.BaseResponse {
  /// Whether the response has a 2xx status code.
  bool get isSuccess => statusCode >= 200 && statusCode < 300;
}

/// Splits a [CodePushClient.noticeHeader] value into its notices.
///
/// The value is an RFC 9651 List of sf-strings (`"one", "two"`), which lets
/// one response carry several notices and a notice contain commas. Only what
/// the server sends is parsed: quoted strings with `\"` and `\\` escapes,
/// separated by commas and optional whitespace. A value that is not such a
/// list is returned whole as one notice, so a malformed header still reaches
/// the customer rather than vanishing.
@visibleForTesting
List<String> parseNotices(String value) {
  final notices = <String>[];
  var i = 0;
  void skipSpace() {
    while (i < value.length && (value[i] == ' ' || value[i] == '\t')) {
      i++;
    }
  }

  skipSpace();
  while (i < value.length) {
    if (value[i] != '"') return [value];
    i++;
    final notice = StringBuffer();
    var closed = false;
    while (i < value.length) {
      final char = value[i++];
      if (char == r'\') {
        if (i >= value.length) return [value];
        final escaped = value[i++];
        if (escaped != '"' && escaped != r'\') return [value];
        notice.write(escaped);
      } else if (char == '"') {
        closed = true;
        break;
      } else {
        notice.write(char);
      }
    }
    if (!closed) return [value];
    if (notice.isNotEmpty) notices.add(notice.toString());
    skipSpace();
    if (i == value.length) break;
    if (value[i] != ',') return [value];
    i++;
    skipSpace();
    if (i == value.length) return [value];
  }
  return notices;
}
