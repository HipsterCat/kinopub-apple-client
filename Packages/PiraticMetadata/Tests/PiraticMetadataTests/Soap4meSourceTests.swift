//
//  Soap4meSourceTests.swift
//
//  The worker's answer (`workers/tmdb-proxy/src/soap4me.js`, `compactTitle` /
//  `compactEpisodes`), shaped as soap4.me answered for House M.D. on 2026-11-29.
//

import XCTest
@testable import PiraticMetadata

final class Soap4meSourceTests: XCTestCase {
  func testWorkerAnswerBecomesScoreReviewsAndID() throws {
    let json = #"""
    {"sid": 1, "url": "https://soap4.me/soap/House_M.D./", "title": "House M.D.", "titleRu": "Доктор Хаус",
     "year": 2004, "status": "ended", "ids": {"imdb": "tt0412142", "kp": 178710, "tvdb": 73255, "tvmaze": 118},
     "rating": {"soap": 9.4, "soapVotes": 424, "imdb": 8.7, "imdbVotes": 560444, "kp": 8.791, "kpVotes": 535830},
     "likes": 9404, "reviewsCount": 2,
     "reviews": [
       {"id": 8, "text": "Лучший сериал.", "date": "2020-09-13T12:26:40.000Z", "likes": 5, "dislikes": 1, "user": "b"},
       {"id": 7, "text": "Great.", "date": null, "likes": 0, "dislikes": 0, "user": null}
     ]}
    """#
    let dto = try JSONDecoder().decode(Soap4meTitleDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    Soap4meSource.apply(dto, to: &meta)
    XCTAssertEqual(meta.soap4meID, 1)
    let score = try XCTUnwrap(meta.externalRatings.first)
    XCTAssertEqual(score.kind, .soap4me)
    XCTAssertEqual(score.score10, 9.4)
    XCTAssertEqual(score.votes, 424)
    XCTAssertEqual(score.url?.absoluteString, "https://soap4.me/soap/House_M.D./")
    XCTAssertEqual(meta.reviews.count, 2)
    XCTAssertEqual(meta.reviews[0].source, .soap4me)
    XCTAssertEqual(meta.reviews[0].language, "ru")
    XCTAssertEqual(meta.reviews[0].helpfulVotes, 5)
    XCTAssertEqual(meta.reviews[0].unhelpfulVotes, 1)
    XCTAssertNotNil(meta.reviews[0].postedAt)
    XCTAssertEqual(meta.reviews[1].author, "soap4.me")
  }

  func testNoScoreNoTile() throws {
    let json = #"{"sid": 2070, "rating": {"soap": null, "soapVotes": 0}, "reviews": []}"#
    let dto = try JSONDecoder().decode(Soap4meTitleDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    Soap4meSource.apply(dto, to: &meta)
    XCTAssertTrue(meta.externalRatings.isEmpty)
    XCTAssertEqual(meta.soap4meID, 2070)
  }

  func testEpisodesDecode() throws {
    let json = #"""
    {"sid": 1, "episodes": [
      {"season": 1, "episode": 1, "title": "Pilot", "titleRu": "Пилот", "spoiler": null, "airDate": "2004-11-16",
       "rating": 9.44, "votes": 120, "still": "https://covers.soap4uand.me/x.jpg"},
      {"season": 1, "episode": 2, "title": "Paternity", "rating": null, "votes": null}
    ]}
    """#
    let list = try JSONDecoder().decode(Soap4meEpisodesDTO.self, from: Data(json.utf8))
    XCTAssertEqual(list.episodes.count, 2)
    XCTAssertEqual(list.episodes[0].rating, 9.44)
    XCTAssertNil(list.episodes[1].rating)
  }

  func testCommentsBecomeReviewsBestFirstRepliesCounted() throws {
    let json = #"""
    {"sid": 1, "season": 1, "episode": 1, "comments": [
      {"id": 1349, "parent": null, "date": "2017-07-16T16:06:45.000Z", "text": "Пишет что файл не найден", "rating": -2, "user": "el_brujo"},
      {"id": 1350, "parent": 1349, "date": null, "text": "Уже есть", "rating": 0, "user": "x"},
      {"id": 1400, "parent": null, "date": null, "text": "Отличная серия", "rating": 5, "user": "y"}
    ]}
    """#
    let dto = try JSONDecoder().decode(Soap4meCommentsDTO.self, from: Data(json.utf8))
    let reviews = Soap4meSource.reviews(dto.comments)
    XCTAssertEqual(reviews.map(\.body), ["Отличная серия", "Пишет что файл не найден"])
    XCTAssertEqual(reviews[1].unhelpfulVotes, 2)
    XCTAssertEqual(reviews[1].replyCount, 1)
    XCTAssertEqual(reviews[0].source, .soap4me)
  }

  func testPlayAnswerBecomesPlayback() throws {
    let json = #"""
    {"sid": 1, "season": 1, "episode": 1, "eid": 150983, "stream": "https://storage.soap4youand.me/x/150983/y/",
     "files": [{"eid": 150983, "quality": 4, "qualityName": "4K", "translate": 4, "translateKind": "voice"}],
     "subtitles": [], "startFrom": 0, "title": "Пилот"}
    """#
    let dto = try JSONDecoder().decode(Soap4mePlayDTO.self, from: Data(json.utf8))
    let playback = try XCTUnwrap(Soap4meSource.playback(dto))
    XCTAssertEqual(playback.eid, 150983)
    XCTAssertEqual(playback.streamURL.host, "storage.soap4youand.me")
    XCTAssertEqual(playback.files.first?.qualityName, "4K")
    XCTAssertEqual(playback.title, "Пилот")
    let empty = try JSONDecoder().decode(Soap4mePlayDTO.self, from: Data(#"{"sid": 1, "season": 1, "episode": 1, "files": [], "stream": null}"#.utf8))
    XCTAssertNil(Soap4meSource.playback(empty))
  }

  func testPickFollowsRememberedVoiceAndQuality() {
    let files = [
      Soap4mePlayback.File(eid: 1, quality: 4, qualityName: "4K", translate: 4),
      Soap4mePlayback.File(eid: 2, quality: 3, qualityName: "Full HD", translate: 4),
      Soap4mePlayback.File(eid: 3, quality: 3, qualityName: "Full HD", translate: 3),
    ]
    XCTAssertEqual(Soap4meSource.pick(files, translate: nil, quality: nil)?.eid, 1)
    XCTAssertEqual(Soap4meSource.pick(files, translate: 3, quality: nil)?.eid, 3)
    XCTAssertEqual(Soap4meSource.pick(files, translate: 4, quality: 3)?.eid, 2)
    XCTAssertEqual(Soap4meSource.pick(files, translate: 1, quality: 1)?.eid, 1)
  }

  func testProgressKeyRoundTrip() throws {
    let key = Soap4meSource.progressKey(sid: 1, season: 2, episode: 3, eid: 150983)
    let ref = try XCTUnwrap(Soap4meSource.parseProgressKey(key))
    XCTAssertEqual([ref.sid, ref.season, ref.episode, ref.eid], [1, 2, 3, 150983])
    XCTAssertNil(Soap4meSource.parseProgressKey("youtube/x"))
  }

  func testMovieProgressKeyRoundTrip() {
    XCTAssertEqual(Soap4meSource.parseMovieProgressKey(Soap4meSource.movieProgressKey(id: 77)), 77)
    XCTAssertNil(Soap4meSource.parseMovieProgressKey("soap4me/1/1/1/1"))
    XCTAssertNil(Soap4meSource.parseProgressKey(Soap4meSource.movieProgressKey(id: 77)))
  }
}
