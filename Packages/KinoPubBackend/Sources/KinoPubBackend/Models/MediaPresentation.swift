//
//  MediaPresentation.swift
//
//

import Foundation
import PiraticMedia

/// What kind of thing a title is, as far as *presentation* is concerned — not the same
/// question as `MediaType`, which is the API's filing cabinet.
///
/// The axis that matters is **whether faces carry the title**. A film is sold on the
/// actors in it, so their portraits are a section of their own. A concert, a stand-up
/// set, a documentary, a TV show or anything animated is not: its people are a list of
/// names, and a rail of monogram circles for faces nobody would recognize is a shelf of
/// noise.
public enum MediaPresentationKind: String, Sendable, CaseIterable {
  /// Characters, played by actors whose faces are the point. The default, and the only
  /// kind that gets a rail of portraits.
  case fiction
  /// Real people, as themselves — `documovie` / `docuserial`, or the documentary genre
  /// on any type.
  case documentary
  /// A stage and a setlist. Its people are asked for their other concerts.
  case concert
  /// A stage and a microphone — **genre 101**. Its people are asked for everything
  /// else they did, where a film or a series is the more interesting answer.
  case standup
  /// Drawn: anime, cartoons and cartoon series (genre 23). The credited people are not
  /// the faces on screen: the page shows the characters, with who voices them under each
  /// (`showsCharacters`); kino.pub's flat `cast` string stays text.
  case animation
  /// `tvshow` — hosts and guests, episodes that are broadcasts.
  case show
}

/// What to call whoever is credited as having made this. A film has a director; a
/// series, a show or a documentary has creators, and kino.pub files them in the same
/// `director` field.
public enum MediaAuthorRole: String, Sendable {
  case director
  case creator
}

/// **One profile decides how a title's type and genre change the way it is presented.**
/// Views ask the profile; they never test `type == "concert"` themselves. A per-view
/// type check is how a rule ends up applied on the detail page and forgotten on the
/// poster, and how the same word gets two labels on two surfaces.
///
/// Surfaces it answers for today: detail sections (`showsCastPortraits`,
/// `showsAuthorShelf`), labels (`castSectionTitleKey`, `authorCaptionKey`,
/// `authorShelfTitleKey(count:)`) and the hero's written fields (`showsHeroCastLine`).
/// The poster and the horizontal card have no kind-specific rule yet — when one is
/// decided it becomes a property here, never an `if` in the cell.
///
/// **The rules themselves are product, and are written down as such:**
/// `docs/product/media-presentation.md`. This type implements them; it is not where
/// they are decided.
public struct MediaPresentationProfile: Equatable, Sendable {

  public let kind: MediaPresentationKind
  public let authorRole: MediaAuthorRole
  /// Anime specifically, not animation in general.
  ///
  /// It changes **nothing** about presentation — an anime and a cartoon are drawn the
  /// same way — so it is not a `kind`. It changes which audio and subtitles a title
  /// opens with, because anime is the case where watching the original with subtitles is
  /// a normal preference and a Russian cartoon is not. One flag, here, so no surface has
  /// to re-derive it from a genre string: `docs/product/playback-tracks.md`.
  public let isAnime: Bool

  public init(kind: MediaPresentationKind,
              authorRole: MediaAuthorRole = .director,
              isAnime: Bool = false) {
    self.kind = kind
    self.authorRole = authorRole
    self.isAnime = isAnime
  }

  /// The people rail — poster-shaped portraits on iOS/macOS, TVUIKit monogram circles
  /// on tvOS. **Actors only, and fiction only.** Directors were on it, and first: a
  /// name people know and a face they do not, taking the opening slot of the one
  /// section that is about faces. They read as a line in Credits instead.
  public var showsCastPortraits: Bool { kind == .fiction }

  /// A rail of characters — the character's art, its name, and who voices it under the name
  /// (Sasha, 2026-11-29, after TheTVDB's anime pages). **Animation only**: its credited
  /// people are voices, and the drawn face is the one the viewer knows.
  public var showsCharacters: Bool { kind == .animation }

