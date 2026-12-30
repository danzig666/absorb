import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';
import '../providers/auth_provider.dart';
import '../providers/library_provider.dart';
import '../services/audio_player_service.dart';
import '../services/chromecast_service.dart';

/// Load a book or episode that isn't in the player and play it from
/// [positionSeconds]. False when it couldn't be looked up or started.
Future<bool> playFromPosition(
  BuildContext context,
  AudioPlayerService player, {
  required String itemId,
  String? episodeId,
  required double positionSeconds,
}) async {
  // The player leaves its own audio alone while something is casting.
  if (ChromecastService().holdsCast) return false;
  final api = context.read<AuthProvider>().apiService;
  if (api == null) return false;
  final lib = context.read<LibraryProvider>();
  final fullItem = await api.getLibraryItem(itemId);
  if (fullItem == null) return false;
  final media = fullItem['media'] as Map<String, dynamic>? ?? {};
  final metadata = media['metadata'] as Map<String, dynamic>? ?? {};
  final title = metadata['title'] as String? ?? '';
  var author = metadata['authorName'] as String? ?? '';
  final coverUrl =
      lib.getCoverUrl(episodeId != null ? '$itemId-$episodeId' : itemId);
  var duration = (media['duration'] is num) ? (media['duration'] as num).toDouble() : 0.0;
  var chapters = (media['chapters'] as List<dynamic>?) ?? [];
  // A podcast spot belongs to one episode, so play that episode - its own
  // duration and chapters, not the show's.
  String? episodeTitle;
  if (episodeId != null) {
    final ep = ((media['episodes'] as List<dynamic>?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .where((e) => e['id'] == episodeId)
        .firstOrNull;
    if (ep == null) return false;
    episodeTitle = ep['title'] as String?;
    if (author.isEmpty) author = title; // the show stands in for the author
    duration = (ep['duration'] as num?)?.toDouble() ??
        ((ep['audioFile'] as Map<String, dynamic>?)?['duration'] as num?)?.toDouble() ??
        0.0;
    chapters = (ep['chapters'] as List<dynamic>?) ?? const [];
  }
  final error = await player.playItem(
    api: api, itemId: itemId,
    title: episodeTitle ?? title, author: author, coverUrl: coverUrl,
    totalDuration: duration, chapters: chapters,
    episodeId: episodeId, episodeTitle: episodeTitle,
    startTime: positionSeconds, forceStartTime: true,
    libraryId: fullItem['libraryId'] as String?,
  );
  return error == null;
}
