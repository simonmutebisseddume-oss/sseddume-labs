import 'package:flutter/material.dart';
import '../cloud/cloud_auth.dart';
import 'cloud_screens.dart';
import 'common.dart';

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});
  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final _shop = TextEditingController();
  final _name = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _installerPw = TextEditingController(text: r'Kyamuganga@1');
  final _plainSpec = TextEditingController(text: '1 owner two shops 5 workers per shop');
  final _autoLicence = TextEditingController();
  PlainLicenceResult? _generated;
  bool _generating = false;
  bool _busy = false;

  @override
  void dispose() {
    _shop.dispose();
    _name.dispose();
    _user.dispose();
    _pass.dispose();
    _installerPw.dispose();
    _plainSpec.dispose();
    _autoLicence.dispose();
    super.dispose();
  }

  Future<void> _generateLicence({bool silent = false}) async {
    if (!context.app.cloudAvailable) return;
    final pw = _installerPw.text.trim();
    final spec = _plainSpec.text.trim();
    if (pw.isEmpty || spec.isEmpty) {
      if (!silent) toast(context, context.tr('fill_all'));
      return;
    }
    setState(() => _generating = true);
    try {
      final res = await CloudAuth.createPlainLicence(
        installerPassword: pw,
        plainText: spec,
      );
      if (!mounted) return;
      setState(() {
        _generated = res;
        _autoLicence.text = res.primaryKey;
        _generating = false;
      });
      if (!silent) toast(context, 'Licence ready: ${res.primaryKey}');
    } catch (e) {
      if (mounted) {
        setState(() => _generating = false);
        if (!silent) toast(context, errMsg(context, e));
      }
    }
  }

  Future<void> _go() async {
    final fields = [_shop, _name, _user, _pass];
    if (fields.any((c) => c.text.trim().isEmpty)) {
      toast(context, context.tr('fill_all'));
      return;
    }
    if (_pass.text.length < 4) {
      toast(context, context.tr('pw_short'));
      return;
    }
    setState(() => _busy = true);
    try {
      if (context.app.cloudAvailable && _autoLicence.text.trim().isEmpty) {
        await _generateLicence(silent: false);
        if (!mounted) return;
        if (_autoLicence.text.trim().isEmpty) {
          setState(() => _busy = false);
          return;
        }
      }
      await context.app.completeSetup(
        shop: _shop.text.trim(),
        name: _name.text.trim(),
        username: _user.text.trim(),
        password: _pass.text,
      );
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        toast(context, errMsg(context, e));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final showLicenceBox = context.app.cloudAvailable;
    return Scaffold(
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.all(24), children: [
          const Align(alignment: Alignment.centerRight, child: LangChips()),
          const SizedBox(height: 16),
          const Brand(),
          const SizedBox(height: 24),
          Text(t('setup_title'), style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(t('setup_hint')),
          const SizedBox(height: 16),
          TextField(controller: _shop, decoration: deco(t('shop_name'), icon: Icons.storefront)),
          const SizedBox(height: 12),
          TextField(controller: _name, decoration: deco(t('your_name'), icon: Icons.person)),
          const SizedBox(height: 12),
          TextField(
            controller: _user,
            autocorrect: false,
            decoration: deco(t('username'), icon: Icons.alternate_email),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pass,
            obscureText: true,
            decoration: deco(t('password'), icon: Icons.lock),
          ),
          if (showLicenceBox) ...[
            const SizedBox(height: 16),
            TextField(
              controller: _installerPw,
              obscureText: true,
              decoration: deco('Installer Password', icon: Icons.admin_panel_settings),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _plainSpec,
              maxLines: 2,
              decoration: deco(
                'Licence in plain English',
                hint: 'e.g. 1 owner two shops 5 workers per shop',
                icon: Icons.description,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _autoLicence,
                    readOnly: true,
                    decoration: deco('Auto-filled Licence Key', icon: Icons.vpn_key),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  onPressed: (_generating || _busy) ? null : () => _generateLicence(silent: false),
                  child: Text(_generating ? '...' : 'Generate'),
                ),
              ],
            ),
            if (_generated != null) ...[
              const SizedBox(height: 6),
              Text(
                _generated!.summary,
                style: TextStyle(color: Theme.of(context).hintColor, fontSize: 12),
              ),
            ],
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _busy ? null : _go,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(t('create_account')),
            ),
          ),
        ]),
      ),
    );
  }
}

class LoginScreen extends StatefulWidget {
  /// true when a phone joins an existing shop: also asks for the shop code.
  final bool join;
  const LoginScreen({super.key, this.join = false});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _code = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _code.dispose();
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    if (_busy) return;
    if (widget.join && _code.text.trim().isEmpty) {
      toast(context, context.tr('fill_all'));
      return;
    }
    setState(() => _busy = true);
    try {
      final ok = await context.app.login(_user.text, _pass.text, shopCodeInput: widget.join ? _code.text : null);
      if (!mounted) return;
      if (!ok) {
        setState(() => _busy = false);
        toast(context, context.tr('bad_login'));
        return;
      }
      if (widget.join) Navigator.of(context).popUntil((r) => r.isFirst);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        toast(context, errMsg(context, e));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final app = context.app;
    return Scaffold(
      appBar: widget.join ? AppBar() : null,
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.all(24), children: [
          const Align(alignment: Alignment.centerRight, child: LangChips()),
          SizedBox(height: widget.join ? 8 : 40),
          const Brand(),
          const SizedBox(height: 8),
          Center(child: Text(app.shopName)),
          if (!widget.join && app.cloudLinked && app.shopCode.isNotEmpty)
            Center(child: Text('${t('shop_code')}: ${app.shopCode}', style: TextStyle(color: Theme.of(context).hintColor))),
          const SizedBox(height: 28),
          if (app.loginNotice != null) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.orange.withAlpha(40), borderRadius: BorderRadius.circular(10)),
              child: Text(t(app.loginNotice!)),
            ),
            const SizedBox(height: 12),
          ],
          if (widget.join) ...[
            TextField(
              controller: _code,
              autocorrect: false,
              textCapitalization: TextCapitalization.characters,
              decoration: deco(t('shop_code'), icon: Icons.storefront),
            ),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _user,
            autocorrect: false,
            decoration: deco(t('username'), icon: Icons.person),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pass,
            obscureText: true,
            onSubmitted: (_) => _go(),
            decoration: deco(t('password'), icon: Icons.lock),
          ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _busy ? null : _go,
            child: Padding(padding: const EdgeInsets.all(12), child: Text(_busy ? '...' : t('login'))),
          ),
          if (app.cloudAvailable)
            TextButton(
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RecoverOwnerScreen())),
              child: Text(t('recover_owner')),
            ),
        ]),
      ),
    );
  }
}
