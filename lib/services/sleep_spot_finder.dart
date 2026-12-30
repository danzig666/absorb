import 'playback_history_service.dart';
import 'sleep_spot_jumps.dart';
import 'watch_sleep.dart' show Asleep;

/// A moment in the book tied to the wall clock: "at 23:41 you were here".
class SleepSpot {
  final DateTime at;
  final double positionSeconds;
  const SleepSpot(this.at, this.positionSeconds);
}

/// One stretch of listening: from pressing play to whatever stopped it.
class ListeningSession {
  final DateTime start;
  final DateTime end;
  final double startPosition;
  final double endPosition;
  /// What ended it (sleep timer, pause...), or null while it is still going
  /// or when it stopped without anything being recorded.
  final PlaybackEvent? endEvent;
  /// Playing right now.
  final bool stillPlaying;
  /// The last sign of the listener before it played on untouched - from here
  /// to [untouchedUntil] is where they fell asleep.
  final SleepSpot spot;
  final DateTime untouchedUntil;
  /// Started by a headphone or other media button press.
  final bool fromMediaButton;
  /// How long it actually played.
  final Duration played;
  /// Known from the server only: the app it was played in, or ''.
  final String? serverApp;

  const ListeningSession({
    required this.start,
    required this.end,
    required this.startPosition,
    required this.endPosition,
    required this.endEvent,
    required this.stillPlaying,
    required this.spot,
    required this.untouchedUntil,
    required this.fromMediaButton,
    required this.played,
    this.serverApp,
  });

  /// Under three minutes of actual playback: a button pressed by accident or
  /// a fumble in the night, not listening.
  bool get isShort => played < const Duration(minutes: 3) && !stillPlaying;
  /// Left by a jump from the sheet itself, which played on from elsewhere.
  bool get endedByJump => endEvent?.type == PlaybackEventType.seek;
  bool get endedBySleepTimer => endEvent?.type == PlaybackEventType.sleepTimer;

  /// Ended with nobody there to end it: the sleep timer ran out, playback
  /// simply died, or the book played out.
  /// The server doesn't say how a session ended.
  bool get endedUnattended =>
      serverApp == null &&
      (endedBySleepTimer ||
          (endEvent == null && !stillPlaying) ||
          SleepSpotFinder._isBookEnd(endEvent));
}

/// What a watch says about a listening session: the wearer dozed off at
/// [onset], or slept right through it.
class WatchVerdict {
  final SleepSpot? onset;
  const WatchVerdict.fellAsleep(SleepSpot this.onset);
  const WatchVerdict.sleptThrough() : onset = null;
  bool get sleptThrough => onset == null;
}

/// One stretch of the timeline between two history entries. While playing
/// the position moves linearly from [p0] to [p1]; while paused they match.
class _Segment {
  final DateTime t0, t1;
  final double p0, p1;
  final bool playing;
  /// The history entry at [t1], or null when the stretch runs to now or
  /// ends at a point worked out between entries.
  final PlaybackEvent? to;
  const _Segment(this.t0, this.t1, this.p0, this.p1, this.playing, [this.to]);

  Duration get length => t1.difference(t0);

  double positionAt(DateTime t) {
    final span = length.inMilliseconds;
    if (span <= 0 || !playing) return p1;
    final f = (t.difference(t0).inMilliseconds / span).clamp(0.0, 1.0);
    return p0 + (p1 - p0) * f;
  }
}

/// Rebuilds where the book was at any wall-clock moment from the playback
/// history, so someone who dozed off can say "I remember 23:40" or "I last
/// shook the phone" instead of hunting with the scrubber.
///
/// The history holds play, pause, seeks and regular syncs, each with its time
/// and position. Between two of them playback either sat still or ran at the
/// listening speed, which is enough to fill in the gaps.
class SleepSpotFinder {
  /// Starts the detail of entries made up from a session on the server.
  static const serverMark = 'server:';

