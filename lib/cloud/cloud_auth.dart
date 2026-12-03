import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/util.dart';
import '../data/models.dart';
import '../data/repo.dart';
import '../data/sync_repo.dart';
import 'cloud_config.dart';

/// Result from calling `sl_create_plain_licence` on Supabase.
class PlainLicenceResult {
  final String primaryKey;
  final List<String> allKeys;
  final int shops;
  final int workersPerShop;
  final int totalWorkers;
  final int maxDevicesPerShop;
  final String plan;

  const PlainLicenceResult({
    required this.primaryKey,
    required this.allKeys,
    required this.shops,
    required this.workersPerShop,
    required this.totalWorkers,
    required this.maxDevicesPerShop,
    required this.plan,
  });

  String get summary =>
      '$primaryKey · $plan · $workersPerShop workers/shop · $maxDevicesPerShop phones/shop';
}

/// What a successful sign-in, shop activation or owner recovery gives back.
class CloudLogin {
  final String token;
  final String shopId;
  final String shopCode;
  final String shopName;
  final String localId;
  final List> members;
  final Map<String, dynamic> me;
  const CloudLogin({
    required this.token,
    required this.shopId,
    required this.shopCode,
    required this.shopName,
    required this.localId,
    required this.members,
    required this.me,
  });
}

/// Talking to the cloud about people and sessions.
///
/// The phone never touches a table. It calls server functions (sl_*) with a private session token;
/// the server decides who the caller really is and what they may do. Passwords are checked and
/// stored (bcrypt) only on the server.
class CloudAuth {
  static SupabaseClient get _sb => Supabase.instance.client;

  /// Called when the server says the session is no longer valid (password changed, account switched off,
  /// signed in elsewhere, licence or device removed). The app then asks the person to sign in again.
  static Future<void> Function()? onSessionLost;

  static int _stamp = 0;

  static Future<String?> token() => Repo.getSetting('cloud_token');
  static Future<void> clearToken() => Repo.setSetting('cloud_token', null);

  static bool looksOffline(String raw) {
    final s = raw.toLowerCase();
    return s.contains('socket') ||
        s.contains('host lookup') ||
        s.contains('connection') ||
        s.contains('timeout') ||
        s.contains('timed out') ||
        s.contains('network') ||
        s.contains('retryable') ||
        s.contains('clientexception');
  }

  /// Server error code (INVALID_CREDENTIALS) -> translation key (cloud_invalid_credentials).
  static String errKey(String code) => 'cloud_${code.trim().toLowerCase()}';

  static final RegExp _codeRe = RegExp(r'^[A-Z_]{3,40}$');

  /// Remember the last time the server confirmed us (used to limit offline logins).
  static void _touch() {
    final now = nowMs();
    if (now - _stamp > 60000) {
      _stamp = now;
      Repo.setSetting('cloud_last_ok', '$now');
    }
  }

  /// Calls one server function. Throws [AppError] with a translation key on any failure.
  static Future> rpc(String fn, Map<String, Object?> params, {bool needToken = true}) async {
    var p = params;
    if (needToken) {
      final t = await token();
      if (t == null) throw const AppError('cloud_session_invalid');
      p = {'p_token': t, ...params};
    }
    try {
      final res = await _sb.rpc(fn, params: p).timeout(const Duration(seconds: 40));
      if (res is! Map) throw const AppError('cloud_failed');
      final m = Map<String, dynamic>.from(res);
      if (m['ok'] == false) throw AppError(errKey('${m['error']}'));
      _touch();
      return m;
    } on AppError {
      rethrow;
    } on PostgrestException catch (e) {
      final code = e.message.trim().toUpperCase();
      if (code == 'SESSION_INVALID') {
        await clearToken();
        final f = onSessionLost;
        if (f != null) await f();
        throw const AppError('cloud_session_invalid');
      }
      if (_codeRe.hasMatch(code)) throw AppError(errKey(code));
      throw AppError(looksOffline('$e') ? 'cloud_offline' : 'cloud_failed');
    } catch (e) {
      throw AppError(looksOffline('$e') ? 'cloud_offline' : 'cloud_failed');
    }
  }

  /// Generates licence(s) on Supabase from plain English using the installer password.
  static Future<PlainLicenceResult> createPlainLicence({
    required String installerPassword,
    required String plainText,
    String? licenseKey,
    int? daysValid,
  }) async {
    final m = await rpc(
      'sl_create_plain_licence',
      {
        'p_installer_password': installerPassword,
        'p_plain_text': plainText.trim(),
        'p_license_key': (licenseKey == null || licenseKey.trim().isEmpty) ? null : licenseKey.trim(),
        'p_days_valid': daysValid,
      },
      needToken: false,
    );
    final rawKeys = (m['license_keys'] as List?) ?? const [];
    final keys = rawKeys.map((e) => '$e').where((s) => s.isNotEmpty).toList();
    if (keys.isEmpty) throw const AppError('cloud_failed');
    return PlainLicenceResult(
      primaryKey: keys.first,
      allKeys: keys,
      shops: (m['shops'] as num?)?.toInt() ?? 1,
      workersPerShop: (m['workers_per_shop'] as num?)?.toInt() ?? 2,
      totalWorkers: (m['total_workers'] as num?)?.toInt() ?? 2,
      maxDevicesPerShop: (m['max_devices_per_shop'] as num?)?.toInt() ?? 3,
      plan: '${m['plan'] ?? 'STARTER_3'}',
    );
  }

