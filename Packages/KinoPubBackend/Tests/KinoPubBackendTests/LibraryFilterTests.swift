//
//  LibraryFilterTests.swift
//
//

import XCTest
@testable import KinoPubBackend

final class LibraryFilterTests: XCTestCase {

  private func params(_ filter: LibraryFilter, page: Int? = nil) -> [String: String] {
    let raw = ItemsRequest(filter: filter, page: page).parameters ?? [:]
    return raw.mapValues { "\($0)" }
  }

  // MARK: - Sort values

  /// `-` prefixes descending. Title is the one sort that reads better ascending.
  func testSortValues() {
    XCTAssertEqual(MediaSortOrder.recentlyAdded.apiValue, "-created")
    XCTAssertEqual(MediaSortOrder.recentlyUpdated.apiValue, "-updated")
    XCTAssertEqual(MediaSortOrder.views.apiValue, "-views")
    XCTAssertEqual(MediaSortOrder.watchers.apiValue, "-watchers")
    XCTAssertEqual(MediaSortOrder.title.apiValue, "title")
    XCTAssertEqual(MediaSortOrder.year.apiValue, "-year")
    XCTAssertEqual(MediaSortOrder.rating.apiValue, "-rating")
  }

  /// The sort popup can reverse any field — including the default “newest first” ones.
  func testSortDirectionFlipsTheAPIPrefix() {
    XCTAssertEqual(MediaSortOrder.recentlyAdded.apiValue(descending: false), "created")
    XCTAssertEqual(MediaSortOrder.title.apiValue(descending: true), "-title")
    var filter = LibraryFilter(sort: .year)
    XCTAssertEqual(filter.sortAPIValue, "-year")
    filter.sortDescending = false
    XCTAssertEqual(filter.sortAPIValue, "year")
    XCTAssertEqual(params(filter)["sort"], "year")
  }

  func testActiveFilterCountIgnoresSortAlone() {
    XCTAssertEqual(LibraryFilter().activeFilterCount, 0)
    XCTAssertEqual(LibraryFilter(sort: .imdbRating).activeFilterCount, 0)
    XCTAssertEqual(LibraryFilter(contentType: .movie, want4K: true).activeFilterCount, 2)
  }

  func testActiveFilterCountTreats4KAsOneQualityGroup() {
    var both = LibraryFilter(want4K: true)
    both.minimumQuality = .uhd4K
    XCTAssertEqual(both.activeFilterCount, 1)
    XCTAssertEqual(LibraryFilter(want4K: true).activeFilterCount, 1)
    var hdAnd4K = LibraryFilter(wantHD: true, want4K: true)
    hdAnd4K.minimumQuality = .uhd4K
    XCTAssertEqual(hdAnd4K.activeFilterCount, 1)
  }

  /// Undocumented, but the service accepts both and orders correctly — checked
  /// against live responses before they were offered in the UI.
  func testRatingSortsUseTheUndocumentedFields() {
    XCTAssertEqual(MediaSortOrder.kinopoiskRating.apiValue, "-kinopoisk_rating")
    XCTAssertEqual(MediaSortOrder.imdbRating.apiValue, "-imdb_rating")
  }

  func testEverySortIsOffered() {
    XCTAssertEqual(MediaSortOrder.allCases.count, 9)
  }

  // MARK: - Request building

  func testDefaultFilterOnlySendsTheSort() {
    XCTAssertEqual(params(LibraryFilter()), ["sort": "-created"])
  }

  func testFiltersMapToTheirParameters() {
    let filter = LibraryFilter(contentType: .serial,
                               sort: .views,
                               genreID: 25,
                               countryID: 10,
                               years: YearRange(from: 1990, to: 1999),
                               period: .month)

    XCTAssertEqual(params(filter, page: 3), [
      "sort": "-views",
      "type": "serial",
      "genre": "25",
      "country": "10",
      "year": "1990-1999",
      "period": "month",
      "page": "3"
    ])
  }

