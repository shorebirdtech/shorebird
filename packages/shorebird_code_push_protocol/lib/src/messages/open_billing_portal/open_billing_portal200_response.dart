import 'package:meta/meta.dart';
import 'package:shorebird_code_push_protocol/model_helpers.dart';

@immutable
class OpenBillingPortal200Response {
  const OpenBillingPortal200Response({
    required this.url,
  });

  /// Converts a `Map<String, dynamic>` to an [OpenBillingPortal200Response].
  factory OpenBillingPortal200Response.fromJson(Map<String, dynamic> json) {
    return parseFromJson(
      'OpenBillingPortal200Response',
      json,
      () => OpenBillingPortal200Response(
        url: Uri.parse(json['url'] as String),
      ),
    );
  }

  /// Convenience to create a nullable type from a nullable json object.
  /// Useful when parsing optional fields.
  static OpenBillingPortal200Response? maybeFromJson(
    Map<String, dynamic>? json,
  ) {
    if (json == null) {
      return null;
    }
    return OpenBillingPortal200Response.fromJson(json);
  }

  /// The portal session's URL, on billing.stripe.com.
  final Uri url;

  /// Converts an [OpenBillingPortal200Response] to a `Map<String, dynamic>`.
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
    return other is OpenBillingPortal200Response && url == other.url;
  }
}
