//
//  DownloadsCenter.swift
//  Piratic
//
//  One place every screen asks about downloads: what is in flight (HLS `.movpkg` on
//  iPhone and iPad, mp4 everywhere else and as their fallback), what is on disk, and the
//  controls the Apple TV app's Activity window has — pause and continue one, pause all,
//  and Simultaneous Downloads (off: one at a time, the rest wait their turn).
//
//  Before this the Downloads screen read only the mp4 manager, so a film downloaded as
//  HLS on an iPhone never showed up in it, and each caller picked an engine on its own.
//

import Foundation
import Combine
import KinoPubBackend
import PiraticKit
import PiraticUI
import PiraticLogging
import OSLog
#if os(macOS)
import IOKit.ps
#elseif canImport(UIKit)
import UIKit
#endif

/// Why the system is holding downloads back, as far as the device says: Low Power Mode,
/// heat or a low battery — the conditions under which a background session's tasks
/// wait (Sasha 2026-12-07, Яндекс Музыка's «Сможем скачивать музыку после отключения
/// режима энергосбережения»). The session itself never says why a task waits.
enum DownloadHoldReason: Equatable {
  case lowPowerMode
  case thermal
  case lowBattery

  /// The line the Downloads UI shows.
  var message: String {
    switch self {
    case .lowPowerMode: "Downloads_Held_LowPower".localized
    case .thermal: "Downloads_Held_Thermal".localized
    case .lowBattery: "Downloads_Held_Battery".localized
    }
  }

  /// What the device is doing now that would hold background transfers, most telling
  /// first. Nil when nothing would.
  @MainActor
  static func current() -> DownloadHoldReason? {
    let info = ProcessInfo.processInfo
    if info.isLowPowerModeEnabled { return .lowPowerMode }
    if info.thermalState == .serious || info.thermalState == .critical { return .thermal }
    if let level = batteryLevel(), level <= 0.2 { return .lowBattery }
    return nil
  }

  /// The battery's charge, 0…1; nil without a battery (a desktop Mac, the simulator).
  @MainActor
  private static func batteryLevel() -> Double? {
#if os(macOS)
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for source in sources {
      guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
            description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
            let current = description[kIOPSCurrentCapacityKey] as? Int,
            let max = description[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
      return Double(current) / Double(max)
    }
    return nil
#elseif os(iOS) || os(visionOS)
    let device = UIDevice.current
    if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
    return device.batteryLevel >= 0 ? Double(device.batteryLevel) : nil
#else
    return nil
#endif
  }
}

/// A download that has not finished yet, whichever engine runs it.
struct DownloadActivity: Identifiable, Equatable {
  enum Engine: Equatable {
    /// `HLSAssetDownloadManager`, by its `HLSDownloadKey`.
    case stream(key: String)
    /// `DownloadManager` (mp4), by the file's URL.
    case file(URL)
  }

  enum Phase: Equatable {
    case downloading
    case paused
    /// Waiting for its turn (Simultaneous Downloads off).
    case queued
    /// kino.pub asked to slow down (429); the next attempt is scheduled.
    case retrying
    /// The app was force quit and the system dropped the transfer: it can only start over.
    case interrupted
  }

  let id: String
  let engine: Engine
  let meta: DownloadMeta
  var progress: Double
  var phase: Phase
  /// Bytes so far and expected; 0 when the engine does not know (HLS knows neither total).
  var bytesWritten: Int64 = 0
  var totalBytes: Int64 = 0
  var speed: Double = 0
  var remaining: TimeInterval?

  var isActive: Bool { phase == .downloading || phase == .retrying }
}

/// A download on disk, ready to play offline.
struct DownloadedTitle: Identifiable {
  enum Source {
    case stream(HLSDownloadedAsset)
    case file(DownloadedFileInfo<DownloadMeta>)
  }

  let id: String
  let meta: DownloadMeta
  let date: Date
  let source: Source

  var localURL: URL {
    switch source {
    case .stream(let asset): asset.localFileURL
    case .file(let info): info.localFileURL
    }
  }

