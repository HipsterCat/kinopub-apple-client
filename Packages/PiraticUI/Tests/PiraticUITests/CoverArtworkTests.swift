//
//  CoverArtworkTests.swift
//

import XCTest
import PiraticMetadata
@testable import PiraticUI

final class CoverArtworkTests: XCTestCase {
  private let medium = "https://m.staticpop.net/poster/item/medium/1.jpg"
  private let big = "https://m.staticpop.net/poster/item/big/1.jpg"
  private let small = "https://m.staticpop.net/poster/item/small/1.jpg"
  private let wide = "https://m.staticpop.net/poster/item/wide/1.jpg"

  private var savedCover: Any?
  private var savedLanguage: Any?

  override func setUp() {
    savedCover = UserDefaults.standard.object(forKey: CoverArtworkPreferences.languageKey)
    savedLanguage = UserDefaults.standard.object(forKey: "selectedLanguage")
    UserDefaults.standard.removeObject(forKey: CoverArtworkPreferences.languageKey)
  }

  override func tearDown() {
    restore(CoverArtworkPreferences.languageKey, savedCover)
    restore("selectedLanguage", savedLanguage)
  }

  /// Never the Kinopoisk file: for new titles it is the English one-sheet (Sasha,
  /// «Раскопки», 2026-12-07). Without a worker, kino.pub's own file stays.
  func testWithoutAWorkerKinoPubCoversStayAsTheyAre() {
    CoverArtworkPreferences.set(.russian)
    XCTAssertEqual(CoverArtwork.resolve(url: medium, kinopoiskID: 322), medium)
    XCTAssertEqual(CoverArtwork.resolve(url: small, kinopoiskID: 322), small)
    XCTAssertEqual(CoverArtwork.resolve(url: wide, kinopoiskID: 322), wide)
    CoverArtworkPreferences.set(.english)
    XCTAssertEqual(CoverArtwork.resolve(url: big, kinopoiskID: 322), big)
  }

  func testTheTitleIdComesFromTheKinoPubPosterPath() {
    XCTAssertEqual(CoverArtwork.kinopubID(ofPoster: "https://m.staticpop.net/poster/item/medium/129352.jpg"), 129352)
    XCTAssertNil(CoverArtwork.kinopubID(ofPoster: "https://m.staticpop.net/poster/item/medium/x.jpg"))
  }

  /// Unset is Russian whatever the interface language (Sasha 2026-11-29: English only when asked).
  func testAnUnsetChoiceIsRussian() {
    for code in ["ru", "en", "de", "ru_US"] {
      UserDefaults.standard.set(code, forKey: "selectedLanguage")
      XCTAssertEqual(CoverArtworkPreferences.language, .russian, code)
    }
    UserDefaults.standard.removeObject(forKey: "selectedLanguage")
    XCTAssertEqual(CoverArtworkPreferences.language, .russian)
  }

  func testAnExplicitChoiceOutlivesTheAppLanguage() {
    CoverArtworkPreferences.set(.english)
    UserDefaults.standard.set("ru", forKey: "selectedLanguage")
    XCTAssertEqual(CoverArtworkPreferences.language, .english)
  }

  private func restore(_ key: String, _ value: Any?) {
    if let value {
      UserDefaults.standard.set(value, forKey: key)
    } else {
      UserDefaults.standard.removeObject(forKey: key)
    }
  }
}

final class CardArtworkLadderTests: XCTestCase {
  private let medium = "https://m.staticpop.net/poster/item/medium/1.jpg"
  private let wide = "https://m.staticpop.net/poster/item/wide/1.jpg"
  private let kinopoisk = "https://kinopoiskapiunofficial.tech/images/posters/kp/16497.jpg"
  private var savedCover: Any?

  override func setUp() {
    savedCover = UserDefaults.standard.object(forKey: CoverArtworkPreferences.languageKey)
  }

  override func tearDown() {
    if let savedCover {
      UserDefaults.standard.set(savedCover, forKey: CoverArtworkPreferences.languageKey)
    } else {
      UserDefaults.standard.removeObject(forKey: CoverArtworkPreferences.languageKey)
    }
  }

