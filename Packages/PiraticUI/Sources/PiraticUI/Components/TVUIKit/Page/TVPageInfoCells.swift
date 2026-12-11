#if os(tvOS)
//
//  TVPageInfoCells.swift
//  PiraticUI
//
//  The cells of `TVPageCellKind.infoCard` and the title over a strip's group.
//
//  Every info card is a `TVCardView` — the system's floating platter, the UIKit side of
//  SwiftUI's `.card` button style — holding one content view. The platter, its focus lift,
//  tilt and white fill are the card view's. The cell does only what `TVPageWideCardCell`
//  (search's person and title cards) does around it: a quiet resting fill on the floating
//  content view that steps aside on focus, and the text's colours following the platter
//  from light-on-dark to dark-on-white. Content is drawn by hand in `layoutSubviews` —
//  a few labels at known sizes, no constraint solving per scroll tick.
//

import TVUIKit
import UIKit

// MARK: - Fonts

enum TVPageFonts {
  /// A Dynamic Type text style with a weight (and optionally the rounded design the score
  /// digits wear): the style's own descriptor plus traits, so it keeps tracking the
  /// content size category. The bare text style renders regular on tvOS.
  static func font(_ style: UIFont.TextStyle, weight: UIFont.Weight, rounded: Bool = false) -> UIFont {
    var descriptor = UIFont.preferredFont(forTextStyle: style).fontDescriptor
    if rounded, let design = descriptor.withDesign(.rounded) { descriptor = design }
    descriptor = descriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
    return UIFont(descriptor: descriptor, size: 0)
  }
}

extension UIFont {
  /// How far apart UILabel sets two lines of this font. **Not `lineHeight`**: that is
  /// 35.0 for tvOS `.body` where the label's pitch is 36, so a frame of `lines ×
  /// lineHeight` was a point short of its last line and the label drew one line fewer —
  /// a two-line warning came out as one line truncated, centred in its own frame.
  var linePitch: CGFloat { ceil(ascender) + ceil(-descender) + ceil(leading) }
}

extension UILabel {
  /// Running text that breaks between words and never inside one. A narrow card of
  /// Russian prose is hyphenated by the typesetter on its own ("сотря-сение"), which reads
  /// as a typo in four short lines.
  ///
  /// **Probed on the tvOS 27.2 simulator (2026-10-06): no paragraph setting stops it.** A
  /// plain label, an attributed one with `hyphenationFactor = 0` and
  /// `usesDefaultHyphenation = false`, `lineBreakStrategy = []` and `.byWordWrapping` all
  /// hyphenate. What does is tagging the run with a language that has no hyphenation
  /// data for Cyrillic — `NSLanguage` ("en") — so it is typeset by whole words. The font
  /// and colour stay the label's own.
  func setUnhyphenated(_ text: String?) {
    guard let text else {
      attributedText = nil
      return
    }
    let paragraph = NSMutableParagraphStyle()
    paragraph.hyphenationFactor = 0
    paragraph.usesDefaultHyphenation = false
    paragraph.lineBreakMode = lineBreakMode
    paragraph.alignment = textAlignment
    attributedText = NSAttributedString(string: text, attributes: [
      .font: font as Any,
      .foregroundColor: textColor as Any,
      .paragraphStyle: paragraph,
      NSAttributedString.Key(rawValue: "NSLanguage"): "en"
    ])
  }
}

// MARK: - Group title

/// The title over one group of a strip, on the same leading edge as the group's first card.
/// Not a control. In the row's own header type — `.headline` semibold, secondary — or, for a
/// group that says it is a subheading (`TVPageGroup.isSubheading`), a smaller `.callout`:
/// "Director" and "Starring" under "Cast & Crew".
///
/// The cell is as wide as its group, and its label can stand to the right of the cell's
/// leading edge (`setStickyShift`): a group that has scrolled under the page's side inset
/// keeps its title on screen until its last card has gone, instead of the title sliding off
/// to the left with the first one.
@MainActor
final class TVPageGroupTitleCell: UICollectionViewCell {
  private let label = UILabel()

  /// The title of a row: what a `TVPageHeaderView` draws.
  static var titleFont: UIFont { TVPageHeaderView.titleFont }
  /// A heading under a heading.
  static var subheadingFont: UIFont { TVPageFonts.font(.callout, weight: .semibold) }

  static func font(subheading: Bool) -> UIFont { subheading ? subheadingFont : titleFont }

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    contentView.clipsToBounds = false
    label.font = Self.titleFont
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .secondaryLabel
    label.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      label.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor),
      label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var canBecomeFocused: Bool { false }

  func configure(text: String, subheading: Bool) {
    label.font = Self.font(subheading: subheading)
    label.text = text
    accessibilityLabel = text
    accessibilityTraits = .header
  }

  /// How far the label stands right of where its group starts. A transform on the label,
  /// not the cell: the cell's own transform is the focus dodge, and the cell has to stay
  /// where its group is for the collection to keep it alive while the group is on screen.
  func setStickyShift(_ shift: CGFloat) {
    label.transform = shift == 0 ? .identity : CGAffineTransform(translationX: shift, y: 0)
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    transform = .identity
    label.transform = .identity
    label.text = nil
  }
}

// MARK: - Platter

/// What an info card draws inside its platter. `applyFocusLook` is the one focus response
/// that is ours: ink on the resting fill, ink on the white platter.
@MainActor
class TVPageCardContent: UIView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Padding between the platter's edge and its content.
  static let padding: CGFloat = 28

  func applyFocusLook(_ focused: Bool) {}

  /// Primary and secondary ink for the platter's current look. On the white focused
  /// platter the system's label colours would be light-on-light, so they are fixed dark.
  static func ink(focused: Bool) -> UIColor { focused ? .black : .label }
  static func secondaryInk(focused: Bool) -> UIColor {
    focused ? UIColor.black.withAlphaComponent(0.6) : .secondaryLabel
  }
}

/// A `TVCardView` holding one `TVPageCardContent`. Subclasses install their content once.
@MainActor
class TVPageInfoCardCell: UICollectionViewCell {
  let cardView = TVCardView()
  private(set) var content: TVPageCardContent?

