//
//  NetworkDiagnostics.swift
//  PiraticUI
//
//  The network log: every API request, with headers, full bodies, timing and errors,
//  kept across launches and readable on the device.
//
//  This exists because the previous answer to "what did kino.pub actually reply" was
//  `ResponseLoggingPlugin`, which logs one line — status, URL, byte count — and says in
//  its own doc comment that bodies are not dumped. On an Apple TV, with no Xcode
//  attached, that is not enough to tell a slow launch from a failing one.
//
//  **Not telemetry.** Nothing leaves the device unless streaming is switched on by hand:
//  a local store the user reads or exports. The AGENTS.md rule against third-party
//  telemetry SDKs is about sending data somewhere, and is untouched by this.
//
//  Capture is by swizzling `URLSession` (`NetworkLogger.enableProxy`), which is what
//  catches tasks while they are still in flight and covers every client in the app in one
//  call. **Artwork and media are then filtered back out** — see `configuration`.
//  Asset-download tasks never enter that swizzle: their `currentRequest` throws.
//  See `URLSessionResumeGuard`.
//

import CoreData
import Foundation
import PiraticLogging
import PiraticMetadata
import Pulse
import PulseProxy
import Synchronization

public enum NetworkDiagnostics {

  /// `start` is sync and may be called from more than one launch path. The flag is
  /// the whole critical section — enabling the proxy must not happen twice.
  private static let started = Mutex(false)

  /// Call once, as early in launch as possible — requests made before this are not
  /// recorded. Safe to call again; the second call does nothing.
  public static func start() {
    let alreadyStarted = started.withLock { value -> Bool in
      if value { return true }
      value = true
      return false
    }
    guard !alreadyStarted else { return }
    // Pulse's resume swizzle reads `currentRequest`, and an aggregate asset
    // download task throws from that getter. Keep the implementations from
    // before the swizzle so those tasks resume without entering it.
    let methods = URLSessionResumeGuard.resumeMethods()
    let originals = methods.map { method_getImplementation($0) }
    NetworkLogger.enableProxy(logger: NetworkLogger(store: store, configuration: configuration))
    URLSessionResumeGuard.install(methods: methods, originals: originals)
  }

  // MARK: - The store

  /// The cap passed to `LoggerStore`. Settings shows the log against this.
  public static let storeByteLimit: Int64 = 32 * 1024 * 1024

  /// Our own store rather than `LoggerStore.shared`, which is created with Pulse's
  /// defaults and cannot be reconfigured afterwards. Those defaults are why log files
  /// reached tens of megabytes: **256 MB** of store and **8 MB** per response body.
  ///
  /// An API log does not need that. The largest thing kino.pub returns is a history page
  /// at roughly 96 KB, so half a megabyte per body is already generous, and 32 MB of
  /// store holds far more history than anyone reads.
  ///
  /// Lives in `Caches/`: it is regenerable diagnostic data, and on tvOS that is the only
  /// place an app may put a file of this size — the system purges it between runs, which
  /// is the documented tvOS trade and not a bug to chase.
  public static let store: LoggerStore = {
    var configuration = LoggerStore.Configuration()
    configuration.sizeLimit = storeByteLimit
    configuration.responseBodySizeLimit = 512 * 1024

    let url = storeURL
    // Pulse creates the store's own folder, not its parents: unsandboxed (the iOS
    // Simulator too) the store sits under `Caches/<bundle id>/`, which a fresh install
    // does not have yet, and the create failed into the assertion below.
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
    guard let store = try? LoggerStore(storeURL: url, options: [.create, .sweep], configuration: configuration)
    else {
      // Falling back means the limits above do not apply. Better a log with Pulse's
      // defaults than no log, but say so rather than pretending the cap held.
      assertionFailure("Network log store could not be created at \(url); falling back to Pulse defaults")
      return .shared
    }
    // Pulse's writer context keeps Core Data's default `.error` policy, and its
    // `saveAndReset()` never resets: one conflicting save leaves the change pending, so
    // every later save fails with the same NSMergeConflict (133020) and the log stops
    // recording for the rest of the launch. In-memory wins, like Pulse's own viewContext.
    store.backgroundContext.performAndWait {
      store.backgroundContext.mergePolicy = NSMergePolicy.mergeByPropertyObjectTrump
    }
    return store
  }()

  /// Where the store lives. Sandboxed (every tvOS/iOS build, macOS Release) that is the
  /// app's own `Caches/piratic-network-log`, as before.
  ///
  /// The macOS **Debug** build is not sandboxed, so `cachesDirectory` is the shared
  /// `~/Library/Caches`. Two Debug builds running at once (Xcode's DerivedData and a
  /// thread's `/tmp/kp-dd-*`) then wrote one SQLite file, and Pulse's blob dedup
  /// (`linkCount += 1` on identical bodies such as `{"status":200,"items":[]}`)
  /// conflicted between the processes. Unsandboxed, the store goes under the bundle id
  /// and the build's own location, so each running build has its own log.
  static var storeURL: URL {
    let name = "piratic-network-log"
    guard ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil else {
      return URL.cachesDirectory.appending(path: name, directoryHint: .isDirectory)
    }
    let bundleID = Bundle.main.bundleIdentifier ?? "piratic"
    // FNV-1a over the bundle path: stable across launches (unlike `hashValue`).
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in Bundle.main.bundlePath.utf8 {
      hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
    }
    return URL.cachesDirectory
      .appending(path: bundleID, directoryHint: .isDirectory)
      .appending(path: "\(name)-\(String(hash, radix: 16))", directoryHint: .isDirectory)
  }

