//
//  PageBannerHeader.swift
//  PiraticUI
//
//  A collection's page header as Apple's own: the Apple TV app's genre page («Action») and
//  Podcasts' category and channel pages — one wide picture across the page, run up under
//  the toolbar, with the page's name large over its lower edge (Sasha, 2026-12-06: «как у
//  эпла с картинкой фоновой и большим заголовком чтоб как херо»).
//

import SwiftUI

#if !os(tvOS)
/// The picture band at the top of a list page, in the page's scroll. The page runs it up
/// under its toolbar or bar (it ignores the top safe area) and passes how far the bars
/// reach (`topInset`), so the words keep clear of them however tall the band is.
///
/// The picture is `image` when the person chose one of their own, else the first of
/// `urls` that loads; while neither is there, a dark plate. The words are always light,
/// on a scrim that darkens only the band's lower edge, as on Apple's.
public struct PageBannerHeader<Actions: View>: View {
  private let title: String
  private let subtitle: String?
  private let urls: [URL]
  private let image: Image?
  private let height: CGFloat
  private let topInset: CGFloat
  private let inset: CGFloat
  private let actions: Actions

  @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = PageBannerHeader.baseTitleSize

  /// - Parameters:
  ///   - height: the whole band, the part under the bars included (`height(width:topInset:)`).
  ///   - inset: the page's leading margin, where the first card starts.
  ///   - actions: what the band's context menu offers (choosing its picture). Empty for none.
  public init(title: String, subtitle: String?, urls: [URL], image: Image? = nil,
              height: CGFloat, topInset: CGFloat, inset: CGFloat,
              @ViewBuilder actions: () -> Actions) {
    self.title = title
    self.subtitle = subtitle
    self.urls = urls
    self.image = image
    self.height = height
    self.topInset = topInset
    self.inset = inset
    self.actions = actions()
  }

  /// The band's height for a page `width` wide: about a third of the width below the bars,
  /// as the TV app's genre band, kept between a phone's and a wide window's.
  public static func height(width: CGFloat, topInset: CGFloat) -> CGFloat {
#if os(macOS)
    let band = min(max(width * 0.27, 240), 420)
#else
    let band = min(max(width * 0.5, 220), 420)
#endif
    return (band + topInset).rounded()
  }

  /// The title's size before Dynamic Type: the TV app's genre name is far above the
  /// system's large title (26 pt on the Mac, 34 on iOS).
#if os(macOS)
  static var baseTitleSize: CGFloat { 48 }
#else
  static var baseTitleSize: CGFloat { 40 }
#endif

  public var body: some View {
    ZStack(alignment: .bottomLeading) {
      picture
      scrim
      words
    }
    .frame(height: height)
    .frame(maxWidth: .infinity)
    .clipped()
    .contentShape(Rectangle())
    .contextMenu { actions }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }

  @ViewBuilder
  private var picture: some View {
    ZStack {
      // The plate under the picture, and all there is while it comes.
      LinearGradient(colors: [Color(white: 0.22), Color(white: 0.12)],
                     startPoint: .top, endPoint: .bottom)
      if let image {
        image
          .resizable()
          .aspectRatio(contentMode: .fill)
          .transition(.opacity)
      } else if !urls.isEmpty {
        FallbackRemoteImage(urls: urls, contentMode: .fill, paintsFromMemory: true, fadesInFetched: true)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipped()
    .accessibilityHidden(true)
  }

  /// Darkens the lower part only, where the words sit; the upper picture stays as it is
  /// under the toolbar's glass, which picks its glyphs' colour from it.
  private var scrim: some View {
    LinearGradient(stops: [.init(color: .black.opacity(0), location: 0.35),
                           .init(color: .black.opacity(0.35), location: 0.7),
                           .init(color: .black.opacity(0.6), location: 1)],
                   startPoint: .top, endPoint: .bottom)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private var words: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(.system(size: titleSize, weight: .bold))
        .lineLimit(2)
        .minimumScaleFactor(0.6)
        .accessibilityAddTraits(.isHeader)
      if let subtitle, !subtitle.isEmpty {
        Text(subtitle)
          .font(.headline)
          .foregroundStyle(.white.opacity(0.85))
          .lineLimit(1)
          // Its count changes as the list comes in.
          .contentTransition(.numericText())
      }
    }
    .foregroundStyle(.white)
    .shadow(color: .black.opacity(0.25), radius: 8, y: 1)
    .environment(\.colorScheme, .dark)
    .padding(.leading, inset)
    .padding(.trailing, inset)
    .padding(.bottom, 24)
    .padding(.top, topInset)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

public extension PageBannerHeader where Actions == EmptyView {
  init(title: String, subtitle: String?, urls: [URL], image: Image? = nil,
       height: CGFloat, topInset: CGFloat, inset: CGFloat) {
    self.init(title: title, subtitle: subtitle, urls: urls, image: image,
              height: height, topInset: topInset, inset: inset) { EmptyView() }
  }
}
#endif
