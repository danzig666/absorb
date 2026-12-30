import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'parakeet_engine.dart' show ParakeetEngine, SpeechResult, TimedText;

/// One downloadable TinyASR model: a few related languages in one file.
class TinyAsrPack {
  final String name;
  final int bytes;
  final String sha256;
  final List<String> languages;
  const TinyAsrPack(this.name, this.bytes, this.sha256, this.languages);
}

/// Telegram's TinyASR: small per-language-group models (30 to 40 MB each)
/// that write punctuation, with spoken language detection beside them.
/// Quicker than Parakeet and Whisper at a tenth of Parakeet's memory.
///
/// The native library is built from packages/tinyasr. Everything runs in a
/// worker isolate, which holds one language pack at a time and lets it go
/// after a few idle minutes.
class TinyAsrEngine {
  TinyAsrEngine._();
  static final TinyAsrEngine instance = TinyAsrEngine._();

  // Pinned, so a file changed upstream can't slip under the hashes.
  static const _baseUrl =
      'https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models/';

  /// Speech detection and language detection, needed whatever the language.
  static const _core = <(String, int, String)>[
    ('silero_vad.onnx', 1936861, '4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13'),
    ('tinylid.bin', 3878012, '3c5a84e8ef21c8245f07a9fe1f3ea2c0bf1366b2a2db7ecc26668d491ecf8e79'),
  ];

