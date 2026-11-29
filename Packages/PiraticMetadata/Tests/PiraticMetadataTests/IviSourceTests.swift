//
//  IviSourceTests.swift
//
//  The worker's answer (`workers/tmdb-proxy/src/ivi.js`, `compact`), as it answered for
//  «Метод Фрейда» on 2026-11-29.
//

import XCTest
@testable import PiraticMetadata

final class IviSourceTests: XCTestCase {
  func testScoreWithVotesAndPage() throws {
    let json = #"{"id":9187,"kind":"compilation","kp":652771,"title":"Метод Фрейда","url":"https://www.ivi.ru/watch/metod_frejda","score":8.22,"votes":42722,"parts":{"director":0.42,"actors":0.65,"story":0.6,"pretty":0.32},"paid":["AVOD","SVOD"]}"#
    let dto = try JSONDecoder().decode(IviTitleDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    IviSource.apply(dto, to: &meta)
    let score = try XCTUnwrap(meta.externalRatings.first)
    XCTAssertEqual(score.kind, .ivi)
    XCTAssertEqual(score.value, 8.22)
    XCTAssertEqual(score.votes, 42722)
    XCTAssertEqual(score.url?.absoluteString, "https://www.ivi.ru/watch/metod_frejda")
    XCTAssertEqual(score.score10, 8.22)
  }

  func testMissAddsNothing() throws {
    let dto = try JSONDecoder().decode(IviTitleDTO.self, from: Data(#"{"id":null}"#.utf8))
    var meta = TitleMetadata()
    IviSource.apply(dto, to: &meta)
    XCTAssertTrue(meta.externalRatings.isEmpty)
  }
}
