//
//  SearchView.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend
#if canImport(UIKit)
import UIKit
#endif

/// Search, sorting and filtering all live here so the Main tab can be a pure
/// browse surface (rows of artwork) the way tvOS apps present a home screen.
struct SearchView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @EnvironmentObject var authState: AuthState
  @Environment(\.appContext) var appContext

  @StateObject private var catalog: LibraryCatalog
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  /// What the search field shows. When this matches `filterFieldAnchor`, the
  /// catalog is filter-driven (query stays empty so the filter bar stays up).
//     #if os(tvOS)
//     UISearchBar
//     #endif
#if os(macOS)
  // Bound to the shell's always-visible toolbar field (`NavigationState.macSearchFieldText`).
#else
  @State private var searchFieldText = ""
#endif
  /// The label we stuffed into the field for a filter jump — editing away from
  /// it switches to a normal text search.
  @State private var filterFieldAnchor: String?
#if os(tvOS)
  /// kino.pub's own type-ahead for the typed text (`/v1.1/autocomplete`) — the
  /// suggestion row's completions. Empty offline; local titles stand in then.
  @State private var tvAutocomplete: [SearchAutocompleteEntry] = []
  /// First paint is the field, keyboard and filter chips. Catalog posters wait
  /// until this view has appeared so keyboard presentation is not behind a grid.
  @State private var chromeReady = false
  @Environment(\.scenePhase) private var scenePhase
#endif
  @State private var navigationTitleText: String = "Search".localized
#if !os(tvOS)
  @State private var showingFilters = false
  /// Native search-scope bar (Everywhere / Titles / People) — mirrors `catalog.searchField`.
  @State private var searchScope: LibrarySearchScope = .everywhere
#endif

  @Environment(\.openURL) private var openURL

  init(catalog: @autoclosure @escaping () -> LibraryCatalog) {
    _catalog = StateObject(wrappedValue: catalog())
  }

  /// Enough empty posters to sketch a couple of rows before the page arrives.
  private static let placeholderCount = 12

  var body: some View {
#if os(tvOS)
    if FeatureFlags.tvUIKitSearch {
      tvBody
    } else {
      standardBody
    }
#else
    standardBody
#endif
  }

