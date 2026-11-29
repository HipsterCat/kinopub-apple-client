//
//  DownloadSpace.swift
//  Piratic
//
//  Will it fit? Asked before a download starts. On an iPad a whole season used to be
//  handed over even with room for two episodes (Sasha, 2026-11-29): every transfer ran
//  until the disk was full and failed, and the device was left with no space at all.
//
//  kino.pub sends no file sizes. The mp4 link of the same rung answers a HEAD with its
//  Content-Length — the HLS rendition of that rung is about the same size — and a
//  bitrate guess from the height and runtime stands in when it does not.
//

import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging

enum DownloadSpace {

  /// Left free after every download is in, for the system and other apps. iOS starts
  /// warning about storage and purging caches below about this.
  static let headroom: Int64 = 1_000_000_000

  /// What a download may use now. "Important usage" is Apple's figure for something the
  /// person asked for: it counts space the system can free by purging caches.
  static func availableBytes() -> Int64 {
#if os(tvOS)
    // No downloads on tvOS, and no "important usage" figure either.
    let values = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
    return Int64(values?.volumeAvailableCapacity ?? 0)
#else
    let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey,
                                     .volumeAvailableCapacityKey]
    let values = try? URL.documentsDirectory.resourceValues(forKeys: keys)
    if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
      return important
    }
    return Int64(values?.volumeAvailableCapacity ?? 0)
#endif
  }

  /// How many of `sizes`, taken in order, fit into `free`.
  static func fittingCount(of sizes: [Int64], in free: Int64) -> Int {
    var used: Int64 = 0
    var count = 0
    for size in sizes {
      guard used + size <= free else { break }
      used += size
      count += 1
    }
    return count
  }

  /// Expected bytes on disk for `file`, which runs `durationSeconds`: the server's size
  /// of the mp4 when it gives one, else a guess from the picture height. A tenth more for
  /// extra audio tracks and subtitles.
  static func estimatedBytes(of file: FileInfo, durationSeconds: Int) async -> Int64 {
    let measured = await contentLength(of: file)
    let base = measured ?? guessedBytes(height: file.downloadRank, durationSeconds: durationSeconds)
    return base + base / 10
  }

  /// Estimates for several files at once (a season), in their order.
  static func estimatedBytes(of files: [(file: FileInfo, durationSeconds: Int)]) async -> [Int64] {
    await withTaskGroup(of: (Int, Int64).self) { group in
      for (index, entry) in files.enumerated() {
        group.addTask { (index, await estimatedBytes(of: entry.file, durationSeconds: entry.durationSeconds)) }
      }
      var sizes = [Int64](repeating: 0, count: files.count)
      for await (index, size) in group { sizes[index] = size }
      return sizes
    }
  }

  /// Bitrate by height, as kino.pub encodes (a 36-minute 2160p HEVC episode
  /// measured 1.15 GB, about 4.3 Mbit/s): 4K counted as 8 Mbit/s, 1080p 5, 720p 2.5,
  /// lower 1.2. Generous on purpose — running out halfway is worse than a cautious no.
  static func guessedBytes(height: Int, durationSeconds: Int) -> Int64 {
    let bitsPerSecond: Int64 = switch height {
    case 2000...: 8_000_000
    case 1000...: 5_000_000
    case 700...: 2_500_000
    default: 1_200_000
    }
    let seconds = Int64(durationSeconds > 0 ? durationSeconds : 3_600)
    return bitsPerSecond / 8 * seconds
  }

  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 6
    configuration.timeoutIntervalForResource = 8
    return URLSession(configuration: configuration)
  }()

  private static func contentLength(of file: FileInfo) async -> Int64? {
    guard !file.url.http.isEmpty, let url = URL(string: file.url.http) else { return nil }
    var request = URLRequest(url: url)
    request.httpMethod = "HEAD"
    do {
      let (_, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            http.expectedContentLength > 1_000_000 else { return nil }
      return http.expectedContentLength
    } catch {
      Logger.app.debug("[DOWNLOADS] no size for \(url.lastPathComponent): \(error.localizedDescription)")
      return nil
    }
  }
}

/// A download the device has no room for, shown as an alert before anything starts.
struct DownloadSpaceShortage: Identifiable {
  let id = UUID()
  /// Bytes all of it needs, and what is free for new downloads.
  let neededBytes: Int64
  let freeBytes: Int64
  /// Items asked for and how many of them, from the first, fit.
  let total: Int
  let fitting: Int
  /// Starts the ones that fit.
  let startFitting: @MainActor () -> Void

  var neededText: String { ByteCountFormatter.string(fromByteCount: neededBytes, countStyle: .file) }
  var freeText: String { ByteCountFormatter.string(fromByteCount: max(0, freeBytes), countStyle: .file) }

  var message: String {
    if total > 1, fitting > 0 {
      return String(format: "Downloads_NoSpacePartial".localized, neededText, freeText, fitting, total)
    }
    return String(format: "Downloads_NoSpace".localized, neededText, freeText)
  }
}
