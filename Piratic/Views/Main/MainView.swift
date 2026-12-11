import SwiftUI
import PiraticUI
import KinoPubBackend

/// A Home-style section's stack: Home, Movies, Series and the kind pages — `MainView` as
/// the root of the tab's `RouteStack`.
///
/// The stack is here, not in `MainView`: the page observes its catalog, which publishes
/// many times while a launch fills the rows (cache, then each shelf, then artwork), and
/// a stack built in the page's body was rebuilt on every one of them — on a guest
/// launch, twice within 2 ms. Two rebuilds in one frame is what SwiftUI warns about as
/// `Update NavigationAuthority bound path tried to update multiple times per frame` and
/// `Update NavigationRequestObserver …` (Sasha's Mac, 2026-12-07). This view reads
/// nothing the catalog changes, so the stack is evaluated with the section and the page
/// re-renders inside it alone.
struct MainStack: View {
  private let tab: NavigationTabs
  private let catalog: () -> HomeCatalog
  private let settings: AnyView?
#if os(iOS) || os(visionOS)
  /// Pushed from iPhone's More list rather than a tab's root. Read here, outside the
  /// page's own stack: inside it the page is always that stack's root.
  @Environment(\.isPresented) private var isPushed
#endif

  init(tab: NavigationTabs = .home,
       catalog: @autoclosure @escaping () -> HomeCatalog,
       settings: AnyView? = nil) {
    self.tab = tab
    self.catalog = catalog
    self.settings = settings
  }

  var body: some View {
    RouteStack(tab: tab, zoom: true) {
#if os(iOS) || os(visionOS)
      MainView(tab: tab, catalog: catalog(), settings: settings, isPushed: isPushed)
#else
      MainView(tab: tab, catalog: catalog(), settings: settings)
#endif
    }
  }
}

struct MainView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @EnvironmentObject var authState: AuthState
  @Environment(\.appContext) var appContext
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scenePhase
#if os(iOS) || os(visionOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif

  private let tab: NavigationTabs
  @StateObject private var catalog: HomeCatalog
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  @ObservedObject private var sectionStore = SectionVisibilityStore.shared
  @AppStorage(FeatureFlag.homeBanner.defaultsKey) private var homeBannerEnabled = true
  /// Settings › Diagnostics: off stops a banner trailer that is playing, at once.
  @AppStorage(FeatureFlag.homeHeroTrailer.defaultsKey) private var homeHeroTrailerEnabled = true
  /// «Позже» on Home's connect card (`SourceConnectCard`): put away for good.
  @AppStorage(SourceConnection.cardDismissedKey) private var sourceConnectDismissed = false

  /// Home without any source connected (Sasha, 2026-12-03): the page shows TMDB's lists
  /// and offers kino.pub above them until it is connected or put away.
  private var showsSourceConnect: Bool {
    tab == .home && catalog.isGuest && !sourceConnectDismissed && !heroOffersConnect
  }

  /// The hero is up as the carousel, whose second button is the connect offer. The
  /// contained banner (carousel off) has no such button, so the card stays then. Its
  /// skeleton counts: it draws the same button, and a card shown only while the page
  /// loads pushed the shelves down and then took itself away (Sasha, 2026-12-04).
  private var heroOffersConnect: Bool {
    catalog.supportsHeroBanner && homeBannerEnabled && FeatureFlags.homeHeroCarouselEnabled
      && (!catalog.bannerCards.isEmpty || !catalog.hasFetched)
  }

  /// The guest hero's second button: the connect offer, in the banner itself (Sasha,
  /// 2026-12-03). The card above the rows stays only for a page with no hero.
  private var heroConnect: (label: String, action: () -> Void)? {
    guard catalog.isGuest else { return nil }
    return (label: "Source_Connect".localized, action: { SourceConnection.shared.connect() })
  }

  /// The hero's Bookmarks menu; none for a TMDB title, which has no kino.pub folders.
  private var heroBookmarks: ((MediaCard) -> [MediaCardContextEntry])? {
    guard !catalog.isGuest else { return nil }
    return { card in
      menuEntries(for: card, surface: .banner, isContinueWatching: false)
        .filter { $0.id == MediaCardContextMenus.bookmarksMenuID || $0.id == MediaCardContextEntry.quickBookmarkID }
    }
  }

  /// The guest hero's «Инфо» and Details: the TMDB title's page, nothing to play.
  private func openGuestTitle(_ card: MediaCard) -> Bool {
    guard let item = catalog.guestItem(for: card.id) else { return false }
    navigationState.push(Route.details(item))
    return true
  }
  /// The hero's title on screen, kept here so back from a pushed page it is the same one.
  @State private var heroIndex = 0
  @State private var heroPendingPlayID: Int?
  @State private var heldHero: HomeHero?
  /// Whether the hero's picture is under the bar, for the Mac's toolbar title.
  @State private var heroPhase = HomeHeroPhase()
  /// Pushed, not a tab's root: iPhone's More list pushes Movies and the rest
  /// (`MainStack` reads it).
  private let isPushed: Bool
  /// The Settings sheet the hero's gear opens on iPhone, as Library's gear does.
  private let settings: AnyView?
  @State private var showsSettings = false

  /// Watch Now, Movies, or Series — same `MediaRowsView` stack of SwiftUI
  /// `Section(title) { rail }` shelves. On tvOS the rail is a TVUIKit representable;
  /// iOS/macOS keep SwiftUI cards. The catalog's `contentType` is what differs:
  /// `nil` is Watch Now (Continue Watching plus the configured shelves);
  /// `.movie` / `.serial` are the typed shelves.
  init(tab: NavigationTabs = .home,
       catalog: @autoclosure @escaping () -> HomeCatalog,
       settings: AnyView? = nil,
       isPushed: Bool = false) {
    self.tab = tab
    self.settings = settings
    self.isPushed = isPushed
    _catalog = StateObject(wrappedValue: catalog())
  }

  private var title: LocalizedStringKey {
    switch tab {
    case .movies: "Movies"
    case .series: "Series"
    case .shelf(let shelf): LocalizedStringKey(shelf.title)
    default: "Home"
    }
  }

  /// Window › keeps the page's name even while the hero hides the visible toolbar title.
  private var windowTitle: String {
    switch tab {
    case .movies: "Movies".localized
    case .series: "Series".localized
    case .shelf(let shelf): shelf.title
    default: "Home".localized
    }
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    // No page-level material and no `backgroundExtensionEffect` on any platform.
    //
    // That modifier duplicates the view into *mirrored, blurred copies* laid into
    // whatever safe area is free. It exists for the detail column of a
    // `NavigationSplitView`, so artwork can bleed under an overlaying sidebar or
    // inspector. This app has no split view at all, and our sidebars are meant to
    // displace content, not float over it — so there is nothing for the copies to
    // sit behind. What it produced instead was mirrored rows smeared into the
    // navigation and tab bars, and, on a failed or empty load, a mirrored copy of
    // the error placeholder. The native Apple TV app does not do this.
    //
    // The navigation bar is likewise left to the system: on 26 it is already
    // Liquid Glass with the scroll-edge effect.
    rowsView
      .environment(\.scrollMemory, catalog.scrollMemory)
      // Anime / Cartoons / Documentaries pages: every cover would say the page's own
      // kind, so the caption names the next genre (`CatalogKind.redundantCaptionGenreID`).
      .environment(\.catalogCaptionOmittedGenreIDs,
                   catalog.kind?.redundantCaptionGenreID.map { [$0] } ?? [])
      .modifier(PageTitle(title: title, windowTitle: windowTitle, isBlank: titleIsBlank, heroPhase: heroPhase))
#if !os(tvOS)
      // The banner's trailer (`HomeHeroTrailer`): the carousel reads it from the
      // environment, the bar's sound / expand pair reads it in its own modifier.
      .environment(\.heroVideo, homeTrailer)
      .modifier(HomeHeroTrailerToolbar(source: homeTrailer, showsSound: !isPhoneWidth))
#endif
#if os(iOS) || os(visionOS)
      .modifier(HeroNavigationChrome(isActive: showsHeroChrome,
                                     isPushedOverHero: rowsHero != nil && isPushed))
#endif
#if os(macOS)
      .macToolbarSearch()
#endif
      .handleError(state: $errorHandler.state)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await catalog.fetch()
#if DEBUG
        // `-PIRATICDemoErrorToast "<text>"`: raise the error toast over a loaded Home
        // for screenshots (with `-PIRATICStatusToastSeconds 60` to keep it up).
        if let demo = UserDefaults.standard.string(forKey: "PIRATICDemoErrorToast") {
          errorHandler.setMessage(demo)
        }
#endif
      }
      .onAppear {
        catalog.repaintFromLocalProgress()
        // Back from a pushed page (the «Продолжить» list, a detail page): `.task` does not
        // run again, so a row older than its minute is asked for here.
        if catalog.includesContinueWatching {
          Task { await catalog.refreshContinueWatching(onlyIfStale: true) }
        }
        flushWatchMarks()
      }
      .onChange(of: scenePhase) { _, phase in
        guard phase == .active else { return }
        returnedToForeground()
      }
