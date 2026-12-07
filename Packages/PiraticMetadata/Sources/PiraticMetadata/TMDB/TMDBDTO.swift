import Foundation

enum TMDBMediaType: String, Codable, Sendable {
  case movie
  case tv
}

// MARK: - Find

struct TMDBFindResponse: Codable, Sendable {
  let movieResults: [TMDBFindResult]
  let tvResults: [TMDBFindResult]

  enum CodingKeys: String, CodingKey {
    case movieResults = "movie_results"
    case tvResults = "tv_results"
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    movieResults = (try? c.decode([TMDBFindResult].self, forKey: .movieResults)) ?? []
    tvResults = (try? c.decode([TMDBFindResult].self, forKey: .tvResults)) ?? []
  }

  func match(preferSeries: Bool) -> (id: Int, type: TMDBMediaType)? {
    if preferSeries, let tv = tvResults.first {
      return (tv.id, .tv)
    }
    if let movie = movieResults.first {
      return (movie.id, .movie)
    }
    if let tv = tvResults.first {
      return (tv.id, .tv)
    }
    return nil
  }
}

struct TMDBFindResult: Codable, Sendable {
  let id: Int
}

// MARK: - Details (movie / tv with append_to_response)

struct TMDBTitleDetails: Codable, Sendable {
  let id: Int
  /// The name in the asked language (a film's `title`, a series' `name`), and the original.
  let title: String?
  let name: String?
  let originalTitle: String?
  let originalName: String?
  let overview: String?
  let tagline: String?
  let homepage: String?
  let status: String?
  let inProduction: Bool?
  /// TV-only: «Scripted», «Miniseries», «Documentary», «Reality»…
  let type: String?
  let genres: [TMDBNamed]?
  /// Movie-only.
  let budget: Int?
  let revenue: Int?
  let productionCompanies: [TMDBCompany]?
  /// TV-only — the distribution service (HBO, Netflix...), distinct from who
  /// produced it.
  let networks: [TMDBCompany]?
  let credits: TMDBCredits?
  let aggregateCredits: TMDBCredits?
  let images: TMDBImages?
  let videos: TMDBVideos?
  let keywords: TMDBKeywords?
  let externalIds: TMDBExternalIDs?
  let releaseDates: TMDBReleaseDates?
  let contentRatings: TMDBContentRatings?
  let nextEpisodeToAir: TMDBEpisodeAir?
  let lastEpisodeToAir: TMDBEpisodeAir?
  /// TV-only: every season incl. specials (season 0), with counts and air dates.
  let seasons: [TMDBSeasonRef]?
  let numberOfSeasons: Int?
  let numberOfEpisodes: Int?
  /// TV-only.
  let firstAirDate: String?
  let lastAirDate: String?
  /// Movie-only: the world premiere date TMDB knows.
  let releaseDate: String?
  /// TMDB's own audience score, 0…10, and how many people it is from. A title with a
  /// handful of votes still reports an average, so the count travels with it.
  let voteAverage: Double?
  let voteCount: Int?
  /// ISO 639-1 of the original production («ko», «ja»): the third language the title's
  /// videos are asked in, after the app's and English.
  let originalLanguage: String?
  /// Every language spoken in it, `original_language` among them.
  let spokenLanguages: [TMDBSpokenLanguage]?

  /// TV-only: alternate orderings (Production / Cours / Absolute…). List only — episodes
  /// need `/tv/episode_group/{id}`.
  let episodeGroups: TMDBEpisodeGroups?

  /// Movie-only: minutes.
  let runtime: Int?
  /// TV-only: an episode's usual minutes, most common first (often empty on new shows).
  let episodeRunTime: [Int]?
  /// Where it was made: ISO 3166-1 codes (`production_countries` on both kinds).
  let productionCountries: [TMDBProductionCountry]?
  /// TV-only: the show's own countries, when `production_countries` is empty.
  let originCountry: [String]?
  /// Every translation's text: the English overview of a title nobody wrote one for in the
  /// app's language (`translations`).
  let translations: TMDBTranslations?