  /// «Иностранная интрига» on Mac Home: the wide backdrop was cropped into the poster
  /// tile while the Kinopoisk cover loaded. A vertical card tries vertical covers only.
  func testAPosterCardNeverTriesTheBackdrop() {
    CoverArtworkPreferences.set(.russian)
    let card = MediaCard(id: 1, posterURL: medium, title: "Иностранная интрига",
                         backdropURL: wide, kinopoiskID: 16497)
    XCTAssertEqual(card.artworkLadder.map(\.absoluteString), [medium])
  }

  func testEnglishPosterCardTriesItsKinoPubCoverOnce() {
    CoverArtworkPreferences.set(.english)
    let card = MediaCard(id: 1, posterURL: medium, title: "T", backdropURL: wide, kinopoiskID: 16497)
    XCTAssertEqual(card.artworkLadder.map(\.absoluteString), [medium])
  }

  func testAWideCardKeepsTheBackdropAsTheLastResort() {
    let still = "https://example.com/still.jpg"
    var card = MediaCard(id: 1, posterURL: medium, title: "T", backdropURL: wide,
                         landscapeImageURL: still)
    card.fallbackLandscapeURL = "https://example.com/thumb.jpg"
    XCTAssertEqual(card.artworkLadder.map(\.absoluteString),
                   [still, "https://example.com/thumb.jpg", wide])
  }
}

/// kino.pub's CDN went down (2026-11-26): every vertical cover now asks the worker.
final class WorkerPosterRouteTests: XCTestCase {
  private let medium = "https://m.staticpop.net/poster/item/medium/1.jpg"
  private let wide = "https://m.staticpop.net/poster/item/wide/1.jpg"
  private let kinopoisk = "https://kinopoiskapiunofficial.tech/images/posters/kp/16497.jpg"
  private var savedCover: Any?

