//
//  MediaScoresView.swift
//
//

import Foundation
import SwiftUI

/// A rating source's logo. Template for tinted metadata lines; colour assets for
/// the detail score tiles.
public struct MediaScoreLogo: View {

  public enum Source: String, Sendable, Codable {
    case imdb
    case kinopoisk
    case tmdb
    /// Us. A rating source like any other now that the community thumbs feed the
    /// aggregate, so it wears a logo in the same row rather than a thumbs glyph.
    case kinopub
    // Relayed by Trakt (`ExternalRating`): the score cards only. Rotten Tomatoes wears a
    // different mark on each side of its verdict, so each side is its own source here.
    case trakt
    case rottenTomatoesCertified
    case rottenTomatoesFresh
    case rottenTomatoesRotten
    case rottenTomatoesAudienceVerified
    case rottenTomatoesAudienceUpright
    case rottenTomatoesAudienceSpilled
    /// Metacritic's three colours: green, yellow, red.
    case metacriticFavorable
    case metacritic
    case metacriticUnfavorable
    case letterboxd
    case myAnimeList
    /// Douban, through our worker.
    case douban
    /// MyShows.me, series only.
    case myShows
    /// Must (mustapp.com), through our worker: its users' 1…10 rates.
    case must
    /// Yandex search's film card, through our worker: 1…5 stars underneath, shown as Yandex does, on 10.
    case yandex
    /// soap4.me, through our worker: its viewers' 1…10 score. Series only.
    case soap4me
    /// Иви (ivi.ru), through our worker: its viewers' score out of 10.
    case ivi
    /// Okko, through our worker: its viewers' average out of 10.
    case okko
    /// Kinopoisk's world critics (average out of 10) and Russian critics (percent).
    case kinopoiskCritics
    case kinopoiskCriticsRussia
    /// Roger Ebert's stars, through MDBList. A one-colour mark, drawn as a template.
    case rogerEbert
    /// AniList's average score, a percentage. Anime only.
    case aniList
    /// Shikimori's users' own score, out of 10. Anime only.
    case shikimori
    /// AniDB's permanent rating, out of 10. Anime only.
    case aniDB
    /// Crunchyroll's viewers, five stars, through our worker. Series only.
    case crunchyroll
    /// Metacritic's users, out of 10, in Metacritic's three colours like the Metascore.
    case metacriticUserFavorable
    case metacriticUser
    case metacriticUserUnfavorable
    /// film.ru's viewers, out of 10, through our worker.
    case filmRu
    /// AniLibria's viewers, out of 10. Anime only.
    case aniLibria
    /// Simkl's viewers, out of 10, through our worker.
    case simkl

    /// Sasha's full-colour marks for the sources that have no small set.
    fileprivate var extraAssetName: String? {
      switch self {
      case .imdb, .kinopoisk, .tmdb, .kinopub, .kinopoiskCritics, .kinopoiskCriticsRussia: return nil
      case .trakt: return "trakt"
      case .rottenTomatoesCertified: return "rotten_tomatoes_critics_certified_fresh"
      case .rottenTomatoesAudienceVerified: return "rotten_tomatoes_audience_verified_hot"
      case .metacriticFavorable: return "metascore_green"
      case .metacriticUnfavorable: return "metascore_red"
      case .rottenTomatoesFresh: return "rotten_tomatoes_critics_big_color"
      case .rottenTomatoesRotten: return "rotten_tomatoes_critics_rotten_big_color"
      case .rottenTomatoesAudienceUpright: return "rotten_tomatoes_audience_positive_big_color"
      case .rottenTomatoesAudienceSpilled: return "rotten_tomatoes_audience_negative_big_color"
      case .metacritic: return "metascore_yellow"
      case .letterboxd: return "letterboxd"
      case .myAnimeList: return "myanimelist"
      case .douban: return "douban"
      case .myShows: return "myshows_tv"
      case .must: return "must"
      case .yandex: return "yandex"
      case .soap4me: return "soap4me"
      case .ivi: return "ivi"
      case .okko: return "okko"
      case .rogerEbert: return "rogerebert"
      case .aniList: return "anilist"
      case .shikimori: return "shikimori"
      case .aniDB: return "anidb"
      case .crunchyroll: return "crunchyroll"
      case .metacriticUserFavorable: return "metascore_green"
      case .metacriticUser: return "metascore_yellow"
      case .metacriticUserUnfavorable: return "metascore_red"
      case .filmRu: return "filmru"
      case .aniLibria: return "anilibria"
      case .simkl: return "simkl"
      }
    }

