import Foundation

/// One title from a person's TMDB filmography (`combined_credits`). Carries the TMDB
/// id so a later pass can join to Kinopub by id rather than by title string.
public struct PersonCredit: Sendable, Hashable, Identifiable {
  public var id: String { "\(mediaType):\(tmdbId)" }

  public let tmdbId: Int
  /// `"movie"` or `"tv"`.
  public let mediaType: String
  public let title: String
  public let originalTitle: String?
  public let character: String?
  public let job: String?
  /// TMDB crew department (`Directing`, `Production`, `Writing`…); nil for cast.
  public let department: String?
  public let releaseDate: Date?
  public let posterURL: URL?
  public let voteAverage: Double?
  public let voteCount: Int?
  public let popularity: Double?
  /// Episodes they are in (a series' cast row), as TMDB counts them.
  public var episodeCount: Int? = nil
  /// Every part they had in the title — the row keeps one (cast first), this keeps all, for
  /// the department filter.
  public var roles: Set<PersonCreditRole> = []
  /// Each credit TMDB lists for this title, cast first: «Executive Producer (20 eps.)»,
  /// «as Dexter Morgan (20 eps.)». The list row shows every one.
  public var parts: [PersonCreditPart] = []

  public var year: Int? {
    guard let releaseDate else { return nil }
    return Calendar.current.component(.year, from: releaseDate)
  }

  public init(
    tmdbId: Int,
    mediaType: String,
    title: String,
    originalTitle: String? = nil,
    character: String? = nil,
    job: String? = nil,
    department: String? = nil,
    releaseDate: Date? = nil,
    posterURL: URL? = nil,
    voteAverage: Double? = nil,
    voteCount: Int? = nil,
    popularity: Double? = nil
  ) {
    self.tmdbId = tmdbId
    self.mediaType = mediaType
    self.title = title
    self.originalTitle = originalTitle
    self.character = character
    self.job = job
    self.department = department
    self.releaseDate = releaseDate
    self.posterURL = posterURL
    self.voteAverage = voteAverage
    self.voteCount = voteCount
    self.popularity = popularity
  }
}

/// One credit inside a title: a character they played, or a job they did.
public struct PersonCreditPart: Sendable, Hashable {
  public let character: String?
  public let job: String?
  public let department: String?
  public let episodeCount: Int?

  public init(character: String? = nil, job: String? = nil, department: String? = nil,
              episodeCount: Int? = nil) {
    self.character = character
    self.job = job
    self.department = department
    self.episodeCount = episodeCount
  }
}

/// What a person did across their filmography, to word the header's role line
/// («Актриса, Продюсер, Режиссёр»), counted once per title.
public enum PersonCreditRole: String, Sendable, Hashable, CaseIterable {
  case acting, directing, producing, writing, music, camera, editing

  /// Acting unless the character is the person themselves (talk shows, documentaries).
  public static func cast(character: String?) -> PersonCreditRole? {
    let lower = (character ?? "").lowercased()
    let selfWords = ["self", "himself", "herself", "themselves", "себя", "камео", "cameo"]
    if selfWords.contains(where: { lower == $0 || lower.hasPrefix($0 + " ") || lower.hasPrefix($0 + " -") || lower.hasPrefix($0 + " (") }) {
      return nil
    }
    return .acting
  }

  /// A crew row by its TMDB job, else its department.
  public static func crew(job: String?, department: String?) -> PersonCreditRole? {
    switch job {
    case "Director", "Co-Director": return .directing
    case "Producer", "Executive Producer", "Co-Producer", "Co-Executive Producer": return .producing
    case "Screenplay", "Writer", "Story", "Novel", "Teleplay", "Author", "Characters": return .writing
    case "Original Music Composer", "Music", "Composer": return .music
    case "Director of Photography", "Cinematography": return .camera
    case "Editor": return .editing
    default: break
    }
    switch department {
    case "Directing": return job == nil ? .directing : nil
    case "Production": return job == nil ? .producing : nil
    case "Writing": return .writing
    default: return nil
    }
  }
}

/// Only to word a role («Актёр» / «Актриса»); unknown when the source does not say.
public enum PersonGender: Sendable, Hashable {
  case female, male, nonBinary

  /// TMDB `gender`: 1 female, 2 male, 3 non-binary, 0 / missing unknown.
  public init?(tmdb value: Int?) {
    switch value {
    case 1: self = .female
    case 2: self = .male
    case 3: self = .nonBinary
    default: return nil
    }
  }
}

/// External person overlay for the credits page. Empty when TMDB is unset or
/// the person id is unknown — the page then draws name + role from kino.pub alone.
public struct PersonMetadata: Sendable, Hashable {
  public var biography: String?
  public var birthday: Date?
  public var deathday: Date?
  public var placeOfBirth: String?
  public var photo: URL?
  public var knownForDepartment: String?
  public var gender: PersonGender?
  /// Titles per role, every credit counted (not only the one the filmography keeps per title).
  public var roleCounts: [PersonCreditRole: Int] = [:]
  /// Portraits for the info popup's row and the gallery.
  public var photos: [StillImage] = []
  /// TMDB's canonical name for this person (usually English / original script).
  public var name: String?
  /// Alternate spellings (`also_known_as`) — tried as Kinopub `cast=` / `director=` queries.
  public var alsoKnownAs: [String] = []
  /// Combined cast+crew filmography from TMDB, newest / most popular first.
  public var credits: [PersonCredit] = []
  public var attribution: Set<MetadataSourceID> = []

  public init(
    biography: String? = nil,
    birthday: Date? = nil,
    deathday: Date? = nil,
    placeOfBirth: String? = nil,
    photo: URL? = nil,
    knownForDepartment: String? = nil,
    gender: PersonGender? = nil,
    name: String? = nil,
    alsoKnownAs: [String] = [],
    credits: [PersonCredit] = [],
    attribution: Set<MetadataSourceID> = []
  ) {
    self.biography = biography
    self.birthday = birthday
    self.deathday = deathday
    self.placeOfBirth = placeOfBirth
    self.photo = photo
    self.knownForDepartment = knownForDepartment
    self.gender = gender
    self.name = name
    self.alsoKnownAs = alsoKnownAs
    self.credits = credits
    self.attribution = attribution
  }

  public mutating func merge(_ other: PersonMetadata) {
    if biography == nil || biography?.isEmpty == true { biography = other.biography }
    if birthday == nil { birthday = other.birthday }
    if deathday == nil { deathday = other.deathday }
    if placeOfBirth == nil || placeOfBirth?.isEmpty == true { placeOfBirth = other.placeOfBirth }
    photo = PersonPhoto.picking(existing: photo, candidate: other.photo)
    if knownForDepartment == nil { knownForDepartment = other.knownForDepartment }
    if gender == nil { gender = other.gender }
    if roleCounts.isEmpty { roleCounts = other.roleCounts }
    if photos.isEmpty { photos = other.photos }
    if name == nil || name?.isEmpty == true { name = other.name }
    if alsoKnownAs.isEmpty { alsoKnownAs = other.alsoKnownAs }
    else if !other.alsoKnownAs.isEmpty {
      var seen = Set(alsoKnownAs.map { $0.lowercased() })
      for alias in other.alsoKnownAs where seen.insert(alias.lowercased()).inserted {
        alsoKnownAs.append(alias)
      }
    }
    if credits.isEmpty { credits = other.credits }
    attribution.formUnion(other.attribution)
  }
}