#if os(tvOS)
  /// UIKit search (`TVSearchPage`): the system keyboard, suggestion row and scope bar
  /// over the same page collection every tab uses.
  ///
  /// Results are local first: every title the app already holds (`ContentStore` — Home
  /// rows, Library) is matched as you type and painted at once, then the server's
  /// answer fills in whatever the device did not know. Offline, search still finds what
  /// is on the shelves.
  private var tvBody: some View {
    @Bindable var errorHandler = errorHandler
    return RouteStack(tab: .search) {
      TVSearchPage(
        sections: chromeReady ? tvSections : [TVSearchFilters.row(catalog: catalog, searching: catalog.isSearching)],
        status: chromeReady ? tvStatus : .content,
        text: searchFieldText,
        placeholder: "Search".localized,
        suggestions: tvSuggestions,
        onTextChange: { searchFieldText = $0 },
        onCommit: { SearchHistory.record($0) },
        onSelect: { _, item in
          switch item {
          case .card(let card):
            SearchHistory.record(searchFieldText)
            navigationState.push(.detailsById(card.itemID))
          case .person(let person):
            guard let match = tvPeople.first(where: { $0.id == person.id }) else { return }
            SearchHistory.record(searchFieldText)
            navigationState.push(.person(match))
          case .chip(let chip) where chip.id == TVSearchFilters.clear:
            catalog.clearFilters()
          case .chip, .tile, .feature, .hero, .masthead, .info, .groupTitle, .placeholder:
            break
          }
        },
        onChipOption: { chip, option in
          TVSearchFilters.apply(chip: chip, option: option, to: catalog)
        },
        onChipSelection: { chip, selection in
          TVSearchFilters.applySelection(chip: chip, selection: selection, to: catalog)
        },
        onNearEnd: { section in
          // Only the listing pages. The first letters are an index over what is already
          // loaded: paging under them found a match or two a page, so the short grid kept
          // reaching its end and ran the listing to page 44 (2026-09-27). Nor do the
          // filter chips, the top cards or "Other Results" stand for the next page.
          guard letterFilter == nil, Self.pagedSectionIDs.contains(section.id) || section.id.hasPrefix("kind."),
                let last = catalog.items.last else { return }
          catalog.loadMoreContent(after: last)
        },
        contextMenuProvider: { card in
          MediaCardContextMenus.entries(for: card,
                                        surface: .shelf,
                                        menu: cardMenu,
                                        pushRoute: { navigationState.push($0) },
                                        openURL: { openURL($0) })
        },
        onRetry: { Task { await catalog.refresh() } }
      )
      .onAppear { chromeReady = true }
      .focusSection()
      // Horizontal and bottom only, never the top: the search container lays its
      // keyboard out below the tab bar from the top safe area — ignoring that put the
      // keyboard, suggestions and scope bar *under* the bar, and the focus engine found
      // nothing below the bar but the results (focus log, 2026-09-24). The sides are the
      // container's own: SwiftUI's 80 pt inset on top of UIKit's doubled the field's
      // indent and clipped the results' rails at 80 / 1840.
#if os(tvOS)
      .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
#else
      // iPhone and iPad keep the sides: the grid's `safeAreaPadding` then adds the page
      // inset to what covers that edge — the notch in landscape, the iPad's sidebar —
      // the same margin every bleeding page measures (`PageMargins`). Ignored, the
      // results ran under the notch (Sasha, 2026-11-16).
      .ignoresSafeArea(.container, edges: .bottom)
#endif
      .handleError(state: $errorHandler.state)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        if let pending = navigationState.pendingSearch {
          navigationState.pendingSearch = nil
          applyPending(pending)
        } else {
          if let query = DebugLaunch.searchQuery, searchFieldText.isEmpty {
            searchFieldText = query
          }
          // Catalog load starts with the tab bar (`TVSearchTabModel`). Revalidate
          // on first appear would rebuild the grid while the keyboard is presenting.
          // Re-entry still revalidates in `onChange` of the selected tab.
          if catalog.items.isEmpty {
            await catalog.load()
          }
        }
      }
      // Re-entering the tab honors `staleAfter` (~5 min). Force only when empty,
      // pull-to-refresh, or a filter / query change — not every tab hop.
      .onChange(of: navigationState.selectedTab) { old, tab in
        guard tab == .search, old != .search else { return }
        Task { await catalog.revalidate(force: false) }
      }
      .onChange(of: navigationState.searchRoutes.isEmpty) { _, atRoot in
        guard atRoot, navigationState.selectedTab == .search else { return }
        Task { await catalog.revalidate(force: false) }
      }
      .task { await cardMenu.refreshFolders() }
      .mediaCardNewFolderAlert(cardMenu)
      .onChange(of: navigationState.pendingSearch) { _, pending in
        guard let pending else { return }
        navigationState.pendingSearch = nil
        applyPending(pending)
      }
      .onChange(of: searchFieldText) { _, newValue in
        handleSearchFieldChange(newValue)
      }
      // Typed text lives for one visit: coming back to the app is the library again —
      // its filters and sort kept, the query gone (recents keep it one press away).
      .onChange(of: scenePhase) { _, phase in
        if phase == .background { searchFieldText = "" }
      }
      .task { TitleSearch.shared.loadTrending() }
      .task(id: trimmedQuery) {
        // Type-ahead after a short pause in typing; a new keystroke cancels this task.
        let query = trimmedQuery
        guard !query.isEmpty else { tvAutocomplete = []; return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let entries = (try? await appContext.contentService.autocomplete(query: query)) ?? []
        guard !Task.isCancelled else { return }
        tvAutocomplete = entries
      }
    }
  }

  private var trimmedQuery: String {
    searchFieldText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Every title the device already knows, matched on title and original title.
  /// Episode stills are skipped — their caption is an episode, not a title.
  private var localMatches: [MediaCard] { localMatches(catalog.searchQuery, prefix: false) }

  /// The first letters (below the search threshold): what is already on screen and on
  /// the device, by a word of the title starting with them — an index, not a search.
  private var letterFilter: String? {
    let query = trimmedQuery
    return !query.isEmpty && !catalog.isSearching ? query : nil
  }

  /// Under the first letters: titles on the device's shelves that match but are not in
  /// the listing — kept apart from it (see `SearchLetterFilter`).
  private var tvOtherResults: [MediaCard] {
    guard let letters = letterFilter else { return [] }
    return SearchLetterFilter.split(loaded: catalog.items.map { MediaCard($0) },
                                    elsewhere: localMatches(letters, prefix: true),
                                    letters: letters).others
  }

  private func localMatches(_ query: String, prefix: Bool) -> [MediaCard] {
    guard !query.isEmpty else { return [] }
    var seen = Set<Int>()
    var out: [MediaCard] = []
    for card in appContext.contentStore.allCards where !card.isLandscape && !card.opensCollection {
      guard !seen.contains(card.itemID),
            prefix ? card.hasWord(startingWith: query) : card.matchesSearch(query) else { continue }
      seen.insert(card.itemID)
      out.append(card)
    }
    return out
  }

  /// Local matches first, then whatever the server adds — while nothing narrows the
  /// search. A filter or a sort is the server's answer alone: the shelves' cards carry
  /// no genres or countries to filter on, and they would break the server's order.
  private var tvResults: [MediaCard] {
    let server = catalog.items.map { MediaCard($0) }
    if let letters = letterFilter {
      return SearchLetterFilter.split(loaded: server, elsewhere: [], letters: letters).matches
    }
    // Local titles only while the server's answer is the whole search: no type, and
    // every field (a shelf card cannot say whether a name matched its cast).
    guard catalog.isSearching, catalog.filter.kinds.isEmpty,
          catalog.searchField == nil || catalog.searchField == .title else { return server }
    // Local first in order, but a title the server also returned takes the server's
    // card: a shelf card carries no year or genres, and its line under the title was
    // empty (2026-09-26).
    let fromServer = Dictionary(server.map { ($0.itemID, $0) }, uniquingKeysWith: { first, _ in first })
    var seen = Set<Int>()
    var merged: [MediaCard] = []
    for card in localMatches + server where !seen.contains(card.itemID) {
      seen.insert(card.itemID)
      merged.append(fromServer[card.itemID] ?? card)
    }
    return merged
  }

  /// People whose name holds the query, from title hits *and* cast/director-only hits
  /// (`creditSearchItems`). Directors first, then cast. Multi-word queries require a
  /// strong name match so «майки мэдисон» does not promote Mike Rohl / Austin Madison.
  private var tvPeople: [MediaPerson] {
    let query = catalog.searchQuery
    guard !query.isEmpty else { return [] }
    // The scope says which credits count: titles only — none; actors / directors — that role.
    let roles: [MediaPerson.Role] = switch catalog.searchField {
    case .title: []
    case .cast: [.actor]
    case .director: [.director]
    case nil: [.director, .actor]
    }
    let pool = catalog.items + catalog.creditSearchItems
    var scored: [(score: Int, person: MediaPerson)] = []
    var seen = Set<String>()
    for role in roles {
      for item in pool {
        let credits = role == .director ? item.director : item.cast
        for name in credits.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) })
        where !name.isEmpty {
          guard let score = Self.personNameMatchScore(name: name, query: query) else { continue }
          guard seen.insert(name.lowercased()).inserted else { continue }
          scored.append((score, MediaPerson(name: name, role: role)))
        }
      }
    }
    scored.sort { $0.score > $1.score }
    return scored.prefix(Self.topPeopleLimit).map(\.person)
  }

  /// Higher is better. `nil` = not a person match worth showing.
  /// Multi-word: every query token must anchor a word of the name (order-free), or the
  /// whole query is a contiguous substring of the name. Single-word: prefix of a word.
  private static func personNameMatchScore(name: String, query: String) -> Int? {
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    let nameWords = name.split(separator: " ").map(String.init).filter { !$0.isEmpty }
    guard !nameWords.isEmpty else { return nil }
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return nil }

    if q.contains(" ") {
      let tokens = q.split(separator: " ").map(String.init).filter { !$0.isEmpty }
      guard tokens.count >= 2 else { return nil }
      // Contiguous full-query hit inside the name — strongest.
      if name.range(of: q, options: options) != nil {
        return 100 + tokens.count * 10
      }
      // Every token prefixes some name word; prefer covering more distinct words.
      var used = Set<Int>()
      var covered = 0
      for token in tokens {
        guard let index = nameWords.indices.first(where: { i in
          !used.contains(i)
            && nameWords[i].range(of: token, options: options.union(.anchored)) != nil
        }) else { return nil }
        used.insert(index)
        covered += 1
      }
      return 40 + covered * 10
    }

    // Single token: prefix of a name word only ("ма" → Мадс, not Томас).
    guard nameWords.contains(where: {
      $0.range(of: q, options: options.union(.anchored)) != nil
    }) else { return nil }
    if nameWords.contains(where: { $0.compare(q, options: options) == .orderedSame }) {
      return 80
    }
    return 30
  }

  /// The grids that are the listing itself, and so page.
  private static let pagedSectionIDs: Set<String> = ["browse", "results"]

  private static let topPeopleLimit = 3
  /// Two rows of three on screen, a few more a Right away.
  private static let topCardsLimit = 12

  /// The best matches as wide text cards, two rows deep, with the people whose name
  /// matched after the first two titles. No row title — the cards say what they are,
  /// and the rows under them get the height.
  private func topCards(from results: [MediaCard], omittingGenreIDs: Set<String> = []) -> TVPageSection? {
    let people = tvPeople.map { person in
      TVPageItem.person(TVUIKitPerson(
        id: person.id,
        name: person.name,
        nameComponents: TVUIKitPerson.nameComponents(from: person.name),
        caption: (person.role == .director ? "Director" : "Actor").localized,
        // A name from the credits carries no photo; the person page and Cast & Crew fall back
        // to kino.pub's portrait by name, and so does the card that opens it.
        photoURL: person.photoURL ?? ActorImageProvider.photoURL(for: person.name)
      ))
    }
    let titles = results.prefix(Self.topCardsLimit - people.count).map(TVPageItem.card)
    let items = Array(titles.prefix(2)) + people + Array(titles.dropFirst(2))
    guard !items.isEmpty else { return nil }
    // Two rows only once one row is full: two matches are a row of two, not a column.
    let columns = 3
    return .cards(id: "top", title: nil, columns: columns, rows: items.count > columns ? 2 : 1,
                  match: catalog.searchQuery, omittedCaptionGenreIDs: omittingGenreIDs, items: items)
  }

  private var tvSections: [TVPageSection] {
    let results = tvResults
    let filters = TVSearchFilters.row(catalog: catalog, searching: catalog.isSearching)
    // The first letters: the listing's matches, then — apart, under a title, so a
    // filtered listing is never diluted — what else on the device matches.
    if letterFilter != nil {
      let others = tvOtherResults
      return [
        filters,
        results.isEmpty ? nil : TVPageSection.posters(id: "browse", title: nil, flow: .grid, caption: .always,
                                                     omittedCaptionGenreIDs: catalog.filter.captionOmittedGenreIDs,
                                                     cards: results),
        others.isEmpty ? nil : TVPageSection.posters(id: "others", title: "Other Results".localized, flow: .grid,
                                                     caption: .always,
                                                     omittedCaptionGenreIDs: catalog.filter.captionOmittedGenreIDs,
                                                     cards: others)
      ].compactMap { $0 }
    }
    if results.isEmpty {
      // The filter row stays over "No Results" / a failed load: a filter or sort that
      // emptied the page is undone from there (`TVPageStatus` shows under chip rows).
      return catalog.isLoading
        ? [filters, .placeholder(id: "results", title: nil, kind: .poster, columns: 6, flow: .grid)]
        : [filters]
    }
    // Browsing (empty field): the catalog in the chosen order, as one grid.
    guard catalog.isSearching else {
      return [filters, .posters(id: "browse", title: nil, flow: .grid, caption: .always,
                                loadsMore: catalog.hasMorePages,
                                omittedCaptionGenreIDs: catalog.filter.captionOmittedGenreIDs,
                                cards: results)]
    }
    // The best matches as cards, then a titled rail per kind — Фильмы, Сериалы,
    // Документалки… `sectioned=1` would have the server group them, but it answers
    // the same flat list (2026-09-26), so the one answer is filed by each title's
    // type. One kind only (the type filter, or all there is): one grid, no title.
    let groups = Self.kindGroups(results, types: catalog.itemTypes)
    let filterOmit = catalog.filter.captionOmittedGenreIDs
    let omitted = groups.count == 1
      ? (groups.first?.0.redundantCaptionGenreID.map { Set([$0]) } ?? filterOmit)
      : filterOmit
    let cards = topCards(from: results, omittingGenreIDs: omitted)
    guard groups.count > 1 else {
      return [filters, cards, .posters(id: "results", title: nil, flow: .grid, caption: .always,
                                       loadsMore: catalog.hasMorePages,
                                       omittedCaptionGenreIDs: omitted, cards: results)]
        .compactMap { $0 }
    }
    return [filters, cards].compactMap { $0 } + groups.map { kind, cards in
      let omitted = kind.redundantCaptionGenreID.map { Set([$0]) } ?? []
      return TVPageSection.posters(id: "kind.\(kind.rawValue)", title: kind.titleKey.localized,
                                   caption: .always, omittedCaptionGenreIDs: omitted, cards: cards)
    }
  }

  /// Results by kino.pub's kinds, in the Type menu's order. A title the server did not
  /// return (a local match) is filed by what its card knows: series or not.
  private static func kindGroups(_ cards: [MediaCard],
                                 types: [Int: MediaType]) -> [(CatalogKind, [MediaCard])] {
    var groups: [CatalogKind: [MediaCard]] = [:]
    for card in cards {
      let kind: CatalogKind = switch types[card.itemID] {
      case .serial?: .series
      case .documovie?, .docuserial?: .documentaries
      case .tvshow?: .tvShows
      case .concert?: .concerts
      case .movie?, .threeD?: .movies
      case nil: card.isSeries ? .series : .movies
      }
      groups[kind, default: []].append(card)
    }
    return CatalogKind.allCases.compactMap { kind in groups[kind].map { (kind, $0) } }
  }

  private var tvStatus: TVPageStatus {
    let empty = tvResults.isEmpty
    if catalog.loadFailed && empty {
      return .failed(message: catalog.loadError?.userFacingMessage
                       ?? "Check your connection and try again.".localized,
                     retryTitle: "Try Again".localized)
    }
    if empty && !catalog.isLoading {
      if !catalog.isSearching, letterFilter == nil, catalog.filter.hasActiveFilters {
        return .message("Nothing Matches These Filters".localized)
      }
      if catalog.isSearching { return .message("No Results".localized) }
      if letterFilter != nil, tvOtherResults.isEmpty { return .message("No Results".localized) }
    }
    return .content
  }

  /// Empty field: recent queries, then starters. Typing: recents that still match,
  /// then kino.pub's own type-ahead — or, offline, titles the device knows that start
  /// with what was typed.
  private var tvSuggestions: [TVSearchSuggestion] {
    let query = trimmedQuery
    let recents = SearchHistory.recent
    guard !query.isEmpty else {
      let starters = SearchStarters.current.filter { starter in
        !recents.contains { $0.caseInsensitiveCompare(starter) == .orderedSame }
      }
      return (recents.map { TVSearchSuggestion($0, kind: .recent) }
        + starters.map { TVSearchSuggestion($0, kind: .suggested) }).prefix(8).map { $0 }
    }
    let matchingRecents = recents.filter {
      $0.localizedCaseInsensitiveContains(query) && $0.caseInsensitiveCompare(query) != .orderedSame
    }
    let completions = tvAutocomplete.isEmpty
      ? localMatches.map(\.title).filter {
          $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
        }
      : tvAutocomplete.map(\.title)
    var seen = Set<String>([query.lowercased()])
    let items = matchingRecents.map { TVSearchSuggestion($0, kind: .recent) }
      + completions.map { TVSearchSuggestion($0, kind: .suggested) }
    return items.filter { seen.insert($0.text.lowercased()).inserted }.prefix(6).map { $0 }
  }
