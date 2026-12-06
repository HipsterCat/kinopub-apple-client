//
//  ArtworkColors.swift
//  PiraticUI
//
//  The four quadrant colours the worker sends with a poster, backdrop or cover
//  (`X-Piratic-Colors: tl,tr,bl,br`, piratic-watch src/imagecolors.js), and the mesh they
//  draw. Plex's UltraBlur works the same way (four corner colours from the server, the
//  gradient drawn by the client): a background in the picture's colours costs a 3×3
//  `MeshGradient` — one GPU pass, no bitmap, no blur — and is known the moment the picture
//  is (Sasha, 2026-12-03).
//

import SwiftUI

public struct ArtworkColors: Hashable, Sendable, RawRepresentable {
  /// The response header carrying them.
  public static let header = "X-Piratic-Colors"
  /// Settings › Appearance › «Фон детальной страницы» = «Цвета картинки» (the app's
  /// `ArtworkColorBackdropPreference`). The coloured stand-ins for loading pictures do
  /// not depend on it.
  public static let preferenceKey = "artwork.colorBackdrop"

  public struct RGB: Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
      self.red = red
      self.green = green
      self.blue = blue
    }

    /// Relative luminance (Rec. 709 weights on the sRGB values), 0 black … 1 white: how
    /// light the picture is there, for choosing ink over it.
    public var luminance: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }

    /// The average of `colors` (an empty list is black).
    public static func average(_ colors: [RGB]) -> RGB {
      let n = Double(max(colors.count, 1))
      return RGB(red: colors.map(\.red).reduce(0, +) / n,
                 green: colors.map(\.green).reduce(0, +) / n,
                 blue: colors.map(\.blue).reduce(0, +) / n)
    }

    init?(hex: Substring) {
      guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
      red = Double((value >> 16) & 0xff) / 255
      green = Double((value >> 8) & 0xff) / 255
      blue = Double(value & 0xff) / 255
    }

    var hex: String {
      [red, green, blue]
        .map { String(format: "%02x", Int(($0 * 255).rounded()).clamped(0, 255)) }
        .joined()
    }

    static func mix(_ colors: [RGB]) -> RGB {
      let n = Double(max(colors.count, 1))
      return RGB(red: colors.map(\.red).reduce(0, +) / n,
                 green: colors.map(\.green).reduce(0, +) / n,
                 blue: colors.map(\.blue).reduce(0, +) / n)
    }
  }

  public var topLeading: RGB
  public var topTrailing: RGB
  public var bottomLeading: RGB
  public var bottomTrailing: RGB

  public init(topLeading: RGB, topTrailing: RGB, bottomLeading: RGB, bottomTrailing: RGB) {
    self.topLeading = topLeading
    self.topTrailing = topTrailing
    self.bottomLeading = bottomLeading
    self.bottomTrailing = bottomTrailing
  }

  /// `tl,tr,bl,br`, lowercase hex without `#` — the header's own form.
  public init?(rawValue: String) {
    let parts = rawValue.trimmingCharacters(in: .whitespaces).lowercased().split(separator: ",")
    guard parts.count == 4 else { return nil }
    let rgb = parts.compactMap { RGB(hex: $0.trimmingCharacters(in: .whitespaces)[...]) }
    guard rgb.count == 4 else { return nil }
    self.init(topLeading: rgb[0], topTrailing: rgb[1], bottomLeading: rgb[2], bottomTrailing: rgb[3])
  }

  public var rawValue: String {
    [topLeading, topTrailing, bottomLeading, bottomTrailing].map(\.hex).joined(separator: ",")
  }

  /// The colours as a background: each one kept to a dark brightness (text over it is
  /// forced dark, as over the blurred backdrop), a touch more saturated, and the hue
  /// nudged a little — Plex's look, where a greenish poster gives a dark green page.
  /// `brightness` is the ceiling; Increase Contrast passes a lower one.
  public func backdrop(brightness: Double = 0.34, saturation: Double = 1.15, hueShift: Double = 0.015) -> ArtworkColors {
    func tone(_ c: RGB) -> RGB {
      var (h, s, b) = c.hsb
      h = (h + hueShift).truncatingRemainder(dividingBy: 1)
      s = min(1, s * saturation)
      // Keep the order of light and dark between corners, inside the ceiling.
      b = min(brightness, 0.08 + b * (brightness - 0.08) / 0.75)
      return RGB(hue: h, saturation: s, brightness: b)
    }
    return ArtworkColors(topLeading: tone(topLeading), topTrailing: tone(topTrailing),
                         bottomLeading: tone(bottomLeading), bottomTrailing: tone(bottomTrailing))
  }

  /// 3×3 mesh colours, row by row: the corners, edge midpoints mixed from their two
  /// corners, and the centre from all four.
  public var meshColors: [Color] {
    let tl = topLeading, tr = topTrailing, bl = bottomLeading, br = bottomTrailing
    let grid: [RGB] = [
      tl, .mix([tl, tr]), tr,
      .mix([tl, bl]), .mix([tl, tr, bl, br]), .mix([tr, br]),
      bl, .mix([bl, br]), br,
    ]
    return grid.map { Color(red: $0.red, green: $0.green, blue: $0.blue) }
  }
}