  enum CodingKeys: String, CodingKey {
    case id, overview, tagline, homepage, status, genres, budget, revenue, networks, type
    case title, name
    case originalTitle = "original_title"
    case originalName = "original_name"
    case runtime, translations
    case episodeRunTime = "episode_run_time"
    case productionCountries = "production_countries"
    case originCountry = "origin_country"
    case originalLanguage = "original_language"
    case spokenLanguages = "spoken_languages"
    case credits, images, videos, keywords
    case inProduction = "in_production"
    case productionCompanies = "production_companies"
    case aggregateCredits = "aggregate_credits"
    case externalIds = "external_ids"
    case releaseDates = "release_dates"
    case contentRatings = "content_ratings"
    case nextEpisodeToAir = "next_episode_to_air"
    case lastEpisodeToAir = "last_episode_to_air"
    case seasons
    case numberOfSeasons = "number_of_seasons"
    case numberOfEpisodes = "number_of_episodes"
    case firstAirDate = "first_air_date"
    case lastAirDate = "last_air_date"
    case releaseDate = "release_date"
    case voteAverage = "vote_average"
    case voteCount = "vote_count"
    case episodeGroups = "episode_groups"
  }
}

struct TMDBProductionCountry: Codable, Sendable {
  let iso31661: String?

  enum CodingKeys: String, CodingKey {
    case iso31661 = "iso_3166_1"
  }
}

struct TMDBTranslations: Codable, Sendable {
  struct Translation: Codable, Sendable {
    struct Data: Codable, Sendable {
      let overview: String?
    }
    let iso6391: String?
    let iso31661: String?
    let data: Data?

    enum CodingKeys: String, CodingKey {
      case iso6391 = "iso_639_1"
      case iso31661 = "iso_3166_1"
      case data
    }
  }
  let translations: [Translation]?

  /// The overview in `language`, the US one before other countries' copies.
  func overview(language: String) -> String? {
    let rows = (translations ?? []).filter { $0.iso6391 == language }
      .sorted { ($0.iso31661 == "US" ? 0 : 1) < ($1.iso31661 == "US" ? 0 : 1) }
    for row in rows {
      if let text = row.data?.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
        return text
      }
    }
    return nil
  }
}

struct TMDBSpokenLanguage: Codable, Sendable {
  let iso6391: String?

  enum CodingKeys: String, CodingKey {
    case iso6391 = "iso_639_1"
  }
}

// MARK: - Episode groups (TMDB production seasons when flat season=1)

struct TMDBEpisodeGroups: Codable, Sendable {
  let results: [TMDBEpisodeGroupSummary]?
}

struct TMDBEpisodeGroupSummary: Codable, Sendable {
  let id: String
  let name: String?
  let type: Int?
  let groupCount: Int?
  let episodeCount: Int?

  enum CodingKeys: String, CodingKey {
    case id, name, type
    case groupCount = "group_count"
    case episodeCount = "episode_count"
  }
}

struct TMDBEpisodeGroupDetails: Codable, Sendable {
  let id: String
  let name: String?
  let type: Int?
  let groups: [TMDBEpisodeGroupBucket]?
}

struct TMDBEpisodeGroupBucket: Codable, Sendable {
  let id: String?
  let name: String?
  let order: Int?
  let episodes: [TMDBEpisodeGroupEpisode]?
}

struct TMDBEpisodeGroupEpisode: Codable, Sendable {
  let id: Int?
  let name: String?
  let overview: String?
  let airDate: String?
  let runtime: Int?
  let stillPath: String?
  let seasonNumber: Int?
  let episodeNumber: Int?
  let voteAverage: Double?
  let voteCount: Int?
  let episodeType: String?

  enum CodingKeys: String, CodingKey {
    case id, name, overview, runtime
    case airDate = "air_date"
    case stillPath = "still_path"
    case seasonNumber = "season_number"
    case episodeNumber = "episode_number"
    case voteAverage = "vote_average"
    case voteCount = "vote_count"
    case episodeType = "episode_type"
  }
}

/// One entry of the TV details `seasons` list (summary, not the per-season endpoint).
struct TMDBSeasonRef: Codable, Sendable {
  let seasonNumber: Int?
  let name: String?
  let overview: String?
  let episodeCount: Int?
  let airDate: String?
  let posterPath: String?
  let voteAverage: Double?

  enum CodingKeys: String, CodingKey {
    case seasonNumber = "season_number"
    case name, overview
    case episodeCount = "episode_count"
    case airDate = "air_date"
    case posterPath = "poster_path"
    case voteAverage = "vote_average"
  }
}

