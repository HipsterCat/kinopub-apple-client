//
//  MediaItemDisplayPreferences.swift
//  Piratic
//
//  Title-page upper info strip chrome (playback / facts meta line). Settings › Details › Info.
//

import Foundation
import PiraticUI

/// What the title page paints on the upper info strip — quality, voicing, captions, age.
/// Catalog card chrome stays in `MediaCardDisplayPreferences` (Appearance).
enum MediaItemDisplayPreferences {

  static let showAgeRatingBadgeKey = "showAgeRatingBadge"
  static let showForeignAgeRatingKey = "settings.details.infoStrip.showForeignAgeRating"
  static let convertAgeRatingKey = "settings.details.infoStrip.convertAgeRating"
  static let showQualityBadgesKey = "settings.details.infoStrip.showQualityBadges"
  static let showVoicingBadgesKey = "settings.details.infoStrip.showVoicingBadges"
  static let showCaptionsBadgeKey = "settings.details.infoStrip.showCaptionsBadge"

  /// Certification chip(s) on the upper info strip. Default on — off hid R/16+ entirely
  /// (Sasha, 2026-11-25). Still listed in the information table when off.
  static var showAgeRatingBadge: Bool {
    bool(forKey: showAgeRatingBadgeKey, default: true)
  }

  /// Keep the MPA / TV foreign mark (R, PG-13…). With convert on, that is the *second*
  /// chip beside the local age; with convert off it is the only chip for a foreign source.
  static var showForeignAgeRating: Bool {
    bool(forKey: showForeignAgeRatingKey, default: true)
  }

  /// Map MPA / TV Parental Guidelines to a Russian-style age («16+») when we can.
  /// With foreign also on, both chips show (16+ and R).
  static var convertAgeRatingToLocal: Bool {
    bool(forKey: convertAgeRatingKey, default: true)
  }

  /// 4K / HD / SD / 3D on the upper strip.
  static var showQualityBadges: Bool {
    bool(forKey: showQualityBadgesKey, default: true)
  }

  /// DUB / MVO / VO mark beside the languages.
  static var showVoicingBadges: Bool {
    bool(forKey: showVoicingBadgesKey, default: true)
  }

  /// Closed-captions mark when the title has subtitles the viewer reads.
  static var showCaptionsBadge: Bool {
    bool(forKey: showCaptionsBadgeKey, default: true)
  }

  /// Certifications for the upper strip / matching modal, after prefs.
  /// Order: local age first («16+»), then foreign («R») when both apply. Empty → nothing.
  static func ageRatingsForInfoStrip(_ raw: String?) -> [String] {
    guard showAgeRatingBadge else { return [] }
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return []
    }

    if !AgeRatingPresentation.isForeign(raw) {
      return [AgeRatingPresentation.localEquivalent(raw) ?? raw]
    }

    var ratings: [String] = []
    if convertAgeRatingToLocal, let local = AgeRatingPresentation.localEquivalent(raw) {
      ratings.append(local)
    }
    if showForeignAgeRating {
      let already = ratings.contains { AgeRatingPresentation.same($0, raw) }
      if !already { ratings.append(raw) }
    }
    return ratings
  }

  /// First strip rating, for call sites that still take one string.
  static func ageRatingForInfoStrip(_ raw: String?) -> String? {
    ageRatingsForInfoStrip(raw).first
  }

  private static func bool(forKey key: String, default defaultValue: Bool) -> Bool {
    UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue
  }
}

/// Which scores the title page shows, and in what order (Settings › Details › Info,
/// Sasha 2026-12-01: «все, конкретные, сортировка по кол-ву или вручную»). One family is
/// one service: Rotten Tomatoes' verdict marks are one, its Popcornmeter another.
enum TitleScoreFamily: String, CaseIterable, Identifiable {
  case imdb, kinopoisk, tmdb, letterboxd, trakt, rottenTomatoes, popcornmeter, metacritic
  case kinopoiskCritics, rogerEbert, yandex, douban, myShows, must, ivi, okko, soap4me
  case myAnimeList, aniList, shikimori, aniDB, crunchyroll
  case metacriticUser, filmRu, aniLibria, simkl

