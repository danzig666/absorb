import 'dart:async';
import 'dart:math';

import 'package:absorb/services/transcript_line_store.dart';
import 'package:absorb/services/transcription_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final svc = TranscriptionService.instance;
  final busy = throwsA(isA<TranscriptionException>()
      .having((e) => e.kind, 'kind', TranscriptionError.busy));

  test('the whole-book job gives way, nothing else does', () async {
    final log = <String>[];
    final gate = Completer<void>();
    final book = svc.exclusive(() async {
      await gate.future;
      log.add('book');
    }, background: true);
    expect(svc.isBusy, isFalse);
    final bookmark = svc.exclusive(() async {
      expect(svc.isBusy, isTrue);
      await expectLater(svc.exclusive(() async {}), busy);
      log.add('bookmark');
    });
    gate.complete();
    // The job's next window doesn't slip in ahead of who is waiting.
    await book;
    await expectLater(svc.exclusive(() async {}, background: true), busy);
    await bookmark;
    expect(log, ['book', 'bookmark']);
    await svc.exclusive(() async => log.add('book'), background: true);
    expect(log.length, 3);
  });

  test('a failure lets go of the engine', () async {
    await expectLater(svc.exclusive(() async => throw StateError('x')), throwsStateError);
    expect(await svc.exclusive(() async => 1), 1);
  });

  test('a file boundary belongs to the next file, whatever the rounding', () {
    final r = Random(1);
    for (var n = 0; n < 200; n++) {
      final files = [for (var i = 0; i < 30; i++) 600 + r.nextInt(1 << 30) / 1e6];
      var at = 0.0;
      for (var i = 0; i < files.length - 1; i++) {
        // Added up in uneven steps, as the job gets there.
        final mid = at + files[i] * r.nextDouble();
        at = mid + (at + files[i] - mid);
        final m = mapGlobalToTrack(files, at);
        expect(m.index, i + 1);
        expect(m.offset, closeTo(0, 0.001));
      }
    }
  });

  test('the next line is found past the one being stood on', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    expect(TranscriptLineStore.instance.nextLineAfter('nothing', 0), isNull);
  });
}
