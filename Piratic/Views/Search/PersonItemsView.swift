//
//  PersonItemsView.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticMedia
import PiraticMetadata

/// Everything kino.pub has under one name, reached from the credits on an item page.
/// The web client calls this a search with `mode=actor`; it is the same `/v1/items`
/// listing as the library, narrowed to a person. On tvOS the header scrolls with
/// the poster grid: photo, name, role, and room for a biography, then sort and the
/// type pull-down. Elsewhere the same filters sit over the shared list.
///
/// TMDB `combined_credits` fill titles Kinopub does not carry — same chronological
/// grid as the Kinopub listing, with a «Недоступно» badge (not a second rail).
/// Matched against the **loaded** Kinopub window only — no page prefetch, no false
/// unavailable for titles that may still appear later. Catalog queries use
/// `MediaPerson.catalogNames` / `also_known_as`, not display localization alone.
struct PersonItemsView: View {

  private let person: MediaPerson
  private let linkProvider: NavigationLinkProvider
  private let metadataService: MetadataService

  @Environment(ErrorHandler.self) var errorHandler
  @Environment(NavigationState.self) var navigationState
#if !os(tvOS)
  @Environment(\.dismiss) private var dismiss
  /// The margin the credits grid below actually landed on. Padding this page's hero and
  /// section header by a constant of their own is what put them off the first column.
  @Environment(\.shelfGridInset) private var gridInset
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.mediaGridLayout) private var gridLayout
#endif
  @Environment(\.openURL) private var openURL
  @StateObject private var catalog: LibraryCatalog
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  @State private var personMetadata = PersonMetadata()
  @State private var externalCards: [MediaCard] = []
  /// The worker's answer for the TMDB credits (`/v1/title?tmdb=…`): which are on kino.pub.
  @State private var catalogTitles: [String: CatalogTitle] = [:]
  @State private var resolvedPerson: MediaPerson
  /// The listing and TMDB's credits were asked once for this page. `.task` runs again each
  /// time the page comes back into view (back from a title): `load()` then read one page
  /// past the end, the «Недоступно» window shrank while it did, and the grid lost and
  /// reshuffled half its cards under the closing zoom (Sasha, 2026-11-30: 68 → 37).
  @State private var didLoad = false
  /// TMDB's answer about the person is in (or there is no TMDB id to ask by).
  @State private var personLoaded = false
#if !os(tvOS)
  /// The synopsis view's focus binding (unused off tvOS, required by it).
  @FocusState private var bioFocus: MediaItemFocusTarget?
  @State private var showingFilters = false
  @State private var containerWidth: CGFloat = 1920
#endif

  init(person: MediaPerson,
       linkProvider: NavigationLinkProvider,
       metadataService: MetadataService,
       catalog: @autoclosure @escaping () -> LibraryCatalog) {
    self.person = person
    self.linkProvider = linkProvider
    self.metadataService = metadataService
    _catalog = StateObject(wrappedValue: catalog())
    _resolvedPerson = State(initialValue: person)
  }

  var body: some View {
    catalogBody
    .background(Color.Piratic.background)
#if os(macOS)
    // The header spells the name out in large type already: no second large title.
    .macPageTitle(Text(resolvedPerson.name), isBlank: true)
#else
    .platformNavigationTitle(resolvedPerson.name)
#endif
#if !os(tvOS)
    .navigationSubtitle(personSubtitle)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        personOverflowMenu
      }
      // Sort + layout only — Type / Genre / Country / Years are not implemented for
      // person `cast=` / `director=` listings (Sasha, 2026-11-26).
      LibraryFiltersToolbar(catalog: catalog, chrome: .sort, showingFilters: $showingFilters)
    }
    .catalogGridChrome()
#endif
#if !os(tvOS)
    // Loading only — error/empty live *under* the filter bar, not over it.
    .overlay {
      if catalog.isLoading && catalog.items.isEmpty && externalCards.isEmpty {
        LoadingIndicatorView(delay: .milliseconds(700))
      }
    }
