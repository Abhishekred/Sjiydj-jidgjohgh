import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/home_section.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/repository/auto_catalogue_feed.dart';
import 'package:watch_app/core/repository/curated_catalogue.dart';
import 'package:watch_app/core/repository/source_repository.dart';

MediaItem media(String name, {String source = 'fixture', int? tmdbId,
  bool tv = false, bool adult = false, bool? seriesHint, String? releaseDate, ProviderType type = ProviderType.movie, List<String> genres = const []}) => MediaItem(
  id: '$source-$name', title: name, cover: 'https://example.test/poster.png',
  url: 'https://example.test/$source/$name', type: type, sourceId: source, genres: genres,
  tmdbId: tmdbId, tmdbIsTv: tv, videoIsSeries: seriesHint, releaseDateHint: releaseDate, isAdult: adult,
);
CuratedTitle manual(String title, int id, {bool tv = false}) => CuratedTitle({
  'kind': tv ? 'series' : 'movie', 'tmdb_id': id, 'title': title,
  'poster_url': '', 'provider_ids': ['fixture'],
});

class _FeedSource extends Fake implements SourceRepository {
  final slow = Completer<List<HomeSection>>();
  final requested = <String?>[];
  @override
  String get sourceId => 'slow';
  @override
  List<({String id, String name})> get loadedSources => [(id: 'slow', name: 'Slow')];
  @override
  List<({String id, String name})> get pickableSources => [
    ...loadedSources, (id: 'visible', name: 'Visible'),
  ];
  @override
  Future<List<HomeSection>> home({String category = 'sub', String? sourceId}) {
    requested.add(sourceId);
    return slow.future;
  }
}

class _FeedCurated extends Fake implements CuratedCatalogue {
  @override
  Future<List<CuratedTitle>> rail({String? kind, String? platform,
    String search = '', bool trending = false}) async => [manual('Already added', 42)];
}

