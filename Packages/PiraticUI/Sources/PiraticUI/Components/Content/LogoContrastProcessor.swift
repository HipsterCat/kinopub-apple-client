//
//  LogoContrastProcessor.swift
//  PiraticUI
//
//  Title logos are always drawn over a dark backdrop. Some titles only have a black
//  logo (Kim Gordon's Tiny Desk, fanart.tv music logos), which disappears there. The
//  logo decode flips the lightness of a dark logo once, inside Nuke's decode, so every
//  slot (title page, Home banner, tvOS hero, season rail) paints a readable one from the
//  same cache entry at no cost per frame (Sasha, 2026-12-02).
//

import CoreGraphics
import Foundation
import Nuke

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Flips the lightness of a logo whose drawn pixels are mostly dark, keeping each pixel's
/// hue and saturation (YCbCr: Y → 1 − Y), so black lettering turns white, a dark grey
/// brush stays a brush, and a deep red turns a light red instead of cyan. A logo with
/// enough light in it (white lettering, a light outline round dark type) is left alone,
/// and so is a logo in a bright, saturated colour: pure red has the luma of a dark grey
/// but reads on a dark backdrop (Spider-Man: Brand New Day's red letters with a white rim
/// turned pink and its gold subtitle murky, Sasha 2026-12-07).
struct LogoContrastProcessor: ImageProcessing, Sendable {
  var identifier: String { "com.piratic.artwork.logo-contrast/2" }

  func process(_ image: PlatformImage) -> PlatformImage? {
    guard let cgImage = Self.cgImage(of: image),
          let lifted = Self.lifted(cgImage) else { return image }
#if canImport(UIKit)
    return UIImage(cgImage: lifted, scale: image.scale, orientation: image.imageOrientation)
#else
    return NSImage(cgImage: lifted, size: image.size)
#endif
  }

  // MARK: - Decision

  /// What the logo's visible pixels look like, alpha-weighted.
  struct Tone: Equatable {
    /// Share of the visible pixels darker than ``darkLuma``.
    var darkShare: Double
    /// Share of the visible pixels lighter than ``lightLuma``.
    var lightShare: Double
    /// Share of the picture the logo covers at all.
    var coverage: Double
  }

  /// Below this, a pixel reads as dark on the hero's darkened backdrop
  /// — unless one of its channels is bright (see ``darkValue``).
  static let darkLuma = 0.35
  /// A pixel whose brightest channel reaches this is a bright colour, not a dark one,
  /// whatever its luma: saturated red (200, 30, 40) has luma 0.24 yet glows on black.
  /// A deep red (120, 10, 10) or navy stays below it and still counts as dark.
  static let darkValue = 0.5
  /// Above this, a pixel already reads on it.
  static let lightLuma = 0.6

  /// Lift only when nearly all of the logo is dark and almost none of it is light: a logo
  /// with a light outline, light letters or bright colour already reads and keeps its
  /// colours. A thin light rim is only a few percent of the pixels, so a small light share
  /// is enough to leave the logo alone; a truly black logo has none at all.
  static func needsLift(_ tone: Tone) -> Bool {
    tone.coverage > 0.005 && tone.darkShare >= 0.75 && tone.lightShare <= 0.02
  }

  // MARK: - Pixels

  /// Premultiplied RGBA8, the layout every branch below reads and writes.
  private static let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    | CGBitmapInfo.byteOrder32Big.rawValue