  /// What this card wears at rest — search's cards' tint (`TVPagePlatter`). A column of
  /// specifications wears none: it reads as text on the page and only gets a platter once
  /// it has focus.
  var restingFill: UIColor { TVPagePlatter.restingFill }

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    contentView.clipsToBounds = false

    cardView.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(cardView)
    NSLayoutConstraint.activate([
      cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
      cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
    ])
    let host = cardView.contentView
    host.layer.cornerRadius = TVPagePlatter.cornerRadius
    host.layer.cornerCurve = .continuous
    host.clipsToBounds = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func install(_ view: TVPageCardContent) {
    content = view
    view.translatesAutoresizingMaskIntoConstraints = false
    let host = cardView.contentView
    host.addSubview(view)
    NSLayoutConstraint.activate([
      view.topAnchor.constraint(equalTo: host.topAnchor),
      view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
      view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
      view.bottomAnchor.constraint(equalTo: host.bottomAnchor)
    ])
    applyFocusLook(false)
  }

  /// The card view sizes its platter from `contentSize` (a system default otherwise, ~500
  /// wide whatever the frame). `TVPageCellMetrics.cardRecipe` measured which content size
  /// puts the resting platter on the HIG column; the cell's frame is the envelope.
  func apply(recipe: TVPageCellRecipe) {
    if cardView.contentSize != recipe.posterContentSize {
      cardView.contentSize = recipe.posterContentSize
    }
  }

  /// Colour only, like search's cards: the lift, the tilt and the white fill are the card
  /// view's. The lockup calls its component hook only for its *own* focus, and here the
  /// cell holds focus (so selection, focus memory and the context menu stay the
  /// collection view's) — so the cell follows it.
  override func didUpdateFocus(in context: UIFocusUpdateContext,
                               with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    let focused = context.nextFocusedView === self
      || context.nextFocusedView?.isDescendant(of: self) == true
    // Focus left for a view that holds the whole page — SwiftUI's own focusable things
    // are that — and TVUIKit takes it for this cell still being focused.
    if !focused, let next = context.nextFocusedView, cardView.isDescendant(of: next) {
      cardView.releaseFocusedLook(with: coordinator)
    }
    coordinator.addCoordinatedAnimations({ [weak self] in
      self?.applyFocusLook(focused)
    })
  }

  private func applyFocusLook(_ focused: Bool) {
    cardView.contentView.backgroundColor = focused ? .clear : restingFill
    content?.applyFocusLook(focused)
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    applyFocusLook(false)
    accessibilityIdentifier = nil
    accessibilityLabel = nil
  }
}

// MARK: - Score

@MainActor
final class TVPageRatingCell: TVPageInfoCardCell {
  private let body = TVPageRatingContent()

  override init(frame: CGRect) {
    super.init(frame: frame)
    install(body)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ rating: TVPageInfoCard.Rating) {
    body.configure(rating)
    accessibilityIdentifier = "piratic.rating.\(rating.id)"
    accessibilityLabel = [rating.title, rating.value, rating.caption].compactMap { $0 }.joined(separator: ", ")
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    body.resetVoteBounce()
  }
}

/// The source's mark before its number, with how many people stand behind it underneath —
/// or, for kino.pub's own score, how many thumbs of each kind. A source that has voters but
/// no score yet has a dash in secondary ink where the number would be, and still says how
/// many voted.
///
/// The card is as tall as its two lines (`height`), not as tall as a review: a score has
/// nothing to say that needs the room.
@MainActor
final class TVPageRatingContent: TVPageCardContent {
  private let logoView = UIImageView()
  private let nameLabel = UILabel()
  private let valueLabel = UILabel()
  private let captionLabel = UILabel()
  private let thumbsLabel = UILabel()
  private var thumbs: TVPageInfoCard.Rating.Thumbs?
  private var hasValue = true
  private var hidesNumber = false
  private var faint = false
  private var looksFocused = false
  /// The mark last drawn. Nil until the first configure, so opening a page the viewer
  /// already voted on does not bounce. A change from `.none` is the vote landing.
  private var shownMark: TVPageInfoCard.Rating.Thumbs.Mark?

  /// The number: title2, rounded, medium. (SF Compact is not on tvOS — probed 2026-10-11.)
  static var valueFont: UIFont { TVPageFonts.font(.title2, weight: .regular, rounded: true) }
     
  static var symbolFont: UIFont { TVPageFonts.font(.title3, weight: .regular) }
  /// How many people stand behind it: caption2, regular.
  static var captionFont: UIFont { TVPageFonts.font(.caption2, weight: .regular) }
  /// What the number says when the source has none yet.
  static let noValue = "?"
  /// Between the mark and the number.
  static let markGap: CGFloat = 16
  /// Every score card, a little past the column, so "100%" sits beside the widest
  /// mark without the digits shrinking.
  static let extraWidth: CGFloat = 20

  /// Padding, the IMDb wordmark (the widest mark, 74×48) at `markHeight`, the gap,
  /// and "100%" at `valueFont` with its smaller percent sign.
  static var fittingWidth: CGFloat {
    let number = ceil(ScoreValueTypography.nsAttributed("100%", font: valueFont).size().width)
    let mark = markHeight * (74 / 48)
    return (padding * 2 + mark + markGap + number).rounded(.up)
  }
  /// Between the mark-and-number line and the line under it.
  static let lineGap: CGFloat = 14

  /// The mark's height at the default text size, scaled with Dynamic Type like the text.
  static var markHeight: CGFloat {
    let traits = UITraitCollection(preferredContentSizeCategory: TVPageCellMetrics.contentSizeCategory)
    return UIFontMetrics(forTextStyle: .title2).scaledValue(for: 44, compatibleWith: traits).rounded()
  }

  /// The mark-and-number line: the number's own, or the mark's if that is taller.
  static var lineHeight: CGFloat { max(ceil(valueFont.linePitch), markHeight) }