  /// Bytes on disk: a `.movpkg` is a folder, an mp4 a file.
  nonisolated static func diskSize(at url: URL) -> Int64 {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
    if isDirectory.boolValue { return HLSDownloadsStore.directorySize(at: url) }
    let size = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize
    return Int64(size ?? 0)
  }
}

/// How many downloads there are, finished and in flight — the sidebar's «Загружено»
/// count, as «Подписки» has its own (Sasha, 2026-12-02). Its own object so the sidebar
/// redraws when the number changes, not on every progress tick of the center.
@MainActor
final class DownloadsBadge: ObservableObject {
  @Published private(set) var count = 0
  /// Bumps when a download starts, finishes or goes — not on progress. What the
  /// Downloads page redraws its list on; the rows read progress themselves.
  @Published private(set) var revision = 0
  private var signature: [String] = []

  func update(_ value: Int) {
    if value != count { count = value }
  }

  func update(signature value: [String]) {
    guard value != signature else { return }
    signature = value
    revision &+= 1
  }
}

@MainActor
final class DownloadsCenter: ObservableObject {

  @Published private(set) var activities: [DownloadActivity] = [] {
    didSet { publishCounts() }
  }
  @Published private(set) var downloaded: [DownloadedTitle] = [] {
    didSet { publishCounts() }
  }

  /// The sidebar's count and the cards' glyphs — both change only when a download
  /// starts, finishes or goes, so a progress tick republishes neither (the cards' progress
  /// rings read a separate value).
  private func publishCounts() {
    badge.update(activities.count + downloaded.count)
    badge.update(signature: activities.map { "a:\($0.id)" } + downloaded.map { "d:\($0.id)" })
    let entry = { (meta: DownloadMeta) in
      MediaCardDownloadMarks.Entry(itemID: meta.id, season: meta.metadata.season, video: meta.metadata.video)
    }
    MediaCardDownloadMarks.shared.update(downloaded: downloaded.map { entry($0.meta) },
                                         downloading: activities.map { entry($0.meta) })
    // The cards' rings: only the few downloading cards read this, so a tick is cheap.
    MediaCardDownloadMarks.shared.update(progress: activities.map {
      (entry: entry($0.meta), progress: $0.phase == .interrupted ? 0 : $0.progress)
    })
  }
  let badge = DownloadsBadge()

  /// The Activity window's checkbox, as the TV app has it; on by default, as there.
  @Published var simultaneous: Bool {
    didSet {
      guard simultaneous != oldValue else { return }
      UserDefaults.standard.set(simultaneous, forKey: Self.simultaneousKey)
      if simultaneous {
        let waiting = queued
        queued = []
        for id in waiting { activities.first(where: { $0.id == id }).map(resumeNow) }
      }
      rebalance()
    }
  }

  static let simultaneousKey = "downloads.simultaneous"
  private static let queuedKey = "downloads.queued"
  private static let reservationsKey = "downloads.reservedBytes"
  private static let startedWatchedKey = "downloads.startedWatched"

  /// Downloads in flight (`DownloadsLibrary.key`) asked for when already watched: kept
  /// when unfinished downloads of watched episodes are cancelled
  /// (`DownloadsCleanup.cancelWatchedUnfinished`).
  private(set) var startedWatched: Set<String> {
    didSet {
      guard startedWatched != oldValue else { return }
      UserDefaults.standard.set(Array(startedWatched), forKey: Self.startedWatchedKey)
    }
  }

  /// Bytes each started download is expected to take (`HLSDownloadKey` → estimate), so a
  /// second season asked for while the first is still downloading is measured against
  /// what will be left, not what is free now. Kept across launches; dropped once the
  /// download is gone.
  private var reservations: [String: Reservation] {
    didSet {
      if let data = try? JSONEncoder().encode(reservations) {
        UserDefaults.standard.set(data, forKey: Self.reservationsKey)
      }
    }
  }

  private struct Reservation: Codable {
    let bytes: Int64
    let since: Date
  }

  /// Downloads held back by Simultaneous Downloads being off, in the order they wait.
  private var queued: [String] {
    didSet { UserDefaults.standard.set(queued, forKey: Self.queuedKey) }
  }

  private let downloadManager: DownloadManager<DownloadMeta>
  private let hlsManager: HLSAssetDownloadManager
  private let hlsStore: HLSDownloadsStore
  private let filesDatabase: DownloadedFilesDatabase<DownloadMeta>
  private let library: MediaLibraryStore
  private var cancellables = Set<AnyCancellable>()
  private var downloadObservers: [URL: AnyCancellable] = [:]
  private let changes = PassthroughSubject<Void, Never>()

