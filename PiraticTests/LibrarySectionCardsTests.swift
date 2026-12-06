//
//  LibrarySectionCardsTests.swift
//  PiraticTests
//

import XCTest
import KinoPubBackend
import PiraticMedia
import PiraticUI
@testable import Piratic

final class LibrarySectionCardsTests: XCTestCase {

  func testSidebarOrderIsSubscriptionsContinueAllBookmarksThenHistory() {
    XCTAssertEqual(LibrarySection.leadingFixed, [.watchlist, .unwatched, .allBookmarks])
    XCTAssertEqual(LibrarySection.trailingFixed.last, .history)
    XCTAssertEqual(LibrarySection.watchlist.systemImage, "bell.fill")
    XCTAssertEqual(LibrarySection.unwatched.systemImage, "play.circle.fill")
    XCTAssertEqual(LibrarySection.allBookmarks.systemImage, "bookmark.fill")
    XCTAssertEqual(LibrarySection.history.systemImage, "clock.fill")
    XCTAssertNil(LibrarySection.folder(1).systemImage)
    XCTAssertNil(LibrarySection.folder(1).fixedTitle)
  }

  @MainActor
  func testFollowingHeaderCountsUnwatchedEpisodes() {
    let cards = [
      MediaCard(id: 1, posterURL: "", title: "A", unwatchedEpisodes: 2),
      MediaCard(id: 2, posterURL: "", title: "B", unwatchedEpisodes: 154)
    ]
    let model = LibraryModel(contentService: VideoContentServiceMock(),
                             actionsService: UserActionsServiceMock(),
                             authState: AuthState(authService: AuthorizationServiceMock(),
                                                  accessTokenService: AccessTokenServiceMock()),
                             errorHandler: ErrorHandler())
    XCTAssertEqual(model.headerCount(for: .watchlist, cards: cards),
                   UnwatchedEpisodesCountText(156).formatted())
    XCTAssertEqual(model.headerTitle(for: .watchlist, cards: cards),
                   UnwatchedEpisodesCountText(156).formatted(),
                   "the count is the title — Подписки stays in the sidebar")
    XCTAssertNotEqual(model.headerTitle(for: .watchlist, cards: cards),
                      model.title(for: .watchlist))
  }

  func testAnEmptyPaneSaysWhatBelongsThere() {
    let subscriptions = LibraryPaneEmpty.make(section: .watchlist, cardCount: 0, visibleCount: 0,
                                              followingScope: .unwatched, filtersActive: false)
    XCTAssertEqual(subscriptions?.titleKey, "Library_EmptySubscriptions")
    XCTAssertEqual(subscriptions?.systemImage, "bell.fill")
    XCTAssertEqual(subscriptions?.messageKey, "Library_EmptySubscriptionsMessage")

    let caughtUp = LibraryPaneEmpty.make(section: .watchlist, cardCount: 4, visibleCount: 0,
                                         followingScope: .unwatched, filtersActive: false)
    XCTAssertEqual(caughtUp?.titleKey, "Library_EmptyUnwatched",
                   "Unwatched with only finished series is not “you follow nothing”")

    let watchingAll = LibraryPaneEmpty.make(section: .watchlist, cardCount: 4, visibleCount: 2,
                                            followingScope: .all, filtersActive: false)
    XCTAssertNil(watchingAll)

    XCTAssertEqual(LibraryPaneEmpty.make(section: .unwatched, cardCount: 0, visibleCount: 0,
                                         followingScope: .unwatched, filtersActive: false)?.titleKey,
                   "Library_EmptyContinue")
    XCTAssertEqual(LibraryPaneEmpty.make(section: .history, cardCount: 0, visibleCount: 0,
                                         followingScope: .unwatched, filtersActive: false)?.titleKey,
                   "No History")
    XCTAssertEqual(LibraryPaneEmpty.make(section: .folder(3), cardCount: 0, visibleCount: 0,
                                         followingScope: .unwatched, filtersActive: false)?.titleKey,
                   "Library_EmptyFolder")
    XCTAssertEqual(LibraryPaneEmpty.make(section: .folder(3), cardCount: 0, visibleCount: 0,
                                         followingScope: .unwatched, filtersActive: false)?.systemImage,
                   "bookmark")
    XCTAssertEqual(LibraryPaneEmpty.make(section: .allBookmarks, cardCount: 0, visibleCount: 0,
                                         followingScope: .unwatched, filtersActive: false)?.titleKey,
                   "No Bookmarks")
    XCTAssertNil(LibraryPaneEmpty.make(section: .downloads, cardCount: 0, visibleCount: 0,
                                       followingScope: .unwatched, filtersActive: false))
  }

