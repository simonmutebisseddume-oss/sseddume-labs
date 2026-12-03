import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../core/app_state.dart';
import '../cloud/cloud_auth.dart';
import '../cloud/sync_engine.dart';
import '../core/util.dart';
import 'auth_screens.dart';
import 'common.dart';

/// First screen of a phone that has no shop yet (cloud builds only).
class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return Scaffold(
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.all(24), children: [
          const Align(alignment: Alignment.centerRight, child: LangChips()),
          const SizedBox(height: 24),
          const Brand(),
          const SizedBox(height: 24),
          Text(t('welcome_title'), textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(t('welcome_hint'), textAlign: TextAlign.center),
          const SizedBox(height: 28),
          FilledButton.icon(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const CloudSetupScreen())),
            icon: const Icon(Icons.add_business),
            label: Padding(padding: const EdgeInsets.all(12), child: Text(t('create_shop_cloud'))),
          ),
          const SizedBox(height: 12),
          FilledButton.tonalIcon(
            onPressed: () =>
                Navigator.push(context, MaterialPageRoute(builder: (_) => const LoginScreen(join: true))),
            icon: const Icon(Icons.login),
            label: Padding(padding: const EdgeInsets.all(12), child: Text(t('join_shop'))),
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RecoverOwnerScreen())),
            child: Text(t('recover_owner')),
          ),
          TextButton(onPressed: () => context.app.chooseLocal(), child: Text(t('use_local'))),
        ]),
      ),
    );
  }
}

/// Create a new shop in the cloud (owner, once).
class CloudSetupScreen extends StatefulWidget {
  const CloudSetupScreen({super.key});
  @override
  State<CloudSetupScreen> createState() => _CloudSetupScreenState();
}

class _CloudSetupScreenState extends State<CloudSetupScreen> {
  final _lic = TextEditingController();
  final _inst = TextEditingController();
  final _shop = TextEditingController();
  final _name = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_lic, _inst, _shop, _name, _user, _pass]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _go() async {
    if (_busy) return;
    if ([_lic, _inst, _shop, _name, _user, _pass].any((c) => c.text.trim().isEmpty)) {
      toast(context, context.tr('fill_all'));
      return;
    }
    setState(() => _busy = true);
    try {
      await context.app.completeCloudSetup(
        licenseKey: _lic.text,
        installerPassword: _inst.text,
        shop: _shop.text.trim(),
        name: _name.text.trim(),
        username: _user.text.trim(),
        password: _pass.text,
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(ctx.tr('shop_code')),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            SelectableText(ctx.app.shopCode, style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Text(ctx.tr('shop_code_hint')),
          ]),
          actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('done')))],
        ),
      );
      if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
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
    return Scaffold(
      appBar: AppBar(title: Text(t('create_shop_cloud'))),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        TextField(
          controller: _lic,
          autocorrect: false,
          textCapitalization: TextCapitalization.characters,
          decoration: deco(t('license_key'), icon: Icons.vpn_key),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _inst,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: deco(t('installer_password'), icon: Icons.admin_panel_settings),
        ),
        const SizedBox(height: 12),
        TextField(controller: _shop, decoration: deco(t('shop_name'), icon: Icons.storefront)),
        const SizedBox(height: 12),
        TextField(controller: _name, decoration: deco(t('your_name'), icon: Icons.person)),
        const SizedBox(height: 12),
        TextField(controller: _user, autocorrect: false, decoration: deco(t('username'), icon: Icons.alternate_email)),
        const SizedBox(height: 12),
        TextField(
          controller: _pass,
          obscureText: true,
          decoration: deco(t('new_cloud_password'), icon: Icons.lock),
        ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _busy ? null : _go,
          child: Padding(padding: const EdgeInsets.all(12), child: Text(_busy ? '...' : t('create_account'))),
        ),
      ]),
    );
  }
}

/// Owner of an existing phone-only shop: connect it to the cloud. Nothing is lost.
Future<void> showConnectCloud(BuildContext context) async {
  final lic = TextEditingController();
  final inst = TextEditingController();
  final cur = TextEditingController();
  final nw = TextEditingController();
  var busy = false;
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: Text(ctx.tr('cloud_connect')),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(ctx.tr('cloud_connect_hint')),
            const SizedBox(height: 12),
            TextField(
              controller: lic,
              autocorrect: false,
              textCapitalization: TextCapitalization.characters,
              decoration: deco(ctx.tr('license_key')),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: inst,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: deco(ctx.tr('installer_password')),
            ),
            const SizedBox(height: 10),
            TextField(controller: cur, obscureText: true, decoration: deco(ctx.tr('current_password'))),
            const SizedBox(height: 10),
            TextField(controller: nw, obscureText: true, decoration: deco(ctx.tr('new_cloud_password'))),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(ctx, false),
            child: Text(ctx.tr('cancel')),
          ),
          FilledButton(
            onPressed: busy
                ? null
                : () async {
                    setS(() => busy = true);
                    try {
                      await ctx.app.connectToCloud(
                        licenseKey: lic.text,
                        installerPassword: inst.text,
                        currentPassword: cur.text,
                        newPassword: nw.text,
                      );
                      if (ctx.mounted) Navigator.pop(ctx, true);
                    } catch (e) {
                      setS(() => busy = false);
                      if (ctx.mounted) toast(ctx, errMsg(ctx, e));
                    }
                  },
            child: Text(busy ? '...' : ctx.tr('save')),
          ),
        ],
      ),
    ),
  );
  if (ok == true && context.mounted) toast(context, context.tr('cloud_connected'));
}

