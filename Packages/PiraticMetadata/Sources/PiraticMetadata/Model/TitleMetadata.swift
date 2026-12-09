import Foundation
import PiraticMedia

public struct Artwork: Sendable, Hashable {
  public var titleLogo: URL?
  public var poster: URL?
  public var backdrop: URL?

  public init(titleLogo: URL? = nil, poster: URL? = nil, backdrop: URL? = nil) {
    self.titleLogo = titleLogo
    self.poster = poster
    self.backdrop = backdrop
  }
}

/// A studio (movies) or distribution network/service (TV — HBO, Netflix...).
public struct ProductionCompany: Sendable, Hashable, Identifiable {
  public var id: String { name }
  public let name: String
  public let logoURL: URL?
  public let originCountry: String?

  public init(name: String, logoURL: URL? = nil, originCountry: String? = nil) {
    self.name = name
    self.logoURL = logoURL
    self.originCountry = originCountry
  }
}

public struct CastMember: Sendable, Hashable, Identifiable {
  public var id: String { "\(tmdbPersonId.map(String.init) ?? name):\(department ?? "")" }

  public let name: String
  public var localizedName: String?
  public var character: String?
  public var photo: URL?
  public var department: String?
  public var tmdbPersonId: Int?
  public var episodeCount: Int?
  public var order: Int?
  /// TMDB's credit gender, to word a role («ведущая»); nil when the source does not say.
  public var gender: PersonGender?

  public init(
    name: String,
    localizedName: String? = nil,
    character: String? = nil,
    photo: URL? = nil,
    department: String? = nil,
    tmdbPersonId: Int? = nil,
    episodeCount: Int? = nil,
    order: Int? = nil,
    gender: PersonGender? = nil
  ) {
    self.gender = gender
    self.name = name
    self.localizedName = localizedName
    self.character = character
    self.photo = photo
    self.department = department
    self.tmdbPersonId = tmdbPersonId
    self.episodeCount = episodeCount
    self.order = order
  }
}

public struct EpisodeSchedule: Sendable, Hashable, Identifiable {
  public var id: Int { episodeNumber }

  public let episodeNumber: Int
  public let seasonNumber: Int
  public var name: String?
  public var overview: String?
  public var airDate: Date?
  public var runtime: Int?
  public var still: URL?
  /// TMDB's audience score for this one episode, and how many people it is from.
  public var voteAverage: Double?
  public var voteCount: Int?
  /// TMDB `episode_type == finale` (and the worker's `season_finale`).
  public var isSeasonFinale: Bool
  /// `airDate` is the minute it airs (TVmaze's airstamp), not just the day TMDB gives
  /// at midnight. Only then may the app say the time.
  public var hasAirTime: Bool = false
  /// Who wrote `overview` when it is not TMDB («TVmaze» fills TMDB's gaps): the episode
  /// Info names the source under the synopsis.
  public var overviewSource: String? = nil
  /// IMDb's score and voters for this episode, from the worker's daily copy of IMDb's
  /// datasets (the title card's `imdb_value` / `imdb_votes`).
  public var imdbRating: Double? = nil
  public var imdbVotes: Int? = nil
  /// soap4.me's score, voters and comment count, from the worker's stored episode list
  /// (the card's `soap_*`), so the episode Info shows them without asking soap4.me.
  public var soapRating: Double? = nil
  public var soapVotes: Int? = nil
  public var soapComments: Int? = nil
  /// The day each source gives, when more than one was asked: TMDB's and TVmaze's, laid
  /// side by side by `TVmazeOverlay`. The episode Info lists them when they disagree
  /// (Sasha 2026-12-02: Dexter: Resurrection 2x06 — TVmaze and MyShows say Friday, the
  /// Paramount+ drop; TMDB says Sunday, the Showtime broadcast).
  public var airDates: [EpisodeAirDate] = []

  public init(
    episodeNumber: Int,
    seasonNumber: Int,
    name: String? = nil,
    overview: String? = nil,
    airDate: Date? = nil,
    runtime: Int? = nil,
    still: URL? = nil,
    voteAverage: Double? = nil,
    voteCount: Int? = nil,
    isSeasonFinale: Bool = false
  ) {
    self.episodeNumber = episodeNumber
    self.seasonNumber = seasonNumber
    self.name = name
    self.overview = overview
    self.airDate = airDate
    self.runtime = runtime
    self.still = still
    self.voteAverage = voteAverage
    self.voteCount = voteCount
    self.isSeasonFinale = isSeasonFinale
  }

  /// True when the episode has a known air date in the future (local calendar day).
  public var isUpcoming: Bool {
    guard let airDate else { return false }
    return Calendar.current.startOfDay(for: airDate) > Calendar.current.startOfDay(for: Date())
  }
}

/// One source's word on when an episode airs.
public struct EpisodeAirDate: Sendable, Hashable {
  /// «TMDB», «TVmaze», «MyShows».
  public let source: String
  /// Where it airs by that source, when it says: «Paramount+».
  public var network: String?
  public let date: Date
  /// `date` is the minute, not a bare day.
  public let hasTime: Bool

  public init(source: String, network: String? = nil, date: Date, hasTime: Bool = false) {
    self.source = source
    self.network = network
    self.date = date
    self.hasTime = hasTime
  }
}

public extension Array where Element == EpisodeAirDate {
  /// The sources grouped by the local calendar day they give, earliest first — only when
  /// they name more than one day. Empty when they agree (or only one source spoke).
  func disagreeingDays(calendar: Calendar = .current) -> [(day: Date, entries: [EpisodeAirDate])] {
    var order: [Date] = []
    var byDay: [Date: [EpisodeAirDate]] = [:]
    for entry in self {
      let day = calendar.startOfDay(for: entry.date)
      if byDay[day] == nil { order.append(day) }
      if byDay[day]?.contains(where: { $0.source == entry.source }) != true {
        byDay[day, default: []].append(entry)
      }
    }
    guard order.count > 1 else { return [] }
    return order.sorted().map { ($0, byDay[$0] ?? []) }
  }
}

public struct EpisodeRef: Sendable, Hashable {
  public let seasonNumber: Int
  public let episodeNumber: Int
  public var name: String?
  public var airDate: Date?
  /// See `EpisodeSchedule.hasAirTime`.
  public var hasAirTime: Bool

  public init(seasonNumber: Int, episodeNumber: Int, name: String? = nil, airDate: Date? = nil,
              hasAirTime: Bool = false) {
    self.seasonNumber = seasonNumber
    self.episodeNumber = episodeNumber
    self.name = name
    self.airDate = airDate
    self.hasAirTime = hasAirTime
  }
}

/// One season of a TV title as the source lists it (summary, not the full schedule).
/// Season 0 is specials — kept out of season counts, surfaced separately.
/// IMDb by a season's episodes (`TitleMetadata.seasonIMDb`).
public struct SeasonIMDb: Sendable, Hashable {
  public let rating: Double
  public let votes: Int

  public init(rating: Double, votes: Int) {
    self.rating = rating
    self.votes = votes
  }
}

/// What TMDB's own page of one season has beyond the series' list of seasons: its
/// networks and the people who made it, each with the episodes they are in.
public struct SeasonDetails: Sendable, Hashable {
  /// One person's part in the season: a role («Self») or a job («Editor»).
  public struct Credit: Sendable, Hashable, Identifiable {
    public var id: String { "\(personID.map(String.init) ?? name):\(part ?? "")" }
    public let personID: Int?
    public let name: String
    /// The character, or the crew job as TMDB names it.
    public let part: String?
    public let department: String?
    public let episodeCount: Int?
    public let photo: URL?

    public init(personID: Int?, name: String, part: String?, department: String?,
                episodeCount: Int?, photo: URL?) {
      self.personID = personID
      self.name = name
      self.part = part
      self.department = department
      self.episodeCount = episodeCount
      self.photo = photo
    }
  }

  public var name: String?
  public var overview: String?
  public var airDate: Date?
  public var networks: [ProductionCompany]
  /// Billing order.
  public var cast: [Credit]
  /// One row per job, the most episodes first.
  public var crew: [Credit]

  public init(name: String? = nil, overview: String? = nil, airDate: Date? = nil,
              networks: [ProductionCompany] = [], cast: [Credit] = [], crew: [Credit] = []) {
    self.name = name
    self.overview = overview
    self.airDate = airDate
    self.networks = networks
    self.cast = cast
    self.crew = crew
  }
}

public struct SeasonSummary: Sendable, Hashable {
  public let seasonNumber: Int
  public var name: String?
  public var overview: String?
  public var episodeCount: Int?
  public var airDate: Date?
  public var poster: URL?
  public var voteAverage: Double?
  /// The year alone, for a season announced without a day (TVmaze's «Premieres: 2027»).
  public var premiereYear: Int?

  public init(seasonNumber: Int, name: String? = nil, overview: String? = nil,
              episodeCount: Int? = nil, airDate: Date? = nil, poster: URL? = nil,
              voteAverage: Double? = nil, premiereYear: Int? = nil) {
    self.seasonNumber = seasonNumber
    self.name = name
    self.overview = overview
    self.episodeCount = episodeCount
    self.airDate = airDate
    self.poster = poster
    self.voteAverage = voteAverage
    self.premiereYear = premiereYear
  }
}

