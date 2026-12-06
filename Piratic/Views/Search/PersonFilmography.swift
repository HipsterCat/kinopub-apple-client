//
//  PersonFilmography.swift
//  Piratic
//
//  Merge Kinopub person listings with TMDB combined_credits into **one chronological
//  grid** — titles missing from the catalog keep a «Недоступно» badge in the
//  same timeline (no second rail). Keyed by TMDB id for a later ID join.
//
//  Matching uses the **loaded Kinopub window only** — never prefetch every page.
//  On year sort, a TMDB credit is eligible as unavailable only when its year sits
//  inside the years already loaded (same timeline). Credits that may still appear
//  on later pages stay out until that window covers them or the listing is complete.
//  Future / unreleased titles keep no absence chip — art often exists nowhere yet,
//  so the chip would falsely imply Kinopub-only absence (Sasha, 2026-11-26).
//

import Foundation
import SwiftUI
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

enum PersonFilmography {
  /// How far the Kinopub listing has been read — shared timeline with TMDB credits.
  struct MatchWindow: Equatable, Sendable {
    /// Years present on already-loaded Kinopub pages (year sort). Nil when empty or
    /// the active sort is not year-based.
    var coveredYears: ClosedRange<Int>?
    /// True when no further Kinopub pages will arrive (`!hasMore && !loading`).
    var kinopubListingComplete: Bool

    /// Year-sorted person filmography: the loaded pages cover `min…max` year seen.
    static func yearSorted(items: [MediaItem],
                           complete: Bool,
                           descending: Bool = true) -> MatchWindow {
      let years = items.map(\.year).filter { $0 > 0 }
      guard let lo = years.min(), let hi = years.max() else {
        return MatchWindow(coveredYears: nil, kinopubListingComplete: complete)
      }
      // Descending loads newest→oldest; ascending oldest→newest. Either way the
      // closed range of loaded years is the safe match window.
      _ = descending
      return MatchWindow(coveredYears: lo...hi, kinopubListingComplete: complete)
    }

    /// Non-year sorts have no safe partial window without prefetch — wait for complete.
    static func completeOnly(_ complete: Bool) -> MatchWindow {
      MatchWindow(coveredYears: nil, kinopubListingComplete: complete)
    }

    /// Whether this TMDB credit may be shown as unavailable against the loaded set.
    func allowsUnavailable(year: Int?) -> Bool {
      if kinopubListingComplete { return true }
      guard let year, year > 0, let coveredYears else { return false }
      return coveredYears.contains(year)
    }
  }

