//
//  MediaItem.swift
//
//
//  Created by Kirill Kunst on 21.07.2023.
//

import Foundation
import PiraticMedia

/// kino.pub's item payload (`/v1/items/{id}`, listings), as the API sends it. The app's own
/// description of a title is the media model's (`KinoPubMediaMapping` → `MediaEntity`);
/// this type stays the wire shape.
///
/// TODO: reconcile this decoding against live payloads per type — film, concert, series
/// (and documovie / docuserial / tvshow / 3D) — field by field against
/// `docs/providers/kinopub/video.md`, and record what each type does and does not carry.
/// Known so far:
/// - **No age rating to decode.** v1 details and listings carry no age field (checked live
///   for movie, serial, concert, documovie, docuserial, tvshow, 3d — 2026-10-04). api2's
///   `age_rating` is `null` or `-1` on the titles sampled, so it says nothing; the model's
///   `contentRating` comes from Kinopoisk / TMDB (`docs/providers/kinopub/video.md`).
/// - `tracklist` (concerts) is decoded (`TracklistEntry`) and mapped to `MediaEntity.setlist`.
/// - A listing payload carries no `seasons` and no `videos`; only details do.
/// - `subscribed` / `in_watchlist`: which one each endpoint fills is unverified.
public struct MediaItem: Codable, Hashable, Sendable {
  public let id: Int
  public let type: String
  public let subtype: String
  public let title: String
  public let year: Int
  public let cast: String
  public let director: String
  public let genres: [TypeClass]
  public let countries: [Country]
  public let voice: String?
  public let duration: Duration
  public let langs: Int
  public let quality: Int
  public let plot: String
  public let imdb: Int?
  public let imdbRating: Double?
  public let imdbVotes: Int?
  public let kinopoisk: Int?
  public let kinopoiskRating: Double?
  public let kinopoiskVotes: Int?
  public let rating: Int
  public let ratingVotes: Int
  public let ratingPercentage: Double
  public let views: Int
  public let comments: Int
  public let posters: Posters
  public let trailer: Trailer?
  public let finished: Bool
  public let advert: Bool
  public let poorQuality: Bool
  public let createdAt: Int
  public let updatedAt: Int
  public let inWatchlist: Bool?
  public let subscribed: Bool?
  public let ac3: Int?
  public let bookmarks: [TypeClass]?
  public var seasons: [Season]?
  public var videos: [Video]?
  /// A concert's setlist (`TracklistEntry`). Nil for every other type, and in listings.
  public let tracklist: [TracklistEntry]?
  /// The videos of this film's *other card* — the 3D copy of a flat film, or the flat copy
  /// of a 3D one — each reporting to its own card. Never decoded: the title page attaches
  /// them (`attachingCopies`, docs/engineering/film-copies.md). Empty everywhere else.
  public var otherCopies: [PlaybackVariant] = []

  public init(
    id: Int,
    type: String,
    subtype: String,
    title: String,
    year: Int,
    cast: String,
    director: String,
    genres: [TypeClass],
    countries: [Country],
    voice: String?,
    duration: Duration,
    langs: Int,
    quality: Int,
    plot: String,
    imdb: Int?,
    imdbRating: Double?,
    imdbVotes: Int?,
    kinopoisk: Int?,
    kinopoiskRating: Double?,
    kinopoiskVotes: Int?,
    rating: Int,
    ratingVotes: Int,
    ratingPercentage: Double,
    views: Int,
    comments: Int,
    posters: Posters,
    trailer: Trailer?,
    finished: Bool,
    advert: Bool,
    poorQuality: Bool,
    createdAt: Int,
    updatedAt: Int,
    inWatchlist: Bool?,
    subscribed: Bool?,
    ac3: Int?,
    bookmarks: [TypeClass]?,
    seasons: [Season]?,
    videos: [Video]?,
    tracklist: [TracklistEntry]? = nil
  ) {
    self.id = id
    self.type = type
    self.subtype = subtype
    self.title = title
    self.year = year
    self.cast = cast
    self.director = director
    self.genres = genres
    self.countries = countries
    self.voice = voice
    self.duration = duration
    self.langs = langs
    self.quality = quality
    self.plot = plot
    self.imdb = imdb
    self.imdbRating = imdbRating
    self.imdbVotes = imdbVotes
    self.kinopoisk = kinopoisk
    self.kinopoiskRating = kinopoiskRating
    self.kinopoiskVotes = kinopoiskVotes
    self.rating = rating
    self.ratingVotes = ratingVotes
    self.ratingPercentage = ratingPercentage
    self.views = views
    self.comments = comments
    self.posters = posters
    self.trailer = trailer
    self.finished = finished
    self.advert = advert
    self.poorQuality = poorQuality
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.inWatchlist = inWatchlist
    self.subscribed = subscribed
    self.ac3 = ac3
    self.bookmarks = bookmarks
    self.seasons = seasons
    self.videos = videos
    self.tracklist = tracklist
  }

