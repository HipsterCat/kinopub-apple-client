//
//  SkipTimesSourcesTests.swift
//
//  Payloads in the shapes SkipDB's docs (skipdb.tv/docs) and TheIntroDB's npm SDK 4.0.0
//  describe, 2026-11-09. Neither host is reachable from the cloud runner: the live calls
//  are checked on a device through Diagnostics.
//

import XCTest
@testable import PiraticMetadata

final class SkipTimesSourcesTests: XCTestCase {

  private let breakingBad = MediaIdentity(kinopubId: 1, imdb: "tt0903747", kinopoisk: nil,
                                          title: "Во все тяжкие", originalTitle: "Breaking Bad",
                                          year: 2008, isSeries: true)

  func testSkipDBMapsOutroToCreditsAndDropsNulls() throws {
    let body = """
    {"imdb_id": "tt0903747", "season": 1, "episode": 1, "intro_length_estimate_ms": null,
     "segments": {
       "intro": {"start_ms": 395000, "end_ms": 481000, "match": "duration", "adjusted": true,
                 "offset_ms": 0, "confidence": 0.9},
       "recap": null,
       "outro": {"start_ms": 3450000, "end_ms": 3555000, "match": "duration", "adjusted": false,
                 "offset_ms": 0, "confidence": 0.7},
       "preview": null}}
    """
    let dto = try SkipTimes.decoder.decode(SkipDBResponseDTO.self, from: Data(body.utf8))
    let segments = SkipDBSource.segments(from: dto)
    XCTAssertEqual(segments.intro, .init(startMs: 395_000, endMs: 481_000, source: .skipDB))
    XCTAssertEqual(segments.credits?.startMs, 3_450_000)
    XCTAssertNil(segments.recap)
    XCTAssertNil(segments.preview)
  }

  func testSkipDBURLSendsWholeSeconds() {
    let url = SkipDBSource.url(identity: breakingBad, season: 1, episode: 1, durationMs: 3_499_600)
    XCTAssertEqual(url?.absoluteString,
                   "https://api.skipdb.tv/api/segments?imdb_id=tt0903747&season=1&episode=1&duration=3499")
  }

  func testTheIntroDBNullEdgesAreTheStreamEdges() throws {
    let body = """
    {"tvdb_id": 81189, "type": "tv", "season": 1, "episode": 1,
     "intro": [{"start_ms": null, "end_ms": 62000}],
     "credits": [{"start_ms": 3400000, "end_ms": null, "confidence": 0.4},
                 {"start_ms": 3420000, "end_ms": null, "confidence": 0.8}]}
    """
    let dto = try SkipTimes.decoder.decode(TheIntroDBMediaDTO.self, from: Data(body.utf8))
    let segments = TheIntroDBSource.segments(from: dto)
    XCTAssertEqual(segments.intro, .init(startMs: 0, endMs: 62_000, source: .introdb))
    XCTAssertEqual(segments.credits, .init(startMs: 3_420_000, endMs: nil, source: .introdb))
  }

  func testTheIntroDBFilmTakesNoEpisodeOrRuntime() {
    let film = MediaIdentity(kinopubId: 2, imdb: "tt0133093", kinopoisk: nil, title: "Матрица",
                             originalTitle: "The Matrix", year: 1999, isSeries: false)
    let url = TheIntroDBSource.url(identity: film, season: nil, episode: nil, durationMs: 8_160_000)
    XCTAssertEqual(url?.absoluteString, "https://api.theintrodb.org/v4/media?imdb_id=tt0133093")
  }

  func testFirstSourceWinsAKindTheNextFillsTheRest() {
    var skipDB = SkipSegments()
    skipDB[.intro] = .init(startMs: 10_000, endMs: 70_000, source: .skipDB)
    var introDB = SkipSegments()
    introDB[.intro] = .init(startMs: 12_000, endMs: 71_000, source: .introdb)
    introDB[.recap] = .init(startMs: 0, endMs: 9_000, source: .introdb)
    let merged = skipDB.filling(from: introDB)
    XCTAssertEqual(merged.intro?.source, .skipDB)
    XCTAssertEqual(merged.recap?.source, .introdb)
  }

  func testSegmentsUnderASecondAreDropped() {
    var segments = SkipSegments()
    segments[.intro] = .init(startMs: 5_000, endMs: 5_400, source: .skipDB)
    XCTAssertTrue(segments.isEmpty)
  }
}

/// IntroDB, AniSkip and Anime Skip, in the shapes measured from Sasha's Mac on 2026-11-29.
final class MoreSkipTimesSourcesTests: XCTestCase {

  private let breakingBad = MediaIdentity(kinopubId: 1, imdb: "tt0903747", kinopoisk: nil,
                                          title: "Во все тяжкие", originalTitle: "Breaking Bad",
                                          year: 2008, isSeries: true)

