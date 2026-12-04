#if os(macOS)
import XCTest
import SwiftUI
import AppKit
@testable import PiraticUI

/// Render cost of the page backgrounds, one full frame each at a Mac window size, 2×:
/// the blurred picture (`MediaItemBlurredBackdrop`'s recipe: 160×90 buffer, blur 6 opaque,
/// saturation, scaled up, dim), the 3×3 colour mesh (`ArtworkColorMesh`), a 2×2 mesh and
/// a plain two-colour diagonal gradient. Prints ms per frame; not an assertion.
@MainActor
final class BackdropRenderBenchmarkTests: XCTestCase {
  private static let size = CGSize(width: 1512, height: 982)
  private static let frames = 60
  private static let colors = ArtworkColors(rawValue: "3f280a,6b4713,1c425d,0f2a43")!

  /// A busy 1280×720 stand-in for a backdrop, already decoded.
  private static let picture: NSImage = {
    let image = NSImage(size: NSSize(width: 1280, height: 720))
    image.lockFocus()
    for i in 0..<400 {
      NSColor(hue: CGFloat(i % 37) / 37, saturation: 0.7, brightness: CGFloat(i % 11) / 11, alpha: 1).setFill()
      NSRect(x: (i * 53) % 1280, y: (i * 29) % 720, width: 90, height: 60).fill()
    }
    image.unlockFocus()
    return image
  }()

  func testRenderCost() {
    let size = Self.size
    let blurred = AnyView(
      ZStack {
        Color.black
        Image(nsImage: Self.picture).resizable().aspectRatio(contentMode: .fill)
          .frame(width: 160, height: 90).clipped()
          .blur(radius: 6, opaque: true)
          .saturation(1.3)
          .scaleEffect(max(size.width / 160, size.height / 90))
          .frame(width: size.width, height: size.height)
        Color.black.opacity(0.45)
      }
      .frame(width: size.width, height: size.height).clipped()
    )
    let mesh3 = AnyView(ArtworkColorMesh(colors: Self.colors).frame(width: size.width, height: size.height))
    let toned = Self.colors.backdrop()
    let mesh2 = AnyView(
      MeshGradient(width: 2, height: 2, points: [[0, 0], [1, 0], [0, 1], [1, 1]],
                   colors: [toned.topLeading, toned.topTrailing, toned.bottomLeading, toned.bottomTrailing]
                     .map { Color(red: $0.red, green: $0.green, blue: $0.blue) })
        .frame(width: size.width, height: size.height)
    )
    let linear = AnyView(
      LinearGradient(colors: [toned.topLeading, toned.bottomTrailing].map { Color(red: $0.red, green: $0.green, blue: $0.blue) },
                     startPoint: UnitPoint(x: 0.3, y: 0.1), endPoint: UnitPoint(x: 0.7, y: 0.9))
        .frame(width: size.width, height: size.height)
    )

    var lines: [String] = []
    for (name, view) in [("blurred picture", blurred), ("mesh 3x3", mesh3), ("mesh 2x2", mesh2), ("linear 2 colours", linear)] {
      lines.append(String(format: "%@: %.2f ms/frame", name, Self.measure(view)))
    }
    lines.append(String(format: "picture to 160x90 bitmap (blur prep, per title): %.2f ms", Self.measureDownscale()))
    print("BACKDROP-BENCH " + lines.joined(separator: " | "))
  }

  private static func measure(_ view: AnyView) -> Double {
    // A renderer caches its image, and `cgImage` draws lazily: a new renderer per frame,
    // and the pixels read back, or nothing is drawn at all.
    func frame() -> Int {
      let renderer = ImageRenderer(content: view)
      renderer.scale = 2
      return renderer.cgImage?.dataProvider?.data.map(CFDataGetLength) ?? 0
    }
    _ = frame() // warm up
    let start = CFAbsoluteTimeGetCurrent()
    var bytes = 0
    for _ in 0..<frames { bytes &+= frame() }
    XCTAssertGreaterThan(bytes, 0)
    return (CFAbsoluteTimeGetCurrent() - start) * 1000 / Double(frames)
  }

  private static func measureDownscale() -> Double {
    let start = CFAbsoluteTimeGetCurrent()
    for _ in 0..<frames {
      let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 160, pixelsHigh: 90, bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      picture.draw(in: NSRect(x: 0, y: 0, width: 160, height: 90))
      NSGraphicsContext.restoreGraphicsState()
    }
    return (CFAbsoluteTimeGetCurrent() - start) * 1000 / Double(frames)
  }
}
#endif
