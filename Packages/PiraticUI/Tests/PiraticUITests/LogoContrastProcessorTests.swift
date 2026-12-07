import CoreGraphics
import XCTest
@testable import PiraticUI

final class LogoContrastProcessorTests: XCTestCase {
  /// Premultiplied RGBA8: `fill` on the left half, transparent on the right.
  private func logo(_ fill: (r: UInt8, g: UInt8, b: UInt8, a: UInt8), width: Int = 8, height: Int = 4) -> CGImage {
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
      for x in 0..<(width / 2) {
        let i = (y * width + x) * 4
        pixels[i] = fill.r; pixels[i + 1] = fill.g; pixels[i + 2] = fill.b; pixels[i + 3] = fill.a
      }
    }
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                     | CGBitmapInfo.byteOrder32Big.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  }

  private func firstPixel(_ image: CGImage) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
    out.withUnsafeMutableBytes { buffer in
      let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                              bitsPerComponent: 8, bytesPerRow: image.width * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                | CGBitmapInfo.byteOrder32Big.rawValue)!
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return Array(out[0..<4])
  }

  func testBlackLogoTurnsWhite() throws {
    let lifted = try XCTUnwrap(LogoContrastProcessor.lifted(logo((0, 0, 0, 255))))
    XCTAssertEqual(firstPixel(lifted), [255, 255, 255, 255])
  }

  func testDarkGreyBrushTurnsLightGrey() throws {
    let lifted = try XCTUnwrap(LogoContrastProcessor.lifted(logo((60, 60, 60, 255))))
    let pixel = firstPixel(lifted)
    XCTAssertEqual(pixel[3], 255)
    XCTAssertGreaterThan(pixel[0], 180)
  }

  func testDarkRedStaysRedNotCyan() throws {
    let lifted = try XCTUnwrap(LogoContrastProcessor.lifted(logo((120, 10, 10, 255))))
    let pixel = firstPixel(lifted)
    // Light now, and still red: red leads, green and blue stay equal (no hue shift).
    XCTAssertEqual(pixel[0], 255)
    XCTAssertGreaterThan(Int(pixel[0]), Int(pixel[1]) + 30)
    XCTAssertGreaterThan(Int(pixel[1]), 150)
    XCTAssertEqual(pixel[1], pixel[2])
  }

  func testWhiteLogoIsLeftAlone() {
    XCTAssertNil(LogoContrastProcessor.lifted(logo((255, 255, 255, 255))))
  }

  func testOpaquePictureIsLeftAlone() {
    let provider = CGDataProvider(data: Data(repeating: 0, count: 16 * 3) as CFData)!
    let opaque = CGImage(width: 4, height: 4, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: 12,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    XCTAssertNil(LogoContrastProcessor.lifted(opaque))
  }

  func testLightOutlineKeepsDarkLogo() {
    // A tenth of the visible pixels are white: a logo built to read on any backdrop.
    let tone = LogoContrastProcessor.Tone(darkShare: 0.85, lightShare: 0.15, coverage: 0.3)
    XCTAssertFalse(LogoContrastProcessor.needsLift(tone))
  }

  func testHalfTransparentBlackStillCountsAsDark() throws {
    // Premultiplied 50% black: RGB 0, alpha 128.
    let lifted = try XCTUnwrap(LogoContrastProcessor.lifted(logo((0, 0, 0, 128))))
    let pixel = firstPixel(lifted)
    XCTAssertEqual(pixel[3], 128)
    XCTAssertEqual(pixel[0], 128)
  }

  /// Premultiplied RGBA8 strip of opaque colours, `share` pixels out of 100 each.
  private func strip(_ parts: [(r: UInt8, g: UInt8, b: UInt8, share: Int)]) -> CGImage {
    var pixels: [UInt8] = []
    for part in parts {
      for _ in 0..<part.share { pixels += [part.r, part.g, part.b, 255] }
    }
    let width = pixels.count / 4
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    return CGImage(width: width, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                     | CGBitmapInfo.byteOrder32Big.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  }

  func testBrightRedLogoIsLeftAlone() {
    // Pure-ish red has the luma of dark grey but glows on a dark backdrop.
    XCTAssertNil(LogoContrastProcessor.lifted(logo((210, 30, 40, 255))))
  }

  func testRedLettersWithNavyBevelAndWhiteRimAreLeftAlone() {
    // Spider-Man: Brand New Day: red fill, navy 3D bevel, a thin white rim, gold subtitle.
    let spiderMan = strip([(200, 25, 35, 45), (20, 30, 80, 45), (250, 250, 250, 4), (60, 45, 15, 6)])
    XCTAssertNil(LogoContrastProcessor.lifted(spiderMan))
  }

  func testDarkLogoWithThinWhiteRimIsLeftAlone() {
    let rimmed = strip([(10, 10, 10, 96), (255, 255, 255, 4)])
    XCTAssertNil(LogoContrastProcessor.lifted(rimmed))
  }

  func testBlackLogoWithGreyAntialiasingStillLifts() {
    let black = strip([(0, 0, 0, 90), (90, 90, 90, 10)])
    XCTAssertNotNil(LogoContrastProcessor.lifted(black))
  }

  func testNavyLogoStillLifts() {
    XCTAssertNotNil(LogoContrastProcessor.lifted(logo((20, 30, 90, 255))))
  }
}