  override func setUp() {
    savedCover = UserDefaults.standard.object(forKey: CoverArtworkPreferences.languageKey)
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: URL(string: "https://worker.test")),
                                 pixelWidth: 780)
  }

  override func tearDown() {
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: nil), pixelWidth: 0)
    if let savedCover {
      UserDefaults.standard.set(savedCover, forKey: CoverArtworkPreferences.languageKey)
    } else {
      UserDefaults.standard.removeObject(forKey: CoverArtworkPreferences.languageKey)
    }
  }

  func testAPosterAsksTheWorkerAndUsesKinoPubDuringAnOutage() throws {
    CoverArtworkPreferences.set(.russian)
    let card = MediaCard(id: 1, posterURL: medium, title: "T", backdropURL: wide,
                         kinopoiskID: 16497)
    let ladder = card.artworkLadder.map(\.absoluteString)
    XCTAssertEqual(ladder.count, 2)
    XCTAssertEqual(Array(ladder.dropFirst()), [medium])
    XCTAssertEqual(card.directCoverURL, ladder[0])
    let worker = try XCTUnwrap(URLComponents(string: ladder[0]))
    XCTAssertEqual(worker.host, "worker.test")
    XCTAssertEqual(worker.path, "/img/poster/by/kinopub/1")
    let query = Dictionary(uniqueKeysWithValues: (worker.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    XCTAssertEqual(query["w"], "780")
    XCTAssertEqual(query["lang"], "ru")
    XCTAssertEqual(query["kinopoisk"], "16497")
    XCTAssertNil(query["src"])
    XCTAssertEqual(card.coverURL, ladder[0])
  }

  @MainActor
  func testEditingArtworkRefreshesOnlyThatTitlesWorkerURLs() throws {
    let id = Int.random(in: 10_000_000...99_999_999)
    let card = MediaCard(id: id, posterURL: medium, title: "Edited")
    let other = MediaCard(id: 1, posterURL: medium, title: "Other")
    let before = card.coverLadder
    let otherBefore = other.coverLadder

    CoverArtwork.refreshTitle(id)

    XCTAssertNotEqual(card.coverLadder.first, before.first)
    XCTAssertEqual(card.coverLadder.dropFirst(), before.dropFirst())
    XCTAssertEqual(other.coverLadder, otherBefore)
    let url = try XCTUnwrap(card.coverLadder.first)
    let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    XCTAssertEqual(query.first(where: { $0.name == "w" })?.value, "780")
    XCTAssertNotNil(query.first(where: { $0.name == "edit" })?.value)
  }

  func testEnglishCoversAskTheWorkerInEnglish() throws {
    CoverArtworkPreferences.set(.english)
    let card = MediaCard(id: 1, posterURL: medium, title: "T")
    let worker = try XCTUnwrap(URLComponents(string: card.coverURL))
    XCTAssertTrue(worker.queryItems?.contains(URLQueryItem(name: "lang", value: "en")) == true)
  }

  /// A download made by an older build stored the Kinopoisk one-sheet: English for
  /// «Раскопки». It asks the worker by the title id like every other card.
  func testAStoredKinopoiskPosterAsksTheWorker() throws {
    CoverArtworkPreferences.set(.russian)
    let card = MediaCard(id: 129352, posterURL: kinopoisk, title: "Раскопки")
    let worker = try XCTUnwrap(URLComponents(string: card.coverURL))
    XCTAssertEqual(worker.path, "/img/poster/by/kinopub/129352")
    XCTAssertTrue(worker.queryItems?.contains(URLQueryItem(name: "lang", value: "ru")) == true)
    XCTAssertEqual(CoverArtwork.resolve(url: "https://m.staticpop.net/poster/item/small/129352.jpg", kinopoiskID: 1),
                   CoverArtwork.workerPosterURL(kinopubID: 129352, kinopoisk: 1))
  }

  func testArtThatIsNotAKinoPubPosterStaysDirect() {
    let card = MediaCard(id: 1, posterURL: wide, title: "T")
    XCTAssertEqual(card.coverURL, wide)
  }
}

final class WorkerWideCardTests: XCTestCase {
  private let medium = "https://m.staticpop.net/poster/item/medium/1.jpg"
  private let wide = "https://m.staticpop.net/poster/item/wide/1.jpg"
  private var savedCover: Any?

  override func setUp() {
    savedCover = UserDefaults.standard.object(forKey: CoverArtworkPreferences.languageKey)
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: URL(string: "https://worker.test")),
                                 pixelWidth: 780, widePixelWidth: 1280)
  }

  override func tearDown() {
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: nil), pixelWidth: 0)
    if let savedCover {
      UserDefaults.standard.set(savedCover, forKey: CoverArtworkPreferences.languageKey)
    } else {
      UserDefaults.standard.removeObject(forKey: CoverArtworkPreferences.languageKey)
    }
  }

  /// Sasha 2026-11-26: a wide title card is cover by language › backdrop › kino.pub wide.
  func testATitleWideCardAsksTheWorkerWideCardChain() throws {
    let card = MediaCard(id: 1, posterURL: medium, title: "T", backdropURL: wide,
                         landscapeImageURL: wide)
    let ladder = card.artworkLadder.map(\.absoluteString)
    XCTAssertEqual(Array(ladder.dropFirst()), [wide])
    let worker = try XCTUnwrap(URLComponents(string: ladder[0]))
    XCTAssertEqual(worker.path, "/img/cover/by/kinopub/1")
    let query = Dictionary(uniqueKeysWithValues: (worker.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    XCTAssertEqual(query["w"], "1280")
    XCTAssertEqual(query["wide"], "1")
    XCTAssertEqual(query["kinopoisk"], nil)
  }

  func testAnEpisodeStillStaysAsItIs() {
    let still = "https://example.com/still.jpg"
    let card = MediaCard(id: 1, posterURL: medium, title: "T", landscapeImageURL: still)
    XCTAssertEqual(card.landscapeArtworkURL, still)
  }

  func testFilmPreviewReusesTheSameRussianWorkerCoverAsTheShelf() throws {
    CoverArtworkPreferences.set(.russian)
    let card = MediaCard(id: 1, posterURL: medium, title: "Film", landscapeImageURL: wide,
                         hoverStillURL: "https://m.staticpop.net/thumb/0/1/hash/still.jpg",
                         video: 1, imdbID: 9042)
    let peek = MediaCardContextPreviewSpec.from(card: card, surface: .shelf)
    XCTAssertEqual(peek.artworkURLs, card.artworkLadder)
    XCTAssertTrue(peek.reusesShelfArtwork)
    let artwork = try XCTUnwrap(URLComponents(string: peek.url?.absoluteString ?? ""))
    XCTAssertEqual(artwork.path, "/img/cover/by/kinopub/1")
    XCTAssertTrue(artwork.queryItems?.contains(URLQueryItem(name: "lang", value: "ru")) == true)
    XCTAssertTrue(artwork.queryItems?.contains(URLQueryItem(name: "imdb", value: "tt0009042")) == true)
  }
}
