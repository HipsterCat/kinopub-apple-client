//
//  TitleInfoStripFacts.swift
//  Piratic
//
//  Shared title-page upper strip facts — hero and the synopsis modal use the same
//  blocks, genres and capability chips (Sasha, 2026-11-25).
//

import SwiftUI
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// Text blocks and badges for the title info strip / matching modal line.
enum TitleInfoStripFacts {

  /// Kind / years / volume / genres / country — same wording as the hero facts line.
  /// `genreLimit` nil → every useful genre (kino.pub returns a handful; do not truncate
  /// when they fit — Sasha, 2026-11-25).
  static func textBlocks(
    mediaItem: MediaItem,
    metadata: TitleMetadata,
    genreLimit: Int? = nil,
    showsPlace: Bool = true,
    dropsSeriesKind: Bool = false
  ) -> [String] {
    let card = MediaCard(mediaItem)
    let profile = mediaItem.presentation
    let isSeries = mediaItem.isSeries
    var blocks: [String] = []

    let kindKey = profile.kindTitleKey(isSeries: isSeries)
    let dropsKind = kindKey == "Kind_movies_One" || (dropsSeriesKind && isSeries)
    let kind = dropsKind ? nil : kindKey.localized
    let years = isSeries
      ? SeriesFacts.heroYears(mediaItem, metadata, fallbackSpan: card.bannerYearSpan)
      : (mediaItem.year > 0 ? String(mediaItem.year) : nil)
    let statusKey = isSeries ? SeriesFacts.shortStatusKey(mediaItem, metadata) : nil
    let status = statusKey?.localized
    let statusJoins = statusKey != "MediaItem_StatusReturningShort"
    let head = [kind, years, statusJoins ? status : nil].compactMap { $0 }
    if !head.isEmpty { blocks.append(head.joined(separator: " ")) }
    if !statusJoins, let status { blocks.append(status) }

    if isSeries {
      let seasons = mediaItem.seasons ?? []
      let episodes = seasons.reduce(0) { $0 + $1.episodes.count }
      if seasons.count > 1, let text = SeasonCountText(seasons.count)?.formatted() {
        blocks.append(text)
      } else if let text = EpisodesLeftText(episodes)?.formatted() {
        blocks.append(text)
      }
    }

    let restated = kind == nil ? [] : Set(card.genres.filter { profile.kindGenreIDs.contains($0.id) }
      .map { $0.name.value(languageCode: MediaLanguage.current.rawValue) })
    let ask = (genreLimit ?? 24) + restated.count
    var genres = card.usefulGenres(limit: ask,
                                   omittingDocumentary: kind != nil && profile.kind == .documentary)
      .filter { !restated.contains($0) }
    if let genreLimit {
      genres = Array(genres.prefix(genreLimit))
    }
    let place = showsPlace
      ? mediaItem.countryNames.first.flatMap { $0.isEmpty ? nil : $0 }
      : nil
    let placeLeads = profile.kind == .concert
    if placeLeads, let place { blocks.append(place) }
    if let first = genres.first {
      let rest = genres.dropFirst().map { $0.lowercased() }
      blocks.append(([first] + rest).joined(separator: ", "))
    }
    if !placeLeads, let place { blocks.append(place) }
    return blocks
  }

  /// How many useful genres the strip can name (after kind-restated filtering).
  static func usefulGenreCount(mediaItem: MediaItem) -> Int {
    let card = MediaCard(mediaItem)
    let profile = mediaItem.presentation
    let kindKey = profile.kindTitleKey(isSeries: mediaItem.isSeries)
    let dropsKind = kindKey == "Kind_movies_One"
    let kind = dropsKind ? nil : kindKey.localized
    let restated = kind == nil ? [] : Set(card.genres.filter { profile.kindGenreIDs.contains($0.id) }
      .map { $0.name.value(languageCode: MediaLanguage.current.rawValue) })
    return card.usefulGenres(limit: 24 + restated.count,
                             omittingDocumentary: kind != nil && profile.kind == .documentary)
      .filter { !restated.contains($0) }
      .count
  }

