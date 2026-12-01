import XCTest
@testable import PiraticMetadata

final class ExternalSubtitlesTests: XCTestCase {

  func testQueryNormalizesImdb() {
    XCTAssertEqual(ExternalSubtitleQuery(imdb: "111161", language: "RU").imdb, "tt0111161")
    XCTAssertEqual(ExternalSubtitleQuery(imdb: "tt0111161", language: "ru").imdbNumber, "111161")
    XCTAssertEqual(ExternalSubtitleQuery(imdb: "tt12345678", language: "ru").imdb, "tt12345678")
  }

  func testSRTBecomesWebVTT() {
    let srt = "1\r\n00:00:01,500 --> 00:00:03,000\r\n{\\an8}Привет & <font color=\"red\">мир</font>\r\n\r\n2\r\n00:01:02,000 --> 00:01:04,250\r\n<i>Second</i>\r\n"
    let vtt = SubtitleText.webVTT(from: srt)
    XCTAssertEqual(vtt, """
    WEBVTT
    X-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000

    00:00:01.500 --> 00:00:03.000
    Привет &amp; мир

    00:01:02.000 --> 00:01:04.250
    <i>Second</i>

    """)
    XCTAssertEqual(SubtitleText.lastCueEnd(srt), 64.25)
  }

  func testVTTCueSettingsAfterTab() {
    let cues = SubtitleText.parseCues("WEBVTT\n\n00:01.000 --> 00:03.000\talign:start\nHi\n")
    XCTAssertEqual(cues, [SubtitleText.Cue(start: 1, end: 3, text: "Hi")])
  }

  func testNoCuesIsNil() {
    XCTAssertNil(SubtitleText.webVTT(from: "garbage"))
    XCTAssertNil(SubtitleText.webVTT(from: "1\n9999999999999999999:00:00,000 --> 99999999999999999999:00:00,000\nx\n"))
  }

  func testWindows1251Decodes() {
    let data = "Привет".data(using: .windowsCP1251)!
    XCTAssertEqual(SubtitleText.decode(data, language: "ru"), "Привет")
    XCTAssertEqual(SubtitleText.decode(Data([0xEF, 0xBB, 0xBF]) + Data("Hi".utf8), language: "en"), "Hi")
  }

  func testReleaseEpisode() {
    XCTAssertEqual(ReleaseEpisode.matches("Show.S02E05.1080p", season: 2, episode: 5), true)
    XCTAssertEqual(ReleaseEpisode.matches("Show.S02E06.1080p", season: 2, episode: 5), false)
    XCTAssertEqual(ReleaseEpisode.matches("Show S02E04-E06", season: 2, episode: 5), true)
    XCTAssertEqual(ReleaseEpisode.matches("show 2x05 web", season: 2, episode: 5), true)
    XCTAssertNil(ReleaseEpisode.matches("Show.Season.2.Complete", season: 2, episode: 5))
  }

  func testStoredZipAndPackPick() {
    let zip = Self.storedZip([("Show.S01E01.srt", Data("a".utf8)), ("Show.S01E02.srt", Data("bb".utf8)),
                              ("readme.txt", Data("x".utf8))])
    let entries = SubtitleArchive.subtitleEntries(zip)
    XCTAssertEqual(entries.map(\.name), ["Show.S01E01.srt", "Show.S01E02.srt"])
    XCTAssertEqual(SubtitleArchive.pick(entries, season: 1, episode: 2)?.name, "Show.S01E02.srt")
    XCTAssertNil(SubtitleArchive.pick(entries, season: 1, episode: 3))
    XCTAssertEqual(SubtitleArchive.pick(entries, season: nil, episode: nil)?.name, "Show.S01E02.srt")
    let mixed = [SubtitleArchive.Entry(name: "Show.S01E01.srt", data: Data("long one".utf8)),
                 SubtitleArchive.Entry(name: "show.srt", data: Data("x".utf8))]
    XCTAssertEqual(SubtitleArchive.pick(mixed, season: 1, episode: 2)?.name, "show.srt")
  }

