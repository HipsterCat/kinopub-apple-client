//
//  AppearancePreference.swift
//  Piratic
//
//  Settings › Appearance › Theme. Default System; Light / Dark override the
//  window. DEBUG `-PIRATICForceColorScheme` still wins at launch.
//

import SwiftUI

/// App-wide light / dark choice. Stored as a string in UserDefaults so
/// `@AppStorage`, tvOS TVSettingKit bindings, and the root color-scheme
/// modifier share one key.
enum AppearancePreference: String, CaseIterable, Identifiable, Sendable {
  case system
  case light
  case dark

  static let storageKey = "appearancePreference"

  var id: String { rawValue }

  var titleKey: LocalizedStringKey {
    switch self {
    case .system: return "Theme_System"
    case .light: return "Light"
    case .dark: return "Dark"
    }
  }

  /// Localized label for non-SwiftUI chrome (TVSettingKit formatters).
  var localizedTitle: String {
    switch self {
    case .system: return String(localized: "Theme_System")
    case .light: return String(localized: "Light")
    case .dark: return String(localized: "Dark")
    }
  }

  /// `nil` means follow the system — and means **omit** `.preferredColorScheme`
  /// entirely (passing `nil` still pinned Dark on tvOS).
  var preferredColorScheme: ColorScheme? {
    switch self {
    case .system: return nil
    case .light: return .light
    case .dark: return .dark
    }
  }

  static var current: AppearancePreference {
    let raw = UserDefaults.standard.string(forKey: storageKey) ?? system.rawValue
    return AppearancePreference(rawValue: raw) ?? .system
  }
}

/// tvOS Settings › Вкладки и Главная › Навигация: the classic top tab bar (default), or
/// the system sidebar the Apple TV app has (`TabView` `.sidebarAdaptable`) with the
/// places ticked in «Боковое меню» (Sasha, 2026-12-01, as Plozz offers both). Read once
/// per change by the root shell; the switch applies at once.
enum TVNavigationStyle: String, CaseIterable, Identifiable, Sendable {
  case tabBar
  case sidebar

  static let storageKey = "tvNavigationStyle"

  var id: String { rawValue }

  var localizedTitle: String {
    switch self {
    case .tabBar: return "Вкладки сверху"
    case .sidebar: return "Боковое меню"
    }
  }

  static var current: TVNavigationStyle {
    UserDefaults.standard.string(forKey: storageKey).flatMap(TVNavigationStyle.init(rawValue:)) ?? .tabBar
  }
}

/// Settings › Appearance › «Размытый фон страницы тайтла» (iOS, iPadOS, macOS; Sasha,
/// 2026-11-30, from another app's title page): the hero's picture fades out into a
/// blurred, darkened copy of itself that stays behind the whole page, and the page is
/// dark over it. On by default since 2026-12-03 (Sasha): the page opens on a blurred copy
/// of the tapped card's poster instead of black while the backdrop loads. Began as a
/// Diagnostics switch; a value set there or here still wins.
enum TitlePageBackdropPreference {
  static let storageKey = "titlePage.blurredBackdrop"
  private static let diagnosticsKey = "featureFlag.titleBlurredBackdrop"

  static var isBlurred: Bool {
#if os(tvOS)
    false
#else
    let defaults = UserDefaults.standard
    return defaults.object(forKey: storageKey) as? Bool
      ?? defaults.object(forKey: diagnosticsKey) as? Bool
      ?? true
#endif
  }
}

/// Settings › Appearance: blurred backgrounds (the title page's backdrop and the poster
/// wash under its hero) drawn instead as a mesh of the picture's four quadrant colours,
/// which the worker sends with every poster, backdrop and cover (`ArtworkColors`, Sasha
/// 2026-12-03, Plex UltraBlur). Off by default: an experiment next to the blur, which
/// stays as it is.
enum ArtworkColorBackdropPreference {
  static let storageKey = "artwork.colorBackdrop"

  static var isOn: Bool {
    UserDefaults.standard.object(forKey: storageKey) as? Bool ?? false
  }
}

/// Settings › Appearance › «Фон детальной страницы»: one picker over the two switches
/// above (`TitlePageBackdropPreference`, `ArtworkColorBackdropPreference`).
enum TitlePageBackgroundStyle: String, CaseIterable, Identifiable, Sendable {
  case blurred
  case colors
  case none

  var id: String { rawValue }

  init(blurred: Bool, colors: Bool) {
    self = !blurred ? .none : colors ? .colors : .blurred
  }

  var titleKey: LocalizedStringKey {
    switch self {
    case .blurred: return "TitlePageBackground_Blurred"
    case .colors: return "TitlePageBackground_Colors"
    case .none: return "TitlePageBackground_None"
    }
  }
}

extension View {
  /// Applies the user's Appearance preference, after DEBUG launch force.
  func piraticAppearancePreference() -> some View {
    modifier(PiraticAppearancePreferenceModifier())
  }
}

private struct PiraticAppearancePreferenceModifier: ViewModifier {
  @AppStorage(AppearancePreference.storageKey)
  private var rawValue = AppearancePreference.system.rawValue

  func body(content: Content) -> some View {
#if DEBUG
    if let forced = LaunchAppearance.forcedColorScheme {
      content.preferredColorScheme(forced)
    } else {
      apply(content)
    }
#else
    apply(content)
#endif
  }

  @ViewBuilder
  private func apply(_ content: Content) -> some View {
    let preference = AppearancePreference(rawValue: rawValue) ?? .system
    if let scheme = preference.preferredColorScheme {
      content.preferredColorScheme(scheme)
    } else {
      content
    }
  }
}