  /// How tall a score card is: the padding, the line of mark and number, and the line of
  /// voters under it. 168 at the default text size.
  static var height: CGFloat {
    padding * 2 + lineHeight + lineGap + ceil(captionFont.linePitch)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    logoView.contentMode = .scaleAspectFit
    nameLabel.font = TVPageFonts.font(.callout, weight: .semibold)
    valueLabel.font = Self.valueFont
    captionLabel.font = Self.captionFont
    thumbsLabel.font = Self.captionFont
    for label in [nameLabel, valueLabel, captionLabel, thumbsLabel] {
      label.adjustsFontForContentSizeCategory = true
      label.textAlignment = .center
      label.lineBreakMode = .byTruncatingTail
    }
    // A full score (`100%`) used to be wider than the room beside a mark. The card is
    // a little wider than the column now; this still shrinks rather than clip a digit
    // if Dynamic Type outgrows that.
    valueLabel.adjustsFontSizeToFitWidth = true
    valueLabel.minimumScaleFactor = 0.6
    addSubview(logoView)
    for label in [nameLabel, valueLabel, captionLabel, thumbsLabel] { addSubview(label) }
    applyFocusLook(false)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ rating: TVPageInfoCard.Rating) {
    let mark = rating.source?.uiImage(style: .card)
    logoView.image = mark
    logoView.isHidden = mark == nil
    // A source we hold no mark for is told by its name, in the mark's place.
    nameLabel.text = rating.title
    nameLabel.isHidden = mark != nil
    hasValue = rating.value != nil
    faint = rating.faint
    hidesNumber = rating.hidesNumber
    valueLabel.isHidden = hidesNumber
    if hidesNumber {
      valueLabel.attributedText = nil
    } else {
      valueLabel.attributedText = ScoreValueTypography.nsAttributed(rating.value ?? Self.noValue, font: Self.valueFont)
    }
    captionLabel.text = rating.caption
    captionLabel.isHidden = rating.thumbs != nil || rating.caption == nil
    let nextMark = rating.thumbs?.mark ?? .none
    let voteJustLanded = shownMark == .none && nextMark != .none
    thumbs = rating.thumbs
    shownMark = nextMark
    thumbsLabel.isHidden = rating.thumbs == nil
    applyFocusLook(looksFocused)
    setNeedsLayout()
    if voteJustLanded { bounceThumbs() }
  }

  func resetVoteBounce() {
    shownMark = nil
    thumbsLabel.transform = .identity
  }

  private func renderThumbs() {
    guard let thumbs else { thumbsLabel.attributedText = nil; return }
    let ink = Self.secondaryInk(focused: looksFocused)
    let configuration = UIImage.SymbolConfiguration(textStyle: .caption2)
    // Outline and secondary until the viewer has voted. The thumb they cast fills
    // and takes its colour; the other stays an outline.
    func symbol(up: Bool) -> NSAttributedString {
      let chosenUp = thumbs.mark == .up
      let chosenDown = thumbs.mark == .down
      let name: String
      let color: UIColor
      if up, chosenUp {
        name = "hand.thumbsup.fill"
        color = .systemGreen
      } else if !up, chosenDown {
        name = "hand.thumbsdown.fill"
        color = .systemRed
      } else {
        name = up ? "hand.thumbsup" : "hand.thumbsdown"
        color = ink
      }
      let attachment = NSTextAttachment()
      attachment.image = UIImage(systemName: name, withConfiguration: configuration)?
        .withTintColor(color, renderingMode: .alwaysOriginal)
      return NSAttributedString(attachment: attachment)
    }
    let text = Self.ink(focused: looksFocused)
    func counts(chosen: Bool) -> [NSAttributedString.Key: Any] {
      [.foregroundColor: chosen ? text : ink, .font: thumbsLabel.font as Any]
    }
    let line = NSMutableAttributedString()
    line.append(symbol(up: true))
    line.append(NSAttributedString(string: " \(thumbs.up)", attributes: counts(chosen: thumbs.mark == .up)))
    line.append(NSAttributedString(string: "     ", attributes: counts(chosen: false)))
    line.append(symbol(up: false))
    line.append(NSAttributedString(string: " \(thumbs.down)", attributes: counts(chosen: thumbs.mark == .down)))
    line.addAttribute(.font, value: thumbsLabel.font as Any,
                      range: NSRange(location: 0, length: line.length))
    thumbsLabel.attributedText = line
  }

  /// The whole thumbs line, because the count is a run inside one label. A single digit
  /// would need its own view.
  private func bounceThumbs() {
    thumbsLabel.transform = CGAffineTransform(scaleX: 1.18, y: 1.18)
    UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.55,
                   initialSpringVelocity: 0.6, options: [.allowUserInteraction]) {
      self.thumbsLabel.transform = .identity
    }
  }

  override func applyFocusLook(_ focused: Bool) {
    self.looksFocused = focused
    nameLabel.textColor = Self.ink(focused: focused)
    valueLabel.textColor = (hasValue && !faint) ? Self.ink(focused: focused) : Self.secondaryInk(focused: focused)
    captionLabel.textColor = Self.secondaryInk(focused: focused)
    thumbsLabel.textColor = Self.secondaryInk(focused: focused)
    renderThumbs()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let pad = Self.padding
    let width = max(bounds.width - pad * 2, 1)
    let unbounded = CGSize(width: width, height: .greatestFiniteMagnitude)

    // Underneath: the voters, or the thumbs.
    let footer = thumbsLabel.isHidden ? captionLabel : thumbsLabel
    let footerHeight = footer.isHidden ? 0 : ceil(footer.sizeThatFits(unbounded).height)
    let line = Self.lineHeight
    let block = line + (footerHeight > 0 ? Self.lineGap + footerHeight : 0)
    let top = max((bounds.height - block) / 2, 0)

    // The line: the mark, then the number, one group centred on the card.
    var leading = CGSize.zero
    if !logoView.isHidden, let image = logoView.image, image.size.height > 0 {
      let height = Self.markHeight
      leading = CGSize(width: min(height * image.size.width / image.size.height, width / 2), height: height)
    } else if !nameLabel.isHidden {
      let name = nameLabel.sizeThatFits(unbounded)
      leading = CGSize(width: min(name.width, width / 2), height: name.height)
    }
    let gap = leading.width > 0 && !valueLabel.isHidden ? Self.markGap : 0
    let valueWidth = valueLabel.isHidden
      ? 0
      : min(valueLabel.sizeThatFits(unbounded).width, max(width - leading.width - gap, 1))
    let left = (bounds.width - (leading.width + gap + valueWidth)) / 2
    let leadingFrame = CGRect(x: left, y: top + (line - leading.height) / 2,
                              width: leading.width, height: leading.height)
    if logoView.isHidden { nameLabel.frame = leadingFrame } else { logoView.frame = leadingFrame }
    valueLabel.frame = CGRect(x: left + leading.width + gap, y: top, width: valueWidth, height: line)

    if footerHeight > 0 {
      footer.frame = CGRect(x: pad, y: top + line + Self.lineGap, width: width, height: footerHeight)
    }
  }
}