  init(downloadManager: DownloadManager<DownloadMeta>,
       hlsManager: HLSAssetDownloadManager,
       hlsStore: HLSDownloadsStore,
       filesDatabase: DownloadedFilesDatabase<DownloadMeta>,
       library: MediaLibraryStore) {
    self.downloadManager = downloadManager
    self.hlsManager = hlsManager
    self.hlsStore = hlsStore
    self.filesDatabase = filesDatabase
    self.library = library
    simultaneous = UserDefaults.standard.object(forKey: Self.simultaneousKey) as? Bool ?? true
    queued = UserDefaults.standard.stringArray(forKey: Self.queuedKey) ?? []
    startedWatched = Set(UserDefaults.standard.stringArray(forKey: Self.startedWatchedKey) ?? [])
    reservations = UserDefaults.standard.data(forKey: Self.reservationsKey)
      .flatMap { try? JSONDecoder().decode([String: Reservation].self, from: $0) } ?? [:]

    downloadManager.$activeDownloads
      .receive(on: DispatchQueue.main)
      .sink { [weak self] downloads in
        MainActor.assumeIsolated { self?.observe(downloads) }
      }
      .store(in: &cancellables)
    hlsManager.objectWillChange
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        MainActor.assumeIsolated { self?.changes.send() }
      }
      .store(in: &cancellables)
    // Progress arrives many times a second per download; the lists redraw at most four.
    changes
      .throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)
      .sink { [weak self] in
        MainActor.assumeIsolated { self?.rebuild() }
      }
      .store(in: &cancellables)
    // Low Power Mode or heat coming and going changes what the Downloads UI says.
    for name in [Notification.Name.NSProcessInfoPowerStateDidChange,
                 ProcessInfo.thermalStateDidChangeNotification] {
      NotificationCenter.default.publisher(for: name)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
          MainActor.assumeIsolated { self?.updateHeldBack() }
        }
        .store(in: &cancellables)
    }
    rebuild()
    reloadDownloaded()
  }

  // MARK: - Held back

  /// Set while running downloads get no bytes and the device is in a state the system
  /// holds transfers in (`DownloadHoldReason`): the Downloads UI says they continue once
  /// that passes. Nil otherwise, and for the first seconds of any start.
  @Published private(set) var heldBack: DownloadHoldReason?

  /// When each running download was first seen with no bytes yet.
  private var stalledSince: [String: Date] = [:]
  private var heldBackCheck: Task<Void, Never>?
  private static let heldBackGrace: TimeInterval = 8

  private func updateHeldBack() {
    let now = Date()
    let stalled = activities.filter {
      $0.phase == .downloading && $0.speed <= 0 && $0.bytesWritten == 0 && $0.progress < 0.999
    }
    let ids = Set(stalled.map(\.id))
    stalledSince = stalledSince.filter { ids.contains($0.key) }
    for id in ids where stalledSince[id] == nil { stalledSince[id] = now }
    let waiting = stalledSince.values.contains { now.timeIntervalSince($0) >= Self.heldBackGrace }
    let reason = waiting ? DownloadHoldReason.current() : nil
    if reason != heldBack { heldBack = reason }
    // Nothing changes while a download waits, so look again a little later.
    heldBackCheck?.cancel()
    if !ids.isEmpty {
      heldBackCheck = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(Self.heldBackGrace))
        guard !Task.isCancelled else { return }
        self?.updateHeldBack()
      }
    }
  }

  // MARK: - Reading

  /// Downloads running or waiting — what the Mac's sidebar button and the Activity
  /// window show.
  var hasActivity: Bool { !activities.isEmpty }

  var isAnyActive: Bool { activities.contains(where: \.isActive) }

  /// Something «Resume Downloads» would continue (an interrupted one needs Retry).
  var isAnyResumable: Bool { activities.contains { $0.phase == .paused || $0.phase == .queued } }

  /// One fraction for everything in flight, for a progress ring.
  var overallProgress: Double {
    let running = activities.filter { $0.phase != .interrupted }
    guard !running.isEmpty else { return 0 }
    return running.map(\.progress).reduce(0, +) / Double(running.count)
  }

  // MARK: - Space

  /// Bytes the downloads already started still have to write.
  var committedBytes: Int64 {
    var live: [String: DownloadActivity] = [:]
    for activity in activities where activity.phase != .interrupted {
      live[HLSDownloadKey.make(for: activity.meta)] = activity
    }
    var total: Int64 = 0
    for (key, activity) in live {
      let expected = activity.totalBytes > 0 ? activity.totalBytes : reservations[key]?.bytes ?? 0
      let written = activity.bytesWritten > 0
        ? activity.bytesWritten : Int64(Double(expected) * activity.progress)
      total += max(0, expected - written)
    }
    // Started a moment ago, not running yet.
    for (key, reservation) in reservations where live[key] == nil { total += reservation.bytes }
    return total
  }

  /// What new downloads may take: free space, less what running ones will still write
  /// and the headroom the system keeps.
  var freeBytesForNewDownloads: Int64 {
    DownloadSpace.availableBytes() - DownloadSpace.headroom - committedBytes
  }

  /// True when `meta` is downloaded or already on its way, so it needs no new space.
  func isDownloadedOrActive(_ meta: DownloadMeta) -> Bool {
    let key = HLSDownloadKey.make(for: meta)
    return isLiveOrStarting(key)
      || activities.contains { HLSDownloadKey.make(for: $0.meta) == key }
      || downloaded.contains { HLSDownloadKey.make(for: $0.meta) == key }
  }

  /// True when one playable is on its way: being handed to an engine, or held by one.
  /// Asks the engines, not `activities`, which is rebuilt a quarter of a second later —
  /// a second start in that gap made a second copy («Раскопки» 1×06 twice, 2026-12-10).
  func isLiveOrStarting(itemID: Int, season: Int?, video: Int?) -> Bool {
    isLiveOrStarting("\(itemID)|\(video.map(String.init) ?? "-")|\(season.map(String.init) ?? "-")")
  }

  /// By `HLSDownloadKey`.
  private func isLiveOrStarting(_ key: String) -> Bool {
    starting.contains(key)
      || hlsManager.activeDownloads.contains { HLSDownloadKey.make(for: $0.meta) == key }
      || downloadManager.activeDownloads.values.contains { HLSDownloadKey.make(for: $0.metadata) == key }
  }

  /// Playables handed to `start` whose engine has not taken them yet (links, sidecars).
  private var starting: Set<String> = []

  /// Reservations whose download is gone — finished, cancelled, failed. One not running
  /// yet keeps its place for a minute, while its links and playlist load.
  private func pruneReservations() {
    let live = Set(activities.map { HLSDownloadKey.make(for: $0.meta) })
    let stale = reservations.filter { key, reservation in
      !live.contains(key) && reservation.since.timeIntervalSinceNow < -60
    }
    guard !stale.isEmpty else { return }
    for key in stale.keys { reservations[key] = nil }
  }

  // MARK: - Starting

  /// Starts downloading `file` of a playable: offline HLS where the platform has it (all
  /// dubs and subtitles stay switchable), the mp4 otherwise or when HLS refuses. Waits its
  /// turn when Simultaneous Downloads is off and something is already downloading.
  /// Sidecar SRTs are fetched while online and rewritten onto `meta` before the transfer.
  /// `estimatedBytes` (from `DownloadSpace`) is held against free space until the
  /// download ends; the caller has checked it fits.
  /// The returned task ends once the transfer has been handed to its engine.
  @discardableResult
  func start(meta: DownloadMeta, file: FileInfo, estimatedBytes: Int64 = 0) -> Task<Void, Never> {
    guard FeatureFlags.downloadsEnabled else { return Task {} }
    let key = HLSDownloadKey.make(for: meta)
    // Already on its way (another button, Automatic Downloads, a notification's action):
    // one copy per playable.
    guard !isLiveOrStarting(key) else { return Task {} }
    starting.insert(key)
    // Asked for after it was watched — a rewatch offline: «watched» must not cancel it.
    let libraryKey = DownloadsLibrary.key(meta)
    if DownloadWatched.keys(of: [meta]).contains(libraryKey) {
      startedWatched.insert(libraryKey)
    }
    if estimatedBytes > 0 {
      reservations[HLSDownloadKey.make(for: meta)] = Reservation(bytes: estimatedBytes, since: Date())
    }
    let waits = !simultaneous && isAnyActive
    return Task { @MainActor in
      defer { starting.remove(key) }
      let ready = await SubtitleSidecarStore.localize(meta)
      // The Mac too: its mp4 downloads never finished (kino.pub's CDN cuts each response
      // at ~60 s and answers deep resumes with 504 or nothing, «Раскопки» 2026-12-11),
      // while HLS segments are short requests that all finish.
#if os(iOS) || os(visionOS) || os(macOS)
      if let hls = URL(string: file.url.hls4), !file.url.hls4.isEmpty {
        let result = await hlsManager.startDownload(meta: ready, hlsURL: hls, startPaused: waits)
        switch result {
        case .started:
          if waits { enqueue(HLSDownloadKey.make(for: ready)) }
        case .alreadyDownloading, .alreadyDownloaded:
          return
        case .failed(let reason):
          Logger.app.error("[DOWNLOADS] HLS refused \(ready.notificationTitle): \(reason); trying the file")
          startFile(meta: ready, file: file, waits: waits)
        }
        return
      }
#endif
      startFile(meta: ready, file: file, waits: waits)
    }
  }

