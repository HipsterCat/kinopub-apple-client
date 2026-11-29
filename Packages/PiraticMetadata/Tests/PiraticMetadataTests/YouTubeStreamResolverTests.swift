import XCTest
@testable import PiraticMetadata

/// The YouTube resolver's pure parts: the player answer and the master filter.
final class YouTubeStreamResolverTests: XCTestCase {

  private let base = URL(string: "https://manifest.googlevideo.com/api/manifest/hls_variant/id/x/file/index.m3u8")!

  private let master = """
  #EXTM3U
  #EXT-X-INDEPENDENT-SEGMENTS
  #EXT-X-MEDIA:URI="audio/234/index.m3u8",TYPE=AUDIO,GROUP-ID="234",NAME="Default",DEFAULT=YES,AUTOSELECT=YES
  #EXT-X-STREAM-INF:BANDWIDTH=4500000,CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1920x1080,AUDIO="234"
  https://manifest.googlevideo.com/v/137/index.m3u8
  #EXT-X-STREAM-INF:BANDWIDTH=9000000,CODECS="vp09.00.51.08,mp4a.40.2",RESOLUTION=3840x2160,AUDIO="234"
  https://manifest.googlevideo.com/v/313/index.m3u8
  #EXT-X-STREAM-INF:BANDWIDTH=12000000,CODECS="avc1.640033,mp4a.40.2",RESOLUTION=2560x1440,AUDIO="234"
  https://manifest.googlevideo.com/v/400/index.m3u8
  #EXT-X-STREAM-INF:BANDWIDTH=1200000,CODECS="avc1.4d401f,mp4a.40.2",RESOLUTION=854x480,AUDIO="234"
  v/135/index.m3u8
  """

  func testKeepsH264UpTo1080pAndAudio() {
    let out = YouTubeHLSMaster.filtered(master, baseURL: base)
    XCTAssertTrue(out.contains("/v/137/"))
    XCTAssertFalse(out.contains("/v/313/"), "VP9 dropped")
    XCTAssertFalse(out.contains("/v/400/"), "over 1080p dropped")
    XCTAssertTrue(out.contains("https://manifest.googlevideo.com/api/manifest/hls_variant/id/x/file/v/135/index.m3u8"),
                  "relative variant made absolute")
    XCTAssertTrue(out.contains("URI=\"https://manifest.googlevideo.com/api/manifest/hls_variant/id/x/file/audio/234/index.m3u8\""),
                  "audio rendition kept and made absolute")
    XCTAssertEqual(out.components(separatedBy: "#EXT-X-STREAM-INF:").count - 1, 2)
  }

  func testNoH264LeavesNoVariants() {
    let vp9Only = """
    #EXTM3U
    #EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="vp09.00.40.08",RESOLUTION=1920x1080
    a.m3u8
    """
    XCTAssertFalse(YouTubeHLSMaster.hasVariants(YouTubeHLSMaster.filtered(vp9Only, baseURL: base)))
  }

  func testParsesHLSAndExpiry() throws {
    let json: [String: Any] = [
      "playabilityStatus": ["status": "OK"],
      "streamingData": ["hlsManifestUrl": "https://manifest.googlevideo.com/m.m3u8",
                        "expiresInSeconds": "21540"]
    ]
    let stream = try YouTubeStreamResolver.parse(json, videoID: "abc", client: .visionOS).get()
    XCTAssertEqual(stream.masterURL.host, "manifest.googlevideo.com")
    XCTAssertEqual(stream.client, "VISIONOS")
    XCTAssertGreaterThan(stream.expiresAt.timeIntervalSinceNow, 21_000)
  }

  func testUnplayableCarriesReason() {
    let json: [String: Any] = ["playabilityStatus": ["status": "LOGIN_REQUIRED", "reason": "Sign in"]]
    guard case .failure(.unplayable(let reason)) = YouTubeStreamResolver.parse(json, videoID: "a", client: .iOS) else {
      return XCTFail("expected unplayable")
    }
    XCTAssertEqual(reason, "LOGIN_REQUIRED: Sign in")
  }

  func testOKWithoutHLSIsNoStream() {
    let json: [String: Any] = ["playabilityStatus": ["status": "OK"], "streamingData": ["formats": []]]
    guard case .failure(.noStream) = YouTubeStreamResolver.parse(json, videoID: "a", client: .iOS) else {
      return XCTFail("expected noStream")
    }
  }

  func testVisitorDataFromWatchPage() {
    let html = #"…ytcfg.set({"INNERTUBE_API_KEY":"k","VISITOR_DATA":"Cgt4eXo%3D","X":1})…"#
    XCTAssertEqual(YouTubeStreamResolver.visitorData(in: html), "Cgt4eXo%3D")
  }
}
