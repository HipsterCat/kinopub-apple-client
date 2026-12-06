//
//  DevicesSettingsPane.swift
//  Piratic
//

import SwiftUI
import KinoPubBackend
#if canImport(UIKit)
import UIKit
#endif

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

  func load(deviceService: DeviceService, errorHandler: ErrorHandler) async {
    isLoading = true
    loadFailed = false
    defer { isLoading = false }
    do {
      let device = try await deviceService.fetchCurrentDevice()
      let fetched = try await deviceService.fetchSettings(deviceId: device.id)
      // Id and values together, so a failed second step never pairs a new device's id
      // with the values of the one before.
      deviceId = device.id
      deviceTitle = device.title ?? ""
      settings = fetched
      confirmed = fetched
    } catch {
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
        // Links already fetched point at the old server or stream type: the next play
        // asks again. Cleared after every accepted write, so a later failed one in the
        // same batch cannot leave links for the route the account no longer uses.
        MediaLinksResolver.shared.clear()
      } catch {
        needsAnotherSave = false
        errorHandler.setError(error)
        MediaLinksResolver.shared.clear()
        // A lost answer does not mean the write was refused: read the account back so
        // the controls show what Kinopub really holds, and fall back to the last
        // acknowledged values only when that read fails too.
        let actual = try? await deviceService.fetchSettings(deviceId: deviceId)
        if let actual { confirmed = actual }
        // A control changed during that read is the viewer's newest word: keep it on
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
        self.settings[keyPath: keyPath] = value
        Task { await self.save(deviceService: deviceService, errorHandler: errorHandler) }
      }
    )
  }

  var isReady: Bool { !settings.streamingTypeOptions.isEmpty || !settings.serverLocationOptions.isEmpty }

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
