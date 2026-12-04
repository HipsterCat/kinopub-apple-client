//
//  PiraticGlass.swift
//  PiraticUI
//

import SwiftUI

/// The **only** place `glassEffect` is written. Call sites use `piraticGlass` /
/// `piraticPlayerGlass` so tint conventions, accessibility degradation, and the
/// low-power Apple TV substitute all live in one file. Every Apple target is on
/// the 26 baseline, so no availability branching is needed.
///
/// The system button styles — `.buttonStyle(.glass)` / `.glassProminent` — are a
/// separate, fully system-owned path. They degrade on their own and deliberately
/// do **not** route through here.
///
/// `piraticGlassGroup` is the same rule applied to `GlassEffectContainer`: call sites
/// group sibling `piraticGlass` / `piraticPlayerGlass` surfaces through it rather than
/// writing `GlassEffectContainer` inline, so the "no raw glass API at call sites"
/// rule holds for grouping too. Reach for it only where two or more of those
/// surfaces actually sit next to each other — most of the app's chrome (hero
/// action row, `.buttonStyle(.glass)` buttons) isn't `piraticGlass` at all, and
/// wrapping non-glass content in a container does nothing.
public extension View {
  /// Liquid Glass over static content: chrome, chips, floating panels.
  func piraticGlass(in shape: some Shape,
                 tint: Color? = nil,
                 interactive: Bool = false) -> some View {
    modifier(PiraticGlassModifier(shape: shape,
                              tint: tint,
                              interactive: interactive,
                              overVideo: false))
  }

  /// Glass for surfaces drawn over **live video** — player HUD, controls, notices.
  ///
  /// Backdrop-sampling effects make the render server re-sample and re-blur the
  /// covered video region on every video frame. A12-class Apple TVs pay for that
  /// as a visible spike whenever the overlay is up, so those boxes get a
  /// non-sampling opaque fill instead.
  func piraticPlayerGlass(in shape: some Shape, tint: Color? = nil) -> some View {
    modifier(PiraticGlassModifier(shape: shape,
                              tint: tint,
                              interactive: false,
                              overVideo: true))
  }

  /// Glass for **playback controls** over video, in the system player's recipe: clear
  /// glass, so the picture shows through it, over a black `dim` that keeps white glyphs
  /// legible on any frame, with a thin white rim (`hairline` opacity, `hairlineWidth`
  /// points) — the regular frost read as a flat grey shape over footage. The same
  /// fallbacks as `piraticPlayerGlass` when the backdrop must not be sampled.
  func piraticVideoControlGlass(in shape: some InsettableShape,
                                dim: Double = 0.3,
                                hairline: Double = 0.2,
                                hairlineWidth: CGFloat = 1,
                                interactive: Bool = false) -> some View {
    modifier(PiraticGlassModifier(shape: shape,
                              tint: nil,
                              interactive: interactive,
                              overVideo: true,
                              clear: true))
      .background(.black.opacity(dim), in: shape)
      .overlay {
        if hairline > 0, hairlineWidth > 0 {
          shape.strokeBorder(.white.opacity(hairline), lineWidth: hairlineWidth)
            .allowsHitTesting(false)
        }
      }
  }
}

/// Groups sibling `piraticGlass` / `piraticPlayerGlass` surfaces into one `GlassEffectContainer`
/// so the system renders them in a single pass instead of re-sampling the backdrop once
/// per surface. Only worth reaching for where two or more such surfaces are actually
/// adjacent — a container around a single glass view, or around non-glass content, does
/// nothing.
///
/// `spacing` must stay at or below the surrounding stack's own spacing: a container
/// spacing *larger* than the stack's makes the glass shapes blend into each other at
/// rest, which is only correct when merging is the intent. `nil` (the default) uses the
/// system's own default spacing.
@MainActor
public func piraticGlassGroup<Content: View>(spacing: CGFloat? = nil,
                                          @ViewBuilder content: () -> Content) -> some View {
#if os(visionOS)
  content()
#else
  GlassEffectContainer(spacing: spacing, content: content)
#endif
}

private struct PiraticGlassModifier<S: Shape>: ViewModifier {
  let shape: S
  let tint: Color?
  let interactive: Bool
  let overVideo: Bool
  /// `.clear` rather than `.regular`: the picture refracts through (`piraticVideoControlGlass`).
  var clear = false

  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast

  /// Reduce Transparency and Increase Contrast both mean "stop sampling the
  /// backdrop"; over video we add the hardware check on top.
  private var mustNotSample: Bool {
    if reduceTransparency || contrast == .increased { return true }
    return overVideo && DevicePower.isLowPowerAppleTV
  }

#if !os(visionOS)
  private var glass: Glass {
    var glass = clear ? Glass.clear : Glass.regular
    if let tint { glass = glass.tint(tint) }
    if interactive { glass = glass.interactive() }
    return glass
  }
#endif

  @ViewBuilder
  func body(content: Content) -> some View {
    if mustNotSample {
      content.background(shape.fill(Color.Piratic.glassSubstitute))
    } else {
#if os(visionOS)
      // visionOS glass is a material; it takes no tint (see the mapping below).
      content.background(.regularMaterial, in: shape)
#else
      content.glassEffect(glass, in: shape)
#endif
    }
  }
}

#if os(visionOS)
// visionOS has no Liquid Glass: `Glass`, `glassEffect`, `GlassEffectContainer` and the
// `.glass` / `.glassProminent` button styles are all unavailable there. Its own glass is
// the window and ornament material — `glassBackgroundEffect` — and the system bordered
// button styles drawn on it. These map the iOS vocabulary onto that so shared call
// sites compile unchanged and get visionOS's native look; the SDK's unavailable
// declarations rank below these in overload resolution. Tints are dropped: visionOS
// glass is not tinted.
public extension PrimitiveButtonStyle where Self == BorderedButtonStyle {
  static var glass: BorderedButtonStyle { .bordered }
}

public extension PrimitiveButtonStyle where Self == BorderedProminentButtonStyle {
  static var glassProminent: BorderedProminentButtonStyle { .borderedProminent }
}

/// Stands in for `Glass` in `glassEffect(_:in:)` call sites on visionOS.
public struct VisionGlass: Sendable {
  public static let regular = VisionGlass()
  public static let clear = VisionGlass()
  public func tint(_ color: Color?) -> VisionGlass { self }
  public func interactive(_ isEnabled: Bool = true) -> VisionGlass { self }
}

public extension View {
  func glassEffect(_ glass: VisionGlass = .regular, in shape: some InsettableShape) -> some View {
    glassBackgroundEffect(in: shape)
  }
}
#endif
