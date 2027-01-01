import 'package:flutter/foundation.dart' show debugPrint;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../admin/user_runtime_controls.dart';
import '../mode/content_mode.dart';
import '../models/episode.dart';
import '../models/media_detail.dart';
import '../models/media_item.dart';
import '../models/provider_info.dart';
import '../models/video_source.dart';
import '../zmode/source_matcher.dart';
import '../zmode/tmdb_catalogue.dart';
import '../zmode/zmode_ids.dart';
import 'source_repository.dart';

/// The provider's per-title tag wins over a potentially mixed shelf name.
/// Unknown videos remain searchable, but are not guessed into Home's film/TV shelves.
bool? catalogueVideoIsSeries(MediaItem item, {String row = ''}) {
  if (item.videoIsSeries != null) return item.videoIsSeries;
  if ((item.tmdbId ?? 0) > 0 || item.tmdbIsTv) return item.tmdbIsTv;
  final films = RegExp(r'\b(movies?|films?)\b', caseSensitive: false).hasMatch(row);
  final series = RegExp(r'\b(series|tv|shows?|episodes?|seasons?|serials?)\b', caseSensitive: false).hasMatch(row);
  if (films == series) return null;
  return series;
}

/// Anime/animation is a separate catalogue shelf, independent of film/TV
/// format (anime movies and episodic anime both belong here).
enum CatalogueShelf { movies, webSeries, anime }

bool catalogueVideoIsAnime(MediaItem item, {String row = ''}) {
  if (item.type == ProviderType.anime || (item.malId ?? 0) > 0 ||
      (item.anilistId ?? 0) > 0) return true;
  if (item.genres.any((genre) => const {'anime', 'animation', 'cartoon'}
      .contains(genre.trim().toLowerCase()))) return true;
  // Some providers leave anime typed as a normal TV show. Only use an
  // unambiguous anime-specific shelf title, never a mixed all-content row.
  final name = row.trim().toLowerCase();
  final anime = RegExp(r'\b(anime|animation|cartoons?)\b').hasMatch(name);
  final mixed = RegExp(r'\b(and|or|all|web|live.action)\b|[&/+]').hasMatch(name);
  return anime && !mixed;
}

/// Compare known release dates, not a fixed admin pin. A future date is not
/// an available release; absent dates stay below known releases.
int catalogueReleaseRank(String? raw, {DateTime? now}) {
  final text = raw?.trim() ?? '';
  final year = int.tryParse(text);
  final date = year != null && year >= 1900 && year <= 2100
      ? DateTime(year) : DateTime.tryParse(text);
  if (date == null) return 0;
  if (date.isAfter(now ?? DateTime.now())) return -1;
  return date.millisecondsSinceEpoch;
}

class CuratedTitle {
  CuratedTitle(Map<String, dynamic> row)
    : series = row['kind'] == 'series',
      tmdbId = row['tmdb_id'] as int,
      name = row['title'] as String,
      poster = row['poster_url'] as String,
      language = row['language_badge'] as String? ?? '',
      backdrop = row['backdrop_url'] as String? ?? '',
      rating = (row['rating'] as num?)?.toDouble(),
      providers = List<String>.from(row['provider_ids'] as List),
      providerItem = null,
      feedRank = row['trending'] == true ? 1 : 2,
      kindKnown = true,
      anime = row['kind'] == 'anime',
      releaseDateHint = row['release_year']?.toString();

  CuratedTitle.fromProvider(MediaItem media, {required this.series, this.feedRank = 2,
      this.kindKnown = true, String row = ''})
    : anime = catalogueVideoIsAnime(media, row: row),
      tmdbId = media.tmdbId ?? 0,
      name = media.title, poster = media.cover ?? '',
      language = media.quality ?? media.dubBadge ?? '',
      backdrop = media.banner ?? '',
      rating = media.score == null ? null : media.score! / 10,
      providers = [media.sourceId],
      providerItem = media,
      releaseDateHint = media.releaseDateHint;

  final MediaItem? providerItem;
  final int feedRank;
  final bool kindKnown;
  final String? releaseDateHint;
  late final int releaseRank = catalogueReleaseRank(releaseDateHint);
  bool get metadata => providerItem != null && ZmodeIds.isZ(providerItem!.url);
  bool get automatic => providerItem != null;
  Map<String, String>? get posterHeaders => providerItem?.coverHeaders;