public struct Award: Sendable, Hashable {
  public let name: String
  public let nominationName: String?
  public let year: Int?
  public let won: Bool
  /// The award's own mark as Kinopoisk keeps it (Оскар, Канны, Венеция…); nil where
  /// Kinopoisk has only its placeholder, and the app draws a laurel instead.
  public let logo: URL?
  /// Who was nominated, when the nomination names people (best actor, director…).
  public let persons: [String]
  /// A prize people know (Оскар, Эмми, Канны, guilds…), shown before the long tail of
  /// critics' circles IMDb adds (worker `major`, 2026-11-30). Kinopoisk lists only those.
  public let major: Bool

  public init(name: String, nominationName: String? = nil, year: Int? = nil, won: Bool = false,
              logo: URL? = nil, persons: [String] = [], major: Bool = true) {
    self.name = name
    self.nominationName = nominationName
    self.year = year
    self.won = won
    self.logo = logo
    self.persons = persons
    self.major = major
  }
}

/// IMDb's Parents Guide: how much of each kind of content its voters found in the title,
/// and the title's age certificate in each country (worker `/v1/parents/by/imdb/{tt}`).
public struct ParentsGuide: Sendable, Hashable {
  public enum Kind: String, Sendable, Hashable, CaseIterable {
    case sex, violence, language, substances, frightening
  }

  public struct Category: Sendable, Hashable, Identifiable {
    public var id: Kind { kind }
    public let kind: Kind
    /// 0 none, 1 mild, 2 moderate, 3 severe: the level most voters chose. Nil: no votes.
    public let severity: Int?
    public let votes: Int

    public init(kind: Kind, severity: Int?, votes: Int) {
      self.kind = kind
      self.severity = severity
      self.votes = votes
    }
  }

  public static let maxSeverity = 3

  public let categories: [Category]
  /// ISO country code → certificate as that country writes it ("16+", "R", "K-12").
  public let certificates: [String: String]

  public init(categories: [Category], certificates: [String: String]) {
    self.categories = categories
    self.certificates = certificates
  }

  public var isEmpty: Bool { categories.allSatisfy { $0.severity == nil } && certificates.isEmpty }
}

/// What Does the Dog Die?'s community says happens in the title (worker
/// `/v1/dtdd/by/imdb/{tt}`). Its licence wants «Powered by DoesTheDogDie.com» on every
/// screen that shows this, linked.
public struct ContentWarnings: Sendable, Hashable {
  public struct Topic: Sendable, Hashable, Identifiable {
    public let id: Int
    /// English, as DTDD writes it ("a dog dies").
    public let name: String
    /// Ours, from the worker's table («Гибель собаки»); nil for a topic it does not have yet.
    public let nameRu: String?
    public let yes: Int
    public let no: Int
    public let comments: Int
    /// 1-based level among `severityLevels` ("Implied", "Depicted", "Excessive").
    public let severity: Int?
    public let severityLevels: Int?
    public let severityLabel: String?
    /// DTDD's group of the topic's category: "Animals", "Violence", "Mental Health"…
    public let group: String?
    public let category: String?

    public init(id: Int, name: String, nameRu: String? = nil, yes: Int, no: Int, comments: Int = 0,
                severity: Int? = nil, severityLevels: Int? = nil, severityLabel: String? = nil,
                group: String? = nil, category: String? = nil) {
      self.id = id
      self.name = name
      self.nameRu = nameRu
      self.yes = yes
      self.no = no
      self.comments = comments
      self.severity = severity
      self.severityLevels = severityLevels
      self.severityLabel = severityLabel
      self.group = group
      self.category = category
    }

    /// In the app's language: Russian where we have it, else DTDD's English, capitalised.
    public func displayName(language: String?) -> String {
      if language?.hasPrefix("ru") == true, let nameRu { return nameRu }
      return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// DTDD's own reading: more people say it is there than say it is not.
    public var isPresent: Bool { yes > no }
  }

  public let topics: [Topic]
  public let url: URL?

  /// One entry per topic id: DTDD can list a topic twice (ID 245, kino.pub 129358,
  /// 2026-11-29), which SwiftUI's ForEach cannot tell apart. The most voted copy stays,
  /// in its place.
  public init(topics: [Topic], url: URL?) {
    var best: [Int: Topic] = [:]
    for topic in topics where (best[topic.id].map { $0.yes + $0.no } ?? -1) < topic.yes + topic.no {
      best[topic.id] = topic
    }
    var seen = Set<Int>()
    self.topics = topics.compactMap { topic in
      seen.insert(topic.id).inserted ? best[topic.id] : nil
    }
    self.url = url
  }

  public var present: [Topic] { topics.filter(\.isPresent) }
  public static let attribution = "Powered by DoesTheDogDie.com"
  public static let attributionURL = URL(string: "https://www.doesthedogdie.com")!
}

/// Where the parts of an episode (or a film) that people skip lie: the opening titles,
/// the "previously on", the end credits, the next-episode preview. Times are in the
/// stream's own milliseconds, already fitted to its runtime where the source can do that
/// (SkipDB's `duration`, TheIntroDB's `duration_ms`).
public struct SkipSegments: Sendable, Hashable, Codable {
  public enum Kind: String, Sendable, Hashable, CaseIterable, Codable {
    case intro, recap, credits, preview
  }

  public struct Segment: Sendable, Hashable, Codable {
    public let startMs: Int
    /// Nil: to the end of the stream.
    public let endMs: Int?
    public let source: MetadataSourceID

    public init(startMs: Int, endMs: Int?, source: MetadataSourceID) {
      self.startMs = startMs
      self.endMs = endMs
      self.source = source
    }

    /// A segment with an end, at least a second long.
    var isUsable: Bool {
      guard startMs >= 0 else { return false }
      guard let endMs else { return true }
      return endMs - startMs >= 1000
    }
  }

  public var intro: Segment?
  public var recap: Segment?
  public var credits: Segment?
  public var preview: Segment?

  public init(intro: Segment? = nil, recap: Segment? = nil,
              credits: Segment? = nil, preview: Segment? = nil) {
    self.intro = intro
    self.recap = recap
    self.credits = credits
    self.preview = preview
  }

  public subscript(kind: Kind) -> Segment? {
    get {
      switch kind {
      case .intro: intro
      case .recap: recap
      case .credits: credits
      case .preview: preview
      }
    }
    set {
      let value = newValue?.isUsable == true ? newValue : nil
      switch kind {
      case .intro: intro = value
      case .recap: recap = value
      case .credits: credits = value
      case .preview: preview = value
      }
    }
  }

  public var isEmpty: Bool { Kind.allCases.allSatisfy { self[$0] == nil } }

  /// Fills the kinds this one lacks from `other`; what this one has stays.
  public func filling(from other: SkipSegments?) -> SkipSegments {
    guard let other else { return self }
    var result = self
    for kind in Kind.allCases where result[kind] == nil {
      result[kind] = other[kind]
    }
    return result
  }
}

/// A gallery image (stills, not the single hero poster/backdrop in `Artwork`).
public struct StillImage: Sendable, Hashable, Identifiable {
  public var id: String { url.absoluteString }
  public let url: URL
  public let previewURL: URL?
  /// Where it is from, as the image gallery names it: «Кинопоиск», «TMDB».
  public let source: String?

  public init(url: URL, previewURL: URL? = nil, source: String? = nil) {
    self.url = url
    self.previewURL = previewURL
    self.source = source
  }
}

public struct Fact: Sendable, Hashable, Identifiable {
  public var id: String { text }
  public let text: String
  public let isSpoiler: Bool

  public init(text: String, isSpoiler: Bool = false) {
    self.text = text
    self.isSpoiler = isSpoiler
  }
}

/// A user review: Kinopoisk's (keyed unofficial API or the keyless kpapp.link proxy) or a
/// Trakt comment (`source == .trakt`).
public struct Review: Sendable, Hashable, Identifiable {
  public var id: String { "\(author)-\(title)-\(date ?? "")" }
  public let author: String
  /// Often empty — roughly half the reviews on a title carry no headline at all.
  public let title: String
  public let body: String
  public let sentiment: String?
  /// The source's timestamp verbatim (`2022-02-18T21:51:09`). Kept because the id is
  /// built from it, and because it is the only thing that survives a format we stop
  /// recognising.
  public let date: String?
  /// The same instant, parsed. Nil when the source's format is not one we read.
  public let postedAt: Date?
  /// "Was this review useful?" — Kinopoisk's `positiveRating` / `negativeRating`.
  /// Not the review's own sentiment: a negative review can be widely agreed with.
  public let helpfulVotes: Int
  public let unhelpfulVotes: Int
  /// Trakt's own count of replies to the comment.
  public let replyCount: Int
  /// The author's Trakt rating in its original 1…10 scale.
  public let authorRating: Int?
  /// The review's id at the source. Trakt uses it in the comment permalink.
  public let sourceId: Int?
  /// Where it was written. Nil is Kinopoisk (either path), which predates the field.
  public let source: MetadataSourceID?
  /// ISO 639-1 of the text, when the source says (Trakt does; Kinopoisk is Russian).
  public let language: String?
  /// The author's picture, where the source gives one (MyShows).
  public let authorAvatar: URL?

  public init(
    author: String,
    title: String,
    body: String,
    sentiment: String? = nil,
    date: String? = nil,
    postedAt: Date? = nil,
    helpfulVotes: Int = 0,
    unhelpfulVotes: Int = 0,
    sourceId: Int? = nil,
    source: MetadataSourceID? = nil,
    language: String? = nil,
    replyCount: Int = 0,
    authorRating: Int? = nil,
    authorAvatar: URL? = nil
  ) {
    self.author = author
    self.title = title
    self.body = body
    self.sentiment = sentiment
    self.date = date
    self.postedAt = postedAt
    self.helpfulVotes = helpfulVotes
    self.unhelpfulVotes = unhelpfulVotes
    self.sourceId = sourceId
    self.source = source
    self.language = language
    self.replyCount = replyCount
    self.authorRating = authorRating
    self.authorAvatar = authorAvatar
  }