  /// TMDB credits that do not already appear in the **loaded** Kinopub listing —
  /// matched by localized / original / full title; only credits inside `window`.
  ///
  /// `catalog` is the worker's answer by TMDB id (`/v1/title`): a credit it places on
  /// kino.pub is never «Недоступно». Already in the loaded listing → dropped; not loaded
  /// (a later page, or a spelling `cast=` missed) → a real card that opens its page, shown
  /// at once, outside the window, since it is known to be there.
  static func externalCards(credits: [PersonCredit],
                            kinopubItems: [MediaItem],
                            role: MediaPerson.Role,
                            window: MatchWindow,
                            catalog: [String: CatalogTitle] = [:],
                            catalogChecked: Bool = false,
                            images: TitleImageRoute = TitleImageRoute(baseURL: nil)) -> [MediaCard] {
    var listed = Set(kinopubItems.map(\.id))
    var drawnExternal = Set<Int>()
    let known = Set(kinopubItems.flatMap { item -> [String] in
      [item.title, item.localizedTitle, item.originalTitle]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .map(normalize)
    }.filter { !$0.isEmpty })

    // Every part, crew too: the page's department filter narrows them (Sasha, 2026-11-30).
    _ = role
    var out: [MediaCard] = []
    for credit in credits {
      if let hit = catalog[tmdbKey(credit)], let first = hit.kinopubIDs.first {
        // Any of its kino.pub versions already listed (or added by an earlier credit).
        if hit.kinopubIDs.contains(where: listed.contains) { continue }
        listed.insert(first)
        out.append(annotated(linkedCard(credit, hit: hit, kinopubID: first, images: images), credit))
        continue
      }
      let titles = [credit.title, credit.originalTitle].compactMap { $0 }.map(normalize)
      if titles.contains(where: { known.contains($0) }) { continue }
      // Still may land on a later Kinopub page — stay out of the unavailable set. Once the
      // worker has answered for every credit it is known now, not page by page: cards
      // then no longer drop in between the ones on screen as pages load, which shoved the
      // grid about (Sasha, 2026-11-30).
      guard catalogChecked || window.allowsUnavailable(year: credit.year) else { continue }
      // Its id names the TMDB title, so Select opens that title's page (`ExternalTitle`).
      // Two credits on one title (actor and producer) are one card.
      let externalID = external(credit).itemID
      guard drawnExternal.insert(externalID).inserted else { continue }
      // TMDB's credit lacks a poster now and then; the worker may still have one by its id.
      let poster = credit.posterURL?.absoluteString
        ?? images.url(.poster, tmdb: tmdbKey(credit), width: posterPixelWidth)?.absoluteString
        ?? ""
      var card = MediaCard(
        id: externalID,
        posterURL: poster,
        title: credit.title,
        // With its turnout: without it every TMDB score read as a handful of voters, grey.
        scores: MediaScores(tmdb: credit.voteAverage, tmdbVotes: credit.voteCount),
        isSeries: credit.mediaType == "tv",
        year: credit.year,
        primaryAction: .openDetail
      )
      // Future / unreleased (Avatar 5 · 2031): art often doesn't exist anywhere — a
      // «Not on Kinopub» chip would imply Kinopub alone is missing it (Sasha, 2026-11-26).
      if !isUnreleased(credit) {
        // Same chip copy as the episode rail (`MediaItem_NotOnKinoPubChip` → «Недоступно»).
        card.unavailableNotice = "MediaItem_NotOnKinoPubChip".localized
      }
      out.append(annotated(card, credit))
    }
    return out
  }

  static func external(_ credit: PersonCredit) -> ExternalTitle {
    ExternalTitle(tmdbID: credit.tmdbId, isSeries: credit.mediaType == "tv")
  }

  /// The page a TMDB-only card opens: its credit as a title kino.pub does not have.
  /// The page opens knowing whether the title is out, and its day (`ExternalTitle.noteRelease`):
  /// no «Где смотреть» swapped for «Открыть на TMDB» once TMDB answers (Sasha, 2026-12-05).
  @MainActor
  static func externalItem(forCardID id: Int, credits: [PersonCredit]) -> MediaItem? {
    guard let title = ExternalTitle(itemID: id),
          let credit = credits.first(where: { external($0) == title }) else { return nil }
    ExternalTitle.noteRelease(itemID: title.itemID, day: credit.releaseDate)
    return title.item(title: credit.title, originalTitle: credit.originalTitle, year: credit.year,
                      posterURL: credit.posterURL?.absoluteString)
  }

  /// The worker's key for a credit: `movie/603`, `tv/1399`.
  static func tmdbKey(_ credit: PersonCredit) -> String {
    "\(credit.mediaType)/\(credit.tmdbId)"
  }

  /// Every credit's key, for one `/v1/title` round.
  static func tmdbKeys(_ credits: [PersonCredit]) -> [String] {
    var seen = Set<String>()
    return credits.map(tmdbKey).filter { seen.insert($0).inserted }
  }

