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

  public init(titleID: Int, titleName: String, name: String?, streamURL: URL,
              userAgent: String?, sourceKey: String) {
    self.titleID = titleID
    self.titleName = titleName
    self.name = name
    self.streamURL = streamURL
    self.userAgent = userAgent
    self.sourceKey = sourceKey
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
