import 'package:absorb/services/playback_history_service.dart';
import 'package:absorb/services/sleep_spot_finder.dart';
import 'package:absorb/services/sleep_spot_jumps.dart';
import 'package:absorb/services/watch_sleep.dart';
import 'package:flutter_test/flutter_test.dart';

final _base = DateTime(2026, 10, 23, 23, 0);
DateTime _t(num min) => _base.add(Duration(seconds: (min * 60).round()));
PlaybackEvent _e(PlaybackEventType type, num min, double pos, [String? d]) =>
    PlaybackEvent(type: type, positionSeconds: pos, timestamp: _t(min), detail: d);

const play = PlaybackEventType.play, pause = PlaybackEventType.pause,
    sync = PlaybackEventType.syncServer, awake = PlaybackEventType.awake,
    timer = PlaybackEventType.sleepTimer, seek = PlaybackEventType.seek,
    rewind = PlaybackEventType.autoRewind, start = PlaybackEventType.sessionStart,
    click = PlaybackEventType.clickDebounce, skipBack = PlaybackEventType.skipBackward;

SleepSpotFinder _f(List<PlaybackEvent> asc,
        {double speed = 1, double? live, bool playing = false, num now = 600}) =>
    SleepSpotFinder(asc.reversed.toList(),
        speed: speed, livePosition: live, livePlaying: playing, now: _t(now));
List<ListeningSession> _s(SleepSpotFinder f, [num now = 600]) => f.sessions(now: _t(now));

List<PlaybackEvent> _syncs(num from, num to, double pos, [double speed = 1]) => [
      for (var m = from + 5; m < to; m += 5) _e(sync, m, pos + (m - from) * 60 * speed)
    ];

/// 23:00 play, shake 23:25, timer 23:40, rewinds 5 min.
final evening = [
  _e(play, 0, 1000), ..._syncs(0, 25, 1000), _e(awake, 25, 2500),
  ..._syncs(25, 40, 2500), _e(timer, 40, 3400), _e(pause, 40, 3400),
  _e(sync, 40, 3400), _e(rewind, 40, 3400, '5m (sleep timer)'), _e(sync, 40.01, 3100),
];