  static const packs = <TinyAsrPack>[
    TinyAsrPack('hu-fi-et', 37774766, '1a9748a89206e1dd0d34111d36e9c26e6ce81118da9258287601adcaaebca353',
        ['hu', 'fi', 'et']),
    TinyAsrPack('en-ru-uk', 33400935, '5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53',
        ['en', 'ru', 'uk']),
    TinyAsrPack('en-es-it-pt', 32201841, '7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20',
        ['es', 'it', 'pt']),
    TinyAsrPack('fr-de', 32274593, 'bad824503ae2250abab9004e36e863746e540209e01200a2294314e185a6b226',
        ['fr', 'de']),
    TinyAsrPack('pl-cs-sk', 31813790, '571550b959e5214de3d8426db75cf108eda63bb532795200c32f0838fbb91849',
        ['pl', 'cs', 'sk']),
    TinyAsrPack('nl-sv-no-da-is-af', 38278216, 'f3953e13b986071c11fc333ae6d9ca973fc0a67e9364fb5203e4ac7082e8d234',
        ['nl', 'sv', 'no', 'nn', 'da', 'is', 'af']),
    TinyAsrPack('ro-sq', 36809390, '3ded1e7a2330cf38ebabbf1521d90f91ab6f3c32fbf01be009910fc190546d91',
        ['ro', 'sq']),
    TinyAsrPack('bg-sr-hr-bs-sl-mk', 36792926, '633afa5ce0d5f8395bf340c40d74135e8c688e9039d7a29b2f3793ceb1fe55a9',
        ['bg', 'sr', 'hr', 'bs', 'sl', 'mk']),
    TinyAsrPack('el', 35845004, 'd3f8672c1908d2bcc34c92ee33b32ea89deea0c0e94559b923d5b4a7f3cc2361',
        ['el']),
    TinyAsrPack('lt-lv', 36807639, '908d833e27a77289c20ff114b9567e45836d33eb7b79af037df649906b7d6991',
        ['lt', 'lv']),
    TinyAsrPack('be', 36771925, '550c75a2e67f7d9a8f9a294a30d174ea3d4e6823035ce7905581f034c406f744',
        ['be']),
    TinyAsrPack('tr-az', 31313514, '84120b4649fa4d0d44888ef149d03cac9e4cdfd895d3dd17739f07cc63c85f67',
        ['tr', 'az']),
    TinyAsrPack('ar', 31288207, '5fe1ead077de58c3ad899b9ca8f25bf64797872ca8f8a380d41a8ed927e8cbb4',
        ['ar']),
    TinyAsrPack('he', 37799563, 'dcda824d137c690816796803af6dfccaab82beb3a1d9387e446803b12aa2d365',
        ['he']),
    TinyAsrPack('fa', 35815700, 'aaec798b1752cac92070a21f76ade1eb5773d118990345006f92891978a81514',
        ['fa']),
    TinyAsrPack('ku', 36787172, '9036cad19914bbdef6e57e75632c397bfea8a38fa2c247ac07098deb73e4b04a',
        ['ku']),
    TinyAsrPack('hi-mr-ur', 31845599, '5f537351717b1770462a9d5b5c073e02a8f861b7610afcf517f7b7127cff3840',
        ['hi', 'mr', 'ur']),
    TinyAsrPack('bn', 35834382, 'acf676cdf33b97072f83224a5af7af105f1a4d86d7e448b6a4afc5d387cba791',
        ['bn']),
    TinyAsrPack('gu-bn-pa-si-or-as', 38290793, '5199fb8981ed019731d7baa1b078043607814b9c10ee76f0ef741a4583d9c83d',
        ['gu', 'pa', 'si', 'or', 'as']),
    TinyAsrPack('ta-te-kn-ml', 38749394, '650a602c38c3472f0edc7aed79419fa059dc1b8887dc2e49e2333503add04853',
        ['ta', 'te', 'kn', 'ml']),
    TinyAsrPack('zh', 37248441, '5c381dab6ed388ac485c957835e3fe0d67edaebf00c98163b0666dabab478eea',
        ['zh']),
    TinyAsrPack('yue', 39728127, '8e7cce5aed5c546930259bb7f0eb5073b72194c2a403775b5b30e00c32fec29e',
        ['yue']),
    TinyAsrPack('ja', 38764152, 'a45ae9ceefd835f445129186d305162ee40a2c7603b2c8bd762e4a51cbb303d7',
        ['ja']),
    TinyAsrPack('ko', 37771646, '90628502ceb88b0d06f7d47a0d01f2a2c5be7ff5df940050c8a58837396a24f0',
        ['ko']),
    TinyAsrPack('vi', 36794081, '3181dd5e2382c447fb09e204b90dd43f5cf93d44dab32ee20bb2b162cee139bb',
        ['vi']),
    TinyAsrPack('th-lo', 36804890, 'eb8454822468b5d6b84846cd51ad92b1714278d435cefb818f8b43de68916e5c',
        ['th', 'lo']),
    TinyAsrPack('my', 35838550, 'd0deec7b8c745e5f66424c3b98e745d300b0c5f881372a040216dfcbdffda7ce',
        ['my']),
    TinyAsrPack('en-km', 30127841, '3c967ecf85208ef859f8610084df306b844f01a82f072aeda1413f960774d590',
        ['km']),
    TinyAsrPack('id-ms', 31307751, '6182c427226c7ac59e92690fb86cde8414eba8ecb41af1d048bfb19d0e552756',
        ['id', 'ms']),
    TinyAsrPack('ka-hy', 36813389, '28977ea8f4dae34968e1bc8f717dc8c34773fdbad97e5991c4fa369e22e5d73b',
        ['ka', 'hy']),
    TinyAsrPack('kk-ky', 37766871, '8cebf29c2f128fbbeed46a93681f47303dc80d0418a723671ba56fe2c2da1f06',
        ['kk', 'ky']),
    TinyAsrPack('uz', 34192850, '525696fb30a35ca5adb5615faec55553f451b9c2aa5401b33fa15bec2ae833b6',
        ['uz']),
    TinyAsrPack('tk', 36778359, '17c8a03f92f6a80f3d20536fea81b685b8fe801f7b2226c767cf0f27fb27c967',
        ['tk']),
    TinyAsrPack('tg', 36742404, '33eaf337b15c98673606e8865be06aa5847c329aed16fd623ac80cdf46592785',
        ['tg']),
    TinyAsrPack('tt-ba', 37754690, 'ef115fb5378a2dfed47504c39383fb64a57561fdc417044e1732a2959b7feb7c',
        ['tt', 'ba']),
    TinyAsrPack('mn', 36715471, '4ad0c074a4996f2e7de27a96504b5967fb53dc218b1c701c7c7b34d87f50f295',
        ['mn']),
    TinyAsrPack('am', 36730123, '51a75b6df8bdc1b1d220015c5a9849499dfe63b8e1c59b7e9d4fa5777f6bb827',
        ['am']),
  ];

