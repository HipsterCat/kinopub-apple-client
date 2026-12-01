//
//  MediaGenre.swift
//  
//
//  Created by Kirill Kunst on 28.07.2023.
//

import Foundation
import PiraticMedia

/// One of kino.pub's genres as its pickers list it (`config.json` → `filter.genres`,
/// `/v1/genres`). The **id** is kino.pub's, so filters still ask kino.pub by it; the
/// **title** is ours, from `genres.json` — «Отношения», not kino.pub's «Он и она»
/// (Sasha, 2026-12-01). An id the table does not know keeps kino.pub's word.
public struct MediaGenre: Codable, Hashable, Identifiable {
  /// Int, not String: the API sends `"id": 25`, so the old `String` declaration made
  /// every genre response fail to decode.
  public let id: Int
  /// Our full name in the app's language (`GenreVocabulary`), else kino.pub's.
  public let title: String
  /// Our genre id ("relationships", "music.jazz", or the label "exclusive"); nil when
  /// genres.json does not know the kino.pub id. Icons and anything else per genre key
  /// on this, never on a name.
  public let genreID: String?
  /// Which genre set this belongs to. `/v1/genres` answers `type` with the *set*
  /// (`movie` / `docu` / `tvshow` / `music`), not a content type — decoding it as
  /// `MediaType` failed the whole list for documentary and concert genres. Unknown
  /// sets decode as `nil` rather than failing the response.
  public let kind: GenreKind?

  public init(id: Int, title: String, kind: GenreKind? = nil) {
    self.id = id
    self.kind = kind
    let name = Self.ourName(id: id, title: title, kind: kind)
    self.genreID = name?.id
    self.title = name?.name.value(languageCode: MediaLanguage.current.rawValue) ?? title
  }

  /// genres.json's entry for a kino.pub id: a genre, or a label such as «Эксклюзив».
  private static func ourName(id: Int, title: String, kind: GenreKind?) -> (id: String, name: LocalizedName)? {
    if let label = GenreVocabulary.kinopubLabel(id: id) { return (label.id, label.name) }
    let domain: GenreDomain = kind == .music ? .music : .video
    guard let genre = GenreVocabulary.kinopub(id: id, title: title, domain: domain),
          genre.isMapped else { return nil }
    return (genre.id, genre.name)
  }

  private enum CodingKeys: String, CodingKey {
    case id, title, kind = "type"
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let kind = (try? container.decodeIfPresent(String.self, forKey: .kind)).flatMap { $0 }
      .flatMap(GenreKind.init(rawValue:))
    self.init(id: try container.decode(Int.self, forKey: .id),
              title: try container.decode(String.self, forKey: .title),
              kind: kind)
  }
}

/// The four genre sets kino.pub files genres under, and which content types use each —
/// `config.json` → `filter.types[].genres` (docs/providers/kinopub/references.md).
public enum GenreKind: String, Codable, CaseIterable, Hashable, Sendable {
  /// Films, series and 3D.
  case movie
  /// Documentary films and series.
  case docu
  case tvshow
  /// Concerts.
  case music

  public var contentTypes: [MediaType] {
    MediaType.allCases.filter { $0.genreKind == self }
  }
}

public extension MediaType {
  var genreKind: GenreKind {
    switch self {
    case .movie, .serial, .threeD: .movie
    case .documovie, .docuserial: .docu
    case .tvshow: .tvshow
    case .concert: .music
    }
  }
}