  private enum CodingKeys: String, CodingKey {
    case id = "id"
    case type = "type"
    case subtype = "subtype"
    case title = "title"
    case year = "year"
    case cast = "cast"
    case director = "director"
    case genres = "genres"
    case countries = "countries"
    case voice = "voice"
    case duration = "duration"
    case langs = "langs"
    case quality = "quality"
    case plot = "plot"
    case imdb = "imdb"
    case imdbRating = "imdb_rating"
    case imdbVotes = "imdb_votes"
    case kinopoisk = "kinopoisk"
    case kinopoiskRating = "kinopoisk_rating"
    case kinopoiskVotes = "kinopoisk_votes"
    case rating = "rating"
    case ratingVotes = "rating_votes"
    case ratingPercentage = "rating_percentage"
    case views = "views"
    case comments = "comments"
    case posters = "posters"
    case trailer = "trailer"
    case finished = "finished"
    case advert = "advert"
    case poorQuality = "poor_quality"
    case createdAt = "created_at"
    case updatedAt = "updated_at"
    case inWatchlist = "in_watchlist"
    case subscribed = "subscribed"
    case bookmarks = "bookmarks"
    case ac3 = "ac3"
    case seasons = "seasons"
    case videos = "videos"
    case tracklist = "tracklist"
  }

