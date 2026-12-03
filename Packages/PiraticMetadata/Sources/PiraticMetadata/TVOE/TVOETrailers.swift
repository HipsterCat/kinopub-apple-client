import Foundation

/// TVOE's trailers for a kino.pub title, from the worker (`/v1/trailers/tvoe?kinopub=`).
///
/// TVOE serves them as plain VOD HLS on its CDN (`hls.cdn.tvoe.live/videos/{id}/hls/0/
/// master.m3u8`): no token, H.264 + AAC, Russian audio, and it plays outside Russia —
/// so they play in our player like kino.pub's own trailer, with no YouTube resolve. The
/// worker finds them by id (kino.pub → TVOE card), never by a name search (scout finding #90).
public final class TVOETrailersClient: Sendable {
  private let configuration: MetadataConfiguration
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  /// The worker keeps an hour at the edge; trailers rarely change — a day here.
  private static let ttl: TimeInterval = 60 * 60 * 24

  public init(configuration: MetadataConfiguration,
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.configuration = configuration
    self.client = client
    self.cache = cache
  }

  /// The title's TVOE trailers, best first; empty when TVOE has none or the worker is away.
  public func trailers(kinopub: Int) async -> [TrailerRef] {
    guard kinopub > 0, let base = configuration.proxyBaseURL,
          var components = URLComponents(url: base.appending(path: "v1/trailers/tvoe"),
                                         resolvingAgainstBaseURL: false) else { return [] }
    components.queryItems = [URLQueryItem(name: "kinopub", value: String(kinopub))]
    guard let url = components.url else { return [] }
    let entry = await cache.deduped(key: "tvoe-trailers/\(kinopub)", ttl: Self.ttl) { [client] in
      (try? await client.getData(url: url)).map { MetadataCache.Entry(payload: $0) }
    }
    guard let entry, let body = try? client.decode(TVOETrailersDTO.self, from: entry.payload) else { return [] }
    return body.trailerRefs
  }
}

/// `{ tvoe, trailers: [{ id, name, duration, hls, thumbnail, published, language }] }`.
struct TVOETrailersDTO: Decodable {
  struct Trailer: Decodable {
    let id: String
    let name: String?
    let duration: Double?
    let hls: String
    let thumbnail: String?
    let published: String?
    let language: String?
  }
  let trailers: [Trailer]

  var trailerRefs: [TrailerRef] {
    trailers.compactMap { trailer in
      guard let stream = URL(string: trailer.hls), stream.scheme == "https" else { return nil }
      return TrailerRef(site: TrailerRef.tvoeSite, key: trailer.id, type: "Trailer", official: true,
                        language: trailer.language, name: trailer.name,
                        publishedAt: trailer.published.flatMap(Self.date),
                        streamURL: stream, stillURL: trailer.thumbnail.flatMap(URL.init(string:)))
    }
  }

  static func date(_ text: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withFullDate]
    if let day = formatter.date(from: String(text.prefix(10))) { return day }
    return nil
  }
}