  func testAFilterThatEmptiesThePaneSaysSo() {
    let filtered = LibraryPaneEmpty.make(section: .folder(1), cardCount: 0, visibleCount: 0,
                                         followingScope: .unwatched, filtersActive: true)
    XCTAssertEqual(filtered?.titleKey, "No Results")
    XCTAssertEqual(filtered?.messageKey, "Nothing Matches These Filters")
  }

  @MainActor
  func testASectionHeaderIsOneLabel() {
    let cards = [
      MediaCard(id: 1, posterURL: "", title: "A"),
      MediaCard(id: 2, posterURL: "", title: "B")
    ]
    let model = LibraryModel(contentService: VideoContentServiceMock(),
                             actionsService: UserActionsServiceMock(),
                             authState: AuthState(authService: AuthorizationServiceMock(),
                                                  accessTokenService: AccessTokenServiceMock()),
                             errorHandler: ErrorHandler())
    XCTAssertEqual(model.headerTitle(for: .unwatched, cards: cards),
                   UnfinishedCountText(2).formatted(),
                   "Continue is «2 недосмотрено», never the bare number")
    XCTAssertEqual(model.headerTitle(for: .history, cards: []),
                   model.title(for: .history),
                   "with no count the section name is the one label")
    XCTAssertEqual(model.headerTitle(for: .folder(1), cards: cards),
                   TotalCountText(2).formatted(),
                   "a folder header is «Всего N», never the bare number")
    XCTAssertEqual(model.headerTitle(for: .allBookmarks, cards: cards),
                   TotalCountText(2).formatted())
  }


  private let posters = Posters(small: "s.jpg",
                                medium: "https://x/item/medium/1.jpg",
                                big: "https://x/item/big/1.jpg",
                                wide: "https://x/item/wide/1.jpg")

  func testFollowingSubtitleIsTheUnwatchedCount() {
    let item = WatchingItem(id: 1, type: "serial", title: "Дом Дракона / House of the Dragon",
                            posters: posters, total: 18, watched: 16, new: nil)
    let card = LibrarySectionCatalog.followingCard(for: item)
    XCTAssertEqual(card.unwatchedEpisodes, 2)
    XCTAssertEqual(card.subtitle, item.originalTitle,
                   "unwatched count is on unwatchedEpisodes, not stuffed into subtitle")
    XCTAssertFalse(card.isLandscape)
    XCTAssertEqual(card.primaryAction, .openDetail)
  }

  func testFollowingUnwatchedCountHasNoLeadingPlusBadge() {
    let item = WatchingItem(id: 1, type: "serial", title: "Show",
                            posters: posters, total: 10, watched: 3, new: 7)
    let card = LibrarySectionCatalog.followingCard(for: item)
    XCTAssertEqual(card.unwatchedEpisodes, 7)
    XCTAssertNil(card.badge, "chrome reads unwatchedEpisodes, not card.badge")
  }

  func testFollowingCaughtUpHasNoUnwatchedCount() {
    let item = WatchingItem(id: 2, type: "serial", title: "The Bear",
                            posters: posters, total: 28, watched: 28, new: 0)
    let card = LibrarySectionCatalog.followingCard(for: item)
    XCTAssertNil(card.unwatchedEpisodes)
    XCTAssertEqual(card.subtitle, item.originalTitle)
  }

  func testFollowingUnwatchedHidesCaughtUpSeries() {
    let waiting = MediaCard(id: 1, posterURL: "", title: "A", unwatchedEpisodes: 3)
    let caughtUp = MediaCard(id: 2, posterURL: "", title: "B", unwatchedEpisodes: 0)
    let unknown = MediaCard(id: 3, posterURL: "", title: "C")
    let cards = [waiting, caughtUp, unknown]
    let unwatched = LibrarySectionCatalog.followingPageGroups(from: cards, scope: .unwatched)
    XCTAssertEqual(unwatched.map(\.id), ["following.unwatched"])
    XCTAssertEqual(unwatched[0].cards.map(\.id), [1, 3],
                   "caught-up series leave Unwatched; an unknown count stays")
    let all = LibrarySectionCatalog.followingPageGroups(from: cards, scope: .all)
    XCTAssertEqual(all.map(\.id), ["following.unwatched", "following.watched"])
    XCTAssertEqual(all.map(\.isWatched), [false, true])
    XCTAssertEqual(all[0].cards.map(\.id), [1, 3])
    XCTAssertEqual(all[1].cards.map(\.id), [2])
  }

