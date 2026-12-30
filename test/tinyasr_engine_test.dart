import 'dart:io';
import 'package:absorb/services/tinyasr_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every language has a pack, no language twice', () {
    expect(TinyAsrEngine.languages.toSet().length, TinyAsrEngine.languages.length);
    expect(TinyAsrEngine.packFor('en')!.name, 'en-ru-uk');
    expect(TinyAsrEngine.packFor('hu')!.name, 'hu-fi-et');
    expect(TinyAsrEngine.packFor('xx'), isNull);
    // ignore: avoid_print
    print(TinyAsrEngine.languages.length);
  });

  test('real library', () async {
    const lib = '/opt/sdk/tatarget/release/libtinyasr.so';
    if (!File(lib).existsSync()) return markTestSkipped('no local library');
    TinyAsrEngine.debugLibrary = lib;
    TinyAsrEngine.debugDir = '/opt/sdk/tamodels';
    final e = TinyAsrEngine.instance;
    expect(e.isSupported, isTrue);
    for (final l in ['hu', 'en', 'hu']) {
      final wav = '/opt/sdk/audio/${l}40.wav';
      final d = await e.detectLanguage(wav);
      final sw = Stopwatch()..start();
      final r = await e.transcribeWav(wav, l);
      // ignore: avoid_print
      print('$l $d ${sw.elapsedMilliseconds}ms ${r.words.length} words, ${r.sentences.length} lines: ${r.text.substring(0, 160)}');
      expect(d!.language, l);
      expect(r.words.length, greaterThan(50));
    }
    await expectLater(e.transcribeWav('/nope.wav', 'en'), throwsException);
    await e.unload();
  });
}