#endif

  private var standardBody: some View {
    @Bindable var errorHandler = errorHandler
    return RouteStack(tab: .search) {
      Group {
        if catalog.loadFailed && catalog.items.isEmpty {
          // First page failed — full-screen retry. A failed page further down keeps
          // the grid and only adds an inline retry at its bottom.
          UnavailableView(title: "Couldn't Load",
                          systemImage: "wifi.exclamationmark",
                          message: catalog.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                          retryTitle: "Try Again",
                          onRetry: {
            Task { await catalog.refresh() }
          })
        } else {
          ContentItemsListView(
            items: $catalog.items,
            onLoadMoreContent: { item in
              catalog.loadMoreContent(after: item)
            },
            navigationLinkProvider: { item in
              SearchRoutesLinkProvider().link(for: item)
            },
            contextMenuProvider: { item in
              MediaCardContextMenus.entries(
                for: item,
                menu: cardMenu,
                pushRoute: { navigationState.push($0) },
                openURL: { openURL($0) }
              )
            },
            placeholderCount: showsPlaceholders ? Self.placeholderCount : 0,
            emptyMessage: showsEmptyMessage ? "No Results" : nil,
            emptyAction: catalog.filter.hasActiveFilters
              ? (title: "Clear All Filters", action: { catalog.clearFilters() }) : nil,
            pagination: catalog.paginationState,
            onRetryPagination: {
              catalog.retryPagination()
            }
          )
          .environment(\.catalogCaptionOmittedGenreIDs, catalog.filter.captionOmittedGenreIDs)
          .environment(\.scrollMemory, catalog.scrollMemory)
        }
      }
#if os(macOS)
      // Finder/Photos: compact trailing toolbar field + suggestion menu; not under-tab chrome.
      .macToolbarSearch()
      // Where the query looks is the field's magnifier menu (`macSearchField`), as in
      // Notes — not a scope bar under the toolbar.
      .onChange(of: navigationState.macSearchField, initial: true) { _, field in
        if catalog.searchField != field { catalog.updateSearchField(field) }
      }
      .navigationTitle("Search")
#elseif os(iOS) || os(visionOS)
      // App Store / Music / TV Search: field always under the large title — not pull-to-reveal
      // (`.automatic`), which on iPhone with `.inlineLarge` often painted a dead, non-tappable
      // drawer (KP-53). `navigationBarDrawer` is iOS-only; tvOS keeps `.automatic` below.
      // Centered drawer stays — do not move to trailing `.toolbar` / Photos minimize.
      .searchable(text: $searchFieldText,
                  placement: .navigationBarDrawer(displayMode: .always),
                  prompt: Text("Search"))
      .searchSuggestions {
        // Only while the field is empty — who and what is current right now: once there
        // is a query, the results below are the better answer and a menu over them is in
        // the way.
        TitleSearchSuggestions(text: searchFieldText, showsQuickResults: false)
      }
      .task { TitleSearch.shared.loadTrending() }
      .librarySearchScopes($searchScope)
      .platformNavigationTitle(navigationTitleText)
#else
      .searchable(text: $searchFieldText, placement: .automatic)
      .searchSuggestions {
        if searchFieldText.isEmpty {
          Section("Try Searching") {
            ForEach(SearchStarters.current, id: \.self) { starter in
              Text(starter).searchCompletion(starter)
            }
          }
        }
      }
      .platformNavigationTitle(navigationTitleText)
#endif
#if !os(tvOS)
      // Notes-style count under the title (Всего / Найдено) — restored on Mac + iPad
      // (Sasha, 2026-11-26). Search scopes stay under the centered field.
#if !os(visionOS)
      .navigationSubtitle(LibraryBrowserSubtitle.text(for: catalog))
#endif
      .toolbar {
        LibraryFiltersToolbar(catalog: catalog,
                              chrome: .full,
                              showingFilters: $showingFilters)
      }
      .catalogGridChrome()
#if os(macOS)
      // The Mac's four places (directors too) go straight to the field's menu; the
      // three-way scope bar's mapping folded «Режиссёры» into actors.
      .onChange(of: catalog.searchField) { _, field in
        if navigationState.macSearchField != field { navigationState.macSearchField = field }
      }
#else
      .onChange(of: searchScope) { _, scope in
        catalog.updateSearchField(scope.field)
      }
      .onChange(of: catalog.searchField) { _, field in
        let mapped = LibrarySearchScope.from(field)
        if searchScope != mapped { searchScope = mapped }
      }
#endif
      .sheet(isPresented: $showingFilters) {
        LibraryFilterSheet(catalog: catalog)
#if os(macOS)
          .frame(minWidth: 420, minHeight: 560)
#endif
      }
#endif
      .handleError(state: $errorHandler.state)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        if let pending = navigationState.pendingSearch {
          navigationState.pendingSearch = nil
          applyPending(pending)
        } else {
          await catalog.load()
        }
      }
      .task { await cardMenu.refreshFolders() }
      .mediaCardNewFolderAlert(cardMenu)
      .onChange(of: navigationState.pendingSearch) { _, pending in
        guard let pending else { return }
        navigationState.pendingSearch = nil
        applyPending(pending)
      }
#if os(macOS)
      .onChange(of: navigationState.macSearchFieldText) { _, newValue in
        handleSearchFieldChange(newValue)
      }
#else
      .onChange(of: searchFieldText) { _, newValue in
        handleSearchFieldChange(newValue)
      }
#endif
    }
  }

  private func applyPending(_ pending: PendingSearch) {
    filterFieldAnchor = pending.title
#if os(macOS)
    navigationState.macSearchFieldText = pending.title
#else
    searchFieldText = pending.title
#endif
    navigationTitleText = pending.title
    catalog.applyExternalFilter(pending.filter)
  }

  private func handleSearchFieldChange(_ newValue: String) {
    if let anchor = filterFieldAnchor {
      guard newValue != anchor else { return }
      filterFieldAnchor = nil
      navigationTitleText = "Search".localized
      catalog.clearFilters()
      catalog.query = newValue
      return
    }
    catalog.query = newValue
    if newValue.trimmingCharacters(in: .whitespaces).isEmpty {
      navigationTitleText = "Search".localized
    }
  }

  private var showsPlaceholders: Bool {
    catalog.items.isEmpty && catalog.isLoading
  }

  /// A typed query that found nothing, or filters that left nothing (a genre jump, no
  /// query): both say so, the latter with «Сбросить все фильтры».
  private var showsEmptyMessage: Bool {
    catalog.items.isEmpty && !catalog.isLoading
      && (catalog.isSearching || catalog.filter.hasActiveFilters)
  }
}