#endif
    .animation(.easeInOut(duration: 0.3), value: catalog.isLoading)
    .animation(.easeInOut(duration: 0.3), value: catalog.loadFailed)
    .task {
      cardMenu.bind(errorHandler: errorHandler)
      guard !didLoad else { return }
      didLoad = true
      await catalog.load()
      seedSourceTitle()
      await enrichPersonMetadata()
    }
    .task { await cardMenu.refreshFolders() }
    // Rebuild the TMDB unavailable set whenever the loaded Kinopub window moves —
    // page append, refresh, or filter/sort — never against a stale first page alone.
    .onChange(of: catalog.items.map(\.id)) { _, _ in rebuildExternalCards() }
    .onChange(of: catalog.hasMorePages) { _, _ in rebuildExternalCards() }
    .onChange(of: catalog.isLoading) { _, _ in rebuildExternalCards() }
    .onChange(of: catalog.isLoadingMore) { _, _ in rebuildExternalCards() }
    .mediaCardNewFolderAlert(cardMenu)
  }

#if !os(tvOS)
  private var showsEmptyMessage: Bool {
    !catalog.isLoading && !catalog.loadFailed
      && catalog.items.isEmpty && externalCards.isEmpty
  }
#endif

  /// Kinopub + TMDB-only cards in one year-ordered timeline.
  private var timelineCards: [MediaCard] {
    let descending = catalog.filter.sort != .year || catalog.filter.sortDescending
    return PersonFilmography.mergedTimeline(
      kinopubItems: catalog.items,
      externalCards: externalCards,
      descending: descending,
      images: metadataService.images
    )
  }

  @ViewBuilder
  private var catalogBody: some View {
#if os(tvOS)
    tvCatalog
      .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
#else
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        hero
        creditsHeader
        if catalog.loadFailed && catalog.items.isEmpty {
          UnavailableView(
            title: "Couldn't Load",
            systemImage: "wifi.exclamationmark",
            message: catalog.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
            retryTitle: "Try Again",
            onRetry: {
              Task { await catalog.refresh() }
            },
            secondaryTitle: "Back",
            onSecondary: { dismiss() }
          )
          .padding(.top, 24)
        } else if showsEmptyMessage {
          UnavailableView(title: "No Results", systemImage: "magnifyingglass")
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
        } else if gridLayout == .list {
          timelineList
        } else {
          timelineGrid
        }
        PaginationFooter(state: catalog.paginationState, onRetry: { catalog.retryPagination() })
      }
    }
    .remembersScroll()
    .environment(\.shelfGridInset, shelfMetrics.gridInset(in: containerWidth))
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { width in
      if width > 0 { containerWidth = width }
    }
#endif
  }

