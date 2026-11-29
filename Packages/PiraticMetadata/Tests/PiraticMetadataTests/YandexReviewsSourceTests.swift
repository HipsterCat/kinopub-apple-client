//
//  YandexReviewsSourceTests.swift
//
//  The worker's answer (`workers/tmdb-proxy/src/yandex.js`, `fromDigest`), trimmed from the
//  live /v1/ratings/yandex?kp=1188529 (Knives Out) on 2026-11-29.
//

import XCTest
@testable import PiraticMetadata

final class YandexReviewsSourceTests: XCTestCase {
  func testWorkerAnswerBecomesStarsAndReviews() throws {
    let json = #"""
    {"object_id": "ruw7940699",
     "rating": {"value": 4.4, "max": 5, "votes": 377873, "distribution": [20292, 9150, 24971, 79514, 243946]},
     "reviews_total": 27418, "reviews_pageable": 1000,
     "reviews": [
       {"id": "UNB_z10", "author": "Славмир", "avatar": null, "level": "Кинокритик 30 уровня",
        "author_reviews": 1361, "verified": false, "text": "Детектив, комедия, триллер.",
        "rating": 5, "date": "2024-01-29T10:09:21.929Z", "likes": 12, "dislikes": 3, "language": "RU"}
     ],
     "wikidata": "Q55536224"}
    """#
    let dto = try JSONDecoder().decode(YandexReviewsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    YandexReviewsSource.apply(dto, title: "Достать ножи", to: &meta)
    let score = try XCTUnwrap(meta.externalRatings.first)
    XCTAssertEqual(score.kind, .yandex)
    XCTAssertEqual(score.score10, 8.8, accuracy: 0.001)
    XCTAssertEqual(score.votes, 377_873)
    XCTAssertEqual(meta.reviews.count, 1)
    XCTAssertEqual(meta.reviews[0].source, .yandex)
    XCTAssertEqual(meta.reviews[0].authorRating, 10)
    XCTAssertEqual(meta.reviews[0].helpfulVotes, 12)
    XCTAssertEqual(meta.reviews[0].unhelpfulVotes, 3)
    XCTAssertEqual(meta.reviews[0].language, "ru")
    XCTAssertNotNil(meta.reviews[0].postedAt)
  }
}