  /// Docs list `[actor]`; live mobile API filters on `cast=` (community-verified).
  func testPersonFilterUsesCastAndDirectorQueryKeys() {
    let actor = LibraryFilter(person: MediaPerson(name: "Крис Пратт", role: .actor))
    XCTAssertEqual(params(actor)["cast"], "Крис Пратт")
    XCTAssertNil(params(actor)["actor"])
    XCTAssertNil(params(actor)["director"])

    let director = LibraryFilter(person: MediaPerson(name: "Джеймс Ганн", role: .director))
    XCTAssertEqual(params(director)["director"], "Джеймс Ганн")
    XCTAssertNil(params(director)["cast"])

    // Display localization must not win over an explicit catalog spelling.
    let localized = LibraryFilter(person: MediaPerson(
      name: "Майки Мэдисон",
      role: .actor,
      catalogNames: ["Mikey Madison", "Майки Мэдисон"]
    ))
    XCTAssertEqual(params(localized)["cast"], "Mikey Madison")
  }

  func testPeriodIsSentServerSide() {
    XCTAssertEqual(params(LibraryFilter(period: .week))["period"], "week")
    XCTAssertNil(params(LibraryFilter())["period"])
  }

  /// "Any" must drop the parameter, not send an empty one.
  func testUnsetFiltersAreOmitted() {
    let keys = Set(params(LibraryFilter(contentType: .movie)).keys)
    XCTAssertEqual(keys, ["sort", "type"])
  }

  func testRequestTargetsTheItemsEndpoint() {
    let request = ItemsRequest(filter: LibraryFilter())
    XCTAssertEqual(request.path, "/v1/items")
    XCTAssertEqual(request.method, "GET")
  }

  /// Regression: this pointed at /v1/countries, which would have filled the genre
  /// picker with country names.
  func testGenresRequestTargetsGenres() {
    XCTAssertEqual(GenresRequest().path, "/v1/genres")
    XCTAssertNil(GenresRequest().parameters)
    XCTAssertEqual(GenresRequest(contentType: .movie).parameters?["type"] as? String, "movie")
  }

  // MARK: - Year ranges

  func testDecadesRunNewestFirstFromTheCurrentOne() {
    let decades = YearRange.decades(upTo: 2026)
    XCTAssertEqual(decades.first, YearRange(from: 2020, to: 2029))
    XCTAssertEqual(decades.last, YearRange(from: 1950, to: 1959))
    XCTAssertEqual(decades[1], YearRange(from: 2010, to: 2019))
  }

  func testYearRangeFormatsForTheAPI() {
    XCTAssertEqual(YearRange(from: 2000, to: 2009).apiValue, "2000-2009")
  }

  // MARK: - Active state

  func testDefaultFilterIsNotConsideredActive() {
    XCTAssertFalse(LibraryFilter().hasActiveFilters)
  }

  /// Sorting is always set, so changing it alone must not light up "Clear".
  func testSortAloneIsNotAnActiveFilter() {
    XCTAssertFalse(LibraryFilter(sort: .imdbRating).hasActiveFilters)
  }

  func testAnyRealFilterCountsAsActive() {
    XCTAssertTrue(LibraryFilter(contentType: .movie).hasActiveFilters)
    XCTAssertTrue(LibraryFilter(genreID: 1).hasActiveFilters)
    XCTAssertTrue(LibraryFilter(countryID: 1).hasActiveFilters)
    XCTAssertTrue(LibraryFilter(years: YearRange(from: 2000, to: 2009)).hasActiveFilters)
    XCTAssertTrue(LibraryFilter(period: .day).hasActiveFilters)
    XCTAssertTrue(LibraryFilter(want4K: true).hasActiveFilters)
    XCTAssertTrue(LibraryFilter(kinopoiskMin: 7).hasActiveFilters)
  }

