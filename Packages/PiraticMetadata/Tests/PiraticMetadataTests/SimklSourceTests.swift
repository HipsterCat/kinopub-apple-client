import XCTest
@testable import PiraticMetadata

final class SimklSourceTests: XCTestCase {
  func testRatingFromWorkerAnswer() throws {
    // `/v1/ratings/simkl?kinopub=129007&kind=movie`, 2026-12-09.
    let body = #"{"simkl":{"id":"2904849","type":"movie","title":"The Red Hangar","year":2026,"rating":7.6,"votes":5,"url":"https://simkl.com/movies/2904849/the-red-hangar"},"id":"2904849","manual":true}"#
    let dto = try JSONDecoder().decode(SimklRatingDTO.self, from: Data(body.utf8))
    let rating = try XCTUnwrap(SimklSource.rating(dto))
    XCTAssertEqual(rating.kind, .simkl)
    XCTAssertEqual(rating.value, 7.6)
    XCTAssertEqual(rating.votes, 5)
    XCTAssertEqual(rating.score10, 7.6)
    XCTAssertEqual(rating.url?.absoluteString, "https://simkl.com/movies/2904849/the-red-hangar")
  }

  func testMissDrawsNothing() throws {
    let dto = try JSONDecoder().decode(SimklRatingDTO.self, from: Data(#"{"simkl":null,"reason":"no_simkl_id"}"#.utf8))
    XCTAssertNil(SimklSource.rating(dto))
  }

  func testURLCarriesKinopubImdbAndKind() throws {
    let identity = MediaIdentity(kinopubId: 129007, imdb: "tt37664358", kinopoisk: nil, title: "Красный ангар",
                                 originalTitle: "Hangar Rojo", year: 2026, isSeries: false, linkedTMDB: "movie/1563588")
    let url = try XCTUnwrap(SimklSource.url(base: URL(string: "https://api.piratic.app")!, identity: identity))
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertEqual(url.path, "/v1/ratings/simkl")
    XCTAssertEqual(items.first { $0.name == "kinopub" }?.value, "129007")
    XCTAssertEqual(items.first { $0.name == "imdb" }?.value, "tt37664358")
    XCTAssertEqual(items.first { $0.name == "tmdb" }?.value, "1563588")
    XCTAssertEqual(items.first { $0.name == "kind" }?.value, "movie")
  }
}