#if !os(tvOS)
  private var shelfMetrics: ShelfMetrics {
    .posters(width: containerWidth, typeSize: dynamicTypeSize)
  }

  private var gridColumns: [GridItem] {
    Array(
      repeating: GridItem(.flexible(), spacing: shelfMetrics.gutter, alignment: .top),
      count: shelfMetrics.columns
    )
  }

  private var timelineGrid: some View {
    LazyVGrid(columns: gridColumns, spacing: shelfMetrics.gutter) {
      ForEach(timelineCards) { card in
        timelineCell(card)
      }
    }
    .safeAreaPadding(.horizontal, shelfMetrics.gridInset(in: containerWidth))
    .padding(.vertical, 8)
  }

  private var timelineList: some View {
    LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(timelineCards) { card in
        timelineCell(card, listRow: true)
        Divider().opacity(0.35)
      }
    }
    .safeAreaPadding(.horizontal, shelfMetrics.gridInset(in: containerWidth))
    .padding(.vertical, 8)
  }

  @ViewBuilder
  private func timelineCell(_ card: MediaCard, listRow: Bool = false) -> some View {
    let kinopubItem = catalog.items.first { $0.id == card.itemID }
    if let kinopubItem {
      NavigationLink(value: linkProvider.link(for: kinopubItem)) {
        timelineLabel(card, listRow: listRow, zoomID: kinopubItem.id)
          .onAppear { catalog.loadMoreContent(after: kinopubItem) }
      }
      .modifier(TimelineCardButtonStyle(listRow: listRow))
      .modifier(MediaCardContextMenuModifier(
        isEnabled: true,
        entriesProvider: {
          MediaCardContextMenus.entries(
            for: kinopubItem,
            menu: cardMenu,
            pushRoute: { navigationState.push($0) },
            openURL: { openURL($0) }
          )
        },
        previewCard: card,
        previewSurface: .shelf
      ))
    } else if card.id > 0, card.unavailableNotice == nil {
      // On kino.pub by its TMDB id, not on a loaded listing page: its page opens by id.
      NavigationLink(value: Route.detailsById(card.itemID)) {
        timelineLabel(card, listRow: listRow, zoomID: card.itemID)
          .onAppear { loadMoreNearEnd(card) }
      }
      .modifier(TimelineCardButtonStyle(listRow: listRow))
    } else if let external = PersonFilmography.externalItem(forCardID: card.id, credits: personMetadata.credits) {
      // Not on kino.pub: its page from TMDB, Play is «Где смотреть».
      NavigationLink(value: Route.details(external)) {
        timelineLabel(card, listRow: listRow, zoomID: external.id)
          .onAppear { loadMoreNearEnd(card) }
      }
      .modifier(TimelineCardButtonStyle(listRow: listRow))
    } else {
      timelineLabel(card, listRow: listRow)
        .onAppear { loadMoreNearEnd(card) }
    }
  }

  /// A card that is not a listing row still pages the listing on when it nears the end.
  private func loadMoreNearEnd(_ card: MediaCard) {
    guard let last = catalog.items.last,
          timelineCards.suffix(6).contains(where: { $0.id == card.id }) else { return }
    catalog.loadMoreContent(after: last)
  }

  /// `zoomID`: the title the card opens, so its page zooms out of this card and back into
  /// it (`Route.zoomSourceID`). Without a source the zoom fell back to the whole page
  /// («Starting a zoom transition from a nil view»), which jerked on a swipe back.
  @ViewBuilder
  private func timelineLabel(_ card: MediaCard, listRow: Bool, zoomID: Int? = nil) -> some View {
    if listRow {
      CatalogMediaRow(card: card)
    } else if let zoomID {
      MediaCardView(card: card, caption: .always)
        .mediaZoomSource(id: "media-\(zoomID)")
    } else {
      MediaCardView(card: card, caption: .always)
    }
  }
#endif