// MARK: - Reviews, counted

@MainActor
final class TVPageReviewsCell: TVPageInfoCardCell {
  private let body = TVPageReviewsContent()

  override init(frame: CGRect) {
    super.init(frame: frame)
    install(body)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ reviews: TVPageInfoCard.Reviews) {
    body.configure(reviews)
    accessibilityIdentifier = "piratic.reviews.\(reviews.id)"
    accessibilityLabel = reviews.accessibilityLabel
  }
}

/// How the three tones of a review are drawn: the faces in `Media.xcassets` (`review_positive`,
/// `review_negative`, `review_neutral`, Sasha, 2026-10-11) — custom symbols made from
/// `face.smiling`'s SF Symbols template (2026-12-08), tinted by the view in the tone's colour.
/// SF Symbols has `face.smiling` and nothing for the other two, which is why they are ours.
enum TVPageMoodGlyph {
  enum Mood { case positive, negative, neutral }

  static func image(_ mood: Mood) -> UIImage? {
    let name: String
    switch mood {
    case .positive: name = "review_positive"
    case .negative: name = "review_negative"
    case .neutral: name = "review_neutral"
    }
    return UIImage(named: name, in: .module, compatibleWith: nil)?.withRenderingMode(.alwaysTemplate)
  }
}

/// The count of reviews beside how they were meant: the speech bubbles before the total (a score's
/// mark before its number), the title under them, and — on the right — a face and a count for each
/// tone, in the tone's colour. As tall as a score card and its two lines, as wide as that needs and
/// never narrower than a score (`TVPageInfoCard.width(inColumn:)`).
@MainActor
final class TVPageReviewsContent: TVPageCardContent {
  private let iconView = UIImageView()
  private let countLabel = UILabel()
  private let titleLabel = UILabel()
  private let tones: [(mood: TVPageMoodGlyph.Mood, glyph: UIImageView, count: UILabel)]
  private var showsTones = false
  private var looksFocused = false
  /// Set when every review shares one reaction: that face stands where the bubbles did,
  /// and the column of tones is absent.
  private var markMood: TVPageInfoCard.Reviews.Tones.Mood?

  private static var countFont: UIFont { TVPageRatingContent.valueFont }
  private static var symbolFont: UIFont { TVPageRatingContent.symbolFont }
  private static var toneFont: UIFont { TVPageFonts.font(.caption1, weight: .regular, rounded: true) }
     
  private static let toneGap: CGFloat = 6
  /// Between the bubbles and the total, as between a score's mark and its number.
  private static var markGap: CGFloat { TVPageRatingContent.markGap }
  /// Between what is counted and how it was meant.
  private static let columnGap: CGFloat = 28
  private static let glyphGap: CGFloat = 10

  private static var iconImage: UIImage? {
    UIImage(systemName: "bubble.left.and.text.bubble.right.fill",
            withConfiguration: UIImage.SymbolConfiguration(font: symbolFont, scale: .small))
  }

  private static var glyphSide: CGFloat { ceil(toneFont.lineHeight) }

  override init(frame: CGRect) {
    tones = [.positive, .negative, .neutral].map { ($0, UIImageView(), UILabel()) }
    super.init(frame: frame)
    iconView.contentMode = .scaleAspectFit
    iconView.image = Self.iconImage
    countLabel.font = Self.countFont
    titleLabel.font = TVPageRatingContent.captionFont
    for label in [countLabel, titleLabel] {
      label.adjustsFontForContentSizeCategory = true
      label.lineBreakMode = .byTruncatingTail
    }
    titleLabel.textAlignment = .center
    addSubview(iconView)
    addSubview(countLabel)
    addSubview(titleLabel)
    for tone in tones {
      tone.glyph.contentMode = .scaleAspectFit
      tone.glyph.image = TVPageMoodGlyph.image(tone.mood)
      tone.count.font = Self.toneFont
      tone.count.adjustsFontForContentSizeCategory = true
      addSubview(tone.glyph)
      addSubview(tone.count)
    }
    applyFocusLook(false)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ reviews: TVPageInfoCard.Reviews) {
    countLabel.text = reviews.count
    titleLabel.text = reviews.title
    let ranked = reviews.tones?.ranked ?? []
    markMood = reviews.tones?.singleMood(matchingTotal: reviews.count)
    showsTones = markMood == nil && !ranked.isEmpty
    for tone in tones {
      let row = ranked.first { $0.mood == Self.cardMood(tone.mood) }
      tone.count.text = row?.text
      let shown = showsTones && row != nil
      tone.glyph.isHidden = !shown
      tone.count.isHidden = !shown
    }
    iconView.image = Self.markImage(mood: markMood)
    applyFocusLook(looksFocused)
    setNeedsLayout()
  }

  override func applyFocusLook(_ focused: Bool) {
    self.looksFocused = focused
    iconView.tintColor = Self.markTint(markMood, focused: focused)
    countLabel.textColor = Self.ink(focused: focused)
    titleLabel.textColor = Self.secondaryInk(focused: focused)
    for tone in tones {
      switch tone.mood {
      case .positive: tone.glyph.tintColor = .systemGreen
      case .negative: tone.glyph.tintColor = .systemRed
      case .neutral: tone.glyph.tintColor = Self.secondaryInk(focused: focused)
      }
      tone.count.textColor = Self.secondaryInk(focused: focused)
    }
  }

  // MARK: Geometry

