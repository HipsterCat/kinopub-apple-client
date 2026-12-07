import CryptoKit
import Foundation

/// A concert's music from the worker's `GET /v1/music/concert` (Sasha, 2026-12-06: «а чего
/// обложку не вариант получить треков?… и артистов понять сможем и отличить музыкальную
/// группу, а значит выводить как актёров красиво»): each set-list song's Apple Music album
/// cover and link, the artist from MusicBrainz (a group or a person, with links), a group's
/// members with Wikidata photos, the MusicBrainz event and setlist.fm's page for the show.
/// Provider sheet: docs/providers/music.md.
public struct ConcertMusic: Sendable, Hashable {
  public struct Song: Sendable, Hashable {
    /// Apple Music's spelling of the song.
    public let title: String
    public let album: String?
    public let year: Int?
    /// The album cover, 600 px square.
    public let artwork: URL?
    public let appleMusic: URL?
  }

  public struct Artist: Sendable, Hashable {
    public enum Kind: String, Sendable { case group, person, other }
    public let name: String
    public let localizedName: String?
    public let kind: Kind?
    public let image: URL?
    public let musicBrainz: URL?
    public let setlistFm: URL?
    public let appleMusic: URL?
    public let spotify: URL?
    public let homepage: URL?
  }

  public struct Member: Sendable, Hashable, Identifiable {
    public var id: String { mbid }
    public let mbid: String
    public let name: String
    public let localizedName: String?
    /// MusicBrainz's instrument names in English («lead vocals», «bass guitar»).
    public let roles: [String]
    /// «1992», «2000-05».
    public let begin: String?
    public let end: String?
    public let isCurrent: Bool
    public let image: URL?
  }

  public struct Event: Sendable, Hashable {
    public let name: String
    public let date: String?
    public let place: String?
    public let area: String?
    public let musicBrainz: URL?
  }

  public struct Setlist: Sendable, Hashable {
    public let url: URL?
    public let date: String?
    public let venue: String?
    public let city: String?
    public let songs: [String]
  }

  /// The record this concert came out as (MusicBrainz release group) and what people make
  /// of it (scout #108): critics on Metacritic, Discogs' community, MusicBrainz's own rating
  /// only from five votes, ListenBrainz plays, Spotify popularity, a YouTube recording's views.
  public struct Release: Sendable, Hashable {
    public struct Score: Sendable, Hashable {
      /// On the source's own scale: Metacritic 0…100, Discogs and MusicBrainz 0…5, TheAudioDB 0…10.
      public let value: Double
      public let votes: Int?
      public let url: URL?
    }
    public struct Video: Sendable, Hashable {
      public let url: URL
      public let title: String?
      public let channel: String?
      public let views: Int?
      public let likes: Int?
    }
    public let title: String
    /// «2026-11-20», «2008».
    public let date: String?
    public let isLive: Bool
    public let cover: URL?
    public let musicBrainz: URL?
    public let metacritic: Score?
    public let discogs: Score?
    public let musicBrainzRating: Score?
    /// TheAudioDB's own score, only from five votes (the worker drops fewer).
    public let audioDB: Score?
    /// TheAudioDB's album page, also when it has no score yet.
    public let audioDBPage: URL?
    public let listens: Int?
    public let listeners: Int?
    public let spotify: URL?
    /// Spotify's own 0…100.
    public let spotifyPopularity: Int?
    public let video: Video?
    public let allMusic: URL?
    public let rateYourMusic: URL?

    /// The Metascore as the page's other critics' scores are kept.
    public var metacriticRating: ExternalRating? {
      metacritic.map { ExternalRating(kind: .metacritic, value: $0.value, votes: $0.votes, url: $0.url) }
    }
  }

  public let artist: Artist?
  public let members: [Member]
  public let event: Event?
  public let setlist: Setlist?
  /// One per track the app sent, in its order; nil where Apple Music has no match.
  public let songs: [Song?]
  public let release: Release?
}

public extension ConcertMusic {
  struct Link: Sendable, Hashable, Identifiable {
    public let name: String
    public let url: URL
    public var id: String { name }
  }

