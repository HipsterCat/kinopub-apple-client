//
//  DiagnosticReports.swift
//  PiraticLogging
//
//  What the system itself measured about this app on a viewer's device: hangs, crashes,
//  CPU / disk exceptions (MetricKit `MXDiagnosticPayload`) and the daily launch, hang-rate
//  and responsiveness histograms (`MXMetricPayload`). Apple's own instrument, no SDK, no
//  server: the payloads are kept as JSON on the device and shared by hand from
//  Settings › Advanced › Diagnostics, the way the network log is.
//
//  Why: a hang on a phone launched from the Home Screen (no Xcode attached) leaves no
//  trace we could read. A hang of 250 ms or more comes back here on the next launch with
//  the main thread's call stack, symbolicated by `xcrun atos` against the build's dSYM.
//
//  Launch is measured up to the first Home content, not the first frame
//  (`beginLaunchToContent` / `finishLaunchToContent`): the viewer waits for the shelves,
//  and that wait lands in `MXAppLaunchMetric.histogrammedExtendedLaunch`.
//
//  MetricKit is not in the tvOS SDK; on tvOS every call here does nothing.
//

import Foundation
import OSLog
import Synchronization
#if canImport(MetricKit) && !os(tvOS)
import MetricKit
#endif

public enum DiagnosticReports {

  /// Application Support, not Caches: tvOS / iOS may purge Caches before anyone reads it.
  public static var directory: URL {
    URL.applicationSupportDirectory.appending(path: "DiagnosticReports", directoryHint: .isDirectory)
  }

  /// Payloads come at most once a day (metrics) or once per event (diagnostics); this is
  /// weeks of history at a few KB to a few hundred KB each.
  static let keptFiles = 60

  private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "piratic",
                                  category: "diagnostics")
  private static let fileChanges = Mutex(())

  /// Newest first.
  public static func reportFiles() -> [URL] {
    let keys: [URLResourceKey] = [.contentModificationDateKey]
    let files = (try? FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: keys)) ?? []
    return files
      .filter { $0.pathExtension == "json" }
      .sorted { modified($0) > modified($1) }
  }

  private static func modified(_ url: URL) -> Date {
    (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
  }

  public static func reportDate(_ url: URL) -> Date? {
    let stamp = url.deletingPathExtension().lastPathComponent.split(separator: "-", maxSplits: 1).last
    guard let stamp else { return nil }
    return try? Date(String(stamp), strategy: .iso8601.timeSeparator(.omitted))
  }

  public static func clear() -> Bool {
    fileChanges.withLock { _ in
      var success = true
      for url in reportFiles() {
        do {
          try FileManager.default.removeItem(at: url)
        } catch {
          success = false
          log.error("Diagnostic report not removed: \(error.localizedDescription)")
        }
      }
      return success
    }
  }

  static func write(_ data: Data, name: String) {
    fileChanges.withLock { _ in
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: name), options: .atomic)
      } catch {
        log.error("Diagnostic report not saved: \(error.localizedDescription)")
      }
      for stale in reportFiles().dropFirst(keptFiles) {
        try? FileManager.default.removeItem(at: stale)
      }
    }
  }

  static func fileStamp(_ date: Date) -> String {
    // No colons: a file name, and the Files app shows them as slashes.
    date.ISO8601Format(Date.ISO8601FormatStyle(timeSeparator: .omitted))
  }

#if canImport(MetricKit) && !os(tvOS)
  private static let subscriber = Subscriber()
#endif

  /// Once, from `App.init`. Payloads delivered while the app was not running arrive
  /// right after this, on a background queue.
  @MainActor
  public static func start() {
#if canImport(MetricKit) && !os(tvOS)
    MXMetricManager.shared.add(subscriber)
#endif
  }

  // MARK: - Launch to first content

  private static let launchTaskID = "home.firstContent"
  @MainActor private static var launchExtended = false

  /// From `App.init`, before the first frame: the system then counts launch until
  /// `finishLaunchToContent`, not until the first frame (which is only a skeleton).
  @MainActor
  public static func beginLaunchToContent() {
#if os(iOS) || os(visionOS)
    do {
      try MXMetricManager.extendLaunchMeasurement(forTaskID: MXLaunchTaskID(rawValue: launchTaskID))
      launchExtended = true
    } catch {
      log.info("Extended launch not measured: \(error.localizedDescription)")
    }
#endif
  }

  /// Home has its first content. Safe to call more than once; only the first counts.
  @MainActor
  public static func finishLaunchToContent() {
#if os(iOS) || os(visionOS)
    guard launchExtended else { return }
    launchExtended = false
    try? MXMetricManager.finishExtendedLaunchMeasurement(forTaskID: MXLaunchTaskID(rawValue: launchTaskID))
#endif
  }
}

#if canImport(MetricKit) && !os(tvOS)
/// MetricKit calls these on its own queue. Each payload goes to disk as Apple's JSON
/// (`jsonRepresentation()`), named by the end of the window it covers so a payload
/// delivered twice overwrites itself.
private final class Subscriber: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
  private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "piratic", category: "diagnostics")

  func didReceive(_ payloads: [MXDiagnosticPayload]) {
    for payload in payloads {
      let hangs = payload.hangDiagnostics ?? []
      let longest = hangs.map { $0.hangDuration.converted(to: .seconds).value }.max() ?? 0
      let crashes = payload.crashDiagnostics?.count ?? 0
      log.notice("MetricKit diagnostics: \(hangs.count) hangs, longest \(longest, format: .fixed(precision: 2)) s; \(crashes) crashes")
      DiagnosticReports.write(payload.jsonRepresentation(),
                              name: "diagnostics-\(DiagnosticReports.fileStamp(payload.timeStampEnd)).json")
    }
  }

  func didReceive(_ payloads: [MXMetricPayload]) {
    for payload in payloads {
      log.notice("MetricKit metrics: \(payload.timeStampBegin) – \(payload.timeStampEnd)")
      DiagnosticReports.write(payload.jsonRepresentation(),
                              name: "metrics-\(DiagnosticReports.fileStamp(payload.timeStampEnd)).json")
    }
  }
}
#endif
