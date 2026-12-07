//
//  LibraryCatalogSearchTests.swift
//  PiraticTests
//
//  What a typed query is on tvOS: a search from the third letter, scoped per search.
//

import XCTest
import KinoPubBackend
@testable import Piratic

@MainActor
final class LibraryCatalogSearchTests: XCTestCase {

  private func catalog() -> LibraryCatalog {
    LibraryCatalog(itemsService: VideoContentServiceMock(),
                   authState: AuthState(authService: AuthorizationServiceMock(),
                                        accessTokenService: AccessTokenServiceMock()),
                   errorHandler: ErrorHandler(),
                   minimumQueryLength: 3)
  }

  /// One or two letters only narrow what is loaded; the third makes it a search.
  func testSearchStartsAtTheThirdLetter() {
    let catalog = catalog()
    catalog.query = "та"
    XCTAssertFalse(catalog.isSearching)
    XCTAssertEqual(catalog.searchQuery, "")
    catalog.query = " таб "
    XCTAssertTrue(catalog.isSearching)
    XCTAssertEqual(catalog.searchQuery, "таб")
  }

  /// Where to look is not remembered: a cleared field starts the next search everywhere.
  func testClearingTheFieldResetsTheScope() async throws {
    let catalog = catalog()
    catalog.query = "табак"
    catalog.updateSearchField(.cast)
    XCTAssertEqual(catalog.searchField, .cast)
    catalog.query = ""
    try await Task.sleep(for: .milliseconds(800))
    XCTAssertNil(catalog.searchField)
  }

  /// Staying in a search (editing the text) keeps the scope.
  func testEditingTheQueryKeepsTheScope() async throws {
    let catalog = catalog()
    catalog.query = "табак"
    catalog.updateSearchField(.director)
    catalog.query = "табаков"
    try await Task.sleep(for: .milliseconds(800))
    XCTAssertEqual(catalog.searchField, .director)
  }

  func testSilentRevalidateKeepsItemsAndSkipsWhenFresh() async {
    let box = FetchBox(items: [MediaItem.mock(id: 1), MediaItem.mock(id: 2)])
    let catalog = authorizedCatalog(box: box)
    await catalog.load()
    XCTAssertEqual(catalog.items.map(\.id), [1, 2])
    XCTAssertFalse(catalog.isLoading)
    XCTAssertEqual(box.fetches, 1)

    await catalog.revalidate(force: false)
    XCTAssertEqual(box.fetches, 1, "a just-loaded page is not stale")
    XCTAssertEqual(catalog.items.map(\.id), [1, 2])
    XCTAssertFalse(catalog.isLoading)
  }

  func testSilentRevalidateAppliesOnlyAChangedFirstPage() async {
    let box = FetchBox(items: [MediaItem.mock(id: 1), MediaItem.mock(id: 2)])
    let catalog = authorizedCatalog(box: box)
    await catalog.load()
    catalog.lastLoadedAt = Date().addingTimeInterval(-(LibraryCatalog.staleAfter + 1))
    box.items = [MediaItem.mock(id: 1), MediaItem.mock(id: 2)]
    await catalog.revalidate(force: false)
    XCTAssertEqual(box.fetches, 2)
    XCTAssertEqual(catalog.items.map(\.id), [1, 2], "the same prefix is not a new listing")
    XCTAssertFalse(catalog.isLoading)

    catalog.lastLoadedAt = Date().addingTimeInterval(-(LibraryCatalog.staleAfter + 1))
    box.items = [MediaItem.mock(id: 3), MediaItem.mock(id: 1)]
    await catalog.revalidate(force: false)
    XCTAssertEqual(box.fetches, 3)
    XCTAssertEqual(catalog.items.map(\.id), [3, 1])
    XCTAssertFalse(catalog.isLoading)
  }

  func testForceRevalidateRefreshesEvenWhenFresh() async {
    let box = FetchBox(items: [MediaItem.mock(id: 1)])
    let catalog = authorizedCatalog(box: box)
    await catalog.load()
    box.items = [MediaItem.mock(id: 4)]
    await catalog.revalidate(force: true)
    XCTAssertEqual(box.fetches, 2)
    XCTAssertEqual(catalog.items.map(\.id), [4])
    XCTAssertFalse(catalog.isLoading)
  }