  var id: String { rawValue }

  var sources: [MediaScoreLogo.Source] {
    switch self {
    case .imdb: return [.imdb]
    case .kinopoisk: return [.kinopoisk]
    case .tmdb: return [.tmdb]
    case .letterboxd: return [.letterboxd]
    case .trakt: return [.trakt]
    case .rottenTomatoes: return [.rottenTomatoesCertified, .rottenTomatoesFresh, .rottenTomatoesRotten]
    case .popcornmeter:
      return [.rottenTomatoesAudienceVerified, .rottenTomatoesAudienceUpright, .rottenTomatoesAudienceSpilled]
    case .metacritic: return [.metacriticFavorable, .metacritic, .metacriticUnfavorable]
    case .kinopoiskCritics: return [.kinopoiskCritics, .kinopoiskCriticsRussia]
    case .rogerEbert: return [.rogerEbert]
    case .yandex: return [.yandex]
    case .douban: return [.douban]
    case .myShows: return [.myShows]
    case .must: return [.must]
    case .ivi: return [.ivi]
    case .okko: return [.okko]
    case .soap4me: return [.soap4me]
    case .myAnimeList: return [.myAnimeList]
    case .aniList: return [.aniList]
    case .shikimori: return [.shikimori]
    case .aniDB: return [.aniDB]
    case .crunchyroll: return [.crunchyroll]
    case .metacriticUser: return [.metacriticUserFavorable, .metacriticUser, .metacriticUserUnfavorable]
    case .filmRu: return [.filmRu]
    case .aniLibria: return [.aniLibria]
    case .simkl: return [.simkl]
    }
  }

  /// The mark drawn beside its name in Settings.
  var mark: MediaScoreLogo.Source { sources.first ?? .imdb }

  /// Settings' name: the service's own, in Russian where it has one.
  var title: String {
    switch self {
    case .imdb: return "IMDb"
    case .kinopoisk: return "ScoreFamily.kinopoisk".localized
    case .tmdb: return "TMDB"
    case .letterboxd: return "Letterboxd"
    case .trakt: return "Trakt"
    case .rottenTomatoes: return "Rotten Tomatoes"
    case .popcornmeter: return "ScoreFamily.popcornmeter".localized
    case .metacritic: return "Metacritic"
    case .kinopoiskCritics: return "ScoreFamily.kinopoiskCritics".localized
    case .rogerEbert: return "Roger Ebert"
    case .yandex: return "ScoreFamily.yandex".localized
    case .douban: return "Douban"
    case .myShows: return "MyShows"
    case .must: return "Must"
    case .ivi: return "ScoreFamily.ivi".localized
    case .okko: return "Okko"
    case .soap4me: return "soap4.me"
    case .myAnimeList: return "MyAnimeList"
    case .aniList: return "AniList"
    case .shikimori: return "ScoreFamily.shikimori".localized
    case .aniDB: return "AniDB"
    case .crunchyroll: return "Crunchyroll"
    case .metacriticUser: return "ScoreFamily.metacriticUser".localized
    case .filmRu: return "Film.ru"
    case .aniLibria: return "AniLibria"
    case .simkl: return "Simkl"
    }
  }

  static func family(of source: MediaScoreLogo.Source) -> TitleScoreFamily? {
    allCases.first { $0.sources.contains(source) }
  }
}

/// The stored choice behind `TitleScoreFamily`. Defaults: every score, by votes — the
/// line as it was.
struct TitleScoresPreference: Equatable {
  static let showsAllKey = "settings.details.scores.showsAll"
  static let hiddenKey = "settings.details.scores.hidden"
  static let ordersManuallyKey = "settings.details.scores.ordersManually"
  static let orderKey = "settings.details.scores.order"

