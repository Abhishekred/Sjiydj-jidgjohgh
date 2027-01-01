import 'dart:async';

import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../core/ui/liquid_nav_glass.dart';
import '../../core/ui/nav_prefs.dart';

import '../../core/di/injector.dart';
import '../../core/admin/catalogue_ui_config.dart';
import '../../core/admin/catalogue_ui_sync.dart';
import '../../core/repository/curated_catalogue.dart';
import '../../core/repository/auto_catalogue_feed.dart';
import '../../core/mode/content_mode.dart';
import '../home/home_catalogue_prefs.dart';
import '../../core/admin/user_runtime_controls.dart';
import '../../core/profiles/viewer_profile.dart';
import '../detail/detail_screen.dart';
import '../notify/subscriptions_screen.dart';
import '../announce/announcement_sheet.dart';
import '../update/update_dialog.dart';
import '../community/community_sheet.dart';
import '../../core/announce/announcement_service.dart';
import 'catalogue_art.dart';
import 'catalogue_continue_watching.dart';

class CatalogueScreen extends StatefulWidget {
  const CatalogueScreen({
    super.key,
    this.active = true,
    this.deferStartupPrompts = false,
    this.showStartupPrompts = false,
    this.onSwitchCatalogue,
    this.continueWatching,
  });

  final bool active;
  final bool deferStartupPrompts;
  final bool showStartupPrompts;
  final VoidCallback? onSwitchCatalogue;
  final Widget? continueWatching;
  @override
  State<CatalogueScreen> createState() => _CatalogueScreenState();
}

class _CatalogueScreenState extends State<CatalogueScreen> {
  final repo = sl<CuratedCatalogue>();
  final scroll = ScrollController();
  final search = TextEditingController();
  final focus = FocusNode();
  Timer? debounce;
  Timer? _uiPoll;
  CatalogueUiConfig get ui => CatalogueUiConfig.current.value;
  void _uiChanged() { if (mounted) setState(() {}); }
  List<CuratedTitle> _manualSeries = [], _manualMovies = [], matches = [];
  List<CuratedTitle> _automatic = [];
  List<CuratedTitle> _queryMetadata = [], _queryProviders = [];
  bool _querySearching = false;
  bool _autoLoading = false;
  bool _startupChecked = false;
  String? _autoScope;
  String get _profileId => sl.isRegistered<ViewerProfileStore>()
      ? sl<ViewerProfileStore>().dataProfileId : 'default';
  bool _matchesQuery(CuratedTitle item, String term) =>
      item.name.toLowerCase().contains(term.toLowerCase());
  List<CuratedTitle> _merge(List<CuratedTitle> manual, {String? term,
      List<CuratedTitle> metadata = const [], List<CuratedTitle> providerResults = const []}) {
    final seen = CatalogueIdentityIndex();
    final curated = <CuratedTitle>[for (final title in manual) if (seen.add(title)) title];
    final q = term ?? query;
    final autoTitles = <CuratedTitle>[];
    if (platform == null) {
      for (final auto in _automatic) {
        if (!_matchesQuery(auto, q) ||
            !UserRuntimeControls.maySelect(auto.item.sourceId) ||
            !seen.add(auto)) continue;
        autoTitles.add(auto);
      }
    }
    final remote = <CuratedTitle>[
      for (final title in metadata)
        if (seen.add(title)) title,
      for (final title in providerResults)
        if (UserRuntimeControls.maySelect(title.item.sourceId) && seen.add(title)) title,
    ];
    if (q.isNotEmpty) return [...curated, ...autoTitles, ...remote];
    // Actual available release dates/years win. For sources without a date,
    // their Latest shelf is our fallback, not an artificial permanent pin.
    final combined = [...autoTitles, ...curated];
    final indexed = combined.indexed.toList();
    indexed.sort((a, b) {
      final byDate = b.$2.releaseRank.compareTo(a.$2.releaseRank);
      if (byDate != 0) return byDate;
      final byRank = a.$2.feedRank.compareTo(b.$2.feedRank);
      return byRank != 0 ? byRank : a.$1.compareTo(b.$1);
    });
    return [for (final item in indexed) item.$2];
  }
  List<CuratedTitle> get catalogue => _merge([..._manualSeries, ..._manualMovies]);

