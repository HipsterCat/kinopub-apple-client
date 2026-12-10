//
//  HLSLadderCapTests.swift
//
//  TVOE's Клэйфейс ladder: the 1080p rung declares less bandwidth than 720p, and the
//  peak cap must leave 1080p on top.
//

import XCTest
@testable import PiraticUI

final class HLSLadderCapTests: XCTestCase {

  private let tvoe = """
  #EXTM3U
  #EXT-X-VERSION:3
  #EXT-X-STREAM-INF:BANDWIDTH=936240,AVERAGE-BANDWIDTH=679286,RESOLUTION=864x310,CODECS="avc1.4d401e,mp4a.40.2"
  480p/index.m3u8
  #EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=1634524,BANDWIDTH=2700056,RESOLUTION=1280x458,CODECS="avc1.4d401f,mp4a.40.2"
  720p/index.m3u8
  #EXT-X-STREAM-INF:BANDWIDTH=2358272,AVERAGE-BANDWIDTH=1615978,RESOLUTION=1920x688,CODECS="avc1.640028,mp4a.40.2"
  1080p/index.m3u8
  #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=90000,RESOLUTION=1920x688,URI="iframes.m3u8"
  """

  func testParsesStreamRungsOnly() {
    XCTAssertEqual(HLSLadderCap.variants(inMaster: tvoe), [
      .init(bandwidth: 936240, width: 864, height: 310),
      .init(bandwidth: 2700056, width: 1280, height: 458),
      .init(bandwidth: 2358272, width: 1920, height: 688),
    ])
  }

  func testOutOfOrderLadderCapsAtSharpestRung() {
    let cap = HLSLadderCap.peakBitRate(for: HLSLadderCap.variants(inMaster: tvoe),
                                       maxSize: CGSize(width: 1920, height: 1080), ceiling: 8_000_000)
    XCTAssertEqual(cap, 2358273)
  }

  func testOrderedLadderKeepsCeiling() {
    let ladder: [HLSLadderCap.Variant] = [
      .init(bandwidth: 900_000, width: 854, height: 480),
      .init(bandwidth: 3_000_000, width: 1280, height: 720),
      .init(bandwidth: 6_000_000, width: 1920, height: 1080),
      .init(bandwidth: 16_000_000, width: 3840, height: 2160),
    ]
    XCTAssertNil(HLSLadderCap.peakBitRate(for: ladder, maxSize: CGSize(width: 1920, height: 1080),
                                          ceiling: 8_000_000))
  }
}