#if os(tvOS)
  private var tvCatalog: some View {
    TVPage(
      sections: tvSections,
      status: tvStatus,
      accessibilityID: "piratic.page.person",
      onSelect: { _, item in
        guard let card = item.card else { return }
        if let media = catalog.items.first(where: { $0.id == card.itemID }),
           let route = linkProvider.link(for: media) as? Route {
          navigationState.push(route)
        } else if card.id > 0, card.unavailableNotice == nil {
          // On kino.pub by its TMDB id, not on a loaded listing page.
          navigationState.push(.detailsById(card.itemID))
        } else if let external = PersonFilmography.externalItem(forCardID: card.id,
                                                                credits: personMetadata.credits) {
          // Not on kino.pub: its page from TMDB, Play is «Где смотреть».
          navigationState.push(.details(external))
        }
      },
      onChipOption: { chip, option in
        TVSearchFilters.apply(chip: chip, option: option, to: catalog)
      },
      onChipSelection: { chip, selection in
        TVSearchFilters.applySelection(chip: chip, selection: selection, to: catalog)
      },
      onNearEnd: { section in
        guard section.id == "credits", let last = catalog.items.last else { return }
        catalog.loadMoreContent(after: last)
      },
      contextMenuProvider: { card in
        guard card.unavailableNotice == nil else { return [] }
        return MediaCardContextMenus.entries(
          for: card,
          surface: .shelf,
          menu: cardMenu,
          pushRoute: { navigationState.push($0) },
          openURL: { openURL($0) }
        )
      },
      onRetry: { Task { await catalog.refresh() } },
      prefersFirstPosterFocus: true
    )
  }

  /// Header, then sort and the type pull-down, then **one** chronological credits grid
  /// (Kinopub + TMDB-only interleaved by year — no second rail).
  private var tvSections: [TVPageSection] {
    let header = TVPageSection.masthead(id: "person-header", personMasthead)
    // Sort only — Type chip is not implemented for person listings (Sasha, 2026-11-26).
  let controls = TVSearchFilters.controls(catalog: catalog, includeType: false)
    let creditsTitle = resolvedPerson.role == .actor ? "Acting".localized : "Directing".localized
    let cards = timelineCards
    if cards.isEmpty && catalog.isLoading {
      return [header, controls, .placeholder(id: "credits", title: creditsTitle, kind: .poster, columns: 6, flow: .grid)]
    }
    guard !cards.isEmpty else { return [header, controls] }
    return [header, controls, .posters(id: "credits", title: creditsTitle, flow: .grid, caption: .always,
                                       loadsMore: catalog.hasMorePages, cards: cards)]
  }

  private var personMasthead: TVPageMasthead {
    let photoURL = resolvedPerson.photoURL
      ?? personMetadata.photo
      ?? ActorImageProvider.photoURL(for: resolvedPerson.name)
    return TVPageMasthead(style: .person,
                          title: resolvedPerson.name,
                          detail: personDetail,
                          biography: biography,
                          photoURL: photoURL)
  }

  /// Role, then place and birthday when metadata has them. The biography is its own
  /// line under this, so this stays one short line.
  private var personDetail: String {
    var parts = [resolvedPerson.role.titleKey.localized]
    if let metaLine, !metaLine.isEmpty { parts.append(metaLine) }
    return parts.joined(separator: "  ")
  }

  private var tvStatus: TVPageStatus {
    // Keep status for true empty/error with chrome still showing — TVPage pins it
    // below masthead + chips so filters stay reachable.
    if catalog.items.isEmpty && externalCards.isEmpty && catalog.loadFailed {
      return .failed(message: catalog.loadError?.userFacingMessage
                       ?? "Check your connection and try again.".localized,
                     retryTitle: "Try Again".localized)
    }
    if catalog.items.isEmpty && externalCards.isEmpty && !catalog.isLoading {
      return .message((catalog.filter.hasActiveFilters
                       ? "Nothing Matches These Filters"
                       : "No Results").localized)
    }
    return .content
  }
#endif

#if !os(tvOS)
  // MARK: - Hero

  private var hero: some View {
    HStack(alignment: .top, spacing: Self.heroSpacing) {
      // Prefer the rail URL already on screen — upgrading w185 → w342 only
      // swaps the cache key and blinks the avatar for a sharper copy.
      let photoURL = resolvedPerson.photoURL
        ?? personMetadata.photo
        ?? ActorImageProvider.photoURL(for: resolvedPerson.name)
      CastAvatarView(name: resolvedPerson.name, photoURL: photoURL)

      VStack(alignment: .leading, spacing: 8) {
#if os(macOS)
        // iOS already has the name as the bar's large title (Sasha, 2026-11-30).
        Text(resolvedPerson.name)
          .font(Self.nameFont)
          .foregroundStyle(Color.Piratic.text)
#endif

        Text(roleTitle)
          .font(Self.roleFont)
          .foregroundStyle(Color.Piratic.subtitle)

        if let metaLine = metaLine, !metaLine.isEmpty {
          Text(metaLine)
            .font(Self.metaFont)
            .foregroundStyle(Color.Piratic.subtitle)
        }

        bioSlot
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, gridInset)
    .padding(.top, Self.verticalPadding)
    .padding(.bottom, 8)
  }

  /// The biography as the title page's synopsis: a few lines, the last fading into «ЕЩЁ»,
  /// the whole text in a sheet. Its lines are kept from the start while TMDB is asked, so
  /// the text coming in does not push the filmography down (Sasha, 2026-11-30).
  @ViewBuilder
  private var bioSlot: some View {
    if let biography, !biography.isEmpty {
      MediaItemPlotView(title: resolvedPerson.name, plot: biography,
                        maxLines: Self.bioLines, focus: $bioFocus)
    } else if !personLoaded, resolvedPerson.tmdbPersonId != nil {
      Text(verbatim: Array(repeating: " ", count: Self.bioLines).joined(separator: "\n"))
        .font(MediaItemPlotView.font)
        .hidden()
        .accessibilityHidden(true)
    }
  }

  // MARK: - Credits row

  /// Sort chips only — person listings do not implement Type / Genre / Country / Years.
  private var creditsHeader: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: Self.heroSpacing) {
        SectionHeader(
          "Credits",
          count: timelineCards.isEmpty ? nil : "\(creditsCount)"
        )

        Spacer(minLength: Self.heroSpacing)
      }
      .padding(.horizontal, gridInset)
      .padding(.vertical, Self.verticalPadding)

