// cspell:words endtemplate pubspec sideloadable bryanoltman archs sideload
// cspell:words xcarchive codesigned xcframework

import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:equatable/equatable.dart';
import 'package:io/io.dart' as io;
import 'package:mason_logger/mason_logger.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/api_error_exit.dart';
import 'package:shorebird_cli/src/archive/directory_archive.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/asset_patching/asset_patch_planner.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/deployment_track.dart';
import 'package:shorebird_cli/src/executables/executables.dart';
import 'package:shorebird_cli/src/extensions/directory.dart';
import 'package:shorebird_cli/src/formatters/formatters.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/rollout_percentage.dart';
import 'package:shorebird_cli/src/rollout_schedule.dart';
import 'package:shorebird_cli/src/server_notices.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_web_console.dart';
import 'package:shorebird_cli/src/symbols/symbol_extractor.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_cli/src/version.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// The server's error code when a request without `platforms` would act on
/// platforms under one patch number that are in different states.
const patchPlatformsDifferCode = 'patch_platforms_differ';

/// The server's error code when a patch's changed asset bytes exceed the limit.
const patchAssetLimitExceededCode = 'patch_asset_limit_exceeded';

/// Hint shown when changed Flutter assets exceed the per-patch byte cap.
const assetLimitExceededHint =
    'Pass --no-assets to publish code changes without assets, or email '
    'contact@shorebird.dev to request a higher limit.';

/// Formats the error message when changed assets exceed the per-patch byte cap.
String formatAssetLimitExceededMessage({
  required int totalBytes,
  required int maxBytes,
}) =>
    'Changed Flutter assets are $totalBytes bytes '
    '(${formatBytes(totalBytes)}), which exceeds the $maxBytes bytes '
    '(${formatBytes(maxBytes)}) per-patch limit.';

/// {@template patch_artifact_bundle}
/// Metadata about a patch artifact that we are about to upload.
/// {@endtemplate}
class PatchArtifactBundle extends Equatable {
  /// {@macro patch_artifact_bundle}
  const PatchArtifactBundle({
    required this.arch,
    required this.path,
    required this.hash,
    required this.size,
    this.hashSignature,
    this.podfileLockHash,
  });

  /// The corresponding architecture.
  final String arch;

  /// The path to the artifact.
  final String path;

  /// The artifact hash.
  final String hash;

  /// The size in bytes of the artifact.
  final int size;

  /// The signature of the artifact hash.
  final String? hashSignature;

  /// The hash of the Podfile.lock file, if present and relevant.
  final String? podfileLockHash;

  @override
  List<Object?> get props => [
    arch,
    path,
    hash,
    size,
    hashSignature,
    podfileLockHash,
  ];
}

/// A reference to a [CodePushClientWrapper] instance.
ScopedRef<CodePushClientWrapper> codePushClientWrapperRef = create(
  buildCodePushClientWrapper,
);

/// Builds the [CodePushClientWrapper] for the current environment, its client
/// handing the server's notices to [serverNotices].
///
/// [codePushClientWrapperRef] holds the one instance; tests that need a fresh
/// one call this.
@visibleForTesting
CodePushClientWrapper buildCodePushClientWrapper() {
  return CodePushClientWrapper(
    codePushClient: CodePushClient(
      httpClient: auth.client,
      hostedUri: shorebirdEnv.hostedUri,
      customHeaders: {'x-cli-version': packageVersion},
      onNotice: serverNotices.add,
    ),
  );
}

/// The [CodePushClientWrapper] instance available in the current zone.
CodePushClientWrapper get codePushClientWrapper =>
    read(codePushClientWrapperRef);

/// {@template code_push_client_wrapper}
/// Wraps [CodePushClient] interaction with logging and error handling to
/// reduce the amount of command and command test code.
/// {@endtemplate}
class CodePushClientWrapper {
  /// {@macro code_push_client_wrapper}
  CodePushClientWrapper({required this.codePushClient});

  /// The underlying code push client.
  final CodePushClient codePushClient;

  /// Create an app with the given [organizationId] and [appName].
  Future<App> createApp({required int organizationId, String? appName}) async {
    late final String displayName;
    if (appName == null) {
      final defaultAppName = shorebirdEnv.getPubspecYaml()?.name;
      displayName = logger.prompt(
        '${lightGreen.wrap('?')} How should we refer to this app?',
        defaultValue: defaultAppName,
        hint:
            'Pass --display-name=<name> to set the app name without '
            'prompting.',
      );
    } else {
      displayName = appName;
    }

    return codePushClient.createApp(
      displayName: displayName,
      organizationId: organizationId,
    );
  }

  /// Fetches the currently authenticated user.
  Future<PrivateUser> getCurrentUser() async {
    final user = await _withProgress(
      'Fetching account',
      codePushClient.getCurrentUser,
    );
    if (user == null) {
      throw CommandError(
        message: 'No Shorebird account found for these credentials.',
        hint:
            'Create an account at https://console.shorebird.dev, or use the '
            'account you have: run `shorebird logout` and `shorebird login`, '
            'or set SHOREBIRD_TOKEN to one of its API keys.',
        exitCode: ExitCode.software,
      );
    }
    return user;
  }

  /// Fetches the plan level for the current user, e.g. `free`, `pro`,
  /// `business` or `enterprise`. Null when the server does not report one.
  Future<String?> getPlanLevel() {
    return _withProgress('Fetching plan', codePushClient.getPlanLevel);
  }

  /// Fetches the plan the current user's own account is on, with its
  /// overage settings.
  Future<Plan> getPlan() {
    return _withProgress('Fetching plan', codePushClient.getPlan);
  }

  /// Changes the overage settings on the billing account the current user
  /// owns. A null argument leaves that setting unchanged.
  Future<void> updateOverageSettings({
    bool? patchOverageEnabled,
    bool? appOverageEnabled,
    int? overageSpendCapCents,
    bool removeOverageSpendCap = false,
  }) {
    return _withProgress(
      'Updating billing settings',
      () => codePushClient.updateOverageSettings(
        patchOverageEnabled: patchOverageEnabled,
        appOverageEnabled: appOverageEnabled,
        overageSpendCapCents: overageSpendCapCents,
        removeOverageSpendCap: removeOverageSpendCap,
      ),
    );
  }

  /// Creates a Stripe billing portal session for the current user and returns
  /// its URL.
  Future<Uri> createBillingPortalSession({
    required Uri returnUrl,
    bool paymentMethodUpdate = false,
  }) {
    return _withProgress(
      'Creating billing portal session',
      () => codePushClient.createBillingPortalSession(
        returnUrl: returnUrl,
        paymentMethodUpdate: paymentMethodUpdate,
      ),
    );
  }

  /// Sets the current user's display name to [displayName].
  Future<void> updateCurrentUser({required String displayName}) {
    return _withProgress(
      'Updating account',
      () => codePushClient.updateCurrentUser(displayName: displayName),
    );
  }

  /// Whether the current user receives email notifications.
  Future<bool> getEmailNotificationsEnabled() {
    return _withProgress(
      'Fetching notification settings',
      codePushClient.getEmailNotificationsEnabled,
    );
  }

  /// Turns the current user's email notifications on or off.
  Future<void> setEmailNotificationsEnabled({required bool enabled}) {
    return _withProgress(
      'Updating notification settings',
      () => codePushClient.setEmailNotificationsEnabled(enabled: enabled),
    );
  }

  /// Fetches the organization memberships for the current user.
  Future<List<OrganizationMembership>> getOrganizationMemberships() {
    return _withProgress(
      'Fetching organizations',
      codePushClient.getOrganizationMemberships,
    );
  }

  /// Creates an organization named [name].
  Future<Organization> createOrganization({required String name}) {
    return _withProgress(
      'Creating organization',
      () => codePushClient.createOrganization(name: name),
    );
  }

  /// Renames organization [organizationId] to [name].
  Future<void> updateOrganization({
    required int organizationId,
    required String name,
  }) {
    return _withProgress(
      'Updating organization',
      () => codePushClient.updateOrganization(
        organizationId: organizationId,
        name: name,
      ),
    );
  }

  /// Fetches the enterprises the user belongs to, with their role in each.
  Future<List<EnterpriseMembership>> getEnterprises() {
    return _withProgress('Fetching enterprises', codePushClient.getEnterprises);
  }