String syncLabel(BuildContext context, SyncStatus st) {
  final tr = context.tr;
  switch (st.state) {
    case 'syncing':
      return tr('sync_syncing');
    case 'idle':
      return tr('sync_idle', {'t': st.lastOk == null ? '' : fmtDateTime(st.lastOk!)});
    case 'offline':
      return tr('sync_offline', {'n': '${st.pending}'});
    case 'auth':
      return tr('sync_auth');
    case 'blocked':
      return tr('sync_blocked');
    case 'error':
      return tr('sync_error');
    default:
      return '';
  }
}

IconData syncIcon(String state) {
  switch (state) {
    case 'idle':
      return Icons.cloud_done;
    case 'syncing':
      return Icons.cloud_sync;
    case 'error':
    case 'blocked':
      return Icons.error_outline;
    default:
      return Icons.cloud_off;
  }
}

/// Small cloud icon for app bars: shows whether everything is saved to the cloud; tap to sync now.
class SyncBadge extends StatelessWidget {
  const SyncBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: Sync.i.status,
      builder: (ctx, st, _) {
        if (st.state == 'off') return const SizedBox.shrink();
        return IconButton(
          tooltip: syncLabel(ctx, st),
          icon: Badge(
            isLabelVisible: st.pending > 0,
            label: Text('${st.pending}'),
            child: Icon(syncIcon(st.state)),
          ),
          onPressed: () {
            Sync.i.syncNow();
            toast(ctx, syncLabel(ctx, st));
          },
        );
      },
    );
  }
}

/// Sync status line for the More screen, with the technical reason if something is wrong.
class SyncTile extends StatelessWidget {
  const SyncTile({super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    if (!context.app.cloudLinked) return const SizedBox.shrink();
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: Sync.i.status,
      builder: (ctx, st, _) => Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          leading: Icon(syncIcon(st.state), color: st.state == 'idle' ? kGreen : null),
          title: Text(syncLabel(ctx, st)),
          subtitle: st.message == null ? null : Text(ctx.tr(st.message!), maxLines: 3, overflow: TextOverflow.ellipsis),
          trailing: TextButton(onPressed: () => Sync.i.syncNow(), child: Text(t('sync_now'))),
        ),
        ValueListenableBuilder<String?>(
          valueListenable: Sync.i.notice,
          builder: (c2, n, _) {
            if (n == null) return const SizedBox.shrink();
            final parts = n.split('|');
            return ListTile(
              leading: const Icon(Icons.gpp_maybe, color: Colors.orange),
              title: Text(c2.tr('sync_refused', {'n': parts.first, 'why': parts.length > 1 ? parts[1] : ''})),
              trailing: TextButton(onPressed: () => Sync.i.dismissNotice(), child: Text(c2.tr('dismiss'))),
            );
          },
        ),
      ]),
    );
  }
}

/// Shop code with a copy button (owner shares it with workers).
class ShopCodeTile extends StatelessWidget {
  const ShopCodeTile({super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final code = context.app.shopCode;
    if (code.isEmpty) return const SizedBox.shrink();
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.vpn_key),
      title: Text('${t('shop_code')}: $code', style: const TextStyle(fontWeight: FontWeight.w800)),
      subtitle: Text(t('shop_code_hint')),
      trailing: IconButton(
        icon: const Icon(Icons.copy),
        onPressed: () async {
          await Clipboard.setData(ClipboardData(text: code));
          if (context.mounted) toast(context, context.tr('saved'));
        },
      ),
    );
  }
}


/// Orange strip shown on every screen while the licence is suspended or expired.
class LicenseBanner extends StatelessWidget {
  const LicenseBanner({super.key});