#if os(tvOS)
/// The pull-downs above tvOS search results: type, genre, country, years, the other
/// filters, and the sort at the trailing end. System `UIButton` menus
/// (`TVPageChip.menu`); every pick is a `LibraryFilter` change. What the server applies
/// (verified live 2026-09-26, docs/providers/kinopub/video.md): type, genre, country (a
/// comma is OR), year and rating ranges (`conditions[]`), quality ("at least"),
/// finished. AC3 and "no adverts" are filtered on the device from fields every result
/// carries. Language, voiceover, age and subtitles are not offered: the mobile API
/// ignores every form of them tried.
///
/// Type, genre and country are multi-select — a pick toggles and the menu stays up.
/// Every type is on by default (no `type` sent); no genre, no country by default.
enum TVSearchFilters {
  static let type = "type", genre = "genre", country = "country", years = "years"
  static let facets = "facets", sort = "sort"
  private static let any = "any"
  static let rating = "rating", scope = "scope"
  /// The round × that clears every filter. Off for now (2026-09-26): the row starts
  /// with sort and Filters, and the × pushed every pill along when it appeared.
  static let clear = "clear"
  /// Where a typed query looks (`field=`): everywhere (three requests, see
  /// `LibraryCatalog.searchesEveryField`), or titles / actors / directors alone.
  private static let scopes: [(field: SearchItemsRequest.Field, optionKey: String)] = [
    (.title, "Scope_TitlesOnly"), (.cast, "Scope_InActors"), (.director, "Scope_InDirectors")
  ]