#if os(macOS)
      // A Mac window stays `.active` while another app is in front, so switching back
      // never moved `scenePhase`: a title finished on the iPhone kept its card (Sasha,
      // 2026-12-09). The app coming forward is the Mac's foreground.
      // Only the row's refresh: Cmd-Tab is frequent, and nothing local changed meanwhile,
      // so no repaint of every mounted page.
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
        guard catalog.includesContinueWatching else { return }
        Task { await catalog.refreshContinueWatching(onlyIfStale: true) }
      }
#endif
      .onChange(of: homeBannerEnabled) { _, _ in
        catalog.applyHomeBannerVisibility()
      }
#if !os(tvOS)
      .onChange(of: homeHeroTrailerEnabled) { _, enabled in
        if !enabled { catalog.heroTrailer.stopAll() }
      }
#endif
      .task {
        await cardMenu.refreshFolders()
      }
      .mediaCardNewFolderAlert(cardMenu)
      .onReceive(PlaybackLauncher.shared.$pendingHeroID.removeDuplicates()) { id in
        heroPendingPlayID = heldHero == nil ? nil : id
        if id == nil { heldHero = nil }
      }
#if os(iOS) || os(visionOS)
      .sheet(isPresented: $showsSettings) {
        settings
          .environment(\.isSettingsSheet, true)
      }
#endif
  }

  /// Foreground: local progress now, the watching lists again once the row is past its
  /// minute (another device may have finished or started something), pending marks out.
  private func returnedToForeground() {
    catalog.repaintFromLocalProgress()
    Task { await catalog.refreshContinueWatching(onlyIfStale: true) }
    flushWatchMarks()
  }

  /// Watch positions the server did not take last time (offline, the app killed
  /// mid-request) go out at launch and on every return to the foreground.
  private func flushWatchMarks() {
    // No kino.pub session: the marks wait for one instead of each going out to a 401.
    guard (AppContext.shared.accessTokenService.token() as AccessToken?) != nil,
          !AuthState.isReconcilingAccount else { return }
    let service = AppContext.shared.actionsService
    Task.detached(priority: .utility) { await WatchMarkOutbox.shared.flush(using: service) }
  }

  /// Nothing on screen until the rows arrive, then a spinner if the wait drags on —
  /// the Apple TV app's own loading behaviour. A failed cold start (nothing cached,
  /// every shelf errored) gets a retry state instead of a blank page.
  @ViewBuilder
  var rowsView: some View {
#if os(tvOS)
    if FeatureFlags.tvPageSections {
      page
    } else {
      legacyRowsView
    }
#else
    legacyRowsView
#endif
  }

