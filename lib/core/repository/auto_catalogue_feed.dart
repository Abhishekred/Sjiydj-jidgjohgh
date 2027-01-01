import 'package:flutter/foundation.dart';
import '../admin/user_runtime_controls.dart';
import '../mode/content_mode.dart';
import '../models/home_section.dart';
import '../models/media_item.dart';
import '../models/provider_info.dart';
import 'curated_catalogue.dart';
import 'source_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

final _titlePunctuation = RegExp(r'[\s._:,!?()\-]+');
String _nameKey(String name) => name.toLowerCase().trim().replaceAll(_titlePunctuation, '');

/// A missing TMDB ID is not an identity. Keep movie/series namespaces separate
/// and use actual source URL, then metadata IDs, then a normalized name.
class CatalogueIdentityIndex {
  final _routes = <(String, String)>{};
  final _tmdb = <(bool, int)>{};
  final _imdb = <(bool, String), List<CuratedTitle>>{};
  final _names = <(bool, String), List<CuratedTitle>>{};
  final _unknownNames = <String>{};
  final _allNames = <String>{};

  bool add(CuratedTitle title) {
    final source = title.providerItem;
    final route = (source?.sourceId ?? CuratedCatalogue.id, title.url);
    if (_routes.contains(route)) return false;
    if (title.tmdbId > 0 && _tmdb.contains((title.series, title.tmdbId))) return false;
    final imdb = source?.imdbId?.trim().toLowerCase() ?? '';
    final name = _nameKey(title.name);
    if (name.isNotEmpty && (_unknownNames.contains(name) ||
        (!title.kindKnown && _allNames.contains(name)))) return false;
    if (imdb.isNotEmpty && (_imdb[(title.series, imdb)] ?? []).any((other) =>
        title.tmdbId <= 0 || other.tmdbId <= 0)) return false;
    if (name.isNotEmpty && (_names[(title.series, name)] ?? []).any((other) {
      if (title.tmdbId > 0 && other.tmdbId > 0) return false;
      final otherImdb = other.providerItem?.imdbId?.trim().toLowerCase() ?? '';
      return imdb.isEmpty || otherImdb.isEmpty;
    })) return false;
    _routes.add(route);
    if (title.tmdbId > 0) _tmdb.add((title.series, title.tmdbId));
    if (imdb.isNotEmpty) (_imdb[(title.series, imdb)] ??= []).add(title);
    if (name.isNotEmpty) {
      (_names[(title.series, name)] ??= []).add(title);
      _allNames.add(name);
      if (!title.kindKnown) _unknownNames.add(name);
    }
    return true;
  }
}

bool catalogueDuplicate(CuratedTitle a, CuratedTitle b) {
  final index = CatalogueIdentityIndex()..add(a);
  return !index.add(b);
}

int _rowRank(String name) {
  if (RegExp(r'\b(latest|recent|new|today|fresh|updated|releases?)\b', caseSensitive: false).hasMatch(name)) return 0;
  if (RegExp(r'\b(trending|popular|featured)\b', caseSensitive: false).hasMatch(name)) return 1;
  return 2;
}

/// Combine the existing provider Home rows, preserving their real MediaItem
/// route and artwork headers. This never writes to the admin catalogue.
List<CuratedTitle> rankAutoCatalogue(
  Iterable<List<HomeSection>> feeds,
  List<CuratedTitle> published,
  {required bool Function(String) allowedSource}
) {
  final ranked = <({CuratedTitle title, int tier, int position, int index})>[];
  var index = 0;
  for (final sections in feeds) {
    for (final row in sections) {
      final tier = _rowRank(row.title);
      for (var i = 0; i < row.items.length && i < 30; i++) {
        final media = row.items[i];
        if ((media.type != ProviderType.movie && media.type != ProviderType.anime) || media.isAdult ||
            media.title.trim().isEmpty || media.url.trim().isEmpty ||
            (media.cover ?? '').trim().isEmpty || !allowedSource(media.sourceId)) continue;
        final series = catalogueVideoIsSeries(media, row: row.title);
        final anime = catalogueVideoIsAnime(media, row: row.title);
        if (series == null && !anime) continue;
        ranked.add((title: CuratedTitle.fromProvider(media, series: series ?? true,
          kindKnown: series != null, feedRank: tier, row: row.title),
          tier: tier, position: i, index: index++));
      }
    }
  }
  ranked.sort((a, b) {
    final date = b.title.releaseRank.compareTo(a.title.releaseRank);
    if (date != 0) return date;
    final tier = a.tier.compareTo(b.tier);
    if (tier != 0) return tier;
    final pos = a.position.compareTo(b.position);
    return pos != 0 ? pos : a.index.compareTo(b.index);
  });
  final result = <CuratedTitle>[];
  final seen = CatalogueIdentityIndex();
  for (final title in published) { seen.add(title); }
  final animeIdentities = CatalogueIdentityIndex();
  for (final entry in ranked) {
    if (entry.title.anime) animeIdentities.add(entry.title);
  }
  for (final entry in ranked) {
    if (!entry.title.anime && !animeIdentities.add(entry.title)) continue;
    if (!seen.add(entry.title)) continue;
    result.add(entry.title);
    if (result.length >= 300) break;
  }
  return result;
}

/// Per-device read-only feed. The existing installed sources are the source of
/// truth. Never publish their results to Supabase or cache API credentials.
class AutoCatalogueFeed {
  AutoCatalogueFeed(this.sources, this.curated, {
    String? Function()? currentUserId,
    Future<void> Function()? refreshAccess,
  }) : _currentUserId = currentUserId ?? _defaultUser,
       _refreshAccess = refreshAccess ?? _defaultRefreshAccess;

