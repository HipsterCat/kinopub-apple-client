//
//  CompactHeroPicture.swift
//  PiraticUI
//
//  The phone hero's picture, shared by the Home banner and the title page so both read
//  the same (Sasha, 2026-11-10: the banner was the one that looked right).
//

import SwiftUI

#if os(iOS) || os(visionOS)
/// A 16:10 still under the bars, and the same picture carried on above it (under the
/// status bar) and below it (under the words) by the system's background extension —
/// that whole layer blurred into glass, with the sharp still over it fading out toward
/// both edges, so it melts into the glass instead of stopping on a line (Sasha,
/// 2026-10-30). Cropped from the **top** (not the middle) so opening a title does not
/// jump; the layer is `height` tall from the top of the screen (Sasha, 2026-11-26).
public struct CompactHeroPicture: View {
  private let urls: [URL]
  private let width: CGFloat
  private let pictureWidth: CGFloat
  private let height: CGFloat
  private let topBleed: CGFloat
  private let onLoaded: (() -> Void)?
  private let onFailed: (() -> Void)?
  private let stillHeight: CGFloat?
  private let fromTop: Bool
  private let blursBelow: Bool
  private let showsSharp: Bool

  /// `pictureWidth`: wider than `width` when the picture drifts (the banner's pager).
  /// `stillHeight`: the sharp picture's height under the bars, 16:10 of the width when nil.
  /// `fromTop`: the sharp picture starts at the top of the screen, under the bars, with
  /// no blurred extension above it — the title page (Sasha, 2026-11-16).
  /// `blursBelow` false (`fromTop` only): no blurred copy under the words; the sharp
  /// picture fades out over a longer run (`fromTopLongFade`) into whatever is behind the
  /// hero — the title page's own blurred backdrop.
  public init(urls: [URL], width: CGFloat, pictureWidth: CGFloat? = nil, height: CGFloat,
              topBleed: CGFloat, stillHeight: CGFloat? = nil, fromTop: Bool = false,
              blursBelow: Bool = true, showsSharp: Bool = true,
              onLoaded: (() -> Void)? = nil, onFailed: (() -> Void)? = nil) {
    self.blursBelow = blursBelow
    self.showsSharp = showsSharp
    self.urls = urls
    self.width = width
    self.pictureWidth = pictureWidth ?? width
    self.height = height
    self.topBleed = topBleed
    self.stillHeight = stillHeight
    self.fromTop = fromTop
    self.onLoaded = onLoaded
    self.onFailed = onFailed
  }

  /// The phone's still: 16:10 of the width.
  public static func stillHeight(width: CGFloat) -> CGFloat { (width * 10 / 16).rounded() }

  public var body: some View {
    if fromTop {
      fromTopBody
    } else {
      bannerBody
    }
  }

  /// One picture from the top edge down to the end of the still, fading out over its
  /// lower part into the same picture carried on below as blurred glass.
  private var fromTopBody: some View {
    let picture = Self.fromTopPictureHeight(width: width, topBleed: topBleed, stillHeight: stillHeight)
    let below = max(height - picture, 0)
    return ZStack(alignment: .top) {
      if blursBelow {
        FallbackRemoteImage(urls: urls, contentMode: .fill,
                            size: CGSize(width: pictureWidth, height: picture),
                            resizeMode: .fillTop)
          .frame(width: pictureWidth, height: picture, alignment: .top)
          .clipped()
          .backgroundExtensionEffect()
          .safeAreaPadding(.bottom, below)
          .blur(radius: width * 0.06, opaque: true)
      }
      FallbackRemoteImage(urls: urls, contentMode: .fill,
                          size: CGSize(width: pictureWidth, height: picture),
                          resizeMode: .fillTop,
                          onLoaded: onLoaded, onFailed: onFailed)
        .frame(width: pictureWidth, height: picture, alignment: .top)
        .clipped()
        .mask { blursBelow ? Self.fromTopFade : Self.fromTopLongFade }
        // `showsSharp` false (`fromTop` only): what plays over the sharp still (the title
        // page's trailer) replaces it; the still stays loaded, only undrawn.
        .opacity(showsSharp ? 1 : 0)
    }
    .frame(width: pictureWidth, height: height, alignment: .top)
  }

  /// How the sharp `fromTop` picture fades into its blurred copy below. Public for what
  /// plays over the sharp part — the title page's trailer fades out the same way.
  public static var fromTopFade: LinearGradient {
    LinearGradient(stops: [
      .init(color: .black, location: 0),
      .init(color: .black, location: 0.6),
      .init(color: .clear, location: 1)
    ], startPoint: .top, endPoint: .bottom)
  }

  /// The `blursBelow: false` fade: from a third of the way down, eased, so no edge of
  /// the picture (or of a trailer playing over it) shows behind the words below.
  public static var fromTopLongFade: LinearGradient {
    LinearGradient(stops: [
      .init(color: .black, location: 0),
      .init(color: .black, location: 0.35),
      .init(color: .black.opacity(0.75), location: 0.55),
      .init(color: .black.opacity(0.35), location: 0.75),
      .init(color: .black.opacity(0.1), location: 0.9),
      .init(color: .clear, location: 1)
    ], startPoint: .top, endPoint: .bottom)
  }

