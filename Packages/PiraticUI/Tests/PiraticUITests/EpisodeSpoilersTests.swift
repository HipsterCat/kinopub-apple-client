import Nuke
import XCTest
@testable import PiraticUI

final class EpisodeSpoilersTests: XCTestCase {
  func testMarkRoundTripsAndIsIdempotent() {
    let plain = "https://api.piratic.app/img/thumbnail/by/kinopub/1?s=1&e=2&w=600"
    let marked = EpisodeSpoilers.blurred(plain)
    XCTAssertEqual(EpisodeSpoilers.blurred(marked), marked)
    let (url, blurred) = EpisodeSpoilers.unmarked(URL(string: marked)!)
    XCTAssertTrue(blurred)
    XCTAssertEqual(url.absoluteString, plain)
    XCTAssertFalse(EpisodeSpoilers.unmarked(URL(string: plain)!).blurred)
    XCTAssertEqual(EpisodeSpoilers.blurred(""), "")
  }

  func testMarkedStillDecodesBlurredFromTheSameFile() {
    let plain = URL(string: "https://image.tmdb.org/t/p/w780/a.jpg")!
    let request = ArtworkPipeline.request(EpisodeSpoilers.blurred(plain), size: CGSize(width: 300, height: 169))
    XCTAssertEqual(request.url?.fragment, nil)
    XCTAssertTrue(request.processors.contains { $0 is ImageProcessors.GaussianBlur })
    let clear = ArtworkPipeline.request(plain, size: CGSize(width: 300, height: 169))
    XCTAssertFalse(clear.processors.contains { $0 is ImageProcessors.GaussianBlur })
  }
}