  /// Tab re-entry uses `force: false` — a fresh page must not hit `/v1/items` again.
  func testTabReentryRespectsStaleAfter() async {
    let box = FetchBox(items: [MediaItem.mock(id: 1)])
    let catalog = authorizedCatalog(box: box)
    await catalog.load()
    box.items = [MediaItem.mock(id: 4)]
    await catalog.revalidate(force: false)
    XCTAssertEqual(box.fetches, 1)
    XCTAssertEqual(catalog.items.map(\.id), [1])
  }

  private func authorizedCatalog(box: FetchBox) -> LibraryCatalog {
    var service = VideoContentServiceMock()
    service.catalogItems = { _, _, _ in
      box.fetches += 1
      return PaginatedData(items: box.items,
                           pagination: Pagination(total: 1, current: 1, perpage: 20))
    }
    let auth = AuthState(authService: AuthorizationServiceMock(),
                         accessTokenService: AccessTokenServiceMock())
    auth.userState = .authorized
    let catalog = LibraryCatalog(itemsService: service,
                                 authState: auth,
                                 errorHandler: ErrorHandler(),
                                 minimumQueryLength: 3)
    catalog.seedPickersForTesting()
    return catalog
  }
}

private final class FetchBox: @unchecked Sendable {
  var fetches = 0
  var items: [MediaItem]
  init(items: [MediaItem]) { self.items = items }
}

/// Guest lists sort where the order really exists (Sasha, 2026-12-06): TMDB's discover on
/// the server, the worker's short lists on the device, the rest not at all.
final class GuestListServerSortTests: XCTestCase {
  private let day = Date(timeIntervalSince1970: 1_796_558_400) // 2026-12-06 12:00 UTC

  func testSourceOffersOnlyWorkingOrders() {
    XCTAssertEqual(GuestListItemSort.Source.of(path: "discover/movie?with_genres=10752", coming: false), .server)
    XCTAssertEqual(GuestListItemSort.Source.of(path: "v1/lists/collection/131292", coming: false), .device)
    XCTAssertEqual(GuestListItemSort.Source.of(path: "trending/all/week", coming: false), .none)
    XCTAssertEqual(GuestListItemSort.Source.of(path: "discover/movie?sort_by=popularity.desc", coming: true), .none)
    XCTAssertFalse(GuestListItemSort.Source.server.offered.contains(.title))
    XCTAssertTrue(GuestListItemSort.Source.none.offered.isEmpty)
  }

  func testYearNewestFirstOnDiscoverMovie() {
    let path = GuestListItemSort.serverPath("discover/movie?with_genres=10752&sort_by=popularity.desc&vote_count.gte=20",
                                            sort: .year, descending: true, today: day)
    XCTAssertEqual(path, "discover/movie?with_genres=10752&vote_count.gte=20&sort_by=primary_release_date.desc&primary_release_date.lte=2026-12-06")
  }

  func testYearOnDiscoverTVUsesFirstAirDate() {
    let path = GuestListItemSort.serverPath("discover/tv?with_genres=10768", sort: .year, descending: false, today: day)
    XCTAssertEqual(path, "discover/tv?with_genres=10768&sort_by=first_air_date.asc&first_air_date.lte=2026-12-06&vote_count.gte=20")
  }

  func testRatingRaisesVoteFloorAndKeepsHigherOne() {
    XCTAssertEqual(GuestListItemSort.serverPath("discover/movie?with_genres=99&vote_count.gte=20", sort: .rating, descending: true),
                   "discover/movie?with_genres=99&sort_by=vote_average.desc&vote_count.gte=100")
    XCTAssertEqual(GuestListItemSort.serverPath("discover/movie?vote_count.gte=1000", sort: .rating, descending: true),
                   "discover/movie?vote_count.gte=1000&sort_by=vote_average.desc")
  }

  func testListOrderKeepsPath() {
    let path = "discover/movie?with_genres=10752&sort_by=popularity.desc"
    XCTAssertEqual(GuestListItemSort.serverPath(path, sort: .listOrder, descending: true), path)
  }
}
