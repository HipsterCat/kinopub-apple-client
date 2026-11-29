//
//  OkkoSourceTests.swift
//
//  The worker's answer (`workers/tmdb-proxy/src/okko.js`, `fromCard`), as it answered for
//  «Метод Фрейда» on 2026-11-29.
//

import XCTest
@testable import PiraticMetadata

final class OkkoSourceTests: XCTestCase {
  func testScoreAndReviews() throws {
    let json = #"{"alias":"metod-frejjda","type":"SERIAL","url":"https://okko.tv/serial/metod-frejjda","title":"Метод Фрейда","score":7.3,"imdb":6.1,"inSubscription":true,"paid":["SVOD"],"reviews":[{"author":"Нина","date":"2025-12-03T00:00:00.000Z","verdict":"Охлобыстин-звезда сериала","text":"Посмотрела…","rating":8,"likes":19,"dislikes":0,"critic":true}]}"#
    let dto = try JSONDecoder().decode(OkkoTitleDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    OkkoSource.apply(dto, to: &meta)
    let score = try XCTUnwrap(meta.externalRatings.first)
    XCTAssertEqual(score.kind, .okko)
    XCTAssertEqual(score.value, 7.3)
    XCTAssertNil(score.votes)
    XCTAssertEqual(score.score10, 7.3)
    XCTAssertEqual(meta.reviews.first?.source, .okko)
    XCTAssertEqual(meta.reviews.first?.authorRating, 8)
    XCTAssertEqual(meta.reviews.first?.helpfulVotes, 19)
    XCTAssertNotNil(meta.reviews.first?.postedAt)
  }

  func testMissAddsNothing() throws {
    let dto = try JSONDecoder().decode(OkkoTitleDTO.self, from: Data(#"{"alias":null}"#.utf8))
    var meta = TitleMetadata()
    OkkoSource.apply(dto, to: &meta)
    XCTAssertTrue(meta.externalRatings.isEmpty)
  }
}