  /// Fetches enterprise [enterpriseId].
  Future<Enterprise> getEnterprise({required int enterpriseId}) {
    return _withProgress(
      'Fetching enterprise',
      () => codePushClient.getEnterprise(enterpriseId: enterpriseId),
    );
  }

  /// Fetches every organization in enterprise [enterpriseId].
  Future<List<EnterpriseTeam>> getEnterpriseOrganizations({
    required int enterpriseId,
  }) {
    return _withProgress(
      'Fetching organizations',
      () => codePushClient.getEnterpriseOrganizations(
        enterpriseId: enterpriseId,
      ),
    );
  }

  /// Fetches every app in enterprise [enterpriseId].
  Future<List<EnterpriseApp>> getEnterpriseApps({required int enterpriseId}) {
    return _withProgress(
      'Fetching apps',
      () => codePushClient.getEnterpriseApps(enterpriseId: enterpriseId),
    );
  }

  /// Fetches enterprise [enterpriseId]'s directory.
  Future<List<EnterpriseMember>> getEnterpriseMembers({
    required int enterpriseId,
  }) {
    return _withProgress(
      'Fetching members',
      () => codePushClient.getEnterpriseMembers(enterpriseId: enterpriseId),
    );
  }

  /// Fetches enterprise [enterpriseId]'s guests.
  Future<List<EnterpriseGuest>> getEnterpriseGuests({
    required int enterpriseId,
  }) {
    return _withProgress(
      'Fetching guests',
      () => codePushClient.getEnterpriseGuests(enterpriseId: enterpriseId),
    );
  }

  /// Sets member [userId]'s role in enterprise [enterpriseId] to [role].
  Future<void> setEnterpriseMemberRole({
    required int enterpriseId,
    required int userId,
    required EnterpriseRole role,
  }) {
    return _withProgress(
      'Changing role',
      () => codePushClient.setEnterpriseMemberRole(
        enterpriseId: enterpriseId,
        userId: userId,
        role: role,
      ),
    );
  }

  /// Fetches the members of organization [organizationId].
  Future<List<OrganizationUser>> getOrganizationUsers({
    required int organizationId,
  }) {
    return _withProgress(
      'Fetching members',
      () => codePushClient.getOrganizationUsers(organizationId: organizationId),
    );
  }

  /// Fetches the pending invitations to organization [organizationId], or
  /// null if the user's role can't see them.
  Future<List<InvitationSummary>?> maybeGetOrganizationInvitations({
    required int organizationId,
  }) async {
    final progress = logger.progress('Fetching invitations');
    try {
      final invitations = await codePushClient.getOrganizationInvitations(
        organizationId: organizationId,
      );
      progress.complete();
      return invitations;
    } on CodePushForbiddenException {
      progress.complete();
      return null;
    } catch (error) {
      _handleErrorAndExit(error, progress: progress);
    }
  }

  /// Invites [email] to organization [organizationId] with [role].
  Future<CreateOrganizationInvitation201Response> createOrganizationInvitation({
    required int organizationId,
    required String email,
    required Role role,
  }) {
    return _withProgress(
      'Inviting $email',
      () => codePushClient.createOrganizationInvitation(
        organizationId: organizationId,
        email: email,
        role: role,
      ),
    );
  }

  /// Cancels the pending invitation [invitationId] to organization
  /// [organizationId].
  Future<void> revokeOrganizationInvitation({
    required int organizationId,
    required String invitationId,
  }) {
    return _withProgress(
      'Cancelling invitation',
      () => codePushClient.revokeOrganizationInvitation(
        organizationId: organizationId,
        invitationId: invitationId,
      ),
    );
  }

  /// Sets member [userId]'s role in organization [organizationId] to [role].
  Future<void> updateOrganizationUser({
    required int organizationId,
    required int userId,
    required Role role,
  }) {
    return _withProgress(
      'Updating role',
      () => codePushClient.updateOrganizationUser(
        organizationId: organizationId,
        userId: userId,
        role: role,
      ),
    );
  }

  /// Removes member [userId] from organization [organizationId].
  Future<void> removeOrganizationUser({
    required int organizationId,
    required int userId,
  }) {
    return _withProgress(
      'Removing member',
      () => codePushClient.removeOrganizationUser(
        organizationId: organizationId,
        userId: userId,
      ),
    );
  }