#if os(tvOS)
  /// One collection for the whole tab. Rows become typed sections; the column count is
  /// the section template's default (posters 6, stills 5) — change it there, once.
  private var page: some View {
    TVPage(
      sections: pageSections,
      status: pageStatus,
      accessibilityID: "piratic.page.\(tab)",
      onSelect: { section, item in
        if case .chip(let chip) = item {
          handleChipSelection(chip)
          return
        }
        if case .tile(let tile) = item, section.id == HomeCatalog.liveTVRowID {
          if let id = Int(tile.id),
             let channel = catalog.liveChannels.first(where: { $0.id == id }) {
            navigationState.push(.livePlayer(channel, token: UUID()))
          }
          return
        }
        // A TMDB title (`ExternalTitle`, ids ≤ -1e9) opens its page too: Home without kino.pub.
        guard let card = item.card, card.id > 0 || ExternalTitle(itemID: card.id) != nil else { return }
        // The hero's Details opens the title, whatever a card's own Select would do.
        // No zoom: the banner has no matched source; a shelf poster behind it would
        // be the zoom origin and crashed on iPhone Duo (CVPixelBuffer -6680).
        if section.id == Self.heroSectionID {
          // The guest hero's second button is the connect offer (`heroLabels.details`).
          if catalog.isGuest, ExternalTitle(itemID: card.id) != nil {
            SourceConnection.shared.connect()
            return
          }
          navigationState.push(Route.detailsFromBanner(card.itemID))
          return
        }
        // Only a horizontal tile plays — the shape the row draws, which its first card
        // decides; a poster opens the title page (Sasha, 2026-12-06).
        if card.primaryAction == .play, section.kind == .still {
          cardMenu.play(card, navigation: navigationState)
        } else if card.opensCollection {
          navigationState.push(Route.collection(CollectionMediaCard.routeCollection(from: card)))
        } else if let item = catalog.guestItem(for: card.id) {
          navigationState.push(Route.details(item))
        } else {
          navigationState.push(Route.detailsById(card.id))
        }
      },
      onNearEnd: { section in
        guard isUncovered else { return }
        catalog.loadMore(rowID: section.id)
      },
      contextMenuProvider: { card in
        guard !card.opensCollection else { return [] }
        // A TMDB card on guest Home: no kino.pub item behind it to play or bookmark; its
        // page and Change Images, as on the rows.
        if ExternalTitle(itemID: card.id) != nil {
          return MediaCardContextMenus.externalEntries(for: card, menu: cardMenu,
                                                       onGoToTitle: { _ = openGuestTitle(card) },
                                                       openURL: { openURL($0) })
        }
        return menuEntries(for: card, surface: .shelf, isContinueWatching: card.isLandscape)
      },
      onPlay: { card in
        if openGuestTitle(card) { return }
        cardMenu.play(card, navigation: navigationState)
      },
      heroBookmarkEntries: heroBookmarks,
      onRetry: {
        Task { await catalog.refresh() }
      },
      prefersFirstPosterFocus: DebugLaunch.focusFirstPoster,
      returnsToTopOnMenu: true
    )
    // The page spans the screen — under the tab bar too, the way a UIKit tab's content
    // does: the bar's region comes back to the collection as its top inset, rows scroll
    // beneath the bar, and the bar can hide and reveal from that scroll. Sections apply
    // the 80 pt HIG side insets; a rail's trailing peek runs out to the screen edge.
    .ignoresSafeArea()
  }

  /// Continue Watching: five 16:9 stills across (HIG 5-column, 320 at 1920). Titles
  /// stay under the tile at rest (`.always`), and focus is the system's — no overlay
  /// scale on top of it.
  static let continueWatchingColumns = 5
  /// Every other still row: the same HIG 5-column (320 at 1920). The detail page's
  /// episode and version rails take it too (Sasha, 2026-10-04).
  static let stillColumns = 4

  /// The Home banner as the page's first row: the same sampled `bannerCards` the
  /// SwiftUI path draws (six at most), with their title logos, each once
  /// (`TVPageSection.banner`).
  private static let bannerSectionID = "home-banner"
  /// The same titles as one full-screen carousel (`FeatureFlags.homeHeroCarouselEnabled`).
  /// Only once there are titles: an empty hero would be inert space above the first row.
  private static let heroSectionID = "home-hero"

  private var pageSections: [TVPageSection] {
    var result: [TVPageSection] = []
    if catalog.supportsHeroBanner && homeBannerEnabled && FeatureFlags.homeHeroCarouselEnabled {
      let features = catalog.bannerCards.isEmpty
        ? (0..<2).map { idx in
            TVPageFeature(card: MediaCard.placeholder(id: -201 - idx))
          }
        : bannerFeatures
      result.append(.hero(id: Self.heroSectionID, TVPageHero(features: features, labels: heroLabels)))
    } else if catalog.supportsHeroBanner && homeBannerEnabled {
      let banner = catalog.bannerCards
      if !banner.isEmpty {
        result.append(.banner(id: Self.bannerSectionID, features: bannerFeatures))
      } else {
        result.append(
          .banner(id: Self.bannerSectionID,
                  features: (0..<2).map { idx in
                    TVPageFeature(card: MediaCard.placeholder(id: -101 - idx))
                  })
        )
      }
    }

    if showsSourceConnect {
      result.append(sourceConnectSection)
    }

    // Movies / Series keep genre shortcut chips under Continue Watching.
    // Home no longer shows Catalog / Подборки / … pills — they jumped to Catalog and
    // wiped active filters (Sasha, 2026-11-14).
    let showsQuickPresets = (tab == .movies || tab == .series)
    var insertedQuickPresets = false
    for row in homeRows {
      if row.cards.first?.isLandscape == true {
        let columns = row.id == HomeCatalog.continueWatchingRowID ? Self.continueWatchingColumns : Self.stillColumns
        let caption: TVPageCaption = row.id == HomeCatalog.continueWatchingRowID ? .always : .onFocus
        // Continue Watching: the runtime and the bar on the focused card only, as the
        // player's small cards have them (Sasha, 2026-10-26).
        result.append(.stills(id: row.id, title: row.title, count: row.count, columns: columns,
                              caption: caption,
                              overlayOnFocus: row.id == HomeCatalog.continueWatchingRowID,
                              cards: row.cards))
      } else {
        // Poster rails — Watch Now, Movies, Series alike — have no title or year under the art,
        // not even on focus (Sasha, 2026-10-06): that is `TVPageSection.posters`' own caption for
        // a rail. Catalog / collection / profile grids name every cover.
        result.append(.posters(id: row.id, title: row.title, count: row.count, cards: row.cards))
      }

      if showsQuickPresets, row.id == HomeCatalog.continueWatchingRowID {
        result.append(quickPresetsSection)
        insertedQuickPresets = true
      }
    }

    if showsQuickPresets, !insertedQuickPresets, !homeRows.isEmpty {
      let insertIndex = min(result.count, (catalog.supportsHeroBanner && homeBannerEnabled) ? 1 : 0)
      result.insert(quickPresetsSection, at: insertIndex)
    }

    if tab == .home,
       catalog.activeHomeSections.contains(where: { $0.id == HomeCatalog.liveTVRowID }),
       !catalog.liveChannels.isEmpty {
      result.append(
        .tiles(
          id: HomeCatalog.liveTVRowID,
          title: "Спортивные и ТВ-каналы",
          count: "\(catalog.liveChannels.count)",
          columns: TVChannelsView.columns,
          flow: .rail,
          tiles: catalog.liveChannels.map { TVChannelsView.tile(for: $0) }
        )
      )
    }

    if !homeRows.isEmpty {
      result.append(footerActionsSection)
    }

    return result
  }

