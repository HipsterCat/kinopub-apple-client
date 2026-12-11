//
//  MediaItemDetailSections.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticMetadata
import PiraticMedia
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Plural forms

/// Which plural form the running locale wants for `count` — **0 = one, 1 = few,
/// 2 = many**. RU/UK/BE and LT have three, English two.
///
/// One implementation, because the season/episode units and the review count were
/// about to hold two copies of the same rule.
func localizedPluralForm(_ count: Int) -> Int {
  let lang = Locale.current.language.languageCode?.identifier ?? "en"
  let mod100 = count % 100
  let mod10 = count % 10
  if ["ru", "uk", "be"].contains(lang) {
    if (11...14).contains(mod100) { return 2 }
    if mod10 == 1 { return 0 }
    if (2...4).contains(mod10) { return 1 }
    return 2
  }
  if lang == "lt" {
    if mod10 == 1 && mod100 != 11 { return 0 }
    if (2...9).contains(mod10) && !(10...19).contains(mod100) { return 1 }
    return 2
  }
  return count == 1 ? 0 : 2
}

/// The videos or versions rail. One item keeps the section name («Видео», «Версии»).
/// More than one puts the number in the title («4 видео», «2 версии», «21 версия»)
/// and does not add a count beside it.
func videosRailHeading(titleKey: String, count: Int) -> String {
  guard count > 1 else { return titleKey.localized }
  let unit: String
  if titleKey == "MediaItem_Videos" {
    unit = "MediaItem_UnitVideo".localized
  } else {
    switch localizedPluralForm(count) {
    case 0: unit = "MediaItem_UnitVersionOne".localized
    case 1: unit = "MediaItem_UnitVersionFew".localized
    default: unit = "MediaItem_UnitVersionMany".localized
    }
  }
  return "\(count.formatted(.number.grouping(.automatic))) \(unit)"
}

/// "53 рецензии" / "53 reviews" — the declined unit, not a capitalised section title
/// glued to a number.
func localizedReviewsUnit(_ count: Int) -> String {
  switch localizedPluralForm(count) {
  case 0: return "MediaItem_UnitReviewOne".localized
  case 1: return "MediaItem_UnitReviewFew".localized
  default: return "MediaItem_UnitReviewMany".localized
  }
}

/// "28 отзывов" / "28 reviews" — what viewers write (Kinopoisk, Trakt, MyShows) are «отзывы»;
/// «рецензии» are the critics' (Sasha, 2026-11-29).
func localizedViewerReviewsUnit(_ count: Int) -> String {
  switch localizedPluralForm(count) {
  case 0: return "MediaItem_UnitUserReviewOne".localized
  case 1: return "MediaItem_UnitUserReviewFew".localized
  default: return "MediaItem_UnitUserReviewMany".localized
  }
}

/// Real, localized warnings a title carries — no invented advisory copy (the mockup
/// this page's badge cards were sketched from writes a sentence per film; kino.pub
/// sends two flags), only what the payload actually says. Shared so the info table and
/// the Parental Advisory card below cannot list these two differently.
/// System preferred languages plus the app's second-subtitle choice — the set the
/// Languages card and the info table's Languages column both keep expanded by
/// default. One function so the two cannot rank a language differently.
func mediaItemPreferredLanguages() -> [String] {
  var languages = Locale.preferredLanguages
  let second = SubtitlePreferences.secondSubtitleLanguage
  if !languages.contains(where: { SubtitleTracks.matches(language: $0, second) }) {
    languages.append(second)
  }
  return languages
}

extension TitleMetadata {
  /// What TMDB knows of the title's languages, for the audio rows: it names the original
  /// sound kino.pub left without a language (`AudioTracks.resolvingUnnamedLanguage`).
  var titleLanguages: TitleLanguages {
    TitleLanguages(original: originalLanguage, spoken: spokenLanguages)
  }
}

func mediaItemAdvisories(_ mediaItem: MediaItem) -> [String] {
  var result: [String] = []
  if mediaItem.advert { result.append("MediaItem_ContainsAds".localized) }
  if mediaItem.poorQuality { result.append("MediaItem_PoorQuality".localized) }
  return result
}

/// How many times a title was watched on kino.pub, short enough for a score's line:
/// 999 · 9,999 · 99,999 · 100k · 100.5k · 1.56M. Up to 99,999 the count is printed
/// whole; past that, always Latin `k` / `M` (never locale `тыс.` / `млн`), rounded.
func formattedViewCount(_ views: Int) -> String {
  CompactCountFormat.views(views)
}

/// The title's page on the kino.pub website (its `kino.watch` mirror, as the Debug sheet's
/// source chip has always opened).
func kinopubWebURL(_ mediaItem: MediaItem) -> URL? {
  kinopubWebURL(itemID: mediaItem.id)
}

/// The same page by the title's kino.pub id; nil for a stand-in id (a TMDB-only title).
func kinopubWebURL(itemID: Int) -> URL? {
  guard itemID > 0 else { return nil }
  return URL(string: "https://kino.watch/item/view/\(itemID)")
}

// MARK: - Ratings

extension MediaScores {
  /// Every input a **detail page** has: kino.pub's own payload (IMDb, Kinopoisk),
  /// TMDB's audience score from enrichment, and the community thumbs from the vote
  /// endpoint. Cards elsewhere only ever have the first two — see `MediaScores`.
  static func detail(_ item: MediaItem,
                     metadata: TitleMetadata,
                     likeCount: Int,
                     dislikeCount: Int) -> MediaScores {
    MediaScores(item)
      .preferringIMDb(metadata.relayedIMDbRating, votes: metadata.relayedIMDbVotes)
      .preferringKinopoisk(metadata.relayedKinopoiskRating, votes: metadata.relayedKinopoiskVotes)
      .adding(tmdb: metadata.tmdbRating,
              tmdbVotes: metadata.tmdbVotes,
              kinopubLikes: likeCount,
              kinopubDislikes: dislikeCount)
  }
}

/// What counts as a rating source, in one place: the tvOS tile row and the
/// pointer-platform ratings card are two renderings of the same list, and "a source
/// earns a tile" is a rule neither of them gets to hold privately.
/// Box office in dollars, whole, in the viewer's number format.
enum MediaItemBoxOffice {
  static func text(_ dollars: Int) -> String {
    text(BoxOffice.Money(dollars))
  }

  static func text(_ money: BoxOffice.Money) -> String {
    money.amount.formatted(.currency(code: money.currency).precision(.fractionLength(0)))
  }

  /// «2,9 млрд $»: the card's fallback when the whole number does not fit its row.
  static func compact(_ money: BoxOffice.Money) -> String {
    money.amount.formatted(.currency(code: money.currency).notation(.compactName)
      .precision(.significantDigits(1...3)))
  }

  /// «34%».
  static func percent(_ share: Double) -> String {
    share.formatted(.percent.precision(.fractionLength(0)))
  }

  /// «×3,3», «×12», «×0,4».
  static func multiple(_ value: Double) -> String {
    "×" + value.formatted(.number.precision(.fractionLength(value >= 10 ? 0 : 1)))
  }

  /// Where the arc's dot sits: ×1 (the budget back) a fifth of the way, ×2.5 — about where a
  /// film pays off once the cinemas' half is taken — the middle, ×5 and more the top. The
  /// colour follows the ratings arcs' red → green.
  static func gaugeScore(_ multiple: Double) -> Int {
    Int(min(max(multiple / 5, 0), 1) * 100)
  }

  static func sourceName(_ id: String) -> String {
    switch id {
    case "imdb": "IMDb"
    case "boxofficemojo": "Box Office Mojo"
    case "kinopoisk": "Кинопоиск"
    case "tmdb": "TMDB"
    case "omdb": "OMDb"
    case "wikidata": "Wikidata"
    default: id
    }
  }
}

enum RatingSources {

  struct Score: Identifiable {
    let id: String
    let logo: MediaScoreLogo.Source
    /// Nil when the source has voters but has not published a score yet — Kinopoisk
    /// counts votes long before it prints a number.
    let value: Double?
    let votes: Int?
    /// What the tile prints. Not derived from `value` in the view: TMDB and kino.pub
    /// are a percentage to read and a 0…10 number to average.
    let display: String
    /// Turnout beside the score, short enough to sit in a chip: `1.4k`, `24.5k`.
    var votesCompact: String? {
      guard let votes, votes > 0 else { return nil }
      return CompactCountFormat.string(votes)
    }
    /// The same count in full, for a row that has the width for it.
    var votesGrouped: String? {
      guard let votes, votes > 0 else { return nil }
      return votes.formatted(.number.grouping(.automatic))
    }
    /// The source's own page. Nil on tvOS — there is no browser to hand it to — and
    /// nil for any source we hold no id for.
    let url: URL?
    /// Under a score with no vote count (Rotten Tomatoes, Metacritic): what it is —
    /// «Критики RT», «Зрители RT», «Metacritic». Fixed: a label that changed under the
    /// pointer moved the row (Sasha, 2026-11-09).
    var label: String?
    /// Written reviews beside the votes, where the site counts them apart (Letterboxd).
    var reviews: Int?
    /// The source is known — an id, or kino.pub itself — and nobody has rated it yet.
    /// The card is the mark and «No ratings», so a vote still has somewhere to land.
    var isPlaceholder = false

    /// A number from five voters or fewer (TMDB, kino.pub), or a "?" where the
    /// source has not published a score. The mark stays; the number goes secondary.
    var drawsFaint: Bool {
      if value == nil { return true }
      switch logo {
      case .tmdb, .kinopub, .trakt, .letterboxd, .myAnimeList, .douban, .myShows, .must, .yandex, .soap4me, .ivi, .aniList, .shikimori, .aniDB,
           .crunchyroll, .metacriticUserFavorable, .metacriticUser, .metacriticUserUnfavorable, .filmRu, .aniLibria, .simkl:
        return (votes ?? 0) <= MediaScoreItem.faintVoteCeiling
      default:
        return false
      }
    }
  }

  /// Every source that has something to say about this title, **ordered by vote count,
  /// biggest audience first.** The order used to be the order the cases were written
  /// in, which put a source with 300 voters ahead of one with 300 000 on every title.
  ///
  /// The sources the page shows. kino.pub is among them and is not weighed: a thumb
  /// cannot be changed, so it is not a rating. It sorts last.
  /// A source's name for people: the settings' name for its family («Кинопоиск»,
  /// «Rotten Tomatoes»), else `fallback` localized («KinoPub» → «Кинопаб»).
  static func serviceName(_ logo: MediaScoreLogo.Source, fallback: String) -> String {
    TitleScoreFamily.family(of: logo)?.title ?? fallback.localized
  }

  static func scores(for mediaItem: MediaItem,
                     metadata: TitleMetadata = TitleMetadata(),
                     likeCount: Int = 0,
                     dislikeCount: Int = 0) -> [Score] {
    let bundle = MediaScores.detail(mediaItem,
                                    metadata: metadata,
                                    likeCount: likeCount,
                                    dislikeCount: dislikeCount)
    let own: [Score?] = [
      score(id: "IMDb",
            logo: .imdb,
            value: bundle.imdbScore,
            votes: bundle.imdbVotes,
            url: imdbURL(mediaItem, metadata: metadata),
            known: (mediaItem.imdb ?? 0) > 0 || metadata.linkedIMDb != nil),
      score(id: "Кинопоиск",
            logo: .kinopoisk,
            value: bundle.kinopoiskScore,
            votes: bundle.kinopoiskVotes,
            url: kinopoiskURL(mediaItem, metadata: metadata),
            known: (mediaItem.kinopoisk ?? 0) > 0 || (metadata.kinopoiskID ?? 0) > 0),
      score(id: "TMDB",
            logo: .tmdb,
            value: bundle.tmdbScore,
            votes: bundle.tmdbVotes,
            url: tmdbURL(mediaItem, metadata: metadata),
            known: (metadata.tmdbId ?? 0) > 0),
      // Printed as the share that liked it. Not averaged: a thumb cannot be changed.
      // Always present: the title is on kino.pub, and the card is how you vote
      // before anyone else has.
      score(id: "KinoPub",
            logo: .kinopub,
            value: bundle.kinopubScore,
            votes: bundle.kinopubVotes,
            url: kinopubURL(mediaItem),
            // Not a title kino.pub does not have: nobody can vote there (Sasha, 2026-11-30).
            known: ExternalTitle(itemID: mediaItem.id) == nil)
    ]
    // Ties keep the written order — the sources without a vote count (Metacritic, then
    // Rotten Tomatoes' critics and audience) stay side by side (Sasha, 2026-11-09).
    return (own.compactMap { $0 } + relayed(metadata.externalRatings))
      .enumerated()
      .sorted { lhs, rhs in
        if lhs.element.logo == .kinopub { return false }
        if rhs.element.logo == .kinopub { return true }
        // «Оценок нет» goes after every source that has a score, even one with no vote
        // count: a score we cannot weigh still says more than none (Sasha, 2026-11-09).
        if lhs.element.isPlaceholder != rhs.element.isPlaceholder { return rhs.element.isPlaceholder }
        let l = lhs.element.votes ?? 0, r = rhs.element.votes ?? 0
        return l != r ? l > r : lhs.offset < rhs.offset
      }
      .map(\.element)
  }

  /// What Trakt relays — its own score, Rotten Tomatoes, Metacritic, Letterboxd,
  /// MyAnimeList. Only published scores: Trakt drops the empty ones before they get here,
  /// so these never stand as placeholders.
  private static func relayed(_ all: [ExternalRating]) -> [Score] {
    // Kinopoisk's world critics are Rotten Tomatoes' critics copied, sometimes behind (Sasha,
    // 2026-11-29): with Rotten Tomatoes' own score they are not a second source.
    let hasTomatometer = all.contains { $0.kind == .rottenTomatoes }
    let ratings = hasTomatometer ? all.filter { $0.kind != .kinopoiskCritics } : all
    let order: [ExternalRating.Kind] = [.trakt, .douban, .metacritic, .rottenTomatoes, .rottenTomatoesAudience,
                                        .letterboxd, .metacriticUser, .myAnimeList, .aniList, .shikimori, .aniDB, .crunchyroll, .aniLibria, .filmRu, .simkl, .myShows, .must, .yandex, .soap4me, .ivi, .okko, .kinopoiskCritics, .kinopoiskCriticsRussia,
                                        .rogerEbert]
    let sorted = ratings.sorted {
      (order.firstIndex(of: $0.kind) ?? order.count) < (order.firstIndex(of: $1.kind) ?? order.count)
    }
    return sorted.compactMap { rating in
      let logo: MediaScoreLogo.Source
      let name: String
      var label: String?
      // The marks' states by the number alone — a guess until we see what Trakt's
      // `state` really carries (Sasha, 2026-11-09): Rotten Tomatoes ≥ 90 certified /
      // verified, ≥ 40 fresh / upright, below that rotten / spilled; Metascore above 60
      // green, above 30 yellow, else red.
      switch rating.kind {
      case .trakt:
        logo = .trakt; name = "Trakt"
      case .rottenTomatoes:
        logo = rating.value >= 90 ? .rottenTomatoesCertified
          : rating.value >= 40 ? .rottenTomatoesFresh : .rottenTomatoesRotten
        name = "Tomatometer"
        label = "MediaItem_RatingCritics".localized
      case .rottenTomatoesAudience:
        logo = rating.value >= 90 ? .rottenTomatoesAudienceVerified
          : rating.value >= 40 ? .rottenTomatoesAudienceUpright : .rottenTomatoesAudienceSpilled
        name = "Popcornmeter"
        label = "MediaItem_RatingAudience".localized
      case .metacritic:
        // No Metascore yet («tbd»): the plain mark, «?» and its reviews.
        logo = rating.value <= 0 ? .metacritic
          : rating.value > 60 ? .metacriticFavorable : rating.value > 30 ? .metacritic : .metacriticUnfavorable
        name = "Metacritic"
        label = "Metacritic"
      case .letterboxd:
        logo = .letterboxd; name = "Letterboxd"
      case .myAnimeList:
        logo = .myAnimeList; name = "MyAnimeList"
      case .aniList:
        logo = .aniList; name = "AniList"
      case .shikimori:
        logo = .shikimori; name = "Shikimori"
      case .aniDB:
        logo = .aniDB; name = "AniDB"
      case .crunchyroll:
        logo = .crunchyroll; name = "Crunchyroll"
      case .metacriticUser:
        // Metacritic's own user-score colours: 7.5 and up green, 5 and up yellow.
        logo = rating.value >= 7.5 ? .metacriticUserFavorable
          : rating.value >= 5 ? .metacriticUser : .metacriticUserUnfavorable
        name = "MediaItem_RatingMetacriticUsers".localized
      case .filmRu:
        logo = .filmRu; name = "Film.ru"
      case .aniLibria:
        logo = .aniLibria; name = "AniLibria"
      case .simkl:
        logo = .simkl; name = "Simkl"
      case .douban:
        logo = .douban; name = "Douban"
      case .myShows:
        logo = .myShows; name = "MyShows"
      case .must:
        logo = .must; name = "Must"
      case .yandex:
        logo = .yandex; name = "MediaItem_ReviewSourceYandex".localized
      case .soap4me:
        logo = .soap4me; name = "soap4.me"
      case .ivi:
        logo = .ivi; name = "Иви"
      case .okko:
        logo = .okko; name = "Okko"
      case .kinopoiskCritics:
        logo = .kinopoiskCritics; name = "MediaItem_RatingKinopoiskCritics".localized
        label = name
      case .kinopoiskCriticsRussia:
        logo = .kinopoiskCriticsRussia; name = "MediaItem_RatingKinopoiskCriticsRussia".localized
        label = name
      case .rogerEbert:
        logo = .rogerEbert; name = "Roger Ebert"
        label = name
      }
      var tile = score(id: name, logo: logo, value: rating.score10, votes: rating.votes,
                       url: relayedURL(rating), known: false)
      tile?.label = label
      tile?.reviews = rating.reviews
      return tile
    }
  }

  /// Scores for the row of sites: the critics' card keeps Roger Ebert and Kinopoisk's critics
  /// (Sasha, 2026-11-29, 2026-12-01).
  static func belongsInStrip(_ score: Score) -> Bool {
    ![.rogerEbert, .kinopoiskCritics, .kinopoiskCriticsRussia].contains(score.logo)
  }

  /// The same relayed scores for the synopsis line: mark (with its state) and number.
  static func lineExtras(_ metadata: TitleMetadata) -> [MediaScores.Extra] {
    // Kinopoisk's critics stay on the cards: a second and third Kinopoisk mark on the
    // synopsis line would read as Kinopoisk's own score.
    // Metacritic's users too: their mark is the Metascore's, and two of it read as one score twice.
    relayed(metadata.externalRatings.filter { ![.kinopoiskCritics, .kinopoiskCriticsRussia, .rogerEbert, .metacriticUser].contains($0.kind) })
      .compactMap { score in
        score.value.map { MediaScores.Extra(source: score.logo, score: $0, votes: score.votes) }
      }
  }

#if os(tvOS)
  private static func relayedURL(_ rating: ExternalRating) -> URL? { nil }
#else
  private static func relayedURL(_ rating: ExternalRating) -> URL? { rating.url }
#endif

  /// A source earns a tile once it has a score, voters, or a page we already know.
  /// Votes without a score is Kinopoisk's "недостаточно оценок" state — a "?" and how
  /// many voted. A known page with neither is an empty card, so the row does not gain
  /// a plaque when the number arrives. kino.pub's 0% is a score.
  private static func score(id: String,
                            logo: MediaScoreLogo.Source,
                            value: Double?,
                            votes: Int?,
                            url: URL?,
                            known: Bool,
                            display: String? = nil) -> Score? {
    // 0% is a score for kino.pub: nobody liked it. Every other source's 0 means
    // "not rated".
    let isRated = logo == .kinopub ? value != nil : (value ?? 0) > 0
    let hasVoters = (votes ?? 0) > 0
    guard isRated || hasVoters || known else { return nil }
    if !isRated && !hasVoters {
      var placeholder = Score(id: id, logo: logo, value: nil, votes: nil, display: "", url: url)
      placeholder.isPlaceholder = true
      return placeholder
    }
    let printed = display ?? value.map { logo.formattedScore($0) } ?? "?"
    return Score(id: id,
                 logo: logo,
                 value: isRated ? value : nil,
                 votes: votes,
                 display: isRated ? printed : "?",
                 url: url)
  }

#if os(tvOS)
  private static func imdbURL(_ mediaItem: MediaItem, metadata: TitleMetadata) -> URL? { nil }
  private static func kinopoiskURL(_ mediaItem: MediaItem, metadata: TitleMetadata) -> URL? { nil }
  private static func tmdbURL(_ mediaItem: MediaItem, metadata: TitleMetadata) -> URL? { nil }
  private static func kinopubURL(_ mediaItem: MediaItem) -> URL? { nil }
#else
  private static func kinopubURL(_ mediaItem: MediaItem) -> URL? { kinopubWebURL(mediaItem) }

  private static func imdbURL(_ mediaItem: MediaItem, metadata: TitleMetadata) -> URL? {
    guard let id = mediaItem.imdb, id > 0 else {
      return metadata.linkedIMDb.flatMap { URL(string: "https://www.imdb.com/title/\($0)/") }
    }
    return URL(string: "https://www.imdb.com/title/tt\(String(format: "%07d", id))/")
  }

  /// kino.pub's Kinopoisk id, else the one the worker found (a title kino.pub does not have).
  private static func kinopoiskURL(_ mediaItem: MediaItem, metadata: TitleMetadata) -> URL? {
    guard let id = (mediaItem.kinopoisk ?? 0) > 0 ? mediaItem.kinopoisk : metadata.kinopoiskID, id > 0 else { return nil }
    let kind = mediaItem.isSeries ? "series" : "film"
    return URL(string: "https://www.kinopoisk.ru/\(kind)/\(id)/")
  }

  private static func tmdbURL(_ mediaItem: MediaItem, metadata: TitleMetadata) -> URL? {
    guard let id = metadata.tmdbId, id > 0 else { return nil }
    let kind = mediaItem.isSeries ? "tv" : "movie"
    return URL(string: "https://www.themoviedb.org/\(kind)/\(id)")
  }
#endif
}

// MARK: - Viewers and critics

/// The two cards that lead Ratings and Reviews (Sasha, 2026-11-09): the audiences' scores and
/// the critics', each with a score out of 100 of its own. **Not the combined rating**: that
/// switch decides the poster plaque and the hero pill; these cards always summarise.
extension RatingSources {

  struct Summaries {
    var viewers: ScoreSummary?
    var critics: ScoreSummary?
    /// Every vote behind the viewers' card plus every review: the count beside the
    /// section's title.
    var total: Int
  }

  /// Rotten Tomatoes' critics, Metacritic and Kinopoisk's world and Russian critics: the
  /// critics' card. Every other source is an audience, Rotten Tomatoes' own audience included.
  static func isCritic(_ logo: MediaScoreLogo.Source) -> Bool {
    switch logo {
    case .rottenTomatoesCertified, .rottenTomatoesFresh, .rottenTomatoesRotten,
         .metacriticFavorable, .metacritic, .metacriticUnfavorable,
         .kinopoiskCritics, .kinopoiskCriticsRussia, .rogerEbert:
      return true
    default:
      return false
    }
  }

  /// What the number is out of, when it is not a percentage.
  static func scale(of logo: MediaScoreLogo.Source) -> String? {
    switch logo {
    case .imdb, .kinopoisk, .myAnimeList, .douban, .must, .soap4me, .ivi, .okko, .kinopoiskCritics, .shikimori, .aniDB,
         .yandex, .metacriticUserFavorable, .metacriticUser, .metacriticUserUnfavorable, .filmRu, .aniLibria, .simkl: return "/ 10"
    case .letterboxd, .myShows, .crunchyroll: return "/ 5"
    case .rogerEbert: return "/ 4"
    case .metacritic, .metacriticFavorable, .metacriticUnfavorable: return "/ 100"
    default: return nil
    }
  }

  /// Both cards. `rowLimit` folds a long list's tail into one row of marks (the rail); nil
  /// lists every source (the page).
  static func summaries(for mediaItem: MediaItem,
                        metadata: TitleMetadata,
                        likeCount: Int = 0,
                        dislikeCount: Int = 0,
                        rowLimit: Int? = ScoreSummary.rowLimit) -> Summaries {
    let all = scores(for: mediaItem, metadata: metadata, likeCount: likeCount, dislikeCount: dislikeCount)
      .filter { !$0.isPlaceholder }
    let audience = all.filter { !isCritic($0.logo) }
    // Metacritic's «tbd» reviews count too (its tones are in `criticTones`); only the score
    // leaves it out.
    let critics = all.filter { isCritic($0.logo) && ($0.value != nil || ($0.logo == .metacritic && ($0.votes ?? 0) > 0)) }
    let tally = ReviewTally(metadata: metadata)

    let viewers = viewersSummary(audience, tally: tally, rowLimit: rowLimit)
    let critic = criticsSummary(critics, tones: criticTones(metadata), rowLimit: rowLimit)
    // No viewers card → those votes are not a section count (KinoPub lives on its own tile).
    let votes = viewers == nil ? 0 : audience.reduce(0) { $0 + ($1.votes ?? 0) }
    let criticReviews = critics.reduce(0) { $0 + ($1.votes ?? 0) }
    return Summaries(viewers: viewers, critics: critic, total: votes + tally.total + criticReviews)
  }

  /// How heavily a source counts towards its card's score: the order of magnitude of its
  /// turnout, so 90 000 IMDb votes outweigh 600 on TMDB without drowning them, and a score
  /// with no count (Rotten Tomatoes' audience) still counts once.
  private static func weight(_ score: Score) -> Double {
    guard let votes = score.votes, votes > 0 else { return 1 }
    return log10(Double(votes) + 10)
  }

  private static func weightedMean(_ scores: [Score]) -> Double? {
    let rated = scores.filter { $0.value != nil }
    let total = rated.reduce(0) { $0 + weight($1) }
    guard total > 0 else { return nil }
    return rated.reduce(0) { $0 + ($1.value ?? 0) * weight($1) } / total
  }

  /// The viewers' card: their scores, and how many reviews viewers wrote on Kinopoisk and
  /// Trakt (Sasha, 2026-11-29: those are users, not critics). No tones here: positive, neutral
  /// and negative belong to the critics (Sasha, 2026-11-29).
  private static func viewersSummary(_ audience: [Score], tally: ReviewTally, rowLimit: Int?) -> ScoreSummary? {
    // KinoPub alone is not a viewers' card — its thumbs already have a tile. Any other
    // audience source, or reviews, keeps the card (Sasha, 2026-11-15).
    if audience.allSatisfy({ $0.logo == .kinopub }) && tally.total == 0 { return nil }
    // kino.pub's thumbs are listed, not averaged: a thumb is not a score (`scores(for:)`).
    let mean = weightedMean(audience.filter { $0.logo != .kinopub })
    let votes = audience.reduce(0) { $0 + ($1.votes ?? 0) }
    let peak = audience.compactMap(\.votes).max() ?? 0
    let lines = [votes > 0 ? votesLine(votes) : nil,
                 tally.total > 0 ? viewerReviewsLine(tally.total) : nil].compactMap { $0 }
    return ScoreSummary(kind: .viewers,
                        title: "MediaItem_SummaryViewers".localized,
                        subtitle: lines.isEmpty ? nil : lines.joined(separator: " · "),
                        score: mean.map { Int(($0 * 10).rounded()) },
                        rows: rows(audience, peak: peak, rowLimit: rowLimit))
  }

  /// The critics' card: Rotten Tomatoes' and Metacritic's critics alone, with how many
  /// reviews stand behind them (Sasha, 2026-11-29).
  /// Rotten Tomatoes' fresh and rotten and Metacritic's positive, mixed and negative reviews,
  /// added up: how the critics' reviews were meant (Sasha, 2026-11-29).
  static func criticTones(_ metadata: TitleMetadata) -> [ScoreSummary.Tone] {
    let counted = metadata.externalRatings
      .filter { $0.kind == .rottenTomatoes || $0.kind == .metacritic }
      .compactMap(\.tones)
    return ReviewTally.tones(positive: counted.reduce(0) { $0 + $1.positive },
                             neutral: counted.reduce(0) { $0 + $1.mixed },
                             negative: counted.reduce(0) { $0 + $1.negative })
  }

  private static func criticsSummary(_ critics: [Score], tones: [ScoreSummary.Tone],
                                     rowLimit: Int?) -> ScoreSummary? {
    guard !critics.isEmpty else { return nil }
    let parts = critics.compactMap { $0.value.map { $0 * 10 } }
    let score = parts.isEmpty ? nil : Int((parts.reduce(0, +) / Double(parts.count)).rounded())
    let reviews = critics.reduce(0) { $0 + ($1.votes ?? 0) }
    // Each source's reviews against the largest, the viewers' bars (Sasha, 2026-11-29).
    let peak = critics.compactMap(\.votes).max() ?? 0
    return ScoreSummary(kind: .critics,
                        title: "MediaItem_SummaryCritics".localized,
                        subtitle: reviews > 0 ? reviewsLine(reviews) : nil,
                        score: score,
                        rows: rows(critics, peak: peak, rowLimit: rowLimit),
                        tones: tones)
  }

  private static func reviewsLine(_ count: Int) -> String {
    "\(count.formatted(.number.grouping(.automatic))) \(localizedReviewsUnit(count))"
  }

  private static func viewerReviewsLine(_ count: Int) -> String {
    "\(count.formatted(.number.grouping(.automatic))) \(localizedViewerReviewsUnit(count))"
  }

  private static func votesLine(_ votes: Int) -> String {
    "\(votes.formatted(.number.grouping(.automatic))) \(TraktDistributionCard.unit(votes))"
  }

  private static func rows(_ scores: [Score], peak: Int, rowLimit: Int?) -> [ScoreSummary.Row] {
    func share(_ votes: Int?) -> Double? {
      guard let votes, votes > 0, peak > 0 else { return nil }
      return min(Double(votes) / Double(peak), 1)
    }
    func row(_ score: Score) -> ScoreSummary.Row {
      ScoreSummary.Row(id: score.id,
                       marks: [score.logo],
                       name: displayName(score),
                       value: score.display,
                       scale: score.value == nil ? nil : scale(of: score.logo),
                       faint: score.drawsFaint,
                       detail: score.votesGrouped,
                       share: share(score.votes))
    }
    guard let limit = rowLimit, scores.count > limit, limit > 1 else { return scores.map(row) }
    // The sixth row and the rest: one row of their marks, their weighted mean, their votes.
    let head = scores.prefix(limit - 1).map(row)
    let tail = Array(scores.dropFirst(limit - 1))
    let votes = tail.reduce(0) { $0 + ($1.votes ?? 0) }
    let mean = weightedMean(tail)
    // A percentage, not «/ 10»: the folded sources are mostly percent ones (TMDB, the
    // Popcornmeter, Plex), and a mix has no scale of its own (Sasha, 2026-11-28).
    let folded = ScoreSummary.Row(id: "folded",
                                  marks: tail.map(\.logo),
                                  name: nil,
                                  value: mean.map { "\(Int(($0 * 10).rounded()))%" } ?? "?",
                                  scale: nil,
                                  faint: tail.allSatisfy(\.drawsFaint),
                                  detail: votes > 0 ? votes.formatted(.number.grouping(.automatic)) : nil,
                                  share: share(votes))
    return head + [folded]
  }

  /// Rotten Tomatoes' critics row says Rotten Tomatoes; the rest are the source's own name.
  private static func displayName(_ score: Score) -> String {
    switch score.logo {
    case .rottenTomatoesCertified, .rottenTomatoesFresh, .rottenTomatoesRotten: "Rotten Tomatoes"
    default: score.id
    }
  }
}

/// How many reviews there are and how they were meant: the source's summary when it sent one,
/// otherwise what the reviews we hold say. One reading for the viewers' card, the page and the
/// tvOS row.
struct ReviewTally {
  let total: Int
  let positive: Int
  let neutral: Int
  let negative: Int

  init(metadata: TitleMetadata) {
    if let summary = metadata.reviewsSummary, !summary.isEmpty {
      total = summary.total > 0 ? summary.total : metadata.reviews.count
      positive = summary.positive
      neutral = summary.neutral
      negative = summary.negative
    } else {
      let held = metadata.reviews.map { $0.sentiment?.uppercased() }
      total = held.count
      positive = held.filter { $0 == "POSITIVE" }.count
      negative = held.filter { $0 == "NEGATIVE" }.count
      neutral = held.count - positive - negative
    }
  }

  /// The favourable share, a mixed review counting half. Nil with nothing counted.
  var favourableShare: Double? {
    let counted = positive + neutral + negative
    guard counted > 0 else { return nil }
    return (Double(positive) + Double(neutral) / 2) / Double(counted)
  }

  var tones: [ScoreSummary.Tone] {
    Self.tones(positive: positive, neutral: neutral, negative: negative)
  }

  /// The three tones that were counted, largest first, each against the largest.
  static func tones(positive: Int, neutral: Int, negative: Int) -> [ScoreSummary.Tone] {
    let counted = positive + neutral + negative
    guard counted > 0 else { return [] }
    let peak = max(positive, neutral, negative)
    let list: [(ScoreSummary.Tone.Mood, String, Int)] = [
      (.positive, "MediaItem_ReviewsPositive", positive),
      (.neutral, "MediaItem_ReviewsNeutral", neutral),
      (.negative, "MediaItem_ReviewsNegative", negative)
    ]
    return list.filter { $0.2 > 0 }
      .sorted { $0.2 > $1.2 }
      .map { mood, key, count in
        ScoreSummary.Tone(mood: mood,
                          title: key.localized,
                          count: count.formatted(.number.grouping(.automatic)),
                          percent: (Double(count) / Double(counted)).formatted(.percent.precision(.fractionLength(0))),
                          share: Double(count) / Double(peak))
      }
  }
}

/// Score tiles: our aggregate first, then one per source, then internal views.
/// Pointer platforms open the source page when a real URL exists; aggregate and
/// views tiles are display-only.
///
/// **The shipped, validated row — on every platform.** The ratings card inside
/// `MediaItemRatingsAndReviewsSection` is the experiment running beside it, not its
/// replacement; this one goes when that one wins, and not a moment earlier.
struct MediaItemRatingsSection: View {

  let mediaItem: MediaItem
  /// Carries TMDB's audience score, which is not on the kino.pub payload.
  var externalMetadata: TitleMetadata = TitleMetadata()
  /// The community thumbs — kino.pub's own rating. Shown, not averaged.
  var likeCount: Int = 0
  var dislikeCount: Int = 0
  /// The viewer's own thumb: the kino.pub tile fills the one they cast (as on tvOS).
  var myVote: MediaItemUserVote = .none
  /// Pointer platforms: tap a thumb → confirm → cast. Nil on tvOS (card select asks).
  var onVote: ((Bool) -> Void)? = nil
  /// Hidden while the hero/trailer owns the page — same chrome gate as season tabs,
  /// so "Ratings" doesn't caption the wide art peeking under the hero.
  var showsHeader: Bool = true
  /// tvOS: when non-nil, the first tile accepts `.content` page entry focus.
  var pageEntryFocus: FocusState<MediaItemFocusTarget?>.Binding? = nil
  @Environment(\.openURL) private var openURL
  /// One caption line: the room over the marks for a hovered tile's service name.
  @State private var nameRoom: CGFloat = 0

  private var bundle: MediaScores {
    MediaScores.detail(mediaItem,
                       metadata: externalMetadata,
                       likeCount: likeCount,
                       dislikeCount: dislikeCount)
  }

  private var aggregate: Rating? {
    guard FeatureFlags.combinedRatingEnabled else { return nil }
    return bundle.aggregate
  }

  private var aggregateVotes: Int {
    bundle.totalVotes
  }

  /// Without Roger Ebert: one critic's stars read oddly among the sites' scores; he stays on
  /// the critics' card (Sasha, 2026-11-29). Kinopoisk's critics stay there too: under the
  /// Kinopoisk mark «86% · 14 оценок» read as Kinopoisk's own score (Sasha, 2026-12-01).
  private var scores: [RatingSources.Score] {
    RatingSources.scores(for: mediaItem,
                         metadata: externalMetadata,
                         likeCount: likeCount,
                         dislikeCount: dislikeCount)
      .filter(RatingSources.belongsInStrip)
  }

  private var hasContent: Bool {
    aggregate != nil || !scores.isEmpty || mediaItem.views > 0
  }

  var body: some View {
    if hasContent {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        if showsHeader {
          MediaItemSectionHeader("Ratings")
            .transition(.opacity)
        }

        // Tiles keep their natural width and the row scrolls, like every other
        // section — squeezing three of them into the page width wrapped "Кинопоиск"
        // mid-word and split the view count across two lines.
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(alignment: .top, spacing: Self.spacing) {
            if let aggregate {
              AggregateRatingTile(rating: aggregate,
                                  votes: aggregateVotes,
                                  pageEntryFocus: pageEntryFocus)
            }
            ForEach(Array(scores.enumerated()), id: \.element.id) { index, score in
              RatingTile(score: score,
                         url: score.url,
                         openURL: openURL,
                         thumbs: score.logo == .kinopub
                           ? (likeCount, dislikeCount, myVote) : nil,
                         onVote: score.logo == .kinopub ? onVote : nil,
                         pageEntryFocus: aggregate == nil && index == 0 ? pageEntryFocus : nil)
            }
            if mediaItem.views > 0 {
              ViewsRatingTile(views: mediaItem.views,
                              pageEntryFocus: aggregate == nil && scores.isEmpty ? pageEntryFocus : nil)
            }
          }
#if os(tvOS)
          .pageMarginPadding(fallback: MediaItemLayout.horizontalInset)
#else
          // The tiles carry no padding of their own here, so the first mark starts where
          // the section's header does (Sasha, 2026-10-30).
          .pageMarginPadding(fallback: MediaItemLayout.horizontalInset)
          // The marks sit centred in a line as tall as the number's, so they start that
          // much lower than a card would: the top inset gives it back, and the marks land
          // where every other section's cards start (measured 2026-11-30: 22 pt vs 15).
          .padding(.top, MediaItemLayout.railPadding - MediaItemRatingsSection.markInset)
          .padding(.bottom, MediaItemLayout.railPadding)
          // Room for the hovered tile's service name, inside the row so it is not clipped;
          // the row reaches up into the header gap by as much, so the marks stay put.
          .padding(.top, nameRoom)
#endif
          .animation(.easeOut(duration: 0.35),
                     value: scores.map { "\($0.id):\($0.isPlaceholder)" }.joined(separator: "|"))
#if os(tvOS)
          // Slack for the focus-scale grow, so a focused tile is not clipped by the
          // section above/below it.
          .padding(.vertical, DetailTileStyle.focusPadding)
#endif
        }
#if !os(tvOS)
        .padding(.top, -nameRoom)
        .keyboardFocusRail()
#endif
        .horizontalPagingArrows()
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        // `showsIndicators: false` is `.hidden`, which macOS ignores with a mouse or
        // "Always show scroll bars": a grey scroller then ran across the thumbs.
        .scrollIndicators(.never, axes: .horizontal)
#if os(tvOS)
        .scrollClipDisabled()
        .focusSection()
#endif
      }
      .animation(.easeOut(duration: 0.35), value: showsHeader)
#if !os(tvOS)
      .background {
        Text(verbatim: "Ag")
          .font(MediaItemRatingsSection.captionFont)
          .hidden()
          .onGeometryChange(for: CGFloat.self, of: { $0.size.height + Self.nameGap }) { nameRoom = $0 }
      }
#endif
    }
  }

#if os(tvOS)
  static let spacing: CGFloat = 24
  static let tilePadding: CGFloat = 24
  static let iconSize: CGFloat = 48
  static let valueFont: Font = .system(size: 48, weight: .bold, design: .rounded)
  static let valueUIFont = ScoreValueTypography.rounded(size: 48, weight: .bold)
  static let titleFont: Font = TypeScale.detailBody
  static let captionFont: Font = .caption
#else
  /// Between tiles: the padding they used to carry on both sides, now only between them.
  static let spacing: CGFloat = 40
  static let tilePadding: CGFloat = 14
  static let iconSize: CGFloat = 32
  /// Regular, as the tvOS score card's number: semibold read as a headline (Sasha,
  /// 2026-10-30, «на два порядка меньше»).
  static let valueFont: Font = .system(size: 32, weight: .regular, design: .rounded)
  static let valueUIFont = ScoreValueTypography.rounded(size: 32, weight: .regular)
  static let titleFont: Font = .system(size: 14, weight: .semibold)
  /// Vote counts and source notes: the line under a trailer card's title, size and colour
  /// alike. The page's running-text size made «126 003 оценки» wider than its mark and
  /// number (Sasha, 2026-12-06).
  static let captionFont: Font = TypeScale.cardMeta
  /// kino.pub's thumbs are controls, so they keep the running-text size they were tuned at.
  static let thumbsFont: Font = TypeScale.detailBody
#endif

  /// The mark-and-number line of every tile, the same height whether a number is on it
  /// or not: the number's line, or the mark if that is taller. A tile without a number
  /// («Оценок нет») used to be as tall as its mark alone, so its caption rode higher than
  /// its neighbours' and the row jumped when the number arrived (Sasha, 2026-11-04).
  static let lineHeight: CGFloat = {
    let font = valueUIFont
    return max(ceil(font.ascender - font.descender + font.leading), iconSize)
  }()

  /// How far below the top of `lineHeight` a mark starts: it is centred in that line.
  static let markInset: CGFloat = (lineHeight - iconSize) / 2

  /// A hovered tile's service name → the top of its mark.
  nonisolated static let nameGap: CGFloat = 4
  /// Side padding of the name's capsule over the hero's marks.
  static let namePlatePadding: CGFloat = 6

  /// A link tile under the pointer: the whole tile fades a little, mark and caption alike.
  static let hoverOpacity: Double = 0.6
}

private struct AggregateRatingTile: View {
  let rating: Rating
  let votes: Int
  var pageEntryFocus: FocusState<MediaItemFocusTarget?>.Binding? = nil
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
#if os(tvOS)
    // A focus stop rather than an action, but it is still a `Button` — that is how the
    // system card style is reached, and how Apple's own sample makes everything
    // focusable. Selecting it deliberately does nothing (yet).
    Button {} label: { content }
      .buttonStyle(DetailTileStyle.buttonStyle)
      .modifier(OptionalPageEntryFocus(binding: pageEntryFocus))
#else
    content
#endif
  }

  private var content: some View {
    HStack(alignment: .center, spacing: 10) {
      ZStack {
        Circle()
          .fill(rating.tier.color)
        Image(systemName: "star.fill")
          .font(.system(size: MediaItemRatingsSection.iconSize * 0.58, weight: .semibold))
          .foregroundStyle(.primary)
      }
      .frame(width: MediaItemRatingsSection.iconSize, height: MediaItemRatingsSection.iconSize)

      AggregateRatingLabel(rating: rating)

      VStack(alignment: .leading, spacing: 2) {
        Text("Rating")
          .font(MediaItemRatingsSection.titleFont)
          .foregroundStyle(Color.Piratic.text)
        if votes > 0 {
          Text("\(votes.formatted(.number.grouping(.automatic))) \("votes".localized)")
            .font(MediaItemRatingsSection.captionFont)
            .foregroundStyle(Color.Piratic.subtitle)
//            .(horizontal: , vertical: true)
        }
      }
    }
#if os(tvOS)
    .padding(MediaItemRatingsSection.tilePadding)
#endif
//    .background(
//      Color.Piratic.selectionBackground.opacity(0.5),
//      in: RoundedRectangle(cornerRadius: 14, style: .continuous)
//    )
  }
}

private struct RatingTile: View {
  let score: RatingSources.Score
  let url: URL?
  let openURL: OpenURLAction
  /// kino.pub's tile: likes, dislikes and the viewer's own vote, under the number.
  var thumbs: (up: Int, down: Int, mine: MediaItemUserVote)? = nil
  /// Pointer platforms: confirm-then-cast. Nil means display-only thumbs.
  var onVote: ((Bool) -> Void)? = nil
  var pageEntryFocus: FocusState<MediaItemFocusTarget?>.Binding? = nil
  @State private var isHovered = false
  @State private var hoveredThumb: Bool? = nil

  private var isLink: Bool { url != nil }

  var body: some View {
#if os(tvOS)
    Button {
      if let url { openURL(url) }
    } label: {
      tileContent
    }
    .buttonStyle(DetailTileStyle.buttonStyle)
    .modifier(OptionalPageEntryFocus(binding: pageEntryFocus))
#else
    // Logo + score open the source; thumbs are their own controls (confirm → vote).
    tileContent
#endif
  }

#if !os(tvOS)
  /// The tvOS score card's content (`MediaItemTVSections.rating`): the source's card mark
  /// and its number on one line, how many voted under them — no name, no arrow (Sasha,
  /// 2026-10-30). A source with no score yet says so where the count would be.
  private var tileContent: some View {
    // Centred under the mark and the number, as on the tvOS card.
    VStack(alignment: .center, spacing: 6) {
      // One keyboard stop per tile on the Mac, lit as hover is (Sasha, 2026-12-01).
      CardFocusReader { keyboardFocused in
        let engaged = isHovered || keyboardFocused
        Group {
          if let url {
            Button { openURL(url) } label: { scoreHeader }
              .buttonStyle(.plain)
              .pointingHandCursorOnHover()
              .railCardInnerControl()
          } else {
            scoreHeader
          }
        }
        .opacity(isLink && engaged && hoveredThumb == nil
                 ? MediaItemRatingsSection.hoverOpacity : 1)
        .animation(.easeOut(duration: 0.15), value: engaged)
        // A tile already captioned with its name doesn't float it a second time.
        .ratingServiceName(serviceName,
                           shows: (engaged || hoveredThumb != nil) && !captionIsName)
      }
      .keyboardFocusCard(score.id, action: openAction)
      .onHover { isHovered = $0 }

      if let thumbs {
        // The pills' own vertical padding sat on top of the stack spacing; pull the
        // resting thumbs up to the caption line of the neighbouring tiles (Sasha, 2026-11-29).
        thumbsLine(thumbs)
          .padding(.top, -5)
      } else if let caption {
        Text(caption)
          .font(MediaItemRatingsSection.captionFont)
          .secondaryLabelStyle()
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  /// Return / Space on the tile's keyboard stop: what a click on its mark does.
  private var openAction: (() -> Void)? {
    guard let url else { return nil }
    return { openURL(url) }
  }

  /// The name shown over the mark: the settings' name for the family («Кинопоиск»,
  /// «Rotten Tomatoes»), else the tile's own («KinoPub» → «Кинопаб»).
  private var serviceName: String {
    RatingSources.serviceName(score.logo, fallback: score.id)
  }

  private var scoreHeader: some View {
    HStack(alignment: .center, spacing: 10) {
      MediaScoreLogo(score.logo, height: MediaItemRatingsSection.iconSize, style: .card)
      if !score.isPlaceholder {
        ScoreValueText(score.value == nil ? "?" : score.display,
                       font: MediaItemRatingsSection.valueUIFont)
          .foregroundStyle(score.drawsFaint || score.value == nil
                           ? Color.Piratic.subtitle : Color.Piratic.text)
      }
    }
    .frame(height: MediaItemRatingsSection.lineHeight)
    .contentShape(Rectangle())
  }

  /// Outline thumbs at rest; pills appear on hover/press; the cast thumb fills a solid pill.
  private func thumbsLine(_ thumbs: (up: Int, down: Int, mine: MediaItemUserVote)) -> some View {
    HStack(spacing: 8) {
      thumbControl(up: true, count: thumbs.up, chosen: thumbs.mine == .up, thumbs: thumbs)
      thumbControl(up: false, count: thumbs.down, chosen: thumbs.mine == .down, thumbs: thumbs)
    }
    .font(MediaItemRatingsSection.thumbsFont)
    .onHover { hovering in
      if !hovering { hoveredThumb = nil }
    }
  }

  private func thumbControl(up: Bool, count: Int, chosen: Bool,
                            thumbs: (up: Int, down: Int, mine: MediaItemUserVote)) -> some View {
    let blockHovered = isHovered || hoveredThumb != nil
    let targetHovered = hoveredThumb == up
    return Button {
      if let onVote {
        onVote(up)
      }
    } label: {
      HStack(spacing: 4) {
        Image(systemName: up ? (chosen ? "hand.thumbsup.fill" : "hand.thumbsup")
                             : (chosen ? "hand.thumbsdown.fill" : "hand.thumbsdown"))
        Text(count.formatted(.number.grouping(.automatic)))
      }
    }
    .buttonStyle(PiraticThumbButtonStyle(
      up: up,
      chosen: chosen,
      neighborPill: blockHovered,
      emphasized: targetHovered
    ))
    // kino.pub takes one vote and never changes it: once a thumb is cast the other one
    // is not a control any more, so it gets no pill on hover/press (Sasha, 2026-11-29).
    // The cast thumb stays live and opens the "can't change" notice.
    .disabled(onVote == nil || (thumbs.mine != .none && !chosen))
    .accessibilityLabel(up ? "Like" : "Dislike")
    .onHover { hovering in
      hoveredThumb = hovering ? up : (hoveredThumb == up ? nil : hoveredThumb)
    }
    .animation(.easeOut(duration: 0.2), value: chosen)
    .animation(.easeOut(duration: 0.2), value: hoveredThumb)
    .animation(.easeOut(duration: 0.2), value: isHovered)
  }

  /// The caption line is the service's name (a score with no known vote count).
  private var captionIsName: Bool {
    !score.isPlaceholder && score.value != nil && (score.votes ?? 0) <= 0 && score.label == nil
  }

  private var caption: String? {
    if score.isPlaceholder { return "MediaItem_NoRatings".localized }
    guard let votes = score.votes, votes > 0 else {
      if score.value != nil, let label = score.label { return label }
      if score.value == nil { return "MediaItem_NotEnoughRatings".localized }
      // A score whose vote count we don't know: the source's name, so the tile's
      // caption line isn't empty beside its neighbours' counts (Sasha, 2026-12-09).
      return serviceName
    }
    let unit: String
    switch localizedPluralForm(votes) {
    case 0: unit = "MediaItem_UnitRatingOne".localized
    case 1: unit = "MediaItem_UnitRatingFew".localized
    default: unit = "MediaItem_UnitRatingMany".localized
    }
    return "\(votes.formatted(.number.grouping(.automatic))) \(unit)"
  }
#else
  private var tileContent: some View {
    HStack(alignment: .center, spacing: 10) {
      MediaScoreLogo(score.logo, height: MediaItemRatingsSection.iconSize, style: .compact)

      if !score.isPlaceholder {
        ScoreValueText(score.display, font: MediaItemRatingsSection.valueUIFont)
          .foregroundStyle(score.drawsFaint ? Color.Piratic.subtitle : Color.Piratic.text)
      }

      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(score.id)
            .font(MediaItemRatingsSection.titleFont)
            .foregroundStyle(Color.Piratic.text)
          if isLink {
            Image(systemName: "arrow.up.right")
              .font(MediaItemRatingsSection.captionFont)
              .foregroundStyle(Color.Piratic.subtitle)
          }
        }
        // Voters but no score yet — say so the way the source itself does, rather
        // than printing a count next to a dash and leaving it unexplained.
        if score.isPlaceholder {
          Text("MediaItem_NoRatings")
            .font(MediaItemRatingsSection.captionFont)
            .foregroundStyle(Color.Piratic.subtitle)
            .fixedSize(horizontal: false, vertical: true)
        } else if score.value == nil {
          Text("MediaItem_NotEnoughRatings")
            .font(MediaItemRatingsSection.captionFont)
            .foregroundStyle(Color.Piratic.subtitle)
            .fixedSize(horizontal: false, vertical: true)
        } else if let votes = score.votes, votes > 0 {
          Text("\(votes.formatted(.number.grouping(.automatic))) \("votes".localized)")
            .font(MediaItemRatingsSection.captionFont)
            .foregroundStyle(Color.Piratic.subtitle)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .padding(MediaItemRatingsSection.tilePadding)
  }
#endif
}

#if !os(tvOS)
/// Pill chrome for a kino.pub thumb: basic → hover/press capsule → solid cast colour.
private struct PiraticThumbButtonStyle: ButtonStyle {
  var up: Bool
  var chosen: Bool
  /// The other thumb (or the block) is hovered — both pills appear, this one softer.
  var neighborPill: Bool
  /// Pointer is over this thumb.
  var emphasized: Bool
  /// A disabled thumb (display-only, or the one not cast) never wears a hover pill.
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    // `Configuration` alone resolves to the app's `Configuration` protocol.
    let pressed = configuration.isPressed
    let showPill = chosen || (isEnabled && (pressed || neighborPill || emphasized))
    let strong = chosen || pressed || emphasized
    configuration.label
      .font(MediaItemRatingsSection.thumbsFont)
      .foregroundStyle(chosen ? Color.white
                        : (showPill ? Color.Piratic.text : Color.Piratic.subtitle))
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .background {
        if chosen {
          Capsule(style: .continuous)
            .fill(up ? Color.green : Color.red)
        } else if showPill {
          Capsule(style: .continuous)
            .fill(Color.primary.opacity(strong ? 0.22 : 0.12))
        }
      }
      .scaleEffect(pressed ? 0.98 : 1)
      .animation(.easeOut(duration: 0.15), value: pressed)
  }
}
#endif

private struct ViewsRatingTile: View {
  let views: Int
  var pageEntryFocus: FocusState<MediaItemFocusTarget?>.Binding? = nil
  @State private var isHovered = false

  var body: some View {
#if os(tvOS)
    // Same as `AggregateRatingTile`: a focus stop expressed as a `Button` so it can wear <<<< it must be interactive and all platforms as well not just here
    // the system card style.
    Button {} label: { content }
      .buttonStyle(DetailTileStyle.buttonStyle)
      .modifier(OptionalPageEntryFocus(binding: pageEntryFocus))
#else
    content
#endif
  }

  /// A score tile's shape: an eye where the mark would be and the count beside it, on the
  /// same fixed line, «Просмотры» under them as a score's voters are (Sasha, 2026-11-04).
  private var content: some View {
    VStack(alignment: .center, spacing: 6) {
#if os(tvOS)
      viewsLine
#else
      CardFocusReader { keyboardFocused in
        viewsLine
          .ratingServiceName("KinoPub".localized, shows: isHovered || keyboardFocused)
      }
      .keyboardFocusCard("views", action: nil)
      .onHover { isHovered = $0 }
#endif
      Text("MediaItem_Views")
        .font(MediaItemRatingsSection.captionFont)
        .secondaryLabelStyle()
    }
#if os(tvOS)
    .padding(MediaItemRatingsSection.tilePadding)
#endif
  }

  private var viewsLine: some View {
      HStack(alignment: .center, spacing: 5) {
//        Image(systemName: "eye.fill")
           Image(systemName: "eyes")
                .font(Font(ScoreValueTypography.rounded(size: 28, weight: .regular)))

//          .font(Font(ScoreValueTypography.rounded(size: 24, weight: .regular)))
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
          
        ScoreValueText(formattedViewCount(views), font: MediaItemRatingsSection.valueUIFont)
          .foregroundStyle(Color.Piratic.text)
          .accessibilityLabel(views.formatted(.number.grouping(.automatic)))
      }
      .frame(height: MediaItemRatingsSection.lineHeight)
  }
}

#if !os(tvOS)
extension View {
  /// The service's name over its mark while the mark is hovered or holds the keyboard:
  /// a logo alone is not always clear (Sasha, 2026-12-06). An overlay that rises and fades,
  /// so nothing moves; the ratings row keeps the room for it
  /// (`MediaItemRatingsSection.nameRoom`). `markInset`: how far below this view's top the
  /// mark starts. `onPlate`: on a material capsule, for marks with text right above them
  /// (the hero's scores lines).
  func ratingServiceName(_ name: String, shows: Bool,
                         markInset: CGFloat = MediaItemRatingsSection.markInset,
                         onPlate: Bool = false) -> some View {
    overlay(alignment: .top) {
      Text(verbatim: name)
        .font(MediaItemRatingsSection.captionFont)
        .foregroundStyle(Color.Piratic.text)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, onPlate ? MediaItemRatingsSection.namePlatePadding : 0)
        .padding(.vertical, onPlate ? MediaItemRatingsSection.namePlatePadding / 3 : 0)
        .background {
          if onPlate { Capsule(style: .continuous).fill(.regularMaterial) }
        }
        // Its bottom a little over the mark's top (Sasha, 2026-12-06: «выше чутка»).
        .alignmentGuide(.top) { $0[.bottom] - markInset + MediaItemRatingsSection.nameGap }
        // Rises off the mark and grows as it comes (Sasha, 2026-12-06: «от низа
        // отодвигалась бы со скейлом»); transforms only, so the layout never changes.
        .scaleEffect(shows ? 1 : 0.7, anchor: .bottom)
        .offset(y: shows ? 0 : MediaItemRatingsSection.nameGap)
        .opacity(shows ? 1 : 0)
        .animation(.spring(duration: 0.3, bounce: 0.2), value: shows)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }
}

/// A hero score mark that behaves as its tile in «Рейтинги» does: hovered (or holding the
/// keyboard) it names its service over itself, clicked it opens that service's page
/// (Sasha, 2026-12-06: «при наведении на оценки тоже переход/показывать»).
struct ScoreMarkLink<Label: View>: View {
  let name: String
  let url: URL?
  @ViewBuilder let label: Label
  @Environment(\.openURL) private var openURL
  @State private var isHovered = false

  var body: some View {
    Group {
      if let url {
        Button { openURL(url) } label: { label.contentShape(Rectangle()) }
          .buttonStyle(.plain)
          .pointingHandCursorOnHover()
      } else {
        label
      }
    }
    .opacity(url != nil && isHovered ? MediaItemRatingsSection.hoverOpacity : 1)
    .animation(.easeOut(duration: 0.15), value: isHovered)
    .onHover { isHovered = $0 }
    .ratingServiceName(name, shows: isHovered, markInset: 0, onPlate: true)
  }
}
#endif

/// Press feedback only — no hover shadow on the score tiles.
private struct RatingTileButtonStyle: ButtonStyle {
  func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
      .animation(.spring(response: 0.15, dampingFraction: 0.9), value: configuration.isPressed)
  }
}

/// The detail page's tile-shaped controls (rating tiles, vote pills) on tvOS.
///
/// **`.card` and nothing else.** This is the system card style — Apple's own `DestinationVideo`
/// sample applies exactly `#if os(tvOS) .card #else .plain` to every focusable card in the app and
/// adds no focus code of its own (`.hoverEffect()` there is fenced to iOS/visionOS). Focus scale,
/// highlight, lift and parallax are all system-owned; hand-rolling them is what produced the two
/// bugs before this: `.hoverEffect(.highlight)` lit up the icon alone (the tvOS highlight attaches
/// to the first `Image` in the label), and the custom `scaleEffect`/`brightness` replacement that
/// followed was correct-ish but visibly not native.
///
/// Do not add `hoverEffect`, `scaleEffect`, `brightness` or `isFocused` branches on top of this.
@MainActor
enum DetailTileStyle {
  static var buttonStyle: some PrimitiveButtonStyle {
#if os(tvOS)
    .card
#else
    .plain
#endif
  }

  /// Slack a row reserves so the card's focus lift is not clipped by its neighbours.
#if os(tvOS)
  static let focusPadding: CGFloat = 24
#else
  static let focusPadding: CGFloat = 0
#endif
}

#if os(tvOS)
/// Kept for call-site compatibility; single-scroll detail no longer parks a
/// dedicated `.content` focus target after a slide flip.
private struct OptionalPageEntryFocus: ViewModifier {
  var binding: FocusState<MediaItemFocusTarget?>.Binding?

  func body(content: Content) -> some View {
    content
  }
}
#endif

// MARK: - Cast

/// Round headshots for the cast rail. Photos and character names come from TMDB when the
/// metadata proxy is configured; otherwise initials — never a generic «Актёр» label.
///
/// Each one leads to that person's credits, which is also what makes the rail
/// reachable: a tvOS scroll view moves by focus, and portraits that were plain text
/// left everyone past the right edge of the screen unreachable.
struct MediaItemCastSection: View {

  let mediaItem: MediaItem
  let linkProvider: NavigationLinkProvider
  let cast: MediaItemModel.CastSectionData
  /// Full cast & crew page. `nil` leaves the header plain — see `MediaItemSectionHeader`.
  var destination: (any Hashable)? = nil

  /// The UIKit rail can't use a SwiftUI `NavigationLink`, so selection is pushed
  /// through the same environment hook `MediaPosterShelf`'s TVUIKit rails use; on the
  /// Mac, Return on a keyboard-focused portrait.
  @Environment(\.mediaNavigation) private var mediaNavigation

  /// Full company size for the header badge — rail may show a shorter ranked list.
  private var companyCount: String? {
    let total = cast.members.count + cast.crew.count
    let value = total > 0 ? total : cast.people.count
    return value > 0 ? value.formatted(.number.grouping(.automatic)) : nil
  }

  /// Faces are for fiction. A concert, a stand-up set, a documentary, a show or
  /// anything animated lists the same names as a Credits card in the information table
  /// instead — one rule, in `MediaPresentationProfile`, not a type check here.
  var body: some View {
    if !cast.people.isEmpty {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        MediaItemSectionHeader(
          LocalizedStringKey(mediaItem.presentation.castSectionTitleKey),
          count: companyCount,
          destination: destination
        )

#if os(tvOS)
        monogramRail
#else
        portraitRail
#endif
      }
    }
  }

#if os(tvOS)
  /// System `TVMonogramContentConfiguration` circles — the round person treatment
  /// Apple's own tvOS apps use, and the shape TVUIKit draws for people.
  private var monogramRail: some View {
    TVUIKitPersonCollection(
      people: cast.people.map { entry in
        TVUIKitPerson(id: entry.person.id,
                      name: entry.person.name,
                      nameComponents: TVUIKitPerson.nameComponents(from: entry.person.name),
                      caption: Self.caption(for: entry),
                      photoURL: entry.person.photoURL)
      },
      onSelect: { person in
        guard let entry = cast.people.first(where: { $0.person.id == person.id }) else { return }
        mediaNavigation?(linkProvider.person(for: entry.person))
      }
    )
    .frame(height: TVUIKitPersonCollectionController.railHeight)
    .focusSection()
  }

  /// Character when TMDB has one; episode count when known. Never a generic «Актёр».
  private static func caption(for entry: (person: MediaPerson, member: CastMember)) -> String? {
    var parts: [String] = []
    if let character = CreditWording.castCaption(entry.member.character, gender: entry.member.gender, compact: true) {
      parts.append(character)
    }
    if let episodes = entry.member.episodeCount, episodes > 0 {
      parts.append(localizedEpisodeCount(episodes))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

#else
  private var portraitRail: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: Self.spacing) {
        ForEach(cast.people, id: \.person.id) { entry in
          NavigationLink(value: linkProvider.person(for: entry.person)) {
            CastPortraitView(person: entry.person, member: entry.member)
          }
          .railCardInnerControl()
          .keyboardFocusCard(entry.person.id) {
            mediaNavigation?(linkProvider.person(for: entry.person))
          }
          .mediaZoomSource(id: "person-\(entry.person.id)")
          .buttonStyle(PortraitButtonStyle())
        }
      }
      .pageMarginPadding(fallback: MediaItemLayout.horizontalInset)
      .padding(.vertical, Self.focusPadding)
    }
    .keyboardFocusRail()
    .horizontalPagingArrows(artwork: CastPortraitView.railArtwork)
  }
#endif

#if os(tvOS)
  static let spacing: CGFloat = 28
  static let focusPadding: CGFloat = 16
#else
  static let spacing: CGFloat = 16
  static let focusPadding: CGFloat = MediaItemLayout.railPadding
#endif
}

/// Names on a character card: Russian where the app reads Russian and a source has one.
extension TitleCharacter {
  var displayName: String {
    AppLanguage.resolvedStoredCode() == "ru" ? (localizedName ?? name) : name
  }
}

extension VoiceCredit {
  var displayName: String {
    AppLanguage.resolvedStoredCode() == "ru" ? (localizedName ?? name) : name
  }

  /// The voice actor's person page, asked by both spellings.
  func person(sourceItemID: Int?) -> MediaPerson {
    MediaPerson(name: displayName, role: .actor, photoURL: photo, tmdbPersonId: tmdbPersonId,
                catalogNames: [localizedName, name].compactMap { $0 }, sourceItemID: sourceItemID)
  }
}

#if !os(tvOS)
/// An animated title's characters on the cast rail's portrait: the character's art, its name,
/// and who voices it under the name (Sasha, 2026-11-29, after TheTVDB's anime pages). Each one
/// opens its voice's page. tvOS draws the same row in `MediaItemTVSections.characters`.
struct MediaItemCharactersSection: View {
  let characters: [TitleCharacter]
  let mediaItemID: Int
  let linkProvider: NavigationLinkProvider
  @Environment(\.mediaNavigation) private var mediaNavigation

  var body: some View {
    if !characters.isEmpty {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        MediaItemSectionHeader("MediaItem_CharactersSection")
        ScrollView(.horizontal, showsIndicators: false) {
          LazyHStack(alignment: .top, spacing: MediaItemCastSection.spacing) {
            ForEach(characters) { character in
              portrait(character)
            }
          }
          .pageMarginPadding(fallback: MediaItemLayout.horizontalInset)
          .padding(.vertical, MediaItemCastSection.focusPadding)
        }
        .keyboardFocusRail()
        .horizontalPagingArrows(artwork: CastPortraitView.railArtwork)
      }
    }
  }

  @ViewBuilder
  private func portrait(_ character: TitleCharacter) -> some View {
    let name = character.displayName
    // The portrait's own types: the character as the person on the card, its voice as the line under it.
    let shown = MediaPerson(name: name, role: .actor, photoURL: character.image ?? character.voice?.photo)
    let line = CastMember(name: name, character: character.voice?.displayName)
    let card = CastPortraitView(person: shown, member: line)
    if let voice = character.voice {
      let route = linkProvider.person(for: voice.person(sourceItemID: mediaItemID))
      NavigationLink(value: route) { card }
        .railCardInnerControl()
        .keyboardFocusCard(character.id) { mediaNavigation?(route) }
        .buttonStyle(PortraitButtonStyle())
    } else {
      card
    }
  }
}
#endif

/// «2 серии» / «1 episode» — the declined unit, not «2 эп.» / «episodes».
func localizedEpisodeCount(_ count: Int) -> String {
  "\(count.formatted(.number.grouping(.automatic))) \(SeriesFacts.unit(count, .episode))"
}

/// Portrait art shared by the cast rail (circle) and the person page hero (poster).
///
/// Keeps the last successful decode across URL changes (pushbr → TMDB, size
/// upgrades) so the loading phase never flashes initials over a face that was
/// already on screen. Same sticky approach as `CachedRemoteImage`. Stub Kinopoisk
/// "no photo" cards are treated as missing — same rule as `PersonArtwork` / tvOS
/// monograms — so the rail does not leave a grey K-tile when the person page would
/// correctly show initials.
/// Decoded portraits by URL, for as long as memory allows: the cast rail, the person page and
/// its Info draw the same face without asking or decoding it twice.
final class PortraitCache: @unchecked Sendable {
#if canImport(UIKit)
  typealias PlatformImage = UIImage
#else
  typealias PlatformImage = NSImage
#endif
  static let shared = PortraitCache()
  private let cache: NSCache<NSURL, PlatformImage> = {
    let cache = NSCache<NSURL, PlatformImage>()
    cache.countLimit = 400
    return cache
  }()

  func image(for url: URL) -> PlatformImage? { cache.object(forKey: url as NSURL) }
  func store(_ image: PlatformImage, for url: URL) { cache.setObject(image, forKey: url as NSURL) }
}

struct CastAvatarView: View {
  enum Style {
    case circle
    case poster
  }

  let name: String
  var photoURL: URL? = nil
  var style: Style = .poster
  /// Overrides the circle diameter (list rows). Ignored for `.poster`.
  var diameter: CGFloat? = nil
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.openURL) private var openURL
  @State private var image: Image?
  @State private var loadedName: String?
  @State private var loadedURL: URL?

  var body: some View {
    Group {
      switch style {
      case .circle:
        content(shape: Circle())
      case .poster:
        content(shape: Self.posterShape)
      }
    }
    .modifier(MediaCardContextMenuModifier(entries: debugMenuEntries))
    .task(id: loadKey) {
      await loadPhoto()
    }
  }

  @ViewBuilder
  private func content<S: InsettableShape>(shape: S) -> some View {
    ZStack {
      shape.fill(Color.Piratic.placeholder)

      if let shown = image ?? cachedImage {
        shown
          .resizable()
          .scaledToFill()
          .transition(.opacity)
      } else {
        placeholder(shape: shape)
      }
    }
    .frame(width: width, height: height)
    .clipShape(shape)
    .piraticGlassRim(in: shape)
    .animation(.easeOut(duration: 0.2), value: image == nil && cachedImage == nil)
  }

  /// A face decoded before — by this rail before it scrolled away, or by the rail the person
  /// page was opened from — drawn from the first frame. Without it a recycled portrait came
  /// back as initials and faded its photo in again, and the person page showed «ЛК» under
  /// the zoom from a circle that had the photo (Sasha, 2026-11-30).
  private var cachedImage: Image? {
    guard let photoURL, let platform = PortraitCache.shared.image(for: photoURL) else { return nil }
#if canImport(UIKit)
    return Image(uiImage: platform)
#else
    return Image(nsImage: platform)
#endif
  }

  private var debugMenuEntries: [MediaCardContextEntry] {
    MediaCardContextMenus.debugImageEntries(
      urls: [photoURL].compactMap { $0 },
      openURL: { openURL($0) }
    )
  }

  private var loadKey: String {
    "\(name)|\(photoURL?.absoluteString ?? "")|\(style)|\(diameter ?? -1)"
  }

  private var width: CGFloat {
    switch style {
    case .circle: diameter ?? Self.circleDiameter
    case .poster: Self.posterWidth
    }
  }

  private var height: CGFloat {
    switch style {
    case .circle: diameter ?? Self.circleDiameter
    case .poster: Self.posterHeight
    }
  }

  @MainActor
  private func loadPhoto() async {
    if loadedName != name {
      image = nil
      loadedURL = nil
      loadedName = name
    }

    guard let photoURL else { return }
    if loadedURL == photoURL, image != nil { return }
    if PortraitCache.shared.image(for: photoURL) != nil {
      loadedURL = photoURL
      return
    }

    do {
      let (data, response) = try await URLSession.shared.data(from: photoURL)
      guard !Task.isCancelled else { return }
      if let http = response as? HTTPURLResponse,
         !(200..<300).contains(http.statusCode) {
        return
      }
#if canImport(UIKit)
      guard let uiImage = UIImage(data: data), !PersonArtwork.isPlaceholder(uiImage) else { return }
      PortraitCache.shared.store(uiImage, for: photoURL)
      image = Image(uiImage: uiImage)
#elseif canImport(AppKit)
      guard let nsImage = NSImage(data: data), !PersonArtwork.isPlaceholder(nsImage) else { return }
      PortraitCache.shared.store(nsImage, for: photoURL)
      image = Image(nsImage: nsImage)
#endif
      loadedURL = photoURL
    } catch {
      // Keep any sticky image; initials stay if nothing loaded yet.
    }
  }

  @ViewBuilder
  private func placeholder<S: Shape>(shape: S) -> some View {
    ZStack {
      shape.fill(
        LinearGradient(
          colors: [
            Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.14),
            Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)
          ],
          startPoint: .top,
          endPoint: .bottom
        )
      )
      Text(Self.initials(of: name))
        .font(initialsFont)
        .foregroundStyle(Color.Piratic.subtitle)
    }
  }

  static func initials(of name: String) -> String {
    String(
      name.split(separator: " ")
        .prefix(2)
        .compactMap { $0.first }
        .map { String($0).uppercased() }
        .joined()
        .prefix(2)
    )
  }

  private var initialsFont: Font {
    switch style {
    case .circle:
      let side = diameter ?? Self.circleDiameter
      let size = max(16, side * 0.32)
      return .system(size: size, weight: .semibold, design: .rounded)
    case .poster:
      return .system(size: 36, weight: .semibold, design: .rounded)
    }
  }

  static let posterShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
  static let posterWidth: CGFloat = 100
  static let posterHeight: CGFloat = 152
  static let circleDiameter: CGFloat = 96

  /// Back-compat for call sites that still size against the poster rail.
  static var avatarWidth: CGFloat { posterWidth }
  static var avatarHeight: CGFloat { posterHeight }
}

/// Round avatar + name / character / episode count under it for the cast rail.
struct CastPortraitView: View {
  let person: MediaPerson
  let member: CastMember

  private var episodeLine: String? {
    guard let episodeCount = member.episodeCount, episodeCount > 0 else { return nil }
    return localizedEpisodeCount(episodeCount)
  }

  private var characterLine: String? {
    CreditWording.castCaption(member.character, gender: member.gender, compact: true)
  }

  var body: some View {
    VStack(spacing: 8) {
      CastAvatarView(name: person.name, photoURL: person.photoURL, style: .circle)

      VStack(spacing: 2) {
        Text(person.name)
          .font(Self.nameFont)
          .fontWeight(.semibold)
          .foregroundStyle(Color.Piratic.text)
          .lineLimit(episodeLine == nil ? 2 : 1)
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity, alignment: .center)

        if let characterLine {
          Text(characterLine)
            .font(Self.roleFont)
            .foregroundStyle(Color.Piratic.subtitle)
            .lineLimit(episodeLine == nil ? 2 : 1)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
        }

        if let episodeLine {
          Text(episodeLine)
            .font(Self.roleFont)
            .foregroundStyle(Color.Piratic.subtitle)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .center)
        }
      }
      .frame(maxWidth: .infinity, alignment: .center)
    }
    .frame(width: CastAvatarView.circleDiameter, alignment: .center)
  }

  /// The round portrait inside a people rail padded by `MediaItemCastSection.focusPadding`:
  /// its paging arrows sit on the circle's middle, as the trailers rail's sit on the
  /// picture's, not on portrait + name (Sasha, 2026-12-07).
  static var railArtwork: (top: CGFloat, height: CGFloat) {
    (top: MediaItemCastSection.focusPadding, height: CastAvatarView.circleDiameter)
  }

#if os(tvOS)
  static let nameFont: Font = .system(size: 24, weight: .semibold)
  static let roleFont: Font = .system(size: 20, weight: .regular)
#else
  static let nameFont: Font = .system(size: 12, weight: .semibold)
  static let roleFont: Font = .system(size: 12, weight: .regular)
#endif
}

/// The lift the episode cards use, kept a touch smaller: these sit in a denser
/// rail, where the same jump reads as a wobble. Pointer platforms also scale on press.
struct PortraitButtonStyle: ButtonStyle {
  func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    Portrait(configuration: configuration)
  }

  private struct Portrait: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isFocused) private var isFocusedInPage
    /// The page's own focus reaches every portrait as `isFocused`: not the portrait's.
    @Environment(\.pageHoldsKeyboardFocus) private var pageHoldsKeyboardFocus
    @Environment(\.keyboardCardFocused) private var keyboardCardFocused
    private var isFocused: Bool {
      keyboardCardFocused || (isFocusedInPage && !pageHoldsKeyboardFocus)
    }
    @State private var isHovered = false

    var body: some View {
      configuration.label
        .scaleEffect(isFocused ? 1.05 : (configuration.isPressed ? 0.96 : 1.0))
        .animation(.easeOut(duration: 0.18), value: isFocused)
        .animation(.easeOut(duration: 0.15), value: isHovered)
        .animation(.spring(response: 0.15, dampingFraction: 0.9), value: configuration.isPressed)
#if !os(tvOS)
        .onHover { isHovered = $0 }
#endif
    }
  }
}

// MARK: - Related rows (Similar / More from director / More with actor)

/// The related-item shelves, unified: one `[MediaRow]` (built by
/// `MediaItemModel.relatedRows`) rendered through the exact same `MediaPosterShelf`
/// Home's rows use, sharing ONE `@FocusState` across all of them — a card focused in
/// "Similar" and one focused in "More from <director>" now behave exactly like two
/// rows on the Home screen, restoring focus the same way, instead of being three
/// independently-wired shelves each with its own focus/menu state (which is what
/// this replaces — see `MediaItemPosterShelf`'s prior per-instance
/// `MediaCardMenuCoordinator`, now owned once by the page and passed in).
///
/// Deliberately does NOT use `PiraticUI`'s `MediaRowsView`: that component wraps its
/// own vertical `ScrollView`, built to be an entire page's content (Home, Library,
/// Bookmarks), not a fragment embedded in another page. Nesting a second vertical
/// `ScrollView` inside this page's own would double up scroll/focus capture on tvOS
/// — the same class of bug that broke navigation when phase 1 of
/// `docs/archive/plans/detail-page-choreography.md` pulled the hero into a `ZStack`
/// sibling. This reproduces `MediaRowsView`'s per-row rendering and shared
/// `@FocusState` directly, without its outer scroll container.
struct MediaItemRelatedRowsSection: View {

  let rows: [MediaRow]
  let relatedItem: (Int) -> MediaItem?
  let linkProvider: NavigationLinkProvider
  let cardMenu: MediaCardMenuCoordinator
  /// Titles for shelves still loading — same skeleton, now interleaved in this one
  /// section instead of belonging to whichever standalone section it used to sit in.
  var pendingShelves: [String] = []

  @Environment(ErrorHandler.self) private var errorHandler
  @Environment(NavigationState.self) private var navigationState
  @Environment(\.openURL) private var openURL

  private struct CardKey: Hashable {
    let row: String
    let card: Int
  }

  @FocusState private var focusedCard: CardKey?

  var body: some View {
    if !rows.isEmpty || !pendingShelves.isEmpty {
      VStack(alignment: .leading, spacing: MediaItemLayout.sectionSpacing) {
        ForEach(rows) { row in
          MediaPosterShelf(
            title: row.title,
            count: row.count,
            cards: row.cards,
            destination: row.destination,
            navigationLinkProvider: { card in
              if let item = relatedItem(card.id) {
                return linkProvider.link(for: item)
              }
              // Defensive fallback only — every card here was built from an item in
              // `rows`, so the lookup above always succeeds in practice.
              return Route.detailsById(card.id)
            },
            contextMenuProvider: { card in
              MediaCardContextMenus.entries(for: card,
                                            surface: .shelf,
                                            menu: cardMenu,
                                            pushRoute: { navigationState.push($0) },
                                            openURL: { openURL($0) })
            },
            focusedCard: $focusedCard,
            focusKey: { CardKey(row: row.id, card: $0.id) }
          )
        }

        ForEach(pendingShelves, id: \.self) { title in
          MediaItemPosterShelfSkeleton(title: title)
        }
      }
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await cardMenu.refreshFolders()
      }
      .mediaCardNewFolderAlert(cardMenu)
    }
  }
}

/// Placeholder strip while a person shelf query is in flight — same column
/// metrics as the real rail so it doesn't jump when content arrives.
private struct MediaItemPosterShelfSkeleton: View {
  let title: String

  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var containerWidth: CGFloat = 1100

  private var metrics: ShelfMetrics {
    .posters(width: containerWidth, typeSize: typeSize)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
      SectionHeader(title: title)
        .safeAreaPadding(.horizontal, metrics.inset)

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(alignment: .top, spacing: metrics.gutter) {
          ForEach(0..<metrics.columns, id: \.self) { _ in
            RoundedRectangle(cornerRadius: MediaCardView.cornerRadius, style: .continuous)
//              .fill(Color.Piratic.selectionBackground.opacity(0.45))
              .aspectRatio(CardAspect.poster.ratio, contentMode: .fill)
              .containerRelativeFrame(.horizontal,
                                      count: metrics.columns,
                                      span: 1,
                                      spacing: metrics.gutter)
              .redacted(reason: .placeholder)
          }
        }
        .safeAreaPadding(.horizontal, metrics.inset)
        .padding(.vertical, Metrics.focusPadding)
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { width in
      if width > 0 { containerWidth = width }
    }
  }
}

// MARK: - Setlist

/// One song of a concert's setlist as the title page reads it, on every platform: its place in
/// the order, its name, and the line under it (`SetlistEntry.lines` — a time, a part, the
/// artists). tvOS draws these as cards (`MediaItemTVSections.setlist`), iOS and macOS as
/// `MediaItemSetlistSection`. Empty for everything but a concert.
struct SetlistTrack: Identifiable, Hashable {
  let id: Int
  /// «1.» — quiet, before the name.
  let number: String
  let title: String
  let subtitle: String?
  /// Where the song starts, from a timecode the uploader typed before its name.
  let startTime: TimeInterval?
  /// Which of the concert's videos (1-based) `startTime` is in. Nil where the times do not
  /// come out one run per video (`timedRuns`): then a time says nothing certain.
  var video: Int? = nil
  /// The song on Apple Music (`ConcertMusic.songs`, Sasha 2026-12-06): its album's cover,
  /// the album, and the link. Nil while asked and where Apple Music has no match.
  var song: ConcertMusic.Song? = nil

  /// Select plays it: a song with a time and a video it belongs to.
  var isPlayable: Bool { startTime != nil && video != nil }

  /// The line under the name: the time or part kino.pub wrote, then the album, as Music's
  /// song rows say «Album · Year».
  var detail: String? {
    let parts = [subtitle, song?.album].compactMap { $0 }.filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// The names the worker matches on Apple Music, one per song in order; an unnamed one as
  /// "", so the answer lines up with `tracks(of:)` by index.
  static func queryTitles(of mediaItem: MediaItem) -> [String] {
    guard mediaItem.presentation.showsSetlist else { return [] }
    return mediaItem.mediaEntity.setlist.map { $0.lines?.title ?? "" }
  }

  static func tracks(of mediaItem: MediaItem, music: ConcertMusic? = nil) -> [SetlistTrack] {
    guard mediaItem.presentation.showsSetlist else { return [] }
    let songs = music?.songs ?? []
    var tracks = mediaItem.mediaEntity.setlist.enumerated().map { index, song in
      let lines = song.lines
      return SetlistTrack(id: index,
                          number: "\(index + 1).",
                          title: lines?.title ?? "MediaItem_UntitledTrack".localized,
                          subtitle: lines?.subtitle,
                          startTime: song.startTime,
                          song: index < songs.count ? songs[index] : nil)
    }
    let runs = timedRuns(tracks)
    let videos = max(mediaItem.videos?.count ?? 1, 1)
    if runs.count == videos || runs.count == 1 {
      for (number, run) in runs.enumerated() {
        for track in run { tracks[track.id].video = number + 1 }
      }
    }
    return tracks
  }

  /// kino.pub writes one setlist for the whole title, and a concert of several videos
  /// starts its times again at zero for each («(00:00) Overture - Version One», then
  /// «(00:00) … - Version Two»), so the timed songs are cut where the time goes back and
  /// the n-th run is the n-th video's. Runs that do not come out one per video are a slip
  /// in hand-typed times, and then no song is tied to a video. One run is the first video's.
  private static func timedRuns(_ tracks: [SetlistTrack]) -> [[SetlistTrack]] {
    var runs: [[SetlistTrack]] = []
    for track in tracks {
      guard let start = track.startTime else { continue }
      if let last = runs.last?.last?.startTime, start > last {
        runs[runs.count - 1].append(track)
      } else {
        runs.append([track])
      }
    }
    return runs
  }

  /// The songs that are chapters of one of the concert's videos (`number`, 1-based).
  static func chapters(of mediaItem: MediaItem, video number: Int) -> [SetlistTrack] {
    let run = tracks(of: mediaItem).filter { $0.video == number }
    return run.count >= 2 ? run : []
  }

  /// What Select on the song plays, and from where — YouTube's chapters (Sasha, 2026-11-29):
  /// the song's own video (the page's item when it has one, the numbered version when it has
  /// several), from the song's start. Nil for a song with no time.
  func playback(in mediaItem: MediaItem) -> (item: any PlayableItem, start: TimeInterval)? {
    guard let startTime, let video else { return nil }
    if (mediaItem.videos?.count ?? 0) <= 1 { return (mediaItem, startTime) }
    guard let variant = mediaItem.playbackVariants.first(where: {
      $0.mediaId == mediaItem.id && $0.number == video
    }) else { return nil }
    return (variant, startTime)
  }

  /// Opens the player at the song (`playback(in:)`) through `open`, the page's own way to the
  /// player: a pushed route on iOS and tvOS, the player window on the Mac.
  @MainActor
  func play(in mediaItem: MediaItem, open: (any PlayableItem) -> Void) {
    guard let playback = playback(in: mediaItem) else { return }
    PlaybackSession.shared.start(itemID: playback.item.id, at: playback.start)
    open(playback.item)
  }
}

/// A frame of a kino.pub video at any moment: a video's `thumbnail` is
/// `…/thumb/<a>/<bb>/<hash>/<time in ms>/<width>.jpg`, and the CDN answers any time and any
/// width with that moment's frame (measured 2026-11-09: 61 000 and 61 500 differ, 1280 gives
/// 1280×721). kpapp builds its history stills the same way. Nil for any other shape.
enum KinoPubFrame {
  static func url(thumbnail: String, at seconds: TimeInterval, width: Int) -> URL? {
    guard var components = URLComponents(string: thumbnail) else { return nil }
    var parts = components.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard parts.count >= 3, parts.contains("thumb"),
          Int(parts[parts.count - 2]) != nil,
          parts[parts.count - 1].hasSuffix(".jpg") else { return nil }
    parts[parts.count - 2] = String(Int((seconds * 1000).rounded()))
    parts[parts.count - 1] = "\(width).jpg"
    components.path = parts.joined(separator: "/")
    return components.url
  }
}

#if !os(tvOS)
/// A concert's songs, right under its videos, as Music's Top Songs shelf: columns of
/// `rowsPerColumn` rows, numbered down each column, paging sideways. A column is two of the
/// page's poster columns wide (`ShelfMetrics.posters`), so the shelf sits on the same grid as
/// the poster shelves below it; on a phone's three poster columns it is the whole width but a
/// peek of the next. Rows are text only; a song with a time plays from it (`onPlay`), as
/// YouTube's chapters (Sasha, 2026-11-29).
struct MediaItemSetlistSection: View {
  let tracks: [SetlistTrack]
  /// Each row leads with its song's album cover, as Music's Top Songs (Sasha, 2026-12-06).
  var showsArtwork: Bool = false
  /// Select on a song with a time (`SetlistTrack.isPlayable`).
  var onPlay: (SetlistTrack) -> Void = { _ in }

  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var containerWidth: CGFloat = 0

  /// Music's Top Songs and the tvOS setlist's four across.
  static let rowsPerColumn = 4

  private var metrics: ShelfMetrics { .posters(width: containerWidth, typeSize: typeSize) }

  /// `containerRelativeFrame`'s count and span for one column: two poster columns, or on a
  /// phone (fewer than four) all but a sixth, so the next column shows at the edge.
  private var frame: (count: Int, span: Int) {
    let columns = metrics.columns
    return columns >= 4 ? (columns, 2) : (columns * 2, columns * 2 - 1)
  }

  private var columns: [ArraySlice<SetlistTrack>] {
    let rows = Self.rowsPerColumn
    return stride(from: 0, to: tracks.count, by: rows).map {
      tracks[$0..<min($0 + rows, tracks.count)]
    }
  }

  var body: some View {
    if !tracks.isEmpty {
      // Every row keeps the second line when any song has one, so the columns stay one grid.
      let reservesSubtitle = tracks.contains { $0.detail != nil }
      let widestNumber = tracks.last?.number ?? ""
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        MediaItemSectionHeader("MediaItem_Setlist")
        ScrollView(.horizontal, showsIndicators: false) {
          LazyHStack(alignment: .top, spacing: metrics.gutter) {
            ForEach(columns, id: \.startIndex) { column in
              VStack(alignment: .leading, spacing: 0) {
                ForEach(column) { track in
                  SetlistRow(track: track,
                             widestNumber: widestNumber,
                             reservesSubtitle: reservesSubtitle,
                             showsArtwork: showsArtwork,
                             showsDivider: track.id != column.last?.id,
                             onPlay: onPlay)
                }
              }
              .containerRelativeFrame(.horizontal,
                                      count: frame.count,
                                      span: frame.span,
                                      spacing: metrics.gutter)
            }
          }
          .scrollTargetLayout()
          .pageSafeAreaPadding(fallback: MediaItemLayout.horizontalInset)
          .padding(.vertical, MediaItemLayout.railPadding)
        }
        .horizontalPagingArrows()
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollTargetBehavior(.viewAligned)
      }
      .onGeometryChange(for: CGFloat.self) { proxy in
        proxy.size.width
      } action: { width in
        if width > 0 { containerWidth = width }
      }
    }
  }
}

/// «[cover]  1.  Distance / 07:14 · Album» — Music's Top Songs row: the album cover first
/// (`showsArtwork`), the number quiet in a column as wide as the longest one, so the names
/// line up; the name on one line, the line under it on one, and a hairline under the text.
/// Its menu opens the song in Apple Music.
private struct SetlistRow: View {
  let track: SetlistTrack
  let widestNumber: String
  let reservesSubtitle: Bool
  let showsArtwork: Bool
  let showsDivider: Bool
  let onPlay: (SetlistTrack) -> Void

  @Environment(\.openURL) private var openURL
  /// Music's song-row cover, with the text size.
#if os(macOS)
  @ScaledMetric(relativeTo: .body) private var artworkSide: CGFloat = 36
#else
  @ScaledMetric(relativeTo: .body) private var artworkSide: CGFloat = 44
#endif

  var body: some View {
    Group {
      if track.isPlayable {
        // A plain button, as Music's song rows: the row as it was, the whole of it the target.
        Button { onPlay(track) } label: { row }
          .buttonStyle(.plain)
          .accessibilityAddTraits(.startsMediaSession)
      } else {
        row
      }
    }
    .contextMenu {
      if let link = track.song?.appleMusic {
        Button { openURL(link) } label: {
          Label("MediaItem_OpenInAppleMusic", systemImage: "music.note")
        }
      }
    }
  }

  private var row: some View {
    HStack(alignment: .center, spacing: 12) {
      if showsArtwork {
        artwork
      }
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text(widestNumber)
          .hidden()
          .overlay(alignment: .trailing) {
            Text(track.number).foregroundStyle(.secondary)
          }
          .monospacedDigit()
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 0) {
          VStack(alignment: .leading, spacing: 2) {
            Text(track.title)
              .foregroundStyle(Color.Piratic.text)
            if reservesSubtitle {
              Text(track.detail ?? " ")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
          }
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 8)
          Divider().opacity(showsDivider ? 1 : 0)
        }
      }
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel([track.number, track.title, track.detail].compactMap { $0 }.joined(separator: " "))
  }

  /// The album cover; a quiet note plate while it comes and where Apple Music has none.
  private var artwork: some View {
    let shape = RoundedRectangle(cornerRadius: artworkSide * 0.12, style: .continuous)
    return CachedRemoteImage(url: track.song?.artwork,
                             size: CGSize(width: artworkSide, height: artworkSide)) {
      notePlate
    } failure: {
      notePlate
    }
    .frame(width: artworkSide, height: artworkSide)
    .clipShape(shape)
    .overlay(shape.strokeBorder(.quaternary, lineWidth: 0.5))
    .accessibilityHidden(true)
  }

  private var notePlate: some View {
    Rectangle()
      .fill(.fill.tertiary)
      .overlay {
        Image(systemName: "music.note")
          .font(.body)
          .foregroundStyle(.tertiary)
      }
  }
}
#endif

// MARK: - Performers

/// One person or group on a concert's line-up rail (Sasha, 2026-12-06: «и артистов понять
/// сможем и отличить музыкальную группу, а значит выводить как актёров красиво»): the
/// artist first, then a group's members now, then its members before, each with what they
/// play and, for one who left, their years. From `ConcertMusic` (MusicBrainz, photos and
/// Russian names from Wikidata). tvOS draws the same people in `MediaItemTVSections.performers`.
struct ConcertPerformer: Identifiable, Hashable {
  let id: String
  let name: String
  let photo: URL?
  let caption: String?
  /// Spellings the person page looks them up by (the source's own, then the Russian).
  let catalogNames: [String]

  /// The rail: nothing for an artist alone without a face (one initials circle says nothing
  /// the hero does not).
  static func performers(_ music: ConcertMusic?) -> [ConcertPerformer] {
    guard let music, let artist = music.artist else { return [] }
    let russian = AppLanguage.resolvedStoredCode() == "ru"
    func shown(_ name: String, _ localized: String?) -> String {
      if russian, let localized, !localized.isEmpty { return localized }
      return name
    }
    var list = [ConcertPerformer(
      id: "artist", name: shown(artist.name, artist.localizedName), photo: artist.image,
      caption: (artist.kind == .group ? "MediaItem_PerformerGroup" : "MediaItem_PerformerArtist").localized,
      catalogNames: [artist.name, artist.localizedName].compactMap { $0 })]
    let members = music.members.filter(\.isCurrent) + music.members.filter { !$0.isCurrent }
    for member in members.prefix(maxMembers) {
      list.append(ConcertPerformer(
        id: member.mbid, name: shown(member.name, member.localizedName), photo: member.image,
        caption: caption(member, russian: russian),
        catalogNames: [member.name, member.localizedName].compactMap { $0 }))
    }
    if list.count == 1 && artist.image == nil { return [] }
    return list
  }

  /// A long-lived band lists dozens who came and went.
  static let maxMembers = 24

  /// «вокал, гитара» — two at most; «гитара · 1992–2014» for one who left.
  static func caption(_ member: ConcertMusic.Member, russian: Bool) -> String? {
    var roles: [String] = []
    for role in member.roles {
      let name = russian ? (russianRoles[role.lowercased()] ?? role) : englishRole(role)
      if !roles.contains(name) { roles.append(name) }
    }
    var parts: [String] = []
    if !roles.isEmpty { parts.append(roles.prefix(2).joined(separator: ", ")) }
    if !member.isCurrent, let years = years(member) { parts.append(years) }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// «1992–2014», «–2014», «1992–»; years only.
  static func years(_ member: ConcertMusic.Member) -> String? {
    let begin = member.begin.map { String($0.prefix(4)) }
    let end = member.end.map { String($0.prefix(4)) }
    guard begin != nil || end != nil else { return nil }
    if begin == end { return begin }
    return "\(begin ?? "")–\(end ?? "")"
  }

  /// MusicBrainz's «drums (drum set)» → «drums».
  private static func englishRole(_ role: String) -> String {
    role.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
  }

  /// MusicBrainz's instrument names, the common ones, as a Russian line-up says them.
  static let russianRoles: [String: String] = [
    "lead vocals": "вокал", "vocals": "вокал", "background vocals": "бэк-вокал",
    "guitar": "гитара", "electric guitar": "гитара", "lead guitar": "соло-гитара",
    "rhythm guitar": "ритм-гитара", "acoustic guitar": "акустическая гитара",
    "bass guitar": "бас-гитара", "electric bass guitar": "бас-гитара", "bass": "бас",
    "double bass": "контрабас", "drums (drum set)": "ударные", "drums": "ударные",
    "drum set": "ударные", "percussion": "перкуссия", "keyboard": "клавишные",
    "keyboards": "клавишные", "piano": "фортепиано", "synthesizer": "синтезатор",
    "organ": "орган", "violin": "скрипка", "viola": "альт", "cello": "виолончель",
    "saxophone": "саксофон", "trumpet": "труба", "trombone": "тромбон", "flute": "флейта",
    "clarinet": "кларнет", "harmonica": "губная гармошка", "banjo": "банджо",
    "mandolin": "мандолина", "accordion": "аккордеон", "turntables": "вертушки",
    "programming": "программирование", "sampler": "сэмплер", "harp": "арфа",
  ]

  /// The person page for this performer, from the concert's page.
  func person(sourceItemID: Int) -> MediaPerson {
    MediaPerson(name: name, role: .actor, photoURL: photo, catalogNames: catalogNames, sourceItemID: sourceItemID)
  }
}

#if !os(tvOS)
/// A concert's line-up on the cast rail's round portraits (`ConcertPerformer`), right under
/// the set list. Each one opens its person page.
struct MediaItemPerformersSection: View {
  let performers: [ConcertPerformer]
  /// «Состав» for a group, «Исполнитель» for a person.
  let isGroup: Bool
  let mediaItemID: Int
  let linkProvider: NavigationLinkProvider
  @Environment(\.mediaNavigation) private var mediaNavigation

  var body: some View {
    if !performers.isEmpty {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        MediaItemSectionHeader(LocalizedStringKey(isGroup ? "MediaItem_LineUp" : "MediaItem_Performers"))
        ScrollView(.horizontal, showsIndicators: false) {
          LazyHStack(alignment: .top, spacing: MediaItemCastSection.spacing) {
            ForEach(performers) { performer in
              let person = performer.person(sourceItemID: mediaItemID)
              let route = linkProvider.person(for: person)
              NavigationLink(value: route) {
                CastPortraitView(person: person, member: CastMember(name: performer.name, character: performer.caption))
              }
              .railCardInnerControl()
              .keyboardFocusCard(performer.id) { mediaNavigation?(route) }
              .buttonStyle(PortraitButtonStyle())
            }
          }
          .pageMarginPadding(fallback: MediaItemLayout.horizontalInset)
          .padding(.vertical, MediaItemCastSection.focusPadding)
        }
        .keyboardFocusRail()
        .horizontalPagingArrows(artwork: CastPortraitView.railArtwork)
      }
    }
  }
}
#endif

#if !os(tvOS)
// MARK: - Record

/// The record a concert came out as (MusicBrainz) and what people make of it, scout #108
/// (Sasha, 2026-12-06: «Альбомы: Metacritic, когда он есть, позже Discogs. Рейтинг
/// MusicBrainz только если у него хотя бы 5–10 голосов… Концерты: звёзды не придумываем…
/// просмотры на YouTube»). The Metascore joins the page's ratings (`withConcertRatings`);
/// here stand the album with its cover, Discogs' and MusicBrainz's community averages (the
/// worker sends them only from five voters), ListenBrainz plays, and a recording's views
/// on YouTube, which a taped concert has instead of a score. Rows open their source.
struct MediaItemRecordSection: View {
  let release: ConcertMusic.Release?
  @Environment(\.openURL) private var openURL
  @ScaledMetric(relativeTo: .body) private var coverSide: CGFloat = 72

  var body: some View {
    if let release, hasContent(release) {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        MediaItemSectionHeader(LocalizedStringKey(release.isLive ? "MediaItem_LiveAlbum" : "MediaItem_Album"))
        VStack(alignment: .leading, spacing: 0) {
          if !release.title.isEmpty {
            row(url: release.musicBrainz) { album(release) }
          }
          if let video = release.video {
            row(url: video.url) { videoLine(video) }
          }
        }
        .pageMarginPadding(fallback: MediaItemLayout.horizontalInset)
      }
    }
  }

  private func hasContent(_ release: ConcertMusic.Release) -> Bool {
    !release.title.isEmpty || release.video != nil
  }

  private func row<Content: View>(url: URL?, @ViewBuilder content: () -> Content) -> some View {
    Button { if let url { openURL(url) } } label: {
      content()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(url == nil)
  }

  private func album(_ release: ConcertMusic.Release) -> some View {
    HStack(alignment: .center, spacing: 12) {
      cover(release.cover)
      VStack(alignment: .leading, spacing: 3) {
        Text(release.title)
          .font(.headline)
          .foregroundStyle(Color.Piratic.text)
          .lineLimit(2)
        if let year = release.date?.prefix(4), !year.isEmpty {
          Text(String(year)).font(.subheadline).foregroundStyle(.secondary)
        }
        let facts = Self.facts(release)
        if !facts.isEmpty {
          Text(facts.joined(separator: " · "))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .contentTransition(.numericText())
        }
      }
    }
    .accessibilityElement(children: .combine)
  }

  /// «Discogs 4,5 (12) · MusicBrainz 4,8 (7) · TheAudioDB 8,4 (6) · Прослушивания 87»: numbers in the user's own format.
  static func facts(_ release: ConcertMusic.Release) -> [String] {
    var facts: [String] = []
    func score(_ name: String, _ score: ConcertMusic.Release.Score?) {
      guard let score, score.value > 0 else { return }
      let value = score.value.formatted(.number.precision(.fractionLength(1)))
      if let votes = score.votes, votes > 0 {
        facts.append("\(name) \(value) (\(votes.formatted()))")
      } else {
        facts.append("\(name) \(value)")
      }
    }
    score("Discogs", release.discogs)
    score("MusicBrainz", release.musicBrainzRating)
    score("TheAudioDB", release.audioDB)
    if let listens = release.listens, listens > 0 {
      facts.append(String(format: "MediaItem_RecordListens %@".localized,
                          listens.formatted(.number.notation(.compactName))))
    }
    return facts
  }

  private func videoLine(_ video: ConcertMusic.Release.Video) -> some View {
    HStack(alignment: .center, spacing: 12) {
      Image(systemName: "play.rectangle.fill")
        .font(.title2)
        .foregroundStyle(.secondary)
        .frame(width: coverSide)
      VStack(alignment: .leading, spacing: 3) {
        Text(video.title ?? "YouTube")
          .font(.headline)
          .foregroundStyle(Color.Piratic.text)
          .lineLimit(2)
        let line = [video.channel,
                    video.views.map { String(format: "MediaItem_RecordViews %@".localized,
                                             $0.formatted(.number.notation(.compactName))) }]
          .compactMap { $0 }
        if !line.isEmpty {
          Text(line.joined(separator: " · "))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
    }
    .accessibilityElement(children: .combine)
  }

  private func cover(_ url: URL?) -> some View {
    let shape = RoundedRectangle(cornerRadius: coverSide * 0.08, style: .continuous)
    return CachedRemoteImage(url: url, size: CGSize(width: coverSide, height: coverSide)) {
      plate
    } failure: {
      plate
    }
    .frame(width: coverSide, height: coverSide)
    .clipShape(shape)
    .overlay(shape.strokeBorder(.quaternary, lineWidth: 0.5))
    .accessibilityHidden(true)
  }

  private var plate: some View {
    Rectangle()
      .fill(.fill.tertiary)
      .overlay {
        Image(systemName: "opticaldisc").font(.title2).foregroundStyle(.tertiary)
      }
  }
}

#endif

// MARK: - Awards

/// One festival or prize and everything the title won or was nominated for there.
struct AwardGroup: Identifiable, Hashable {
  var id: String { name }
  let name: String
  let logo: URL?
  /// Wins first, each part newest first.
  let entries: [Award]

  var wins: Int { entries.filter(\.won).count }
  var major: Bool { entries.contains(where: \.major) }

  /// Grouped by the award's name, in the order the busiest groups come first (most wins,
  /// then most nominations), as the reference designs order them (Sasha, 2026-11-29); the
  /// prizes people know before IMDb's long tail.
  static func groups(_ awards: [Award]) -> [AwardGroup] {
    var order: [String] = []
    var byName: [String: [Award]] = [:]
    for award in awards {
      if byName[award.name] == nil { order.append(award.name) }
      byName[award.name, default: []].append(award)
    }
    return order.map { name in
      // Wins first, then the newest (Sasha, 2026-11-30: «в начале победы показывать»).
      let entries = (byName[name] ?? []).sorted {
        ($0.won ? 1 : 0, $0.year ?? 0) > ($1.won ? 1 : 0, $1.year ?? 0)
      }
      return AwardGroup(name: name, logo: entries.lazy.compactMap(\.logo).first, entries: entries)
    }
    .sorted { ($0.major ? 1 : 0, $0.wins, $0.entries.count) > ($1.major ? 1 : 0, $1.wins, $1.entries.count) }
  }

  /// "2024 · Победа: Лучший фильм" — the year, the outcome, the category.
  static func line(_ award: Award) -> String {
    let outcome = (award.won ? "MediaItem_AwardWinner" : "MediaItem_AwardNominee").localized
    let what = award.nominationName.map { "\(outcome): \($0)" } ?? outcome
    return [award.year.map(String.init), what].compactMap { $0 }.joined(separator: " · ")
  }
}

/// kino.pub's own award collections (categories «Премия «Оскар»» and «Кино-фестивали» in
/// `collection-categories.json`, snapshot 2026-09-27), read as awards under Kinopoisk's
/// names so they group with its list. By id: the collection titles are prose
/// («Оскар 2017. Номинация «Лучший фильм»»), and eighteen fixed ids are plainer than a parser.
enum KinopubAwardCollections {
  private static let oscar = "Оскар"
  private static let cannes = "Каннский кинофестиваль"

  /// id → (award, category, ceremony year, won).
  static let table: [Int: (String, String?, Int?, Bool)] = [
    10: (oscar, "Лучший фильм", nil, true),
    119: (oscar, "Лучший фильм", 2016, false),
    123: (oscar, "Лучший документальный фильм", 2016, false),
    133: (oscar, "Лучший анимационный фильм", 2016, false),
    136: (oscar, "Лучший анимационный фильм", nil, true),
    190: (oscar, "Лучшая мужская роль", nil, true),
    191: (oscar, "Лучшая женская роль", nil, true),
    317: (oscar, "Лучший фильм на иностранном языке", 2017, false),
    318: (oscar, "Лучший фильм", 2017, false),
    319: (oscar, "Лучший анимационный фильм", 2017, false),
    509: (oscar, "Лучший фильм", 2018, false),
    510: (oscar, "Лучший анимационный фильм", 2018, false),
    11: (cannes, "Золотая пальмовая ветвь", nil, true),
    20: (cannes, "Большой приз жюри", nil, true),
    88: ("Венецианский кинофестиваль", nil, nil, true),
    89: ("Сандэнс", nil, nil, true),
    90: ("Сезар", nil, nil, true),
    91: ("Берлинский кинофестиваль", "Золотой медведь", nil, true),
  ]

  static func awards(collectionIDs: [Int]) -> [Award] {
    collectionIDs.compactMap { id in
      table[id].map { Award(name: $0.0, nominationName: $0.1, year: $0.2, won: $0.3) }
    }
  }
}

/// One card of the awards row: a single award, or a prize that gave the title many
/// (Sasha, 2026-11-30: «объединять только по тем где много всего»).
enum AwardRowItem: Identifiable, Hashable {
  case single(Award)
  case group(AwardGroup)

  /// A prize with this many entries or more is one card; fewer stay one card each.
  static let groupThreshold = 3

  var id: String {
    switch self {
    case .single(let award): "\(award.name)|\(award.year ?? 0)|\(award.nominationName ?? "")|\(award.won)|\(award.persons.joined(separator: ","))"
    case .group(let group): "group|\(group.name)"
    }
  }

  private var won: Bool {
    switch self {
    case .single(let award): award.won
    case .group(let group): group.wins > 0
    }
  }

  private var major: Bool {
    switch self {
    case .single(let award): award.major
    case .group(let group): group.major
    }
  }

  private var year: Int {
    switch self {
    case .single(let award): award.year ?? 0
    case .group(let group): group.entries.compactMap(\.year).max() ?? 0
    }
  }

  /// The prizes people know first (IMDb adds hundreds of critics' circles), then wins, then
  /// the newest; a busier prize before a single award of the same year
  /// (Sasha, 2026-11-30: «по времени… и в начале победы показывать»).
  static func items(_ awards: [Award]) -> [AwardRowItem] {
    let groups = AwardGroup.groups(awards)
    var items: [AwardRowItem] = []
    for group in groups {
      if group.entries.count >= groupThreshold {
        items.append(.group(group))
      } else {
        items += group.entries.map(AwardRowItem.single)
      }
    }
    return items.enumerated().sorted { a, b in
      if a.element.major != b.element.major { return a.element.major }
      if a.element.won != b.element.won { return a.element.won }
      if a.element.year != b.element.year { return a.element.year > b.element.year }
      return a.offset < b.offset
    }
    .map(\.element)
  }
}

/// «Награды и фестивали»: a card for each award, wins first and newest first, a prize with
/// many entries as one card; the header opens every award grouped by prize. Kinopoisk's
/// list through the worker (everyone), or the viewer's own Kinopoisk key.
struct MediaItemAwardsSection: View {
  let awards: [Award]
  /// The awards page (`Route.awards`). Nil: a plain header.
  var destination: (any Hashable)? = nil

  private var items: [AwardRowItem] { AwardRowItem.items(awards) }

  /// As tall as a summary card with four rows when a prize card needs them; three when every
  /// card is a single award — its tallest content: the category on two lines and who on one
  /// (`AwardCard`), so the card's bottom and padding are never cut (Sasha, 2026-12-05).
  private var railHeight: CGFloat {
    let grouped = items.contains { if case .group = $0 { true } else { false } }
    return SummaryStyleCard<EmptyView, EmptyView>.railHeight(markedRows: grouped ? 4 : AwardCard.maxRows)
  }

  var body: some View {
    if !awards.isEmpty {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        MediaItemSectionHeader("MediaItem_AwardsAndFestivals", count: String(awards.count),
                               destination: destination)
        BlockRail(height: railHeight, inset: MediaItemLayout.horizontalInset) {
          ForEach(items) { item in
            switch item {
            case .single(let award): AwardCard(award: award)
            case .group(let group): AwardGroupCard(group: group)
            }
          }
        }
      }
    }
  }
}

/// One award: the prize's mark, its name, the year; what was won or nominated, and who.
private struct AwardCard: View {
  let award: Award

  /// The most lines under the header: two for the category, one for who.
  static let maxRows = 3

  var body: some View {
    SummaryStyleCard(Text(verbatim: award.name), subtitle: award.year.map(String.init),
                     mark: AwardMark(logo: award.logo, won: award.won,
                                     height: ScoreSummaryMetrics.gauge * 0.8)) {
      VStack(alignment: .leading, spacing: ScoreSummaryMetrics.rowSpacing) {
        Text(verbatim: AwardGroupCard.what(award))
          .foregroundStyle(award.won ? Color.primary : Color.secondary)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
        if !award.persons.isEmpty {
          Text(verbatim: award.persons.joined(separator: ", "))
            .foregroundStyle(Color.secondary)
            .lineLimit(1)
        }
      }
    }
    .accessibilityElement(children: .combine)
  }
}

#if !os(tvOS)
/// Every award, grouped by prize — the busiest prizes first, each newest first with wins
/// before nominations. What the row's header opens. A plain grouped form, the system's own
/// sections, separators and header style (Sasha, 2026-12-05: every prize alike, rows on the
/// header's x, no counters, wins and nominations in one text style, a win marked by a trophy).
struct MediaItemAwardsPage: View {
  let payload: TitleAwards

  private var groups: [AwardGroup] { AwardGroup.groups(payload.awards) }

  var body: some View {
    Form {
      ForEach(groups) { group in
        Section {
          ForEach(Array(group.entries.enumerated()), id: \.offset) { _, award in
            AwardPageRow(award: award)
          }
        } header: {
          Text(verbatim: group.name)
            .textCase(nil)
        }
      }
    }
    .formStyle(.grouped)
    .navigationTitle(Text("MediaItem_AwardsAndFestivals"))
#if os(iOS) || os(visionOS)
    .navigationBarTitleDisplayMode(.inline)
#endif
  }
}

/// The category, then the year and who; the outcome on the trailing side in the same
/// secondary style for both, a win with a trophy.
private struct AwardPageRow: View {
  let award: Award

  private var outcome: String {
    (award.won ? "MediaItem_AwardWinner" : "MediaItem_AwardNominee").localized
  }

  private var details: String? {
    let parts = [award.year.map(String.init), award.persons.isEmpty ? nil : award.persons.joined(separator: ", ")]
      .compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  var body: some View {
    LabeledContent {
      if award.won {
        Label {
          Text(verbatim: outcome)
        } icon: {
          Image(systemName: "trophy.fill")
            .foregroundStyle(.yellow)
        }
      } else {
        Text(verbatim: outcome)
      }
    } label: {
      Text(verbatim: award.nominationName ?? outcome)
      if let details {
        Text(verbatim: details)
      }
    }
    .accessibilityElement(children: .combine)
  }
}
#endif

// MARK: - Cards dressed as «Зрители» / «Критики»

/// The page's glance cards in the dress of the viewers' and critics' cards
/// (`ScoreSummaryCard`): its platter, padding and width; its header — a large mark where the
/// gauge stands, the title in its title font, the subtitle in secondary running text; and
/// its rows in the same running text, the value in the text colour, the label secondary
/// (Sasha, 2026-11-30: the reviews block is the pattern for every card on the page).
struct SummaryStyleCard<Mark: View, Content: View>: View {
  let title: Text
  var subtitle: String? = nil
  /// The gauge's place. `nil` leaves the header to the title and subtitle.
  var mark: Mark?
  @ViewBuilder var content: () -> Content

  @State private var hovered = false

  private typealias M = ScoreSummaryMetrics
  private var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: M.cornerRadius, style: .continuous)
  }

  init(_ title: Text, subtitle: String? = nil, mark: Mark, @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.subtitle = subtitle
    self.mark = mark
    self.content = content
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
        .padding(.bottom, mark == nil ? M.rowSpacing : M.headerGap)
      content()
      Spacer(minLength: 0)
    }
    .font(Font(M.bodyFont))
    .padding(M.padding)
    .frame(width: M.cardWidth, alignment: .leading)
    .frame(maxHeight: .infinity, alignment: .top)
    .background {
      ZStack {
        shape.fill(.regularMaterial)
        shape.fill(Color.primary.opacity(hovered ? 0.06 : 0))
      }
    }
    .contentShape(shape)
#if !os(tvOS)
    .onHover { inside in
      withAnimation(.easeOut(duration: 0.15)) { hovered = inside }
    }
#endif
  }

  private var header: some View {
    HStack(alignment: .center, spacing: M.columnSpacing * 1.4) {
      if let mark {
        mark
          .frame(width: M.gauge, height: M.gauge)
      }
      VStack(alignment: .leading, spacing: 2) {
        title
          .font(M.titleFont)
          .foregroundStyle(Color.primary)
          .lineLimit(2)
        if let subtitle {
          // One line when it fits, else each « · » part on a line of its own — the viewers'
          // card's subtitle rule (Sasha, 2026-11-29).
          ViewThatFits(in: .horizontal) {
            Text(verbatim: subtitle)
            Text(verbatim: subtitle.replacingOccurrences(of: " · ", with: "\n"))
              .lineLimit(2)
          }
          .foregroundStyle(Color.secondary)
        }
      }
      Spacer(minLength: 0)
    }
    .frame(height: mark == nil ? nil : M.gauge)
    .accessibilityElement(children: .combine)
  }

  /// A rail of these as tall as a summary card with `rows` rows under a marked header —
  /// the viewers' card's own height formula, so the two blocks share a rhythm.
  static func railHeight(markedRows rows: Int) -> CGFloat {
    ceil(M.contentHeight(rows: rows, tones: 0) + M.padding * 2)
  }
}

extension SummaryStyleCard where Mark == EmptyView {
  init(_ title: Text, subtitle: String? = nil, @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.subtitle = subtitle
    self.mark = nil
    self.content = content
  }
}

/// «ещё N», the summary card's way of saying the rest is behind a tap.
struct SummaryStyleMore: View {
  let count: Int

  var body: some View {
    Text(String(format: "MediaItem_AwardMore".localized, count))
      .foregroundStyle(Color.secondary)
  }
}

struct AwardGroupCard: View {
  let group: AwardGroup

  private var subtitle: String { Self.counts(group) }

  /// «наград: 7 · номинаций: 6».
  static func counts(_ group: AwardGroup) -> String {
    let nominations = group.entries.count - group.wins
    return [group.wins > 0 ? String(format: "MediaItem_AwardWins".localized, group.wins) : nil,
            nominations > 0 ? String(format: "MediaItem_AwardNominations".localized, nominations) : nil]
      .compactMap { $0 }
      .joined(separator: " · ")
  }

  var body: some View {
    SummaryStyleCard(Text(verbatim: group.name), subtitle: subtitle,
                     mark: AwardMark(logo: group.logo, won: group.wins > 0,
                                     height: ScoreSummaryMetrics.gauge * 0.8)) {
      // As many lines as the rail's height holds; the rest is «ещё N» and the popup.
      ViewThatFits(in: .vertical) {
        ForEach(Array(stride(from: min(group.entries.count, 4), through: 1, by: -1)), id: \.self) { count in
          lines(count)
        }
      }
    }
    .expandsIntoInfoPopup(title: Text(verbatim: group.name)) {
      VStack(alignment: .leading, spacing: 12) {
        AwardMark(logo: group.logo, won: group.wins > 0, height: 56)
        ForEach(Array(group.entries.enumerated()), id: \.offset) { _, award in
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: AwardGroup.line(award))
              .font(InfoPopupMetrics.bodyFont.weight(award.won ? .semibold : .regular))
              .foregroundStyle(award.won ? Color.Piratic.text : Color.Piratic.subtitle)
            if !award.persons.isEmpty {
              Text(verbatim: award.persons.joined(separator: ", "))
                .font(InfoPopupMetrics.bodyFont)
                .foregroundStyle(.secondary)
            }
          }
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityElement(children: .combine)
        }
      }
    }
  }
}

extension AwardGroupCard {
  /// The year in the value column, what was won or nominated beside it — wins in the text
  /// colour, nominations secondary, as the summary card's faint rows.
  fileprivate func lines(_ count: Int) -> some View {
    VStack(alignment: .leading, spacing: ScoreSummaryMetrics.rowSpacing) {
      Grid(alignment: .leadingFirstTextBaseline,
           horizontalSpacing: ScoreSummaryMetrics.columnSpacing,
           verticalSpacing: ScoreSummaryMetrics.rowSpacing) {
        ForEach(Array(group.entries.prefix(count).enumerated()), id: \.offset) { _, award in
          GridRow {
            Text(verbatim: award.year.map(String.init) ?? "—")
              .monospacedDigit()
              .foregroundStyle(award.won ? Color.primary : Color.secondary)
            Text(verbatim: Self.what(award))
              .foregroundStyle(award.won ? Color.primary : Color.secondary)
              .lineLimit(2)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      if group.entries.count > count {
        SummaryStyleMore(count: group.entries.count - count)
      }
    }
  }

  /// "Победа: Лучший фильм" — the line without its year, which has a column of its own.
  static func what(_ award: Award) -> String {
    let outcome = (award.won ? "MediaItem_AwardWinner" : "MediaItem_AwardNominee").localized
    return award.nominationName.map { "\(outcome): \($0)" } ?? outcome
  }
}

/// The award's own mark where Kinopoisk keeps one, else the system laurels around a trophy:
/// filled for a win, outlined for nominations only.
struct AwardMark: View {
  let logo: URL?
  let won: Bool
  var height: CGFloat = 36

  var body: some View {
    Group {
      if let logo {
        // Kinopoisk's marks are square pictures on their own dark ground (the gold Oscar on
        // #232323), so they are a tile, like the services' logos in «Где смотреть».
        CachedRemoteImage(url: logo, size: CGSize(width: height, height: height), contentMode: .fill,
                          placeholder: { laurels }, failure: { laurels })
          .frame(width: height, height: height)
          .clipShape(RoundedRectangle(cornerRadius: height * 0.22, style: .continuous))
      } else {
        laurels
      }
    }
    .accessibilityHidden(true)
  }

  private var laurels: some View {
    HStack(spacing: 2) {
      Image(systemName: "laurel.leading")
      Image(systemName: won ? "trophy.fill" : "trophy")
        .font(.system(size: height * 0.42))
      Image(systemName: "laurel.trailing")
    }
    .font(.system(size: height * 0.75, weight: .regular))
    .foregroundStyle(Color.Piratic.subtitle)
    .frame(height: height)
  }
}

// MARK: - Photos

struct MediaItemPhotosSection: View {
  let stills: [StillImage]
  /// The gallery's bar: the title's name over the pictures' source.
  var title: String? = nil
#if os(tvOS)
  @State private var selectedStill: StillImage?
#else
  @State private var galleryOpen = false
  @State private var galleryIndex = 0
  @Namespace private var galleryNamespace
#endif

  var body: some View {
    if !stills.isEmpty {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        MediaItemSectionHeader("Photos")
        ScrollViewReader { proxy in
          ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Self.spacing) {
              ForEach(stills.indices, id: \.self) { index in
                let still = stills[index]
                Button {
#if os(tvOS)
                  selectedStill = still
#else
                  galleryIndex = index
                  galleryOpen = true
#endif
                } label: {
                  stillTile(url: still.previewURL ?? still.url)
                }
#if os(tvOS)
                .buttonStyle(.borderless)
#else
                .buttonStyle(.plain)
                .imageGallerySource(index: index, in: galleryNamespace)
#endif
                .id(index)
              }
            }
            .pageMarginPadding(fallback: MediaItemLayout.horizontalInset)
            .padding(.vertical, Self.focusPadding)
          }
          .horizontalPagingArrows()
#if !os(tvOS)
          // The picture the gallery is on stays in view, so it closes back into it.
          .onChange(of: galleryIndex) { _, now in
            guard galleryOpen else { return }
            proxy.scrollTo(now, anchor: .center)
          }
#endif
        }
      }
#if os(tvOS)
      .sheet(item: $selectedStill) { still in
        CachedRemoteImage(
          url: still.url,
          contentMode: .fit,
          placeholder: { ProgressView() },
          // Not a second spinner: a still that failed must stop looking like one still loading.
          failure: {
            Image(systemName: "photo.badge.exclamationmark")
              .font(.largeTitle)
              .foregroundStyle(.secondary)
          }
        )
      }
#else
      // Swiped, zoomed, out of the tapped picture (Sasha, 2026-11-30).
      .imageGallery(isPresented: $galleryOpen,
                    images: stills.map { GalleryImage(url: $0.url, previewURL: $0.previewURL) },
                    index: $galleryIndex,
                    title: title,
                    subtitle: stills.first?.source,
                    transition: galleryNamespace)
#endif
    }
  }

  private func stillTile(url: URL?) -> some View {
    CachedRemoteImage(
      url: url,
      contentMode: .fill,
      placeholder: { Color.Piratic.selectionBackground },
      failure: { Color.Piratic.selectionBackground }
    )
    .frame(width: Self.tileWidth, height: Self.tileWidth * 9 / 16)
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

#if os(tvOS)
  static let spacing: CGFloat = 24
  static let focusPadding: CGFloat = 24
  static let tileWidth: CGFloat = 320
#else
  static let spacing: CGFloat = 12
  static let focusPadding: CGFloat = MediaItemLayout.railPadding
  static let tileWidth: CGFloat = 200
#endif
}

// MARK: - Community vote

/// Thumbs next to Ratings. kino.pub votes are one-shot — highlight sticks, no re-cast.
struct MediaItemCommunityVoteSection: View {
  let likeCount: Int
  let dislikeCount: Int
  let myVote: MediaItemUserVote
  var onVote: (Bool) -> Void

  var body: some View {
    HStack(spacing: MediaItemRatingsSection.spacing) {
      voteButton(up: true)
      voteButton(up: false)
    }
    .pageMarginPadding(fallback: MediaItemLayout.horizontalInset)
#if os(tvOS)
    // Slack for the focus-scale grow, same as the ratings row above.
    .padding(.vertical, DetailTileStyle.focusPadding)
#endif
  }

  private func voteButton(up: Bool) -> some View {
    CommunityVoteButton(up: up,
                        count: up ? likeCount : dislikeCount,
                        active: myVote == (up ? .up : .down),
                        enabled: myVote == .none || myVote == (up ? .up : .down),
                        onVote: { onVote(up) })
  }

#if os(tvOS)
  static let iconSize: CGFloat = 28
#else
  static let iconSize: CGFloat = 16
#endif
}

/// One thumb. The count beside a thumb the viewer just cast is the text colour and
/// springs once; the other count stays secondary.
private struct CommunityVoteButton: View {
  let up: Bool
  let count: Int
  let active: Bool
  let enabled: Bool
  var onVote: () -> Void

  @State private var pulse = false

  var body: some View {
    let symbol = active
      ? (up ? "hand.thumbsup.fill" : "hand.thumbsdown.fill")
      : (up ? "hand.thumbsup" : "hand.thumbsdown")
    let finger: Color = active ? (up ? .green : .red) : .secondary
    Button(action: onVote) {
      HStack(spacing: 8) {
        Image(systemName: symbol)
          .font(.system(size: MediaItemCommunityVoteSection.iconSize, weight: .semibold))
          .foregroundStyle(finger)
        if count > 0 {
          Text("\(count.formatted(.number.grouping(.automatic)))")
            .font(MediaItemRatingsSection.titleFont)
            .foregroundStyle(active ? Color.Piratic.text : Color.Piratic.subtitle)
            .scaleEffect(pulse ? 1.22 : 1)
        }
      }
      .padding(.horizontal, MediaItemRatingsSection.tilePadding)
      .padding(.vertical, MediaItemRatingsSection.tilePadding * 0.7)
      .background(Color.Piratic.selectionBackground.opacity(0.5), in: Capsule(style: .continuous))
    }
    .buttonStyle(DetailTileStyle.buttonStyle)
    .disabled(!enabled)
    .accessibilityLabel(up ? "Like" : "Dislike")
    .onChange(of: active) { _, now in
      guard now else { return }
      withAnimation(.spring(response: 0.22, dampingFraction: 0.5)) { pulse = true }
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(160))
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { pulse = false }
      }
    }
  }
}

//private struct CommunityVoteButtonStyle: ButtonStyle {
//  func makeBody(configuration: Configuration) -> some View {
//    configuration.label
//      .opacity(configuration.isPressed ? 0.85 : 1)
//      .scaleEffect(configuration.isPressed ? 0.98 : 1)
//      .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
//  }
//}

// MARK: - Facts

/// Same shape as `MediaItemReviewsSection`: a horizontal `BlockRail` of `BlockCard`s.
/// Facts have no headline, author or date to lead with — the fact *is* the body — so
/// each card is `FillingText` alone, taking whatever height the rail gives it.
struct MediaItemFactsSection: View {
  let facts: [Fact]

  var body: some View {
    if !facts.isEmpty {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        MediaItemSectionHeader("Facts")
        BlockRail(height: BlockMetrics.textCardHeight,
                  inset: MediaItemLayout.horizontalInset) {
          ForEach(facts) { fact in
            FactCard(fact: fact)
          }
        }
      }
    }
  }
}

/// One fact or goof. A spoiler card starts as its own reveal control — `BlockCard`'s
/// `.interactive` kind, the same "whole card is the control" pattern the ratings and
/// review cards use — and becomes a plain `.flat` card once tapped, in place.
private struct FactCard: View {
  let fact: Fact
  @State private var isRevealed = false

  private var isHidden: Bool { fact.isSpoiler && !isRevealed }

  private var kind: BlockCardKind {
    isHidden ? .interactive(action: { isRevealed = true }) : .flat
  }

  var body: some View {
    BlockCard(kind, width: BlockMetrics.textCardWidth, fillsHeight: true) {
      VStack(alignment: .leading, spacing: 6) {
        if fact.isSpoiler {
          Label("MediaItem_FactSpoiler", systemImage: "eye.slash")
            .font(TypeScale.detailBody.weight(.semibold))
            .foregroundStyle(.secondary)
        }
        if isHidden {
          Spacer(minLength: 0)
          Text("Tap to reveal spoiler")
            .font(TypeScale.detailBody)
            .foregroundStyle(.secondary)
          Spacer(minLength: 0)
        } else {
          FillingText(fact.text, font: TypeScale.detailBody)
            .foregroundStyle(Color.Piratic.text)
        }
      }
    }
  }
}

// MARK: - Ratings and reviews

/// **One block section for both.** What a title scored and what people wrote about it
/// are the same question asked twice, so they are one rail: the ratings card leads,
/// then the review tally, then the reviews themselves — the App Store's shape.
///
/// This replaces the standalone `MediaItemRatingsSection` row on the pointer
/// platforms; that row survives for tvOS, where individually focusable tiles beat one
/// card the remote cannot step into.
///
/// The rail previews the first reviews. Each opens in a sheet, and the header leads
/// to the ratings and the rest of the list.
#if !os(tvOS)
struct MediaItemRatingsAndReviewsSection: View {
  let mediaItem: MediaItem
  var externalMetadata: TitleMetadata = TitleMetadata()
  var summary: ReviewsSummary? = nil
  /// kino.pub's own score in this version — the community thumbs, folded into the
  /// ratings card as a source rather than living as a pair of pills.
  var likeCount: Int = 0
  var dislikeCount: Int = 0
  /// The section's page, reached from the header and ratings cards.
  var destination: (any Hashable)? = nil
  /// The same page opened on the tab for a ratings card.
  var tabDestination: ((RatingsTab) -> any Hashable)? = nil
  @State private var selectedReview: Review?

  private var reviews: [Review] { externalMetadata.reviews }
  private var visible: [Review] { Array(reviews.prefix(Self.limit)) }

  private var hasRatings: Bool {
    !RatingSources.scores(for: mediaItem,
                          metadata: externalMetadata,
                          likeCount: likeCount,
                          dislikeCount: dislikeCount).isEmpty
  }

  /// The source's total when it reported one, otherwise what we actually hold.
  private var reviewCount: Int {
    let total = summary.map(\.total) ?? 0
    return total > 0 ? total : reviews.count
  }

  var body: some View {
    Group {
      if FeatureFlags.ratingsSummaryCards {
        summaryBody
      } else {
        legacyBody
      }
    }
    .mediaReviewSheet($selectedReview, item: mediaItem)
  }

  // MARK: Viewers and critics

  private var summaries: RatingSources.Summaries {
    RatingSources.summaries(for: mediaItem,
                            metadata: externalMetadata,
                            likeCount: likeCount,
                            dislikeCount: dislikeCount)
  }

  @ViewBuilder
  private var summaryBody: some View {
    let summaries = summaries
    let cards = [summaries.viewers, summaries.critics].compactMap { $0 }
    if !cards.isEmpty || !visible.isEmpty || boxOffice != nil {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        // The count is every vote and every review behind the block (Sasha, 2026-11-09).
        MediaItemSectionHeader("MediaItem_RatingsAndReviews",
                               count: summaries.total > 0
                                 ? summaries.total.formatted(.number.grouping(.automatic)) : nil,
                               destination: link(.all))
        BlockRail(height: railHeight(cards), inset: MediaItemLayout.horizontalInset) {
          ForEach(cards, id: \.kind) { summary in
            summaryCard(summary)
          }
          // Money beside the scores: how the film did, the other half of «how good is it»
          // (Sasha, 2026-11-30).
          if let boxOffice {
            BoxOfficeCard(boxOffice: boxOffice)
          }
          ForEach(visible) { review in
            ReviewCard(review: review, width: ScoreSummaryMetrics.reviewWidth) { selectedReview = review }
          }
        }
      }
    }
  }

  private func summaryCard(_ summary: ScoreSummary) -> some View {
    let tab: RatingsTab = summary.kind == .viewers ? .viewers : .critics
    return ScoreSummaryCard(summary: summary, destination: link(tab))
      .mediaZoomSource(id: RatingsAndReviews.zoomSourceID(item: mediaItem.id, tab: tab))
  }

  private func link(_ tab: RatingsTab) -> (any Hashable)? {
    tabDestination?(tab) ?? destination
  }

  /// As tall as the taller summary card, and never shorter than a review: the reviews
  /// stretch to it, the App Store's row.
  private func railHeight(_ cards: [ScoreSummary]) -> CGFloat {
    let tallest = cards.map { ScoreSummaryMetrics.cardHeight(for: $0) }.max() ?? 0
    let money = boxOffice.map { SummaryStyleCard<EmptyView, EmptyView>.railHeight(markedRows: BoxOfficeCard.rows($0).count) } ?? 0
    return max(BlockMetrics.textCardHeight, tallest, money)
  }

  private var boxOffice: BoxOffice? {
    mediaItem.isSeries ? nil : externalMetadata.resolvedBoxOffice
  }

  // MARK: The combined card (Diagnostics: off)

  @ViewBuilder
  private var legacyBody: some View {
    if hasRatings || !visible.isEmpty {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        // **One title, one destination, always.** The header used to read "Ratings"
        // until reviews arrived and then change under the user — enrichment is async,
        // so a title derived from what has loaded is a title that flickers. No count
        // beside it either: the ratings card prints it next to the score.
        MediaItemSectionHeader("MediaItem_RatingsAndReviews", destination: destination)
        BlockRail(height: BlockMetrics.textCardHeight,
                  inset: MediaItemLayout.horizontalInset) {
          if hasRatings {
            MediaItemRatingsCard(mediaItem: mediaItem,
                                 externalMetadata: externalMetadata,
                                 likeCount: likeCount,
                                 dislikeCount: dislikeCount,
                                 reviewCount: reviewCount,
                                 destination: destination)
          }
          ForEach(visible) { review in
            ReviewCard(review: review) { selectedReview = review }
          }
        }
      }
    }
  }

  static let limit = 10
}

/// «Кассовые сборы» in the dress of the viewers' card (Sasha's mock-ups, 2026-11-30): the
/// gross-to-budget multiple where the score's arc stands, then worldwide with its domestic
/// and international shares and the opening weekend, the budget, and what is left of the
/// gross after it. Six rows at most, the viewers' card's own count, so the rail keeps its
/// height; the popup has every figure and where it came from.
struct BoxOfficeCard: View {
  let boxOffice: BoxOffice

  struct Row: Identifiable {
    let id: String
    let label: String
    /// Beside the label: the share it is of its whole, «34%».
    let share: String?
    let value: BoxOffice.Money
    /// The totals in the text colour, their parts secondary.
    let primary: Bool
  }

  /// The rows the card shows, in the mock-up's order. A part goes before a total when they
  /// do not fit: Russia first, then the opening weekend.
  static func rows(_ b: BoxOffice) -> [Row] {
    func share(_ part: BoxOffice.Money?, _ whole: BoxOffice.Money?) -> String? {
      BoxOffice.share(part, of: whole).map(MediaItemBoxOffice.percent)
    }
    var parts: [Row] = []
    if let domestic = b.domestic {
      parts.append(Row(id: "domestic", label: "MediaItem_BoxOfficeDomestic".localized,
                       share: share(domestic, b.worldwide), value: domestic, primary: false))
    }
    if let international = b.international {
      parts.append(Row(id: "international", label: "MediaItem_BoxOfficeInternational".localized,
                       share: share(international, b.worldwide), value: international, primary: false))
    }
    if let opening = b.opening {
      // Of the domestic run it opened: how much of it came in the first three days.
      parts.append(Row(id: "opening", label: "MediaItem_BoxOfficeOpening".localized,
                       share: share(opening, b.domestic), value: opening, primary: false))
    }
    if let russia = b.russia {
      parts.append(Row(id: "russia", label: "MediaItem_BoxOfficeRussia".localized,
                       share: share(russia, b.worldwide), value: russia, primary: false))
    }
    var totals: [Row] = []
    if let budget = b.budget {
      totals.append(Row(id: "budget", label: "MediaItem_Budget".localized, share: nil, value: budget, primary: true))
    }
    if let profit = b.profit, let budget = b.budget {
      let loss = profit.amount < 0
      totals.append(Row(id: "profit",
                        label: (loss ? "MediaItem_BoxOfficeLoss" : "MediaItem_BoxOfficeProfit").localized,
                        share: share(BoxOffice.Money(abs(profit.amount), profit.currency), budget),
                        value: profit, primary: true))
    }
    let world = b.worldwide.map {
      [Row(id: "worldwide", label: "MediaItem_BoxOfficeWorld".localized, share: nil, value: $0, primary: true)]
    } ?? []
    let room = max(ScoreSummary.rowLimit - world.count - totals.count, 0)
    for id in ["russia", "opening"] where parts.count > room {
      parts.removeAll { $0.id == id }
    }
    return world + parts.prefix(room) + totals
  }

  private var rows: [Row] { Self.rows(boxOffice) }

  var body: some View {
    Group {
      if let multiple = boxOffice.multiple {
        SummaryStyleCard(Text("MediaItem_BoxOfficeCard"), subtitle: "MediaItem_BoxOfficeMultiple".localized,
                         mark: ScoreGauge(score: MediaItemBoxOffice.gaugeScore(multiple), diameter: ScoreSummaryMetrics.gauge,
                                          label: MediaItemBoxOffice.multiple(multiple), caption: nil)) { grid }
      } else {
        SummaryStyleCard(Text("MediaItem_BoxOfficeCard"), subtitle: sources) { grid }
      }
    }
    .expandsIntoInfoPopup(title: Text("MediaItem_BoxOfficeCard")) {
      details
    }
  }

  private var sources: String {
    boxOffice.sources.map(MediaItemBoxOffice.sourceName).joined(separator: " · ")
  }

  /// The label (and its share) on the left, the amount on the right, the summary card's rows.
  /// Whole numbers when every row fits them, «2,9 млрд $» throughout when one does not —
  /// the labels keep their words either way.
  private var grid: some View {
    ViewThatFits(in: .horizontal) {
      grid(compact: false)
      grid(compact: true)
    }
  }

  private func grid(compact: Bool) -> some View {
    Grid(alignment: .leadingFirstTextBaseline,
         horizontalSpacing: ScoreSummaryMetrics.columnSpacing,
         verticalSpacing: ScoreSummaryMetrics.rowSpacing) {
      ForEach(rows) { row in
        GridRow {
          label(row)
          amount(row.value, compact: compact)
            .foregroundStyle(row.primary ? Color.primary : Color.secondary)
            .gridColumnAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
      }
    }
  }

  private func label(_ row: Row) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(verbatim: row.label)
        .foregroundStyle(row.primary ? Color.primary : Color.secondary)
      if let share = row.share {
        // The share in the other colour from its label, as in the mock-ups.
        Text(verbatim: share)
          .monospacedDigit()
          .foregroundStyle(row.primary ? Color.secondary : Color.primary)
      }
    }
    .lineLimit(1)
    // The label keeps its words; the amount gives way to «2,9 млрд $» instead.
    .fixedSize(horizontal: true, vertical: false)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func amount(_ money: BoxOffice.Money, compact: Bool) -> some View {
    Text(verbatim: compact ? MediaItemBoxOffice.compact(money) : MediaItemBoxOffice.text(money))
      .monospacedDigit()
      .lineLimit(1)
  }

  /// Every figure, the notes behind the shares and the profit, and the sources.
  private var details: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      if let multiple = boxOffice.multiple {
        HStack(spacing: 16) {
          ScoreGauge(score: MediaItemBoxOffice.gaugeScore(multiple), diameter: 72,
                     label: MediaItemBoxOffice.multiple(multiple), caption: nil, animatesIn: false)
          Text("MediaItem_BoxOfficeMultiple")
            .foregroundStyle(.secondary)
        }
      }
      Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
        ForEach(allRows) { row in
          GridRow {
            label(row)
            Text(verbatim: MediaItemBoxOffice.text(row.value))
              .monospacedDigit()
              .foregroundStyle(row.primary ? Color.primary : Color.secondary)
              .gridColumnAlignment(.trailing)
          }
        }
      }
      .font(InfoPopupMetrics.bodyFont)
      VStack(alignment: .leading, spacing: 6) {
        if boxOffice.opening != nil {
          Text(openingNote)
        }
        if boxOffice.profit != nil {
          Text("MediaItem_BoxOfficeProfitNote")
        }
        if !boxOffice.sources.isEmpty {
          Text(String(format: "MediaItem_BoxOfficeSources".localized, sources))
        }
      }
      .font(.footnote)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  /// The card's rows with nothing folded away, and marketing.
  private var allRows: [Row] {
    var rows = Self.rows(boxOffice)
    if rows.count >= ScoreSummary.rowLimit {
      // Put back what the card had no room for.
      let shown = Set(rows.map(\.id))
      let budgetIndex = rows.firstIndex { $0.id == "budget" } ?? rows.endIndex
      var extra: [Row] = []
      if !shown.contains("opening"), let opening = boxOffice.opening {
        extra.append(Row(id: "opening", label: "MediaItem_BoxOfficeOpening".localized,
                         share: BoxOffice.share(opening, of: boxOffice.domestic).map(MediaItemBoxOffice.percent),
                         value: opening, primary: false))
      }
      if !shown.contains("russia"), let russia = boxOffice.russia {
        extra.append(Row(id: "russia", label: "MediaItem_BoxOfficeRussia".localized,
                         share: BoxOffice.share(russia, of: boxOffice.worldwide).map(MediaItemBoxOffice.percent),
                         value: russia, primary: false))
      }
      rows.insert(contentsOf: extra, at: budgetIndex)
    }
    if let marketing = boxOffice.marketing {
      rows.append(Row(id: "marketing", label: "MediaItem_BoxOfficeMarketing".localized, share: nil,
                      value: marketing, primary: false))
    }
    return rows
  }

  private var openingNote: String {
    let date = boxOffice.openingDate.flatMap { try? Date($0, strategy: .iso8601.year().month().day()) }
      .map { $0.formattedForDisplay(.dateTime.day().month(.wide).year()) }
    return date.map { String(format: "MediaItem_BoxOfficeOpeningNoteDated".localized, $0) }
      ?? "MediaItem_BoxOfficeOpeningNote".localized
  }
}

// MARK: - Reviews

/// Reviews on their own, the shape that shipped before the ratings merge: header with
/// the count and a chevron, rail of cards led by the tally.
///
/// **Kept while the block experiment runs.** `MediaItemRatingsAndReviewsSection` is
/// the variant under test; this is the one it is being tested against, and deleting
/// the incumbent before the replacement is settled is how a comparison stops being
/// possible. One of the two goes when the switch in `MediaItemView` does.
struct MediaItemReviewsSection: View {
  let mediaItem: MediaItem
  let reviews: [Review]
  var summary: ReviewsSummary? = nil
  /// The full-list page. `nil` leaves the header plain — see `MediaItemSectionHeader`.
  var destination: (any Hashable)? = nil
  @State private var selectedReview: Review?

  private var visible: [Review] { Array(reviews.prefix(Self.limit)) }

  private var headerCount: String? {
    let total = summary.map(\.total) ?? 0
    let count = total > 0 ? total : reviews.count
    return count > 0 ? count.formatted(.number.grouping(.automatic)) : nil
  }

  var body: some View {
    if !visible.isEmpty {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        MediaItemSectionHeader("Reviews", count: headerCount, destination: destination)
        BlockRail(height: BlockMetrics.textCardHeight,
                  inset: MediaItemLayout.horizontalInset) {
          if let summary, !summary.isEmpty {
            ReviewsSummaryCard(summary: summary)
          }
          ForEach(visible) { review in
            ReviewCard(review: review) { selectedReview = review }
          }
        }
      }
      .mediaReviewSheet($selectedReview, item: mediaItem)
    }
  }

  static let limit = 10
}
#endif

/// The rail's leading card: the aggregate — as a number and as stars — the votes and
/// review counts under it, then the row of sources it was computed from.
///
/// **The whole card is the control** — it hovers, it presses, and it opens the
/// section's page. Nothing inside it is separately clickable: the per-source links
/// move to the popup or to buttons of their own, so there is never a small target
/// sitting inside a big one competing for the same press.
///
/// Deliberately **not** here: views, which are a popularity number and not a rating,
/// and a Rate control, which is a decision still to come.
struct MediaItemRatingsCard: View {
  let mediaItem: MediaItem
  var externalMetadata: TitleMetadata = TitleMetadata()
  /// kino.pub's own rating in this version: the community thumbs as one percentage,
  /// under the kino.pub mark, beside IMDb / Kinopoisk / TMDB.
  var likeCount: Int = 0
  var dislikeCount: Int = 0
  /// How many reviews the source counted, printed with the ratings — it belongs to
  /// the score, not to a card of its own that nothing can open.
  var reviewCount: Int = 0
  /// Where the card goes. `nil` leaves it flat rather than interactive-and-inert.
  var destination: (any Hashable)? = nil
  /// Off on the page, where the sources get full rows of their own underneath.
  var showsSources: Bool = true
  /// Which shape the sources take. Two live at once on purpose while the look is
  /// unsettled; the loser goes with this property.
  var layout: SourceLayout = .table

  enum SourceLayout {
    /// One source per line, fixed columns. Survives a growing source list.
    case table
    /// All sources on one line. Compact, but it is already tight at four.
    case chips
  }

  private var bundle: MediaScores {
    MediaScores.detail(mediaItem,
                       metadata: externalMetadata,
                       likeCount: likeCount,
                       dislikeCount: dislikeCount)
  }

  private var aggregate: Rating? {
    guard FeatureFlags.combinedRatingEnabled else { return nil }
    return bundle.aggregate
  }

  private var scores: [RatingSources.Score] {
    RatingSources.scores(for: mediaItem,
                         metadata: externalMetadata,
                         likeCount: likeCount,
                         dislikeCount: dislikeCount)
  }

  private var countsLine: String {
    var parts: [String] = []
    let votes = bundle.totalVotes
    if votes > 0 {
      parts.append("\(votes.formatted(.number.grouping(.automatic))) \("Ratings".localized)")
    }
    if reviewCount > 0 {
      parts.append("\(reviewCount.formatted(.number.grouping(.automatic))) \(localizedViewerReviewsUnit(reviewCount))")
    }
    return parts.joined(separator: " · ")
  }

  var body: some View {
    BlockCard(kind, width: BlockMetrics.textCardWidth, fillsHeight: true) {
      VStack(alignment: .leading, spacing: 4) {
        if let aggregate {
          HStack(alignment: .center, spacing: 12) {
            Text(aggregate.formatted)
              .font(.system(.largeTitle, design: .rounded, weight: .semibold))
              .foregroundStyle(Color.Piratic.text)
              .fixedSize()
            // Always orange, never the tier colour: stars are the shape of "how good",
            // and a green or grey star row reads as a second, contradicting signal.
            StarRatingRow(value: aggregate.rounded / 2, tint: .orange, font: TypeScale.detailBody)
          }
          if !countsLine.isEmpty {
            // Truncates rather than hugs: it is the one line here long enough to
            // outgrow the card, and a card that grows to fit a vote count breaks the rail.
            Text(countsLine)
              .font(TypeScale.detailBody)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }

        if showsSources {
          Spacer(minLength: 12)
          sources
        }
      }
    }
  }

  /// The same four sources, ordered by audience size, in whichever shape is under
  /// test. Both read one list, so the number above them cannot disagree with either.
  @ViewBuilder
  private var sources: some View {
    switch layout {
    case .table:
      // Fixed columns, one source per line. The chip row ran out of width at four
      // sources and will run out harder at six — and the sources are not going to
      // stop arriving.
      VStack(alignment: .leading, spacing: 6) {
        ForEach(scores) { score in
          tableRow(score)
        }
      }
    case .chips:
      HStack(spacing: 14) {
        ForEach(scores) { score in
          sourceChip(score)
        }
        Spacer(minLength: 0)
      }
    }
  }

  private var kind: BlockCardKind {
    guard let destination else { return .flat }
    return .link(value: destination)
  }

  /// `value | mark + name | turnout`, each column a width decided here rather than by
  /// whichever title happens to be on screen — so four rows read as a table and not as
  /// four differently-indented lines.
  private func tableRow(_ score: RatingSources.Score) -> some View {
    HStack(spacing: 8) {
      ScoreValueText(score.display, font: ScoreValueTypography.runningText)
        .foregroundStyle(score.drawsFaint ? Color.Piratic.subtitle : Color.Piratic.text)
        .frame(width: Self.valueColumn, alignment: .leading)

      MediaScoreLogo(score.logo, height: Self.logoHeight, style: .compact)
        .frame(width: Self.markColumn, alignment: .leading)

      Text(score.id)
        .foregroundStyle(.secondary)

      Spacer(minLength: 8)

      if score.isPlaceholder {
        Text("MediaItem_NoRatings")
          .foregroundStyle(.secondary)
      } else if let votes = score.votesGrouped {
        Text(votes)
          .foregroundStyle(.secondary)
      }
    }
    .font(TypeScale.detailBody)
    .foregroundStyle(Color.Piratic.text)
    // Every cell keeps its own width. Letting the row squeeze them is what broke the
    // chips into "6." / "4" on two lines.
    .lineLimit(1)
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityElement(children: .combine)
  }

  /// The compact stack, kept while the two are being compared. kino.pub wears its own
  /// mark here rather than a thumbs glyph: the chip sits in a row of brand logos, and
  /// a lone SF Symbol among them reads as a different kind of thing.
  private func sourceChip(_ score: RatingSources.Score) -> some View {
    HStack(spacing: 5) {
      MediaScoreLogo(score.logo, height: Self.logoHeight, style: .compact)
      if score.isPlaceholder {
        Text("MediaItem_NoRatings")
          .font(TypeScale.detailBody)
          .foregroundStyle(.secondary)
      } else {
        ScoreValueText(score.display, font: ScoreValueTypography.runningText)
          .foregroundStyle(score.drawsFaint ? Color.Piratic.subtitle : Color.Piratic.text)
      }
      if let votes = score.votesCompact {
        Text("(\(votes))")
          .font(TypeScale.detailBody)
          .foregroundStyle(.secondary)
      }
    }
    .lineLimit(1)
    .fixedSize(horizontal: true, vertical: false)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text(score.id))
  }

  /// Wide enough for "100%" — digits plus a smaller percent — and "10.0", so the marks line up.
  static let valueColumn: CGFloat = 52
  /// Wide enough for the IMDb wordmark at `logoHeight`, which is the widest mark.
  static let markColumn: CGFloat = 40
  static let logoHeight: CGFloat = 16
}

/// The sources as full rows, for the page — where there is width for the name spelled
/// out, the turnout ungrouped, and the link the chips in the card deliberately do not
/// carry. A chip says "8.5"; a row says which 8.5, from how many people, and where to
/// go and read about it.
struct MediaItemRatingSourceRows: View {
  let scores: [RatingSources.Score]

  @Environment(\.openURL) private var openURL

  var body: some View {
    BlockCard {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(scores.enumerated()), id: \.element.id) { index, score in
          if index > 0 {
            Divider().opacity(0.4)
          }
          row(score)
        }
      }
    }
  }

  @ViewBuilder
  private func row(_ score: RatingSources.Score) -> some View {
    let content = HStack(spacing: 12) {
      ScoreValueText(score.display, font: ScoreValueTypography.runningText)
        .foregroundStyle(score.drawsFaint ? Color.Piratic.subtitle : Color.Piratic.text)
        .frame(width: Self.valueColumn, alignment: .leading)

      MediaScoreLogo(score.logo, height: Self.logoHeight, style: .compact)
        .frame(width: Self.markColumn, alignment: .leading)

      // The name and the status on one line when they fit; otherwise the status goes under
      // the name, whole — never «Tomato… Пока недост…» (Sasha, 2026-11-28).
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) {
          name(score).fixedSize()
          Spacer(minLength: 12)
          status(score)?.fixedSize()
        }
        VStack(alignment: .leading, spacing: 2) {
          name(score)
          status(score)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
      .font(TypeScale.detailBody)
      .foregroundStyle(Color.Piratic.text)
      // Cells keep their own width; the row is what flexes.
      .lineLimit(1)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.vertical, 8)
      .contentShape(Rectangle())

    if let url = score.url {
      Button { openURL(url) } label: { content }
        .buttonStyle(.plain)
#if !os(tvOS)
//        .pointingHandCursorOnHover()
#endif
    } else {
      content
    }
  }

  private func name(_ score: RatingSources.Score) -> some View {
    HStack(spacing: 6) {
      Text(score.id)
        .foregroundStyle(.secondary)
      if score.url != nil {
        Image(systemName: "arrow.up.right")
          .foregroundStyle(.tertiary)
      }
    }
  }

  /// The turnout; «Нет оценок» / «Пока недостаточно оценок» only when there is no score.
  /// A score that came without its count (Metacritic, Rotten Tomatoes) says nothing here:
  /// «74 — not enough ratings» read as a contradiction (Sasha, 2026-11-28).
  private func status(_ score: RatingSources.Score) -> Text? {
    let text: Text?
    if score.isPlaceholder {
      text = Text("MediaItem_NoRatings")
    } else if let votes = score.votesGrouped {
      // Letterboxd counts its written reviews apart from its ratings (Sasha, 2026-12-06).
      if let reviews = score.reviews, reviews > 0 {
        text = Text(verbatim: "\(votes) · \(reviews.formatted(.number.grouping(.automatic))) \(localizedReviewsUnit(reviews))")
      } else {
        text = Text(votes)
      }
    } else if score.value == nil {
      text = Text("MediaItem_NotEnoughRatings")
    } else {
      text = nil
    }
    return text?.foregroundStyle(.secondary)
  }

  /// Same columns as the card's table, one step wider — the page has the room, and
  /// two tables of the same thing must not line up differently.
  static let valueColumn: CGFloat = 60
  static let logoHeight: CGFloat = 20
  /// A fixed column for marks of wildly different widths, so the names line up.
  static let markColumn: CGFloat = 52
}

/// The rail's leading card: how many opinions there are and how they split. The
/// counts are the source's, over the whole review set — not over the cards beside it.
struct ReviewsSummaryCard: View {
  let summary: ReviewsSummary
  /// Narrower than a review card in the rail; `nil` lets it run full width on the
  /// page, where it is a header rather than the first item of a row.
  var width: CGFloat? = BlockMetrics.textCardWidth * 0.62

  var body: some View {
    BlockCard(width: width, fillsHeight: width != nil) {
      VStack(alignment: .leading, spacing: 6) {
        Text(summary.total.formatted(.number.grouping(.automatic)))
          .font(.system(.largeTitle, design: .rounded, weight: .semibold))
          .foregroundStyle(Color.Piratic.text)
          .fixedSize()
        Text("Reviews")
          .font(TypeScale.detailBody)
          .foregroundStyle(Color.Piratic.text)

        Spacer(minLength: 12)

        // Plural keys, not the singular `Positive` the card badge uses: these label a
        // count of reviews, and Russian declines the adjective for it.
        ForEach(breakdown, id: \.title) { row in
          breakdownRow(row.title, count: row.count)
        }
      }
    }
  }

  private var breakdown: [(title: String, count: Int)] {
    [
      ("MediaItem_ReviewsPositive", summary.positive),
      ("MediaItem_ReviewsNegative", summary.negative),
      ("MediaItem_ReviewsNeutral", summary.neutral)
    ]
    .filter { $0.1 > 0 }
    .sorted { $0.1 > $1.1 }
  }

  @ViewBuilder
  private func breakdownRow(_ title: String, count: Int) -> some View {
    if count > 0 {
      HStack(spacing: 8) {
        Text(LocalizedStringKey(title))
          .foregroundStyle(.secondary)
        Spacer(minLength: 8)
        Text(count.formatted(.number.grouping(.automatic)))
          .foregroundStyle(Color.Piratic.text)
      }
      .font(TypeScale.detailBody)
      .lineLimit(1)
    }
  }
}

// MARK: - Technical and advisory cards

/// Three quick-glance cards, **ordered by what a viewer decides with, not by what we
/// happen to compute first**: can whoever's in the room watch this at all (age,
/// advisories) → can *you* understand it (languages, subtitles) → what it technically
/// is (quality, codec). The old order put the least consequential category first
/// because that was the easiest one to derive — this file's whole point is that
/// ordering is a decision, not a byproduct.
///
/// Same shape as Reviews and Facts — a `BlockRail` of `BlockCard`s — because a
/// glance-first fact deserves the same weight as a review, not a smaller font buried
/// in a table.
///
/// **Only real signals get a badge.** kino.pub carries no HDR / Dolby Vision / Dolby
/// Atmos flag, so those stay absent rather than guessed — the rule `aboutBadges`
/// already followed, here for the same reason. Their icon assets (`dolby-vision`,
/// `dolby-atmos`, `tv-ma`, `R`, `subtitle`) sit unused in `Media.xcassets` on purpose:
/// waiting on a real source (an HLS `VIDEO-RANGE` probe, an MPAA/age-board field), not
/// wired to a fabricated one. `MediaCapabilityBadges.isHDR` is the same story — real,
/// but only ever filled from a probed playlist, which the detail page does not fetch.
/// `#Preview("Video card, with a Dolby signal")` below shows the two real Dolby
/// assets rendered against made-up data — **illustration only**, never reachable from
/// `videoBadges`, so a real user can never see a badge we cannot back.
///
/// Tapping a card opens the shared `InfoPopup` — the same "the clipped thing is the
/// trigger" mechanism `AboutColumn` / `AboutLegendColumn` already use — with every
/// badge spelled out in a full sentence, not a page of its own to navigate to.
struct MediaItemBadgeCardsSection: View {
  let mediaItem: MediaItem
  var externalMetadata: TitleMetadata = TitleMetadata()

  private var advisories: [String] { mediaItemAdvisories(mediaItem) }
  private var ageRating: String? { externalMetadata.ageRating }

  private var preferredLanguages: [String] { mediaItemPreferredLanguages() }
  private var audioGroups: [MediaLanguageGroup] {
    mediaItem.audioLanguageGroups(preferredLanguages: preferredLanguages,
                                  languages: externalMetadata.titleLanguages)
  }
  private var subtitleGroups: [MediaLanguageGroup] {
    mediaItem.subtitleLanguageGroups(preferredLanguages: preferredLanguages)
  }

  private var videoBadges: [VideoBadge] {
    var badges: [VideoBadge] = []
    let caps = MediaCapabilityBadges.from(item: mediaItem)

    if let quality = mediaItem.qualityDisplay {
      let glyph: CapabilityGlyph.Source = caps.is4K ? .quality4K : (caps.isHD ? .qualityHD : .qualitySD)
      badges.append(VideoBadge(id: "quality", glyph: glyph, label: quality,
                                   explanation: "MediaItem_LegendQuality".localized))
    }
    if mediaItem.is3D {
      badges.append(VideoBadge(id: "3d", glyph: .stereoscopic3D, label: "3D".localized,
                                   explanation: "MediaItem_Legend3D".localized))
    }
    if let ac3 = mediaItem.ac3, ac3 > 0 {
      // No dedicated brand asset for AC-3 — the catalogue's "AAC" glyph names a
      // different codec, and drawing it here would say something untrue.
      badges.append(VideoBadge(id: "ac3", systemImage: "waveform", label: "AC3",
                                   explanation: "MediaItem_LegendAC3".localized))
    }
    // No general "Subtitles" badge here — the Languages card shows a CC glyph on
    // every language that actually has one, which says more than a title-wide flag.
    if mediaItem.detailAudioTracks.contains(where: \.isAudioDescription) {
      badges.append(VideoBadge(id: "ad", glyph: .audioDescription,
                                   label: "MediaItem_LegendADName".localized,
                                   explanation: "MediaItem_LegendAD".localized))
    }
    return badges
  }

  /// What the player will offer to skip; nil while it is being asked.
  var skipPreview: SkipSegmentsPreview? = nil

  private var showsAgeCard: Bool {
    ageRating != nil || !advisories.isEmpty || externalMetadata.commonSense != nil
      || externalMetadata.parentsGuide != nil
  }

  /// The skip times card, while a skip-times source is on and the title has an IMDb id.
  /// Not on a title kino.pub does not have: nothing plays there, and nobody asks (it span).
  private var showsSkipSegments: Bool {
    ExternalTitle(itemID: mediaItem.id) == nil && SkipSegmentsPreview.isAvailable(for: mediaItem)
  }

  var body: some View {
    if showsAgeCard || (externalMetadata.contentWarnings != nil && SensitiveTopicsPreferences.isEnabled) || !audioGroups.isEmpty
      || !subtitleGroups.isEmpty || !videoBadges.isEmpty || showsSkipSegments {
      // As tall as an awards card: a marked header and four rows (Sasha, 2026-11-30).
      BlockRail(height: SummaryStyleCard<EmptyView, EmptyView>.railHeight(markedRows: 4),
                inset: MediaItemLayout.horizontalInset) {
        if showsAgeCard {
          AgeAdvisoryCard(ageRating: ageRating,
                          advisories: advisories,
                          commonSense: externalMetadata.commonSense,
                          parentsGuide: externalMetadata.parentsGuide)
        }
        if let warnings = externalMetadata.contentWarnings, SensitiveTopicsPreferences.isEnabled {
          SensitiveContentCard(warnings: warnings)
        }
        if showsSkipSegments {
          SkipSegmentsCard(preview: skipPreview)
        }
        if !audioGroups.isEmpty || !subtitleGroups.isEmpty {
          LanguagesCard(audioGroups: audioGroups,
                        subtitleGroups: subtitleGroups,
                        preferredLanguages: preferredLanguages)
        }
        if !videoBadges.isEmpty {
          VideoCard(badges: videoBadges,
                   qualityLines: mediaItem.videoTechLines)
        }
      }
    }
  }
}

/// What the player will offer to skip (`SkipSegmentsPreview`), as a card of the badge
/// rail. Nil preview: still asking.
private struct SkipSegmentsCard: View {
  let preview: SkipSegmentsPreview?

  var body: some View {
    SummaryStyleCard(Text("MediaItem_SkipSegments"),
                     subtitle: preview?.subtitle ?? SkipSegmentsPreview.sources(nil)) {
      if let preview {
        if preview.rows.isEmpty {
          Text("MediaItem_SkipSegmentsNone")
            .foregroundStyle(Color.secondary)
            .lineLimit(4)
        } else {
          // The summary card's rows: the length in the value column, what it is beside it.
          Grid(alignment: .leadingFirstTextBaseline,
               horizontalSpacing: ScoreSummaryMetrics.columnSpacing,
               verticalSpacing: ScoreSummaryMetrics.rowSpacing) {
            ForEach(preview.rows, id: \.kind) { row in
              GridRow {
                Text(verbatim: row.length)
                  .monospacedDigit()
                  .foregroundStyle(Color.primary)
                Text(verbatim: SkipSegmentsPreview.title(for: row.kind))
                  .foregroundStyle(Color.secondary)
              }
              .accessibilityElement(children: .combine)
            }
          }
        }
      } else {
        ProgressView()
          .controlSize(.small)
      }
    }
  }
}

/// A signal drawn as an icon + spelled-out label, with the sentence behind it for the
/// popup. `glyph` is a `CapabilityGlyph` — a catalogue pill with its own border baked
/// in; `systemImage` is the fallback for a real signal that has no brand mark of its
/// own.
struct VideoBadge: Identifiable {
  let id: String
  var glyph: CapabilityGlyph.Source? = nil
  /// Fallback for a real signal with no brand mark of its own (AC-3).
  var systemImage: String? = nil
  let label: String
  let explanation: String
}

private struct VideoCard: View {
  let badges: [VideoBadge]
  /// Every distinct file this title actually offers — `"1080p · h264 · 1920×1080"`
  /// per line, already built by `MediaItem.videoTechLines`. Collapsed view shows only
  /// the top badge; the popup lists all of them, because "what am I about to
  /// download" is a download-quality decision, not a glance.
  var qualityLines: [String] = []

  var body: some View {
    SummaryStyleCard(Text("MediaItem_VideoCard"), subtitle: qualityLines.first) {
      // The summary card's rows: the mark in the value column, the signal beside it.
      Grid(alignment: .leading,
           horizontalSpacing: ScoreSummaryMetrics.columnSpacing,
           verticalSpacing: ScoreSummaryMetrics.rowSpacing) {
        ForEach(badges) { badge in
          GridRow {
            icon(for: badge, height: ScoreSummaryMetrics.markHeight)
            Text(badge.label)
              .foregroundStyle(Color.primary)
              .lineLimit(1)
          }
        }
      }
    }
    .expandsIntoInfoPopup(title: Text("MediaItem_VideoCard")) {
      VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
        ForEach(badges) { badge in
          HStack(alignment: .top, spacing: 14) {
            icon(for: badge, height: Self.popupIconHeight)
            VStack(alignment: .leading, spacing: 2) {
              Text(badge.label)
                .font(InfoPopupMetrics.bodyFont.weight(.regular))
                .foregroundStyle(Color.Piratic.subtitle)
              Text(badge.explanation)
                .font(.caption)
                .foregroundStyle(Color.Piratic.subtitle)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
        if qualityLines.count > 1 {
          VStack(alignment: .leading, spacing: 4) {
            Text("MediaItem_VideoQuality")
              .font(.caption)
              .foregroundStyle(Color.Piratic.subtitle)
            VStack(alignment: .leading, spacing: 6) {
              ForEach(Array(qualityLines.enumerated()), id: \.offset) { _, line in
                Text(line)
                  .font(InfoPopupMetrics.bodyFont)
                  .foregroundStyle(Color.Piratic.text)
              }
            }
          }
        }
      }
    }
  }

  @ViewBuilder
  private func icon(for badge: VideoBadge, height: CGFloat = VideoCard.iconHeight) -> some View {
    if let glyph = badge.glyph {
      CapabilityGlyph(glyph, height: height)
        .foregroundStyle(Color.Piratic.text)
    } else if let systemImage = badge.systemImage {
      Image(systemName: systemImage)
        .font(.system(size: height * 0.8, weight: .semibold))
        .foregroundStyle(Color.Piratic.text)
        .frame(height: height, alignment: .center)
    }
  }

  static let iconHeight: CGFloat = 15
  static let popupIconHeight: CGFloat = 20
}

#if DEBUG
/// **Illustration only — not reachable from real data.** `videoBadges` never builds a
/// Dolby entry; this exists so the Video card's look with a fuller signal set can be
/// judged before any of those signals exist. The two Dolby marks are real assets
/// (`CapabilityGlyph.Source.dolbyVision` / `.dolbyAtmos`) rendered against fabricated
/// badge data — delete this preview once a real HDR/Dolby source is wired and the
/// badge list can show it honestly instead.
#Preview("Video card, with a Dolby signal (illustration)") {
  VideoCard(badges: [
    VideoBadge(id: "dolby-vision", glyph: .dolbyVision, label: "Dolby Vision",
              explanation: "A wider colour and brightness range, mastered per scene."),
    VideoBadge(id: "dolby-atmos", glyph: .dolbyAtmos, label: "Dolby Atmos",
              explanation: "Object-based surround sound with height channels."),
    VideoBadge(id: "quality", glyph: .quality4K, label: "2160p",
              explanation: "MediaItem_LegendQuality".localized),
    VideoBadge(id: "ac3", systemImage: "waveform", label: "AC3",
              explanation: "MediaItem_LegendAC3".localized)
  ], qualityLines: [
    "1080p · h264 · 1920×800",
    "720p · h264 · 1280×534",
    "480p · h264 · 720×300"
  ])
  .padding()
  .background(Color.Piratic.background)
//  // .preferredColorScheme(.dark)
}
#endif

/// The checkmark and the age together, then **always** the sentence that says what an
/// age rating even is (`MediaItem_LegendAgeRating`) — decoded on the card itself, not
/// filed behind a tap. Whatever real advisory kino.pub sent follows; never an invented
/// content sentence, so a title with an age rating but no advisories reads "16+ —
/// Age classification for this title." and stops there rather than manufacturing a
/// reason for the number.
/// One scale on the age card: a label and how much of it there is, as dots.
struct AdvisoryScale: Identifiable, Hashable {
  let id: String
  let label: String
  /// Filled dots, of `outOf`.
  let level: Int
  let outOf: Int
  /// Common Sense's positive topics (role models, messages): more is better, drawn green.
  var isPositive = false
}

/// The age card: the title's age, and how much sex, violence, swearing, drink and fright
/// there is in it — Common Sense's 0…5 when Plex has it (signed in), else IMDb's Parents
/// Guide 0…3, which needs nothing (Sasha, 2026-11-29: «возрастные шкалы есть и в плексе»).
/// kino.pub's own advisories and Common Sense's text are in the popup.
private struct AgeAdvisoryCard: View {
  let ageRating: String?
  let advisories: [String]
  let commonSense: CommonSenseMedia?
  let parentsGuide: ParentsGuide?

  /// Rows the card has room for; every one is in the popup.
  private static let visibleScales = 5

  var age: String? { AdvisoryText.age(ageRating: ageRating, guide: parentsGuide, commonSense: commonSense) }
  var scales: [AdvisoryScale] { AdvisoryText.scales(commonSense: commonSense, guide: parentsGuide) }
  var source: String? { AdvisoryText.source(commonSense: commonSense, guide: parentsGuide) }
  var scaleSource: AdvisoryText.ScaleSource? { AdvisoryText.scaleSource(commonSense: commonSense, guide: parentsGuide) }

  var body: some View {
    Group {
      if let age {
        // The age where the viewers' card has its score: the number is the card's point.
        SummaryStyleCard(Text("MediaItem_AgeRating"), subtitle: source,
                         mark: AgeMark(age: age, source: scaleSource)) { rows }
      } else {
        SummaryStyleCard(Text("MediaItem_AgeRating"), subtitle: source) { rows }
      }
    }
    .expandsIntoInfoPopup(title: Text("MediaItem_AgeRating")) {
      VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
        header(glyph: 32, font: .system(.largeTitle, design: .rounded, weight: .semibold))
        if age != nil {
          Text("MediaItem_LegendAgeRating")
            .font(InfoPopupMetrics.bodyFont)
            .foregroundStyle(.secondary)
        }
        ForEach(advisories, id: \.self) { advisory in
          Text(advisory)
            .font(InfoPopupMetrics.bodyFont)
            .foregroundStyle(Color.Piratic.subtitle)
        }
        if let guide = parentsGuide, guide.categories.contains(where: { $0.severity != nil }) {
          VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: "IMDb Parents Guide")
              .font(.caption)
              .foregroundStyle(.secondary)
            ForEach(guide.categories.filter { $0.severity != nil }) { category in
              AdvisoryScaleRow(scale: AdvisoryScale(id: category.kind.rawValue, label: AdvisoryText.label(category.kind),
                                                    level: category.severity ?? 0, outOf: ParentsGuide.maxSeverity),
                               caption: AdvisoryText.severityName(category.severity))
            }
          }
          .font(InfoPopupMetrics.bodyFont)
        }
        if let commonSense, !commonSense.isEmpty {
          CommonSenseDetails(review: commonSense)
        }
      }
    }
  }

  /// The scales, as many as the rail holds, most first; else the sentence that says what an
  /// age rating is and whatever advisory kino.pub sent.
  @ViewBuilder
  private var rows: some View {
    if scales.isEmpty {
      VStack(alignment: .leading, spacing: ScoreSummaryMetrics.rowSpacing) {
        if age != nil {
          Text("MediaItem_LegendAgeRating")
            .foregroundStyle(Color.secondary)
        }
        if !advisories.isEmpty {
          Text(verbatim: advisories.joined(separator: " · "))
            .foregroundStyle(Color.primary)
            .lineLimit(4)
        }
      }
    } else {
      ViewThatFits(in: .vertical) {
        ForEach(Array(stride(from: min(scales.count, Self.visibleScales), through: 1, by: -1)), id: \.self) { count in
          VStack(alignment: .leading, spacing: ScoreSummaryMetrics.rowSpacing) {
            ForEach(scales.prefix(count)) { scale in
              AdvisoryScaleRow(scale: scale)
            }
            if scales.count > count {
              SummaryStyleMore(count: scales.count - count)
            }
          }
        }
      }
    }
  }

  private func header(glyph: CGFloat, font: Font) -> some View {
    HStack(spacing: 10) {
      if let age {
        AdvisorySourceLogo(source: scaleSource, height: glyph)
        VStack(alignment: .leading, spacing: 0) {
          Text(verbatim: age)
            .font(font)
            .foregroundStyle(Color.Piratic.text)
          if let source {
            Text(verbatim: source)
              .font(TypeScale.detailBody)
              .foregroundStyle(Color.Piratic.subtitle)
          }
        }
      } else {
        VStack(alignment: .leading, spacing: 0) {
          Text("MediaItem_AgeRating")
            .font(TypeScale.detailBody.weight(.semibold))
            .foregroundStyle(Color.Piratic.text)
          if let source {
            Text(verbatim: source)
              .font(TypeScale.detailBody)
              .foregroundStyle(Color.Piratic.subtitle)
          }
        }
      }
    }
    .accessibilityElement(children: .combine)
  }

}

/// «16+» in the gauge's place: the gauge's own figure (large title, rounded, semibold) over
/// the age-rating checkmark, so the age card's header reads like the viewers' card's.
private struct AgeMark: View {
  let age: String
  /// Whose scales the card shows: its logo under the age. None: the age alone.
  var source: AdvisoryText.ScaleSource? = nil

  var body: some View {
    VStack(spacing: 4) {
      Text(verbatim: age)
        .font(.system(.largeTitle, design: .rounded, weight: .semibold))
        .foregroundStyle(Color.primary)
        .minimumScaleFactor(0.5)
        .lineLimit(1)
      AdvisorySourceLogo(source: source, height: ScoreSummaryMetrics.line)
    }
    .accessibilityElement(children: .combine)
  }
}

/// The logo of whoever gave the age card's scales, in its own colours: Common Sense's
/// checkmark, IMDb's wordmark (Sasha, 2026-11-30: «галочка — логотип конкретного сервиса»).
struct AdvisorySourceLogo: View {
  let source: AdvisoryText.ScaleSource?
  let height: CGFloat

  var body: some View {
    switch source {
    case .commonSense:
      CapabilityGlyph(.ageRatingCheckmark, height: height, original: true)
    case .imdb:
      MediaScoreLogo(.imdb, height: height * 0.8, style: .color)
    case nil:
      EmptyView()
    }
  }
}

/// The age card's words and scales, shared by the pointer card and the tvOS spec card.
enum AdvisoryText {
  /// Russia's certificate as IMDb lists it (the hero's «16+»), then the metadata's own
  /// rating (TMDB's, often the US «R»), then Common Sense's age.
  ///
  /// When Common Sense gives the scales, its own age leads: the card is then Common Sense's
  /// review, under its logo (Sasha's mockup, 2026-11-30: «16+ · Common Sense»).
  static func age(ageRating: String?, guide: ParentsGuide?, commonSense: CommonSenseMedia?) -> String? {
    if scaleSource(commonSense: commonSense, guide: guide) == .commonSense, let age = commonSense?.age {
      return String(format: "MediaItem_CommonSenseAge".localized, age)
    }
    return guide?.certificates["RU"].map { $0.hasSuffix("+") ? $0 : $0 + "+" }
      ?? ageRating
      ?? commonSense?.age.map { String(format: "MediaItem_CommonSenseAge".localized, $0) }
  }

  /// Whose scales the card shows, and so whose logo it wears.
  enum ScaleSource { case commonSense, imdb }

  static func scaleSource(commonSense: CommonSenseMedia?, guide: ParentsGuide?) -> ScaleSource? {
    if let commonSense, !commonSense.topics.isEmpty { return .commonSense }
    if guide?.categories.contains(where: { $0.severity != nil }) == true { return .imdb }
    return nil
  }

  /// Common Sense's 0…5 (its site through the worker, or Plex), else IMDb's 0…3 — the most
  /// dots first (Sasha, 2026-11-30: «точки сортировать по кол-ву»), Common Sense's positive
  /// topics after the rest. «Products & Purchases» stays in the popup.
  static func scales(commonSense: CommonSenseMedia?, guide: ParentsGuide?) -> [AdvisoryScale] {
    let byLevel: (AdvisoryScale, AdvisoryScale) -> Bool = { $0.level > $1.level }
    if let commonSense, !commonSense.topics.isEmpty {
      let scales = commonSense.topics
        .filter { !$0.label.lowercased().contains("product") }
        .map {
          AdvisoryScale(id: $0.label, label: commonSenseLabel($0.label), level: Int($0.rating.rounded()),
                        outOf: 5, isPositive: $0.isPositive || isPositiveTopic($0.label))
        }
      return stableSorted(scales.filter { !$0.isPositive }, by: byLevel)
        + stableSorted(scales.filter(\.isPositive), by: byLevel)
    }
    let scales = (guide?.categories ?? []).compactMap { category -> AdvisoryScale? in
      guard let severity = category.severity else { return nil }
      return AdvisoryScale(id: category.kind.rawValue, label: label(category.kind),
                           level: severity, outOf: ParentsGuide.maxSeverity)
    }
    return stableSorted(scales, by: byLevel)
  }

  private static func stableSorted(_ scales: [AdvisoryScale], by order: (AdvisoryScale, AdvisoryScale) -> Bool) -> [AdvisoryScale] {
    scales.enumerated()
      .sorted { order($0.element, $1.element) || (!order($1.element, $0.element) && $0.offset < $1.offset) }
      .map(\.element)
  }

  /// Common Sense's «more is better» topics by name, for a copy (Plex's) that does not flag
  /// them: messages, role models, representation, educational value.
  static func isPositiveTopic(_ label: String) -> Bool {
    let key = label.lowercased()
    return key.contains("positive") || key.contains("role model") || key.contains("divers") || key.contains("educat")
  }

  /// Common Sense names its topics in English; Russian ones where the app speaks Russian.
  static func commonSenseLabel(_ label: String) -> String {
    guard Bundle.main.preferredLocalizations.first?.hasPrefix("ru") == true else { return label }
    let key = label.lowercased()
    if key.contains("violence") { return "Насилие и страшные сцены" }
    if key.contains("sex") { return "Секс, романтика, нагота" }
    if key.contains("language") { return "Брань" }
    if key.contains("drink") || key.contains("drug") { return "Алкоголь, наркотики, курение" }
    if key.contains("product") { return "Реклама и покупки" }
    if key.contains("message") { return "Позитивные идеи" }
    if key.contains("role model") { return "Пример для подражания" }
    if key.contains("divers") { return "Разнообразие персонажей" }
    if key.contains("educat") { return "Познавательность" }
    return label
  }

  /// Where the scales come from. Common Sense: its name, the age is its own too. IMDb: said
  /// as «Шкалы: …», since the age above them is Russia's certificate, not IMDb's (Sasha's
  /// review, 2026-11-29: «16+ / IMDb» read as IMDb's 16+).
  static func source(commonSense: CommonSenseMedia?, guide: ParentsGuide?) -> String? {
    switch scaleSource(commonSense: commonSense, guide: guide) {
    case .commonSense: "Common Sense"
    case .imdb: String(format: "MediaItem_AgeScalesSource".localized, "IMDb Parents Guide")
    case nil: nil
    }
  }

  static func label(_ kind: ParentsGuide.Kind) -> String {
    switch kind {
    case .sex: "MediaItem_GuideSex".localized
    case .violence: "MediaItem_GuideViolence".localized
    case .language: "MediaItem_GuideLanguage".localized
    case .substances: "MediaItem_GuideSubstances".localized
    case .frightening: "MediaItem_GuideFrightening".localized
    }
  }

  static func severityName(_ severity: Int?) -> String? {
    switch severity {
    case 0: "MediaItem_GuideNone".localized
    case 1: "MediaItem_GuideMild".localized
    case 2: "MediaItem_GuideModerate".localized
    case 3: "MediaItem_GuideSevere".localized
    default: nil
    }
  }

  /// "●●○" for text-only surfaces (the tvOS spec card).
  static func dots(_ scale: AdvisoryScale) -> String {
    String(repeating: "●", count: max(0, min(scale.level, scale.outOf)))
      + String(repeating: "○", count: max(0, scale.outOf - max(0, scale.level)))
  }
}

/// "Насилие ●●○" — the label on the left, the dots on the right.
struct AdvisoryScaleRow: View {
  let scale: AdvisoryScale
  /// Spelled-out level, in the popup ("Умеренно").
  var caption: String? = nil

  var body: some View {
    HStack(spacing: 6) {
      Text(verbatim: scale.label)
        .foregroundStyle(Color.Piratic.subtitle)
        .lineLimit(1)
      if scale.isPositive {
        Image(systemName: "face.smiling")
          .foregroundStyle(.green)
          .imageScale(.small)
      }
      Spacer(minLength: 8)
      if let caption {
        Text(verbatim: caption)
          .foregroundStyle(.secondary)
      }
      AdvisoryDots(level: scale.level, outOf: scale.outOf, isPositive: scale.isPositive)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: "\(scale.label): \(caption ?? "\(scale.level) / \(scale.outOf)")"))
  }
}

/// Filled dots to `level`, the rest dimmed. Text-sized, so they scale with the type.
struct AdvisoryDots: View {
  let level: Int
  let outOf: Int
  var isPositive = false

  @ScaledMetric(relativeTo: .body) private var dot: CGFloat = 9

  var body: some View {
    HStack(spacing: dot * 0.35) {
      ForEach(0..<outOf, id: \.self) { index in
        Circle()
          .fill(index < level ? (isPositive ? Color.green : Color.Piratic.text) : Color.primary.opacity(0.18))
          .frame(width: dot, height: dot)
      }
    }
  }
}

// MARK: Sensitive content (Does the Dog Die?)

/// «Чувствительные сцены»: what Does the Dog Die?'s community says is in the title, each
/// topic as a coloured dot (its DTDD group) and how many said yes; the whole list, with
/// how many said no and how graphic, in the popup. Its licence wants «Powered by
/// DoesTheDogDie.com», linked, wherever its data shows — on the card and in the popup.
/// Topic names stay as DTDD writes them (English) until they are translated.
private struct SensitiveContentCard: View {
  let warnings: ContentWarnings

  private static let visibleTopics = 12

  /// The viewer's topics (Settings › Чувствительные сцены) the title has.
  private var watched: Set<Int> { SensitiveTopicsPreferences.watched }

  /// Every topic DTDD says is there — none hidden (Sasha, 2026-11-30: «не скрывать
  /// триггеры, которые присутствуют») — the viewer's own topics first, then by how many
  /// said yes.
  private var present: [ContentWarnings.Topic] {
    SensitiveContentOrder.sorted(warnings.present, watched: watched)
  }

  private var subtitle: String {
    let mine = present.filter { watched.contains($0.id) }.count
    return mine > 0
      ? "Does the Dog Die? · " + String(format: "MediaItem_SensitiveWatchedCount".localized, mine)
      : "Does the Dog Die?"
  }

  var body: some View {
    SummaryStyleCard(Text("MediaItem_SensitiveContent"), subtitle: subtitle) {
      VStack(alignment: .leading, spacing: 0) {
        if present.isEmpty {
          Text("MediaItem_SensitiveContentNone")
            .foregroundStyle(Color.secondary)
        } else {
          // One topic a row, the most voted first, as many as the rail holds; «ещё N» for
          // the rest — the summary card's rows, its votes in the last column.
          ViewThatFits(in: .vertical) {
            ForEach(Array(stride(from: min(present.count, Self.visibleTopics), through: 1, by: -1)), id: \.self) { count in
              VStack(alignment: .leading, spacing: ScoreSummaryMetrics.rowSpacing) {
                ForEach(present.prefix(count)) { topic in
                  HStack(spacing: 8) {
                    ContentWarningChip(topic: topic, showsCount: false, isWatched: watched.contains(topic.id))
                    Spacer(minLength: 8)
                    Text(topic.yes.formatted(.number.grouping(.automatic)))
                      .monospacedDigit()
                      .foregroundStyle(Color.secondary)
                  }
                  .accessibilityElement(children: .combine)
                }
                if present.count > count {
                  SummaryStyleMore(count: present.count - count)
                }
              }
            }
          }
        }
        Spacer(minLength: ScoreSummaryMetrics.rowSpacing)
        DTDDAttribution()
      }
    }
    .expandsIntoInfoPopup(title: Text("MediaItem_SensitiveContent"), subtitle: Text(verbatim: "Does the Dog Die?")) {
      VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
        ForEach(present) { topic in
          HStack(alignment: .firstTextBaseline) {
            ContentWarningChip(topic: topic, showsCount: false, isWatched: watched.contains(topic.id))
            Spacer(minLength: 8)
            Text(String(format: "MediaItem_SensitiveVotes".localized, topic.yes, topic.no))
              .foregroundStyle(.secondary)
              .monospacedDigit()
          }
          .font(InfoPopupMetrics.bodyFont)
          .accessibilityElement(children: .combine)
        }
        if let url = warnings.url {
          Link(destination: url) {
            Text("MediaItem_SensitiveOpenDTDD")
          }
          .font(InfoPopupMetrics.bodyFont)
        }
        DTDDAttribution()
      }
    }
  }
}

/// The sensitive-scenes order, shared by the card and the tvOS strip: the viewer's topics
/// first, then the most voted; ties keep DTDD's order.
enum SensitiveContentOrder {
  static func sorted(_ topics: [ContentWarnings.Topic], watched: Set<Int>) -> [ContentWarnings.Topic] {
    topics.enumerated().sorted { a, b in
      let aw = watched.contains(a.element.id), bw = watched.contains(b.element.id)
      if aw != bw { return aw }
      if a.element.yes != b.element.yes { return a.element.yes > b.element.yes }
      return a.offset < b.offset
    }
    .map(\.element)
  }
}

/// "● a dog dies (14)". A topic the viewer asked to be warned about is drawn red, its name
/// in bold, with a warning mark.
private struct ContentWarningChip: View {
  let topic: ContentWarnings.Topic
  var showsCount = true
  var isWatched = false

  var body: some View {
    HStack(spacing: 5) {
      Circle()
        .fill(isWatched ? Color.red : Self.color(topic.group ?? topic.category))
        .frame(width: 9, height: 9)
      Text(verbatim: topic.displayName(language: Bundle.main.preferredLocalizations.first))
        .fontWeight(isWatched ? .semibold : nil)
        .foregroundStyle(Color.Piratic.text)
      if isWatched {
        Image(systemName: "exclamationmark.triangle.fill")
          .imageScale(.small)
          .foregroundStyle(.red)
          .accessibilityLabel(Text("MediaItem_SensitiveWatched"))
      }
      if showsCount {
        Text(verbatim: "(\(topic.yes))")
          .foregroundStyle(Color.Piratic.subtitle)
          .monospacedDigit()
      }
    }
    .lineLimit(1)
  }

  /// One system colour per DTDD group, so the same kind of thing reads the same on every title.
  static func color(_ group: String?) -> Color {
    let name = (group ?? "").lowercased()
    if name.contains("animal") { return .yellow }
    if name.contains("violence") || name.contains("bodily") || name.contains("gore") { return .red }
    if name.contains("sex") { return .pink }
    if name.contains("death") || name.contains("grief") { return .orange }
    if name.contains("phobia") || name.contains("sensory") { return .cyan }
    if name.contains("mental") { return .purple }
    if name.contains("child") || name.contains("bab") { return .mint }
    if name.contains("medical") || name.contains("health") { return .teal }
    if name.contains("discrimination") { return .brown }
    return .gray
  }
}

/// The licence's exact words, linked (DTDD API Terms §6).
private struct DTDDAttribution: View {
  var body: some View {
    Link(destination: ContentWarnings.attributionURL) {
      Text(verbatim: ContentWarnings.attribution)
    }
    .font(.caption)
    .foregroundStyle(Color.Piratic.subtitle)
  }
}

// MARK: Common Sense

/// Common Sense Media's review for parents, through Plex, as the age card's popup shows
/// it: what parents need to know, each topic's 0…5 and the talking points. Common Sense
/// writes in English and the text stays as written (Sasha, 2026-11-09).
struct CommonSenseDetails: View {
  let review: CommonSenseMedia

  var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      if let age = review.age {
        Text(String(format: "MediaItem_CommonSenseAge".localized, age))
          .font(.system(.largeTitle, design: .rounded, weight: .semibold))
          .foregroundStyle(Color.Piratic.subtitle)
      }
      ages
      if let line = review.oneLiner {
        Text(verbatim: line)
          .font(InfoPopupMetrics.bodyFont.weight(.semibold))
          .foregroundStyle(Color.Piratic.subtitle)
      }
      if let text = review.parentsNeedToKnow {
        section("MediaItem_CommonSenseParents", text)
      }
      if !review.topics.isEmpty {
        VStack(alignment: .leading, spacing: 12) {
          ForEach(review.topics, id: \.label) { topic in
            VStack(alignment: .leading, spacing: 4) {
              HStack {
                Text(verbatim: topic.label)
                  .font(InfoPopupMetrics.bodyFont.weight(.semibold))
                Spacer(minLength: 8)
                level(topic)
              }
              if let text = topic.text {
                Text(verbatim: text)
                  .font(InfoPopupMetrics.bodyFont)
                  .foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
            .accessibilityElement(children: .combine)
          }
        }
      }
      if let text = review.anyGood {
        section("MediaItem_CommonSenseAnyGood", text)
      }
      if !review.talkingPoints.isEmpty {
        section("MediaItem_CommonSenseTalk", review.talkingPoints.map { "• " + $0 }.joined(separator: "\n"))
      }
    }
  }

  @ViewBuilder
  private var ages: some View {
    let parts = [review.parentsAge.map { String(format: "MediaItem_CommonSenseParentsAge".localized, $0) },
                 review.kidsAge.map { String(format: "MediaItem_CommonSenseKidsAge".localized, $0) }]
      .compactMap { $0 }
    if !parts.isEmpty {
      Text(verbatim: parts.joined(separator: " · "))
        .font(InfoPopupMetrics.bodyFont)
        .foregroundStyle(.secondary)
    }
  }

  private func section(_ title: LocalizedStringKey, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(verbatim: text)
        .font(InfoPopupMetrics.bodyFont)
        .foregroundStyle(Color.Piratic.subtitle)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  /// Five dots, filled to the topic's 0…5.
  private func level(_ topic: CommonSenseMedia.Topic) -> some View {
    HStack(spacing: 3) {
      ForEach(0..<5, id: \.self) { index in
        Circle()
          .fill(Double(index) < topic.rating.rounded() ? Color.Piratic.subtitle : Color.primary.opacity(0.15))
          .frame(width: 7, height: 7)
      }
    }
    .accessibilityLabel(Text(verbatim: "\(Int(topic.rating.rounded())) / 5"))
  }
}

// MARK: Languages card

/// Audio and subtitles, shortest-useful-answer first: per language only the **best**
/// dub available (`AudioTracks` orders kinds DUB → MVO → DVO → VO → AVO → Orig, so
/// that is simply the first summary line), with everyone else folded into "+N
/// languages" until the card is opened. A title with a proper dub and eight
/// single-voice localizations should say "Russian · Dubbed", not list all nine.
///
/// No SDH badge next to CC: kino.pub's subtitle payload does not distinguish a
/// hard-of-hearing track from a translated one, so a per-language "CC" is what the
/// data actually supports today — printing "SDH" beside it would claim a distinction
/// we cannot make. That changes once OpenSubtitles (or another source that tags SDH)
/// is wired in; nothing here needs to change but the badge list.
///
/// The flag is `FlagGlyph(code: group.key, …)` — an approximate, deliberately-accepted
/// one: a language is not a country, and "Russian" only has one plausible flag while
/// "English" does not. The asset set (`flag_<iso 639-1 code>`) lives in `Media.xcassets`
/// and is added separately from this file; a code with no matching asset draws nothing.
private struct LanguagesCard: View {
  let audioGroups: [MediaLanguageGroup]
  let subtitleGroups: [MediaLanguageGroup]
  let preferredLanguages: [String]

  private var subtitleKeys: Set<String> { Set(subtitleGroups.map(\.key)) }
  private var audioKeys: Set<String> { Set(audioGroups.map(\.key)) }

  private var shown: (visible: [MediaLanguageGroup], hiddenCount: Int) {
    LanguageListVisibility.partition(audioGroups, preferredLanguages: preferredLanguages)
  }

  /// Languages the collapsed card says nothing about at all — hidden audio languages
  /// plus subtitle-only languages, which the partition above never counts.
  private var moreCount: Int {
    let hiddenAudio = max(0, audioGroups.count - shown.visible.count)
    let subtitleOnly = subtitleGroups.filter { !audioKeys.contains($0.key) }.count
    return hiddenAudio + subtitleOnly
  }

  var body: some View {
    SummaryStyleCard(Text("Languages"), subtitle: subtitle) {
      // One language a row, as many as the rail holds; «ещё N» for the rest.
      ViewThatFits(in: .vertical) {
        ForEach(Array(stride(from: shown.visible.count, through: 1, by: -1)), id: \.self) { count in
          VStack(alignment: .leading, spacing: ScoreSummaryMetrics.rowSpacing) {
            ForEach(shown.visible.prefix(count)) { group in
              row(group, showsSubtitleBadge: subtitleKeys.contains(group.key))
            }
            let more = moreCount + shown.visible.count - count
            if more > 0 {
              SummaryStyleMore(count: more)
            }
          }
        }
      }
    }
    .expandsIntoInfoPopup(title: Text("Languages")) {
      VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
        if !audioGroups.isEmpty {
          VStack(alignment: .leading, spacing: 4) {
            Text("MediaItem_Voice")
              .font(.caption)
              .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
              ForEach(audioGroups) { group in
                expandedRow(group, showsSubtitleBadge: subtitleKeys.contains(group.key))
              }
            }
          }
        }
        let subtitleOnly = subtitleGroups.filter { !audioKeys.contains($0.key) }
        if !subtitleOnly.isEmpty {
          VStack(alignment: .leading, spacing: 4) {
            Text("Subtitles")
              .font(.caption)
              .foregroundStyle(.secondary)
            Text(subtitleOnly.map(\.name).joined(separator: ", "))
              .font(InfoPopupMetrics.bodyFont)
              .foregroundStyle(Color.Piratic.text)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    }
  }

  /// "3 языка озвучки" — how many the title speaks, the subtitle under «Языки».
  private var subtitle: String {
    let count = audioGroups.isEmpty ? subtitleGroups.count : audioGroups.count
    return "\(count) \(localizedLanguagesUnit(count))"
  }

  /// The flag and the language in the text colour, its best voice-over secondary after it,
  /// the CC mark last — one line, the summary card's row.
  private func row(_ group: MediaLanguageGroup, showsSubtitleBadge: Bool) -> some View {
    HStack(spacing: 8) {
      FlagGlyph(code: group.key, diameter: ScoreSummaryMetrics.markHeight)
      Text(group.name)
        .foregroundStyle(Color.primary)
        .layoutPriority(1)
      if let best = group.detailLines.first {
        Text(best)
          .foregroundStyle(Color.secondary)
      }
      Spacer(minLength: 0)
      if showsSubtitleBadge {
        CapabilityGlyph(.closedCaptions, height: ScoreSummaryMetrics.markHeight * 0.8)
          .foregroundStyle(Color.secondary)
      }
    }
    .lineLimit(1)
    .accessibilityElement(children: .combine)
  }

  private func expandedRow(_ group: MediaLanguageGroup, showsSubtitleBadge: Bool) -> some View {
    HStack(alignment: .top, spacing: 12) {
      FlagGlyph(code: group.key, diameter: Self.expandedFlagDiameter)
      VStack(alignment: .leading, spacing: 2) {
        Text(group.name)
          .font(InfoPopupMetrics.bodyFont.weight(.semibold))
          .foregroundStyle(Color.Piratic.text)
        ForEach(Array(group.detailLines.enumerated()), id: \.offset) { _, line in
          Text(line)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 8)
      if showsSubtitleBadge {
        CapabilityGlyph(.closedCaptions, height: 16)
          .foregroundStyle(.secondary)
      }
    }
  }

  /// `group.key` is a lowercase ISO 639-1 code (`SubtitleTracks.languageKey`) — the
  /// same string `FlagGlyph` reads as `flag_<code>`. A code with no matching asset
  /// simply draws nothing; the row still reads fine without it.
  static let flagDiameter: CGFloat = 20
  static let expandedFlagDiameter: CGFloat = 24
}

private func localizedLanguagesUnit(_ count: Int) -> String {
  switch localizedPluralForm(count) {
  case 0: return "MediaItem_UnitLanguageOne".localized
  case 1: return "MediaItem_UnitLanguageFew".localized
  default: return "MediaItem_UnitLanguageMany".localized
  }
}

// MARK: - Information columns

/// Information · Languages · Technical, side by side where there is room and stacked
/// where there isn't — the shape Apple uses for Information · Languages · Accessibility.
///
/// Rows are stacked App Store–style (secondary caption, then semibold value), not
/// key-left / value-right. Languages merges audio and subtitles: voiceover first,
/// then subs, preferred (+ English) languages open, the rest behind "and N more".
///
/// Uploaded / Last Update and data-source links sit under the columns as a quiet
/// footer (credit-line style), outside the three columns.
///
/// Each column is a control rather than a block of text. tvOS scrolls by moving
/// focus, so a page whose bottom half holds nothing focusable cannot be scrolled to
/// at all — these columns were unreachable.
struct MediaItemInfoColumns: View {

  let mediaItem: MediaItem
  var externalMetadata: TitleMetadata = TitleMetadata()
  /// The Debug sheet's TMDB / v2 picker. Nil: the sheet shows the log alone.
  var metadataPath: MetadataPathSwitch?
  /// A concert's music pages (`ConcertMusic.links`), beside the title's other sites.
  var musicLinks: [ConcertMusic.Link] = []

  /// System preferred languages plus the app's second-subtitle choice — the set the
  /// Languages column keeps expanded by default.
  private var preferredLanguages: [String] { mediaItemPreferredLanguages() }

  /// The strip above the table: what this title **is** and where it comes from —
  /// type, country, genre. These are the only information values that ever led
  /// somewhere (a filtered search), and as table rows they were both buried and, on
  /// tvOS, a row of individually-focusable links the remote had to crawl through one
  /// at a time. As tags they read as one breadcrumb-ish line and are a single focus
  /// group. Studios / production companies belong here too when we carry them.
  ///
  /// Values with no filter (a subtype kino.pub has no query for) still render — as
  /// plain, unfocusable capsules — so the line reads the same whether or not every
  /// tag happens to be actionable.
  private var tagValues: [InfoValue] {
    var tags: [InfoValue] = [
      InfoValue(id: "type",
                title: mediaItem.contentTypeTitleKey.localized,
                filter: mediaItem.contentTypeFilter.map { LibraryFilter(contentType: $0) })
    ]
    // `multi` is not a genre-ish fact about the film, it is a statement that the film
    // ships in several versions — and the versions rail above says that by listing them.
    // A tag reading "Multi-part" beside the countries told the user nothing they could
    // act on. Unknown subtypes still surface: better an unexplained word than a dropped one.
    if !mediaItem.isMultiVersion {
      if let subtypeKey = mediaItem.contentSubtypeTitleKey {
        tags.append(InfoValue(id: "subtype", title: subtypeKey.localized))
      } else if let raw = mediaItem.contentSubtypeRaw {
        tags.append(InfoValue(id: "subtype", title: raw))
      }
    }

    tags.append(contentsOf: mediaItem.countries
      .filter { !$0.title.isEmpty }
      .map {
        InfoValue(id: "country-\($0.id)",
                  title: $0.title,
                  filter: LibraryFilter(countryID: $0.id))
      })

    tags.append(contentsOf: mediaItem.genres.compactMap { genre -> InfoValue? in
      guard let title = genre.title, !title.isEmpty else { return nil }
      return InfoValue(id: "genre-\(genre.id)",
                       title: title,
                       filter: LibraryFilter(genreID: genre.id))
    })

    return tags
  }

  /// Everything about *this release* that is not a date and not a tag. With type /
  /// country / genre gone to `tagValues`, nothing left in the table navigates — the
  /// whole block is now read-only text, which is why it no longer takes focus at all.
  private var detailsCardSections: [InfoSection] {
    var sections: [InfoSection] = []

    if let aka = mediaItem.alsoKnownAsTitle {
      sections.append(InfoSection(id: "aka",
                                  caption: "MediaItem_AlsoKnownAs",
                                  values: [InfoValue(id: "aka", title: aka)]))
    }

    // A series: one episode's runtime, the average. A film: the model's runtime — the
    // film's, not every version of it summed.
    let duration = mediaItem.isSeries
      ? RuntimeText(seconds: mediaItem.duration.average).formatted(.short)
      : mediaItem.mediaEntity.runtime.flatMap { RuntimeText(seconds: $0).withMinutesTotal() }
    if let duration {
      let caption = mediaItem.isSeries
        ? "MediaItem_EpisodeRuntime"
        : "MediaItem_Runtime"
      sections.append(InfoSection(id: "duration",
                                  caption: caption,
                                  values: [InfoValue(id: "duration", title: duration)]))
    }

    // A series end to end, and from a day on the hint about watching it straight.
    let total = RuntimeText(seconds: mediaItem.duration.total)
    if mediaItem.isSeries, let totalText = total.withMinutesTotal() {
      var totalValues = [InfoValue(id: "total", title: totalText)]
      if total.minutes >= 24 * 60, let short = total.formatted(.short) {
        let text = String(format: "MediaItem_ContinuousWatchHint".localized,
                          short,
                          total.minutes)
        totalValues.append(InfoValue(id: "total-note", title: text, style: .note))
      }
      sections.append(InfoSection(id: "total",
                                  caption: "MediaItem_TotalDuration",
                                  values: totalValues))
    }

    var flagValues: [InfoValue] = []
    if mediaItem.advert {
      flagValues.append(InfoValue(id: "advert", title: "MediaItem_ContainsAds".localized))
    }
    if mediaItem.poorQuality {
      flagValues.append(InfoValue(id: "poor", title: "MediaItem_PoorQuality".localized))
    }
    sections.append(contentsOf: volumeSections)

    // The «Кассовые сборы» card beside the ratings has these figures and more; the table
    // keeps them only where that card is not drawn.
#if os(tvOS)
    let moneyInCard = false
#else
    let moneyInCard = FeatureFlags.ratingsSummaryCards && !mediaItem.isSeries && externalMetadata.resolvedBoxOffice != nil
#endif
    // OMDb, with the viewer's own key: US box office and its one line about awards.
    if !moneyInCard, let boxOffice = externalMetadata.boxOfficeUSD {
      sections.append(InfoSection(id: "box-office",
                                  caption: "MediaItem_BoxOffice",
                                  values: [InfoValue(id: "box-office", title: MediaItemBoxOffice.text(boxOffice))]))
    }
    // Wikidata: worldwide box office beside OMDb's US figure, and the award counts when
    // OMDb's line is not there.
    if !moneyInCard, let worldwide = externalMetadata.boxOfficeWorldwideUSD {
      sections.append(InfoSection(id: "box-office-world",
                                  caption: "MediaItem_BoxOfficeWorldwide",
                                  values: [InfoValue(id: "box-office-world", title: MediaItemBoxOffice.text(worldwide))]))
    }
    if !moneyInCard, let budget = externalMetadata.budget {
      sections.append(InfoSection(id: "budget",
                                  caption: "MediaItem_Budget",
                                  values: [InfoValue(id: "budget", title: MediaItemBoxOffice.text(budget))]))
    }
    // No «Награды: наград: 6 · номинаций: 1» line: OMDb/Wikidata counts disagreed with the
    // «Награды и фестивали» row, which lists them all (Sasha, 2026-11-30: «убрать, бесполезная»).

    if !flagValues.isEmpty {
      sections.append(InfoSection(id: "flags",
                                  caption: "MediaItem_Flags",
                                  values: flagValues))
    }

    return sections
  }

  /// The table as cards rather than three long columns. Grouping is by the question
  /// each answers — when it came out, what this release is, how it plays — so a
  /// glance lands on the one that matters instead of scanning a wall of label/value
  /// pairs. Empty groups drop out entirely; languages is its own card below because
  /// it owns expansion state the others do not have.
  private var infoCards: [InfoCard] {
    var cards: [InfoCard] = []
    if !releaseCardSections.isEmpty {
      cards.append(InfoCard(id: "release", title: "MediaItem_Release", sections: releaseCardSections))
    }
    if !detailsCardSections.isEmpty {
      cards.append(InfoCard(id: "details", title: "Information", sections: detailsCardSections))
    }
    if !creditsCardSections.isEmpty {
      cards.append(InfoCard(id: "credits", title: "MediaItem_Credits", sections: creditsCardSections))
    }
    if !technicalSections.isEmpty {
      cards.append(InfoCard(id: "technical", title: "MediaItem_Technical", sections: technicalSections))
    }
    return cards
  }

  private struct InfoCard: Identifiable {
    let id: String
    let title: LocalizedStringKey
    let sections: [InfoSection]
  }

  /// Release / expected release / season premiere / status — the date-driven block
  /// fed by TMDB air dates, with kino.pub's year as the final fallback. Season and
  /// episode totals moved to `volumeSections`.
  private var releaseCardSections: [InfoSection] {
    var sections: [InfoSection] = []
    let meta = externalMetadata

    if !mediaItem.isSeries {
      if let date = meta.releaseDate {
        sections.append(InfoSection(id: "release", caption: "MediaItem_Release",
                                    values: [InfoValue(id: "release", title: Self.longDate(date))]))
      } else if mediaItem.year > 0 {
        sections.append(InfoSection(id: "release", caption: "MediaItem_Release",
                                    values: [InfoValue(id: "release", title: "\(mediaItem.year)")]))
      }
      return sections
    }

    let kinoEpisodes = mediaItem.volumeCounts?.episodes ?? 0
    if let announced = announcedReleaseDate, kinoEpisodes == 0 {
      sections.append(InfoSection(id: "expected", caption: "MediaItem_ExpectedRelease",
                                  values: [InfoValue(id: "expected", title: Self.longDate(announced))]))
    } else if let release = seriesReleaseText {
      sections.append(InfoSection(id: "release", caption: "MediaItem_Release",
                                  values: [InfoValue(id: "release", title: release)]))
    }

    if let upcoming = upcomingEpisodeSection {
      sections.append(upcoming)
    }

    if let statusKey = seriesStatusKey {
      sections.append(InfoSection(id: "status", caption: "MediaItem_Status",
                                  values: [InfoValue(id: "status", title: statusKey.localized)]))
    }

    return sections
  }

  /// Who made it, and — where there is no rail of faces — who is in it. Names belong
  /// here with the qualities and the languages: **whoever directed or created a title
  /// is always a line of text here, never a portrait**, because people know those names
  /// and not those faces, and they were taking the first slot of the cast rail.
  ///
  /// The cast joins them for a concert, a stand-up set, a documentary, a show or
  /// anything animated; for fiction the rail above draws the actors instead.
  /// `MediaPresentationProfile` decides which is which, and what the author row is
  /// called — a series has creators, a film a director.
  private var creditsCardSections: [InfoSection] {
    let profile = mediaItem.presentation
    var sections: [InfoSection] = []

    let authors = mediaItem.directorNames
    if !authors.isEmpty {
      sections.append(InfoSection(id: "credits-author",
                                  caption: profile.authorCaptionKey,
                                  values: [InfoValue(id: "credits-author",
                                                     title: authors.joined(separator: ", "))]))
    }

    let people = mediaItem.castMembers
    if !profile.showsCastPortraits, !people.isEmpty {
      sections.append(InfoSection(id: "credits-cast",
                                  caption: "MediaItem_CreditsParticipants",
                                  values: [InfoValue(id: "credits-cast",
                                                     title: people.joined(separator: ", "))]))
    }

    return sections
  }

  /// How much of the show exists and how much of it is here — series only. Split out
  /// of the release block: "18 seasons, 386 episodes" answers *how much is there*,
  /// not *when it came out*, and reads better next to the runtime than under a date.
  private var volumeSections: [InfoSection] {
    var sections: [InfoSection] = []

    if let totals = totalExistsText {
      sections.append(InfoSection(id: "total-exists", caption: "MediaItem_TotalExists",
                                  values: [InfoValue(id: "total-exists", title: totals)]))
    }

    if let available = availableText {
      sections.append(InfoSection(id: "available", caption: "MediaItem_Available",
                                  values: [InfoValue(id: "available", title: available)]))
    }

    return sections
  }

  /// A series announced but with nothing aired yet — the first known future date.
  private var announcedReleaseDate: Date? {
    if let first = externalMetadata.firstAirDate, first > Date() { return first }
    if let next = externalMetadata.nextEpisode?.airDate, next > Date() { return next }
    return nil
  }

  private var isFinished: Bool { SeriesFacts.isFinished(mediaItem, externalMetadata) }

  private var seriesStatusKey: String? { SeriesFacts.statusKey(mediaItem, externalMetadata) }

  /// "21 сентября 2020 – 30 июля 2026" when the run is complete, "с 21 сентября 2020"
  /// while it is still airing, bare years when only they are known.
  private var seriesReleaseText: String? {
    switch (externalMetadata.firstAirDate, externalMetadata.lastAirDate) {
    case let (first?, last?):
      if isFinished { return "\(Self.longDate(first)) – \(Self.longDate(last))" }
      return String(format: "MediaItem_SinceDate".localized, Self.longDate(first))
    case let (first?, nil):
      if isFinished { return Self.longDate(first) }
      return String(format: "MediaItem_SinceDate".localized, Self.longDate(first))
    default:
      guard mediaItem.year > 0 else { return nil }
      return isFinished ? "\(mediaItem.year)" : "\(mediaItem.year)–"
    }
  }

  /// "Премьера 19 сезона" when the next episode opens a new season, "Следующая серия"
  /// when it continues the current one — date primary, countdown secondary.
  private var upcomingEpisodeSection: InfoSection? {
    guard mediaItem.isSeries,
          let next = externalMetadata.nextEpisode,
          let date = next.airDate, date > Date() else { return nil }

    let lastAiredSeason = externalMetadata.lastEpisode?.seasonNumber
      ?? externalMetadata.seasonSummaries
        .filter { ($0.airDate ?? .distantFuture).isOnOrBefore(Date()) }
        .map(\.seasonNumber)
        .max()
    let isSeasonPremiere = lastAiredSeason.map { next.seasonNumber > $0 } ?? false
    let caption = isSeasonPremiere
      ? String(format: "MediaItem_SeasonPremiere".localized, next.seasonNumber)
      : "MediaItem_NextEpisode".localized

    // With its weekday, like the episode Info: «4 декабря 2026, пт» (Sasha 2026-12-02).
    var values = [InfoValue(id: "next",
                            title: SeasonsRailView.fullAirDate(date, withTime: next.hasAirTime,
                                                               locale: AppLanguage.lookupLocale))]
    let countdown = Self.relativeCountdown(to: date)
    if !countdown.isEmpty {
      values.append(InfoValue(id: "next-in", title: countdown, style: .note))
    }
    return InfoSection(id: isSeasonPremiere ? "season-premiere" : "next-episode",
                       caption: caption,
                       values: values)
  }

  /// "18 сезонов, 386 серий" — TMDB totals (specials excluded), with a specials note
  /// when season 0 exists and kino.pub doesn't carry everything.
  private var totalExistsText: String? {
    guard mediaItem.isSeries,
          let seasonsTotal = externalMetadata.numberOfSeasons, seasonsTotal > 0 else { return nil }
    var text = "\(seasonsTotal) \(Self.unit(seasonsTotal, .season))"
    guard let episodesTotal = externalMetadata.numberOfEpisodes, episodesTotal > 0 else { return text }
    text += ", \(episodesTotal) \(Self.unit(episodesTotal, .episode))"

    let specials = externalMetadata.seasonSummaries
      .filter { $0.seasonNumber == 0 }
      .reduce(0) { $0 + ($1.episodeCount ?? 0) }
    let kinoEpisodes = mediaItem.volumeCounts?.episodes ?? 0
    if specials > 0, kinoEpisodes < episodesTotal {
      text += ", \(specials) \(Self.unit(specials, .special))"
    }
    return text
  }

  /// "Сезоны 14–18, 100 серий" — what kino.pub actually offers, real season numbers
  /// (title-parsed) rather than its internal re-numbering.
  private var availableText: String? {
    guard mediaItem.isSeries,
          let seasons = mediaItem.seasons, !seasons.isEmpty else { return nil }
    let numbers = seasons.map { $0.titleSeasonNumber ?? $0.number }.sorted()
    let episodes = seasons.reduce(0) { $0 + $1.episodes.count }
    let episodesText = episodes > 0 ? ", \(episodes) \(Self.unit(episodes, .episode))" : ""

    guard let first = numbers.first, let last = numbers.last, first != last else {
      return String(format: "MediaItem_SeasonSingle".localized, numbers.first ?? 1) + episodesText
    }
    if last - first + 1 == numbers.count {
      return String(format: "MediaItem_SeasonsRange".localized, first, last) + episodesText
    }
    return "\(numbers.count) \(Self.unit(numbers.count, .season))" + episodesText
  }

  /// With the time when the source knows the minute it airs (TVmaze), in the viewer's
  /// time zone: «7 декабря 2026, 05:00».
  static func longDate(_ date: Date, withTime: Bool = false) -> String {
    let locale = AppLanguage.lookupLocale
    let style = Date.FormatStyle.dateTime.day().month(.wide).year()
      .locale(withTime ? locale.systemClock : locale)
    return date.formattedForDisplay(withTime ? style.hour().minute() : style)
  }

  /// "через 12 дней" / "in 12 days" — localized by the system, plural rules included.
  private static func relativeCountdown(to date: Date) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .full
    return formatter.localizedString(for: date, relativeTo: Date())
  }

  private typealias UnitKind = SeriesFacts.Unit

  /// Grammatically correct unit for the running locale.
  private static func unit(_ count: Int, _ kind: UnitKind) -> String {
    SeriesFacts.unit(count, kind)
  }

  private var technicalSections: [InfoSection] {
    var sections: [InfoSection] = []

    if let rating = externalMetadata.ageRating, !rating.isEmpty {
      sections.append(InfoSection(id: "age",
                                  caption: "MediaItem_AgeRating",
                                  values: [InfoValue(id: "age", title: rating)]))
    }

    var qualityValues: [InfoValue] = []
    let tech = mediaItem.videoTechLines
    if !tech.isEmpty {
      qualityValues = tech.enumerated().map {
        InfoValue(id: "track-\($0.offset)", title: $0.element)
      }
    } else if let quality = mediaItem.qualityDisplay {
      qualityValues = [InfoValue(id: "quality", title: quality)]
    }
    if !qualityValues.isEmpty {
      sections.append(InfoSection(id: "quality",
                                  caption: "MediaItem_VideoQuality",
                                  values: qualityValues))
    }

    if let ac3 = mediaItem.ac3, ac3 > 0 {
      sections.append(InfoSection(id: "ac3",
                                  caption: "MediaItem_AudioCodec",
                                  values: [InfoValue(id: "ac3", title: "AC3")]))
    }

    return sections
  }

  private var audioGroups: [MediaLanguageGroup] {
    mediaItem.audioLanguageGroups(preferredLanguages: preferredLanguages,
                                  languages: externalMetadata.titleLanguages)
  }

  private var subtitleGroups: [MediaLanguageGroup] {
    mediaItem.subtitleLanguageGroups(preferredLanguages: preferredLanguages)
  }

  private var showsLanguagesCard: Bool {
    !audioGroups.isEmpty || !subtitleGroups.isEmpty
  }

  @AppStorage(MediaItemAboutLayout.storageKey)
  private var layoutRaw = MediaItemAboutLayout.tiers.rawValue

  private var layout: MediaItemAboutLayout {
    MediaItemAboutLayout(rawValue: layoutRaw) ?? .tiers
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Self.footerSpacing) {
      if !tagValues.isEmpty {
        TagStrip(values: tagValues)
      }

      switch layout {
      case .appleShape: AboutLayoutAppleShape(content: aboutContent)
      case .legend: AboutLayoutLegend(content: aboutContent)
      case .tiers: AboutLayoutTiers(content: aboutContent)
      case .specSheet: AboutLayoutSpecSheet(content: aboutContent)
      }

      InfoFooter(mediaItem: mediaItem,
                 attribution: externalMetadata.attribution,
                 tmdbId: externalMetadata.tmdbId,
                 isSeries: mediaItem.isSeries,
                 debugLog: externalMetadata.debugLog,
                 metadataPath: metadataPath,
                 links: externalMetadata.externalLinks,
                 musicLinks: musicLinks)
    }
    .pageMarginPadding(fallback: MediaItemLayout.horizontalInset)
  }

  /// One value the four layouts share, so switching between them can only change the
  /// composition — never which facts are on screen.
  private var aboutContent: MediaItemAboutContent {
    MediaItemAboutContent(
      synopsis: mediaItem.plot.isEmpty ? nil : mediaItem.plot,
      title: mediaItem.displayTitle,
      primaryGenre: mediaItem.genres.compactMap(\.title).first,
      ageRating: externalMetadata.ageRating,
      advisories: advisories,
      tags: tagValues,
      releaseSections: releaseCardSections,
      detailSections: detailsCardSections,
      technicalSections: technicalSections,
      badges: aboutBadges,
      languageSummary: languageSummary,
      subtitleNames: subtitleGroups.map(\.name)
    )
  }

  private var advisories: [String] { mediaItemAdvisories(mediaItem) }

  /// The legend. Only badges we can actually justify from the payload — kino.pub
  /// carries no HDR / Dolby Vision flag, so those are absent rather than guessed.
  private var aboutBadges: [MediaItemAboutContent.AboutBadge] {
    var badges: [MediaItemAboutContent.AboutBadge] = []

    if let quality = mediaItem.qualityDisplay {
      badges.append(.init(id: "quality",
                          short: quality,
                          name: "MediaItem_VideoQuality".localized,
                          explanation: "MediaItem_LegendQuality".localized,
                          isProminent: true))
    }
    if let ac3 = mediaItem.ac3, ac3 > 0 {
      badges.append(.init(id: "ac3",
                          short: "AC3",
                          name: "MediaItem_AudioCodec".localized,
                          explanation: "MediaItem_LegendAC3".localized))
    }
    if !subtitleGroups.isEmpty {
      badges.append(.init(id: "cc",
                          short: "CC",
                          name: "Subtitles".localized,
                          explanation: "MediaItem_LegendCC".localized))
    }
    if mediaItem.detailAudioTracks.contains(where: \.isAudioDescription) {
      badges.append(.init(id: "ad",
                          short: "AD",
                          name: "MediaItem_LegendADName".localized,
                          explanation: "MediaItem_LegendAD".localized))
    }
    if let rating = externalMetadata.ageRating, !rating.isEmpty {
      badges.append(.init(id: "age",
                          short: rating,
                          name: "MediaItem_AgeRating".localized,
                          explanation: "MediaItem_LegendAgeRating".localized))
    }
    return badges
  }

  /// The viewer's own languages, in the order the system ranks them, each showing the
  /// best dub it has — "can I watch this", answered in two lines instead of a wall of
  /// every localization. Falls back to English, then to whatever the first (original)
  /// track is, when none of the preferred languages are present at all.
  private var languageSummary: [MediaItemAboutContent.LanguageLine] {
    var ordered: [MediaLanguageGroup] = []
    for key in preferredLanguages.map(SubtitleTracks.languageKey) {
      guard !ordered.contains(where: { $0.key == key }),
            let match = audioGroups.first(where: { $0.key == key }) else { continue }
      ordered.append(match)
    }
    if ordered.isEmpty {
      if let english = audioGroups.first(where: { $0.key == "en" }) {
        ordered.append(english)
      } else if let first = audioGroups.first {
        ordered.append(first)
      }
    }

    let subtitleKeys = Set(subtitleGroups.map(\.key))
    return ordered.prefix(3).map { group in
      MediaItemAboutContent.LanguageLine(
        id: group.key,
        language: group.name,
        best: group.detailLines.first,
        hasSubtitles: subtitleKeys.contains(group.key),
        extraCount: max(0, group.detailLines.count - 1)
      )
    }
  }

  // MARK: Tags

  /// Type · country · genre as one line of capsules, above the table. Each tag that
  /// has a filter opens Search on it — the same destination the table rows used to
  /// have, but reachable in one place instead of scattered through three columns.
  private struct TagStrip: View {
    let values: [InfoValue]
    @Environment(NavigationState.self) var navigationState

    var body: some View {
      // Wraps rather than scrolls: the whole set should be readable at a glance, and
      // a horizontally-scrolling strip would put tags off-screen with no hint.
      FlowLayout(spacing: MediaItemInfoColumns.tagSpacing) {
        ForEach(values) { value in
          if let filter = value.filter {
            Button {
              navigationState.openSearch(filter: filter, title: value.title)
            } label: {
              TagCapsule(title: value.title)
            }
            .buttonStyle(DetailTileStyle.buttonStyle)
          } else {
            // No query behind it — reads the same, simply isn't a control.
            TagCapsule(title: value.title)
          }
        }
      }
#if os(tvOS)
      .focusSection()
#endif
    }
  }

  /// Left-aligned wrapping row. SwiftUI has no built-in flow container — `HStack`
  /// would run off the edge and `LazyVGrid` would force a fixed column width that a
  /// mix of "USA" and "Science Fiction" cannot share.
  private struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      let maxWidth = proposal.width ?? .infinity
      var rowWidth: CGFloat = 0
      var rowHeight: CGFloat = 0
      var totalHeight: CGFloat = 0
      var widest: CGFloat = 0

      for subview in subviews {
        let size = subview.sizeThatFits(.unspecified)
        if rowWidth > 0, rowWidth + spacing + size.width > maxWidth {
          widest = max(widest, rowWidth)
          totalHeight += rowHeight + spacing
          rowWidth = size.width
          rowHeight = size.height
        } else {
          rowWidth += rowWidth > 0 ? spacing + size.width : size.width
          rowHeight = max(rowHeight, size.height)
        }
      }
      widest = max(widest, rowWidth)
      totalHeight += rowHeight
      return CGSize(width: min(widest, maxWidth), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect,
                       proposal: ProposedViewSize,
                       subviews: Subviews,
                       cache: inout ()) {
      var x = bounds.minX
      var y = bounds.minY
      var rowHeight: CGFloat = 0

      for subview in subviews {
        let size = subview.sizeThatFits(.unspecified)
        if x > bounds.minX, x + size.width > bounds.maxX {
          x = bounds.minX
          y += rowHeight + spacing
          rowHeight = 0
        }
        subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
        x += size.width + spacing
        rowHeight = max(rowHeight, size.height)
      }
    }
  }

  private struct TagCapsule: View {
    let title: String

    var body: some View {
      Text(title)
        .font(MediaItemInfoColumns.valueFont)
        .foregroundStyle(Color.Piratic.text)
        .padding(.horizontal, MediaItemInfoColumns.tagHorizontalPadding)
        .padding(.vertical, MediaItemInfoColumns.tagVerticalPadding)
        .background(Capsule().fill(.thinMaterial))
    }
  }

  // MARK: Information cards

  /// One card of the information table. Purely presentational: with type / country /
  /// genre moved to `TagStrip`, nothing in here navigates, so it takes no focus and
  /// the remote skips straight past the whole block.
  private struct InfoCardView: View {
    let title: LocalizedStringKey
    let sections: [InfoSection]

    var body: some View {
      VStack(alignment: .leading, spacing: MediaItemInfoColumns.sectionSpacing) {
        Text(title)
          .font(MediaItemInfoColumns.cardTitleFont)
          .foregroundStyle(.secondary)

        ForEach(sections) { section in
          sectionBlock(section)
        }
      }
      .padding(MediaItemInfoColumns.cardPadding)
      // Equal share of the row — cards fill the page width instead of stacking to
      // the left at a fixed width.
      .frame(maxWidth: .infinity, alignment: .leading)

    }

    @ViewBuilder
    private func sectionBlock(_ section: InfoSection) -> some View {
      VStack(alignment: .leading, spacing: MediaItemInfoColumns.stackSpacing) {
        Text(LocalizedStringKey(section.caption))
          .font(MediaItemInfoColumns.captionFont)
          .foregroundStyle(Color.Piratic.subtitle)

        ForEach(section.values) { value in
          Text(value.title)
            .font(value.style == .note
                  ? MediaItemInfoColumns.captionFont
                  : MediaItemInfoColumns.plainValueFont)
            .foregroundStyle(value.style == .note
                             ? Color.Piratic.subtitle
                             : Color.Piratic.subtitle)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  private static func date(_ timestamp: Int) -> String {
    guard timestamp > 0 else { return "—" }
    return Date(timeIntervalSince1970: TimeInterval(timestamp))
      .formattedForDisplay(.init(date: .abbreviated, time: .omitted, locale: AppLanguage.lookupLocale))
  }

  // MARK: Footer

  /// Uploaded / Last Update plus quiet source buttons on non-TV — same secondary
  /// weight throughout, not another Information row. Internal rather than private: the
  /// tvOS page under the hero ends in the same line (`MediaItemTVPage`).
  struct InfoFooter: View {
    let mediaItem: MediaItem
    let attribution: Set<MetadataSourceID>
    let tmdbId: Int?
    let isSeries: Bool
    var debugLog: [SourceDebugEntry] = []
    var metadataPath: MetadataPathSwitch?
    /// The title on other sites, from Wikidata. Not on tvOS: there is no browser.
    var links: [ExternalLink] = []
    /// A concert's MusicBrainz, setlist.fm, Apple Music… pages, after the title's own sites.
    var musicLinks: [ConcertMusic.Link] = []
    @Environment(\.openURL) private var openURL
    @State private var showsDebugSheet = false

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        credits
#if !os(tvOS)
        if !links.isEmpty || !musicLinks.isEmpty {
          AboutFlowLayout(spacing: 10) {
            ForEach(links) { link in
              sourceButton(title: link.site.name, url: link.url)
            }
            ForEach(musicLinks, id: \.url) { link in
              sourceButton(title: link.name, url: link.url)
            }
          }
          .font(MediaItemInfoColumns.captionFont)
          .foregroundStyle(Color.Piratic.subtitle)
        }
#endif
      }
    }

    /// A flow, not an HStack: on a phone the row is wider than the screen, and an HStack
    /// squeezed every piece until «kino.watch» broke letter by letter (Sasha, 2026-11-29).
    /// The pieces stay whole and the row wraps between them, like the links under it.
    private var credits: some View {
      AboutFlowLayout(spacing: 10) {
        dates
#if !os(tvOS)
// creditText(label: "MediaItem_Source", value: "Kino.watch")
        // A TMDB-only title has no kino.pub page: no chip (the force-unwrap crashed).
        if let kinopubURL {
          sourceButton(title: "kino.watch", url: kinopubURL)
        }
        if attribution.contains(.tmdb) {
          sourceButton(title: "TMDB", url: tmdbURL)
        }
        // Dev tool. Not on tvOS (Sasha, 2026-10-06): a button on a remote is a focus stop
        // under the last row for something nobody at a sofa reads — Settings › Diagnostics
        // has the network log.
        debugButton
#endif
      }
      .font(MediaItemInfoColumns.captionFont)
      .foregroundStyle(Color.Piratic.subtitle)
#if !os(tvOS)
      .sheet(isPresented: $showsDebugSheet) {
        DebugLogView(entries: debugLog, metadataPath: metadataPath)
      }
#endif
    }

    /// Uploaded · Last Update on one line where it fits, else one above the other: the
    /// dot never starts or ends a wrapped line.
    @ViewBuilder
    private var dates: some View {
      // A title kino.pub does not have was never uploaded there.
      if mediaItem.createdAt > 0 {
        kinopubDates
      }
    }

    @ViewBuilder
    private var kinopubDates: some View {
      let uploaded = creditText(label: "MediaItem_Uploaded",
                                value: MediaItemInfoColumns.date(mediaItem.createdAt))
      if mediaItem.uploadedSameDayAsUpdated {
        uploaded
      } else {
        let updated = creditText(label: "MediaItem_LastUpdate",
                                 value: MediaItemInfoColumns.date(mediaItem.updatedAt))
        ViewThatFits(in: .horizontal) {
          Text("\(uploaded) · \(updated)")
          VStack(alignment: .leading, spacing: 2) {
            uploaded
            updated
          }
        }
      }
    }

    private var debugButton: some View {
      Button {
        showsDebugSheet = true
      } label: {
        HStack(alignment: .center, spacing: 4) {
          Text(verbatim: "Debug")
          Image(systemName: "ladybug")
        }
      }
      .buttonStyle(SourceChipButtonStyle())
    }

    private var kinopubURL: URL? {
      kinopubWebURL(mediaItem)
    }

    private var tmdbURL: URL {
      if let tmdbId {
        let kind = isSeries ? "tv" : "movie"
        return URL(string: "https://www.themoviedb.org/\(kind)/\(tmdbId)")!
      }
      return URL(string: "https://www.themoviedb.org")!
    }

    private func creditText(label: String, value: String) -> Text {
      Text("\(label.localized) \(value)")
    }

    private func sourceButton(title: String, url: URL) -> some View {
      Button {
        openURL(url)
      } label: {
        HStack(alignment: .center, spacing: 4) {
          Text(title)
          Image(systemName: "arrow.up.right")
        }
      }
      .buttonStyle(SourceChipButtonStyle())
    }
  }

  /// Raw request/response dump per source, for verifying what actually came back
  /// (and whether via our proxy) without a separate debugging setup. Dev tool —
  /// not for end users, hence the unlocalized "Debug"/verbatim labels throughout.
  private struct DebugLogView: View {
    let entries: [SourceDebugEntry]
    var metadataPath: MetadataPathSwitch?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
      NavigationStack {
        VStack(spacing: 0) {
          if let metadataPath {
            MetadataPathPicker(path: metadataPath)
              .padding([.horizontal, .top])
          }
          log
        }
        .platformNavigationTitle("Metadata debug (\(entries.count))")
#if !os(tvOS)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button {
              dismiss()
            } label: {
              Text("Close")
            }
          }
        }
#endif
      }
    }

    @ViewBuilder
    private var log: some View {
      if entries.isEmpty {
        ContentUnavailableView(
          "No requests recorded",
          systemImage: "questionmark.folder",
          description: Text(verbatim: "Either no metadata source is configured for this title, or every field on it came from kino.pub alone.")
        )
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 20) {
            ForEach(entries) { entry in
              DebugEntryRow(entry: entry)
            }
          }
          .padding()
        }
      }
    }
  }

  /// TMDB or v2 for the title this sheet was opened on — the comparison that used to sit
  /// over the page as a corner overlay (removed 2026-11-04, Sasha: never on the page).
  /// Flipping it reloads this title's metadata the other way; the time each path took
  /// stays in its segment so the two can be read side by side. The lasting choice is
  /// Settings › Diagnostics › "Title metadata from /v2/title".
  private struct MetadataPathPicker: View {
    let path: MetadataPathSwitch

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        Picker(selection: Binding(get: { path.usesTitleCard }, set: { path.select($0) })) {
          Text(verbatim: label("TMDB", titleCard: false)).tag(false)
          Text(verbatim: label("v2", titleCard: true)).tag(true)
        } label: {
          Text(verbatim: "Metadata source")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(!path.loaded)
        Text(verbatim: path.loaded ? path.summary : "…")
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(.secondary)
      }
    }

    private func label(_ title: String, titleCard enabled: Bool) -> String {
      if enabled == path.usesTitleCard, !path.loaded { return "\(title) · …" }
      guard let milliseconds = path.milliseconds[enabled] else { return title }
      return "\(title) · \(DebugEntryRow.elapsedLabel(milliseconds))"
    }
  }

  /// One source call: header always visible, body behind a disclosure and **collapsed by
  /// default**. Six expanded dumps made the sheet a wall of JSON you had to scroll past
  /// to find out which sources even answered — which is the first thing it should tell
  /// you. Collapsed also means `prettyPrinted` does not run for bodies nobody opened.
  private struct DebugEntryRow: View {
    let entry: SourceDebugEntry
    @State private var isExpanded = false

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Button {
          isExpanded.toggle()
        } label: {
          header
        }
#if os(tvOS)
        // `.plain` kills visible focus on tvOS; `.card` is the focusable-container
        // default. Same `#if` split Apple's own samples use on every card.
        .buttonStyle(.card)
#else
        .buttonStyle(.plain)
#endif

        if isExpanded {
          Text(entry.url)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.secondary)
#if !os(tvOS)
            .textSelection(.enabled)
#endif
          Text(Self.prettyPrinted(entry.responseBody))
            .font(.system(size: 11, design: .monospaced))
#if !os(tvOS)
            .textSelection(.enabled)
#endif
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.Piratic.selectionBackground.opacity(0.5),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
      }
      .padding(10)
      .background(Color.Piratic.selectionBackground.opacity(0.25),
                  in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .animation(.easeOut(duration: 0.15), value: isExpanded)
    }

    private var header: some View {
      HStack(spacing: 8) {
        Image(systemName: "chevron.right")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.secondary)
          .rotationEffect(.degrees(isExpanded ? 90 : 0))
        Text(verbatim: "\(entry.source.rawValue) · \(entry.endpoint)")
          .font(.system(size: 15, weight: .semibold))
        Spacer()
        // Size while closed: "did this one answer with anything" is the question the
        // collapsed row has to answer on its own, or closing them helped nothing.
        if let elapsed = entry.elapsedMilliseconds {
          Text(verbatim: Self.elapsedLabel(elapsed))
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)
        }
        if !isExpanded {
          Text(verbatim: Self.sizeLabel(entry.responseBody))
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.tertiary)
        }
        badge(entry.proxied ? "proxied" : "direct", tint: .secondary)
        badge(entry.succeeded ? "ok" : "failed", tint: entry.succeeded ? .green : .red)
      }
      .contentShape(Rectangle())
    }

    fileprivate static func elapsedLabel(_ milliseconds: Int) -> String {
      if milliseconds < 1000 { return "\(milliseconds) ms" }
      return String(format: "%.1f s", Double(milliseconds) / 1000)
    }

    private static func sizeLabel(_ raw: String) -> String {
      let bytes = raw.utf8.count
      return bytes < 1024 ? "\(bytes) B" : "\(bytes / 1024) KB"
    }

    private func badge(_ text: String, tint: Color) -> some View {
      Text(verbatim: text)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.15), in: Capsule())
    }

    /// Best-effort reformat for readability — falls back to the raw text as-is
    /// (e.g. for the non-JSON "no response"/"not found" placeholder bodies).
    private static func prettyPrinted(_ raw: String) -> String {
      guard let data = raw.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data),
            let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
            let text = String(data: pretty, encoding: .utf8)
      else { return raw }
      return text
    }
  }

  /// Dev-facing MetadataReferenceSection removed from the shipped footer (focus /
  /// bottom clutter). Restore from git history under this type if an API audit needs it.

#if os(tvOS)
  static let columnSpacing: CGFloat = 60
  static let sectionSpacing: CGFloat = 22
  static let stackSpacing: CGFloat = 4
  static let footerSpacing: CGFloat = 28
  static let cardPadding: CGFloat = 32
  static let cardCornerRadius: CGFloat = 24
  static let tagSpacing: CGFloat = 12
  static let tagHorizontalPadding: CGFloat = 22
  static let tagVerticalPadding: CGFloat = 12
#else
  static let columnSpacing: CGFloat = 28
  static let sectionSpacing: CGFloat = 16
  static let stackSpacing: CGFloat = 2
  static let footerSpacing: CGFloat = 20
  static let cardPadding: CGFloat = 16
  static let cardCornerRadius: CGFloat = 14
  static let tagSpacing: CGFloat = 8
  static let tagHorizontalPadding: CGFloat = 12
  static let tagVerticalPadding: CGFloat = 6
#endif

  /// Card titles inside the information table. Deliberately **not** `SectionHeader`:
  /// that is the page's *section* header — the thing that can carry a count, a
  /// chevron and a `NavigationLink` to a whole screen. What is inside the table is
  /// table chrome, and borrowing the section header here would advertise an
  /// affordance these titles do not have.
  static let cardTitleFont: Font = TypeScale.detailSection

  /// Captions and values differ by weight, not by size — the size is the page's one
  /// running-text token, shared with the hero and the rating captions.
  static let captionFont: Font = TypeScale.detailBody
  static let valueFont: Font = TypeScale.detailBody.weight(.regular)
  static let plainValueFont: Font = TypeScale.detailBody
}

/// Rating-tile cousin for footer source chips — light plate, hover brighten, press scale.
private struct SourceChipButtonStyle: ButtonStyle {
  func makeBody(configuration: ButtonStyle.Configuration) -> some View {
    Chip(configuration: configuration)
  }

  private struct Chip: View {
    let configuration: ButtonStyle.Configuration
    @State private var isHovered = false

    var body: some View {
      configuration.label
        .font(MediaItemInfoColumns.captionFont)
        .foregroundStyle(Color.Piratic.subtitle) // бля даже кнопку верстать приходитса бро???
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
          Color.Piratic.selectionBackground.opacity(isHovered ? 0.5 : 0),
          in: Capsule()
        )
        .scaleEffect(configuration.isPressed ? 0.96 : 1)
//        .shadow(color: .black.opacity(isHovered ? 0.18 : 0), radius: 6, y: 2)
        .animation(.easeOut(duration: 0.1), value: isHovered)
        .animation(.spring(response: 0.15, dampingFraction: 0.9), value: configuration.isPressed)
#if !os(tvOS)
        .onHover { isHovered = $0 }
//        .pointingHandCursorOnHover()
#endif
    }
  }
}

// MARK: - Shared bits

struct MediaItemSectionHeader: View {
  private let title: LocalizedStringKey
  private let count: String?
  /// Where the whole section opens. `nil` — and always on tvOS — leaves the header
  /// plain text: a navigating header on a remote is one more focus stop above every
  /// row, which is why `MediaPosterShelf` fences it the same way.
  private let destination: (any Hashable)?

  init(_ title: LocalizedStringKey, count: String? = nil, destination: (any Hashable)? = nil) {
    self.title = title
    self.count = count
    self.destination = destination
  }

  var body: some View {
#if os(tvOS)
    header(showsChevron: false)
#else
    if let destination {
      NavigationLink(value: destination) {
        header(showsChevron: true)
      }
      .buttonStyle(RowHeaderButtonStyle())
    } else {
      header(showsChevron: false)
    }
#endif
  }

  /// On the page margin, as the first card under it (`PageMargins`).
  @Environment(\.pageMargins) private var pageMargins

  private func header(showsChevron: Bool) -> some View {
    SectionHeader(title,
                  count: count,
                  showsChevron: showsChevron,
                  leadingInset: pageMargins?.leading ?? MediaItemLayout.horizontalInset)
  }
}

enum MediaItemLayout {
  /// The page's scroll view names its own frame so non-tvOS heroes can tell where
  /// they sit relative to what is on screen — see `MediaItemHeroView.visibilityProbe`.
  static let scrollSpace = "MediaItemScroll"

  // No `headerFont` here (nor on `MediaItemInfoColumns`): every section title on this
  // page goes through `SectionHeader`, which owns the font and the vibrant-secondary
  // treatment. Both constants were three hand-picked point sizes that had already
  // drifted from `TypeScale.rowHeader` — the token the shared header actually uses.

  // The page's vertical rhythm is three numbers, the poster shelves' (`MediaPosterShelf`),
  // and no section picks its own: `headerSpacing` from a section's header to its content,
  // `railPadding` above and below a horizontal rail, `sectionSpacing` from one section to
  // the next. Before, each section had its own header gap (6, 12, 12 + 14) and the rails
  // without padding sat tighter on the section below them (Sasha, 2026-11-30).

  /// Header → content: the shelves' own gap, so every section reads like «Ещё от этих создателей».
#if os(tvOS)
  static let headerSpacing: CGFloat = 6
#else
  static let headerSpacing: CGFloat = Metrics.sectionHeaderSpacing
#endif
  /// Above and below a horizontal rail, as the shelves' rails carry it.
  static let railPadding: CGFloat = Metrics.focusPadding

#if os(tvOS)
  static let horizontalInset: CGFloat = 80
  static let sectionSpacing: CGFloat = 44
  /// The page's edges: hero → the first rail, and a sub-page's list from its top and bottom.
  static let pageSpacing: CGFloat = sectionSpacing
  /// Clears focus lift under the info panel + safe area.
  static let bottomPadding: CGFloat = 0
  /// Share of the viewport the hero occupies at rest — the remainder is the peek of
  /// the first section that says "there is more below". Expressed as a fraction, not
  /// a point inset, because that is the form Apple's tvOS layout guidance uses for a
  /// showcase header, and because it holds on any screen height rather than being
  /// tuned for one.
  static let heroFraction: CGFloat = 1
#elseif os(macOS)
  static let horizontalInset: CGFloat = 40
  /// Home's row spacing.
  static let sectionSpacing: CGFloat = Metrics.rowSpacing
  static let pageSpacing: CGFloat = 30
  static let bottomPadding: CGFloat = pageSpacing
#else
  static let horizontalInset: CGFloat = 20
  /// Home's row spacing.
  static let sectionSpacing: CGFloat = Metrics.rowSpacing
  static let pageSpacing: CGFloat = 24
  static let bottomPadding: CGFloat = pageSpacing
#endif
}

// MARK: - Plot

/// The synopsis, clamped to a few lines. Selecting it opens the full text in the
/// info popup rather than expanding in place.
///
/// On tvOS the paragraph is always a `.borderless` button: focus and Select belong
/// to that button, and Select opens the popup. A `.focusable()` wrapper on top of
/// it takes the focus itself, so the button never highlights and Select never
/// presses it.
struct MediaItemPlotView: View {

  let title: String
  let plot: String
  /// Set in bold in front of the plot: «3 серия: Название.» once a series is under way —
  /// the plot is then that episode's (Sasha, 2026-11-08).
  var lead: String? = nil
  /// The whole text, no clamp: the poster hero has the room and nothing to fade over
  /// (Sasha, 2026-11-08).
  var expandsFully: Bool = false
  /// Lines before the clamp, when not the platform's (`lineLimit`): two under the phone
  /// hero's Play (Sasha, 2026-11-16).
  var maxLines: Int? = nil
  /// Every line centred (the phone hero).
  var centered: Bool = false
  /// Shared with the other hero controls so focusing the plot does not count as
  /// leaving the hero (and killing the trailer).
  @FocusState.Binding var focus: MediaItemFocusTarget?
  /// tvOS: the synopsis stays out of the focus chain until an action has claimed
  /// entry focus — otherwise it is the topmost focusable and steals Play on open
  /// (blink). Once true, Up from Play reaches it as usual.
  var allowsFocus: Bool = true
  /// Under the popup's title: the original (or international) name.
  var popupSubtitle: String? = nil
  /// The title the popup summarises — genres, the facts line with its badges, and the
  /// information table under the full synopsis. Nil shows the synopsis alone.
  var summary: MediaItemSynopsisSummary? = nil
  /// Opens something else in place of this view's own popup: the episode's Info with its
  /// «Сериал | Сезон | Серия» tabs when the synopsis is that episode's (Sasha, 2026-11-29).
  var onOpen: (() -> Void)? = nil
  /// Bumped from outside — a tap on the hero's logo or facts — to open the same Info as
  /// a tap on the synopsis.
  var openRequest: Int = 0

  /// Clamped and unconstrained heights of the synopsis *including* the trailing «ЕЩЁ»
  /// token, updated directly via `onGeometryChange` (as in ryanashcraft/Expandable).
  /// Never reset to zero on text changes: when one two-line clamped plot replaces
  /// another during loading, the clamped height does not change, so zeroing it left
  /// `clampedHeight` stuck at 0 and hid «ЕЩЁ».
  @State private var fullHeight: CGFloat = 0
  @State private var clampedHeight: CGFloat = 0
  @State private var isPresented = false

  /// Whether the paragraph + «ЕЩЁ» exceeds `lineLimit` and needs the bottom-trailing
  /// cutout + fade rather than an inline capsule after the last word.
  private var isTruncated: Bool {
    guard !expandsFully else { return false }
    return fullHeight > 0 && clampedHeight > 0 && fullHeight > clampedHeight + 1
  }

  var body: some View {
    // Heights only, measured outside the button so the tvOS focus snapshot sees only
    // the clamped visible paragraph.
    ZStack(alignment: .topLeading) {
      plotMeasurement
      content
    }
    .frame(maxWidth: Self.maxWidth, alignment: centered ? .center : .leading)
    .environment(\.plotCentered, centered)
  }

  /// Always the control, on every platform — the synopsis is the canonical "there is
  /// more of this" surface, so it always opens rather than only when the clamp bit.
  /// The "More" hint still depends on truncation: that is a statement about the text,
  /// not about whether the control exists.
  ///
  /// On tvOS this is a `.borderless` button, the same style as a season tab. The
  /// stock style paints its highlight onto the first `Image` in the label, so a
  /// text-only paragraph gets nothing visible — `PlotParagraphLabel` draws the
  /// plate itself, and only while that button is focused. `.hoverEffect(.lift)`
  /// painted the same plate whether or not the button was focused. A
  /// `.focusSection()` on the button kept Up from the action row from landing on
  /// it. The inset sits inside the label so the plate clears the glyphs; the same
  /// amount is removed outside the button so the lines under it do not move.
  @ViewBuilder
  private var content: some View {
#if os(tvOS)
    Group {
      if allowsFocus {
        Button {
          if let onOpen { onOpen() } else { isPresented = true }
        } label: {
          PlotParagraphLabel(text: paragraphText, isTruncated: isTruncated, lineLimit: lineLimit)
        }
        .focused($focus, equals: .plot)
        .buttonStyle(.borderless)
        .padding(.horizontal, -Self.focusInsetH)
        .padding(.vertical, -Self.focusInsetV)
        .accessibilityIdentifier("hero.plot")
        .infoPopup(popupTitle, subtitle: popupBarSubtitle, isPresented: $isPresented) {
          popupContent
        }
        .onChange(of: isPresented) { _, presented in
          if !presented { focus = .plot }
        }
      } else {
        // Identical paint to the button label, not in the focus chain — Play owns
        // entry until an action has claimed focus (then this swaps to the Button).
        PlotParagraphLabel(text: paragraphText, isTruncated: isTruncated, lineLimit: lineLimit)
          .padding(.horizontal, -Self.focusInsetH)
          .padding(.vertical, -Self.focusInsetV)
          .accessibilityIdentifier("hero.plot")
      }
    }
#else
    // The tvOS popup's content (facts line, synopsis, audio, subtitles, information) in
    // the system sheet (Sasha, 2026-10-30).
    if let onOpen {
      Button(action: onOpen) {
        PlotParagraph(text: paragraphText, isTruncated: isTruncated, lineLimit: lineLimit)
          .modifier(PlotHoverPlate())
      }
      .buttonStyle(InfoPopupTriggerStyle.textButtonStyle)
      .onChange(of: openRequest) { _, _ in onOpen() }
    } else {
      PlotParagraph(text: paragraphText, isTruncated: isTruncated, lineLimit: lineLimit)
        .modifier(PlotHoverPlate())
        .expandsIntoInfoPopup(title: popupTitle, subtitle: popupBarSubtitle, chrome: .text,
                              openRequest: openRequest) {
          popupContent
        }
    }
#endif
  }

  /// «Информация» in the bar and the title's name large in the body (Sasha, 2026-11-29);
  /// the name in the bar when there is only the plot to show.
  private var popupTitle: Text {
    summary == nil ? Text(title) : Text("Information")
  }

  private var popupBarSubtitle: Text? {
    summary == nil ? popupSubtitle.map { Text(verbatim: $0) } : nil
  }

  @ViewBuilder
  private var popupContent: some View {
    if let summary {
      // With a lead the plot is an episode's, not kino.pub's.
      SeriesInfoPopupContent(model: .init(title: title, originalTitle: popupSubtitle,
                                          plot: popupPlot,
                                          source: lead == nil && plot == summary.mediaItem.plot ? summary.plotSource : nil,
                                          summary: summary))
    } else {
      expandedPlot
    }
  }

  private var expandedPlot: some View {
    Text(popupPlot)
      .font(InfoPopupMetrics.bodyFont)
      .foregroundStyle(Color.Piratic.subtitle)
      .multilineTextAlignment(.leading)
  }

  /// The lead in semibold, then the plot — one run of text, so the lead flows into the
  /// plot on the same line and the clamp counts both.
  private var paragraphText: AttributedString {
    var body = AttributedString(Self.heroParagraph(plot))
    guard let lead, !lead.isEmpty else { return body }
    var bold = AttributedString(lead + " ")
    bold.inlinePresentationIntent = .stronglyEmphasized
    body = bold + body
    return body
  }

  /// What the hero shows of a synopsis: its first paragraph as one block (Sasha,
  /// 2026-11-29). Everything after a blank line is left to «ЕЩЁ», and a single line
  /// break inside the paragraph reads as a space. The popup keeps the text as written.
  static func heroParagraph(_ plot: String) -> String {
    let text = plot.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    let paragraphs = text.components(separatedBy: "\n")
      .split(whereSeparator: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
    guard let first = paragraphs.first else { return plot.trimmingCharacters(in: .whitespacesAndNewlines) }
    return first
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .joined(separator: " ")
  }

  /// The popup's text: the same words, plain.
  private var popupPlot: String {
    guard let lead, !lead.isEmpty else { return plot }
    return lead + " " + plot
  }

  /// Clamped and unclamped heights, proposed the synopsis width. Hidden, and not
  /// part of the button label, so neither one changes what focus snapshots.
  private var lineLimit: Int? { expandsFully ? nil : (maxLines ?? Self.lineLimit) }

  private var plotMeasurement: some View {
    PlotParagraph.inlineMoreText(paragraphText, capsuleFill: .clear)
      .font(Self.font)
      .lineLimit(lineLimit)
      .multilineTextAlignment(centered ? .center : .leading)
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { clampedHeight = $0 }
      .background(alignment: .topLeading) {
        PlotParagraph.inlineMoreText(paragraphText, capsuleFill: .clear)
          .font(Self.font)
          .lineLimit(nil)
          .multilineTextAlignment(centered ? .center : .leading)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
      }
      .hidden()
      .accessibilityHidden(true)
      .allowsHitTesting(false)
  }

  /// Fade width ahead of «ЕЩЁ», matching Expandable's trailing cutout gradient.
  static let moreFadeWidth: CGFloat = 60

  /// System text styles rather than hand-picked point sizes: the synopsis sits next
  /// to real tvOS controls and has to be on the same scale they are. The label is a
  /// step below the paragraph.
  static var moreFont: Font { font.weight(.semibold) }

#if os(tvOS)
  /// Room between the glyphs and a focused shape's corner radius. Cancelled by the
  /// negative padding on the button, so it does not move the lines around it.
  static let focusInsetH: CGFloat = 20
  static let focusInsetV: CGFloat = 12
  static let lineLimit = 5
  /// A reading measure, as on the Mac (Sasha, 2026-10-30: 820 pt on the TV).
  static let maxWidth: CGFloat = 880
  static let moreInsetH: CGFloat = 14
  static let moreInsetV: CGFloat = 2
  static let inlineGapSpaces = "   "
#else
  /// The tvOS plate's room around the glyphs, drawn outside the paragraph's frame so
  /// the hover plate moves nothing.
  static let focusInsetH: CGFloat = 10
  static let focusInsetV: CGFloat = 6
  static let lineLimit = 5
  /// A reading measure, not the window: on a wide Mac window the synopsis ran the
  /// full width of the page (Sasha, 2026-10-29: 660 pt).
  static let maxWidth: CGFloat = 650
  static let moreInsetH: CGFloat = 8
  static let moreInsetV: CGFloat = 1
  static let inlineGapSpaces = "    "
#endif

  static var font: Font {
#if os(iOS) || os(visionOS)
    if UIDevice.current.userInterfaceIdiom == .pad { return TypeScale.tabletHeroSynopsis }
#endif
    return TypeScale.detailBody
  }

  /// Half the paragraph font's x-height: «ЕЩЁ»'s capsule is centred that far above the
  /// last line's baseline — the line's optical middle, CSS's `vertical-align: middle`.
  /// Centred on the line box, the capsule stood on the baseline with its label and read
  /// high next to lowercase words (Sasha, 2026-12-04: «будто baseline text стоит»). The
  /// platform font of `font`'s text style, so it follows Dynamic Type.
  static var lineMiddleAboveBaseline: CGFloat {
#if os(macOS)
    NSFont.preferredFont(forTextStyle: .body).xHeight / 2
#elseif os(tvOS)
    UIFont.preferredFont(forTextStyle: .caption2).xHeight / 2
#else
    UIFont.preferredFont(forTextStyle: UIDevice.current.userInterfaceIdiom == .pad ? .subheadline : .callout)
      .xHeight / 2
#endif
  }

  static func moreCapsuleFill(contrast: ColorSchemeContrast) -> Color {
    Color.Piratic.text.opacity(contrast == .increased ? 0.35 : 0.2)
  }
}

/// The clamped synopsis with the «ЕЩЁ» hint at its end, as the Apple TV app draws it: a
/// light capsule, the words before it fading out rather than cut by an ellipsis
/// (Sasha, 2026-11-08). Always present — tapping the synopsis opens the full details
/// sheet (audio, subtitles, video, facts) even when the episode blurb itself is short.
///
/// Two cases, both bounded by `lineLimit`:
/// - When `text + ЕЩЁ` overflows `lineLimit`, [Expandable](https://github.com/ryanashcraft/Expandable)'s
///   `ZStack(alignment: .bottomTrailing)` + inverted mask pins the capsule to the last
///   line and fades the glyphs under it.
/// - When `text + ЕЩЁ` fits within `lineLimit`, `TextRenderer` draws the same capsule
///   inline on the trailing «ЕЩЁ» run so TextKit wraps and centres it naturally without
///   ever adding a line past `lineLimit`.
struct PlotParagraph: View {
  let text: AttributedString
  let isTruncated: Bool
  let lineLimit: Int?

  @Environment(\.plotCentered) private var centered
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    if isTruncated {
      framedParagraph
        .transaction { $0.animation = nil }
        .plotInvertedMask {
          moreCutout
        }
        // On the last line's middle, not its bottom (`lineMiddleAboveBaseline`); an
        // overlay, so the capsule never makes the paragraph taller.
        .overlay(alignment: Self.lastLine) {
          SynopsisMoreHint()
            .modifier(OnLineMiddle())
            .allowsHitTesting(false)
        }
    } else {
      Self.inlineMoreText(text, capsuleFill: MediaItemPlotView.moreCapsuleFill(contrast: contrast))
        .font(MediaItemPlotView.font)
        .foregroundStyle(Color.Piratic.text)
        .lineLimit(lineLimit)
        .multilineTextAlignment(centered ? .center : .leading)
        .textRenderer(
          SynopsisMoreTextRenderer(
            insetH: MediaItemPlotView.moreInsetH,
            insetV: MediaItemPlotView.moreInsetV,
            middleAboveBaseline: MediaItemPlotView.lineMiddleAboveBaseline
          )
        )
        .transaction { $0.animation = nil }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: centered ? .infinity : nil, alignment: centered ? .center : .leading)
    }
  }

  static func inlineMoreText(_ text: AttributedString, capsuleFill: Color) -> Text {
    let word = "Synopsis_More".localized.uppercased()
    let badge = Text(verbatim: word)
      .font(MediaItemPlotView.moreFont)
      .customAttribute(SynopsisMoreBadgeAttribute(fill: capsuleFill))
    return Text("\(Text(text))\(MediaItemPlotView.inlineGapSpaces)\(badge)\u{00A0}\u{00A0}")
  }

  /// The trailing end of the paragraph's last line, where «ЕЩЁ» goes.
  private static let lastLine = Alignment(horizontal: .trailing, vertical: .lastTextBaseline)

  /// Invisible stand-in for the hint, plus a leading fade, punched out of the text
  /// (Expandable's `expandButtonCutout`), placed exactly as the hint is: on a hidden copy
  /// of the paragraph, whose last baseline it is aligned to.
  private var moreCutout: some View {
    framedParagraph
      .hidden()
      .overlay(alignment: Self.lastLine) {
        SynopsisMoreHint()
          .opacity(0)
          .modifier(OnLineMiddle())
          .overlay(Color.black)
          .overlay(alignment: .leading) {
            LinearGradient(
              colors: [.clear, .black],
              startPoint: .leading,
              endPoint: .trailing
            )
            .frame(width: MediaItemPlotView.moreFadeWidth)
            .offset(x: -MediaItemPlotView.moreFadeWidth)
            .flipsForRightToLeftLayoutDirection(true)
          }
      }
  }

  private var framedParagraph: some View {
    paragraph
      .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
  }

  private var paragraph: some View {
    Text(text)
      .font(MediaItemPlotView.font)
      .foregroundStyle(Color.Piratic.text)
      .lineLimit(lineLimit)
      .multilineTextAlignment(centered ? .center : .leading)
      .fixedSize(horizontal: false, vertical: true)
  }
}

private struct SynopsisMoreBadgeAttribute: TextAttribute, Hashable, Sendable {
  let fill: Color
}

/// The capsule's middle on the paragraph line's middle: its baseline guide sits half an
/// x-height below its centre (`MediaItemPlotView.lineMiddleAboveBaseline`).
/// Read in `body` (main actor) rather than in the guide's Sendable closure; the Dynamic
/// Type size is read so a text-size change re-evaluates it.
private struct OnLineMiddle: ViewModifier {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  func body(content: Content) -> some View {
    let middleAboveBaseline = MediaItemPlotView.lineMiddleAboveBaseline
    return content.alignmentGuide(.lastTextBaseline) { d in
      d.height / 2 + middleAboveBaseline
    }
  }
}

private struct SynopsisMoreTextRenderer: TextRenderer {
  let insetH: CGFloat
  let insetV: CGFloat
  /// The line's middle above its baseline: the capsule and its label move there from
  /// the badge run's own box, which stands on the baseline.
  let middleAboveBaseline: CGFloat

  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    for line in layout {
      var badgeRect: CGRect?
      var badgeFill: Color?
      for run in line {
        if let badge = run[SynopsisMoreBadgeAttribute.self] {
          badgeRect = badgeRect.map { $0.union(run.typographicBounds.rect) } ?? run.typographicBounds.rect
          badgeFill = badge.fill
        }
      }
      if let rect = badgeRect, let fill = badgeFill {
        let shift = max(0, insetH - rect.minX)
        let lift = line.typographicBounds.origin.y - middleAboveBaseline - rect.midY
        let pill = rect.offsetBy(dx: shift, dy: lift).insetBy(dx: -insetH, dy: -insetV)
        context.fill(
          Path(roundedRect: pill, cornerRadius: pill.height / 2, style: .continuous),
          with: .color(fill)
        )
        for run in line {
          if run[SynopsisMoreBadgeAttribute.self] != nil, shift > 0 || lift != 0 {
            var shifted = context
            shifted.translateBy(x: shift, y: lift)
            shifted.draw(run)
          } else {
            context.draw(run)
          }
        }
      } else {
        for run in line {
          context.draw(run)
        }
      }
    }
  }
}

extension EnvironmentValues {
  /// The synopsis is centred (`MediaItemPlotView.centered`), for the paragraph inside it.
  @Entry var plotCentered: Bool = false
}

/// «ЕЩЁ» in a light capsule — the label's colour at 20 % behind it, so it reads on the
/// forced-dark hero over a picture and on the system background alike.
struct SynopsisMoreHint: View {
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    Text("Synopsis_More")
      .font(MediaItemPlotView.moreFont)
      .textCase(.uppercase)
      .foregroundStyle(Color.Piratic.text)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, MediaItemPlotView.moreInsetH)
      .padding(.vertical, MediaItemPlotView.moreInsetV)
      .background(Capsule().fill(MediaItemPlotView.moreCapsuleFill(contrast: contrast)))
      .accessibilityHidden(true)
  }
}

extension View {
  /// Expandable's inverted mask: punch `mask` out of an otherwise opaque rectangle so
  /// text clears under «ЕЩЁ» and its fade.
  fileprivate func plotInvertedMask<Mask: View>(
    alignment: Alignment = .center,
    @ViewBuilder _ mask: () -> Mask
  ) -> some View {
    self.mask {
      Rectangle()
        .overlay(alignment: alignment) {
          mask()
            .blendMode(.destinationOut)
        }
        .compositingGroup()
    }
  }
}

#if os(tvOS)
/// The synopsis label. `.borderless` paints its focus highlight onto the first
/// `Image` in a label; a paragraph has none, so nothing shows when it is focused.
/// A `.regularMaterial` plate fills that in, and only while this button is focused.
/// `isFocused` is read here, inside the label, because outside the button (after
/// `.buttonStyle`) the environment stays false.
private struct PlotParagraphLabel: View {
  let text: AttributedString
  let isTruncated: Bool
  let lineLimit: Int?

  @Environment(\.isFocused) private var isFocused

  var body: some View {
    PlotParagraph(text: text, isTruncated: isTruncated, lineLimit: lineLimit)
    .padding(.horizontal, MediaItemPlotView.focusInsetH)
    .padding(.vertical, MediaItemPlotView.focusInsetV)
    .background {
      if isFocused {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .fill(plate)
      }
    }
    .animation(.easeOut(duration: 0.2), value: isFocused)
  }

  @Environment(\.colorScheme) private var colorScheme

  /// A light veil over the picture, not a material: the hero is forced dark there, and
  /// `.thinMaterial` came out dark on dark art — the focused synopsis was all but
  /// invisible (Sasha, 2026-10-25). On the light system background a faint dark tint.
  private var plate: Color {
    colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.08)
  }
}
#endif

#if !os(tvOS)
/// The tvOS focus plate for a pointer: the synopsis opens the info popup, and with no
/// chrome at rest nothing said so until it was clicked. Shown while the pointer is over
/// it, in the system fill, so it follows the hero's forced-dark chrome over a picture
/// and the appearance without one.
private struct PlotHoverPlate: ViewModifier {
  @State private var isHovered = false

  func body(content: Content) -> some View {
    content
      .background {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(.thinMaterial)
          .padding(.horizontal, -MediaItemPlotView.focusInsetH)
          .padding(.top, -MediaItemPlotView.focusInsetV)
          .padding(.bottom, -MediaItemPlotView.focusInsetV-2)
          .opacity(isHovered ? 1 : 0)
//          .padding(.bottom, 2)
      }
      .onHover { isHovered = $0 }
      .animation(.easeOut(duration: 0.15), value: isHovered)
  }
}
#endif

/// A popup's subject, large at the top of its body, with a line under it: the series'
/// name over its original, an episode's over «1 сезон, 6 серия · Pilot» (Sasha,
/// 2026-11-29: the bar holds the tabs or «Информация»).
struct InfoPopupHeading: View {
  let title: String
  var subtitle: String? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: title)
        .font(InfoPopupMetrics.headingFont)
        .foregroundStyle(Color.Piratic.text)
        .fixedSize(horizontal: false, vertical: true)
      if let subtitle {
        Text(verbatim: subtitle)
          .font(InfoPopupMetrics.subtitleFont)
          .foregroundStyle(Color.Piratic.subtitle)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// A description and, under it, who wrote it: «Источник: TMDB» (Sasha, 2026-11-29).
struct InfoPopupDescription: View {
  let text: String
  var source: String? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: text)
        .font(InfoPopupMetrics.bodyFont)
        .foregroundStyle(Color.Piratic.text)
        .fixedSize(horizontal: false, vertical: true)
      if let source {
        Text(verbatim: String(format: "MediaItem_DescriptionSource".localized, source))
          .font(InfoPopupMetrics.captionFont)
          .foregroundStyle(Color.Piratic.subtitle)
      }
    }
  }
}

/// The title's own Info: its name large, the original under it, then the synopsis popup's
/// plot, facts, sound and picture. The hero's «Информация» and the «Сериал» tab of the
/// episode and season popups.
struct SeriesInfoPopupContent: View {
  struct Model {
    var title: String
    var originalTitle: String?
    var plot: String
    /// Who wrote `plot`; nil when not known.
    var source: String?
    var summary: MediaItemSynopsisSummary

    /// kino.pub's plot, else the metadata's own description.
    init(title: String, originalTitle: String?, summary: MediaItemSynopsisSummary) {
      self.title = title
      self.originalTitle = originalTitle
      self.summary = summary
      let plot = summary.mediaItem.plot.trimmingCharacters(in: .whitespacesAndNewlines)
      if !plot.isEmpty {
        self.plot = plot
        self.source = summary.plotSource
      } else {
        self.plot = summary.metadata.overview ?? ""
        self.source = nil
      }
    }

    init(title: String, originalTitle: String?, plot: String, source: String?,
         summary: MediaItemSynopsisSummary) {
      self.title = title
      self.originalTitle = originalTitle
      self.plot = plot
      self.source = source
      self.summary = summary
    }
  }

  let model: Model

  var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      InfoPopupHeading(title: model.title, subtitle: model.originalTitle)
      MediaItemSynopsisPopupContent(plot: model.plot, summary: model.summary, source: model.source)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// What the synopsis popup summarises besides the text itself.
struct MediaItemSynopsisSummary {
  var mediaItem: MediaItem

  /// Who wrote `mediaItem.plot`: kino.pub for its own titles; a page kino.pub does not have
  /// (a negative stand-in id, `ExternalTitle`) carries TMDB's overview there (Sasha,
  /// 2026-12-07: «Источник: Кинопаб» without a sign-in was wrong).
  var plotSource: String {
    mediaItem.id < 0 ? "TMDB" : "Collection_SourceName".localized
  }
  /// TMDB's answer: certification, air dates, s tatus. Empty until it lands.
  var metadata: TitleMetadata = TitleMetadata()
}

/// The synopsis popup: full plot first, then the same metadata strip as the title page
/// (genres, age chips, quality marks — Sasha, 2026-11-25), then audio / subtitles /
/// video / information. No row repeats the strip (a «Год: 2006» row told nobody anything).
struct MediaItemSynopsisPopupContent: View {
  let plot: String
  let summary: MediaItemSynopsisSummary
  /// Who wrote the plot, named under it: «kino.pub».
  var source: String? = nil

  private var item: MediaItem { summary.mediaItem }
  private var metadata: TitleMetadata { summary.metadata }

  var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      // TMDB's tagline over the text, in italics as TMDB sets it (Sasha, 2026-12-07).
      if let tagline = metadata.tagline?.trimmingCharacters(in: .whitespacesAndNewlines), !tagline.isEmpty {
        Text(verbatim: tagline)
          .font(InfoPopupMetrics.bodyFont.italic())
          .foregroundStyle(Color.Piratic.subtitle)
          .fixedSize(horizontal: false, vertical: true)
      }

      InfoPopupDescription(text: plot, source: source)

      stripLine

      // A rule between the title's own lines and its sections (Sasha, 2026-12-06).
      if hasSections {
        Divider()
          .padding(.top, InfoPopupMetrics.sectionTopSpacing)
      }

      if !audioGroups.isEmpty {
        InfoPopupSection(Text("Audio")) {
          ForEach(audioGroups) { group in
            InfoPopupAudioLanguage(group: group)
          }
        }
      }

      let subtitles = subtitleLanguages
      if !subtitles.isEmpty {
        InfoPopupSection(Text("Subtitles")) {
          // A language with CC / forced tracks gets its own row with the mark; the rest
          // stay one comma line.
          ForEach(subtitles.filter(\.hasMarks)) { language in
            InfoPopupSubtitleLanguage(language: language)
          }
          let plain = subtitles.filter { !$0.hasMarks }.map(\.name)
          if !plain.isEmpty {
            Text(verbatim: plain.joined(separator: ", "))
              .font(InfoPopupMetrics.rowFont)
              .foregroundStyle(Color.Piratic.text)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }

      if !videoLines.isEmpty {
        InfoPopupSection(Text("MediaItem_SpecVideo")) {
          // Each file's mark on its own line, at the line's size as [CC] and [DUB] sit in
          // theirs: «[4K] 1600p · h265 · 3840×1600». Not a big pair beside the heading,
          // which drew them larger than the hero's (Sasha, 2026-12-09).
          VStack(alignment: .leading, spacing: 2) {
            ForEach(videoRows, id: \.text) { row in
              HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let badge = row.badge {
                  MediaBadgeImages([badge])
                }
                Text(verbatim: row.text)
              }
            }
          }
          .font(InfoPopupMetrics.rowFont)
          .foregroundStyle(Color.Piratic.text)
          .fixedSize(horizontal: false, vertical: true)
        }
      }

      let facts = self.facts
      if !facts.isEmpty {
        InfoPopupSection(Text("Information")) {
          // A third more room between the rows than inside a section (Sasha, 2026-12-07).
          VStack(alignment: .leading, spacing: InfoPopupMetrics.factSpacing) {
            ForEach(facts, id: \.label) { fact in
              if fact.companies.contains(where: { $0.logoURL != nil }) {
                InfoPopupCompaniesFact(label: Text(LocalizedStringKey(fact.label)),
                                       companies: fact.companies)
              } else {
                InfoPopupFact(Text(LocalizedStringKey(fact.label)), value: fact.value)
              }
            }
          }
        }
      }
    }
  }

  private var hasSections: Bool {
    !audioGroups.isEmpty || !subtitleLanguages.isEmpty || !videoLines.isEmpty || !facts.isEmpty
  }

  // MARK: Strip (mirrors the title page)

  /// The hero's two lines: kind · years · genres · country, then the playback line under
  /// the synopsis — «22 мин [HD] 〰 Рус, Eng [MVO] [12+] [TV-PG]» — in its order and with
  /// its labels (`TitlePlaybackFacts`; Sasha, 2026-12-01). Here it wraps rather than give
  /// pieces up as the hero's one line does.
  @ViewBuilder
  private var stripLine: some View {
    let blocks = TitleInfoStripFacts.textBlocks(mediaItem: item, metadata: metadata)
    let playback = TitlePlaybackFacts(
      mediaItem: item, metadata: metadata,
      runtime: TitlePlaybackFacts.runtime(mediaItem: item),
      ratings: stripRatings)
    let pictograms = FeatureFlags.advisoryPictograms ? AdvisoryPictogram.from(metadata) : []
    // Only marks left for the second line (an age, pictograms): they go at the end of the
    // first, wrapping when they do not fit (Sasha, 2026-12-07: «18+ влезет в первую строку»).
    let marksOnly = playback.runtime == nil && playback.quality.isEmpty && playback.languages.isEmpty
      && playback.voicing == nil && !playback.captions
    if !blocks.isEmpty || !playback.isEmpty || !pictograms.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        if !blocks.isEmpty {
          AboutFlowLayout(spacing: 8, lineSpacing: 6) {
            ForEach(blocks, id: \.self) { block in
              Text(verbatim: block)
                .lineLimit(1)
            }
            if marksOnly {
              TitlePlaybackItems(facts: playback)
              if !pictograms.isEmpty {
                AdvisoryPictogramsView(pictograms: pictograms)
              }
            }
          }
        }
        if !(marksOnly && !blocks.isEmpty) && (!playback.isEmpty || !pictograms.isEmpty) {
          AboutFlowLayout(spacing: MediaItemHeroView.metaSpacing, lineSpacing: 6) {
            TitlePlaybackItems(facts: playback)
            if !pictograms.isEmpty {
              AdvisoryPictogramsView(pictograms: pictograms)
            }
          }
        }
      }
      .font(InfoPopupMetrics.captionFont)
      .foregroundStyle(Color.Piratic.subtitle)
    }
  }

  /// The strip's age marks plus the certificate of the title's own country when it says
  /// something else: «18+ TV-MA» for South Park (Sasha, 2026-12-07).
  private var stripRatings: [String] {
    var ratings = MediaItemDisplayPreferences.ageRatingsForInfoStrip(metadata.ageRating)
    if MediaItemDisplayPreferences.showAgeRatingBadge,
       MediaItemDisplayPreferences.showForeignAgeRating,
       let original = metadata.originalAgeRating?.trimmingCharacters(in: .whitespacesAndNewlines),
       !original.isEmpty,
       !ratings.contains(where: { AgeRatingPresentation.same($0, original) }),
       !AgeRatingPresentation.same(metadata.ageRating ?? "", original) {
      ratings.append(original)
    }
    return ratings
  }

  // MARK: Sections

  private var preferredLanguages: [String] { mediaItemPreferredLanguages() }

  /// Every language, preferred ones first, each with the dubs and voice-overs it comes in.
  private var audioGroups: [MediaLanguageGroup] {
    item.audioLanguageGroups(preferredLanguages: preferredLanguages,
                             languages: metadata.titleLanguages)
  }

  /// Each subtitle language with whether it has CC / forced tracks.
  private var subtitleLanguages: [InfoPopupSubtitleLanguage.Language] {
    let tracks = item.detailSubtitleTracks
    return item.subtitleLanguageGroups(preferredLanguages: preferredLanguages).map { group in
      let own = tracks.filter { SubtitleTracks.languageKey($0.lang) == group.key }
      return .init(key: group.key, name: group.name,
                   hasCC: own.contains(where: \.isCC),
                   hasForced: own.contains(where: \.isForced))
    }
  }

  /// One line per distinct file, «1600p · h265 · 3840×1600», with its tier mark — 4K, HD
  /// or SD by the frame (width counts: a 1920×800 scope file is HD) — when quality marks
  /// are on. No files parsed: kino.pub's quality line, unmarked.
  private var videoRows: [(badge: String?, text: String)] {
    let marks = MediaItemDisplayPreferences.showQualityBadges
    var seen = Set<String>()
    var rows: [(badge: String?, text: String)] = []
    // Every version's files: a film's second version may be the 4K one.
    let versionFiles = (item.videos ?? []).flatMap(\.files)
    for file in versionFiles.isEmpty ? item.detailFiles : versionFiles {
      var parts: [String] = []
      let label = file.honestQualityLabel
      if !label.isEmpty { parts.append(label) }
      if !file.codec.isEmpty { parts.append(file.codec) }
      if file.w > 0, file.h > 0 { parts.append("\(file.w)×\(file.h)") }
      let text = parts.joined(separator: " · ")
      guard !parts.isEmpty, seen.insert(text).inserted else { continue }
      rows.append((marks ? Self.tier(width: file.w, height: file.h) : nil, text))
    }
    if rows.isEmpty { return videoLines.map { (nil, $0) } }
    return rows
  }

  private static func tier(width: Int, height: Int) -> String? {
    if width >= 3840 || height >= 2160 { return "4K" }
    if width >= 1280 || height >= 720 { return "HD" }
    if width > 0 || height > 0 { return "SD" }
    return nil
  }

  private var videoLines: [String] {
    let tech = item.videoTechLines
    if !tech.isEmpty { return tech }
    return item.qualityDisplay.map { [$0] } ?? []
  }

  private struct Fact {
    let label: String
    let value: String
    /// Drawn with their logos when TMDB has them: «Телесеть» [Comedy Central].
    var companies: [ProductionCompany] = []

    init(_ label: String, _ value: String, companies: [ProductionCompany] = []) {
      self.label = label
      self.value = value
      self.companies = companies
    }
  }

  private var facts: [Fact] {
    var rows: [Fact] = []
    if !item.countryNames.isEmpty {
      rows.append(Fact(item.countryNames.count == 1 ? "MediaItem_CountryOfOrigin" : "MediaItem_CountriesOfOrigin",
                       item.countryNames.joined(separator: ", ")))
    }
    // Who it is on (a series' networks: Netflix, HBO) or who made it (a film's studios),
    // as TMDB names them (Sasha, 2026-12-06: the sheet should carry what we know).
    let companies = metadata.productionCompanies
    if !companies.isEmpty {
      let key = item.isEpisodic
        ? (companies.count == 1 ? "SeasonInfo_Network" : "SeasonInfo_Networks")
        : (companies.count == 1 ? "InfoSheet_Studio" : "Studios")
      rows.append(Fact(key, companies.map(\.name).joined(separator: ", "), companies: companies))
    }
    // A series' studios besides its network: TMDB lists five for South Park (Comedy
    // Central, MTV Entertainment Studios, South Park Studios…; Sasha, 2026-12-07). A film's
    // are the row above already.
    if item.isEpisodic {
      let networkNames = Set(companies.map(\.name))
      let studios = metadata.studios.filter { !networkNames.contains($0.name) }
      if !studios.isEmpty {
        rows.append(Fact(studios.count == 1 ? "InfoSheet_Studio" : "Studios",
                         studios.map(\.name).joined(separator: ", "), companies: studios))
      }
      // TMDB's kind of show: Scripted → «По сценарию».
      if let type = SeriesKindText.text(metadata.seriesType) {
        rows.append(Fact("InfoSheet_Type", type))
      }
    }
    if let language = originalLanguageName {
      rows.append(Fact("InfoSheet_OriginalLanguage", language))
    }
    if let release = releaseRow {
      rows.append(Fact(release.label, release.value))
    }
    if item.isEpisodic, let status = SeriesFacts.statusKey(item, metadata) {
      rows.append(Fact("MediaItem_Status", status.localized))
    }
    if !item.directorNames.isEmpty {
      rows.append(Fact(item.presentation.authorCaptionKey, item.directorNames.joined(separator: ", ")))
    }
    if !item.castMembers.isEmpty {
      rows.append(Fact("Starring.short", item.castMembers.joined(separator: ", ")))
    }
    if item.isSeries {
      let total = RuntimeText(seconds: item.duration.total)
      if let episode = RuntimeText(seconds: item.duration.average).formatted(.short) {
        rows.append(Fact("MediaItem_EpisodeRuntime", episode))
      }
      if let totalText = total.withMinutesTotal() {
        rows.append(Fact("MediaItem_TotalDuration", totalText))
      }
    }
    // The budget even when no gross is known (`resolvedBoxOffice` needs a gross).
    let money = metadata.resolvedBoxOffice
    if let budget = money?.budget ?? metadata.boxOffice?.budget {
      rows.append(Fact("MediaItem_Budget", MediaItemBoxOffice.text(budget)))
    } else if let budget = metadata.budget, budget > 0 {
      rows.append(Fact("MediaItem_Budget", MediaItemBoxOffice.text(budget)))
    }
    if let money {
      if let worldwide = money.worldwide {
        rows.append(Fact("MediaItem_BoxOfficeWorldwide", MediaItemBoxOffice.text(worldwide)))
      } else if let domestic = money.domestic {
        rows.append(Fact("MediaItem_BoxOffice", MediaItemBoxOffice.text(domestic)))
      }
    }
    return rows
  }

  /// «Английский», in the app's language, from TMDB's `original_language`.
  private var originalLanguageName: String? {
    guard let code = metadata.originalLanguage?.trimmingCharacters(in: .whitespaces).lowercased(),
          !code.isEmpty, code != "xx", code != "und" else { return nil }
    let locale = AppLanguage.lookupLocale
    guard let name = locale.localizedString(forLanguageCode: code), !name.isEmpty else { return nil }
    return name.prefix(1).uppercased(with: locale) + name.dropFirst()
  }

  /// A film's release day; a series' run — «с 21 сентября 2020», «2019 – 2023» by dates;
  /// «Ожидается» with the day for a series that has not started.
  private var releaseRow: (label: String, value: String)? {
    guard let text = releaseText else { return nil }
    if item.isEpisodic, let first = metadata.firstAirDate, first > Date() {
      return ("MediaItem_ExpectedRelease", text)
    }
    return ("MediaItem_Release", text)
  }

  private var releaseText: String? {
    if !item.isEpisodic {
      return metadata.releaseDate.map { MediaItemInfoColumns.longDate($0) }
    }
    guard let first = metadata.firstAirDate else { return nil }
    if first > Date() { return MediaItemInfoColumns.longDate(first) }
    let finished = SeriesFacts.isFinished(item, metadata)
    if finished, let last = metadata.lastAirDate, last != first {
      return "\(MediaItemInfoColumns.longDate(first)) – \(MediaItemInfoColumns.longDate(last))"
    }
    if finished { return MediaItemInfoColumns.longDate(first) }
    return String(format: "MediaItem_SinceDate".localized, MediaItemInfoColumns.longDate(first))
  }
}

/// TMDB's `type` of a series in words: «По сценарию», «Реалити-шоу»…
enum SeriesKindText {
  static func text(_ raw: String?) -> String? {
    guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
    let key: String? = switch raw.lowercased() {
    case "scripted": "SeriesType_Scripted"
    case "reality": "SeriesType_Reality"
    case "documentary": "SeriesType_Documentary"
    case "news": "SeriesType_News"
    case "talk show": "SeriesType_TalkShow"
    case "miniseries": "SeriesType_Miniseries"
    case "video": "SeriesType_Video"
    default: nil
    }
    return key?.localized ?? raw
  }
}

/// An «Информация» row of companies with their logos, as TMDB draws them: each logo,
/// tinted like the text so a black mark reads on a dark sheet, then the name (Sasha,
/// 2026-12-07: «логотипы Comedy Central добавишь?»).
struct InfoPopupCompaniesFact: View {
  let label: Text
  let companies: [ProductionCompany]

  var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.factLabelSpacing) {
      label
#if os(tvOS)
        .font(InfoPopupMetrics.captionFont)
#else
        .font(InfoPopupMetrics.rowFont)
#endif
        .foregroundStyle(Color.Piratic.subtitle)
      AboutFlowLayout(spacing: 14, lineSpacing: 8) {
        ForEach(companies) { company in
          InfoPopupCompany(company: company)
        }
      }
    }
  }
}

private struct InfoPopupCompany: View {
  let company: ProductionCompany
  @ScaledMetric(relativeTo: .callout) private var logoHeight: CGFloat = 18

  var body: some View {
    HStack(spacing: 6) {
      if let url = company.logoURL {
        ArtworkImage(url: url) { phase in
          if let image = phase.image {
            image
              .renderingMode(.template)
              .resizable()
              .scaledToFit()
          } else {
            Color.clear
          }
        }
        .frame(maxWidth: logoHeight * 3.5, maxHeight: logoHeight)
        .accessibilityHidden(true)
      }
      Text(verbatim: company.name)
        .lineLimit(1)
    }
#if os(tvOS)
    .font(InfoPopupMetrics.bodyFont)
#else
    .font(InfoPopupMetrics.rowFont)
#endif
    .foregroundStyle(Color.Piratic.text)
  }
}

/// One language under «Аудио»: its name, then a line per dub kind with kino.pub's mark
/// for it — «[MVO] Многоголосый: заКАДРЫ, неизвестно». The mark beside the word says what
/// «MVO» on the title page means, and the colon keeps the kind from reading as one more
/// studio in the list (Sasha, 2026-12-06).
struct InfoPopupAudioLanguage: View {
  let group: MediaLanguageGroup

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: group.name)
#if os(tvOS)
        // tvOS keeps `InfoPopupFact`'s look there: a grey caption over the lines.
        .font(InfoPopupMetrics.captionFont)
        .foregroundStyle(Color.Piratic.subtitle)
#else
        .foregroundStyle(Color.Piratic.text)
#endif
      if group.kinds.isEmpty {
        // Nothing parsed into kinds: the summary lines as they were.
        ForEach(group.detailLines, id: \.self) { line in
          Text(verbatim: line)
            .foregroundStyle(Color.Piratic.subtitle)
        }
      } else {
        ForEach(group.kinds, id: \.self) { kind in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let tag = kind.tag {
              VoicingMark(tag: tag)
            }
            Text(verbatim: Self.line(kind))
          }
          .foregroundStyle(Color.Piratic.subtitle)
        }
        ForEach(group.notes, id: \.self) { note in
          Text(verbatim: note)
            .foregroundStyle(Color.Piratic.subtitle)
        }
      }
    }
    .font(InfoPopupMetrics.rowFont)
    .fixedSize(horizontal: false, vertical: true)
  }

  static func line(_ kind: MediaLanguageGroup.Kind) -> String {
    kind.studios.isEmpty ? kind.label : "\(kind.label): \(kind.studios.joined(separator: ", "))"
  }
}

/// One subtitle language when some carry marks: its name, then «[CC] Для глухих и
/// слабослышащих» / «Форсированные: …» under it.
struct InfoPopupSubtitleLanguage: View {
  struct Language: Identifiable {
    var id: String { key }
    let key: String
    let name: String
    let hasCC: Bool
    let hasForced: Bool
    var hasMarks: Bool { hasCC || hasForced }
  }

  let language: Language

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: language.name)
        .foregroundStyle(Color.Piratic.text)
      if language.hasCC {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          MediaBadgeImages(["CC"])
          Text("InfoSheet_CCExplained")
        }
        .foregroundStyle(Color.Piratic.subtitle)
      }
      if language.hasForced {
        Text("InfoSheet_ForcedExplained")
          .foregroundStyle(Color.Piratic.subtitle)
      }
    }
    .font(InfoPopupMetrics.rowFont)
    .fixedSize(horizontal: false, vertical: true)
  }
}

/// kino.pub's voicing mark as the hero's playback line draws it: drawn where `badges/` has
/// it («dub»), typed otherwise («MVO»).
struct VoicingMark: View {
  let tag: String

  var body: some View {
    if let asset = MediaItemHeroView.voicingBadgeAssets[tag] {
      MediaBadgeImages([asset])
    } else {
      PlaybackTag(tag)
    }
  }
}

#if DEBUG
        private struct PlotPreviewHost: View {
            @FocusState private var focus: MediaItemFocusTarget?
            
            var body: some View {
                MediaItemPlotView(
                    title: "Стражи Галактики",
                    plot: MediaItem.mock().plot,
                    focus: $focus
                )
                .padding()
                .frame(maxWidth: 1080, alignment: .leading)
     
                //    .background(Color.black)
                // .preferredColorScheme(.dark)
            }
        }
        
        #Preview("Synopsis More") {
            PlotPreviewHost()
        }
        
        #Preview("Hero badge strip") {
            HStack(spacing: 16) {
                 MediaScoresView(imdb: 8.1, kinopoisk: 8.3)

                Text("2023, South Korea")
                      .foregroundStyle(.secondary)
                                // (countK) after score
                //      Text("2h 51m")
                Text("Comedy, drama")
                      .foregroundStyle(.secondary)

                
                MediaCapabilityBadgesView(
                    badges: MediaCapabilityBadges(
                        is4K: true,
                        isHDR: true,
                        ageRating: "16+",
                        hasClosedCaptions: true,
                        audioChannelHint: "DD"
                    ),
                    mode: .detail
                )
                
            }
            .font(.subheadline)
            //  .foregroundStyle(.white.opacity(0.85))
            .padding()
            //  .background(Color.black)
            // .preferredColorScheme(.dark)
        }
        
#endif

/// What the Debug sheet's metadata picker reads from the detail page's model: a snapshot
/// taken on each render of the page, so the sheet follows the model without holding it.
struct MetadataPathSwitch {
  var usesTitleCard: Bool
  var milliseconds: [Bool: Int]
  var loaded: Bool
  var summary: String
  var select: @MainActor (Bool) -> Void

  @MainActor
  init(model: MediaItemModel) {
    usesTitleCard = model.usesTitleCard
    milliseconds = model.metadataPathMilliseconds
    loaded = model.externalMetadataLoaded
    summary = model.metadataCompareSummary
    select = { [weak model] in model?.setUsesTitleCard($0) }
  }
}

// MARK: - Where to watch

extension WatchOffer {
  /// Filmix on «Где смотреть»: free (480p without an account), played in our player. No
  /// logo URL: its mark is the bundled `watch/filmix` asset (`WatchServiceMark`).
  static let filmix = WatchOffer(
    provider: WatchProvider(id: "filmix", name: "Filmix"),
    kinds: [.free], countries: [])
}

/// What the kino.pub card plays: the page's own Play target.
struct KinoPubWatchEntry {
  let route: any Hashable
  let item: any PlayableItem
}

/// The words under a service on «Где смотреть», one wording for every platform: how it has
/// the title («Подписка», «Аренда, покупка · 299 ₽») and, with «Все страны», where.
enum WatchOfferText {
  static func kind(_ kind: WatchOffer.Kind) -> String {
    switch kind {
    case .flatrate: "WatchKind_Flatrate".localized
    case .free: "WatchKind_Free".localized
    case .ads: "WatchKind_Ads".localized
    case .rent: "WatchKind_Rent".localized
    case .buy: "WatchKind_Buy".localized
    case .search: "WatchKind_Search".localized
    }
  }

  static func line(_ offer: WatchOffer) -> String {
    let words = offer.kinds.enumerated().map { index, value in
      index == 0 ? kind(value) : kind(value).lowercased(with: .current)
    }
    let kinds = words.joined(separator: ", ")
    guard let price = offer.price, !price.isEmpty else { return kinds }
    return kinds.isEmpty ? price : "\(kinds) · \(price)"
  }

  /// Only with «Весь мир»: the countries as flags, on the kind's line (Sasha, 2026-12-01:
  /// «не подписывать страны а флажком … в рамках той же строчки»); past four, «+N».
  static func flags(_ offer: WatchOffer, country: String) -> String? {
    guard country == WhereToWatchPreferences.allCountries, !offer.countries.isEmpty else { return nil }
    let shown = offer.countries.count <= 4 ? offer.countries : Array(offer.countries.prefix(3))
    let flags = shown.map(WhereToWatchPreferences.flag).joined()
    let rest = offer.countries.count - shown.count
    return rest > 0 ? "\(flags) +\(rest)" : flags
  }

  /// The kind, the price and, with «Весь мир», the flags: one line.
  static func line(_ offer: WatchOffer, country: String) -> String {
    [line(offer), flags(offer, country: country)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
  }
  /// The line under a service's name, on the page's card and in Play's sheet alike: in our
  /// player (soap4.me) the bolt and «В Пиратике» first, on the same line (Sasha, 2026-11-30:
  /// «болт символом»; 2026-12-05: the sheet said only «По подписке»).
  static func caption(_ offer: WatchOffer, country: String, inApp: Bool) -> Text {
    if inApp {
      Text("\(Image(systemName: "bolt.fill")) \(Text("WatchOffer_InApp")) · \(line(offer).lowercased(with: .current))")
    } else {
      Text(verbatim: line(offer, country: country))
    }
  }
}

#if !os(tvOS)
/// «Где смотреть»: one card per service in the country Settings names, best way in first
/// (subscription, free, rent, buy). A card opens the title on the service's site. Absent
/// while asked and when nobody has it (Sasha, 2026-11-29) — unless the country was switched
/// on this page, when the header stays to switch back.
struct MediaItemWhereToWatchSection: View {
  let offers: [WatchOffer]?
  let country: String
  var keepsEmpty = false
  /// The country changed (the header's menu or Settings): ask again.
  var countryChanged: () -> Void = {}
  /// Whether a service's card plays the title in our player here (soap4.me's film, on a device
  /// allowed to), and doing it.
  var playsInApp: (WatchOffer) -> Bool = { _ in false }
  var playInApp: (WatchOffer) -> Void = { _ in }
  /// kino.pub itself, first, where the title plays here (Sasha, 2026-12-01).
  var kinoPub: KinoPubWatchEntry? = nil
  /// kino.pub's card of a page opened without kino.pub, when kino.pub has the title: first
  /// too, signing in to kino.pub or opening its page (Sasha, 2026-12-05).
  var kinoPubCatalogID: Int? = nil
  /// Filmix, right after kino.pub, where it has this film surely: plays it here (Sasha,
  /// 2026-12-09: «че тут нет филмикса»).
  var filmix: (() -> Void)? = nil

  private var hasKinoPub: Bool { kinoPub != nil || kinoPubCatalogID != nil || filmix != nil }

  var body: some View {
    if let offers = offers ?? (kinoPubCatalogID != nil ? [] : nil), !offers.isEmpty || keepsEmpty || hasKinoPub {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        WhereToWatchHeader(country: country, countryChanged: countryChanged)
        if offers.isEmpty && !hasKinoPub {
          Text("WhereToWatch_Nothing")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.leading, MediaItemLayout.horizontalInset)
        } else {
          BlockRail(height: WatchOfferCard.height, inset: MediaItemLayout.horizontalInset) {
            if let kinoPub {
              KinoPubWatchCard(entry: kinoPub)
            } else if let kinoPubCatalogID {
              KinoPubConnectCard(kinopubID: kinoPubCatalogID)
            }
            if let filmix {
              WatchOfferCard(offer: .filmix, country: country, play: filmix)
            }
            ForEach(offers) { offer in
              WatchOfferCard(offer: offer, country: country,
                             play: playsInApp(offer) ? { playInApp(offer) } : nil)
            }
          }
        }
      }
    }
  }
}

/// Play's «Где смотреть» on a title kino.pub does not have: the services that have it, in a
/// sheet of their own, as «Choose a Version» lists a film's editions (Sasha, 2026-11-30: not a
/// scroll to the section, which jumped as the sections above it came in). The section's
/// order and words; a row opens the service, its app when installed.
///
/// The body of the shared info sheet (`infoPopup`), not a sheet of its own: the window's
/// appearance rather than the hero's forced dark, and the glass xmark of Info and the code
/// sign-in instead of a Done bar (Sasha, 2026-12-04: «а как же наши красивые шиты с
/// стеклянными крестиками?? темные белые темы??»).
/// What redraws the open «Где смотреть» sheet: the services, and kino.pub's row coming in.
struct WhereToWatchSheetKey: Equatable {
  let offers: [WatchOffer]?
  let kinoPubCatalogID: Int?
  let kinoPubConnected: Bool
  var episodeSources: [MediaItemModel.EpisodeSourceRow] = []
}

struct WhereToWatchSheet: View {
  let offers: [WatchOffer]?
  let country: String
  /// kino.pub, first, when it has the title (a page opened without kino.pub): signed out its
  /// row signs in, signed in it opens kino.pub's page (Sasha, 2026-12-05).
  var kinoPubCatalogID: Int? = nil
  var kinoPubConnected = false
  var openKinoPub: (Int) -> Void = { _ in }
  /// The services of the country just picked in the switch are still being asked: a spinner
  /// under the rows there are (the search ones), rather than «nothing» too early.
  var loading = false
  /// An episode's sheet (its magnifying glass): the sources this app plays, each asked live,
  /// on top; the series' services under them.
  var episodeSources: [MediaItemModel.EpisodeSourceRow] = []
  var playEpisodeSource: (String) -> Void = { _ in }
  @Environment(\.openURL) private var openURL

  /// «Кит во тьме глубин · Россия», under the sheet's title.
  static func subtitle(title: String, country: String) -> Text {
    Text(verbatim: "\(title) · \(WhereToWatchPreferences.countryName(country))")
  }

  var body: some View {
    if !episodeSources.isEmpty {
      VStack(spacing: 0) {
        rows(offers ?? [])
        if loading {
          ProgressView()
            .controlSize(.small)
            .frame(maxWidth: .infinity)
            .padding(.top, 12)
        }
      }
    } else if let offers = offers ?? (kinoPubCatalogID != nil ? [] : nil) {
      if offers.isEmpty && kinoPubCatalogID == nil && loading {
        ProgressView()
          .frame(maxWidth: .infinity, minHeight: Self.logoSize * 2)
      } else if offers.isEmpty && kinoPubCatalogID == nil {
        ContentUnavailableView {
          Label {
            Text(verbatim: String(format: "MediaItem_WhereToWatchNone".localized,
                                  WhereToWatchPreferences.countryName(country)))
          } icon: {
            Image(systemName: MediaActionCatalog.whereToWatchGlyph)
          }
        }
      } else {
        VStack(spacing: 0) {
          rows(offers)
          if loading {
            ProgressView()
              .controlSize(.small)
              .frame(maxWidth: .infinity)
              .padding(.top, 12)
          }
        }
      }
    } else {
      ProgressView()
        .frame(maxWidth: .infinity, minHeight: Self.logoSize * 2)
    }
  }

  // MARK: Rows
  //
  // A system list's rows (Sasha, 2026-12-05: «ховера нет стандартного по ячейке»): a rounded
  // fill under the pointer and, the same, on the row with keyboard focus (focus = hover); a
  // deeper one while held; the separators on either side of a lit row hidden, as a list
  // hides them. Every row takes focus, not only with Full Keyboard Access: the sheet opens on
  // the first one, ↑/↓ and Tab move inside it (Tab wraps rather than leaving for the sidebar
  // or the search field, which closed the panel), Return or Space opens the row.

  private enum RowID: Hashable {
    case source(String)
    case kinoPub
    case offer(WatchOffer.ID)
  }

  @State private var hovered: RowID?
  @State private var pressed: RowID?
  @FocusState private var focused: RowID?
  /// Focus lights its row only once the keyboard is used: the sheet opens with focus on the
  /// first row, and a grey KinoPub row on every open read as a permanent background (Sasha,
  /// 2026-12-05: «не надо всегда фон … это я про ховер только говорил»).
  @State private var showsFocus = false

  /// The rows that do something, in order: where focus goes.
  private func focusOrder(_ offers: [WatchOffer]) -> [RowID] {
    episodeSources.filter { $0.status == .available }.map { .source($0.id) }
      + (kinoPubCatalogID != nil ? [.kinoPub] : [])
      + offers.filter { $0.url != nil }.map { .offer($0.id) }
  }

  private func isLit(_ id: RowID) -> Bool {
    pressed == id || hovered == id || (showsFocus && focused == id)
  }

  private func rows(_ offers: [WatchOffer]) -> some View {
    var ids: [RowID] = episodeSources.map { .source($0.id) }
    let firstSeriesIndex = ids.count
    ids += kinoPubCatalogID != nil ? [.kinoPub] : []
    ids += offers.map { .offer($0.id) }
    let order = focusOrder(offers)
    return VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(ids.enumerated()), id: \.element) { index, id in
        if index > 0 && index == firstSeriesIndex && !episodeSources.isEmpty {
          // The episode's sources above, the whole series' services below.
          Text("MediaItem_EpisodeSourcesSeries")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 16)
            .padding(.bottom, 4)
        } else if index > 0 {
          // From the name, as a list's separator starts at the text; gone beside a lit row.
          Divider()
            .padding(.leading, Self.logoSize + Self.logoSpacing)
            .opacity(isLit(ids[index - 1]) || isLit(id) ? 0 : 1)
        }
        switch id {
        case .source(let sourceID):
          if let source = episodeSources.first(where: { $0.id == sourceID }) { sourceRow(source) }
        case .kinoPub:
          if let kinoPubCatalogID { kinoPubRow(kinoPubCatalogID) }
        case .offer(let offerID):
          if let offer = offers.first(where: { $0.id == offerID }) { row(offer) }
        }
      }
    }
#if os(macOS)
    .focusSection()
#endif
    // Opening the sheet hands it the keyboard, as a system sheet does: the window's keyboard
    // was still with the sidebar, which took the arrows (↓ changed the section under the
    // panel). Not `.defaultFocus`: it did not pull focus out of the sidebar, and once focus
    // was in it kept it on the first row, refusing every move to another (measured
    // 2026-12-05, macOS 27.3).
    .onAppear { if focused == nil { focused = order.first } }
    .onKeyPress(.downArrow) { move(by: 1, in: order, wraps: false) }
    .onKeyPress(.upArrow) { move(by: -1, in: order, wraps: false) }
    // Shift-Tab arrives as the back-tab character (U+0019), not as Tab with Shift: matched
    // on `.tab` alone it went to the system's key loop and left the sheet.
    .onKeyPress(keys: [.tab, Self.backTab], phases: .down) { press in
      let back = press.key == Self.backTab || press.modifiers.contains(.shift)
      return move(by: back ? -1 : 1, in: order, wraps: true)
    }
  }

  private func move(by step: Int, in order: [RowID], wraps: Bool) -> KeyPress.Result {
    guard !order.isEmpty else { return .ignored }
    // The first key shows where focus already is, the next ones move it.
    if !showsFocus, let focused, order.contains(focused) {
      showsFocus = true
      return .handled
    }
    showsFocus = true
    guard let focused, let index = order.firstIndex(of: focused) else {
      self.focused = step > 0 ? order.first : order.last
      return .handled
    }
    var next = index + step
    if wraps {
      next = (next + order.count) % order.count
    } else {
      next = min(max(next, 0), order.count - 1)
    }
    self.focused = order[next]
    return .handled
  }

  /// One row's chrome: the fill a little past the logo and the arrow, the content in place.
  private func rowShell<Label: View>(_ id: RowID, enabled: Bool, action: @escaping () -> Void,
                                     @ViewBuilder label: () -> Label) -> some View {
    let shape = RoundedRectangle(cornerRadius: Self.rowCornerRadius, style: .continuous)
    let fill: AnyShapeStyle = !enabled ? AnyShapeStyle(.clear)
      : pressed == id ? AnyShapeStyle(.fill.secondary)
      : hovered == id || (showsFocus && focused == id) ? AnyShapeStyle(.fill.tertiary)
      : AnyShapeStyle(.clear)
    return label()
      .padding(.vertical, 8)
      .padding(.horizontal, Self.rowOutset)
      .background { shape.fill(fill) }
      .contentShape(shape)
      .padding(.horizontal, -Self.rowOutset)
      // `.edit`: focusable whatever the keyboard-navigation setting; `.activate` takes
      // focus only with Full Keyboard Access, so the sheet never held the keyboard.
      .focusable(enabled, interactions: .edit)
      .focused($focused, equals: id)
      .focusEffectDisabled()
      .onHover { inside in
        if inside { hovered = id } else if hovered == id { hovered = nil }
      }
      .simultaneousGesture(
        DragGesture(minimumDistance: 0)
          .onChanged { _ in if enabled, pressed != id { pressed = id } }
          .onEnded { _ in pressed = nil }
      )
      .onTapGesture { if enabled { action() } }
      .onKeyPress(.return) { if enabled { action() }; return .handled }
      .onKeyPress(.space) { if enabled { action() }; return .handled }
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { if enabled { action() } }
  }

  private func row(_ offer: WatchOffer) -> some View {
    rowShell(.offer(offer.id), enabled: offer.url != nil) {
      if let url = offer.url { openURL(url) }
    } label: {
      HStack(spacing: Self.logoSpacing) {
        WatchProviderLogo(provider: offer.provider, size: Self.logoSize)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: offer.provider.name)
            .foregroundStyle(.primary)
          WatchOfferText.caption(offer, country: country, inApp: WatchOfferCard.playsInApp(offer))
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        if offer.url != nil {
          Image(systemName: "arrow.up.right")
            .font(TypeScale.rowChevron)
            .foregroundStyle(.tertiary)
        }
      }
    }
  }

  /// A source of the episode: a spinner while it is asked, then whether it has the episode;
  /// one that has it plays it here.
  private func sourceRow(_ source: MediaItemModel.EpisodeSourceRow) -> some View {
    let available = source.status == .available
    return rowShell(.source(source.id), enabled: available) {
      playEpisodeSource(source.id)
    } label: {
      HStack(spacing: Self.logoSpacing) {
        Group {
          if source.id == MediaItemModel.kinoPubProvider.id {
            KinoPubAppIcon(size: Self.logoSize)
          } else {
            WatchProviderLogo(provider: source.provider, size: Self.logoSize)
          }
        }
        .opacity(source.status == .missing ? 0.5 : 1)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: source.provider.name)
            .foregroundStyle(source.status == .missing ? .secondary : .primary)
          Group {
            switch source.status {
            case .checking:
              Text("MediaItem_EpisodeSourceChecking")
            case .available:
              Text("\(Image(systemName: "bolt.fill")) \(Text("WatchOffer_InApp")) · \(Text("MediaItem_EpisodeSourceAvailable"))")
            case .missing:
              Text("MediaItem_EpisodeSourceMissing")
            }
          }
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .contentTransition(.opacity)
        }
        Spacer(minLength: 0)
        switch source.status {
        case .checking:
          ProgressView().controlSize(.small)
        case .available:
          Image(systemName: "play.fill")
            .font(TypeScale.rowChevron)
            .foregroundStyle(.tertiary)
        case .missing:
          EmptyView()
        }
      }
      .animation(.default, value: source.status)
    }
  }

  private func kinoPubRow(_ id: Int) -> some View {
    rowShell(.kinoPub, enabled: true) {
      openKinoPub(id)
    } label: {
      HStack(spacing: Self.logoSpacing) {
        // The services' logos' size, not the page card's smaller mark (Sasha, 2026-12-05).
        KinoPubAppIcon(size: Self.logoSize)
        VStack(alignment: .leading, spacing: 2) {
          Text("KinoPub")
            .foregroundStyle(.primary)
          let line = kinoPubConnected ? WatchOfferText.kind(.flatrate) : "WatchOffer_SignInNeeded".localized
          Text("\(Image(systemName: "bolt.fill")) \(Text("WatchOffer_InApp")) · \(line.lowercased(with: .current))")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        Image(systemName: "chevron.forward")
          .font(TypeScale.rowChevron)
          .foregroundStyle(.tertiary)
      }
    }
  }

  static let logoSize: CGFloat = 40
  static let logoSpacing: CGFloat = 12
  private static let backTab = KeyEquivalent("\u{19}")
  static let rowOutset: CGFloat = 10
  static let rowCornerRadius: CGFloat = 10
}

/// What redraws the open «Где смотреть» popup with its country switch.
private struct WhereToWatchPopupKey: Equatable {
  let sheet: WhereToWatchSheetKey
  let country: String
  let tabs: [String]
  let loading: Bool
}

/// «Где смотреть» in the shared info popup, with a switch of countries in its bar like the
/// episode Info's «Сериал | Сезон | Серия» (Sasha, 2026-12-07: «сверху свитчер … Россия/ОАЭ/
/// США/Весь мир»). Opened by the hero's button on a page kino.pub lacks and by the magnifying
/// glass of an aired episode kino.pub lacks, instead of a scroll down to the section.
///
/// It opens on the IP address's country, so a press waits for that lookup when no earlier
/// run kept its answer: `request` goes true on the press, the popup appears once the country
/// is known (the caller shows a spinner meanwhile, `WhereToWatchPopup.waits`).
struct WhereToWatchPopup: ViewModifier {
  @Binding var request: Bool
  /// The title, under «Где смотреть»; the country is the switch.
  let title: String
  let offers: [WatchOffer]?
  /// The country `offers` were asked for (their captions).
  let offersCountry: String
  /// The country picked: the switch's selection.
  let country: String
  let loading: Bool
  var kinoPubCatalogID: Int? = nil
  var kinoPubConnected = false
  var openKinoPub: (Int) -> Void = { _ in }
  /// An episode's popup (its magnifying glass): its sources, asked as it opens, and what
  /// plays one. The subtitle then names the episode.
  var episodeSources: [MediaItemModel.EpisodeSourceRow] = []
  var playEpisodeSource: (String) -> Void = { _ in }
  /// Right before it appears, with the IP address's country (nil: unknown).
  let willOpen: (String?) -> Void
  let selectCountry: (String) -> Void

  @State private var ipStore = IPCountryStore.shared
  @State private var isPresented = false

  /// A press waiting for the IP lookup: the glyph turns into a spinner.
  @MainActor static func waits(_ request: Bool) -> Bool {
    request && !IPCountryStore.shared.isResolved
  }

  private var tabs: [String] {
    WhereToWatchPreferences.popupCountries(ip: ipStore.lookup.country, current: country)
  }

  func body(content: Content) -> some View {
    content
      // Asked once a run as the page opens, so a press rarely waits.
      .task { ipStore.ensure() }
      .onChange(of: request) { _, wants in
        if wants {
          ipStore.ensure()
          presentIfReady()
        }
      }
      .onChange(of: ipStore.isResolved) { _, _ in presentIfReady() }
      .onChange(of: isPresented) { _, shown in if !shown { request = false } }
      .infoPopup(Text("MediaItem_WhereToWatch"),
                 subtitle: Text(verbatim: title),
                 isPresented: $isPresented,
                 header: header,
                 refreshKey: WhereToWatchPopupKey(
                   sheet: WhereToWatchSheetKey(offers: offers, kinoPubCatalogID: kinoPubCatalogID,
                                               kinoPubConnected: kinoPubConnected,
                                               episodeSources: episodeSources),
                   country: country, tabs: tabs, loading: loading)) {
        WhereToWatchSheet(offers: offers, country: offersCountry, kinoPubCatalogID: kinoPubCatalogID,
                          kinoPubConnected: kinoPubConnected,
                          openKinoPub: { id in
                            isPresented = false
                            openKinoPub(id)
                          },
                          loading: loading || offersCountry != country,
                          episodeSources: episodeSources,
                          playEpisodeSource: { id in
                            isPresented = false
                            playEpisodeSource(id)
                          })
          // Left / right switch the country from the keyboard: Tab stays in the rows (it
          // left the sheet otherwise), so the switch is reached this way too.
          .onKeyPress(.leftArrow) { stepCountry(-1) }
          .onKeyPress(.rightArrow) { stepCountry(1) }
      }
  }

  private func stepCountry(_ step: Int) -> KeyPress.Result {
    let tabs = tabs
    guard let index = tabs.firstIndex(of: country) else { return .ignored }
    let next = index + step
    guard tabs.indices.contains(next) else { return .handled }
    selectCountry(tabs[next])
    return .handled
  }

  private func presentIfReady() {
    guard request, ipStore.isResolved, !isPresented else { return }
    willOpen(ipStore.lookup.country)
    isPresented = true
  }

  /// The episode Info's switch: a system segmented control, the popup's standard look.
  private var header: AnyView {
    AnyView(
      Picker("MediaItem_WhereToWatch", selection: Binding(get: { country }, set: { selectCountry($0) })) {
        ForEach(tabs, id: \.self) { code in
          Text(verbatim: WhereToWatchPreferences.countryName(code)).tag(code)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .fixedSize()
    )
  }
}

/// «Где смотреть в России ⌄»: the section title is a system menu to switch the country —
/// Russia, the device's, the time zone's, the one from Settings, the whole world — plus the
/// country of the IP address (asked only on that click) and Settings' own section.
private struct WhereToWatchHeader: View {
  /// What the offers on screen were asked for.
  let country: String
  let countryChanged: () -> Void

  @AppStorage(WhereToWatchPreferences.countryKey) private var stored = WhereToWatchPreferences.defaultCountry
  /// The IP address's country, asked as the menu opens (Sasha, 2026-11-29: «при открытии как
  /// загрузка … сразу определяй»), once an app run; the last answer kept between runs.
  @State private var ipStore = IPCountryStore.shared
  private var ip: IPLookup { ipStore.lookup }
  @Environment(\.pageMargins) private var pageMargins
#if os(macOS)
  @Environment(\.openWindow) private var openWindow
#else
  @State private var showsSettings = false
#endif

  var body: some View {
    Menu {
      Picker(selection: $stored) {
        ForEach(WhereToWatchPreferences.menuCountries(current: stored, ip: ip.country), id: \.self) { code in
          Text(verbatim: label(code)).tag(code)
        }
      } label: {
        EmptyView()
      }
      .pickerStyle(.inline)
      if let status = ipStatus {
        // Grey, not a choice: what the lookup is doing.
        Text(status)
          .foregroundStyle(.secondary)
      }
      Divider()
      Button {
        openSettings()
      } label: {
        Text("WhereToWatch_Customize")
      }
    } label: {
      // The menu's chevron is the header's own inline glyph, after the last word.
      SectionHeader(title: WhereToWatchPreferences.headerTitle(country),
                    showsChevron: true, chevronSymbol: "chevron.down")
        // Always shown, not only on a focused shelf header (tvOS hides those).
        .environment(\.cardFocused, true)
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .padding(.leading, pageMargins?.leading ?? MediaItemLayout.horizontalInset)
    .accessibilityLabel(Text(verbatim: WhereToWatchPreferences.headerTitle(country)))
    .onChange(of: stored) { _, _ in countryChanged() }
    // Not from inside the menu: a state change there held the Mac's menu shut until the
    // lookup came back (Sasha, 2026-11-29). The pointer on the header (Mac) or the header on
    // screen (iOS) starts it instead, once an app run, so the country is there when it opens.
#if os(macOS)
    .onHover { inside in if inside { lookUpIP() } }
#else
    .onAppear { lookUpIP() }
#endif
#if os(iOS) || os(visionOS)
    .sheet(isPresented: $showsSettings) {
      NavigationStack {
        DetailsEnrichmentItemView(item: .whereToWatch)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("Done") { showsSettings = false }
            }
          }
      }
    }
#endif
  }

  /// The flag and the country's name; why it is offered goes without saying (Sasha, 2026-11-29).
  private func label(_ code: String) -> String {
    "\(WhereToWatchPreferences.flag(code)) \(WhereToWatchPreferences.countryName(code))"
  }

  private var ipStatus: String? {
    switch ip.phase {
    case .loading: "WhereToWatch_IPLoading".localized
    case .failed: "WhereToWatch_IPFailed".localized
    case .idle, .done: nil
    }
  }

  private func lookUpIP() {
    ipStore.ensure()
  }

  private func openSettings() {
#if os(macOS)
    SettingsDeepLink.open(SettingsLocation(category: .details, path: [.detailsItem(.whereToWatch)]))
    openWindow(id: SettingsWindow.id)
#else
    showsSettings = true
#endif
  }
}

private struct WatchOfferCard: View {
  let offer: WatchOffer
  let country: String
  /// Plays the title in our player (soap4.me's film); nil: the card leads to the integration.
  var play: (() -> Void)? = nil
  @Environment(\.openURL) private var openURL
  @State private var isHovered = false
#if os(macOS)
  @Environment(\.openWindow) private var openWindow
#else
  @State private var showsIntegration = false
#endif

  static let width: CGFloat = 280
  static let logoSize: CGFloat = 48

  /// The logo, or the name and the line under it, whichever is taller.
  static let height: CGFloat = BlockMetrics.padding * 2 + max(logoSize, 44)

  /// Services our own player plays (soap4.me, through the worker): the card leads to signing
  /// in to them here, not to their site (Sasha, 2026-11-29).
  static func playsInApp(_ offer: WatchOffer) -> Bool {
    WhereToWatchPreferences.inAppProviders.contains(offer.provider.id)
  }

  private var inApp: Bool { Self.playsInApp(offer) }

  private var kind: BlockCardKind {
    if let play { return .interactive(action: play) }
    if inApp { return .interactive(action: openIntegration) }
    guard let url = offer.url else { return .flat }
    return .interactive(action: { openURL(url) })
  }

  /// Settings › Integrations › soap4.me, where the account goes in.
  private func openIntegration() {
#if os(macOS)
    SettingsDeepLink.open(SettingsLocation(category: .integrations, path: [.integration(.soap4me)]))
    openWindow(id: SettingsWindow.id)
#else
    showsIntegration = true
#endif
  }

  var body: some View {
    BlockCard(kind, width: Self.width, fillsHeight: true) {
      HStack(alignment: .center, spacing: 12) {
        WatchProviderLogo(provider: offer.provider, size: Self.logoSize)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: offer.provider.name)
            .font(TypeScale.detailBody.weight(.semibold))
            .foregroundStyle(Color.Piratic.text)
            .lineLimit(1)
          // The trailers' and episodes' caption line (Sasha, 2026-11-30).
          // In Piratic: the bolt first, on the same line, so the card keeps every other card's
          // two lines (Sasha, 2026-11-30: a third line grew it; «болт символом»).
          WatchOfferText.caption(offer, country: country, inApp: inApp)
            .font(TypeScale.cardMeta)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .frame(maxHeight: .infinity)
      // Over the corner, not beside the text: the words get the card's whole width (Sasha,
      // 2026-12-01: «место под иконку выделяет хотя она … влезает»).
      .overlay(alignment: .topTrailing) {
        if offer.url != nil || inApp {
          // Opens the service's site: the footer links' arrow, where «Зрители» shows its
          // chevron and, like it, only under the pointer (Sasha, 2026-11-29). In our app: «›».
          // Held down on a touch screen it shows too (`CardPressStyle`, Sasha 2026-11-30).
          CardPressReader { pressed in
            CardFocusReader { focused in
              Image(systemName: play != nil ? "play.fill" : inApp ? "chevron.forward" : "arrow.up.right")
                .font(TypeScale.rowChevron)
                .foregroundStyle(.secondary)
                .opacity(isHovered || focused || pressed ? 0.7 : 0)
            }
          }
        }
      }
    }
    .onHover { inside in
      withAnimation(.easeOut(duration: 0.15)) { isHovered = inside }
    }
    .accessibilityElement(children: .combine)
#if os(iOS) || os(visionOS)
    .sheet(isPresented: $showsIntegration) {
      NavigationStack {
        IntegrationDetailView(integration: .soap4me)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("Done") { showsIntegration = false }
            }
          }
      }
    }
#endif
  }
}

/// kino.pub on «Где смотреть», first: it plays here, like Play in the hero.
private struct KinoPubWatchCard: View {
  let entry: KinoPubWatchEntry
  @State private var isHovered = false

  var body: some View {
    PlayerLink(route: entry.route, item: entry.item, mode: .media, launchIndicator: .button) {
      KinoPubWatchLabel(line: WatchOfferText.kind(.flatrate), glyph: "play.fill", isHovered: isHovered)
    }
    .buttonStyle(.plain)
    .onHover { inside in
      withAnimation(.easeOut(duration: 0.15)) { isHovered = inside }
    }
    .accessibilityElement(children: .combine)
  }
}

/// kino.pub on «Где смотреть» of a page opened without it, when kino.pub has the title:
/// signed out, the card opens kino.pub's sign-in («нужен вход»); signed in, kino.pub's own
/// page of the title, where Play plays it.
private struct KinoPubConnectCard: View {
  let kinopubID: Int
  @EnvironmentObject private var authState: AuthState
  @Environment(NavigationState.self) private var navigationState
  @State private var isHovered = false

  private var connected: Bool { authState.userState == .authorized }

  var body: some View {
    Button {
      if connected {
        navigationState.push(Route.detailsById(kinopubID))
      } else {
        SourceConnection.shared.connectKinoPub()
      }
    } label: {
      KinoPubWatchLabel(line: connected ? WatchOfferText.kind(.flatrate) : "WatchOffer_SignInNeeded".localized,
                        glyph: "chevron.forward", isHovered: isHovered)
    }
    .buttonStyle(.plain)
    .onHover { inside in
      withAnimation(.easeOut(duration: 0.15)) { isHovered = inside }
    }
    .accessibilityElement(children: .combine)
  }
}

/// The kino.pub card's face: its mark, «KinoPub» and «⚡ В Пиратике · …», as every service's.
private struct KinoPubWatchLabel: View {
  let line: String
  let glyph: String
  let isHovered: Bool

  var body: some View {
    BlockCard(.flat, width: WatchOfferCard.width, fillsHeight: true) {
      HStack(alignment: .center, spacing: 12) {
        KinoPubAppIcon(size: WatchOfferCard.logoSize)
        VStack(alignment: .leading, spacing: 2) {
          Text("KinoPub")
            .font(TypeScale.detailBody.weight(.semibold))
            .foregroundStyle(Color.Piratic.text)
            .lineLimit(1)
          Text("\(Image(systemName: "bolt.fill")) \(Text("WatchOffer_InApp")) · \(line.lowercased(with: .current))")
            .font(TypeScale.cardMeta)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .frame(maxHeight: .infinity)
      .overlay(alignment: .topTrailing) {
        Image(systemName: glyph)
          .font(TypeScale.rowChevron)
          .foregroundStyle(.secondary)
          .opacity(isHovered ? 0.7 : 0)
      }
    }
    .contentShape(Rectangle())
  }
}

/// Кинопаб's tile beside the services' app icons: the same full rounded square, black in
/// every appearance, its white mark inside (Sasha, 2026-12-07: the bare mark floated small
/// next to soap4.me's and the TV's full icons; «черную бы кинопаба»).
struct KinoPubAppIcon: View {
  let size: CGFloat

  var body: some View {
    ZStack {
      Color.black
      ProviderMark.image(named: "kinopub_big_white")?
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(width: size * 0.62, height: size * 0.62)
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    .accessibilityHidden(true)
  }
}

/// The service's own logo (TMDB, JustWatch or Kinopoisk's), or its initial on a plain tile
/// where none came — never a made-up mark.
struct WatchProviderLogo: View {
  let provider: WatchProvider
  let size: CGFloat

  var body: some View {
    mark
      .frame(width: size, height: size)
      // No tile behind the logo: every service has its own app-icon mark now (Sasha, 2026-11-29:
      // «фон убери под иконками»), and a dark plate showed round their edges.
      .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
      .accessibilityHidden(true)
  }

  /// The worker's logo; a service without one (Filmix) draws its bundled mark.
  @ViewBuilder private var mark: some View {
    if provider.logo == nil, let bundled = WatchServiceMark.image(id: provider.id) {
      bundled.resizable().aspectRatio(contentMode: .fit)
    } else {
      CachedRemoteImage(url: provider.logo, size: CGSize(width: size, height: size), contentMode: .fit,
                        placeholder: { initial }, failure: { initial })
    }
  }

  private var initial: some View {
    ZStack {
      Color.Piratic.selectionBackground
      Text(verbatim: String(provider.name.prefix(1)).uppercased())
        .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
        .foregroundStyle(.secondary)
    }
  }
}
#endif
