import 'package:flutter/foundation.dart';
import '../cloud/cloud_auth.dart';
import '../cloud/cloud_config.dart';
import '../cloud/sync_engine.dart';
import '../data/models.dart';
import '../data/repo.dart';
import '../data/sync_repo.dart';
import 'strings.dart';
import 'util.dart';

class AppState extends ChangeNotifier {
  bool ready = false;
  bool needsSetup = false;
  bool localChosen = false; // "use on this phone only" picked on the welcome screen
  bool cloudLinked = false; // this phone belongs to a cloud shop
  String shopCode = '';
  String lang = 'en';
  String shopName = '';
  int rounding = 50;
  String themeMode = 'system'; // system | light | dark | black | contrast
  int openingFloat = 0;
  bool blockOversell = false;
  String themeColor = 'green';
  AppUser? user;

  /// Shown on the login screen once (for example "your session ended").
  String? loginNotice;

  /// Licence state sent by the server (the shop's plan, expiry, and whether selling is paused).
  bool licenseBlocked = false;
  String licensePlan = '';
  DateTime? licenseExpires;
  String? licenseKey; // owner only

  /// The build contains cloud settings and the cloud client started.
  bool get cloudAvailable => CloudConfig.ready;

  Future<void> init() async {
    lang = await Repo.getSetting('lang') ?? 'en';
    shopName = await Repo.getSetting('shop_name') ?? '';
    themeMode = await Repo.getSetting('theme_mode') ?? 'system';
    themeColor = await Repo.getSetting('theme_color') ?? 'green';
    openingFloat = int.tryParse(await Repo.getSetting('opening_float') ?? '') ?? 0;
    blockOversell = (await Repo.getSetting('block_oversell')) == '1';
    rounding = int.tryParse(await Repo.getSetting('rounding') ?? '') ?? 50;
    needsSetup = !(await Repo.hasOwner());
    cloudLinked = (await Repo.getSetting('cloud_shop')) != null;
    shopCode = await Repo.getSetting('cloud_shop_code') ?? '';
    final uid = await Repo.getSetting('session_user');
    if (uid != null) {
      final u = await Repo.userById(uid);
      if (u != null && u.active) user = u;
    }
    if (cloudLinked && user != null && (await CloudAuth.token()) == null) {
      // An older build (or an expired session): sign in once with internet to get a secure server session.
      user = null;
      await Repo.setSetting('session_user', null);
    }
    CloudAuth.onSessionLost = sessionLost;
    Sync.i.onRemote = reloadShared;
    Sync.i.onMe = applyMe;
    ready = true;
    notifyListeners();
    if (cloudLinked && user != null) Sync.i.start();
  }

  /// Shared settings or people changed on another phone.
  Future<void> reloadShared() async {
    shopName = await Repo.getSetting('shop_name') ?? shopName;
    rounding = int.tryParse(await Repo.getSetting('rounding') ?? '') ?? rounding;
    openingFloat = int.tryParse(await Repo.getSetting('opening_float') ?? '') ?? openingFloat;
    blockOversell = (await Repo.getSetting('block_oversell')) == '1';
    final u = user;
    if (u != null) {
      final fresh = await Repo.userById(u.id);
      if (fresh == null || !fresh.active) {
        await logout(); // the owner switched this account off
        return;
      }
      user = fresh; // new permissions apply at once
    }
    notifyListeners();
  }

  String tr(String key, [Map<String, String>? args]) {
    var s = Strings.get(lang, key);
    if (args != null) {
      args.forEach((k, v) {
        s = s.replaceAll('{$k}', v);
      });
    }
    return s;
  }

  void chooseLocal() {
    localChosen = true;
    notifyListeners();
  }

  /// Local-only shop (no cloud).
  Future<void> completeSetup({
    required String shop,
    required String name,
    required String username,
    required String password,
  }) async {
    final u = await Repo.createOwner(shop: shop, name: name, username: username, password: password);
    shopName = shop;
    needsSetup = false;
    user = u;
    await Repo.setSetting('session_user', u.id);
    notifyListeners();
  }

