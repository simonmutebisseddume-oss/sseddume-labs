/// Cloud settings are supplied when the app is built (GitHub secrets SUPABASE_URL and SUPABASE_ANON_KEY),
/// so no key ever sits in the source code. Without them the app runs in local-only mode.
/// The build refuses a secret (service) key: only the public key belongs in the app.
class CloudConfig {
  static const String url = String.fromEnvironment('SUPABASE_URL');
  static const String anonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

  /// The build contains cloud settings.
  static bool get configured => url.isNotEmpty && anonKey.isNotEmpty;

  /// Cloud client started successfully (set by main()).
  static bool ready = false;

  /// A phone that cannot reach the cloud may let people in with their remembered password for this many days
  /// after the last time the server confirmed the account. After that, one online login is required.
  static const int offlineGraceDays = 14;
}

/// Sent to the server with every login (shows in the owner's phone list).
const String kAppVersion = 'sseddume-0.7.0';
