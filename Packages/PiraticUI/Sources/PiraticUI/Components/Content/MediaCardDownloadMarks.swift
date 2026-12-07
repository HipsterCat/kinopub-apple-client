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

  /// How far each download on its way has got, by the same keys; only ones past 0.
  /// Kept apart from the sets: only a card whose mark is `.downloading` reads it, so a
  /// progress tick redraws those few rings and no other card.
  private(set) var progress: [String: Double] = [:]

  /// Progress of the downloads on their way. A poster's value is its title's episodes
  /// together.
  public func update(progress entries: [(entry: Entry, progress: Double)]) {
    var values: [String: Double] = [:]
    var titles: [String: (sum: Double, count: Int)] = [:]
    for (entry, value) in entries {
      let title = "\(entry.itemID)"
      titles[title, default: (0, 0)].sum += value
      titles[title, default: (0, 0)].count += 1
      if let season = entry.season, value > 0 {
        values[Self.episodeKey(entry.itemID, season, entry.video)] = value
      }
    }
    for (title, total) in titles where total.sum > 0 {
      values[title] = total.sum / Double(total.count)
    }
    // Whole per-mille steps: finer ticks would not move a 17 pt ring.
    let rounded = values.mapValues { ($0 * 1000).rounded() / 1000 }
    if rounded != progress { progress = rounded }
  }

  /// How far the download a card speaks for has got; nil while nothing has come yet.
  public func progress(itemID: Int, season: Int?, video: Int?) -> Double? {
    let key = season.map { Self.episodeKey(itemID, $0, video) } ?? "\(itemID)"
    return progress[key]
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

/// The glyph a card wears for a download: on the device, `arrow.down.circle.fill`, a
/// white disc with the arrow dark in it; on its way, the real progress as a white ring
/// on a dark disc, and nothing at all until bytes arrive (Sasha, 2026-12-07: «здесь
/// прогресс надо а не рисовать сразу будто загружены… если нет прогресса то ничего»).
public struct MediaCardDownloadGlyph: View {
  let mark: MediaCardDownloadMarks.Mark
  let entry: MediaCardDownloadMarks.Entry?

  /// - Parameter entry: what the card speaks for, to read a download's progress by; nil
  ///   where only finished downloads are shown.
  public init(_ mark: MediaCardDownloadMarks.Mark, entry: MediaCardDownloadMarks.Entry? = nil) {
    self.mark = mark
    self.entry = entry
  }

  public var body: some View {
    switch mark {
    case .downloaded:
      Image(systemName: "arrow.down.circle.fill")
        .font(.body)
        .symbolRenderingMode(.palette)
        .foregroundStyle(.black.opacity(0.75), .white)
        .accessibilityLabel(Text("Downloaded"))
    case .downloading:
      if let entry {
        MediaCardDownloadProgressRing(entry: entry)
      }
    }
  }
}

/// The ring alone, so a progress tick redraws it and not the card around it.
private struct MediaCardDownloadProgressRing: View {
  let entry: MediaCardDownloadMarks.Entry
  @ScaledMetric(relativeTo: .body) private var side: CGFloat = 17

  var body: some View {
    if let value = MediaCardDownloadMarks.shared.progress(itemID: entry.itemID,
                                                          season: entry.season,
                                                          video: entry.video) {
      CircularProgressRing(progress: value, lineWidth: 2, color: .white, track: .white.opacity(0.3))
        .padding(2)
        .background(.black.opacity(0.55), in: Circle())
        .frame(width: side, height: side)
        .accessibilityElement()
        .accessibilityLabel(Text("Downloading"))
        .accessibilityValue(Text(value.formatted(.percent.precision(.fractionLength(0)))))
    }
  }
}
