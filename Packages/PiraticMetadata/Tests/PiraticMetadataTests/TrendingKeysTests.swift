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

  func testListTitlesReadNamesYearsAndKinds() {
    let json = """
    {"results":[
      {"id":603,"media_type":"movie","title":"Матрица","original_title":"The Matrix","release_date":"1999-03-30","poster_path":"/p.jpg","vote_average":8.2,"vote_count":26000},
      {"id":4242,"media_type":"person","name":"Someone"},
      {"id":1399,"media_type":"tv","name":"Игра престолов","original_name":"Game of Thrones","first_air_date":"2011-04-17"},
      {"id":7,"media_type":"movie","title":""}
    ]}
    """
    let titles = CatalogTitlesClient.listTitles(Data(json.utf8), kind: nil)
    XCTAssertEqual(titles?.map(\.key), ["movie/603", "tv/1399"])
    XCTAssertEqual(titles?.first?.title, "Матрица")
    XCTAssertEqual(titles?.first?.originalTitle, "The Matrix")
    XCTAssertEqual(titles?.first?.year, 1999)
    XCTAssertEqual(titles?.last?.isSeries, true)
    XCTAssertEqual(titles?.last?.year, 2011)
  }

  func testTypedListTitlesTakeTheKindAsked() {
    let json = #"{"results":[{"id":1399,"name":"B","first_air_date":""}]}"#
    let titles = CatalogTitlesClient.listTitles(Data(json.utf8), kind: "tv")
    XCTAssertEqual(titles?.first?.key, "tv/1399")
    XCTAssertNil(titles?.first?.year)
  }

  func testListTitleKnowsItsReleaseDay() throws {
    let json = #"""
    {"results":[
      {"id":1,"title":"Out","release_date":"2026-11-20"},
      {"id":2,"title":"Coming","release_date":"2026-12-18"},
      {"id":3,"title":"Unannounced","release_date":""}
    ]}
    """#
    let titles = try XCTUnwrap(CatalogTitlesClient.listTitles(Data(json.utf8), kind: "movie"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12)))
    XCTAssertEqual(titles.map(\.releaseDay), ["2026-11-20", "2026-12-18", nil])
    XCTAssertEqual(titles.map { $0.isReleased(today: today) }, [true, false, false])
    XCTAssertEqual(titles[0].releaseDate.map { calendar.component(.day, from: $0) }, 20)
  }

  func testUntranslatedScriptNamesAskForEnglish() throws {
    let json = #"{"results":[{"id":1,"title":"किंग"},{"id":2,"title":"Дюна"},{"id":3,"title":"Recep İvedik 8"},{"id":4,"title":"ちびまる子ちゃん"}]}"#
    let titles = try XCTUnwrap(CatalogTitlesClient.listTitles(Data(json.utf8), kind: "movie"))
    XCTAssertEqual(titles.map(CatalogTitlesClient.needsEnglishName), [true, false, false, true])
  }

  func testListTitleKeepsGenresAndOriginalLanguage() throws {
    let json = #"{"results":[{"id":1,"name":"Фрирен","genre_ids":[16,10759],"original_language":"ja"},{"id":2,"name":"B"}]}"#
    let titles = try XCTUnwrap(CatalogTitlesClient.listTitles(Data(json.utf8), kind: "tv"))
    XCTAssertEqual(titles[0].genreIDs, [16, 10759])
    XCTAssertEqual(titles[0].originalLanguage, "ja")
    XCTAssertEqual(titles[0].renamed("Frieren").genreIDs, [16, 10759])
    XCTAssertEqual(titles[1].genreIDs, [])
    XCTAssertNil(titles[1].originalLanguage)
  }
}
