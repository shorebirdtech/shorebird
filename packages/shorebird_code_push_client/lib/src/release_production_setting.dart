/// A release platform's production setting.
///
/// The API's schema types the setting as a string so older clients can read
/// values added later; this enum covers the values a client can send.
enum ReleaseProductionSetting {
  /// The App Store or Google Play status decides.
  automatic('automatic'),

  /// Production, whatever the store says.
  production('production'),

  /// Not production, whatever the store says.
  notProduction('not_production');

  const ReleaseProductionSetting(this.value);

  /// The setting as the API names it.
  final String value;
}
