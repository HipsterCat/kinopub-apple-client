//
//  FilmixClientTests.swift
//
//  Filmix's `post` answers as they came on 2026-12-08 (Рождество в Мус-Лейк 188350,
//  Во все тяжкие 7880), tokens shortened.
//

import XCTest
@testable import PiraticMetadata

final class FilmixClientTests: XCTestCase {
  func testFilmVoicesAndQualities() throws {
    let json = #"""
    {"id":188350,"post_url":"https://filmix.fm/filmi/semejnye/188350-rozhdestvo-v-mus-leyk-2026.html",
     "player_links":{"movie":[{"link":"https://nl215.werkecdn.me/s/TOKEN/UHD_1212/Christmas.At.Moose.Lake.2026.P.WEB-DL.1O8Op_[,,1080,720,480,].mp4","translation":"MVO [1080, ru, Синема УС, AD]","wd":null}],"playlist":[],"trailer":[]}}
    """#
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    let post = FilmixClient.parsePost(object, id: 188350)
    XCTAssertEqual(post.pageURL?.host, "filmix.fm")
    let file = try XCTUnwrap(post.movie.first)
    XCTAssertEqual(file.qualities, [1080, 720, 480])
    XCTAssertEqual(file.best(upTo: FilmixClient.guestQuality), 480)
    XCTAssertEqual(file.best(upTo: FilmixClient.accountQuality), 720)
    XCTAssertEqual(file.url(quality: 480)?.absoluteString,
                   "https://nl215.werkecdn.me/s/TOKEN/UHD_1212/Christmas.At.Moose.Lake.2026.P.WEB-DL.1O8Op_480.mp4")
    XCTAssertEqual(file.displayName, "Синема УС (MVO)")
    XCTAssertTrue(post.episodes.isEmpty)
  }

  func testBlockedFilmIsEmpty() throws {
    let json = #"{"player_links":{"movie":[{"link":"https://x/s/T/abuse_[,,,,480,].mp4","translation":"Заблокировано правообладателем!"}],"playlist":[]}}"#
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    let post = FilmixClient.parsePost(object, id: 1)
    XCTAssertTrue(post.isEmpty)
    XCTAssertTrue(post.blocked)
  }

  func testSeriesEpisodesBySeasonAndVoice() throws {
    let json = #"""
    {"player_links":{"movie":[],"playlist":{
      "1":{"Дубляж [1080, Rus]":{"1":{"link":"https://nl104.cdnsqu.com/s/T/breaking.bad.2008.dub.rus-nf20/s01e01_%s.mp4?vs4-origin","qualities":[1080,480,720]}},
           "MVO [1080, Ukr, AMC]":[{"link":"https://nl104.cdnsqu.com/s/T/bb.ukr/s01e01_%s.mp4","qualities":[480,720]}]},
      "-1":{"LostFilm":{"3":{"link":"https://h/s/T/x_%s.mp4","qualities":[480]}}}
    }}}
    """#
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    let post = FilmixClient.parsePost(object, id: 7880)
    let files = post.files(season: 1, episode: 1)
    XCTAssertEqual(files.count, 2)
    let dub = try XCTUnwrap(files.first { $0.translation.hasPrefix("Дубляж") })
    XCTAssertEqual(dub.qualities, [1080, 720, 480])
    XCTAssertEqual(dub.url(quality: 720)?.absoluteString,
                   "https://nl104.cdnsqu.com/s/T/breaking.bad.2008.dub.rus-nf20/s01e01_720.mp4?vs4-origin")
    XCTAssertEqual(dub.displayName, "Дубляж")
    XCTAssertTrue(try XCTUnwrap(files.first { $0.translation.contains("Ukr") }).isUkrainian)
    // Season "-1" is numbered as season 1.
    XCTAssertEqual(post.files(season: 1, episode: 3).first?.translation, "LostFilm")
  }

  func testProfileEmptyMeansNotLinked() {
    XCTAssertNil(FilmixProfile([:]))
    let profile = FilmixProfile(["user_data": ["login": "sasha", "is_pro": 1]])
    XCTAssertEqual(profile?.login, "sasha")
    XCTAssertEqual(profile?.qualityLimit, FilmixClient.proQuality)
  }
}