  /// Listing payloads sometimes send `null` for timestamps and other soft ints
  /// (`updated_at` on older credits). Soft fields default to zero so one bad
  /// value cannot blank an entire person/library page.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int.self, forKey: .id)
    type = try c.decode(String.self, forKey: .type)
    subtype = try c.decodeIfPresent(String.self, forKey: .subtype) ?? ""
    title = try c.decode(String.self, forKey: .title)
    year = try c.decodeIfPresent(Int.self, forKey: .year) ?? 0
    cast = try c.decodeIfPresent(String.self, forKey: .cast) ?? ""
    director = try c.decodeIfPresent(String.self, forKey: .director) ?? ""
    genres = try c.decodeIfPresent([TypeClass].self, forKey: .genres) ?? []
    countries = try c.decodeIfPresent([Country].self, forKey: .countries) ?? []
    voice = try c.decodeIfPresent(String.self, forKey: .voice)
    duration = try c.decode(Duration.self, forKey: .duration)
    langs = try c.decodeIfPresent(Int.self, forKey: .langs) ?? 0
    // `/v1/items?sort=-created` has sent `"quality": false` (2026-11-04) where it means a
    // number (the top quality); a whole page failed to decode over it. A flag says no
    // number, so it reads as none — as a missing field does; a numeric string counts.
    if let number = try? c.decodeIfPresent(Int.self, forKey: .quality) {
      quality = number
    } else if let text = try? c.decodeIfPresent(String.self, forKey: .quality), let number = Int(text) {
      quality = number
    } else {
      quality = 0
    }
    plot = try c.decodeIfPresent(String.self, forKey: .plot) ?? ""
    imdb = try c.decodeIfPresent(Int.self, forKey: .imdb)
    imdbRating = try c.decodeIfPresent(Double.self, forKey: .imdbRating)
    imdbVotes = try c.decodeIfPresent(Int.self, forKey: .imdbVotes)
    kinopoisk = try c.decodeIfPresent(Int.self, forKey: .kinopoisk)
    kinopoiskRating = try c.decodeIfPresent(Double.self, forKey: .kinopoiskRating)
    kinopoiskVotes = try c.decodeIfPresent(Int.self, forKey: .kinopoiskVotes)
    rating = try c.decodeIfPresent(Int.self, forKey: .rating) ?? 0
    ratingVotes = try c.decodeIfPresent(Int.self, forKey: .ratingVotes) ?? 0
    ratingPercentage = try c.decodeIfPresent(Double.self, forKey: .ratingPercentage) ?? 0
    views = try c.decodeIfPresent(Int.self, forKey: .views) ?? 0
    comments = try c.decodeIfPresent(Int.self, forKey: .comments) ?? 0
    posters = try c.decode(Posters.self, forKey: .posters)
    trailer = try c.decodeIfPresent(Trailer.self, forKey: .trailer)
    finished = try c.decodeIfPresent(Bool.self, forKey: .finished) ?? false
    advert = try c.decodeIfPresent(Bool.self, forKey: .advert) ?? false
    poorQuality = try c.decodeIfPresent(Bool.self, forKey: .poorQuality) ?? false
    createdAt = try c.decodeIfPresent(Int.self, forKey: .createdAt) ?? 0
    updatedAt = try c.decodeIfPresent(Int.self, forKey: .updatedAt) ?? 0
    inWatchlist = try c.decodeIfPresent(Bool.self, forKey: .inWatchlist)
    subscribed = try c.decodeIfPresent(Bool.self, forKey: .subscribed)
    ac3 = try c.decodeIfPresent(Int.self, forKey: .ac3)
    bookmarks = try c.decodeIfPresent([TypeClass].self, forKey: .bookmarks)
    seasons = try c.decodeIfPresent([Season].self, forKey: .seasons)
    videos = try c.decodeIfPresent([Video].self, forKey: .videos)
    tracklist = try c.decodeIfPresent([TracklistEntry].self, forKey: .tracklist)
  }
}

public extension MediaItem {
  /// Note: `seasons` is nil for films, so the nil default must be `true` here — the
  /// previous `?? false` reported every film as a series.
  var isSeries: Bool {
    !(seasons?.isEmpty ?? true)
  }

  /// Series by *type* rather than by payload — a listing card carries `type` but never
  /// `seasons`, so this is the only "is this episodic?" answer available before the
  /// details call. Used to decide whether that call can ask for `nolinks=1`.
  var isEpisodicType: Bool {
    switch type.lowercased() {
    case "serial", "docuserial", "tvshow": return true
    default: return false
    }
  }

  /// A series from the first frame: the details' seasons, or the listing's type before
  /// they come. The page painted a series opened from a list as a film — no bell, «2022»
  /// for «с 2022» — and changed when the details came (Sasha, 2026-12-01).
  var isEpisodic: Bool {
    isSeries || isEpisodicType
  }

  /// What the primary button should offer, based on how far the user already got.
  ///
  /// For a series, only episodes **on service** count: an unreleased placeholder (no
  /// files, no runtime) must not keep Play / Continue Watching on a future episode, and
  /// when every aired episode is watched the button is Replay (and Follow may lead).
  var playbackAction: PlaybackAction {
    if isSeries {
      let episodes = (seasons ?? []).flatMap(\.episodes)
      guard !episodes.isEmpty else { return .play }
      let playable = episodes.filter(\.isOnService)
      let relevant = playable.isEmpty ? episodes : playable
      if relevant.allSatisfy(\.isWatched) { return .playAgain }
      if relevant.contains(where: { $0.isWatched || $0.watchProgress.hasStarted }) { return .resume }
      return .play
    }

    guard let video = primaryVideo else { return .play }
    if video.isWatched { return .playAgain }
    return video.watchProgress.hasStarted ? .resume : .play
  }

