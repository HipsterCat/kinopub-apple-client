import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import SwiftUI

/// The review fields shared by the SwiftUI card, the TVUIKit card and the sheet.
public struct ReviewPresentation: Hashable, Sendable {
  enum Tone: String, Hashable, Sendable {
    case positive, neutral, negative

    var asset: String { "review_\(rawValue)" }

    var color: Color {
      switch self {
      case .positive: .green
      case .neutral: .secondary
      case .negative: .red
      }
    }

    func title(locale: Locale) -> String {
      switch self {
      case .positive: String(localized: "Positive", locale: locale)
      case .neutral: String(localized: "Neutral", locale: locale)
      case .negative: String(localized: "Negative", locale: locale)
      }
    }
  }

  /// A review's reactions. Drawn hollow: the viewer has not reacted to it, and the app
  /// cannot say otherwise (Sasha, 2026-11-30).
  struct Counter: Hashable, Sendable, Identifiable {
    enum Kind: Hashable, Sendable {
      /// Replies under a comment.
      case replies
      /// Likes only (Trakt, Must): the count, then the source's own like glyph.
      case likes
      /// Likes and dislikes as one signed sum between a thumb up and a thumb down, as
      /// MyShows draws it («+16», «−12»): Kinopoisk, MyShows, Yandex, Okko, soap4.me.
      case votes
    }

    var id: Kind { kind }
    let kind: Kind
    let value: String
    let label: String
    /// The glyph after the value; for `.votes`, the thumb down.
    let symbol: String
    /// The glyph before the value: the thumb up of `.votes`.
    let leadingSymbol: String?
    /// The sign of a `.votes` sum: 1 green, −1 red, 0 plain.
    let sign: Int

    var tint: Color? {
      switch sign {
      case 1: .green
      case -1: .red
      default: nil
      }
    }
  }

  public let review: Review
  let title: String?
  let excerpt: AttributedString
  let date: String?
  let tone: Tone?
  let toneTitle: String?
  /// The author's score on `scale` stars.
  let score: Double?
  let scoreText: String?
  /// Stars in the author's scale: ten for Must, whose users rate out of ten (Sasha,
  /// 2026-11-30); five elsewhere, Trakt's ten halved as before.
  let scale: Int
  let source: MediaScoreLogo.Source
  let sourceName: String
  let counters: [Counter]
  /// Replies, likes or votes to show (`ReviewCounters`).
  public var hasCounters: Bool { !counters.isEmpty }

  public var body: AttributedString { Self.text(review.body, isMarkdown: Self.isMarkdown(review)) }

  /// The comment as one paragraph, links inert: a preview row's text.
  public var previewText: AttributedString { Self.styled(excerpt, linksEnabled: false) }

  /// Trakt's and MyShows' comments are Markdown («~~шоссе~~», Sasha 2026-11-29).
  private static func isMarkdown(_ review: Review) -> Bool {
    review.isFromTrakt || review.source == .myShows
  }

  @MainActor public var sheetTitle: Text {
    if let title { return Text(verbatim: title) }
    if let score, let scoreText {
      let stars = (0..<scale).reduce(Text(verbatim: "")) { line, index in
        Text("\(line)\(Image(systemName: StarRatingRow.symbol(at: index, rating: score, count: scale)))")
      }
      return Text("\(stars) \(scoreText)/\(scale)")
    }
    return Text("MediaItem_ReviewTitle")
  }

  /// `sheetTitle` without the star images: `navigationTitle(_:)` traps on styled text.
  @MainActor public var sheetPlainTitle: Text {
    if let title { return Text(verbatim: title) }
    return Text("MediaItem_ReviewTitle")
  }