  /// What the left of the card needs: the mark and the total, or the title under them if wider.
  private static func leftWidth(_ reviews: TVPageInfoCard.Reviews) -> CGFloat {
    let icon = markImage(mood: reviews.tones?.singleMood(matchingTotal: reviews.count))?.size.width ?? 0
    let count = ceil((reviews.count as NSString).size(withAttributes: [.font: countFont]).width)
    let title = ceil((reviews.title as NSString).size(withAttributes: [.font: TVPageRatingContent.captionFont]).width)
    return max(icon + markGap + count, title)
  }

  /// Visible tones, largest count first. A tie keeps the order the faces were built in.
  private static func rankedTones(
    _ tones: [(mood: TVPageMoodGlyph.Mood, glyph: UIImageView, count: UILabel)]
  ) -> [(mood: TVPageMoodGlyph.Mood, glyph: UIImageView, count: UILabel)] {
    tones.filter { !$0.count.isHidden }.sorted { lhs, rhs in
      func value(_ text: String?) -> Int { Int(text?.filter(\.isNumber) ?? "") ?? 0 }
      return value(lhs.count.text) > value(rhs.count.text)
    }
  }

  /// What the right of the card needs: a face, then the widest of the three counts.
  private static func tonesWidth(_ tones: TVPageInfoCard.Reviews.Tones) -> CGFloat {
    let widest = [tones.positive, tones.negative, tones.neutral].map {
      ceil(($0 as NSString).size(withAttributes: [.font: toneFont]).width)
    }.max() ?? 0
    return glyphSide + glyphGap + widest
  }

  /// How wide the card has to be: its padding, the left and, when it has them, the tones.
  static func fittingWidth(for reviews: TVPageInfoCard.Reviews) -> CGFloat {
    var width = padding * 2 + leftWidth(reviews)
    if let tones = reviews.tones, tones.singleMood(matchingTotal: reviews.count) == nil, !tones.ranked.isEmpty {
      width += columnGap + tonesWidth(tones)
    }
    return ceil(width)
  }

  private static func cardMood(_ mood: TVPageMoodGlyph.Mood) -> TVPageInfoCard.Reviews.Tones.Mood {
    switch mood {
    case .positive: return .positive
    case .negative: return .negative
    case .neutral: return .neutral
    }
  }

  /// The bubbles, or the one face when every review shares it. The face is drawn at the
  /// bubbles' height so the line does not grow.
  private static func markImage(mood: TVPageInfoCard.Reviews.Tones.Mood?) -> UIImage? {
    guard let mood else { return iconImage }
    let glyph: TVPageMoodGlyph.Mood
    switch mood {
    case .positive: glyph = .positive
    case .negative: glyph = .negative
    case .neutral: glyph = .neutral
    }
    let side = iconImage?.size.height ?? glyphSide
    let format = UIGraphicsImageRendererFormat()
    format.scale = UITraitCollection.current.displayScale
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
    return renderer.image { _ in
      // A symbol is not square (its margins): fitted, not stretched, into the square.
      guard let image = TVPageMoodGlyph.image(glyph), image.size.width > 0, image.size.height > 0 else { return }
      let fit = min(side / image.size.width, side / image.size.height)
      let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
      image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2,
                            width: size.width, height: size.height))
    }.withRenderingMode(.alwaysTemplate)
  }

  private static func markTint(_ mood: TVPageInfoCard.Reviews.Tones.Mood?, focused: Bool) -> UIColor {
    switch mood {
    case .positive: return .systemGreen
    case .negative: return .systemRed
    case .neutral: return secondaryInk(focused: focused)
    case nil: return secondaryInk(focused: focused)
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let pad = Self.padding
    let line = TVPageRatingContent.lineHeight
    let titleHeight = ceil(TVPageRatingContent.captionFont.linePitch)
    let block = line + TVPageRatingContent.lineGap + titleHeight
    let top = max((bounds.height - block) / 2, 0)

    // The right: a face and a count for each tone, stacked, right-aligned, centred in the card.
    var rightEdge = bounds.width - pad
    if showsTones {
      let visible = Self.rankedTones(tones)
      let rowHeight = max(Self.glyphSide, ceil(Self.toneFont.linePitch))
      let stack = rowHeight * CGFloat(visible.count) + Self.toneGap * CGFloat(max(visible.count - 1, 0))
      let widest = visible.map { ceil($0.count.sizeThatFits(CGSize(width: 1000, height: rowHeight)).width) }.max() ?? 0
      let width = Self.glyphSide + Self.glyphGap + widest
      let left = bounds.width - pad - width
      var y = (bounds.height - stack) / 2
      for tone in visible {
        tone.glyph.frame = CGRect(x: left, y: y + (rowHeight - Self.glyphSide) / 2,
                                  width: Self.glyphSide, height: Self.glyphSide)
        tone.count.frame = CGRect(x: left + Self.glyphSide + Self.glyphGap, y: y, width: widest, height: rowHeight)
        y += rowHeight + Self.toneGap
      }
      rightEdge = left - Self.columnGap
    }

    // The left: the bubbles and the total as one line, the title centred under them — the group
    // centred in what the tones left.
    let iconSize = iconView.image?.size ?? .zero
    let countWidth = ceil(countLabel.sizeThatFits(CGSize(width: 1000, height: line)).width)
    let lineWidth = iconSize.width + Self.markGap + countWidth
    let room = max(rightEdge - pad, 1)
    let left = pad + max((room - lineWidth) / 2, 0)
    iconView.frame = CGRect(x: left, y: top + (line - iconSize.height) / 2,
                            width: iconSize.width, height: iconSize.height)
    countLabel.frame = CGRect(x: left + iconSize.width + Self.markGap, y: top, width: countWidth, height: line)
    titleLabel.frame = CGRect(x: pad, y: top + line + TVPageRatingContent.lineGap, width: room, height: titleHeight)
  }
}

// MARK: - Review

@MainActor
final class TVPageReviewCell: TVPageInfoCardCell {
  private let body = TVPageReviewContent()
  private var tone: ReviewPresentation.Tone?

