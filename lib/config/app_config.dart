class AppConfig {
  /// Default GitHub repository ("owner/repo") checked by the in-app auto-updater.
  static const String defaultGithubRepo = 'Aisasii12/cota-snow-tracker';
  static const String fallbackVersion = '1.4.12';

  /// Optional Firebase Realtime Database URL injected at CI build time via
  /// `--dart-define=COTA_FRIENDS_DB_URL=https://...firebasedatabase.app`.
  static const String friendsDbUrl = String.fromEnvironment(
    'COTA_FRIENDS_DB_URL',
    defaultValue: '',
  );
}
