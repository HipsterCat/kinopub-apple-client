//
//  MustSourceTests.swift
//
//  The worker's answer (`workers/tmdb-proxy/src/must.js`, `compactTitle`), trimmed from the
//  live /v1/must/16615 (Inception) on 2026-11-29.
//

import XCTest
@testable import PiraticMetadata

final class MustSourceTests: XCTestCase {
  func testWorkerAnswerBecomesScoreAndReviews() throws {
    let json = #"""
    {"id": 16615, "url": "https://mustapp.com/p/16615", "type": "movie", "title": "Начало",
     "titleOriginal": "Inception", "year": 2010,
     "rating": {"must": 8.9, "votes": 52017, "imdb": 8.8, "rottenTomatoes": 86},
     "watchCount": 83449, "wantCount": 12067, "reviewsCount": 1143,
     "reviews": [
       {"rate": 9, "body": "Кино на все времена.", "date": "2020-05-06T06:02:20.168268Z", "season": null,
        "likes": 6, "user": {"uri": "smolmark1", "name": "Mark"}},
       {"rate": null, "body": "Goosebumps every single time.", "date": "2020-03-27T18:09:28Z", "season": null,
        "likes": 0, "user": {"uri": "rajaratnmc", "name": null}}
     ],
     "streamings": []}
    """#
    let dto = try JSONDecoder().decode(MustTitleDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    MustSource.apply(dto, to: &meta)
    let score = try XCTUnwrap(meta.externalRatings.first)
    XCTAssertEqual(score.kind, .must)
    XCTAssertEqual(score.score10, 8.9)
    XCTAssertEqual(score.votes, 52_017)
    XCTAssertEqual(score.url?.absoluteString, "https://mustapp.com/p/16615")
    XCTAssertEqual(meta.reviews.count, 2)
    XCTAssertEqual(meta.reviews[0].source, .must)
    XCTAssertEqual(meta.reviews[0].authorRating, 9)
    XCTAssertEqual(meta.reviews[0].language, "ru")
    XCTAssertEqual(meta.reviews[0].helpfulVotes, 6)
    XCTAssertNotNil(meta.reviews[0].postedAt)
    XCTAssertEqual(meta.reviews[1].author, "rajaratnmc")
    XCTAssertNil(meta.reviews[1].language)
  }

  func testNoScoreKeepsTheReviews() throws {
    let json = #"{"id": 25501143, "rating": {"must": null, "votes": 10498}, "reviews": [{"rate": 8, "body": "Да."}]}"#
    let dto = try JSONDecoder().decode(MustTitleDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    MustSource.apply(dto, to: &meta)
    XCTAssertTrue(meta.externalRatings.isEmpty)
    XCTAssertEqual(meta.reviews.count, 1)
  }

  func testSeasonScoresGoUnderTheirSeason() throws {
    let json = #"""
    {"id": 5289419, "type": "show", "rating": {"must": 8.4, "votes": 20065, "average": 8.41,
     "seasons": [{"season": 1, "value": 8.6, "average": 8.66, "votes": 6836},
                 {"season": 5, "value": 7.7, "average": 7.68, "votes": 2073},
                 {"season": 6, "value": null, "average": null, "votes": 0}]}}
    """#
    let dto = try JSONDecoder().decode(MustTitleDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    MustSource.apply(dto, to: &meta)
    XCTAssertEqual(meta.externalRatings.first?.votes, 20_065)
    XCTAssertEqual(meta.seasonRatings[1]?.first?.score10, 8.6)
    XCTAssertEqual(meta.seasonRatings[5]?.first?.votes, 2073)
    XCTAssertNil(meta.seasonRatings[6])
  }

  func testSeasonIMDbSurvivesAnotherSourcesSeasons() {
    var tmdb = TitleMetadata()
    tmdb.seasonSummaries = [SeasonSummary(seasonNumber: 5, voteAverage: 6.5)]
    var card = TitleMetadata()
    card.seasonSummaries = [SeasonSummary(seasonNumber: 5)]
    card.seasonIMDb[5] = SeasonIMDb(rating: 8.0, votes: 300_000)
    tmdb.merge(card)
    XCTAssertEqual(tmdb.seasonIMDb[5]?.rating, 8.0)
    XCTAssertEqual(tmdb.seasonSummaries.first?.voteAverage, 6.5)
    card.merge(tmdb)
    XCTAssertEqual(card.seasonSummaries.first?.voteAverage, 6.5)
  }
}