void main() {
  test('already displayed Home rows appear before a slow provider completes', () async {
    final sources = _FeedSource();
    final feed = AutoCatalogueFeed(sources, _FeedCurated(),
        currentUserId: () => 'test-user', refreshAccess: () async {});
    feed.recordHomeRows('visible', [
      HomeSection(title: 'Latest movies', items: [
        media('Already added', source: 'visible', tmdbId: 42),
        media('New poster', source: 'visible'),
      ]),
    ], profileId: 'profile');
    final pending = feed.refresh(profileId: 'profile');
    await Future<void>.delayed(Duration.zero);
    expect(feed.snapshot('profile').map((t) => t.name), ['New poster']);
    expect(feed.snapshot('profile').single.item.sourceId, 'visible');
    expect(feed.snapshot('profile').single.poster, 'https://example.test/poster.png');
    expect(feed.snapshot('other-profile'), isEmpty);
    expect(sources.requested, ['slow']);
    feed.recordHomeRows('visible', [
      HomeSection(title: 'Latest web series', items: [media('New series', source: 'visible')]),
    ], profileId: 'profile');
    expect(feed.snapshot('profile').single.name, 'New series');
    expect(feed.snapshot('profile').single.series, isTrue);
    sources.slow.complete([HomeSection(title: 'Movies', items: [media('Slow result', source: 'slow')])]);
    expect((await pending).map((t) => t.name), ['New series', 'Slow result']);
    expect(sources.requested, ['slow']);
    feed.revision.dispose();
  });

  test('rank provider Home rows, skip manual titles, duplicates, and inaccessible sources', () {
    final auto = rankAutoCatalogue([
      [HomeSection(title: 'Popular', items: [media('Popular film', seriesHint: false), media('Already added', tmdbId: 12)]),
       HomeSection(title: 'Latest movies', items: [media('Newest'), media('Already Added'), media('Restricted', source: 'disabled'), media('Adult', adult: true), media('Manga', type: ProviderType.manga)]),
       HomeSection(title: 'Latest web series', items: [media('New show')])],
      [HomeSection(title: 'Movies', items: [media('Newest', source: 'second'), media('Another film')])],
    ], [manual('Already added', 12)], allowedSource: (id) => id != 'disabled');
    expect(auto.map((title) => title.name), ['Newest', 'New show', 'Popular film', 'Another film']);
    expect(auto[1].series, isTrue);
    expect(auto.map((title) => title.feedRank), [0, 0, 1, 2]);
    expect(auto.first.automatic, isTrue);
    expect(auto.first.item.sourceId, 'fixture');
    expect(auto.first.item.url, media('Newest').url);
    expect(auto.first.poster, 'https://example.test/poster.png');
  });

  test('provider film tag overrides misleading series shelf and latest releases lead', () {
    final rows = rankAutoCatalogue([
      [HomeSection(title: 'Popular web series', items: [
        media('Film in wrong shelf', seriesHint: false, releaseDate: '2026-12-20'),
        media('Actual series', seriesHint: true, releaseDate: '2026-10-10'),
      ]), HomeSection(title: 'Latest movies', items: [
        media('Newest film', seriesHint: false, releaseDate: '2026-12-31'),
        media('Old film', seriesHint: false, releaseDate: '2024-01-01'),
      ]), HomeSection(title: 'Movies and series', items: [media('Unknown mixed title')])],
    ], [], allowedSource: (_) => true);
    expect(rows.map((title) => title.name), ['Newest film', 'Film in wrong shelf', 'Actual series', 'Old film']);
    expect(rows.where((title) => title.series).map((t) => t.name), ['Actual series']);
    expect(rows.first.item.videoIsSeries, isFalse);
    expect(catalogueDuplicate(
      CuratedTitle.fromProvider(media('Same', seriesHint: true), series: true),
      CuratedTitle.fromProvider(media('Same', source: 'second'), series: false, kindKnown: false),
    ), isTrue);
  });

  test('anime, anime films and animation never enter live-action shelves', () {
    final rows = rankAutoCatalogue([
      [HomeSection(title: 'Latest web series', items: [
        media('Live series', seriesHint: true),
        media('Anime in series', seriesHint: true, type: ProviderType.anime),
        media('Same anime', seriesHint: true, source: 'wrong'),
        media('Metadata animation', seriesHint: true, genres: ['Animation']),
      ]), HomeSection(title: 'Movies', items: [
        media('Live film', seriesHint: false),
        media('Anime film', seriesHint: false, type: ProviderType.anime),
      ]), HomeSection(title: 'Latest anime', items: [
        media('Same anime', seriesHint: true, type: ProviderType.anime),
        media('Anime without format', type: ProviderType.anime),
        media('Anime shelf only', seriesHint: true),
      ])],
    ], [], allowedSource: (_) => true);
    expect(rows.where((t) => t.shelf == CatalogueShelf.webSeries).map((t) => t.name), ['Live series']);
    expect(rows.where((t) => t.shelf == CatalogueShelf.movies).map((t) => t.name), ['Live film']);
    expect(rows.where((t) => t.shelf == CatalogueShelf.anime).map((t) => t.name),
      unorderedEquals(['Anime in series', 'Same anime', 'Metadata animation',
        'Anime film', 'Anime without format', 'Anime shelf only']));
    expect(rows.where((t) => t.name == 'Same anime').single.item.type, ProviderType.anime);
    expect(catalogueVideoIsAnime(media('Mixed live action', seriesHint: true),
      row: 'Anime and web series'), isFalse);
  });

  test('missing TMDB ids do not collapse distinct provider routes', () {
    final rows = rankAutoCatalogue([[HomeSection(title: 'Latest movies', items: [
      media('First'), media('Second'), media('First', source: 'second'),
    ])]], [], allowedSource: (_) => true);
    expect(rows.map((t) => t.name), ['First', 'Second']);
    expect(rows.every((t) => t.tmdbId == 0), isTrue);
    expect(rows[0].item.id, isNot(rows[1].item.id));
  });

  test('stable TMDB identity deduplicates different provider titles, but keeps distinct titles', () {
    final a = CuratedTitle.fromProvider(media('Different name', tmdbId: 12), series: false);
    expect(catalogueDuplicate(manual('Original name', 12), a), isTrue);
    expect(catalogueDuplicate(manual('Original name', 13), a), isFalse);
    expect(catalogueDuplicate(manual('Same title', 12, tv: true), a), isFalse);
  });
}