#if os(macOS)
  /// mp4 downloads the Mac started before it downloaded HLS: they never finished (the
  /// CDN cuts every response at ~60 s and answers deep resumes with 504 or an empty
  /// body), so each starts over as HLS from a fresh copy of its file's links (`resolve`).
  /// One whose file kino.pub no longer gives is left as it is.
  func moveFileDownloadsToStreams(resolve: @MainActor (URL, DownloadMeta) async -> FileInfo?) async {
    let files = downloadManager.activeDownloads.values.sorted { $0.metadata.notificationTitle < $1.metadata.notificationTitle }
    for download in files {
      let url = download.url
      guard let file = await resolve(url, download.metadata), !file.url.hls4.isEmpty,
            downloadManager.activeDownloads[url] === download else { continue }
      Logger.app.info("[DOWNLOADS] \(download.metadata.notificationTitle): mp4 → HLS")
      queued.removeAll { $0 == url.absoluteString }
      downloadManager.removeDownload(for: url)
      await start(meta: download.metadata, file: file).value
    }
  }
#endif

  private func startFile(meta: DownloadMeta, file: FileInfo, waits: Bool) {
    guard let url = URL(string: file.url.http), !file.url.http.isEmpty else {
      Logger.app.error("[DOWNLOADS] no link to download \(meta.notificationTitle)")
      return
    }
    guard downloadManager.activeDownloads[url] == nil else { return }
    let key = HLSDownloadKey.make(for: meta)
    guard !downloadManager.activeDownloads.values.contains(where: { HLSDownloadKey.make(for: $0.metadata) == key }) else {
      return
    }
    let download = downloadManager.startDownload(url: url, withMetadata: meta)
    if waits {
      download.pause()
      enqueue(url.absoluteString)
    }
  }

  private func enqueue(_ id: String) {
    if !queued.contains(id) { queued.append(id) }
    changes.send()
  }

  // MARK: - Controls

  func pause(_ activity: DownloadActivity) {
    queued.removeAll { $0 == activity.id }
    switch activity.engine {
    case .stream(let key): hlsManager.pauseDownload(key: key)
    case .file(let url): downloadManager.activeDownloads[url]?.pause()
    }
    changes.send()
  }

  /// Continues a paused download — or lines it up next, when only one may run at a time.
  func resume(_ activity: DownloadActivity) {
    if activity.phase == .interrupted {
      retry(activity)
      return
    }
    if !simultaneous, activities.contains(where: { $0.isActive && $0.id != activity.id }) {
      queued.removeAll { $0 == activity.id }
      queued.insert(activity.id, at: 0)
      changes.send()
      return
    }
    queued.removeAll { $0 == activity.id }
    resumeNow(activity)
  }

  private func resumeNow(_ activity: DownloadActivity) {
    switch activity.engine {
    case .stream(let key): hlsManager.resumeDownload(key: key)
    case .file(let url): downloadManager.activeDownloads[url]?.resume()
    }
    changes.send()
  }

  /// Stops a download and throws away what it fetched.
  func cancel(_ activity: DownloadActivity) {
    queued.removeAll { $0 == activity.id }
    AutoContinueDownloads.forget(activity.meta)
    switch activity.engine {
    case .stream(let key):
      if activity.phase == .interrupted {
        hlsManager.dismissInterrupted(key)
      } else {
        hlsManager.cancelDownload(key: key)
      }
    case .file(let url):
      downloadManager.removeDownload(for: url)
    }
    changes.send()
  }

  func retry(_ activity: DownloadActivity) {
    guard case .stream(let key) = activity.engine else { return }
    hlsManager.retryInterrupted(key)
  }

  /// «Pause Downloads»: everything stops where it is.
  func pauseAll() {
    queued = []
    hlsManager.pauseAll()
    downloadManager.pauseAll()
    changes.send()
  }

  /// «Resume Downloads»: everything paused continues (one at a time when that is the rule).
  func resumeAll() {
    for activity in activities where activity.phase == .paused || activity.phase == .queued {
      if simultaneous {
        resumeNow(activity)
      } else if !queued.contains(activity.id) {
        queued.append(activity.id)
      }
    }
    changes.send()
  }

  /// The download in flight for one playable (`season` nil for a film's video).
  func activity(itemID: Int, season: Int?, video: Int?) -> DownloadActivity? {
    activities.first {
      $0.meta.id == itemID && $0.meta.metadata.season == season && $0.meta.metadata.video == video
    }
  }

  /// The finished download of one playable.
  func downloadedTitle(itemID: Int, season: Int?, video: Int?) -> DownloadedTitle? {
    downloaded.first {
      $0.meta.id == itemID && $0.meta.metadata.season == season && $0.meta.metadata.video == video
    }
  }

  /// Every download, finished or not — the Downloads menu's «Удалить все загрузки».
  func deleteAll() {
    for activity in activities { cancel(activity) }
    for title in downloaded { remove(title) }
    reloadDownloaded()
  }

  /// Several finished downloads at once, one reload at the end.
  func delete(_ titles: [DownloadedTitle]) {
    guard !titles.isEmpty else { return }
    for title in titles { remove(title) }
    reloadDownloaded()
  }

  // MARK: - On disk

  func reloadDownloaded() {
#if DEBUG
    // `-PIRATICDownloadsFixture YES`: the page filled from Home's cached cards, for
    // screenshots in a simulator that cannot download HLS. After launch, so the
    // context the fixture reads is built.
    if DownloadsFixture.isOn {
      Task { @MainActor in
        let fixture = DownloadsFixture.make()
        self.downloaded = fixture.downloaded
        self.activities = fixture.activities
      }
      return
    }
#endif
    var titles: [DownloadedTitle] = []
    for asset in hlsStore.readData() where asset.fileExists {
      titles.append(DownloadedTitle(id: "hls:" + asset.relativePath, meta: asset.meta,
                                    date: asset.downloadDate, source: .stream(asset)))
    }
    for info in filesDatabase.readData() ?? []
    where FileManager.default.fileExists(atPath: info.localFileURL.path) {
      titles.append(DownloadedTitle(id: "file:" + info.originalURL.absoluteString, meta: info.metadata,
                                    date: info.downloadDate, source: .file(info)))
    }
    downloaded = titles.sorted { $0.date > $1.date }
  }

  func delete(_ title: DownloadedTitle) {
    remove(title)
    reloadDownloaded()
  }

  private func remove(_ title: DownloadedTitle) {
    // Gone, so no longer Automatic Downloads': the same episode downloaded again by
    // hand is the viewer's, not swept once watched.
    AutoContinueDownloads.forget(title.meta)
    switch title.source {
    case .stream(let asset): hlsStore.remove(asset)
    case .file(let info): filesDatabase.remove(fileInfo: info)
    }
    library.deleteDownload(itemId: title.meta.id, video: title.meta.metadata.video,
                           season: title.meta.metadata.season)
  }

  // MARK: - Building the list

  private func observe(_ downloads: [URL: Download<DownloadMeta>]) {
    downloadObservers = downloadObservers.filter { downloads[$0.key] != nil }
    for (url, download) in downloads where downloadObservers[url] == nil {
      downloadObservers[url] = download.objectWillChange
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
          MainActor.assumeIsolated { self?.changes.send() }
        }
    }
    changes.send()
  }

  private func rebuild() {
#if DEBUG
    if DownloadsFixture.isOn { return }
#endif
    removeDuplicateFiles()
    var rows: [DownloadActivity] = []
    for hls in hlsManager.activeDownloads {
      let phase: DownloadActivity.Phase =
        hls.isWaitingToRetry ? .retrying
        : hls.isPaused ? (queued.contains(hls.id) ? .queued : .paused)
        : .downloading
      rows.append(DownloadActivity(id: hls.id, engine: .stream(key: hls.id), meta: hls.meta,
                                   progress: Double(hls.progress), phase: phase,
                                   speed: hls.speed, remaining: hls.remaining))
    }
    for lost in hlsManager.interrupted {
      rows.append(DownloadActivity(id: lost.id, engine: .stream(key: lost.id), meta: lost.meta,
                                   progress: 0, phase: .interrupted))
    }
    for download in downloadManager.activeDownloads.values.sorted(by: { $0.url.absoluteString < $1.url.absoluteString }) {
      let id = download.url.absoluteString
      let phase: DownloadActivity.Phase = switch download.state {
      case .inProgress: .downloading
      case .paused: queued.contains(id) ? .queued : .paused
      case .queued, .notStarted: .queued
      }
      rows.append(DownloadActivity(id: id, engine: .file(download.url), meta: download.metadata,
                                   progress: Double(download.progress), phase: phase,
                                   bytesWritten: download.bytesWritten, totalBytes: download.totalBytes,
                                   speed: download.speed, remaining: download.remainingTime))
    }
    // Waiting ones in the order they wait, after whatever runs.
    let order = Dictionary(queued.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    // Episodes by number, not by text: «S1E10» sorted before «S1E2» (Sasha 2026-12-07).
    rows.sort { lhs, rhs in
      let l = (order[lhs.id] ?? -1, lhs.meta.localizedTitle, lhs.meta.metadata.season ?? 0, lhs.meta.metadata.video ?? 0)
      let r = (order[rhs.id] ?? -1, rhs.meta.localizedTitle, rhs.meta.metadata.season ?? 0, rhs.meta.metadata.video ?? 0)
      return l < r
    }
    let finishedSomething = rows.count < activities.count
    if rows != activities { activities = rows }
    // Forget waiting ids whose download is gone (finished, cancelled elsewhere).
    let live = Set(rows.map(\.id))
    if queued.contains(where: { !live.contains($0) }) { queued.removeAll { !live.contains($0) } }
    // Gone (finished, cancelled): no longer kept from the watched sweep. Not while one is
    // still being handed over, which is in no list yet.
    if starting.isEmpty {
      let inFlight = Set(rows.map { DownloadsLibrary.key($0.meta) })
      if !startedWatched.isSubset(of: inFlight) { startedWatched.formIntersection(inFlight) }
    }
    if finishedSomething { reloadDownloaded() }
    pruneReservations()
    rebalance()
    updateHeldBack()
  }

  /// Two mp4 downloads of one playable — each start fetched fresh signed links, so the
  /// URL, the manager's key, differed (2026-12-10). The furthest along stays.
  private func removeDuplicateFiles() {
    let byKey = Dictionary(grouping: downloadManager.activeDownloads.values) { HLSDownloadKey.make(for: $0.metadata) }
    for (key, copies) in byKey where copies.count > 1 {
      let keep = copies.max { lhs, rhs in
        (lhs.progress, lhs.state == .inProgress ? 1 : 0) < (rhs.progress, rhs.state == .inProgress ? 1 : 0)
      }
      for copy in copies where copy !== keep {
        Logger.app.info("[DOWNLOADS] duplicate of \(key) dropped: \(copy.url.absoluteString)")
        queued.removeAll { $0 == copy.url.absoluteString }
        downloadManager.removeDownload(for: copy.url)
      }
    }
  }

  /// Simultaneous Downloads off: one runs, the rest wait; when it ends the next starts —
  /// also in the background, where a finished task wakes the app.
  private func rebalance() {
    guard !simultaneous else { return }
    let running = activities.filter(\.isActive)
    if running.count > 1 {
      for extra in running.dropFirst() {
        switch extra.engine {
        case .stream(let key): hlsManager.pauseDownload(key: key)
        case .file(let url): downloadManager.activeDownloads[url]?.pause()
        }
        if !queued.contains(extra.id) { queued.insert(extra.id, at: 0) }
      }
      changes.send()
    } else if running.isEmpty, let next = queued.first,
              let activity = activities.first(where: { $0.id == next }) {
      queued.removeFirst()
      resumeNow(activity)
    }
  }
}

