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
    dropsSeriesKind: Bool = false,
    years yearsOverride: String? = nil
  ) -> [String] {
    parts(mediaItem: mediaItem, metadata: metadata, showsPlace: showsPlace,
          dropsSeriesKind: dropsSeriesKind, years: yearsOverride)
      .blocks(genreLimit: genreLimit)
  }

  /// The same blocks, and which of them is the genre list — the hero's wide facts line
  /// keeps that one on its row and cuts it with «…» rather than moving it down
  /// (Sasha, 2026-12-09).
  static func textBlocksMarkingGenres(
    mediaItem: MediaItem,
    metadata: TitleMetadata,
    showsPlace: Bool = true,
    dropsSeriesKind: Bool = false,
    years yearsOverride: String? = nil
  ) -> (blocks: [String], genres: String?) {
    let parts = parts(mediaItem: mediaItem, metadata: metadata, showsPlace: showsPlace,
                      dropsSeriesKind: dropsSeriesKind, years: yearsOverride)
    return (parts.blocks(genreLimit: nil), parts.genreBlock(genreLimit: nil))
  }

  /// The same blocks with every genre count from all of them down to none, fullest
  /// first — what the phone's one-line facts try in turn. Worked out once: the card
  /// behind them runs the media merge, and the phone built it again for every count
  /// on every pass of the hero's body (hang report, Sasha, 2026-12-06).
  static func textBlockVariants(
    mediaItem: MediaItem,
    metadata: TitleMetadata,
    showsPlace: Bool = true,
    dropsSeriesKind: Bool = false,
    years yearsOverride: String? = nil
  ) -> [[String]] {
    let parts = parts(mediaItem: mediaItem, metadata: metadata, showsPlace: showsPlace,
                      dropsSeriesKind: dropsSeriesKind, years: yearsOverride)
    return (0...parts.genres.count).reversed().map { parts.blocks(genreLimit: $0) }
  }

  /// Everything but how many genres to name.
  private struct Parts {
    var head: [String]
    var genres: [String]
    var place: String?
    var placeLeads: Bool

    func blocks(genreLimit: Int?) -> [String] {
      var blocks = head
      if placeLeads, let place { blocks.append(place) }
      if let genres = genreBlock(genreLimit: genreLimit) {
        blocks.append(genres)
      }
      if !placeLeads, let place { blocks.append(place) }
      return blocks
    }

    /// «Фантастика, триллер, драма» — the first capitalised, the rest lowercased.
    func genreBlock(genreLimit: Int?) -> String? {
      let genres = genreLimit.map { Array(self.genres.prefix($0)) } ?? self.genres
      guard let first = genres.first else { return nil }
      let rest = genres.dropFirst().map { $0.lowercased() }
      return ([first] + rest).joined(separator: ", ")
    }
  }

  private static func parts(
    mediaItem: MediaItem,
    metadata: TitleMetadata,
    showsPlace: Bool,
    dropsSeriesKind: Bool,
    years yearsOverride: String?
  ) -> Parts {
    let card = MediaCard(mediaItem)
    let profile = mediaItem.presentation
    let isSeries = mediaItem.isEpisodic
    var blocks: [String] = []

    let kindKey = profile.kindTitleKey(isSeries: isSeries)
    let dropsKind = kindKey == "Kind_movies_One" || (dropsSeriesKind && isSeries)
    let kind = dropsKind ? nil : kindKey.localized
    let years = yearsOverride ?? (isSeries
      ? SeriesFacts.heroYears(mediaItem, metadata, fallbackSpan: card.bannerYearSpan)
      : (mediaItem.year > 0 ? String(mediaItem.year) : nil))
    // A title not out yet: its day or «Скоро» stands alone, no «продлён» after it.
    let statusKey = isSeries && yearsOverride == nil ? SeriesFacts.shortStatusKey(mediaItem, metadata) : nil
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
      .map { $0.name.short(languageCode: MediaLanguage.current.rawValue) })
    let genres = card.usefulGenres(limit: 24 + restated.count,
                                   omittingDocumentary: kind != nil && profile.kind == .documentary)
      .filter { !restated.contains($0) }
    let place = showsPlace
      ? mediaItem.countryNames.first.flatMap { $0.isEmpty ? nil : $0 }
      : nil
    return Parts(head: blocks, genres: genres, place: place, placeLeads: profile.kind == .concert)
  }

  /// Quality marks the playback strip shows (4K / HD / …), when the pref is on.
  static func qualityBadgeAssets(mediaItem: MediaItem) -> [String] {
    guard MediaItemDisplayPreferences.showQualityBadges else { return [] }
    return MediaCapabilityBadges.from(item: mediaItem).detailBadgeAssets
  }
}

/// The playback line's facts — runtime, quality, the viewer's sound languages, the
/// voicing, CC, the age rating — worked out once for the hero's line under the synopsis
/// and the Info sheet, so both read «22 мин [HD] 〰 Рус, Eng [MVO] [12+] [TV-PG]» in the
/// same order with the same labels (Sasha, 2026-12-01: the sheet had «12+ TV-PG HD»).
struct TitlePlaybackFacts: Equatable {
  var runtime: String?
  var quality: [String] = []
  var languages: [String] = []
  var voicing: String?
  var captions = false
  /// Certifications, local then foreign; drawn where `badges/` has them, typed otherwise.
  var ratings: [String] = []

