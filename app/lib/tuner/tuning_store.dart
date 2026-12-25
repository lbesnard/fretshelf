import 'dart:convert';

import '../api.dart';
import '../sync_queue.dart';
import 'tunings.dart';

/// Your own tunings. They are kept on the device, so they work offline, and on
/// the server, so your other devices have them too.
class TuningStore {
  TuningStore(this.api) : _queue = SyncQueue(api);

  final Api api;
  final SyncQueue _queue;

  static const _key = 'tunings';
  static const _syncedKey = 'tunings_synced';

  static String _queueKey(String id) => 'tuning:$id';

  List<Tuning> read() {
    final raw = api.prefs.getString(_key);
    if (raw == null) return [];
    return [
      for (final t in jsonDecode(raw) as List)
        Tuning.fromJson(t as Map<String, dynamic>),
    ];
  }

  Future<void> _write(List<Tuning> tunings) {
    tunings.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return api.prefs
        .setString(_key, jsonEncode([for (final t in tunings) t.toJson()]));
  }

  /// Adds a tuning, or replaces the one with the same id.
  Future<void> save(Tuning tuning) async {
    await _write([...read().where((t) => t.id != tuning.id), tuning]);
    await _send(tuning);
  }

  Future<void> _send(Tuning tuning) => _queue.put(
      _queueKey(tuning.id),
      'PUT',
      '/tunings/${tuning.id}',
      {'name': tuning.name, 'notes': tuning.notes});

  Future<void> remove(String id) async {
    await _write(read().where((t) => t.id != id).toList());
    await _queue.put(_queueKey(id), 'DELETE', '/tunings/$id');
  }

  /// Sends what is waiting and fetches what other devices changed. With no
  /// server, or one too old to know about tunings, the device's stay as is.
  Future<void> refresh() async {
    await _queue.flush();
    final List<Tuning> server;
    try {
      final data = await api.call(
          'GET', '/tunings', null, const Duration(seconds: 8)) as List;
      server = [
        for (final t in data) Tuning.fromJson(t as Map<String, dynamic>),
      ];
    } catch (_) {
      return;
    }
    final synced = (api.prefs.getStringList(_syncedKey) ?? []).toSet();
    final merged = {
      for (final t in server)
        if (_queue.pending(_queueKey(t.id)) == null) t.id: t,
    };
    final unsent = <Tuning>[];
    for (final t in read()) {
      if (_queue.pending(_queueKey(t.id)) != null) {
        merged[t.id] = t; // changed here, not sent yet
      } else if (!merged.containsKey(t.id) && !synced.contains(t.id)) {
        merged[t.id] = t; // the server never had it
        unsent.add(t);
      } // else the server's wins, or it was deleted on another device
    }
    await _write(merged.values.toList());
    await api.prefs.setStringList(_syncedKey, [for (final t in server) t.id]);
    for (final t in unsent) {
      await _send(t);
    }
  }
}