  // MARK: - What is worth recording

  /// Two jobs: redact credentials, and keep bytes we would never read out of the store.
  ///
  /// **Artwork and media are excluded at capture.** The proxy sees every `URLSession`
  /// task, so a single Home screen buried the API calls under dozens of poster requests,
  /// and their bodies are what made the store enormous. A picture in a log answers no
  /// question that its status line has not already answered, and an HLS playlist or
  /// segment answers none at all.
  ///
  /// Both host and extension patterns are here on purpose: hosts catch artwork served
  /// without a file extension, extensions catch a CDN we have not met yet. Patterns are
  /// anchored wildcards (`^…$`), hence the trailing `*` — without it a query string
  /// defeats the match.
  private static var configuration: NetworkLogger.Configuration {
    var configuration = NetworkLogger.Configuration()

    // The store is exportable and gets shared, so credentials are redacted at capture
    // rather than at export — a redaction you have to remember to apply is one you will
    // forget.
    // X-Api-Token: soap4.me's session; X-Plex-Token: Plex's.
    configuration.sensitiveHeaders = ["Authorization", "Cookie", "Set-Cookie", "X-Api-Token", "X-Plex-Token"]
    configuration.sensitiveQueryItems = Set(LogRedaction.sensitiveQueryItems)
    configuration.sensitiveDataFields = ["access_token", "refresh_token", "password", "token",
                                         "client_secret", "code", "device_code"]

    // Exact catalogue hosts keep the sibling API hosts visible in diagnostics.
    // The extension patterns also catch artwork on new hosts.
    configuration.excludedHosts = Set(KinoPubArtworkCDN.hosts).union([
      "*.staticpop.net",
      "*.pushbr.com",
      "image.tmdb.org",
      "*.mds.yandex.net"     // Kinopoisk stills, via the proxy
    ])
    configuration.excludedURLs = [
      // soap4.me's sign-in posts the password form-encoded, which field redaction
      // (JSON only) would miss: not recorded at all.
      "*soap4uand.me/v2/auth/*",
      "*/img/*",
      "*.jpg*", "*.jpeg*", "*.png*", "*.webp*", "*.gif*", "*.avif*",
      "*.m3u8*", "*.ts*", "*.mp4*", "*.mkv*", "*.m4s*"
    ]
    configuration.willHandleEvent = { event in
      guard case .networkTaskCompleted(var task) = event,
            task.response?.contentType?.isImage == true else { return event }
      task.responseBody = nil
      return .networkTaskCompleted(task)
    }
    return configuration
  }

  // MARK: - Streaming to the Pulse app on a Mac

  /// Live-streams this store to the Pulse macOS app over Bonjour (`_pulse._tcp`).
  ///
  /// This is the **only** reader on macOS, where `PulseUI` ships no console — and it is
  /// the better one on tvOS too, since reading a log on a television with a remote is
  /// nobody's idea of a good time.
  ///
  /// Off by default and never called at launch unless the user left it on: discovery asks
  /// for local-network permission, and a diagnostic must not spend the user's first-run
  /// prompts. Auto-connect is on once enabled — picking a server needs
  /// `RemoteLoggerSettingsView`, which Pulse keeps internal, so "first one found, then
  /// remembered" is the whole selection model available to us. Re-probe if that view
  /// becomes public.
  ///
  /// - Note: `RemoteLogger` is `@MainActor`, so this is too.
  @MainActor
  public static func setRemoteLoggingEnabled(_ isEnabled: Bool) {
    guard isEnabled else {
      RemoteLogger.shared.disable()
      return
    }
    RemoteLogger.shared.initialize(store: store)
    RemoteLogger.shared.isAutomaticConnectionEnabled = true
    RemoteLogger.shared.enable()
  }

  // MARK: - What Settings shows

  /// What Settings shows for the log: the same split Pulse's store screen draws
  /// (the database versus response bodies).
  public struct StoreSnapshot: Sendable {
    public var created: Date
    public var totalBytes: Int64
    public var blobsBytes: Int64
    public var blobsDecompressedBytes: Int64
    public var messageCount: Int
    public var requestCount: Int

    public var logsBytes: Int64 { max(0, totalBytes - blobsBytes) }

    public init(created: Date, totalBytes: Int64, blobsBytes: Int64, blobsDecompressedBytes: Int64,
                messageCount: Int, requestCount: Int) {
      self.created = created
      self.totalBytes = totalBytes
      self.blobsBytes = blobsBytes
      self.blobsDecompressedBytes = blobsDecompressedBytes
      self.messageCount = messageCount
      self.requestCount = requestCount
    }
  }

  public static func storeSnapshot() async -> StoreSnapshot? {
    guard let info = try? await store.info() else { return nil }
    return StoreSnapshot(
      created: info.creationDate,
      totalBytes: info.totalStoreSize,
      blobsBytes: info.blobsSize,
      blobsDecompressedBytes: info.blobsDecompressedSize,
      messageCount: info.messageCount,
      requestCount: info.taskCount
    )
  }

  /// Walks the store directory, so call it off a hot path.
  public static func storeBytes() async -> Int64 {
    (try? await store.info().totalStoreSize) ?? 0
  }

  public static func clear() {
    store.removeAll()
  }

  /// A `.pulse` file for the Pulse macOS app. Written to a temporary URL the caller is
  /// expected to hand to a share sheet; it is not cleaned up here.
  public static func exportStore() async throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("piratic-\(Int(Date().timeIntervalSince1970)).pulse")
    try? FileManager.default.removeItem(at: url)
    try await store.export(to: url)
    return url
  }
}
