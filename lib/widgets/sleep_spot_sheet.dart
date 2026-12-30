import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../providers/library_provider.dart';
import '../services/audio_player_service.dart';
import '../services/chromecast_service.dart';
import '../services/download_service.dart';
import '../services/playback_history_service.dart';
import '../services/progress_sync_service.dart';
import '../services/sleep_spot_finder.dart';
import '../services/sleep_spot_jumps.dart';
import '../services/sleep_spot_sources.dart';
import '../services/transcript_line_store.dart';
import '../services/transcription_service.dart';
import '../services/watch_sleep.dart';
import 'absorbing_shared.dart';
import 'overlay_toast.dart';
import 'play_from_position.dart';

/// "Where did I fall asleep?" - finds the spot to go back to after dozing
/// off. Lists the recent stretches of listening with the last sign of the
/// listener in each, offers points across the untouched part to listen in at
/// without leaving the sheet, takes a clock time, and shows the transcript.
/// [session] opens it on the listening session that started then.
void showSleepSpotSheet(
  BuildContext context, {
  required String itemId,
  String? episodeId,
  Color? accent,
  AudioPlayerService? player,
  DateTime? session,
}) {
  final resolvedPlayer = player ?? AudioPlayerService();
  final theme = Theme.of(context);
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      minChildSize: 0.05,
      snap: true,
      maxChildSize: 0.95,
      builder: (_, scrollController) => _SleepSpotBody(
        itemId: itemId,
        episodeId: episodeId,
        accent: accent ?? theme.colorScheme.primary,
        player: resolvedPlayer,
        session: session,
        scrollController: scrollController,
      ),
    ),
  );
}

class _SleepSpotBody extends StatefulWidget {
  final String itemId;
  final String? episodeId;
  final Color accent;
  final AudioPlayerService player;

  /// Start of the listening session to open on, instead of the likeliest.
  final DateTime? session;
  final ScrollController scrollController;

  const _SleepSpotBody({
    required this.itemId,
    this.episodeId,
    required this.accent,
    required this.player,
    this.session,
    required this.scrollController,
  });

  @override
  State<_SleepSpotBody> createState() => _SleepSpotBodyState();
}