  /// The rail's header. It holds the cast and nothing else now, so it says so.
  public var castSectionTitleKey: String { "MediaItem_CastSection" }

  /// The hero's "Starring …" line, under the synopsis. Off wherever there is no
  /// starring to speak of — nobody stars in a stand-up set.
  public var showsHeroCastLine: Bool { kind == .fiction }

  /// The hero's director / creator line. Fiction only: a documentary's, a cartoon's, a
  /// concert's or a stand-up set's director is a name nobody picks the title by, and the
  /// Credits card further down names them anyway (Sasha, 2026-11-08; animation dropped
  /// 2026-11-09).
  public var showsHeroAuthorLine: Bool { kind == .fiction }

  /// Genres (ids of our table) that only restate the kind the facts line already names:
  /// «Концерт  Хип-хоп, рок, концерт», «ТВ-шоу  Развлекательные». kino.pub files every TV
  /// show under Развлекательные and every set under Стендап, so after the kind they say
  /// nothing (Sasha, 2026-11-09). A documentary's are matched by name in `MediaCard`.
  public var kindGenreIDs: Set<String> {
    switch kind {
    case .concert: return ["concert"]
    case .standup: return ["stand-up"]
    case .show: return ["tv-show", "entertainment"]
    case .fiction, .documentary, .animation: return []
    }
  }

  /// The label in front of `count` credited makers: «Режиссёр» / «Режиссёры»,
  /// «Создатель» / «Создатели». One person is never captioned in the plural.
  public func authorLabelKey(count: Int) -> String {
    switch authorRole {
    case .creator: return count == 1 ? "MediaItem_CreatorRole" : "MediaItem_Creators"
    default: return count == 1 ? "Director" : "MediaItem_Directors"
    }
  }

  /// What the title is, as one word at the head of the title page's facts: «Сериал»,
  /// «Аниме-сериал», «Мультфильм», «Документальный фильм»… The Home hero words a series the
  /// same way from its card (`MediaCard.seriesKindKey`).
  public func kindTitleKey(isSeries: Bool) -> String {
    if isSeries {
      if isAnime { return "Kind_animeSeries_One" }
      switch kind {
      case .animation: return "Kind_animatedSeries_One"
      case .documentary: return "Kind_documentarySeries_One"
      case .show: return "Kind_tvShows_One"
      default: return "Kind_series_One"
      }
    }
    if isAnime { return "Kind_anime_One" }
    switch kind {
    case .animation: return "Kind_cartoons_One"
    case .documentary: return "Kind_documentaryFilm_One"
    case .concert: return "Kind_concerts_One"
    case .standup: return "Kind_standup_One"
    case .show: return "Kind_tvShows_One"
    case .fiction: return "Kind_movies_One"
    }
  }

  /// The Credits row naming whoever made it.
  public var authorCaptionKey: String {
    authorRole == .creator ? "MediaItem_Creators" : "Director"
  }

  /// What one credited person is, under their card: "Режиссёр", "Создатель" — `authorCaptionKey`
  /// is the plural label of a row of them.
  public var authorRoleKey: String {
    authorRole == .creator ? "MediaItem_CreatorRole" : "Director"
  }

  /// The rail of a title's several videos. A concert's are the show and its songs
  /// («4 видео», and just «Видео» when there is one). A film's are versions, said the
  /// same way («2 версии», «Версии» when there is one). The number is part of the
  /// title; the separate count beside it is off for now (Sasha, 2026-10-26).
  public var videosRailTitleKey: String { kind == .concert ? "MediaItem_Videos" : "MediaItem_Versions" }

  /// The title as one line on a card. kino.pub writes a concert «Artist / Show», which the
  /// bilingual split reads as a Russian and an original title: on a card that is the artist
  /// and the show, joined with an en dash — «VA – Back to the Beginning» (Sasha, 2026-10-26).
  public func cardTitle(localized: String, original: String) -> String {
    guard kind == .concert, !original.isEmpty, original != localized else { return localized }
    return "\(localized) – \(original)"
  }

  /// A concert's second value is the show or venue. For stand-up it can be the
  /// name of the performance. Keep the catalogue's first value as the main title.
  public var hasBilingualTitle: Bool { kind != .concert && kind != .standup }

