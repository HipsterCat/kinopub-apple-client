//
//  CollectionTile.swift
//  PiraticUI
//
//  One curated collection as a horizontal card: a 16:9 plate holding a fan of two or
//  three of its own titles' covers (or the collection's custom cover), and its name and
//  counts under it — the TV channels page's card, for collections (Sasha, 2026-12-03).
//

import SwiftUI
import PiraticLogging

/// A collection's own picture, when one was made for it (a franchise logo…), in place of
/// the fan of its titles' covers.
public enum CollectionCover: Equatable {
  /// A transparent mark drawn whole on the plate, letterboxed.
  case logo(Image)
  /// A picture that fills the plate edge to edge.
  case art(Image)

  public static func == (lhs: CollectionCover, rhs: CollectionCover) -> Bool {
    switch (lhs, rhs) {
    case (.logo, .logo), (.art, .art): return true
    default: return false
    }
  }
}

/// How a collection card lays out its titles' covers. The fan stays the default; the stack
/// is Sasha's experiment (2026-12-03, a reference of four covers leaning to the right),
/// switched from the card's context menu. One setting for every card.
public enum CollectionFanStyle: String, CaseIterable, Identifiable, Sendable {
  /// Three covers fanned from the centre, the first one in front.
  case fan
  /// Four covers overlapping left to right, the first one in front on the left.
  case stack

  public static let storageKey = "collections.fanStyle"
  public var id: String { rawValue }

  /// How many covers the card shows.
  public var coverCount: Int {
    switch self {
    case .fan: 3
    case .stack: 4
    }
  }
}

/// A count under a collection's name with its glyph: subscribers (`person.2.fill`), views
/// (the hero's `eyes`). `help` is the pointer's tooltip and VoiceOver's name.
public struct CollectionTileStat: Hashable, Sendable {
  public let systemImage: String
  public let value: String
  public let help: String

  public init(systemImage: String, value: String, help: String) {
    self.systemImage = systemImage
    self.value = value
    self.help = help
  }
}

/// Subscribers and views with their glyphs, in a row: under a card's name, and at the
/// trailing end of a collection's shelf header.
public struct CollectionStatsLine: View {
  private let stats: [CollectionTileStat]

  public init(stats: [CollectionTileStat]) {
    self.stats = stats
  }

  public var body: some View {
    HStack(spacing: 10) {
      ForEach(stats, id: \.systemImage) { stat in
        HStack(spacing: 4) {
          Image(systemName: stat.systemImage)
            .imageScale(.small)
          Text(stat.value)
        }
#if os(macOS)
        .perfUnless("nohelp") { $0.help(stat.help) }
#endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(stat.help) \(stat.value)"))
      }
    }
  }
}

/// A collection as a horizontal card.
///
/// The fan is the collection's first titles' covers, the first one in front. Hover,
/// keyboard focus (Mac) and focus (tvOS) are one look: the covers hop apart and the front
/// one rises — focus = hover. With fewer covers the fan is narrower; with none the plate
/// holds the stack glyph until they come.
public struct CollectionTile: View {
  private let title: String
  /// «Всего 48» at the head of the line under the name, once the size is known.
  private let total: String?
  /// After it: subscribers and views with their glyphs (Sasha, 2026-12-03).
  private let stats: [CollectionTileStat]
  private let posters: [MediaCard]
  private let cover: CollectionCover?

  @AppStorage(CollectionFanStyle.storageKey) private var style = CollectionFanStyle.fan

#if os(tvOS)
  @Environment(\.isFocused) private var isFocused
#else
  @Environment(\.keyboardCardFocused) private var keyboardCardFocused
  @State private var isHovered = false
#endif

  public init(title: String, total: String?, stats: [CollectionTileStat] = [],
              posters: [MediaCard], cover: CollectionCover? = nil) {
    self.title = title
    self.total = total
    self.stats = stats
    self.posters = Array(posters.prefix(4))
    self.cover = cover
  }

  private var isEngaged: Bool {
#if os(tvOS)
    isFocused
#else
    PerfFlags.on("nohoveranim") ? false : (isHovered || keyboardCardFocused)
#endif
  }