  public var isFromTrakt: Bool { source == .trakt }
}

/// A score another catalogue publishes: Trakt's own and the ones it relays (Rotten
/// Tomatoes, Metacritic, Letterboxd), plus MyAnimeList from the official API when
/// configured (Trakt's MAL copy is the fallback). Kept on each source's own scale;
/// `score10` is the 0…10 the page sorts by. Not part of the aggregate `Rating`, which
/// stays IMDb, Kinopoisk and TMDB.
public struct ExternalRating: Sendable, Hashable, Identifiable {
  public enum Kind: String, Sendable, Hashable, CaseIterable {
    /// 0…10, with votes.
    case trakt
    /// Tomatometer, 0…100 %.
    case rottenTomatoes
    /// Popcornmeter, 0…100 %.
    case rottenTomatoesAudience
    /// Metascore, 0…100.
    case metacritic
    /// 0…5, with votes. Films only.
    case letterboxd
    /// 0…10, with votes. Anime only.
    case myAnimeList
    /// 0…10, with votes, through our worker.
    case douban
    /// 0…5, with votes. Series only.
    case myShows
    /// Must's users, 0…10, with the number of rates, through our worker.
    case must
    /// Yandex search's film card, 0…5 stars, with votes, through our worker.
    case yandex
    /// soap4.me's viewers, 0…10, with votes, through our worker. Series only.
    case soap4me
    /// Иви's viewers, 0…10, with votes, through our worker.
    case ivi
    /// Okko's viewers' average, 0…10, no vote count, through our worker.
    case okko
    /// Kinopoisk's world critics: their average, 0…10, with the review count as votes.
    case kinopoiskCritics
    /// Kinopoisk's Russian critics: the favourable share, 0…100 %, with the review count.
    case kinopoiskCriticsRussia
    /// Roger Ebert's stars, 0…4, through MDBList.
    case rogerEbert
    /// AniList's average score, 0…100 %, with its voters. Anime only, through our worker.
    case aniList
    /// Shikimori's users' own score, 0…10, with votes. Anime only, through our worker.
    case shikimori
    /// AniDB's permanent rating, 0…10, with votes. Anime only, through our worker.
    case aniDB
    /// Crunchyroll's viewers, 0…5 stars, with votes. Series only, through our worker.
    case crunchyroll
    /// Metacritic's users, 0…10, with their reviews as votes, through our worker.
    case metacriticUser
    /// film.ru's viewers, 0…10, with votes, through our worker.
    case filmRu
    /// AniLibria's viewers, 0…10, with votes. Anime only, through our worker.
    case aniLibria
    /// Simkl's viewers, 0…10, with votes, through our worker (`/v1/ratings/simkl`).
    case simkl
  }

  public var id: Kind { kind }
  public let kind: Kind
  public let value: Double
  public let votes: Int?
  /// Rotten Tomatoes' verdict as it states it: `fresh`, `rotten`, `certified` for critics,
  /// `upright` / `spilled` for the audience. Nil elsewhere, or when Trakt did not say.
  public let state: String?
  /// The score's page at the source.
  public let url: URL?
  /// How the critics' reviews behind it were meant, where the site counts them: Rotten
  /// Tomatoes' fresh and rotten, Metacritic's positive, mixed and negative.
  public let tones: Tones?
  /// How the votes fall, lowest score first: ten bars (IMDb-style: film.ru, AniList's
  /// 10…100), Crunchyroll's five stars. Nil where the source publishes none.
  public var distribution: [Int]?
  /// The site's one-line verdict: Rotten Tomatoes' Critics Consensus / Audience Says.
  public var consensus: String?
  /// Written reviews behind the votes, where the site counts them apart (Letterboxd).
  public var reviews: Int?

  /// Reviews counted by how they were meant.
  public struct Tones: Sendable, Hashable {
    public let positive: Int
    public let mixed: Int
    public let negative: Int

    public init(positive: Int, mixed: Int = 0, negative: Int) {
      self.positive = positive
      self.mixed = mixed
      self.negative = negative
    }

    public var total: Int { positive + mixed + negative }
  }

  public init(kind: Kind, value: Double, votes: Int? = nil, state: String? = nil, url: URL? = nil,
              tones: Tones? = nil) {
    self.kind = kind
    self.value = value
    self.votes = votes
    self.state = state
    self.url = url
    self.tones = tones
  }

  /// The same number on 0…10.
  public var score10: Double {
    switch kind {
    case .rottenTomatoes, .rottenTomatoesAudience, .metacritic, .kinopoiskCriticsRussia, .aniList: value / 10
    case .letterboxd, .myShows, .yandex, .crunchyroll: value * 2
    case .rogerEbert: value * 2.5
    case .trakt, .myAnimeList, .douban, .must, .soap4me, .ivi, .okko, .kinopoiskCritics, .shikimori, .aniDB,
         .metacriticUser, .filmRu, .aniLibria, .simkl: value
    }
  }

  /// Fresh / upright. Rotten Tomatoes draws a different mark for each side; without a
  /// stated verdict its own threshold (60 %) decides.
  public var isPositive: Bool {
    switch state?.lowercased() {
    case "fresh", "certified", "certified_fresh", "upright": true
    case "rotten", "spilled": false
    default: value >= 60
    }
  }
}

/// How many people follow a series on MyShows: watching it now, and ever added it.
public struct MyShowsStats: Sendable, Hashable {
  public let watching: Int
  public let watchingTotal: Int
  /// How many have watched a film: MyShows' «Смотрящих» on a film page (`movies.GetById`
  /// `watched`). Series count `watching` instead.
  public let watched: Int

  public init(watching: Int, watchingTotal: Int, watched: Int = 0) {
    self.watching = watching
    self.watchingTotal = watchingTotal
    self.watched = watched
  }
}

/// MyAnimeList rank / popularity / list-status counts from the official v2 API.
public struct MyAnimeListStats: Sendable, Hashable {
  public let rank: Int?
  public let popularity: Int?
  public let watching: Int?
  public let completed: Int?
  public let onHold: Int?
  public let dropped: Int?
  public let planToWatch: Int?
  public let numListUsers: Int?

  public init(rank: Int?, popularity: Int?, watching: Int?, completed: Int?,
              onHold: Int?, dropped: Int?, planToWatch: Int?, numListUsers: Int?) {
    self.rank = rank
    self.popularity = popularity
    self.watching = watching
    self.completed = completed
    self.onHold = onHold
    self.dropped = dropped
    self.planToWatch = planToWatch
    self.numListUsers = numListUsers
  }

  public var isEmpty: Bool {
    rank == nil && popularity == nil
      && watching == nil && completed == nil && onHold == nil
      && dropped == nil && planToWatch == nil && numListUsers == nil
  }
}

/// Common Sense Media's review for parents, as Plex relays it: the age it recommends,
/// a one-line verdict, and how much of each topic (violence, language, …) is in it.
/// English, as Common Sense writes it.
public struct CommonSenseMedia: Sendable, Hashable {
  public struct Topic: Sendable, Hashable {
    public let label: String
    /// 0…5: how much of it there is. A positive topic (role models, messages) reads
    /// the other way: more is better.
    public let rating: Double
    public let isPositive: Bool
    public let text: String?

    public init(label: String, rating: Double, isPositive: Bool, text: String?) {
      self.label = label
      self.rating = rating
      self.isPositive = isPositive
      self.text = text
    }
  }

  /// Common Sense's own age ("11+"), its star rating 0…5, and what its parents' and
  /// kids' reviews say.
  public let age: Int?
  public let stars: Double?
  public let parentsAge: Int?
  public let kidsAge: Int?
  public let oneLiner: String?
  public let parentsNeedToKnow: String?
  public let anyGood: String?
  public let topics: [Topic]
  public let talkingPoints: [String]

  public init(age: Int?, stars: Double?, parentsAge: Int?, kidsAge: Int?, oneLiner: String?,
              parentsNeedToKnow: String?, anyGood: String?, topics: [Topic], talkingPoints: [String]) {
    self.age = age
    self.stars = stars
    self.parentsAge = parentsAge
    self.kidsAge = kidsAge
    self.oneLiner = oneLiner
    self.parentsNeedToKnow = parentsNeedToKnow
    self.anyGood = anyGood
    self.topics = topics
    self.talkingPoints = talkingPoints
  }

  public var isEmpty: Bool {
    age == nil && oneLiner == nil && parentsNeedToKnow == nil && topics.isEmpty
  }

  /// The fuller of two: the item's short block (age + one-liner) or the full entry.
  func richer(than other: CommonSenseMedia?) -> CommonSenseMedia {
    guard let other else { return self }
    return topics.count + (parentsNeedToKnow == nil ? 0 : 1) >= other.topics.count + (other.parentsNeedToKnow == nil ? 0 : 1)
      ? self : other
  }
}

/// The title's page on another site, as Wikidata lists it.
public struct ExternalLink: Sendable, Hashable, Identifiable {
  public enum Site: String, Sendable, Hashable, CaseIterable {
    case wikipedia, kinopoisk, douban, letterboxd, metacritic, rottenTomatoes, trakt, tvdb
    case myAnimeList, aniDB, aniList, kitsu, myShows, plex, wikidata, shikimori, aniLibria

