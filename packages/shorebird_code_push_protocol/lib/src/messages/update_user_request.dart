import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/api_exception.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

/// {@template update_user_request}
/// The request body for PATCH /users/me. A field left out is left
/// unchanged.
/// {@endtemplate}
@immutable
class UpdateUserRequest {
  /// {@macro update_user_request}
  UpdateUserRequest({
    this.displayName,
    this.patchOverageEnabled,
    this.appOverageEnabled,
    this.overageSpendCapCents,
    this.removeOverageSpendCap,
  }) {
    overageSpendCapCents?.validate(min: 0, max: 2147483647);
  }

  /// Converts a `Map<String, dynamic>` to a [UpdateUserRequest].
  factory UpdateUserRequest.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'UpdateUserRequest',
      json,
      () => UpdateUserRequest(
        displayName: json['display_name'] as String?,
        patchOverageEnabled: json['patch_overage_enabled'] as bool?,
        appOverageEnabled: json['app_overage_enabled'] as bool?,
        overageSpendCapCents: json['overage_spend_cap_cents'] as int?,
        removeOverageSpendCap: json['remove_overage_spend_cap'] as bool?,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static UpdateUserRequest? maybeFromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return null;
    }
    return UpdateUserRequest.fromJson(json);
  }

  /// The user's new display name. At most 256 characters.
  final String? displayName;

  /// Whether patch installs past the plan's allotment are served and
  /// billed. Off for a new account.
  final bool? patchOverageEnabled;

  /// Whether apps past the ones the plan includes are kept and billed
  /// at `Plan.app_overage_cents_per_app`. Off for a new account.
  final bool? appOverageEnabled;

  /// The most the account agrees to pay for overage each month, in
  /// cents, shared by patch and app overage. Must not be sent with
  /// `remove_overage_spend_cap: true`.
  ///
  /// Apps draw on it first, because their charge recurs every month;
  /// patch overage takes what is left.
  final int? overageSpendCapCents;

  /// Whether to remove the cap, so overage is served with no shared
  /// spending limit. `false` is the same as leaving it out.
  final bool? removeOverageSpendCap;

  /// Converts a [UpdateUserRequest] to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'display_name': ?displayName,
      'patch_overage_enabled': ?patchOverageEnabled,
      'app_overage_enabled': ?appOverageEnabled,
      'overage_spend_cap_cents': ?overageSpendCapCents,
      'remove_overage_spend_cap': ?removeOverageSpendCap,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    displayName,
    patchOverageEnabled,
    appOverageEnabled,
    overageSpendCapCents,
    removeOverageSpendCap,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is UpdateUserRequest &&
        displayName == other.displayName &&
        patchOverageEnabled == other.patchOverageEnabled &&
        appOverageEnabled == other.appOverageEnabled &&
        overageSpendCapCents == other.overageSpendCapCents &&
        removeOverageSpendCap == other.removeOverageSpendCap;
  }
}
