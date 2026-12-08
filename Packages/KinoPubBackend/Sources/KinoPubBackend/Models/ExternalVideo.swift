//
//  ExternalVideo.swift
//  KinoPubBackend
//
//  A video about a title that lives somewhere else — a YouTube trailer, teaser or clip —
//  played in our own player. The player opens a trailer's `trailerURL`, so this is a
//  trailer with the stream resolved for it; it reports nothing (trailer mode) and borrows
//  the title's id so the info panel and window title describe the right film.
//

import Foundation

public struct ExternalVideo: PlayableItem, Sendable {
  /// The title this video is about.
  public let titleID: Int
  public let titleName: String
  /// The video's own name («Official Trailer»), when it has one.
  public let name: String?
  /// What AVPlayer opens: an HLS master.
  public let streamURL: URL
  /// Sent with every playlist and segment request — the stream was issued to this client.
  public let userAgent: String?
  /// Where the video comes from, e.g. its YouTube id — what makes two of them the same.
  public let sourceKey: String
  /// False for a progressive file (soap4.me's MP4): the player opens it as is, with no
  /// HLS master to filter.
  public let isHLS: Bool
  /// Where the provider says the viewer stopped, seconds; the stream opens there.
  public let resumeAt: TimeInterval?
  /// Set when the provider keeps the viewer's progress (soap4.me: `soap4me/{sid}/{s}/{e}/{eid}`):
  /// the player reports its position under it every ~30 s, on close and at the end.
  public let progressKey: String?
  /// The video's own page where it lives (its YouTube page, the show on soap4.me): what the
  /// player's Share hands out. Nil shares the title's page instead.
  public let pageURL: URL?

  public init(titleID: Int, titleName: String, name: String?, streamURL: URL,
              userAgent: String?, sourceKey: String, isHLS: Bool = true,
              resumeAt: TimeInterval? = nil, progressKey: String? = nil, pageURL: URL? = nil) {
    self.titleID = titleID
    self.titleName = titleName
    self.name = name
    self.streamURL = streamURL
    self.userAgent = userAgent
    self.sourceKey = sourceKey
    self.isHLS = isHLS
    self.resumeAt = resumeAt
    self.progressKey = progressKey
    self.pageURL = pageURL
  }

  public var id: Int { titleID }
  public var files: [FileInfo] { [] }
  public var trailer: Trailer? { Trailer(id: 0, file: "", url: streamURL.absoluteString) }
  public var metadata: WatchingMetadata { WatchingMetadata(id: titleID) }
  public var subtitles: [Subtitle] { [] }

  /// «Film — Official Trailer», or the film alone.
  public var displayTitle: String {
    let film = titleName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return film }
    return film.isEmpty ? name : "\(film) — \(name)"
  }
}
