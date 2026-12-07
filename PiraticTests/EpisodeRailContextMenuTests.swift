//
//  EpisodeRailContextMenuTests.swift
//  PiraticTests
//
//  Episode rail menus: Play + Info only — no bookmark / Follow / Hide (Sasha / KP-23).
//

import XCTest
@testable import Piratic
@testable import KinoPubBackend
import PiraticUI
import PiraticMetadata

@MainActor
final class EpisodeRailContextMenuTests: XCTestCase {

  private func episodeCard() -> MediaCard {
    let episode = Episode(id: 11, title: "Halo", thumbnail: "", duration: 3_120, tracks: 1,
                          number: 2, ac3: 0, audios: [], watched: 0,
                          watching: EpisodeWatching(status: 0, time: 0),
                          subtitles: [], files: [])
    let season = Season(id: 1, title: "Сезон 1", number: 1,
                        watching: SeasonWatching(status: 0), episodes: [episode])
    return MediaCard(episode: episode, in: season, title: "Halo",
                     episodeLabel: "2 серия", dateLabel: nil)
  }

  func testEpisodeRailUsesEnglishNameWhenRussianScheduleOnlyHasANumber() {
    let russian = EpisodeSchedule(episodeNumber: 4, seasonNumber: 1, name: "Эпизод 4")
    let english = EpisodeSchedule(episodeNumber: 4, seasonNumber: 1, name: "The Crossing")
    let enriched = SeasonsRailView.enrichedSchedule(
      nil, from: [russian, english], fallbackSeason: 1, fallbackEpisode: 4)

    XCTAssertEqual(enriched?.name, "The Crossing")
  }

  func testEpisodeGridRefreshesNamesWhenTheScheduleKeepsTheSameSlots() {
    let placeholder = EpisodeSchedule(episodeNumber: 4, seasonNumber: 1, name: "Эпизод 4")
    let named = EpisodeSchedule(episodeNumber: 4, seasonNumber: 1, name: "The Crossing")
    let initial = KinoEpisodeGrid.alignment(seasons: [], official: [placeholder])
    XCTAssertEqual(initial.official.first?.titles, ["Эпизод 4"])

    let refreshed = KinoEpisodeGrid.alignment(seasons: [], official: [named])
    XCTAssertEqual(refreshed.official.first?.titles, ["The Crossing"])
  }

  func testEpisodeRailMenuHasPlayAndInfoWithoutLibraryOrHide() {
    var played = false
    var info = false
    let entries = MediaCardContextMenus.entries(
      for: episodeCard(),
      surface: .episodeRail,
      onPlay: { played = true },
      onGoToTitle: { info = true },
      onToggleWatchlist: { XCTFail("Follow must not appear on episode rail") },
      onToggleBookmarkFolder: { _ in XCTFail("Bookmarks must not appear on episode rail") },
      onCreateBookmarkFolder: { XCTFail("New bookmark folder must not appear on episode rail") },
      onHide: { XCTFail("Hide must not appear on episode rail") }
    )
    let actions = entries.compactMap { entry -> String? in
      if case .action(let action) = entry { return action.id }
      if case .submenu(let id, _, _, _, _) = entry { return id }
      return nil
    }
    XCTAssertTrue(actions.contains("play"))
    XCTAssertTrue(actions.contains("info"))
    XCTAssertFalse(actions.contains("toggle-watchlist"))
    XCTAssertFalse(actions.contains(MediaCardContextMenus.bookmarksMenuID))
    XCTAssertFalse(actions.contains("hide"))
    // Handlers are wired.
    entries.forEach { entry in
      if case .action(let action) = entry {
        if action.id == "play" { action.handler() }
        if action.id == "info" { action.handler() }
      }
    }
    XCTAssertTrue(played)
    XCTAssertTrue(info)
  }
}

/// Safari's one-press bookmark (Sasha, 2026-12-06): which folder it goes to, and the
/// card menu's «Add to Bookmarks» / «Add Bookmark to…» pair.
@MainActor
final class BookmarkQuickAddTests: XCTestCase {

  private func folder(_ id: Int, _ title: String) -> Bookmark {
    Bookmark(id: id, title: title, views: 0, count: "0", created: 0, updated: id)
  }

  func testDefaultFolderIsTheOneCalledBookmarksInEitherLanguage() {
    XCTAssertEqual(BookmarkQuickAdd.defaultFolder(in: [folder(1, "Аниме"), folder(2, " закладки ")])?.id, 2)
    XCTAssertEqual(BookmarkQuickAdd.defaultFolder(in: [folder(3, "Bookmarks")])?.id, 3)
  }

  func testNoDefaultFolderWhenNoneIsCalledBookmarks() {
    XCTAssertNil(BookmarkQuickAdd.defaultFolder(in: [folder(1, "Аниме"), folder(2, "Фильмы")]))
    XCTAssertNil(BookmarkQuickAdd.defaultFolder(in: []))
  }

