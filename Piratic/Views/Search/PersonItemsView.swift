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
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
  /// The worker has answered for every TMDB credit (`catalogTitles` is the whole truth).
  @State private var catalogChecked = false
  /// Both the listing's first page and the TMDB credits (with the worker's answer) are in:
  /// the grid is drawn from then on, so cards do not drop in between the ones on screen.
  @State private var creditsResolved = false
#if !os(tvOS)
  /// The synopsis view's focus binding (unused off tvOS, required by it).
  @FocusState private var bioFocus: MediaItemFocusTarget?
  /// The person's Info: biography whole, facts, portraits.
  @State private var showingInfo = false
  @AppStorage(MediaGridLayout.storageKey) private var layoutRaw = MediaGridLayout.posters.rawValue
  /// Read here, not from the environment: `catalogGridChrome` sets that on this page's
  /// body, below the view that reads it, so the segment switched nothing.
  private var gridLayout: MediaGridLayout { MediaGridLayout.resolved(from: layoutRaw) }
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
      // Sort and posters / list live over the filmography, not in the bar (Sasha, 2026-11-30).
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
      // TMDB and the worker are asked while kino.pub's first page loads.
      async let fetched = fetchPersonMetadata()
      await catalog.load()
      seedSourceTitle()
      await applyPersonMetadata(await fetched)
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
    creditsResolved && !catalog.isLoading && !catalog.loadFailed
      && catalog.items.isEmpty && externalCards.isEmpty
  }