    fileprivate var colorAssetName: String {
      if let extraAssetName { return extraAssetName }
      switch self {
      case .imdb: return "imdb_big_color"
      case .kinopoisk, .kinopoiskCritics, .kinopoiskCriticsRussia: return "kinopoisk_big_colorful"
      // The compact «TM DB» mark, a size with IMDb's pill and Kinopoisk's circle under a
      // poster; the stacked «THE MOVIE DB» read as a block twice their size (Sasha, 2026-11-30).
      case .tmdb: return "tmdb_small_color"
      default: return "kinopub_big_color"
      }
    }

    /// Vector marks drawn for small sizes, one per source. Their aspect ratios differ
    /// wildly — the IMDb wordmark is wide, the kino.pub mark is nearly square — which
    /// is the whole reason `.compact` refuses to clamp width.
    fileprivate var compactAssetName: String {
      switch self {
      case .imdb: return "imdb_small_color"
      case .kinopoisk, .kinopoiskCritics, .kinopoiskCriticsRussia: return "kp_small_colorful"
      case .tmdb: return "tmdb_small_color"
      case .kinopub: return "kinopub_small"
      default: return colorAssetName
      }
    }

    /// Colour marks for the synopsis line, exported at 32 pt. Width is the file's.
    ///
    /// Rotten Tomatoes is always the tomato and always the popcorn here: at a line's height
    /// the certified, rotten, spilled and verified marks cannot be told apart (Sasha,
    /// 2026-11-09). The states stay on the big cards.
    fileprivate var lineAssetName: String {
      switch self {
      case .imdb: return "imdb_small_color"
      case .kinopoisk, .kinopoiskCritics, .kinopoiskCriticsRussia: return "kp_small_colorful"
      case .tmdb: return "tmdb_small_color"
      case .kinopub: return "kinopub_small"
      case .rottenTomatoesCertified, .rottenTomatoesFresh, .rottenTomatoesRotten:
        return "rotten_tomatoes_critics_big_color"
      case .rottenTomatoesAudienceVerified, .rottenTomatoesAudienceUpright, .rottenTomatoesAudienceSpilled:
        return "rotten_tomatoes_audience_positive_big_color"
      default: return colorAssetName
      }
    }

    /// The full-colour marks drawn for the score cards (`Media.xcassets/ratings`, Sasha,
    /// 2026-10-11) — vector, so they take the card's mark height.
    fileprivate var cardAssetName: String {
      switch self {
      case .imdb: return "imdb_big_color"
      case .kinopoisk: return "kinopoisk_big_colorful"
      case .tmdb: return "tmdb_big_color"
      case .kinopub: return "kinopub_big_color"
      default: return colorAssetName
      }
    }
  }

  public enum Style: Sendable {
    /// Single-colour glyph that takes the surrounding foreground.
    case template
    /// Full-colour brand mark from the asset catalogue.
    case color
    /// The mark drawn for score chips and mini rating rows.
    case compact
    /// The large full-colour mark of a score card.
    case card
    /// The line under the synopsis. Colour PNGs exported at 32 pt
    /// (`imdb_small_color`, `kp_small_colorful`, `tmdb_small_color`). The
    /// matching `_black` sets are the same drawings, for a later tint.
    case line
  }

  private let source: Source
  private let height: CGFloat
  private let style: Style
  @Environment(\.colorScheme) private var colorScheme

  nonisolated public init(_ source: Source, height: CGFloat, style: Style = .color) {
    self.source = source
    self.height = height
    self.style = style
  }

  /// **Height is fixed, width follows the artwork.** A logo row lines up on the
  /// baseline of the marks, not on a grid of equal squares — boxing every one into
  /// `height × height` letterboxed the wide wordmarks down to nothing.
  public var body: some View {
    let image = Image(assetName, bundle: .module)
      .renderingMode(drawsAsTemplate ? .template : .original)
    if style == .line, source.extraAssetName != nil {
      // The relayed sources have no 32 pt line PNGs: their vector card marks, at the
      // line's height (on iOS / macOS the row sizes them to the score's line height).
#if os(tvOS)
      image
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(height: Self.lineMarkHeight)
#else
      image
        .resizable()
        .aspectRatio(contentMode: .fit)
#endif
    } else if style == .line {
#if os(tvOS)
      // Already 32 pt tall. `fixedSize` keeps each file's width; the row must not
      // stretch them into one box.
      image.fixedSize()
#else
      // Sized by the row: `MediaScoresView` lays it at its score's line height
      // (`MarkFillsLineHeight`). The 32 pt files were drawn for the TV's type.
      image
        .resizable()
        .aspectRatio(contentMode: .fit)
#endif
    } else {
      image
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(height: opticalHeight)
        .fixedSize(horizontal: true, vertical: false)
    }
  }

