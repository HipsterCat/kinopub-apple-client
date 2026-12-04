//
//  DownloadNotificationManager.swift
//  PiraticKit
//
//  Local notifications for finished / failed downloads, on iPhone, iPad and Mac. On tvOS the
//  type is a no-op stub so call sites stay platform-agnostic. The Mac had only the stub until
//  2026-12-02, so a download there ended in silence (Sasha).
//

import Foundation
import OSLog
import PiraticLogging

public extension Notification.Name {
  /// Posted when the user taps a download notification, so the UI can open the Downloads screen.
  static let openDownloads = Notification.Name("com.piratic.openDownloads")
}

#if os(iOS) || os(visionOS) || os(macOS)
import UserNotifications

/// Posts a local notification when a background download finishes or fails, so the user is told
/// even when the app isn't in the foreground. Hook it up via `DownloadManager.onDownloadFinished`.
///
/// Isolated to the main actor: permission and `@Published` state are UI, and `UNUserNotificationCenter`
/// delivers its delegate callbacks on the main thread. A non-isolated class made
/// `requestPermission()` a send of `self` across `await` (Release archive, iOS).
@MainActor
public final class DownloadNotificationManager: NSObject, ObservableObject {

  @Published public private(set) var permissionGranted: Bool = false

  private let center = UNUserNotificationCenter.current()

  public override init() {
    super.init()
    center.delegate = self
    refreshPermission()
  }

  /// Asks the user for permission to post download notifications. Safe to call repeatedly.
  @discardableResult
  public func requestPermission() async -> Bool {
    do {
      let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
      permissionGranted = granted
      return granted
    } catch {
      Logger.kit.error("[NOTIFICATIONS] Authorization request failed: \(error)")
      return false
    }
  }

  /// Notifies the user that a download finished. `title` is a human-readable label (e.g. "S1E3 · Title").
  public func notifyFinished(title: String, identifier: String) {
    let content = UNMutableNotificationContent()
    content.title = NSLocalizedString("Download complete", comment: "")
    content.body = title
    content.sound = .default
    post(content, identifier: "download_done_\(identifier)")
  }

  /// Notifies the user that a download failed.
  public func notifyFailed(title: String, identifier: String) {
    let content = UNMutableNotificationContent()
    content.title = NSLocalizedString("Download failed", comment: "")
    content.body = title
    content.sound = .default
    post(content, identifier: "download_failed_\(identifier)")
  }

  /// Notifies the user that a whole season finished downloading.
  public func notifySeasonFinished(title: String, identifier: String) {
    let content = UNMutableNotificationContent()
    content.title = NSLocalizedString("Season downloaded", comment: "")
    content.body = title
    content.sound = .default
    post(content, identifier: "season_done_\(identifier)")
  }

  /// Reads permission at post time: the app asks in context (a download starting), so
  /// a grant usually lands after this manager was created.
  private func post(_ content: UNMutableNotificationContent, identifier: String) {
    let request = UNNotificationRequest(identifier: identifier,
                                        content: content,
                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false))
    Task { @MainActor in
      let status = await withCheckedContinuation { (done: CheckedContinuation<UNAuthorizationStatus, Never>) in
        center.getNotificationSettings { done.resume(returning: $0.authorizationStatus) }
      }
      permissionGranted = status == .authorized || status == .provisional
      guard permissionGranted else { return }
      do {
        try await center.add(request)
      } catch {
        Logger.kit.error("[NOTIFICATIONS] Failed to post \(identifier): \(error)")
      }
    }
  }

  private func refreshPermission() {
    center.getNotificationSettings { [weak self] settings in
      let granted = settings.authorizationStatus == .authorized
        || settings.authorizationStatus == .provisional
      Task { @MainActor in
        self?.permissionGranted = granted
      }
    }
  }
}

extension DownloadNotificationManager: UNUserNotificationCenterDelegate {
  // Show the banner even when the app is in the foreground. The center calls this on the main thread.
  nonisolated public func userNotificationCenter(_ center: UNUserNotificationCenter,
                                                 willPresent notification: UNNotification,
                                                 withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .sound])
  }

  // Tapping a download notification opens the Downloads screen.
  nonisolated public func userNotificationCenter(_ center: UNUserNotificationCenter,
                                                 didReceive response: UNNotificationResponse,
                                                 withCompletionHandler completionHandler: @escaping () -> Void) {
    Task { @MainActor in
      NotificationCenter.default.post(name: .openDownloads, object: nil)
    }
    completionHandler()
  }
}

#else

/// tvOS no-op stub so shared code can reference the manager without platform checks.
@MainActor
public final class DownloadNotificationManager: NSObject, ObservableObject {
  @Published public private(set) var permissionGranted: Bool = false
  public override init() { super.init() }
  @discardableResult public func requestPermission() async -> Bool { false }
  public func notifyFinished(title: String, identifier: String) {}
  public func notifyFailed(title: String, identifier: String) {}
  public func notifySeasonFinished(title: String, identifier: String) {}
}

#endif
