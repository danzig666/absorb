import 'package:absorb/services/playback_history_service.dart';
import 'package:absorb/services/scoped_prefs.dart';
import 'package:absorb/services/sleep_spot_finder.dart';
import 'package:absorb/services/sleep_spot_sources.dart';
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
  test('a night only the server knows', () {
    final events = SleepSpotSources.merge(const [], [_session('a', 0, 40, 1000, 3400)], 'a', null);
    final s = SleepSpotFinder(events, now: _t(600)).sessions(now: _t(600)).single;
    expect(s.start, _t(0));
    expect(s.end, _t(40));
    expect(s.serverApp, 'Absorb');
    expect(s.spot.positionSeconds, 1000);
    expect(s.endedUnattended, isFalse);
  });

  test('what the phone saw itself is not doubled, nor other books mixed in', () {
    final local = [_e(PlaybackEventType.pause, 40, 3400), _e(PlaybackEventType.play, 0, 1000)];
    expect(
        SleepSpotSources.merge(local, [
          _session('a', 0.2, 41, 1000, 3400),
          _session('b', 100, 140, 0, 2400),
          _session('a', 100, 140, 0, 2400, episode: 'e'),
        ], 'a', null),
        same(local));
  });

  test('other books, newest first, without short plays and this book', () async {
    SharedPreferences.setMockInitialValues({});
    TestWidgetsFlutterBinding.ensureInitialized();
    await ScopedPrefs.setBool('playback_history_advanced', true);
    final others = await SleepSpotSources.others([
      _session('a', 0, 40, 0, 2400),
      _session('b', 50, 90, 0, 2400, title: 'B'),
      _session('c', 100, 140, 0, 2400, title: 'C'),
      _session('d', 200, 201, 0, 60),
    ], itemId: 'a', now: _t(600));
    expect(others.map((o) => o.title), ['C', 'B']);
  });
}