class _SleepSpotBodyState extends State<_SleepSpotBody>
    with WidgetsBindingObserver {
  // How much text to show around the spot, and how much more Earlier and
  // Later add. Transcription goes in 30 second windows.
  static const _textBefore = 120.0;
  static const _textAfter = 480.0;
  static const _textStep = 180.0;
  static const _window = 30.0;

  // Sessions listed before "Show earlier".
  static const _sessionsShown = 4;

  final _listenCardKey = GlobalKey();

  SleepSpotFinder? _finder;
  List<ListeningSession> _sessions = const [];
  ListeningSession? _selected;
  WatchSleepAccess _watch = WatchSleepAccess.unavailable;
  WatchSleepData _watchData = const WatchSleepData();
  bool _watchLoading = false;
  bool _showAllNights = false;
  static const _nightsShown = 5;
  // They tapped a session; don't pick another one for them.
  bool _picked = false;
  Map<ListeningSession, WatchVerdict> _verdicts = const {};
  // Jumps made from here, on this and earlier visits, and this visit's.
  List<SleepSpotJump> _jumps = [];
  DateTime? _jumpedAt;
  // All listening of the past month, in this and every other book, and the
  // watch's nights with what was playing.
  List<Listening> _heard = const [];
  List<SleepNight> _nights = const [];
  // Sessions here that only the server knows have timelines of their own.
  Map<ListeningSession, SleepSpotFinder> _ownFinder = const {};
  bool _serverMissing = false;
  bool _showAllSessions = false;
  bool _showShortPlays = false;
  SleepSpot? _clockSpot;
  TimeOfDay? _pickedTime;
  bool _pickedTimeMissing = false;
  double _speed = 1.0;
  bool _speedAdjusted = true;

  // The text section: the spot it is centred on and the stretch shown.
  SleepSpot? _textSpot;
  double _textFrom = 0;
  double _textTo = 0;
  List<TranscriptLine> _lines = const [];
  bool _transcribing = false;
  double _transcribed = 0;
  bool _disposed = false;
  // Stretches already tried this visit. Music and silence never fill in, so
  // without this they would be offered for transcribing forever.
  final List<(double, double)> _tried = [];

  // Listening in: the spot being tried, and where the book was before the
  // first try, to go back to.
  double? _listeningFrom;
  double? _origin;
  bool _originPlaying = false;
  bool _loadingBook = false;

  bool get _isActive =>
      widget.player.currentItemId == widget.itemId &&
      widget.player.currentEpisodeId == widget.episodeId;

  bool get _isCasting {
    final cast = ChromecastService();
    return cast.isCasting &&
        cast.castingItemId == widget.itemId &&
        cast.castingEpisodeId == widget.episodeId;
  }

  double get _livePosition =>
      (_isCasting ? ChromecastService().castPosition : widget.player.position)
          .inMilliseconds /
      1000.0;

  String get _key =>
      widget.episodeId != null ? '${widget.itemId}-${widget.episodeId}' : widget.itemId;

  double get _displaySpeed => _speedAdjusted ? _speed : 1.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back from the watch's app or Health Connect: see what has arrived.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _finder != null) _refreshWatch();
  }

  Future<void> _load() async {
    final history = (await PlaybackHistoryService().getHistory(widget.itemId))
        .where((e) => e.episodeId == widget.episodeId)
        .toList();
    final saved = await PlayerSettings.getBookSpeed(widget.itemId);
    final speed = _isActive
        ? widget.player.speed
        : (saved ?? await PlayerSettings.getDefaultSpeed());
    final adjusted = await PlayerSettings.getSpeedAdjustedTime();
    final finder = SleepSpotFinder(
      history,
      speed: speed,
      livePosition: _isActive || _isCasting ? _livePosition : null,
      livePlaying: _isCasting
          ? ChromecastService().isPlaying
          : _isActive && widget.player.isPlaying,
    );
    final jumps = await SleepSpotJumps.load(_key);
    final sessions = finder.sessions(within: SleepSpotSources.reach, jumps: jumps);
    final watch = await WatchSleep.access();
    final data = await _readWatch(watch);
    if (!mounted) return;
    setState(() {
      _watch = watch;
      _watchData = data;
      _jumps = jumps;
      _finder = finder;
      _speed = speed;
      _speedAdjusted = adjusted;
      _sessions = sessions;
      _ownFinder = const {};
      _verdicts = _verdictsFor(data);
      _selected = _asked() ?? _likely();
      if (_asked() != null) _picked = true;
    });
    final start = _selected;
    if (start != null) await _showTextForSession(start);
    if (mounted) await _loadHeard();
  }

  ListeningSession? _asked() =>
      _sessions.where((s) => s.start == widget.session).firstOrNull;

  ListeningSession? _likely() => SleepSpotFinder.likelySleepSession(
      _sessions, _verdicts, _jumps.lastOrNull);

  SleepSpotFinder _finderOf(ListeningSession s) => _ownFinder[s] ?? _finder!;

  /// Everything else heard, for the nights, then again with what the server
  /// adds. Comes last since the server may keep us waiting.
  Future<void> _loadHeard() async {
    final api = context.read<AuthProvider?>()?.apiService;
    final heard = await SleepSpotSources.all(const []);
    if (!mounted) return;
    setState(() {
      _heard = heard;
      _nights = SleepSpotSources.nights(_watchData, heard);
    });
    final server = await SleepSpotSources.fetch(api);
    final all = server == null ? heard : await SleepSpotSources.all(server);
    if (!mounted) return;
    final before = _selected;
    setState(() {
      _serverMissing = server == null;
      _heard = all;
      _nights = SleepSpotSources.nights(_watchData, all);
      _ownFinder = {
        for (final h in all)
          if (h.session.serverApp != null &&
              h.isOf(widget.itemId, widget.episodeId))
            h.session: h.finder,
      };
      _sessions = [
        for (final s in _sessions)
          if (s.serverApp == null) s,
        ..._ownFinder.keys,
      ]..sort((a, b) => b.end.compareTo(a.end));
      _verdicts = _verdictsFor(_watchData);
      // Leave what they picked or are listening to alone.
      if (!_picked && _listeningFrom == null) {
        final asked = _asked();
        _picked = asked != null;
        _selected = asked ?? _likely();
      }
    });
    final now = _selected;
    if (now != null && !identical(now, before)) await _showTextForSession(now);
  }

  String _titleOf(Listening h, AppLocalizations l) {
    final key = h.episodeId == null ? h.itemId : '${h.itemId}-${h.episodeId}';
    final cached = context.read<LibraryProvider?>()?.absorbingItemCache[h.itemId];
    final meta = (cached?['media'] as Map<String, dynamic>?)?['metadata'];
    return h.title ??
        DownloadService().getInfo(key).title ??
        (meta is Map ? meta['title'] as String? : null) ??
        (h.isOf(widget.itemId, widget.episodeId)
            ? l.sleepSpotThisBook
            : l.sleepSpotOtherUnknown);
  }

  /// Look into [h]: here when it is this book, else in a sheet of its own.
  void _open(Listening h) {
    if (h.isOf(widget.itemId, widget.episodeId)) {
      final here =
          _sessions.where((s) => s.start == h.session.start).firstOrNull;
      if (here != null) _select(here);
      return;
    }
    final nav = Navigator.of(context);
    nav.pop();
    showSleepSpotSheet(nav.context,
        itemId: h.itemId,
        episodeId: h.episodeId,
        accent: widget.accent,
        player: widget.player,
        session: h.session.start);
  }

  static Future<WatchSleepData> _readWatch(WatchSleepAccess access) async {
    if (access != WatchSleepAccess.granted) return const WatchSleepData();
    final now = DateTime.now();
    return WatchSleep.read(
        now.subtract(SleepSpotSources.reach), now.add(const Duration(hours: 1)));
  }

  Map<ListeningSession, WatchVerdict> _verdictsFor(WatchSleepData data) => {
        for (final s in _sessions)
          if (_finderOf(s).watchVerdict(s, data.asleep) case final v?) s: v,
      };

  Future<void> _refreshWatch() async {
    if (_watchLoading) return;
    setState(() => _watchLoading = true);
    final watch = await WatchSleep.access();
    final data = await _readWatch(watch);
    if (!mounted) return;
    final before = _selected;
    setState(() {
      _watchLoading = false;
      _watch = watch;
      _watchData = data;
      _nights = SleepSpotSources.nights(data, _heard);
      _verdicts = _verdictsFor(data);
      if (!_picked && _listeningFrom == null) _selected = _likely();
    });
    final now = _selected;
    if (now != null && !identical(now, before)) await _showTextForSession(now);
  }

  Future<void> _connectWatch() async {
    final l = AppLocalizations.of(context)!;
    final access = await WatchSleep.request();
    if (!mounted) return;
    if (access != WatchSleepAccess.granted) {
      showOverlayToast(context, l.watchSleepDenied, icon: Icons.watch_rounded);
      return;
    }
    await _load();
  }

  /// The text around where they dozed off if the watch knows, reaching
  /// further back since what they remember came before it; else from the last
  /// sign of them on.
  Future<void> _showTextForSession(ListeningSession s) async {
    final onset = _verdicts[s]?.onset;
    if (onset == null) return _showTextFor(s.spot);
    _textSpot = onset;
    _textFrom = (onset.positionSeconds - _textAfter).clamp(0.0, double.infinity);
    _textTo = onset.positionSeconds + _textBefore;
    await _refreshLines();
  }

  Future<void> _select(ListeningSession s) async {
    setState(() {
      _selected = s;
      _picked = true;
    });
    // Its times are what was wanted, and they may be below the edge.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final card = _listenCardKey.currentContext;
      if (card == null) return;
      Scrollable.ensureVisible(card,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
    });
    await _showTextForSession(s);
  }

  String _clock(DateTime t) {
    final use24 = MediaQuery.of(context).alwaysUse24HourFormat;
    return MaterialLocalizations.of(context)
        .formatTimeOfDay(TimeOfDay.fromDateTime(t), alwaysUse24HourFormat: use24);
  }

  String _pos(double seconds) => fmtTime(seconds / _displaySpeed);

  /// A place in the book, written so that it can't be taken for a time of
  /// day: those two sit side by side all over this sheet.
  String _into(double seconds) {
    final minutes = seconds / _displaySpeed ~/ 60;
    return minutes < 60 ? '${minutes}m' : '${minutes ~/ 60}h ${minutes % 60}m';
  }

  Future<void> _seek(double seconds) {
    final to = Duration(milliseconds: (seconds * 1000).round());
    return _isCasting ? ChromecastService().seekTo(to) : widget.player.seekTo(to);
  }

  /// Play from [seconds] with the sheet left open, so the next point is one
  /// tap away. In the morning the book often isn't loaded any more; load it.
  Future<void> _listen(double seconds) async {
    if (_loadingBook) return;
    final l = AppLocalizations.of(context)!;
    if (_listeningFrom == null) {
      _origin = _isActive || _isCasting
          ? _livePosition
          : await _savedPosition();
      _originPlaying = _isCasting
          ? ChromecastService().isPlaying
          : _isActive && widget.player.isPlaying;
    }
    if (!mounted) return;
    setState(() => _listeningFrom = seconds);
    await _rememberJump(seconds);
    if (!mounted) return;
    if (_isCasting) {
      await _seek(seconds);
      if (!ChromecastService().isPlaying) await ChromecastService().play();
    } else if (_isActive) {
      await _seek(seconds);
      if (!widget.player.isPlaying) await widget.player.play(fromUi: true);
    } else {
      setState(() => _loadingBook = true);
      var ok = false;
      try {
        ok = await playFromPosition(context, widget.player,
            itemId: widget.itemId,
            episodeId: widget.episodeId,
            positionSeconds: seconds);
      } catch (e) {
        debugPrint('[SleepSpot] could not play from here: $e');
      }
      if (!mounted) return;
      setState(() => _loadingBook = false);
      if (!ok) {
        setState(() => _listeningFrom = null);
        await _forgetJump();
        if (!mounted) return;
        showOverlayToast(context, l.sleepSpotCantPlay,
            icon: Icons.error_outline_rounded);
      }
    }
  }

  /// Write down this visit's jump, so the next visit still knows the night it
  /// was about and where the book was before.
  Future<void> _rememberJump(double to) async {
    final mine = _jumps.indexWhere((j) => j.at == _jumpedAt);
    if (mine >= 0) {
      _jumps[mine] = _jumps[mine].copyWith(to: to, undone: false);
    } else {
      final now = DateTime.now();
      final night = _selected?.start ?? now;
      final earlier = _jumps.where((j) => j.night == night && !j.undone).lastOrNull;
      _jumpedAt = DateTime.fromMillisecondsSinceEpoch(now.millisecondsSinceEpoch);
      _jumps.add(SleepSpotJump(
          at: _jumpedAt!, night: night, from: earlier?.from ?? _origin, to: to));
    }
    await SleepSpotJumps.save(_key, _jumps);
  }

  Future<void> _forgetJump() async {
    final mine = _jumps.indexWhere((j) => j.at == _jumpedAt);
    if (mine >= 0) _jumps[mine] = _jumps[mine].copyWith(undone: true);
    await SleepSpotJumps.save(_key, _jumps);
  }

  /// An earlier visit's jump that still stands.
  SleepSpotJump? get _standingJump {
    final j = _jumps.where((j) => j.at != _jumpedAt && !j.undone).lastOrNull;
    if (j == null || j.from == null) return null;
    return DateTime.now().difference(j.at) < const Duration(days: 7) ? j : null;
  }

  /// Take an earlier visit's jump back: on from where the book was before it.
  Future<void> _return(SleepSpotJump jump) async {
    await _listen(jump.from!);
    if (!mounted || _listeningFrom == null) return;
    // Nothing left to come back from, whichever visit it was.
    setState(() {
      _jumps = [
        for (final j in _jumps) j.night == jump.night ? j.copyWith(undone: true) : j,
      ];
      _listeningFrom = null;
    });
    await SleepSpotJumps.save(_key, _jumps);
  }

  Future<void> _goBack() async {
    final origin = _origin;
    setState(() => _listeningFrom = null);
    await _forgetJump();
    // The queue may have moved on to something else; leave that alone.
    if (origin == null || !(_isActive || _isCasting)) return;
    // Seek first: pausing is what saves the position, here and on the server.
    await _seek(origin);
    if (_originPlaying) return;
    if (_isCasting) {
      await ChromecastService().pause();
    } else {
      await widget.player.pause();
    }
  }

  /// Where the book was left when it isn't loaded: on this phone or on
  /// another device, whichever is newer. Null when it has no progress.
  Future<double?> _savedPosition() async {
    final server = context.read<LibraryProvider>().getProgressData(_key);
    final local = await ProgressSyncService().getLocal(_key);
    int at(Object? v) => (v as num?)?.toInt() ?? 0;
    final newest = local == null ||
            (server != null && at(server['lastUpdate']) > at(local['timestamp']))
        ? server
        : local;
    return (newest?['currentTime'] as num?)?.toDouble();
  }

  Future<void> _pickTime() async {
    final initial = _pickedTime ??
        TimeOfDay.fromDateTime(_selected?.spot.at ?? DateTime.now());
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked == null || !mounted) return;
    // This phone's history first, then what only the server knows.
    final spot = [_finder!, ..._ownFinder.values]
        .map((f) => f.spotAtClockTime(picked.hour, picked.minute,
            near: _selected?.end))
        .nonNulls
        .firstOrNull;
    setState(() {
      _pickedTime = picked;
      _clockSpot = spot;
      _pickedTimeMissing = spot == null;
    });
    if (spot != null) await _showTextFor(spot);
  }

  Future<void> _showTextFor(SleepSpot spot) async {
    _textSpot = spot;
    _textFrom = (spot.positionSeconds - _textBefore).clamp(0.0, double.infinity);
    _textTo = spot.positionSeconds + _textAfter;
    await _refreshLines();
  }

  Future<void> _refreshLines() async {
    await TranscriptLineStore.instance.hydrate(_key);
    if (!mounted) return;
    setState(() {
      _lines = TranscriptLineStore.instance.between(_key, _textFrom, _textTo);
    });
  }

  Future<void> _extend({required bool earlier}) async {
    setState(() {
      if (earlier) {
        _textFrom = (_textFrom - _textStep).clamp(0.0, double.infinity);
      } else {
        _textTo += _textStep;
      }
    });
    await _refreshLines();
  }

  /// Where the first untranscribed part of [from]..[to] starts, or null.
  double? _nextGap(double from, double to) {
    var at = from;
    while (at < to - 2) {
      final covered = TranscriptLineStore.instance.coveredUntil(_key, at);
      final tried = _tried.where((t) => t.$1 <= at + 0.5 && t.$2 > at + 0.5).firstOrNull;
      if (covered > at + 1) {
        at = covered;
      } else if (tried != null) {
        at = tried.$2;
      } else {
        return at;
      }
    }
    return null;
  }

  Future<void> _transcribe() async {
    final l = AppLocalizations.of(context)!;
    final svc = TranscriptionService.instance;
    if (!await svc.canTranscribeNow(feature: TranscriptionFeature.bookmarks)) {
      if (mounted) showOverlayToast(context, l.transcriptionDisabledHint);
      return;
    }
    if (!mounted) return;
    setState(() {
      _transcribing = true;
      _transcribed = 0;
    });
    final length = await svc.bookDurationSeconds(_key);
    // On from the spot first, since that is what matters most, then the lead
    // up to it.
    final centre = ((_textSpot?.positionSeconds ?? _textFrom) - 5)
        .clamp(_textFrom, _textTo);
    final parts = [(centre, _textTo), (_textFrom, centre)];
    String? error;
    outer:
    for (final (from, until) in parts) {
      final to = length == null ? until : until.clamp(0.0, length);
      while (true) {
        final at = _nextGap(from, to);
        if (at == null) break;
        // Stop where something is transcribed already.
        final next = TranscriptLineStore.instance.nextLineAfter(_key, at);
        final meets = next != null && next < at + _window;
        final window = meets ? (next - at).clamp(0.6, _window) : _window;
        var end = at + window;
        try {
          final words = await svc.transcribeWindowSegments(
            itemId: _key,
            startSeconds: at,
            windowSeconds: window,
            feature: TranscriptionFeature.bookmarks,
            endAtPause: !meets,
          );
          end = at + svc.nextWindowOffset.clamp(1.0, _window);
          await TranscriptLineStore.instance
              .addLines(_key, transcriptLinesFromWords(words, at));
        } on TranscriptionException catch (e) {
          // Music or silence has nothing to show; carry on past it.
          if (e.kind != TranscriptionError.empty) {
            error = _errorText(l, e.kind);
            break outer;
          }
        } catch (_) {
          error = l.transcriptionFailedMsg;
          break outer;
        }
        if (_disposed) return;
        _tried.add((at, end));
        _transcribed += end - at;
        await _refreshLines();
      }
    }
    if (!mounted) return;
    setState(() => _transcribing = false);
    if (error != null) showOverlayToast(context, error);
  }

  String _errorText(AppLocalizations l, TranscriptionError kind) {
    switch (kind) {
      case TranscriptionError.disabled:
        return l.transcriptionDisabledHint;
      case TranscriptionError.modelMissing:
        return l.transcriptionNoModelDownloaded;
      case TranscriptionError.notDownloaded:
        return l.transcriptionNotDownloadedBook;
      case TranscriptionError.noMetadata:
        return l.transcriptionNoMetadataMsg;
      case TranscriptionError.busy:
        return l.transcriptionBusyMsg;
      case TranscriptionError.empty:
        return l.transcriptionEmptyMsg;
      case TranscriptionError.extractFailed:
      case TranscriptionError.transcribeFailed:
        return l.transcriptionFailedMsg;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final finder = _finder;
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).bottomSheetTheme.backgroundColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: widget.accent.withValues(alpha: 0.2), width: 1)),
      ),
      child: finder == null
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : Column(children: [
              Expanded(child: ListView(
              controller: widget.scrollController,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
              children: [
                Center(
                  child: Container(
                    margin: const EdgeInsets.symmetric(vertical: 12),
                    width: 40, height: 4,
                    decoration: BoxDecoration(
                      color: cs.onSurface.withValues(alpha: 0.24),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Text(l.sleepSpotTitle,
                    textAlign: TextAlign.center,
                    style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Text(l.sleepSpotIntro,
                    textAlign: TextAlign.center,
                    style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                const SizedBox(height: 16),
                if (_watch == WatchSleepAccess.denied) ...[
                  Card(
                    margin: EdgeInsets.zero,
                    child: ListTile(
                      leading: Icon(Icons.watch_rounded, color: widget.accent),
                      title: Text(l.watchSleepTitle),
                      subtitle: Text(l.watchSleepSubtitle),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _connectWatch,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (_standingJump case final jump?) ...[
                  _jumpCard(l, cs, tt, jump),
                  const SizedBox(height: 12),
                ],
                _sessionsCard(l, cs, tt),
                if (_selected != null) ...[
                  const SizedBox(height: 12),
                  KeyedSubtree(
                      key: _listenCardKey, child: _listenCard(l, cs, tt, _selected!)),
                ],
                if (_watch == WatchSleepAccess.granted) ...[
                  const SizedBox(height: 12),
                  _watchCard(l, cs, tt),
                ],
                const SizedBox(height: 12),
                _clockCard(l, cs, tt),
                const SizedBox(height: 20),
                ..._textSection(l, cs, tt),
              ],
              )),
              if (_listeningFrom != null) _listenBar(l, cs, tt),
            ]),
    );
  }

  Widget _card(ColorScheme cs, List<Widget> children) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: widget.accent.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: widget.accent.withValues(alpha: 0.15)),
        ),
        // Taps show on this rather than under the card's colour.
        child: Material(
          type: MaterialType.transparency,
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: children),
        ),
      );

  Widget _cardTitle(IconData icon, String text, TextTheme tt) => Row(children: [
        Icon(icon, size: 18, color: widget.accent),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text,
              style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
        ),
      ]);

  Widget _jumpCard(
          AppLocalizations l, ColorScheme cs, TextTheme tt, SleepSpotJump jump) =>
      _card(cs, [
        _cardTitle(Icons.undo_rounded, l.sleepSpotJumped(_into(jump.from!)), tt),
        const SizedBox(height: 4),
        Text(
            l.sleepSpotJumpedHint(
                '${dateLabel(jump.at, l)} ${_clock(jump.at)}', _into(jump.to)),
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        TextButton(
          onPressed: _loadingBook ? null : () => _return(jump),
          child: Text(l.sleepSpotReturn(_into(jump.from!))),
        ),
      ]);

  /// What has arrived from the watch, whether or not it fits any listening:
  /// otherwise there is no telling a missing night from a broken connection.
  Widget _watchCard(AppLocalizations l, ColorScheme cs, TextTheme tt) {
    final small = tt.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    final nights = _watchData.nights;
    final error = _watchData.error;
    final about = _aboutSelected(l);
    return _card(cs, [
      Row(children: [
        Expanded(child: _cardTitle(Icons.watch_rounded, l.watchSleepTitle, tt)),
        SizedBox.square(
          dimension: 40,
          child: _watchLoading
              ? const Padding(
                  padding: EdgeInsets.all(11),
                  child: CircularProgressIndicator(strokeWidth: 2))
              : IconButton(
                  onPressed: _refreshWatch,
                  tooltip: l.watchSleepRefresh,
                  icon: const Icon(Icons.refresh_rounded, size: 20)),
        ),
      ]),
      if (error != null)
        Text(l.watchSleepError(error), style: small?.copyWith(color: cs.error))
      else if (nights.isEmpty)
        Text(l.watchSleepEmpty, style: small)
      else
        ...[
          Text(l.watchSleepHint(nights.first.app), style: small),
          for (final n in _showAllNights ? _nights : _nights.take(_nightsShown))
            _nightTile(l, cs, tt, n),
        ],
      if (_serverMissing) Text(l.sleepSpotServerMissing, style: small),
      if (about != null) ...[
        const SizedBox(height: 4),
        Text(about, style: small),
      ],
      Wrap(spacing: 4, children: [
        if (!_showAllNights && _nights.length > _nightsShown)
          TextButton(
            onPressed: () => setState(() => _showAllNights = true),
            child: Text(l.watchSleepAll(_nights.length)),
          ),
        TextButton(
          onPressed: WatchSleep.openHealthConnect,
          child: Text(l.watchSleepOpen),
        ),
      ]),
    ]);
  }

  Widget _nightTile(
      AppLocalizations l, ColorScheme cs, TextTheme tt, SleepNight n) {
    final small = tt.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    final h = n.listening;
    final onset = n.onset;
    // Known by the morning it ended on, like in the watch's app.
    return ListTile(
      contentPadding: EdgeInsets.zero,
      enabled: h != null,
      onTap: h == null ? null : () => _open(h),
      title: Text(
          '${dateLabel(n.to, l)} ${_clock(n.from)}–${_clock(n.to)}',
          style: tt.bodyMedium),
      subtitle: Text(
          h == null
              ? l.watchNightNothing
              : onset != null
                  ? l.watchNightAsleep(_titleOf(h, l), _clock(onset.at))
                  : l.watchNightStopped(_titleOf(h, l), _clock(h.session.end)),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: onset != null ? small?.copyWith(color: widget.accent) : small),
      trailing: h == null ? null : const Icon(Icons.chevron_right_rounded),
    );
  }

  /// Why the watch has nothing to say about the session picked. Null when it
  /// has, or when it has nothing at all.
  String? _aboutSelected(AppLocalizations l) {
    final s = _selected;
    if (s == null || _verdicts[s] != null || _watchData.nights.isEmpty) return null;
    final after = _watchData.asleep
        .where((a) =>
            a.to.difference(a.from) >= const Duration(minutes: 5) &&
            !a.from.isBefore(s.end) &&
            a.from.difference(s.end) < const Duration(hours: 4))
        .firstOrNull;
    if (after != null) return l.watchSleepAfter(_clock(after.from));
    return _watchData.nights.first.to.isAfter(s.end)
        ? l.watchSleepNone
        : l.watchSleepNotYet;
  }

  Widget _sessionsCard(AppLocalizations l, ColorScheme cs, TextTheme tt) {
    // Short plays (a press in the night, a fumble) stay out of the way
    // unless asked for.
    final shortCount = _sessions.where((s) => s.isShort).length;
    final visible = [
      for (final s in _sessions)
        if (_showShortPlays || !s.isShort) s,
    ];
    final selected = _selected;
    // The one picked for you stays in view however far down it is.
    final shown = [
      for (final (i, s) in visible.indexed)
        if (_showAllSessions || i < _sessionsShown || identical(s, selected)) s,
    ];
    return _card(cs, [
      _cardTitle(Icons.history_rounded, l.sleepSpotSessionsTitle, tt),
      const SizedBox(height: 4),
      if (_sessions.isEmpty)
        Text(l.sleepSpotNoAwake,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant))
      else if (shortCount == _sessions.length)
        Text(l.sleepSpotOnlyShort,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
      const SizedBox(height: 6),
      for (final s in shown) _sessionTile(l, cs, tt, s, identical(s, selected)),
      Wrap(spacing: 4, children: [
        if (!_showAllSessions && visible.length > shown.length)
          TextButton.icon(
            onPressed: () => setState(() => _showAllSessions = true),
            icon: const Icon(Icons.expand_more_rounded),
            label: Text(l.sleepSpotShowEarlier),
          ),
        if (shortCount > 0)
          TextButton.icon(
            onPressed: () => setState(() => _showShortPlays = !_showShortPlays),
            icon: Icon(_showShortPlays
                ? Icons.visibility_off_outlined
                : Icons.touch_app_outlined),
            label: Text(_showShortPlays
                ? l.sleepSpotHideShort
                : l.sleepSpotShowShort(shortCount)),
          ),
      ]),
    ]);
  }

  Widget _listenCard(
      AppLocalizations l, ColorScheme cs, TextTheme tt, ListeningSession s) {
    final points = _finderOf(s).checkpoints(s);
    Widget chip(String label, SleepSpot p) => ChoiceChip(
          label: Text(label),
          selected: _listeningFrom == p.positionSeconds,
          selectedColor: widget.accent.withValues(alpha: 0.25),
          onSelected: (_) {
            _listen(p.positionSeconds);
            _showTextFor(p);
          },
        );
    // The watch's moment goes in among them, in its place.
    final onset = _verdicts[s]?.onset;
    final nextAfterOnset = onset == null
        ? null
        : points.where((p) => p.at.isAfter(onset.at)).firstOrNull;
    final onsetChip = onset == null
        ? null
        : ChoiceChip(
            avatar: Icon(Icons.watch_rounded, size: 18, color: widget.accent),
            label: Text(l.watchAsleepChip(_clock(onset.at))),
            showCheckmark: false,
            selected: _listeningFrom == onset.positionSeconds,
            selectedColor: widget.accent.withValues(alpha: 0.25),
            onSelected: (_) {
              _listen(onset.positionSeconds);
              _showTextForSession(s);
            },
          );
    return _card(cs, [
      _cardTitle(Icons.hearing_rounded, l.sleepSpotListenTitle, tt),
      const SizedBox(height: 4),
      Text(l.sleepSpotListenHint,
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
      const SizedBox(height: 8),
      Wrap(spacing: 8, children: [
        for (final p in points) ...[
          if (onset != null && identical(p, nextAfterOnset)) onsetChip!,
          chip(_clock(p.at), p),
        ],
        if (onset != null && nextAfterOnset == null) onsetChip!,
        chip('${l.sleepSpotEnd} ${_clock(s.end)}', SleepSpot(s.end, s.endPosition)),
      ]),
    ]);
  }

  Widget _listenBar(AppLocalizations l, ColorScheme cs, TextTheme tt) => SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5))),
          ),
          child: Row(children: [
            Expanded(
              child: Text(l.sleepSpotListening(_into(_listeningFrom!)),
                  style: tt.bodyMedium),
            ),
            if (_origin != null)
              TextButton(
                  onPressed: _loadingBook ? null : _goBack, child: Text(l.sleepSpotGoBack)),
            const SizedBox(width: 4),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              style: FilledButton.styleFrom(backgroundColor: widget.accent),
              child: Text(l.sleepSpotKeep),
            ),
          ]),
        ),
      );

  Widget _sessionTile(AppLocalizations l, ColorScheme cs, TextTheme tt,
      ListeningSession s, bool selected) {
    final small = tt.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    final verdict = _verdicts[s];
    final IconData icon;
    final String ended;
    if (s.stillPlaying) {
      icon = Icons.play_arrow_rounded;
      ended = l.sleepSpotSessionOngoing;
    } else if (s.endEvent == null || s.serverApp != null) {
      // Stopped without a pause on record: only the position says when.
      icon = Icons.stop_rounded;
      ended = l.sleepSpotSessionStopped(_into(s.endPosition));
    } else if (s.endedByJump) {
      icon = Icons.undo_rounded;
      ended = l.sleepSpotSessionJumped(_into(s.endPosition));
    } else if (s.endedBySleepTimer) {
      icon = Icons.bedtime_rounded;
      ended = l.sleepSpotSessionTimer(_into(s.endPosition));
    } else {
      icon = Icons.pause_rounded;
      ended = l.sleepSpotSessionPaused(_into(s.endPosition));
    }
    final from = verdict?.onset ?? s.spot;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _select(s),
      child: Ink(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: selected ? widget.accent.withValues(alpha: 0.14) : null,
          border: Border.all(
              color: selected
                  ? widget.accent.withValues(alpha: 0.6)
                  : cs.outlineVariant.withValues(alpha: 0.5)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(s.isShort ? Icons.touch_app_rounded : icon,
              size: 20,
              color: s.isShort ? cs.onSurfaceVariant : widget.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  '${dateLabel(s.start, l)} ${_clock(s.start)}–${_clock(s.end)} · ${fmtDur(s.played.inSeconds.toDouble())}',
                  style: tt.bodyMedium?.copyWith(
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500)),
              Text(
                  l.sleepSpotSessionLastSign(
                      _clock(s.spot.at), _into(s.spot.positionSeconds)),
                  style: small),
              Text(ended, style: small),
              if (verdict != null)
                Text(
                    verdict.onset == null
                        ? l.watchSleptThrough
                        : l.watchFellAsleep(_clock(verdict.onset!.at),
                            _into(verdict.onset!.positionSeconds)),
                    style: small?.copyWith(color: widget.accent)),
              if (s.serverApp case final app?)
                Text(
                    app.isEmpty
                        ? l.sleepSpotFromServer
                        : l.sleepSpotFromServerApp(app),
                    style: small),
              if (s.isShort) Text(l.sleepSpotSessionShort, style: small),
              if (s.fromMediaButton)
                Text(l.sleepSpotSessionFromButton, style: small),
              if (selected)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: FilledButton.icon(
                    onPressed: _loadingBook ? null : () => _listen(from.positionSeconds),
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: Text(verdict?.onset != null
                        ? l.sleepSpotListenOnset
                        : l.sleepSpotListenFrom(_clock(from.at))),
                    style: FilledButton.styleFrom(backgroundColor: widget.accent),
                  ),
                ),
            ]),
          ),
        ]),
      ),
      ),
    );
  }

  Widget _clockCard(AppLocalizations l, ColorScheme cs, TextTheme tt) {
    final spot = _clockSpot;
    final picked = _pickedTime;
    return _card(cs, [
      _cardTitle(Icons.schedule_rounded, l.sleepSpotClockTitle, tt),
      const SizedBox(height: 8),
      if (spot != null)
        Text(l.sleepSpotAtTime('${dateLabel(spot.at, l)} ${_clock(spot.at)}', _into(spot.positionSeconds)),
            style: tt.bodyMedium)
      else if (_pickedTimeMissing && picked != null)
        Text(
            l.sleepSpotNothingAtTime(
                MaterialLocalizations.of(context).formatTimeOfDay(picked,
                    alwaysUse24HourFormat:
                        MediaQuery.of(context).alwaysUse24HourFormat)),
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(
            onPressed: _pickTime,
            icon: const Icon(Icons.access_time_rounded, size: 18),
            label: Text(l.sleepSpotPickTime),
          ),
          if (spot != null)
            FilledButton.icon(
              onPressed: () => _listen(spot.positionSeconds),
              icon: const Icon(Icons.play_arrow_rounded, size: 18),
              label: Text(l.sleepSpotListenTitle),
              style: FilledButton.styleFrom(backgroundColor: widget.accent),
            ),
        ]),
      ),
    ]);
  }

  List<Widget> _textSection(AppLocalizations l, ColorScheme cs, TextTheme tt) {
    final spot = _textSpot;
    if (spot == null) return const [];
    final chosen = _selected;
    final finder = chosen == null ? _finder! : _finderOf(chosen);
    final missing = _nextGap(_textFrom, _textTo) != null;
    final out = <Widget>[
      _cardTitle(Icons.subtitles_rounded, l.sleepSpotTextTitle(_clock(spot.at)), tt),
      const SizedBox(height: 4),
      Text(l.sleepSpotTextHint,
          style: tt.bodySmall?.copyWith(
              color: cs.onSurfaceVariant, fontStyle: FontStyle.italic)),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: _textFrom <= 0 ? null : () => _extend(earlier: true),
          icon: const Icon(Icons.expand_less_rounded),
          label: Text(l.sleepSpotEarlier),
        ),
      ),
    ];
    if (_lines.isEmpty) {
      out.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(l.sleepSpotNoText,
            textAlign: TextAlign.center,
            style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
      ));
    }
    for (final line in _lines) {
      final at = finder.timeAtPosition(line.start, near: spot.at);
      final isSpot = spot.positionSeconds >= line.start &&
          spot.positionSeconds <= line.end + 1;
      out.add(InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _listen(line.start),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          decoration: isSpot
              ? BoxDecoration(
                  color: widget.accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                )
              : null,
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: 64,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(at != null ? _clock(at) : '',
                    style: tt.labelSmall?.copyWith(
                        color: widget.accent, fontWeight: FontWeight.w600)),
                Text(_pos(line.start),
                    style: tt.labelSmall?.copyWith(
                        color: cs.onSurface.withValues(alpha: 0.4))),
              ]),
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(line.text, style: tt.bodyMedium)),
          ]),
        ),
      ));
    }
    if (_transcribing) {
      out.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          const SizedBox.square(
              dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 10),
          Text(l.sleepSpotTranscribing(fmtDur(_transcribed)),
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        ]),
      ));
    } else if (missing) {
      out.add(Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Center(
          child: OutlinedButton.icon(
            onPressed: _transcribe,
            icon: const Icon(Icons.record_voice_over_rounded, size: 18),
            label: Text(l.sleepSpotTranscribe),
          ),
        ),
      ));
    }
    out.add(Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () => _extend(earlier: false),
        icon: const Icon(Icons.expand_more_rounded),
        label: Text(l.sleepSpotLater),
      ),
    ));
    return out;
  }
}