  func testIntroDBEpisodeAndFilmURLs() {
    XCTAssertEqual(IntroDBAppSource.url(identity: breakingBad, season: 1, episode: 2)?.absoluteString,
                   "https://api.introdb.app/segments?imdb_id=tt0903747&season=1&episode=2")
    let film = MediaIdentity(kinopubId: 2, imdb: "tt0133093", kinopoisk: nil, title: "Матрица",
                             originalTitle: "The Matrix", year: 1999, isSeries: false)
    XCTAssertEqual(IntroDBAppSource.url(identity: film, season: nil, episode: nil)?.absoluteString,
                   "https://api.introdb.app/segments?imdb_id=tt0133093&is_movie=true")
  }

  func testIntroDBOutroIsCreditsAndSnapsToTheEnd() throws {
    let body = """
    {"imdb_id":"tt0903747","media_type":"tv","is_movie":false,"season":1,"episode":2,
     "intro":{"start_sec":314.5,"end_sec":331,"start_ms":314500,"end_ms":331000,"confidence":1,"submission_count":5,
              "updated_at":"2026-08-23T05:11:33.337Z"},
     "recap":null,
     "outro":{"start_sec":2843,"end_sec":2901,"start_ms":2843000,"end_ms":2901000,"confidence":1,"submission_count":1,
              "updated_at":"2026-04-14T12:21:31.428Z"},
     "post_credits":null,"no_intro":false,"no_recap":false,"no_outro":false}
    """
    let dto = try SkipTimes.decoder.decode(IntroDBAppResponseDTO.self, from: Data(body.utf8))
    let segments = IntroDBAppSource.segments(from: dto, durationMs: 2_905_000)
    XCTAssertEqual(segments.intro, .init(startMs: 314_500, endMs: 331_000, source: .introDBApp))
    XCTAssertEqual(segments.credits, .init(startMs: 2_843_000, endMs: nil, source: .introDBApp))
    XCTAssertNil(segments.recap)
  }

  func testAniSkipKeepsTheCutClosestToOurs() throws {
    let body = """
    {"found":true,"results":[
     {"interval":{"startTime":28.783,"endTime":118.783},"skipType":"op","skipId":"a","episodeLength":1500.04},
     {"interval":{"startTime":1387.996,"endTime":1500},"skipType":"ed","skipId":"b","episodeLength":1500.146},
     {"interval":{"startTime":132.773,"endTime":201.296},"skipType":"recap","skipId":"c","episodeLength":1444},
     {"interval":{"startTime":186.231,"endTime":276.231},"skipType":"mixed-op","skipId":"d","episodeLength":1439.98}],
     "message":"Successfully found skip times","statusCode":200}
    """
    let dto = try JSONDecoder().decode(AniSkipResponseDTO.self, from: Data(body.utf8))
    let segments = AniSkipSource.segments(from: dto, durationMs: 1_500_100)
    XCTAssertEqual(segments.intro, .init(startMs: 28_783, endMs: 118_783, source: .aniSkip))
    XCTAssertEqual(segments.credits, .init(startMs: 1_387_996, endMs: nil, source: .aniSkip))
    // 56 s shorter cut: another release, left out.
    XCTAssertNil(segments.recap)
  }

  func testAniSkipReadsTheWorkersCopy() throws {
    let body = """
    {"mal":5114,"episode":1,"found":true,"results":[
     {"interval":{"startTime":28.783,"endTime":118.783},"skipType":"op","skipId":"a","episodeLength":1500.04}],
     "source":{"name":"AniSkip","url":"https://aniskip.com","license":"MIT"}}
    """
    let dto = try JSONDecoder().decode(AniSkipResponseDTO.self, from: Data(body.utf8))
    XCTAssertEqual(dto.source?.name, "AniSkip")
    XCTAssertEqual(AniSkipSource.segments(from: dto, durationMs: 1_500_100).intro,
                   .init(startMs: 28_783, endMs: 118_783, source: .aniSkip))
    XCTAssertEqual(AniSkipSource.workerURL(base: URL(string: "https://api.piratic.app")!, mal: 5114, episode: 3)
      .absoluteString, "https://api.piratic.app/v1/skip/anime/5114/3")
  }

  func testAniSkipURL() {
    XCTAssertEqual(AniSkipSource.url(mal: 5114, episode: 1).absoluteString,
                   "https://api.aniskip.com/v2/skip-times/5114/1?types=op&types=ed&types=recap&types=mixed-op&types=mixed-ed&episodeLength=0")
  }