  /// The sharp `fromTop` picture's height: the bars it runs under plus the still.
  public static func fromTopPictureHeight(width: CGFloat, topBleed: CGFloat, stillHeight: CGFloat?) -> CGFloat {
    topBleed + (stillHeight ?? Self.stillHeight(width: width))
  }

  private var bannerBody: some View {
    let still = stillHeight ?? Self.stillHeight(width: width)
    let below = max(height - topBleed - still, 0)
    return ZStack(alignment: .top) {
      FallbackRemoteImage(urls: urls, contentMode: .fill,
                          size: CGSize(width: pictureWidth, height: still),
                          resizeMode: .fillTop)
        .frame(width: pictureWidth, height: still, alignment: .top)
        .clipped()
        .backgroundExtensionEffect()
        .safeAreaPadding(.top, topBleed)
        .safeAreaPadding(.bottom, below)
        .blur(radius: width * 0.06, opaque: true)
      FallbackRemoteImage(urls: urls, contentMode: .fill,
                          size: CGSize(width: pictureWidth, height: still),
                          resizeMode: .fillTop,
                          onLoaded: onLoaded, onFailed: onFailed)
        .frame(width: pictureWidth, height: still, alignment: .top)
        .clipped()
        .mask {
          LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .black, location: 0.22),
            .init(color: .black, location: 0.55),
            .init(color: .clear, location: 1)
          ], startPoint: .top, endPoint: .bottom)
        }
        .padding(.top, topBleed)
    }
    .frame(width: pictureWidth, height: height, alignment: .top)
  }
}

/// Home and title artwork share a width-based canvas. The visible band's height can
/// change with the toolbar or synopsis without changing the scale or top crop.
public struct WideHeroPicture: View {
  let urls: [URL]
  let width: CGFloat
  let height: CGFloat
  let coveredLeading: CGFloat
  let onLoaded: (() -> Void)?
  let onFailed: (() -> Void)?

  public init(urls: [URL], width: CGFloat, height: CGFloat, coveredLeading: CGFloat,
              onLoaded: (() -> Void)? = nil, onFailed: (() -> Void)? = nil) {
    self.urls = urls
    self.width = width
    self.height = height
    self.coveredLeading = coveredLeading
    self.onLoaded = onLoaded
    self.onFailed = onFailed
  }

  public static func decodeSize(width: CGFloat) -> CGSize {
    CGSize(width: (width * 1.24).rounded(), height: (width * 11 / 16).rounded())
  }

  public var body: some View {
    let canvas = Self.decodeSize(width: width)
    let offset = coveredLeading >= 40 ? (coveredLeading / 2).rounded() : 0
    Color.black
      .overlay(alignment: .top) {
        if canvas.width > 1, canvas.height > 1 {
          FallbackRemoteImage(urls: urls, size: canvas, resizeMode: .fillTop,
                              paintsFromMemory: true,
                              onLoaded: onLoaded, onFailed: onFailed)
            .id(urls)
            .frame(width: canvas.width, height: canvas.height, alignment: .top)
            .clipped()
            .overlay {
              if height > canvas.height {
                LinearGradient(stops: [.init(color: .clear, location: 0.8),
                                       .init(color: .black, location: 1)],
                               startPoint: .top, endPoint: .bottom)
              }
            }
            .offset(x: min(offset, (canvas.width - width) / 2))
        }
      }
      .frame(width: width, height: height)
      .clipped()
      .transaction { $0.animation = nil }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

#Preview("Wide hero framing") {
  let urls = [URL(string: "https://m.staticpop.net/poster/item/wide/100582.jpg")].compactMap { $0 }
  VStack(spacing: 8) {
    WideHeroPicture(urls: urls, width: 600, height: 250, coveredLeading: 0)
    WideHeroPicture(urls: urls, width: 600, height: 400, coveredLeading: 0)
  }
}

#endif

/// The phone hero's logo box, against the width — the Home banner's and the title
/// page's. 70% × 26% let every wordmark run to the edges and stand tall (Sasha,
/// 2026-11-16: «стремятся только в ширину»).
public enum CompactHeroLogo {
  public static let widthShare: CGFloat = 0.6
  public static let heightShare: CGFloat = 0.2
}

/// The phone's still under the bars, against the width: taller than 16:10, so heads
/// are not cut (Sasha, 2026-11-16) — the title page's and the Home banner's alike.
public enum CompactHeroStill {
  public static let tallness: CGFloat = 0.95
}

/// The phone hero's shade: its words are centred, so it is the foot alone, the way the
/// Apple TV app's phone hero has it. `start` is where it begins, as a share of the hero.
public struct CompactHeroScrim: View {
  private let start: CGFloat

  public init(start: CGFloat = 0.38) {
    self.start = start
  }

  public var body: some View {
    LinearGradient(stops: [
      .init(color: .black.opacity(0), location: start),
      .init(color: .black.opacity(0.45), location: start + (1 - start) * 0.42),
      .init(color: .black.opacity(0.85), location: 1)
    ], startPoint: .top, endPoint: .bottom)
    .allowsHitTesting(false)
  }
}