#endif

  private var sourceConnectHeader: AnyView? {
#if os(tvOS)
    nil // tvOS offers it as the page's chips (`sourceConnectSection`).
#else
    showsSourceConnect ? AnyView(SourceConnectCard()) : nil
#endif
  }

#if os(tvOS)
  private static let sourceConnectChipID = "source-connect-kinopub"
  private static let sourceLaterChipID = "source-connect-later"

  /// The same offer as iOS's and the Mac's `SourceConnectCard`, as the page's own chips.
  private var sourceConnectSection: TVPageSection {
    .chips(id: "source-connect", title: "Source_ConnectTitle".localized, chips: [
      TVPageChip(id: Self.sourceConnectChipID, title: "Source_ConnectKinoPub".localized, systemImage: "link"),
      TVPageChip(id: Self.sourceLaterChipID, title: "Source_Later".localized, systemImage: "xmark"),
    ])
  }

  private var quickPresetsSection: TVPageSection {
    let chips: [TVPageChip]
    switch tab {
    case .movies:
      chips = [
        TVPageChip(id: "preset-movies-catalog", title: "Все фильмы в Каталоге", systemImage: "square.grid.2x2"),
        TVPageChip(id: "preset-4k", title: "4K UHD", systemImage: "4k.tv"),
        TVPageChip(id: "preset-movies-scifi", title: "Фантастика и Фэнтези", systemImage: "sparkles"),
        TVPageChip(id: "preset-movies-thriller", title: "Триллеры и Детективы", systemImage: "eye"),
        TVPageChip(id: "preset-movies-action", title: "Боевики", systemImage: "flame"),
        TVPageChip(id: "preset-movies-comedy", title: "Комедии", systemImage: "face.smiling"),
        TVPageChip(id: "preset-movies-drama", title: "Драмы", systemImage: "theatermasks"),
        TVPageChip(id: "preset-movies-horror", title: "Ужасы", systemImage: "moon.stars"),
        TVPageChip(id: "preset-cartoons", title: "Мультфильмы", systemImage: "paintbrush"),
        TVPageChip(id: "preset-movies-docu", title: "Документальные", systemImage: "globe"),
        TVPageChip(id: "preset-movies-standup", title: "Стендап", systemImage: "music.mic"),
      ]
    case .series:
      chips = [
        TVPageChip(id: "preset-series-catalog", title: "Все сериалы в Каталоге", systemImage: "square.grid.2x2"),
        TVPageChip(id: "preset-series-watchers", title: "По подписчикам", systemImage: "person.2"),
        TVPageChip(id: "preset-series-finished", title: "Завершённые целиком", systemImage: "checkmark.seal"),
        TVPageChip(id: "preset-series-crime", title: "Детективы и Криминал", systemImage: "magnifyingglass"),
        TVPageChip(id: "preset-series-scifi", title: "Фантастика и Фэнтези", systemImage: "sparkles"),
        TVPageChip(id: "preset-series-drama", title: "Драмы", systemImage: "theatermasks"),
        TVPageChip(id: "preset-series-comedy", title: "Комедии и Ситкомы", systemImage: "face.smiling"),
        TVPageChip(id: "preset-anime", title: "Аниме", systemImage: "wand.and.stars"),
        TVPageChip(id: "preset-series-dorama", title: "Дорамы", systemImage: "heart.text.square"),
        TVPageChip(id: "preset-series-docu", title: "Док. сериалы", systemImage: "globe"),
        TVPageChip(id: "preset-series-tvshows", title: "ТВ-шоу и Передачи", systemImage: "tv"),
      ]
    default:
      chips = []
    }
    return .chips(id: "home-quick-presets", title: nil, chips: chips)
  }

  private var footerActionsSection: TVPageSection {
    var chips: [TVPageChip] = []
    if catalog.hasMoreSections {
      chips.append(
        TVPageChip(id: "footer-load-more",
                   title: "Показать ещё секции",
                   systemImage: "plus.circle")
      )
    }
    if tab == .home {
      let excludeConcerts = sectionStore.excludeConcertsOnHome
      chips.append(
        TVPageChip(
          id: "footer-exclude-concerts",
          title: excludeConcerts ? "Без концертов: Вкл" : "Без концертов: Выкл",
          systemImage: excludeConcerts ? "checkmark.circle.fill" : "music.mic.slash",
          isActive: excludeConcerts
        )
      )
    }
    chips.append(
      TVPageChip(
        id: "footer-customize",
        title: "Настроить секции и вкладки",
        systemImage: "slider.horizontal.3"
      )
    )
    return .chips(id: "home-footer-actions", title: nil, chips: chips)
  }

  private func handleChipSelection(_ chip: TVPageChip) {
    switch chip.id {
    case Self.sourceConnectChipID:
      SourceConnection.shared.connectKinoPub()
    case Self.sourceLaterChipID:
      sourceConnectDismissed = true
    case "preset-movies-catalog":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .movie, sort: .recentlyAdded), title: "Фильмы")
    case "preset-series-catalog":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .serial, sort: .recentlyUpdated), title: "Сериалы")
    case "preset-anime":
      var filter = LibraryFilter(sort: .watchers)
      filter.kinds = [.anime]
      navigationState.openCatalog(filter: filter, title: "Аниме")
    case "preset-cartoons":
      var filter = LibraryFilter(sort: .views, period: .month)
      filter.kinds = [.cartoons]
      navigationState.openCatalog(filter: filter, title: "Мультфильмы")
    case "preset-4k":
      var filter = LibraryFilter(contentType: tab == .movies ? .movie : (tab == .series ? .serial : nil), sort: .recentlyAdded)
      filter.minimumQuality = .uhd4K
      navigationState.openCatalog(filter: filter, title: "4K UHD")
    case "preset-movies-scifi":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .movie, sort: .views, genreIDs: [4, 5], period: .year), title: "Фантастика и Фэнтези")
    case "preset-movies-thriller":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .movie, sort: .views, genreIDs: [7, 13, 17], period: .year), title: "Триллеры и Детективы")
    case "preset-movies-action":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .movie, sort: .views, genreIDs: [2, 8], period: .year), title: "Боевики и Приключения")
    case "preset-movies-comedy":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .movie, sort: .views, genreIDs: [1], period: .year), title: "Комедии")
    case "preset-movies-drama":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .movie, sort: .imdbRating, genreIDs: [9, 3]), title: "Драмы и Биографии")
    case "preset-movies-horror":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .movie, sort: .views, genreIDs: [12, 11], period: .year), title: "Хорроры и Мистика")
    case "preset-movies-docu":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .documovie, sort: .views, period: .year), title: "Документальные фильмы")
    case "preset-movies-standup":
      var filter = LibraryFilter(sort: .recentlyAdded)
      filter.kinds = [.standup]
      navigationState.openCatalog(filter: filter, title: "Стендап")
    case "preset-series-watchers":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .serial, sort: .watchers), title: "Сериалы по подписчикам")
    case "preset-series-finished":
      var filter = LibraryFilter(contentType: .serial, sort: .watchers)
      filter.finishedOnly = true
      navigationState.openCatalog(filter: filter, title: "Завершённые сериалы")
    case "preset-series-crime":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .serial, sort: .watchers, genreIDs: [13, 7, 17]), title: "Детективы и Криминал")
    case "preset-series-scifi":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .serial, sort: .watchers, genreIDs: [4, 5]), title: "Фантастика и Фэнтези")
    case "preset-series-drama":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .serial, sort: .watchers, genreIDs: [9]), title: "Престижные драмы")
    case "preset-series-comedy":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .serial, sort: .watchers, genreIDs: [1]), title: "Комедийные сериалы")
    case "preset-series-dorama":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .serial, sort: .watchers, genreIDs: [107]), title: "Дорамы")
    case "preset-series-docu":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .docuserial, sort: .views, period: .year), title: "Документальные сериалы")
    case "preset-series-tvshows":
      navigationState.openCatalog(filter: LibraryFilter(contentType: .tvshow, sort: .recentlyUpdated), title: "Телешоу и Передачи")
    case "footer-exclude-concerts":
      sectionStore.excludeConcertsOnHome.toggle()
    case "footer-load-more":
      catalog.loadMoreSections()
    case "footer-customize":
      UserDefaults.standard.set("tabs", forKey: "PIRATICOpenSettingsCategoryOnce")
      if settings != nil {
        showsSettings = true
      } else {
        navigationState.selectedTab = .settings
      }
    default:
      break
    }
  }

  /// Contextual, never a bare spinner: "Loading Movies". Failure keeps a focusable
  /// Retry so the remote has somewhere to land.
  private var pageStatus: TVPageStatus {
    if catalog.rows.isEmpty && !catalog.isLoaded {
      return .loading(String(localized: "Loading \(pageTitle)"))
    }
    if catalog.rows.isEmpty && catalog.loadFailed {
      return .failed(message: catalog.loadError?.userFacingMessage
                       ?? "Check your connection and try again.".localized,
                     retryTitle: "Try Again".localized)
    }
    return .content
  }

  private var pageTitle: String {
    switch tab {
    case .movies: String(localized: "Movies")
    case .series: String(localized: "Series")
    case .shelf(let shelf): shelf.title
    default: String(localized: "Home")
    }
  }