  /// The 32 pt line PNGs carry some air around the drawing; a bare vector mark at that
  /// height looks a size larger.
  nonisolated private static let lineMarkHeight: CGFloat = 26

  /// TMDB's colour / template SVGs fill their canvas; IMDb and Kinopoisk sit in padded
  /// art of the same nominal height. Shrink TMDB so a TMDB-only caption matches the
  /// IMDb/KP row and does not jump the layout (Sasha, 2026-11-26).
  nonisolated private var opticalHeight: CGFloat {
    source.opticalHeight(for: height, style: style)
  }

  /// kino.pub's small mark is one white shape: drawn as is it vanished on a light page.
  /// As a template it takes the surrounding foreground — black on light, white on dark and
  /// on the hero's scrim (Sasha, 2026-11-28).
  private var drawsAsTemplate: Bool {
    // Roger Ebert's and Shikimori's marks are one black shape: the same treatment (Sasha, 2026-11-29).
    style == .template || assetName == "kinopub_small" || assetName == "rogerebert" || assetName == "shikimori"
  }

  private var assetName: String {
    switch style {
    case .template:
      switch source {
      case .imdb: return "imdb_small_black"
      case .kinopoisk: return "kp_small_black"
      case .tmdb: return "tmdb"
      case .kinopub: return "kinopub_small"
      default: return source.colorAssetName
      }
    case .color: return source.colorAssetName
    case .compact: return source.compactAssetName
    case .card:
      // Dark detail ratings: the white mark reads on the page; colour stays for light.
      if source == .kinopub, colorScheme == .dark { return "kinopub_big_white" }
      return source.cardAssetName
    case .line: return source.lineAssetName
    }
  }
}

public extension MediaScoreLogo.Source {
  /// Optical draw height for a requested frame — TMDB colour/template marks fill their
  /// canvas while IMDb/KP keep padding, so TMDB needs a smaller frame to match
  /// (Sasha, 2026-11-26).
  func opticalHeight(for requested: CGFloat, style: MediaScoreLogo.Style) -> CGFloat {
    switch (self, style) {
    case (.tmdb, .color), (.tmdb, .card), (.tmdb, .template):
      return (requested * 0.85).rounded()
    default:
      return requested
    }
  }
}

#if canImport(UIKit)
import UIKit

public extension MediaScoreLogo.Source {
  /// The mark as a `UIImage`, for the surfaces drawn in UIKit (the TVUIKit cards). The
  /// same artwork `MediaScoreLogo` draws — vector, so it takes any height.
  func uiImage(style: MediaScoreLogo.Style = .color) -> UIImage? {
    let name: String
    switch style {
    case .template:
      switch self {
      case .imdb: name = "IMDb"
      case .kinopoisk: name = "kinopoisk"
      case .tmdb: name = "tmdb"
      case .kinopub: name = "kinopub_small"
      default: name = colorAssetName
      }
    case .color: name = colorAssetName
    case .compact: name = compactAssetName
    case .card: name = cardAssetName
    case .line: name = lineAssetName
    }
    return UIImage(named: name, in: .module, compatibleWith: nil)
  }
}
#endif

/// Rating scores row for the Hero and detail metadata.
/// Renders available sources (IMDb, Kinopoisk, TMDb, KinoPub) ordered by audience turnout,
/// with KinoPub placed last and known scores prioritized over unknown.
public struct MediaScoresView: View {