struct TMDBCompany: Codable, Sendable {
  let name: String?
  let logoPath: String?
  let originCountry: String?

  enum CodingKeys: String, CodingKey {
    case name
    case logoPath = "logo_path"
    case originCountry = "origin_country"
  }
}

struct TMDBNamed: Codable, Sendable {
  let id: Int?
  let name: String?
}

struct TMDBCredits: Codable, Sendable {
  let cast: [TMDBCredit]?
  let crew: [TMDBCredit]?
}

struct TMDBCredit: Codable, Sendable {
  let id: Int?
  let name: String?
  let character: String?
  let job: String?
  let department: String?
  let profilePath: String?
  let order: Int?
  let episodeCount: Int?
  let roles: [TMDBRole]?
  let gender: Int?

  enum CodingKeys: String, CodingKey {
    case id, name, character, job, department, order, roles, gender
    case profilePath = "profile_path"
    case episodeCount = "episode_count"
  }

  /// Movie uses `character`; TV aggregate uses `roles[].character`.
  var primaryCharacter: String? {
    if let character, !character.isEmpty { return character }
    return roles?.first(where: { !($0.character ?? "").isEmpty })?.character
  }
}

struct TMDBRole: Codable, Sendable {
  let character: String?
  let episodeCount: Int?

  enum CodingKeys: String, CodingKey {
    case character
    case episodeCount = "episode_count"
  }
}

struct TMDBImages: Codable, Sendable {
  let logos: [TMDBImageEntry]
  let posters: [TMDBImageEntry]
  let backdrops: [TMDBImageEntry]
  /// An episode's frames (`/3/tv/{id}/season/{n}/episode/{e}/images`).
  let stills: [TMDBImageEntry]
  /// A person's portraits (`/3/person/{id}?append_to_response=images`).
  var profiles: [TMDBImageEntry] = []

  enum CodingKeys: String, CodingKey {
    case logos, posters, backdrops, stills, profiles
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    logos = (try? c.decode([TMDBImageEntry].self, forKey: .logos)) ?? []
    posters = (try? c.decode([TMDBImageEntry].self, forKey: .posters)) ?? []
    backdrops = (try? c.decode([TMDBImageEntry].self, forKey: .backdrops)) ?? []
    stills = (try? c.decode([TMDBImageEntry].self, forKey: .stills)) ?? []
    profiles = (try? c.decode([TMDBImageEntry].self, forKey: .profiles)) ?? []
  }

  init(logos: [TMDBImageEntry] = [], posters: [TMDBImageEntry] = [], backdrops: [TMDBImageEntry] = [],
       stills: [TMDBImageEntry] = []) {
    self.logos = logos
    self.posters = posters
    self.backdrops = backdrops
    self.stills = stills
  }

  /// ru → en → nil → any; within a tier, highest vote_average.
  func bestLogoPath(preferring languages: [String?] = ["ru", "en", nil]) -> String? {
    let candidates = logos.filter { !($0.filePath ?? "").isEmpty }
    guard !candidates.isEmpty else { return nil }

    func bestByVote(_ entries: [TMDBImageEntry]) -> TMDBImageEntry? {
      entries.max(by: { ($0.voteAverage ?? 0) < ($1.voteAverage ?? 0) })
    }

    for language in languages {
      let tier = candidates.filter { $0.iso6391 == language }
      if let pick = bestByVote(tier) { return pick.filePath }
    }
    return bestByVote(candidates)?.filePath
  }

  func bestPosterPath() -> String? {
    posters
      .filter { !($0.filePath ?? "").isEmpty }
      .max(by: { ($0.voteAverage ?? 0) < ($1.voteAverage ?? 0) })?
      .filePath
  }

  /// Textless (`iso_639_1 == nil`) first so our own logo/title overlay never collides
  /// with a title already baked into the backdrop art; then `ru` → `en` → any.
  func bestBackdropPath() -> String? {
    let candidates = backdrops.filter { !($0.filePath ?? "").isEmpty }
    guard !candidates.isEmpty else { return nil }

    func bestByVote(_ entries: [TMDBImageEntry]) -> TMDBImageEntry? {
      entries.max(by: { ($0.voteAverage ?? 0) < ($1.voteAverage ?? 0) })
    }

    let textless = candidates.filter { ($0.iso6391 ?? "").isEmpty }
    if let pick = bestByVote(textless) {
      return pick.filePath
    }
    return bestByVote(candidates)?.filePath
  }