    /// As the site writes its own name.
    public var name: String {
      switch self {
      case .wikipedia: "Wikipedia"
      case .kinopoisk: "Кинопоиск"
      case .douban: "Douban"
      case .letterboxd: "Letterboxd"
      case .metacritic: "Metacritic"
      case .rottenTomatoes: "Rotten Tomatoes"
      case .trakt: "Trakt"
      case .tvdb: "TheTVDB"
      case .myAnimeList: "MyAnimeList"
      case .aniDB: "AniDB"
      case .aniList: "AniList"
      case .kitsu: "Kitsu"
      case .myShows: "MyShows"
      case .plex: "Plex"
      case .wikidata: "Wikidata"
      case .shikimori: "Shikimori"
      case .aniLibria: "AniLibria"
      }
    }
  }

  public var id: Site { site }
  public let site: Site
  public let url: URL

  public init(site: Site, url: URL) {
    self.site = site
    self.url = url
  }
}

/// How many awards and nominations a title has, as Wikidata counts its statements.
public struct AwardCounts: Sendable, Hashable {
  public let wins: Int
  public let nominations: Int

  public init(wins: Int, nominations: Int) {
    self.wins = wins
    self.nominations = nominations
  }
}

/// Douban's side of a title, numbers only: how its votes fall over five stars, what its
/// users did with it, and where it ranks in its genres ("better than 99% of crime films").
public struct DoubanStats: Sendable, Hashable {
  public struct Rank: Sendable, Hashable {
    /// English slug: `crime`, `drama`, `sci-fi`…
    public let genre: String
    /// 0…1.
    public let betterThan: Double

    public init(genre: String, betterThan: Double) {
      self.genre = genre
      self.betterThan = betterThan
    }
  }

  /// Shares of 1★…5★, summing to 1; empty when Douban did not say.
  public let shares: [Double]
  public let watched: Int?
  public let wantToWatch: Int?
  public let watching: Int?
  public let ranks: [Rank]
  /// Ranks read "of series" rather than "of films".
  public let isSeries: Bool

  public init(shares: [Double], watched: Int?, wantToWatch: Int?, watching: Int?, ranks: [Rank],
              isSeries: Bool = false) {
    self.shares = shares
    self.watched = watched
    self.wantToWatch = wantToWatch
    self.watching = watching
    self.ranks = ranks
    self.isSeries = isSeries
  }

  public var isEmpty: Bool {
    shares.isEmpty && (watched ?? 0) == 0 && (wantToWatch ?? 0) == 0 && ranks.isEmpty
  }
}

/// How many people did what with a title, as Trakt counts its own users (`/stats`).
public struct AudienceStats: Sendable, Hashable {
  public let watchers: Int
  public let plays: Int
  public let collectors: Int
  public let comments: Int
  public let lists: Int
  public let votes: Int
  public let favorited: Int?
  public let recommended: Int?

  public init(watchers: Int, plays: Int, collectors: Int, comments: Int, lists: Int, votes: Int,
              favorited: Int? = nil, recommended: Int? = nil) {
    self.watchers = watchers
    self.plays = plays
    self.collectors = collectors
    self.comments = comments
    self.lists = lists
    self.votes = votes
    self.favorited = favorited
    self.recommended = recommended
  }
}

/// What a title's reviews praise and fault, summed up by the source (Trakt's
/// `/sentiments`, written in English). Each point is a short phrase.
public struct ReviewInsights: Sendable, Hashable {
  public let good: [String]
  public let bad: [String]
  /// How many comments the summary was drawn from.
  public let commentCount: Int
  public let analyzedAt: Date?

  public init(good: [String], bad: [String], commentCount: Int, analyzedAt: Date? = nil) {
    self.good = good
    self.bad = bad
    self.commentCount = commentCount
    self.analyzedAt = analyzedAt
  }

  public var isEmpty: Bool { good.isEmpty && bad.isEmpty }
}

/// One page of a source's reviews, for the reviews list that pages on (Sasha, 2026-11-30).
public struct ReviewPage: Sendable {
  public let reviews: [Review]
  /// The cursor of the page after this one (a page number or an offset, as the source
  /// counts); nil at the end.
  public let next: Int?
  /// All the source holds, when it says.
  public let total: Int?

  public init(reviews: [Review], next: Int?, total: Int?) {
    self.reviews = reviews
    self.next = next
    self.total = total
  }
}

/// How many reviews a title has, as the source counts them.
///
/// `total` is **not** `reviews.count`: the proxy pages its reviews and we carry the
/// first page only, so the header can say "11" while the rail holds ten cards.
public struct ReviewsSummary: Sendable, Hashable {
  public let total: Int
  public let positive: Int
  public let negative: Int
  public let neutral: Int

  public init(total: Int, positive: Int, negative: Int, neutral: Int) {
    self.total = total
    self.positive = positive
    self.negative = negative
    self.neutral = neutral
  }

  public var isEmpty: Bool { total <= 0 && positive <= 0 && negative <= 0 && neutral <= 0 }

  public func adding(_ other: ReviewsSummary) -> ReviewsSummary {
    ReviewsSummary(total: total + other.total, positive: positive + other.positive,
                   negative: negative + other.negative, neutral: neutral + other.neutral)
  }
}

public struct TrailerRef: Sendable, Hashable {
  public let site: String
  public let key: String
  /// TMDB's video type: Trailer, Teaser, Clip, Featurette, Behind the Scenes, Bloopers,
  /// Opening Credits.
  public let type: String
  public let official: Bool
  public let language: String?
  /// The uploader's title of the video, in its own language.
  public let name: String?
  public let publishedAt: Date?
  /// A stream our player opens as it is (TVOE's HLS) — no YouTube resolve, no hand-off.
  public let streamURL: URL?
  /// The video's own still, where it is not YouTube's.
  public let stillURL: URL?

  public static let tvoeSite = "TVOE"

  public init(site: String, key: String, type: String, official: Bool, language: String?,
              name: String? = nil, publishedAt: Date? = nil,
              streamURL: URL? = nil, stillURL: URL? = nil) {
    self.site = site
    self.key = key
    self.type = type
    self.official = official
    self.language = language
    self.name = name
    self.publishedAt = publishedAt
    self.streamURL = streamURL
    self.stillURL = stillURL
  }

  public var isYouTube: Bool { site.caseInsensitiveCompare("YouTube") == .orderedSame }

  /// The video's page — on iOS a universal link into the YouTube app, on a Mac the browser.
  public var webURL: URL? {
    guard isYouTube else { return nil }
    return URL(string: "https://www.youtube.com/watch?v=\(key)")
  }

  /// The YouTube app's own scheme, for tvOS, where there is no browser to hand a web link to.
  /// The tvOS app selects a video only from the full watch URL under its scheme
  /// (`youtube://www.youtube.com/watch?v=`); `youtube://watch/<id>` opened the app on its
  /// home screen (Plozz `MediaItem+Trailer.swift`, scout finding #81).
  public var appURL: URL? {
    guard isYouTube else { return nil }
    var components = URLComponents()
    components.scheme = "youtube"
    components.host = "www.youtube.com"
    components.path = "/watch"
    components.queryItems = [URLQueryItem(name: "v", value: key)]
    return components.url
  }

  /// YouTube's still for the video. `hqdefault` (480×360) is the one every upload has;
  /// `maxresdefault` 404s for some (measured 2026-11-04: Inception's Russian trailer
  /// RlKr_lO45Nc), which left an empty tile. It is 4:3 with the 16:9 picture letterboxed
  /// inside, so a centre-crop fill onto a 16:9 tile shows exactly the picture.
  public var thumbnailURL: URL? {
    if let stillURL { return stillURL }
    guard isYouTube else { return nil }
    return URL(string: "https://i.ytimg.com/vi/\(key)/hqdefault.jpg")
  }

  /// The title page's videos rail: YouTube only (that is where a press goes), in the app's
  /// language, English and the title's original language — no others (Sasha, 2026-11-04).
  /// Ordered by that language preference, then trailers before teasers before the rest,
  /// official before fan uploads, newest first. Duplicated keys are dropped.
  public static func forTitlePage(_ videos: [TrailerRef],
                                  appLanguage: String,
                                  originalLanguage: String?) -> [TrailerRef] {
    let languages = [appLanguage, "en", originalLanguage].compactMap { $0?.lowercased() }
    func languageRank(_ video: TrailerRef) -> Int? {
      guard let language = video.language?.lowercased() else { return nil }
      return languages.firstIndex(of: language)
    }
    var seen = Set<String>()
    let kept = videos.filter { video in
      video.isYouTube && languageRank(video) != nil && seen.insert(video.key).inserted
    }
    return kept.sorted { lhs, rhs in
      let l = (languageRank(lhs) ?? .max, typeRank(lhs.type), lhs.official ? 0 : 1)
      let r = (languageRank(rhs) ?? .max, typeRank(rhs.type), rhs.official ? 0 : 1)
      if l != r { return l < r }
      return (lhs.publishedAt ?? .distantPast) > (rhs.publishedAt ?? .distantPast)
    }
  }