  AutoCatalogueFeed? get _feed => sl.isRegistered<AutoCatalogueFeed>() ? sl<AutoCatalogueFeed>() : null;
  void _onAutomaticRows() {
    if (!mounted || !widget.active) return;
    final items = _feed?.snapshot(_profileId) ?? const <CuratedTitle>[];
    if (!identical(_automatic, items)) setState(() => _automatic = items);
  }

  Future<void> _refreshAutomatic({bool force = false}) async {
    final feed = _feed;
    if (feed == null || !widget.active) return;
    final scope = _profileId;
    if (_autoScope != scope) {
      _automatic = [];
      _autoScope = scope;
    }
    _onAutomaticRows();
    if (_autoLoading) return;
    if (!mounted) return;
    setState(() => _autoLoading = true);
    try {
      final items = await feed.refresh(force: force, profileId: scope,
          preferredSourceId: HomeCataloguePrefs.sourceIdFor(ContentMode.anime));
      if (mounted && _profileId == scope) setState(() => _automatic = items);
    } catch (_) {
      // Manual catalogue remains available when provider refresh is offline.
    } finally {
      if (mounted) setState(() => _autoLoading = false);
    }
  }
  List<String> platforms = [];
  String? platform;
  String query = '';
  bool loading = true,
      failed = false,
      more = false,
      paging = false,
      pageError = false;
  bool searching = false, finding = false, searchError = false;
  int generation = 0, searchGeneration = 0, offset = 0;
  static const pageSize = 12;