  public init(_ review: Review, locale: Locale) {
    self.review = review
    let title = review.title.trimmingCharacters(in: .whitespacesAndNewlines)
    self.title = title.isEmpty ? nil : title
    let singleParagraph = review.body.replacingOccurrences(of: #"\s*\n+\s*"#, with: " ", options: .regularExpression)
    excerpt = Self.text(singleParagraph, isMarkdown: Self.isMarkdown(review))
    date = Self.date(review, locale: locale)
    tone = review.sentiment.map { $0.lowercased() }.flatMap(Tone.init(rawValue:))
    toneTitle = tone?.title(locale: locale)
    let scale = review.source == .must ? 10 : 5
    self.scale = scale
    score = review.authorRating.flatMap { rating in
      guard (1...10).contains(rating) else { return nil }
      return Double(rating) * Double(scale) / 10
    }
    scoreText = score.map { $0.formatted(.number.locale(locale)) }
    switch review.source {
    case .trakt:
      source = .trakt
      sourceName = "Trakt"
    case .myShows:
      source = .myShows
      sourceName = "MyShows"
    case .must:
      source = .must
      sourceName = "Must"
    case .yandex:
      source = .yandex
      sourceName = String(localized: "MediaItem_ReviewSourceYandex", locale: locale)
    case .soap4me:
      source = .soap4me
      sourceName = "soap4.me"
    case .okko:
      source = .okko
      sourceName = "Okko"
    default:
      source = .kinopoisk
      sourceName = String(localized: "MediaItem_ReviewSourceKinopoisk", locale: locale)
    }
    counters = Self.counters(review, locale: locale)
  }

  private static func counters(_ review: Review, locale: Locale) -> [Counter] {
    var list: [Counter] = []
    if review.replyCount > 0 {
      list.append(Counter(kind: .replies, value: review.replyCount.formatted(.number.locale(locale)),
                          label: String(localized: "MediaItem_ReviewReplies", locale: locale),
                          symbol: "text.bubble", leadingSymbol: nil, sign: 0))
    }
    switch review.source {
    case .trakt, .must:
      // Likes only. Must's like is a raised hand, not a thumb (Sasha, 2026-11-30). No likes
      // yet still shows the hollow glyph, without a number.
      list.append(Counter(kind: .likes,
                          value: review.helpfulVotes > 0 ? review.helpfulVotes.formatted(.number.locale(locale)) : "",
                          label: String(localized: "MediaItem_ReviewLikes", locale: locale),
                          symbol: review.source == .must ? "hand.raised" : "hand.thumbsup",
                          leadingSymbol: nil, sign: 0))
    default:
      // Always there, «0» included, as MyShows draws it: the hollow thumbs say the viewer
      // has not voted either way.
      let up = review.helpfulVotes
      let down = review.unhelpfulVotes
      let sum = up - down
      let number = abs(sum).formatted(.number.locale(locale))
      let value = sum > 0 ? "+\(number)" : sum < 0 ? "\u{2212}\(number)" : number
      // MyShows publishes only the sum; the others both counts, read out in full.
      let label: String
      if review.source == .myShows {
        label = String(localized: "MediaItem_ReviewLikes", locale: locale)
      } else {
        let helpful = String(localized: "MediaItem_ReviewHelpful", locale: locale)
        let unhelpful = String(localized: "MediaItem_ReviewUnhelpful", locale: locale)
        label = "\(helpful) \(up.formatted(.number.locale(locale))), \(unhelpful) \(down.formatted(.number.locale(locale)))"
      }
      list.append(Counter(kind: .votes, value: value, label: label, symbol: "hand.thumbsdown",
                          leadingSymbol: "hand.thumbsup", sign: sum.signum()))
    }
    return list
  }

  fileprivate static func text(_ body: String, isMarkdown: Bool) -> AttributedString {
    guard isMarkdown, let parsed = try? AttributedString(
      markdown: body,
      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    ) else { return AttributedString(body) }
    return parsed
  }

  /// Only underline a tag where it opens a web link.
  static func styled(_ text: AttributedString, linksEnabled: Bool) -> AttributedString {
    var styled = text
    for run in text.runs {
      guard let link = run.link else { continue }
      if linksEnabled, ["http", "https"].contains(link.scheme?.lowercased() ?? ""), link.host != nil {
        styled[run.range].underlineStyle = .single
      } else {
        styled[run.range].link = nil
      }
    }
    return styled
  }

  private static func date(_ review: Review, locale: Locale) -> String? {
    if let date = review.postedAt {
      let calendar = Calendar.current
      if calendar.isDateInToday(date) { return String(localized: "Today", locale: locale) }
      if calendar.isDateInYesterday(date) { return String(localized: "Yesterday", locale: locale) }
      return date.formattedForDisplay(.dateTime.day().month(.abbreviated).year().locale(locale))
    }
    return review.date.map { String($0.prefix(10)) }
  }
}

// MARK: - Card

#if !os(tvOS)
public struct ReviewCard: View {
  let review: Review
  let width: CGFloat?
  let height: CGFloat?
  /// Sized to its own text, up to this many lines (a review list's grid), instead of
  /// filling the height a rail hands down. Nil is the rail card.
  let excerptLineLimit: Int?
  let action: () -> Void

  @Environment(\.locale) private var locale