  func testCardMenuOffersOnePressAddBeforeTheFolderSubmenu() {
    let card = MediaCard(id: 5, posterURL: "", title: "Film")
    var pressed = false
    let entries = MediaCardContextMenus.entries(
      for: card,
      bookmarkFolders: [.init(id: 1, title: "Закладки", isContaining: false)],
      onToggleBookmarkFolder: { _ in },
      onCreateBookmarkFolder: {},
      onQuickToggleBookmark: { pressed = true }
    )
    let ids = entries.map(\.id)
    let quick = try? XCTUnwrap(MediaCardContextEntry.quickBookmark(in: entries))
    XCTAssertEqual(quick?.title, "Add to Bookmarks".localized)
    XCTAssertLessThan(ids.firstIndex(of: MediaCardContextEntry.quickBookmarkID) ?? .max,
                      ids.firstIndex(of: MediaCardContextMenus.bookmarksMenuID) ?? .min)
    XCTAssertFalse(ids.contains("remove-from-bookmarks"))
    quick?.handler()
    XCTAssertTrue(pressed)
  }

  func testCardMenuOnePressRemovesWhenTheTitleIsInAFolder() {
    let card = MediaCard(id: 5, posterURL: "", title: "Film")
    let entries = MediaCardContextMenus.entries(
      for: card,
      bookmarkFolders: [.init(id: 1, title: "Закладки", isContaining: true)],
      onToggleBookmarkFolder: { _ in },
      onRemoveFromBookmarks: { XCTFail("the one-press row replaces it") },
      onQuickToggleBookmark: {}
    )
    XCTAssertEqual(MediaCardContextEntry.quickBookmark(in: entries)?.title,
                   "Remove from Bookmarks".localized)
    XCTAssertFalse(entries.map(\.id).contains("remove-from-bookmarks"))
  }
}

/// The device's own «Закладки» (no account, TMDB pages): toggle and iCloud merge.
@MainActor
final class LocalBookmarkStoreTests: XCTestCase {

  private func makeStore() -> LocalBookmarkStore {
    let defaults = UserDefaults(suiteName: "LocalBookmarkStoreTests-\(UUID().uuidString)")!
    return LocalBookmarkStore(defaults: defaults, cloud: nil, mirrorsToSources: false)
  }

  private func entry(_ tmdbID: Int, changedAt: Date = Date(), removed: Bool = false) -> LocalBookmark {
    LocalBookmark(itemID: ExternalTitle(tmdbID: tmdbID, isSeries: false).itemID, title: "T\(tmdbID)",
                  year: 2020, posterURL: nil, isSeries: false, changedAt: changedAt, removed: removed)
  }

  func testToggleAddsThenRemoves() {
    let store = makeStore()
    let film = entry(603)
    XCTAssertTrue(store.toggle(film))
    XCTAssertTrue(store.contains(film.itemID))
    XCTAssertEqual(store.bookmarks.map(\.itemID), [film.itemID])
    XCTAssertFalse(store.toggle(film))
    XCTAssertFalse(store.contains(film.itemID))
    XCTAssertTrue(store.bookmarks.isEmpty)
  }

  /// A removal on one device is not undone by another device's older copy, and titles
  /// changed on different devices are both kept.
  func testMergeKeepsNewerChangePerTitle() {
    let old = Date(timeIntervalSince1970: 1_000)
    let new = Date(timeIntervalSince1970: 2_000)
    let a = entry(1, changedAt: old)
    let aRemoved = entry(1, changedAt: new, removed: true)
    let b = entry(2, changedAt: old)
    let merged = LocalBookmarkStore.merged([a.itemID: a], [aRemoved.itemID: aRemoved, b.itemID: b])
    XCTAssertEqual(merged[a.itemID]?.removed, true)
    XCTAssertEqual(merged[b.itemID]?.removed, false)
  }

  func testPlexMatchRatingKey() {
    let json = #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"5d7768ad96b655001fdc1d0c","type":"movie"}]}}"#
    XCTAssertEqual(BookmarkSourceMirror.ratingKey(in: Data(json.utf8)), "5d7768ad96b655001fdc1d0c")
    XCTAssertNil(BookmarkSourceMirror.ratingKey(in: Data(#"{"MediaContainer":{"size":0}}"#.utf8)))
  }

  func testOnlyTMDBTitlesMakeLocalBookmarks() {
    XCTAssertNil(LocalBookmark(card: MediaCard(id: 5, posterURL: "", title: "Film")))
    let tmdb = ExternalTitle(tmdbID: 603, isSeries: true).itemID
    XCTAssertEqual(LocalBookmark(card: MediaCard(id: tmdb, posterURL: "", title: "Film"))?.isSeries, true)
  }
}