  final bool series;
  final bool anime;
  CatalogueShelf get shelf => anime ? CatalogueShelf.anime :
      series ? CatalogueShelf.webSeries : CatalogueShelf.movies;
  final int tmdbId;
  final String name, poster, language, backdrop;
  final double? rating;
  final List<String> providers;

  String get url => providerItem?.url ?? 'apcatalog://${series ? 'series' : 'movie'}/$tmdbId';
  ZCanonical get canonical =>
      ZCanonical(series ? ZKind.tv : ZKind.movie, 'tmdb:$tmdbId');
  MediaItem get item => providerItem ?? MediaItem(
    id: url,
    title: name,
    cover: poster,
    url: url,
    sourceId: CuratedCatalogue.id,
    type: ProviderType.movie,
    tmdbId: tmdbId,
    tmdbIsTv: series,
  );
}

class CuratedCatalogue {
  CuratedCatalogue(
    this.tmdb,
    this.matcher,
    this.sources, {
    SupabaseClient? client,
    this.imdbTitleSearch,
  }) : _client = client;
  final SupabaseClient? _client;
  final TmdbCatalogue tmdb;
  final Future<List<MediaItem>> Function(String)? imdbTitleSearch;
  final SourceMatcher matcher;
  final SourceRepository sources;
  // Detail and playback use different IDs: keep the winning provider's opaque
  // episode data so the player can collect mirrors that arrive after fast play.
  final _linkTargets = <String, ({String provider, String episode})>{};
  ({String url, String name, String? nativeTitle})? _lastTitle;
  static const id = 'animeplex-catalogue';
  static bool owns(String url) => url.startsWith('apcatalog://');
  static const _table = 'animeplex_curated_titles';
  SupabaseClient get _db => _client ?? Supabase.instance.client;

  Future<List<String>> platforms() async {
    final rows = await _db.rpc('animeplex_catalogue_platforms');
    return [for (final row in rows as List) row['platform'] as String];
  }

