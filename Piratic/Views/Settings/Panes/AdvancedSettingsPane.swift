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
  @State private var reportCount = 0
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
        NavigationLink(value: SettingsDetailRoute.diagnosticReports) {
          LabeledContent("Hang & crash reports", value: reportCount, format: .number)
        }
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
#if !os(macOS)
        NavigationLink("UI Lab — Adaptable Sidebar", value: SettingsDetailRoute.uiLab(.adaptableSidebar))
        NavigationLink("UI Lab — Navigation Split", value: SettingsDetailRoute.uiLab(.navigationSplit))
#endif
        NavigationLink("UI Lab — Library Sidebar", value: SettingsDetailRoute.libraryLab)
        NavigationLink("Player cases", value: SettingsDetailRoute.playerCases)
      } header: {
        Text("UI Lab")
      } footer: {
#if os(macOS)
        SettingsGroupFooter {
          EmptyView()
        } buttons: {
          Button("UI Lab — Adaptable Sidebar") {
            openWindow(id: UILabWindow.id, value: UILabChrome.adaptableSidebar)
          }
          Button("UI Lab — Navigation Split") {
            openWindow(id: UILabWindow.id, value: UILabChrome.navigationSplit)
          }
        }
#else
        Text("DEBUG only. Navigation Split is the current candidate. On Search, switch Filter axis: Accessory Chips (Photos-style glass row under the field) vs Toolbar Menus (Settings-style scope + icon menus).")
#endif
      }
#endif
    }
    .formStyle(.grouped)
    .onAppear { reportCount = DiagnosticReports.reportFiles().count }
  }
}

struct DiagnosticReportsPane: View {
  @State private var files: [URL]?
  @State private var selection: Set<URL> = []
  @State private var isSelecting = false
  @State private var query = ""
  @State private var confirmsClear = false
  @State private var clearFailed = false

  private var visibleFiles: [URL] {
    (files ?? []).filter {
      query.isEmpty || $0.lastPathComponent.localizedStandardContains(query)
    }
  }

  private var selectedFiles: [URL] {
    (files ?? []).filter { selection.contains($0) }
  }

  var body: some View {
    Group {
      if let files {
        if files.isEmpty {
          ContentUnavailableView("No diagnostic reports", systemImage: "doc.text.magnifyingglass")
        } else {
#if os(macOS)
          if isSelecting {
            VStack(spacing: 0) {
              reportList
              SettingsGroupFooter {
                EmptyView()
              } buttons: {
                Button("Select All") { selection.formUnion(visibleFiles) }
                  .disabled(visibleFiles.allSatisfy(selection.contains))
                  .keyboardShortcut("a", modifiers: .command)
                shareSelection
                selectButton
              }
              .padding(20)
            }
          } else {
            Form {
              Section {
                ForEach(visibleFiles, id: \.self) { file in
                  reportLink(file)
                }
              } footer: {
                SettingsGroupFooter {
                  EmptyView()
                } buttons: {
                  clearButton
                  selectButton
                }
              }
            }
            .formStyle(.grouped)
          }
#else
          reportList
            .searchable(text: $query, prompt: "Search reports")
#endif
        }
      } else {
        ProgressView()
      }
    }
#if !os(macOS)
    .toolbar {
      ToolbarItemGroup(placement: .primaryAction) {
        if files?.isEmpty == false {
          if !isSelecting {
            clearButton
          }
          selectButton
        }
      }
      ToolbarItemGroup(placement: .bottomBar) {
        if isSelecting {
          Button("Select All") { selection.formUnion(visibleFiles) }
            .disabled(visibleFiles.allSatisfy(selection.contains))
          Spacer()
          shareSelection
        }
      }
    }
#endif
    .task { files = DiagnosticReports.reportFiles() }
    .confirmationDialog("Clear all diagnostic reports?", isPresented: $confirmsClear, titleVisibility: .visible) {
      Button("Clear reports", role: .destructive) {
        clearFailed = !DiagnosticReports.clear()
        files = DiagnosticReports.reportFiles()
      }
    }
    .alert("Some diagnostic reports could not be cleared", isPresented: $clearFailed) {
      Button("OK", role: .cancel) {}
    }
  }

  private var reportList: some View {
    List(selection: isSelecting ? $selection : nil) {
      ForEach(visibleFiles, id: \.self) { file in
        if isSelecting {
          reportLabel(file)
            .tag(file)
        } else {
          reportLink(file)
        }
      }
    }
#if os(macOS)
    .listStyle(.inset)
#else
    .listStyle(.insetGrouped)
    .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
#endif
  }

  private func reportLink(_ file: URL) -> some View {
    NavigationLink(value: SettingsDetailRoute.diagnosticReport(file)) {
      reportLabel(file)
    }
  }

  private func reportLabel(_ file: URL) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(file.lastPathComponent)
        .lineLimit(2)
        .truncationMode(.middle)
      if let date = DiagnosticReports.reportDate(file) {
        Text(date.formattedForDisplay(.init(date: .abbreviated, time: .standard,
                                            locale: AppLanguage.lookupLocale.systemClock)))
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 4)
  }

  private var clearButton: some View {
#if os(macOS)
    Button("Clear reports", role: .destructive) {
      confirmsClear = true
    }
#else
    Button("Clear reports", systemImage: "trash", role: .destructive) {
      confirmsClear = true
    }
#endif
  }

  private var selectButton: some View {
    Button(isSelecting ? LocalizedStringKey("Done") : "Select") {
      withAnimation { isSelecting.toggle() }
      if !isSelecting { selection.removeAll() }
    }
  }

  private var shareSelection: some View {
    ShareLink(items: selectedFiles)
      .disabled(selection.isEmpty)
  }
}

struct DiagnosticReportPane: View {
  let file: URL
  @State private var preview: String?
  @State private var isTruncated = false
  @State private var loadFailed = false

  var body: some View {
#if os(macOS)
    VStack(spacing: 0) {
      reportContent
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      SettingsGroupFooter {
        EmptyView()
      } buttons: {
        ShareLink(item: file)
          .disabled(loadFailed)
      }
      .padding(20)
    }
#else
    reportContent
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          ShareLink(item: file)
            .disabled(loadFailed)
        }
      }
#endif
  }

  private var reportContent: some View {
    Group {
      if let preview {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            Text(file.lastPathComponent)
              .font(.headline)
              .textSelection(.enabled)
            if isTruncated {
              Text("Share the report to see the full file.")
                .foregroundStyle(.secondary)
            }
            Text(preview)
              .font(.system(.caption, design: .monospaced))
              .textSelection(.enabled)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding()
        }
      } else if loadFailed {
        ContentUnavailableView("Report unavailable", systemImage: "doc.questionmark")
      } else {
        ProgressView()
      }
    }
    .task(id: file) {
      // Cap the amount SwiftUI lays out. Exports always use the full file.
      let previewLimit = 32 * 1024
      do {
        let bytes = try await Task.detached(priority: .utility) {
          let handle = try FileHandle(forReadingFrom: file)
          defer { try? handle.close() }
          return try handle.read(upToCount: previewLimit + 1) ?? Data()
        }.value
        isTruncated = bytes.count > previewLimit
        preview = String(decoding: bytes.prefix(previewLimit), as: UTF8.self)
      } catch {
        loadFailed = true
      }
    }
  }
}

#Preview {
  NavigationStack {
    DiagnosticReportsPane()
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
