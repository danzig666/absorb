import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'scoped_prefs.dart';

/// A jump made from "Where did I fall asleep?", kept so it can be looked at
/// again, or taken back, long after the sheet was closed.
class SleepSpotJump {
  final DateTime at;

  /// Start of the listening session it was made from.
  final DateTime night;

  /// Where the book was before the first jump for that night, if known.
  final double? from;
  final double to;

  /// Taken back since.
  final bool undone;

  const SleepSpotJump({
    required this.at,
    required this.night,
    required this.from,
    required this.to,
    this.undone = false,
  });

  SleepSpotJump copyWith({double? to, bool? undone}) => SleepSpotJump(
      at: at, night: night, from: from, to: to ?? this.to, undone: undone ?? this.undone);

  Map<String, dynamic> toJson() => {
        'at': at.millisecondsSinceEpoch,
        'night': night.millisecondsSinceEpoch,
        'from': from,
        'to': to,
        'undone': undone,
      };

  static SleepSpotJump fromJson(Map<String, dynamic> j) => SleepSpotJump(
        at: DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt()),
        night: DateTime.fromMillisecondsSinceEpoch((j['night'] as num).toInt()),
        from: (j['from'] as num?)?.toDouble(),
        to: (j['to'] as num).toDouble(),
        undone: j['undone'] == true,
      );
}

/// The jumps made in one book or episode, oldest first.
class SleepSpotJumps {
  SleepSpotJumps._();

  static const _kept = 20;
  static String _pref(String key) => 'sleep_spot_jumps_$key';

  static Future<List<SleepSpotJump>> load(String key) async {
    try {
      return [
        for (final s in await ScopedPrefs.getStringList(_pref(key)))
          SleepSpotJump.fromJson(jsonDecode(s) as Map<String, dynamic>),
      ];
    } catch (e) {
      debugPrint('[SleepSpot] could not read jumps: $e');
      return [];
    }
  }

  static Future<void> save(String key, List<SleepSpotJump> jumps) =>
      ScopedPrefs.setStringList(_pref(key), [
        for (final j in jumps.skip(jumps.length > _kept ? jumps.length - _kept : 0))
          jsonEncode(j.toJson()),
      ]);
}
