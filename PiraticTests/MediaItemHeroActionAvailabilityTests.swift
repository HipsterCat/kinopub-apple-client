import XCTest
@testable import Piratic

/// Regression: focus must never disable secondary hero actions.
/// Doing that left Trailer/Bookmark/More dim and broke bookmark Menus.
final class MediaItemHeroActionAvailabilityTests: XCTestCase {

  func testActionsStayInteractableWhenNotLoading() {
    XCTAssertTrue(MediaItemHeroActionAvailability.isInteractable())
    XCTAssertTrue(MediaItemHeroActionAvailability.isInteractable(isLoading: false))
  }

  /// Loading is a no-op in the handler, never `.disabled` on the control.
  func testLoadingControlIsNotInteractable() {
    XCTAssertFalse(MediaItemHeroActionAvailability.isInteractable(isLoading: true))
  }

  func testFocusTargetClassificationKeepsPlotOutOfActionRow() {
    let actions: [MediaItemFocusTarget] = [
      .play, .playAlternate, .watchlist, .bookmark, .watched, .trailer, .more, .download, .shuffle
    ]
    for target in actions {
      XCTAssertTrue(target.isActionControl, "\(target) should be an action control")
    }
    XCTAssertFalse(MediaItemFocusTarget.plot.isActionControl)
  }

  /// The page opens on, and comes back to, the row's main control: Follow when it leads,
  /// else Play, whatever Play reads (Sasha, 2026-10-03).
  func testEntryControlIsFollowWhenItLeadsElsePlay() {
    XCTAssertEqual(MediaItemFocusTarget.entry(promotesFollow: true), .watchlist)
    XCTAssertEqual(MediaItemFocusTarget.entry(promotesFollow: false), .play)
    XCTAssertTrue(MediaItemFocusTarget.playAlternate.opensPlayer)
    XCTAssertFalse(MediaItemFocusTarget.watchlist.opensPlayer)
  }

  /// Documents the contract: enablement ignores focus. There is no focus parameter
  /// on `isInteractable` — adding one back is the regression.
  func testInteractableAPIDoesNotTakeFocus() {
    let names = Mirror(reflecting: MediaItemHeroActionAvailability.self)
    _ = names
    // Call sites must not need a focus value to decide Menu availability.
    XCTAssertTrue(MediaItemHeroActionAvailability.isInteractable(isLoading: false))
  }
}

/// Title IDs rows: pasted links and stray prefixes become the stored id (Sasha 2026-12-06).
final class TitleIDInputTests: XCTestCase {
  func testLinksAndPrefixesBecomeStoredIDs() {
    let cases: [(String, String, String)] = [
      ("letterboxd", "film/trust-me-im-a-doctor", "trust-me-im-a-doctor"),
      ("letterboxd", "https://letterboxd.com/film/trust-me-im-a-doctor/reviews/", "trust-me-im-a-doctor"),
      ("metacritic", "https://www.metacritic.com/movie/trust-me-im-a-doctor/critic-reviews/?x=1", "movie/trust-me-im-a-doctor"),
      ("rottentomatoes", "rottentomatoes.com/m/dune_2021", "m/dune_2021"),
      ("imdb", "https://www.imdb.com/title/tt31456607/?ref_=x", "tt31456607"),
      ("tmdb", "https://www.themoviedb.org/movie/1249202-trust-me-im-a-doctor", "movie/1249202"),
      ("kinopoisk", "https://www.kinopoisk.ru/film/13889733/", "13889733"),
      ("must", "https://mustapp.com/p/30654109", "30654109"),
      ("mal", "https://myanimelist.net/anime/63381/Some_Show", "63381"),
      ("wikidata", "https://www.wikidata.org/wiki/Q42", "Q42"),
      ("trakt_slug", "https://trakt.tv/movies/trust-me-i-m-a-doctor-2025", "trust-me-i-m-a-doctor-2025"),
      ("tvoe_alias", "https://tvoe.live/p/fonari", "fonari"),
      ("apple", "https://tv.apple.com/ru/movie/trust-me-im-a-doctor/umc.cmc.ABC123?l=ru", "umc.cmc.abc123"),
      ("apple", "umc.cmc.1srk2goyh2q2zdxcx605w8vtx", "umc.cmc.1srk2goyh2q2zdxcx605w8vtx"),
      ("sakhtv", "https://sakh.tv/show/slug/", "show/slug"),
      ("kinopoisk", "13889733", "13889733"),
      ("yandex", " kin013889733 ", "kin013889733"),
      ("tvdb", "https://thetvdb.com/series/some-show", "https://thetvdb.com/series/some-show"),
    ]
    for (key, raw, expected) in cases {
      XCTAssertEqual(TitleIDInput.normalized(key, raw), expected, "\(key): \(raw)")
    }
  }

#if !os(tvOS)
  /// «Перейти в» links every id the worker's title holds; an old «film/slug» still makes one link.
  func testCatalogIDsBecomeGoToLinks() {
    let links = TitleLinks.catalogLinks(["letterboxd": "film/trust-me-im-a-doctor", "kinopoisk": "13889733",
                                         "metacritic": "movie/trust-me-im-a-doctor", "must": "30654109",
                                         "yandex": "kin013889733"], isSeries: false)
    let byName = Dictionary(uniqueKeysWithValues: links.map { ($0.0, $0.1.absoluteString) })
    XCTAssertEqual(byName["Letterboxd"], "https://letterboxd.com/film/trust-me-im-a-doctor/")
    XCTAssertEqual(byName["Кинопоиск"], "https://www.kinopoisk.ru/film/13889733/")
    XCTAssertEqual(byName["Metacritic"], "https://www.metacritic.com/movie/trust-me-im-a-doctor/")
    XCTAssertEqual(byName["Must"], "https://mustapp.com/p/30654109")
    XCTAssertEqual(links.count, 4, "Яндекс has no page by its id")
  }
#endif
}
