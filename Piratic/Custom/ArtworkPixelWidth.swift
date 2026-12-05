//
//  ArtworkPixelWidth.swift
//  Piratic
//
//  The `w` the app asks the worker's image route for (`TitleImageRoute`).
//

import Foundation
import PiraticMetadata
import PiraticUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
import CoreGraphics
#endif

/// Pixel widths for title artwork, derived once from the screen the app runs on.
///
/// Each value is the pixels the picture is **drawn** at (slot points × screen scale).
/// The worker owns the size tiers: it snaps `w` up to its own ladder and maps that onto
/// TMDB / tvoe / Kinopoisk sizes, so no TMDB threshold lives here (Sasha 2026-11-29: an
/// iPad wide card asked `w=1280` for a ~230 pt slot).
///
/// Read once and kept: the Home banner and the detail hero must build the **same** URL
/// for a title so the hero draws the banner's bytes from the artwork cache. A width
/// that changed between the two would be a second download of the same logo.
@MainActor
enum ArtworkPixelWidth {
  /// Full-screen textless backdrop: the screen's native width, capped on MacBook-class
  /// panels at 2000 and at 1920 on Apple TV 4K to avoid large decodes.
  static var backdrop: Int { rawBackdrop }

  /// One logo `w` per platform: the largest slot × scale. Slots are
  /// `MediaItemHeroView.logoMaxWidth` (680 tvOS / 440 Mac / 360 iPhone); the worker
  /// caps logos at 1280.
  static var logo: Int { rawLogo }

  /// One poster `w` for every vertical cover (grid, banner, peek, Top Shelf) so a title
  /// is one URL and one cache entry: the widest poster a shelf lays out in any window
  /// this screen can hold, × scale. A grid adds a column as the window grows, so that
  /// stays ~150–235 pt on iPhone, iPad and Mac. tvOS: the fixed 260 pt card, focused.
  static var poster: Int {
#if os(tvOS)
    tvCardPixels(ShelfMetrics.tvCardWidth)
#else
    widestCardPixels { width in ShelfMetrics.posters(width: width, typeSize: .large) }
#endif
  }

  /// One `w` for every wide title card (Continue Watching, Library, History), the same
  /// way as ``poster``. tvOS: the 410 pt "featured" still (4 across), focused — the
  /// widest a wide title card gets there.
  static var wideCard: Int {
#if os(tvOS)
    tvCardPixels(tvWideCardWidth)
#else
    widestCardPixels { width in ShelfMetrics.landscape(width: width, typeSize: .large) }
#endif
  }

  private static var rawBackdrop: Int {
#if os(macOS)
    macBackdrop
#else
    min(screen, 1920)
#endif
  }

  /// Drawn pixels of the largest logo slot. Scale is the platform's typical density
  /// (2× tvOS 4K / Mac, 3× iPhone), not the live window — Home and the title page
  /// must build the same URL.
  private static var rawLogo: Int {
#if os(tvOS)
    Int((680 * 2 as CGFloat).rounded(.up))
#elseif os(macOS)
    Int((440 * 2 as CGFloat).rounded(.up))
#else
    Int((360 * 3 as CGFloat).rounded(.up))
#endif
  }

  /// Native pixels across the longer side — Apple TV 4K reports 3840, not the 1920 pt
  /// UI buffer; an iPhone in portrait still reports its long side, since a banner
  /// rotates with it.
  private static let screen: Int = {
#if canImport(UIKit) && !os(visionOS)
    guard let bounds = uiScreen?.nativeBounds.size else { return 1920 }
    return Int(max(bounds.width, bounds.height))
#elseif canImport(AppKit)
    guard let screen = NSScreen.main else { return 1920 }
    return Int(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor)
#else
    return 1920
#endif
  }()

// visionOS has no `UIScreen`: its windows take the unknown-screen defaults (1920 pt, 2×).
#if canImport(UIKit) && !os(visionOS)
  private static var uiScreen: UIScreen? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return scenes.first(where: { $0.activationState == .foregroundActive })?.screen
      ?? scenes.first?.screen
  }

  /// Pixels per point: 2 on Apple TV 4K (3840 native / 1920 pt), 1 on a 1080p TV.
  private static var uiScale: CGFloat {
    guard let screen = uiScreen, screen.bounds.width > 0 else { return 2 }
    return max(screen.nativeBounds.width, screen.nativeBounds.height)
      / max(screen.bounds.width, screen.bounds.height)
  }
#endif

#if os(tvOS)
  /// `TVPageSection` "featured" stills: 4 across at 1920 is 410 pt.
  private static let tvWideCardWidth: CGFloat = 410

  /// A focused tile grows by ``ShelfMetrics/tvFocusGrowth``; draw it sharp at that size.
  private static func tvCardPixels(_ points: CGFloat) -> Int {
    Int((points * (1 + ShelfMetrics.tvFocusGrowth) * uiScale).rounded(.up))
  }
#else
  /// Pixels of the widest card a shelf lays out in any window up to this screen's
  /// long side: iPhone portrait and landscape, iPad split views, any Mac window.
  private static func widestCardPixels(_ metrics: (CGFloat) -> ShelfMetrics) -> Int {
#if os(macOS)
    let screen = NSScreen.main
    let longSide = screen.map { max($0.frame.width, $0.frame.height) } ?? 1920
    let scale = screen?.backingScaleFactor ?? 2
    let narrowest: CGFloat = 520
#elseif os(visionOS)
    let longSide: CGFloat = 1920
    let scale: CGFloat = 2
    let narrowest: CGFloat = 320
#else
    let bounds = uiScreen?.bounds.size ?? CGSize(width: 1024, height: 768)
    let longSide = max(bounds.width, bounds.height)
    let scale = uiScale
    let narrowest: CGFloat = 320
#endif
    let points = stride(from: narrowest, through: max(longSide, narrowest), by: 10)
      .map { metrics($0).cardWidth(in: $0) }
      .max() ?? MediaCardView.cardWidth
    return Int((points * scale).rounded(.up))
  }
#endif

#if os(macOS)
  /// Worker `w=` for backdrops on Mac. MacBook panels (~286–360 mm wide) cap at 2000:
  /// the screen is ~1500–1700 pt and the sidebar always takes its share, so the hero is
  /// never drawn near 2400 px (Sasha 2026-12-05). iMac / Studio-class (≥ ~400 mm) keep
  /// native Retina width so a large desktop is not starved.
  private static let macBookBackdropCap = 2000

  private static let macBackdrop: Int = {
    guard let screen = NSScreen.main else { return min(Self.screen, macBookBackdropCap) }
    let native = Int(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor)
    return isMacBookClassDisplay(screen) ? min(native, macBookBackdropCap) : native
  }()

  /// Physical panel width separates laptops from desktop displays better than pixel count
  /// (a 16″ MBP on "More Space" can exceed 4k px while still being a laptop).
  private static func isMacBookClassDisplay(_ screen: NSScreen) -> Bool {
    let laptopWidthMM: CGFloat = 400
    guard
      let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    else {
      // Unknown display id: treat ≤ 16″ Retina native (3456) as laptop-class.
      return Int(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor) <= 3456
    }
    let mm = CGDisplayScreenSize(CGDirectDisplayID(number.uint32Value))
    if mm.width > 0 { return mm.width < laptopWidthMM }
    return Int(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor) <= 3456
  }
#endif
}