  /// Whether kino.pub's `tracklist` is a setlist. Only a concert's is: a film or a series
  /// sends the field too, with its audio tracks in it.
  public var showsSetlist: Bool { kind == .concert }

  /// "More from …" for the people in the `director` field. A concert's or a stand-up
  /// set's director is a TV credit nobody is following, so those get no such shelf.
  public var showsAuthorShelf: Bool { kind != .concert && kind != .standup }

  /// One name or several — the shelf asks for all of them at once, so with more than
  /// one there is no single person to name in the header.
  public func authorShelfTitleKey(count: Int) -> String {
    switch (authorRole, count > 1) {
    case (.director, false): return "MediaItem_MoreByDirector"
    case (.director, true): return "MediaItem_MoreByDirectors"
    case (.creator, false): return "MediaItem_MoreByCreator"
    case (.creator, true): return "MediaItem_MoreByCreators"
    }
  }

  /// The author group's subheading under *Similar* on tvOS — the role, with no name in it
  /// ("От этого режиссёра"): the group is a handful of covers under a heading, not a shelf with
  /// a header of its own to name the person in.
  public func similarAuthorTitleKey(count: Int) -> String {
    switch (authorRole, count > 1) {
    case (.director, false): return "MediaItem_SimilarDirector"
    case (.director, true): return "MediaItem_SimilarDirectors"
    case (.creator, false): return "MediaItem_SimilarCreator"
    case (.creator, true): return "MediaItem_SimilarCreators"
    }
  }

  // MARK: - Related shelves

  /// Whether the cast is worth a shelf at all. **Not for animation**: kino.pub's `cast`
  /// on a cartoon or an anime is the voice actors, and "More with Уэмура Юто" over a
  /// wall of unrelated anime is a shelf built on a name the viewer never heard and a
  /// face that was never on screen.
  public var showsCastShelf: Bool { kind != .animation }

  /// Who the cast shelf asks for, and what it accepts back.
  public var castShelf: CastShelfPolicy {
    switch kind {
    // The people on stage *are* the title. Ask them for concerts: a singer's
    // filmography is not what someone watching a concert wants next.
    case .concert:
      return CastShelfPolicy(nameLimit: 2, onlyType: .concert, preferredTypes: [])
    // A comic's other work is the interesting answer, and it is usually a film or a
    // series rather than another set — so nothing is filtered out, only ordered.
    case .standup:
      return CastShelfPolicy(nameLimit: 2, onlyType: nil, preferredTypes: [.movie, .serial])
    // The billed lead. Two names is a shelf; a film credits fifteen.
    case .fiction, .documentary, .show:
      return CastShelfPolicy(nameLimit: 1, onlyType: nil, preferredTypes: [])
    case .animation:
      return CastShelfPolicy(nameLimit: 0, onlyType: nil, preferredTypes: [])
    }
  }

  /// Header for the cast shelf. Only the stage kinds get a role-worded one; elsewhere
  /// the shelf names the single actor it asked for, which reads better.
  public func castShelfTitleKey(count: Int) -> String? {
    switch (kind, count > 1) {
    case (.concert, false): return "MediaItem_MoreFromArtist"
    case (.concert, true): return "MediaItem_MoreFromArtists"
    case (.standup, false): return "MediaItem_MoreFromComedian"
    case (.standup, true): return "MediaItem_MoreFromComedians"
    default: return nil
    }
  }

  /// The genre shelf is the last resort under the related area: it fires only when
  /// credits, collections and similar all came back with nothing, which is the normal
  /// state of a TV show, a concert or a stand-up set and the rare state of a film.
  ///
  /// **How many genres.** A film asks for one — "more comedy" under a comedy is a
  /// truism, and its other shelves carry the page anyway. Everything else asks for all
  /// of them at once (`genre=5,23,101` is OR), because a title filed under six genres
  /// is described by the combination and not by whichever one came first.
  public var genreShelfUsesEveryGenre: Bool { kind != .fiction }