  /// Every language some pack understands, as two- or three-letter codes.
  static final List<String> languages = [for (final p in packs) ...p.languages];

  static TinyAsrPack? packFor(String language) => packs
      .where((p) => p.languages.contains(language))
      .firstOrNull;

  // Our code to the one the library uses, where they differ.
  static const _libraryCodes = {'no': 'no-Bokm\u00e5l', 'nn': 'no-Nynorsk'};

  /// For tests: a library and a folder of models to use instead.
  @visibleForTesting
  static String? debugLibrary;
  @visibleForTesting
  static String? debugDir;

  bool? _supported;

  /// Whether this build and phone have the native library.
  bool get isSupported => _supported ??= _probe();

  static bool _probe() {
    if (debugLibrary == null && !Platform.isAndroid) return false;
    try {
      _open(debugLibrary);
      return true;
    } catch (e) {
      debugPrint('[TinyAsr] not in this build: $e');
      return false;
    }
  }

  Future<String> _dir() async =>
      debugDir ?? '${(await getApplicationSupportDirectory()).path}/tinyasr';

  Future<String> _packPath(TinyAsrPack p) async => '${await _dir()}/${p.name}.tzf';

  Future<bool> isDownloaded(TinyAsrPack p) async =>
      File(await _packPath(p)).existsSync();

  Future<bool> _hasCore() async {
    final dir = await _dir();
    return _core.every((f) => File('$dir/${f.$1}').existsSync());
  }

  Future<bool> hasAnyPack() async {
    for (final p in packs) {
      if (await isDownloaded(p)) return true;
    }
    return false;
  }

  // Downloads

  bool _cancelled = false;
  void cancelActiveDownload() => _cancelled = true;

  /// A download fetched without being asked for goes over Wi-Fi only.
  Future<bool> _onWifi() async {
    try {
      final on = await Connectivity().checkConnectivity();
      return on.contains(ConnectivityResult.wifi) ||
          on.contains(ConnectivityResult.ethernet);
    } catch (_) {
      return false;
    }
  }

  /// The detectors are on the device, fetching them if need be. They are
  /// 6 MB, so any connection will do.
  Future<void> _ensureCore() async {
    for (final (name, bytes, hash) in _core) {
      if (File('${await _dir()}/$name').existsSync()) continue;
      await _fetch('$name.gz', name, bytes, hash, null);
    }
  }

  /// [p] is on the device. False when it isn't and this is no moment to
  /// fetch it (no Wi-Fi).
  Future<bool> ensurePack(TinyAsrPack p) async {
    if (await isDownloaded(p) && await _hasCore()) return true;
    if (!await isDownloaded(p) && !await _onWifi()) return false;
    await download(p);
    return true;
  }

  Future<void> download(TinyAsrPack p, {void Function(double)? onProgress}) async {
    _cancelled = false;
    await _ensureCore();
    if (!await isDownloaded(p)) {
      await _fetch('${p.name}.tzf.gz', '${p.name}.tzf', p.bytes, p.sha256, onProgress);
    }
    onProgress?.call(1);
  }

