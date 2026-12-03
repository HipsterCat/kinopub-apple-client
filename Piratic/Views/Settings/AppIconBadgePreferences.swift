//
//  AppIconBadgePreferences.swift
//  Piratic
//
//  Settings › Notifications › App Icon Badge. The Watchlist tab badge is separate.
//

import Foundation
import KinoPubBackend
#if os(macOS)
import AppKit
#endif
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
    // Never asks here: this runs at launch. Without permission the system just shows no
    // badge; the ask comes from following a series or the Settings toggle
    // (`NotificationPermission`, Sasha 2026-12-03).
    setBadge(count)
  }

  static func refreshFromPreferences() {
    // Preferences changed in Settings — clear immediately when Off; On waits for
    // the next followed-list fetch (`AppContext`) which carries the count.
    if !AppIconBadgePreferences.isEnabled {
      clear()
    }
  }

  private static func clear() {
    setBadge(0)
  }

  private static func setBadge(_ count: Int) {
#if os(macOS)
    // The Dock tile's own badge: `setBadgeCount` left the Dock icon bare on the Mac
    // while Settings said on and allowed (Sasha, 2026-12-03). Number in the system's
    // format, not a forced one.
    NSApplication.shared.dockTile.badgeLabel = count > 0
      ? count.formatted(.number.grouping(.never)) : nil
#elseif canImport(UserNotifications)
    UNUserNotificationCenter.current().setBadgeCount(count) { _ in }
#endif
  }
}
