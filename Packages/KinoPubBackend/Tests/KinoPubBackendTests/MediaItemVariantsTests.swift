//
//  MediaItemVariantsTests.swift
//  KinoPubBackendTests
//

import XCTest
@testable import KinoPubBackend

/// The Lego Movie as `/v1/items?director=Фил Лорд` actually answers it: #9072 is the
/// 3D encoding, #7319 the flat one, both kinopoisk 471644 / imdb 1490017.
final class MediaItemVariantsTests: XCTestCase {

  private func item(id: Int,
                    type: String = "movie",
                    title: String,
                    year: Int,
                    kinopoisk: Int? = nil,
                    imdb: Int? = nil,
                    kinopoiskRating: Double? = nil,
                    imdbRating: Double? = nil,
                    ratingPercentage: Double = 0,
                    quality: Int = 1080,
                    langs: Int = 1,
                    views: Int = 0,
                    videos: [(id: Int, title: String, watchedSeconds: Int)]? = nil) throws -> MediaItem {
    var json: [String: Any] = [
      "id": id,
      "type": type,
      "subtype": "",
      "title": title,
      "year": year,
      "quality": quality,
      "langs": langs,
      "views": views,
      "rating_percentage": ratingPercentage,
      "duration": ["average": 0, "total": 0],
      "posters": ["small": "", "medium": "", "big": "", "wide": ""]
    ]
    if let kinopoisk { json["kinopoisk"] = kinopoisk }
    if let imdb { json["imdb"] = imdb }
    if let kinopoiskRating { json["kinopoisk_rating"] = kinopoiskRating }
    if let imdbRating { json["imdb_rating"] = imdbRating }
    if let videos {
      json["videos"] = videos.enumerated().map { index, video -> [String: Any] in
        ["id": video.id, "title": video.title, "thumbnail": "", "duration": 6000, "tracks": 1,
         "number": index + 1, "ac3": 0, "audios": [], "watched": 0,
         "watching": ["status": video.watchedSeconds > 0 ? 0 : -1, "time": video.watchedSeconds],
         "subtitles": [], "files": []]
      }
    }
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(MediaItem.self, from: data)
  }

  private func lego3D() throws -> MediaItem {
    try item(id: 9072, type: "3d", title: "Лего. Фильм 3D / The Lego Movie", year: 2014,
             kinopoisk: 471644, imdb: 1490017, kinopoiskRating: 7.2, imdbRating: 7.7,
             ratingPercentage: 78, quality: 1080, langs: 4, views: 566)
  }

  private func legoFlat() throws -> MediaItem {
    try item(id: 7319, title: "ЛЕГО Фильм / The Lego Movie", year: 2014,
             kinopoisk: 471644, imdb: 1490017, kinopoiskRating: 7.2, imdbRating: 7.7,
             ratingPercentage: 95, quality: 2160, langs: 9, views: 91624)
  }

  // MARK: - Film identity

  func testCopiesOfOneFilmShareIdentity() throws {
    XCTAssertEqual(try lego3D().filmIdentity, try legoFlat().filmIdentity)
  }

  /// Without external ids the title carries it: "3D", case and punctuation differ
  /// between the two entries and none of them may split the film in two.
  func testTitleFallbackIgnores3DCaseAndPunctuation() throws {
    let threeD = try item(id: 1, type: "3d", title: "Лего. Фильм 3D / The Lego Movie", year: 2014)
    let flat = try item(id: 2, title: "ЛЕГО Фильм / The Lego Movie", year: 2014)
    XCTAssertEqual(threeD.filmIdentity, flat.filmIdentity)
  }

  /// Two different films must not collapse just because neither has an external id.
  func testDifferentFilmsKeepDifferentIdentities() throws {
    let first = try item(id: 1, title: "Мачо и ботан / 21 Jump Street", year: 2012)
    let second = try item(id: 2, title: "Мачо и ботан 2 / 22 Jump Street", year: 2014)
    XCTAssertNotEqual(first.filmIdentity, second.filmIdentity)
  }

