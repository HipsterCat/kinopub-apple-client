//
//  PiraticGlassRim.swift
//  PiraticUI
//

import SwiftUI

/// Cheap glass imitation: a hairline diagonal stroke on clipped artwork.
/// Not Liquid Glass — no backdrop sampling. Used on iOS/macOS card art and
/// cast portraits; tvOS keeps system focus chrome instead.
public extension View {
  func piraticGlassRim<S: InsettableShape>(in shape: S) -> some View {
    modifier(PiraticGlassRimModifier(shape: shape))
  }
}

private struct PiraticGlassRimModifier<S: InsettableShape>: ViewModifier {
  let shape: S

  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    let rim = colorScheme == .dark ? Color.white : Color.black
    // One flat colour, the old diagonal 0.14 → 0.22 gradient's middle. A gradient stroke
    // is a `PaintShapeLayer` on the Mac, rasterised by CoreGraphics on the CPU, one
    // poster-sized layer per card, every card on Home (Instruments, 2026-12-06); a solid
    // stroke stays a GPU shape layer. At 0.5 pt the gradient was not visible.
    content.overlay {
      shape.strokeBorder(rim.opacity(0.18), lineWidth: 0.5)
    }
  }
}