  public init(review: Review, width: CGFloat? = BlockMetrics.textCardWidth, height: CGFloat? = nil,
              excerptLineLimit: Int? = nil, action: @escaping () -> Void) {
    self.review = review
    self.width = width
    self.height = height
    self.excerptLineLimit = excerptLineLimit
    self.action = action
  }

  public var body: some View {
    let presentation = ReviewPresentation(review, locale: locale)
    let excerpt = ReviewPresentation.styled(presentation.excerpt, linksEnabled: false)
    BlockCard(.interactive(action: action), width: width, height: height, fillsHeight: true,
              tint: presentation.tone == .neutral ? nil : presentation.tone?.color) {
      VStack(alignment: .leading, spacing: 8) {
        ReviewHeading(review: presentation)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
        Group {
          if let excerptLineLimit {
            // A list's card: as tall as its words, like App Store reviews. Cards beside
            // it in a row stretch to the tallest (`ReviewCardGrid`), so the footers line up.
            Text(excerpt)
              .font(TypeScale.detailBody)
              .lineLimit(excerptLineLimit)
              .truncationMode(.tail)
              .fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading)
          } else {
            ViewThatFits(in: .vertical) {
              grown(excerpt, font: .title2)
              grown(excerpt, font: .title3)
              FillingText(excerpt, font: TypeScale.detailBody)
            }
          }
        }
        .foregroundStyle(Color.Piratic.text)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        ReviewFooter(review: presentation)
          .fixedSize(horizontal: false, vertical: true)
      }
      .accessibilityElement(children: .combine)
    }
  }

