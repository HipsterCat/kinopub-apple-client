//
//  SystemLinkButtonStyle.swift
//  PiraticUI
//
//  Inline text links («Learn More…», a host in a help popover) on Mac and iPad. The
//  system `.link` style draws AppKit's darker `linkColor` and gives no pointer feedback;
//  Sasha wants the system accent (systemBlue unless the user picked another accent),
//  a link pointer and an opacity change under the pointer (2026-12-02). Focus = hover:
//  keyboard focus gets the same dim as the pointer.
//

import SwiftUI

#if os(macOS) || os(iOS) || os(visionOS)
/// Accent-coloured text link: dims under the pointer or keyboard focus, dims more pressed.
/// Works on `Button` and `Link`. Ignores the monochrome app `.tint(.primary)` on purpose:
/// a link still reads as a link.
public struct SystemLinkButtonStyle: ButtonStyle {
  public init() {}

  public func makeBody(configuration: Configuration) -> some View {
    LinkLabel(configuration: configuration)
  }

  private struct LinkLabel: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @State private var isHovered = false

    var body: some View {
      configuration.label
        .foregroundStyle(isEnabled ? Self.linkColor : Color.secondary)
        .opacity(opacity)
        .contentShape(.rect)
        .onHover { isHovered = $0 }
#if os(macOS)
        .pointerStyle(isEnabled ? .link : nil)
#endif
        .animation(.easeOut(duration: 0.12), value: isHovered || isFocused)
    }

    /// Resolved from the platform, not `Color.accentColor`, so an environment `.tint`
    /// (the app's monochrome `.primary`) can never grey it.
#if os(macOS)
    private static let linkColor = Color(nsColor: .controlAccentColor)
#else
    private static let linkColor = Color(uiColor: .link)
#endif

    private var opacity: Double {
      guard isEnabled else { return 1 }
      if configuration.isPressed { return 0.45 }
      return isHovered || isFocused ? 0.7 : 1
    }
  }
}

public extension ButtonStyle where Self == SystemLinkButtonStyle {
  /// Accent text link with hover / focus / pressed opacity (see `SystemLinkButtonStyle`).
  static var systemLink: SystemLinkButtonStyle { .init() }
}
#endif
