//
//  TitleEntity.swift
//  Piratic
//
//  A kino.pub title as the system sees it: Spotlight results, Siri, Shortcuts and
//  Siri Suggestions. See docs/engineering/siri-spotlight.md for the Apple guidance
//  this follows (App Intents `IndexedEntity` + `OpenIntent`, WWDC24/25/26).
//

import AppIntents
import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticUI
#if canImport(CoreSpotlight) && !os(tvOS)
import CoreSpotlight
import UniformTypeIdentifiers
#endif

/// One title — a film or a series — by its kino.pub id. Worded the way the catalogue's
/// list rows word it (`MediaCard.listMetaLine`), with the poster the rows paint.
///
/// The poster is a **local file** (`TitlePosterFiles`): Spotlight draws a result's picture
/// from its index, not from the network, so a remote URL shows a blank plate.
struct TitleEntity: AppEntity, Sendable {
  static let typeDisplayRepresentation = TypeDisplayRepresentation(
    name: LocalizedStringResource("SystemTitle_Type", defaultValue: "Title"))
  static let defaultQuery = TitleEntityQuery()

  /// The kino.pub item id, as text: what every link and intent carries.
  let id: String
  let name: String
  /// Original and alternative names, so an English query finds a Russian card.
  let alternateNames: [String]
  /// «Сериал · 2025 · Триллер» — `MediaCard.listMetaLine`.
  let metaLine: String?
  let synopsis: String?
  let isSeries: Bool
  let year: Int?
  /// The cover the catalogue paints (`MediaCard.coverURL`), copied to `posterFile`.
  let coverURL: URL?
  /// Where the poster was copied for the system; nil until it has been fetched once.
  var posterFile: URL?

  var itemID: Int? { Int(id) }

  /// The poster's bytes for the index: Spotlight runs outside the app and cannot read a
  /// file in its container, so the picture travels inside the item.
  var posterData: Data? { posterFile.flatMap { try? Data(contentsOf: $0) } }

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(
      title: "\(name)",
      subtitle: metaLine.map { "\($0)" },
      image: posterData.map { DisplayRepresentation.Image(data: $0) })
  }

  /// A series known only from one of its episode cards: the series' name, «Сериал» and
  /// the year, never the episode.
  init(episodeCard card: MediaCard) {
    id = String(card.itemID)
    name = card.title
    alternateNames = card.searchNames.filter { $0 != card.title }
    let parts = [card.isSeries ? String(localized: "Kind_series_One") : nil, card.year.map(String.init)]
      .compactMap { $0 }
    metaLine = parts.isEmpty ? nil : parts.joined(separator: " · ")
    synopsis = nil
    isSeries = card.isSeries
    year = card.year
    coverURL = URL(string: card.coverURL)
    posterFile = TitlePosterFiles.existingFile(for: card.itemID)
  }

  init(card: MediaCard, posterFile: URL? = nil) {
    id = String(card.itemID)
    name = card.title
    alternateNames = card.searchNames.filter { $0 != card.title }
    metaLine = card.listMetaLine
    synopsis = card.overview
    isSeries = card.isSeries
    year = card.year
    coverURL = URL(string: card.coverURL)
    self.posterFile = posterFile ?? TitlePosterFiles.existingFile(for: card.itemID)
  }
}

#if canImport(CoreSpotlight) && !os(tvOS)
extension TitleEntity: IndexedEntity {
  /// What Spotlight matches and draws. Title, subtitle and picture come from
  /// `displayRepresentation` (Spotlight prefers it); the set adds what it cannot carry:
  /// the other names to match on, the synopsis, the year and the kind.
  var attributeSet: CSSearchableItemAttributeSet {
    let set = CSSearchableItemAttributeSet(contentType: .movie)
    set.title = name
    set.displayName = name
    set.alternateNames = alternateNames
    set.contentDescription = metaLine
    set.keywords = alternateNames + [name]
    if let synopsis { set.comment = synopsis }
    set.thumbnailData = posterData
    if let year, let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: year)) {
      set.contentCreationDate = date
    }
    return set
  }
}
#endif

// MARK: - Query

