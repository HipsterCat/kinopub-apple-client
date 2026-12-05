//
//  DeviceServiceImpl.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging

final class DeviceServiceImpl: DeviceService, Sendable {

  private let apiClient: APIClient
  private let registrationGate = SerialGate()

  init(apiClient: APIClient) {
    self.apiClient = apiClient
  }

  func fetchCurrentDevice() async throws -> DeviceInfo {
    let request = DeviceInfoRequest()
    let response = try await apiClient.performRequest(
      with: request,
      decodingType: DeviceInfoData.self
    )
    return response.device
  }

  func fetchSettings(deviceId: Int) async throws -> DeviceSettings {
    let request = DeviceSettingsRequest(id: deviceId)
    let response = try await apiClient.performRequest(
      with: request,
      decodingType: DeviceSettingsData.self
    )
    return response.settings
  }

  func updateSettings(deviceId: Int, settings: DeviceSettings) async throws {
    let request = UpdateDeviceSettingsRequest(id: deviceId, settings: settings)
    _ = try await apiClient.performRequest(
      with: request,
      decodingType: EmptyResponseData.self
    )
  }

  func listDevices() async throws -> [ManagedDevice] {
    let request = ListDevicesRequest()
    return try await apiClient.performRequest(
      with: request,
      decodingType: DevicesData.self
    ).devices
  }

  func removeDevice(id: Int) async throws {
    let request = RemoveDeviceRequest(id: id)
    _ = try await apiClient.performRequest(
      with: request,
      decodingType: EmptyResponseData.self
    )
  }

  func syncDeviceProfile() async {
    // Every window (Mac windows, iPad scenes) runs this when the session starts: the
    // first one registers, the rest wait for it and then find the device registered.
    await registrationGate.run { [self] in await registerIfNeeded() }
  }

  private func registerIfNeeded() async {
    let identity = await DeviceIdentity.current
    let supportsHevc = DeviceCapabilities.supportsHEVC
    let fingerprint = DeviceProfileRegistry.fingerprint(
      identity: identity,
      supportsHevc: supportsHevc
    )

    // Once per device record: activation clears the registry (a new kino.pub device),
    // after that only a renamed device or different hardware sends it again. Launches,
    // app updates and OS updates send nothing (Sasha, 2026-12-05: «одного достаточно»).
    guard !DeviceProfileRegistry.isRegistered(fingerprint) else {
      Logger.app.debug("device profile already registered — nothing to send")
      return
    }

    do {
      try await registerIdentity(identity)
      try await applyStreamingProfile()
      // Only now: a half-registered device must retry on the next launch.
      DeviceProfileRegistry.markRegistered(fingerprint)
    } catch {
      Logger.app.error("device profile registration failed: \(String(describing: error))")
    }
  }

  private func registerIdentity(_ identity: DeviceIdentity.NotifyPayload) async throws {
    let request = DeviceNotifyRequest(
      title: identity.title,
      hardware: identity.hardware,
      software: identity.software
    )
    _ = try await apiClient.performRequest(
      with: request,
      decodingType: EmptyResponseData.self
    )
    Logger.app.debug(
      "device notify: \(identity.title) / \(identity.hardware) / \(identity.software)"
    )
  }

  /// Configures the shared kino.pub device slot with the universal Apple playback
  /// profile (`4K + HDR + HEVC + SSL + mixedPlaylist`) so opening the app on an iPhone,
  /// iPad, or Simulator never downgrades 4K/HDR on the slot shared with Apple TV and Mac.
  private func applyStreamingProfile() async throws {
    let device = try await fetchCurrentDevice()
    var settings = try await fetchSettings(deviceId: device.id)
    guard DeviceCapabilities.applyUniversalProfile(to: &settings) else { return }
    try await updateSettings(deviceId: device.id, settings: settings)
    Logger.app.debug("device capabilities synced to universal Apple profile (4K + HDR + HEVC + SSL + mixedPlaylist)")
  }
}

/// Runs one operation at a time; a caller arriving while one runs waits for it instead
/// of starting its own (the registry then tells it there is nothing left to do).
private actor SerialGate {
  private var running: Task<Void, Never>?

  func run(_ operation: @escaping @Sendable () async -> Void) async {
    if let running {
      await running.value
      return
    }
    let task = Task { await operation() }
    running = task
    await task.value
    running = nil
  }
}
