import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

@immutable
class CreateBillingPortalSessionRequest {
  const CreateBillingPortalSessionRequest({
    required this.returnUrl,
    this.flow,
  });

  /// Converts a `Map<String, dynamic>` to a
  /// [CreateBillingPortalSessionRequest].
  factory CreateBillingPortalSessionRequest.fromJson(
    Map<String, dynamic> json,
  ) {
    return parseFromJson(
      'CreateBillingPortalSessionRequest',
      json,
      () => CreateBillingPortalSessionRequest(
        returnUrl: Uri.parse(json['return_url'] as String),
        flow: json['flow'] as String?,
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static CreateBillingPortalSessionRequest? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return CreateBillingPortalSessionRequest.fromJson(json);
  }

  /// The single legal value of `flow`, exposed so it can be set explicitly.
  static const String flowValue = 'payment_method_update';

  /// Where Stripe sends the person when they leave the portal. An absolute
  /// http(s) URL.
  final Uri returnUrl;

  /// Open straight on the payment method form, and return once it is saved.
  final String? flow;

  /// Converts a [CreateBillingPortalSessionRequest]
  /// to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'return_url': returnUrl.toString(),
      'flow': ?flow,
    };
  }

  @override
  int get hashCode => Object.hashAll([
    returnUrl,
    flow,
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CreateBillingPortalSessionRequest &&
        returnUrl == other.returnUrl &&
        flow == other.flow;
  }
}
