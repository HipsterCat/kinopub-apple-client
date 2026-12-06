//
//  CollectionCategory.swift
//  KinoPubBackend
//
//  How kino.pub's curated collections group into categories ("Кинофраншизы",
//  "Фильмографии режиссёров"…). The API has no such field: `/v1/collections` returns a
//  flat list. kpapp.link ships the grouping as a static page, `categories.html`, and
//  `collection-categories.json` is that page as data (38 categories, 531 collection
//  ids, captured 2026-09-27). The last one, "Другие", is kpapp's own catch-all.
//
//  A snapshot, so a collection created later is in no category until the file is
//  refreshed; callers treat "not listed" as "uncategorised", never as "missing".
//

import Foundation

public struct CollectionCategory: Decodable, Hashable, Sendable, Identifiable {
  public struct Entry: Decodable, Hashable, Sendable, Identifiable {
    /// The id `/v1/collections/view?id=` takes.
    public let id: Int
    public let title: String
  }

  public let title: String
  public let collections: [Entry]

  public var id: String { title }

  /// Every category in kpapp's order. Loaded once from the bundle.
  public static let catalog: [CollectionCategory] = {
    struct File: Decodable { let categories: [CollectionCategory] }
    guard let url = Bundle.module.url(forResource: "collection-categories", withExtension: "json"),
          let data = try? Data(contentsOf: url),
          let file = try? JSONDecoder().decode(File.self, from: data)
    else { return [] }
    return file.categories
  }()

  /// The category a collection is filed under, if the snapshot lists it.
  public static func containing(collectionID: Int) -> CollectionCategory? {
    byCollectionID[collectionID]
  }

  /// The collection's name as the snapshot spells it. Sasha renamed collections there on
  /// purpose («Шедевры Pixar», «Динозавры»…): where it lists one, that name wins over
  /// kino.pub's own (2026-12-03).
  public static func title(forCollectionID id: Int) -> String? {
    titleByCollectionID[id]
  }

  /// The name to show for a kino.pub collection wherever it comes from (the API, the worker's
  /// copy of the list): the snapshot's when it lists the id, otherwise kino.pub's own with its
  /// typography fixed (a spaced hyphen becomes a dash: «Фильмы - головоломки» → «Фильмы —
  /// головоломки»). Sasha, 2026-12-06: the worker's copy showed kino.pub's raw names.
  public static func displayTitle(forCollectionID id: Int, serverTitle: String) -> String {
    title(forCollectionID: id) ?? typeset(serverTitle)
  }

  static func typeset(_ title: String) -> String {
    title
      .replacingOccurrences(of: " - ", with: " — ")
      .replacingOccurrences(of: " -- ", with: " — ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static let titleByCollectionID: [Int: String] = {
    var map: [Int: String] = [:]
    for category in catalog {
      for entry in category.collections where map[entry.id] == nil && !entry.title.isEmpty {
        map[entry.id] = entry.title
      }
    }
    return map
  }()

  private static let byCollectionID: [Int: CollectionCategory] = {
    var map: [Int: CollectionCategory] = [:]
    for category in catalog {
      for entry in category.collections where map[entry.id] == nil {
        map[entry.id] = category
      }
    }
    return map
  }()
}
