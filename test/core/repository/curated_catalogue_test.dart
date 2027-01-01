import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/core/zmode/source_matcher.dart';
import 'package:watch_app/core/zmode/match_store.dart';
import 'package:watch_app/core/zmode/zmode_ids.dart';
import 'package:watch_app/core/repository/catalogue_router.dart';
import 'package:watch_app/core/zmode/tmdb_catalogue.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/playback/source_health_store.dart';
import 'package:watch_app/core/repository/auto_catalogue_feed.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/repository/curated_catalogue.dart';


class _Matcher extends Fake implements SourceMatcher {}

class _Sources extends Fake implements SourceRepository {}

class _MovieMatcher extends _Matcher {
  final queries = <String>[];

  @override
  Future<SourceMatch?> matchOn(ZCanonical c, String sourceId, {
    required String title, String? altTitle, List<String> metadataAliases = const [],
    int? malId, bool Function()? abandoned,
  }) async {
    queries.add(title);
    return SourceMatch(sourceId: sourceId, showUrl: 'detail/$sourceId',
        showId: '428078', showTitle: title, pinned: false);
  }
}

class _MovieSources extends _Sources {
  final attempts = <String>[];

  @override
  Future<List<Episode>> episodes(String url, {String category = 'sub', String? sourceId}) async =>
      [Episode(id: 'film', title: 'Movie', url: 'data/$sourceId')];

  @override
  Future<List<VideoSource>> sources(String url, {String? sourceId, bool fast = false}) async {
    attempts.add(sourceId!);
    if (sourceId == 'cs:MovieBoxIN') throw ArgumentError('Malformed plugin response');
    if (sourceId == 'cs:VegaMovies') return [const VideoSource(url: ' ')];
    if (sourceId == 'cs:HDHub4U' && url == 'data/cs:HDHub4U') {
      return [const VideoSource(url: 'https://example.test/film')];
    }
    return [];
  }

  @override
  Future<({List<VideoSource> sources, bool done})> polledSources(String url, {String? sourceId}) async {
    expect((sourceId, url), ('cs:HDHub4U', 'data/cs:HDHub4U'));
    return (sources: [const VideoSource(url: 'https://example.test/second-mirror')], done: true);
  }
}

class _SearchSources extends _Sources {
  final seen = <String>[];
  @override
  String get sourceId => 'first';
  @override
  List<({String id, String name})> get loadedSources => [
    (id: 'first', name: 'First'), (id: 'second', name: 'Second'),
    (id: 'third', name: 'Third'), (id: 'fourth', name: 'Fourth'),
    (id: 'mihon:reading', name: 'Reading'),
  ];
  @override
  void syncSearchCache() {}
  @override
  Future<({List<MediaItem> items, SourceOutcome outcome})> searchStatus(
    String query, {String category = 'sub', String? sourceId, String? filtersJson,
    bool cache = false, int page = 1}
  ) async {
    expect(cache, isTrue);
    final id = sourceId!;
    seen.add(id);
    return (items: [
      MediaItem(id: 'opaque-$id', title: id == 'fourth' ? 'Different film' : 'Same film',
        cover: 'https://example.test/poster.jpg', url: 'https://example.test/$id',
        type: ProviderType.movie, sourceId: id, videoIsSeries: false),
    ], outcome: SourceOutcome.ok);
  }
}