  @override
  void initState() {
    super.initState();
    scroll.addListener(nearEnd);
    CatalogueUiConfig.current.addListener(_uiChanged);
    _feed?.revision.addListener(_onAutomaticRows);
    _uiPoll = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted && widget.active && ModalRoute.of(context)?.isCurrent == true) {
        unawaited(CatalogueUiSync.refresh());
        unawaited(_refreshAutomatic());
      }
    });
    unawaited(reload(forceAutomatic: false));
    _maybeStartLaunchChecks();
  }

  void _maybeStartLaunchChecks() {
    if (_startupChecked || !widget.showStartupPrompts || widget.deferStartupPrompts || !widget.active) return;
    _startupChecked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await maybeShowUpdateDialog(context);
      if (mounted) await maybeShowCommunitySheet(context);
      if (mounted && sl.isRegistered<AnnouncementService>()) await maybeShowAnnouncement(context);
    });
  }

  @override
  void didUpdateWidget(covariant CatalogueScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      if (failed) {
        unawaited(reload(forceAutomatic: false));
      } else {
        unawaited(_refreshAutomatic());
      }
    }
    _maybeStartLaunchChecks();
  }

  @override
  void dispose() {
    debounce?.cancel();
    _uiPoll?.cancel();
    CatalogueUiConfig.current.removeListener(_uiChanged);
    _feed?.revision.removeListener(_onAutomaticRows);
    focus.dispose();
    search.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> reload({bool forceAutomatic = true}) async {
    unawaited(CatalogueUiSync.refresh(force: true));
    final version = ++generation;
    final term = query;
    _queryProviders = [];
    _querySearching = false;
    setState(() {
      loading = true;
      failed = false;
      more = false;
      paging = false;
      pageError = false;
    });
    if (term.isNotEmpty) unawaited(_loadQueryResults(term, version));
    try {
      final (labels, shows, films) = await (
        repo.platforms(),
        repo.rail(kind: 'series', platform: platform, search: query),
        repo.page(
          kind: 'movie',
          platform: platform,
          search: query,
          limit: pageSize + 1,
        ),
      ).wait.timeout(const Duration(seconds: 20));
      if (!mounted || generation != version) return;
      if (platform != null && !labels.contains(platform)) {
        platform = null;
        await reload();
        return;
      }
      setState(() {
        platforms = labels;
        _manualSeries = shows;
        _manualMovies = films.take(pageSize).toList();
        offset = _manualMovies.length;
        more = films.length > pageSize;
        loading = false;
      });
      unawaited(_refreshAutomatic(force: forceAutomatic && platform == null && query.isEmpty));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.active) nearEnd();
      });
    } catch (_) {
      if (mounted && version == generation)
        setState(() {
          failed = true;
          loading = false;
        });
    }
  }

  void nearEnd() {
    if (query.isEmpty && widget.active && scroll.hasClients && scroll.position.extentAfter < 200 && !pageError)
      nextPage();
  }

  Future<void> nextPage() async {
    if (loading || paging || !more) return;
    final version = generation;
    setState(() {
      paging = true;
      pageError = false;
    });
    try {
      final batch = await repo.page(
        kind: 'movie',
        platform: platform,
        search: query,
        offset: offset,
        limit: pageSize + 1,
      ).timeout(const Duration(seconds: 15));
      if (!mounted || version != generation) return;
      final items = batch.take(pageSize).toList();
      final seen = CatalogueIdentityIndex();
      for (final title in _manualMovies) { seen.add(title); }
      setState(() {
        offset += items.length;
        _manualMovies.addAll(items.where(seen.add));
        more = batch.length > pageSize;
        paging = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.active) nearEnd();
      });
    } catch (_) {
      if (mounted && version == generation)
        setState(() {
          pageError = true;
          paging = false;
        });
    }
  }

  Future<void> _loadQueryResults(String term, int version) async {
    if (!mounted) return;
    setState(() => _querySearching = true);
    bool current() => mounted && version == generation && query == term;
    final metadataTask = () async {
      try {
        final items = await repo.searchMetadata(term);
        if (current()) setState(() => _queryMetadata = items);
      } catch (_) {}
    }();
    final providersTask = () async {
      try {
        await for (final batch in repo.searchAllProviders(term, abandoned: () => !current())) {
          if (!current()) break;
          if (batch.isNotEmpty) setState(() => _queryProviders.addAll(batch));
        }
      } catch (_) {}
    }();
    await Future.wait([metadataTask, providersTask]);
    if (current()) setState(() => _querySearching = false);
  }

  void find(String value) {
    final version = ++searchGeneration;
    final term = value.trim();
    debounce?.cancel();
    setState(() {
      matches = [];
      finding = term.isNotEmpty;
      searchError = false;
    });
    if (term.isEmpty) return;
    debounce = Timer(const Duration(milliseconds: 650), () async {
      List<CuratedTitle> local = [], metadata = [], providers = [];
      var localDone = false, remoteDone = false, providersDone = false, localFailed = false;
      bool current() => mounted && version == searchGeneration;
      void publish() {
        if (!current()) return;
        final merged = _merge(local, term: term, metadata: metadata, providerResults: providers);
        setState(() {
          matches = merged;
          finding = !localDone || !remoteDone || !providersDone;
          searchError = merged.isEmpty && !finding && localFailed;
        });
      }
      final localTask = () async {
        try { local = await repo.page(search: term, platform: platform, limit: 30)
            .timeout(const Duration(seconds: 10)); } catch (_) { localFailed = true; }
        localDone = true;
        publish();
      }();
      final remoteTask = () async {
        try { metadata = await repo.searchMetadata(term); } catch (_) {}
        remoteDone = true;
        publish();
      }();
      final providerTask = () async {
        try {
          await for (final batch in repo.searchAllProviders(term, abandoned: () => !current())) {
            if (!current()) break;
            providers.addAll(batch);
            publish();
          }
        } catch (_) {}
        providersDone = true;
        publish();
      }();
      await Future.wait([localTask, remoteTask, providerTask]);
    });
  }

  void hideSearch() {
    debounce?.cancel();
    searchGeneration++;
    focus.unfocus();
    setState(() {
      searching = false;
      matches = [];
      finding = false;
      searchError = false;
    });
  }

  void apply({String? label, required String term}) {
    hideSearch();
    platform = label;
    if (query != term) {
      _queryMetadata = [];
      _queryProviders = [];
      _querySearching = false;
    }
    query = term;
    if (scroll.hasClients) scroll.jumpTo(0);
    unawaited(reload(forceAutomatic: false));
  }

  void open(CuratedTitle title) {
    if (title.metadata) {
      if (UserRuntimeControls.state.value.isBanned) return;
    } else if (title.automatic && !UserRuntimeControls.maySelect(title.item.sourceId)) return;
    if (searching) hideSearch();
    Navigator.of(context).push(DetailScreen.route(title.item));
  }

  void seeAllShelf(String name, List<CuratedTitle> items) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => CatalogueSeeAllSeriesPage(items: List.of(items), heading: name),
    ));
  }

  Widget _seeAllButton(VoidCallback onTap) {
    if (!ui.glassBottom) {
      return TextButton(onPressed: onTap,
        child: const Text('See All', style: TextStyle(color: Colors.white)));
    }
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: _CatalogueGlassAction(
        label: 'See All',
        icon: Icons.chevron_right_rounded,
        onTap: onTap,
        highlighted: true,
        width: 104,
        height: 40,
      ),
    );
  }

  Widget heading(String name, {List<CuratedTitle>? items}) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 5),
      child: name == 'Trending'
          ? const CatalogueFireHeading()
          : Row(children: [
              Expanded(child: Text(items != null && ui.seriesCount ? '$name (${items.length})' : name,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 24, letterSpacing: .5))),
              if (items != null && ui.seriesSeeAll)
                _seeAllButton(() => seeAllShelf(name, items)),
            ]),
    ),
  );

  Widget rail(List<CuratedTitle> items, {required bool hero}) =>
      SliverToBoxAdapter(
        child: CatalogueRail(
          key: ValueKey((platform, query, hero, items.first.shelf)),
          items: items,
          hero: hero,
          onTap: open,
        ),
      );

  Widget status(String text, [VoidCallback? retry]) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: Center(
        child: retry == null
            ? Text(text, style: const TextStyle(color: Colors.white70))
            : TextButton(onPressed: retry, child: Text(text)),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    // Compute the merged snapshots once, not once per visible poster or tap.
    final visible = catalogue;
    final visibleSeries = visible.where((title) => title.shelf == CatalogueShelf.webSeries).toList();
    final visibleMovies = visible.where((title) => title.shelf == CatalogueShelf.movies).toList();
    final visibleAnime = visible.where((title) => title.shelf == CatalogueShelf.anime).toList();
    final searchResults = query.isEmpty ? const <CuratedTitle>[] : _merge(
      [..._manualSeries, ..._manualMovies], term: query,
      metadata: _queryMetadata, providerResults: _queryProviders,
    );
    final resultsVisible = searching && search.text.trim().isNotEmpty;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: const Color(0xffe50914),
        foregroundColor: Colors.white,
        automaticallyImplyLeading: false,
        titleSpacing: 12,
        toolbarHeight: 49,
        title: const Text(
          'AnimePlex',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
        ),
        actions: [
          IconButton(
            tooltip: 'Notifications',
            icon: const Icon(Icons.notifications_rounded),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const SubscriptionsScreen(),
            )),
          ),
          if (widget.onSwitchCatalogue != null)
            IconButton(
              tooltip: 'Switch catalogue',
              icon: const Icon(Icons.swap_horiz),
              onPressed: widget.onSwitchCatalogue,
            ),
          IconButton(
            tooltip: searching ? 'Close search' : 'Search catalogue',
            icon: Icon(searching ? Icons.close : Icons.search),
            onPressed: () {
              if (searching) {
                hideSearch();
                return;
              }
              search.text = query;
              setState(() => searching = true);
              if (query.isNotEmpty) find(query);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && searching) focus.requestFocus();
              });
            },
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
            if (searching)
              ColoredBox(
                color: const Color(0xff111111),
                child: TextField(
                  controller: search,
                  focusNode: focus,
                  textInputAction: TextInputAction.search,
                  style: const TextStyle(color: Colors.white),
                  onChanged: find,
                  onSubmitted: (value) =>
                      apply(label: null, term: value.trim()),
                  decoration: const InputDecoration(
                    hintText: 'Search...',
                    hintStyle: TextStyle(color: Colors.white60),
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                ),
              ),
            Expanded(
              child: Stack(
                children: [
                  RefreshIndicator(
                    onRefresh: () => reload(),
                    child: CustomScrollView(
                      controller: scroll,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: [
                        if (platforms.isNotEmpty)
                          SliverToBoxAdapter(
                            child: SizedBox(
                              height: 50,
                              child: ListView(
                                scrollDirection: Axis.horizontal,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                children: [
                                  for (final p in <String?>[...platforms, null])
                                    Padding(
                                      padding: const EdgeInsets.only(right: 10),
                                      child: ChoiceChip(
                                        selected: p == platform,
                                        showCheckmark: false,
                                        label: Text(p ?? 'ALL'),
                                        shape: const StadiumBorder(),
                                        side: BorderSide.none,
                                        backgroundColor: const Color(
                                          0xffe5e5e5,
                                        ),
                                        selectedColor: const Color(0xffe50914),
                                        labelStyle: TextStyle(
                                          color: p == platform
                                              ? Colors.white
                                              : Colors.black,
                                          fontWeight: FontWeight.bold,
                                        ),
                                        onSelected: (_) =>
                                            apply(label: p, term: query),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        if (query.isNotEmpty)
                          SliverToBoxAdapter(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                onPressed: () =>
                                    apply(label: platform, term: ''),
                                icon: const Icon(Icons.close, size: 16),
                                label: Text(query),
                              ),
                            ),
                          ),
                        if (platform == null && query.isEmpty)
                          widget.continueWatching ?? const CatalogueContinueWatching(),
                        if (loading)
                          const SliverToBoxAdapter(child: CatalogueShimmer())
                        else if (failed && query.isEmpty)
                          status(
                            'Could not load catalogue. Tap to retry.',
                            () => reload(),
                          )
                        else ...[
                          if (query.isNotEmpty) ...[
                            heading('Search results'),
                            if (searchResults.isNotEmpty)
                              SliverPadding(
                                padding: const EdgeInsets.symmetric(horizontal: 10),
                                sliver: SliverGrid.builder(
                                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: ui.movieColumns,
                                    crossAxisSpacing: 12, mainAxisSpacing: 12, mainAxisExtent: 214,
                                  ),
                                  itemCount: searchResults.length,
                                  itemBuilder: (_, i) => CatalogueTile(
                                    key: ValueKey((searchResults[i].item.sourceId, searchResults[i].url)),
                                    title: searchResults[i], height: 170,
                                    showRating: true, onTap: () => open(searchResults[i]),
                                  ),
                                ),
                              ),
                            if (_querySearching) status('Searching all sources…')
                            else if (searchResults.isEmpty) status('No titles found.'),
                          ] else ...[
                          if (visibleSeries.isNotEmpty) ...[
                            heading('Web Series', items: visibleSeries),
                            rail(visibleSeries, hero: false),
                          ],
                          if (visibleAnime.isNotEmpty) ...[
                            heading('Anime', items: visibleAnime),
                            rail(visibleAnime, hero: false),
                          ],
                          if (visibleMovies.isNotEmpty) ...[
                            heading('Movies'),
                            SliverPadding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              sliver: SliverGrid.builder(
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount: ui.movieColumns,
                                      crossAxisSpacing: 12,
                                      mainAxisSpacing: 12,
                                      mainAxisExtent: 214,
                                    ),
                                itemCount: visibleMovies.length,
                                itemBuilder: (_, i) => CatalogueTile(
                                  key: ValueKey((visibleMovies[i].item.sourceId, visibleMovies[i].url)),
                                  title: visibleMovies[i],
                                  height: 170,
                                  showRating: true,
                                  onTap: () => open(visibleMovies[i]),
                                ),
                              ),
                            ),
                          ],
                          if (_autoLoading && platform == null && query.isEmpty)
                            status('Checking for latest titles…'),
                          if (!_autoLoading && visibleSeries.isEmpty &&
                              visibleMovies.isEmpty && visibleAnime.isEmpty)
                            status(
                              platform == null && query.isEmpty
                                  ? 'No published titles yet.'
                                  : 'No titles found.',
                            ),
                          if (paging)
                            const SliverToBoxAdapter(child: CatalogueShimmer())
                          else if (pageError)
                            status(
                              'Could not load more movies. Retry',
                              nextPage,
                            )
                          else if (visibleMovies.isNotEmpty && !more)
                            status('No more movies'),
                          ],
                        ],
                        SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 12)),
                      ],
                    ),
                  ),
                  if (resultsVisible) ...[
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: hideSearch,
                      ),
                    ),
                    Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 300),
                        child: Material(
                          color: const Color(0xff111111),
                          child: finding && matches.isEmpty
                              ? const LinearProgressIndicator()
                              : matches.isEmpty
                              ? ListTile(
                                  title: Text(
                                    searchError
                                        ? 'Search unavailable. Tap to retry.'
                                        : 'No matches',
                                    style: const TextStyle(color: Colors.white),
                                  ),
                                  onTap: searchError
                                      ? () => find(search.text)
                                      : null,
                                )
                              : ListView.builder(
                                  shrinkWrap: true,
                                  itemCount: matches.length + (finding ? 1 : 0),
                                  itemBuilder: (_, i) {
                                    if (i == matches.length) return const ListTile(title: Text('Searching all sources…', style: TextStyle(color: Colors.white70)));
                                    final t = matches[i];
                                    return ListTile(
                                      leading: SizedBox(
                                        width: 40,
                                        height: 60,
                                        child: CatalogueImage(url: t.poster, headers: t.posterHeaders),
                                      ),
                                      title: Text(
                                        t.name,
                                        style: const TextStyle(
                                          color: Colors.white,
                                        ),
                                      ),
                                      onTap: () => open(t),
                                    );
                                  },
                                ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}


GlassQuality get _catalogueGlassQuality => sl.isRegistered<NavPrefs>()
    ? sl<NavPrefs>().glassQuality
    : NavPrefs.defaultGlassQuality;

/// Standalone series grid keeps its own back and scroll-to-top controls.
/// The existing remote glass switch styles this page as well as Catalogue Home.
class CatalogueSeeAllSeriesPage extends StatefulWidget {
  const CatalogueSeeAllSeriesPage({super.key, required this.items, this.heading = 'Web Series'});
  final String heading;
  final List<CuratedTitle> items;

  @override
  State<CatalogueSeeAllSeriesPage> createState() => _CatalogueSeeAllSeriesPageState();
}

class _CatalogueSeeAllSeriesPageState extends State<CatalogueSeeAllSeriesPage> {
  final _scroll = ScrollController();
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    unawaited(CatalogueUiSync.refresh());
    _poll = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        unawaited(CatalogueUiSync.refresh());
      }
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _top() {
    if (_scroll.hasClients) {
      unawaited(_scroll.animateTo(0, duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic));
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<CatalogueUiConfig>(
    valueListenable: CatalogueUiConfig.current,
    builder: (context, ui, _) {
      final glass = ui.glassBottom;
      return Scaffold(
        backgroundColor: Colors.black,
        extendBody: glass,
        appBar: AppBar(
          backgroundColor: const Color(0xffe50914),
          foregroundColor: Colors.white,
          title: Text(ui.seriesCount ? '${widget.heading} (${widget.items.length})' : widget.heading),
        ),
        body: SafeArea(
          bottom: !glass,
          child: GridView.builder(
            controller: _scroll,
            padding: EdgeInsets.fromLTRB(10, 10, 10,
              glass ? 96 + MediaQuery.viewPaddingOf(context).bottom : 10),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3, crossAxisSpacing: 12, mainAxisSpacing: 12,
              mainAxisExtent: 214),
            itemCount: widget.items.length,
            itemBuilder: (_, i) => CatalogueTile(
              title: widget.items[i], height: 170, showRating: true,
              onTap: () => Navigator.of(context).push(
                DetailScreen.route(widget.items[i].item)),
            ),
          ),
        ),
        bottomNavigationBar: glass ? SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Row(children: [
            Expanded(child: LayoutBuilder(builder: (context, constraints) =>
              _CatalogueGlassAction(
                label: 'Return to Home',
                icon: Icons.arrow_back_rounded,
                iconFirst: true,
                onTap: () { Navigator.of(context).maybePop(); },
                width: constraints.maxWidth,
                height: 54,
              ),
            )),
            const SizedBox(width: 8),
            GlassButton(
              icon: const Icon(Icons.vertical_align_top_rounded, color: Colors.white),
              label: 'Scroll to top',
              onTap: _top,
              width: 56,
              height: 56,
              quality: _catalogueGlassQuality,
              settings: liquidNavGlassSettings(0, glassVisibility: 0),
              isStationary: true,
            ),
          ]),
        ) : null,
      );
    },
  );
}


/// Rounded-square glass actions avoid the distorted, stretched oval lens
/// produced by the previous wide GlassButton. Motion is disabled on request.
class _CatalogueGlassAction extends StatefulWidget {
  const _CatalogueGlassAction({
    required this.label, required this.icon, required this.onTap,
    required this.width, required this.height,
    this.highlighted = false, this.iconFirst = false, this.iconOnly = false,
  });
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final double width, height;
  final bool highlighted, iconFirst, iconOnly;

  @override
  State<_CatalogueGlassAction> createState() => _CatalogueGlassActionState();
}

class _CatalogueGlassActionState extends State<_CatalogueGlassAction>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(
    vsync: this, duration: const Duration(milliseconds: 1800),
  );
  bool _pressed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.highlighted && !MediaQuery.disableAnimationsOf(context)) {
      if (!_motion.isAnimating) _motion.repeat(reverse: true);
    } else {
      _motion.stop();
      _motion.value = 0;
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(widget.highlighted ? 15 : 18);
    final icon = Icon(widget.icon, color: Colors.white, size: 20);
    final text = Text(widget.label, overflow: TextOverflow.ellipsis,
      style: TextStyle(color: Colors.white, fontSize: widget.highlighted ? 13 : 15,
        fontWeight: FontWeight.w600));
    return Semantics(
      button: true,
      label: widget.label,
      child: AnimatedBuilder(
        animation: _motion,
        builder: (context, _) {
          final glow = widget.highlighted ? _motion.value : 0.0;
          return AnimatedScale(
            scale: _pressed ? .95 : 1,
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero : const Duration(milliseconds: 160),
            child: ClipRRect(
              borderRadius: radius,
              child: Stack(children: [
                // Keep the existing liquid-glass renderer underneath the
                // rounded edge and interactive highlight, not an opaque fill.
                GlassButton(
                  icon: widget.iconOnly ? icon : Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: widget.iconFirst
                        ? [icon, const SizedBox(width: 8), text]
                        : [text, icon],
                  ),
                  label: widget.label,
                  onTap: widget.onTap,
                  width: widget.width,
                  height: widget.height,
                  quality: _catalogueGlassQuality,
                  settings: liquidNavGlassSettings(0, glassVisibility: 0),
                  shape: LiquidRoundedSuperellipse(borderRadius: widget.highlighted ? 15 : 18),
                  isStationary: true,
                ),
                Positioned.fill(child: IgnorePointer(child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Colors.white.withValues(alpha: .04 + glow * .12),
                        Colors.transparent],
                    ),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: .23 + glow * .40),
                      width: widget.highlighted ? 1.3 : 1,
                    ),
                  ),
                ))),
                Positioned.fill(child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: radius,
                    excludeFromSemantics: true,
                    onHighlightChanged: (value) => setState(() => _pressed = value),
                    onTap: widget.onTap,
                  ),
                )),
              ]),
            ),
          );
        },
      ),
    );
  }
}