#if !os(macOS)
      LibraryFiltersBar(catalog: catalog, chrome: .sort)
#endif
    }
  }

  /// Every credit the grid will hold: the cards drawn, and the kino.pub titles on pages not
  /// read yet. It said only what was loaded while the bar said kino.pub's total — «Всего 45»
  /// over «Фильмография 53» (Sasha, 2026-11-30).
  private var creditsCount: Int {
    timelineCards.count + max(0, (catalog.resultCount ?? 0) - catalog.items.count)
  }

  /// Under the name: how many of them kino.pub has («45 на Кинопабе»), not a «Всего» that read
  /// as the filmography's count.
  private var personSubtitle: String {
    guard !catalog.isLoading, let count = catalog.resultCount else {
      return LibraryBrowserSubtitle.text(for: catalog)
    }
    return String(format: "Person_OnKinopub".localized, count.formatted(.number.grouping(.automatic)))
  }

  /// Open this person on Kinopoisk / TMDB — same «…» affordance as the title page.
  @ViewBuilder
  private var personOverflowMenu: some View {
    let links = personExternalLinks
    if !links.isEmpty {
      Menu {
        ForEach(links, id: \.name) { link in
          Button(String(format: "Open %@".localized, link.name)) {
            openURL(link.url)
          }
        }
      } label: {
        Label("More", systemImage: "ellipsis")
      }
#if os(macOS)
      .menuIndicator(.hidden)
      .help("More")
#endif
    }
  }

  /// TMDB when we have an id; Kinopoisk via name search until `staffId` lands on
  /// `MediaPerson` (KinopoiskSource note — deliberately deferred).
  private var personExternalLinks: [(name: String, url: URL)] {
    var links: [(name: String, url: URL)] = []
    let queryName = LocalePreferredText.preferRuEn(
      [resolvedPerson.name] + resolvedPerson.catalogNames
    ) ?? resolvedPerson.name
    if var components = URLComponents(string: "https://www.kinopoisk.ru/index.php") {
      components.queryItems = [URLQueryItem(name: "kp_query", value: queryName)]
      if let url = components.url {
        links.append((ExternalLink.Site.kinopoisk.name, url))
      }
    }
    if let id = resolvedPerson.tmdbPersonId,
       let url = URL(string: "https://www.themoviedb.org/person/\(id)") {
      links.append(("TMDB", url))
    }
    return links
  }
#endif

#if !os(tvOS)
  /// Poster vs list button chrome for the shared filmography timeline.
  private struct TimelineCardButtonStyle: ViewModifier {
    let listRow: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
      if listRow {
        content.buttonStyle(.plain)
      } else {
        content.buttonStyle(MediaCardButtonStyle())
      }
    }
  }
