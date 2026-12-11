//
//  LampacClientTests.swift
//
//  Lampac's `rjson` answers, shaped as its templates write them
//  (lampac-nextgen/lampac 98ea4bd, Shared/Models/Templates). Replace with answers from the
//  viewer's real server once it runs.
//

import XCTest
@testable import PiraticMetadata

final class LampacClientTests: XCTestCase {
  let server = LampacServer(baseURL: URL(string: "https://lampac.example:9118")!, uid: "sasha")

  private func object(_ json: String) throws -> Any {
    try JSONSerialization.jsonObject(with: Data(json.utf8))
  }

  func testEventsListBalancers() throws {
    let json = #"""
    [{"name":"Rezka","url":"https://lampac.example:9118/lite/rezka?kinopoisk_id=1&serial=0","balanser":"rezka"},
     {"name":"Collaps","url":"/lite/collaps?kinopoisk_id=1","balanser":"collaps"},
     {"name":"Kodik","url":"/lite/kodik?kinopoisk_id=1","balanser":"kodik","show":false},
     {"name":"Rezka","url":"https://lampac.example:9118/lite/rezka?kinopoisk_id=1&serial=0","balanser":"rezka"}]
    """#
    let rows = LampacClient.parseBalancers(try object(json), server: server)
    XCTAssertEqual(rows.map(\.id), ["rezka", "collaps"])
    XCTAssertEqual(rows[1].url.absoluteString, "https://lampac.example:9118/lite/collaps?kinopoisk_id=1")
  }

  /// Lampac lists bare pages (seen on Sasha's server, «Раскопки»): the title's items go on.
  func testBareBalancerGetsTheTitleQuery() throws {
    let json = #"[{"name":"Phantom","url":"http://lampac.example:9118/lite/phantom","balanser":"phantom"},{"name":"Filmix","url":"http://lampac.example:9118/lite/filmix?kinopoisk_id=7","balanser":"filmix"}]"#
    let query = LampacQuery(kinopoiskID: 13796692, imdbID: "tt36843594", title: "Раскопки", originalTitle: "Dig",
                            year: 2026, isSeries: true)
    let rows = LampacClient.parseBalancers(try object(json), server: server, query: query.queryItems)
    let items = URLComponents(url: rows[0].url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertEqual(items.first { $0.name == "kinopoisk_id" }?.value, "13796692")
    XCTAssertEqual(items.first { $0.name == "serial" }?.value, "1")
    XCTAssertEqual(items.first { $0.name == "title" }?.value, "Раскопки")
    let kept = URLComponents(url: rows[1].url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertEqual(kept.filter { $0.name == "kinopoisk_id" }.map(\.value), ["7"])
  }

  func testPageURLCarriesRJSONAndUID() {
    let url = server.page(URL(string: "https://lampac.example:9118/lite/kodik?kinopoisk_id=5&rjson=False")!)
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertEqual(items.filter { $0.name == "rjson" }.map(\.value), ["true"])
    XCTAssertEqual(items.first { $0.name == "uid" }?.value, "sasha")
  }

  func testUIDStaysOnOwnServer() {
    let url = server.page(URL(string: "https://elsewhere.example/lite/x?a=1")!)
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertNil(items.first { $0.name == "uid" })
  }

  func testMovieWithVoicesAndQualities() throws {
    let json = #"""
    {"type":"movie",
     "voice":[{"method":"link","url":"/lite/rezka?t=1","active":true,"name":"Дубляж"},
              {"method":"link","url":"/lite/rezka?t=2","active":false,"name":"HDrezka Studio"}],
     "data":[{"method":"play","url":"https://cdn.example/720.m3u8",
              "quality":{"720p":"https://cdn.example/720.m3u8","1080p":"https://cdn.example/1080.m3u8","480p":"https://cdn.example/480.m3u8"},
              "subtitles":[{"label":"Русские","url":"https://cdn.example/ru.vtt"}],
              "translate":"Дубляж","maxquality":"1080p","title":"Дюна (Дубляж)"}]}
    """#
    guard case let .movie(voices, files) = LampacClient.parsePage(try object(json), server: server) else {
      return XCTFail("not a movie")
    }
    XCTAssertEqual(voices.map(\.name), ["Дубляж", "HDrezka Studio"])
    XCTAssertTrue(voices[0].active)
    let file = try XCTUnwrap(files.first)
    XCTAssertEqual(file.qualities.map(\.label), ["1080p", "720p", "480p"])
    XCTAssertEqual(file.bestURL.absoluteString, "https://cdn.example/1080.m3u8")
    XCTAssertEqual(file.subtitles.first?.label, "Русские")
    XCTAssertEqual(file.label, "Дубляж")
  }

  func testSeasonsThenEpisodes() throws {
    let seasons = #"{"type":"season","maxquality":"1080p","data":[{"method":"link","id":1,"url":"/lite/collaps?s=1","name":"1 сезон"},{"method":"link","id":2,"url":"/lite/collaps?s=2","name":"2 сезон"}]}"#
    guard case let .seasons(_, rows) = LampacClient.parsePage(try object(seasons), server: server) else {
      return XCTFail("not seasons")
    }
    XCTAssertEqual(rows.map(\.number), [1, 2])

    let episodes = #"""
    {"type":"episode","voice":[],"data":[
      {"method":"call","url":"/lite/kodik/video?link=abc&episode=1","s":1,"e":1,"name":"1 серия","title":"Фрирен"},
      {"method":"play","url":"https://cdn.example/s1e2.m3u8","s":"1","e":"2","name":"2 серия","headers":{"Referer":"https://kodik.example/"}}]}
    """#
    guard case let .episodes(_, files) = LampacClient.parsePage(try object(episodes), server: server) else {
      return XCTFail("not episodes")
    }
    XCTAssertEqual(files.map(\.episode), [1, 2])
    XCTAssertEqual(files[0].method, .call)
    XCTAssertEqual(files[1].season, 1)
    XCTAssertEqual(files[1].headers["Referer"], "https://kodik.example/")
  }

  /// As Sasha's server answered 2026-12-11 (Лучше звоните Солу via phantom), tokens shortened.
  func testRealEpisodeAnswer() throws {
    let json = #"""
    {"type":"episode","voice":[{"method":"link","url":"http://lampac.example:9118/lite/phantom?rjson=True&s=1&t=34","active":true,"name":"LostFilm"},{"method":"link","url":"http://lampac.example:9118/lite/phantom?rjson=True&s=1&t=69","active":false,"name":"Кубик в Кубе"}],
     "data":[{"method":"call","url":"http://lampac.example:9118/lite/phantom/video?id_file=172270&token_movie=T","stream":"http://lampac.example:9118/lite/phantom/video.m3u8?id_file=172270&token_movie=T","s":1,"e":1,"details":"LostFilm","name":"1 серия","title":"Лучше звоните Солу (1 серия)"}]}
    """#
    let server = LampacServer(baseURL: URL(string: "http://lampac.example:9118")!, uid: "sasha")
    guard case let .episodes(voices, files) = LampacClient.parsePage(try object(json), server: server) else {
      return XCTFail("not episodes")
    }
    XCTAssertEqual(voices.first?.name, "LostFilm")
    let file = try XCTUnwrap(files.first)
    XCTAssertEqual(file.method, .call)
    XCTAssertEqual(file.stream?.path, "/lite/phantom/video.m3u8")
    let play = server.playable(try XCTUnwrap(file.stream))
    XCTAssertTrue(play.absoluteString.hasSuffix("&uid=sasha"))
    XCTAssertEqual(server.playable(URL(string: "https://cdn.example/a.m3u8")!).absoluteString, "https://cdn.example/a.m3u8")
    let page = server.page(voices[1].url)
    XCTAssertEqual(URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "rjson" }.count, 1)
  }

  func testSimilarAndEmpty() throws {
    let similar = #"{"type":"similar","data":[{"method":"link","url":"/lite/rezka?href=x","similar":true,"year":1997,"details":"Россия","title":"Брат"}]}"#
    guard case let .similar(rows) = LampacClient.parsePage(try object(similar), server: server) else {
      return XCTFail("not similar")
    }
    XCTAssertEqual(rows.first?.number, 1997)
    XCTAssertEqual(LampacClient.parsePage(try object("{}"), server: server), .empty)
  }

  func testQueryItems() {
    let query = LampacQuery(kinopoiskID: 409424, imdbID: "tt1160419", title: "Дюна", originalTitle: "Dune",
                            year: 2021, isSeries: false)
    let names = query.queryItems.map(\.name)
    XCTAssertEqual(names, ["kinopoisk_id", "imdb_id", "title", "original_title", "year", "serial"])
  }

  /// Real answers for «Дюна» 2021: VK's four videos are the film, Rutube's three are not.
  func testTitleMatchKeepsTheFilmOnly() {
    let titles = ["Дюна", "Dune"]
    for name in ["2160p_Дюна_фильм_2021_4K_UHD.mp4", "Дюна 1 часть (2021)", "Дюна/Dune (2021)", "Дюна(часть1)2021"] {
      XCTAssertTrue(LampacTitleMatch.matches(name, titles: titles, year: 2021), name)
    }
    for name in ["Золотая дюна (фильм, 2021)",
                 "[КиноПозор] ДЮНА 2021 — Анализ сюжета. Часть 1",
                 "Дюна 2021. Визуал. Звук. Персонажи. Часть 2",
                 "Дюна: Часть вторая (2024)"] {
      XCTAssertFalse(LampacTitleMatch.matches(name, titles: titles, year: 2021), name)
    }
  }
}
