//
//  TitleSearch.swift
//  Piratic
//
//  Search that needs no source: films, series and people from TMDB (with Trakt's hits) through
//  the worker's `/v1/search`, and what is current right now (`/v1/search/trending`: TMDB, IMDb's
//  STARmeter and charts, Trakt) for the empty field — in place of the six fixed starters
//  («Нолан»…), Sasha 2026-12-05.
//

import SwiftUI
import PiraticUI
import PiraticMetadata
import KinoPubBackend

/// One search for the whole window: the Search page without kino.pub and the field's drop-down
/// both read it, so the drop-down's quick results and the page are the same answer.
///
/// Nothing is kept: a query lives as long as the field holds it, and only the first page is
/// asked until the grid is scrolled to its end (at most `maxPages`).
@MainActor
@Observable
final class TitleSearch {
  static let shared = TitleSearch()

  struct Person: Identifiable, Hashable {
    let id: Int
    let name: String
    /// What they are known for (the best known title), or their trade.
    let caption: String?
    let photoURL: URL?
    let department: String?

    var mediaPerson: MediaPerson {
      MediaPerson(name: name, role: department == "Directing" ? .director : .actor,
                  photoURL: photoURL, tmdbPersonId: id)
    }
  }

  private(set) var query = ""
  private(set) var people: [Person] = []
  private(set) var cards: [MediaCard] = []
  /// The query `people` and `cards` answer — they stay up while the next one loads.
  private(set) var answeredQuery = ""
  private(set) var isLoading = false
  private(set) var loadFailed = false
  private(set) var reachedEnd = false

  private(set) var trendingPeople: [Person] = []
  private(set) var trendingCards: [MediaCard] = []
  private(set) var trendingFailed = false

  /// The title page each card opens with, and its TMDB key (`movie/603`).
  private var items: [Int: MediaItem] = [:]
  private var keys: [Int: String] = [:]
  private var nextPage = 1
  private var searchTask: Task<Void, Never>?
  private var trendingTask: Task<Void, Never>?
  private var trendingLoaded = false

  /// A search nobody scrolls far: five pages of twenty are a hundred results.
  static let maxPages = 5

  func item(for card: MediaCard) -> MediaItem? { items[card.id] }

  /// Follows the field. A short pause in typing asks; a new letter cancels the question.
  func update(query raw: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed != query else { return }
    query = trimmed
    searchTask?.cancel()
    nextPage = 1
    reachedEnd = false
    loadFailed = false
    guard !trimmed.isEmpty else {
      people = []
      cards = []
      answeredQuery = ""
      isLoading = false
      return
    }
    isLoading = true
    searchTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled else { return }
      await self?.load(page: 1, for: trimmed)
    }
  }

  /// The next page, once the grid has shown its last card.
  func loadMore(after card: MediaCard) {
    guard card.id == cards.last?.id, !isLoading, !reachedEnd, !query.isEmpty, answeredQuery == query else { return }
    let page = nextPage
    let asked = query
    isLoading = true
    searchTask = Task { [weak self] in await self?.load(page: page, for: asked) }
  }

  func retry() {
    let asked = query
    guard !asked.isEmpty else { return }
    let page = answeredQuery == asked ? nextPage : 1
    isLoading = true
    loadFailed = false
    searchTask = Task { [weak self] in await self?.load(page: page, for: asked) }
  }

  private func load(page: Int, for asked: String) async {
    let metadata = AppContext.shared.metadataService
    guard let lookup = metadata.catalogTitles else {
      isLoading = false
      loadFailed = true
      return
    }
    let result = await lookup.search(asked, page: page)
    guard !Task.isCancelled, asked == query else { return }
    isLoading = false
    guard let result else {
      loadFailed = true
      return
    }
    loadFailed = false
    if page == 1 {
      cards = []
      people = result.people.map { Self.person($0, images: metadata.images) }
      answeredQuery = asked
    }
    let seen = Set(cards.map(\.id))
    for title in result.titles {
      let entry = HomeCatalog.guestEntry(title, images: metadata.images)
      guard !seen.contains(entry.card.id) else { continue }
      cards.append(entry.card)
      items[entry.card.id] = entry.item
      keys[entry.card.id] = title.key
    }
    nextPage = page + 1
    reachedEnd = nextPage > min(result.totalPages, Self.maxPages) || (result.titles.isEmpty && result.people.isEmpty)
  }

  /// Once a launch: the worker refreshes the list every few hours.
  func loadTrending() {
    guard !trendingLoaded, trendingTask == nil else { return }
    trendingTask = Task { [weak self] in
      guard let self else { return }
      let metadata = AppContext.shared.metadataService
      let answer = await metadata.catalogTitles?.searchTrending()
      trendingTask = nil
      guard let answer else {
        trendingFailed = true
        return
      }
      trendingFailed = false
      trendingLoaded = true
      trendingPeople = answer.people.map { Self.person($0, images: metadata.images) }
      trendingCards = answer.titles.map { title in
        let entry = HomeCatalog.guestEntry(title, images: metadata.images)
        items[entry.card.id] = entry.item
        keys[entry.card.id] = title.key
        return entry.card
      }
    }
  }

  /// Where a card leads: with kino.pub connected, its kino.pub page when kino.pub has the
  /// title; otherwise the TMDB title page the guest rows open.
  func route(for card: MediaCard, signedIn: Bool) async -> Route {
    if signedIn, let key = keys[card.id],
       let found = await AppContext.shared.metadataService.catalogTitles?.byTMDB([key])?[key],
       let id = found.kinopubIDs.first {
      return .detailsById(id)
    }
    return items[card.id].map { Route.details($0) } ?? .detailsById(card.id)
  }

  private static func person(_ person: CatalogTitlesClient.SearchPerson, images: TitleImageRoute) -> Person {
    let trade: String? = switch person.department {
    case "Directing": "Director".localized
    case "Acting": "Actor".localized
    default: nil
    }
    return Person(id: person.id, name: person.name, caption: person.knownFor.first ?? trade,
                  photoURL: TMDBImageURL.url(path: person.profilePath, size: .profileW185, proxyBase: images.baseURL),
                  department: person.department)
  }
}