  func testFollowingAllOmitsAnEmptySide() {
    let caughtUp = MediaCard(id: 2, posterURL: "", title: "B", unwatchedEpisodes: 0)
    XCTAssertEqual(LibrarySectionCatalog.followingPageGroups(from: [caughtUp], scope: .all).map(\.id),
                   ["following.watched"])
    let waiting = MediaCard(id: 1, posterURL: "", title: "A", unwatchedEpisodes: 1)
    XCTAssertEqual(LibrarySectionCatalog.followingPageGroups(from: [waiting], scope: .all).map(\.id),
                   ["following.unwatched"])
  }

#if os(tvOS)
  @MainActor
  func testFollowingHeaderUsesUnwatchedAllInsteadOfType() {
    let catalog = LibrarySectionCatalog(contentService: VideoContentServiceMock(),
                                        authState: AuthState(authService: AuthorizationServiceMock(),
                                                             accessTokenService: AccessTokenServiceMock()),
                                        errorHandler: ErrorHandler())
    let chips = TVSearchFilters.libraryHeaderChips(catalog: catalog, section: .watchlist)
    XCTAssertEqual(chips.map(\.id), [
      TVSearchFilters.sort, TVSearchFilters.followingUnwatched, TVSearchFilters.followingAll
    ])
    XCTAssertTrue(chips[1].isActive, "Unwatched is the default")
    XCTAssertFalse(chips[2].isActive)
    XCTAssertNil(chips[1].menu, "the switch is two Search chips, not a Тип pull-down")
  }

  @MainActor
  func testAFolderHeaderPutsEllipsisBeforeSort() {
    let catalog = LibrarySectionCatalog(contentService: VideoContentServiceMock(),
                                        authState: AuthState(authService: AuthorizationServiceMock(),
                                                             accessTokenService: AccessTokenServiceMock()),
                                        errorHandler: ErrorHandler())
    let chips = TVSearchFilters.libraryHeaderChips(catalog: catalog, section: .folder(1))
    XCTAssertEqual(chips.first?.id, TVSearchFilters.folderActions)
    XCTAssertEqual(chips.first?.systemImage, "ellipsis")
    XCTAssertEqual(chips.first?.showsTitle, false)
    XCTAssertEqual(chips.dropFirst().first?.id, TVSearchFilters.sort)
    let menuIDs = chips.first?.menu?.nodes.compactMap { node -> String? in
      if case let .option(option, _) = node { return option.id }
      return nil
    }
    XCTAssertEqual(menuIDs, [TVSearchFilters.folderRename, TVSearchFilters.folderDelete])
    switch chips.first?.menu?.nodes.last {
    case .option(let option, _)?:
      XCTAssertTrue(option.isDestructive)
    default:
      XCTFail("Delete Folder is the last menu option")
    }
  }
#endif

  func testATypeFilterKeepsOnlySeries() {
    let movie = MediaCard(id: 1, posterURL: "", title: "Film", isSeries: false, year: 2020)
    let show = MediaCard(id: 2, posterURL: "", title: "Show", isSeries: true, year: 2021)
    var filter = LibraryFilter()
    filter.kinds = [.series]
    let kept = LibrarySectionCatalog.apply(filter, to: [movie, show], sorted: false)
    XCTAssertEqual(kept.map(\.id), [2])
  }

  /// The bookmark chips set `contentTypes` and a decade (`years`), not `kinds` and
  /// `yearFrom`: both narrow the grid (Sasha, 2026-12-01 — they did nothing).
  func testBookmarkChipsTypeAndDecadeNarrowTheGrid() {
    let movie = MediaCard(id: 1, posterURL: "", title: "Film", isSeries: false, year: 2020)
    let show = MediaCard(id: 2, posterURL: "", title: "Show", isSeries: true, year: 2021)
    let old = MediaCard(id: 3, posterURL: "", title: "Old", isSeries: false, year: 1999)
    var filter = LibraryFilter()
    filter.contentTypes = [.movie]
    XCTAssertEqual(LibrarySectionCatalog.apply(filter, to: [movie, show, old], sorted: false).map(\.id), [1, 3])
    filter.years = YearRange(from: 2020, to: 2029)
    XCTAssertEqual(LibrarySectionCatalog.apply(filter, to: [movie, show, old], sorted: false).map(\.id), [1])
    filter.contentTypes = [.serial]
    XCTAssertEqual(LibrarySectionCatalog.apply(filter, to: [movie, show, old], sorted: false).map(\.id), [2])
  }

  func testContinueCardForASeriesIsTheWideTitleAndPlays() {
    let item = WatchingItem(id: 4, type: "serial", title: "Пантеон / Pantheon",
                            posters: posters, total: 16, watched: 3)
    let card = LibrarySectionCatalog.continueCard(for: item, history: nil)
    XCTAssertEqual(card.id, 4)
    XCTAssertTrue(card.isSeries)
    XCTAssertEqual(card.primaryAction, .play)
    XCTAssertEqual(card.landscapeImageURL, "https://x/item/wide/1.jpg")
  }