  override init(frame: CGRect) {
    super.init(frame: frame)
    install(body)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// At rest the card wears how the review was meant: greenish, grey, reddish (Sasha,
  /// 2026-11-09). On focus it is the system's white platter like every card.
  override var restingFill: UIColor {
    switch tone {
    case .positive: return UIColor.systemGreen.withAlphaComponent(0.15)
    case .negative: return UIColor.systemRed.withAlphaComponent(0.15)
    case .neutral, nil: return TVPagePlatter.restingFill
    }
  }

  func configure(_ review: TVPageInfoCard.Review) {
    let presentation = review.presentation
    tone = presentation.tone
    if !isFocused { cardView.contentView.backgroundColor = restingFill }
    body.configure(presentation)
    accessibilityIdentifier = "piratic.review.\(review.id)"
    let score = presentation.scoreText.map { "\($0) / \(presentation.scale)" } ?? presentation.toneTitle
    let details = [score, presentation.title, String(presentation.excerpt.characters),
                   presentation.sourceName, presentation.date].compactMap { $0 }
    accessibilityLabel = (details + presentation.counters.map { "\($0.label) \($0.value)" }).joined(separator: ". ")
  }
}

/// A review with its own title or rating, a text preview and a footer with the source and reactions.
@MainActor
final class TVPageReviewContent: TVPageCardContent {
  private let headlineLabel = UILabel()
  private let bodyLabel = UILabel()
  private let sourceView = UIImageView()
  private let dateLabel = UILabel()
  private let countersLabel = UILabel()
  private var review: ReviewPresentation?
  private var looksFocused = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    headlineLabel.font = .preferredFont(forTextStyle: .body)
    headlineLabel.numberOfLines = 2
    bodyLabel.font = .preferredFont(forTextStyle: .body)
    dateLabel.font = .preferredFont(forTextStyle: .caption2)
    countersLabel.font = .preferredFont(forTextStyle: .caption2)
    countersLabel.textAlignment = .right
    sourceView.contentMode = .scaleAspectFit
    addSubview(sourceView)
    for label in [headlineLabel, bodyLabel, dateLabel, countersLabel] {
      label.adjustsFontForContentSizeCategory = true
      label.lineBreakMode = .byTruncatingTail
      addSubview(label)
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ review: ReviewPresentation) {
    self.review = review
    sourceView.image = review.source.uiImage(style: .color)
    dateLabel.text = review.date
    applyFocusLook(looksFocused)
    setNeedsLayout()
  }

  override func applyFocusLook(_ focused: Bool) {
    looksFocused = focused
    guard let review else { return }
    let ink = Self.ink(focused: focused)
    let secondary = Self.secondaryInk(focused: focused)
    headlineLabel.textColor = ink
    bodyLabel.textColor = ink
    dateLabel.textColor = secondary
    countersLabel.textColor = secondary
    bodyLabel.setUnhyphenated(String(review.excerpt.characters))

    let heading = NSMutableAttributedString()
    let font = headlineLabel.font!
    if let score = review.score, let scoreText = review.scoreText {
      for index in 0..<review.scale {
        let symbol = StarRatingRow.symbol(at: index, rating: score, count: review.scale)
        heading.append(Self.glyph(UIImage(systemName: symbol), font: font,
                                  color: symbol == "star" ? secondary : ink))
      }
      heading.append(NSAttributedString(string: "  \(scoreText)/\(review.scale)"))
    } else {
      if let tone = review.tone {
        let image = UIImage(named: tone.asset, in: .module, compatibleWith: nil)
        let color: UIColor = switch tone {
        case .positive: focused ? .systemGreen.resolvedColor(with: .init(userInterfaceStyle: .light)) : .systemGreen
        case .negative: focused ? .systemRed.resolvedColor(with: .init(userInterfaceStyle: .light)) : .systemRed
        case .neutral: secondary
        }
        heading.append(Self.glyph(image, font: font, color: color, scale: 1.2))
        if review.title != nil { heading.append(NSAttributedString(string: " ")) }
      }
      if let title = review.title { heading.append(NSAttributedString(string: title)) }
    }
    headlineLabel.attributedText = heading

    let counters = NSMutableAttributedString()
    for counter in review.counters {
      if counters.length > 0 { counters.append(NSAttributedString(string: "    ")) }
      if let leading = counter.leadingSymbol {
        counters.append(Self.glyph(UIImage(systemName: leading), font: countersLabel.font,
                                   color: secondary, scale: 1.15))
        counters.append(NSAttributedString(string: " "))
      }
      let valueColor: UIColor = switch counter.sign {
      case 1: focused ? .systemGreen.resolvedColor(with: .init(userInterfaceStyle: .light)) : .systemGreen
      case -1: focused ? .systemRed.resolvedColor(with: .init(userInterfaceStyle: .light)) : .systemRed
      default: secondary
      }
      if !counter.value.isEmpty {
        counters.append(NSAttributedString(string: "\(counter.value) ", attributes: [.foregroundColor: valueColor]))
      }
      counters.append(Self.glyph(UIImage(systemName: counter.symbol), font: countersLabel.font,
                                 color: secondary, scale: 1.15))
    }
    countersLabel.attributedText = counters
  }