  private let scores: MediaScores
  public var limit: Int?
  public var showsVotes: Bool
  public var deduplicateAgainstAggregate: Bool
  /// The title page's line: IMDb, Kinopoisk, TMDB, in that order. Cards and banners
  /// keep the ranked lineup.
  public var detailLine: Bool
  /// The Home hero's line: the banner's lineup (`bannerScores` — two at most, a source
  /// with a handful of votes or one swamped by another dropped), in the title page's
  /// line marks.
  public var bannerLine: Bool
  /// Under a poster the line has one width. Dual ratings always share one combined
  /// count (never per-source). A single source may show its own count; if even that
  /// overflows, scores alone. Never truncates with an ellipsis.
  public var collapsesVotesToFit: Bool
  /// When false, keep IMDb → Kinopoisk → TMDB → kino.pub order instead of turnout.
  public var sortByVotes: Bool
  /// Template (faded) marks instead of full-colour brand assets.
  public var fadedIcons: Bool
  /// The title page's line, trimmed to its biggest audiences and the critics
  /// (`compactDetailLine`): nil is the whole line; 0 keeps every major source.
  public var compactLimit: Int?
  /// The phone's title line (`MediaScores.phoneLine`): IMDb first, a scale after a
  /// number that could be read on the wrong one (Sasha, 2026-11-16).
  public var phoneLine: Bool
  /// On the phone's line, the audiences after Letterboxd (Douban, MyShows, Trakt…).
  public var phoneLineOthers: Bool
  /// The viewer's own order of the sources (Settings › Details); nil keeps the line's.
  public var sourceOrder: [MediaScoreLogo.Source]?
  /// The scores wrap onto more lines instead of running off the edge — the Mac hero's
  /// people column, under the cast and the director.
  public var wraps: Bool
  /// On the phone's line, one total of the votes instead of IMDb's and Kinopoisk's own
  /// counts — the fallback when those do not fit.
  public var phoneLineTotalVotes: Bool
  /// On the phone's line, every source with its own count, not only IMDb's and
  /// Kinopoisk's: an episode's TMDB and MyShows (Sasha, 2026-11-30).
  public var phoneLineAllCounts: Bool
  /// Where a `collapsesVotesToFit` line sits in its width: centred under a poster, leading
  /// beside the text of a list row (Sasha, 2026-12-05: «че рейтинги висят»).
  public var fitAlignment: Alignment

  public init(
    _ scores: MediaScores,
    limit: Int? = nil,
    showsVotes: Bool = true,
    deduplicateAgainstAggregate: Bool = false,
    detailLine: Bool = false,
    bannerLine: Bool = false,
    collapsesVotesToFit: Bool = false,
    sortByVotes: Bool = true,
    fadedIcons: Bool = false,
    compactLimit: Int? = nil,
    phoneLine: Bool = false,
    phoneLineOthers: Bool = true,
    phoneLineTotalVotes: Bool = false,
    phoneLineAllCounts: Bool = false,
    sourceOrder: [MediaScoreLogo.Source]? = nil,
    wraps: Bool = false,
    fitAlignment: Alignment = .center
  ) {
    self.scores = scores
    self.fitAlignment = fitAlignment
    self.sourceOrder = sourceOrder
    self.wraps = wraps
    self.phoneLineAllCounts = phoneLineAllCounts
    self.phoneLine = phoneLine
    self.phoneLineOthers = phoneLineOthers
    self.phoneLineTotalVotes = phoneLineTotalVotes
    self.compactLimit = compactLimit
    self.limit = limit
    self.showsVotes = showsVotes
    self.deduplicateAgainstAggregate = deduplicateAgainstAggregate
    self.detailLine = detailLine
    self.bannerLine = bannerLine
    self.collapsesVotesToFit = collapsesVotesToFit
    self.sortByVotes = sortByVotes
    self.fadedIcons = fadedIcons
  }

  /// Convenience for previews / call sites that still pass loose numbers.
  public init(
    imdb: Double?,
    kinopoisk: Double?,
    imdbVotes: Int? = nil,
    kinopoiskVotes: Int? = nil,
    limit: Int? = nil,
    showsVotes: Bool = true,
    deduplicateAgainstAggregate: Bool = false
  ) {
    self.init(MediaScores(
      imdb: imdb,
      imdbVotes: imdbVotes,
      kinopoisk: kinopoisk,
      kinopoiskVotes: kinopoiskVotes
    ), limit: limit, showsVotes: showsVotes, deduplicateAgainstAggregate: deduplicateAgainstAggregate)
  }