  /// Which genre leads when only one is asked for: the one that decided the title's
  /// kind — a stand-up set is filed under Comedy *and* 101, and 101 is the one worth
  /// asking about.
  public var signatureGenreIDs: Set<Int> {
    switch kind {
    case .standup: return Set(GenreVocabulary.kinopubIDs(ofGenre: "stand-up"))
    case .animation: return Set(GenreVocabulary.kinopubIDs(ofGenre: "animation"))
    default: return []
    }
  }
}

/// How a title's cast becomes a shelf query.
public struct CastShelfPolicy: Equatable, Sendable {
  /// How many credited names the shelf asks about — **one request each**, so this is
  /// also how many requests it costs. Zero means no cast shelf.
  public let nameLimit: Int
  /// Narrow the query to a single type where the type is the point.
  public let onlyType: MediaType?
  /// Not a filter — an ordering. These float to the front of whatever comes back.
  public let preferredTypes: [MediaType]

  public init(nameLimit: Int, onlyType: MediaType?, preferredTypes: [MediaType]) {
    self.nameLimit = nameLimit
    self.onlyType = onlyType
    self.preferredTypes = preferredTypes
  }
}

// MARK: - Reading the kind off an item

public extension MediaPresentationProfile {

  static func hasBilingualTitle(for entity: MediaEntity) -> Bool {
    !entity.genres.contains { $0.id == "concert" || $0.id == "stand-up" }
  }

  /// Read off our media model, not off kino.pub's strings: the type's shape and implied
  /// genre first (`KinoPubMediaMapping.typeMapping` — a `documovie` is a documentary
  /// whatever its genres say), then the title's genres **in our vocabulary**, where an id
  /// and every spelling of a name are already one genre. What used to be matched here by
  /// genre-title words ("документальн", "стенд-ап", "мультсериал") is the vocabulary's job.
  init(type: String, genres: [TypeClass]) {
    let mapping = KinoPubMediaMapping.typeMapping(type)
    let ids = Set(KinoPubMediaMapping.genres(genres, type: type).map(\.id))
    self.init(kind: Self.kind(implied: mapping.impliedGenre?.id, genres: ids),
              authorRole: Self.authorRole(mapping),
              isAnime: ids.contains("anime"))
  }

  /// The implied genre is the type speaking; after it, stand-up beats animation beats a
  /// documentary genre on a plain film — the order this profile has always had.
  private static func kind(implied: String?, genres: Set<String>) -> MediaPresentationKind {
    switch implied {
    case "documentary": return .documentary
    case "concert": return .concert
    case "tv-show": return .show
    default: break
    }
    if genres.contains("stand-up") { return .standup }
    if !genres.isDisjoint(with: ["animation", "anime"]) { return .animation }
    if genres.contains("documentary") { return .documentary }
    return .fiction
  }

  /// A show (series, docuseries, TV show) and a documentary film credit creators; a film
  /// credits a director. By the type, as before — a plain movie filed under Documentary
  /// still names a director.
  private static func authorRole(_ mapping: KinoPubMediaMapping.TypeMapping) -> MediaAuthorRole {
    mapping.kind == .show || mapping.impliedGenre?.id == "documentary" ? .creator : .director
  }
}

public extension Array where Element == MediaItem {
  /// Preferred types to the front, everything else after, each keeping its incoming
  /// order — an ordering, never a filter, so a shelf can favour films without hiding
  /// the rest. Comparison is on the raw type, lowercased: kino.pub answers `"3d"`
  /// where `MediaType.threeD` is `"3D"`.
  func preferringTypes(_ types: [MediaType]) -> [MediaItem] {
    guard !types.isEmpty else { return self }
    let preferred = Set(types.map { $0.rawValue.lowercased() })
    let (front, back) = reduce(into: ([MediaItem](), [MediaItem]())) { acc, item in
      if preferred.contains(item.type.lowercased()) {
        acc.0.append(item)
      } else {
        acc.1.append(item)
      }
    }
    return front + back
  }
}

public extension MediaItem {
  /// How this title should be presented. Ask this, never `type` directly.
  var presentation: MediaPresentationProfile {
    MediaPresentationProfile(type: type, genres: genres)
  }
}