  /// The kinds on — empty is "Все".
  static func selectedKinds(_ filter: LibraryFilter) -> Set<CatalogKind> { filter.kinds }

  /// Sort, and — when the page's listing can actually be narrowed — the type
  /// pull-down. Search keeps the full row (`row`); a collection can only be
  /// reordered, and a person's credits take type because `/v1/items` does.
  /// The Library header draws the same chips inside `TVPageHeaderView`.
  @MainActor
  static func controlChips<Catalog: FilterBarDriver>(catalog: Catalog,
                                                     includeType: Bool,
                                                     sortAlignment: TVPageChip.Alignment = .leading,
                                                     showsTitle: Bool = true) -> [TVPageChip] {
    let filter = catalog.filter
    let sortChip = TVPageChip(
      id: sort,
      title: filter.sort.titleKey.localized,
      systemImage: "arrow.up.arrow.down",
      menu: sortMenu(filter),
      isActive: false,
      alignment: sortAlignment,
      showsTitle: showsTitle
    )
    return includeType ? [sortChip, typeChip(for: filter)] : [sortChip]
  }

  @MainActor
  static func controls<Catalog: FilterBarDriver>(catalog: Catalog,
                                                 includeType: Bool,
                                                 sortAlignment: TVPageChip.Alignment = .leading) -> TVPageSection {
    .chips(id: "filters", title: nil, chips: controlChips(catalog: catalog,
                                                          includeType: includeType,
                                                          sortAlignment: sortAlignment))
  }

  static let folderRename = "folder.rename"
  static let folderDelete = "folder.delete"
  static let folderActions = "folder.actions"
  static let followingUnwatched = "following.unwatched"
  static let followingAll = "following.all"

  /// Following's Unwatched / All switch — the same `TVPageChip` Search uses, filled
  /// when selected. Default is Unwatched.
  @MainActor
  static func followingScopeChips(_ scope: LibraryFollowingScope) -> [TVPageChip] {
    [
      TVPageChip(id: followingUnwatched, title: "Library_Unwatched".localized,
                 isActive: scope == .unwatched),
      TVPageChip(id: followingAll, title: "All".localized,
                 isActive: scope == .all)
    ]
  }

  /// One ellipsis before sort: Rename / Delete in a system menu, same actions the
  /// sidebar context menu uses.
  @MainActor
  static func folderActionChips() -> [TVPageChip] {
    [
      TVPageChip(
        id: folderActions,
        title: "Library_FolderMenu".localized,
        systemImage: "ellipsis",
        menu: .init(nodes: [
          .option(.init(id: folderRename, title: "Rename".localized, systemImage: "pencil"),
                  isSelected: false),
          .option(.init(id: folderDelete, title: "Delete Folder".localized, systemImage: "trash",
                        isDestructive: true),
                  isSelected: false)
        ]),
        showsTitle: false
      )
    ]
  }

  /// Library section header: Following gets Unwatched/All instead of Type; a folder
  /// puts the ellipsis before sort.
  @MainActor
  static func libraryHeaderChips(catalog: LibrarySectionCatalog,
                                 section: LibrarySection) -> [TVPageChip] {
    let sort = controlChips(catalog: catalog, includeType: false, showsTitle: false)
    switch section {
    case .watchlist:
      return sort + followingScopeChips(catalog.followingScope)
    case .folder:
      return folderActionChips() + controlChips(catalog: catalog, includeType: true, showsTitle: false)
    default:
      return controlChips(catalog: catalog, includeType: true, showsTitle: false)
    }
  }

  /// Type — "Все" on top, checked by default. Types combine freely; the presets
  /// (anime, cartoons, shorts, stand-up) stand alone under a divider.
  @MainActor
  static func typeChip(for filter: LibraryFilter) -> TVPageChip {
    let kinds = selectedKinds(filter)
    let presets: [CatalogKind] = [.anime, .cartoons, .shorts, .standup]
    let kindOption = { (kind: CatalogKind) in option(kind.rawValue, kind.titleKey.localized, kinds.contains(kind)) }
    return TVPageChip(
      id: type,
      title: kindsTitle(kinds),
      menu: .init(nodes: [.section(title: nil, children: [option(any, "All".localized, kinds.isEmpty)]
                                    + CatalogKind.allCases.filter { $0.axis == .type }.map(kindOption)),
                          .section(title: nil, children: presets.map(kindOption))],
                  keepsPresented: true, exclusiveOptionID: any,
                  optionGroups: Dictionary(uniqueKeysWithValues: CatalogKind.allCases.map {
                    ($0.rawValue, $0.axis == .type ? 0 : 1)
                  }),
                  soloGroups: [1]),
      isActive: !kinds.isEmpty
    )
  }

  /// A genre's filter name — the plural ("Военные", "Вестерны") where there is one.
  static func genreTitle(_ genre: MediaGenre) -> String {
    GenrePluralName.title(of: genre)
  }

  /// "Драма", or "Драма +2" for several.
  private static func summary(_ titles: [String], none: String) -> String {
    guard let first = titles.first else { return none }
    return titles.count == 1 ? first : "\(first) +\(titles.count - 1)"
  }

  /// The sort fields as Apple Podcasts lists them (`SortMenuSections` on the other
  /// platforms): names that never change, the checked one with its direction under it;
  /// picking it again turns the direction round (`apply`).
  static func sortMenu(_ filter: LibraryFilter) -> TVPageChip.Menu {
    .init(options: MediaSortOrder.allCases.map { order in
      let direction = filter.sortDescending ? order.descendingTitleKey : order.ascendingTitleKey
      return .init(id: order.rawValue, title: order.titleKey.localized,
                   subtitle: order == filter.sort ? direction.localized : nil)
    }, selectedID: filter.sort.rawValue)
  }

  private static func option(_ id: String, _ title: String, _ selected: Bool) -> TVPageChip.MenuNode {
    .option(.init(id: id, title: title), isSelected: selected)
  }

