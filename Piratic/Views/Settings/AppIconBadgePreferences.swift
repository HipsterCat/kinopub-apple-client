//
//  AppIconBadgePreferences.swift
//  Piratic
//
//  Settings › Notifications › App Icon Badge. The Watchlist tab badge is separate.
//

import Foundation
import KinoPubBackend
#if canImport(UserNotifications)
import UserNotifications
#endif

enum AppIconBadgePreferences {
  static let enabledKey = "settings.appIconBadge.enabled"
  static let modeKey = "settings.appIconBadge.mode"

  /// On by default (Sasha, 2026-12-01). Only an explicit Off in Settings is stored,
  /// so viewers who never touched the toggle get the default too.
  static let enabledByDefault = true

  static var isEnabled: Bool {
    UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? enabledByDefault
  }

  static var mode: Mode {
    guard let raw = UserDefaults.standard.string(forKey: modeKey),
          let value = Mode(rawValue: raw) else {
      return .unwatchedEpisodes
    }
    return value
  }

  enum Mode: String, CaseIterable, Identifiable {
    case unwatchedEpisodes
    case showsWithNewEpisodes

    var id: String { rawValue }

    var titleKey: String {
      switch self {
      case .unwatchedEpisodes: return "Unwatched episodes"
      case .showsWithNewEpisodes: return "Shows with new episodes"
      }
    }
  }
}

/// Pushes the Home Screen / Dock badge from the watching-serials list.
@MainActor
enum AppIconBadgeController {
  static func apply(serials: [WatchingItem]) {
    guard AppIconBadgePreferences.isEnabled else {
      clear()
      return
    }
    let count: Int
    switch AppIconBadgePreferences.mode {
    case .unwatchedEpisodes:
      // Same total as the Watchlist tab / New Episodes subtitle (`unwatchedCount`).
      count = serials.unwatchedEpisodeTotal
    case .showsWithNewEpisodes:
      count = serials.filter { ($0.unwatchedCount ?? 0) > 0 }.count
    }
    // The badge is on by default, so permission is asked the first time there is a
    // number to show rather than only from the Settings toggle.
    if count > 0 { requestAuthorizationIfNeeded() }
    setBadge(count)
  }

  static func refreshFromPreferences() {
    // Preferences changed in Settings — clear immediately when Off; On waits for
    // the next watching-list refresh (TabsNavigationView) which carries the count.
    if !AppIconBadgePreferences.isEnabled {
      clear()
    }
  }

  /// Asks once. The system prompts only on the first request, so iOS/Mac ask for
  /// alerts and sounds too — a badge-only grant would silently block the new-episode
  /// banners later. tvOS has badges only.
  static func requestAuthorizationIfNeeded() {
#if canImport(UserNotifications)
#if os(tvOS)
    let options: UNAuthorizationOptions = [.badge]
#else
    let options: UNAuthorizationOptions = [.alert, .sound, .badge]
#endif
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      guard settings.authorizationStatus == .notDetermined else { return }
      UNUserNotificationCenter.current().requestAuthorization(options: options) { _, _ in }
    }
#endif
  }

  private static func clear() {
    setBadge(0)
  }

  private static func setBadge(_ count: Int) {
#if canImport(UserNotifications)
    UNUserNotificationCenter.current().setBadgeCount(count) { _ in }
#endif
  }
}