#endif

  @ViewBuilder
  private var legacyRowsView: some View {
    if catalog.rows.isEmpty && !catalog.isLoaded {
#if os(tvOS)
      LoadingIndicatorView()
#else
      // The hero's skeleton under Home's own bar (blank inline-large title, the gear),
      // not a spinner under a large «Главная»: the bar must not change its mode when the
      // rows land, or the large title stays stuck and never collapses (Sasha, 2026-11-30).
      if rowsHero != nil {
        rows
      } else {
        LoadingIndicatorView()
      }
#endif
    } else if catalog.rows.isEmpty && catalog.loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: catalog.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: {
        Task { await catalog.refresh() }
      })
    } else {
      rows
    }
  }

  /// The page is the one on screen: its section chosen and nothing pushed over it.
  /// Read when a rail asks for more, never in `body`.
  private var isUncovered: Bool {
    navigationState.selectedTab == tab && navigationState[path: tab].isEmpty
  }

  @ViewBuilder
  private var rows: some View {
    let hero = heldHero ?? rowsHero
    MediaRowsView(
      rows: drawnRows,
      // Gated by `homeBannerEnabled`. When off, HomeCatalog also
      // skips sampling so wide-poster artwork is never requested.
      bannerCards: (catalog.supportsHeroBanner && homeBannerEnabled) ? catalog.bannerCards : [],
      hero: hero,
      onHeroPlay: { card in
        if openGuestTitle(card) { return }
        heldHero = hero
        cardMenu.play(card, inHero: true, navigation: navigationState)
      },
      onHeroWarmPlay: { card in
        if !catalog.isGuest { cardMenu.warmBannerLinks(card) }
      },
      onHeroDetails: { card in
        if openGuestTitle(card) { return }
        // Plain push — see `Route.detailsFromBanner` (Duo zoom crash from shelf poster).
#if !os(tvOS)
        // The banner's picture goes with it: the title page opens on the same still.
        let artwork = hero?.features.first(where: { $0.card.id == card.id })?.backdropCandidates ?? []
        navigationState.push(Route.detailsFromBanner(card.itemID, artwork: artwork))
#else
        navigationState.push(Route.detailsFromBanner(card.itemID))
#endif
      },
      heroBookmarkEntries: heroBookmarks,
      heroConnect: heroConnect,
      heroIsActive: navigationState.selectedTab == tab
        && navigationState.path(for: tab).wrappedValue.isEmpty
        && !showsSettings,
      heroProfile: showsHeroChrome
        ? (label: "Settings".localized, action: {
          // The same sheet as Library's gear; a tab only where Settings is one.
          if settings != nil {
            showsSettings = true
          } else {
            navigationState.selectedTab = .settings
          }
        })
        : nil,
      heroIndex: $heroIndex,
      // Written into `heroPhase`, read by `PageTitle` alone: the page does not re-run when
      // the picture crosses the toolbar.
      onHeroUnderBarChange: { [heroPhase] under in
        if heroPhase.isUnderBar != under { heroPhase.isUnderBar = under }
      },
      navigationLinkProvider: { card in
        if let item = catalog.guestItem(for: card.id) {
          Route.details(item)
        } else if card.opensCollection {
          Route.collection(CollectionMediaCard.routeCollection(from: card))
        } else {
          Route.detailsById(card.id)
        }
      },
      onPlay: { card in
        cardMenu.play(card, navigation: navigationState)
      },
      // Horizontal paging: the shelf reports its last card, the catalog decides whether
      // a next page exists. Continue Watching declines inside `loadMore`.
      onLoadMore: { row, _ in
        // Only a shelf the viewer can see pages. Under a pushed title the page is
        // still laid out, and an iPad's tab bar ↔ sidebar switch re-laid its rails
        // with every card on screen for a moment — another page of 20 per switch
        // (Sasha, 2026-11-23).
        guard isUncovered else { return }
        catalog.loadMore(rowID: row.id)
      },
      paginationProvider: { row in
        catalog.paginationState(rowID: row.id, loadedCount: row.cards.count)
      },
      onRetryPagination: { row in
        catalog.retryPagination(rowID: row.id)
      },
      // No `isUncovered` here: the foot is lazy, made only when this page scrolls to
      // it, and the first iPhone tab showing a section (Сериалы, Аниме…) is not the
      // `tab` it was built for, so the guard dropped every ask there (2026-12-01).
      onLoadMoreSections: catalog.hasMoreSections ? { catalog.loadMoreSections() } : nil,
      onSectionsFootVisible: catalog.hasMoreSections ? { catalog.setSectionsFootVisible($0) } : nil,
      contextMenuProvider: { card, surface in
        guard !card.opensCollection else { return [] }
        // A TMDB card (no kino.pub) has no bookmarks, marks or play to offer: its page and
        // its pictures' URLs (Sasha, 2026-12-04: the menu was gone, no poster URL to see).
        if ExternalTitle(itemID: card.id) != nil {
          return MediaCardContextMenus.externalEntries(for: card, surface: surface, menu: cardMenu,
                                                       onGoToTitle: { _ = openGuestTitle(card) },
                                                       openURL: { openURL($0) })
        }
        return menuEntries(for: card, surface: surface, isContinueWatching: card.isLandscape)
      },
      header: sourceConnectHeader
    )
#if os(iOS) || os(visionOS)
    // Edge to edge, as the title page: the banner's picture runs under the iPad's open
    // sidebar and past the iPhone's notch — it stopped short of both and left bands of
    // page colour (2026-11-16) — while its words and every shelf's first card keep clear
    // of them by the page margins (`PageMargins`).
    .ignoresSafeArea(.container, edges: .horizontal)
    .providesPageMargins()
#endif
#if !os(tvOS)
    .environment(\.heroPendingPlayID, heroPendingPlayID)
#endif
    // Every shelf again, past its TTL or not (`HomeCatalog.refresh`). On the rows, not the
    // page: the Settings sheet is attached above and must keep its swipe-down dismiss.
    .pullToRefresh { await catalog.refresh() }
  }

  /// Each row's header already carries its own page (`HomeCatalog` sets `destination`).
  /// Continue Watching included: a longer cut of the same ranking, not the Library tab
  /// and not Catalog.
  private var homeRows: [MediaRow] {
    catalog.rows
  }

  /// The rows as drawn: under the hero's skeleton, the shelves' headers over skeleton
  /// tiles until the first answer (`HomeCatalog.placeholderRows`). tvOS draws its own.
  private var drawnRows: [MediaRow] {
#if os(tvOS)
    homeRows
#else
    guard rowsHero?.features.isEmpty == true else { return homeRows }
    let placeholders = catalog.placeholderRows
    return placeholders.isEmpty ? homeRows : placeholders
#endif
  }

  /// The banner titles with what the hero shows for each: the shelf card, the logo and
  /// textless picture from the worker, Play as the title page draws it.
  private var bannerFeatures: [TVPageFeature] {
    catalog.bannerCards.map {
      TVPageFeature(card: $0,
                    logo: catalog.bannerLogos[$0.id] ?? .pending,
                    backdrop: catalog.bannerBackdrops[$0.id],
                    play: catalog.bannerPlay[$0.id],
                    isBookmarked: !cardMenu.containingFolders(for: $0).isEmpty)
    }
  }

  /// The guest page's «Инфо» for every title, the skeleton's included; plain Play otherwise.
  private var heroPlay: MediaActionAppearance? {
    catalog.isGuest ? HomeCatalog.guestHeroPlay : nil
  }

  private var heroLabels: TVPageHero.Labels {
    .init(play: "Play".localized,
          // tvOS's second button: the connect offer while no source is.
          details: catalog.isGuest ? "Source_Connect".localized : "Hero.Details".localized,
          bookmark: "Bookmarks".localized,
          next: "Hero.Next".localized,
          previous: "Hero.Previous".localized,
          noBookmarkFolders: "No bookmark folders yet".localized)
  }

  /// iOS: under the hero the bar has no title and Settings sits at its trailing end
  /// (Sasha, 2026-10-30) — on a tab's root. Pushed from More, the page keeps the
  /// ordinary bar: a back button and a trailing item went onto two rows there.
  private var showsHeroChrome: Bool {
#if os(iOS) || os(visionOS)
    rowsHero != nil && !isPushed
#else
    false
#endif
  }

  /// No title over the hero, on iOS and the Mac alike: the picture runs up under the bar.
  /// On the Mac Home is always a sidebar root — and `isPresented` reads true at the root of
  /// the split view's detail column, so it cannot tell.
  private var titleIsBlank: Bool {
#if os(macOS)
    rowsHero != nil
#else
    showsHeroChrome
#endif
  }