  // MARK: - Versions of one film

  /// The API declares a film with several encodings this way. It is *not* what decides
  /// whether the versions rail appears — two `videos` are — but it is what the detail
  /// page suppresses in the tag strip, since the rail says the same thing better.
  var isMultiVersion: Bool {
    !otherCopies.isEmpty
      || subtype.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "multi"
  }

  /// The same film encoded differently — 24 / 48 fps, colour / black-and-white,
  /// director's cut. **Empty unless there is more than one**, because a film with a
  /// single video has no version to choose between and a one-tile rail is noise.
  ///
  /// With another card's copy attached (`otherCopies`) the page's own videos come first,
  /// labelled by format, then the copy's — two cards, one list.
  var playbackVariants: [PlaybackVariant] {
    guard !isSeries, let videos else { return [] }
    if !otherCopies.isEmpty, !videos.isEmpty {
      return ownVariants(labelled: true) + otherCopies
    }
    guard videos.count > 1 else { return [] }
    return ownVariants(labelled: false)
  }

  private func ownVariants(labelled: Bool) -> [PlaybackVariant] {
    let sorted = (videos ?? []).sorted { $0.number < $1.number }
    return sorted.map {
      PlaybackVariant(video: $0, mediaId: id, movieTitle: playerShowTitle,
                      edition: labelled ? copyLabel(for: $0, among: sorted.count) : nil)
    }
  }

  /// «3D» / «2D», with the video's own name when the card holds several («3D · 48 fps»).
  func copyLabel(for video: Video, among count: Int) -> String {
    let format = is3D ? "3D" : "2D"
    let name = video.title.trimmingCharacters(in: .whitespacesAndNewlines)
    return count > 1 && !name.isEmpty ? "\(format) · \(name)" : format
  }

  /// The versions the hero offers as play buttons. Three shapes:
  /// - **Versions of one film** (`subtype: multi` — 24 / 48 fps, director's cut): every one,
  ///   in number order; none drops when watched, each is a different way to see the same film.
  /// - **A show with extras** — one video far longer than any other (`dominantVersion`): the show
  ///   first and always, with Replay once watched, then the extras not yet watched.
  /// - **Parts** — everything else, a concert in fifteen-minute sets: in order, from the first
  ///   not yet watched, the way a series offers its next episode. Never the longest first:
  ///   jumping into the middle for the 41-minute set was the bug (Sasha, 2026-10-26).
  ///   Everything watched: from the top again.
  /// The rail under the hero keeps every version whatever the shape.
  var playChoices: [PlaybackVariant] {
    let variants = playbackVariants
    guard variants.count > 1, !isMultiVersion else { return variants }
    if let dominant = dominantVersion {
      return [dominant] + variants.filter { $0.id != dominant.id && !$0.isWatched }
    }
    guard let next = variants.firstIndex(where: { !$0.isWatched }) else { return variants }
    return variants[next...].filter { !$0.isWatched }
  }

  /// Whether this version is the title itself rather than an extra beside it — what leads the
  /// row with Trailer after it. Every version of a film is; of a show with extras, the show;
  /// of parts, the next one to play.
  func isMainVersion(_ variant: PlaybackVariant) -> Bool {
    if isMultiVersion { return true }
    if let dominant = dominantVersion { return variant.id == dominant.id }
    return variant.id == playChoices.first?.id
  }

  /// The one video that is the title, with the rest beside it — a concert film and its songs:
  /// at least `dominanceRatio` times as long as any other, and longer than all the others
  /// together. One long set among short ones is neither (a 41-minute encore among
  /// fifteen-minute sets is still a set). Nil when the videos are parts, or versions.
  var dominantVersion: PlaybackVariant? {
    let byLength = playbackVariants.sorted { $0.duration > $1.duration }
    guard byLength.count > 1, byLength[0].duration > 0 else { return nil }
    let longest = byLength[0].duration
    let rest = byLength.dropFirst().map(\.duration)
    guard Double(longest) >= Double(rest[rest.startIndex]) * Self.dominanceRatio,
          longest > rest.reduce(0, +) else { return nil }
    return byLength[0]
  }

