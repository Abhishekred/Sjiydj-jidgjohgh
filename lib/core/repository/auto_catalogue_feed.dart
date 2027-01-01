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

  bool add(CuratedTitle title) {
    final source = title.providerItem;
    final route = (source?.sourceId ?? CuratedCatalogue.id, title.url);
    if (_routes.contains(route)) return false;
    if (title.tmdbId > 0 && _tmdb.contains((title.series, title.tmdbId))) return false;
    final imdb = source?.imdbId?.trim().toLowerCase() ?? '';
    final name = _nameKey(title.name);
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
    if (name.isNotEmpty) (_names[(title.series, name)] ??= []).add(title);
    return true;
  }
}

bool catalogueDuplicate(CuratedTitle a, CuratedTitle b) {
  final index = CatalogueIdentityIndex()..add(a);
  return !index.add(b);
}

bool _series(MediaItem item, String row) {
  if ((item.tmdbId ?? 0) > 0 || item.tmdbIsTv) return item.tmdbIsTv;
  return RegExp(r'\b(series|tv|shows?|episodes?|seasons?|serials?)\b', caseSensitive: false).hasMatch(row);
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
        if (media.type != ProviderType.movie || media.isAdult ||
            media.title.trim().isEmpty || media.url.trim().isEmpty ||
            (media.cover ?? '').trim().isEmpty || !allowedSource(media.sourceId)) continue;
        ranked.add((title: CuratedTitle.fromProvider(media, series: _series(media, row.title)),
          tier: tier, position: i, index: index++));
      }
    }
  }
  ranked.sort((a, b) {
    final tier = a.tier.compareTo(b.tier);
    if (tier != 0) return tier;
    final pos = a.position.compareTo(b.position);
    return pos != 0 ? pos : a.index.compareTo(b.index);
  });
  final result = <CuratedTitle>[];
  final seen = CatalogueIdentityIndex();
  for (final title in published) { seen.add(title); }
  for (final entry in ranked) {
    if (!seen.add(entry.title)) continue;
    result.add(entry.title);
    if (result.length >= 300) break;
  }
  return result;
}

/// Per-device read-only feed. The existing installed sources are the source of
/// truth. Never publish their results to Supabase or cache API credentials.
class AutoCatalogueFeed {
  AutoCatalogueFeed(this.sources, this.curated);
  final SourceRepository sources;
  final CuratedCatalogue curated;
  String? _scope;
  DateTime? _checked;
  List<CuratedTitle> _cached = const [];
  Future<List<CuratedTitle>>? _running;

  Future<List<CuratedTitle>> refresh({bool force = false, required String profileId}) async {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    if (uid == null) {
      UserRuntimeControls.resetOnLogout();
    } else {
      UserRuntimeControls.adoptUser(uid);
      await UserRuntimeControls.refresh().timeout(const Duration(seconds: 8), onTimeout: () => UserRuntimeControls.state.value);
    }
    final ids = sources.loadedSources.map((s) => s.id)
        .where((id) => sourceIdMatchesContentMode(id, ContentMode.anime) && UserRuntimeControls.maySelect(id)).toSet();
    final key = '$uid|$profileId|${ids.join('|')}';
    if (_scope != key) {
      _scope = key;
      _checked = null;
      _cached = const [];
      _running = null;
    }
    if (ids.isEmpty) return const [];
    final running = _running;
    if (running != null) return running;
    if (!force && _checked != null && DateTime.now().difference(_checked!) < const Duration(minutes: 10)) {
      return _cached;
    }
    final task = _load(ids, key);
    _running = task;
    try {
      final result = await task;
      if (_scope != key || Supabase.instance.client.auth.currentUser?.id != uid) return const [];
      _cached = result;
      _checked = DateTime.now();
      return result;
    } catch (_) {
      return _scope == key ? _cached : const [];
    } finally {
      if (identical(_running, task)) _running = null;
    }
  }

  Future<List<CuratedTitle>> _load(Set<String> ids, String key) async {
    // Fetch every published identity before adding automatic entries, even
    // those outside the currently visible page or platform filter.
    final published = await curated.rail().timeout(const Duration(seconds: 30));
    final providers = ids.toList();
    final feeds = <List<HomeSection>>[];
    for (final id in providers) {
      if (_scope != key) return const [];
      try {
        final rows = await sources.home(sourceId: id).timeout(const Duration(seconds: 12));
        feeds.add(rows);
      } catch (_) {
        // One slow or broken source never prevents the manual catalogue.
      }
      // Yield to the renderer between provider loads; avoid flooding the bridge.
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return rankAutoCatalogue(feeds, published,
      allowedSource: (id) => ids.contains(id) && UserRuntimeControls.maySelect(id));
  }
}