  /// True when TMDB has a clean textless (`iso_639_1 == nil`) backdrop.
  var hasTextlessBackdrop: Bool {
    backdrops.contains { !($0.filePath ?? "").isEmpty && ($0.iso6391 ?? "").isEmpty }
  }
}

struct TMDBImageEntry: Codable, Sendable {
  let filePath: String?
  let iso6391: String?
  let voteAverage: Double?

  enum CodingKeys: String, CodingKey {
    case filePath = "file_path"
    case iso6391 = "iso_639_1"
    case voteAverage = "vote_average"
  }
}

struct TMDBVideos: Codable, Sendable {
  let results: [TMDBVideo]?
}

struct TMDBVideo: Codable, Sendable {
  let key: String?
  let site: String?
  let type: String?
  let official: Bool?
  let iso6391: String?
  /// The uploader's own title — «Official Trailer», «Тизер-трейлер».
  let name: String?
  let publishedAt: String?

  enum CodingKeys: String, CodingKey {
    case key, site, type, official, name
    case iso6391 = "iso_639_1"
    case publishedAt = "published_at"
  }
}

struct TMDBKeywords: Codable, Sendable {
  let keywords: [TMDBNamed]?
  let results: [TMDBNamed]?

  var all: [TMDBNamed] {
    keywords ?? results ?? []
  }
}

struct TMDBExternalIDs: Codable, Sendable {
  let imdbId: String?
  let facebookId: String?
  let instagramId: String?
  let twitterId: String?

  enum CodingKeys: String, CodingKey {
    case imdbId = "imdb_id"
    case facebookId = "facebook_id"
    case instagramId = "instagram_id"
    case twitterId = "twitter_id"
  }

  /// Social handles read leniently: an odd one is no link, never a details payload that
  /// fails to decode and takes the whole title's TMDB data with it.
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    imdbId = try container.decodeIfPresent(String.self, forKey: .imdbId)
    facebookId = try? container.decodeIfPresent(String.self, forKey: .facebookId)
    instagramId = try? container.decodeIfPresent(String.self, forKey: .instagramId)
    twitterId = try? container.decodeIfPresent(String.self, forKey: .twitterId)
  }
}

struct TMDBReleaseDates: Codable, Sendable {
  let results: [TMDBReleaseCountry]?
}

struct TMDBReleaseCountry: Codable, Sendable {
  let iso31661: String?
  let releaseDates: [TMDBReleaseDate]?

  enum CodingKeys: String, CodingKey {
    case iso31661 = "iso_3166_1"
    case releaseDates = "release_dates"
  }
}

struct TMDBReleaseDate: Codable, Sendable {
  let certification: String?
  let type: Int?
}

struct TMDBContentRatings: Codable, Sendable {
  let results: [TMDBContentRating]?
}

struct TMDBContentRating: Codable, Sendable {
  let iso31661: String?
  let rating: String?

  enum CodingKeys: String, CodingKey {
    case iso31661 = "iso_3166_1"
    case rating
  }
}

struct TMDBEpisodeAir: Codable, Sendable {
  let airDate: String?
  let episodeNumber: Int?
  let seasonNumber: Int?
  let name: String?

  enum CodingKeys: String, CodingKey {
    case name
    case airDate = "air_date"
    case episodeNumber = "episode_number"
    case seasonNumber = "season_number"
  }
}

// MARK: - Season

struct TMDBSeasonDetails: Codable, Sendable {
  let seasonNumber: Int?
  let episodes: [TMDBSeasonEpisode]?

  enum CodingKeys: String, CodingKey {
    case episodes
    case seasonNumber = "season_number"
  }
}

/// One season with its people (`/3/tv/{id}/season/{n}?append_to_response=aggregate_credits`):
/// the season Info tab's name, description, date, networks and cast & crew.
struct TMDBSeasonFull: Codable, Sendable {
  let name: String?
  let overview: String?
  let airDate: String?
  let networks: [TMDBCompany]?
  let aggregateCredits: TMDBAggregateCredits?

