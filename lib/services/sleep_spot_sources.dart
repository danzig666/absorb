import 'api_service.dart';
import 'playback_history_service.dart';
import 'scoped_prefs.dart';
import 'sleep_spot_finder.dart';
import 'sleep_spot_jumps.dart';
import 'watch_sleep.dart';

/// A stretch of listening in some book, with what it takes to look into it.
class Listening {
  final String itemId;
  final String? episodeId;

  /// The server's name for it, when it came along.
  final String? title;
  final SleepSpotFinder finder;
  final ListeningSession session;
  const Listening(
      this.itemId, this.episodeId, this.title, this.finder, this.session);

  bool isOf(String item, String? episode) =>
      itemId == item && episodeId == episode;
}

/// A night the watch recorded, and what was playing as they dozed off.
class SleepNight {
  final DateTime from, to;

  /// What they fell asleep to, or the last thing they heard before it. Null
  /// when nothing played that evening.
  final Listening? listening;

  /// Where they dozed off in it. Null when it had stopped by then.
  final SleepSpot? onset;
  const SleepNight(this.from, this.to, this.listening, this.onset);
}

/// Everything heard lately, in every book. The phone's own history comes
/// first; the server fills in what was played in another app, on another
/// device or before a reinstall. It only keeps the start and the end of each
/// session, which is enough to go by.
class SleepSpotSources {
  SleepSpotSources._();

  /// How far back all of this looks. Health Connect gives no more either.
  static const reach = Duration(days: 30);

  /// The server's listening sessions within [reach], or null when it
  /// couldn't be asked.
  static Future<List<Map<String, dynamic>>?> fetch(ApiService? api) async {
    if (api == null) return null;
    final cutoff = DateTime.now().subtract(reach).millisecondsSinceEpoch;
    final out = <Map<String, dynamic>>[];
    for (var page = 0; page < 5; page++) {
      final body =
          await api.getListeningSessions(page: page, itemsPerPage: 100);
      if (body == null) return page == 0 ? null : out;
      final list = body['sessions'] as List<dynamic>? ?? const [];
      var older = false;
      for (final s in list) {
        if (s is! Map<String, dynamic> || !_usable(s)) continue;
        if ((s['updatedAt'] as num) < cutoff) {
          older = true;
        } else {
          out.add(s);
        }
      }
      if (older || list.length < 100) break;
    }
    return out;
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

  static String? _title(Map<String, dynamic> s) {
    final t = s['displayTitle'];
    return t is String && t.isNotEmpty ? t : null;
  }

  /// One session of the server's on a timeline of its own: mixed in with the
  /// phone's entries the two would contradict each other.
  static Listening? _fromServer(Map<String, dynamic> s, DateTime now) {
    DateTime at(String k) =>
        DateTime.fromMillisecondsSinceEpoch((s[k] as num).toInt());
    final info = s['deviceInfo'];
    final app =
        (info is Map ? info['clientName'] : null) ?? s['mediaPlayer'] ?? '';
    PlaybackEvent event(PlaybackEventType type, String time, String pos) =>
        PlaybackEvent(
            type: type,
            positionSeconds: (s[pos] as num).toDouble(),
            timestamp: at(time),
            detail: '${SleepSpotFinder.serverMark}$app',
            episodeId: _episode(s));
    final finder = SleepSpotFinder([
      event(PlaybackEventType.sessionEnd, 'updatedAt', 'currentTime'),
      event(PlaybackEventType.play, 'startedAt', 'startTime'),
    ], now: now);
    final session = finder.sessions(within: reach, now: now).firstOrNull;
    if (session == null) return null;
    return Listening(s['libraryItemId'] as String, _episode(s), _title(s),
        finder, session);
  }

  /// All real listening, newest first: the phone's, and from [server] what
  /// the phone didn't see.
  static Future<List<Listening>> all(List<Map<String, dynamic>> server,
      {DateTime? now}) async {
    final today = now ?? DateTime.now();
    final cutoff = today.subtract(reach);
    final titles = <(String, String?), String>{
      for (final s in server)
        if (_title(s) case final t?) (s['libraryItemId'] as String, _episode(s)): t,
    };
    final out = <Listening>[];
    for (final id
        in await ScopedPrefs.suffixesWithPrefix('playback_history_')) {
      // The same prefix holds a setting of the history sheet.
      if (id == 'advanced') continue;
      final events = await PlaybackHistoryService().getHistory(id);
      if (events.isEmpty || events.first.timestamp.isBefore(cutoff)) continue;
      final byEpisode = <String?, List<PlaybackEvent>>{};
      for (final e in events) {
        (byEpisode[e.episodeId] ??= []).add(e);
      }
      for (final MapEntry(key: episode, value: own) in byEpisode.entries) {
        final finder = SleepSpotFinder(own, now: today);
        final jumps =
            await SleepSpotJumps.load(episode == null ? id : '$id-$episode');
        for (final s
            in finder.sessions(within: reach, now: today, jumps: jumps)) {
          if (!s.isShort) {
            out.add(Listening(id, episode, titles[(id, episode)], finder, s));
          }
        }
      }
    }
    final known = [...out];
    for (final s in server) {
      final l = _fromServer(s, today);
      if (l == null || l.session.isShort) continue;
      if (!_covered(l, known)) out.add(l);
    }
    return out..sort((a, b) => b.session.end.compareTo(a.session.end));
  }

  /// Whether the phone's own history has at least half of [l]. A press or two
  /// in it is not enough: the rest may have been pushed out or never logged.
  static bool _covered(Listening l, List<Listening> known) {
    var ms = 0;
    for (final k in known) {
      if (!k.isOf(l.itemId, l.episodeId)) continue;
      final from = k.session.start.isAfter(l.session.start)
          ? k.session.start
          : l.session.start;
      final to =
          k.session.end.isBefore(l.session.end) ? k.session.end : l.session.end;
      if (to.isAfter(from)) ms += to.difference(from).inMilliseconds;
    }
    return ms * 2 >= l.session.played.inMilliseconds;
  }

  /// The nights in [data], newest first, each with what they fell asleep to
  /// out of [heard].
  static List<SleepNight> nights(WatchSleepData data, List<Listening> heard) {
    // Waking up for a while can split a night into several records.
    final spans = <Asleep>[];
    for (final n in data.nights.reversed.toList()
      ..sort((a, b) => a.from.compareTo(b.from))) {
      final last = spans.lastOrNull;
      if (last != null &&
          n.from.difference(last.to) < const Duration(hours: 2)) {
        if (n.to.isAfter(last.to)) spans.last = (from: last.from, to: n.to);
      } else {
        spans.add((from: n.from, to: n.to));
      }
    }
    return [
      for (final span in spans.reversed) _night(span, data.asleep, heard),
    ];
  }

  static SleepNight _night(
      Asleep span, List<Asleep> asleep, List<Listening> heard) {
    final own = [
      for (final a in asleep)
        if (a.from.isBefore(span.to) && a.to.isAfter(span.from)) a,
    ];
    // The last one they dozed off in: after waking in the night they may have
    // put it on again, and that is where to go back to.
    for (final l in heard) {
      final onset = l.finder.watchVerdict(l.session, own)?.onset;
      if (onset != null) return SleepNight(span.from, span.to, l, onset);
    }
    final before = heard
        .where((l) =>
            !l.session.end.isAfter(span.from) &&
            span.from.difference(l.session.end) < const Duration(hours: 3))
        .firstOrNull;
    return SleepNight(span.from, span.to, before, null);
  }
}