  var isEmpty: Bool {
    runtime == nil && quality.isEmpty && languages.isEmpty && voicing == nil && !captions && ratings.isEmpty
  }

  /// The same line with pieces given up, for a row that has to fit one line.
  func trimmed(voicing dropsVoicing: Bool = false, languagesAfterFirst: Bool = false,
               runtime dropsRuntime: Bool = false) -> TitlePlaybackFacts {
    var copy = self
    if dropsVoicing { copy.voicing = nil }
    if languagesAfterFirst { copy.languages = Array(languages.prefix(1)) }
    if dropsRuntime { copy.runtime = nil }
    return copy
  }

  /// `runtime` as the caller reads it (the hero follows the version in focus); `ratings`
  /// empty where the age rating sits in another line.
  @MainActor
  init(mediaItem: MediaItem, metadata: TitleMetadata, runtime: String?, ratings: [String]) {
    let viewer = Self.viewerLanguages
    self.runtime = runtime
    quality = TitleInfoStripFacts.qualityBadgeAssets(mediaItem: mediaItem)
    languages = Self.audioLanguageCodes(mediaItem: mediaItem, metadata: metadata, viewer: viewer)
    voicing = MediaItemDisplayPreferences.showVoicingBadges
      ? Self.preferredVoicingTag(mediaItem: mediaItem, viewer: viewer)
      : nil
    captions = MediaItemDisplayPreferences.showCaptionsBadge
      && Self.hasViewerSubtitles(mediaItem: mediaItem, viewer: viewer)
    self.ratings = ratings
  }

  /// One version's line in «Выберите версию», in the hero's format (Sasha, 2026-12-09):
  /// its own runtime, quality, sound and subtitles, read as if the film had that video
  /// alone. No age marks — they are the film's, already in the hero.
  @MainActor
  init(mediaItem: MediaItem, version: PlaybackVariant, metadata: TitleMetadata) {
    var single = mediaItem
    single.videos = [version.video]
    self.init(mediaItem: single, metadata: metadata,
              runtime: version.duration > 0
                ? RuntimeText(seconds: version.duration).formatted(MediaItemHeroView.runtimeLength)
                : nil,
              ratings: [])
    // The film's own quality is its best version's; a version reads its files. A wide
    // 4K picture is 3840×1600, so the width counts as well as the height.
    let files = version.files
    if MediaItemDisplayPreferences.showQualityBadges, !files.isEmpty {
      let is4K = files.contains { $0.h >= 2160 || $0.w >= 3840 }
      let isHD = files.contains { $0.h >= 720 || $0.w >= 1280 }
      let mark = is4K ? "4K" : isHD ? "HD" : "SD"
      quality = [mark] + quality.filter { $0 != "4K" && $0 != "HD" && $0 != "SD" }
    }
  }

  /// How long what Play offers runs: the episode it opens; for a film `version`, else
  /// the first version not yet watched; the film's own runtime otherwise.
  @MainActor
  static func runtime(mediaItem: MediaItem, version: PlaybackVariant? = nil,
                      length: TextLength = MediaItemHeroView.runtimeLength) -> String? {
    if mediaItem.isEpisodic {
      guard let (_, episode) = mediaItem.primaryEpisode, episode.duration > 0 else { return nil }
      return RuntimeText(seconds: episode.duration).formatted(length)
    }
    let choices = mediaItem.playChoices
    if let version = version ?? choices.first(where: { !$0.isWatched }) ?? choices.first,
       version.duration > 0 {
      return RuntimeText(seconds: version.duration).formatted(length)
    }
    return mediaItem.mediaEntity.runtime.flatMap { RuntimeText(seconds: $0).formatted(length) }
  }

  /// The viewer's languages, as audio and subtitle keys, first-preferred first.
  @MainActor
  private static var viewerLanguages: [String] {
    var seen = Set<String>()
    return mediaItemPreferredLanguages()
      .map(SubtitleTracks.languageKey)
      .filter { seen.insert($0).inserted }
  }