/// A full-bleed mesh in a picture's colours. `colors` changing animates in place under
/// the caller's animation (a `MeshGradient`'s colours are animatable), so a new title's
/// colours cross-fade without a second layer.
public struct ArtworkColorMesh: View {
  public let colors: ArtworkColors
  /// The brightness ceiling (`ArtworkColors.backdrop`). The page background keeps it dark;
  /// a stand-in for the picture itself (`placeholder`) stays close to the picture.
  private let brightness: Double
  @Environment(\.colorSchemeContrast) private var contrast

  public init(colors: ArtworkColors, brightness: Double = 0.34) {
    self.colors = colors
    self.brightness = brightness
  }

  /// Brightness for a mesh standing in for a picture that is still loading.
  public static let placeholderBrightness = 0.7

  public var body: some View {
    let toned = colors.backdrop(brightness: contrast == .increased ? brightness * 0.65 : brightness)
    MeshGradient(
      width: 3, height: 3,
      points: Self.points,
      colors: toned.meshColors,
      background: .black,
      smoothsColors: true
    )
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  /// Centre pulled a little up and to the leading side: most posters and backdrops are
  /// lit there, and an even grid reads as four flat tiles.
  private static let points: [SIMD2<Float>] = [
    [0, 0], [0.5, 0], [1, 0],
    [0, 0.5], [0.45, 0.45], [1, 0.5],
    [0, 1], [0.5, 1], [1, 1],
  ]
}

private extension ArtworkColors.RGB {
  var hsb: (Double, Double, Double) {
    let maxC = max(red, green, blue), minC = min(red, green, blue)
    let delta = maxC - minC
    var hue = 0.0
    if delta > 0 {
      if maxC == red { hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6) }
      else if maxC == green { hue = (blue - red) / delta + 2 }
      else { hue = (red - green) / delta + 4 }
      hue /= 6
      if hue < 0 { hue += 1 }
    }
    return (hue, maxC == 0 ? 0 : delta / maxC, maxC)
  }

  init(hue: Double, saturation: Double, brightness: Double) {
    let h = (hue * 6).truncatingRemainder(dividingBy: 6)
    let c = brightness * saturation
    let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
    let m = brightness - c
    let (r, g, b): (Double, Double, Double)
    switch h {
    case ..<1: (r, g, b) = (c, x, 0)
    case ..<2: (r, g, b) = (x, c, 0)
    case ..<3: (r, g, b) = (0, c, x)
    case ..<4: (r, g, b) = (0, x, c)
    case ..<5: (r, g, b) = (x, 0, c)
    default: (r, g, b) = (c, 0, x)
    }
    self.init(red: r + m, green: g + m, blue: b + m)
  }
}

private extension Int {
  func clamped(_ low: Int, _ high: Int) -> Int { Swift.min(Swift.max(self, low), high) }
}

#if DEBUG
#Preview("Plex sample") {
  ArtworkColorMesh(colors: ArtworkColors(rawValue: "3f280a,6b4713,1c425d,0f2a43")!)
    .ignoresSafeArea()
}
#endif

/// The colour mesh of the first of `urls` whose colours are known, in place of
/// `fallback` (the blurred copy it stands in for). Colours already remembered paint on
/// the first frame; otherwise the picture is fetched (the same request the fallback
/// makes, so Nuke shares it) and the mesh fades in over the fallback once its colours
/// are in. A picture that never brings colours (not a worker poster, backdrop or cover)
/// keeps the fallback.
public struct ArtworkColorBackdrop<Fallback: View>: View {
  public let urls: [URL]
  /// Colours known before any picture: the title's card carries them
  /// (`TitleMetadata.pictureColors`). Used only while none of `urls` has its own.
  public let seed: ArtworkColors?
  private let fallback: Fallback
  @State private var colors: ArtworkColors?

  public init(urls: [URL], seed: ArtworkColors? = nil, @ViewBuilder fallback: () -> Fallback) {
    self.urls = urls
    self.seed = seed
    self.fallback = fallback()
    _colors = State(initialValue: Self.known(urls) ?? seed)
  }

  public var body: some View {
    ZStack {
      if let colors {
        ArtworkColorMesh(colors: colors)
          .transition(.opacity)
      } else {
        fallback
      }
    }
    .animation(Self.crossfade, value: colors)
    // The card's colours arriving later only repaint while nothing better is up; they never
    // restart (and so never cancel) the look-up of the picture's own.
    .onChange(of: seed) { old, new in
      if let known = Self.known(urls) {
        colors = known
        return
      }
      guard colors == nil || colors == old else { return }
      colors = new
    }
    .task(id: urls) {
      if let known = Self.known(urls) {
        colors = known
        return
      }
      // The card's colours paint now; the picture's own replace them once it says them.
      // Without a seed, another picture's colours never stay up behind this one.
      colors = seed
      for url in urls {
        _ = try? await Artwork.image(for: url, size: Self.probe)
        guard !Task.isCancelled else { return }
        // A picture drawn from the disk cache brought no headers: ask the worker once.
        if let measured = await Artwork.fetchColors(for: url) {
          guard !Task.isCancelled else { return }
          colors = measured
          return
        }
        guard !Task.isCancelled else { return }
      }
    }
  }

  private static func known(_ urls: [URL]) -> ArtworkColors? {
    for url in urls {
      if let colors = Artwork.colors(for: url) { return colors }
    }
    return nil
  }

  /// The decode the fallback's blur buffer uses: no extra bitmap for the probe.
  private static var probe: CGSize { CGSize(width: 160, height: 90) }
  /// One title's colours to the next, and the fallback giving way.
  static var crossfade: Animation { .easeInOut(duration: 0.6) }
}