  /// Quality marks the playback strip shows (4K / HD / …), when the pref is on.
  static func qualityBadgeAssets(mediaItem: MediaItem) -> [String] {
    guard MediaItemDisplayPreferences.showQualityBadges else { return [] }
    return MediaCapabilityBadges.from(item: mediaItem).detailBadgeAssets
  }
}

/// Drawn age marks for the strip / modal — local then foreign when both apply.
struct TitleInfoStripAgeBadges: View {
  let ratings: [String]

  var body: some View {
    let assets = ratings.compactMap(MediaBadgeImages.ageRatingAssetName)
    let typed = ratings.filter { MediaBadgeImages.ageRatingAssetName($0) == nil }
    if !assets.isEmpty || !typed.isEmpty {
      // Same gap as `MediaCapabilityBadgesView` (package-internal; keep a local copy).
      HStack(spacing: 8) {
        if !assets.isEmpty {
          MediaBadgeImages(assets)
        }
        ForEach(typed, id: \.self) { rating in
          Text(verbatim: rating)
            .lineLimit(1)
        }
      }
    }
  }
}

// MARK: - Content pictograms

/// What a title has a lot of, as the Nordic boards draw it next to the age (Finland's
/// KAVI: violence, sex, fear, drugs, language — Sasha's example, 2026-11-30). Our own SF
/// Symbols, not the boards' artwork. Read from Common Sense's 0…5 (3 and up) and IMDb's
/// Parents Guide 0…3 (Moderate and up); either one is enough. Common Sense folds fear into
/// «Violence & Scariness», so fear comes from IMDb alone.
enum AdvisoryPictogram: String, CaseIterable, Identifiable {
  case violence, sex, fear, drugs, language

  var id: String { rawValue }

  var symbol: String {
    switch self {
    case .violence: "figure.boxing"
    case .sex: "heart.fill"
    case .fear: "eye.trianglebadge.exclamationmark.fill"
    case .drugs: "pills.fill"
    case .language: "exclamationmark.bubble.fill"
    }
  }

  var labelKey: String {
    switch self {
    case .violence: "MediaItem_GuideViolence"
    case .sex: "MediaItem_GuideSex"
    case .fear: "MediaItem_GuideFrightening"
    case .drugs: "MediaItem_GuideSubstances"
    case .language: "MediaItem_GuideLanguage"
    }
  }

  static let commonSenseThreshold = 3.0
  static let parentsGuideThreshold = 2

  static func from(_ metadata: TitleMetadata) -> [AdvisoryPictogram] {
    var found = Set<AdvisoryPictogram>()
    for category in metadata.parentsGuide?.categories ?? [] {
      guard let severity = category.severity, severity >= parentsGuideThreshold else { continue }
      switch category.kind {
      case .violence: found.insert(.violence)
      case .sex: found.insert(.sex)
      case .frightening: found.insert(.fear)
      case .substances: found.insert(.drugs)
      case .language: found.insert(.language)
      }
    }
    for topic in metadata.commonSense?.topics ?? [] where !topic.isPositive && topic.rating >= commonSenseThreshold {
      let label = topic.label.lowercased()
      if label.contains("violence") { found.insert(.violence) }
      if label.contains("sex") { found.insert(.sex) }
      if label.contains("drink") || label.contains("drug") { found.insert(.drugs) }
      if label.contains("language") { found.insert(.language) }
    }
    return allCases.filter(found.contains)
  }
}

/// The pictograms as round plates, the height of the age badge beside them.
struct AdvisoryPictogramsView: View {
  let pictograms: [AdvisoryPictogram]
#if os(tvOS)
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = 34
#else
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = 20
#endif

  var body: some View {
    HStack(spacing: size * 0.25) {
      ForEach(pictograms) { pictogram in
        Image(systemName: pictogram.symbol)
          .font(.system(size: size * 0.52, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: size, height: size)
          .background(Circle().fill(Color.black.opacity(0.55)))
          .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: pictograms.map { $0.labelKey.localized }.joined(separator: ", ")))
  }
}
