import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

@immutable
class CreateBillingPortalSession200Response {
  const CreateBillingPortalSession200Response({
    required this.url,
  });

  /// Converts a `Map<String, dynamic>` to a
  /// [CreateBillingPortalSession200Response].
  factory CreateBillingPortalSession200Response.fromJson(
    Map<String, dynamic> json,
  ) {
    return parseFromJson(
      'CreateBillingPortalSession200Response',
      json,
      () => CreateBillingPortalSession200Response(
        url: Uri.parse(json['url'] as String),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static CreateBillingPortalSession200Response? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return CreateBillingPortalSession200Response.fromJson(json);
  }

  /// The portal session's URL, on billing.stripe.com.
  final Uri url;

  /// Converts a [CreateBillingPortalSession200Response]
  /// to a `Map<String, dynamic>`.
  Map<String, dynamic> toJson() {
    return {
      'url': url.toString(),
    };
  }

  @override
  int get hashCode => url.hashCode;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CreateBillingPortalSession200Response && url == other.url;
  }
}
