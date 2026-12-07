//
//  HLSDownloadsStore.swift
//  Piratic
//
//  Persists metadata about downloaded HLS assets (.movpkg bundles produced by
//  AVAssetDownloadURLSession). Mirrors the style of `DownloadedFilesDatabase`.
//
//  Apple requires that we store the *relative* path of the downloaded asset and
//  reconstruct the absolute URL at use-time via NSHomeDirectory(), because the
//  sandbox container path can change between launches. We must NOT move the
//  .movpkg bundle ourselves.
//

import Foundation
import KinoPubBackend
import PiraticKit
import PiraticLogging
import OSLog
import Synchronization

/// A record describing a fully-downloaded HLS asset.
public struct HLSDownloadedAsset: Codable, Equatable {
  /// Playable/identifying metadata (same type used by the mp4 download path).
  public let meta: DownloadMeta
  /// Path of the `.movpkg` bundle, relative to NSHomeDirectory().
  public let relativePath: String
  public let downloadDate: Date

  public init(meta: DownloadMeta, relativePath: String, downloadDate: Date) {
    self.meta = meta
    self.relativePath = relativePath
    self.downloadDate = downloadDate
  }

  /// Absolute on-disk URL of the `.movpkg` bundle, reconstructed for the current
  /// sandbox container. Apple-documented reconstruction pattern.
  public var localFileURL: URL {
    Self.fileURL(forStoredPath: relativePath)
  }

  /// The path to persist for a `.movpkg` location: relative to NSHomeDirectory() when the
  /// bundle lives under it (iOS: `Library/com.apple.UserManagedAssets…`). On macOS the session
  /// hands over an absolute `/.nofollow/Users/…/Library/Containers/…` URL whose `relativePath`
  /// is the whole absolute path; prefixing the home again made every Mac download "missing".
  public static func storedPath(for location: URL) -> String {
    var path = location.path
    if path.hasPrefix("/.nofollow/") { path.removeFirst("/.nofollow".count) }
    let home = NSHomeDirectory()
    if path.hasPrefix(home + "/") { return String(path.dropFirst(home.count + 1)) }
    if path.hasPrefix("/") { return path }
    return location.relativePath
  }

  /// Absolute URL for a persisted path: home-relative, or absolute (Mac, or an older record
  /// saved with the `/.nofollow` prefix).
  public static func fileURL(forStoredPath stored: String) -> URL {
    guard stored.hasPrefix("/") else { return URL(fileURLWithPath: NSHomeDirectory() + "/" + stored) }
    var path = stored
    if path.hasPrefix("/.nofollow/") { path.removeFirst("/.nofollow".count) }
    let home = NSHomeDirectory()
    // A record from an older container path: keep only the home-relative tail when it exists.
    if !path.hasPrefix(home + "/"), let range = path.range(of: "/Library/") {
      let candidate = home + String(path[range.lowerBound...])
      if FileManager.default.fileExists(atPath: candidate) { return URL(fileURLWithPath: candidate) }
    }
    return URL(fileURLWithPath: path)
  }

  public var fileExists: Bool {
    FileManager.default.fileExists(atPath: localFileURL.path)
  }
}

/// Persists `[HLSDownloadedAsset]` to a plist in the Documents directory and
/// provides reconciliation / removal helpers. Safe from any thread: the screens use it on
/// the main actor, the launch sweep (`sweepOrphans`) runs off it. Every access to the plist
/// holds `file`, a change across its read and its write — a sweep that read the list
/// half-written would see no downloads and delete them all.
public final class HLSDownloadsStore: Sendable {

  private let dataFileURL: URL
  private let file = Mutex(())

  public init() {
    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    self.dataFileURL = documents.appendingPathComponent("hlsDownloadedAssets.plist")
  }

  // MARK: - Read / Write

  public func readData() -> [HLSDownloadedAsset] {
    file.withLock { _ in read() }
  }

  public func writeData(_ assets: [HLSDownloadedAsset]) {
    file.withLock { _ in write(assets) }
  }

  private func update(_ change: (inout [HLSDownloadedAsset]) -> Void) {
    file.withLock { _ in
      var assets = read()
      change(&assets)
      write(assets)
    }
  }