  @override
  Widget build(BuildContext context) {
    if (!context.watch<AppState>().licenseBlocked) return const SizedBox.shrink();
    return Material(
      color: Colors.orange.shade800,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(children: [
            const Icon(Icons.lock_clock, color: Colors.white, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(context.tr('license_banner'), style: const TextStyle(color: Colors.white, fontSize: 12.5)),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Owner forgot the password: licence key + installer password + new password.
class RecoverOwnerScreen extends StatefulWidget {
  const RecoverOwnerScreen({super.key});
  @override
  State<RecoverOwnerScreen> createState() => _RecoverOwnerScreenState();
}

class _RecoverOwnerScreenState extends State<RecoverOwnerScreen> {
  final _lic = TextEditingController();
  final _inst = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _lic.dispose();
    _inst.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    if (_busy) return;
    if ([_lic, _inst, _pass].any((c) => c.text.trim().isEmpty)) {
      toast(context, context.tr('fill_all'));
      return;
    }
    setState(() => _busy = true);
    try {
      await context.app.recoverOwner(
        licenseKey: _lic.text,
        installerPassword: _inst.text,
        newPassword: _pass.text,
      );
      if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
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
    return Scaffold(
      appBar: AppBar(title: Text(t('recover_owner'))),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        Text(t('recover_hint')),
        const SizedBox(height: 16),
        TextField(
          controller: _lic,
          autocorrect: false,
          textCapitalization: TextCapitalization.characters,
          decoration: deco(t('license_key'), icon: Icons.vpn_key),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _inst,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: deco(t('installer_password'), icon: Icons.admin_panel_settings),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _pass,
          obscureText: true,
          decoration: deco(t('new_cloud_password'), icon: Icons.lock),
        ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _busy ? null : _go,
          child: Padding(padding: const EdgeInsets.all(12), child: Text(_busy ? '...' : t('recover_go'))),
        ),
      ]),
    );
  }
}

/// Owner: the licence, and the phones that use the shop's seats (remove a lost phone).
class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key});
  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  Map<String, dynamic>? _data;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await CloudAuth.devices();
      if (mounted) setState(() => _data = d);
    } catch (e) {
      if (mounted) setState(() => _error = errMsg(context, e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final d = _data;
    final me = d == null ? null : Map<String, dynamic>.from(d['me'] as Map);
    final lic = me == null ? null : Map<String, dynamic>.from(me['license'] as Map);
    final devices = d == null ? <Map<String, dynamic>>[] : (d['devices'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final mine = d == null ? '' : '${d['myDevice']}';
    return Scaffold(
      appBar: AppBar(title: Text(t('devices'))),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!)))
          : d == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(children: [
                  if (lic != null) ...[
                    ListTile(
                      leading: Icon(lic['blocked'] == true ? Icons.error_outline : Icons.verified, color: lic['blocked'] == true ? Colors.orange : kGreen),
                      title: Text(lic['blocked'] == true ? t('lic_status_blocked') : t('lic_status_ok')),
                      subtitle: Text('${lic['key'] ?? ''}'),
                    ),
                    ListTile(dense: true, title: Text(t('lic_plan')), trailing: Text('${lic['plan']}')),
                    ListTile(
                      dense: true,
                      title: Text(t('lic_expires')),
                      trailing: Text(lic['expiresAt'] == null
                          ? t('lic_never')
                          : fmtDate((DateTime.tryParse('${lic['expiresAt']}') ?? DateTime.now()).millisecondsSinceEpoch)),
                    ),
                    ListTile(dense: true, title: Text(t('lic_workers')), trailing: Text('${lic['maxWorkers']}')),
                    ListTile(dense: true, title: Text(t('lic_phones')), trailing: Text('${devices.length} / ${lic['maxDevices']}')),
                    const Divider(),
                  ],
                  Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), child: Text(t('devices_hint'))),
                  for (final dv in devices)
                    ListTile(
                      leading: const Icon(Icons.phone_android),
                      title: Text('${dv['activeUser'] ?? ''}${dv['deviceId'] == mine ? ' · ${t('this_phone')}' : ''}'),
                      subtitle: Text('${t('last_seen')}: ${fmtDateTime((DateTime.tryParse('${dv['lastSeen']}') ?? DateTime.now()).millisecondsSinceEpoch)} · ${dv['appVersion'] ?? ''}'),
                      trailing: dv['deviceId'] == mine
                          ? null
                          : IconButton(
                              tooltip: t('remove_device'),
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () async {
                                if (!await confirmDialog(context, t('remove_device'), body: '${dv['activeUser'] ?? ''}')) return;
                                try {
                                  await CloudAuth.removeDevice('${dv['deviceId']}');
                                  if (context.mounted) toast(context, context.tr('device_removed'));
                                  await _load();
                                } catch (e) {
                                  if (context.mounted) toast(context, errMsg(context, e));
                                }
                              },
                            ),
                    ),
                ]),
    );
  }
}