  /// Adopt a successful server login: remember the session, the shop and the people, and keep a
  /// local copy of the password so the phone can let people in for a while without internet.
  Future<void> _adopt(CloudLogin r, {required String password}) async {
    await Repo.setSetting('cloud_token', r.token);
    await Repo.setSetting('cloud_shop', r.shopId);
    await Repo.setSetting('cloud_shop_code', r.shopCode);
    await Repo.setSetting('cloud_last_ok', '${nowMs()}');
    await SyncRepo.applyMembers(r.members);
    await SyncRepo.rememberPassword(r.localId, password);
    cloudLinked = true;
    shopCode = r.shopCode;
    if (shopName.isEmpty) shopName = r.shopName;
    await applyMe(r.me);
  }

  /// New shop in the cloud. Needs the licence key and installer password and an internet connection.
  Future<void> completeCloudSetup({
    required String licenseKey,
    required String installerPassword,
    required String shop,
    required String name,
    required String username,
    required String password,
  }) async {
    final localId = newId();
    final r = await CloudAuth.createShop(
      licenseKey: licenseKey,
      installerPassword: installerPassword,
      shopName: shop,
      displayName: name,
      username: username,
      password: password,
      localId: localId,
    );
    final u = await Repo.createOwner(
        shop: shop, name: name, username: username, password: password, id: localId, cloud: true);
    shopName = shop;
    await _adopt(r, password: password);
    needsSetup = false;
    loginNotice = null;
    user = u;
    await Repo.setSetting('session_user', u.id);
    notifyListeners();
    Sync.i.start();
  }

  /// Connect an existing local shop to the cloud: nothing is lost, everything is uploaded.
  Future<void> connectToCloud({
    required String licenseKey,
    required String installerPassword,
    required String currentPassword,
    required String newPassword,
  }) async {
    final u = user;
    if (u == null || u.role != Role.owner) throw const AppError('cloud_not_allowed');
    if (newPassword.length < 6) throw const AppError('pw_short_cloud');
    if (!await SyncRepo.verifyPassword(u.id, currentPassword)) throw const AppError('bad_old_password');
    final r = await CloudAuth.createShop(
      licenseKey: licenseKey,
      installerPassword: installerPassword,
      shopName: shopName,
      displayName: u.displayName,
      username: u.username,
      password: newPassword,
      localId: u.id,
    );
    await _adopt(r, password: newPassword);
    await SyncRepo.markCloud(u.id);
    await SyncRepo.enqueueAll();
    final fresh = await Repo.userById(u.id);
    if (fresh != null) user = fresh;
    notifyListeners();
    Sync.i.start();
  }

  /// The owner forgot the password: licence key + installer password + a new password.
  Future<void> recoverOwner({
    required String licenseKey,
    required String installerPassword,
    required String newPassword,
  }) async {
    final r = await CloudAuth.recoverOwner(
      licenseKey: licenseKey,
      installerPassword: installerPassword,
      newPassword: newPassword,
    );
    await _adopt(r, password: newPassword);
    final u = await Repo.userById(r.localId);
    if (u == null) throw const AppError('cloud_failed');
    needsSetup = false;
    loginNotice = null;
    user = u;
    await Repo.setSetting('session_user', u.id);
    notifyListeners();
    Sync.i.start();
  }

  Future<bool> _offlineAllowed() async {
    final last = int.tryParse(await Repo.getSetting('cloud_last_ok') ?? '');
    if (last == null) return false;
    return nowMs() - last <= CloudConfig.offlineGraceDays * 86400000;
  }

