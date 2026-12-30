import 'api_service.dart';
import 'playback_history_service.dart';
import 'scoped_prefs.dart';
import 'sleep_spot_finder.dart';

/// A stretch of listening in some other book than the one being looked at.
class OtherListening {
  final String itemId;
  final String? episodeId;

  /// The server's name for it, when it came along.
  final String? title;
  final SleepSpotFinder finder;
  final ListeningSession session;
  const OtherListening(
    this.itemId,
    this.episodeId,
    this.title,
    this.finder,
    this.session,
  );
}

/// Listening the phone's own history doesn't know: played in another app or
/// on another device, or before a reinstall. The server keeps the start and
/// the end of each session, which is enough to go by.
class SleepSpotSources {
  SleepSpotSources._();

  /// The newest listening sessions of all books, or none without a server.
  static Future<List<Map<String, dynamic>>> fetch(ApiService? api) async {
    final page = await api?.getListeningSessions(itemsPerPage: 100);
    return [
      for (final s in page?['sessions'] as List<dynamic>? ?? const [])
        if (s is Map<String, dynamic> && _usable(s)) s,
    ];
  }

  static bool _usable(Map<String, dynamic> s) =>
      s['mediaPlayer'] != ApiService.readingMediaPlayer &&
      s['libraryItemId'] is String &&
      s['startedAt'] is num &&
      s['updatedAt'] is num &&
      s['startTime'] is num &&
      s['currentTime'] is num;

  static String? _episode(Map<String, dynamic> s) {
    final id = s['episodeId'];
    return id is String && id.isNotEmpty ? id : null;
  }

  /// [local] (newest first) with the sessions of [server] added that nothing
  /// in it speaks for. Where the phone was there itself it knows better.
  static List<PlaybackEvent> merge(
    List<PlaybackEvent> local,
    List<Map<String, dynamic>> server,
    String itemId,
    String? episodeId,
  ) {
    const slack = Duration(minutes: 1);
    final added = <PlaybackEvent>[];
    for (final s in server) {
      if (s['libraryItemId'] != itemId || _episode(s) != episodeId) continue;
      final start = DateTime.fromMillisecondsSinceEpoch(
        (s['startedAt'] as num).toInt(),
      );
      final end = DateTime.fromMillisecondsSinceEpoch(
        (s['updatedAt'] as num).toInt(),
      );
      if (!end.isAfter(start)) continue;
      if ([...local, ...added].any(
        (e) =>
            e.timestamp.isAfter(start.subtract(slack)) &&
            e.timestamp.isBefore(end.add(slack)),
      )) {
        continue;
      }
      final info = s['deviceInfo'];
      final app =
          (info is Map ? info['clientName'] : null) ?? s['mediaPlayer'] ?? '';
      PlaybackEvent event(PlaybackEventType type, DateTime at, Object? pos) =>
          PlaybackEvent(
            type: type,
            positionSeconds: (pos as num).toDouble(),
            timestamp: at,
            detail: '${SleepSpotFinder.serverMark}$app',
            episodeId: episodeId,
          );
      added
        ..add(event(PlaybackEventType.play, start, s['startTime']))
        ..add(event(PlaybackEventType.sessionEnd, end, s['currentTime']));
    }
    if (added.isEmpty) return local;
    return [...local, ...added]
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
  }

  /// Real listening of the past week in every other book, newest first.
  static Future<List<OtherListening>> others(
    List<Map<String, dynamic>> server, {
    required String itemId,
    String? episodeId,
    DateTime? now,
  }) async {
    final today = now ?? DateTime.now();
    final cutoff = today.subtract(const Duration(days: 7));
    final histories = <(String, String?), List<PlaybackEvent>>{};
    for (final id in await ScopedPrefs.suffixesWithPrefix(
      'playback_history_',
    )) {
      // The same prefix holds a setting of the history sheet.
      if (id == 'advanced') continue;
      final events = await PlaybackHistoryService().getHistory(id);
      if (events.isEmpty || events.first.timestamp.isBefore(cutoff)) continue;
      for (final e in events) {
        (histories[(id, e.episodeId)] ??= []).add(e);
      }
    }
    final titles = <(String, String?), String>{};
    for (final s in server) {
      final key = (s['libraryItemId'] as String, _episode(s));
      histories[key] ??= [];
      if (s['displayTitle'] case final String t when t.isNotEmpty)
        titles[key] = t;
    }
    final out = <OtherListening>[];
    for (final MapEntry(key: (id, episode), value: events)
        in histories.entries) {
      if (id == itemId && episode == episodeId) continue;
      final finder = SleepSpotFinder(
        merge(events, server, id, episode),
        now: today,
      );
      for (final s in finder.sessions(now: today)) {
        if (s.isShort) continue;
        out.add(OtherListening(id, episode, titles[(id, episode)], finder, s));
      }
    }
    return out..sort((a, b) => b.session.end.compareTo(a.session.end));
  }
}