#if !os(tvOS)
  /// The banner's trailer, while there is a banner and the switch is on.
  private var homeTrailer: HomeHeroTrailer? {
    // The same conditions as `rowsHero`, without building the banner's features.
    guard homeHeroTrailerEnabled, catalog.supportsHeroBanner, homeBannerEnabled,
          FeatureFlags.homeHeroCarouselEnabled, !catalog.bannerCards.isEmpty else { return nil }
    return catalog.heroTrailer
  }

  /// iPhone in portrait: the bar has room for expand alone (as on the title page).
  private var isPhoneWidth: Bool {
#if os(iOS) || os(visionOS)
    horizontalSizeClass == .compact
#else
    false
#endif
  }
#endif

  /// iOS / iPadOS / macOS: the banner titles as `HomeHeroCarousel`, behind the same
  /// switch as tvOS's hero; nil leaves the banner shelf in its place. Empty features =
  /// the skeleton while the first fetch runs.
  private var rowsHero: HomeHero? {
    guard catalog.supportsHeroBanner, homeBannerEnabled, FeatureFlags.homeHeroCarouselEnabled else {
      return nil
    }
    // No titles yet but the first fetch still running: a hero with no features is its
    // skeleton (`MediaRowsView`), so the page has the hero's bar from its first frame.
    // Only a fetch that came back with no banner titles drops the hero.
    if catalog.bannerCards.isEmpty {
      return catalog.hasFetched ? nil : HomeHero(features: [], labels: heroLabels, play: heroPlay)
    }
    return HomeHero(features: bannerFeatures, labels: heroLabels, play: heroPlay)
  }

  private func menuEntries(for card: MediaCard,
                           surface: MediaCardContextSurface,
                           isContinueWatching: Bool) -> [MediaCardContextEntry] {
    let containing = cardMenu.containingFolders(for: card)
    let folders = cardMenu.folders.map {
      MediaCardContextMenus.BookmarkFolderOption(
        id: $0.id,
        title: $0.title,
        isContaining: containing.contains($0.id)
      )
    }

    let canMarkWatched: Bool = {
      if isContinueWatching { return card.canToggleWatched || !card.isSeries }
      return !card.isSeries
    }()
    let watchedSubmenu: MediaCardContextMenus.WatchedSubmenu? = {
      guard canMarkWatched, !card.isWatched,
            card.isSeries, let season = card.season, let episode = card.video else { return nil }
      return MediaCardContextMenus.WatchedSubmenu(
        season: season,
        episode: episode,
        seasonCount: card.seasonCount,
        onMarkEpisode: {
          if isContinueWatching {
            catalog.toggleWatched(card)
          } else {
            cardMenu.toggleWatched(card, removeFromContinueWatching: false)
          }
        },
        onMarkSeason: {
          cardMenu.markSeasonWatched(card, removeFromContinueWatching: isContinueWatching)
        },
        onMarkUnwatchedInSeason: {
          cardMenu.markUnwatchedInSeason(card)
        },
        onMarkAllEpisodes: {
          cardMenu.markAllEpisodesWatched(card, removeFromContinueWatching: isContinueWatching)
        }
      )
    }()
    let onToggleWatched: (() -> Void)? = {
      guard canMarkWatched, watchedSubmenu == nil else { return nil }
      if isContinueWatching {
        return { catalog.toggleWatched(card) }
      }
      return { cardMenu.toggleWatched(card, removeFromContinueWatching: false) }
    }()

    return MediaCardContextMenus.entries(
      for: card,
      surface: surface,
      bookmarkFolders: folders,
      onPlay: { cardMenu.play(card, navigation: navigationState) },
      onGoToTitle: { navigationState.push(.detailsById(card.itemID)) },
      onToggleWatchlist: card.isSeries ? { cardMenu.toggleWatchlist(card) } : nil,
      onToggleBookmarkFolder: { folderID in
        guard let folder = cardMenu.folders.first(where: { $0.id == folderID }) else { return }
        cardMenu.toggleBookmark(itemID: card.itemID,
                                folder: folder,
                                serverHint: card.viewerState.bookmarkFolderIDs ?? [])
      },
      onCreateBookmarkFolder: { cardMenu.promptNewFolder(for: card.itemID) },
      onQuickToggleBookmark: {
        cardMenu.quickToggleBookmark(itemID: card.itemID,
                                     serverHint: card.viewerState.bookmarkFolderIDs ?? [],
                                     subject: BookmarkSubject(card: card))
      },
      isBookmarked: !containing.isEmpty,
      onToggleWatched: onToggleWatched,
      watchedSubmenu: watchedSubmenu,
      onHide: isContinueWatching ? { catalog.hide(card) } : nil,
      onChangeImages: cardMenu.canChangeImages ? { cardMenu.changeImages(card) } : nil,
      onOpenImageURL: { openURL($0) }
    )
  }
}