#if DEBUG
/// Fake downloads made of real titles from Home's cache, so their pictures load.
@MainActor
enum DownloadsFixture {
  static var isOn: Bool { UserDefaults.standard.bool(forKey: "PIRATICDownloadsFixture") }

  /// The first set made, kept: rebuilt on each reload it followed Home's cache as it
  /// changed, and the cards on screen no longer matched the page (simulator).
  private static var made: (downloaded: [DownloadedTitle], activities: [DownloadActivity])?

  static func make() -> (downloaded: [DownloadedTitle], activities: [DownloadActivity]) {
    if let made { return made }
    let result = build()
    if !result.downloaded.isEmpty { made = result }
    return result
  }

  private static func build() -> (downloaded: [DownloadedTitle], activities: [DownloadActivity]) {
    let cards = AppContext.shared.contentStore.allCards
    var seen = Set<Int>()
    let unique = cards.filter { seen.insert($0.itemID).inserted && $0.itemID > 0 }
    let series = Array(unique.filter(\.isSeries).prefix(3))
    let films = Array(unique.filter { !$0.isSeries }.prefix(2))
    var downloaded: [DownloadedTitle] = []
    var activities: [DownloadActivity] = []
    var date = Date().addingTimeInterval(-3600)
    func meta(_ card: MediaCard, season: Int?, episode: Int?) -> DownloadMeta {
      DownloadMeta(id: card.itemID, files: [], originalTitle: card.title, localizedTitle: card.title,
                   imageUrl: card.posterURL,
                   metadata: WatchingMetadata(id: card.itemID, video: episode ?? 1, season: season),
                   quality: "1080p", episode: season.map { "S\($0)E\(episode ?? 1)" })
        .described(posterUrl: card.posterURL, stillUrl: nil,
                   episodeTitle: season.map { _ in "Серия \(episode ?? 1)" },
                   durationSeconds: season == nil ? 6_360 : 2_400, year: card.year)
    }
    func title(_ meta: DownloadMeta) -> DownloadedTitle? {
      let json: [String: Any] = [
        "originalURL": "https://example.invalid/\(meta.id)-\(meta.metadata.season ?? 0)-\(meta.metadata.video ?? 0).mp4",
        "localFilename": "fixture-\(meta.id)-\(meta.metadata.video ?? 0).mp4",
        "downloadDate": date.timeIntervalSinceReferenceDate,
        "metadata": (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(meta))) ?? [:]
      ]
      date = date.addingTimeInterval(-5400)
      guard let data = try? JSONSerialization.data(withJSONObject: json),
            let info = try? JSONDecoder().decode(DownloadedFileInfo<DownloadMeta>.self, from: data) else { return nil }
      return DownloadedTitle(id: "file:\(info.originalURL.absoluteString)", meta: meta,
                             date: info.downloadDate, source: .file(info))
    }
    for (index, card) in series.enumerated() {
      let episodes = index == 0 ? [(1, 1), (1, 2), (2, 1), (2, 2)] : [(1, index + 1)]
      for (season, episode) in episodes {
        if let made = title(meta(card, season: season, episode: episode)) { downloaded.append(made) }
      }
      if index == 0 {
        let going = meta(card, season: 2, episode: 3)
        activities.append(DownloadActivity(id: "fixture-active", engine: .file(URL(string: "https://example.invalid/a.mp4")!),
                                           meta: going, progress: 0.42, phase: .downloading,
                                           bytesWritten: 420_000_000, totalBytes: 1_000_000_000, speed: 0,
                                           remaining: 300))
      }
    }
    for card in films {
      if let made = title(meta(card, season: nil, episode: nil)) { downloaded.append(made) }
    }
    return (downloaded, activities)
  }
}
#endif
