import 'dart:async';
import 'package:flutter/foundation.dart';
import '../data/models.dart';
import '../data/repo.dart';
import '../data/sync_repo.dart';
import 'cloud_auth.dart';
import 'cloud_config.dart';

class SyncStatus {
  /// off | idle | syncing | offline | auth | blocked | error
  final String state;
  final int pending;
  final int? lastOk;
  final String? message;
  const SyncStatus(this.state, this.pending, {this.lastOk, this.message});
}

/// Keeps this phone and the cloud the same.
///  * Changes made here are sent (a few seconds after they happen, and every 20 seconds).
///  * Changes made on other phones arrive at the next check (every 20 seconds).
///  * With no internet everything keeps working; it all catches up when the connection returns.
///  * The server checks every record against the person's real permissions. Records it refuses are
///    reported here (see [notice]) and the phone then re-fetches the shop's true data.
class Sync {
  static final Sync i = Sync._();
  Sync._();

  final ValueNotifier<SyncStatus> status = ValueNotifier(const SyncStatus('off', 0));

  /// "N changes were refused by the server (reasons)" until the person dismisses it. null = nothing.
  final ValueNotifier<String?> notice = ValueNotifier(null);

  /// Called after changes arrived from other phones (settings, people or data), so the app can refresh.
  Future<void> Function()? onRemote;

  /// Licence / role information from the server (arrives with every download).
  Future<void> Function(Map<String, dynamic> me)? onMe;

  String? _shopId;
  String _device = '';
  bool _running = false;
  bool _again = false;
  bool _muted = false;
  Timer? _debounce;
  Timer? _timer;
  int? _lastOk;

  void _set(String state, {String? message}) async {
    final n = await SyncRepo.outboxCount();
    if (state == 'idle') _lastOk = DateTime.now().millisecondsSinceEpoch;
    status.value = SyncStatus(state, n, lastOk: _lastOk, message: message);
  }

  Future<void> start() async {
    if (!CloudConfig.ready) return;
    final shop = await Repo.getSetting('cloud_shop');
    if (shop == null) {
      _set('off');
      return;
    }
    _shopId = shop;
    _device = await SyncRepo.deviceId();
    notice.value = await Repo.getSetting('sync_rejected');
    DataBus.i.removeListener(_onLocalChange);
    DataBus.i.addListener(_onLocalChange);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) => syncNow());
    await syncNow();
  }

  Future<void> stop() async {
    DataBus.i.removeListener(_onLocalChange);
    _timer?.cancel();
    _debounce?.cancel();
    _shopId = null;
    _set('off');
  }

  Future<void> dismissNotice() async {
    notice.value = null;
    await Repo.setSetting('sync_rejected', null);
  }

  void _onLocalChange() {
    if (_muted) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 3), syncNow);
  }

  Future<void> syncNow() async {
    if (!CloudConfig.ready || _shopId == null) return;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      do {
        _again = false;
        if ((await CloudAuth.token()) == null) {
          _set('auth');
          break;
        }
        _set('syncing');
        await _push();
        final changed = await _pull();
        if (changed) {
          _muted = true;
          DataBus.i.bump();
          _muted = false;
          await onRemote?.call();
        }
        _set('idle');
      } while (_again);
    } on AppError catch (e) {
      if (e.key == 'cloud_session_invalid') {
        _set('auth');
      } else if (e.key == 'cloud_license_blocked') {
        await onMe?.call({
          'license': {'blocked': true}
        });
        _set('blocked', message: e.key);
      } else if (e.key == 'cloud_offline') {
        _set('offline');
      } else {
        _set('error', message: e.key);
      }
    } catch (e) {
      final msg = '$e';
      _set(CloudAuth.looksOffline(msg) ? 'offline' : 'error', message: msg);
    } finally {
      _running = false;
    }
  }

  Future<void> _push() async {
    var refused = 0;
    final reasons = <String>{};
    while (true) {
      final batch = await SyncRepo.outboxBatch(200);
      if (batch.isEmpty) break;
      final rows = <Map<String, Object?>>[];
      for (final o in batch) {
        final tbl = '${o['tbl']}';
        final id = '${o['row_id']}';
        var deleted = o['op'] == 'd';
        Map<String, Object?>? data;
        if (!deleted) {
          data = await SyncRepo.row(tbl, id);
          if (data == null) deleted = true;
        }
        rows.add({'tbl': tbl, 'id': id, 'data': data, 'deleted': deleted, 'client_ts': o['ts']});
      }
      final res = await CloudAuth.rpc('sl_push', {'p_records': rows});
      final rej = res['rejected'];
      if (rej is List) {
        for (final x in rej) {
          refused++;
          if (x is Map) reasons.add('${x['reason']}');
        }
      }
      await SyncRepo.outboxClear(batch);
    }
    if (refused > 0) {
      final text = '$refused|${reasons.join(', ')}';
      await Repo.setSetting('sync_rejected', text);
      notice.value = text;
      // fetch the shop's true data again so nothing refused lingers as if it were saved
      await Repo.setSetting('sync_heal', '1');
    }
  }

  /// Download what other phones did. Also brings the shop's people and the licence state.
  /// Returns true when something on this phone changed.
  Future<bool> _pull() async {
    var changed = false;
    var cursor = int.tryParse(await Repo.getSetting('sync_cursor') ?? '') ?? 0;
    var heal = (await Repo.getSetting('sync_heal')) == '1';
    if (heal) cursor = 0;
    var first = true;
    while (true) {
      final res = await CloudAuth.rpc('sl_pull', {'p_after': cursor, 'p_limit': 300});
      if (first) {
        first = false;
        final members = res['members'];
        if (members is List) {
          final list = members.map((e) => Map<String, dynamic>.from(e as Map)).toList();
          if (await SyncRepo.applyMembers(list)) changed = true;
        }
        final me = res['me'];
        if (me is Map) await onMe?.call(Map<String, dynamic>.from(me));
        // The server sends a worker only the tables their permissions cover. If the permissions changed,
        // download everything again so newly allowed data (for example expenses) appears.
        final vis = '${res['vis']}';
        final old = await Repo.getSetting('sync_vis');
        await Repo.setSetting('sync_vis', vis);
        if (old != null && old != vis && cursor != 0) {
          cursor = 0;
          heal = true;
          await Repo.setSetting('sync_cursor', '0');
          continue;
        }
      }
      final raw = res['records'];
      final rows = raw is List ? raw.map((e) => Map<String, dynamic>.from(e as Map)).toList() : <Map<String, dynamic>>[];
      if (rows.isNotEmpty && await SyncRepo.applyRemote(rows, device: _device, includeOwn: heal)) changed = true;
      cursor = (res['lastSeq'] as num).toInt();
      await Repo.setSetting('sync_cursor', '$cursor');
      if (res['hasMore'] != true) break;
    }
    if (heal) await Repo.setSetting('sync_heal', null);
    return changed;
  }
}