  /// Oldest first.
  final List<PlaybackEvent> events;
  final List<_Segment> _segments;
  final bool _livePlaying;

  SleepSpotFinder._(this.events, this._segments, this._livePlaying);

  /// [history] newest first, as the history service hands it back, and all
  /// from one book or one episode. [speed] is the listening speed, used until
  /// the history shows otherwise. [livePosition] is the player's position
  /// right now when this is what's loaded, [livePlaying] whether it plays.
  factory SleepSpotFinder(
    List<PlaybackEvent> history, {
    double speed = 1.0,
    double? livePosition,
    bool livePlaying = false,
    DateTime? now,
  }) {
    // Stable by time: entries logged in the same millisecond (the sleep
    // timer's own entry and the pause it causes) keep their order.
    final indexed = history.reversed.indexed.toList()
      ..sort((a, b) {
        final c = a.$2.timestamp.compareTo(b.$2.timestamp);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    final events = [for (final e in indexed) e.$2];
    return SleepSpotFinder._(
      events,
      _buildSegments(events, speed, livePosition, livePlaying, now ?? DateTime.now()),
      livePosition != null && livePlaying,
    );
  }

  static bool _stops(PlaybackEvent e) => switch (e.type) {
        PlaybackEventType.pause ||
        PlaybackEventType.bookFinished ||
        PlaybackEventType.sleepTimer =>
          true,
        PlaybackEventType.sessionEnd => !(e.detail ?? '').contains('hot-swap'),
        _ => false,
      };

  /// Entries only a running player makes. Reaching one means playback was
  /// alive right up to it; after the others the app may have died and come
  /// back in between.
  static bool _provesAlive(PlaybackEvent e) => switch (e.type) {
        PlaybackEventType.pause ||
        PlaybackEventType.sleepTimer ||
        PlaybackEventType.bookFinished ||
        PlaybackEventType.awake ||
        PlaybackEventType.syncServer ||
        PlaybackEventType.syncLocal ||
        PlaybackEventType.skipForward ||
        PlaybackEventType.skipBackward ||
        PlaybackEventType.speedChange =>
          true,
        PlaybackEventType.seek => !_isServerJump(e),
        _ => false,
      };

  static bool _isServerJump(PlaybackEvent e) =>
      (e.detail ?? '').contains('adopted server position');

  static bool _isBookEnd(PlaybackEvent? e) =>
      e?.type == PlaybackEventType.bookFinished ||
      (e?.type == PlaybackEventType.sessionEnd &&
          (e!.detail ?? '').contains('book finished'));

  /// Chapter jumps are logged as seeks, but like skips where they landed.
  static bool _isChapterJump(PlaybackEvent e) =>
      e.type == PlaybackEventType.seek &&
      (e.detail == 'next chapter' || e.detail == 'prev chapter');

  /// Entries that log where they landed rather than where they left from.
  static bool _isSkip(PlaybackEvent? e) =>
      e?.type == PlaybackEventType.skipForward ||
      e?.type == PlaybackEventType.skipBackward ||
      (e != null && _isChapterJump(e));

  static double? _parseSpeed(String? detail) {
    final m = RegExp(r'([0-9]+(?:\.[0-9]+)?)x').firstMatch(detail ?? '');
    final v = m == null ? null : double.tryParse(m.group(1)!);
    return (v != null && v > 0) ? v : null;
  }

  static final _seekTarget = RegExp(r'→\s*(?:(\d+):)?(\d{1,2}):(\d{2})\s*$');

  /// Where playback is just after [e]. Seeks log the spot they left from;
  /// where they landed is in the detail ("10:00 → 30:00") or, failing that,
  /// only shows in the next entry - null here.
  static double? _positionAfter(PlaybackEvent e) {
    if ((e.type != PlaybackEventType.seek && e.type != PlaybackEventType.autoRewind) ||
        _isChapterJump(e)) {
      return e.positionSeconds;
    }
    final m = _seekTarget.firstMatch(e.detail ?? '');
    if (m == null) return null;
    return int.parse(m.group(1) ?? '0') * 3600.0 +
        int.parse(m.group(2)!) * 60 +
        int.parse(m.group(3)!);
  }

  // Syncs land at least this often while playing, so a longer silence is
  // either an old history without them or an app that wasn't running.
  static const _syncGapSeconds = 420;

  static bool _isListeningPace(double rate) => rate >= 0.25 && rate <= 5.0;

  static List<_Segment> _buildSegments(
    List<PlaybackEvent> events,
    double fallbackSpeed,
    double? livePosition,
    bool livePlaying,
    DateTime now,
  ) {
    final segs = <_Segment>[];
    var playing = false;
    var speed = fallbackSpeed > 0 ? fallbackSpeed : 1.0;
    for (var i = 0; i < events.length; i++) {
      final e = events[i];
      if (e.type == PlaybackEventType.play) playing = true;
      if (_stops(e)) playing = false;
      if (e.type == PlaybackEventType.speedChange) {
        speed = _parseSpeed(e.detail) ?? speed;
      }

      final to = i + 1 < events.length ? events[i + 1] : null;
      // The last stretch runs up to now only when the player can vouch for
      // where it is; otherwise the timeline stops at the last entry.
      if (to == null && livePosition == null) break;
      final t0 = e.timestamp;
      final t1 = to?.timestamp ?? (now.isAfter(t0) ? now : t0);
      final secs = t1.difference(t0).inMilliseconds / 1000.0;
      final p0 = _positionAfter(e);
      // A skip logs where it landed, not where it left from, so it says
      // nothing about the stretch before it but that it was playing on.
      final end = _isSkip(to) && playing && p0 != null
          ? p0 + secs * speed
          : to?.positionSeconds ?? livePosition!;
      final delta = p0 == null ? 0.0 : end - p0;
      final rate = secs > 0 ? delta / secs : 0.0;

      // Not every start or stop makes it into the history. The position says
      // it anyway: moving at a listening pace between two close entries means
      // playing, standing still means not. Only close ones - over a longer
      // gap the book may have moved on another device.
      if (p0 != null && secs >= 10 && e.type != PlaybackEventType.play && !_stops(e)) {
        if (!playing && secs <= _syncGapSeconds && _isListeningPace(rate)) {
          playing = true;
        } else if (playing && delta.abs() < (secs * 0.05).clamp(2.0, 60.0)) {
          playing = false;
        }
      }

      if (!playing) {
        final p = p0 ?? end;
        segs.add(_Segment(t0, t1, p, p, false, to));
        continue;
      }
      if (p0 == null) {
        // Count back from where the next entry found it.
        final from = (end - secs * speed).clamp(0.0, double.infinity);
        segs.add(_Segment(t0, t1, from < end ? from : end, end, true, to));
        continue;
      }
      final alive = secs <= _syncGapSeconds ||
          (to == null ? livePlaying : _provesAlive(to)) ||
          rate >= speed * 0.85;
      if (secs < 1 || (alive && _isListeningPace(rate))) {
        // A steady stretch also tells us the real speed.
        if (secs >= 15 && alive && !_isSkip(to)) speed = rate;
        segs.add(_Segment(t0, t1, p0, end, true, to));
        continue;
      }
      // Doesn't line up with steady playback: the app died and came back, or
      // the position was moved from elsewhere. Play on at speed up to where
      // it was next seen, then hold there.
      final reach = delta / speed;
      if (reach <= 0) {
        segs.add(_Segment(t0, t1, p0, p0, false, to));
      } else if (reach >= secs) {
        segs.add(_Segment(t0, t1, p0, p0 + secs * speed, true, to));
      } else {
        final mid = t0.add(Duration(milliseconds: (reach * 1000).round()));
        segs.add(_Segment(t0, mid, p0, end, true));
        segs.add(_Segment(mid, t1, end, end, false, to));
      }
    }
    return segs;
  }

  /// Where the book was at [t], or null when the history doesn't reach it.
  double? positionAt(DateTime t) {
    if (_segments.isEmpty || t.isBefore(_segments.first.t0)) return null;
    for (final s in _segments) {
      if (!t.isAfter(s.t1)) return s.positionAt(t);
    }
    return _segments.last.p1;
  }

  /// When playback passed [position], picking the pass closest to [near]
  /// (the same stretch of a book can be played on several nights).
  DateTime? timeAtPosition(double position, {required DateTime near}) {
    DateTime? best;
    Duration? bestGap;
    for (final s in _segments) {
      if (!s.playing || s.p1 <= s.p0) continue;
      if (position < s.p0 || position > s.p1) continue;
      final f = (position - s.p0) / (s.p1 - s.p0);
      final t = s.t0.add(s.length * f);
      final gap = t.difference(near).abs();
      if (bestGap == null || gap < bestGap) {
        bestGap = gap;
        best = t;
      }
    }
    return best;
  }

  /// Something only an awake listener does. Presses of play count when they
  /// started something: the app also logs one when it reloads mid-listen.
  static bool _isSign(PlaybackEvent e, Set<PlaybackEvent> starts) {
    final d = e.detail ?? '';
    switch (e.type) {
      case PlaybackEventType.awake:
      case PlaybackEventType.skipForward:
      case PlaybackEventType.skipBackward:
      case PlaybackEventType.speedChange:
        return true;
      case PlaybackEventType.seek:
        return !_isServerJump(e);
      case PlaybackEventType.play:
        return starts.contains(e) &&
            !(d.contains('Auto-resumed') ||
                d.contains('Switched') ||
                d.contains('Reconnected'));
      default:
        return false;
    }
  }

  // A pause up to this long that carries on from about the same spot is still
  // the same session (a fumbled press and press again).
  static const _rejoinPause = Duration(seconds: 90);
  static const _rejoinDistance = 60.0;

  /// Listening sessions, newest first, going back [within]: each unbroken
  /// run of playback on the timeline, however it started or stopped. A jump
  /// from the sheet ends one too: without that, a book still playing in the
  /// morning would bury the night under the listening after it.
  List<ListeningSession> sessions({
    List<SleepSpotJump> jumps = const [],
    Duration within = const Duration(days: 7),
    DateTime? now,
  }) {
    final cutoff = (now ?? DateTime.now()).subtract(within);
    final segs = _segments;
    final starts = <PlaybackEvent>{};
    for (final (i, e) in events.indexed) {
      if (e.type != PlaybackEventType.play) continue;
      final before = segs.where((s) => identical(s.to, e)).lastOrNull;
      if (i == 0 || before == null || !before.playing) starts.add(e);
    }

    final cuts = <PlaybackEvent>{
      for (final j in jumps)
        ...events
            .where((e) =>
                e.type == PlaybackEventType.seek &&
                !_isServerJump(e) &&
                e.timestamp.difference(j.at) > const Duration(seconds: -1) &&
                e.timestamp.difference(j.at) < const Duration(seconds: 10))
            .take(1),
    };

    final out = <ListeningSession>[];
    var i = 0;
    while (i < segs.length) {
      if (!segs[i].playing) {
        i++;
        continue;
      }
      var k = i;
      var played = segs[i].length;
      for (var m = i + 1; m < segs.length; m++) {
        if (cuts.contains(segs[m - 1].to)) break;
        if (!segs[m].playing) continue;
        // A pause is several entries long (the pause, a sync, a rewind...).
        if (m > k + 1 &&
            (segs[m].t0.difference(segs[k].t1) > _rejoinPause ||
                (segs[m].p0 - segs[k].p1).abs() > _rejoinDistance)) {
          break;
        }
        k = m;
        played += segs[m].length;
      }
      if (!segs[i].t0.isBefore(cutoff)) {
        out.add(_session(segs[i], segs[k], k == segs.length - 1, played,
            starts, cuts));
      }
      i = k + 1;
    }
    return out.reversed.toList();
  }

  ListeningSession _session(_Segment first, _Segment last, bool isLatest,
      Duration played, Set<PlaybackEvent> starts, Set<PlaybackEvent> cuts) {
    final start = first.t0;
    final end = last.t1;
    final to = last.to;
    final stopper = to != null && (_stops(to) || cuts.contains(to)) ? to : null;
    final still = to == null && isLatest && _livePlaying;

    var fromButton = false;
    String? serverApp;
    final signs = <DateTime>[start];
    for (final e in events) {
      if (e.timestamp.isBefore(start.subtract(const Duration(seconds: 3)))) continue;
      if (e.timestamp.isAfter(end)) break;
      if (e.type == PlaybackEventType.clickDebounce &&
          !(e.detail ?? '').contains('suppressed') &&
          e.timestamp.difference(start).inSeconds <= 3) {
        fromButton = true;
      }
      if (e.timestamp == start && (e.detail ?? '').startsWith(serverMark)) {
        serverApp = e.detail!.substring(serverMark.length);
      }
      if (_isSign(e, starts) && e.timestamp.isAfter(start) && !identical(e, stopper)) {
        signs.add(e.timestamp);
      }
    }

    // Nobody ended it: they were asleep at the end, so it was after the very
    // last sign. If someone did (woke up and pressed pause, or is here now),
    // the sleep is the longest stretch without a sign.
    var pick = signs.length - 1;
    final unattended = stopper?.type == PlaybackEventType.sleepTimer ||
        _isBookEnd(stopper) ||
        (stopper == null && !still);
    DateTime until(int n) => n + 1 < signs.length ? signs[n + 1] : end;
    if (!unattended) {
      for (var n = signs.length - 2; n >= 0; n--) {
        if (until(n).difference(signs[n]) > until(pick).difference(signs[pick])) {
          pick = n;
        }
      }
    }
    // Just after the sign: a skip or a seek lands somewhere new, and you
    // heard on from there.
    final at = signs[pick];
    final position = pick == 0
        ? first.p0
        : positionAt(at.add(const Duration(milliseconds: 500))) ?? first.p0;

    return ListeningSession(
      start: start,
      end: end,
      startPosition: first.p0,
      endPosition: last.p1,
      endEvent: stopper,
      stillPlaying: still,
      spot: SleepSpot(at, position),
      untouchedUntil: until(pick),
      fromMediaButton: fromButton,
      played: played,
      serverApp: serverApp,
    );
  }

  /// The session to offer first, out of the real ones within a day of the
  /// last listening (the book may be picked up again only days later): the
  /// latest one the watch saw them doze off in, else the latest that ended
  /// with nobody there to end it, else the newest. One they slept right
  /// through was a button pressed in their sleep, so never that.
  ///
  /// After a [jump] from the sheet it is still that night: what they heard
  /// since is them checking the spot or carrying on from it, until they fall
  /// asleep again.
  static ListeningSession? likelySleepSession(
    List<ListeningSession> sessions, [
    Map<ListeningSession, WatchVerdict> watch = const {},
    SleepSpotJump? jump,
  ]) {
    var real = [for (final s in sessions) if (!s.isShort) s];
    if (jump != null) {
      final night = real.where((s) => s.start == jump.night).firstOrNull;
      bool since(ListeningSession s) =>
          s.start.isAfter(jump.at.subtract(const Duration(seconds: 5)));
      if (night != null) {
        real = [
          for (final s in real)
            if (!since(s) ||
                s.start.difference(jump.at) > const Duration(hours: 12) ||
                s.endedUnattended ||
                watch[s]?.onset != null)
              s,
        ];
        if (!real.any(since)) return night;
      }
    }
    if (real.isEmpty) return null;
    final cutoff = real.first.end.subtract(const Duration(hours: 24));
    final recent = [for (final s in real) if (s.end.isAfter(cutoff)) s];
    final heard = [for (final s in recent) if (watch[s]?.sleptThrough != true) s];
    return heard.where((s) => watch[s]?.onset != null).firstOrNull ??
        heard.where((s) => s.endedUnattended).firstOrNull ??
        heard.firstOrNull ??
        real.first;
  }

  // Shorter than this, the watch may have taken lying still for sleep.
  static const _realSleep = Duration(minutes: 5);
  // The watch and the listener can disagree by a little about when a button
  // was pressed awake.
  static const _watchSlack = Duration(minutes: 2);
  // Asleep this long into a session that began asleep: they never woke for
  // it, even if the watch saw them stir later on.
  static const _asleepInto = Duration(minutes: 10);

  /// When the wearer dozed off during [s], from the stretches the watch saw
  /// them [asleep]. Null when it has nothing to say: no data for that night,
  /// or awake throughout.
  WatchVerdict? watchVerdict(ListeningSession s, List<Asleep> asleep) {
    final real = asleep.where((a) => a.to.difference(a.from) >= _realSleep);
    // A skip or a shake after the start says they were awake, whatever the
    // watch thought.
    final touched = s.spot.at.isAfter(s.start);
    if (!touched &&
        real.any((a) =>
            a.from.isBefore(s.start.subtract(_watchSlack)) &&
            (a.to.isAfter(s.end.subtract(_watchSlack)) ||
                a.to.isAfter(s.start.add(_asleepInto))))) {
      return const WatchVerdict.sleptThrough();
    }
    for (final a in real) {
      if (a.from.isAfter(s.untouchedUntil) || !a.to.isAfter(s.spot.at)) continue;
      // Asleep already at the last button press: the watch was early, and
      // they went right after it.
      final at = a.from.isBefore(s.spot.at) ? s.spot.at : a.from;
      final p = positionAt(at);
      if (p != null) return WatchVerdict.fellAsleep(SleepSpot(at, p));
    }
    return null;
  }

  /// Moments to try across the stretch where they fell asleep, evenly spaced
  /// on the clock.
  List<SleepSpot> checkpoints(ListeningSession s) {
    final total = s.untouchedUntil.difference(s.spot.at);
    final step = Duration(
        minutes: const [5, 10, 15, 30, 60]
            .firstWhere((m) => total.inMinutes / m <= 12, orElse: () => 60));
    final out = [s.spot];
    for (var t = s.spot.at.add(step);
        t.isBefore(s.untouchedUntil.subtract(const Duration(minutes: 1)));
        t = t.add(step)) {
      final p = positionAt(t);
      if (p != null) out.add(SleepSpot(t, p));
    }
    return out;
  }

  /// Where the book was at a clock time, on whichever recent day something
  /// was playing around then - the one closest to [near] when there are
  /// several. Null when nothing was.
  SleepSpot? spotAtClockTime(int hour, int minute, {DateTime? near, DateTime? now}) {
    final today = now ?? DateTime.now();
    final ref = near ?? today;
    const slack = Duration(minutes: 10);
    SleepSpot? best;
    for (var back = 0; back < 14; back++) {
      final t = DateTime(today.year, today.month, today.day - back, hour, minute);
      if (t.isAfter(today)) continue;
      final playing = _segments.any((s) =>
          s.playing && s.t0.subtract(slack).isBefore(t) && s.t1.add(slack).isAfter(t));
      final p = playing ? positionAt(t) : null;
      if (p == null) continue;
      if (best == null ||
          t.difference(ref).abs() < best.at.difference(ref).abs()) {
        best = SleepSpot(t, p);
      }
    }
    return best;
  }
}