  @MainActor
  static func row<Catalog: FilterBarDriver>(catalog: Catalog, searching: Bool) -> TVPageSection {
    let filter = catalog.filter
    let kinds = selectedKinds(filter)
    let genreAxis = kinds.contains { $0.axis == .genre }
    let typeChip = Self.typeChip(for: filter)

    // Genre — one list, a divider between sets, each set largest first; only the sets
    // the chosen kinds use. Gone while a preset is on: the preset owns the `genre`
    // parameter, and the API has no genre AND (a comma is OR, `genre[]` is a 502).
    let sets = kinds.isEmpty ? Set(GenreKind.allCases) : Set(kinds.flatMap(\.genreKinds))
    let picked = Set(filter.genreIDs)
    let sections = GenreKind.allCases.filter(sets.contains).map { kind in
      GenrePopularity.sorted(catalog.genres.filter { $0.kind == kind })
        .map { option("\($0.id)", genreTitle($0), picked.contains($0.id)) }
    }.filter { !$0.isEmpty }
    let anyGenre = option(any, "Any_Masculine".localized, picked.isEmpty)
    let genreNodes: [TVPageChip.MenuNode] = sections.enumerated().map { index, options in
      .section(title: nil, children: index == 0 ? [anyGenre] + options : options)
    }
    let genreChip = TVPageChip(
      id: genre,
      title: summary(catalog.genres.filter { picked.contains($0.id) }.map(genreTitle), none: "Genre".localized),
      menu: .init(nodes: genreNodes.isEmpty ? [anyGenre] : genreNodes, keepsPresented: true, exclusiveOptionID: any),
      isActive: !picked.isEmpty
    )

    // Country — kino.pub's popularity order, "Любая" first.
    let countries = filter.countryIDs
    let countryChip = TVPageChip(
      id: country,
      title: summary(catalog.countries.filter { countries.contains($0.id) }.map(\.title), none: "Country".localized),
      menu: .init(nodes: [option(any, "Any_Feminine".localized, countries.isEmpty)]
                    + catalog.countries.map { option("\($0.id)", $0.title, countries.contains($0.id)) },
                  keepsPresented: true, exclusiveOptionID: any),
      isActive: !countries.isEmpty
    )

    let yearsChip = TVPageChip(
      id: years,
      title: yearsTitle(filter),
      menu: .init(nodes: yearNodes(filter)),
      isActive: filter.yearFrom != nil || filter.yearTo != nil
    )

    // Rating — Kinopoisk and IMDb, each from–to.
    let ratingChip = TVPageChip(
      id: rating,
      title: ratingTitle(filter) ?? "Filter_Rating".localized,
      menu: .init(nodes: ratingNodes(filter)),
      isActive: ratingTitle(filter) != nil
    )

    // A typed query: where to look, then the type — kino.pub's search takes nothing
    // else (for now; the other picks stay and come back with the empty field).
    if searching {
      let current = catalog.searchField
      let scopeChip = TVPageChip(
        id: scope,
        // The pick itself, as the menu words it.
        title: scopes.first { $0.field == current }?.optionKey.localized ?? "Scope_Everywhere".localized,
        menu: .init(nodes: [option("scope.all", "Scope_Everywhere".localized, current == nil)]
                      + scopes.map { option("scope.\($0.field.rawValue)", $0.optionKey.localized, current == $0.field) }),
        isActive: current != nil
      )
      return .chips(id: "filters", title: nil, chips: [typeChip, scopeChip])
    }

    // Sort, then Filters (a round icon until something in it is set, then what is
    // set), then the stack — Тип, Жанр, Рейтинг, Год, Страна — with the ones in play
    // moved to its front in that order. A horizontal rail: nothing is pinned to the
    // trailing edge for a longer row to run into.
    // Sort is a round icon of fixed size, like Filters at rest: the order's name is
    // in its menu (and is the button's accessibility label), not on the row.
    let sortChip = TVPageChip(
      id: sort,
      title: filter.sort.titleKey.localized,
      systemImage: "arrow.up.arrow.down",
      menu: sortMenu(filter),
      showsTitle: false
    )
    let facetsLabel = facetsTitle(filter)
    let facetsChip = TVPageChip(
      id: facets,
      title: facetsLabel ?? "Filters".localized,
      // Filled once something in it is set — the label beside it says what.
      systemImage: facetsLabel == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill",
      menu: .init(nodes: facetNodes(filter, episodic: kinds.isEmpty || kinds.contains(where: \.isEpisodic))),
      isActive: facetsLabel != nil,
      showsTitle: facetsLabel != nil
    )
    let stack = [typeChip, genreAxis ? nil : genreChip, ratingChip, yearsChip, countryChip].compactMap { $0 }
    // if filter.hasActiveFilters { × — see `clear` }
    return .chips(id: "filters", title: nil,
                  chips: [sortChip, facetsChip] + stack.filter(\.isActive) + stack.filter { !$0.isActive })
  }

  /// "Тип", "Фильмы", "Фильмы и сериалы", "Без концертов" (every type but one), or
  /// "Фильмы +2".
  private static func kindsTitle(_ kinds: Set<CatalogKind>) -> String {
    guard !kinds.isEmpty else { return "Type".localized }
    let picked = CatalogKind.allCases.filter(kinds.contains)
    let typeKinds = CatalogKind.allCases.filter { $0.axis == .type }
    if picked.count == typeKinds.count - 1, picked.allSatisfy({ $0.axis == .type }),
       let missing = typeKinds.first(where: { !kinds.contains($0) }) {
      return missing.withoutTitleKey.localized
    }
    if picked.count == 2 {
      return String(format: "%@ and %@".localized, picked[0].titleKey.localized, picked[1].titleKey.localized.lowercased())
    }
    return summary(picked.map { $0.titleKey.localized }, none: "Type".localized)
  }

  // MARK: Years

  private static var currentYear: Int { Calendar.current.component(.year, from: Date()) }
  /// kino.pub's catalogue starts in 1912 — the lower bound, and the default "from".
  private static let firstYear = 1912

  /// Default: 1912 to this year — no condition sent. A bound at its default is `nil`.
  private static func yearsTitle(_ filter: LibraryFilter) -> String {
    switch (filter.yearFrom, filter.yearTo) {
    case let (from?, to?): return from == to ? "\(from)" : "\(from)–\(to)"
    case let (from?, nil): return String(format: "from %lld".localized, from)
    case let (nil, to?): return String(format: "to %lld".localized, to)
    default: return "Filter_Year".localized
    }
  }

