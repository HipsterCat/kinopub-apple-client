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

  private var deviceId: Int?

  func load(deviceService: DeviceService, errorHandler: ErrorHandler) async {
    isLoading = true
    defer { isLoading = false }
    do {
      let device = try await deviceService.fetchCurrentDevice()
      deviceId = device.id
      deviceTitle = device.title ?? ""
      settings = try await deviceService.fetchSettings(deviceId: device.id)
    } catch {
      errorHandler.setError(error)
    }
  }

  func save(deviceService: DeviceService, errorHandler: ErrorHandler) async {
    guard let deviceId else { return }
    isSaving = true
    defer { isSaving = false }
    do {
      try await deviceService.updateSettings(deviceId: deviceId, settings: settings)
      // Links already fetched point at the old server or stream type: the next play asks
      // again, so a switch shows on the very next video.
      MediaLinksResolver.shared.clear()
      // Optimistic — do not re-fetch. The server can be briefly eventually-consistent,
      // and re-reading right after a save made toggles appear to snap back.
      confirmSaved()
    } catch {
      errorHandler.setError(error)
    }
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
        Section {
          HStack {
            Spacer()
            ProgressView()
            Spacer()
          }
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

#Preview {
  DevicesSettingsPane()
    .environment(ErrorHandler())
}

#endif