  /// Holding `file`.
  private func read() -> [HLSDownloadedAsset] {
    guard let data = try? Data(contentsOf: dataFileURL),
          let decoded = try? PropertyListDecoder().decode([HLSDownloadedAsset].self, from: data) else {
      return []
    }
    return decoded.sorted(by: { $0.downloadDate > $1.downloadDate })
  }

  /// Holding `file`.
  private func write(_ assets: [HLSDownloadedAsset]) {
    if let data = try? PropertyListEncoder().encode(assets) {
      try? data.write(to: dataFileURL)
    }
  }

  public func save(_ asset: HLSDownloadedAsset) {
    update { assets in
      // Replace any existing record for the same logical item/episode.
      assets.removeAll(where: { Self.sameItem($0.meta, asset.meta) })
      assets.append(asset)
    }
    Logger.kit.debug("[HLS] saved asset for id: \(asset.meta.id) at \(asset.relativePath)")
  }

  // MARK: - Lookup

  /// Returns the downloaded asset matching the given playable item, if any and
  /// its bundle still exists on disk.
  public func asset(forId id: Int, video: Int?, season: Int?) -> HLSDownloadedAsset? {
    readData().first(where: {
      $0.meta.id == id
      && $0.meta.metadata.video == video
      && $0.meta.metadata.season == season
      && $0.fileExists
    })
  }

  /// A film's download when the caller does not know which video it is (`video` nil —
  /// a page painted offline from a listing), or knows and the exact lookup missed.
  public func filmAsset(forId id: Int, video: Int?) -> HLSDownloadedAsset? {
    let films = readData().filter { $0.meta.id == id && $0.meta.metadata.season == nil && $0.fileExists }
    if let video, let exact = films.first(where: { $0.meta.metadata.video == video }) { return exact }
    return video == nil ? films.first : nil
  }

  // MARK: - Size

  /// On-disk size (in bytes) of the `.movpkg` directory for the given asset.
  public func diskSize(of asset: HLSDownloadedAsset) -> Int64 {
    Self.directorySize(at: asset.localFileURL)
  }

  // MARK: - Removal

  /// Deletes the `.movpkg` bundle from disk and removes the persisted record.
  public func remove(_ asset: HLSDownloadedAsset) {
    if asset.fileExists {
      try? FileManager.default.removeItem(at: asset.localFileURL)
    }
    update { $0.removeAll(where: { $0.relativePath == asset.relativePath }) }
    Logger.kit.debug("[HLS] removed asset at \(asset.relativePath)")
  }

  // MARK: - Reconciliation

  /// Drops records whose `.movpkg` bundle no longer exists on disk (e.g. removed
  /// by the system to reclaim space). Returns the surviving records.
  @discardableResult
  public func reconcile() -> [HLSDownloadedAsset] {
    file.withLock { _ in
      let current = read()
      let alive = current.filter { $0.fileExists }
      if alive.count != current.count {
        write(alive)
        Logger.kit.debug("[HLS] reconciled, dropped \(current.count - alive.count) missing assets")
      }
      return alive
    }
  }

  // MARK: - Orphan cleanup

