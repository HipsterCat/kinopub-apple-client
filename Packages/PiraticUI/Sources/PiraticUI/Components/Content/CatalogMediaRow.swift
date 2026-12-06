//
//  CatalogMediaRow.swift
//  PiraticUI
//
//  Poster + title + meta table row for Catalog / Search list layout
//  (macOS search list reference: compact poster, title, type · genre · year).
//

import SwiftUI
import KinoPubBackend

/// A full-width list row for a media title: small poster, title, secondary meta.
public struct CatalogMediaRow: View {
  public let card: MediaCard
  /// Invalidate when Appearance › Covers changes — same key `MediaCardView` reads so
  /// list rows follow the poster grid's Russian / English cover pick.
  @AppStorage(CoverArtworkPreferences.languageKey) private var coverLanguage = ""

  public init(card: MediaCard) {
    self.card = card
  }

  public init(item: MediaItem) {
    self.card = MediaCard(item)
  }

  public var body: some View {
    let _ = coverLanguage
    HStack(alignment: hasDetailLines ? .top : .center, spacing: Metrics.spacing) {
      poster
        .frame(width: Metrics.posterWidth, height: Metrics.posterHeight)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.posterCorner, style: .continuous))

      VStack(alignment: .leading, spacing: 4) {
        Text(card.title)
          .font(TypeScale.detailSection)
          .foregroundStyle(Color.Piratic.text)
          .lineLimit(2)
          .multilineTextAlignment(.leading)

        // Year, genre and the scores on one line (Sasha, 2026-12-05: «надо тогда в строке
        // с комедией жанром… и так чтобы не прыгало»). The marks are shorter than the
        // meta type, so the line is the text's height with or without scores; the meta
        // keeps its width and the scores drop votes to fit what is left.
        let meta = metaLine.flatMap { $0.isEmpty ? nil : $0 }
        let showsScores = scores.hasDisplayableScore
        if meta != nil || showsScores {
          HStack(spacing: MediaScoresView.captionGroupSpacing) {
            if let meta {
              Text(meta)
                .lineLimit(1)
                .layoutPriority(1)
            }
            // The same scores the poster caption carries: the list is the dense view,
            // not a poorer one (Sasha, 2026-11-30).
            if showsScores {
              MediaScoresView(
                scores,
                showsVotes: settings.showVoteCount,
                collapsesVotesToFit: true,
                sortByVotes: settings.sortRatingsByVotes,
                fadedIcons: settings.fadedRatingIcons,
                fitAlignment: .leading
              )
            }
          }
          .font(TypeScale.cardMeta)
          .foregroundStyle(Color.Piratic.subtitle)
          .frame(maxWidth: .infinity, alignment: .leading)
        }

        // A filmography row: every part they had, one per line.
        ForEach(creditLines, id: \.self) { line in
          Text(verbatim: "• " + line)
            .font(TypeScale.cardMeta)
            .foregroundStyle(Color.Piratic.subtitle)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
        }

        if let notice = card.unavailableNotice {
          Label(notice, systemImage: "lock.fill")
            .font(TypeScale.cardMeta)
            .foregroundStyle(Color.Piratic.subtitle)
            .lineLimit(1)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, Metrics.verticalPadding)
    .contentShape(Rectangle())
  }

  private var settings: MediaCardDisplaySettings.Snapshot { MediaCardDisplaySettings.shared.snapshot }

  /// Same pick as the grid caption: the chosen source when the aggregate is on, every
  /// score under its own logo when it is off.
  private var scores: MediaScores {
    let base: MediaScores
    if RatingFeature.combinedEnabled {
      let source = MediaCardRatingSource(rawValue: settings.ratingSourceRaw)
        ?? MediaCardDisplayPreferences.defaultRatingSource
      base = card.displayScores(source: source)
    } else {
      base = card.scores
    }
    return base.filteringPosterSources(imdb: settings.showIMDbRating,
                                       kinopoisk: settings.showKinopoiskRating)
  }

  private var creditLines: [String] {
    if !card.creditLines.isEmpty { return card.creditLines }
    if let role = card.creditRole, !role.isEmpty { return [role] }
    return []
  }

  private var hasDetailLines: Bool {
    !creditLines.isEmpty || card.unavailableNotice != nil
  }

  /// Same ladder as the poster grid (`coverURL` → kino.pub), every step of it, decoded at
  /// the row's size: two `CachedRemoteImage`s without a size left rows blank when both
  /// first picks failed, while the grid's loader went on down the ladder.
  private var poster: some View {
    let ladder = card.artworkLadder
    // The cover's colours, once any launch has seen them, instead of the grey plate
    // (the poster grid's plate does the same, `MediaCardView`).
    let colors = ladder.lazy.compactMap { Artwork.colors(for: $0) }.first
    return ZStack {
      if let colors {
        ArtworkColorMesh(colors: colors, brightness: ArtworkColorMesh.placeholderBrightness)
      } else {
        Rectangle().fill(.fill.tertiary)
        Image(systemName: card.isSeries ? "tv" : "film")
          .font(.system(size: 18, weight: .regular))
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
      }
      if !ladder.isEmpty {
        FallbackRemoteImage(
          urls: ladder,
          size: CGSize(width: Metrics.posterWidth, height: Metrics.posterHeight),
          keepsImageWhileReloading: true
        )
      }
    }
  }

  private var metaLine: String? { card.listMetaLine }

  private enum Metrics {
    static let spacing: CGFloat = 14
    static let posterWidth: CGFloat = 52
    static let posterHeight: CGFloat = 78
    static let posterCorner: CGFloat = 8
    static let verticalPadding: CGFloat = 10
  }
}

public extension MediaCard {
  /// "Series · 2024 Drama" — same facts the poster caption already carries. The one
  /// line a title gets beside its poster in a list: the catalogue's list rows, and the
  /// system's (Spotlight, Siri) through `TitleEntity`.
  var listMetaLine: String? {
    var parts: [String] = []
    if isSeries, !captionSaysSeriesKind() {
      parts.append(String(localized: String.LocalizationValue("Kind_series_One")))
    }
    if let caption = catalogCaption() {
      parts.append(caption)
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// Every name the title goes by — the catalogue's and the original — for matching
  /// a typed query (Spotlight finds «Dexter» under «Декстер»).
  var searchNames: [String] {
    var names = [catalogTitle]
    if let originalTitle, !originalTitle.isEmpty, originalTitle != catalogTitle { names.append(originalTitle) }
    // A title card's subtitle is its original name; an episode card's is the episode.
    if video == nil, let subtitle, !subtitle.isEmpty, !names.contains(subtitle) { names.append(subtitle) }
    return names
  }
}

#if DEBUG
#Preview("Catalog list row") {
  VStack(spacing: 0) {
    CatalogMediaRow(card: MediaCard(
      id: 1,
      posterURL: "",
      title: "Insidious: Out of the Further",
      isSeries: false,
      year: 2026
    ))
    Divider()
    CatalogMediaRow(card: MediaCard(
      id: 2,
      posterURL: "",
      title: "The Last Airbender",
      isSeries: true,
      year: 2010
    ))
  }
  .padding(.horizontal)
  .background(Color.Piratic.background)
}
#endif
