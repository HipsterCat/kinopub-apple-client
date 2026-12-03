import Foundation
import Observation
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif

/// The one place that asks for notification permission.
///
/// HIG «Requesting permission»: ask in context, when the person just did something that
/// notifications serve — followed a series, filed it in bookmarks, started a download,
/// switched a notification toggle on — never at launch. Background paths (the
/// new-episode check, the app icon badge, download banners) only read the status
/// through `allowsDelivery()` and never prompt (Sasha, 2026-12-03: the alert popped up
/// over Home on launch).
@MainActor
@Observable
final class NotificationPermission {
  static let shared = NotificationPermission()

  /// Last status read from the system; `nil` until the first read.
  private(set) var status: UNAuthorizationStatus?

  private init() {}

  /// Asked together: the system prompts only once, and a badge-only grant would block
  /// the new-episode banners later. tvOS has badges only.
  private static var options: UNAuthorizationOptions {
#if os(tvOS)
    [.badge]
#else
    [.alert, .sound, .badge]
#endif
  }

  static func allows(_ status: UNAuthorizationStatus?) -> Bool {
    switch status {
    case .authorized, .provisional: return true
    default: return false
    }
  }

  /// Reads the status without prompting.
  @discardableResult
  func refresh() async -> UNAuthorizationStatus {
    // Completion-handler read: the async `notificationSettings()` never returned on a
    // freshly erased iOS 27.3 simulator, which left Settings without this section.
    let current = await withCheckedContinuation { (done: CheckedContinuation<UNAuthorizationStatus, Never>) in
      UNUserNotificationCenter.current().getNotificationSettings { settings in
        done.resume(returning: settings.authorizationStatus)
      }
    }
    status = current
    return current
  }

  /// True when notifications may be shown now. Never prompts — for background work.
  func allowsDelivery() async -> Bool {
    Self.allows(await refresh())
  }

  /// The person just did something notifications are for: ask if never asked.
  /// Fire-and-forget so the action itself is not held up by the alert.
  func requestInContext() {
    Task { await request() }
  }

  /// Asks only when the system has never asked; otherwise returns the current answer.
  /// Does not wait on a settings read first: `requestAuthorization` itself shows the
  /// alert only when never asked and otherwise just returns the standing answer, and on
  /// a freshly erased iOS 27.3 simulator the settings read never returned at all.
  @discardableResult
  func request() async -> Bool {
    if let status, status != .notDetermined { return Self.allows(status) }
    let granted = (try? await UNUserNotificationCenter.current()
      .requestAuthorization(options: Self.options)) ?? false
    status = granted ? .authorized : .denied
    Task { await refresh() }  // exact value (provisional etc.) when the read answers
    return granted
  }

  /// This app's page in system Settings (iOS: straight to its Notifications;
  /// macOS: System Settings › Notifications › Piratic).
  static var systemSettingsURL: URL? {
#if os(macOS)
    let id = Bundle.main.bundleIdentifier ?? ""
    return URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")
#elseif os(tvOS)
    return URL(string: UIApplication.openSettingsURLString)
#else
    return URL(string: UIApplication.openNotificationSettingsURLString)
#endif
  }
}