  private var items: [MediaScoreItem] {
    guard let sourceOrder else { return lineItems }
    let rank = Dictionary(sourceOrder.enumerated().map { ($0.element, $0.offset) },
                          uniquingKeysWith: { first, _ in first })
    return lineItems.enumerated()
      .sorted { lhs, rhs in
        let l = rank[lhs.element.source] ?? .max, r = rank[rhs.element.source] ?? .max
        return l != r ? l < r : lhs.offset < rhs.offset
      }
      .map(\.element)
  }

  private var lineItems: [MediaScoreItem] {
    if phoneLine {
      return scores.phoneLine(deduplicateAgainstAggregate: deduplicateAgainstAggregate,
                              includesOthers: phoneLineOthers)
    }
    if bannerLine {
      return scores.bannerScores(deduplicateAgainstAggregate: deduplicateAgainstAggregate)
    }
    if detailLine, let compactLimit {
      return scores.compactDetailLine(deduplicateAgainstAggregate: deduplicateAgainstAggregate,
                                      limit: compactLimit > 0 ? compactLimit : nil)
    }
    if detailLine {
      return scores.detailLine(deduplicateAgainstAggregate: deduplicateAgainstAggregate)
    }
    let ranked = scores.heroScores(deduplicateAgainstAggregate: deduplicateAgainstAggregate)
    guard sortByVotes else {
      // Stable source order (IMDb → Kinopoisk → TMDB → kino.pub), still skipping empties.
      let order = ranked.map(\.source)
      return scores.allItems.filter { order.contains($0.source) }
    }
    return ranked
  }

  public var body: some View {
    let slice = limit.map { Array(items.prefix($0)) } ?? items
    // No score survives the line's filters (zeros, a lone «—»): nothing at all, so the
    // line's stack gives it no gap — `hasDisplayableScore` can be true for such a title.
    if slice.isEmpty {
      EmptyView()
    } else if collapsesVotesToFit {
      // Dual ratings always share one combined count — never try per-source first
      // (that path truncated as "(6...." under a poster). `fixedSize` keeps
      // ViewThatFits measuring intrinsic width so nothing ellipsises.
      ViewThatFits(in: .horizontal) {
        if showsVotes {
          if slice.count >= 2 {
            scoresRow(slice, votes: .total).fixedSize(horizontal: true, vertical: false)
          } else {
            scoresRow(slice, votes: .each).fixedSize(horizontal: true, vertical: false)
            scoresRow(slice, votes: .total).fixedSize(horizontal: true, vertical: false)
          }
        }
        scoresRow(slice, votes: .none).fixedSize(horizontal: true, vertical: false)
      }
      .frame(maxWidth: .infinity, alignment: fitAlignment)
    } else {
      scoresRow(slice, votes: showsVotes ? .each : .none)
    }
  }

  private enum VoteStyle {
    case each
    case total
    case none
  }

  /// The row builders are `nonisolated`, and so are the `ForEach` closures they form.
  /// SwiftUI lays this view out on its async render thread when the title page's hero
  /// animates under a system-drawn button style (tvOS `.bordered` / `.borderedProminent`
  /// focus), and `ViewThatFits` builds the `ForEach` rows during that layout. A row
  /// closure formed in a `@MainActor` method carries Swift 6's isolation check and
  /// trapped there (`_swift_task_checkIsolatedSwift` on `com.apple.SwiftUI.AsyncRenderer`,
  /// TVDetailLayoutUITests on #138). They read only this view's value properties.
  @ViewBuilder
  nonisolated private func scoresRow(_ slice: [MediaScoreItem], votes: VoteStyle) -> some View {
    let total = slice.compactMap(\.votes).filter { $0 > 0 }.reduce(0, +)
    if phoneLine {
      phoneRow(slice, votes: votes != .none)
    } else if wraps {
      ScoresWrapLayout(spacing: rowSpacing, lineSpacing: Self.wrapLineSpacing) {
        ForEach(slice) { item in
          score(item: item, showsVotes: votes == .each)
        }
      }
    } else {
    HStack(spacing: rowSpacing) {
      ForEach(slice) { item in
        score(item: item, showsVotes: votes == .each)
      }
      if votes == .total, total > 0 {
        // No parentheses under a poster — they cost width and produced the ellipsis.
        Text(CompactCountFormat.string(total))
          .font(.caption2)
          .fontWeight(.regular)
          .foregroundStyle(Color.Piratic.subtitle)
          .monospacedDigit()
      }
    }
    }
  }