  /// Fetches one page of organization [organizationId]'s audit log. See
  /// [CodePushClient.getOrganizationAuditLogs] for the arguments.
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
  }) {
    return _withProgress(
      'Fetching audit log',
      () => codePushClient.getOrganizationAuditLogs(
        organizationId: organizationId,
        perPage: perPage,
        cursor: cursor,
        order: order,
        startDate: startDate,
        endDate: endDate,
        appId: appId,
        actorId: actorId,
        operation: operation,
      ),
    );
  }

  /// Fetches the service accounts of every organization in enterprise
  /// [enterpriseId].
  Future<List<EnterpriseServiceAccount>> getEnterpriseServiceAccounts({
    required int enterpriseId,
  }) {
    return _withProgress(
      'Fetching service accounts',
      () => codePushClient.getEnterpriseServiceAccounts(
        enterpriseId: enterpriseId,
      ),
    );
  }

  /// [CodePushClient.getEnterpriseAuditLogs] for the arguments.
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
  }) {
    return _withProgress(
      'Fetching audit log',
      () => codePushClient.getEnterpriseAuditLogs(
        enterpriseId: enterpriseId,
        perPage: perPage,
        cursor: cursor,
        order: order,
        startDate: startDate,
        endDate: endDate,
        appId: appId,
        actorId: actorId,
        operation: operation,
      ),
    );
  }

  /// Fetches enterprise [enterpriseId]'s plan and its installs this period.
  Future<EnterpriseBilling> getEnterpriseBilling({required int enterpriseId}) {
    return _withProgress(
      'Fetching usage',
      () => codePushClient.getEnterpriseBilling(enterpriseId: enterpriseId),
    );
  }

  /// Fetches each organization on enterprise [enterpriseId]'s plan with its
  /// installs this period.
  Future<List<EnterpriseBillingOrganization>>
  getEnterpriseBillingOrganizations({required int enterpriseId}) {
    return _withProgress(
      'Fetching usage by organization',
      () => codePushClient.getEnterpriseBillingOrganizations(
        enterpriseId: enterpriseId,
      ),
    );
  }

  /// Fetches patch-install usage for the account that owns organization
  /// [organizationId].
  Future<GetUsageResponse> getOrganizationUsage({
    required int organizationId,
  }) {
    return _withProgress(
      'Fetching usage',
      () => codePushClient.getOrganizationUsage(organizationId: organizationId),
    );
  }

  /// Fetches usage as [getOrganizationUsage] does, or null when the user's
  /// role may not see it (the auditor role).
  Future<GetUsageResponse?> maybeGetOrganizationUsage({
    required int organizationId,
  }) {
    return _withProgress('Fetching usage', () async {
      try {
        return await codePushClient.getOrganizationUsage(
          organizationId: organizationId,
        );
      } on CodePushForbiddenException {
        return null;
      }
    });
  }

  /// Fetches the service accounts organization [organizationId] owns.
  Future<List<ServiceAccount>> getServiceAccounts({
    required int organizationId,
  }) {
    return _withProgress(
      'Fetching service accounts',
      () => codePushClient.getServiceAccounts(organizationId: organizationId),
    );
  }

  /// Creates service account [name] in organization [organizationId].
  Future<ServiceAccount> createServiceAccount({
    required int organizationId,
    required String name,
    ServiceAccountRole? role,
  }) {
    return _withProgress(
      'Creating service account',
      () => codePushClient.createServiceAccount(
        organizationId: organizationId,
        name: name,
        role: role,
      ),
    );
  }

  /// Sets the role of service account [serviceAccountId] to [role].
  Future<ServiceAccount> updateServiceAccount({
    required int organizationId,
    required int serviceAccountId,
    required ServiceAccountRole role,
  }) {
    return _withProgress(
      'Updating service account',
      () => codePushClient.updateServiceAccount(
        organizationId: organizationId,
        serviceAccountId: serviceAccountId,
        role: role,
      ),
    );
  }

  /// Deletes service account [serviceAccountId].
  Future<void> deleteServiceAccount({
    required int organizationId,
    required int serviceAccountId,
  }) {
    return _withProgress(
      'Deleting service account',
      () => codePushClient.deleteServiceAccount(
        organizationId: organizationId,
        serviceAccountId: serviceAccountId,
      ),
    );
  }

  /// Fetches the unrevoked keys of service account [serviceAccountId].
  Future<List<ServiceAccountKey>> getServiceAccountKeys({
    required int organizationId,
    required int serviceAccountId,
  }) {
    return _withProgress(
      'Fetching service account keys',
      () => codePushClient.getServiceAccountKeys(
        organizationId: organizationId,
        serviceAccountId: serviceAccountId,
      ),
    );
  }

  /// Revokes key [keyId] of service account [serviceAccountId].
  Future<void> revokeServiceAccountKey({
    required int organizationId,
    required int serviceAccountId,
    required int keyId,
  }) {
    return _withProgress(
      'Revoking service account key',
      () => codePushClient.revokeServiceAccountKey(
        organizationId: organizationId,
        serviceAccountId: serviceAccountId,
        keyId: keyId,
      ),
    );
  }

  /// Fetches the trust rules of service account [serviceAccountId].
  Future<List<ServiceAccountTrustRule>> getServiceAccountTrustRules({
    required int organizationId,
    required int serviceAccountId,
  }) {
    return _withProgress(
      'Fetching trust rules',
      () => codePushClient.getServiceAccountTrustRules(
        organizationId: organizationId,
        serviceAccountId: serviceAccountId,
      ),
    );
  }

  /// Adds trust rule [rule] to service account [serviceAccountId].
  Future<ServiceAccountTrustRule> createServiceAccountTrustRule({
    required int organizationId,
    required int serviceAccountId,
    required CreateServiceAccountTrustRuleRequest rule,
  }) {
    return _withProgress(
      'Adding trust rule',
      () => codePushClient.createServiceAccountTrustRule(
        organizationId: organizationId,
        serviceAccountId: serviceAccountId,
        rule: rule,
      ),
    );
  }

  /// Deletes trust rule [ruleId] of service account [serviceAccountId].
  Future<void> deleteServiceAccountTrustRule({
    required int organizationId,
    required int serviceAccountId,
    required int ruleId,
  }) {
    return _withProgress(
      'Removing trust rule',
      () => codePushClient.deleteServiceAccountTrustRule(
        organizationId: organizationId,
        serviceAccountId: serviceAccountId,
        ruleId: ruleId,
      ),
    );
  }

  /// Finds which of [memberships]' organizations app [appId] is in, or null
  /// if none of them lists it.
  ///
  /// Pass the app metadata's [organizationId] when it has one: that names
  /// the organization outright. Servers that predate the field leave it out,
  /// so without it this lists each organization's apps in turn, stopping at
  /// the first that has it. An organization whose listing fails is skipped;
  /// the failure is reported only if no other organization has the app.
  Future<OrganizationMembership?> findAppOrganization({
    required String appId,
    required List<OrganizationMembership> memberships,
    int? organizationId,
  }) async {
    if (organizationId != null) {
      return memberships.firstWhereOrNull(
        (m) => m.organization.id == organizationId,
      );
    }
    return _withProgress("Finding the app's organization", () async {
      CodePushException? failure;
      for (final membership in memberships) {
        final List<AppMetadata> apps;
        try {
          apps = await codePushClient.getOrganizationApps(
            organizationId: membership.organization.id,
          );
        } on CodePushException catch (error) {
          failure = error;
          continue;
        }
        if (apps.any((app) => app.appId == appId)) return membership;
      }
      if (failure != null) throw failure;
      return null;
    });
  }

  /// Fetches the pending invitations sent to the current user.
  Future<List<ReceivedInvitation>> getReceivedInvitations() {
    return _withProgress(
      'Fetching invitations',
      codePushClient.getReceivedInvitations,
    );
  }

  /// Accepts the invitation with [invitationId].
  Future<void> acceptInvitation({required String invitationId}) {
    return _withProgress(
      'Accepting invitation',
      () => codePushClient.acceptInvitation(invitationId: invitationId),
    );
  }

  /// Declines the invitation with [invitationId].
  Future<void> declineInvitation({required String invitationId}) {
    return _withProgress(
      'Declining invitation',
      () => codePushClient.declineInvitation(invitationId: invitationId),
    );
  }

  /// Fetches the apps for the current user, including archived ones when
  /// [includeArchived] is set.
  Future<List<AppMetadata>> getApps({bool includeArchived = false}) {
    return _withProgress(
      'Fetching apps',
      () => codePushClient.getApps(includeArchived: includeArchived),
    );
  }

  /// Returns [AppMetadata] for the provided [appId].
  Future<AppMetadata> getApp({required String appId}) async {
    final app = await maybeGetApp(appId: appId);
    if (app == null) {
      throw CommandError(
        message:
            'Could not find app with id: "$appId". This app may not exist or '
            'you may not have permission to view it.',
        hint:
            "Check the app ID: app_id in shorebird.yaml (or the flavor's "
            'entry under flavors:), or the one passed with --app-id. Run '
            '`shorebird apps list` to see the apps you can access.',
        exitCode: ExitCode.software,
      );
    }

    return app;
  }

  /// Returns [AppMetadata] for the provided [appId] or null if the app does not
  /// exist.
  ///
  /// This asks the server for the one app rather than downloading the whole
  /// account and filtering locally. `getApps` is unpaginated, so the old
  /// approach cost O(apps on the account) on every `release`, `patch` and
  /// `init` -- on a large account that is megabytes and seconds to resolve an
  /// id the caller already had.
  Future<AppMetadata?> maybeGetApp({required String appId}) async {
    final fetchAppProgress = logger.progress('Fetching app');
    try {
      final app = await codePushClient.getApp(appId: appId);
      fetchAppProgress.complete();
      return app;
    } on CodePushForbiddenException {
      // The app exists but belongs to someone else. Callers surface this the
      // same way as "no such app", which is what the list-and-filter approach
      // did: an app you cannot see simply was not in the list.
      fetchAppProgress.complete();
      return null;
    } catch (error) {
      _handleErrorAndExit(error, progress: fetchAppProgress);
    }
  }

  /// Fetches the channels for the given [appId] and channel [name].
  /// Returns null if a channel does not exist.
  Future<Channel?> maybeGetChannel({
    required String appId,
    required String name,
  }) {
    return _withProgress('Fetching channels', () async {
      final channels = await codePushClient.getChannels(appId: appId);
      return channels.firstWhereOrNull((channel) => channel.name == name);
    });
  }

  /// Fetches all channels for the provided [appId].
  Future<List<Channel>> getChannels({required String appId}) {
    return _withProgress(
      'Fetching channels',
      () => codePushClient.getChannels(appId: appId),
    );
  }

  /// Creates a channel for the provided [appId] with the given [name].
  Future<Channel> createChannel({
    required String appId,
    required String name,
  }) {
    return _withProgress(
      'Creating channel',
      () => codePushClient.createChannel(appId: appId, channel: name),
    );
  }

  /// Deletes the channel with the provided [channelId] from [appId].
  Future<void> deleteChannel({
    required String appId,
    required int channelId,
  }) {
    return _withProgress(
      'Deleting channel',
      () => codePushClient.deleteChannel(appId: appId, channelId: channelId),
    );
  }

  /// Renames the app with the provided [appId] to [displayName].
  Future<void> updateApp({
    required String appId,
    required String displayName,
  }) {
    return _withProgress(
      'Renaming app',
      () => codePushClient.updateApp(appId: appId, displayName: displayName),
    );
  }

  /// Archives the app with the provided [appId].
  Future<void> archiveApp({required String appId}) {
    return _withProgress(
      'Archiving app',
      () => codePushClient.archiveApp(appId: appId),
    );
  }

  /// Unarchives the app with the provided [appId].
  Future<void> unarchiveApp({required String appId}) {
    return _withProgress(
      'Unarchiving app',
      () => codePushClient.unarchiveApp(appId: appId),
    );
  }

  /// Deletes the release with the provided [releaseId], along with every
  /// platform's artifacts and every patch belonging to it.
  Future<void> deleteRelease({required String appId, required int releaseId}) {
    return _withProgress(
      'Deleting release',
      () => codePushClient.deleteRelease(appId: appId, releaseId: releaseId),
    );
  }

  /// Deletes the [platform] artifacts of the release with the provided
  /// [releaseId], leaving the release and its other platforms in place.
  Future<void> deleteReleaseArtifacts({
    required String appId,
    required int releaseId,
    required ReleasePlatform platform,
  }) {
    return _withProgress(
      'Deleting ${platform.value} release artifacts',
      () => codePushClient.deleteReleaseArtifacts(
        appId: appId,
        releaseId: releaseId,
        platform: platform,
      ),
    );
  }

  /// Gets whether the release with [releaseId] is production on each of its
  /// iOS and Android platforms, and why.
  Future<ReleaseProduction> getReleaseProduction({
    required String appId,
    required int releaseId,
  }) {
    return _withProgress(
      'Fetching release production',
      () => codePushClient.getReleaseProduction(
        appId: appId,
        releaseId: releaseId,
      ),
    );
  }

  /// Sets the production [setting] of the [platform] of the release with
  /// [releaseId] and returns the platform's production answer.
  Future<ReleasePlatformProduction> setReleasePlatformProduction({
    required String appId,
    required int releaseId,
    required ReleasePlatform platform,
    required ReleaseProductionSetting setting,
  }) {
    return _withProgress(
      'Setting the ${platform.value} production setting to ${setting.value}',
      () => codePushClient.setReleasePlatformProduction(
        appId: appId,
        releaseId: releaseId,
        platform: platform,
        setting: setting,
      ),
    );
  }

  /// Moves the app with the provided [appId] into [organizationId].
  Future<void> transferApp({
    required int organizationId,
    required String appId,
  }) {
    return _withProgress(
      'Transferring app',
      () => codePushClient.transferApp(
        organizationId: organizationId,
        appId: appId,
      ),
    );
  }

  /// Prints an error message and exits with code 70 if [release] is in an
  /// active state for [platform].
  void ensureReleaseIsNotActive({
    required Release release,
    required ReleasePlatform platform,
  }) {
    if (release.isActiveOn(platform)) {
      final uri = ShorebirdWebConsole.appReleaseUri(release.appId, release.id);
      logger.err(
        '''
It looks like you have an existing ${platform.name} release for version ${lightCyan.wrap(release.version)}.
Please bump your version number and try again.

You can manage this release in the ${link(uri: uri, message: 'Shorebird Console')}''',
      );
      throw ProcessExit(ExitCode.software.code);
    }
  }

  /// Fetches the release for the given [appId] and [releaseVersion].
  Future<Release> getRelease({
    required String appId,
    required String releaseVersion,
  }) async {
    final release = await maybeGetRelease(
      appId: appId,
      releaseVersion: releaseVersion,
    );

    if (release == null) {
      throw CommandError(
        message: 'Release not found: "$releaseVersion".',
        hint:
            'Run `shorebird releases list --app-id $appId` to see its '
            'releases.',
        exitCode: ExitCode.software,
      );
    }

    return release;
  }

  /// Fetches the releases for the given [appId].
  Future<List<Release>> getReleases({
    required String appId,
    bool sideloadableOnly = false,
  }) {
    return _withProgress(
      'Fetching releases',
      () => codePushClient.getReleases(
        appId: appId,
        sideloadableOnly: sideloadableOnly,
      ),
    );
  }

  /// Fetches the release for the given [appId] and [releaseVersion] or null if
  /// the release does not exist.
  Future<Release?> maybeGetRelease({
    required String appId,
    required String releaseVersion,
  }) async {
    final releases = await getReleases(appId: appId);
    return releases.firstWhereOrNull((r) => r.version == releaseVersion);
  }

  /// Gets the patches for [appId]'s [releaseId].
  Future<List<ReleasePatch>> getReleasePatches({
    required String appId,
    required int releaseId,
  }) {
    return _withProgress(
      'Fetching patches',
      () => codePushClient.getPatches(appId: appId, releaseId: releaseId),
    );
  }

  /// Creates a release for the given [appId], [version], [flutterRevision], and
  /// [platform].
  Future<Release> createRelease({
    required String appId,
    required String version,
    required String flutterRevision,
    required ReleasePlatform platform,
  }) async {
    final createReleaseProgress = logger.progress('Creating release');
    final flutterVersion = await shorebirdFlutter.getVersionForRevision(
      flutterRevision: flutterRevision,
    );
    try {
      final release = await codePushClient.createRelease(
        appId: appId,
        version: version,
        flutterRevision: flutterRevision,
        flutterVersion: flutterVersion,
      );
      await codePushClient.updateReleaseStatus(
        appId: appId,
        releaseId: release.id,
        platform: platform,
        status: ReleaseStatus.draft,
      );
      createReleaseProgress.complete();
      return release;
    } catch (error) {
      _handleErrorAndExit(error, progress: createReleaseProgress);
    }
  }

  /// Updates the status of a release for the given [appId], [releaseId],
  /// [platform], and [status].
  Future<void> updateReleaseStatus({
    required String appId,
    required int releaseId,
    required ReleasePlatform platform,
    required ReleaseStatus status,
    Json? metadata,
  }) {
    return _withProgress(
      'Updating release status',
      () => codePushClient.updateReleaseStatus(
        appId: appId,
        releaseId: releaseId,
        platform: platform,
        status: status,
        metadata: metadata,
      ),
    );
  }

  /// Fetches the managed patch-signing key a new build of [appId] embeds,
  /// exiting if the server can't provide one.
  Future<SigningKey> getSigningKey({required String appId}) => _withProgress(
    'Fetching patch signing key',
    () => codePushClient.getSigningKey(appId: appId),
  );

  /// Returns release artifacts for the given [appId], [releaseId],
  /// [architectures], and [platform]. Not all architectures may have artifacts,
  /// so the returned map may not contain all the requested architectures.
  Future<Map<Arch, ReleaseArtifact>> getReleaseArtifacts({
    required String appId,
    required int releaseId,
    required Iterable<Arch> architectures,
    required ReleasePlatform platform,
  }) async {
    // TODO(bryanoltman): update this function to only make one call to
    // getReleaseArtifacts.
    final releaseArtifacts = <Arch, ReleaseArtifact>{};
    final fetchReleaseArtifactProgress = logger.progress(
      'Fetching release artifacts',
    );
    for (final arch in architectures) {
      try {
        final artifacts = await codePushClient.getReleaseArtifacts(
          appId: appId,
          releaseId: releaseId,
          arch: arch.arch,
          platform: platform,
        );
        if (artifacts.isEmpty) {
          continue;
        }
        releaseArtifacts[arch] = artifacts.first;
      } catch (error) {
        _handleErrorAndExit(error, progress: fetchReleaseArtifactProgress);
      }
    }

    fetchReleaseArtifactProgress.complete();
    return releaseArtifacts;
  }

  /// Returns a release artifact for the given [appId], [releaseId], [arch], and
  /// [platform].
  /// Throws a [CodePushNotFoundException] if no artifact is found.
  Future<ReleaseArtifact> getReleaseArtifact({
    required String appId,
    required int releaseId,
    required String arch,
    required ReleasePlatform platform,
  }) {
    return _withProgress('Fetching $arch artifact', () async {
      final artifacts = await codePushClient.getReleaseArtifacts(
        appId: appId,
        releaseId: releaseId,
        arch: arch,
        platform: platform,
      );
      if (artifacts.isEmpty) {
        throw CodePushNotFoundException(
          message:
              '''No artifact found for architecture $arch in release $releaseId''',
        );
      }
      return artifacts.first;
    });
  }

  /// Fetches a release artifact for the given [appId], [releaseId], [arch], and
  /// [platform]. Returns null if no artifact is found.
  Future<ReleaseArtifact?> maybeGetReleaseArtifact({
    required String appId,
    required int releaseId,
    required String arch,
    required ReleasePlatform platform,
  }) async {
    final fetchReleaseArtifactProgress = logger.progress(
      'Fetching $arch artifact',
    );
    try {
      final artifacts = await codePushClient.getReleaseArtifacts(
        appId: appId,
        releaseId: releaseId,
        arch: arch,
        platform: platform,
      );
      if (artifacts.isEmpty) {
        throw CodePushNotFoundException(
          message:
              '''No artifact found for architecture $arch in release $releaseId''',
        );
      }
      fetchReleaseArtifactProgress.complete();
      return artifacts.first;
    } on CodePushNotFoundException {
      fetchReleaseArtifactProgress.complete();
      return null;
    } catch (error) {
      _handleErrorAndExit(error, progress: fetchReleaseArtifactProgress);
    }
  }

  /// Uploads android release artifacts for a specific app/release combination
  /// and returns the architectures whose `libapp.so` was uploaded.
  Future<Set<Arch>> createAndroidReleaseArtifacts({
    required String appId,
    required int releaseId,
    required ReleasePlatform platform,
    required String projectRoot,
    required String aabPath,
    required Iterable<Arch> architectures,
    String? flavor,
    ArtifactSigningRequest? signing,
  }) async {
    final createArtifactProgress = logger.progress('Uploading artifacts');

    // When the built .aab never packaged libapp.so, surface that directly
    // instead of the generic "cannot find artifacts" or abiFilters messages,
    // which send users down the wrong trail
    // (https://github.com/shorebirdtech/shorebird/issues/3813).
    final missingLibappMessage =
        await ArtifactManager.describeMissingLibappInAab(File(aabPath));
    if (missingLibappMessage != null) {
      _handleErrorAndExit(
        Exception('No architecture artifacts found to upload.'),
        progress: createArtifactProgress,
        message: missingLibappMessage,
      );
    }

    final uploadedArchs =
        await ArtifactManager.withAndroidArchsDirectoryFromAab(
          projectRoot: Directory(projectRoot),
          flavor: flavor,
          aab: File(aabPath),
          action: (archsDir) async {
            if (archsDir == null) {
              _handleErrorAndExit(
                Exception('Cannot find patch build artifacts.'),
                progress: createArtifactProgress,
                message: '''
Cannot find release build artifacts.

Please run `shorebird cache clean` and try again. If the issue persists, please
file a bug report at https://github.com/shorebirdtech/shorebird/issues/new.

Looked in:
  - the libapp.so entries inside the built .aab
  - build/app/intermediates/stripped_native_libs/{variant}/strip{Variant}ReleaseDebugSymbols/out/lib
  - build/app/intermediates/stripped_native_libs/{variant}/out/lib''',
              );
            }

            return _uploadAndroidArchArtifacts(
              signing: signing,
              appId: appId,
              releaseId: releaseId,
              platform: platform,
              archsDir: archsDir.path,
              architectures: architectures,
              progress: createArtifactProgress,
            );
          },
        );

    await _uploadReleaseArtifact(
      signing: signing,
      appId: appId,
      releaseId: releaseId,
      file: File(aabPath),
      name: 'aab',
      arch: 'aab',
      platform: platform,
      canSideload: true,
      progress: createArtifactProgress,
    );

    createArtifactProgress.complete();
    return uploadedArchs;
  }

  /// Zips and uploads a Windows release directory.
  Future<void> createWindowsReleaseArtifacts({
    required String appId,
    required int releaseId,
    required Directory releaseDirectory,
    String arch = primaryWindowsReleaseArtifactArch,
    ArtifactSigningRequest? signing,
  }) async {
    final createArtifactProgress = logger.progress('Uploading artifacts');
    final zippedRelease = await releaseDirectory.zipToTempFile();
    try {
      await _uploadReleaseArtifact(
        signing: signing,
        appId: appId,
        releaseId: releaseId,
        file: zippedRelease,
        name: 'Windows release (exe)',
        arch: arch,
        platform: ReleasePlatform.windows,
        canSideload: true,
        progress: createArtifactProgress,
      );
    } finally {
      zippedRelease.parent.deleteTemporarySync();
    }
    createArtifactProgress.complete();
  }

  /// Uploads android archive release artifacts for a specific app/release
  /// combination and returns the architectures whose `libapp.so` was uploaded.
  Future<Set<Arch>> createAndroidArchiveReleaseArtifacts({
    required String appId,
    required int releaseId,
    required ReleasePlatform platform,
    required String aarPath,
    required String extractedAarDir,
    required Iterable<Arch> architectures,
    ArtifactSigningRequest? signing,
  }) async {
    final createArtifactProgress = logger.progress('Uploading artifacts');

    final uploadedArchs = await _uploadAndroidArchArtifacts(
      signing: signing,
      appId: appId,
      releaseId: releaseId,
      platform: platform,
      archsDir: p.join(extractedAarDir, 'jni'),
      architectures: architectures,
      progress: createArtifactProgress,
    );

    await _uploadReleaseArtifact(
      signing: signing,
      appId: appId,
      releaseId: releaseId,
      file: File(aarPath),
      name: 'aar',
      arch: 'aar',
      platform: platform,
      canSideload: false,
      progress: createArtifactProgress,
    );

    createArtifactProgress.complete();
    return uploadedArchs;
  }

  /// Uploads the libapp.so under [archsDir] for each of [architectures] and
  /// returns the architectures that were uploaded.
  ///
  /// Architectures with no libapp.so are skipped, and the release fails only
  /// if none were uploaded. Shared by the app bundle and archive releases so
  /// both handle ABI filtering the same way.
  Future<Set<Arch>> _uploadAndroidArchArtifacts({
    required String appId,
    required int releaseId,
    required ReleasePlatform platform,
    required String archsDir,
    required Iterable<Arch> architectures,
    required Progress progress,
    ArtifactSigningRequest? signing,
  }) async {
    // Track which arch paths AGP didn't produce, so we can surface them at
    // the end if zero archs uploaded. AGP omits an arch directory whenever
    // the project filters it out via `ndk.abiFilters`, `splits.abi`, or
    // `jniLibs.excludes`. Iterating only over present files lets a filtered
    // release succeed instead of crashing on the first missing arch
    // (https://github.com/shorebirdtech/shorebird/issues/3388).
    final missingArchs = <Arch>[];
    final uploadedArchs = <Arch>{};
    for (final arch in architectures) {
      final artifactPath = p.join(
        archsDir,
        arch.androidBuildPath,
        'libapp.so',
      );
      final artifact = File(artifactPath);
      if (!artifact.existsSync()) {
        logger.detail(
          'Skipping ${arch.arch}: no libapp.so at $artifactPath. '
          'This is expected if the project filters this ABI via '
          'ndk.abiFilters, splits.abi, or jniLibs.excludes.',
        );
        missingArchs.add(arch);
        continue;
      }
      await _uploadReleaseArtifact(
        signing: signing,
        appId: appId,
        releaseId: releaseId,
        file: artifact,
        name: arch.arch,
        arch: arch.arch,
        platform: platform,
        canSideload: false,
        progress: progress,
      );
      uploadedArchs.add(arch);
    }

    if (uploadedArchs.isEmpty) {
      _handleErrorAndExit(
        Exception('No architecture artifacts found to upload.'),
        progress: progress,
        message:
            '''
No architecture artifacts found to upload.

The build has no libapp.so for any requested architecture:
${missingArchs.map((arch) => '  - ${arch.androidBuildPath}').join('\n')}

This usually means your project's ndk.abiFilters / splits.abi / jniLibs.excludes
configuration excludes every architecture Shorebird was asked to build. Either
relax those filters or pass `--target-platform=<archs>` to restrict Shorebird
to the architectures your project actually builds.''',
      );
    }
    return uploadedArchs;
  }

  /// Uploads [file] as the [arch] release artifact for [platform], naming it
  /// [name] in log and error messages.
  ///
  /// The server reuses the artifacts of a release that is not yet active, so a
  /// retried release uploads over them rather than conflicting. A conflict
  /// therefore only means the artifact was just created, and the release can
  /// continue. Every platform handles it the same way. Any other failure fails
  /// [progress] and exits.
  Future<void> _uploadReleaseArtifact({
    required String appId,
    required int releaseId,
    required File file,
    required String name,
    required String arch,
    required ReleasePlatform platform,
    required bool canSideload,
    required Progress progress,
    String? podfileLockHash,
    ArtifactSigningRequest? signing,
  }) async {
    logger.detail('Uploading $name artifact from ${file.path}');
    try {
      await codePushClient.createReleaseArtifact(
        appId: appId,
        releaseId: releaseId,
        artifactPath: file.path,
        arch: arch,
        platform: platform,
        hash: sha256.convert(await file.readAsBytes()).toString(),
        canSideload: canSideload,
        podfileLockHash: podfileLockHash,
        signing: signing,
      );
    } on CodePushConflictException catch (error) {
      if (error.code == conflictingSigningErrorCode) {
        _handleErrorAndExit(error, progress: progress, message: error.message);
      }
      // Newlines are due to how logger.info interacts with logger.progress.
      logger.info('''

$name artifact already exists, continuing...''');
    } catch (error) {
      _handleErrorAndExit(
        error,
        progress: progress,
        message: 'Error uploading $name artifact: $error',
      );
    }
  }

  /// The server's error code for an artifact whose signing differs from what
  /// the release, already active on its platform, was signed with (such as
  /// a second Windows architecture built with another key). Unlike other
  /// conflicts nothing was stored, so the upload fails.
  @visibleForTesting
  static const conflictingSigningErrorCode =
      'release_artifacts_create_conflicting_signing';

  /// Removes all .dylib files from the given .xcarchive to reduce the size of
  /// the uploaded artifact.
  Future<Directory> _thinXcarchive({required String xcarchivePath}) async {
    final xcarchiveDirectoryName = p.basename(xcarchivePath);
    final tempDir = Directory.systemTemp.createTempSync();
    final thinnedArchiveDirectory = Directory(
      p.join(tempDir.path, xcarchiveDirectoryName),
    );
    await io.copyPath(xcarchivePath, thinnedArchiveDirectory.path);
    thinnedArchiveDirectory
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => p.extension(file.path) == '.dylib')
        .forEach((file) => file.deleteSync());
    return thinnedArchiveDirectory;
  }

  /// Zips and uploads a Linux release bundle.
  Future<void> createLinuxReleaseArtifacts({
    required String appId,
    required int releaseId,
    required Directory bundle,
    ArtifactSigningRequest? signing,
  }) async {
    final createArtifactProgress = logger.progress('Uploading artifacts');
    final zippedBundle = await Directory(bundle.path).zipToTempFile();
    try {
      await _uploadReleaseArtifact(
        signing: signing,
        appId: appId,
        releaseId: releaseId,
        file: zippedBundle,
        name: 'bundle',
        arch: primaryLinuxReleaseArtifactArch,
        platform: ReleasePlatform.linux,
        canSideload: true,
        progress: createArtifactProgress,
      );
    } finally {
      zippedBundle.parent.deleteTemporarySync();
    }

    createArtifactProgress.complete();
  }

  /// Registers and uploads macOS release artifacts to the Shorebird server.
  Future<void> createMacosReleaseArtifacts({
    required String appId,
    required int releaseId,
    required String appPath,
    required String? podfileLockHash,
    ArtifactSigningRequest? signing,
  }) async {
    final createArtifactProgress = logger.progress('Uploading artifacts');
    final tempDir = await Directory.systemTemp.createTemp();
    try {
      final zippedApp = File(
        p.join(tempDir.path, '${p.basename(appPath)}.zip'),
      );
      await ditto.archive(source: appPath, destination: zippedApp.path);

      await _uploadReleaseArtifact(
        signing: signing,
        appId: appId,
        releaseId: releaseId,
        file: zippedApp,
        name: 'app',
        arch: 'app',
        platform: ReleasePlatform.macos,
        canSideload: true,
        podfileLockHash: podfileLockHash,
        progress: createArtifactProgress,
      );
    } finally {
      tempDir.deleteTemporarySync();
    }

    createArtifactProgress.complete();
  }

  /// Uploads a release .xcarchive, .app, and supplementary files to the
  /// Shorebird server.
  Future<void> createIosReleaseArtifacts({
    required String appId,
    required int releaseId,
    required String xcarchivePath,
    required String runnerPath,
    required bool isCodesigned,
    required String? podfileLockHash,
    ArtifactSigningRequest? signing,
  }) async {
    final createArtifactProgress = logger.progress('Uploading artifacts');
    final thinnedArchiveDirectory = await _thinXcarchive(
      xcarchivePath: xcarchivePath,
    );
    final File zippedArchive;
    try {
      zippedArchive = await thinnedArchiveDirectory.zipToTempFile();
    } finally {
      thinnedArchiveDirectory.parent.deleteTemporarySync();
    }
    try {
      await _uploadReleaseArtifact(
        signing: signing,
        appId: appId,
        releaseId: releaseId,
        file: zippedArchive,
        name: 'xcarchive',
        arch: 'xcarchive',
        platform: ReleasePlatform.ios,
        canSideload: false,
        podfileLockHash: podfileLockHash,
        progress: createArtifactProgress,
      );
    } finally {
      zippedArchive.parent.deleteTemporarySync();
    }

    final zippedRunner = await Directory(runnerPath).zipToTempFile();
    logger.detail('[archive] zipped runner.app');
    try {
      await _uploadReleaseArtifact(
        signing: signing,
        appId: appId,
        releaseId: releaseId,
        file: zippedRunner,
        name: 'runner.app',
        arch: 'runner',
        platform: ReleasePlatform.ios,
        canSideload: isCodesigned,
        podfileLockHash: podfileLockHash,
        progress: createArtifactProgress,
      );
    } finally {
      zippedRunner.parent.deleteTemporarySync();
    }

    createArtifactProgress.complete();
  }

  /// Zips and uploads a release xcframework and supplementary files to the
  /// Shorebird server.
  Future<void> createIosFrameworkReleaseArtifacts({
    required String appId,
    required int releaseId,
    required String appFrameworkPath,
    ArtifactSigningRequest? signing,
  }) async {
    final createArtifactProgress = logger.progress('Uploading artifacts');
    final appFrameworkDirectory = Directory(appFrameworkPath);
    final zippedAppFrameworkFile = await appFrameworkDirectory.zipToTempFile();
    try {
      await _uploadReleaseArtifact(
        signing: signing,
        appId: appId,
        releaseId: releaseId,
        file: zippedAppFrameworkFile,
        name: 'xcframework',
        arch: 'xcframework',
        platform: ReleasePlatform.ios,
        canSideload: false,
        progress: createArtifactProgress,
      );
    } finally {
      zippedAppFrameworkFile.parent.deleteTemporarySync();
    }

    createArtifactProgress.complete();
  }

  /// Zips and uploads a supplement directory as a release artifact.
  Future<void> createSupplementReleaseArtifact({
    required String appId,
    required int releaseId,
    required ReleasePlatform platform,
    required String supplementDirectoryPath,
    required String arch,
    ArtifactSigningRequest? signing,
  }) async {
    final createSupplementProgress = logger.progress(
      'Uploading supplement artifacts',
    );
    final zippedSupplement = await Directory(
      supplementDirectoryPath,
    ).zipToTempFile(name: arch);
    try {
      await _uploadReleaseArtifact(
        signing: signing,
        appId: appId,
        releaseId: releaseId,
        file: zippedSupplement,
        name: 'supplement',
        arch: arch,
        platform: platform,
        // Supplements are auxiliary snapshot metadata used during patching and
        // can't produce a working app on their own, so sideloading isn't
        // applicable. They contain only Dart snapshot metadata (e.g. class
        // tables, dispatch tables) and have no dependency on native pods, so
        // no podfile lock hash is passed either.
        canSideload: false,
        progress: createSupplementProgress,
      );
    } finally {
      zippedSupplement.parent.deleteTemporarySync();
    }
    createSupplementProgress.complete();
  }

  /// Uploads one architecture's [format] symbol file for [releaseId].
  Future<void> createReleaseSymbols({
    required String appId,
    required int releaseId,
    required ReleasePlatform platform,
    required String arch,
    required SymbolsFormat format,
    required File symbols,
  }) => _uploadSymbols(
    description: 'release $releaseId',
    arch: arch,
    format: format,
    symbols: symbols,
    upload: (compressed) => codePushClient.createReleaseSymbols(
      appId: appId,
      releaseId: releaseId,
      platform: platform,
      arch: arch,
      format: format,
      compression: SymbolsCompression.gzip,
      symbolsPath: compressed.path,
    ),
  );

  /// Uploads one architecture's [format] symbol file for [patchId].
  Future<void> createPatchSymbols({
    required String appId,
    required int patchId,
    required ReleasePlatform platform,
    required String arch,
    required SymbolsFormat format,
    required File symbols,
  }) => _uploadSymbols(
    description: 'patch $patchId',
    arch: arch,
    format: format,
    symbols: symbols,
    upload: (compressed) => codePushClient.createPatchSymbols(
      appId: appId,
      patchId: patchId,
      platform: platform,
      arch: arch,
      format: format,
      compression: SymbolsCompression.gzip,
      symbolsPath: compressed.path,
    ),
  );

  /// Gzips [symbols] and hands the compressed copy to [upload].
  ///
  /// A failure is logged and swallowed. Symbols only put names on a crash
  /// report that arrives days later, and the server checks both the plan and
  /// the app's crash reporting opt-in when opening the upload session, so
  /// neither a refusal nor a lost connection should fail a release or a patch
  /// whose own artifacts are already up. Symbolication reads a build with no
  /// symbols as offsets.
  Future<void> _uploadSymbols({
    required String description,
    required String arch,
    required SymbolsFormat format,
    required File symbols,
    required Future<void> Function(File compressed) upload,
  }) async {
    final progress = logger.progress(
      'Uploading $arch ${format.value} for $description',
    );
    final workingDirectory = Directory.systemTemp.createTempSync();
    try {
      await upload(
        symbolExtractor.compress(
          source: symbols,
          destination: File(
            p.join(workingDirectory.path, p.basename(symbols.path)),
          ),
        ),
      );
      progress.complete();
    } on Exception catch (error) {
      // A completed progress, not a failed one: nothing the developer asked
      // for has failed.
      progress.complete('Skipped $arch ${format.value} for $description');
      logger.detail('Failed to upload ${symbols.path}: $error');
    } finally {
      workingDirectory.deleteTemporarySync();
    }
  }

  /// Creates [platform]'s patch for the given [appId], [releaseId], and
  /// [metadata], linked by [linkKey] and recording the commit [gitSha] when
  /// given.
  @visibleForTesting
  Future<CreatePatchResponse> createPatch({
    required String appId,
    required int releaseId,
    required Json metadata,
    ReleasePlatform? platform,
    String? linkKey,
    String? gitSha,
    bool? gitDirty,
  }) {
    return _withProgress(
      'Creating patch',
      () => codePushClient.createPatch(
        appId: appId,
        releaseId: releaseId,
        metadata: metadata,
        platform: platform,
        linkKey: linkKey,
        gitSha: gitSha,
        gitDirty: gitDirty,
      ),
    );
  }

  /// Uploads patch artifacts for a specific app/patch combination.
  @visibleForTesting
  Future<void> createPatchArtifacts({
    required String appId,
    required CreatePatchResponse patch,
    required ReleasePlatform platform,
    required Map<Arch, PatchArtifactBundle> patchArtifactBundles,
  }) async {
    final createArtifactProgress = logger.progress('Uploading artifacts');
    for (final artifact in patchArtifactBundles.values) {
      try {
        await codePushClient.createPatchArtifact(
          appId: appId,
          patchId: patch.id,
          artifactPath: artifact.path,
          arch: artifact.arch,
          platform: platform,
          hash: artifact.hash,
          hashSignature: artifact.hashSignature,
          podfileLockHash: artifact.podfileLockHash,
        );
      } catch (error) {
        _handleErrorAndExit(error, progress: createArtifactProgress);
      }
    }
    createArtifactProgress.complete();
  }

  /// Promotes a patch to a specific [channel], starting a rollout there at
  /// [rolloutPercentage], on the timed schedule [rolloutSchedule], or to
  /// every device on it when both are null.
  ///
  /// [platforms] limits the promotion to those platforms' patches under the
  /// patch's number; without it the server promotes every platform's.
  Future<void> promotePatch({
    required String appId,
    required int patchId,
    required Channel channel,
    double? rolloutPercentage,
    RolloutSchedule? rolloutSchedule,
    List<ReleasePlatform>? platforms,
  }) {
    final share = switch ((rolloutPercentage, rolloutSchedule)) {
      (final double percentage, _) =>
        ' (${formatRolloutPercentage(percentage)})',
      (_, final RolloutSchedule schedule) =>
        ' (${formatRolloutPercentage(schedule.initialPercentage)}, '
            'rising on a schedule)',
      _ => '',
    };
    return _withProgress(
      'Promoting patch to ${channel.name}$share',
      () => codePushClient.promotePatch(
        appId: appId,
        patchId: patchId,
        channelId: channel.id,
        rolloutPercentage: rolloutPercentage,
        rolloutSteps: rolloutSchedule?.steps,
        rolloutPauseWeekends: rolloutSchedule?.pauseWeekends,
        rolloutTimezone: rolloutSchedule?.timezone,
        platforms: platforms,
      ),
    );
  }

  /// Raises the rollout of the patch identified by [patchId] under
  /// [releaseId] to [rolloutPercentage] of the devices on its track, or puts
  /// it on the timed schedule [rolloutSchedule]. Exactly one of the two says
  /// what the rollout becomes.
  ///
  /// [patchNumber] is used purely for the human-readable progress message.
  ///
  /// [platforms] limits the change to those platforms' patches under the
  /// patch's number; without it the server changes every platform's. The
  /// server updates them together or not at all.
  Future<void> setPatchRollout({
    required String appId,
    required int releaseId,
    required int patchId,
    required int patchNumber,
    double? rolloutPercentage,
    RolloutSchedule? rolloutSchedule,
    List<ReleasePlatform>? platforms,
  }) {
    final (target, request) = switch ((rolloutPercentage, rolloutSchedule)) {
      (final double percentage, null) => (
        'to ${formatRolloutPercentage(percentage)}',
        SetPatchRolloutPercentageRequest(
          rolloutPercentage: percentage,
          platforms: platforms,
        ),
      ),
      (null, final RolloutSchedule schedule) => (
        'on a schedule from '
            '${formatRolloutPercentage(schedule.initialPercentage)}',
        SetPatchRolloutScheduleRequest(
          rolloutSteps: schedule.steps,
          rolloutPauseWeekends: schedule.pauseWeekends,
          rolloutTimezone: schedule.timezone,
          platforms: platforms,
        ),
      ),
      _ => throw ArgumentError(
        'Pass exactly one of rolloutPercentage and rolloutSchedule.',
      ),
    };
    return _withProgress(
      'Rolling out patch $patchNumber $target',
      () => codePushClient.setPatchRollout(
        appId: appId,
        releaseId: releaseId,
        patchId: patchId,
        request: request,
      ),
    );
  }

  /// Rolls back the patch identified by [patchId] under [releaseId]. Returns
  /// whether the server changed the patch, which is `false` when it was
  /// already rolled back.
  ///
  /// [patchNumber] is used purely for the human-readable progress message;
  /// pass it through when the caller already has it on hand.
  ///
  /// [platforms] limits the change to those platforms' patches under the
  /// patch's number; without it the server changes every platform's.
  Future<bool> rollbackPatch({
    required String appId,
    required int releaseId,
    required int patchId,
    int? patchNumber,
    List<ReleasePlatform>? platforms,
  }) async {
    final label = patchNumber != null ? 'patch $patchNumber' : 'patch';
    final progress = logger.progress('Rolling back $label');
    try {
      final changed = await codePushClient.rollbackPatch(
        appId: appId,
        releaseId: releaseId,
        patchId: patchId,
        platforms: platforms,
      );
      // A completed spinner would claim the rollback happened, so say so when
      // the server reported there was nothing to change.
      progress.complete(
        changed ? null : 'No change: $label was already rolled back',
      );
      return changed;
    } catch (error) {
      _handleErrorAndExit(error, progress: progress);
    }
  }

  /// Rolls forward (un-rolls-back) the patch identified by [patchId] under
  /// [releaseId], returning it to its active state so the server resends the
  /// same patch artifact to devices on the next patch check. Returns whether
  /// the server changed the patch, which is `false` when it was already
  /// active.
  ///
  /// [patchNumber] is used purely for the human-readable progress message;
  /// pass it through when the caller already has it on hand.
  ///
  /// [platforms] limits the change to those platforms' patches under the
  /// patch's number; without it the server changes every platform's.
  Future<bool> rollforwardPatch({
    required String appId,
    required int releaseId,
    required int patchId,
    int? patchNumber,
    List<ReleasePlatform>? platforms,
  }) async {
    final label = patchNumber != null ? 'patch $patchNumber' : 'patch';
    final progress = logger.progress('Rolling forward $label');
    try {
      final changed = await codePushClient.rollforwardPatch(
        appId: appId,
        releaseId: releaseId,
        patchId: patchId,
        platforms: platforms,
      );
      // A completed spinner would claim the rollforward happened, so say so
      // when the server reported there was nothing to change.
      progress.complete(
        changed ? null : 'No change: $label was already active',
      );
      return changed;
    } catch (error) {
      _handleErrorAndExit(error, progress: progress);
    }
  }

  /// Uploads changed asset blobs for [patchId] and commits the asset manifest.
  ///
  /// Must run before [promotePatch] so devices on the target track never see
  /// code without its assets and protected tracks do not reject the commit.
  @visibleForTesting
  Future<void> uploadAndCommitPatchAssets({
    required String appId,
    required int patchId,
    required AssetPatchPlan assetPlan,
    Future<String?> Function(String hash)? signManifestHash,
  }) async {
    final progress = logger.progress('Uploading patch assets');
    final tempDir = Directory.systemTemp.createTempSync();
    try {
      final uploads = await codePushClient.createPatchAssetUploads(
        appId: appId,
        patchId: patchId,
        blobs: [
          for (final blob in assetPlan.blobs)
            PatchAssetBlobUploadRequest(hash: blob.sha256, size: blob.size),
        ],
      );
      final blobsByHash = {
        for (final blob in assetPlan.blobs) blob.sha256: blob,
      };
      for (final upload in uploads.uploads) {
        final blob = blobsByHash[upload.hash];
        if (blob == null) continue;
        final file = File(p.join(tempDir.path, blob.sha256))
          ..writeAsBytesSync(blob.bytes);
        await codePushClient.uploadPatchAssetBlob(
          upload: upload,
          path: file.path,
        );
      }
      final assets = {
        for (final MapEntry(:key, :value) in assetPlan.entries.entries)
          key: PatchAssetManifestEntry(
            hash: value.sha256,
            size: value.size,
            encoding: 'whole',
          ),
      };
      final hashSignature = signManifestHash == null
          ? null
          : await signManifestHash(_canonicalAssetManifestHash(assets));
      await codePushClient.commitPatchAssets(
        appId: appId,
        patchId: patchId,
        assets: assets,
        hashSignature: hashSignature,
      );
      progress.complete();
    } on CodePushException catch (error) {
      if (error.statusCode == HttpStatus.requestEntityTooLarge ||
          error.code == patchAssetLimitExceededCode) {
        progress.fail(
          formatAssetLimitExceededMessage(
            totalBytes: assetPlan.totalBytes,
            maxBytes: assetPlan.maxBytes,
          ),
        );
        logger.info(assetLimitExceededHint);
        if (error.code case final apiCode?) logger.info('Error code: $apiCode');
        throw ApiErrorExit(error, ExitCode.software.code);
      }
      _handleErrorAndExit(error, progress: progress);
    } catch (error) {
      _handleErrorAndExit(error, progress: progress);
    } finally {
      tempDir.deleteTemporarySync();
    }
  }

  static String _canonicalAssetManifestHash(
    Map<String, PatchAssetManifestEntry> assets,
  ) {
    final keys = assets.keys.toList()..sort();
    final encoded = jsonEncode(<String, Object>{
      'version': 1,
      'assets': <String, Object>{
        for (final k in keys)
          k: {
            'hash': assets[k]!.hash,
            'size': assets[k]!.size,
            'encoding': assets[k]!.encoding,
          },
      },
    });
    return sha256.convert(utf8.encode(encoded)).toString();
  }

  /// Publishes a patch to the Shorebird server. This consists of creating a
  /// patch, uploading patch artifacts, uploading and committing any changed
  /// patch assets, and promoting the patch to a specific channel based on the
  /// provided [track], at [rolloutPercentage] of its devices or on the timed
  /// schedule [rolloutSchedule] when given.
  ///
  /// [linkKey] links the patch to patches for other platforms created with
  /// the same key; [gitSha] and [gitDirty] record the commit it was built
  /// from. Only [platform]'s patch is promoted, even when the patch shares
  /// its number with other platforms.
  Future<CreatePatchResponse> publishPatch({
    required String appId,
    required int releaseId,
    required Json metadata,
    required ReleasePlatform platform,
    required DeploymentTrack track,
    required Map<Arch, PatchArtifactBundle> patchArtifactBundles,
    AssetPatchPlan? assetPlan,
    Future<String?> Function(String hash)? signAssetManifestHash,
    double? rolloutPercentage,
    RolloutSchedule? rolloutSchedule,
    String? linkKey,
    String? gitSha,
    bool? gitDirty,
  }) async {
    final patch = await createPatch(
      appId: appId,
      releaseId: releaseId,
      metadata: metadata,
      platform: platform,
      linkKey: linkKey,
      gitSha: gitSha,
      gitDirty: gitDirty,
    );

    await createPatchArtifacts(
      appId: appId,
      patch: patch,
      platform: platform,
      patchArtifactBundles: patchArtifactBundles,
    );

    if (assetPlan != null && assetPlan.entries.isNotEmpty) {
      await uploadAndCommitPatchAssets(
        appId: appId,
        patchId: patch.id,
        assetPlan: assetPlan,
        signManifestHash: signAssetManifestHash,
      );
    }

    final channel =
        await maybeGetChannel(appId: appId, name: track.channel) ??
        await createChannel(appId: appId, name: track.channel);

    await promotePatch(
      appId: appId,
      patchId: patch.id,
      channel: channel,
      rolloutPercentage: rolloutPercentage,
      rolloutSchedule: rolloutSchedule,
      platforms: [platform],
    );

    return patch;
  }

  /// Adds [patchArtifactBundles] to [patch], which already exists and is on
  /// its track: devices of the added architectures get it on their next
  /// patch check, at the patch's rollout.
  Future<CreatePatchResponse> addPatchArtifacts({
    required String appId,
    required CreatePatchResponse patch,
    required ReleasePlatform platform,
    required Map<Arch, PatchArtifactBundle> patchArtifactBundles,
  }) async {
    await createPatchArtifacts(
      appId: appId,
      patch: patch,
      platform: platform,
      patchArtifactBundles: patchArtifactBundles,
    );
    final arches = patchArtifactBundles.keys.map((arch) => arch.name);
    logger.success('\n✅ Added ${arches.join(', ')} to Patch ${patch.number}!');
    return patch;
  }

  /// Returns a GCP download link for measuring download speed.
  Future<Uri> getGCPDownloadSpeedTestUrl() {
    return codePushClient.getGCPDownloadSpeedTestUrl();
  }

  /// Returns a GCP upload link for measuring upload speed.
  Future<Uri> getGCPUploadSpeedTestUrl() {
    return codePushClient.getGCPUploadSpeedTestUrl();
  }

  /// Runs [body] under a progress spinner showing [message], completing the
  /// spinner on success. Any error fails the spinner and exits with code 70
  /// via [_handleErrorAndExit].
  Future<T> _withProgress<T>(String message, Future<T> Function() body) async {
    final progress = logger.progress(message);
    try {
      final result = await body();
      progress.complete();
      return result;
    } catch (error) {
      _handleErrorAndExit(error, progress: progress);
    }
  }

  /// Prints an appropriate error message for the given error and exits with
  /// code 70. If [progress] is provided, it will be failed with the given
  /// [message] or [error.toString()] if [message] is null.
  ///
  /// A failed API call ([CodePushException]) also logs the server's error
  /// code and exits with an [ApiErrorExit], so `--json` output can report
  /// that code and the server's details.
  Never _handleErrorAndExit(
    Object error, {
    Progress? progress,
    String? message,
  }) {
    if (error is CodePushUpgradeRequiredException) {
      progress?.fail();
      // The server says which version it requires and why; a 426 without a
      // parseable error body gets the generic line.
      if (error.response == null) {
        logger.err('Your version of shorebird is out of date.');
      } else {
        logger.err(error.message);
        if (error.details case final details?) logger.info(details);
        if (error.documentationUrl case final url?) logger.info('See: $url');
      }
      if (!'${error.message} ${error.details}'.contains('shorebird upgrade')) {
        logger.info(
          '''Run ${lightCyan.wrap('shorebird upgrade')} to get the latest version.''',
        );
      }
    } else if (error is CodePushException &&
        error.code == patchPlatformsDifferCode) {
      // The command reports each platform's state itself; the server's
      // message is written for clients that cannot.
      progress?.fail();
      throw ApiErrorExit(error, ExitCode.software.code);
    } else if (progress != null) {
      progress.fail(message ?? '$error');
    }

    if (error is CodePushException) {
      if (error.code case final apiCode?) logger.info('Error code: $apiCode');
      throw ApiErrorExit(error, ExitCode.software.code);
    }
    throw ProcessExit(ExitCode.software.code);
  }
}
