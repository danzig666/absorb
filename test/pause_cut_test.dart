import 'package:absorb/utils/pause_cut.dart';
import 'package:flutter_test/flutter_test.dart';

({double start, double end, String text}) w(double s, double e, String t) =>
    (start: s, end: e, text: t);

void main() {
  test('cuts at the sentence end, not at the window end', () {
    final words = [
      for (var i = 0; i < 20; i++) w(i * 1.0, i + 0.9, i == 17 ? 'end.' : 'w$i'),
      w(20, 20.9, 'half'), w(29.5, 30, 'wo'),
    ];
    // The 8.6 s hole would win over anything; close it first.
    final close = [for (final x in words.take(21)) x, for (var i = 21; i < 30; i++) w(i * 1.0, i + 0.9, 'w$i')];
    final cut = cutAtPause(close, 30);
    expect(close[cut.keep - 1].text, 'end.');
    expect(cut.next, closeTo(17.95, 0.01));
  });

  test('keeps everything when the window ends in silence', () {
    final cut = cutAtPause([w(1, 2, 'a'), w(2, 25, 'b.')], 30);
    expect(cut.keep, 2);
    expect(cut.next, closeTo(25.3, 0.01));
  });

  test('nothing heard moves past the window', () {
    expect(cutAtPause(const [], 30), (keep: 0, next: 30.0));
  });

  test('always moves on by half a window or more when words run to the end', () {
    final words = [for (var i = 0; i < 60; i++) w(i * .5, i * .5 + .5, 'x')];
    expect(cutAtPause(words, 30).next, greaterThanOrEqualTo(15));
  });
}