  private static func glyph(_ image: UIImage?, font: UIFont, color: UIColor, scale: CGFloat = 1) -> NSAttributedString {
    guard let image, image.size.height > 0 else { return NSAttributedString() }
    let height = ceil(font.capHeight * scale)
    let attachment = NSTextAttachment(image: image.withTintColor(color, renderingMode: .alwaysOriginal))
    attachment.bounds = CGRect(x: 0, y: (font.capHeight - height) / 2,
                               width: height * image.size.width / image.size.height, height: height)
    return NSAttributedString(attachment: attachment)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let pad = Self.padding
    let width = max(bounds.width - pad * 2, 1)
    let fit = CGSize(width: width, height: .greatestFiniteMagnitude)

    let footerHeight = dateLabel.font.linePitch
    let footerY = bounds.height - pad - footerHeight
    let markSize = footerHeight
    sourceView.frame = CGRect(x: pad, y: footerY, width: markSize, height: markSize)
    let counterWidth = min(countersLabel.sizeThatFits(fit).width, width * 0.48)
    countersLabel.frame = CGRect(x: pad + width - counterWidth, y: footerY,
                                 width: counterWidth, height: footerHeight)
    let dateX = sourceView.frame.maxX + 8
    let dateWidth = max(countersLabel.frame.minX - dateX - 8, 0)
    dateLabel.frame = CGRect(x: dateX, y: footerY, width: dateWidth, height: footerHeight)

    let hasHeading = (headlineLabel.attributedText?.length ?? 0) > 0
    let headlineHeight = hasHeading ? headlineLabel.sizeThatFits(fit).height : 0
    headlineLabel.frame = CGRect(x: pad, y: pad, width: width, height: headlineHeight)

    // Give short text its measured height so the label starts it at the top.
    let bodyTop = headlineLabel.frame.maxY + (hasHeading ? 8 : 0)
    let room = footerY - 10 - bodyTop
    let lineHeight = bodyLabel.font.linePitch
    let lines = max(Int(floor(room / lineHeight)), 1)
    if bodyLabel.numberOfLines != lines { bodyLabel.numberOfLines = lines }
    let maximumHeight = CGFloat(lines) * lineHeight
    let measuredHeight = bodyLabel.sizeThatFits(CGSize(width: width, height: maximumHeight)).height
    bodyLabel.frame = CGRect(x: pad, y: bodyTop, width: width, height: min(ceil(measuredHeight), maximumHeight))
  }
}

// MARK: - Track

@MainActor
final class TVPageTrackCell: TVPageInfoCardCell {
  private let body = TVPageTrackContent()

  override init(frame: CGRect) {
    super.init(frame: frame)
    install(body)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ track: TVPageInfoCard.Track) {
    body.configure(track)
    accessibilityIdentifier = "piratic.track.\(track.id)"
    accessibilityLabel = [track.number, track.title, track.subtitle].compactMap { $0 }.joined(separator: " ")
  }
}

/// «1.  Distance» — the number quiet beside the name, the name on up to two lines, and the
/// line under it (a time, a part, the artists) on one, gliding on focus when it is longer than
/// the card (`enablesMarqueeWhenAncestorFocused`, the system's own). Every card is three lines
/// tall whether it uses them or not, so a setlist reads as a grid (Sasha, 2026-10-25).
@MainActor
final class TVPageTrackContent: TVPageCardContent {
  private let numberLabel = UILabel()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()
  /// The logo in the number's place (`Track.artwork`), its initial on a tile beneath it.
  private let artTile = UIView()
  private let artInitial = UILabel()
  private let artView = UIImageView()
  private var artURL: URL?
  private var artTask: Task<Void, Never>?
  private var hasArtwork = false

  static let titleFont = TVPageFonts.font(.body, weight: .regular)
  static let subtitleFont = TVPageFonts.font(.caption1, weight: .regular)
  static let titleLines = 2
  /// Between the number and the name; between the name and the line under it.
  static let numberGap: CGFloat = 12
  static let lineGap: CGFloat = 4

  /// Two lines of name and one under it, inside the platter's padding.
  static var height: CGFloat {
    padding * 2 + titleFont.linePitch * CGFloat(titleLines) + lineGap + ceil(subtitleFont.lineHeight)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    numberLabel.font = Self.titleFont
    titleLabel.font = Self.titleFont
    subtitleLabel.font = Self.subtitleFont
    titleLabel.numberOfLines = Self.titleLines
    numberLabel.numberOfLines = 1
    subtitleLabel.numberOfLines = 1
    subtitleLabel.enablesMarqueeWhenAncestorFocused = true
    for label in [numberLabel, titleLabel, subtitleLabel] {
      label.adjustsFontForContentSizeCategory = true
      label.lineBreakMode = .byTruncatingTail
      addSubview(label)
    }
    artTile.layer.cornerCurve = .continuous
    artTile.clipsToBounds = true
    // `secondarySystemFill` is iOS-only; tvOS has no semantic fill token, so a light
    // plate that follows the appearance (as on `TVPageMastheadCell`).
    artTile.backgroundColor = Self.artPlate
    artInitial.textAlignment = .center
    artInitial.font = TVPageFonts.font(.title3, weight: .semibold)
    artView.contentMode = .scaleAspectFit
    artTile.addSubview(artInitial)
    artTile.addSubview(artView)
    artTile.isHidden = true
    addSubview(artTile)
    applyFocusLook(false)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ track: TVPageInfoCard.Track) {
    numberLabel.text = track.number
    titleLabel.setUnhyphenated(track.title)
    subtitleLabel.text = track.subtitle
    subtitleLabel.isHidden = track.subtitle == nil
    hasArtwork = track.hasArtwork
    numberLabel.isHidden = hasArtwork
    artTile.isHidden = !hasArtwork
    artInitial.text = track.artworkInitial
    loadArtwork(track.artwork)
    setNeedsLayout()
  }

  private func loadArtwork(_ url: URL?) {
    guard url != artURL || artView.image == nil else { return }
    artTask?.cancel()
    artTask = nil
    artURL = url
    artView.image = nil
    artInitial.isHidden = false
    artTile.backgroundColor = Self.artPlate
    guard let url else { return }
    let size = CGSize(width: Self.artSide, height: Self.artSide)
    if let hit = TVUIKitRemoteImage.cached(url: url, size: size) {
      showArtwork(hit)
      return
    }
    artTask = Task { [weak self] in
      let image = await TVUIKitRemoteImage.load(url: url, size: size)
      guard let self, !Task.isCancelled, self.artURL == url, let image else { return }
      self.showArtwork(image)
    }
  }

  /// A logo with a transparent ground must not show the initial through it (Wink's «W»).
  /// A white logo on a transparent ground (Wink) vanishes on the light focused card, so it
  /// gets a dark tile; every other logo keeps the plate that follows the appearance.
  private func showArtwork(_ image: UIImage) {
    artView.image = image
    artInitial.isHidden = true
    artTile.backgroundColor = Self.isLightOnClear(image) ? Self.darkPlate : Self.artPlate
  }

  /// `secondarySystemFill` is iOS-only; tvOS has no semantic fill token, so a light
  /// plate that follows the appearance (as on `TVPageMastheadCell`).
  private static let artPlate = UIColor { traits in
    traits.userInterfaceStyle == .dark
      ? UIColor.white.withAlphaComponent(0.14) : UIColor.black.withAlphaComponent(0.08)
  }
  private static let darkPlate = UIColor(white: 0.12, alpha: 1)