  /// A credit the worker places on kino.pub, drawn like a listed card: kino.pub's name,
  /// the poster route by kino.pub id, IMDb / Kinopoisk from the worker, TMDB from the credit.
  static func linkedCard(_ credit: PersonCredit, hit: CatalogTitle, kinopubID: Int,
                         images: TitleImageRoute) -> MediaCard {
    let poster = images.url(.poster, kinopubID: kinopubID, imdb: nil, width: posterPixelWidth)?
      .absoluteString
      ?? credit.posterURL?.absoluteString ?? ""
    let name = hit.title?.ru?.nilIfBlank ?? credit.title
    return MediaCard(
      id: kinopubID,
      posterURL: poster,
      title: name,
      scores: MediaScores(
        imdb: hit.ratings["imdb"]?.value, imdbVotes: hit.ratings["imdb"]?.votes,
        kinopoisk: hit.ratings["kinopoisk"]?.value, kinopoiskVotes: hit.ratings["kinopoisk"]?.votes,
        tmdb: credit.voteAverage, tmdbVotes: credit.voteCount
      ),
      isSeries: hit.kind.map { $0 == "show" } ?? (credit.mediaType == "tv"),
      year: hit.year ?? credit.year,
      primaryAction: .openDetail,
      originalTitle: hit.title?.original?.nilIfBlank ?? credit.originalTitle
    )
  }

  /// Which of the page's source filter a card passes.
  enum Source: String, CaseIterable, Identifiable, Sendable {
    case all, onKinopub, elsewhere
    var id: String { rawValue }
    var titleKey: String {
      switch self {
      case .all: return "Person_Source_All"
      case .onKinopub: return "Person_Source_Kinopub"
      case .elsewhere: return "Person_Source_Elsewhere"
      }
    }
    func admits(_ card: MediaCard) -> Bool {
      switch self {
      case .all: return true
      case .onKinopub: return card.id > 0
      case .elsewhere: return card.id <= 0
      }
    }
  }

  /// Each card's parts in its title: TMDB's for those it names, the listing's own credit
  /// (cast / director) for a kino.pub title TMDB does not tie to this person.
  static func rolesByCardID(cards: [MediaCard],
                            credits: [PersonCredit],
                            byKinopubID: [Int: PersonCredit],
                            fallback: PersonCreditRole) -> [Int: Set<PersonCreditRole>] {
    var byExternalID: [Int: PersonCredit] = [:]
    for credit in credits { byExternalID[external(credit).itemID] = credit }
    var out: [Int: Set<PersonCreditRole>] = [:]
    for card in cards {
      let credit = card.id > 0 ? byKinopubID[card.id] : byExternalID[card.id]
      let roles = credit?.roles ?? []
      out[card.id] = roles.isEmpty ? (credit == nil ? [fallback] : []) : roles
    }
    return out
  }

  /// The person's TMDB credit for each kino.pub id the worker matched.
  static func creditsByKinopubID(credits: [PersonCredit],
                                 catalog: [String: CatalogTitle]) -> [Int: PersonCredit] {
    var out: [Int: PersonCredit] = [:]
    for credit in credits {
      guard let hit = catalog[tmdbKey(credit)] else { continue }
      for id in hit.kinopubIDs where out[id] == nil { out[id] = credit }
    }
    return out
  }

  /// A series says so with its episodes after the year («Сериал · 4 эпизода»); the part
  /// («как Jenny Miller», «Продюсер») goes where a score would (Sasha, 2026-11-30: a film and
  /// a series could not be told apart before opening one).
  static func annotated(_ card: MediaCard, _ credit: PersonCredit) -> MediaCard {
    var card = card
    if credit.mediaType == "tv" {
      if let episodes = credit.episodeCount, episodes > 0 {
        card.creditDetail = String(localized: "Person.EpisodeCount \(episodes)",
                                   locale: AppLanguage.lookupLocale)
      } else {
        card.creditDetail = "Person_Series".localized
      }
    }
    if let character = credit.character?.trimmingCharacters(in: .whitespacesAndNewlines),
       !character.isEmpty {
      card.creditRole = characterTitle(character)
    } else if let job = credit.job {
      card.creditRole = partTitle(job: job, department: credit.department)
    }
    card.creditLines = creditLines(credit)
    return card
  }

  /// One line per part, cast first, the same wording twice only once.
  static func creditLines(_ credit: PersonCredit) -> [String] {
    var lines: [String] = []
    for part in credit.parts {
      let title: String
      if let character = part.character {
        title = characterTitle(character)
      } else if let job = part.job {
        title = partTitle(job: job, department: part.department)
      } else {
        continue
      }
      // «как Jack Reacher (2 серии)», declined like the card's own count.
      let line = part.episodeCount.map {
        "\(title) (\(String(localized: "Person.EpisodeCount \($0)", locale: AppLanguage.lookupLocale)))"
      } ?? title
      if !lines.contains(line) { lines.append(line) }
    }
    if lines.isEmpty, let role = credit.character.flatMap({ $0.isEmpty ? nil : $0 }) {
      lines.append(characterTitle(role))
    }
    return lines
  }