  static let dominanceRatio = 2.0

  /// The version Play should open: the one already started but unfinished, else the
  /// first.
  ///
  /// 🔴 **Nothing about a film may read `videos.first`.** Everything did — files,
  /// subtitles, audio, resume point — so on item 124447 (24 fps / 48 fps) watching one
  /// and pressing Play resumed the *other* at a position that was not its own, and its
  /// subtitle list was the first entry's (55 tracks vs 0). Captured payload and the full
  /// shape: `docs/providers/kinopub/video.md`, fixture + `MultiVersionItemTests`.
  var primaryVideo: Video? {
    guard let videos, !videos.isEmpty else { return nil }
    if let inProgress = videos.first(where: { $0.watchProgress.hasStarted && !$0.isWatchedToEnd }) {
      return inProgress
    }
    return videos.first
  }

  /// The variant Play should open, when there is a choice. Nil for a single-video film —
  /// the caller plays the `MediaItem` itself, as it always did.
  var primaryVariant: PlaybackVariant? {
    let variants = playbackVariants
    guard !variants.isEmpty, let video = primaryVideo else { return nil }
    // Another card's copy left half-watched is what Play resumes, as one of our own would be.
    if !otherCopies.isEmpty,
       let inProgress = variants.first(where: { $0.watchProgress.hasStarted && !$0.video.isWatchedToEnd }) {
      return inProgress
    }
    return variants.first { $0.id == video.id && $0.mediaId == id }
      ?? PlaybackVariant(video: video, mediaId: id, movieTitle: playerShowTitle)
  }
}

/// The three states the primary action on a detail page can be in.
public enum PlaybackAction: String {
  case play
  case resume
  case playAgain

  /// Localization keys, resolved by the app.
  public var titleKey: String {
    switch self {
    case .play: return "Play"
    case .resume: return "Continue"
    case .playAgain: return "Play Again"
    }
  }
}

// MARK: - All series files list

public extension MediaItem {
  
  var downloadableItems: [DownloadableMediaItem] {
    return seasons?.flatMap({ season in
      season.episodes.map({ episode in
        DownloadableMediaItem(name: "S\(season.number)E\(episode.number)",
                              files: episode.files,
                              mediaItem: self,
                              // The item's id, not the episode's — see `Episode.metadata`.
                              watchingMetadata: WatchingMetadata(id: self.id, video: episode.number, season: season.number))
      })
    }) ?? []
  }
  
}

// MARK: - Downloadable url

public extension MediaItem {

  var downloadableURL: URL {
    URL(string: videos?.last?.files.first?.url.http ?? "")!
  }
  
  var watchableURL: URL {
    URL(string: primaryVideo?.files.first?.url.hls4 ?? "")!
  }
  
}

