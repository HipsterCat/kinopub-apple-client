//
//  CollectionTile.swift
//  PiraticUI
//
//  One curated collection as a horizontal card: a 16:9 plate holding a fan of two or
//  three of its own titles' covers (or the collection's custom cover), and its name and
//  counts under it — the TV channels page's card, for collections (Sasha, 2026-12-03).
//

import SwiftUI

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
        .help(stat.help)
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
    self.posters = Array(posters.prefix(3))
    self.cover = cover
  }

  private var isEngaged: Bool {
#if os(tvOS)
    isFocused
#else
    isHovered || keyboardCardFocused
#endif
  }

  public var body: some View {
    VStack(spacing: Self.captionSpacing) {
      CollectionTileArt(posters: posters, cover: cover, isEngaged: isEngaged)
#if os(tvOS)
        // The system lift and sheen on the picture only; the caption stays put, as a
        // poster's caption does under `.borderless`.
        .hoverEffect(.highlight)
#endif
      caption
    }
#if !os(tvOS)
    .contentShape(Rectangle())
    // The whole card is one hover target: the caption opens it too (ChannelTile).
    .onHover { isHovered = $0 }
#endif
    .accessibilityElement(children: .combine)
  }

  /// Always two lines, so a card whose counts arrive later does not change height.
  private var caption: some View {
    VStack(spacing: 2) {
      Text(title)
        .font(TypeScale.episodeCardTitle)
        .foregroundStyle(Color.Piratic.text)
        .lineLimit(1)
#if os(macOS)
        .help(title)
#endif
      // The hero's scores line: plain counts, glyphs before them (`MediaItemHeroView`).
      HStack(spacing: 10) {
        if let total {
          Text(total)
            .contentTransition(.opacity)
        }
        CollectionStatsLine(stats: stats)
        if total == nil && stats.isEmpty {
          Text(verbatim: " ")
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

  public init(posters: [MediaCard], cover: CollectionCover?, isEngaged: Bool) {
    self.posters = Array(posters.prefix(3))
    self.cover = cover
    self.isEngaged = isEngaged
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
          GeometryReader { proxy in
            CollectionFan(posters: posters, plate: proxy.size, isEngaged: isEngaged)
          }
        }
      }
      .clipShape(Self.shape)
      .piraticGlassRim(in: Self.shape)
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
/// Until every cover has its picture the plate holds a quiet fan of grey cards — the
/// placeholder. The real covers load out of sight and come in together, springing out of
/// a stack into the fan; only then does hover / focus hop them apart (Sasha, 2026-12-03).
private struct CollectionFan: View {
  let posters: [MediaCard]
  let plate: CGSize
  let isEngaged: Bool

  /// Covers whose picture loaded or definitively failed, by card id.
  @State private var settled: Set<Int> = []
  /// When this fan was built: covers that settle at once came from memory (a card
  /// scrolled back to), and are shown in place rather than arriving again.
  @State private var builtAt = Date()

  /// A cover's height against the plate's: room above and below for the hop.
  private static let heightRatio: CGFloat = 0.78

  private var posterSize: CGSize {
    let height = (plate.height * Self.heightRatio).rounded()
    return CGSize(width: (height * CardAspect.poster.ratio).rounded(), height: height)
  }

  /// Every cover settled, or the wait ran out (`patience`).
  @State private var gaveUpWaiting = false

  /// How long the fan waits for its slowest cover before coming in without it: a picture
  /// that never answers must not keep the card grey (Sasha, 2026-12-03, «Мультики по
  /// книгам» stuck). The late cover keeps loading on its card.
  private static let patience: Duration = .seconds(3)

  private var isReady: Bool {
    !posters.isEmpty && (gaveUpWaiting || posters.allSatisfy { settled.contains($0.id) })
  }

  var body: some View {
    ZStack {
      if !isReady {
        placeholderFan
          .transition(.opacity)
      }
      // Back to front: the first title is the one on top.
      ForEach(Array(posters.enumerated()).reversed(), id: \.element.id) { index, card in
        let slot = isReady
          ? Self.slot(index: index, count: posters.count, engaged: isEngaged)
          : Self.stacked
        CollectionFanCover(card: card, size: posterSize) {
          settle(card.id)
        }
        .rotationEffect(.degrees(slot.angle), anchor: .bottom)
        .scaleEffect(slot.scale)
        .offset(x: slot.x * posterSize.width, y: slot.y * posterSize.height)
        .opacity(isReady ? 1 : 0)
        .zIndex(Double(posters.count - index))
      }
    }
    .frame(width: plate.width, height: plate.height)
    .task(id: posters.map(\.id)) {
      guard !posters.isEmpty, !isReady else { return }
      try? await Task.sleep(for: Self.patience)
      guard !Task.isCancelled else { return }
      gaveUpWaiting = true
    }
    // The hop: a quick spring that overshoots a little (Sasha: «хопп разъехались») — on
    // hover, and once when the covers arrive.
    .animation(.spring(response: 0.36, dampingFraction: 0.58), value: isEngaged)
    .animation(.spring(response: 0.45, dampingFraction: 0.62), value: isReady)
  }

  private func settle(_ id: Int) {
    guard !settled.contains(id) else { return }
    var transaction = Transaction()
    transaction.disablesAnimations = Date().timeIntervalSince(builtAt) < 0.2
    withTransaction(transaction) { _ = settled.insert(id) }
  }

  /// Three grey cards at rest: the shape of what is coming.
  private var placeholderFan: some View {
    let shape = CollectionFanCover.shape(for: posterSize)
    return ZStack {
      ForEach([2, 1, 0], id: \.self) { index in
        let slot = Self.slot(index: index, count: 3, engaged: false)
        // Opaque: the system background under a quiet tint, with the covers' hairline
        // edge, so the cards behind do not show through the one in front (Sasha).
        shape
          .fill(.background)
          .overlay { shape.fill(.fill.quaternary) }
          .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
          .frame(width: posterSize.width, height: posterSize.height)
          .rotationEffect(.degrees(slot.angle), anchor: .bottom)
          .scaleEffect(slot.scale)
          .offset(x: slot.x * posterSize.width, y: slot.y * posterSize.height)
      }
    }
    .accessibilityHidden(true)
  }

  /// Where one cover sits: offsets in cover widths / heights, angle in degrees.
  private struct Slot {
    var x: CGFloat
    var y: CGFloat
    var angle: Double
    var scale: CGFloat
  }

  /// All covers on top of each other in the middle: where the arrival springs from.
  private static let stacked = Slot(x: 0, y: 0.02, angle: 0, scale: 0.94)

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

/// One cover in the fan: the same picture ladder a poster card uses (Russian cover from
/// the worker first, kino.pub's own after), decoded at the drawn size, on an opaque
/// system-background card with a hairline edge — nothing behind it shows through.
private struct CollectionFanCover: View {
  let card: MediaCard
  let size: CGSize
  /// The picture loaded, or every rung failed.
  let onSettled: () -> Void

  /// Invalidate when Appearance › Covers changes, as `MediaCardView` does.
  @AppStorage(CoverArtworkPreferences.languageKey) private var coverLanguage = ""

  static func shape(for size: CGSize) -> RoundedRectangle {
    RoundedRectangle(cornerRadius: max(4, size.width * 0.06), style: .continuous)
  }

  var body: some View {
    let _ = coverLanguage
    let shape = Self.shape(for: size)
    shape
      .fill(.background)
      .overlay {
        // Under the picture: what a poster card shows for a title with no cover yet.
        Image(systemName: card.isSeries ? "tv" : "film")
          .font(.system(size: size.width * 0.22, weight: .regular))
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
      }
      .overlay {
        FallbackRemoteImage(urls: card.coverLadder, size: size, keepsImageWhileReloading: true,
                            onLoaded: onSettled, onFailed: onSettled)
      }
      .frame(width: size.width, height: size.height)
      .clipShape(shape)
      .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
      .shadow(color: .black.opacity(0.3), radius: size.height * 0.04, y: size.height * 0.015)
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
