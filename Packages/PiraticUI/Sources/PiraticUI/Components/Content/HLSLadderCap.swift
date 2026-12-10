//
//  HLSLadderCap.swift
//  PiraticUI
//
//  A trailer ladder whose sharpest rung declares less bandwidth than a softer one. TVOE's
//  «Клэйфейс» (2026-12-10): 1920×688 at BANDWIDTH 2 358 272, 1280×458 at 2 700 056.
//  AVPlayer ranks rungs by BANDWIDTH, so it touched 1080p for a second and settled on
//  720p for good, with ~30 Mbit/s to spare (measured on Sasha's Mac); a 2.79:1 picture
//  filling the banner blew those 458 rows up almost four times («зуевое качество», Sasha).
//  The peak bit rate is capped at the sharpest rung's own, so no softer rung that costs
//  more is left above it.
//

import AVFoundation
import Foundation

public enum HLSLadderCap {

  public struct Variant: Equatable, Sendable {
    public var bandwidth: Double
    public var width: Int
    public var height: Int
  }

  /// The `#EXT-X-STREAM-INF` rungs of a master playlist (I-frame rungs are not played).
  public static func variants(inMaster text: String) -> [Variant] {
    text.split(whereSeparator: \.isNewline).compactMap { line -> Variant? in
      guard line.hasPrefix("#EXT-X-STREAM-INF:") else { return nil }
      let attributes = line.dropFirst("#EXT-X-STREAM-INF:".count)
      // `BANDWIDTH=` must not match inside `AVERAGE-BANDWIDTH=`: only at the start or
      // after a comma. (Quoted values such as CODECS hold commas, never `KEY=`.)
      func value(_ key: String) -> Substring? {
        var from = attributes.startIndex
        while let range = attributes.range(of: "\(key)=", range: from..<attributes.endIndex) {
          if range.lowerBound == attributes.startIndex
              || attributes[attributes.index(before: range.lowerBound)] == "," {
            return attributes[range.upperBound...].prefix { $0 != "," }
          }
          from = range.upperBound
        }
        return nil
      }
      guard let bandwidth = value("BANDWIDTH").flatMap({ Double($0) }),
            let resolution = value("RESOLUTION")?.split(separator: "x"), resolution.count == 2,
            let width = Int(resolution[0]), let height = Int(resolution[1]) else { return nil }
      return Variant(bandwidth: bandwidth, width: width, height: height)
    }
  }

  /// The peak bit rate that keeps the sharpest rung within `maxSize` on top: its own
  /// bandwidth, when a softer rung declares more; nil when the ladder is in order (the
  /// sharpest rung is also the dearest) and `ceiling` alone is right.
  public static func peakBitRate(for variants: [Variant], maxSize: CGSize, ceiling: Double) -> Double? {
    let eligible = variants.filter {
      CGFloat($0.width) <= maxSize.width && CGFloat($0.height) <= maxSize.height && $0.bandwidth <= ceiling
    }
    guard let sharpest = eligible.max(by: {
      ($0.width * $0.height, -$0.bandwidth) < ($1.width * $1.height, -$1.bandwidth)
    }) else { return nil }
    let softerDearer = eligible.contains {
      $0.width * $0.height < sharpest.width * sharpest.height && $0.bandwidth > sharpest.bandwidth
    }
    return softerDearer ? sharpest.bandwidth + 1 : nil
  }

  /// Reads `item`'s master playlist and lowers its `preferredPeakBitRate` when the ladder
  /// is out of order. The item plays meanwhile; AVPlayer switches when the cap comes.
  @MainActor
  public static func apply(to item: AVPlayerItem, url: URL) {
    guard url.pathExtension.lowercased() == "m3u8" else { return }
    let maxSize = item.preferredMaximumResolution
    let ceiling = item.preferredPeakBitRate
    if let cached = cache[url] {
      if let cached { item.preferredPeakBitRate = cached }
      return
    }
    Task { [weak item] in
      var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 10)
      request.setValue("application/vnd.apple.mpegurl", forHTTPHeaderField: "Accept")
      guard let (data, _) = try? await URLSession.shared.data(for: request),
            let text = String(data: data, encoding: .utf8) else { return }
      let cap = peakBitRate(for: variants(inMaster: text),
                            maxSize: maxSize == .zero ? CGSize(width: .max, height: .max) : maxSize,
                            ceiling: ceiling > 0 ? ceiling : .infinity)
      cache[url] = .some(cap)
      if let cap, let item { item.preferredPeakBitRate = cap }
    }
  }

  @MainActor private static var cache: [URL: Double?] = [:]
}
