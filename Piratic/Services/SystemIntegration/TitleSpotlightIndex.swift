//
//  TitleSpotlightIndex.swift
//  Piratic
//
//  Keeps the system's Spotlight index in step with the viewer's own titles: Continue
//  Watching, the watchlist, unfinished series, bookmarks and history — what Home and
//  Library show, never the whole catalogue (Apple: index what the person interacts with).
//

import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging
import PiraticUI
#if canImport(CoreSpotlight) && !os(tvOS)
import AppIntents
import CoreSpotlight
#endif

/// Posters copied to disk for the system. Spotlight shows a result's picture from its
/// index, so it has to be a file it can read; one small JPEG per indexed title, removed
/// with the title.
enum TitlePosterFiles {
  static var directory: URL {
    URL.applicationSupportDirectory.appending(path: "SpotlightPosters", directoryHint: .isDirectory)
  }

  static func file(for itemID: Int) -> URL {
    directory.appending(path: "\(itemID).jpg")
  }

  static func existingFile(for itemID: Int) -> URL? {
    let url = file(for: itemID)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  /// Downloads the card's cover once; a title already on disk keeps its file.
  static func ensure(itemID: Int, from remote: URL) async -> URL? {
    if let existing = existingFile(for: itemID) { return existing }
    do {
      let (data, response) = try await URLSession.shared.data(from: remote)
      guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let url = file(for: itemID)
      try data.write(to: url, options: .atomic)
      return url
    } catch {
      return nil
    }
  }

  static func removeAll(except keep: Set<Int>) {
    let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    for file in files {
      guard let id = Int(file.deletingPathExtension().lastPathComponent), !keep.contains(id) else { continue }
      try? FileManager.default.removeItem(at: file)
    }
  }
}

/// Writes the personal titles to Spotlight as `TitleEntity`s. Called whenever
/// `ContentStore` saves its rows; coalesced, and an unchanged set writes nothing.
@MainActor
final class TitleSpotlightIndex {
  static let shared = TitleSpotlightIndex()

  /// Past this many the index is a catalogue, not the viewer's titles.
  private static let limit = 300
  private static let indexName = "titles"

  private var pending: Task<Void, Never>?
  private var lastIndexed: [TitleEntity.ID: String] = [:]

  /// Re-reads the personal rows a moment after the last change: a refresh saves several
  /// rows in a burst, and one write is enough.
  func scheduleRefresh() {
#if canImport(CoreSpotlight) && !os(tvOS)
    pending?.cancel()
    pending = Task { [weak self] in
      try? await Task.sleep(for: .seconds(3))
      guard !Task.isCancelled else { return }
      await self?.refresh()
    }
#endif
  }

  /// Signed out: nothing of the last account stays searchable.
  func clear() {
#if canImport(CoreSpotlight) && !os(tvOS)
    pending?.cancel()
    lastIndexed = [:]
    let name = Self.indexName
    Task.detached(priority: .utility) {
      try? await CSSearchableIndex(name: name).deleteAllSearchableItems()
      TitlePosterFiles.removeAll(except: [])
    }
#endif
  }

#if canImport(CoreSpotlight) && !os(tvOS)
  private func refresh() async {
    let context = AppContext.shared
    let entities = Array(TitleEntityCatalog.personal(context: context).prefix(Self.limit))
    // Posters first, so each entity goes in with its picture.
    var withPosters: [TitleEntity] = []
    for var entity in entities {
      if entity.posterFile == nil, let id = entity.itemID, let remote = entity.coverURL {
        entity.posterFile = await TitlePosterFiles.ensure(itemID: id, from: remote)
      }
      withPosters.append(entity)
    }
    guard !Task.isCancelled else { return }

    let signature = Dictionary(uniqueKeysWithValues: withPosters.map {
      ($0.id, "\($0.name)|\($0.metaLine ?? "")|\($0.posterFile != nil)")
    })
    guard signature != lastIndexed else { return }
    let gone = Set(lastIndexed.keys).subtracting(signature.keys)
    let changed = withPosters.filter { lastIndexed[$0.id] != signature[$0.id] }
    let firstRun = lastIndexed.isEmpty
    lastIndexed = signature

    let index = CSSearchableIndex(name: Self.indexName)
    do {
      if firstRun {
        // What a previous launch indexed may hold titles no row has any more.
        try await index.deleteAllSearchableItems()
      } else if !gone.isEmpty {
        try await index.deleteAppEntities(identifiedBy: Array(gone), ofType: TitleEntity.self)
      }
      try await index.indexAppEntities(changed)
      TitlePosterFiles.removeAll(except: Set(withPosters.compactMap(\.itemID)))
      Logger.app.debug("Spotlight: indexed \(changed.count), removed \(gone.count), total \(withPosters.count)")
    } catch {
      Logger.app.error("Spotlight: indexing failed: \(error)")
    }
  }
#endif
}