  func testGenresAndCountriesOptIntoDiskCache() {
    XCTAssertEqual(GenresRequest().cachePolicy.ttl, 365 * 86_400)
    XCTAssertTrue(GenresRequest().cachePolicy.persistsToDisk)
    XCTAssertEqual(CountriesRequest().cachePolicy.ttl, 365 * 86_400)
    XCTAssertTrue(CountriesRequest().cachePolicy.persistsToDisk)
  }

  // MARK: - Genre decoding

  /// The API sends `"id": 25`; the model previously declared it `String`, so every
  /// genre response failed to decode and the picker was always empty.
  func testGenreDecodesAnIntegerID() throws {
    let json = #"{"items":[{"id":25,"type":"movie","title":"Аниме"}]}"#.data(using: .utf8)!
    let decoded = try JSONDecoder().decode(ArrayData<MediaGenre>.self, from: json)

    XCTAssertEqual(decoded.items.first?.id, 25)
    XCTAssertEqual(decoded.items.first?.genreID, "anime")
    XCTAssertEqual(decoded.items.first?.kind, .movie)
  }

  /// `/v1/genres` without a type answers every set; `docu` / `music` are not content
  /// types, and decoding them as `MediaType` failed the whole list.
  func testGenreKindsDecodeAndUnknownKindsDoNotFail() throws {
    let json = #"{"items":[{"id":93,"type":"docu","title":"IT"},{"id":30,"type":"music","title":"Blues"},{"id":1,"type":"future","title":"X"}]}"#
      .data(using: .utf8)!
    let decoded = try JSONDecoder().decode(ArrayData<MediaGenre>.self, from: json)
    XCTAssertEqual(decoded.items.map(\.kind), [.docu, .music, nil])
  }

  /// A comma list is OR on `type` / `country` (verified live 2026-09-26).
  func testMultiSelectFiltersJoinWithCommas() {
    var filter = LibraryFilter()
    filter.contentTypes = [.serial, .movie]
    filter.countryIDs = [2, 1]
    filter.finishedOnly = true
    let params = filter.serverParameters
    XCTAssertEqual(params["type"] as? String, "movie,serial")
    XCTAssertEqual(params["country"] as? String, "1,2")
    XCTAssertEqual(params["finished"] as? String, "1")
    XCTAssertTrue(filter.hasActiveFilters)
  }

  /// What the search tab keeps on disk comes back as the same filter.
  func testSavedRoundTrip() throws {
    var filter = LibraryFilter(sort: .imdbRating)
    filter.kinds = [.movies, .series]
    filter.genreIDs = [6, 2]
    filter.countryIDs = [1, 2]
    filter.finishedOnly = true
    filter.yearFrom = 1990
    filter.kinopoiskMin = 5
    filter.imdbMax = 9
    filter.minimumQuality = .fullHD1080
    let data = try JSONEncoder().encode(filter.saved)
    let restored = LibraryFilter(saved: try JSONDecoder().decode(LibraryFilter.Saved.self, from: data))
    XCTAssertEqual(restored, filter)
  }

  /// A query sends the type and nothing else.
  func testSearchSubsetKeepsOnlyKinds() {
    var filter = LibraryFilter()
    filter.kinds = [.anime]
    filter.countryIDs = [1]
    filter.kinopoiskMin = 7
    let params = filter.searchSubset.serverParameters
    XCTAssertEqual(params["genre"] as? String, "25")
    XCTAssertNil(params["country"])
    XCTAssertNil(params["conditions[]"])
  }

  func testItemsRequestSendsPageSize() {
    let params = ItemsRequest(filter: LibraryFilter(), page: 1, perPage: 20).parameters ?? [:]
    XCTAssertEqual(params["perpage"] as? String, "20")
    XCTAssertEqual(params["page"] as? String, "1")
  }
}

/// kino.pub's sections as filter kinds: type kinds OR their types; genre kinds (anime,
/// cartoons, shorts, stand-up) also own `genre` — `home_blocks` in config.json.
final class CatalogKindParameterTests: XCTestCase {