  /// "Начиная с ▸" (1912 checked by default, this year first in the list for reach) and
  /// "До ▸" (this year by default). A pick closes the menu and applies at once.
  private static func yearNodes(_ filter: LibraryFilter) -> [TVPageChip.MenuNode] {
    let years = Array((firstYear...currentYear).reversed())
    let from = filter.yearFrom ?? firstYear
    let to = filter.yearTo ?? currentYear
    return [
      .submenu(title: "Years_From".localized, subtitle: "\(from)",
               children: years.map { option("from.\($0)", "\($0)", from == $0) }),
      .submenu(title: "Years_To".localized, subtitle: "\(to)",
               children: years.map { option("to.\($0)", "\($0)", to == $0) })
    ]
  }

  // MARK: Filters

  /// "От" 0…9 up, "До" 10…1 down — the ends of the scale are no bound, so low ratings
  /// are as findable as high ones.
  private static let ratingFloors = Array(0...9)
  private static let ratingCeilings = Array((1...10).reversed())

  /// "5+" (up to the top of the scale) or "7–9".
  private static func ratingRange(_ min: Double?, _ max: Double?) -> String {
    let lo = min.map(Int.init) ?? 0
    let hi = max.map(Int.init) ?? 10
    return hi == 10 ? "\(lo)+" : "\(lo)–\(hi)"
  }