  /// True when the image has see-through pixels and its visible pixels are mostly light.
  static func isLightOnClear(_ image: UIImage) -> Bool {
    guard let cg = image.cgImage else { return false }
    let side = 16
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(
        data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
        bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else { return false }
      context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
      return true
    }
    guard drawn else { return false }
    var clear = 0
    var weight = 0.0
    var light = 0.0
    for i in stride(from: 0, to: pixels.count, by: 4) {
      let alpha = Double(pixels[i + 3]) / 255
      if alpha < 0.9 { clear += 1 }
      guard alpha > 0.1 else { continue }
      // Premultiplied: divide the alpha back out before weighing the luminance.
      let r = Double(pixels[i]) / 255 / alpha
      let g = Double(pixels[i + 1]) / 255 / alpha
      let b = Double(pixels[i + 2]) / 255 / alpha
      weight += alpha
      light += alpha * (0.2126 * r + 0.7152 * g + 0.0722 * b)
    }
    guard clear > side * side / 8, weight > 0 else { return false }
    return light / weight > 0.8
  }

  /// The logo is as tall as the card's text: two lines of name and the line under it.
  static var artSide: CGFloat { height - padding * 2 }

  override func applyFocusLook(_ focused: Bool) {
    artInitial.textColor = Self.secondaryInk(focused: focused)
    numberLabel.textColor = Self.secondaryInk(focused: focused)
    titleLabel.textColor = Self.ink(focused: focused)
    subtitleLabel.textColor = Self.secondaryInk(focused: focused)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let pad = Self.padding
    let pitch = Self.titleFont.linePitch
    let textX: CGFloat
    if hasArtwork {
      let side = Self.artSide
      artTile.frame = CGRect(x: pad, y: pad, width: side, height: side)
      artTile.layer.cornerRadius = side * 0.22
      artInitial.frame = artTile.bounds
      artView.frame = artTile.bounds
      textX = pad + side + Self.numberGap * 2
    } else {
      let numberWidth = ceil(numberLabel.sizeThatFits(CGSize(width: bounds.width, height: pitch)).width)
      numberLabel.frame = CGRect(x: pad, y: pad, width: numberWidth, height: pitch)
      textX = pad + numberWidth + Self.numberGap
    }
    let textWidth = max(bounds.width - pad - textX, 1)
    let titleHeight = min(ceil(titleLabel.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height),
                          pitch * CGFloat(Self.titleLines))
    titleLabel.frame = CGRect(x: textX, y: pad, width: textWidth, height: max(titleHeight, pitch))
    subtitleLabel.frame = CGRect(x: textX, y: titleLabel.frame.maxY + Self.lineGap,
                                 width: textWidth, height: ceil(Self.subtitleFont.lineHeight))
  }
}

// MARK: - Fact

@MainActor
final class TVPageFactCell: TVPageInfoCardCell {
  private let body = TVPageFactContent()

  override init(frame: CGRect) {
    super.init(frame: frame)
    install(body)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ fact: TVPageInfoCard.Fact) {
    body.configure(fact)
    accessibilityIdentifier = "piratic.fact.\(fact.id)"
    accessibilityLabel = fact.isHidden ? fact.warning : fact.text
  }
}

/// A fact fills the card from the top and ellipsises on the last line that fits. A spoiler that
/// is still hidden says so — a warning glyph, quiet, at caption size, and its words; it needs no
/// label to be pressed (Sasha, 2026-10-11), the card is the control.
@MainActor
final class TVPageFactContent: TVPageCardContent {
  private let textLabel = UILabel()
  private let warningIcon = UIImageView()
  private let warningLabel = UILabel()
  private var showsWarning = false
  private var looksFocused = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    // Body, regular (Sasha, 2026-10-11): the bare text style renders medium on tvOS.
    textLabel.font = TVPageFonts.font(.body, weight: .regular)
    warningLabel.font = TVPageFonts.font(.body, weight: .regular)
    warningIcon.contentMode = .scaleAspectFit
    warningIcon.image = UIImage(systemName: "exclamationmark.triangle.fill",
                                withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1))
    for label in [textLabel, warningLabel] {
      label.adjustsFontForContentSizeCategory = true
      label.lineBreakMode = .byTruncatingTail
      addSubview(label)
    }
    addSubview(warningIcon)
    applyFocusLook(false)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ fact: TVPageInfoCard.Fact) {
    showsWarning = fact.isHidden
    textLabel.setUnhyphenated(fact.text)
    warningLabel.setUnhyphenated(fact.warning)
    textLabel.isHidden = fact.isHidden
    warningLabel.isHidden = !fact.isHidden
    warningIcon.isHidden = !fact.isHidden
    setNeedsLayout()
  }

  override func applyFocusLook(_ focused: Bool) {
    self.looksFocused = focused
    textLabel.textColor = Self.ink(focused: focused)
    warningLabel.textColor = Self.secondaryInk(focused: focused)
    warningIcon.tintColor = Self.secondaryInk(focused: focused)
  }

  /// The words, from `top`, as many lines as the room allows and no taller than they are: a
  /// label taller than its words centres them in it.
  private func fit(_ label: UILabel, top: CGFloat, width: CGFloat, room: CGFloat) {
    let pitch = label.font.linePitch
    let lines = max(Int(floor(room / pitch)), 1)
    if label.numberOfLines != lines { label.numberOfLines = lines }
    let words = ceil(label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    label.frame = CGRect(x: Self.padding, y: top, width: width, height: min(words, CGFloat(lines) * pitch))
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let pad = Self.padding
    let width = max(bounds.width - pad * 2, 1)
    let start = pad - 2

    if showsWarning {
      let iconSize = warningIcon.image?.size ?? CGSize(width: 24, height: 24)
      warningIcon.frame = CGRect(x: pad, y: start, width: iconSize.width, height: iconSize.height)
      let top = warningIcon.frame.maxY + 12
      fit(warningLabel, top: top, width: width, room: bounds.height - pad + 4 - top)
    } else {
      fit(textLabel, top: start, width: width, room: bounds.height - pad * 2 + 4)
    }
  }
}
#endif
