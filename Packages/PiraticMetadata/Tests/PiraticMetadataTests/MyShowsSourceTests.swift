//
//  MyShowsSourceTests.swift
//
//  Payload in the shape `shows.GetByExternalId {id: 903747, source: "imdb"}` answered
//  for Breaking Bad (Sasha's probe, 2026-11-09), trimmed.
//

import XCTest
@testable import PiraticMetadata

final class MyShowsSourceTests: XCTestCase {

  private let show = """
  {"id": 187, "title": "Во все тяжкие", "titleOriginal": "Breaking Bad", "status": "Canceled/Ended",
   "rating": 4.58, "voted": 151923, "imdbId": 903747, "imdbRating": 9.5, "imdbVoted": 2702569,
   "kinopoiskId": 404900, "kinopoiskRating": 8.923, "kinopoiskVoted": 901619,
   "watching": 317914, "watchingTotal": 1043665, "runtime": 47}
  """

  func testShowMapsScoreAudienceAndIMDb() throws {
    let dto = try JSONDecoder().decode(MyShowsShowDTO.self, from: Data(show.utf8))
    var meta = TitleMetadata()
    MyShowsSource.apply(dto, to: &meta)
    XCTAssertEqual(meta.externalRatings.map(\.kind), [.myShows])
    XCTAssertEqual(meta.externalRatings.first?.value, 4.58)
    XCTAssertEqual(meta.externalRatings.first?.score10, 9.16)
    XCTAssertEqual(meta.externalRatings.first?.votes, 151_923)
    XCTAssertEqual(meta.externalRatings.first?.url?.absoluteString, "https://myshows.me/view/187/")
    XCTAssertEqual(meta.relayedIMDbRating, 9.5)
    XCTAssertEqual(meta.relayedIMDbVotes, 2_702_569)
    XCTAssertEqual(meta.myShowsStats, MyShowsStats(watching: 317_914, watchingTotal: 1_043_665))
    XCTAssertEqual(meta.kinopoiskID, 404_900)
    XCTAssertEqual(meta.externalLinks.map(\.site), [.myShows])
  }

  func testUnratedShowAddsNoScore() throws {
    let dto = try JSONDecoder().decode(MyShowsShowDTO.self, from: Data(#"{"id": 5, "rating": 0, "voted": 0}"#.utf8))
    var meta = TitleMetadata()
    MyShowsSource.apply(dto, to: &meta)
    XCTAssertTrue(meta.externalRatings.isEmpty)
    XCTAssertNil(meta.myShowsStats)
    XCTAssertNil(meta.relayedIMDbVotes)
  }

  func testIMDbNumber() {
    XCTAssertEqual(MyShowsSource.imdbNumber("tt0903747"), 903_747)
    XCTAssertNil(MyShowsSource.imdbNumber("903747"))
    XCTAssertNil(MyShowsSource.imdbNumber("tt"))
  }

  func testCommentEntitiesDecodeNumericAndTwiceEscaped() {
    XCTAssertEqual(MyShowsSource.decodeEntities("Напомнило &#34;Члены совета&#34;, да"),
                   "Напомнило \"Члены совета\", да")
    XCTAssertEqual(MyShowsSource.decodeEntities("&amp;#34;Ой&amp;#34; &#x27;x&#x27;"), "\"Ой\" 'x'")
    XCTAssertEqual(MyShowsSource.decodeEntities("a<br/>b &laquo;c&raquo; &unknown; R&D"), "a\nb «c» &unknown; R&D")
  }

  /// v3 `shows.SeasonRatings {showId: 61524}` (The Boys, 2026-12-01), trimmed.
  func testSeasonRatingsGoUnderTheirSeason() throws {
    let json = #"""
    {"totalRating": 4.513, "totalVotes": 209250, "seasons": [
      {"seasonNumber": 0, "rating": 4.1, "votes": 10, "episodesCount": 1, "episodes": []},
      {"seasonNumber": 1, "rating": 4.651, "votes": 51249, "episodesCount": 8, "episodes": []},
      {"seasonNumber": 5, "rating": 4.203, "votes": 29025, "episodesCount": 8, "episodes": []},
      {"seasonNumber": 6, "rating": 0, "votes": 0, "episodesCount": 0, "episodes": []}]}
    """#
    let dto = try JSONDecoder().decode(MyShowsSeasonRatingsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    MyShowsSource.apply(dto, showID: 61524, to: &meta)
    XCTAssertEqual(meta.seasonRatings[5]?.first?.kind, .myShows)
    XCTAssertEqual(meta.seasonRatings[5]?.first?.votes, 29_025)
    XCTAssertEqual(meta.seasonRatings[5]?.first?.score10 ?? 0, 8.406, accuracy: 0.001)
    XCTAssertEqual(meta.seasonRatings[1]?.first?.value, 4.651)
    XCTAssertNil(meta.seasonRatings[0])
    XCTAssertNil(meta.seasonRatings[6])
  }

  func testIMDbSeasonIsTheEpisodesWeightedByVotes() throws {
    let json = #"[{"number": 1, "imdb_value": 9.0, "imdb_votes": 300, "season_finale": 0}, {"number": 2, "imdb_value": 8, "imdb_votes": 100, "season_finale": 1},"#
      + #" {"number": 3, "imdb_value": null, "imdb_votes": null}]"#
    let episodes = try JSONDecoder().decode([TitleCardEpisode].self, from: Data(json.utf8))
    let (rating, votes) = TitleCardSource.imdbByEpisodes(episodes)
    XCTAssertEqual(rating, 8.8)
    XCTAssertEqual(votes, 400)
    XCTAssertEqual(episodes.map { $0.seasonFinale?.value }, [false, true, nil])
    XCTAssertTrue(TitleCardSource.imdbByEpisodes([]) == (nil, nil))
  }
}