  private func grown(_ excerpt: AttributedString, font: Font) -> some View {
    Text(excerpt)
      .font(font)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Reviews as a list page lays them out: as many columns as the width holds at a text
/// card's measure (`BlockMetrics.textCardWidth`), one on a phone, more on a wide Mac
/// window, like the App Store's reviews. Each card is as tall as its words; cards in a row
/// share the tallest one's height so their footers line up (Sasha, 2026-12-07: every card
/// was one fixed height in one window-wide column). Rows are lazy, so a paged list of
/// hundreds stays cheap.
public struct ReviewCardGrid: View {
  /// How much of a review a card shows before the sheet: about an App Store review's worth.
  public static let excerptLineLimit = 8

  let reviews: [Review]
  let select: (Review) -> Void
  /// A row came on screen; its last review is handed over (a pager asks for more there).
  let rowAppeared: ((Review) -> Void)?

  @State private var columns = 1

  public init(reviews: [Review], select: @escaping (Review) -> Void,
              rowAppeared: ((Review) -> Void)? = nil) {
    self.reviews = reviews
    self.select = select
    self.rowAppeared = rowAppeared
  }

  public var body: some View {
    LazyVStack(alignment: .leading, spacing: BlockMetrics.spacing) {
      ForEach(rowStarts, id: \.self) { start in
        let row = reviews[start..<min(start + columns, reviews.count)]
        HStack(alignment: .top, spacing: BlockMetrics.spacing) {
          ForEach(row) { review in
            ReviewCard(review: review, width: nil, excerptLineLimit: Self.excerptLineLimit) { select(review) }
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
          // A short last row keeps the columns' width.
          ForEach(0..<(columns - row.count), id: \.self) { _ in
            Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
          }
        }
        // The row is as tall as its tallest card, and the others stretch to it.
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { if let last = row.last { rowAppeared?(last) } }
      }
    }
    .onGeometryChange(for: Int.self) { Self.columns(for: $0.size.width) } action: { columns = $0 }
  }

  private var rowStarts: [Int] {
    Array(stride(from: 0, to: reviews.count, by: columns))
  }

  static func columns(for width: CGFloat) -> Int {
    let spacing = BlockMetrics.spacing
    return max(1, Int((width + spacing) / (BlockMetrics.textCardWidth + spacing)))
  }
}
#endif

// MARK: - Reading

/// A review read in full, laid out as an episode's Info: who wrote it and where, the date,
/// the review's own title (or its stars) as the heading, the text, the reactions. The sheet
/// itself is titled «Отзыв», so a long author name or ten stars no longer fight the close
/// button for the bar (Sasha, 2026-11-30).
public struct ReviewReadingContent: View {
  let review: ReviewPresentation
  var sourceURL: URL?
  /// The author's picture, or the caller's initials disc: drawn left of the byline.
  var avatar: AnyView?

  @Environment(\.locale) private var locale
  @ScaledMetric(relativeTo: .footnote) private var markHeight: CGFloat = 16

  public init(review: ReviewPresentation, sourceURL: URL? = nil, avatar: AnyView? = nil) {
    self.review = review
    self.sourceURL = sourceURL
    self.avatar = avatar
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      byline
      heading
      ReviewReadingText(text: review.body)
        .accessibilityIdentifier("piratic.review.sheet.body")
      footer
    }
  }

  /// Who wrote it and when: the date and time sit under the name (Sasha, 2026-11-30).
  private var byline: some View {
    HStack(spacing: 12) {
      if let avatar { avatar }
      VStack(alignment: .leading, spacing: 2) {
        if !review.review.author.isEmpty {
          Text(verbatim: review.review.author)
            .font(InfoPopupMetrics.bodyFont.weight(.semibold))
            .foregroundStyle(Color.Piratic.text)
            .lineLimit(2)
        }
        if let date {
          Text(verbatim: date)
            .font(InfoPopupMetrics.captionFont)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  /// Where it was posted in the left corner, the reactions in the right one.
  private var footer: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Group {
        if let sourceURL {
          Link(destination: sourceURL) { source }
        } else {
          source
        }
      }
      Spacer(minLength: 0)
      if !review.counters.isEmpty {
        ReviewCounters(review: review)
      }
    }
    .font(InfoPopupMetrics.captionFont)
    .foregroundStyle(.secondary)
  }

  private var source: some View {
    HStack(spacing: 6) {
      MediaScoreLogo(review.source, height: markHeight, style: .color)
        .accessibilityHidden(true)
      Text(verbatim: review.sourceName)
    }
  }

  @ViewBuilder
  private var heading: some View {
    if review.title != nil || review.score != nil || (review.toneTitle != nil && review.tone != .neutral) {
      headingStack
    }
  }

  private var headingStack: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let title = review.title {
        Text(verbatim: title)
          .font(InfoPopupMetrics.titleFont)
          .foregroundStyle(Color.Piratic.text)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let score = review.score, let text = review.scoreText {
        ReviewStars(score: score, text: text, scale: review.scale,
                    font: review.scale > 5 ? InfoPopupMetrics.bodyFont : InfoPopupMetrics.titleFont)
      } else if review.title == nil, let tone = review.toneTitle, review.tone != .neutral {
        Text(verbatim: tone)
          .font(InfoPopupMetrics.titleFont)
          .foregroundStyle(review.tone?.color ?? Color.Piratic.text)
      }
    }
  }

  /// «10 августа 2022 в 14:32»; the time is left out where the source gave a day only.
  private var date: String? {
    guard let postedAt = review.review.postedAt else { return review.date }
    let time = Calendar.current.dateComponents([.hour, .minute], from: postedAt)
    // The time on the viewer's own clock (12/24 h from System Settings), the words in
    // the interface language.
    let style: Date.FormatStyle = time.hour == 0 && time.minute == 0
      ? .dateTime.day().month(.wide).year().locale(locale)
      : .dateTime.day().month(.wide).year().hour().minute().locale(locale.systemClock)
    return postedAt.formattedForDisplay(style)
  }
}

/// The author's stars and «9/10» on one line: ten stars sit close together so the score
/// never wraps under them (Sasha, 2026-11-30).
struct ReviewStars: View {
  let score: Double
  let text: String
  let scale: Int
  let font: Font

  var body: some View {
    HStack(spacing: 6) {
      StarRatingRow(value: score, tint: Color.Piratic.text, font: font, count: scale,
                    spacing: scale > 5 ? 0 : 2)
        .accessibilityHidden(true)
      Text(verbatim: "\(text)/\(scale)")
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }
    .font(font)
    .foregroundStyle(Color.Piratic.text)
  }
}

public struct ReviewReplyList: View {
  let replies: [TraktCommentReply]
  @Environment(\.locale) private var locale

  public init(replies: [TraktCommentReply]) {
    self.replies = replies
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      ForEach(replies) { reply in
        VStack(alignment: .leading, spacing: 6) {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let author = reply.author {
              Text(verbatim: author)
                .fontWeight(.medium)
                .foregroundStyle(Color.Piratic.text)
            }
            if let date = reply.postedAt {
              Text(verbatim: date.formattedForDisplay(.dateTime.day().month(.wide).year().locale(locale)))
                .foregroundStyle(.secondary)
            }
          }
          .font(InfoPopupMetrics.captionFont)
          if reply.isSpoiler {
            Text("MediaItem_ReviewReplySpoiler")
              .font(InfoPopupMetrics.bodyFont)
              .foregroundStyle(.secondary)
          } else {
            ReviewReadingText(text: ReviewPresentation.text(reply.text, isMarkdown: true))
              .accessibilityIdentifier("piratic.review.reply.\(reply.id)")
          }
        }
      }
    }
  }
}

private struct ReviewReadingText: View {
  let text: AttributedString

