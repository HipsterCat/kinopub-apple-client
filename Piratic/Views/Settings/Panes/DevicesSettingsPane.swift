//
//  DevicesSettingsPane.swift
//  Piratic
//

import SwiftUI
import KinoPubBackend
import OSLog
import PiraticLogging
#if canImport(UIKit)
import UIKit
#endif

/// kino.pub's «Расположение сервера», picked for the viewer: the nearest of its CDNs to
/// the country of their IP address (`IPCountryStore`, the one «Где смотреть» uses).
/// Russia and its neighbours get the Russian server; everyone else Amsterdam — from Dubai
/// too, where Russia measured 1–4 s slower to start (Sasha's Mac, 2026-12-10). On by
/// default; picking a server by hand turns it off (Sasha, 2026-12-10: «в сети показывать
/// и определять автоматически»).
@MainActor
enum ServerLocationAuto {
  static let key = "settings.network.serverLocationAuto"
  private static let appliedKey = "settings.network.serverLocationAutoApplied"

  static var isOn: Bool {
    get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: key) }
  }

  /// Countries whose nearest kino.pub CDN is the Russian one.
  private static let russianRegion: Set<String> = ["RU", "BY", "KZ", "KG", "UZ", "TJ", "AM", "AZ", "GE", "MD", "TM"]

  static func isRussia(_ option: DeviceSettingOption) -> Bool {
    let label = option.label.lowercased()
    return label.contains("росс") || label.contains("russia")
  }

  /// The server for `country`, among the account's options.
  static func preferred(for country: String, in options: [DeviceSettingOption]) -> DeviceSettingOption? {
    if russianRegion.contains(country.uppercased()) {
      return options.first(where: isRussia)
    }
    let netherlands = options.first { option in
      let label = option.label.lowercased()
      return label.contains("нидерл") || label.contains("netherl") || label.contains("голланд")
    }
    return netherlands ?? options.first { !isRussia($0) }
  }

  /// Sets the device's server to the preferred one when it is not — once per country, so a
  /// server the viewer picked by hand on another device or the site is not fought on every
  /// launch. Returns the settings as saved, or nil when nothing changed.
  @discardableResult
  static func applyIfNeeded(country: String?, devices: DeviceService) async -> DeviceSettings? {
    guard isOn, let country else { return nil }
    guard UserDefaults.standard.string(forKey: appliedKey) != country else { return nil }
    do {
      let device = try await devices.fetchCurrentDevice()
      var settings = try await devices.fetchSettings(deviceId: device.id)
      guard let target = preferred(for: country, in: settings.serverLocationOptions) else { return nil }
      UserDefaults.standard.set(country, forKey: appliedKey)
      guard target.id != settings.serverLocation else { return nil }
      settings.serverLocation = target.id
      try await devices.updateSettings(deviceId: device.id, settings: settings)
      MediaLinksResolver.shared.clear()
      DeviceSettingsCache.store(deviceId: device.id, title: device.title ?? "", settings: settings)
      Logger.app.notice("Server location: \(target.label, privacy: .public) for IP country \(country, privacy: .public)")
      return settings
    } catch {
      Logger.app.error("Server location auto failed: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// Switched back on in Settings: apply now, whatever was applied before.
  static func reapply(country: String?, devices: DeviceService) async -> DeviceSettings? {
    UserDefaults.standard.removeObject(forKey: appliedKey)
    return await applyIfNeeded(country: country, devices: devices)
  }

  /// On launch once signed in, after the IP country is known.
  static func applyOnLaunch() {
    guard isOn else { return }
    let store = IPCountryStore.shared
    store.ensure()
    Task {
      for _ in 0..<20 where !store.isResolved || store.lookup.phase == .loading {
        try? await Task.sleep(for: .milliseconds(500))
      }
      await applyIfNeeded(country: store.lookup.country, devices: AppContext.shared.deviceService)
    }
  }
}

/// The device profile as Kinopub last returned it, kept in memory and on disk, so the
/// Network and Devices panes open on the known values at once and refresh quietly
/// (Sasha, 2026-12-11: a spinner on every visit to «Сеть и подключение»). Cleared on sign-out.
@MainActor
enum DeviceSettingsCache {
  private static let key = "settings.network.deviceSettingsCache"

  /// `DeviceSettings` encodes only what a save sends; the cache keeps the options too.
  struct Snapshot: Codable {
    var deviceId: Int
    var title: String
    var supportSsl, supportHevc, supportHdr, support4k, mixedPlaylist: Bool
    var streamingType, serverLocation: Int
    var streamingTypeOptions, serverLocationOptions: [DeviceSettingOption]

    var settings: DeviceSettings {
      DeviceSettings(supportSsl: supportSsl, supportHevc: supportHevc, supportHdr: supportHdr,
                     support4k: support4k, mixedPlaylist: mixedPlaylist,
                     streamingType: streamingType, serverLocation: serverLocation,
                     streamingTypeOptions: streamingTypeOptions,
                     serverLocationOptions: serverLocationOptions)
    }
  }

  private static var memory: Snapshot?
  private static var readDisk = false

  static var current: Snapshot? {
    if !readDisk {
      readDisk = true
      if let data = UserDefaults.standard.data(forKey: key) {
        memory = try? JSONDecoder().decode(Snapshot.self, from: data)
      }
    }
    return memory
  }

  static func store(deviceId: Int, title: String, settings: DeviceSettings) {
    let snapshot = Snapshot(deviceId: deviceId, title: title,
                            supportSsl: settings.supportSsl, supportHevc: settings.supportHevc,
                            supportHdr: settings.supportHdr, support4k: settings.support4k,
                            mixedPlaylist: settings.mixedPlaylist,
                            streamingType: settings.streamingType, serverLocation: settings.serverLocation,
                            streamingTypeOptions: settings.streamingTypeOptions,
                            serverLocationOptions: settings.serverLocationOptions)
    readDisk = true
    memory = snapshot
    if let data = try? JSONEncoder().encode(snapshot) {
      UserDefaults.standard.set(data, forKey: key)
    }
  }

  static func clear() {
    readDisk = true
    memory = nil
    UserDefaults.standard.removeObject(forKey: key)
  }
}

/// Shared by the iOS / macOS pane below and tvOS Settings › Server & connection / Device.
@MainActor
final class DeviceSettingsPaneModel: ObservableObject {
  @Published var settings = DeviceSettings()
  @Published private(set) var isLoading = false
  @Published private(set) var isSaving = false
  @Published private(set) var deviceTitle = ""
  /// Flips true briefly after a successful save to swap the footer to a confirmation.
  @Published private(set) var didSave = false
  /// The last load failed: the pane offers Retry instead of a spinner that never ends.
  @Published private(set) var loadFailed = false

  /// What the account last confirmed. A failed save puts the controls back to it, so they
  /// never show a value the account does not have.
  private var confirmed = DeviceSettings()
  /// A change made while a save was on its way: sent, as the latest whole profile, once
  /// that save is back, so the last change is always the last one the account keeps.
  private var needsAnotherSave = false

  private var deviceId: Int?
  /// Bumped by every change sent to the account: a refresh that started before it does not
  /// put the older values back over the viewer's newer ones.
  private var changeCount = 0
  /// This instance has Kinopub's live answer, not only the cached one.
  @Published private(set) var hasFetched = false

  /// Opens on the last known profile (`DeviceSettingsCache`): no spinner when one exists.
  init() {
    if let cached = DeviceSettingsCache.current {
      deviceId = cached.deviceId
      deviceTitle = cached.title
      settings = cached.settings
      confirmed = cached.settings
    }
  }

  func load(deviceService: DeviceService, errorHandler: ErrorHandler) async {
    let hadValues = isReady
    let changesBefore = changeCount
    isLoading = true
    loadFailed = false
    defer { isLoading = false }
    do {
      let device = try await deviceService.fetchCurrentDevice()
      let fetched = try await deviceService.fetchSettings(deviceId: device.id)
      DeviceSettingsCache.store(deviceId: device.id, title: device.title ?? "", settings: fetched)
      hasFetched = true
      guard changeCount == changesBefore, !isSaving else { return }
      // Id and values together, so a failed second step never pairs a new device's id
      // with the values of the one before. Animated: a value that differs from the cached
      // one cross-fades in place.
      withAnimation {
        deviceId = device.id
        deviceTitle = device.title ?? ""
        settings = fetched
      }
      confirmed = fetched
    } catch {
      // A quiet refresh behind values already on screen stays quiet.
      if hadValues { return }
      loadFailed = true
      errorHandler.setError(error)
    }
  }

  func save(deviceService: DeviceService, errorHandler: ErrorHandler) async {
    guard let deviceId else { return }
    // One save at a time; changes made meanwhile go out together right after it.
    guard !isSaving else {
      needsAnotherSave = true
      return
    }
    isSaving = true
    defer { isSaving = false }
    repeat {
      needsAnotherSave = false
      let sent = settings
      do {
        try await deviceService.updateSettings(deviceId: deviceId, settings: sent)
        confirmed = sent
        DeviceSettingsCache.store(deviceId: deviceId, title: deviceTitle, settings: sent)
        // Links already fetched point at the old server or stream type: the next play
        // asks again. Cleared after every accepted write, so a later failed one in the
        // same batch cannot leave links for the route the account no longer uses.
        MediaLinksResolver.shared.clear()
      } catch {
        errorHandler.setError(error)
        MediaLinksResolver.shared.clear()
        // A lost answer does not mean the write was refused: read the account back so
        // the controls show what Kinopub really holds, and fall back to the last
        // acknowledged values only when that read fails too.
        let actual = try? await deviceService.fetchSettings(deviceId: deviceId)
        if let actual {
          confirmed = actual
          DeviceSettingsCache.store(deviceId: deviceId, title: deviceTitle, settings: actual)
        }
        // A control changed during the failed write or that read is the viewer's newest word: keep it on
        // screen and send it, rather than overwrite it with the read-back.
        if needsAnotherSave { continue }
        settings = confirmed
        return
      }
    } while needsAnotherSave
    // Optimistic — do not re-fetch. The server can be briefly eventually-consistent,
    // and re-reading right after a save made toggles appear to snap back.
    confirmSaved()
  }

  /// A control's value, saved to the account as soon as it changes, as every row in
  /// System Settings applies at once: no Save button under the form.
  func binding<Value>(_ keyPath: WritableKeyPath<DeviceSettings, Value>,
                      deviceService: DeviceService,
                      errorHandler: ErrorHandler) -> Binding<Value> {
    Binding(
      get: { self.settings[keyPath: keyPath] },
      set: { value in
        if keyPath == \DeviceSettings.serverLocation { ServerLocationAuto.isOn = false }
        self.changeCount += 1
        self.settings[keyPath: keyPath] = value
        Task { await self.save(deviceService: deviceService, errorHandler: errorHandler) }
      }
    )
  }

  var isReady: Bool { !settings.streamingTypeOptions.isEmpty || !settings.serverLocationOptions.isEmpty }

  /// What `ServerLocationAuto` just saved to the account.
  func adopt(_ saved: DeviceSettings) {
    changeCount += 1
    settings = saved
    confirmed = saved
    confirmSaved()
  }

  private func confirmSaved() {
#if os(iOS)
    UINotificationFeedbackGenerator().notificationOccurred(.success)
#endif
    didSave = true
    Task {
      try? await Task.sleep(nanoseconds: 1_800_000_000)
      didSave = false
    }
  }
}

#if !os(tvOS)

/// What this device can play, as kino.pub builds its streams for it, and the account's
/// other devices. The server and stream type are Settings › Network.
struct DevicesSettingsPane: View {
  @Environment(\.appContext) private var appContext
  @Environment(ErrorHandler.self) private var errorHandler
  @EnvironmentObject private var authState: AuthState
  @StateObject private var model = DeviceSettingsPaneModel()

  var body: some View {
    Form {
      if authState.phase != .signedIn {
        Section {
          Text("Settings_Devices_NeedsKinopub")
            .foregroundStyle(.secondary)
        }
      } else if !model.isReady {
        DeviceSettingsLoadingSection(model: model)
        Section {
          NavigationLink("Manage devices", value: SettingsDetailRoute.devicesList)
        }
      } else {
        Section {
          if !model.deviceTitle.isEmpty {
            LabeledContent("This device", value: model.deviceTitle)
          }
          Toggle("4K", isOn: capability(\.support4k))
          Toggle("HEVC", isOn: capability(\.supportHevc))
          Toggle("HDR", isOn: capability(\.supportHdr))
          Toggle("Mixed playlists", isOn: capability(\.mixedPlaylist))
        } footer: {
          Text(model.didSave ? "Saved. Changes take effect within a minute." : "Settings_Devices_CapabilitiesFooter")
            .contentTransition(.opacity)
            .animation(.default, value: model.didSave)
        }

        Section {
          NavigationLink("Manage devices", value: SettingsDetailRoute.devicesList)
        }
      }
    }
    .formStyle(.grouped)
    .task(id: authState.phase == .signedIn) {
      guard authState.phase == .signedIn else { return }
      await model.load(deviceService: appContext.deviceService, errorHandler: errorHandler)
    }
  }

  private func capability(_ keyPath: WritableKeyPath<DeviceSettings, Bool>) -> Binding<Bool> {
    model.binding(keyPath, deviceService: appContext.deviceService, errorHandler: errorHandler)
  }
}

/// While Kinopub has not answered: a spinner, or after a failure the reason and Retry.
struct DeviceSettingsLoadingSection: View {
  @ObservedObject var model: DeviceSettingsPaneModel
  @Environment(\.appContext) private var appContext
  @Environment(ErrorHandler.self) private var errorHandler

  var body: some View {
    Section {
      if model.loadFailed && !model.isLoading {
        // A trailing button in its row, as System Settings' «Details…».
        LabeledContent {
          retryButton
        } label: {
          Text("Settings_Devices_LoadFailed")
        }
      } else {
        HStack {
          Spacer()
          ProgressView()
          Spacer()
        }
      }
    }
  }

  private var retryButton: some View {
    Button("Retry") {
      Task { await model.load(deviceService: appContext.deviceService, errorHandler: errorHandler) }
    }
  }
}

#Preview {
  DevicesSettingsPane()
    .environment(ErrorHandler())
}

#endif
