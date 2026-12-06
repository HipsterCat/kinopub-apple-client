//
//  AdvancedSettingsPane.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import PiraticMetadata
import KinoPubBackend
import PiraticMedia
import PiraticLogging

#if !os(tvOS)
struct AdvancedSettingsPane: View {
  @AppStorage(DiagnosticsSettings.activityOverlayKey) private var showsActivityOverlay = false
  @AppStorage(DiagnosticsSettings.remoteLoggingKey) private var streamsToPulse = false
  @State private var workerAdminToken = WorkerImageAdminTokenStore.token ?? ""
#if DEBUG && os(macOS)
  @Environment(\.openWindow) private var openWindow
#endif

  var body: some View {
    Form {
      Section {
        NavigationLink("Storage & Data", value: SettingsDetailRoute.storage)
      }

      Section {
        NavigationLink("Network log", value: SettingsDetailRoute.networkLog)
        DiagnosticReportsRow()
        NavigationLink("Feature flags", value: SettingsDetailRoute.featureFlags)
        Toggle("Show in-flight requests", isOn: $showsActivityOverlay)
        Toggle("Stream to Pulse on Mac", isOn: $streamsToPulse)
#if DEBUG
        NavigationLink("Stream survey", value: SettingsDetailRoute.streamSurvey)
        NavigationLink("Type Styles", value: SettingsDetailRoute.typeStyles)
#endif
      } header: {
        Text("Diagnostics")
      } footer: {
        Text("The log keeps every request with its headers, body and timing for 14 days on this device. Nothing leaves the device unless you switch on streaming; tokens are redacted before they are written either way. Streaming finds the Pulse app on the same network and connects to it — the first time, the system will ask for local network access.")
      }
      .onChange(of: streamsToPulse) { _, isOn in
        NetworkDiagnostics.setRemoteLoggingEnabled(isOn)
      }

      Section {
        SecureField("Worker admin token", text: $workerAdminToken)
          .textContentType(.password)
          .onSubmit { WorkerImageAdminTokenStore.token = workerAdminToken }
          .onChange(of: workerAdminToken) { _, new in
            WorkerImageAdminTokenStore.token = new
          }
      } header: {
        Text("TMDB proxy admin")
      } footer: {
        Text("Bearer token for POST /admin/* on the metadata worker. Stored in Keychain on this device. When set, the detail page toolbar shows an info button before ⋯.")
      }

#if DEBUG
      Section {
#if os(macOS)
        Button("UI Lab — Adaptable Sidebar") {
          openWindow(id: UILabWindow.id, value: UILabChrome.adaptableSidebar)
        }
        Button("UI Lab — Navigation Split") {
          openWindow(id: UILabWindow.id, value: UILabChrome.navigationSplit)
        }
#else
        NavigationLink("UI Lab — Adaptable Sidebar", value: SettingsDetailRoute.uiLab(.adaptableSidebar))
        NavigationLink("UI Lab — Navigation Split", value: SettingsDetailRoute.uiLab(.navigationSplit))
#endif
        NavigationLink("UI Lab — Library Sidebar", value: SettingsDetailRoute.libraryLab)
        NavigationLink("Player cases", value: SettingsDetailRoute.playerCases)
      } header: {
        Text("UI Lab")
      } footer: {
        Text("DEBUG only. Navigation Split is the current candidate. On Search, switch Filter axis: Accessory Chips (Photos-style glass row under the field) vs Toolbar Menus (Settings-style scope + icon menus).")
      }
#endif
    }
    .formStyle(.grouped)
  }
}

/// The system's own hang, crash and launch-time reports (MetricKit), as JSON files for
/// AirDrop or Mail. A hang comes with the main thread's stack; `xcrun atos` against the
/// build's dSYM turns its addresses into names.
private struct DiagnosticReportsRow: View {
  @State private var files: [URL] = []

  var body: some View {
    ShareLink(items: files) {
      LabeledContent("Hang & crash reports", value: files.count, format: .number)
    }
    .disabled(files.isEmpty)
    .task { files = DiagnosticReports.reportFiles() }
  }
}

#endif

/// Shared by the iOS / macOS section and the tvOS row.
enum APIHostStatusText {
  static func outcome(_ outcome: APIHostPool.Outcome?) -> String {
    guard let outcome else { return String(localized: "Not used yet") }
    let time = outcome.date.formatted(date: .omitted, time: .shortened)
    switch outcome.kind {
    case .answered(let status):
      return String(localized: "Answered \(status) at \(time)")
    case .failed(let reason):
      return String(localized: "Failed (\(reason)) at \(time)")
    }
  }

  static func footer(_ snapshot: APIHostPool.Snapshot) -> String {
    let rule = String(localized: "Requests go to the checked server. When it cannot be reached or answers 502–504, the request moves to the next one, and the server that answers stays in use, after a relaunch too.")
    guard let last = snapshot.lastSwitch else { return rule }
    let time = last.date.formattedForDisplay(.init(date: .abbreviated, time: .shortened, locale: AppLanguage.lookupLocale.systemClock))
    return rule + "\n" + String(localized: "Last switch: \(last.from) → \(last.to) (\(last.reason)), \(time).")
  }
}

/// One timed request to each API host, side by side: any HTTP answer, even 401 without a
/// token, means the host is up. Nothing is recorded in `APIHostPool` — a check is not a
/// failure of real traffic, and it must not move the app to another host.
@MainActor
@Observable
final class APIHostProbe {
  struct Result: Equatable {
    let milliseconds: Int?
    var isReachable: Bool { milliseconds != nil }
    var text: String {
      guard let milliseconds else { return String(localized: "Settings_Network_NoAnswer") }
      return String(format: String(localized: "Settings_Network_Milliseconds %lld"), Int64(milliseconds))
    }
  }

  private(set) var results: [String: Result] = [:]
  private(set) var isRunning = false

  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = 8
    configuration.timeoutIntervalForResource = 8
    return URLSession(configuration: configuration)
  }()

  func run(_ hosts: [APIHostPool.Host]) async {
    guard !isRunning else { return }
    isRunning = true
    results = [:]
    await withTaskGroup(of: (String, Result).self) { group in
      for host in hosts {
        group.addTask { (host.id, await Self.time(host)) }
      }
      for await (id, result) in group {
        withAnimation { results[id] = result }
      }
    }
    isRunning = false
  }

  nonisolated private static func time(_ host: APIHostPool.Host) async -> Result {
    var request = URLRequest(url: host.url.appendingPathComponent("v1/types"))
    request.httpMethod = "GET"
    let start = ContinuousClock.now
    do {
      let (_, response) = try await session.data(for: request)
      guard response is HTTPURLResponse else { return Result(milliseconds: nil) }
      let elapsed = ContinuousClock.now - start
      let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
      return Result(milliseconds: max(ms, 1))
    } catch {
      return Result(milliseconds: nil)
    }
  }
}