  private static func partTitle(job: String, department: String?) -> String {
    // TMDB jobs outside the header's roles, in the app's words, not TMDB's English
    // (Sasha, 2026-12-05: «• Creator»). «Creator» comes under Writing: named first.
    switch job {
    case "Creator": return "MediaItem_CreatorRole".localized
    case "Stunts", "Stunt Double", "Stunt Coordinator": return "Person_Job_Stunts".localized
    case "Thanks", "Special Thanks": return "Person_Job_Thanks".localized
    default: break
    }
    if let role = PersonCreditRole.crew(job: job, department: department) {
      return PersonRoleLine.title(role, gender: nil)
    }
    return job
  }

  /// TMDB's character credit in the app's words, after «как»: see `CreditWording`.
  static func characterTitle(_ raw: String, gender: PersonGender? = nil) -> String {
    CreditWording.filmographyLine(raw, gender: gender)
  }


  /// Release date still ahead, or calendar year after this year when TMDB has no day.
  static func isUnreleased(_ credit: PersonCredit, now: Date = Date()) -> Bool {
    if let date = credit.releaseDate { return date > now }
    guard let year = credit.year, year > 0 else { return false }
    return year > Calendar.current.component(.year, from: now)
  }

  /// Poster pixel width for filmography tiles (the worker's `w=`; it snaps to its tiers).
  static let posterPixelWidth = 454

  /// One chronological grid: Kinopub titles and TMDB-only cards interleaved by year.
  /// No second «Not on Kinopub» rail (Sasha, 2026-11-26).
  ///
  /// Matched Kinopub titles prefer `/img/poster/by/kinopub/{id}` (language on the
  /// route), resized by the worker — not bare TMDB size tokens.
  static func mergedTimeline(kinopubItems: [MediaItem],
                             externalCards: [MediaCard],
                             descending: Bool,
                             images: TitleImageRoute = TitleImageRoute(baseURL: nil),
                             creditsByKinopubID: [Int: PersonCredit] = [:]) -> [MediaCard] {
    let kinopub = kinopubItems.map { item -> MediaCard in
      let card = kinopubCard(item, images: images)
      guard let credit = creditsByKinopubID[item.id] else { return card }
      return annotated(card, credit)
    }
    return (kinopub + externalCards).sorted { a, b in
      // No date yet (a series TMDB has not dated in the credit, an announced film): newest,
      // so at the top of a newest-first list as on TMDB — at the bottom nobody found the
      // title they came from (Sasha, 2026-11-30).
      let undated = descending ? Int.max : Int.min
      let ya = (a.year ?? 0) > 0 ? a.year! : undated
      let yb = (b.year ?? 0) > 0 ? b.year! : undated
      if ya != yb {
        return descending ? ya > yb : ya < yb
      }
      // Kinopub (positive ids, listed or linked by TMDB id) before TMDB-only synthetics.
      let aKinopub = a.id > 0
      let bKinopub = b.id > 0
      if aKinopub != bKinopub { return aKinopub && !bKinopub }
      // By id, not by name: a linked card and the listed one that replaces it share the
      // kino.pub id but not always the spelling, and the name order moved it.
      return a.id > b.id
    }
  }

  /// Worker poster-by-id (with route language), resized by the worker; falls back to
  /// the listing's staticpop URL when the worker is not configured.
  static func kinopubCard(_ item: MediaItem, images: TitleImageRoute) -> MediaCard {
    let base = MediaCard(item)
    guard images.isConfigured,
          let worker = images.url(
            .poster,
            kinopubID: item.id,
            imdb: item.imdb,
            width: posterPixelWidth
          )
    else { return base }
    return base.withPosterURL(worker.absoluteString)
  }

