import XCTest
@testable import PiraticMetadata

/// `/v1/watch` as the worker answers it (Анора, RU, measured 2026-11-29).
final class WhereToWatchTests: XCTestCase {
  private let body = """
  {"country":"RU","offers":[
   {"provider":{"id":"115","name":"Okko","logo":"https://image.tmdb.org/t/p/w154/okko.png"},"kinds":["flatrate","rent"],
    "countries":["RU"],"price":null,"url":"https://okko.tv/movie/anora","tvos":"okko://movie?uid=6bbb6577&type=MOVIE"},
   {"provider":{"id":"kp:START","name":"START","logo":null},"kinds":["flatrate","someday"],"countries":["RU"],
    "price":null,"url":"https://start.ru/watch/anora","tvos":null}
  ],"sources":["tmdb","justwatch","poiskkino"]}
  """

  func testDecodesOffersAndDropsUnknownKinds() throws {
    let dto = try JSONDecoder().decode(WhereToWatchClient.OffersDTO.self, from: Data(body.utf8))
    XCTAssertEqual(dto.offers.map(\.provider.name), ["Okko", "START"])
    XCTAssertEqual(dto.offers[0].kinds, [.flatrate, .rent])
    XCTAssertEqual(dto.offers[0].tvos?.scheme, "okko")
    XCTAssertNil(dto.offers[1].provider.logo)
    XCTAssertEqual(dto.offers[1].kinds, [.flatrate])
  }

  func testUntickedServicesAreHiddenAndNewOnesStay() throws {
    let offers = try JSONDecoder().decode(WhereToWatchClient.OffersDTO.self, from: Data(body.utf8)).offers
    XCTAssertEqual(offers.excluding(["115"]).map(\.provider.id), ["kp:START"])
    XCTAssertEqual(offers.excluding([]).count, 2)
  }

  func testQueryNeedsTMDBOrIMDb() {
    XCTAssertFalse(WatchQuery(tmdb: nil, imdb: nil, kinopoisk: 1, kinopub: 2, title: "x", year: nil, country: "RU").isAskable)
    let query = WatchQuery(tmdb: "movie/1064213", imdb: nil, kinopoisk: 5405057, kinopub: 9, title: "Anora", year: 2024,
                           country: "ALL", near: "AE")
    XCTAssertEqual(query.items().map(\.name), ["tmdb", "kp", "kinopub", "title", "year", "country", "near"])
  }
}
