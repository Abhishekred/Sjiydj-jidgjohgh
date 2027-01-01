import 'dart:io';

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../core/admin/user_runtime_controls.dart';
import '../../core/di/injector.dart';
import '../../core/models/media_item.dart';
import '../../core/models/provider_info.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/playback/resume_store.dart';
import '../../core/playback/watch_history.dart';
import '../../core/repository/catalogue_repository.dart';
import '../detail/detail_screen.dart';
import '../history/history_screen.dart';
import '../home/continue_section.dart';
import '../player/episode_player_route.dart';
import '../player/native_mpv_route.dart';
import '../player/player_screen.dart';

/// The catalogue Home uses the same history-backed Continue Watching cards
/// and player resume arguments as History. No separate progress store.
class CatalogueContinueWatching extends StatelessWidget {
  const CatalogueContinueWatching({super.key});

  Future<void> _resume(BuildContext context, HistoryEntry entry) async {
    if (UserRuntimeControls.state.value.isBanned) return;
    if (entry.sourceId != 'zm' && entry.sourceId != 'animeplex-catalogue' &&
        !UserRuntimeControls.maySelect(entry.sourceId)) return;
    final repo = sl<CatalogueRepository>();
    await Navigator.of(context).push(episodePlayerRoute(
      nativeHandoff: Platform.isAndroid &&
          routedPlayer(sl<PlaybackPrefs>().externalPlayerPackage) == PlaybackPrefs.androidPlayerId,
      builder: (_) => PlayerScreen(
        sourceId: entry.sourceId,
        episodesResolver: () => repo.episodes(entry.showUrl, category: entry.category, sourceId: entry.sourceId),
        resumeEpisodeId: entry.episodeId,
        resumeEpisodeNumber: entry.episodeNumber,
        resumePosition: entry.position,
        resume: sl<ResumeStore>(),
        resolveSources: (url) => repo.sources(url, sourceId: entry.sourceId, fast: true),
        history: sl<WatchHistory>(),
        showTitle: entry.showTitle,
        cover: entry.cover,
        coverHeaders: entry.coverHeaders,
        showUrl: entry.showUrl,
        category: entry.category,
        malId: entry.malId,
        scrobbleTitle: entry.malId != null ? entry.showTitle : null,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    if (!Hive.isBoxOpen(WatchHistory.boxName) || !sl.isRegistered<WatchHistory>()) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    return ValueListenableBuilder(
      valueListenable: Hive.box<Map>(WatchHistory.boxName).listenable(),
      builder: (context, _, _) => ContinueWatchingRow(
        history: sl<WatchHistory>().recent(),
        onResume: (entry, _) => _resume(context, entry),
        onLongPress: (entry) => Navigator.of(context).push(DetailScreen.route(MediaItem(
          id: entry.showId, title: entry.showTitle, cover: entry.cover,
          coverHeaders: entry.coverHeaders, url: entry.showUrl,
          type: ProviderType.movie, sourceId: entry.sourceId, malId: entry.malId,
        ))),
        onSeeAll: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const HistoryScreen()),
        ),
      ),
    );
  }
}