  public var body: some View {
    let _ = PerfCounters.bump("tile.body")
    VStack(spacing: Self.captionSpacing) {
      CollectionTileArt(posters: posters, cover: cover, isEngaged: isEngaged, style: style)
        .perfIf("dgart") { $0.drawingGroup() }
#if os(tvOS)
        // The system lift and sheen on the picture only; the caption stays put, as a
        // poster's caption does under `.borderless`.
        .hoverEffect(.highlight)
#endif
      if !PerfFlags.on("nocap") {
      caption
        .perfIf("dgcap") { $0.drawingGroup() }
      }
    }
#if !os(tvOS)
    .perfUnless("nohover") {
      $0.contentShape(Rectangle())
      // The whole card is one hover target: the caption opens it too (ChannelTile).
      .onHover { isHovered = $0; PerfCounters.bump("tile.hover") }
    }
#endif
    .perfUnless("noax") { $0.accessibilityElement(children: .combine) }
  }

  /// Always two lines, so a card whose counts arrive later does not change height.
  private var caption: some View {
    VStack(spacing: 2) {
      Text(title)
        .font(TypeScale.episodeCardTitle)
        .foregroundStyle(Color.Piratic.text)
        .lineLimit(1)
#if os(macOS)
        .perfUnless("nohelp") { $0.help(title) }
#endif
      // The hero's scores line: plain counts, glyphs before them (`MediaItemHeroView`).
      // A narrow card (two columns on iPhone) drops counts from the end rather than
      // cutting the line mid-number («👀 12…»): whole counts or none.
      Group {
        if PerfFlags.on("novtf") {
          metaLine(stats: stats)
        } else {
          ViewThatFits(in: .horizontal) {
            metaLine(stats: stats)
            if stats.count > 1 { metaLine(stats: Array(stats.prefix(1))) }
            if !stats.isEmpty { metaLine(stats: []) }
          }
        }
      }
      .font(TypeScale.cardMeta)
      .foregroundStyle(Color.Piratic.subtitle)
      .lineLimit(1)
    }
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity)
    .animation(.easeInOut(duration: 0.3), value: total)
  }

  private func metaLine(stats: [CollectionTileStat]) -> some View {
    HStack(spacing: 10) {
      if let total {
        Text(total)
          .contentTransition(.opacity)
      } else if !self.stats.isEmpty {
        // The size comes with the preview: hold its place, so the centred line does not
        // slide sideways when «Всего N» arrives (Sasha: nothing jumps).
        Text(verbatim: "Всего 00")
          .redacted(reason: .placeholder)
          .accessibilityHidden(true)
      }
      CollectionStatsLine(stats: stats)
      if total == nil && self.stats.isEmpty {
        Text(verbatim: " ")
      }
    }
    .fixedSize(horizontal: true, vertical: false)
  }

#if os(tvOS)
  private static let captionSpacing: CGFloat = 20
#else
  private static let captionSpacing: CGFloat = 6
#endif
}

/// The plate and what is on it. Separate from the caption so a rail or a sheet can show
/// the picture alone.
public struct CollectionTileArt: View {
  private let posters: [MediaCard]
  private let cover: CollectionCover?
  private let isEngaged: Bool
  private let style: CollectionFanStyle

  public init(posters: [MediaCard], cover: CollectionCover?, isEngaged: Bool,
              style: CollectionFanStyle = .fan) {
    self.posters = Array(posters.prefix(style.coverCount))
    self.cover = cover
    self.isEngaged = isEngaged
    self.style = style
  }

  /// The episode cards' corner, so the page reads as one family with «Продолжить» and TV.
  private static let shape = RoundedRectangle(cornerRadius: Metrics.cardCornerRadius, style: .continuous)

  public var body: some View {
    Self.shape
      .fill(.fill.quaternary)
      .aspectRatio(16 / 9, contentMode: .fit)
      .overlay {
        if let cover {
          coverView(cover)
        } else {
          if PerfFlags.on("simplefan") {
            Self.shape.fill(.fill.tertiary).padding(20)
          } else {
            GeometryReader { proxy in
              CollectionFan(posters: posters, plate: proxy.size, isEngaged: isEngaged, style: style)
            }
          }
        }
      }
      .perfUnless("noclip") { $0.clipShape(Self.shape) }
      .perfUnless("norim") { $0.piraticGlassRim(in: Self.shape) }
  }

  @ViewBuilder
  private func coverView(_ cover: CollectionCover) -> some View {
    switch cover {
    case .art(let image):
      image
        .resizable()
        .aspectRatio(contentMode: .fill)
        .scaleEffect(isEngaged ? 1.04 : 1)
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: isEngaged)
    case .logo(let image):
      image
        .resizable()
        .aspectRatio(contentMode: .fit)
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        .scaleEffect(isEngaged ? 1.06 : 1)
        .animation(.spring(response: 0.38, dampingFraction: 0.6), value: isEngaged)
    }
  }
}