  /// Reclaims orphaned `.movpkg` bundles. `AVAssetDownloadURLSession` writes downloads into
  /// `Library/com.apple.UserManagedAssets*` (NOT Documents — so they're invisible in the Files app),
  /// and a failed / cancelled / 429-retried download leaves its partial bundle behind: each retry
  /// starts a fresh bundle and abandons the previous one, so disk usage balloons well past what the
  /// user actually downloaded. This deletes every `.movpkg` there that isn't a saved download or one
  /// of `keepRelativePaths` (in-flight / interrupted partials we still track). Returns bytes freed.
  @discardableResult
  public func sweepOrphans(keepRelativePaths: Set<String> = []) -> Int64 {
    let referenced = Set(readData().map { $0.relativePath }).union(keepRelativePaths)
    // Safety net: also keep anything whose bundle filename matches a tracked download, in case the
    // stored relative path and the on-disk path don't compare identically.
    let referencedNames = Set(referenced.map { ($0 as NSString).lastPathComponent })
    let home = NSHomeDirectory()
    let fm = FileManager.default
    let libraryURL = URL(fileURLWithPath: home).appendingPathComponent("Library")
    guard let containers = try? fm.contentsOfDirectory(at: libraryURL, includingPropertiesForKeys: nil) else {
      return 0
    }
    var folders = containers.filter { $0.lastPathComponent.hasPrefix("com.apple.UserManagedAssets") }
    #if os(macOS)
    // macOS keeps AVAssetDownloadURLSession bundles in nsurlsessiond's per-app download folder.
    // An unsandboxed build (Debug) has the real home as NSHomeDirectory(), but nsurlsessiond
    // still writes into the app's container: look there too, and next to every saved bundle.
    if let bundleID = Bundle.main.bundleIdentifier {
      let tail = "Library/Caches/com.apple.nsurlsessiond/Downloads/\(bundleID)"
      folders.append(URL(fileURLWithPath: home).appendingPathComponent(tail))
      folders.append(URL(fileURLWithPath: home)
        .appendingPathComponent("Library/Containers/\(bundleID)/Data").appendingPathComponent(tail))
    }
    #endif
    let referencedPaths = Set(referenced.map { HLSDownloadedAsset.fileURL(forStoredPath: $0).path })
    #if os(macOS)
    folders.append(contentsOf: referencedPaths.map { URL(fileURLWithPath: $0).deletingLastPathComponent() })
    #endif
    var seen = Set<String>()
    folders = folders.filter { seen.insert($0.standardizedFileURL.path).inserted && fm.fileExists(atPath: $0.path) }
    var freed: Int64 = 0
    for container in folders {
      let bundles: [URL]
      do {
        bundles = try fm.contentsOfDirectory(at: container, includingPropertiesForKeys: nil)
      } catch {
        Logger.kit.info("[HLS] sweep: can't list \(container.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        continue
      }
      Logger.kit.info("[HLS] sweep: \(bundles.count) items in \(container.path, privacy: .public) [\(bundles.map(\.lastPathComponent).joined(separator: ", "), privacy: .public)]")
      for bundle in bundles where bundle.pathExtension == "movpkg" {
        let relative = bundle.path.hasPrefix(home + "/") ? String(bundle.path.dropFirst(home.count + 1)) : bundle.path
        if referenced.contains(relative) || referencedPaths.contains(bundle.path) || referencedNames.contains(bundle.lastPathComponent) {
          Logger.kit.info("[HLS] sweep: keeping \(bundle.lastPathComponent, privacy: .public)")
          continue
        }
        let size = Self.directorySize(at: bundle)
        do {
          try fm.removeItem(at: bundle)
          freed += size
          Logger.kit.info("[HLS] swept orphan \(bundle.lastPathComponent) (freed \(size) bytes)")
        } catch {
          Logger.kit.info("[HLS] sweep: can't remove \(bundle.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
      }
    }
    return freed
  }

  /// Total on-disk size (bytes) of all saved HLS downloads.
  public func totalDownloadedBytes() -> Int64 {
    readData().filter { $0.fileExists }.reduce(0) { $0 + Self.directorySize(at: $1.localFileURL) }
  }

  // MARK: - Helpers

  static func sameItem(_ lhs: DownloadMeta, _ rhs: DownloadMeta) -> Bool {
    lhs.id == rhs.id && lhs.metadata.video == rhs.metadata.video && lhs.metadata.season == rhs.metadata.season
  }

  static func directorySize(at url: URL) -> Int64 {
    let fm = FileManager.default
    guard let enumerator = fm.enumerator(at: url,
                                         includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey],
                                         options: [],
                                         errorHandler: nil) else {
      // url might be a single file (unlikely for movpkg) — fall back to attributes.
      let attrs = try? fm.attributesOfItem(atPath: url.path)
      return (attrs?[.size] as? Int64) ?? 0
    }
    var total: Int64 = 0
    for case let fileURL as URL in enumerator {
      let values = try? fileURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
      total += Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
    }
    return total
  }
}