void main() {
  test('search queries all available video sources and deduplicates film identities', () async {
    final sources = _SearchSources();
    final curated = CuratedCatalogue(TmdbCatalogue((_, _) async => null), _Matcher(), sources);
    final seen = CatalogueIdentityIndex();
    final result = <CuratedTitle>[];
    await for (final batch in curated.searchAllProviders('film')) {
      result.addAll(batch.where(seen.add));
    }
    expect(sources.seen, ['first', 'second', 'third', 'fourth']);
    expect(result.map((t) => t.name), ['Same film', 'Different film']);
    expect(result.first.item.sourceId, 'first');
  });

  test('player receives fourth provider links and polls that same provider', () async {
    const ids = ['cs:AniVortex', 'cs:MovieBoxIN', 'cs:VegaMovies', 'cs:HDHub4U'];
    final client = SupabaseClient('https://example.test', 'fixture',
      httpClient: MockClient((request) async => http.Response(jsonEncode([{
        'kind':'movie', 'tmdb_id':428078, 'title':'Mortal Engine',
        'poster_url':'', 'provider_ids':ids,
      }]), 200, request:request, headers:{'content-type':'application/json'})),
    );
    addTearDown(client.dispose);
    final sources = _MovieSources();
    final matcher = _MovieMatcher();
    final curated = CuratedCatalogue(
      TmdbCatalogue((_, _) async => {'title':'Mortal Engines'}),
      matcher, sources, client:client,
    );
    final router = CatalogueRouter(source:sources, metadata:sources, curated:curated, enabled:()=>false);
    final detail = await curated.detail('apcatalog://movie/428078');
    final url = detail.episodes.single.url;
    final links = await router.sources(url, sourceId:CuratedCatalogue.id, fast:true);
    expect(sources.attempts, ids);
    expect(matcher.queries, List.filled(ids.length,'Mortal Engines'));
    expect(links.single.url, 'https://example.test/film');
    expect((await router.polledSources(url)).sources.single.url, endsWith('second-mirror'));
  });

  test(
    'movie pages and series rails prioritize trending and recent release years before admin order',
    () async {
      final requests = <Uri>[];
      final client = SupabaseClient(
        'https://example.test',
        'fixture',
        httpClient: MockClient((request) async {
          requests.add(request.url);
          return http.Response(
            '[]',
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(client.dispose);
      final catalogue = CuratedCatalogue(
        TmdbCatalogue((_, _) async => null),
        _Matcher(),
        _Sources(),
        client: client,
      );
      await catalogue.page(kind: 'movie', offset: 12, limit: 12);
      await catalogue.rail(kind: 'series');

      expect(requests, hasLength(2));
      for (final uri in requests) {
        final order = uri.queryParameters['order']!.split(',');
        expect(order.map((term) => term.split('.').take(2).join('.')), [
          'release_year.desc',
          'trending.desc',
          'sort_order.asc',
          'kind.asc',
          'tmdb_id.asc',
        ]);
      }
      expect(requests.first.queryParameters['offset'], '12');
      expect(requests.first.queryParameters['kind'], 'eq.movie');
      expect(requests.last.queryParameters['kind'], 'eq.series');
    },
  );
  test('title search returns external posters and preserves IMDb-linked canonical identity', () async {
    final tmdb = TmdbCatalogue((path, args) async {
      expect(path, '/search/multi');
      expect(args['query'], 'Example');
      expect(args['include_adult'], false);
      return {'results': [
        {'id': 42, 'media_type': 'movie', 'title': 'Example',
          'poster_path': '/example.jpg', 'adult': false},
        {'id': 54, 'media_type': 'person', 'name': 'Example Person'},
        {'id': 55, 'media_type': 'movie', 'title': 'Adult', 'poster_path': '/adult.jpg', 'adult': true},
      ]};
    });
    final catalogue = CuratedCatalogue(tmdb, _Matcher(), _Sources(),
      imdbTitleSearch: (_) async => [
        const MediaItem(id: 'tmdb:42', title: 'Example', cover: 'https://example.test/other.jpg',
          url: 'zm://movie/tmdb:42', type: ProviderType.movie, sourceId: 'zm',
          tmdbId: 42, imdbId: 'tt1234567'),
        const MediaItem(id: 'tmdb:43', title: 'Example Series', cover: 'https://example.test/series.jpg',
          url: 'zm://tv/tmdb:43', type: ProviderType.movie, sourceId: 'zm',
          tmdbId: 43, tmdbIsTv: true, imdbId: 'tt9876543'),
      ]);
    final result = await catalogue.searchMetadata('Example');
    expect(result.map((t) => t.name), ['Example', 'Example Series']);
    expect(result.first.metadata, true);
    expect(result.first.item.imdbId, 'tt1234567');
    expect(result.first.url, 'zm://movie/tmdb:42');
    expect(result.first.poster, contains('/example.jpg'));
    expect(result.last.series, true);
  });

  test('exact IMDb id lookup returns film or series posters without a manual row', () async {
    final catalogue = CuratedCatalogue(TmdbCatalogue((path, args) async {
      expect(path, '/find/tt1234567');
      expect(args['external_source'], 'imdb_id');
      return {'movie_results': [], 'tv_results': [
        {'id': 7, 'name': 'Example series', 'poster_path': '/sample.jpg', 'adult': false},
      ]};
    }), _Matcher(), _Sources());
    final result = await catalogue.searchMetadata('tt1234567');
    expect(result.single.item.imdbId, 'tt1234567');
    expect(result.single.url, 'zm://tv/tmdb:7');
    expect(result.single.poster, contains('/sample.jpg'));
  });

  test(
    'skips missing or failing providers and stops on first playable link',
    () async {
      final attempted = <String>[];
      final links = await firstPlayableProvider(['a', 'b', 'c', 'd'], (
        id,
      ) async {
        attempted.add(id);
        if (id == 'a') throw StateError('Provider missing');
        if (id == 'b') return [];
        return [const VideoSource(url: 'https://example.test/video')];
      });
      expect(attempted, ['a', 'b', 'c']);
      expect(links.single.url, endsWith('/video'));
    },
  );
  test(
    'matches the exact season and episode even if a source skips episodes',
    () {
      const episodes = [
        Episode(id: '1', title: 'Pilot', number: 1, season: 1, url: 'first'),
        Episode(id: '3', title: 'Return', number: 3, season: 2, url: 'third'),
      ];
      expect(catalogueEpisode(episodes, true, 2, 1), isNull);
      expect(catalogueEpisode(episodes, true, 2, 3)?.url, 'third');
    },
  );
}