#endif

  private var biography: String? {
    personMetadata.biography.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// «Актриса» when TMDB says she is a woman; the director's word has one form.
  private var roleTitle: String {
    if resolvedPerson.role == .actor, personMetadata.gender == .female {
      return "Person_Actress".localized
    }
    return resolvedPerson.role.titleKey.localized
  }

  private var metaLine: String? {
    var parts: [String] = []
    if let birthday = personMetadata.birthday {
      parts.append(birthday.formattedForDisplay(.init(date: .abbreviated, time: .omitted, locale: AppLanguage.lookupLocale)))
    }
    if let place = personMetadata.placeOfBirth, !place.isEmpty {
      parts.append(place)
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// Put the title the viewer navigated from at the front of the filmography when
  /// `cast=` spelling missed it.
  private func seedSourceTitle() {
    guard let id = resolvedPerson.sourceItemID,
          let item = ListedItemCache.shared.item(id: id) else { return }
    catalog.ensureSeedItem(item)
  }

  /// TMDB bio + also_known_as (retry Kinopub queries) + combined_credits (external cards).
  private func enrichPersonMetadata() async {
    guard let tmdbId = resolvedPerson.tmdbPersonId else {
      // Still demote a Hangul/CJK-only display name when catalog spellings have RU/EN.
      if let preferred = LocalePreferredText.preferRuEn(
        [resolvedPerson.name] + resolvedPerson.catalogNames
      ), preferred != resolvedPerson.name {
        resolvedPerson = resolvedPerson.withDisplayName(preferred)
      }
      rebuildExternalCards()
      personLoaded = true
      return
    }
    let beforeNames = resolvedPerson.queryNames
    let meta = await metadataService.person(id: tmdbId)
    personMetadata = meta
    personLoaded = true
    // One round for every credit: kino.pub ids where the worker holds them.
    if let lookup = metadataService.catalogTitles,
       let found = await lookup.byTMDB(PersonFilmography.tmdbKeys(meta.credits)) {
      catalogTitles = found
    }
    var extras = meta.alsoKnownAs
    if let canonical = meta.name { extras.insert(canonical, at: 0) }
    var enriched = resolvedPerson.appendingCatalogNames(extras)
    // Display: RU then EN — never leave Hangul/CJK first when a RU/EN form exists.
    if let preferred = LocalePreferredText.preferRuEn(
      [enriched.name, meta.name].compactMap { $0 } + meta.alsoKnownAs + enriched.catalogNames
    ) {
      enriched = enriched.withDisplayName(preferred)
    }
    resolvedPerson = enriched
    // Empty or thin Kinopub result with new spellings — try again with also_known_as.
    let gainedNames = enriched.queryNames.contains { !beforeNames.map { $0.lowercased() }.contains($0.lowercased()) }
    if gainedNames, catalog.items.isEmpty || catalog.items.count < 2 {
      var next = catalog.filter
      next.person = enriched
      catalog.filter = next
      await catalog.refresh()
      seedSourceTitle()
    }
    rebuildExternalCards()
  }

  /// Kinopub listing has nowhere further to go — safe to treat remaining TMDB credits
  /// outside the year window as unavailable too.
  private var kinopubListingComplete: Bool {
    !catalog.isLoading && !catalog.isLoadingMore && !catalog.hasMorePages
  }

  private func rebuildExternalCards() {
    let complete = kinopubListingComplete
    let window: PersonFilmography.MatchWindow
    if catalog.filter.sort == .year {
      window = .yearSorted(items: catalog.items,
                           complete: complete,
                           descending: catalog.filter.sortDescending)
    } else {
      window = .completeOnly(complete)
    }
    externalCards = PersonFilmography.externalCards(
      credits: personMetadata.credits,
      kinopubItems: catalog.items,
      role: resolvedPerson.role,
      window: window,
      catalog: catalogTitles,
      images: metadataService.images
    )
  }

  /// Built the same way from every navigation stack; only the routes differ.
  static func make(person: MediaPerson,
                   linkProvider: NavigationLinkProvider,
                   context: AppContextProtocol,
                   authState: AuthState,
                   errorHandler: ErrorHandler) -> PersonItemsView {
    PersonItemsView(person: person,
                    linkProvider: linkProvider,
                    metadataService: context.metadataService,
                    catalog: LibraryCatalog(itemsService: context.contentService,
                                            authState: authState,
                                            errorHandler: errorHandler,
                                            filter: LibraryFilter(sort: .year, person: person)))
  }

#if !os(tvOS)
  static let heroSpacing: CGFloat = 16
  static let verticalPadding: CGFloat = 8
  /// The biography's lines before «ЕЩЁ».
  static let bioLines = 4
  static let nameFont: Font = .system(size: 24, weight: .bold)
  static let roleFont: Font = .system(size: 14, weight: .regular)
  static let metaFont: Font = .system(size: 13, weight: .regular)
  static let sectionFont: Font = .system(size: 17, weight: .semibold)
#endif
}
