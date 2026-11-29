//
//  TrackerSyncTests.swift
//  PiraticTests
//
//  What a finished film or episode sends to Simkl's /sync/history.
//

import XCTest
@testable import Piratic

@MainActor
final class TrackerSyncTests: XCTestCase {
  func testFilmGoesUnderMoviesWithEveryKnownID() throws {
    let body = try XCTUnwrap(TrackerSync.simklHistory(
      ids: ["imdb": "tt0133093", "tmdb": "movie/603", "kinopoisk": "301", "kinopub": "56"],
      season: nil, episode: nil, isSeries: false, watchedAt: Date(timeIntervalSince1970: 0)))
    let movie = try XCTUnwrap((body["movies"] as? [[String: Any]])?.first)
    let ids = try XCTUnwrap(movie["ids"] as? [String: Any])
    XCTAssertEqual(ids["imdb"] as? String, "tt0133093")
    XCTAssertEqual(ids["tmdb"] as? Int, 603)
    XCTAssertEqual(ids["kinopoisk"] as? Int, 301)
    XCTAssertNil(ids["kinopub"])
    XCTAssertEqual(movie["watched_at"] as? String, "1970-01-01T00:00:00Z")
  }

  func testEpisodeGoesUnderItsShowSeasonAndNumber() throws {
    let body = try XCTUnwrap(TrackerSync.simklHistory(
      ids: ["mal": "52991"], season: 1, episode: 3, isSeries: true))
    let show = try XCTUnwrap((body["shows"] as? [[String: Any]])?.first)
    XCTAssertEqual((show["ids"] as? [String: Any])?["mal"] as? Int, 52991)
    let season = try XCTUnwrap((show["seasons"] as? [[String: Any]])?.first)
    XCTAssertEqual(season["number"] as? Int, 1)
    XCTAssertEqual(((season["episodes"] as? [[String: Any]])?.first)?["number"] as? Int, 3)
  }

  func testNothingWithoutAnIDOrAnEpisode() {
    XCTAssertNil(TrackerSync.simklHistory(ids: ["kinopub": "1"], season: nil, episode: nil, isSeries: false))
    XCTAssertNil(TrackerSync.simklHistory(ids: ["imdb": "tt1"], season: 1, episode: nil, isSeries: true))
  }
}