void main() {
  test('evening with a shake and a timer', () {
    final f = _f(evening);
    final s = _s(f).single;
    expect(s.start, _t(0));
    expect(s.end, _t(40));
    expect(s.endedBySleepTimer, isTrue);
    expect(s.spot.at, _t(25));
    expect(s.spot.positionSeconds, closeTo(2500, 2));
    expect(f.positionAt(_t(35)), closeTo(3100, 1));
    expect(f.positionAt(_t(-1)), isNull);
    expect(f.checkpoints(s).map((c) => c.at), [_t(25), _t(30), _t(35)]);
    expect(f.timeAtPosition(2800, near: _t(40)), _t(30));
  });

  test('night fumbles join across pause, sync and rewind, and are short', () {
    final f = _f([
      ...evening,
      _e(play, 180, 3100), _e(pause, 180.75, 3145), _e(sync, 180.76, 3145),
      _e(rewind, 181.9, 3145, '5.0s'), _e(play, 181.9, 3140),
      _e(pause, 183.3, 3224), _e(sync, 183.31, 3224),
    ]);
    final all = _s(f);
    expect(all.length, 2);
    expect(all.first.isShort, isTrue);
    expect(all.first.start, _t(180));
    expect(SleepSpotFinder.likelySleepSession(all)!.start, _t(0));
  });

  test('all night without a timer: before the long silence, not the morning', () {
    final f = _f([
      _e(play, 0, 0), _e(skipBack, 10, 570), ..._syncs(10, 480, 570),
      _e(skipBack, 480, 570 + 470 * 60.0), _e(skipBack, 480.1, 28700),
      _e(pause, 481, 28754),
    ]);
    final s = _s(f, 700).single;
    expect(s.spot.at, _t(10));
    expect(s.untouchedUntil, _t(480));
    expect(f.checkpoints(s).length, lessThan(14));
  });

  test('killed in the night, streamed, with neither play nor pause logged', () {
    final f = _f([
      _e(play, -400, 900), _e(pause, -399, 960),
      _e(start, 0, 1000), _e(sync, .35, 1021), ..._syncs(0, 17, 1000),
      _e(sync, 17, 2020), _e(start, 380, 2035), _e(pause, 380.2, 2047),
    ]);
    final all = _s(f);
    expect(all.first.isShort, isTrue);
    final s = SleepSpotFinder.likelySleepSession(all)!;
    expect(s.start, _t(0));
    expect(s.end, _t(17));
    expect(s.endEvent, isNull);
    expect(s.stillPlaying, isFalse);
  });

  test('killed offline with no syncs: plays on to where it was next seen', () {
    final s = _s(_f([
      _e(play, 0, 1000), _e(start, 540, 3400), _e(play, 540, 3400), _e(pause, 541, 3460),
    ])).last;
    expect(s.end, _t(40));
    expect(s.endedUnattended, isTrue);
  });

  test('died right after play: no all-night session', () {
    expect(_s(_f([_e(play, 0, 1000), _e(start, 540, 1000)])), isEmpty);
  });

  test('progress from another device is not listening here', () {
    final f = _f([
      _e(play, 0, 0), _e(pause, 10, 600), _e(sync, 10, 600), _e(start, 190, 6000),
      _e(pause, 190.1, 6000),
    ]);
    expect(_s(f).length, 1);
    expect(_s(f).single.end, _t(10));
  });

  test('an old speed does not cut steady listening up', () {
    final f = _f([_e(play, 0, 0), ..._syncs(0, 30, 0), _e(timer, 30, 1800)], speed: 2);
    expect(_s(f).single.end, _t(30));
    expect(f.positionAt(_t(12)), closeTo(720, 2));
  });

  test('a phone call mid-listen', () {
    final f = _f([
      _e(play, 0, 0), _e(sync, 5, 300), _e(play, 25, 600, 'Auto-resumed after interruption'),
      _e(timer, 40, 1500),
    ]);
    final all = _s(f);
    expect(all.last.end, _t(10));
    expect(all.first.start, _t(25));
  });

  test('seek target comes from the entry itself', () {
    final f = _f([_e(play, 0, 0), _e(seek, 10, 600, '10:00 → 1:30:00'), _e(timer, 30, 6600)],
        speed: 3);
    expect(f.positionAt(_t(20)), closeTo(6000, 1));
    expect(_s(f).single.spot.positionSeconds, closeTo(5400, 2));
  });

  test('app reloads and server jumps are not signs of the listener', () {
    final f = _f([
      _e(play, 0, 0), ..._syncs(0, 20, 0), _e(play, 20, 1200, 'Started playing'),
      _e(seek, 25, 1500, 'adopted server position 1500.0s before resume'),
      _e(sync, 26, 1560), _e(timer, 40, 2400),
    ]);
    expect(_s(f).single.spot.at, _t(0));
  });

  test('headphone press kept going by the timer is a real session', () {
    final all = _s(_f([
      ...evening, _e(click, 330, 3100, 'button=media'), _e(play, 330.01, 3100),
      ..._syncs(330, 360, 3100), _e(timer, 360, 4900), _e(pause, 360, 4900),
    ]));
    expect(all.first.isShort, isFalse);
    expect(all.first.fromMediaButton, isTrue);
    expect(all.length, 2);
  });

  test('clock time finds the night something was playing', () {
    final f = _f(evening, now: 3 * 1440);
    final s = f.spotAtClockTime(23, 15, now: _t(3 * 1440))!;
    expect(s.at, _t(15));
    expect(s.positionSeconds, closeTo(1900, 1));
    expect(f.spotAtClockTime(23, 43, now: _t(600))!.positionSeconds, closeTo(3400, 301));
    expect(f.spotAtClockTime(4, 0, now: _t(600)), isNull);
  });

  test('playing right now', () {
    final all = _s(_f([_e(play, 0, 0), ..._syncs(0, 58, 0)], live: 3600, playing: true, now: 60), 60);
    expect(all.single.stillPlaying, isTrue);
    expect(all.single.end, _t(60));
  });

  group('watch', () {
    Asleep z(num a, num b) => (from: _t(a), to: _t(b));
    final night = _f([
      ...evening, _e(play, 330, 3100), ..._syncs(330, 360, 3100),
      _e(timer, 360, 4900), _e(pause, 360, 4900),
    ]);
    Map<ListeningSession, WatchVerdict> ask(List<Asleep> asleep) => {
          for (final s in _s(night))
            if (night.watchVerdict(s, asleep) case final v?) s: v,
        };

    test('dozed off in the evening, pressed play in their sleep later', () {
      final v = ask([z(33, 420)]);
      final all = _s(night);
      final pick = SleepSpotFinder.likelySleepSession(v.keys.toList(), v)!;
      expect(all.length, 2);
      expect(pick.start, _t(0));
      expect(v[pick]!.onset!.at, _t(33));
      expect(v[pick]!.onset!.positionSeconds, closeTo(2980, 2));
      expect(v.values.where((x) => x.sleptThrough).length, 1);
    });

    test('woke up, listened again and dozed off again', () {
      final v = ask([z(33, 325), z(341, 480)]);
      final pick = SleepSpotFinder.likelySleepSession(v.keys.toList(), v)!;
      expect(pick.start, _t(330));
      expect(v[pick]!.onset!.at, _t(341));
    });

    test('lying still before the last shake is not sleep', () {
      final v = ask([z(10, 14), z(20, 300)]);
      expect(v.values.first.onset!.at, _t(25));
    });

    test('no data, no verdict', () => expect(ask([]), isEmpty));
  });

  test('a stream picked up again is not a sign of being awake', () {
    final f = _f([
      _e(play, 0, 1000), ..._syncs(0, 20, 1000), _e(PlaybackEventType.awake, 20, 2200),
      ..._syncs(20, 200, 2200),
      _e(play, 200.1, 13000, 'Reconnected'),
      ..._syncs(200.1, 230, 13000), _e(timer, 230, 14794), _e(pause, 230, 14794),
    ]);
    expect(_s(f).first.spot.at, _t(20));
  });

  test('previous chapter does not break a session in two', () {
    final f = _f([
      _e(play, 0, 1000), ..._syncs(0, 20, 1000),
      _e(PlaybackEventType.seek, 20, 1300, 'prev chapter'),
      ..._syncs(20, 60, 1300), _e(pause, 60, 3700),
    ]);
    final all = _s(f);
    expect(all.length, 1);
    expect(all.first.endedUnattended, isFalse);
    expect(all.first.spot.at, _t(20));
    expect(all.first.spot.positionSeconds, closeTo(1300, 3));
  });

  test('a short jump to the next chapter is not fast playback', () {
    final f = _f([
      _e(play, 0, 1000), ..._syncs(0, 20, 1000),
      _e(PlaybackEventType.seek, 21, 2400, 'next chapter'),
      ..._syncs(21, 60, 2400), _e(timer, 60, 4740), _e(pause, 60, 4740),
    ]);
    expect(f.positionAt(_t(20.9))!, closeTo(2254, 5));
    expect(_s(f).single.spot.positionSeconds, closeTo(2400, 3));
  });

  test('a book that played out overnight is the one to look at', () {
    final f = _f([
      _e(play, 0, 1000), ..._syncs(0, 90, 1000),
      _e(PlaybackEventType.bookFinished, 90, 6400),
      _e(play, 600, 1000), ..._syncs(600, 620, 1000), _e(pause, 620, 2200),
    ]);
    expect(SleepSpotFinder.likelySleepSession(_s(f))!.start, _t(0));
  });

  test('stirring during a play they slept through', () {
    final f = _f([
      _e(play, 0, 1000), ..._syncs(0, 60, 1000), _e(timer, 60, 4600), _e(pause, 60, 4600),
      _e(play, 240, 4600), ..._syncs(240, 280, 4600), _e(timer, 280, 7000), _e(pause, 280, 7000),
    ]);
    final asleep = [(from: _t(25), to: _t(262)), (from: _t(265), to: _t(480))];
    final v = {
      for (final s in _s(f))
        if (f.watchVerdict(s, asleep) case final x?) s: x,
    };
    expect(v[_s(f).first] ?? v.entries.firstWhere((e) => e.key.start == _t(240)).value,
        isA<WatchVerdict>().having((x) => x.sleptThrough, 'sleptThrough', isTrue));
    expect(SleepSpotFinder.likelySleepSession(v.keys.toList(), v)!.start, _t(0));
  });

  test('bedtime hours from another app give way to the watch', () {
    int ms(num m) => _t(m).millisecondsSinceEpoch;
    final a = WatchSleep.asleepFrom([
      {'start': ms(0), 'end': ms(500), 'stages': <dynamic>[]},
      {'start': ms(55), 'end': ms(480), 'stages': [[ms(55), ms(480), 4]]},
    ]);
    expect(a, [(from: _t(55), to: _t(480))]);
  });

  test('after a jump the sheet still opens on that night', () {
    final night = [_e(play, 0, 1000), ..._syncs(0, 60, 1000), _e(pause, 60, 4600)];
    final jump = SleepSpotJump(at: _t(541), night: _t(0), from: 4600, to: 2500);
    final morning = [
      ...night, _e(seek, 541, 4600, '1:16:40 → 41:40'), _e(play, 541, 2500),
      ..._syncs(541, 561, 2500), _e(pause, 561, 3700),
    ];
    ListeningSession? pick(List<PlaybackEvent> ev, num now) {
      final s = _f(ev, now: now).sessions(now: _t(now), jumps: [jump]);
      return SleepSpotFinder.likelySleepSession(s, const {}, jump);
    }
    expect(pick(morning, 900)!.start, _t(0));
    // Asleep again the next evening: that is the one now.
    final next = [
      ...morning, _e(play, 1440, 3700), ..._syncs(1440, 1470, 3700),
      _e(timer, 1470, 5500), _e(pause, 1470, 5500),
    ];
    expect(pick(next, 2000)!.start, _t(1440));
  });

  test('a jump while it still plays leaves the night whole', () {
    final jump = SleepSpotJump(at: _t(120), night: _t(0), from: 8200, to: 2500);
    final f = _f([
      _e(play, 0, 1000), ..._syncs(0, 120, 1000),
      _e(seek, 120.02, 8201, '2:16:41 → 41:40'),
      ..._syncs(120.02, 420, 2500), _e(pause, 420, 20500),
    ]);
    final s = f.sessions(now: _t(600), jumps: [jump]);
    expect(s.length, 2);
    final night = SleepSpotFinder.likelySleepSession(s, const {}, jump)!;
    expect(night.start, _t(0));
    expect(night.endedByJump, isTrue);
    expect(night.endedUnattended, isFalse);
    expect(night.spot.at, _t(0));
    expect(s.first.startPosition, closeTo(2500, 2));
  });

  test('a record with only unknown stages counts as sleep', () {
    int ms(num m) => _t(m).millisecondsSinceEpoch;
    expect(
        WatchSleep.asleepFrom([
          {'start': ms(55), 'end': ms(480), 'stages': [[ms(55), ms(480), 0]]},
        ]),
        [(from: _t(55), to: _t(480))]);
  });

  test('raw sleep records', () {
    int ms(num m) => _t(m).millisecondsSinceEpoch;
    final a = WatchSleep.asleepFrom([
      {'start': ms(0), 'end': ms(100), 'stages': [
        [ms(0), ms(10), 1], [ms(10), ms(40), 4], [ms(40), ms(60), 5], [ms(60), ms(70), 7], [ms(70), ms(100), 6]]},
      {'start': ms(200), 'end': ms(220), 'stages': <dynamic>[]},
    ]);
    expect(a, [(from: _t(10), to: _t(60)), (from: _t(70), to: _t(100)), (from: _t(200), to: _t(220))]);
  });
}
