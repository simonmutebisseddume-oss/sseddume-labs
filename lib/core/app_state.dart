import 'package:flutter/foundation.dart';
import '../data/models.dart';
import '../data/repo.dart';
import 'strings.dart';

class AppState extends ChangeNotifier {
  bool ready = false;
  bool needsSetup = false;
  String lang = 'en';
  String shopName = '';
  int rounding = 50;
  String themeMode = 'system'; // system | light | dark | black | contrast
  int openingFloat = 0;
  bool blockOversell = false;
  String themeColor = 'green';
  AppUser? user;

  Future<void> init() async {
    lang = await Repo.getSetting('lang') ?? 'en';
    shopName = await Repo.getSetting('shop_name') ?? '';
    themeMode = await Repo.getSetting('theme_mode') ?? 'system';
    themeColor = await Repo.getSetting('theme_color') ?? 'green';
    openingFloat = int.tryParse(await Repo.getSetting('opening_float') ?? '') ?? 0;
    blockOversell = (await Repo.getSetting('block_oversell')) == '1';
    rounding = int.tryParse(await Repo.getSetting('rounding') ?? '') ?? 50;
    needsSetup = !(await Repo.hasOwner());
    final uid = await Repo.getSetting('session_user');
    if (uid != null) {
      final u = await Repo.userById(uid);
      if (u != null && u.active) user = u;
    }
    ready = true;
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

  Future<bool> login(String username, String password) async {
    final u = await Repo.login(username, password);
    if (u == null) return false;
    user = u;
    await Repo.setSetting('session_user', u.id);
    notifyListeners();
    return true;
  }

  Future<void> logout() async {
    user = null;
    await Repo.setSetting('session_user', null);
    notifyListeners();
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
