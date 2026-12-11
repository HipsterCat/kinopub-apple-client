import Foundation

public struct Video: Codable, Hashable, Sendable {
  public let id: Int
  public let title: String
  public let thumbnail: String
  public let duration: Int
  public let tracks: Int
  public let number: Int
  public let ac3: Int
  public let audios: [VideoAudio]
  public var watched: Int
  /// Overwritten from the local watch store, same as `Episode.watching`.
  public var watching: EpisodeWatching
  public private(set) var subtitles: [Subtitle]
  public private(set) var files: [FileInfo]

  public mutating func applyPlaybackLinks(_ links: MediaLinks) {
    files = links.files
    if subtitles.isEmpty { subtitles = links.subtitles }
  }
}

public extension Video {
  /// Resume progress for this movie video (single source of truth for "watched / in progress").
  var watchProgress: WatchProgress {
    WatchProgress(position: Double(watching.time), duration: Double(duration))
  }
  /// "Finished" (watched to the credits).
  var isWatchedToEnd: Bool { watchProgress.isFinished }
  /// Single "watched" verdict: the explicit server flag OR watched-to-the-credits.
  var isWatched: Bool { watched > 0 || isWatchedToEnd }
}