/// How the system turns an id or a spoken name back into a title. Reads what the app
/// already holds first — the personal rows and the records behind them — and asks
/// kino.pub only for what it has never seen.
struct TitleEntityQuery: EntityStringQuery {
  func entities(for identifiers: [TitleEntity.ID]) async throws -> [TitleEntity] {
    var found: [TitleEntity] = []
    for identifier in identifiers {
      guard let id = Int(identifier) else { continue }
      if let known = await TitleEntityCatalog.entity(itemID: id) {
        found.append(known)
      } else if let fetched = try? await TitleEntityCatalog.fetch(itemID: id) {
        found.append(fetched)
      }
    }
    return found
  }

  /// Siri's «Продолжить Декстер»: the viewer's own titles first, then the catalogue.
  func entities(matching string: String) async throws -> [TitleEntity] {
    let local = await TitleEntityCatalog.personal().filter { entity in
      ([entity.name] + entity.alternateNames).contains { $0.localizedStandardContains(string) }
    }
    guard local.isEmpty else { return local }
    return try await TitleEntityCatalog.search(string)
  }

  /// What Shortcuts and Siri offer before anything is typed: Continue Watching, then
  /// the watchlist.
  func suggestedEntities() async throws -> [TitleEntity] {
    Array(await TitleEntityCatalog.personal().prefix(20))
  }
}

// MARK: - Catalog

/// The titles the viewer has something to do with, read from `ContentStore` — the same
/// rows Home and Library paint, so the system offers what the app shows.
@MainActor
enum TitleEntityCatalog {
  /// Order is priority: what to resume, what is followed or bookmarked, what was watched.
  static let personalRows: [RowKey] = [.continueWatching, .watchlist, .unfinishedSerials,
                                       .allBookmarks, .history]

  /// One entity per title across the personal rows (and bookmark folders), worded from
  /// the title's record rather than an episode card.
  static func personal(context: AppContext = .shared) -> [TitleEntity] {
    let store = context.contentStore
    let folderKeys = store.rows.keys.filter { if case .folder = $0 { true } else { false } }
    var seen = Set<Int>()
    var entities: [TitleEntity] = []
    for key in personalRows + folderKeys {
      for card in store.cards(key) where !card.opensCollection && card.itemID > 0 {
        guard seen.insert(card.itemID).inserted else { continue }
        if let titleCard = titleCard(for: card, context: context) {
          entities.append(TitleEntity(card: titleCard))
        } else {
          // An episode card whose series nothing else holds (Continue Watching from
          // another device): its name and kind, without the episode's wording.
          entities.append(TitleEntity(episodeCard: card))
        }
      }
    }
    return entities
  }

  static func entity(itemID: Int, context: AppContext = .shared) -> TitleEntity? {
    titleCard(itemID: itemID, context: context).map { TitleEntity(card: $0) }
  }

  static func fetch(itemID: Int, context: AppContext = .shared) async throws -> TitleEntity {
    let item = try await context.contentService.fetchDetails(for: String(itemID)).item
    return TitleEntity(card: MediaCard(item))
  }

  static func search(_ query: String, context: AppContext = .shared) async throws -> [TitleEntity] {
    let page = try await context.contentService.search(query: query, page: 1, perPage: 10)
    return page.items.map { TitleEntity(card: MediaCard($0)) }
  }

  /// The title's own card for a row card: an episode card in Continue Watching words
  /// the episode, the system wants the series.
  private static func titleCard(for card: MediaCard, context: AppContext) -> MediaCard? {
    if card.video == nil, card.season == nil { return card }
    return titleCard(itemID: card.itemID, context: context)
  }

  /// A title's card from its record in the store, else from the payload the player or
  /// the title page last cached.
  private static func titleCard(itemID: Int, context: AppContext) -> MediaCard? {
    let ref = MediaRef(itemID: itemID, season: nil, number: nil)
    if let record = context.contentStore.records.record(for: ref) {
      return MediaCard(ref: ref, entity: record.entity, state: record.reported,
                       kinopubWideSpecified: record.kinopubWideSpecified)
    }
    if let listed = ListedItemCache.shared.item(id: itemID) {
      return MediaCard(listed)
    }
    return context.localProgressStore.snapshot(for: itemID).map { MediaCard($0) }
  }
}