  // MARK: - Collapsing

  func testKeepsFlatCopyByDefault() throws {
    let collapsed = [try lego3D(), try legoFlat()].collapsingFilmVariants()
    XCTAssertEqual(collapsed.map(\.id), [7319])
  }

  func testKeeps3DCopyForA3DPage() throws {
    let collapsed = [try legoFlat(), try lego3D()].collapsingFilmVariants(preferring3D: true)
    XCTAssertEqual(collapsed.map(\.id), [9072])
  }

  /// The surviving copy takes the position of the first one seen, so a rating-ordered
  /// answer stays rating-ordered after collapsing.
  func testCollapsingKeepsIncomingOrder() throws {
    let hailMary = try item(id: 122242, title: "Проект «Конец света» / Project Hail Mary",
                            year: 2026, kinopoisk: 1382256)
    let jumpStreet = try item(id: 8004, title: "Мачо и ботан 2 / 22 Jump Street",
                              year: 2014, kinopoisk: 672899)
    let collapsed = [hailMary, try lego3D(), try legoFlat(), jumpStreet].collapsingFilmVariants()
    XCTAssertEqual(collapsed.map(\.id), [122242, 7319, 8004])
  }

  /// Same film, same file: the copy people actually watch represents it.
  func testEquallyGoodCopiesAreSplitByViews() throws {
    let watched = try item(id: 1, title: "Тест / Test", year: 2020, kinopoisk: 1, views: 90_000)
    let ignored = try item(id: 2, title: "Тест / Test", year: 2020, kinopoisk: 1, views: 100)
    XCTAssertEqual([ignored, watched].collapsingFilmVariants().map(\.id), [1])
  }

  /// Same film, both copies without ids and with the same quality — one card, whichever
  /// it is, and no crash on the tie.
  func testCollapsesIdenticalCopies() throws {
    let first = try item(id: 1, title: "Тест / Test", year: 2020)
    let second = try item(id: 2, title: "Тест / Test", year: 2020)
    XCTAssertEqual([first, second].collapsingFilmVariants().count, 1)
  }

  // MARK: - Ordering

  /// Same year: the more watched film leads. A high score from a handful of votes must
  /// not lift a no-name over a film everybody here has seen.
  func testSortsNewestFirstThenByViews() throws {
    let old = try item(id: 1, title: "A", year: 2012, views: 58_113)
    let new = try item(id: 2, title: "B", year: 2026, views: 0)
    let watched2014 = try item(id: 3, title: "C", year: 2014,
                               kinopoiskRating: 6.7, views: 38_464)
    let noName2014 = try item(id: 4, title: "D", year: 2014,
                              kinopoiskRating: 9.9, views: 566)
    let sorted = [noName2014, old, watched2014, new].sortedNewestFirst()
    XCTAssertEqual(sorted.map(\.id), [2, 3, 4, 1])
  }

  // MARK: - 3D detection

  func testThreeDFromTypeAndSubtype() throws {
    XCTAssertTrue(try lego3D().is3D)
    XCTAssertFalse(try legoFlat().is3D)
  }

  // MARK: - 3D copy as a second card (docs/engineering/film-copies.md)

  /// Зеленый Фонарь: #3348 flat, #11146 3D, kinopoisk 406294 / imdb tt1133985.
  private func lantern(_ watched3D: Int = 0) throws -> (flat: MediaItem, threeD: MediaItem) {
    (try item(id: 3348, title: "Зеленый Фонарь / Green Lantern", year: 2011,
              kinopoisk: 406294, imdb: 1133985, videos: [(50_001, "", 0)]),
     try item(id: 11146, type: "3d", title: "Зеленый Фонарь 3D / Green Lantern", year: 2011,
              kinopoisk: 406294, imdb: 1133985, videos: [(50_002, "Зеленый Фонарь 3D", watched3D)]))
  }

  func testThreeDCardIsACopyOfTheFlatOne() throws {
    let (flat, threeD) = try lantern()
    XCTAssertTrue(flat.isOtherCopy(of: threeD))
    XCTAssertTrue(threeD.isOtherCopy(of: flat))
  }

