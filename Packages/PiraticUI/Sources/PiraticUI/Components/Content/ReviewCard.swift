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

  struct Counter: Hashable, Sendable, Identifiable {
    enum Kind: Hashable, Sendable {
      case replies, likes, helpful, unhelpful

      var symbol: String {
        switch self {
        case .replies: "text.bubble.fill"
        case .likes, .helpful: "hand.thumbsup.fill"
        case .unhelpful: "hand.thumbsdown.fill"
        }
      }

      func title(locale: Locale) -> String {
        switch self {
        case .replies: String(localized: "MediaItem_ReviewReplies", locale: locale)
        case .likes: String(localized: "MediaItem_ReviewLikes", locale: locale)
        case .helpful: String(localized: "MediaItem_ReviewHelpful", locale: locale)
        case .unhelpful: String(localized: "MediaItem_ReviewUnhelpful", locale: locale)
        }
      }
    }

    var id: Kind { kind }
    let kind: Kind
    let value: String
    let label: String
  }

  public let review: Review
  let title: String?
  let excerpt: AttributedString
  let date: String?
  let tone: Tone?
  let toneTitle: String?
  let score: Double?
  let scoreText: String?
  let source: MediaScoreLogo.Source
  let sourceName: String
  let counters: [Counter]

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
      let stars = (0..<5).map { Image(systemName: StarRatingRow.symbol(at: $0, rating: score)) }
      return Text("\(stars[0])\(stars[1])\(stars[2])\(stars[3])\(stars[4]) \(scoreText)/5")
    }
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
    score = review.authorRating.flatMap { (1...10).contains($0) ? Double($0) / 2 : nil }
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
    // Trakt's, MyShows' and Must's comments count replies and likes, Kinopoisk's reviews votes.
    let counts: [(Counter.Kind, Int)] = review.source == .trakt || review.source == .myShows || review.source == .must
      ? [(.replies, review.replyCount), (.likes, review.helpfulVotes)]
      : [(.unhelpful, review.unhelpfulVotes), (.helpful, review.helpfulVotes)]
    counters = counts.compactMap { kind, count in
      guard count > 0 else { return nil }
      return Counter(kind: kind, value: count.formatted(.number.locale(locale)), label: kind.title(locale: locale))
    }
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
  let action: () -> Void

  @Environment(\.locale) private var locale

  public init(review: Review, width: CGFloat? = BlockMetrics.textCardWidth, height: CGFloat? = nil,
              action: @escaping () -> Void) {
    self.review = review
    self.width = width
    self.height = height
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
        ViewThatFits(in: .vertical) {
          grown(excerpt, font: .title2)
          grown(excerpt, font: .title3)
          FillingText(excerpt, font: TypeScale.detailBody)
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
#endif

// MARK: - Reading

public struct ReviewReadingContent: View {
  let review: ReviewPresentation
  var sourceURL: URL?

  public init(review: ReviewPresentation, sourceURL: URL? = nil) {
    self.review = review
    self.sourceURL = sourceURL
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      ReviewReadingText(text: review.body)
        .accessibilityIdentifier("piratic.review.sheet.body")
      ReviewFooter(review: review, showsByline: true, sourceURL: sourceURL)
    }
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
      HStack(spacing: 6) {
        StarRatingRow(value: score, tint: Color.Piratic.text, font: TypeScale.detailBody)
          .accessibilityHidden(true)
        Text(verbatim: "\(text)/5")
          .monospacedDigit()
      }
      .foregroundStyle(Color.Piratic.text)
      .font(TypeScale.detailBody)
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
    HStack(spacing: 10) {
      ForEach(review.counters) { counter in
        HStack(spacing: 4) {
          Text(verbatim: counter.value)
            .monospacedDigit()
          Image(systemName: counter.kind.symbol)
            .imageScale(.large)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: counter.label))
        .accessibilityValue(Text(verbatim: counter.value))
      }
    }
  }
}