  /// Fetch [remote], check it against [hash] and unpack it to [local]. Only a
  /// complete, verified file ever carries the final name.
  Future<void> _fetch(String remote, String local, int bytes, String hash,
      void Function(double)? onProgress) async {
    final dir = await _dir();
    await Directory(dir).create(recursive: true);
    final gz = File('$dir/$local.gz.part');
    final raw = File('$dir/$local.part');
    final client = HttpClient();
    try {
      final response =
          await (await client.getUrl(Uri.parse('$_baseUrl$remote'))).close();
      if (response.statusCode != 200) {
        throw HttpException('HTTP ${response.statusCode} for $remote');
      }
      final sink = gz.openWrite();
      var received = 0;
      try {
        await for (final chunk in response) {
          if (_cancelled) throw const _Cancelled();
          received += chunk.length;
          sink.add(chunk);
          onProgress?.call((received / bytes).clamp(0.0, 0.99));
        }
      } finally {
        await sink.close();
      }
      if ((await sha256.bind(gz.openRead()).first).toString() != hash) {
        throw HttpException('$remote did not come down intact');
      }
      final out = raw.openWrite();
      await out.addStream(gz.openRead().transform(gzip.decoder));
      await out.close();
      await raw.rename('$dir/$local');
      debugPrint('[TinyAsr] $local downloaded (${bytes ~/ 1048576} MB)');
    } finally {
      client.close();
      for (final f in [gz, raw]) {
        if (f.existsSync()) await f.delete();
      }
    }
  }

  Future<void> delete(TinyAsrPack p) async {
    await unload();
    final f = File(await _packPath(p));
    if (f.existsSync()) await f.delete();
  }

  // Worker isolate

  static const _idleUnload = Duration(minutes: 3);
  SendPort? _worker;
  Future<SendPort>? _starting;
  Timer? _idle;

  Future<SendPort> _ensureWorker() async =>
      _worker ??
      await (_starting ??= () async {
        final ready = ReceivePort();
        await Isolate.spawn(_workerMain, (ready.sendPort, debugLibrary), debugName: 'tinyasr');
        return _worker = await ready.first as SendPort;
      }()
          .whenComplete(() => _starting = null));

  Future<Object?> _ask(Map<String, Object?> request) async {
    _idle?.cancel();
    final worker = await _ensureWorker();
    final reply = ReceivePort();
    worker.send((request, reply.sendPort));
    final answer = await reply.first;
    _idle?.cancel();
    _idle = Timer(_idleUnload, unload);
    if (answer is _Failure) throw Exception('TinyASR: ${answer.message}');
    return answer;
  }

  Future<void> unload() async {
    _idle?.cancel();
    _worker?.send(null);
    _worker = null;
  }

  /// Recognize a 16 kHz mono WAV spoken in [language].
  Future<SpeechResult> transcribeWav(String wavPath, String language) async {
    final pack = packFor(language)!;
    final json = await _ask({
      'wav': wavPath,
      'pack': await _packPath(pack),
      'vad': '${await _dir()}/silero_vad.onnx',
      'lang': _libraryCodes[language] ?? language,
    }) as String;
    final words = <TimedText>[
      for (final w in jsonDecode(json) as List<dynamic>)
        if ((w['text'] as String).trim().isNotEmpty)
          (
            start: (w['start'] as num).toDouble(),
            end: (w['end'] as num).toDouble(),
            text: (w['text'] as String).trim(),
          ),
    ];
    return SpeechResult(words.map((w) => w.text).join(' '), words,
        ParakeetEngine.sentencesFromWords(words));
  }

  /// The language spoken in a WAV and how sure that is, or null when nobody
  /// speaks in it.
  Future<({String language, double confidence})?> detectLanguage(String wavPath) async {
    await _ensureCore();
    final (code, p) = await _ask({
      'wav': wavPath,
      'lid': '${await _dir()}/tinylid.bin',
      'vad': '${await _dir()}/silero_vad.onnx',
      'candidates': languages.join(','),
    }) as (String, double);
    if (p < 0) return null;
    return (language: code.split('-').first, confidence: p);
  }
}

class _Failure {
  final String message;
  const _Failure(this.message);
}

class _Cancelled implements Exception {
  const _Cancelled();
}

DynamicLibrary _open(String? path) => DynamicLibrary.open(path ?? 'libtinyasr.so');

void _workerMain((SendPort, String?) args) {
  final (ready, library) = args;
  final inbox = ReceivePort();
  ready.send(inbox.sendPort);
  final native = _Native(_open(library));
  inbox.listen((message) {
    if (message == null) {
      native.close();
      inbox.close();
      return;
    }
    final (request, reply) = message as (Map<String, Object?>, SendPort);
    try {
      reply.send(request.containsKey('lid') ? native.detect(request) : native.run(request));
    } catch (e) {
      reply.send(_Failure('$e'));
    }
  });
}