  private static func typeRank(_ type: String) -> Int {
    let order = ["trailer", "teaser", "clip", "featurette", "behind the scenes",
                 "opening credits", "bloopers"]
    return order.firstIndex(of: type.lowercased()) ?? order.count
  }
}

/// Dev-facing record of one raw HTTP call a source made while building this
/// `TitleMetadata` — what URL, whether it went through our proxy, whether it
/// succeeded, and the raw response body. Powers the debug button on the item
/// page footer; not for end-user display.
public struct SourceDebugEntry: Sendable, Hashable, Identifiable {
  public var id: String { source.rawValue + endpoint + url }
  public let source: MetadataSourceID
  public let endpoint: String
  public let url: String
  public let proxied: Bool
  public let succeeded: Bool
  public let responseBody: String
  /// Wall time of this call, including a cache hit. Nil on entries recorded before timing.
  public let elapsedMilliseconds: Int?

  public init(
    source: MetadataSourceID,
    endpoint: String,
    url: String,
    proxied: Bool,
    succeeded: Bool,
    responseBody: String,
    elapsedMilliseconds: Int? = nil
  ) {
    self.source = source
    self.endpoint = endpoint
    self.url = url
    self.proxied = proxied
    self.succeeded = succeeded
    self.responseBody = responseBody
    self.elapsedMilliseconds = elapsedMilliseconds
  }
}

/// Merged overlay the UI reads. kino.pub remains the base; this only fills gaps.
public struct TitleMetadata: Sendable {
  /// The first known colours of `kinds` in order, each in the order of `languages` and
  /// then any language. Raw `tl,tr,bl,br`.
  public func pictureColors(kinds: [String], languages: [String]) -> String? {
    for kind in kinds {
      guard let byLanguage = pictureColors[kind], !byLanguage.isEmpty else { continue }
      for language in languages {
        if let colors = byLanguage[language] { return colors }
      }
      return byLanguage.keys.sorted().first.flatMap { byLanguage[$0] }
    }
    return nil
  }


  public var cast: [CastMember] = []
  public var crew: [CastMember] = []
  public var artwork: Artwork = Artwork()
  public var schedule: [Int: [EpisodeSchedule]] = [:]
  public var awards: [Award] = []
  public var stills: [StillImage] = []
  public var facts: [Fact] = []
  public var reviews: [Review] = []
  /// The source's own counts for `reviews`, which are a first page, not the whole set.
  public var reviewsSummary: ReviewsSummary?
  /// How many reviews each source holds in all, where it says: the reviews page's section
  /// headers (Sasha, 2026-11-30). Nil-keyed Kinopoisk is `reviewsSummary.total`.
  public var reviewTotals: [MetadataSourceID: Int] = [:]
  /// Must's id for the title and whether it is a series there: its reviews page on by it.
  public var mustID: Int?
  public var mustIsShow = false
  /// Yandex's object id for the title (`ruw…`, `enw…`, `kin…`), for Title IDs.
  public var yandexObjectID: String?
  /// A series' scores per season (season number → one per source), for the Info popup's
  /// «Сезон» tab: Must's viewers so far (worker `rating.seasons`, Sasha 2026-12-01).
  public var seasonRatings: [Int: [ExternalRating]] = [:]
  /// IMDb rates no season: its episodes' average weighted by votes, with the votes summed,
  /// season number → score (worker card's imdb_value/imdb_votes). Apart from `seasonSummaries`,
  /// which may be another source's rows.
  public var seasonIMDb: [Int: SeasonIMDb] = [:]
  public var nextEpisode: EpisodeRef?
  public var lastEpisode: EpisodeRef?
  public var status: String?
  public var inProduction: Bool?
  /// TMDB's kind of series: «Miniseries» is one story told once, never a «1 сезон».
  public var seriesType: String?
  /// TV: every season incl. specials (season 0), with counts and air dates.
  public var seasonSummaries: [SeasonSummary] = []
  /// Seasons TVmaze lists that have not aired an episode yet — announced, often with no
  /// date and no episodes (South Park 30, Sasha 2026-12-07). Apart from `seasonSummaries`,
  /// which counts and labels read: an announcement is not a season to count.
  public var announcedSeasons: [SeasonSummary] = []
  /// When TMDB is flat (`number_of_seasons == 1`) but an episode group (Production
  /// «Seasons») carries the real seasons — schedules remapped to group order / index
  /// within the group so kino.pub S1…Sn align and absolute eps (24→54) do not leak
  /// under the wrong tab (Ice Wall / Apothecary).
  public var usesEpisodeGroupSeasons: Bool = false
  /// Remapped schedules keyed by display season number (group order). Empty when unused.
  public var episodeGroupSchedule: [Int: [EpisodeSchedule]] = [:]
  /// TV totals as the source reports them (specials not included).
  public var numberOfSeasons: Int?
  public var numberOfEpisodes: Int?
  /// TV air span; the movie world premiere sits in `releaseDate` instead.
  public var firstAirDate: Date?
  public var lastAirDate: Date?
  /// Movie-only: the world premiere date the source knows.
  public var releaseDate: Date?
  public var ageRating: String?
  /// The source's own description of the title. kino.pub's plot outranks it
  /// (`MediaPrecedence`); it is what a title kino.pub never described falls back to.
  public var overview: String?
  /// Already in our vocabulary — the source mapped its own ids (`GenreVocabulary.tmdb`).
  public var genres: [Genre] = []
  /// TMDB's overview in English, else in the title's original language, when it has none in
  /// the app's: a title nobody described in Russian still has its synopsis (Sasha, 2026-11-30).
  public var overviewEnglish: String?
  /// Minutes: a film's, or a series' usual episode (TMDB).
  public var runtime: Int?
  /// Where it was made, ISO 3166-1 codes, the first the main one (TMDB).
  public var productionCountries: [String] = []
  public var keywords: [String] = []
  public var trailers: [TrailerRef] = []
  /// ISO 639-1 of the original production, when the source says.
  public var originalLanguage: String?
  /// TMDB's names: in the app's language (its original name where nobody translated it),
  /// and the original — what a title kino.pub does not have shows under its logo.
  public var localizedName: String?
  public var originalName: String?
  /// ISO 639-1 of every language spoken in it, the original among them (TMDB
  /// `spoken_languages`): Midnight Girls is Tagalog, with Japanese and English.
  public var spokenLanguages: [String] = []
  public var tagline: String?
  public var homepage: URL?
  /// Movie-only; both nil for series (TMDB doesn't report box office for TV).
  public var budget: Int?
  public var revenue: Int?
  /// US domestic box office in dollars, as OMDb reports it. Films only.
  public var boxOfficeUSD: Int?
  /// OMDb's one line about awards: "Won 4 Oscars. 157 wins & 220 nominations total".
  /// English, as OMDb writes it.
  public var awardsSummary: String?
  public var productionCompanies: [ProductionCompany] = []
  /// Who made it, TMDB `production_companies`, for series too: `productionCompanies` holds a
  /// series' networks (Comedy Central), this its studios (South Park Studios, MTV…).
  public var studios: [ProductionCompany] = []
  /// The certificate in the title's own country (TV-MA, R, 15…), TMDB `content_ratings` /
  /// `release_dates`, beside `ageRating` that prefers the Russian one.
  public var originalAgeRating: String?
  /// ISO 3166-1 of `originalAgeRating`.
  public var originalAgeRatingCountry: String?
  /// Profile names on social sites, TMDB `external_ids` (`southpark`, `SouthPark`).
  public var facebookID: String?
  public var instagramID: String?
  public var twitterID: String?
  public var tmdbId: Int?
  /// The IMDb id (`tt…`) linked in the worker, where the kino.pub item has none.
  public var linkedIMDb: String?
  /// The IMDb id TMDB lists for the title (`external_ids`). What a title kino.pub does not
  /// have is asked by afterwards, for the sources keyed by IMDb (`ExternalTitle`).
  public var tmdbIMDb: String?
  /// Kinopoisk film id the title card carried, when the page still needs the proxy
  /// and the kino.pub item did not have one.
  public var kinopoiskID: Int?
  /// Every id our worker's title holds (`/v1/title` `ids`: kinopoisk, letterboxd, metacritic,
  /// must…), hand-set ones included: «Перейти в» links them all (Sasha 2026-12-06).
  public var catalogIDs: [String: String] = [:]
  /// TMDB's own audience score (0…10) and its vote count. A third rating source
  /// beside kino.pub's IMDb and Kinopoisk numbers — **not** folded into the aggregate
  /// `Rating`, which stays the two sources it has always weighed.
  public var tmdbRating: Double?
  public var tmdbVotes: Int?
  /// Trakt, Rotten Tomatoes, Metacritic, Letterboxd, MyAnimeList — one per kind.
  public var externalRatings: [ExternalRating] = []
  /// The title's page on Trakt, when Trakt knows it.
  public var traktURL: URL?
  /// Trakt's own id and slug for the title (its summary's `ids`), shown in Title IDs.
  public var traktID: Int?
  public var traktSlug: String?
  /// How Trakt's votes fall, score 1…10 → votes.
  public var traktDistribution: [Int: Int] = [:]
  /// How IMDb's votes fall, 1★…10★ (IMDb GraphQL through our worker). Empty when unknown.
  public var imdbDistribution: [Int] = []
  public var audienceStats: AudienceStats?
  public var reviewInsights: ReviewInsights?
  public var doubanStats: DoubanStats?
  /// Wikidata: the item, the title's pages elsewhere, worldwide box office, award counts.
  public var wikidataID: String?
  public var externalLinks: [ExternalLink] = []
  public var boxOfficeWorldwideUSD: Int?
  public var awardCounts: AwardCounts?
  public var myShowsStats: MyShowsStats?
  /// The anime's release on AniLibria (Russian dub, free), when the worker found it by MAL id.
  public var aniLibriaRelease: AniLibriaRelease?
  /// MyShows' own id for the title (`myshows.me/view/{id}` for a series, `/movie/{id}`
  /// for a film): episode scores and comments, film comments are asked by it.
  public var myShowsID: Int?
  public var myShowsIsMovie: Bool = false
  /// soap4.me's series id (`sid`): its episode scores are asked by it.
  public var soap4meID: Int?
  /// TVmaze's show with every episode's air time (`TVmazeSource`), laid over the schedule
  /// by `MetadataService`.
  public var tvmaze: TVmazeShow?
  /// Official MyAnimeList anime id and list-status / rank side-channel.
  public var malID: Int?
  public var myAnimeListStats: MyAnimeListStats?
  /// Plex's id for the title (24 hex characters) and Common Sense Media through Plex.
  public var plexID: String?
  /// Plex's slug (`watch.plex.tv/{show|movie}/{slug}`), from Trakt's ids.
  public var plexSlug: String?
  public var commonSense: CommonSenseMedia?
  /// IMDb's Parents Guide and age certificates, through our worker.
  public var parentsGuide: ParentsGuide?
  /// Does the Dog Die?'s topics, through our worker.
  public var contentWarnings: ContentWarnings?
  /// Budget and grosses through our worker (IMDb / Box Office Mojo / Kinopoisk). Read
  /// `resolvedBoxOffice`, which fills it from TMDB, OMDb and Wikidata.
  public var boxOffice: BoxOffice?
  /// IMDb's score and vote count as Trakt last read them. Fresher than kino.pub's own
  /// copy when it has more votes (Sasha, 2026-11-09).
  public var relayedIMDbRating: Double?
  public var relayedIMDbVotes: Int?
  /// Kinopoisk's own score and vote count as Kinopoisk shows them now (worker
  /// `/v1/ratings/kinopoisk`). Beats kino.pub's copy when it has more votes (Sasha, 2026-11-29).
  public var relayedKinopoiskRating: Double?
  public var relayedKinopoiskVotes: Int?
  /// A scene after (or during) the credits, as Trakt's users mark it.
  public var hasAfterCreditsScene: Bool?
  public var hasDuringCreditsScene: Bool?
  public var attribution: Set<MetadataSourceID> = []
  /// The language this source's text was asked in — TMDB's `MetadataConfiguration.language`.
  /// Nil where the source did not say; on a merged overlay, the first source's.
  public var language: String?
  /// Language of the logo this overlay chose (`ru`, `en`), when the file itself said.
  /// The hero's second line reads it the way it reads the worker image route's stamp.
  public var titleLogoLanguage: String?
  /// The four quadrant colours of the title's pictures as the worker last measured them
  /// (`colors` on `/v2/title`): kind (`backdrop`, `poster`, `cover`) → language (`ru`,
  /// `en`, `und`) → `tl,tr,bl,br`. Lets the page paint its colour background before any
  /// picture is fetched (Sasha, 2026-12-04).
  public var pictureColors: [String: [String: String]] = [:]
  /// What a source states about the title **in our model** — Kinopoisk's details.
  /// Concatenated by `merge`, never gap-filled: each stays its own source's statement, so
  /// nothing it said is lost to whichever source answered first.
  public var fragments: [MediaFragment] = []
  /// Each source's own answer, before the gap-filling merge, keyed by source. Filled by
  /// `MetadataService`, so the media model can read TMDB's facts as TMDB's.
  ///
  /// TODO(decision): the gap-filled fields above are what the detail page reads today
  /// (cast, artwork, awards…). Once those surfaces read the media model, the overlay can
  /// stop gap-filling and become `parts` alone.
  public var parts: [MetadataSourceID: TitleMetadata] = [:]
  /// Every raw HTTP call any source made for this title, across the whole merge —
  /// concatenated, not "fill gap" like the other fields. Dev/debug only.
  public var debugLog: [SourceDebugEntry] = []