struct MainView_Previews: PreviewProvider {
  static let navState = NavigationState()

  static var previews: some View {
    MainStack(tab: .home, catalog: HomeCatalog(itemsService: VideoContentServiceMock(),
                                  authState: AuthState(authService: AuthorizationServiceMock(),
                                                       accessTokenService: AccessTokenServiceMock()),
                                  errorHandler: ErrorHandler()))
      .environment(navState)
  }
}

#if os(iOS) || os(visionOS)
/// The bar over the Home hero: inline-large with no title (Sasha, 2026-10-30), the
/// picture under it. The Settings button is `MediaRowsView`'s, which
/// knows when the picture is under the bar.
private struct HeroNavigationChrome: ViewModifier {
  @Environment(\.barTitleReplaced) private var titleReplaced
  @Environment(\.horizontalSizeClass) private var sizeClass
  let isActive: Bool
  /// Pushed from More over a hero: the title inline, where the bar's dark scheme over
  /// the picture reaches it — a large title stayed black on the picture.
  let isPushedOverHero: Bool

  func body(content: Content) -> some View {
    // Never `.automatic`: on a tab's root that is the big large title, which Home never
    // has — with the banner off, or a failed load, the page's title is inline-large like
    // every other page's (Sasha, 2026-11-30).
    //
    // iPad over the hero: inline. In the sidebar layout an inline-large bar drew the page's
    // large title over the picture, `.toolbar(removing: .title)` or not (iOS 27.3 simulator,
    // 2026-12-09); an inline title is taken off, as on the Apple TV app's iPad Home.
    let padHero = isActive && sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad
    content.toolbarTitleDisplayMode(padHero || titleReplaced || (!isActive && isPushedOverHero) ? .inline : .inlineLarge)
  }
}
#endif