#endif

  /// Kinopub + TMDB-only cards in one year-ordered timeline. Empty until the credits are
  /// resolved, so the first cards drawn are the ones that stay.
  private var timelineCards: [MediaCard] {
    guard creditsResolved else { return [] }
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
        } else if !creditsResolved {
          // Under the header while TMDB and the worker answer; the grid comes in whole.
          ProgressView()
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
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
    if cards.isEmpty && (catalog.isLoading || !creditsResolved) {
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
    ([roleTitle] + lifeLines).joined(separator: "  ")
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

  /// The page's side margin: the grid's first column, as on the title page. The hero read
  /// the environment's inset from outside the scroll view, a larger one, and sat in off
  /// the posters under it (Sasha, 2026-11-30).
  private var pageInset: CGFloat { shelfMetrics.gridInset(in: containerWidth) }

  private var hero: some View {
    VStack(alignment: .leading, spacing: Self.heroSpacing) {
      HStack(alignment: .center, spacing: Self.heroSpacing) {
        // Prefer the rail URL already on screen — upgrading w185 → w342 only
        // swaps the cache key and blinks the avatar for a sharper copy.
        let photoURL = resolvedPerson.photoURL
          ?? personMetadata.photo
          ?? ActorImageProvider.photoURL(for: resolvedPerson.name)
        CastAvatarView(name: resolvedPerson.name, photoURL: photoURL)

        VStack(alignment: .leading, spacing: 6) {
#if os(macOS)
          // iOS already has the name as the bar's large title (Sasha, 2026-11-30).
          Text(resolvedPerson.name)
            .font(Self.nameFont)
            .foregroundStyle(Color.Piratic.text)
#endif
          Text(roleTitle)
            .font(Self.roleFont)
            .foregroundStyle(Color.Piratic.text)

          ForEach(lifeLines, id: \.self) { line in
            Text(verbatim: line)
              .font(Self.metaFont)
              .foregroundStyle(Color.Piratic.subtitle)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }

      bioSlot
    }
    .padding(.horizontal, pageInset)
    .padding(.top, Self.verticalPadding)
    .padding(.bottom, 8)
    // The bar says what the sheet is; the name and roles are its heading, not twice.
    .infoPopup(Text("Information"),
               isPresented: $showingInfo, refreshKey: personMetadata.photos.count) {
      PersonInfoPopupContent(name: resolvedPerson.name,
                             roles: roleTitle,
                             lifeLines: lifeLines,
                             biography: biography,
                             photos: personMetadata.photos)
    }
  }

  /// The biography as the title page's synopsis: a few lines, the last fading into «ЕЩЁ»,
  /// the person's Info (whole text, facts, portraits) on a tap, as the title's synopsis
  /// opens its own. Its lines are kept while TMDB is asked, so the text coming in does not
  /// push the filmography down (Sasha, 2026-11-30).
  @ViewBuilder
  private var bioSlot: some View {
    if let biography, !biography.isEmpty {
      MediaItemPlotView(title: resolvedPerson.name, plot: biography,
                        maxLines: Self.bioLines, focus: $bioFocus,
                        onOpen: { showingInfo = true })
    } else if !personLoaded, resolvedPerson.tmdbPersonId != nil {
      Text(verbatim: Array(repeating: " ", count: Self.bioLines).joined(separator: "\n"))
        .font(MediaItemPlotView.font)
        .hidden()
        .accessibilityHidden(true)
    }
  }

  // MARK: - Credits row

  /// The section's name and count, then sort and posters / list over the grid, on the
  /// grid's margin. Sort only — person listings do not implement Type / Genre / Country /
  /// Years (Sasha, 2026-11-26).
  private var creditsHeader: some View {
    VStack(alignment: .leading, spacing: 10) {
      SectionHeader(
        "Credits",
        count: timelineCards.isEmpty ? nil : "\(creditsCount)"
      )

      HStack(spacing: 12) {
        LibraryFiltersBar(catalog: catalog, chrome: .sort).sort
        Spacer(minLength: 0)
        Picker("Layout", selection: $layoutRaw) {
          ForEach(MediaGridLayout.allCases) { layout in
            Label(LocalizedStringKey(layout.titleKey), systemImage: layout.systemImage)
              .labelStyle(.iconOnly)
              .tag(layout.rawValue)
          }
        }
        .pickerStyle(.segmented)
        .fixedSize()
      }
    }
    .padding(.horizontal, pageInset)
    .padding(.vertical, Self.verticalPadding)
  }

  /// Every credit the grid will hold: the cards drawn, and the kino.pub titles on pages not
  /// read yet. It said only what was loaded while the bar said kino.pub's total — «Всего 45»
  /// over «Фильмография 53» (Sasha, 2026-11-30).
  private var creditsCount: Int {
    // With the worker's answer, kino.pub titles on unread pages are already cards (linked
    // by TMDB id): adding kino.pub's remainder counted them twice (158 that became 134).
    if catalogChecked { return timelineCards.count }
    return timelineCards.count + max(0, (catalog.resultCount ?? 0) - catalog.items.count)
  }

  /// Under the name: how many of them kino.pub has («45 на Кинопабе»), not a «Всего» that read
  /// as the filmography's count.
  private var personSubtitle: String {
    guard !catalog.isLoading, var count = catalog.resultCount else {
      return LibraryBrowserSubtitle.text(for: catalog)
    }
    // kino.pub's total drifts as pages come (45 → 48); once all are read, what was listed
    // is the count, the same as the list's footer.
    if !catalog.hasMorePages, !catalog.isLoadingMore { count = catalog.items.count }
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

  /// What the person does, from TMDB's whole filmography: the department they are known
  /// for first, then the others by how many titles, up to three («Актриса, Продюсер,
  /// Режиссёр»). The acting word follows TMDB's gender. Without TMDB, the credit the
  /// page was opened from (Sasha, 2026-11-30).
  private var roleTitle: String {
    let roles = PersonRoleLine.roles(counts: personMetadata.roleCounts,
                                     knownFor: personMetadata.knownForDepartment)
    guard !roles.isEmpty else {
      if resolvedPerson.role == .actor, personMetadata.gender == .female {
        return "Person_Actress".localized
      }
      return resolvedPerson.role.titleKey.localized
    }
    return roles.map { PersonRoleLine.title($0, gender: personMetadata.gender) }
      .joined(separator: ", ")
  }

  /// Born (with age), died, birthplace: «6 авг. 1962 · 64 года», «Ипох, Малайзия».
  private var lifeLines: [String] {
    PersonRoleLine.lifeLines(birthday: personMetadata.birthday,
                             deathday: personMetadata.deathday,
                             place: personMetadata.placeOfBirth)
  }

  /// Put the title the viewer navigated from at the front of the filmography when
  /// `cast=` spelling missed it.
  private func seedSourceTitle() {
    guard let id = resolvedPerson.sourceItemID,
          let item = ListedItemCache.shared.item(id: id) else { return }
    catalog.ensureSeedItem(item)
  }

  /// What TMDB knows about the person and the worker's answer for their credits — asked
  /// alongside kino.pub's first page. Nil without a TMDB id.
  private struct FetchedPerson: Sendable {
    var metadata: PersonMetadata
    /// Nil when the worker did not answer (not configured or failed).
    var catalog: [String: CatalogTitle]?
  }

  private func fetchPersonMetadata() async -> FetchedPerson? {
    guard let tmdbId = resolvedPerson.tmdbPersonId else { return nil }
    let meta = await metadataService.person(id: tmdbId)
    // One round for every credit: kino.pub ids where the worker holds them.
    var found: [String: CatalogTitle]?
    if let lookup = metadataService.catalogTitles {
      found = await lookup.byTMDB(PersonFilmography.tmdbKeys(meta.credits))
    }
    return FetchedPerson(metadata: meta, catalog: found)
  }

  /// TMDB bio + also_known_as (retry Kinopub queries) + combined_credits (external cards).
  private func applyPersonMetadata(_ fetched: FetchedPerson?) async {
    defer { creditsResolved = true }
    guard let fetched else {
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
    let meta = fetched.metadata
    let beforeNames = resolvedPerson.queryNames
    personMetadata = meta
    personLoaded = true
    if let found = fetched.catalog {
      catalogTitles = found
      catalogChecked = true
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
      catalogChecked: catalogChecked,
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
