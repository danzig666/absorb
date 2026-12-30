import 'package:flutter/material.dart';
import '../widgets/expressive.dart';
import 'package:url_launcher/url_launcher.dart';
import '../l10n/app_localizations.dart';
import '../services/player_settings.dart';
import '../services/transcription_service.dart';
import '../services/parakeet_engine.dart';
import '../services/sync_point_store.dart';
import '../services/tinyasr_engine.dart';
import '../services/transcript_line_store.dart';
import '../utils/whisper_language.dart';
import '../widgets/overlay_toast.dart';

/// Advanced > Bookmark transcription settings: opt-in toggle and on-device
/// Whisper model management (download / pick / delete). Everything here runs
/// locally - no audio or text ever leaves the device.
class TranscriptionSettingsScreen extends StatefulWidget {
  const TranscriptionSettingsScreen({super.key});

  @override
  State<TranscriptionSettingsScreen> createState() =>
      _TranscriptionSettingsScreenState();
}

class _TranscriptionSettingsScreenState
    extends State<TranscriptionSettingsScreen> {
  bool _loaded = false;
  bool _enabled = false;
  bool _syncReadingListening = false;
  final Map<TranscriptionModelSize, bool> _downloaded = {};
  TranscriptionModelSize? _downloading;
  String _engine = 'whisper';
  bool _parakeetDownloaded = false;
  bool _parakeetDownloading = false;
  double _progress = 0;
  final _tiny = TinyAsrEngine.instance;
  final Set<String> _tinyPacks = {};
  String? _tinyDownloading;
  String? _language;
  int _transcriptCacheBytes = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _enabled = await PlayerSettings.getTranscriptionEnabled();
    _syncReadingListening = await PlayerSettings.getSyncReadingListening();
    for (final s in TranscriptionModelSize.values) {
      _downloaded[s] = await TranscriptionService.instance.isModelDownloaded(s);
    }
    _engine = await TranscriptionService.instance.engine();
    _language = await PlayerSettings.getTranscriptionLanguage();
    for (final p in TinyAsrEngine.packs) {
      if (await _tiny.isDownloaded(p)) _tinyPacks.add(p.name);
    }
    _parakeetDownloaded = await ParakeetEngine.instance.isDownloaded();
    _transcriptCacheBytes = await TranscriptLineStore.instance.cacheBytes();
    if (mounted) setState(() => _loaded = true);
  }

  String _fmtBytes(int b) => b >= 1024 * 1024
      ? '${(b / (1024 * 1024)).toStringAsFixed(1)} MB'
      : '${(b / 1024).ceil()} KB';

  Future<void> _clearTranscriptCache() async {
    final l = AppLocalizations.of(context)!;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.lyricsClearCache),
        content: Text(l.lyricsClearCacheConfirm),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l.cancel)),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l.clearCache)),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await TranscriptLineStore.instance.clearAll();
    await SyncPointStore.instance.clearAll();
    if (!mounted) return;
    setState(() => _transcriptCacheBytes = 0);
    showOverlayToast(context, l.lyricsCacheCleared,
        icon: Icons.delete_outline_rounded);
  }

  Future<void> _setEnabled(bool v) async {
    setState(() => _enabled = v);
    await PlayerSettings.setTranscriptionEnabled(v);
  }

  Future<void> _download(TranscriptionModelSize size) async {
    final l = AppLocalizations.of(context)!;
    setState(() {
      _downloading = size;
      _progress = 0;
    });
    try {
      await TranscriptionService.instance.downloadModel(size, onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      });
      if (mounted) {
        setState(() {
          _downloaded[size] = true;
          _downloading = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _downloading = null);
        // Refresh in case a partial file was left behind.
        _downloaded[size] = await TranscriptionService.instance.isModelDownloaded(size);
        if (!mounted) return;
        showOverlayToast(context, l.transcriptionDownloadFailed,
            icon: Icons.error_outline_rounded);
      }
    }
  }

  // The one downloading was called off, which is no failure to report.
  bool _calledOff = false;

  void _cancelDownload() {
    _calledOff = true;
    TranscriptionService.instance.cancelActiveDownload();
    ParakeetEngine.instance.cancelActiveDownload();
    for (final p in TinyAsrEngine.packs) {
      if (p.name == _tinyDownloading) _tiny.cancelDownload(p);
    }
  }

  Future<void> _setEngine(String engine) async {
    setState(() => _engine = engine);
    await PlayerSettings.setTranscriptionEngine(engine);
    // Give the gigabyte back straight away rather than at the idle timeout.
    if (engine != 'parakeet') await ParakeetEngine.instance.unload();
    if (engine != 'tinyasr') await _tiny.unload();
  }

  Future<void> _downloadPack(TinyAsrPack pack) async {
    final l = AppLocalizations.of(context)!;
    setState(() {
      _calledOff = false;
      _tinyDownloading = pack.name;
      _progress = 0;
    });
    var ok = true;
    try {
      await _tiny.download(pack, onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      });
    } catch (e) {
      debugPrint('[TinyAsr] ${pack.name} download failed: $e');
      ok = await _tiny.isDownloaded(pack);
    }
    if (!mounted) return;
    setState(() {
      _tinyDownloading = null;
      if (ok) _tinyPacks.add(pack.name);
    });
    if (!ok && !_calledOff) {
      showOverlayToast(context, l.transcriptionDownloadFailed,
          icon: Icons.error_outline_rounded);
    }
  }

  Future<void> _pickLanguage() async {
    final l = AppLocalizations.of(context)!;
    final codes = [...TinyAsrEngine.languages]
      ..sort((a, b) => languageName(a).compareTo(languageName(b)));
    // '' stands for automatic; null is a dismissed dialog.
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(l.transcriptionLanguage),
        children: [
          for (final code in ['', ...codes])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, code),
              child: Text(
                code.isEmpty ? l.transcriptionLanguageAuto : languageName(code),
                style: TextStyle(
                    fontWeight:
                        code == (_language ?? '') ? FontWeight.w700 : null),
              ),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _language = picked.isEmpty ? null : picked);
    await PlayerSettings.setTranscriptionLanguage(_language);
  }

  List<Widget> _tinySection(ColorScheme cs, TextTheme tt, AppLocalizations l) {
    // What you have first, then your phone's language and English.
    final mine = Localizations.localeOf(context).languageCode;
    int rank(TinyAsrPack p) => _tinyPacks.contains(p.name)
        ? 0
        : p.languages.contains(mine) || p.languages.contains('en')
            ? 1
            : 2;
    final packs = [...TinyAsrEngine.packs]..sort((a, b) {
        final c = rank(a).compareTo(rank(b));
        return c != 0
            ? c
            : languageName(a.languages.first).compareTo(languageName(b.languages.first));
      });
    return [
      ListTile(
        title: Text(l.transcriptionLanguage),
        subtitle: Text(l.transcriptionLanguageHint,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        trailing: Text(
            _language == null ? l.transcriptionLanguageAuto : languageName(_language!),
            style: tt.bodyMedium?.copyWith(color: cs.primary)),
        onTap: _pickLanguage,
      ),
      _sectionTitle(l.transcriptionLanguagesSection, cs, tt),
      for (final p in packs)
        _downloadTile(
          title: p.languages.map(languageName).join(', '),
          subtitle: l.transcriptionPackSize((p.bytes / 1048576).ceil()),
          downloaded: _tinyPacks.contains(p.name),
          downloading: _tinyDownloading == p.name,
          onDownload: () => _downloadPack(p),
          onDelete: () async {
            await _tiny.delete(p);
            if (mounted) setState(() => _tinyPacks.remove(p.name));
          },
          cs: cs,
          tt: tt,
          l: l,
        ),
    ];
  }

  Widget _sectionTitle(String text, ColorScheme cs, TextTheme tt) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(text,
            style: tt.titleSmall?.copyWith(color: cs.onSurfaceVariant)),
      );

  Future<void> _downloadParakeet() async {
    final l = AppLocalizations.of(context)!;
    setState(() {
      _parakeetDownloading = true;
      _progress = 0;
    });
    try {
      await ParakeetEngine.instance.download(onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      });
      if (mounted) {
        setState(() {
          _parakeetDownloaded = true;
          _parakeetDownloading = false;
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _parakeetDownloading = false);
      _parakeetDownloaded = await ParakeetEngine.instance.isDownloaded();
      if (!mounted) return;
      showOverlayToast(context, l.transcriptionDownloadFailed,
          icon: Icons.error_outline_rounded);
    }
  }

  Future<void> _deleteParakeet() async {
    await ParakeetEngine.instance.delete();
    if (mounted) setState(() => _parakeetDownloaded = false);
  }

  Future<void> _delete(TranscriptionModelSize size) async {
    await TranscriptionService.instance.deleteModel(size);
    if (mounted) setState(() => _downloaded[size] = false);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final l = AppLocalizations.of(context)!;

    final anyDownloaded = switch (_engine) {
      'tinyasr' => true,
      'parakeet' => _parakeetDownloaded,
      _ => _downloaded.values.any((d) => d),
    };

    return Scaffold(
      appBar: AppBar(
        title: Text(l.transcriptionTitle),
      ),
      body: !_loaded
          ? const Center(child: AdaptiveSpinner())
          : ListView(
              children: [
                SwitchListTile(
                  title: Text(l.transcriptionEnable),
                  subtitle: Text(l.transcriptionEnableSubtitle,
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                  value: _enabled,
                  onChanged: _setEnabled,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.lock_outline_rounded, size: 18, color: cs.onSurfaceVariant),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                l.transcriptionDisclaimer,
                                style: tt.bodySmall
                                    ?.copyWith(color: cs.onSurfaceVariant, height: 1.4),
                              ),
                            ),
                          ],
                        ),
                        if (_engine == 'whisper') ...[
                        const SizedBox(height: 10),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.record_voice_over_rounded, size: 18, color: cs.onSurfaceVariant),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                l.transcriptionWhisperInfo,
                                style: tt.bodySmall
                                    ?.copyWith(color: cs.onSurfaceVariant, height: 1.4),
                              ),
                            ),
                          ],
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: () => launchUrl(
                                Uri.parse('https://openai.com/index/whisper/'),
                                mode: LaunchMode.externalApplication),
                            child: Text(l.transcriptionWhisperLearnMore),
                          ),
                        ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (_enabled && !anyDownloaded)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Text(
                      _engine == 'parakeet'
                          ? l.transcriptionParakeetNeedsModel
                          : l.transcriptionNeedModelHint,
                      style: tt.bodySmall?.copyWith(color: cs.error),
                    ),
                  ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Text(l.transcriptionEngineSection,
                      style: tt.titleSmall?.copyWith(color: cs.primary)),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: [
                      if (_tiny.isSupported)
                        ButtonSegment(
                            value: 'tinyasr',
                            label: Text(l.transcriptionEngineTiny)),
                      ButtonSegment(
                          value: 'parakeet',
                          label: Text(l.transcriptionEngineParakeet)),
                      ButtonSegment(
                          value: 'whisper',
                          label: Text(l.transcriptionEngineWhisper)),
                    ],
                    selected: {_engine},
                    onSelectionChanged: (sel) => _setEngine(sel.first),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Text(
                    switch (_engine) {
                      'tinyasr' => l.transcriptionTinyHint,
                      'parakeet' => l.transcriptionEngineHint,
                      _ => l.transcriptionWhisperHint,
                    },
                    style: tt.bodySmall
                        ?.copyWith(color: cs.onSurfaceVariant, height: 1.35),
                  ),
                ),
                if (_engine == 'tinyasr') ..._tinySection(cs, tt, l),
                if (_engine != 'tinyasr')
                  _sectionTitle(l.transcriptionModelSection, cs, tt),
                if (_engine == 'parakeet') _parakeetTile(cs, tt, l),
                if (_engine == 'whisper') ...[
                _modelTile(
                  size: TranscriptionModelSize.tiny,
                  label: l.transcriptionModelTiny,
                  desc: l.transcriptionModelTinyDesc,
                  cs: cs,
                  tt: tt,
                  l: l,
                ),
                _modelTile(
                  size: TranscriptionModelSize.base,
                  label: l.transcriptionModelBase,
                  desc: l.transcriptionModelBaseDesc,
                  cs: cs,
                  tt: tt,
                  l: l,
                ),
                _modelTile(
                  size: TranscriptionModelSize.small,
                  label: l.transcriptionModelSmall,
                  desc: l.transcriptionModelSmallDesc,
                  cs: cs,
                  tt: tt,
                  l: l,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Text(
                    l.transcriptionAutoHint,
                    style: tt.bodySmall
                        ?.copyWith(color: cs.onSurfaceVariant, height: 1.35),
                  ),
                ),
                ],
                const Divider(height: 24),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                  child: Text(l.lyricsDisplaySection,
                      style: tt.titleSmall?.copyWith(color: cs.onSurfaceVariant)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.battery_alert_rounded, size: 18, color: cs.onSurfaceVariant),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            l.lyricsBatteryInfo,
                            style: tt.bodySmall
                                ?.copyWith(color: cs.onSurfaceVariant, height: 1.4),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                SwitchListTile(
                  title: Text(l.syncReadingListening),
                  subtitle: Text(l.syncReadingListeningHint,
                      style: tt.bodySmall
                          ?.copyWith(color: cs.onSurfaceVariant, height: 1.35)),
                  value: _syncReadingListening,
                  onChanged: (v) async {
                    setState(() => _syncReadingListening = v);
                    await PlayerSettings.setSyncReadingListening(v);
                  },
                ),
                ListTile(
                  title: Text(l.lyricsClearCache),
                  subtitle: Text(
                      l.lyricsClearCacheHint(_fmtBytes(_transcriptCacheBytes)),
                      style: tt.bodySmall
                          ?.copyWith(color: cs.onSurfaceVariant, height: 1.35)),
                  trailing: TextButton.icon(
                    icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                    label: Text(l.clearCache),
                    onPressed: _transcriptCacheBytes > 0
                        ? _clearTranscriptCache
                        : null,
                  ),
                ),
              ],
            ),
    );
  }


  Widget _modelTile({
    required TranscriptionModelSize size,
    required String label,
    required String desc,
    required ColorScheme cs,
    required TextTheme tt,
    required AppLocalizations l,
  }) =>
      _downloadTile(
        title: label,
        subtitle: desc,
        downloaded: _downloaded[size] ?? false,
        downloading: _downloading == size,
        onDownload: () => _download(size),
        onDelete: () => _delete(size),
        cs: cs,
        tt: tt,
        l: l,
      );

  Widget _parakeetTile(ColorScheme cs, TextTheme tt, AppLocalizations l) =>
      _downloadTile(
        title: l.transcriptionModelParakeet,
        subtitle: l.transcriptionModelParakeetDesc,
        downloaded: _parakeetDownloaded,
        downloading: _parakeetDownloading,
        onDownload: _downloadParakeet,
        onDelete: _deleteParakeet,
        cs: cs,
        tt: tt,
        l: l,
      );

  /// A model that can be fetched, watched on its way down, and deleted.
  Widget _downloadTile({
    required String title,
    required String subtitle,
    required bool downloaded,
    required bool downloading,
    required VoidCallback onDownload,
    required VoidCallback onDelete,
    required ColorScheme cs,
    required TextTheme tt,
    required AppLocalizations l,
  }) {
    final busy =
        _downloading != null || _parakeetDownloading || _tinyDownloading != null;
    final Widget trailing;
    if (downloading) {
      trailing = Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(
              strokeWidth: 2.5, value: _progress > 0 ? _progress : null),
        ),
        const SizedBox(width: 4),
        IconButton(
          icon: const Icon(Icons.close_rounded),
          tooltip: l.cancel,
          onPressed: _cancelDownload,
        ),
      ]);
    } else if (downloaded) {
      trailing = Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.check_circle_rounded, color: cs.primary, size: 20),
        IconButton(
          icon: Icon(Icons.delete_outline_rounded, color: cs.onSurfaceVariant),
          tooltip: l.delete,
          onPressed: onDelete,
        ),
      ]);
    } else {
      trailing = TextButton.icon(
        icon: const Icon(Icons.download_rounded, size: 18),
        label: Text(l.transcriptionDownload),
        onPressed: busy ? null : onDownload,
      );
    }
    return ListTile(
      title: Text(title),
      subtitle: Text(subtitle,
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.35)),
      trailing: trailing,
    );
  }
}