  var body: some View {
    Text(ReviewPresentation.styled(text, linksEnabled: linksEnabled))
      .font(InfoPopupMetrics.bodyFont)
      .foregroundStyle(Color.Piratic.text)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var linksEnabled: Bool {
#if os(tvOS)
    false
#else
    true
#endif
  }
}

private struct ReviewHeading: View {
  let review: ReviewPresentation

  var body: some View {
    if let score = review.score, let text = review.scoreText {
      ReviewStars(score: score, text: text, scale: review.scale,
                  font: review.scale > 5 ? InfoPopupMetrics.captionFont : TypeScale.detailBody)
    } else if review.title != nil || review.tone != nil {
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        if let tone = review.tone {
          Image(tone.asset, bundle: .module)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: iconHeight, height: iconHeight)
            .foregroundStyle(tone.color)
            .accessibilityLabel(Text(verbatim: review.toneTitle ?? ""))
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.bottom] - 1 }
        }
        if let title = review.title {
          Text(verbatim: title)
            .font(TypeScale.detailBody)
            .foregroundStyle(Color.Piratic.text)
        }
      }
    }
  }

  @ScaledMetric(relativeTo: .body) private var iconHeight: CGFloat = {
#if os(tvOS)
    24
#else
    14
#endif
  }()
}

private struct ReviewFooter: View {
  let review: ReviewPresentation
  var showsByline = false
  var sourceURL: URL?

  @Environment(\.locale) private var locale
  @ScaledMetric(relativeTo: .footnote) private var previewMarkHeight: CGFloat = 14
  @ScaledMetric(relativeTo: .body) private var sheetMarkHeight: CGFloat = {
#if os(tvOS)
    36
#else
    22
#endif
  }()

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack {
        attribution.fixedSize()
        Spacer(minLength: 8)
        counters.fixedSize()
      }
      VStack(alignment: .leading, spacing: 6) {
        attribution
        counters.frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
    .font(InfoPopupMetrics.captionFont)
    .foregroundStyle(.secondary)
  }

  private var attribution: some View {
    HStack(spacing: showsByline ? 8 : 6) {
      if let sourceURL {
        Link(destination: sourceURL) { source }
      } else {
        source
      }
      if showsByline, !review.review.author.isEmpty {
        Text(verbatim: "•")
          .accessibilityHidden(true)
        Text(verbatim: review.review.author)
          .fontWeight(.medium)
          .foregroundStyle(Color.Piratic.text)
      }
      if let date {
        Text(verbatim: date)
      }
    }
  }

  private var date: String? {
    guard showsByline, let postedAt = review.review.postedAt else { return review.date }
    return postedAt.formattedForDisplay(.dateTime.day().month(.wide).year().locale(locale))
  }

  @ViewBuilder
  private var source: some View {
    if showsByline {
      HStack(spacing: 8) {
        mark.accessibilityHidden(true)
        Text(verbatim: review.sourceName)
      }
    } else {
      mark.accessibilityLabel(Text(verbatim: review.sourceName))
    }
  }

  private var mark: some View {
    MediaScoreLogo(review.source, height: showsByline ? sheetMarkHeight : previewMarkHeight, style: .color)
  }

  private var counters: some View {
    ReviewCounters(review: review)
  }
}

/// A review's reactions: replies, likes, the signed sum of likes and dislikes.
public struct ReviewCounters: View {
  let review: ReviewPresentation

  public init(review: ReviewPresentation) {
    self.review = review
  }

  public var body: some View {
    HStack(spacing: 10) {
      ForEach(review.counters) { counter in
        HStack(spacing: counter.kind == .votes ? 6 : 4) {
          if let leading = counter.leadingSymbol {
            Image(systemName: leading)
              .imageScale(.large)
          }
          if !counter.value.isEmpty {
            Text(verbatim: counter.value)
              .monospacedDigit()
              .foregroundStyle(counter.tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
          }
          Image(systemName: counter.symbol)
            .imageScale(.large)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: counter.label))
        .accessibilityValue(Text(verbatim: counter.value))
      }
    }
  }
}