  private static func normalize(_ title: String) -> String {
    title
      .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

private extension String {
  var nilIfBlank: String? {
    trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
  }
}

// MARK: - Person header

/// The person page's role line and life dates, worded from TMDB.
enum PersonRoleLine {
  /// Roles worth naming: the known-for department first, then by titles, at most three.
  /// A role with a single title is named only when it is the known-for one or the sole one.
  static func roles(counts: [PersonCreditRole: Int], knownFor: String?) -> [PersonCreditRole] {
    let lead = knownFor.flatMap(role(department:))
    let ranked = counts.filter { $0.value > 0 }
      .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.rawValue < $1.key.rawValue }
      .map(\.key)
    var out: [PersonCreditRole] = []
    if let lead, counts[lead, default: 0] > 0 || ranked.isEmpty { out.append(lead) }
    for role in ranked where !out.contains(role) {
      guard out.count < 3 else { break }
      if counts[role, default: 0] < 2, !out.isEmpty { continue }
      out.append(role)
    }
    return out
  }

  /// TMDB `known_for_department`.
  static func role(department: String) -> PersonCreditRole? {
    switch department {
    case "Acting": return .acting
    case "Directing": return .directing
    case "Production": return .producing
    case "Writing": return .writing
    case "Sound": return .music
    case "Camera": return .camera
    case "Editing": return .editing
    default: return nil
    }
  }

  static func title(_ role: PersonCreditRole, gender: PersonGender?) -> String {
    switch role {
    case .acting: return (gender == .female ? "Person_Actress" : "Person_Role_Actor").localized
    case .directing: return "Person_Role_Director".localized
    case .producing: return "Person_Role_Producer".localized
    case .writing: return "Person_Role_Writer".localized
    case .music: return "Person_Role_Composer".localized
    case .camera: return "Person_Role_Cinematographer".localized
    case .editing: return "Person_Role_Editor".localized
    }
  }

  /// «6 авг. 1962 · 64 года» (or «6 авг. 1962 – 3 мар. 2020 · 57 лет»), then the birthplace.
  static func lifeLines(birthday: Date?, deathday: Date?, place: String?,
                        now: Date = Date()) -> [String] {
    var lines: [String] = []
    // In full: «6 августа 1962», not «6 авг.» (Sasha, 2026-11-30).
    let style = Date.FormatStyle(date: .long, time: .omitted, locale: AppLanguage.lookupLocale)
    if let birthday {
      var dates = birthday.formattedForDisplay(style)
      if let deathday { dates += " – " + deathday.formattedForDisplay(style) }
      if let age = age(from: birthday, to: deathday ?? now) { dates += " · " + age }
      lines.append(dates)
    } else if let deathday {
      lines.append("† " + deathday.formattedForDisplay(style))
    }
    if let place = place?.trimmingCharacters(in: .whitespacesAndNewlines), !place.isEmpty {
      lines.append(place)
    }
    return lines
  }

  /// «64 года», the system's own plural.
  static func age(from start: Date, to end: Date) -> String? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = AppLanguage.lookupLocale
    let formatter = DateComponentsFormatter()
    formatter.calendar = calendar
    formatter.allowedUnits = [.year]
    formatter.unitsStyle = .full
    let years = calendar.dateComponents([.year], from: start, to: end).year ?? 0
    guard years > 0 else { return nil }
    return formatter.string(from: DateComponents(year: years))
  }
}

#if !os(tvOS)
/// The person's Info, as an episode's: name large and what they do, life dates, the whole
/// biography, then their portraits, each opening the gallery (Sasha, 2026-11-30).
struct PersonInfoPopupContent: View {
  let name: String
  let roles: String
  let lifeLines: [String]
  let biography: String?
  let photos: [StillImage]

  var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      InfoPopupHeading(title: name, subtitle: roles)