  /// The viewer's languages among the sound tracks, each by the first three letters of
  /// its own name: «Рус», «Eng», «Укр». An original sound kino.pub left without a language
  /// is named by TMDB («Tag») or reads «Ориг», never «Неи» (Sasha, 2026-11-28).
  @MainActor
  private static func audioLanguageCodes(mediaItem: MediaItem, metadata: TitleMetadata,
                                         viewer: [String]) -> [String] {
    let languages = metadata.titleLanguages
    let unnamedWasOriginal = AudioTracks.unnamedIsOriginal(mediaItem.detailAudioTracks)
    let tracks = mediaItem.detailAudioTracks(languages: languages).filter { !$0.isAudioDescription }
    let unnamedIsOriginal = AudioTracks.unnamedIsOriginal(tracks)
    // The viewer's languages, then the original sound's — «Рус, Eng» — and for a title
    // with neither (a concert's one track), whatever language its first track is in.
    let originals = tracks
      .map { (track: $0, key: SubtitleTracks.languageKey($0.lang)) }
      .filter { track, key in
        track.typeId.flatMap(VoiceType.init(rawValue:)) == .original
          || (unnamedIsOriginal && AudioTracks.isUnnamedLanguage(key))
          || (unnamedWasOriginal && key == languages.originalKey)
      }
      .map(\.key)
    var seen = Set<String>()
    var keys = (viewer + originals).filter { key in
      !key.isEmpty && tracks.contains { SubtitleTracks.languageKey($0.lang) == key } && seen.insert(key).inserted
    }
    if keys.isEmpty, let first = tracks.first.map({ SubtitleTracks.languageKey($0.lang) }), !first.isEmpty {
      keys = [first]
    }
    return keys.prefix(MediaItemHeroView.phoneLanguageLimit).compactMap { key -> String? in
      if unnamedIsOriginal && AudioTracks.isUnnamedLanguage(key) {
        return AudioTracks.originalLanguageShortName
      }
      let own = Locale(identifier: key).localizedString(forLanguageCode: key)
        ?? languageName(key, mediaItem: mediaItem, metadata: metadata)
      guard let own, !own.isEmpty else { return nil }
      let short = own.prefix(3)
      return short.prefix(1).uppercased() + short.dropFirst()
    }
  }

  /// kino.pub's short word for the best voicing in the viewer's first language that is
  /// voiced at all: «DUB», «MVO», «VO». Nil for the original sound.
  private static func preferredVoicingTag(mediaItem: MediaItem, viewer: [String]) -> String? {
    let tracks = mediaItem.detailAudioTracks.filter { !$0.isAudioDescription }
    for key in viewer {
      let inLanguage = tracks.filter { SubtitleTracks.languageKey($0.lang) == key }
      guard let best = inLanguage.min(by: { rank($0) < rank($1) }),
            let voice = best.typeId.flatMap(VoiceType.init(rawValue:)) else { continue }
      if voice == .original || voice == .undetermined { continue }
      return voice.shortTitle
    }
    return nil
  }

  /// Subtitles in one of the viewer's languages.
  @MainActor
  private static func hasViewerSubtitles(mediaItem: MediaItem, viewer: [String]) -> Bool {
    let keys = Set(mediaItem.subtitleLanguageGroups(preferredLanguages: mediaItemPreferredLanguages()).map(\.key))
    return viewer.contains(where: keys.contains)
  }

  @MainActor
  private static func languageName(_ key: String, mediaItem: MediaItem, metadata: TitleMetadata) -> String? {
    let groups = mediaItem.audioLanguageGroups(preferredLanguages: mediaItemPreferredLanguages(),
                                               languages: metadata.titleLanguages)
      + mediaItem.subtitleLanguageGroups(preferredLanguages: mediaItemPreferredLanguages())
    guard let name = groups.first(where: { $0.key == key })?.name, !name.isEmpty else { return nil }
    return name.prefix(1).uppercased() + name.dropFirst()
  }

  private static func rank(_ track: AudioTrackInfo) -> Int {
    track.typeId.flatMap(VoiceType.init(rawValue:))?.preferenceRank ?? AudioTracks.kindRankUnknown
  }
}

/// The playback line's pieces, in the one order (`TitlePlaybackFacts`), as separate
/// subviews: the hero lays them in an `HStack`, the Info sheet in a wrapping flow. Each
/// is one line tall — drawn badges are sized to the line — so a row stays level.
struct TitlePlaybackItems: View {
  let facts: TitlePlaybackFacts

  var body: some View {
    if let runtime = facts.runtime {
      Text(verbatim: runtime)
        .lineLimit(1)
    }
    if !facts.quality.isEmpty {
      MediaBadgeImages(facts.quality)
    }
    if !facts.languages.isEmpty {
      // The sound's glyph before its languages, as the player's audio menu has it.
      HStack(spacing: MediaItemHeroView.glyphSpacing) {
        Image(systemName: MediaItemHeroView.voicingSymbol)
        Text(verbatim: facts.languages.joined(separator: ", "))
      }
      .lineLimit(1)
    }
    if facts.voicing != nil || facts.captions || !facts.ratings.isEmpty {
      // The voicing, captions and age marks one run with one gap, the age marks' own:
      // a wider gap before the ages read as a misplaced badge (Sasha, 2026-12-01).
      HStack(spacing: Self.badgeSpacing) {
        if let voicing = facts.voicing {
          VoicingMark(tag: voicing)
        }
        if facts.captions {
          MediaBadgeImages(["CC"])
        }
        let ageAssets = facts.ratings.compactMap(MediaBadgeImages.ageRatingAssetName)
        if !ageAssets.isEmpty {
          MediaBadgeImages(ageAssets)
        }
        ForEach(facts.ratings.filter { MediaBadgeImages.ageRatingAssetName($0) == nil }, id: \.self) { rating in
          PlaybackTag(rating)
        }
      }
    }
  }

  /// `MediaCapabilityBadgesView.spacing` (package-internal): the gap inside a run of marks.
  static let badgeSpacing: CGFloat = 8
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