  Future<List<CuratedTitle>> page({
    String? kind,
    String? platform,
    String search = '',
    bool trending = false,
    int offset = 0,
    int limit = 12,
  }) async {
    var filter = _db.from(_table).select();
    if (kind != null) filter = filter.eq('kind', kind);
    if (platform != null) filter = filter.eq('platform', platform);
    if (trending) filter = filter.eq('trending', true);
    if (search.isNotEmpty) {
      final literal = search
          .replaceAll(r'\', r'\\')
          .replaceAll('%', r'\%')
          .replaceAll('_', r'\_');
      filter = filter.ilike('title', '%$literal%');
    }
    final rows = await filter
        .order('release_year', ascending: false, nullsFirst: false)
        .order('trending', ascending: false)
        .order('sort_order', ascending: true)
        .order('kind', ascending: true)
        .order('tmdb_id', ascending: true)
        .range(offset, offset + limit - 1);
    return rows.map(CuratedTitle.new).toList();
  }

  Future<List<CuratedTitle>> rail({
    String? kind,
    String? platform,
    String search = '',
    bool trending = false,
  }) async {
    final items = <CuratedTitle>[];
    for (var start = 0; ; start += 200) {
      final batch = await page(
        kind: kind,
        platform: platform,
        search: search,
        trending: trending,
        offset: start,
        limit: 200,
      );
      items.addAll(batch);
      if (batch.length < 200) return items;
    }
  }

  /// Search public metadata without writing to the user-owned admin catalogue.
  /// Simkl's IMDb-linked metadata supplements TMDB results by stable identity.
  Future<List<CuratedTitle>> searchMetadata(String value) async {
    final query = value.trim();
    if (query.length < 2) return const [];
    final exactImdb = RegExp(r'\btt\d{5,12}\b', caseSensitive: false).hasMatch(query);
    Future<List<MediaItem>> safe(Future<List<MediaItem>> request) async {
      try { return await request.timeout(const Duration(seconds: 6)); }
      catch (_) { return const []; }
    }
    final results = await Future.wait([
      safe(tmdb.searchTitleOrImdb(query)),
      if (!exactImdb && imdbTitleSearch != null) safe(imdbTitleSearch!(query)),
    ]);
    final merged = <(bool, int), MediaItem>{};
    for (final item in results.expand((items) => items)) {
      final id = item.tmdbId ?? 0;
      if (item.isAdult || id <= 0 || item.title.trim().isEmpty || !ZmodeIds.isZ(item.url)) continue;
      final key = (item.tmdbIsTv, id);
      final old = merged[key];
      if (old == null || (old.cover ?? '').isEmpty) {
        merged[key] = item;
      } else if ((old.imdbId ?? '').isEmpty && (item.imdbId ?? '').isNotEmpty) {
        merged[key] = old.copyWith(imdbId: item.imdbId);
      }
    }
    return [
      for (final item in merged.values)
        if ((item.cover ?? '').isNotEmpty)
          CuratedTitle.fromProvider(item, series: item.tmdbIsTv),
    ].take(30).toList();
  }

  /// Search every available video source using the existing cached search
  /// API. Bound concurrent requests and publish in batches; old queries stop
  /// scheduling work when the user types a new query.
  Stream<List<CuratedTitle>> searchAllProviders(String query, {
    bool Function()? abandoned,
  }) async* {
    if (query.trim().length < 2) return;
    final ids = sources.loadedSources.map((s) => s.id)
        .where((id) => sourceIdMatchesContentMode(id, ContentMode.anime) &&
            UserRuntimeControls.maySelect(id)).toSet().toList();
    sources.syncSearchCache();
    final active = sources.sourceId;
    if (ids.remove(active)) ids.insert(0, active);
    for (var offset = 0; offset < ids.length; offset += 3) {
      if (abandoned?.call() == true) return;
      final batch = await Future.wait([
        for (final id in ids.skip(offset).take(3))
          () async {
            try {
              final result = await sources.searchStatus(query, sourceId: id, cache: true)
                  .timeout(const Duration(seconds: 12));
              if (!UserRuntimeControls.maySelect(id)) return <CuratedTitle>[];
              return [
                for (final item in result.items.take(30))
                  if ((item.type == ProviderType.movie || item.type == ProviderType.anime) &&
                      !item.isAdult && item.title.trim().isNotEmpty &&
                      item.url.trim().isNotEmpty && (item.cover ?? '').isNotEmpty &&
                      UserRuntimeControls.maySelect(item.sourceId))
                    CuratedTitle.fromProvider(item, series: catalogueVideoIsSeries(item) ?? false,
                      kindKnown: catalogueVideoIsSeries(item) != null),
              ];
            } catch (_) { return <CuratedTitle>[]; }
          }(),
      ]);
      if (abandoned?.call() == true) return;
      yield batch.expand((items) => items).toList();
    }
  }

  Future<CuratedTitle> _published(Uri uri) async {
    if (!{'series', 'movie'}.contains(uri.host) || uri.pathSegments.isEmpty) {
      throw const FormatException('Invalid catalogue title');
    }
    final row = await _db
        .from(_table)
        .select()
        .eq('kind', uri.host)
        .eq('tmdb_id', int.parse(uri.pathSegments.first))
        .maybeSingle();
    if (row == null)
      throw StateError('This title is no longer in the catalogue.');
    return CuratedTitle(row);
  }

  Future<MediaDetail> detail(String url) async {
    final title = await _published(Uri.parse(url));
    final data = await tmdb.detail(title.canonical);
    _lastTitle = (url: title.url, name: data.title, nativeTitle: data.nativeTitle);
    final perSeason = <int, int>{};
    final episodes = <Episode>[];
    for (final ep in data.episodes) {
      final season = ep.season ?? 1;
      final number = perSeason.update(season, (n) => n + 1, ifAbsent: () => 1);
      final path = '${title.url}/$season/$number';
      episodes.add(
        Episode(
          id: path,
          title: ep.title,
          number: ep.number,
          url: path,
          season: ep.season,
          thumbnail: ep.thumbnail,
        ),
      );
    }
    return data.copyWith(
      id: title.url,
      url: title.url,
      sourceId: id,
      title: title.name,
      cover: title.poster,
      episodes: episodes,
    );
  }

  Future<List<VideoSource>> streams(String url, {bool fast = false}) async {
    final uri = Uri.parse(url);
    if (uri.pathSegments.length != 3) return [];
    final title = await _published(uri).timeout(const Duration(seconds: 15));
    final season = int.parse(uri.pathSegments[1]);
    final number = int.parse(uri.pathSegments[2]);
    final meta = _lastTitle;
    final name = meta != null && meta.url == title.url && meta.name.trim().isNotEmpty
        ? meta.name : title.name;
    final nativeTitle = meta != null && meta.url == title.url ? meta.nativeTitle : null;

    if (_client == null) {
      final uid = _db.auth.currentUser?.id;
      if (uid == null) {
        UserRuntimeControls.resetOnLogout();
      } else {
        UserRuntimeControls.adoptUser(uid);
        await UserRuntimeControls.refresh();
      }
    }
    _linkTargets.remove(url);
    return firstPlayableProvider(title.providers, (provider) async {
      if (!UserRuntimeControls.maySelect(provider)) return [];
      // Bound each operation separately. A successful search and episode lookup
      // must not consume the time needed by the provider to extract video links.
      var searching = true;
      final match = await matcher.matchOn(
        title.canonical,
        provider,
        title: name,
        altTitle: title.name,
        metadataAliases: [if (nativeTitle != null) nativeTitle],
        abandoned: () => !searching || !UserRuntimeControls.maySelect(provider),
      ).timeout(const Duration(seconds: 30)).whenComplete(() => searching = false);
      if (match == null || !UserRuntimeControls.maySelect(provider)) return [];
      final eps = await sources.episodes(match.showUrl, sourceId: provider)
          .timeout(const Duration(seconds: 60));
      final ep = catalogueEpisode(eps, title.series, season, number);
      if (ep == null || !UserRuntimeControls.maySelect(provider)) return [];
      final links = await sources.sources(ep.url, sourceId: provider, fast: fast)
          .timeout(Duration(seconds: fast ? 25 : 65));
      if (!UserRuntimeControls.maySelect(provider)) return [];
      if (links.any((link) => link.url.trim().isNotEmpty)) {
        _linkTargets[url] = (provider: provider, episode: ep.url);
        if (_linkTargets.length > 32) _linkTargets.remove(_linkTargets.keys.first);
      }
      return links;
    });
  }

  Future<({List<VideoSource> sources, bool done})> polledSources(String url) async {
    final target = _linkTargets[url];
    if (target == null || !UserRuntimeControls.maySelect(target.provider)) {
      return (sources: <VideoSource>[], done: true);
    }
    final result = await sources.polledSources(target.episode, sourceId: target.provider);
    if (target != _linkTargets[url] || !UserRuntimeControls.maySelect(target.provider)) {
      return (sources: <VideoSource>[], done: true);
    }
    return result;
  }
}

Future<List<VideoSource>> firstPlayableProvider(
  List<String> ids,
  Future<List<VideoSource>> Function(String) resolve,
) async {
  for (final id in ids) {
    try {
      final links = await resolve(id);
      final playable = links.where((s) => s.url.trim().isNotEmpty).toList();
      if (playable.isNotEmpty) return playable;
      debugPrint('[curated-playback] $id returned no links; trying next provider');
    } catch (error) {
      // A plugin may return malformed native data (TypeError) as well as a
      // network error. Either failure belongs to this attempt only.
      debugPrint('[curated-playback] $id failed (${error.runtimeType}); trying next provider');
    }
  }
  return [];
}

Episode? catalogueEpisode(
  List<Episode> episodes,
  bool series,
  int season,
  int number,
) {
  if (!series)
    return episodes.where((e) => e.available && e.url.isNotEmpty).firstOrNull;
  for (final ep in episodes) {
    if (!ep.available || ep.url.isEmpty) continue;
    final label = RegExp(
      r'^S(\d+)\s*[· .-]?\s*E(\d+)\b',
      caseSensitive: false,
    ).firstMatch(ep.title.trim());
    final s = ep.season ?? (label == null ? 1 : int.parse(label[1]!));
    final n = label == null ? ep.number : int.parse(label[2]!);
    if (s == season && n == number) return ep;
  }
  return null;
}