  func testAnimeSkipSectionsRunToTheNextMark() throws {
    let body = """
    {"data":{"findEpisodesByShowId":[
     {"number":null,"absoluteNumber":"1","season":"1","baseDuration":1478.727,"timestamps":[
       {"at":3.947,"type":{"name":"Canon"}},{"at":62.80,"type":{"name":"New Intro"}},
       {"at":152.78,"type":{"name":"Canon"}},{"at":249.95,"type":{"name":"Title Card"}},
       {"at":1351.56,"type":{"name":"Credits"}},{"at":1441.61,"type":{"name":"Preview"}}]},
     {"number":null,"absoluteNumber":"14","season":"1","baseDuration":1478.727,"timestamps":[
       {"at":0,"type":{"name":"Intro"}},{"at":89.52,"type":{"name":"Unknown"}}]}]}}
    """
    let dto = try JSONDecoder().decode(AnimeSkipEpisodesDTO.self, from: Data(body.utf8))
    let segments = AnimeSkipSource.segments(episodes: dto.data?.findEpisodesByShowId ?? [], episode: 1,
                                            durationMs: 1_478_000)
    XCTAssertEqual(segments.intro, .init(startMs: 62_800, endMs: 152_780, source: .animeSkip))
    XCTAssertEqual(segments.credits, .init(startMs: 1_351_560, endMs: 1_441_610, source: .animeSkip))
    XCTAssertEqual(segments.preview, .init(startMs: 1_441_610, endMs: nil, source: .animeSkip))
  }

  func testAniListSequelSkipsFilmsAndSpecials() throws {
    let body = """
    {"data":{"Media":{"id":16498,"idMal":16498,"format":"TV","relations":{"edges":[
      {"relationType":"SIDE_STORY","node":{"id":1,"idMal":18397,"format":"OVA","type":"ANIME"}},
      {"relationType":"SEQUEL","node":{"id":2,"idMal":23775,"format":"MOVIE","type":"ANIME"}},
      {"relationType":"SEQUEL","node":{"id":20958,"idMal":25777,"format":"TV","type":"ANIME"}}]}}}}
    """
    let dto = try JSONDecoder().decode(AniListMediaDTO.self, from: Data(body.utf8))
    XCTAssertEqual(dto.data?.media?.sequel, 25777)
  }

  func testAniLibriaTakesItsEpisodeWhenTheCutMatches() throws {
    let body = """
    {"episodes":[
      {"ordinal":1,"duration":1420,"opening":{"start":95,"stop":185},"ending":{"start":1330,"stop":1415}},
      {"ordinal":2,"duration":1420,"opening":{"start":null,"stop":null},"ending":{"start":1300,"stop":1390}}]}
    """
    let dto = try JSONDecoder().decode(AniLibriaEpisodesDTO.self, from: Data(body.utf8))
    let first = AniLibriaSkipSource.segments(episodes: dto.episodes ?? [], episode: 1, durationMs: 1_425_000)
    XCTAssertEqual(first.intro, .init(startMs: 95_000, endMs: 185_000, source: .aniLibria))
    // Ends within 10 s of our stream: runs to the end.
    XCTAssertEqual(first.credits, .init(startMs: 1_330_000, endMs: nil, source: .aniLibria))
    let second = AniLibriaSkipSource.segments(episodes: dto.episodes ?? [], episode: 2, durationMs: 1_425_000)
    XCTAssertNil(second.intro)
    XCTAssertEqual(second.credits, .init(startMs: 1_300_000, endMs: 1_390_000, source: .aniLibria))
    // Another cut, a minute longer: its marks would land wrong.
    XCTAssertTrue(AniLibriaSkipSource.segments(episodes: dto.episodes ?? [], episode: 1, durationMs: 1_480_000).isEmpty)
  }

  func testAniLibriaSearchHitReadsMALIdAsNumberOrString() throws {
    let body = #"[{"id":9000,"mal":{"id":"5114"}},{"id":9001,"mal":{"id":38000}},{"id":9002,"mal":null}]"#
    let hits = try JSONDecoder().decode([AniLibriaSearchHitDTO].self, from: Data(body.utf8))
    XCTAssertEqual(hits.map { $0.mal?.id }, [5114, 38000, nil])
  }

  func testMergeOrderPutsIntroDBAfterTheRuntimeMatchedOnes() {
    var introDB = SkipSegments()
    introDB[.intro] = .init(startMs: 1_000, endMs: 60_000, source: .introDBApp)
    introDB[.recap] = .init(startMs: 0, endMs: 30_000, source: .introDBApp)
    var theIntroDB = SkipSegments()
    theIntroDB[.intro] = .init(startMs: 2_000, endMs: 61_000, source: .introdb)
    let merged = MetadataService.merged([.introDBApp: introDB, .introdb: theIntroDB],
                                        order: MetadataService.skipTimesOrder)
    XCTAssertEqual(merged?.intro?.source, .introdb)
    XCTAssertEqual(merged?.recap?.source, .introDBApp)
  }
}