  func testOpenSubtitlesSearchURLAndDecoding() throws {
    let episode = ExternalSubtitleQuery(imdb: "tt0944947", season: 1, episode: 2, language: "ru")
    XCTAssertEqual(OpenSubtitlesClient.searchURL(for: episode)?.query,
                   "episode_number=2&languages=ru&parent_imdb_id=944947&season_number=1")
    let json = """
    {"data":[
      {"attributes":{"language":"ru","release":"A","hearing_impaired":false,"download_count":10,
        "files":[{"file_id":1,"file_name":"a.srt"}],"feature_details":{"season_number":1,"episode_number":2}}},
      {"attributes":{"language":"ru","release":"B","download_count":99,"machine_translated":true,
        "files":[{"file_id":2}]}},
      {"attributes":{"language":"ru","release":"C","files":[{"file_id":3}],
        "feature_details":{"season_number":1,"episode_number":3}}}
    ]}
    """
    let found = try OpenSubtitlesClient.candidates(from: Data(json.utf8), query: episode)
    XCTAssertEqual(found.map(\.handle), ["1"])
    XCTAssertTrue(found[0].isExactEpisode)
  }

  func testSubDLDecoding() throws {
    let query = ExternalSubtitleQuery(imdb: "tt0944947", season: 1, episode: 2, language: "ru")
    let json = """
    {"status":true,"subtitles":[
      {"release_name":"GoT.S01E02","language":"RU","url":"/subtitle/1-2.zip","hi":false,"episode":2,"season":1},
      {"release_name":"GoT.S01E03","language":"RU","url":"/subtitle/1-3.zip","episode":"3","season":"1"},
      {"release_name":"GoT.Season.1","language":"RU","url":"/subtitle/1-0.zip","full_season":true,"episode":1,"episode_from":1,"episode_end":10}
    ]}
    """
    let found = try SubDLClient.candidates(from: Data(json.utf8), query: query)
    XCTAssertEqual(found.map(\.handle), ["/subtitle/1-2.zip", "/subtitle/1-0.zip"])
    XCTAssertEqual(found.map(\.isExactEpisode), [true, false])
  }

  func testSubSourceDecoding() throws {
    let titles = """
    {"success":true,"data":[{"movieId":10,"type":"tvseries","season":1},{"movieId":11,"type":"tvseries","season":2}]}
    """
    XCTAssertEqual(try SubSourceClient.movieID(from: Data(titles.utf8), season: 2), 11)
    let list = """
    {"success":true,"data":[
      {"subtitleId":5,"language":"russian","releaseInfo":["Show.S02E01.WEB"],"downloads":3},
      {"subtitleId":6,"language":"russian","releaseInfo":"Show.S02E02.WEB","hearingImpaired":true}
    ]}
    """
    let query = ExternalSubtitleQuery(imdb: "tt1", season: 2, episode: 1, language: "ru")
    let found = try SubSourceClient.candidates(from: Data(list.utf8), query: query)
    XCTAssertEqual(found.map(\.handle), ["5"])
  }

  func testRankingPrefersExactThenOrder() {
    func make(_ p: ExternalSubtitleProviderID, exact: Bool, hi: Bool = false, dl: Int? = nil) -> ExternalSubtitleCandidate {
      ExternalSubtitleCandidate(provider: p, handle: "\(p)", language: "ru", release: "", hearingImpaired: hi,
                                downloads: dl, isExactEpisode: exact)
    }
    let ranked = ExternalSubtitleSources.rank(
      [make(.openSubtitles, exact: false, dl: 999), make(.subSource, exact: true), make(.subDL, exact: true, hi: true)],
      order: [.openSubtitles, .subDL, .subSource])
    XCTAssertEqual(ranked.map(\.provider), [.subSource, .subDL, .openSubtitles])
  }

  /// A zip with stored (uncompressed) entries.
  static func storedZip(_ files: [(String, Data)]) -> Data {
    var out = Data()
    var central = Data()
    func le16(_ v: Int) -> Data { withUnsafeBytes(of: UInt16(v).littleEndian) { Data($0) } }
    func le32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
    for (name, data) in files {
      let offset = out.count
      let nameData = Data(name.utf8)
      out += le32(0x04034B50) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0)
      out += le32(data.count) + le32(data.count) + le16(nameData.count) + le16(0) + nameData + data
      central += le32(0x02014B50) + le16(20) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0)
      central += le32(data.count) + le32(data.count) + le16(nameData.count) + le16(0) + le16(0)
      central += le16(0) + le16(0) + le32(0) + le32(offset) + nameData
    }
    let centralOffset = out.count
    out += central
    out += le32(0x06054B50) + le16(0) + le16(0) + le16(files.count) + le16(files.count)
    out += le32(central.count) + le32(centralOffset) + le16(0)
    return out
  }
}