#if !os(tvOS)
/// The field's drop-down: what is current while it is empty, quick results as you type —
/// people and titles that open their page in one click, as kino.pub's own search does.
struct TitleSearchSuggestions: View {
  let text: String
  /// Quick results while typing (the Mac's drop-down). iPhone and iPad keep the page under
  /// the field for that: a menu over the live results is in the way there.
  var showsQuickResults = true
  /// After a pick: the Mac's field gives up focus so its drop-down closes over the page
  /// the pick opened (it stayed up over the person page, 2026-12-05).
  var onPick: () -> Void = {}

  @Environment(NavigationState.self) private var navigationState
  @EnvironmentObject private var authState: AuthState
  private var search: TitleSearch { .shared }

  private static let peopleLimit = 3
  private static let titleLimit = 6

  var body: some View {
    if text.trimmingCharacters(in: .whitespaces).isEmpty {
      if !search.trendingPeople.isEmpty {
        Section("Search_TrendingPeople") {
          ForEach(search.trendingPeople.prefix(5)) { person in personRow(person) }
        }
      }
      if !search.trendingCards.isEmpty {
        Section("Search_TrendingTitles") {
          ForEach(search.trendingCards.prefix(5)) { card in titleRow(card) }
        }
      }
    } else if showsQuickResults, search.answeredQuery == search.query, !search.query.isEmpty {
      if !search.people.isEmpty {
        Section("Search_People") {
          ForEach(search.people.prefix(Self.peopleLimit)) { person in personRow(person) }
        }
      }
      if !search.cards.isEmpty {
        Section("Search_Titles") {
          ForEach(search.cards.prefix(Self.titleLimit)) { card in titleRow(card) }
        }
      }
    }
  }

  private func personRow(_ person: TitleSearch.Person) -> some View {
    Button {
      navigationState.rememberSearchQuery(text)
      onPick()
      navigationState.enterSearch()
      navigationState.push(.person(person.mediaPerson))
    } label: {
      row(title: person.name, caption: person.caption) {
        CastAvatarView(name: person.name, photoURL: person.photoURL, style: .circle, diameter: Self.iconSide)
      }
    }
  }

