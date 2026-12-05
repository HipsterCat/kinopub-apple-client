//
//  BestVideoQualityFinder.swift
//  Piratic

import Foundation
#if canImport(UIKit)
import UIKit
#endif
import SystemConfiguration
import Reachability
import KinoPubBackend

@MainActor
struct BestVideoQualityFinder {
  // visionOS has no `UIScreen` to cap the rung by, so it takes the top hls4 rung, as the Mac.

#if canImport(UIKit) && !os(macOS) && !os(visionOS)
  /// Vertical display capability in pixels, matched against `FileInfo.resolution` (e.g. 1080 from "1080p").
  /// Uses `nativeBounds` so Apple TV 4K reports ~2160 rather than the 1080pt UI buffer.
  private static var deviceCapabilitySize: CGFloat {
    guard let screen = preferredScreen() else { return 1080 }
    let pixels = screen.nativeBounds.size
    return min(pixels.width, pixels.height)
  }

  private static func preferredScreen() -> UIScreen? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    if let active = scenes.first(where: { $0.activationState == .foregroundActive }) {
      return active.screen
    }
    return scenes
      .max {
        min($0.screen.nativeBounds.width, $0.screen.nativeBounds.height)
          < min($1.screen.nativeBounds.width, $1.screen.nativeBounds.height)
      }?
      .screen
  }
#endif

  private static func currentNetworkStatus() -> Reachability.Connection {
    guard let reachability = try? Reachability() else { return .unavailable }
    return reachability.connection
  }

  private static func isConnectionGood() -> Bool {
    currentNetworkStatus() == .wifi
  }

  /// Prefers **hls4** at the highest available rung. kino.pub's hls4 master is adaptive, but
  /// the CDN still stamps a different URL per `files[]` entry — pick the max-quality one,
  /// never `http` / `hls` / `hls2` first (KP-35).
  static func findBestURL(for files: [FileInfo]) -> String {
    let withHLS4 = files.filter { !$0.url.hls4.isEmpty }

#if canImport(UIKit) && !os(macOS) && !os(visionOS)
    if isConnectionGood(), !withHLS4.isEmpty {
      let capability = Int(deviceCapabilitySize)
      var bestURL = ""
      var closestResolutionDifference = Int.max
      for fileInfo in withHLS4 {
        let resolutionDifference = abs(fileInfo.resolution - capability)
        if fileInfo.resolution <= capability && resolutionDifference < closestResolutionDifference {
          bestURL = fileInfo.url.hls4
          closestResolutionDifference = resolutionDifference
        }
      }
      if !bestURL.isEmpty { return bestURL }
    }
#endif

    if let best = withHLS4.max(by: { $0.resolution < $1.resolution }) {
      return best.url.hls4
    }
    if let hls2 = files.filter({ !$0.url.hls2.isEmpty }).max(by: { $0.resolution < $1.resolution }) {
      return hls2.url.hls2
    }
    if let hls = files.filter({ !$0.url.hls.isEmpty }).max(by: { $0.resolution < $1.resolution }) {
      return hls.url.hls
    }
    if let http = files.filter({ !$0.url.http.isEmpty }).max(by: { $0.resolution < $1.resolution }) {
      return http.url.http
    }
    return ""
  }

  // MARK: - Delivery fallbacks

  /// The same title by every way kino.pub delivers it, in the order the player tries them.
  /// The adaptive master first (`findBestURL`), then the matching file's progressive `http`
  /// and the CDN packager's `hls`. The `hls4` / `hls2` masters come from kino.pub's own host
  /// (`api…/manifest/…`, docs/providers/kinopub/hls.md), which some ISPs block by SNI, while
  /// `http` and `hls` come straight from the CDN (cdntogo.net) — so `hls2` is no backup for
  /// `hls4`, and `http` goes before `hls`: the MP4 holds every dub, `hls` only the first.
  /// Taken from filmax (k4be1/filmax `PlayerScreenModel.streamQualities` and
  /// `StreamLoading.kt`, commits f43c580 / c130e51), scout finding #57.
  ///
  /// The progressive links are one quality each and `preferredMaximumResolution` does not
  /// reach them, so their file is the master's rung held under the viewer's quality cap.
  static func deliveryChain(for files: [FileInfo],
                            maxHeight: Int? = StreamQuality.current.maxHeight) -> [URL] {
    let primary = findBestURL(for: files)
    guard !primary.isEmpty else { return [] }
    var links = [primary]
    let chosen = files.first { file in
      [file.url.hls4, file.url.hls2, file.url.hls, file.url.http].contains(primary)
    }
    if let rung = progressiveRung(in: files, near: chosen, maxHeight: maxHeight) {
      links += [rung.url.http, rung.url.hls]
    }
    var seen = Set<String>()
    return links
      .filter { !$0.isEmpty && seen.insert($0).inserted }
      .compactMap { URL(string: $0) }
  }

  /// The file whose `http` / `hls` stand in for the master: the chosen rung, or the best one
  /// under the quality cap, or — when nothing is that small — the smallest there is.
  private static func progressiveRung(in files: [FileInfo], near chosen: FileInfo?,
                                      maxHeight: Int?) -> FileInfo? {
    let candidates = files.filter { !$0.url.http.isEmpty || !$0.url.hls.isEmpty }
    guard !candidates.isEmpty else { return nil }
    var target = chosen?.resolution ?? Int.max
    if let maxHeight { target = min(target, maxHeight) }
    return candidates.filter { $0.resolution <= target }.max { $0.resolution < $1.resolution }
      ?? candidates.min { $0.resolution < $1.resolution }
  }

  /// `chain` with the links on `hosts` moved to the end, order otherwise kept: a host that
  /// just failed to start a stream is tried last, not first, on the next title.
  static func demoting(_ chain: [URL], hosts: Set<String>) -> [URL] {
    guard !hosts.isEmpty else { return chain }
    let isDemoted: (URL) -> Bool = { hosts.contains($0.host ?? "") }
    return chain.filter { !isDemoted($0) } + chain.filter(isDemoted)
  }
}

/// Stream hosts that recently could not start a stream, for this run of the app only. With
/// kino.pub's manifest host blocked, every episode would otherwise spend the start watchdog
/// on it before the CDN link plays. A host that starts a stream is forgiven at once.
@MainActor
enum StreamHostHealth {
  static let memory: TimeInterval = 15 * 60
  private static var failures: [String: Date] = [:]

  static func noteFailure(_ url: URL?, now: Date = Date()) {
    guard let host = url?.host else { return }
    failures[host] = now
  }

  static func noteSuccess(_ url: URL?) {
    guard let host = url?.host else { return }
    failures[host] = nil
  }

  static func recentlyFailed(now: Date = Date()) -> Set<String> {
    Set(failures.filter { now.timeIntervalSince($0.value) < memory }.keys)
  }

  static func reset() { failures = [:] }
}
