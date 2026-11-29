import XCTest
import KinoPubBackend
@testable import Piratic

@MainActor
final class BestVideoQualityFinderTests: XCTestCase {

  func testPrefersHighestResolutionHLS4() {
    let files = [
      file(quality: "480p", h: 480, hls4: "https://cdn.example/480.m3u8"),
      file(quality: "1080p", h: 1080, hls4: "https://cdn.example/1080.m3u8"),
      file(quality: "720p", h: 720, hls4: "https://cdn.example/720.m3u8"),
    ]
    XCTAssertEqual(BestVideoQualityFinder.findBestURL(for: files),
                   "https://cdn.example/1080.m3u8")
  }

  func testSkipsEmptyHLS4Rungs() {
    let files = [
      file(quality: "1080p", h: 1080, hls4: ""),
      file(quality: "720p", h: 720, hls4: "https://cdn.example/720.m3u8"),
    ]
    XCTAssertEqual(BestVideoQualityFinder.findBestURL(for: files),
                   "https://cdn.example/720.m3u8")
  }

  func testFallsBackWhenHLS4Missing() {
    let files = [
      file(quality: "720p", h: 720, hls4: "", hls2: "https://cdn.example/720-hls2.m3u8"),
    ]
    XCTAssertEqual(BestVideoQualityFinder.findBestURL(for: files),
                   "https://cdn.example/720-hls2.m3u8")
  }

  // MARK: Delivery fallbacks (scout finding #57)

  func testChainTriesTheCDNLinksAfterTheMaster() {
    let files = [
      file(quality: "1080p", h: 1080, hls4: "https://api.example/hls4/1080.m3u8",
           http: "https://cdn.example/1080.mp4", hls: "https://cdn.example/1080/master-v1a1.m3u8"),
      file(quality: "720p", h: 720, hls4: "https://api.example/hls4/720.m3u8",
           http: "https://cdn.example/720.mp4", hls: "https://cdn.example/720/master-v1a1.m3u8"),
    ]
    let chain = BestVideoQualityFinder.deliveryChain(for: files, maxHeight: nil).map(\.absoluteString)
    let primary = BestVideoQualityFinder.findBestURL(for: files)
    let rung = primary.contains("1080") ? "1080" : "720"
    XCTAssertEqual(chain, [
      primary,
      "https://cdn.example/\(rung).mp4",
      "https://cdn.example/\(rung)/master-v1a1.m3u8",
    ])
  }

  func testChainHoldsTheProgressiveRungUnderTheQualityCap() {
    let files = [
      file(quality: "1080p", h: 1080, hls4: "https://api.example/hls4/1080.m3u8",
           http: "https://cdn.example/1080.mp4"),
      file(quality: "720p", h: 720, hls4: "https://api.example/hls4/720.m3u8",
           http: "https://cdn.example/720.mp4"),
    ]
    let chain = BestVideoQualityFinder.deliveryChain(for: files, maxHeight: 720)
    XCTAssertEqual(chain.last?.absoluteString, "https://cdn.example/720.mp4")
    XCTAssertEqual(chain.count, 2)
  }

  func testChainSkipsHLS2BehindHLS4AndDropsDuplicates() {
    let files = [
      FileInfo(codec: "h264", w: 1280, h: 720, quality: "720p", qualityID: 720,
               url: URLInfo(http: "https://cdn.example/s", hls: "https://cdn.example/s",
                            hls4: "https://api.example/hls4/720.m3u8",
                            hls2: "https://api.example/hls2/720.m3u8")),
    ]
    XCTAssertEqual(BestVideoQualityFinder.deliveryChain(for: files, maxHeight: nil).map(\.absoluteString),
                   ["https://api.example/hls4/720.m3u8", "https://cdn.example/s"])
  }

  func testChainIsEmptyWithoutLinks() {
    XCTAssertEqual(BestVideoQualityFinder.deliveryChain(for: [file(quality: "720p", h: 720, hls4: "")],
                                                        maxHeight: nil), [])
  }

