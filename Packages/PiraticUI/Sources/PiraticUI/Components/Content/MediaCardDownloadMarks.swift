//
//  MediaCardDownloadMarks.swift
//  PiraticUI
//
//  What a card's download glyph reads: which titles and episodes are on the device and
//  which are on their way (Sasha, 2026-12-03: «бейдж „загружено“ и статус на карточке
//  горизонтальной и постере обязательно надо, иконки достаточно»).
//
//  Coarse on purpose. It changes when a download starts, finishes or goes away, never on
//  a progress tick: every visible card reads it, and a ring per card redrawn four times a
//  second would cost a shelf its scroll. The app's `DownloadsCenter` writes it.
//

import SwiftUI
import Observation

@MainActor
@Observable
public final class MediaCardDownloadMarks {
  public static let shared = MediaCardDownloadMarks()

  public enum Mark: Equatable, Sendable {
    case downloading
    case downloaded
  }

  /// `"<title>"` for any file of a title, `"<title>|<season>|<episode>"` for one episode.
  private(set) var downloaded: Set<String> = []
  private(set) var downloading: Set<String> = []

  public init() {}

  /// One playable — an episode (season + number) or a film's video (season nil).
  public struct Entry: Hashable, Sendable {
    public let itemID: Int
    public let season: Int?
    public let video: Int?

    public init(itemID: Int, season: Int?, video: Int?) {
      self.itemID = itemID
      self.season = season
      self.video = video
    }
  }

  /// Replaces both sets; a no-op (no redraw) when nothing changed.
  public func update(downloaded: [Entry], downloading: [Entry]) {
    let done = Self.keys(for: downloaded)
    let going = Self.keys(for: downloading)
    if done != self.downloaded { self.downloaded = done }
    if going != self.downloading { self.downloading = going }
  }

  /// A poster asks for its title (`season` nil); an episode card for its episode.
  /// A title still downloading something shows that, over what has finished.
  public func mark(itemID: Int, season: Int?, video: Int?) -> Mark? {
    let key = season.map { Self.episodeKey(itemID, $0, video) } ?? "\(itemID)"
    if downloading.contains(key) { return .downloading }
    if downloaded.contains(key) { return .downloaded }
    return nil
  }

  private static func keys(for entries: [Entry]) -> Set<String> {
    var keys = Set<String>()
    for entry in entries {
      keys.insert("\(entry.itemID)")
      if let season = entry.season { keys.insert(episodeKey(entry.itemID, season, entry.video)) }
    }
    return keys
  }

  private static func episodeKey(_ id: Int, _ season: Int, _ video: Int?) -> String {
    "\(id)|\(season)|\(video.map(String.init) ?? "-")"
  }
}

/// The glyph a card wears for a download: the system's own symbols, white on the
/// artwork's shared badge plate. Downloaded is the filled circle the TV app's rows show;
/// on its way, the dotted one.
public struct MediaCardDownloadGlyph: View {
  let mark: MediaCardDownloadMarks.Mark

  public init(_ mark: MediaCardDownloadMarks.Mark) {
    self.mark = mark
  }

  public var body: some View {
    Image(systemName: mark == .downloaded ? "arrow.down.circle.fill" : "arrow.down.circle.dotted")
      .font(.caption.weight(.semibold))
      .symbolRenderingMode(.hierarchical)
      .foregroundStyle(.white)
      .padding(3)
      .modifier(ArtworkBadgeBackground(shape: Circle(), tint: .black, opacity: 0.45))
      .accessibilityLabel(Text(mark == .downloaded ? "Downloaded" : "Downloading"))
  }
}
