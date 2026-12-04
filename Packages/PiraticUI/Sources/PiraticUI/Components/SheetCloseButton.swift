//
//  SheetCloseButton.swift
//  PiraticUI
//
//  The glass xmark in the leading corner of a sheet that has no toolbar of its own: the
//  title Info sheet's button (Notes-style), shared with the code sign-in so the two
//  sheets close with one control (Sasha, 2026-12-04: «в активации как в инфе, должен
//  быть стеклянный»). In a real toolbar use `Button(role: .close)`, which the system
//  already draws as glass.
//
//  Outside a toolbar `Button(role: .close)` draws its title («Закрыть») instead of the
//  glyph, and `.buttonStyle(.glass)` takes the app-wide `.tint(.primary)` as a solid fill,
//  so the glass is the plain interactive effect on a circle and the glyph is given.
//

import SwiftUI

#if !os(tvOS)
public struct SheetCloseButton: View {
  private let action: () -> Void
  private let fillsHeight: Bool

  /// - Parameter fillsHeight: take the height the parent offers (a header row's), as a
  ///   toolbar's items share one height; otherwise the glyph's own size plus padding.
  public init(fillsHeight: Bool = false, action: @escaping () -> Void) {
    self.fillsHeight = fillsHeight
    self.action = action
  }

  public var body: some View {
    Button(role: .close, action: action) {
      Label("Close", systemImage: "xmark")
        .labelStyle(.iconOnly)
        .font(.title3.weight(.medium))
        .foregroundStyle(.primary)
        .padding(9)
        .frame(maxWidth: fillsHeight ? .infinity : nil, maxHeight: fillsHeight ? .infinity : nil)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .glassEffect(.regular.interactive(), in: Circle())
    .keyboardShortcut(.cancelAction)
  }

  /// The gap from the sheet's edges to the button, the Info sheet header's.
#if os(macOS)
  public static let inset: CGFloat = 14
#else
  public static let inset: CGFloat = 16
#endif
}
#endif
