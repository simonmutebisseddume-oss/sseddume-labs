import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  final _act = TextEditingController();
  final _shop = TextEditingController();
  final _name = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_act, _shop, _name, _user, _pass]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _go() async {
    if (_busy) return;
    if ([_act, _shop, _name, _user, _pass].any((c) => c.text.trim().isEmpty)) {
      toast(context, context.tr('fill_all'));
      return;
    }
    setState(() => _busy = true);
    try {
      await context.app.completeCloudSetup(
        activation: _act.text,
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
        TextField(controller: _act, autocorrect: false, decoration: deco(t('activation_code'), icon: Icons.vpn_key)),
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
  final act = TextEditingController();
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
            TextField(controller: act, autocorrect: false, decoration: deco(ctx.tr('activation_code'))),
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
                        activation: act.text,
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
      builder: (ctx, st, _) => ListTile(
        leading: Icon(syncIcon(st.state), color: st.state == 'idle' ? kGreen : null),
        title: Text(syncLabel(ctx, st)),
        subtitle: st.message == null ? null : Text(st.message!, maxLines: 3, overflow: TextOverflow.ellipsis),
        trailing: TextButton(onPressed: () => Sync.i.syncNow(), child: Text(t('sync_now'))),
      ),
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
