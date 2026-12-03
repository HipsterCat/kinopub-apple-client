#if os(tvOS)
//
//  TVUIKitCollectionFan.swift
//  PiraticUI
//
//  A collection's card on tvOS as the system's own wide cell (`TVMediaItemContentConfiguration`):
//  the fan of its first titles' covers is drawn into the cell's image, once at rest and once
//  hopped apart, and focus swaps the two (focus = hover, the Mac card's look). The system
//  keeps focus, parallax, the press and the caption; the page is a `TVPage` collection,
//  not hand-assembled SwiftUI tiles (AGENTS.md: on tvOS media surfaces are UIKit + TVUIKit).
//
//  The geometry is `CollectionTile`'s (`CollectionFan.slot`), in cover widths / heights,
//  so the TV card and the Mac / iPad card are the same picture.
//

import Synchronization
import UIKit

public enum TVUIKitCollectionFan {
  /// What a collection's card shows.
  public enum Content: Sendable {
    /// Its first titles' cover ladders (the first one in front), up to three.
    case covers([[URL]])
    /// A custom picture filling the card (`collection-art-<id>`).
    case art(UIImage)
    /// A custom logo on the plate (`collection-logo-<id>`).
    case logo(UIImage)
  }

  /// The two pictures a card swaps on focus.
  struct Pair: Sendable {
    let rest: UIImage
    let spread: UIImage
    /// False when a cover missed the wait or failed: the card shows it, and draws the
    /// fan again on its next configuration (the cover is usually in memory by then).
    var complete = true
  }

  /// Answers a collection id with what its card shows; nil while it is not known (the
  /// card keeps the grey fan). Set by the page that shows collections — PiraticUI knows
  /// nothing of the collections service.
  @MainActor public static var provider: (@MainActor (Int) async -> Content?)?

  /// How long a card waits for its slowest cover before drawing without it: a picture
  /// that never answers must not keep the card grey. The cards stay in their slots either
  /// way; the drawn fan crossfades over the grey one.
  static let patience: Duration = .seconds(3)

  /// Two plate bitmaps per entry: about a screenful and a half of cards, not the catalog.
  private static let cache: Mutex<NSCache<NSString, PairBox>> = {
    let cache = NSCache<NSString, PairBox>()
    cache.countLimit = 60
    return Mutex(cache)
  }()

  /// Bumped by `clearCache()`: a fan drawn from before the clear is not filed after it.
  private static let generation = Mutex(0)

  /// Settings › Clear Cache (`Artwork.clearCaches()`): the drawn fans go with the pictures.
  static func clearCache() {
    generation.withLock { $0 += 1 }
    cache.withLock { $0.removeAllObjects() }
  }

  private final class PairBox {
    let pair: Pair
    init(_ pair: Pair) { self.pair = pair }
  }

  /// Appearance › Covers is part of the identity: another cover language is another fan.
  private static func key(id: Int, traits: UITraitCollection) -> NSString {
    "\(id)-\(traits.userInterfaceStyle.rawValue)-\(coverLanguage)" as NSString
  }

  /// Appearance › Covers as stored; a cell keeps its fan only while this is unchanged.
  static var coverLanguage: String {
    UserDefaults.standard.string(forKey: CoverArtworkPreferences.languageKey) ?? ""
  }

  /// A fan already drawn for this collection in this appearance.
  static func cached(id: Int, traits: UITraitCollection) -> Pair? {
    let name = key(id: id, traits: traits) as String
    return cache.withLock { $0.object(forKey: name as NSString)?.pair }
  }