  final SourceRepository sources;
  final CuratedCatalogue curated;
  final String? Function() _currentUserId;
  final Future<void> Function() _refreshAccess;
  final revision = ValueNotifier<int>(0);
  String? _scope;
  DateTime? _checked;
  Set<String> _lastIds = {};
  final _feeds = <String, List<HomeSection>>{};
  final _observed = <String, DateTime>{};
  List<CuratedTitle>? _published;
  List<CuratedTitle> _cached = const [];
  Future<List<CuratedTitle>>? _running;

  static String? _defaultUser() => Supabase.instance.client.auth.currentUser?.id;
  static Future<void> _defaultRefreshAccess() async {
    final uid = _defaultUser();
    if (uid == null) {
      UserRuntimeControls.resetOnLogout();
    } else {
      UserRuntimeControls.adoptUser(uid);
      await UserRuntimeControls.refresh().timeout(const Duration(seconds: 8),
          onTimeout: () => UserRuntimeControls.state.value);
    }
  }

  String _key(String profileId) => '${_currentUserId()}|$profileId';
  void _useScope(String profileId) {
    final key = _key(profileId);
    if (_scope == key) return;
    _scope = key;
    _checked = null;
    _lastIds = {};
    _feeds.clear();
    _observed.clear();
    _published = null;
    _cached = const [];
    _running = null;
  }

  Set<String> _allowedIds() {
    final loaded = sources.loadedSources.map((s) => s.id).toSet();
    // The actual provider Home can load an installed provider on demand.
    // Include such observed sources if they remain installed and selectable.
    final pickable = _observed.isEmpty ? const <String>{} :
        sources.pickableSources.map((s) => s.id).toSet();
    return {...loaded, ..._observed.keys.where(pickable.contains)}
        .where((id) => sourceIdMatchesContentMode(id, ContentMode.anime) &&
            UserRuntimeControls.maySelect(id)).toSet();
  }

  List<CuratedTitle> snapshot(String profileId) =>
      _scope == _key(profileId) ? _cached : const [];

  /// Called with the exact already-displayed Home rows, not a second request.
  /// Reuse source IDs, routes, title metadata and artwork headers as-is.
  void recordHomeRows(String sourceId, List<HomeSection> rows, {required String profileId}) {
    try {
      if (rows.isEmpty || !sourceIdMatchesContentMode(sourceId, ContentMode.anime) ||
          !UserRuntimeControls.maySelect(sourceId)) return;
      _useScope(profileId);
      _observed[sourceId] = DateTime.now();
      _feeds[sourceId] = rows;
      _publish(_allowedIds());
    } catch (_) {
      // Observing a Home feed must never interfere with that screen.
    }
  }

  void _publish(Set<String> ids) {
    final published = _published;
    if (published == null) return;
    _cached = rankAutoCatalogue(
      [for (final entry in _feeds.entries) if (ids.contains(entry.key)) entry.value],
      published,
      allowedSource: (id) => ids.contains(id) && UserRuntimeControls.maySelect(id),
    );
    revision.value++;
  }

  Future<List<CuratedTitle>> refresh({
    bool force = false,
    required String profileId,
    String? preferredSourceId,
  }) async {
    _useScope(profileId);
    final key = _scope!;
    await _refreshAccess();
    if (_scope != key || _key(profileId) != key) return const [];
    final ids = _allowedIds();
    if (ids.isEmpty) {
      _cached = const [];
      revision.value++;
      return _cached;
    }
    final running = _running;
    if (running != null) return running;
    final sameIds = setEquals(_lastIds, ids);
    if (!force && sameIds && _checked != null &&
        DateTime.now().difference(_checked!) < const Duration(minutes: 10)) {
      return _cached;
    }
    final task = _load(ids, key, profileId, preferredSourceId);
    _running = task;
    try {
      final result = await task;
      if (_scope != key || _key(profileId) != key) return const [];
      _lastIds = ids;
      _checked = DateTime.now();
      return result;
    } catch (_) {
      return _scope == key && _key(profileId) == key ? _cached : const [];
    } finally {
      if (identical(_running, task)) _running = null;
    }
  }

  Future<List<CuratedTitle>> _load(Set<String> ids, String key, String profileId,
      String? preferredSourceId) async {
    // Manual entries have priority. Publish any observed rows immediately
    // after obtaining the full manual identity list, before extra fetches.
    final published = await curated.rail().timeout(const Duration(seconds: 30));
    bool current() => _scope == key && _key(profileId) == key;
    if (!current()) return const [];
    _published = published;
    _publish(_allowedIds());
    final providers = <String>{
      if (preferredSourceId != null && ids.contains(preferredSourceId)) preferredSourceId,
      if (ids.contains(sources.sourceId)) sources.sourceId,
      ...ids,
    };
    for (final id in providers) {
      if (!current()) return const [];
      final observedAt = _observed[id];
      if (observedAt != null && _feeds[id]?.isNotEmpty == true &&
          DateTime.now().difference(observedAt) < const Duration(minutes: 10)) continue;
      try {
        final rows = await sources.home(sourceId: id).timeout(const Duration(seconds: 12));
        if (!current()) return const [];
        // Don't overwrite a newer snapshot received while the request ran.
        if (_observed[id] == observedAt && rows.isNotEmpty) {
          _feeds[id] = rows;
          _publish(_allowedIds());
        }
      } catch (_) {
        // Never let one slow source hold back the rows already displayed.
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return current() ? _cached : const [];
  }
}