  /// The phone's line. IMDb and Kinopoisk with their own counts, as the Home banner has
  /// them; or, when those do not fit, one count for everyone who voted, after the
  /// audiences' scores (Sasha, 2026-11-16: «сумму хотя бы»).
  nonisolated private func phoneRow(_ slice: [MediaScoreItem], votes: Bool) -> some View {
    let audiences = slice.filter { ($0.votes ?? 0) > 0 }
    let total = audiences.compactMap(\.votes).reduce(0, +)
    let lastAudience = audiences.last?.id
    return HStack(spacing: rowSpacing) {
      ForEach(slice) { item in
        let ownCount = votes && !phoneLineTotalVotes
          && (phoneLineAllCounts || item.source == .imdb || item.source == .kinopoisk)
        score(item: item, showsVotes: ownCount)
        if votes, phoneLineTotalVotes, total > 0, item.id == lastAudience {
          Text(verbatim: "(\(CompactCountFormat.string(total)))")
            .foregroundStyle(Color.Piratic.subtitle)
            .monospacedDigit()
            .padding(.leading, -rowSpacing / 2)
        }
      }
    }
  }

  /// Font and colour come from whatever this is dropped into. Scores read as part of
  /// the metadata line, with primary numbers and secondary vote turnout count. Primary,
  /// not white: over art the caller forces dark, on the system background in the light
  /// appearance white numbers vanished.
  @ViewBuilder
  nonisolated private func score(item: MediaScoreItem, showsVotes: Bool) -> some View {
#if os(tvOS)
    HStack(spacing: Self.markSpacing) {
      scoreContent(item: item, showsVotes: showsVotes)
    }
#else
    if detailLine || bannerLine || phoneLine {
      // The title page's line follows the type: the mark fills the score's line height
      // at any Dynamic Type size (Sasha, 2026-10-29).
      MarkFillsLineHeight(spacing: Self.markSpacing) {
        scoreContent(item: item, showsVotes: showsVotes)
      }
    } else {
      HStack(spacing: Self.markSpacing) {
        scoreContent(item: item, showsVotes: showsVotes)
      }
    }
#endif
  }

  @ViewBuilder
  nonisolated private func scoreContent(item: MediaScoreItem, showsVotes: Bool) -> some View {
    MediaScoreLogo(
      item.source,
      height: usesLineMarks ? Self.lineIconHeight : Self.iconHeight,
      style: logoStyle
    )
    .foregroundStyle(fadedIcons ? Color.Piratic.subtitle : Color.Piratic.text)
    if !item.displayScore.isEmpty {
      Text(item.displayScore)
        .fontDesign(.rounded)
        .fontWeight(.semibold)
        .contentTransition(.numericText(value: item.score ?? 0))
        .foregroundStyle(item.drawsFaint || fadedIcons ? Color.Piratic.subtitle : Color.Piratic.text)
      if phoneLine, let scale = MediaScores.phoneScale(item) {
        Text(verbatim: scale)
          .fontDesign(.rounded)
          .foregroundStyle(Color.Piratic.subtitle)
          .padding(.leading, -Self.markSpacing)
      }
    }
    if showsVotes, let votes = item.votesCompact {
      Text(collapsesVotesToFit ? votes : "(\(votes))")
        .contentTransition(.numericText(value: Double(item.votes ?? 0)))
        .font(.caption2)
        .fontWeight(.regular)
        .foregroundStyle(Color.Piratic.subtitle)
        .monospacedDigit()
    }
  }

  nonisolated private var usesLineMarks: Bool { detailLine || bannerLine || phoneLine }

  nonisolated private var logoStyle: MediaScoreLogo.Style {
    if fadedIcons { return .template }
    return usesLineMarks ? .line : .color
  }

  /// Under-poster row: half the hero/detail group gap (KP-33).
  nonisolated private var rowSpacing: CGFloat {
    collapsesVotesToFit ? Self.captionGroupSpacing : Self.groupSpacing
  }

  nonisolated private static let markSpacing: CGFloat = 3
  nonisolated private static let wrapLineSpacing: CGFloat = 6