  /// Asks `provider`, loads the covers (at most `patience`) and draws both pictures.
  @MainActor
  static func load(id: Int, traits: UITraitCollection) async -> Pair? {
    if let hit = cached(id: id, traits: traits) { return hit }
    // The key as the load starts: a cover language changed mid-load must not file this
    // fan under the new one.
    let startKey = key(id: id, traits: traits) as String
    let startGeneration = generation.withLock { $0 }
    guard let provider, let content = await provider(id), !Task.isCancelled else { return nil }
    let palette = Palette(traits: traits)
    var pair: Pair
    var complete = true
    switch content {
    case .art(let image):
      // The system's focus already lifts the picture; a custom cover does not fan.
      let art = TVUIKitTileArtwork.render(size: plateSize) { _ in
        draw(image, aspectFillIn: CGRect(origin: .zero, size: plateSize))
      }
      pair = Pair(rest: art, spread: art)
    case .logo(let image):
      let logo = TVUIKitTileArtwork.render(size: plateSize) { context in
        context.setFillColor(palette.plate.cgColor)
        context.fill(CGRect(origin: .zero, size: plateSize))
        let box = CGRect(origin: .zero, size: plateSize).insetBy(dx: plateSize.width * 0.11,
                                                                dy: plateSize.height * 0.14)
        draw(image, aspectFitIn: box)
      }
      pair = Pair(rest: logo, spread: logo)
    case .covers(let ladders):
      let ladders = Array(ladders.prefix(3))
      guard !ladders.isEmpty else { return nil }
      let covers = await loadCovers(ladders)
      guard !Task.isCancelled else { return nil }
      // A cover that missed the wait or failed is not kept: the next visit draws the fan
      // again, from the image cache by then.
      complete = !covers.contains { $0 == nil }
      // Drawn off the main actor: two full-size bitmaps per card while a grid scrolls.
      pair = await Task.detached(priority: .userInitiated) {
        Pair(rest: fan(covers, engaged: false, palette: palette),
             spread: fan(covers, engaged: true, palette: palette))
      }.value
    }
    guard startKey == key(id: id, traits: traits) as String else { return nil }
    pair.complete = complete
    if complete, startGeneration == generation.withLock({ $0 }) {
      let name = startKey
      cache.withLock { $0.setObject(PairBox(pair), forKey: name as NSString) }
    }
    return pair
  }

  /// Three grey cards on the plate: the shape of what is coming.
  static func placeholder(traits: UITraitCollection) -> UIImage {
    let name = "placeholder-\(traits.userInterfaceStyle.rawValue)"
    if let hit = placeholderCache.withLock({ $0.object(forKey: name as NSString) }) {
      return hit
    }
    let palette = Palette(traits: traits)
    let image = TVUIKitTileArtwork.render(size: plateSize) { context in
      context.setFillColor(palette.plate.cgColor)
      context.fill(CGRect(origin: .zero, size: plateSize))
      for index in [2, 1, 0] {
        drawCard(at: slot(index: index, count: 3, engaged: false), in: context, palette: palette) { rect in
          context.setFillColor(palette.placeholderCard.cgColor)
          context.fill(rect)
        }
      }
    }
    placeholderCache.withLock { $0.setObject(image, forKey: name as NSString) }
    return image
  }

  private static let placeholderCache = Mutex(NSCache<NSString, UIImage>())

  // MARK: - Covers

  /// Each ladder's first picture that loads, in order; nil where every rung failed or the
  /// wait ran out. Late covers keep loading into the image cache for the next visit.
  @MainActor
  private static func loadCovers(_ ladders: [[URL]]) async -> [UIImage?] {
    let size = posterSize
    // Each cover reports its index when it settles; the wait ends at the last one or at
    // `patience`, whichever is first. Unstructured, on the main actor like
    // `TVUIKitRemoteImage`: a cover that misses the wait is not cancelled, it finishes
    // into the image cache for the next build (a task group would wait for it).
    let (settled, report) = AsyncStream.makeStream(of: Int.self)
    let loads = ladders.enumerated().map { index, ladder in
      Task { @MainActor () -> UIImage? in
        var loaded: UIImage?
        for url in ladder {
          if let image = await TVUIKitRemoteImage.load(url: url, size: size, mode: .fill) {
            loaded = image
            break
          }
        }
        report.yield(index)
        return loaded
      }
    }
    let deadline = Task {
      try? await Task.sleep(for: patience)
      report.finish()
    }
    var finished = Set<Int>()
    for await index in settled {
      finished.insert(index)
      if finished.count == loads.count { break }
    }
    deadline.cancel()
    report.finish()
    var covers = [UIImage?](repeating: nil, count: loads.count)
    for index in finished {
      covers[index] = await loads[index].value
    }
    return covers
  }

  // MARK: - Drawing

  /// The wide cell's picture size; `render` multiplies by the screen scale.
  static let plateSize = TVUIKitTileArtwork.wideSize

  /// A cover's height against the plate's: room above and below for the hop.
  private static let heightRatio: CGFloat = 0.78

  static var posterSize: CGSize {
    let height = (plateSize.height * heightRatio).rounded()
    return CGSize(width: (height * 2 / 3).rounded(), height: height)
  }

  /// Colours resolved once on the main actor, so drawing can run anywhere.
  struct Palette: Sendable {
    let plate: UIColor
    let card: UIColor
    let placeholderCard: UIColor
    let edge: UIColor
    let glyph: UIColor