  public init() {}

  public var titleLogoURL: URL? { artwork.titleLogo }
  public var backdropURL: URL? { artwork.backdrop }

  public mutating func merge(_ other: TitleMetadata) {
    if cast.isEmpty { cast = other.cast }
    else { cast = Self.mergeCast(base: cast, overlay: other.cast) }
    if crew.isEmpty { crew = other.crew }
    else { crew = Self.mergeCast(base: crew, overlay: other.crew, crew: true) }
    if artwork.titleLogo == nil { artwork.titleLogo = other.artwork.titleLogo }
    if artwork.poster == nil { artwork.poster = other.artwork.poster }
    if artwork.backdrop == nil { artwork.backdrop = other.artwork.backdrop }
    for (season, episodes) in other.schedule {
      if schedule[season] == nil { schedule[season] = episodes }
    }
    // The longer list: the worker's copy (with marks) and the viewer's own Kinopoisk key
    // read the same Kinopoisk list.
    if other.awards.count > awards.count { awards = other.awards }
    if stills.isEmpty { stills = other.stills }
    if facts.isEmpty { facts = other.facts }
    mergeReviews(other)
    if nextEpisode == nil { nextEpisode = other.nextEpisode }
    if lastEpisode == nil { lastEpisode = other.lastEpisode }
    if status == nil { status = other.status }
    if inProduction == nil { inProduction = other.inProduction }
    if seriesType == nil { seriesType = other.seriesType }
    if seasonSummaries.isEmpty { seasonSummaries = other.seasonSummaries }
    if announcedSeasons.isEmpty { announcedSeasons = other.announcedSeasons }
    if !usesEpisodeGroupSeasons, other.usesEpisodeGroupSeasons {
      usesEpisodeGroupSeasons = true
      episodeGroupSchedule = other.episodeGroupSchedule
      if !other.seasonSummaries.isEmpty { seasonSummaries = other.seasonSummaries }
    } else if episodeGroupSchedule.isEmpty, !other.episodeGroupSchedule.isEmpty {
      episodeGroupSchedule = other.episodeGroupSchedule
    }
    // TMDB's season average fills the same season when another source's rows were kept.
    for index in seasonSummaries.indices where seasonSummaries[index].voteAverage == nil {
      seasonSummaries[index].voteAverage = other.seasonSummaries
        .first { $0.seasonNumber == seasonSummaries[index].seasonNumber }?.voteAverage
    }
    seasonIMDb.merge(other.seasonIMDb) { held, _ in held }
    if numberOfSeasons == nil { numberOfSeasons = other.numberOfSeasons }
    if numberOfEpisodes == nil { numberOfEpisodes = other.numberOfEpisodes }
    if firstAirDate == nil { firstAirDate = other.firstAirDate }
    if lastAirDate == nil { lastAirDate = other.lastAirDate }
    if releaseDate == nil { releaseDate = other.releaseDate }
    if ageRating == nil { ageRating = other.ageRating }
    if overview == nil { overview = other.overview }
    if overviewEnglish == nil { overviewEnglish = other.overviewEnglish }
    if runtime == nil { runtime = other.runtime }
    if productionCountries.isEmpty { productionCountries = other.productionCountries }
    if genres.isEmpty { genres = other.genres }
    if keywords.isEmpty { keywords = other.keywords }
    if trailers.isEmpty { trailers = other.trailers }
    if originalLanguage == nil { originalLanguage = other.originalLanguage }
    if localizedName == nil { localizedName = other.localizedName }
    if originalName == nil { originalName = other.originalName }
    if spokenLanguages.isEmpty { spokenLanguages = other.spokenLanguages }
    if tagline == nil { tagline = other.tagline }
    if homepage == nil { homepage = other.homepage }
    if budget == nil { budget = other.budget }
    if revenue == nil { revenue = other.revenue }
    if boxOfficeUSD == nil { boxOfficeUSD = other.boxOfficeUSD }
    if awardsSummary == nil { awardsSummary = other.awardsSummary }
    if productionCompanies.isEmpty { productionCompanies = other.productionCompanies }
    if studios.isEmpty { studios = other.studios }
    if originalAgeRating == nil {
      originalAgeRating = other.originalAgeRating
      originalAgeRatingCountry = other.originalAgeRatingCountry
    }
    if facebookID == nil { facebookID = other.facebookID }
    if instagramID == nil { instagramID = other.instagramID }
    if twitterID == nil { twitterID = other.twitterID }
    if tmdbId == nil { tmdbId = other.tmdbId }
    if linkedIMDb == nil { linkedIMDb = other.linkedIMDb }
    if tmdbIMDb == nil { tmdbIMDb = other.tmdbIMDb }
    if kinopoiskID == nil { kinopoiskID = other.kinopoiskID }
    if catalogIDs.isEmpty { catalogIDs = other.catalogIDs }
    if tmdbRating == nil { tmdbRating = other.tmdbRating }
    if tmdbVotes == nil { tmdbVotes = other.tmdbVotes }
    for rating in other.externalRatings {
      mergeExternalRating(rating)
    }
    if traktURL == nil { traktURL = other.traktURL }
    if traktID == nil { traktID = other.traktID }
    if traktSlug == nil { traktSlug = other.traktSlug }
    if traktDistribution.isEmpty { traktDistribution = other.traktDistribution }
    if imdbDistribution.isEmpty { imdbDistribution = other.imdbDistribution }
    if audienceStats == nil { audienceStats = other.audienceStats }
    if reviewInsights == nil { reviewInsights = other.reviewInsights }
    if doubanStats == nil { doubanStats = other.doubanStats }
    if wikidataID == nil { wikidataID = other.wikidataID }
    for link in other.externalLinks where !externalLinks.contains(where: { $0.site == link.site }) {
      externalLinks.append(link)
    }
    if boxOfficeWorldwideUSD == nil { boxOfficeWorldwideUSD = other.boxOfficeWorldwideUSD }
    if awardCounts == nil { awardCounts = other.awardCounts }
    if myShowsStats == nil { myShowsStats = other.myShowsStats }
    reviewTotals.merge(other.reviewTotals) { held, _ in held }
    for (season, ratings) in other.seasonRatings {
      var held = seasonRatings[season] ?? []
      for rating in ratings where !held.contains(where: { $0.kind == rating.kind }) { held.append(rating) }
      seasonRatings[season] = held
    }
    if yandexObjectID == nil { yandexObjectID = other.yandexObjectID }
    if mustID == nil, let id = other.mustID {
      mustID = id
      mustIsShow = other.mustIsShow
    }
    if aniLibriaRelease == nil { aniLibriaRelease = other.aniLibriaRelease }
    if myShowsID == nil, let id = other.myShowsID {
      myShowsID = id
      myShowsIsMovie = other.myShowsIsMovie
    }
    if soap4meID == nil { soap4meID = other.soap4meID }
    if tvmaze == nil { tvmaze = other.tvmaze }
    if malID == nil { malID = other.malID }
    if myAnimeListStats == nil { myAnimeListStats = other.myAnimeListStats }
    if plexID == nil { plexID = other.plexID }
    if plexSlug == nil { plexSlug = other.plexSlug }
    if let incoming = other.commonSense { commonSense = incoming.richer(than: commonSense) }
    if parentsGuide == nil { parentsGuide = other.parentsGuide }
    if contentWarnings == nil { contentWarnings = other.contentWarnings }
    if boxOffice == nil { boxOffice = other.boxOffice }
    // Trakt and OMDb both relay IMDb; the copy with more votes is the fresher one.
    if let votes = other.relayedIMDbVotes, other.relayedIMDbRating != nil, votes > (relayedIMDbVotes ?? 0) {
      relayedIMDbRating = other.relayedIMDbRating
      relayedIMDbVotes = votes
    }
    if let rating = other.relayedKinopoiskRating,
       (other.relayedKinopoiskVotes ?? 0) >= (relayedKinopoiskVotes ?? 0) || relayedKinopoiskRating == nil {
      relayedKinopoiskRating = rating
      relayedKinopoiskVotes = other.relayedKinopoiskVotes
    } else if relayedKinopoiskRating == nil, other.relayedKinopoiskRating == nil,
              let votes = other.relayedKinopoiskVotes, votes > (relayedKinopoiskVotes ?? 0) {
      // Kinopoisk's votes without a score yet: the larger count, never over a score.
      relayedKinopoiskVotes = votes
    }
    if hasAfterCreditsScene == nil { hasAfterCreditsScene = other.hasAfterCreditsScene }
    if hasDuringCreditsScene == nil { hasDuringCreditsScene = other.hasDuringCreditsScene }
    attribution.formUnion(other.attribution)
    if language == nil { language = other.language }
    if titleLogoLanguage == nil { titleLogoLanguage = other.titleLogoLanguage }
    pictureColors.merge(other.pictureColors) { mine, _ in mine }
    fragments.append(contentsOf: other.fragments)
    parts.merge(other.parts) { mine, _ in mine }
    debugLog.append(contentsOf: other.debugLog)
  }