public extension MediaItem {
  static func mock(id: Int = 1, type: String = "test") -> MediaItem {
    MediaItem(id: id, type: type,
              subtype: "test",
              title: "Стражи Галактики. Часть 3 / Guardians of the Galaxy Vol. 3",
              year: 2023,
              cast: "Крис Пратт, Зои Салдана, Дэйв Батиста, Карен Гиллан, Пом Клементьефф, Вин Дизель, Брэдли Купер, Уилл Поултер, Шон Ганн, Чукуди Ивуджи, Линда Карделлини, Нэйтан Филлион, Сильвестр Сталлоне",
              director: "Джеймс Ганн",
              genres: [
                TypeClass(id: 1, title: "Comedy", shortTitle: nil),
                TypeClass(id: 2, title: "Action", shortTitle: nil),
                TypeClass(id: 3, title: "Fantastic", shortTitle: nil),
                TypeClass(id: 4, title: "Adventure", shortTitle: nil)
              ],
              countries: [
                Country(id: 1, title: "USA"),
                Country(id: 1, title: "France"),
                Country(id: 1, title: "Canada"),
                Country(id: 1, title: "New Zeland")
              ],
              voice: "Русский. Дубляж. Red Head Sound, Русский. Дубляж. Лицензия",
              duration: Duration(average: 0, total: 230),
              langs: 0,
              quality: 0,
              plot: "После финальных разборок с Таносом стражи успели прийти в себя, окрепнуть и даже разместить собственный штаб в далёкой-далёкой галактике. Стабильное настоящее, впрочем, не мешает Питеру Квиллу всё чаще возвращаться в прошлое, заливать разбитое гибелью Гаморы сердце дешёвым алкоголем и всячески страдать. Размеренные будни героев, число которых увеличилось за счёт помощника Йонду Краглина и советской собаки Космо, нарушает Адам Уорлок, наёмник некоего Верховного эволюционера. Много лет назад Эволюционер создал генетически модифицированного енота Ракету и сейчас намерен во что бы то ни стало вернуть своё творение обратно. После финальных разборок с Таносом стражи успели прийти в себя, окрепнуть и даже разместить собственный штаб в далёкой-далёкой галактике. Стабильное настоящее, впрочем, не мешает Питеру Квиллу всё чаще возвращаться в прошлое, заливать разбитое гибелью Гаморы сердце дешёвым алкоголем и всячески страдать. Размеренные будни героев, число которых увеличилось за счёт помощника Йонду Краглина и советской собаки Космо, нарушает Адам Уорлок, наёмник некоего Верховного эволюционера. Много лет назад Эволюционер создал генетически модифицированного енота Ракету и сейчас намерен во что бы то ни стало вернуть своё творение обратно.",
              imdb: 0,
              imdbRating: 8.100,
              imdbVotes: 0,
              kinopoisk: 0,
              kinopoiskRating: 8.300,
              kinopoiskVotes: 0,
              rating: 0,
              ratingVotes: 0,
              ratingPercentage: 0,
              views: 730000,
              comments: 0,
              posters: Posters(small: "", medium: "", big: "", wide: ""),
              trailer: nil,
              finished: true,
              advert: true,
              poorQuality: false,
              createdAt: 0,
              updatedAt: 0,
              inWatchlist: false,
              subscribed: false,
              ac3: nil,
              bookmarks: nil,
              seasons: nil,
              videos: nil)
  }
}

extension MediaItem: Identifiable { }

public extension MediaItem {
  var originalTitle: String {
    KinoPubBilingualTitle.parts(from: title).original
  }

  var localizedTitle: String {
    KinoPubBilingualTitle.parts(from: title).localized
  }

  var displayTitle: String {
    !presentation.hasBilingualTitle ? localizedTitle
      : (MediaTitleText.preferred(localized: localizedTitle, original: originalTitle) ?? title)
  }

  /// The show/album line the player window pairs with a part or version title
  /// (`Kraftwerk: Minimum-Maximum — Часть первая`). Prefer the international name the
  /// detail hero puts under the localized title when the two differ.
  var playerShowTitle: String {
    let localized = localizedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    let original = originalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    if !original.isEmpty, original != localized { return original }
    return localized.isEmpty ? title : localized
  }
}

/// All of this reads `primaryVideo`, not `videos.first`: on a multi-version film those
/// are different videos as soon as the viewer has started one of them.
extension MediaItem: PlayableItem {
  public var files: [FileInfo] {
    primaryVideo?.files ?? []
  }

  public var metadata: WatchingMetadata {
    WatchingMetadata(id: id, video: primaryVideo?.number, season: nil)
  }

  public var subtitles: [Subtitle] {
    primaryVideo?.subtitles ?? []
  }

  public var audioTracks: [AudioTrackInfo] {
    AudioTracks.catalog(primaryVideo?.audios ?? [])
  }
}