    init(traits: UITraitCollection) {
      let dark = traits.userInterfaceStyle == .dark
      plate = TVUIKitTileArtwork.quietFill(traits: traits)
      card = dark ? UIColor(white: 0.10, alpha: 1) : UIColor(white: 0.98, alpha: 1)
      placeholderCard = dark ? UIColor(white: 0.30, alpha: 1) : UIColor(white: 0.80, alpha: 1)
      edge = dark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 0, alpha: 0.14)
      glyph = TVUIKitTileArtwork.quietGlyph(traits: traits)
    }
  }

  private static func fan(_ covers: [UIImage?], engaged: Bool, palette: Palette) -> UIImage {
    TVUIKitTileArtwork.render(size: plateSize) { context in
      context.setFillColor(palette.plate.cgColor)
      context.fill(CGRect(origin: .zero, size: plateSize))
      // Back to front: the first title is the one on top.
      for (index, cover) in covers.enumerated().reversed() {
        drawCard(at: slot(index: index, count: covers.count, engaged: engaged),
                 in: context, palette: palette) { rect in
          context.setFillColor(palette.card.cgColor)
          context.fill(rect)
          if let cover {
            draw(cover, aspectFillIn: rect)
          } else {
            drawGlyph(in: rect, color: palette.glyph)
          }
        }
      }
    }
  }

  /// One card: shadow, rounded clip, contents, hairline edge — placed by `slot`.
  private static func drawCard(at slot: Slot, in context: CGContext, palette: Palette,
                               contents: (CGRect) -> Void) {
    let size = posterSize
    let rect = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    let path = UIBezierPath(roundedRect: rect, cornerRadius: max(4, size.width * 0.06))
    context.saveGState()
    // SwiftUI's order in `CollectionFan`: rotate about the bottom edge, scale about the
    // centre, then offset — composed here outermost first.
    context.translateBy(x: plateSize.width / 2 + slot.x * size.width,
                        y: plateSize.height / 2 + slot.y * size.height)
    context.scaleBy(x: slot.scale, y: slot.scale)
    context.translateBy(x: 0, y: size.height / 2)
    context.rotate(by: slot.angle * .pi / 180)
    context.translateBy(x: 0, y: -size.height / 2)

    context.saveGState()
    // Only the front cover casts a shadow, soft and wide (as `CollectionFanCover`).
    if slot.isFront {
      // Shadow offsets live in the bitmap's own y-up space, not the flipped CTM: negative is down.
      context.setShadow(offset: CGSize(width: 0, height: -size.height * 0.03),
                        blur: size.height * 0.16,
                        color: UIColor.black.withAlphaComponent(0.16).cgColor)
    }
    context.setFillColor(palette.card.cgColor)
    context.addPath(path.cgPath)
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(path.cgPath)
    context.clip()
    contents(rect)
    context.restoreGState()

    context.setStrokeColor(palette.edge.cgColor)
    context.setLineWidth(1)
    context.addPath(UIBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5),
                                 cornerRadius: max(4, size.width * 0.06)).cgPath)
    context.strokePath()
    context.restoreGState()
  }

  private static func drawGlyph(in rect: CGRect, color: UIColor) {
    let config = UIImage.SymbolConfiguration(pointSize: rect.width * 0.22, weight: .regular)
    guard let symbol = UIImage(systemName: "film", withConfiguration: config)?
      .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
    let origin = CGPoint(x: rect.midX - symbol.size.width / 2, y: rect.midY - symbol.size.height / 2)
    symbol.draw(at: origin)
  }

  private static func draw(_ image: UIImage, aspectFillIn rect: CGRect) {
    guard image.size.width > 0, image.size.height > 0 else { return }
    let scale = max(rect.width / image.size.width, rect.height / image.size.height)
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    image.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                          width: size.width, height: size.height))
  }

  private static func draw(_ image: UIImage, aspectFitIn rect: CGRect) {
    guard image.size.width > 0, image.size.height > 0 else { return }
    let scale = min(rect.width / image.size.width, rect.height / image.size.height)
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    image.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                          width: size.width, height: size.height))
  }

  /// Where one cover sits: offsets in cover widths / heights, angle in degrees.
  struct Slot {
    var x: CGFloat
    var y: CGFloat
    var angle: CGFloat
    var scale: CGFloat
    var isFront = false
  }

  /// `CollectionFan.slot` — keep the two in step.
  static func slot(index: Int, count: Int, engaged: Bool) -> Slot {
    var slot = baseSlot(index: index, count: count, engaged: engaged)
    slot.isFront = index == 0
    return slot
  }

  private static func baseSlot(index: Int, count: Int, engaged: Bool) -> Slot {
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
#endif