  /// Continue is the unfinished films, then the unfinished series kino.pub lists less the
  /// followed ones — Subscriptions shows those.
  @MainActor
  func testContinueLeavesOutSubscriptions() async throws {
    let service = VideoContentServiceMock(watchingSerials: { subscribedOnly in
      let posters = Posters(small: "", medium: "", big: "", wide: "https://x/item/wide/1.jpg")
      let followed = WatchingItem(id: 1, type: "serial", title: "A", posters: posters, total: 5, watched: 1)
      let other = WatchingItem(id: 2, type: "serial", title: "B", posters: posters, total: 5, watched: 0)
      return subscribedOnly ? [followed] : [followed, other]
    }, watchingMovies: {
      [WatchingItem(id: 3, type: "movie", title: "Тихая жизнь / Quiet Life",
                    posters: Posters(small: "", medium: "", big: "", wide: "https://x/item/wide/3.jpg"))]
    })
    let store = ContentStore(disk: RowSnapshotStore(directory: FileManager.default.temporaryDirectory
                               .appendingPathComponent(UUID().uuidString, isDirectory: true)),
                             viewer: ViewerStateReaderMock())
    let catalog = LibrarySectionCatalog(contentService: service, authState: Self.authorized(),
                                        errorHandler: ErrorHandler(), store: store)
    await catalog.activate(.unwatched)
    XCTAssertEqual(catalog.cards.map(\.id), [3, 2])
    XCTAssertEqual(catalog.cards.first?.primaryAction, .play)
    XCTAssertEqual(catalog.cards.first?.isLandscape, true)
  }

  @MainActor
  private static func authorized() -> AuthState {
    let state = AuthState(authService: AuthorizationServiceMock(), accessTokenService: AccessTokenServiceMock())
    state.userState = .authorized
    return state
  }

  func testHistoryCardPlaysUsesWideArtAndWordsTheEpisode() {
    let entry = HistoryEntry(
      item: .init(id: 8, type: "serial", title: "Пантеон / Pantheon", posters: posters),
      media: .init(id: 971, number: 6, snumber: 2, thumbnail: "thumb.jpg", duration: 2500),
      time: 400,
      lastSeen: 1_700_000_000
    )
    let card = HistoryView.card(for: entry, id: 42)
    XCTAssertEqual(card.primaryAction, .play)
    XCTAssertEqual(card.landscapeImageURL, "https://x/item/wide/1.jpg")
    XCTAssertNotEqual(card.landscapeImageURL, "thumb.jpg")
    // The half of «Пантеон / Pantheon» shown follows the system language (an English
    // simulator gets «Pantheon · S2 E6»), as the episode reference does.
    XCTAssertTrue(card.title.contains("Пантеон") || card.title.contains("Pantheon"), card.title)
    XCTAssertTrue(card.title.contains(EpisodeText(season: 2, number: 6).text(for: .historyRow)))
    XCTAssertEqual(card.subtitle, HistoryEventText(entry.lastSeenDate)?.formatted())
    XCTAssertNil(card.overlayLabel)
  }

  /// Notes-style headings: today, yesterday, the week, the month, this year's months,
  /// earlier years — each card's watched line saying only what its heading doesn't.
  func testHistoryGroupsByDateLikeNotes() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    func at(_ y: Int, _ m: Int, _ d: Int) -> TimeInterval {
      calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!.timeIntervalSince1970
    }
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 18))!
    let cards = [
      historyCard(id: 1, lastSeen: at(2026, 12, 6)),
      historyCard(id: 2, lastSeen: at(2026, 12, 5)),
      historyCard(id: 3, lastSeen: at(2026, 12, 2)),
      historyCard(id: 4, lastSeen: at(2026, 12, 1)),
      historyCard(id: 5, lastSeen: at(2026, 11, 20)),
      historyCard(id: 6, lastSeen: at(2026, 10, 3)),
      historyCard(id: 7, lastSeen: at(2025, 4, 1))
    ]
    let sections = HistorySectioning.byDate.sections(for: cards, now: now, calendar: calendar)
    XCTAssertEqual(sections.map(\.id),
                   ["today", "yesterday", "previous7", "previous30", "month-10", "year-2025"])
    XCTAssertEqual(sections.map { $0.cards.map(\.id) }, [[1], [2], [3, 4], [5], [6], [7]])
    XCTAssertEqual(sections.map(\.watchedStyle),
                   [.time, .time, .weekdayAndTime, .dayAndTime, .dayAndTime, .dayAndTime])
    XCTAssertEqual(sections[5].title, "2025")
  }

  /// A stored «day» (the old per-day headings) reads as the new dated headings.
  func testStoredDaySectioningIsByDate() {
    XCTAssertEqual(HistorySectioning(rawValue: "day"), .byDate)
  }

  private func historyCard(id: Int, lastSeen: TimeInterval) -> MediaCard {
    MediaCard(id: id, posterURL: "", title: "T\(id)",
              watchedAt: Date(timeIntervalSince1970: lastSeen),
              landscapeImageURL: "wide.jpg")
  }
}