  func testDemotedHostGoesLast() {
    let chain = ["https://api.example/a.m3u8", "https://cdn.example/a.mp4", "https://cdn2.example/a.m3u8"]
      .compactMap(URL.init(string:))
    XCTAssertEqual(BestVideoQualityFinder.demoting(chain, hosts: ["api.example"]).map(\.host),
                   ["cdn.example", "cdn2.example", "api.example"])
    XCTAssertEqual(BestVideoQualityFinder.demoting(chain, hosts: []), chain)
  }

  func testHostHealthForgetsOnSuccessAndAfterAWhile() {
    StreamHostHealth.reset()
    defer { StreamHostHealth.reset() }
    let url = URL(string: "https://api.example/a.m3u8")
    let then = Date()
    StreamHostHealth.noteFailure(url, now: then)
    XCTAssertEqual(StreamHostHealth.recentlyFailed(now: then), ["api.example"])
    XCTAssertEqual(StreamHostHealth.recentlyFailed(now: then + StreamHostHealth.memory + 1), [])
    StreamHostHealth.noteSuccess(url)
    XCTAssertEqual(StreamHostHealth.recentlyFailed(now: then), [])
  }

  private func file(quality: String, h: Int, hls4: String, hls2: String = "",
                    http: String = "", hls: String = "") -> FileInfo {
    FileInfo(codec: "h264", w: h * 16 / 9, h: h, quality: quality, qualityID: h,
             url: URLInfo(http: http, hls: hls, hls4: hls4, hls2: hls2))
  }

  // MARK: MP4 dub titles (ProgressiveAudioNaming)

  func testMP4TitlesFollowTheAPIRowsByIndex() {
    let rows = [
      audio(lang: "rus", type: "Многоголосый", author: "LE-Production", index: 2),
      audio(lang: "rus", type: "Многоголосый", author: "Greb&Creative", index: 1),
      audio(lang: "eng", type: nil, author: nil, index: 3),
    ]
    let titles = ProgressiveAudioNaming.titles(trackLanguages: ["rus", "rus", "eng"], tracks: rows)
    XCTAssertEqual(titles?.count, 3)
    XCTAssertEqual(titles?[0], AudioTracks.kindAndStudioLabel(rows[1]))
    XCTAssertEqual(titles?[1], AudioTracks.kindAndStudioLabel(rows[0]))
    XCTAssertTrue(titles?[0]?.contains("Greb&Creative") == true)
    XCTAssertNil(titles?[2] ?? nil)
  }

  func testMP4TitlesLeaveTheAC3TwinToTheSystem() {
    let rows = [
      audio(lang: "rus", type: "Многоголосый", author: "Greb&Creative", index: 1),
      audio(lang: "rus", type: "Многоголосый", author: "Greb&Creative", index: 2, codec: "ac3"),
      audio(lang: "rus", type: "Многоголосый", author: "Greb&Creative", index: 3),
    ]
    let titles = ProgressiveAudioNaming.titles(trackLanguages: ["ru", "ru", "ru"], tracks: rows)
    let base = AudioTracks.kindAndStudioLabel(rows[0])!
    XCTAssertEqual(titles, [base, base, "\(base) ∙ 2"])
  }

  func testMP4TitlesRefuseAPairingThatDoesNotLineUp() {
    let rows = [audio(lang: "rus", type: "Дубляж", author: "X", index: 1),
                audio(lang: "eng", type: nil, author: nil, index: 2)]
    XCTAssertNil(ProgressiveAudioNaming.titles(trackLanguages: ["rus"], tracks: rows))
    XCTAssertNil(ProgressiveAudioNaming.titles(trackLanguages: ["eng", "rus"], tracks: rows))
    XCTAssertNotNil(ProgressiveAudioNaming.titles(trackLanguages: ["und", ""], tracks: rows))
  }

  private func audio(lang: String, type: String?, author: String?, index: Int,
                     codec: String = "aac") -> AudioTrackInfo {
    AudioTrackInfo(lang: lang, typeTitle: type, authorTitle: author, codec: codec, index: index)
  }
}