  /// Total Recall 1990 / 2012: one name, other ids — never one film.
  func testRemakeIsNotACopy() throws {
    let old = try item(id: 1, title: "Вспомнить всё / Total Recall", year: 1990, kinopoisk: 2984, imdb: 100802)
    let new = try item(id: 2, type: "3d", title: "Вспомнить всё 3D / Total Recall", year: 2012,
                       kinopoisk: 470514, imdb: 1386703)
    XCTAssertFalse(old.isOtherCopy(of: new))
  }

  /// Same kinopoisk id, different imdb: a data error, two cards stay.
  func testClashingIdsAreNotACopy() throws {
    let first = try item(id: 1, title: "Тест / Test", year: 2020, kinopoisk: 7, imdb: 100)
    let second = try item(id: 2, type: "3d", title: "Тест 3D / Test", year: 2020, kinopoisk: 7, imdb: 200)
    XCTAssertFalse(first.isOtherCopy(of: second))
  }

  /// Two flat cards with one id are not grouped: there is no honest label for the second.
  func testTwoFlatCardsAreNotCopies() throws {
    let first = try item(id: 1, title: "Тест / Test", year: 2020, kinopoisk: 7)
    let second = try item(id: 2, title: "Тест (режиссёрская версия) / Test", year: 2020, kinopoisk: 7)
    XCTAssertFalse(first.isOtherCopy(of: second))
    XCTAssertEqual([first, second].collapsing3DCopies().count, 2)
  }

  func testSeriesAreNeverCopies() throws {
    let show = try item(id: 1, type: "serial", title: "Тест / Test", year: 2020, kinopoisk: 7)
    let threeD = try item(id: 2, type: "3d", title: "Тест 3D / Test", year: 2020, kinopoisk: 7)
    XCTAssertFalse(show.isOtherCopy(of: threeD))
  }

  /// A search for «фонари»: the 3D card folds into the flat one, which keeps its place.
  func testSearchKeepsOneCardPerFilm() throws {
    let (flat, threeD) = try lantern()
    let other = try item(id: 77, title: "Фонари / Lanterns", year: 2026, kinopoisk: 5)
    XCTAssertEqual([other, threeD, flat].collapsing3DCopies().map(\.id), [77, 3348])
    XCTAssertEqual([threeD, other, flat].collapsing3DCopies(preferring3D: true).map(\.id), [11146, 77])
    XCTAssertTrue(FilmCopies.shared.copies(of: 3348).contains(11146))
  }

  /// The title page: Play offers «2D» and «3D», and the 3D video reports to the 3D card.
  func testAttachedCopyBecomesAVersion() throws {
    let (flat, threeD) = try lantern()
    XCTAssertTrue(flat.playbackVariants.isEmpty)
    let page = flat.attachingCopies([threeD, flat])
    XCTAssertTrue(page.isMultiVersion)
    XCTAssertEqual(page.playbackVariants.map(\.title), ["2D", "3D"])
    XCTAssertEqual(page.playbackVariants.map(\.mediaId), [3348, 11146])
    XCTAssertEqual(page.playbackVariants.last?.metadata.id, 11146)
    XCTAssertEqual(page.primaryVariant?.mediaId, 3348)
  }

  /// A 3D copy left half-watched is what Play resumes.
  func testHalfWatchedCopyIsPrimary() throws {
    let (flat, threeD) = try lantern(1200)
    XCTAssertEqual(flat.attachingCopies([threeD]).primaryVariant?.mediaId, 11146)
  }

  /// Something that is not a copy is never attached, whatever the worker said.
  func testNonCopyIsNotAttached() throws {
    let (flat, _) = try lantern()
    let stranger = try item(id: 5, type: "3d", title: "Другое 3D / Other", year: 2011, kinopoisk: 1,
                            videos: [(9, "", 0)])
    XCTAssertTrue(flat.attachingCopies([stranger]).otherCopies.isEmpty)
  }
}