  /// The concert's music pages for the page's «Перейти в»: the show on setlist.fm, the event
  /// and the artist on MusicBrainz, the artist on Apple Music and Spotify, their own site.
  var links: [Link] {
    var links: [Link] = []
    func add(_ name: String, _ url: URL?) {
      guard let url, !links.contains(where: { $0.url == url }) else { return }
      links.append(Link(name: name, url: url))
    }
    add("setlist.fm", setlist?.url ?? artist?.setlistFm)
    add("MusicBrainz", event?.musicBrainz ?? artist?.musicBrainz)
    if event?.musicBrainz != nil, let artistPage = artist?.musicBrainz, let name = artist?.name {
      add("MusicBrainz · \(name)", artistPage)
    }
    add("Apple Music", artist?.appleMusic)
    add("Spotify", release?.spotify ?? artist?.spotify)
    add("Discogs", release?.discogs?.url)
    add("YouTube", release?.video?.url)
    add("AllMusic", release?.allMusic)
    add("Rate Your Music", release?.rateYourMusic)
    add("TheAudioDB", release?.audioDBPage)
    if let homepage = artist?.homepage { add(homepage.host() ?? homepage.absoluteString, homepage) }
    return links
  }
}

/// What the page asks with: kino.pub's «Artist / Show», the year and the songs in order.
public struct ConcertMusicQuery: Sendable, Hashable {
  public let artist: String
  public let show: String?
  public let year: Int?
  /// Every song of the setlist, an unnamed one as "", so the answer lines up by index.
  public let tracks: [String]

  public init(artist: String, show: String?, year: Int?, tracks: [String]) {
    self.artist = artist
    self.show = show
    self.year = year
    self.tracks = tracks
  }

  var items: [URLQueryItem] {
    var items = [URLQueryItem(name: "artist", value: artist)]
    if let show, !show.isEmpty { items.append(URLQueryItem(name: "show", value: show)) }
    if let year, year > 0 { items.append(URLQueryItem(name: "year", value: String(year))) }
    items += tracks.map { URLQueryItem(name: "track", value: $0) }
    return items
  }
}

public final class ConcertMusicClient: Sendable {
  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  /// The worker keeps a month; a day here.
  private static let ttl: TimeInterval = 60 * 60 * 24

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.client = client
    self.cache = cache
  }

  /// A digest of the whole query: up to 80 track names would overflow the cache's file
  /// name (255 bytes), and the file would never be written.
  static func cacheKey(_ items: [URLQueryItem]) -> String {
    // Each item as its own JSON pair, so a song named «A&track=B» never hashes like two songs.
    let pairs = items.map { [$0.name, $0.value ?? ""] }
    let data = (try? JSONEncoder().encode(pairs)) ?? Data()
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    return "concertMusic/3/" + digest
  }

  /// Drops the stored answer for this query, so the next `music(_:)` asks the worker again.
  public func forget(_ query: ConcertMusicQuery) async {
    await cache.remove(key: Self.cacheKey(query.items))
  }

  /// Nil when the worker could not be asked or knows nothing of the artist.
  public func music(_ query: ConcertMusicQuery) async -> ConcertMusic? {
    let artist = query.artist.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !artist.isEmpty, let base = configuration.proxyBaseURL,
          var components = URLComponents(url: base.appending(path: "v1/music/concert"), resolvingAgainstBaseURL: false)
    else { return nil }
    let items = query.items
    components.queryItems = items
    guard let url = components.url else { return nil }
    let key = Self.cacheKey(items)
    let entry = await cache.deduped(key: key, ttl: Self.ttl, serveStale: true) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let entry, let body = try? client.decode(ConcertMusicDTO.self, from: entry.payload) else { return nil }
    return body.model
  }
}

/// `/v1/music/concert`'s answer, as `src/music.js` writes it.
struct ConcertMusicDTO: Decodable {
  struct Links: Decodable {
    let musicbrainz: String?
    let setlistfm: String?
    let apple_music: String?
    let spotify: String?
    let homepage: String?
  }
  struct Artist: Decodable {
    let name: String
    let name_ru: String?
    let type: String?
    let image: String?
    let links: Links?
  }
  struct Member: Decodable {
    let name: String
    let name_ru: String?
    let mbid: String
    let roles: [String]?
    let begin: String?
    let end: String?
    let current: Bool?
    let image: String?
  }
  struct Event: Decodable {
    let name: String
    let date: String?
    let place: String?
    let area: String?
    let musicbrainz: String?
  }
  struct SetlistSong: Decodable { let name: String }
  struct Setlist: Decodable {
    let url: String?
    let date: String?
    let venue: String?
    let city: String?
    let songs: [SetlistSong]?
  }
  struct Track: Decodable {
    let title: String
    let album: String?
    let year: Int?
    let artwork: String?
    let apple_music: String?
  }
  let artist: Artist?
  let members: [Member]?
  let event: Event?
  let setlist: Setlist?
  let tracks: [Track?]?
  /// Optional enrichment: a release the app cannot read is dropped, never the whole answer.
  let release: Lossy<Release>?