  func testTypeKindsUnionTheirTypes() {
    var filter = LibraryFilter()
    filter.kinds = [.movies, .documentaries]
    let params = filter.serverParameters
    XCTAssertEqual(params["type"] as? String, "documovie,docuserial,movie")
    XCTAssertNil(params["genre"])
  }

  func testASingleKindOmitsItsOwnGenreFromCaptions() {
    var filter = LibraryFilter()
    filter.kinds = [.documentaries]
    XCTAssertEqual(filter.captionOmittedGenreIDs, ["documentary"])
    filter.kinds = [.anime]
    XCTAssertEqual(filter.captionOmittedGenreIDs, ["anime"])
    filter.kinds = [.cartoons]
    XCTAssertEqual(filter.captionOmittedGenreIDs, ["animation"])
    filter.kinds = [.concerts]
    XCTAssertTrue(filter.captionOmittedGenreIDs.isEmpty, "a concert's caption is its tour, not a skipped genre")
    filter.kinds = [.documentaries, .movies]
    XCTAssertTrue(filter.captionOmittedGenreIDs.isEmpty)
    filter.kinds = []
    filter.genreIDs = [25]
    XCTAssertEqual(filter.captionOmittedGenreIDs, ["anime"])
    filter.genreIDs = [9]
    XCTAssertEqual(filter.captionOmittedGenreIDs, ["drama"], "a genre's own page names the next genre")
    filter.genreIDs = [25, 23]
    XCTAssertTrue(filter.captionOmittedGenreIDs.isEmpty, "two genres still need their own words")
    filter.genreIDs = [18, 51]
    XCTAssertEqual(filter.captionOmittedGenreIDs, ["history"], "films + documentaries of one genre of ours")
  }

  /// kino.pub's own words give way to genres.json: «Он и она» is our Отношения.
  func testKinopubGenresTakeOurNames() throws {
    let relationships = MediaGenre(id: 67, title: "Он и она", kind: .docu)
    XCTAssertEqual(relationships.genreID, "relationships")
    XCTAssertTrue(["Отношения", "Relationships"].contains(relationships.title), relationships.title)
    XCTAssertEqual(MediaGenre(id: 128, title: "Эксклюзив", kind: .movie).genreID, "exclusive")
    let unknown = MediaGenre(id: 99_999, title: "Новый жанр", kind: .movie)
    XCTAssertNil(unknown.genreID)
    XCTAssertEqual(unknown.title, "Новый жанр")
    let decoded = try JSONDecoder().decode(MediaGenre.self,
                                           from: Data(#"{"id": 40, "title": "Джазз", "type": "music"}"#.utf8))
    XCTAssertEqual(decoded.genreID, "music.jazz")
    XCTAssertNotEqual(decoded.title, "Джазз")
  }

  func testGenreKindsOwnTheGenreParameter() {
    var filter = LibraryFilter()
    filter.kinds = [.anime, .cartoons]
    filter.genreIDs = [9]
    let params = filter.serverParameters
    XCTAssertEqual(params["type"] as? String, "movie,serial")
    XCTAssertEqual(params["genre"] as? String, "23,25")
  }

  func testGenrePopularityPutsTheLargestFirst() {
    let sorted = GenrePopularity.sorted([MediaGenre(id: 116, title: "Водевиль", kind: .movie),
                                         MediaGenre(id: 9, title: "Драма", kind: .movie)])
    XCTAssertEqual(sorted.map(\.id), [9, 116])
    XCTAssertEqual(CountryPopularity.order.first, "США")
  }

  /// "Everywhere" is three answers: order kept, paging while any has more.
  func testMergingPages() {
    let titles = PaginatedData(items: [1, 2], pagination: Pagination(total: 1, current: 1, perpage: 20))
    let cast = PaginatedData(items: [3], pagination: Pagination(total: 6, current: 1, perpage: 20))
    let merged = PaginatedData.merging([titles, cast])
    XCTAssertEqual(merged.items, [1, 2, 3])
    XCTAssertEqual(merged.pagination.total, 6)
    XCTAssertEqual(merged.pagination.current, 1)
  }
}
