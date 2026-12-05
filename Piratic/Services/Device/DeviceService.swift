//
//  DeviceService.swift
//  Piratic
//

import Foundation
import KinoPubBackend

protocol DeviceService: Sendable {
  func fetchCurrentDevice() async throws -> DeviceInfo
  func fetchSettings(deviceId: Int) async throws -> DeviceSettings
  func updateSettings(deviceId: Int, settings: DeviceSettings) async throws
  /// Registers this device with kino.pub: a readable title/hardware/software triple via
  /// `POST /v1/device/notify`, plus the streaming profile (HEVC/4K/HDR + `mixedPlaylist`)
  /// this hardware can actually decode.
  ///
  /// Sent once per device record: after a device-code activation (which clears
  /// `DeviceProfileRegistry`) or when the device name / hardware changed. Every other call
  /// — each launch, each window — is a no-op.
  func syncDeviceProfile() async
  /// Account device list — service ready; Settings UI is DESIGN TBD.
  func listDevices() async throws -> [ManagedDevice]
  func removeDevice(id: Int) async throws
}

protocol DeviceServiceProvider {
  var deviceService: DeviceService { get set }
}

struct DeviceServiceMock: DeviceService {

  func fetchCurrentDevice() async throws -> DeviceInfo {
    DeviceInfo.mock()
  }

  func fetchSettings(deviceId: Int) async throws -> DeviceSettings {
    DeviceSettings.mock()
  }

  func updateSettings(deviceId: Int, settings: DeviceSettings) async throws {}

  func syncDeviceProfile() async {}

  func listDevices() async throws -> [ManagedDevice] { [] }

  func removeDevice(id: Int) async throws {}
}