/// Up to three covers fanned from the plate's centre. Sizes come from the plate, so the
/// fan is the same shape at every card width (no fixed point sizes).
///
/// The cards are in their places from the first frame: while the titles are unknown,
/// three grey cards; then each card is the cover in that very slot, grey until its
/// picture fades in inside it. Nothing is drawn over the placeholders and nothing flies
/// in (Sasha, 2026-12-03: pictures appearing over the grey cards, half see-through, and
/// only then springing apart looked muddy). Hover / focus hops them apart.
private struct CollectionFan: View {
  let posters: [MediaCard]
  let plate: CGSize
  let isEngaged: Bool
  let style: CollectionFanStyle

  /// A cover's height against the plate's: room above and below for the hop. The stack
  /// is a little smaller, so four covers and their lean fit the width.
  private var heightRatio: CGFloat { style == .stack ? 0.72 : 0.78 }

  private var posterSize: CGSize {
    let height = (plate.height * heightRatio).rounded()
    return CGSize(width: (height * CardAspect.poster.ratio).rounded(), height: height)
  }

  /// Grey cards until the titles are known, then one per title.
  private var slotCount: Int { posters.isEmpty ? style.coverCount : posters.count }

  var body: some View {
    ZStack {
      // Back to front, by slot: the first title is the one on top, and slot 0's grey card
      // is the same view as the first cover, so it only fills in.
      ForEach((0..<slotCount).reversed(), id: \.self) { index in
        let slot = style == .stack
          ? Self.stackSlot(index: index, count: slotCount, engaged: isEngaged)
          : Self.slot(index: index, count: slotCount, engaged: isEngaged)
        CollectionFanCover(card: index < posters.count ? posters[index] : nil, size: posterSize,
                           isFront: index == 0)
          .rotationEffect(.degrees(slot.angle), anchor: .bottom)
          .scaleEffect(slot.scale)
          .offset(x: slot.x * posterSize.width, y: slot.y * posterSize.height)
          .zIndex(Double(slotCount - index))
      }
    }
    .frame(width: plate.width, height: plate.height)
    // The hop: a quick spring that overshoots a little (Sasha: «хопп разъехались»). The
    // same spring settles the fan when a collection has fewer than three titles.
    .animation(.spring(response: 0.36, dampingFraction: 0.58), value: isEngaged)
    .animation(.spring(response: 0.4, dampingFraction: 0.8), value: slotCount)
    .animation(.spring(response: 0.4, dampingFraction: 0.8), value: style)
  }

  /// The stack: covers overlapping left to right, the first in front on the left, each
  /// one behind a little smaller and leaning the other way. Hover spreads them out.
  private static func stackSlot(index: Int, count: Int, engaged: Bool) -> Slot {
    let step: CGFloat = engaged ? 0.5 : 0.4
    let x = (CGFloat(index) - CGFloat(count - 1) / 2) * step
    let leans: [Double] = [-4, 3, -2, 4]
    let angle = leans[min(index, leans.count - 1)] * (engaged ? 1.4 : 1)
    if index == 0 {
      return Slot(x: x, y: engaged ? -0.03 : 0, angle: angle, scale: engaged ? 1.04 : 1)
    }
    return Slot(x: x, y: 0.01 * CGFloat(index), angle: angle, scale: 1 - 0.04 * CGFloat(index))
  }

  /// Where one cover sits: offsets in cover widths / heights, angle in degrees.
  private struct Slot {
    var x: CGFloat
    var y: CGFloat
    var angle: Double
    var scale: CGFloat
  }

