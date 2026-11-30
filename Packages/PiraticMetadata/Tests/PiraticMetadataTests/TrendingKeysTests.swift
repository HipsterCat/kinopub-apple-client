//
//  TrendingKeysTests.swift
//
//  `/3/trending/{kind}/week` → `movie/603`-style keys, the Home hero's TMDB side.
//

import XCTest
@testable import PiraticMetadata

final class TrendingKeysTests: XCTestCase {
  func testAllKeepsOrderAndDropsPeople() {
    let json = """
    {"page":1,"results":[
      {"id":1311031,"media_type":"movie","title":"A"},
      {"id":4242,"media_type":"person","name":"Someone"},
      {"id":1399,"media_type":"tv","name":"B"},
      {"id":0,"media_type":"movie"}
    ]}
    """
    XCTAssertEqual(CatalogTitlesClient.trendingKeys(Data(json.utf8), kind: .all), ["movie/1311031", "tv/1399"])
  }

  func testTypedListTakesTheKindAsked() {
    let json = #"{"results":[{"id":603},{"id":604}]}"#
    XCTAssertEqual(CatalogTitlesClient.trendingKeys(Data(json.utf8), kind: .tv), ["tv/603", "tv/604"])
  }

  func testNotTrendingIsNil() {
    XCTAssertNil(CatalogTitlesClient.trendingKeys(Data(#"{"error":"x"}"#.utf8), kind: .all))
  }

  func testIMDbNumberFromExternalIDs() {
    XCTAssertEqual(CatalogTitlesClient.imdbNumber(externalIDs: Data(#"{"id":1368337,"imdb_id":"tt33764258"}"#.utf8)), 33764258)
    XCTAssertNil(CatalogTitlesClient.imdbNumber(externalIDs: Data(#"{"id":1,"imdb_id":null}"#.utf8)))
    XCTAssertNil(CatalogTitlesClient.imdbNumber(externalIDs: Data(#"{"imdb_id":""}"#.utf8)))
  }
}