  enum CodingKeys: String, CodingKey {
    case name, overview, networks
    case airDate = "air_date"
    case aggregateCredits = "aggregate_credits"
  }
}

struct TMDBAggregateCredits: Codable, Sendable {
  let cast: [TMDBAggregatePerson]?
  let crew: [TMDBAggregatePerson]?
}

/// A person of a season's aggregate credits: every part they had, each with its episodes.
struct TMDBAggregatePerson: Codable, Sendable {
  let id: Int?
  let name: String?
  let profilePath: String?
  let order: Int?
  let department: String?
  let totalEpisodeCount: Int?
  let roles: [TMDBRole]?
  let jobs: [TMDBJob]?

  enum CodingKeys: String, CodingKey {
    case id, name, order, department, roles, jobs
    case profilePath = "profile_path"
    case totalEpisodeCount = "total_episode_count"
  }
}

struct TMDBJob: Codable, Sendable {
  let job: String?
  let episodeCount: Int?

  enum CodingKeys: String, CodingKey {
    case job
    case episodeCount = "episode_count"
  }
}

struct TMDBSeasonEpisode: Codable, Sendable {
  let episodeNumber: Int?
  let name: String?
  let overview: String?
  let airDate: String?
  let runtime: Int?
  let stillPath: String?
  let voteAverage: Double?
  let voteCount: Int?
  let episodeType: String?

  enum CodingKeys: String, CodingKey {
    case name, overview, runtime
    case episodeNumber = "episode_number"
    case airDate = "air_date"
    case stillPath = "still_path"
    case voteAverage = "vote_average"
    case voteCount = "vote_count"
    case episodeType = "episode_type"
  }
}

// MARK: - Cached id mapping

struct TMDBResolvedID: Codable, Sendable {
  let tmdbId: Int
  let type: String
}

// MARK: - Person

struct TMDBPersonDetails: Codable, Sendable {
  let id: Int
  let name: String?
  let biography: String?
  let birthday: String?
  let placeOfBirth: String?
  let deathday: String?
  let profilePath: String?
  let knownForDepartment: String?
  /// 0 unknown, 1 female, 2 male, 3 non-binary.
  let gender: Int?
  let alsoKnownAs: [String]?
  let combinedCredits: TMDBPersonCombinedCredits?
  let images: TMDBImages?

  enum CodingKeys: String, CodingKey {
    case id, name, biography, birthday, deathday, gender
    case placeOfBirth = "place_of_birth"
    case profilePath = "profile_path"
    case knownForDepartment = "known_for_department"
    case alsoKnownAs = "also_known_as"
    case combinedCredits = "combined_credits"
    case images
  }
}

struct TMDBPersonCombinedCredits: Codable, Sendable {
  let cast: [TMDBPersonCredit]?
  let crew: [TMDBPersonCredit]?
}

/// One row of `/person/{id}?append_to_response=combined_credits`.
struct TMDBPersonCredit: Codable, Sendable {
  let id: Int?
  let mediaType: String?
  let title: String?
  let name: String?
  let originalTitle: String?
  let originalName: String?
  let character: String?
  let job: String?
  let department: String?
  let posterPath: String?
  let releaseDate: String?
  let firstAirDate: String?
  let voteAverage: Double?
  let voteCount: Int?
  let popularity: Double?
  let episodeCount: Int?
  let order: Int?

  enum CodingKeys: String, CodingKey {
    case id, title, name, character, job, department, popularity, order
    case mediaType = "media_type"
    case originalTitle = "original_title"
    case originalName = "original_name"
    case posterPath = "poster_path"
    case releaseDate = "release_date"
    case firstAirDate = "first_air_date"
    case voteAverage = "vote_average"
    case voteCount = "vote_count"
    case episodeCount = "episode_count"
  }

  var displayTitle: String? {
    let raw = title ?? name
    guard let raw, !raw.isEmpty else { return nil }
    return raw
  }

  var originalDisplayTitle: String? {
    let raw = originalTitle ?? originalName
    guard let raw, !raw.isEmpty else { return nil }
    return raw
  }

  var airOrReleaseDate: String? {
    if let releaseDate, !releaseDate.isEmpty { return releaseDate }
    if let firstAirDate, !firstAirDate.isEmpty { return firstAirDate }
    return nil
  }
}
