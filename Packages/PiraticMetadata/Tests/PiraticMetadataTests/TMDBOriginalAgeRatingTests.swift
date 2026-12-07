import XCTest
@testable import PiraticMetadata

/// The certificate of the title's own country beside the Russian one (South Park: 18+ and TV-MA).
final class TMDBOriginalAgeRatingTests: XCTestCase {
  private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
  }

  func testSeriesTakesItsOriginCountryRating() throws {
    let ratings = try decode(TMDBContentRatings.self, """
      {"results":[{"iso_3166_1":"RU","rating":"18+"},{"iso_3166_1":"US","rating":"TV-MA"},
                  {"iso_3166_1":"DE","rating":"16"}]}
      """)
    let hit = TMDBSource.ageRating(in: ["US", "US"], releaseDates: nil, contentRatings: ratings)
    XCTAssertEqual(hit?.rating, "TV-MA")
    XCTAssertEqual(hit?.country, "US")
  }

  func testFilmPrefersTheTheatricalCertificate() throws {
    let dates = try decode(TMDBReleaseDates.self, """
      {"results":[{"iso_3166_1":"GB","release_dates":[
        {"certification":"","type":1},{"certification":"18","type":4},{"certification":"15","type":3}]}]}
      """)
    let hit = TMDBSource.ageRating(in: ["GB", "US"], releaseDates: dates, contentRatings: nil)
    XCTAssertEqual(hit?.rating, "15")
  }

  func testNoRatingAnywhereIsNil() {
    XCTAssertNil(TMDBSource.ageRating(in: ["FR"], releaseDates: nil, contentRatings: nil))
  }

  func testExternalIDsDecodeSocialHandles() throws {
    let ids = try decode(TMDBExternalIDs.self, """
      {"imdb_id":"tt0121955","facebook_id":"southpark","instagram_id":"southpark","twitter_id":"SouthPark"}
      """)
    XCTAssertEqual(ids.twitterId, "SouthPark")
    XCTAssertEqual(ids.facebookId, "southpark")
  }
}