  /// `TVUIKitCollectionFan.slot` draws the same fan on tvOS — keep the two in step.
  private static func slot(index: Int, count: Int, engaged: Bool) -> Slot {
    switch (count, index) {
    case (1, _):
      return Slot(x: 0, y: engaged ? -0.03 : 0, angle: 0, scale: engaged ? 1.04 : 1)
    case (2, 0):
      return Slot(x: engaged ? -0.30 : -0.18, y: engaged ? -0.03 : 0.0,
                  angle: engaged ? -6 : -3, scale: engaged ? 1.03 : 1)
    case (2, _):
      return Slot(x: engaged ? 0.34 : 0.20, y: 0.02,
                  angle: engaged ? 9 : 5, scale: 0.92)
    case (_, 0):
      return Slot(x: 0, y: engaged ? -0.04 : 0, angle: 0, scale: engaged ? 1.04 : 1)
    case (_, 1):
      return Slot(x: engaged ? -0.66 : -0.40, y: engaged ? 0.04 : 0.03,
                  angle: engaged ? -12 : -7, scale: 0.9)
    default:
      return Slot(x: engaged ? 0.66 : 0.40, y: engaged ? 0.04 : 0.03,
                  angle: engaged ? 12 : 7, scale: 0.9)
    }
  }
}

/// One card of the fan: an opaque grey card with a hairline edge (nothing behind it shows
/// through), and the title's cover inside it once it loads — the same picture ladder a
/// poster card uses, decoded at the drawn size. A cover already in memory is there at
/// once; a fetched one fades in inside the card. A title with no cover at all gets the
/// poster card's film / TV glyph.
private struct CollectionFanCover: View {
  /// Nil: a placeholder slot, the titles are not known yet.
  let card: MediaCard?
  let size: CGSize
  /// Only the front cover casts a shadow, a soft wide one; the covers behind are set apart
  /// by their own edge (Sasha, 2026-12-03: shadows on every cover looked muddy).
  let isFront: Bool

  @State private var failed = false

  /// Invalidate when Appearance › Covers changes, as `MediaCardView` does.
  @AppStorage(CoverArtworkPreferences.languageKey) private var coverLanguage = ""

  private static func shape(for size: CGSize) -> RoundedRectangle {
    RoundedRectangle(cornerRadius: max(4, size.width * 0.06), style: .continuous)
  }

  var body: some View {
    let _ = PerfCounters.bump("fan.cover.body")
    let _ = coverLanguage
    let shape = Self.shape(for: size)
    shape
      .fill(.background)
      // Tertiary, not quaternary: the grey cards behind the front one have to read on a
      // light plate too (quaternary nearly vanished on white).
      .overlay { shape.fill(.fill.tertiary) }
      .overlay {
        if let card, failed {
          Image(systemName: card.isSeries ? "tv" : "film")
            .font(.system(size: size.width * 0.22, weight: .regular))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
        }
      }
      .overlay {
        if let card {
          FallbackRemoteImage(urls: card.coverLadder, size: size,
                              paintsFromMemory: true, fadesInFetched: true,
                              onLoaded: { failed = false }, onFailed: { failed = true })
            .id(card.id)
        }
      }
      .frame(width: size.width, height: size.height)
      .clipShape(shape)
      .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
      .perfUnless("noshadow") {
        $0.shadow(color: .black.opacity(isFront ? (card == nil ? 0.06 : 0.16) : 0),
                  radius: size.height * 0.08, y: size.height * 0.03)
      }
      .animation(.easeOut(duration: 0.25), value: card == nil)
  }
}

#if DEBUG
#Preview("Collection tiles") {
  let cards = [6581, 10524, 3581].map {
    MediaCard(id: $0, posterURL: "https://m.staticpop.net/poster/item/big/\($0).jpg", title: "\($0)")
  }
  return LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 20)], spacing: 24) {
    CollectionTile(title: "MARVEL", total: "Всего 48",
                   stats: [.init(systemImage: "person.2.fill", value: "1 204", help: "Подписчики"),
                           .init(systemImage: "eyes", value: "173K", help: "Просмотры")],
                   posters: cards)
    CollectionTile(title: "Две", total: "Всего 2", posters: Array(cards.prefix(2)))
    CollectionTile(title: "Одна", total: nil, posters: Array(cards.prefix(1)))
    CollectionTile(title: "Пусто", total: nil, posters: [])
  }
  .padding()
}
#endif

public extension View {
  /// Temporary perf A/B (`-PIRATICPerfFlags`): applies `transform` unless `flag` is on.
  @ViewBuilder
  func perfUnless<V: View>(_ flag: String, _ transform: (Self) -> V) -> some View {
    if PerfFlags.on(flag) { self } else { transform(self) }
  }

  /// Temporary perf A/B (`-PIRATICPerfFlags`): applies `transform` only when `flag` is on.
  @ViewBuilder
  func perfIf<V: View>(_ flag: String, _ transform: (Self) -> V) -> some View {
    if PerfFlags.on(flag) { transform(self) } else { self }
  }
}