  /// The synopsis-line marks. The PNGs are this tall; the view draws them at
  /// their own width.
  nonisolated public static let lineIconHeight: CGFloat = 32

#if os(tvOS)
  nonisolated public static let groupSpacing: CGFloat = 20
  /// Half of `groupSpacing` — score↔score and scores↔count under a poster.
  nonisolated public static let captionGroupSpacing: CGFloat = 10
  nonisolated public static let iconHeight: CGFloat = 16
  nonisolated public static let imdbHeight: CGFloat = 16
  nonisolated public static let kinopoiskHeight: CGFloat = 16
#else
  nonisolated public static let groupSpacing: CGFloat = 12
  nonisolated public static let captionGroupSpacing: CGFloat = 6
  nonisolated public static let iconHeight: CGFloat = 12
  nonisolated public static let imdbHeight: CGFloat = 12
  nonisolated public static let kinopoiskHeight: CGFloat = 12
#endif
}

/// A row whose first subview — a resizable mark — is as tall as the tallest of the rest,
/// its width following the mark's own aspect. Everything is centred on one line.
private struct MarkFillsLineHeight: Layout {
  var spacing: CGFloat

  private func sizes(_ subviews: Subviews) -> [CGSize] {
    guard let mark = subviews.first else { return [] }
    let rest = subviews.dropFirst().map { $0.sizeThatFits(.unspecified) }
    let height = rest.map(\.height).max() ?? 0
    let natural = mark.sizeThatFits(.unspecified)
    let width = natural.height > 0 ? natural.width * height / natural.height : 0
    return [CGSize(width: width, height: height)] + rest
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let all = sizes(subviews)
    let width = all.map(\.width).reduce(0, +) + spacing * CGFloat(max(all.count - 1, 0))
    return CGSize(width: width, height: all.map(\.height).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX
    for (subview, size) in zip(subviews, sizes(subviews)) {
      subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
      x += size.width + spacing
    }
  }
}

#Preview {
  VStack(alignment: .leading, spacing: 16) {
    MediaScoresView(MediaScores(imdb: 8.1, imdbVotes: 486_000, kinopoisk: 8.3, kinopoiskVotes: 92_000))
    MediaScoresView(imdb: 7.4, kinopoisk: 0)
    MediaScoresView(imdb: nil, kinopoisk: 6.2, kinopoiskVotes: 1_200)
  }
  .font(.body)
  .foregroundStyle(Color.Piratic.text)
  .padding()
}

/// Leading-aligned rows that wrap whole scores — mark, number and count never split.
private struct ScoresWrapLayout: Layout {
  var spacing: CGFloat
  var lineSpacing: CGFloat

  private func rows(_ subviews: Subviews, width: CGFloat) -> [[(Int, CGSize)]] {
    var rows: [[(Int, CGSize)]] = [[]]
    var x: CGFloat = 0
    for (index, subview) in subviews.enumerated() {
      let size = subview.sizeThatFits(.unspecified)
      if !rows[rows.count - 1].isEmpty, x + spacing + size.width > width {
        rows.append([])
        x = 0
      }
      x += (rows[rows.count - 1].isEmpty ? 0 : spacing) + size.width
      rows[rows.count - 1].append((index, size))
    }
    return rows
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    let rows = rows(subviews, width: width)
    // Named intermediates: visionOS's type checker timed out on the nested
    // map/reduce/key-path form (Xcode 26.6, "unable to type-check this
    // expression in reasonable time"). Same widths and heights.
    var widest: CGFloat = 0
    var stackedHeight: CGFloat = 0
    for row in rows {
      var contentWidth: CGFloat = 0
      var rowHeight: CGFloat = 0
      for item in row {
        contentWidth += item.1.width
        rowHeight = max(rowHeight, item.1.height)
      }
      let gaps = spacing * CGFloat(max(row.count - 1, 0))
      widest = max(widest, contentWidth + gaps)
      stackedHeight += rowHeight
    }
    let height = stackedHeight + lineSpacing * CGFloat(max(rows.count - 1, 0))
    let fittedWidth = proposal.width.map { min($0, widest) } ?? widest
    return CGSize(width: fittedWidth, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var y = bounds.minY
    for row in rows(subviews, width: bounds.width) {
      var rowHeight: CGFloat = 0
      for item in row {
        rowHeight = max(rowHeight, item.1.height)
      }
      var x = bounds.minX
      for item in row {
        let origin = CGPoint(x: x, y: y + rowHeight / 2)
        subviews[item.0].place(at: origin, anchor: .leading, proposal: ProposedViewSize(item.1))
        x += item.1.width + spacing
      }
      y += rowHeight + lineSpacing
    }
  }
}