  static func lifted(_ cgImage: CGImage) -> CGImage? {
    let width = cgImage.width
    let height = cgImage.height
    guard width > 0, height > 0, width * height <= 4_000_000 else { return nil }
    // An opaque picture is not a cut-out logo; nothing to lift against a backdrop.
    switch cgImage.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast: return nil
    default: break
    }
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
      guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                    bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                    space: space, bitmapInfo: bitmapInfo) else { return false }
      context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn, needsLift(tone(of: pixels)) else { return nil }
    flipLightness(&pixels)
    guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: bytesPerRow, space: space,
                   bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo), provider: provider,
                   decode: nil, shouldInterpolate: true, intent: .defaultIntent)
  }

  /// Alpha-weighted tone of premultiplied RGBA8 pixels. Nearly transparent fringe
  /// (anti-aliasing, soft shadows baked into the PNG) does not vote.
  static func tone(of pixels: [UInt8]) -> Tone {
    var total = 0.0, dark = 0.0, light = 0.0
    let count = pixels.count / 4
    var index = 0
    while index < pixels.count {
      let alpha = Int(pixels[index + 3])
      if alpha >= 64 {
        let a = Double(alpha)
        let r = Double(pixels[index]), g = Double(pixels[index + 1]), b = Double(pixels[index + 2])
        let luma = (0.2126 * r + 0.7152 * g + 0.0722 * b) / a
        let value = max(r, g, b) / a
        let weight = a / 255
        total += weight
        if luma > lightLuma {
          light += weight
        } else if luma < darkLuma && value < darkValue {
          dark += weight
        }
      }
      index += 4
    }
    guard total > 0, count > 0 else { return Tone(darkShare: 0, lightShare: 0, coverage: 0) }
    return Tone(darkShare: dark / total, lightShare: light / total, coverage: total / Double(count))
  }

  /// Y → 1 − Y per pixel, chroma kept: adding the same amount to R, G and B moves luma by
  /// that amount (the weights sum to 1) and leaves the colour differences as they were.
  /// In premultiplied terms the new luma is `a − Y·a`, so alpha never has to be divided
  /// out. Where a channel would clip, the colour differences shrink together instead, so
  /// the hue stays (a light colour simply cannot hold a dark one's saturation).
  static func flipLightness(_ pixels: inout [UInt8]) {
    var index = 0
    while index < pixels.count {
      let alpha = Double(pixels[index + 3])
      if alpha > 0 {
        let r = Double(pixels[index]), g = Double(pixels[index + 1]), b = Double(pixels[index + 2])
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let flipped = alpha - luma
        let high = max(r, g, b) - luma, low = luma - min(r, g, b)
        var keep = 1.0
        if high > 0, flipped + high > alpha { keep = min(keep, (alpha - flipped) / high) }
        if low > 0, flipped - low < 0 { keep = min(keep, flipped / low) }
        func channel(_ value: Double) -> UInt8 {
          UInt8(min(alpha, max(0, flipped + (value - luma) * keep)).rounded())
        }
        pixels[index] = channel(r)
        pixels[index + 1] = channel(g)
        pixels[index + 2] = channel(b)
      }
      index += 4
    }
  }

  static func cgImage(of image: PlatformImage) -> CGImage? {
#if canImport(UIKit)
    image.cgImage
#else
    image.cgImage(forProposedRect: nil, context: nil, hints: nil)
#endif
  }
}

/// How light a picture is in a part of it: for choosing ink over it (the title page's
/// caption under the logo, Sasha 2026-12-06). The worker's quadrant colours
/// (`ArtworkColors`) average a whole quarter — TRON: Ares' dark towers outvoted the bright
/// fog right under the caption — so the decoded picture itself is read, in the caption's
/// own box, shrunk to a few pixels.
public enum ArtworkLuminance {
  /// Mean relative luminance (Rec. 709 weights on sRGB, 0 black … 1 white) of `image`
  /// inside `unitRect`: shares of its width and height, origin top-left. Nil for an empty
  /// box. A 16×4 redraw: cheap enough to run whenever the picture or the box changes,
  /// never per frame.
  public static func mean(of image: CGImage, in unitRect: CGRect) -> Double? {
    let width = CGFloat(image.width), height = CGFloat(image.height)
    let box = CGRect(x: unitRect.minX * width, y: unitRect.minY * height,
                     width: unitRect.width * width, height: unitRect.height * height)
      .integral
      .intersection(CGRect(x: 0, y: 0, width: width, height: height))
    guard !box.isEmpty, let crop = image.cropping(to: box),
          let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    let columns = 16, rows = 4
    var pixels = [UInt8](repeating: 0, count: columns * rows * 4)
    let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
      guard let context = CGContext(data: buffer.baseAddress, width: columns, height: rows,
                                    bitsPerComponent: 8, bytesPerRow: columns * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
      context.interpolationQuality = .medium
      context.draw(crop, in: CGRect(x: 0, y: 0, width: columns, height: rows))
      return true
    }
    guard drawn else { return nil }
    var sum = 0.0
    for index in stride(from: 0, to: pixels.count, by: 4) {
      sum += 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1])
        + 0.0722 * Double(pixels[index + 2])
    }
    return sum / Double(columns * rows) / 255
  }

  /// The bitmap behind a decoded picture.
  public static func cgImage(of image: PlatformImage) -> CGImage? {
    LogoContrastProcessor.cgImage(of: image)
  }
}
