import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/home_section.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/repository/auto_catalogue_feed.dart';
import 'package:watch_app/core/repository/curated_catalogue.dart';

MediaItem media(String name, {String source = 'fixture', int? tmdbId,
  bool tv = false, bool adult = false, ProviderType type = ProviderType.movie}) => MediaItem(
  id: '$source-$name', title: name, cover: 'https://example.test/poster.png',
  url: 'https://example.test/$source/$name', type: type, sourceId: source,
  tmdbId: tmdbId, tmdbIsTv: tv, isAdult: adult,
);
CuratedTitle manual(String title, int id, {bool tv = false}) => CuratedTitle({
  'kind': tv ? 'series' : 'movie', 'tmdb_id': id, 'title': title,
  'poster_url': '', 'provider_ids': ['fixture'],
});

void main() {
  test('rank provider Home rows, skip manual titles, duplicates, and inaccessible sources', () {
    final auto = rankAutoCatalogue([
      [HomeSection(title: 'Popular', items: [media('Popular film'), media('Already added', tmdbId: 12)]),
       HomeSection(title: 'Latest movies', items: [media('Newest'), media('Already Added'), media('Restricted', source: 'disabled'), media('Adult', adult: true), media('Manga', type: ProviderType.manga)]),
       HomeSection(title: 'Latest web series', items: [media('New show')])],
      [HomeSection(title: 'Movies', items: [media('Newest', source: 'second'), media('Another film')])],
    ], [manual('Already added', 12)], allowedSource: (id) => id != 'disabled');
    expect(auto.map((title) => title.name), ['Newest', 'New show', 'Popular film', 'Another film']);
    expect(auto[1].series, isTrue);
    expect(auto.first.automatic, isTrue);
    expect(auto.first.item.sourceId, 'fixture');
    expect(auto.first.item.url, media('Newest').url);
    expect(auto.first.poster, 'https://example.test/poster.png');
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