  /// "КП 5+", "IMDb 7–9", "КП 5+, IMDb 7–9" — only what is set; `nil` when neither is.
  private static func ratingTitle(_ filter: LibraryFilter) -> String? {
    var parts: [String] = []
    if filter.kinopoiskMin != nil || filter.kinopoiskMax != nil {
      parts.append("\("Filter_KP_Short".localized) \(ratingRange(filter.kinopoiskMin, filter.kinopoiskMax))")
    }
    if filter.imdbMin != nil || filter.imdbMax != nil {
      parts.append("IMDb \(ratingRange(filter.imdbMin, filter.imdbMax))")
    }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  /// Kinopoisk ▸ and IMDb ▸, each "от" 0…9 and "до" 10…1, the range as the second line.
  private static func ratingNodes(_ filter: LibraryFilter) -> [TVPageChip.MenuNode] {
    func range(_ prefix: String, _ name: String, _ min: Double?, _ max: Double?) -> TVPageChip.MenuNode {
      let lo = min.map(Int.init) ?? 0
      let hi = max.map(Int.init) ?? 10
      return .submenu(title: name, subtitle: String(format: "Filter_Range %lld %lld".localized, lo, hi), children: [
        .section(title: "Range_From".localized,
                 children: ratingFloors.map { option("\(prefix).min.\($0)", "\($0)", lo == $0) }),
        .section(title: "Range_To".localized,
                 children: ratingCeilings.map { option("\(prefix).max.\($0)", "\($0)", hi == $0) })
      ])
    }
    return [range("kp", "Filter_Kinopoisk".localized, filter.kinopoiskMin, filter.kinopoiskMax),
            range("imdb", "IMDb", filter.imdbMin, filter.imdbMax)]
  }

  /// What Filters holds when anything in it is set — "4K", "от 720p", "4K, завершённые"
  /// — or `nil` (the chip is then a round icon).
  private static func facetsTitle(_ filter: LibraryFilter) -> String? {
    var parts: [String] = []
    if let quality = filter.minimumQuality {
      parts.append(quality == .uhd4K ? quality.title : String(format: "Filter_From %@".localized, quality.title))
    }
    if filter.finishedOnly {
      let status = "Status_Finished".localized
      parts.append(parts.isEmpty ? status : status.lowercased())
    }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  private static let qualities: [VideoQuality] = [.uhd4K, .fullHD1080, .hd720]

  /// "Только 4K", "Full HD 1080p+", "HD 720p+" — each at least that good.
  private static func qualityTitle(_ quality: VideoQuality) -> String {
    switch quality {
    case .uhd4K: "Quality_4K_Only".localized
    case .fullHD1080: "Full HD 1080p+"
    case .hd720: "HD 720p+"
    case .sd480: "SD 480p+"
    }
  }

  /// Quality and — while an episodic type is on — status, as submenus with their
  /// value as the second line.
  private static func facetNodes(_ filter: LibraryFilter, episodic: Bool) -> [TVPageChip.MenuNode] {
    // "Любое" first and checked by default.
    let quality = TVPageChip.MenuNode.submenu(
      title: "Quality".localized,
      subtitle: filter.minimumQuality.map(qualityTitle) ?? "Any_Neuter".localized,
      children: [option("q.any", "Any_Neuter".localized, filter.minimumQuality == nil)]
        + qualities.map { option("q.\($0.rawValue)", qualityTitle($0), filter.minimumQuality == $0) }
    )
    // Only what the server filters: no AC3 / adverts facets (the API ignores both; a
    // client-side filter breaks paging), "finished only" while an episodic type is on.
    var nodes: [TVPageChip.MenuNode] = [quality]
    // Статус ▸ Все ✓ / Завершённые. No "airing": the API cannot select it.
    if episodic {
      nodes.append(.submenu(title: "Filter_Status".localized,
                            subtitle: (filter.finishedOnly ? "Status_Finished" : "All").localized,
                            children: [option("status.all", "All".localized, !filter.finishedOnly),
                                       option("status.finished", "Status_Finished".localized, filter.finishedOnly)]))
    }
    return nodes
  }

  // MARK: Picks

  @MainActor
  static func apply<Catalog: FilterBarDriver>(chip: String, option: String, to catalog: Catalog) {
    // Type, genre and country are multi-selects: they arrive whole, through
    // `applySelection`, when their menu closes.
    switch chip {
    case years:
      let parts = option.split(separator: ".").map(String.init)
      guard parts.count == 2 else { return }
      guard let picked = Int(parts[1]) else { return }
      catalog.update { filter in
        filter.years = nil
        // A bound at its default (1912 / this year) is no condition at all.
        if parts[0] == "from" {
          filter.yearFrom = picked == firstYear ? nil : picked
        } else {
          filter.yearTo = picked == currentYear ? nil : picked
        }
        // A crossed range reads as "that one year".
        if let from = filter.yearFrom, let to = filter.yearTo, from > to {
          if parts[0] == "from" { filter.yearTo = from } else { filter.yearFrom = to }
        }
      }
    case facets, rating:
      applyFacet(option, to: catalog)
    case scope:
      let id = String(option.dropFirst("scope.".count))
      catalog.updateSearchField(SearchItemsRequest.Field(rawValue: id))
    case sort:
      if let order = MediaSortOrder(rawValue: option) {
        catalog.update {
          if $0.sort == order {
            $0.sortDescending.toggle()
          } else {
            $0.sort = order
            $0.sortDescending = order.prefersDescending
          }
        }
      }
    default:
      break
    }
  }

  /// A multi-select menu closed: its whole selection at once.
  @MainActor
  static func applySelection<Catalog: FilterBarDriver>(chip: String, selection: Set<String>, to catalog: Catalog) {
    let everything = selection.contains(any) || selection.isEmpty
    switch chip {
    case type:
      catalog.update { filter in
        let kinds = everything ? [] : Set(selection.compactMap(CatalogKind.init(rawValue:)))
        filter.kinds = kinds
        filter.contentType = nil
        filter.contentTypes = []
        // Genres of a set no chosen kind uses no longer apply; nor does "finished"
        // without an episodic kind.
        let sets = kinds.isEmpty ? Set(GenreKind.allCases) : Set(kinds.flatMap(\.genreKinds))
        let applicable = Set(catalog.genres.filter { $0.kind.map(sets.contains) ?? true }.map(\.id))
        // A preset owns the `genre` parameter — its genre chip is gone, and so are picks.
        filter.genreIDs = kinds.contains { $0.axis == .genre } ? [] : filter.genreIDs.filter(applicable.contains)
        filter.genreID = nil
        if !kinds.isEmpty, !kinds.contains(where: \.isEpisodic) { filter.finishedOnly = false }
      }
    case genre:
      catalog.update { filter in
        filter.genreID = nil
        filter.genreIDs = everything ? [] : selection.compactMap(Int.init).sorted()
      }
    case country:
      catalog.update { filter in
        filter.countryID = nil
        filter.countryIDs = everything ? [] : Set(selection.compactMap(Int.init))
      }
    default:
      break
    }
  }

  @MainActor
  private static func applyFacet<Catalog: FilterBarDriver>(_ option: String, to catalog: Catalog) {
    let parts = option.split(separator: ".").map(String.init)
    if parts.count == 2, parts[0] == "status" {
      catalog.update { $0.finishedOnly = parts[1] == "finished" }
      return
    }
    if parts.count == 2, parts[0] == "q" {
      catalog.update { $0.minimumQuality = Int(parts[1]).flatMap(VideoQuality.init(rawValue:)) }
      return
    }
    // "kp.min.7", "imdb.max.any"
    guard parts.count == 3, let number = Double(parts[2]) else { return }
    // The ends of the scale are no bound at all.
    let value: Double? = (parts[1] == "min" && number <= 0) || (parts[1] == "max" && number >= 10) ? nil : number
    catalog.update { filter in
      switch (parts[0], parts[1]) {
      case ("kp", "min"): filter.kinopoiskMin = value
      case ("kp", "max"): filter.kinopoiskMax = value
      case ("imdb", "min"): filter.imdbMin = value
      case ("imdb", "max"): filter.imdbMax = value
      default: break
      }
      // A crossed range reads as "exactly that".
      if let lo = filter.kinopoiskMin, let hi = filter.kinopoiskMax, lo > hi {
        if parts[1] == "min" { filter.kinopoiskMax = lo } else { filter.kinopoiskMin = hi }
      }
      if let lo = filter.imdbMin, let hi = filter.imdbMax, lo > hi {
        if parts[1] == "min" { filter.imdbMax = lo } else { filter.imdbMin = hi }
      }
    }
  }
}

#endif

/// Recent queries, newest first, on this device only. The system keeps no search
/// history of its own; HIG asks for recents among the suggestions and for a way to
/// clear them (Settings › Storage & Data › Search).
enum SearchHistory {
  private static let key = "search.recentQueries"
  /// The Mac's own list until 2026-12-07; folded in once so nothing typed there is lost.
  private static let legacyMacKey = "macSearchRecents"
  private static let limit = 8

  static var recent: [String] {
    let defaults = UserDefaults.standard
    let stored = defaults.stringArray(forKey: key) ?? []
    guard let legacy = defaults.stringArray(forKey: legacyMacKey) else { return stored }
    var merged = stored
    for query in legacy where !merged.contains(where: { $0.caseInsensitiveCompare(query) == .orderedSame }) {
      merged.append(query)
    }
    merged = Array(merged.prefix(limit))
    defaults.set(merged, forKey: key)
    defaults.removeObject(forKey: legacyMacKey)
    return merged
  }

  static func record(_ query: String) {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= 2 else { return }
    var list = recent.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
    list.insert(trimmed, at: 0)
    UserDefaults.standard.set(Array(list.prefix(limit)), forKey: key)
  }

  static func clear() {
    UserDefaults.standard.removeObject(forKey: key)
  }
}

private extension MediaCard {
  /// Title or original title contains the query, ignoring case and diacritics
  /// ("ё" finds "е", "Вильнев" finds "Вильнёв").
  func matchesSearch(_ query: String) -> Bool {
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    if title.range(of: query, options: options) != nil { return true }
    if let subtitle, subtitle.range(of: query, options: options) != nil { return true }
    return false
  }
}

/// What an empty search field offers before anything has been typed.
///
/// Recents can only answer once there *are* recents, so a first-run field had nothing
/// to say until the user guessed a query and pressed Return. These are examples, not
/// analytics: `/v1/items/search` matches `title`, `director` and `cast`, so a name is
/// as good a starting point as a title, and each one lands on a real, populated page.
enum SearchStarters {
  /// Who and what is current right now (`TitleSearch`: TMDB, IMDb, Trakt) once the worker
  /// has answered; the fixed examples until then or offline.
  @MainActor
  static var current: [String] {
    let search = TitleSearch.shared
    let live = zip(search.trendingPeople.prefix(4).map(\.name), search.trendingCards.prefix(4).map(\.title))
      .flatMap { [$0, $1] }
    return live.isEmpty ? queries : live
  }

  static let queries: [String] = [
    "Нолан",
    "Тарантино",
    "Вильнёв",
    "Киану Ривз",
    "Дюна",
    "Во все тяжкие"
  ]
}

#if os(tvOS)
/// Owns Search's catalog and pre-warms the system keyboard when the tab bar is
/// created, not when the Search tab is first selected. Catalog items load in
/// the background; the first paint is the field, keyboard and filters.
@MainActor
final class TVSearchTabModel: ObservableObject {
  let catalog: LibraryCatalog
  private var started = false

  init(catalog: LibraryCatalog) {
    self.catalog = catalog
  }

  func startIfNeeded() {
    guard !started else { return }
    started = true
    TVSearchChrome.prewarm()
    Task { await catalog.load() }
  }
}

struct TVSearchSessionContainer<Content: View>: View {
  @StateObject private var session: TVSearchTabModel
  let content: (TVSearchTabModel) -> Content

  init(catalog: @autoclosure @escaping () -> LibraryCatalog,
       @ViewBuilder content: @escaping (TVSearchTabModel) -> Content) {
    _session = StateObject(wrappedValue: TVSearchTabModel(catalog: catalog()))
    self.content = content
  }

  var body: some View {
    content(session)
      .onAppear { session.startIfNeeded() }
  }
}
#endif

struct SearchView_Previews: PreviewProvider {
  static let navState = NavigationState()

  static var previews: some View {
    SearchView(catalog: LibraryCatalog(itemsService: VideoContentServiceMock(),
                                       authState: AuthState(authService: AuthorizationServiceMock(),
                                                            accessTokenService: AccessTokenServiceMock()),
                                       errorHandler: ErrorHandler()))
    .environment(navState)
  }
}
