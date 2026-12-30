import 'dart:convert';

import 'package:absorb/services/playback_history_service.dart';
import 'package:absorb/services/scoped_prefs.dart';
import 'package:absorb/services/sleep_spot_sources.dart';
import 'package:absorb/services/watch_sleep.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _base = DateTime(2026, 12, 28, 23);
DateTime _t(num min) => _base.add(Duration(seconds: (min * 60).round()));
Map<String, dynamic> _session(String item, num from, num to, double a, double b,
        {String? episode, String title = 'T'}) =>
    {
      'libraryItemId': item, 'episodeId': episode, 'displayTitle': title,
      'startedAt': _t(from).millisecondsSinceEpoch,
      'updatedAt': _t(to).millisecondsSinceEpoch,
      'startTime': a, 'currentTime': b,
      'deviceInfo': {'clientName': 'Absorb'},
    };
PlaybackEvent _e(PlaybackEventType t, num min, double pos) =>
    PlaybackEvent(type: t, positionSeconds: pos, timestamp: _t(min));

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
  });
  Future<void> history(String item, List<PlaybackEvent> asc) =>
      ScopedPrefs.setStringList('playback_history_$item',
          [for (final e in asc) jsonEncode(e.toJson())]);
  Future<List<Listening>> all([List<Map<String, dynamic>> server = const []]) =>
      SleepSpotSources.all(server, now: _t(600));

  test('a night only the server knows', () async {
    final s = (await all([_session('a', 0, 40, 1000, 3400)])).single.session;
    expect(s.start, _t(0));
    expect(s.end, _t(40));
    expect(s.serverApp, 'Absorb');
    expect(s.spot.positionSeconds, 1000);
    expect(s.endedUnattended, isFalse);
  });

  test('what the phone saw itself is not doubled', () async {
    await history('a', [_e(PlaybackEventType.play, 0, 1000), _e(PlaybackEventType.pause, 40, 3400)]);
    final got = await all([
      _session('a', 0.2, 41, 1000, 3400),
      _session('a', 100, 140, 0, 2400, episode: 'e'),
    ]);
    expect(got.map((l) => (l.episodeId, l.session.serverApp)), [('e', 'Absorb'), (null, null)]);
  });

  test('a press on the phone does not hide the rest of a session', () async {
    await history('a', [_e(PlaybackEventType.play, 38, 3300), _e(PlaybackEventType.pause, 39, 3360)]);
    final got = await all([_session('a', 0, 40, 1000, 3400)]);
    expect(got.single.session.start, _t(0));
  });

  test('every book, newest first, a month back, without short plays', () async {
    await ScopedPrefs.setBool('playback_history_advanced', true);
    const day = 24 * 60;
    final got = await all([
      _session('b', 50, 90, 0, 2400, title: 'B'),
      _session('c', 100, 140, 0, 2400, title: 'C'),
      _session('d', 200, 201, 0, 60),
      _session('e', -20 * day, -20 * day + 40, 0, 2400, title: 'E'),
      _session('f', -40 * day, -40 * day + 40, 0, 2400, title: 'F'),
    ]);
    expect(got.map((l) => l.title), ['C', 'B', 'E']);
  });

  test('nights with what they fell asleep to', () async {
    const day = 24 * 60;
    WatchNight n(num a, num b) => WatchNight(_t(a), _t(b), 'com.huami.watch.hmwatchmanager');
    final data = WatchSleepData(
      nights: [n(200, 480), n(20, 170), n(-day + 60, -day + 480), n(-2 * day, -2 * day + 480)],
      asleep: [
        (from: _t(-2 * day), to: _t(-2 * day + 480)),
        (from: _t(-day + 60), to: _t(-day + 480)),
        (from: _t(20), to: _t(170)),
        (from: _t(200), to: _t(480)),
      ],
    );
    final nights = SleepSpotSources.nights(
        data,
        await all([
          _session('a', 0, 40, 1000, 3400, title: 'A'),
          _session('b', -day, -day + 30, 0, 1800, title: 'B'),
        ]));
    // Up for half an hour in the middle is still one night.
    expect(nights.map((x) => (x.from, x.to)), [
      (_t(20), _t(480)),
      (_t(-day + 60), _t(-day + 480)),
      (_t(-2 * day), _t(-2 * day + 480)),
    ]);
    expect(nights.map((x) => x.listening?.title), ['A', 'B', null]);
    expect(nights[0].onset!.positionSeconds, closeTo(2200, 1));
    expect(nights[1].onset, isNull);
  });
}
