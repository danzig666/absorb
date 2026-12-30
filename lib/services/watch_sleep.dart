import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A stretch of time a watch saw its wearer asleep.
typedef Asleep = ({DateTime from, DateTime to});

enum WatchSleepAccess { unavailable, denied, granted }

/// Sleep recorded by a watch, by way of Health Connect. The watch's own app
/// (Zepp for Amazfit) writes it there once it has synced, so a night shows up
/// in the morning, not while it happens.
class WatchSleep {
  WatchSleep._();

  static const _channel = MethodChannel('com.barnabas.absorb/health');

  static Future<WatchSleepAccess> access() => _state('state');

  /// Ask for permission. Android shows its own dialog.
  static Future<WatchSleepAccess> request() => _state('request');

  static Future<WatchSleepAccess> _state(String method) async {
    try {
      return WatchSleepAccess.values
          .byName(await _channel.invokeMethod<String>(method) ?? 'unavailable');
    } on MissingPluginException {
      return WatchSleepAccess.unavailable;
    } catch (e) {
      debugPrint('[WatchSleep] $method failed: $e');
      return WatchSleepAccess.unavailable;
    }
  }

  static Future<List<Asleep>> read(DateTime from, DateTime to) async {
    try {
      final records = await _channel.invokeListMethod<Map<dynamic, dynamic>>('sleep', {
        'from': from.millisecondsSinceEpoch,
        'to': to.millisecondsSinceEpoch,
      });
      final asleep = asleepFrom(records ?? const []);
      debugPrint('[WatchSleep] ${records?.length ?? 0} sleep records, '
          '${asleep.length} stretches asleep');
      return asleep;
    } catch (e) {
      debugPrint('[WatchSleep] read failed: $e');
      return const [];
    }
  }

  // Health Connect's sleeping, light, deep and REM. The rest is being awake,
  // in or out of bed, or unknown.
  static const _asleepStages = {2, 4, 5, 6};

  /// The stretches asleep in raw sleep records, joined up and in order. A
  /// record without stages counts as asleep throughout, unless another app
  /// has stages for that night: a phone's bedtime mode writes the hours in
  /// bed, the watch the sleep.
  @visibleForTesting
  static List<Asleep> asleepFrom(List<Map<dynamic, dynamic>> records) {
    DateTime at(Object? ms) => DateTime.fromMillisecondsSinceEpoch((ms as num).toInt());
    final parts = <Asleep>[];
    for (final r in records) {
      final stages = (r['stages'] as List<dynamic>? ?? const []).cast<List<dynamic>>();
      if (stages.isEmpty) {
        final watched = records.any((o) =>
            (o['stages'] as List<dynamic>? ?? const []).isNotEmpty &&
            (o['start'] as num) < (r['end'] as num) &&
            (o['end'] as num) > (r['start'] as num));
        if (watched) continue;
        parts.add((from: at(r['start']), to: at(r['end'])));
      }
      for (final s in stages) {
        if (_asleepStages.contains(s[2])) parts.add((from: at(s[0]), to: at(s[1])));
      }
    }
    parts.sort((a, b) => a.from.compareTo(b.from));
    final out = <Asleep>[];
    for (final p in parts) {
      final last = out.lastOrNull;
      if (last != null && p.from.difference(last.to) <= const Duration(minutes: 1)) {
        if (p.to.isAfter(last.to)) out.last = (from: last.from, to: p.to);
      } else {
        out.add(p);
      }
    }
    return out;
  }
}