typedef _OpenC = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Size);
typedef _OpenD = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, int);
typedef _RunC = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Float>, Size, Pointer<Utf8>, Size);
typedef _RunD = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Float>, int, Pointer<Utf8>, int);
typedef _DetectC = Float Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Float>, Size,
    Pointer<Utf8>, Pointer<Utf8>, Size);
typedef _DetectD = double Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Float>, int,
    Pointer<Utf8>, Pointer<Utf8>, int);

/// The native calls, in the worker isolate. See packages/tinyasr/src/absorb.rs.
class _Native {
  final _OpenD _openModel;
  final _RunD _run;
  final _DetectD _detect;
  final void Function(Pointer<Void>) _free;
  final void Function(Pointer<Utf8>) _freeString;
  Pointer<Void> _model = nullptr;
  String? _modelPath;

  _Native(DynamicLibrary lib)
      : _openModel = lib.lookupFunction<_OpenC, _OpenD>('absorb_tinyasr_open'),
        _run = lib.lookupFunction<_RunC, _RunD>('absorb_tinyasr_run'),
        _detect = lib.lookupFunction<_DetectC, _DetectD>('absorb_tinylid_detect'),
        _free = lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
            'tinyasr_free'),
        _freeString =
            lib.lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>(
                'absorb_tinyasr_free_string');

  static const _textBytes = 512;

  void close() {
    if (_model != nullptr) _free(_model);
    _model = nullptr;
    _modelPath = null;
  }

  String run(Map<String, Object?> r) => using((arena) {
        final err = arena<Uint8>(_textBytes).cast<Utf8>();
        final path = r['pack'] as String;
        if (path != _modelPath) {
          close();
          _model = _openModel(path.toNativeUtf8(allocator: arena),
              (r['vad'] as String).toNativeUtf8(allocator: arena), err, _textBytes);
          if (_model == nullptr) throw err.toDartString();
          _modelPath = path;
        }
        final (pcm, n) = _pcm(r['wav'] as String, arena);
        final out = _run(_model, (r['lang'] as String).toNativeUtf8(allocator: arena), pcm, n,
            err, _textBytes);
        if (out == nullptr) throw err.toDartString();
        final json = out.toDartString();
        _freeString(out);
        return json;
      });

  (String, double) detect(Map<String, Object?> r) => using((arena) {
        final lang = arena<Uint8>(_textBytes).cast<Utf8>();
        final (pcm, n) = _pcm(r['wav'] as String, arena);
        final p = _detect(
            (r['lid'] as String).toNativeUtf8(allocator: arena),
            (r['vad'] as String).toNativeUtf8(allocator: arena),
            pcm,
            n,
            (r['candidates'] as String).toNativeUtf8(allocator: arena),
            lang,
            _textBytes);
        return (p < 0 ? '' : lang.toDartString(), p);
      });

  /// The samples of a 16-bit mono WAV, as the floats the library takes.
  static (Pointer<Float>, int) _pcm(String path, Arena arena) {
    final bytes = File(path).readAsBytesSync();
    final data = ByteData.sublistView(bytes);
    // Walk the chunks to "data"; not every writer uses a bare 44-byte header.
    var at = 12;
    while (at + 8 <= bytes.length &&
        String.fromCharCodes(bytes, at, at + 4) != 'data') {
      at += 8 + data.getUint32(at + 4, Endian.little);
    }
    if (at + 8 > bytes.length) throw 'no audio in $path';
    final length = data.getUint32(at + 4, Endian.little).clamp(0, bytes.length - at - 8);
    final n = length ~/ 2;
    final samples = Int16List.sublistView(
        Uint8List.fromList(Uint8List.sublistView(bytes, at + 8, at + 8 + n * 2)));
    final pcm = arena<Float>(n == 0 ? 1 : n);
    final floats = pcm.asTypedList(n);
    for (var i = 0; i < n; i++) {
      floats[i] = samples[i] / 32768.0;
    }
    return (pcm, n);
  }
}