  /// Log in. With the cloud: shop code + username + password (the phone remembers the shop afterwards).
  /// Without internet a phone that already belongs to the shop falls back to the remembered password,
  /// but only for [CloudConfig.offlineGraceDays] days after the server last confirmed the account.
  Future<bool> login(String username, String password, {String? shopCodeInput}) async {
    final code = cloudLinked ? shopCode : (shopCodeInput ?? '').trim().toUpperCase();
    if (cloudAvailable && code.isNotEmpty) {
      try {
        final r = await CloudAuth.signIn(code, username, password);
        await _adopt(r, password: password);
        final u = await Repo.userById(r.localId);
        if (u == null) throw const AppError('cloud_failed');
        needsSetup = false;
        loginNotice = null;
        user = u;
        await Repo.setSetting('session_user', u.id);
        notifyListeners();
        Sync.i.start();
        return true;
      } on AppError catch (e) {
        if (e.key == 'cloud_invalid_credentials') return false;
        if (e.key != 'cloud_offline' || !cloudLinked) rethrow;
        // linked phone without internet: the remembered password works only for a limited time
        if (!await _offlineAllowed()) throw const AppError('cloud_offline_expired');
      }
    }
    final u = await Repo.login(username, password);
    if (u == null) return false;
    loginNotice = null;
    user = u;
    await Repo.setSetting('session_user', u.id);
    notifyListeners();
    if (cloudLinked) Sync.i.start();
    return true;
  }

  Future<void> logout() async {
    final linked = cloudLinked;
    user = null;
    await Repo.setSetting('session_user', null);
    if (linked) {
      try {
        await Sync.i.syncNow().timeout(const Duration(seconds: 8)); // send what is waiting
      } catch (_) {}
      await Sync.i.stop();
      await CloudAuth.signOut();
    }
    notifyListeners();
  }

  /// The server ended this session (password changed, account switched off, phone removed...).
  /// Everything on the phone stays; the person signs in again.
  Future<void> sessionLost() async {
    if (user == null) return;
    user = null;
    loginNotice = 'cloud_session_invalid';
    await Repo.setSetting('session_user', null);
    await CloudAuth.clearToken();
    await Sync.i.stop();
    notifyListeners();
  }

  /// Licence information from the server. Only changes are announced to the screens.
  Future<void> applyMe(Map<String, dynamic> me) async {
    final l = me['license'];
    if (l is! Map) return;
    var changed = false;
    if (l.containsKey('blocked')) {
      final b = l['blocked'] == true;
      if (b != licenseBlocked) {
        licenseBlocked = b;
        changed = true;
      }
    }
    if (l.containsKey('plan')) {
      final plan = '${l['plan'] ?? ''}';
      final exp = l['expiresAt'] == null ? null : DateTime.tryParse('${l['expiresAt']}');
      final key = l['key'] == null ? null : '${l['key']}';
      if (plan != licensePlan || exp != licenseExpires || key != licenseKey) {
        licensePlan = plan;
        licenseExpires = exp;
        licenseKey = key;
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  Future<void> setLang(String l) async {
    lang = l;
    await Repo.setSetting('lang', l);
    notifyListeners();
  }

  Future<void> setThemeMode(String m) async {
    themeMode = m;
    await Repo.setSetting('theme_mode', m);
    notifyListeners();
  }

  Future<void> setThemeColor(String c) async {
    themeColor = c;
    await Repo.setSetting('theme_color', c);
    notifyListeners();
  }

  Future<void> setOpeningFloat(int v) async {
    openingFloat = v;
    await Repo.setSetting('opening_float', '$v');
    notifyListeners();
  }

  Future<void> setBlockOversell(bool v) async {
    blockOversell = v;
    await Repo.setSetting('block_oversell', v ? '1' : '0');
    notifyListeners();
  }

  Future<void> setShopName(String n) async {
    shopName = n;
    await Repo.setSetting('shop_name', n);
    notifyListeners();
  }

  Future<void> setRounding(int r) async {
    rounding = r;
    await Repo.setSetting('rounding', '$r');
    notifyListeners();
  }
}
