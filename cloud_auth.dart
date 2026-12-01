import 'package:supabase_flutter/supabase_flutter.dart';
import '../data/models.dart';
import '../data/repo.dart';
import '../data/sync_repo.dart';
import 'cloud_config.dart';

/// Talking to the cloud about people: creating a shop, logging in, adding and changing workers.
class CloudAuth {
  static SupabaseClient get _sb => Supabase.instance.client;

  /// Workers type shop code + username + password. The cloud sees a made-up address for each person.
  static String email(String username, String shopCode) =>
      '${username.trim().toLowerCase()}@${shopCode.trim().toLowerCase()}.sseddume.app';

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

  static String _errKey(String code) {
    switch (code) {
      case 'bad_activation_code':
        return 'cloud_bad_activation_code';
      case 'username_taken':
        return 'cloud_username_taken';
      case 'bad_input':
        return 'cloud_bad_input';
      case 'not_allowed':
        return 'cloud_not_allowed';
      default:
        return 'cloud_failed';
    }
  }

  static Future<Map<String, dynamic>> _call(Map<String, Object?> body) async {
    try {
      final res = await _sb.functions.invoke('team-admin', body: body);
      final data = res.data;
      if (data is Map) {
        if (data['error'] != null) throw AppError(_errKey('${data['error']}'));
        return Map<String, dynamic>.from(data);
      }
      throw const AppError('cloud_failed');
    } on AppError {
      rethrow;
    } catch (e) {
      throw AppError(looksOffline('$e') ? 'cloud_offline' : 'cloud_failed');
    }
  }

  /// Creates the shop and its owner account in the cloud. Needs the activation code you gave the shop.
  static Future<({String id, String code})> createShop({
    required String activation,
    required String shopName,
    required String displayName,
    required String username,
    required String password,
    required String localId,
  }) async {
    final r = await _call({
      'action': 'create_shop',
      'activation_code': activation.trim(),
      'shop_name': shopName,
      'display_name': displayName,
      'username': username.trim().toLowerCase(),
      'password': password,
      'local_id': localId,
    });
    return (id: '${r['shop_id']}', code: '${r['shop_code']}');
  }

  static Future<User> signIn(String shopCode, String username, String password) async {
    try {
      final res = await _sb.auth.signInWithPassword(email: email(username, shopCode), password: password);
      final u = res.user;
      if (u == null) throw const AppError('bad_login');
      return u;
    } on AppError {
      rethrow;
    } catch (e) {
      final s = '$e'.toLowerCase();
      if (s.contains('invalid login') || s.contains('invalid_credentials') || s.contains('invalid credentials')) {
        throw const AppError('bad_login');
      }
      throw AppError(looksOffline(s) ? 'cloud_offline' : 'cloud_failed');
    }
  }

  /// Log in with shop code + username + password. On a phone that is new to the shop this also
  /// connects the phone to the shop. Returns the person's local id.
  static Future<String> joinLogin(String shopCode, String username, String password) async {
    final u = await signIn(shopCode, username, password);
    try {
      final m = await _sb.from('members').select().eq('user_id', u.id).maybeSingle();
      if (m == null || m['active'] != true) {
        await _sb.auth.signOut();
        throw const AppError('cloud_disabled');
      }
      await Repo.setSetting('cloud_shop', '${m['shop_id']}');
      await Repo.setSetting('cloud_shop_code', shopCode.trim().toUpperCase());
      await refreshMembers();
      return '${m['local_id']}';
    } on AppError {
      rethrow;
    } catch (e) {
      throw AppError(looksOffline('$e') ? 'cloud_offline' : 'cloud_failed');
    }
  }

  /// Fetches the shop's people and updates this phone's list. True if something changed.
  static Future<bool> refreshMembers() async {
    if (!CloudConfig.ready) return false;
    final shop = await Repo.getSetting('cloud_shop');
    if (shop == null) return false;
    final rows = await _sb.from('members').select().eq('shop_id', shop);
    return SyncRepo.applyMembers(List<Map<String, dynamic>>.from(rows));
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
    await _call({
      'action': 'upsert_member',
      'local_id': localId,
      if (username != null) 'username': username.trim().toLowerCase(),
      if (displayName != null) 'display_name': displayName,
      if (role != null) 'role': role,
      if (password != null) 'password': password,
      if (active != null) 'active': active,
      if (setPerms) 'perms': perms?.map((p) => p.name).toList(),
    });
    await refreshMembers();
  }

  static Future<void> signOut() async {
    if (!CloudConfig.ready) return;
    try {
      await _sb.auth.signOut();
    } catch (_) {}
  }

  static bool get hasSession => CloudConfig.ready && _sb.auth.currentSession != null;
}