      if !lifeLines.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(lifeLines, id: \.self) { line in
            Text(verbatim: line)
          }
        }
        .font(InfoPopupMetrics.captionFont)
        .foregroundStyle(Color.Piratic.subtitle)
      }

      if let biography, !biography.isEmpty {
        InfoPopupDescription(text: biography, source: "TMDB")
      }

      if !photos.isEmpty {
        InfoPopupSection(Text("Person_Photos")) {
          EpisodeFramesRow(stills: photos.map { $0.previewURL ?? $0.url },
                           title: name,
                           subtitle: "TMDB",
                           aspect: .poster)
        }
      }
    }
  }
}
#endif

/// TMDB's character credits in the app's words, one wording for the person page's
/// filmography and the title page's cast (Sasha, 2026-12-05: «Creator», «(voice)»,
/// «Self - Host» came through in English).
enum CreditWording {
  /// The cast caption under a face: «Woody (voice)» → «Woody (голос)», a bare «(voice)» →
  /// «Голос», «Self - Host» → «В роли себя · ведущая»; «(uncredited)» dropped.
  /// `compact`: a rail's narrow caption keeps only what they do («Ведущая»): the full
  /// «В роли себя · ведущая» was cut to «В роли себя ·…» under a portrait.
  static func castCaption(_ raw: String?, gender: PersonGender? = nil, compact: Bool = false) -> String? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    let parsed = parse(raw)
    if let selfLine = selfLine(parsed.name, gender: gender, compact: compact) { return selfLine }
    guard let name = parsed.name else { return parsed.voice ? "Person_VoiceRole".localized : raw }
    return parsed.voice ? String(format: "Person_AsCharacterVoice".localized, name) : name
  }

  /// A filmography line: «как Woody (голос)», «Голос», «В роли себя · ведущий».
  static func filmographyLine(_ raw: String, gender: PersonGender? = nil) -> String {
    let parsed = parse(raw)
    if let selfLine = selfLine(parsed.name, gender: gender) { return selfLine }
    guard let name = parsed.name else {
      return parsed.voice ? "Person_VoiceRole".localized : String(format: "Person_AsCharacter".localized, raw)
    }
    let title = String(format: "Person_AsCharacter".localized, name)
    return parsed.voice ? String(format: "Person_AsCharacterVoice".localized, title) : title
  }

  private static func parse(_ raw: String) -> (name: String?, voice: Bool) {
    let voice = raw.range(of: #"\((voice|голос|озвучка)[^)]*\)"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    let name = raw.replacingOccurrences(of: #"\s*\((voice|голос|озвучка|uncredited|archive footage)[^)]*\)"#,
                                        with: "", options: [.regularExpression, .caseInsensitive])
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return (name.isEmpty ? nil : name, voice)
  }

  /// «Self», «Himself - Host», «Herself / Guest»: the person as themselves, then what they
  /// do there when the app has a word for it, else TMDB's.
  private static func selfLine(_ name: String?, gender: PersonGender?, compact: Bool = false) -> String? {
    guard let name,
          let head = name.range(of: #"^(self|himself|herself|themselves)(\s*[-–—:/,]\s*|$)"#,
                                options: [.regularExpression, .caseInsensitive])
    else { return nil }
    let base = "Person_AsSelf".localized
    let what = name[head.upperBound...].trimmingCharacters(in: .whitespaces)
    guard !what.isEmpty else { return base }
    let activity = selfActivity(what, gender: gender)
    if compact { return activity.prefix(1).uppercased() + activity.dropFirst() }
    return "\(base) · \(activity)"
  }

  private static func selfActivity(_ what: String, gender: PersonGender?) -> String {
    let female = gender == .female
    switch what.lowercased() {
    case "host", "presenter": return (female ? "Person_Self_Host_F" : "Person_Self_Host").localized
    case "co-host", "co-presenter": return (female ? "Person_Self_CoHost_F" : "Person_Self_CoHost").localized
    case "guest": return "Person_Self_Guest".localized
    case "musical guest": return "Person_Self_MusicalGuest".localized
    case "narrator": return (female ? "Person_Self_Narrator_F" : "Person_Self_Narrator").localized
    case "judge": return "Person_Self_Judge".localized
    case "contestant", "panelist", "participant":
      return (female ? "Person_Self_Contestant_F" : "Person_Self_Contestant").localized
    default: return what
    }
  }
}