  /// First score of each kind wins, except MyAnimeList: the copy with more votes is
  /// fresher (official API vs Trakt-relayed).
  private mutating func mergeExternalRating(_ rating: ExternalRating) {
    if let index = externalRatings.firstIndex(where: { $0.kind == rating.kind }) {
      // A score over a scoreless copy (Metacritic's «tbd» from the worker, its Metascore from
      // Trakt or OMDb): the score wins, the page link stays if the scored copy has none.
      if rating.kind == .metacritic, externalRatings[index].value <= 0, rating.value > 0 {
        let pending = externalRatings[index]
        var scored = ExternalRating(kind: rating.kind, value: rating.value, votes: rating.votes ?? pending.votes,
                                    state: rating.state, url: rating.url ?? pending.url,
                                    tones: rating.tones ?? pending.tones)
        scored.distribution = rating.distribution
        scored.consensus = rating.consensus
        scored.reviews = rating.reviews
        externalRatings[index] = scored
        return
      }
      if rating.kind == .myAnimeList,
         (rating.votes ?? 0) > (externalRatings[index].votes ?? 0) {
        externalRatings[index] = rating
      }
      // The kept copy takes what only the later one carries (AniList's bars come from the
      // device read, its score may come from the worker first).
      if externalRatings[index].distribution == nil { externalRatings[index].distribution = rating.distribution }
      if externalRatings[index].consensus == nil { externalRatings[index].consensus = rating.consensus }
      if externalRatings[index].reviews == nil { externalRatings[index].reviews = rating.reviews }
      return
    }
    externalRatings.append(rating)
  }

  /// Kinopoisk's reviews gap-fill each other (keyed API and proxy carry the same ones);
  /// Trakt's, MyShows' and Must's are other people's words, so they follow Kinopoisk's instead
  /// of being dropped, each source once, and the counts take them in.
  private mutating func mergeReviews(_ other: TitleMetadata) {
    let isOwn: (Review) -> Bool = { review in
      guard let source = review.source else { return true }
      return !Self.appendedReviewSources.contains(source)
    }
    let incomingOther = other.reviews.filter(isOwn)
    let held = reviews.filter { !isOwn($0) }
    if !reviews.contains(where: isOwn), !incomingOther.isEmpty {
      reviews.insert(contentsOf: incomingOther, at: 0)
      // The summary so far was the appended sources' alone; Kinopoisk's own counts
      // replace it, and the comments already held are added back.
      if let summary = other.reviewsSummary {
        reviewsSummary = held.isEmpty ? summary : summary.adding(Self.summary(of: held))
      }
    } else if reviewsSummary == nil, held.isEmpty {
      reviewsSummary = other.reviewsSummary
    }
    for source in Self.appendedReviewSources {
      let incoming = other.reviews.filter { $0.source == source }
      guard !incoming.isEmpty, !reviews.contains(where: { $0.source == source }) else { continue }
      reviews.append(contentsOf: incoming)
      if let summary = reviewsSummary {
        reviewsSummary = summary.adding(Self.summary(of: incoming))
      }
    }
  }

  /// Comment sources that follow the reviews instead of filling them, in this order.
  static let appendedReviewSources: [MetadataSourceID] = [.trakt, .myShows, .must, .yandex, .soap4me, .okko]

  private static func summary(of reviews: [Review]) -> ReviewsSummary {
    let tones = reviews.map { $0.sentiment?.uppercased() }
    let positive = tones.filter { $0 == "POSITIVE" }.count
    let negative = tones.filter { $0 == "NEGATIVE" }.count
    return ReviewsSummary(total: reviews.count, positive: positive, negative: negative,
                          neutral: reviews.count - positive - negative)
  }

  /// Prefer existing name order; fill character / ids / episode counts from the overlay.
  ///
  /// Name match mirrors `enrich`: exact `normalize` → `soundKey` → closed-pool
  /// `PersonNameMatch`, so «Селена Ли» can take Selena Li's TMDB face. Photos use
  /// `PersonPhoto.picking`: a strong Kinopoisk headshot wins; a missing or clearly
  /// tiny Kinopoisk file (`iphone120_…`, ≤200px) yields to TMDB.
  ///
  /// Who is compared at all (`matchLevels`, Sasha 2026-11-29): principal actors and
  /// directors by name, fuzzy included; other actors by exact name or sound key only;
  /// the rest of the crew not at all — kino.pub lists only actors and directors, so
  /// there is nothing to match them to. Every name against every name took Elsbeth's
  /// 553-person cast a minute.
  public static func mergeCast(base: [CastMember], overlay: [CastMember],
                               crew: Bool = false) -> [CastMember] {
    guard !overlay.isEmpty else { return base }
    let baseLevels = matchLevels(of: base, crew: crew)
    let poolLevels = matchLevels(of: overlay, crew: crew)
    let poolHasFuzzy = poolLevels.contains(.fuzzy)
    var byName: [String: Int] = [:]
    var bySound: [String: Int] = [:]
    var spellingsByIndex: [[PersonNameMatch.Prepared]] = Array(repeating: [], count: overlay.count)
    for (index, member) in overlay.enumerated() where poolLevels[index] != .none {
      for spelling in [member.name, member.localizedName].compactMap({ $0 }) {
        if byName[normalize(spelling)] == nil { byName[normalize(spelling)] = index }
        let sound = soundKey(spelling)
        if !sound.isEmpty, bySound[sound] == nil { bySound[sound] = index }
        spellingsByIndex[index].append(PersonNameMatch.Prepared(spelling))
      }
    }
    var taken = Set<Int>()
    func lookup(_ member: CastMember, fuzzy: Bool) -> CastMember? {
      let queries = [member.name, member.localizedName].compactMap { $0 }
      for query in queries {
        let exact = [byName[normalize(query)], bySound[soundKey(query)]].compactMap { $0 }
        if let index = exact.first(where: { !taken.contains($0) }) {
          taken.insert(index)
          return overlay[index]
        }
      }
      guard fuzzy, poolHasFuzzy else { return nil }
      let prepared = queries.map(PersonNameMatch.Prepared.init)
      let scores = spellingsByIndex.enumerated().map { index, spellings in
        guard poolLevels[index] == .fuzzy else { return 0.0 }
        return prepared.flatMap { query in spellings.map { PersonNameMatch.score(query, $0, floor: PersonNameMatch.decisiveFloor) } }.max() ?? 0
      }
      guard let hit = PersonNameMatch.pickBest(scores: scores, excluding: taken) else { return nil }
      taken.insert(hit.index)
      return overlay[hit.index]
    }
    return base.enumerated().map { position, member in
      let level = baseLevels[position]
      guard level != .none, let hit = lookup(member, fuzzy: level == .fuzzy) else { return member }
      var merged = member
      if merged.character == nil || merged.character?.isEmpty == true {
        merged.character = hit.character
      }
      merged.photo = PersonPhoto.picking(existing: merged.photo, candidate: hit.photo)
      if merged.tmdbPersonId == nil { merged.tmdbPersonId = hit.tmdbPersonId }
      if merged.episodeCount == nil { merged.episodeCount = hit.episodeCount }
      if merged.localizedName == nil { merged.localizedName = hit.localizedName }
      return merged
    }
  }