  struct Lossy<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
  }

  struct Release: Decodable {
    struct Metacritic: Decodable { let url: String?; let score: Double; let votes: Int? }
    struct Discogs: Decodable { let url: String?; let average: Double?; let votes: Int? }
    struct Brainz: Decodable { let value: Double; let votes: Int? }
    struct Listens: Decodable { let listens: Int?; let listeners: Int? }
    struct Spotify: Decodable { let url: String?; let popularity: Int? }
    struct Video: Decodable {
      let url: String
      let title: String?
      let channel: String?
      let views: Int?
      let likes: Int?
    }
    struct Links: Decodable { let allmusic: String?; let rateyourmusic: String? }
    struct AudioDB: Decodable {
      struct Score: Decodable { let value: Double; let votes: Int? }
      let url: String?
      let score: Score?
    }
    let title: String?
    let date: String?
    let secondary: [String]?
    let cover: String?
    let musicbrainz: String?
    let metacritic: Metacritic?
    let discogs: Discogs?
    let musicbrainz_rating: Brainz?
    let listenbrainz: Listens?
    let spotify: Spotify?
    let video: Video?
    let links: Links?
    let audiodb: AudioDB?

    var model: ConcertMusic.Release {
      typealias Score = ConcertMusic.Release.Score
      return ConcertMusic.Release(
        title: title ?? "", date: date, isLive: secondary?.contains("Live") ?? false,
        cover: ConcertMusicDTO.url(cover), musicBrainz: ConcertMusicDTO.url(musicbrainz),
        metacritic: metacritic.flatMap { (1...100).contains($0.score) ? Score(value: $0.score, votes: $0.votes.flatMap { (0...10_000_000).contains($0) ? $0 : nil }, url: ConcertMusicDTO.url($0.url)) : nil },
        // The worker sends the link without an average below five voters.
        discogs: discogs.map { d in Score(value: d.average ?? 0, votes: d.votes, url: ConcertMusicDTO.url(d.url)) },
        musicBrainzRating: musicbrainz_rating.map { Score(value: $0.value, votes: $0.votes, url: ConcertMusicDTO.url(musicbrainz)) },
        audioDB: audiodb?.score.flatMap { score in
          (0.1...10).contains(score.value) ? Score(value: score.value, votes: score.votes, url: ConcertMusicDTO.url(audiodb?.url)) : nil
        },
        audioDBPage: ConcertMusicDTO.url(audiodb?.url),
        listens: listenbrainz?.listens, listeners: listenbrainz?.listeners,
        spotify: ConcertMusicDTO.url(spotify?.url), spotifyPopularity: spotify?.popularity,
        video: video.flatMap { v in
          ConcertMusicDTO.url(v.url).map {
            ConcertMusic.Release.Video(url: $0, title: v.title, channel: v.channel, views: v.views, likes: v.likes)
          }
        },
        allMusic: ConcertMusicDTO.url(links?.allmusic), rateYourMusic: ConcertMusicDTO.url(links?.rateyourmusic))
    }
  }

  var model: ConcertMusic {
    ConcertMusic(
      artist: artist.map { artist in
        ConcertMusic.Artist(
          name: artist.name, localizedName: artist.name_ru,
          kind: artist.type.map { ConcertMusic.Artist.Kind(rawValue: $0) ?? .other },
          image: Self.url(artist.image),
          musicBrainz: Self.url(artist.links?.musicbrainz), setlistFm: Self.url(artist.links?.setlistfm),
          appleMusic: Self.url(artist.links?.apple_music), spotify: Self.url(artist.links?.spotify),
          homepage: Self.url(artist.links?.homepage))
      },
      members: (members ?? []).map {
        ConcertMusic.Member(mbid: $0.mbid, name: $0.name, localizedName: $0.name_ru, roles: $0.roles ?? [],
                            begin: $0.begin, end: $0.end, isCurrent: $0.current ?? false, image: Self.url($0.image))
      },
      event: event.map {
        ConcertMusic.Event(name: $0.name, date: $0.date, place: $0.place, area: $0.area,
                           musicBrainz: Self.url($0.musicbrainz))
      },
      setlist: setlist.map {
        ConcertMusic.Setlist(url: Self.url($0.url), date: $0.date, venue: $0.venue, city: $0.city,
                             songs: ($0.songs ?? []).map(\.name))
      },
      songs: (tracks ?? []).map { track in
        track.map {
          ConcertMusic.Song(title: $0.title, album: $0.album, year: $0.year,
                            artwork: Self.url($0.artwork), appleMusic: Self.url($0.apple_music))
        }
      },
      release: release?.value.map(\.model))
  }

  fileprivate static func url(_ string: String?) -> URL? {
    guard let string, !string.isEmpty else { return nil }
    return URL(string: string)
  }
}