  static CloudLogin _login(Map<String, dynamic> m) {
    final me = Map<String, dynamic>.from(m['me'] as Map);
    final shop = Map<String, dynamic>.from(me['shop'] as Map);
    final acc = Map<String, dynamic>.from(me['account'] as Map);
    final members = (m['members'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    return CloudLogin(
      token: '${m['token']}',
      shopId: '${shop['id']}',
      shopCode: '${shop['code']}',
      shopName: '${shop['name']}',
      localId: '${acc['localId']}',
      members: members,
      me: me,
    );
  }

  /// Creates the shop and its owner in the cloud. Needs the licence key and the installer password
  /// you gave the shop's installer (this phone, once).
  static Future<CloudLogin> createShop({
    required String licenseKey,
    required String installerPassword,
    required String shopName,
    required String displayName,
    required String username,
    required String password,
    required String localId,
  }) async {
    final m = await rpc(
      'sl_activate_shop',
      {
        'p_license_key': licenseKey.trim(),
        'p_installer_password': installerPassword,
        'p_shop_name': shopName,
        'p_owner_name': displayName,
        'p_owner_username': username.trim().toLowerCase(),
        'p_owner_password': password,
        'p_local_id': localId,
        'p_device_id': await SyncRepo.deviceId(),
        'p_app_version': kAppVersion,
      },
      needToken: false,
    );
    return _login(m);
  }

  /// Log in with shop code + username + password. Throws [AppError]('cloud_invalid_credentials') if wrong.
  static Future<CloudLogin> signIn(String shopCode, String username, String password) async {
    final m = await rpc(
      'sl_login',
      {
        'p_shop_code': shopCode.trim().toUpperCase(),
        'p_username': username.trim().toLowerCase(),
        'p_password': password,
        'p_device_id': await SyncRepo.deviceId(),
        'p_app_version': kAppVersion,
      },
      needToken: false,
    );
    return _login(m);
  }

  /// The owner forgot the password: licence key + installer password + a new password.
  static Future<CloudLogin> recoverOwner({
    required String licenseKey,
    required String installerPassword,
    required String newPassword,
  }) async {
    final m = await rpc(
      'sl_recover_owner',
      {
        'p_license_key': licenseKey.trim(),
        'p_installer_password': installerPassword,
        'p_new_password': newPassword,
        'p_device_id': await SyncRepo.deviceId(),
        'p_app_version': kAppVersion,
      },
      needToken: false,
    );
    return _login(m);
  }

  static Future<void> signOut() async {
    final t = await token();
    await clearToken();
    if (t == null || !CloudConfig.ready) return;
    try {
      await _sb.rpc('sl_logout', params: {'p_token': t}).timeout(const Duration(seconds: 6));
    } catch (_) {
      // the session also expires on its own
    }
  }

  /// Change my own password (all my other phones are signed out by the server).
  static Future<void> changePassword(String oldPw, String newPw) async {
    await rpc('sl_change_password', {'p_old': oldPw, 'p_new': newPw});
  }

  /// Owner only: the shop's phones and licence.
  static Future> devices() => rpc('sl_list_devices', {});

  /// Owner only: free a phone seat (that phone is signed out).
  static Future<void> removeDevice(String deviceId) async {
    await rpc('sl_remove_device', {'p_device_id': deviceId});
  }

  /// Owner only. Add a worker, or change one: pass only what changes.
  /// [perms] is sent when [setPerms] is true (null = back to the role's defaults).
  static Future<void> upsertMember({
    required String localId,
    String? username,
    String? displayName,
    String? role,
    String? password,
    bool? active,
    bool setPerms = false,
    Set<Perm>? perms,
  }) async {
    final body = <String, Object?>{
      'local_id': localId,
      if (username != null) 'username': username.trim().toLowerCase(),
      if (displayName != null) 'display_name': displayName,
      if (role != null) 'role': role,
      if (password != null) 'password': password,
      if (active != null) 'active': active,
      if (setPerms) 'perms': perms?.map((p) => p.name).toList(),
    };
    final m = await rpc('sl_upsert_member', {'p_body': body});
    final list = m['members'];
    if (list is List) {
      await SyncRepo.applyMembers(list.map((e) => Map<String, dynamic>.from(e as Map)).toList());
    }
  }

  static bool get hasClient => CloudConfig.ready;
}
