import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A stretch of time a watch saw its wearer asleep.
typedef Asleep = ({DateTime from, DateTime to});

/// One night as an app wrote it to Health Connect.
class WatchNight {
  final DateTime from, to;
  final String source;
  const WatchNight(this.from, this.to, this.source);

  static const _apps = {
    'com.huami.watch.hmwatchmanager': 'Zepp',
    'com.xiaomi.hm.health': 'Zepp Life',
    'com.sec.android.app.shealth': 'Samsung Health',
    'com.google.android.apps.fitness': 'Google Fit',
    'com.google.android.deskclock': 'Google Clock',
    'com.fitbit.FitbitMobile': 'Fitbit',
  };

  /// The app's name, or its package when it isn't one we know.
  String get app => _apps[source] ?? source;
}

/// What Health Connect handed over. [error] is set when it couldn't be read,
/// which is not the same as having no sleep.
class WatchSleepData {
  final List<Asleep> asleep;

  /// Newest first.
  final List<WatchNight> nights;
  final String? error;
  const WatchSleepData({this.asleep = const [], this.nights = const [], this.error});
}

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

  /// Open Health Connect itself, to see what is in it and who may read it.
  static Future<void> openHealthConnect() async {
    try {
      await _channel.invokeMethod<void>('open');
    } catch (e) {
      debugPrint('[WatchSleep] open failed: $e');
    }
  }

  static Future<WatchSleepData> read(DateTime from, DateTime to) async {
    try {
      final records = await _channel.invokeListMethod<Map<dynamic, dynamic>>('sleep', {
        'from': from.millisecondsSinceEpoch,
        'to': to.millisecondsSinceEpoch,
      });
      final asleep = asleepFrom(records ?? const []);
      debugPrint('[WatchSleep] ${records?.length ?? 0} sleep records, '
          '${asleep.length} stretches asleep');
      return WatchSleepData(
        asleep: asleep,
        nights: [
          for (final r in records ?? const <Map<dynamic, dynamic>>[])
            WatchNight(_at(r['start']), _at(r['end']), r['source'] as String? ?? ''),
        ]..sort((a, b) => b.to.compareTo(a.to)),
      );
    } catch (e) {
      debugPrint('[WatchSleep] read failed: $e');
      return WatchSleepData(error: e is PlatformException ? e.message ?? e.code : '$e');
    }
  }

  static DateTime _at(Object? ms) =>
      DateTime.fromMillisecondsSinceEpoch((ms as num).toInt());

  /// The stages of a record that say anything. Some apps write one long
  /// "unknown", which is no better than none.
  static List<List<dynamic>> _stages(Map<dynamic, dynamic> r) => [
        for (final s in r['stages'] as List<dynamic>? ?? const [])
          if ((s as List<dynamic>)[2] != 0) s,
      ];

  // Health Connect's sleeping, light, deep and REM. The rest is being awake,
  // in or out of bed, or unknown.
  static const _asleepStages = {2, 4, 5, 6};

  /// The stretches asleep in raw sleep records, joined up and in order. A
  /// record without stages counts as asleep throughout, unless another app
  /// has stages for that night: a phone's bedtime mode writes the hours in
  /// bed, the watch the sleep.
  @visibleForTesting
  static List<Asleep> asleepFrom(List<Map<dynamic, dynamic>> records) {
    final parts = <Asleep>[];
    for (final r in records) {
      final stages = _stages(r);
      if (stages.isEmpty) {
        final watched = records.any((o) =>
            _stages(o).isNotEmpty &&
            (o['start'] as num) < (r['end'] as num) &&
            (o['end'] as num) > (r['start'] as num));
        if (watched) continue;
        parts.add((from: _at(r['start']), to: _at(r['end'])));
      }
      for (final s in stages) {
        if (_asleepStages.contains(s[2])) parts.add((from: _at(s[0]), to: _at(s[1])));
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