/// Whether the Home hero's picture is under the bar. Its own object, so the one modifier
/// that reads it (`PageTitle`) re-runs when it flips, not the page.
@Observable
final class HomeHeroPhase {
  var isUnderBar = true
}

/// The page's title, not shown over the iOS hero (Sasha, 2026-10-30). Never an empty
/// title on iOS: the Back menu lists it. (As a localized key "" was translated to "." —
/// the dot on the bar — and " " drew its quote marks.)
private struct PageTitle: ViewModifier {
  let title: LocalizedStringKey
  let windowTitle: String
  let isBlank: Bool
  let heroPhase: HomeHeroPhase
#if os(iOS) || os(visionOS)
  /// The section menu names the page (`PhoneSectionMenuChrome`).
  @Environment(\.barTitleReplaced) private var titleReplaced
#endif

  func body(content: Content) -> some View {
#if os(tvOS)
    content
#else
    // One modifier either way, so the page keeps its identity when the hero arrives.
#if os(macOS)
    // The TV app's large page title; none over the hero.
    // No toolbar title or backing while the hero's picture is under the toolbar, as the
    // Apple TV app's Home; «Главная» comes in once it has scrolled away (Sasha, 2026-11-29).
    content.macPageTitle(Text(title), isBlank: isBlank, overPicture: isBlank && heroPhase.isUnderBar,
                         hardEdge: isBlank, windowTitle: windowTitle)
#else
    // The title is always set and only taken off the bar over the hero: a blank title
    // left an empty row for Home in the Back button's long-press menu (Sasha, 2026-11-30).
    content
      .navigationTitle(Text(title))
      .toolbar(removing: isBlank || titleReplaced ? .title : nil)
#endif
#endif
  }
}
