//
//  Color+Extension.swift
//

import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The palette. Only the accents are ours: backgrounds and type come from the system,
/// so the app sits in the same tones as the tab bar and the rest of the platform's
/// chrome. The hand-picked grey that used to back every screen read as washed-out
/// beside it, and its "text" grey (#B0B1B5) was never as bright as the system label.
extension Color {
  public struct Piratic {
    public static let accent = Color("accent_color", bundle: .module)
    public static let accentRed = Color("accent_red_color", bundle: .module)
    public static let accentBlue = Color("accent_blue_color", bundle: .module)

    /// The page background. Must stay **opaque** on every platform: a transparent
    /// token silently turns every `.background(…)` into a no-op and every
    /// `.opacity(…)` scrim built on it into nothing at all.
    ///
    /// tvOS ships no semantic background colour (`UIColor.systemBackground` is
    /// `API_UNAVAILABLE(tvos)`). The fill is opaque black/white from the
    /// interface style so system light/dark works (CURRENT.md). Liquid Glass
    /// samples the *content* above this fill, not the fill itself.
    public static var background: Color {
#if os(macOS)
      Color(nsColor: .windowBackgroundColor)
#elseif os(tvOS)
      Color.clear
#else
      Color(uiColor: .systemBackground)
#endif
    }

    /// Hero band on a poster-only title (no kino.pub `wide`): reads as part of the page,
    /// not a cinema black slab over the scroll view.
    public static var posterHeroPlate: Color {
#if os(macOS)
      Color(nsColor: .controlBackgroundColor)
#elseif os(tvOS)
      Color.clear
#else
      Color(uiColor: .secondarySystemGroupedBackground)
#endif
    }

    /// Chrome that sits on the page: chips, pickers, info panels.
    public static let selectionBackground = Color.primary.opacity(0.14)

    /// Opaque stand-in for Liquid Glass when sampling the backdrop is wrong:
    /// Reduce Transparency, Increase Contrast, or an A12-class Apple TV drawing
    /// over live video. See `piraticGlass` / `piraticPlayerGlass`. Revisit at the
    /// light-theme stage — the app is dark-only today.
    public static let glassSubstitute = Color(white: 0.12)

    /// Fills the frame of artwork that has not downloaded yet.
    public static let placeholder = Color.primary.opacity(0.08)

    public static let text = Color.primary
      public static let subtitle = Color.secondary
  }
}

// MARK: - Secondary labels over a picture

public extension EnvironmentValues {
  /// The page sits on a picture (the title page's blurred backdrop): its secondary labels
  /// take the hero's meta-line look (`secondaryLabelStyle`).
  @Entry var secondaryLabelsOverArt: Bool = false
}

public extension View {
  /// A card's or a row's secondary line — a date, a vote count, a role. On a plain page
  /// it is `Color.Piratic.subtitle`; over a picture (`secondaryLabelsOverArt`) it is the
  /// hero's «1ч 48 мин» line: the text colour at `metaOpacity`, vibrant (plus-lighter), so
  /// it takes the picture's tint instead of reading grey (Sasha, 2026-12-06). Increase
  /// Contrast keeps the colour without the blend.
  func secondaryLabelStyle() -> some View {
    modifier(SecondaryLabelStyle())
  }
}

public enum SecondaryLabelMetrics {
  /// The hero meta line's colour over a picture: the text colour at this opacity.
  public static let metaOpacity: Double = 0.85
  /// …drawn plus-lighter at this opacity.
  public static let vibrantOpacity: Double = 0.78
}

private struct SecondaryLabelStyle: ViewModifier {
  @Environment(\.secondaryLabelsOverArt) private var overArt
  @Environment(\.colorSchemeContrast) private var contrast

  func body(content: Content) -> some View {
    let vibrant = overArt && contrast != .increased
    // One chain whatever the state, so a backdrop arriving never re-identifies the label.
    content
      .foregroundStyle(overArt ? Color.Piratic.text.opacity(SecondaryLabelMetrics.metaOpacity)
                               : Color.Piratic.subtitle)
      .opacity(vibrant ? SecondaryLabelMetrics.vibrantOpacity : 1)
      .blendMode(vibrant ? .plusLighter : .normal)
  }
}