  var showsAll = true
  var hidden: Set<TitleScoreFamily> = []
  var ordersManually = false
  var order: [TitleScoreFamily] = TitleScoreFamily.allCases

  init() {}

  init(showsAll: Bool, hidden: String, ordersManually: Bool, order: String) {
    self.showsAll = showsAll
    self.hidden = Set(Self.families(hidden))
    self.ordersManually = ordersManually
    self.order = Self.completed(Self.families(order))
  }

  static var current: TitleScoresPreference {
    let defaults = UserDefaults.standard
    return TitleScoresPreference(
      showsAll: defaults.object(forKey: showsAllKey) as? Bool ?? true,
      hidden: defaults.string(forKey: hiddenKey) ?? "",
      ordersManually: defaults.object(forKey: ordersManuallyKey) as? Bool ?? false,
      order: defaults.string(forKey: orderKey) ?? "")
  }

  func isShown(_ source: MediaScoreLogo.Source) -> Bool {
    guard !showsAll, let family = TitleScoreFamily.family(of: source) else { return true }
    return !hidden.contains(family)
  }

  /// The sources in the viewer's order, nil while the line keeps its own (by votes).
  var sourceOrder: [MediaScoreLogo.Source]? {
    ordersManually ? order.flatMap(\.sources) : nil
  }

  static func families(_ stored: String) -> [TitleScoreFamily] {
    stored.split(separator: ",").compactMap { TitleScoreFamily(rawValue: String($0)) }
  }

  static func stored(_ families: [TitleScoreFamily]) -> String {
    families.map(\.rawValue).joined(separator: ",")
  }

  /// A stored order plus any family added since, at the end.
  static func completed(_ order: [TitleScoreFamily]) -> [TitleScoreFamily] {
    var seen = Set<TitleScoreFamily>()
    let known = order.filter { seen.insert($0).inserted }
    return known + TitleScoreFamily.allCases.filter { !seen.contains($0) }
  }
}

/// Foreign certification → local age ladder helpers for the info strip.
enum AgeRatingPresentation {
  /// MPA / TV / AU codes — anything that is not already a plain «N+» age.
  static func isForeign(_ rating: String) -> Bool {
    let key = normalize(rating)
    if key.hasSuffix("+"), key.dropLast().allSatisfy(\.isNumber) { return false }
    if key.allSatisfy(\.isNumber) { return false }
    return true
  }

  /// Best-effort map to a Russian-style age. Nil when we have no mapping.
  static func localEquivalent(_ rating: String) -> String? {
    let key = normalize(rating)
    if let direct = localByKey[key] { return direct }
    if key.hasSuffix("+"), key.dropLast().allSatisfy(\.isNumber) {
      return "\(key.dropLast())+"
    }
    if key.allSatisfy(\.isNumber) { return "\(key)+" }
    return nil
  }

  static func same(_ lhs: String, _ rhs: String) -> Bool {
    normalize(lhs) == normalize(rhs)
  }

  private static func normalize(_ rating: String) -> String {
    let bare = rating.split(separator: "/").last.map(String.init) ?? rating
    return bare.uppercased().filter { $0 != " " && $0 != "_" }
  }

  private static let localByKey: [String: String] = [
    // MPA
    "G": "0+", "PG": "6+", "PG-13": "12+", "PG13": "12+",
    "R": "16+", "NC-17": "18+", "NC17": "18+", "X": "18+",
    "NR": "18+", "NOTRATED": "18+", "UNRATED": "18+",
    // US TV
    "TV-Y": "0+", "TVY": "0+",
    "TV-Y7": "6+", "TVY7": "6+",
    "TV-G": "0+", "TVG": "0+",
    "TV-PG": "12+", "TVPG": "12+",
    "TV-14": "16+", "TV14": "16+",
    "TV-MA": "18+", "TVMA": "18+",
    // Australia
    "M": "12+", "MA": "16+", "MA15+": "16+", "MA15": "16+",
  ]
}
