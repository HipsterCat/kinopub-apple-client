//
//  PlaybackVariant.swift
//  KinoPubBackend
//
//  The *same* film, encoded differently: 24 fps / 48 fps, colour / black-and-white,
//  theatrical / director's cut.
//
//  kino.pub ships these as the `videos` array of a `subtype: "multi"` movie — several
//  entries with `snumber: 0`, their own `id`, and a human name in `title` ("24 fps").
//  Until now only `videos.first` was ever read, so a title with two versions played one
//  of them and the other was unreachable.
//
//  A variant is a `PlayableItem`, like `Episode` is, and for the same reason: the rail
//  that lists them and the player that opens them should not care which of the two they
//  were handed. It carries its parent's id and title the way `Episode` carries
//  `mediaId` / `seriesTitle` — the API sends the video with none of that context.
//
//  Not a season, and not an episode. Real episodes live under `seasons`; these must
//  never reach that rail as siblings of them.
//

import Foundation

public struct PlaybackVariant: Identifiable, Hashable, Sendable {
  public let video: Video
  /// The card this video belongs to — what `watching` is reported against. Usually the
  /// page's own item; for the 3D copy of a film it is the 3D card
  /// (`MediaItem.otherCopies`, docs/engineering/film-copies.md).
  public let mediaId: Int
  public let movieTitle: String
  /// The whole label when kino.pub's own name cannot say it: «3D», «2D», «3D · 48 fps» for
  /// a film whose other copy is a separate card. Wins over the video's title (a single
  /// video's title is often just the film's name again). Nil for ordinary versions.
  public let edition: String?

  public init(video: Video, mediaId: Int, movieTitle: String, edition: String? = nil) {
    self.video = video
    self.mediaId = mediaId
    self.movieTitle = movieTitle
    self.edition = edition
  }

  public var id: Int { video.id }
  public var number: Int { video.number }
  public var duration: Int { video.duration }
  public var thumbnail: String { video.thumbnail }
  public var watchProgress: WatchProgress { video.watchProgress }
  public var isWatched: Bool { video.isWatched }

  /// kino.pub names these well ("24 fps", "48 fps"), so the name is the label. The
  /// numbered fallback is for the rare payload that leaves it blank — "Version 2" still
  /// distinguishes it from its sibling, which is the whole job of this string.
  public var title: String {
    name ?? "Version \(video.number)"
  }

  /// The name kino.pub gave this version, or nil when it left `title` blank. The detail
  /// page's play buttons fall back to their own wording («Смотреть» / «Вторая версия»)
  /// rather than to the numbered placeholder above.
  public var name: String? {
    if let edition { return edition }
    let trimmed = video.title.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

extension PlaybackVariant: PlayableItem {
  public var files: [FileInfo] { video.files }
  public var trailer: Trailer? { nil }
  public var subtitles: [Subtitle] { video.subtitles }

  /// `video: number`, `season: nil` — the shape `MediaItem` already reports for a film.
  /// A variant is a different *video* of the same item, not a different item.
  public var metadata: WatchingMetadata {
    WatchingMetadata(id: mediaId, video: video.number, season: nil)
  }

  public var audioTracks: [AudioTrackInfo] { AudioTracks.catalog(video.audios) }
}