  /// Picture, then the name over its one grey line — every row the same two lines, one
  /// line each, the picture clear of the words.
  private func row(title: String, caption: String?, @ViewBuilder icon: () -> some View) -> some View {
    HStack(spacing: 10) {
      icon()
      VStack(alignment: .leading, spacing: 1) {
        Text(verbatim: title)
          .lineLimit(1)
        if let caption {
          Text(verbatim: caption)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
    }
    .padding(.leading, 2)
  }

  private func titleRow(_ card: MediaCard) -> some View {
    Button {
      navigationState.rememberSearchQuery(text)
      onPick()
      let signedIn = authState.phase == .signedIn
      Task {
        let route = await search.route(for: card, signedIn: signedIn)
        navigationState.enterSearch()
        navigationState.push(route)
      }
    } label: {
      row(title: card.title, caption: Self.caption(card)) {
        CachedRemoteImage(url: URL(string: card.posterURL),
                          size: CGSize(width: Self.iconSide * 2 / 3, height: Self.iconSide)) {
          Color.Piratic.placeholder
        } failure: {
          Color.Piratic.placeholder
        }
        .frame(width: Self.iconSide * 2 / 3, height: Self.iconSide)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        // A poster is narrower than a portrait: the same box, so the names line up.
        .frame(width: Self.iconSide)
      }
    }
  }

  /// «2010 · Сериал» — the year and, for a series, that it is one.
  private static func caption(_ card: MediaCard) -> String? {
    let parts = [card.year.map(String.init), card.isSeries ? "Kind_series_One".localized : nil].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private static let iconSide: CGFloat = 28
}

/// Search without a source: what is current while the field is empty, then TMDB's films,
/// series and people for what is typed — the people as the cast rail's portraits, the titles
/// as every guest grid's cards.
struct GuestSearchView: View {
  @Environment(NavigationState.self) private var navigationState
  @Environment(\.openURL) private var openURL
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
#if !os(macOS)
  @State private var searchFieldText = ""
#endif
  private var search: TitleSearch { .shared }

  var body: some View {
    RouteStack(tab: .search) {
      content
        .background(Color.Piratic.background)
#if os(macOS)
        .macToolbarSearch()
        .navigationTitle("Search")
#else
        .searchable(text: $searchFieldText,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text("Search"))
        .searchSuggestions {
          TitleSearchSuggestions(text: searchFieldText, showsQuickResults: false)
        }
        .platformNavigationTitle("Search".localized)
        .onChange(of: searchFieldText) { _, text in search.update(query: text) }
#endif
        .task {
          search.loadTrending()
          search.update(query: fieldText)
        }
#if os(macOS)
        .onChange(of: navigationState.macSearchFieldText) { _, text in search.update(query: text) }
#endif
        .mediaCardNewFolderAlert(cardMenu)
    }
  }

  private var fieldText: String {
#if os(macOS)
    navigationState.macSearchFieldText
#else
    searchFieldText
#endif
  }

  @ViewBuilder
  private var content: some View {
    if search.query.isEmpty {
      trending
    } else if search.answeredQuery != search.query && search.cards.isEmpty && search.people.isEmpty {
      if search.loadFailed { failed } else { LoadingIndicatorView() }
    } else if search.cards.isEmpty && search.people.isEmpty {
      ContentUnavailableView.search(text: search.query)
    } else {
      results
    }
  }

  private var failed: some View {
    UnavailableView(title: "Couldn't Load",
                    systemImage: "wifi.exclamationmark",
                    message: "Check your connection and try again.".localized,
                    retryTitle: "Try Again",
                    onRetry: { search.retry() })
  }

  @ViewBuilder
  private var trending: some View {
    if search.trendingCards.isEmpty && search.trendingPeople.isEmpty {
      if search.trendingFailed {
        UnavailableView(title: "Couldn't Load",
                        systemImage: "wifi.exclamationmark",
                        message: "Check your connection and try again.".localized,
                        retryTitle: "Try Again",
                        onRetry: { search.loadTrending() })
      } else {
        LoadingIndicatorView()
      }
    } else {
      grid(people: search.trendingPeople, peopleTitle: "Search_TrendingPeople",
           cards: search.trendingCards, cardsTitle: "Search_TrendingTitles".localized,
           pagination: .idle)
    }
  }

  private var results: some View {
    grid(people: search.people, peopleTitle: "Search_People",
         cards: search.cards, cardsTitle: "Search_Titles".localized,
         pagination: pagination)
  }

  private var pagination: PaginationState {
    if search.isLoading && !search.cards.isEmpty { return PaginationState(phase: .loading, loadedCount: search.cards.count) }
    if search.loadFailed { return PaginationState(phase: .failed, loadedCount: search.cards.count) }
    if search.reachedEnd { return PaginationState(phase: .complete, loadedCount: search.cards.count) }
    return .idle
  }

  private func grid(people: [TitleSearch.Person], peopleTitle: LocalizedStringKey,
                    cards: [MediaCard], cardsTitle: String,
                    pagination: PaginationState) -> some View {
    MediaCardsListView(
      cards: cards,
      onLoadMoreContent: { search.loadMore(after: $0) },
      navigationLinkProvider: { card in
        search.item(for: card).map { Route.details($0) } ?? Route.detailsById(card.id)
      },
      contextMenuProvider: { card in
        MediaCardContextMenus.externalEntries(
          for: card,
          menu: cardMenu,
          onGoToTitle: { if let item = search.item(for: card) { navigationState.push(.details(item)) } },
          openURL: { openURL($0) })
      },
      sections: cards.isEmpty ? [] : [MediaCardSection(id: "titles", title: cardsTitle, cards: cards)],
      pagination: pagination,
      onRetryPagination: { search.retry() },
      header: people.isEmpty ? nil : { inset in
        AnyView(SearchPeopleRail(title: peopleTitle, people: people, inset: inset))
      }
    )
  }
}

/// People as the title page's cast rail draws them: round portrait, name, what they are known for.
private struct SearchPeopleRail: View {
  let title: LocalizedStringKey
  let people: [TitleSearch.Person]
  let inset: CGFloat

  var body: some View {
    VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
      SectionHeader(title, leadingInset: inset)
      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(alignment: .top, spacing: MediaItemCastSection.spacing) {
          ForEach(people) { person in
            NavigationLink(value: Route.person(person.mediaPerson)) {
              CastPortraitView(person: person.mediaPerson,
                               member: CastMember(name: person.name, character: person.caption))
            }
            .buttonStyle(PortraitButtonStyle())
          }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, MediaItemCastSection.focusPadding)
      }
      .horizontalPagingArrows(artwork: CastPortraitView.railArtwork)
    }
    .padding(.top, Metrics.focusPadding)
  }
}
#endif