  enum CastMatchLevel { case none, exact, fuzzy }

  /// How many billed names count as principal in a list without episode counts.
  static let principalBilling = 12

  /// How far each person in one source's list is compared in `mergeCast`. Actors:
  /// principal ones (`principalIndices`) fuzzy, the rest by exact name / sound key.
  /// Crew: directors fuzzy, everyone else not at all.
  static func matchLevels(of list: [CastMember], crew: Bool) -> [CastMatchLevel] {
    if crew { return list.map { isDirector($0) ? .fuzzy : .none } }
    let principal = principalIndices(of: list)
    return list.indices.map { principal.contains($0) ? .fuzzy : .exact }
  }

  /// A director's credit: TMDB's Directing department without its assistants, unit and
  /// script staff; the worker card's director section maps to Directing too.
  public static func isDirector(_ member: CastMember) -> Bool {
    guard member.department == "Directing" else { return false }
    guard let job = member.character?.lowercased(), !job.isEmpty else { return true }
    return job.contains("director") && !job.contains("assistant") && !job.contains("unit")
  }

  /// Positions of the principal actors in one source's cast — the «В главных ролях» rule of
  /// the app's `CastRanking`. A series: anyone in at least a fifth of the most-seen
  /// person's episodes (never fewer than two once anyone has more than one); a name with
  /// no count counts by its place in the list. A film, or a list without counts: billing
  /// under `principalBilling`, else the first `principalBilling` names.
  static func principalIndices(of cast: [CastMember]) -> Set<Int> {
    let most = cast.compactMap(\.episodeCount).max() ?? 0
    let floor = most > 1 ? max(2, Int((Double(most) * 0.2).rounded(.up))) : 1
    let hasOrder = cast.contains { $0.order != nil }
    var picked = Set<Int>()
    for (index, member) in cast.enumerated() {
      let principal: Bool
      if most > 0, let count = member.episodeCount {
        principal = count >= floor
      } else if most == 0, hasOrder, let order = member.order {
        principal = order < principalBilling
      } else {
        principal = index < principalBilling
      }
      if principal { picked.insert(index) }
    }
    return picked
  }

  /// Enrich kino.pub name list with TMDB cast/crew data, keeping kino.pub order.
  ///
  /// Lookup order for each credit: exact `normalize` → `soundKey` → closed-pool
  /// `PersonNameMatch` (Levenshtein + token prefix + bigrams after rough latinize).
  /// That last step is what links «Рей Николсон» ↔ «Реймонд Николсон» and EN↔RU
  /// pairs like Lola Bond ↔ Лола Бонд inside one title's cast (~20). Each metadata
  /// person answers one kino.pub name at most. Alias dictionaries are a later stage.
  public static func enrich(
    names: [String],
    roleDepartment: String?,
    from metadata: TitleMetadata
  ) -> [CastMember] {
    // Actors among the cast, directors among the crew; the rest of the crew is never
    // compared. The names are kino.pub's own list — its main cast — so the whole cast
    // stays in the pool: a listed actor with few TMDB episodes must still find a face.
    let pool = metadata.cast + metadata.crew
    let wantsCast = roleDepartment != "Directing"
    let wantsDirectors = roleDepartment != "Acting"
    let usable: [Bool] = metadata.cast.map { _ in wantsCast }
      + metadata.crew.map { wantsDirectors && isDirector($0) }
    var byName: [String: Int] = [:]
    var bySound: [String: Int] = [:]
    var spellingsByIndex: [[PersonNameMatch.Prepared]] = Array(repeating: [], count: pool.count)
    for (index, member) in pool.enumerated() where usable[index] {
      for spelling in [member.name, member.localizedName].compactMap({ $0 }) {
        if byName[normalize(spelling)] == nil { byName[normalize(spelling)] = index }
        let sound = soundKey(spelling)
        if !sound.isEmpty, bySound[sound] == nil { bySound[sound] = index }
        spellingsByIndex[index].append(PersonNameMatch.Prepared(spelling))
      }
    }
    var taken = Set<Int>()
    func lookup(_ name: String) -> CastMember? {
      let exact = [byName[normalize(name)], bySound[soundKey(name)]].compactMap { $0 }
      if let index = exact.first(where: { !taken.contains($0) }) {
        taken.insert(index)
        return pool[index]
      }
      // Closed-pool fuzzy: unused winner, margin vs the whole pool (incl. taken).
      let query = PersonNameMatch.Prepared(name)
      let scores = spellingsByIndex.enumerated().map { index, spellings in
        guard usable[index] else { return 0.0 }
        return spellings.map { PersonNameMatch.score(query, $0, floor: PersonNameMatch.decisiveFloor) }.max() ?? 0
      }
      guard let hit = PersonNameMatch.pickBest(scores: scores, excluding: taken) else { return nil }
      taken.insert(hit.index)
      return pool[hit.index]
    }
    return names.map { name in
      if let hit = lookup(name) {
        return CastMember(
          name: name,
          localizedName: hit.localizedName,
          character: hit.character,
          photo: bestPhoto(for: hit, in: pool, spellings: spellingsByIndex),
          department: roleDepartment ?? hit.department,
          tmdbPersonId: hit.tmdbPersonId,
          episodeCount: hit.episodeCount,
          order: hit.order,
          gender: hit.gender
        )
      }
      return CastMember(name: name, department: roleDepartment)
    }
  }

  /// Face for a matched credit: the hit's own URL, upgraded from another pool row
  /// with the same TMDB id or a closed-pool name match when the hit is missing or
  /// a tiny Kinopoisk file. Rows `enrich` does not compare have no spellings, so they
  /// never lend a face by name.
  private static func bestPhoto(for hit: CastMember, in pool: [CastMember],
                                spellings: [[PersonNameMatch.Prepared]]) -> URL? {
    var best = hit.photo
    guard PersonPhoto.needsUpgrade(best) else { return best }
    if let id = hit.tmdbPersonId {
      for member in pool where member.tmdbPersonId == id {
        best = PersonPhoto.picking(existing: best, candidate: member.photo)
        if !PersonPhoto.needsUpgrade(best) { return best }
      }
    }
    let hitSpellings = [hit.name, hit.localizedName].compactMap { $0 }.map(PersonNameMatch.Prepared.init)
    var ranked: [(score: Double, photo: URL)] = []
    for (index, member) in pool.enumerated() {
      guard let photo = member.photo, !PersonPhoto.needsUpgrade(photo) else { continue }
      let other = spellings[index]
      let score = hitSpellings.flatMap { query in other.map { PersonNameMatch.score(query, $0, floor: PersonNameMatch.decisiveFloor) } }
        .max() ?? 0
      if score >= PersonNameMatch.acceptScore {
        ranked.append((score, photo))
      }
    }
    ranked.sort { $0.score > $1.score }
    guard let top = ranked.first else { return best }
    let second = ranked.dropFirst().first?.score ?? 0
    guard top.score - second >= PersonNameMatch.acceptMargin else { return best }
    return PersonPhoto.picking(existing: best, candidate: top.photo)
  }

  /// The same name in another transliteration, as one key: letters only, `ё` as `е`, soft and
  /// hard signs gone, voiced consonants folded into their voiceless pairs and `дж`/`чж`/`чх`
  /// into `ч`. Latin names only lose case, diacritics and punctuation.
  public static func soundKey(_ name: String) -> String {
    var key = normalize(name).filter(\.isLetter)
    for (from, to) in [("дж", "ч"), ("чж", "ч"), ("чх", "ч"), ("тч", "ч")] {
      key = key.replacingOccurrences(of: from, with: to)
    }
    let fold: [Character: Character] = ["ё": "е", "э": "е", "д": "т", "г": "к", "б": "п",
                                        "з": "с", "ж": "ш", "в": "ф", "й": "и"]
    return String(key.compactMap { char -> Character? in
      if char == "ь" || char == "ъ" { return nil }
      return fold[char] ?? char
    })
  }

  public static func normalize(_ name: String) -> String {
    name.folding(options: .diacriticInsensitive, locale: .current)
      .lowercased()
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// AniLibria's release of an anime: its page, and how far the dub has got.
public struct AniLibriaRelease: Sendable, Hashable {
  public let id: Int
  public let alias: String
  public let url: URL
  public let episodes: Int?
  public let isOngoing: Bool

  public init(id: Int, alias: String, url: URL, episodes: Int?, isOngoing: Bool) {
    self.id = id
    self.alias = alias
    self.url = url
    self.episodes = episodes
    self.isOngoing = isOngoing
  }
}
