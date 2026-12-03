//
//  BookmarkFoldersStore.swift
//  Piratic
//
//  The account's bookmark folders, kept across launches.
//
//  Opening a title used to fire `GET /v1/bookmarks` twice — once for the hero's folder
//  menu, once for the card menus on the same page — for a list that only changes when
//  the viewer creates or deletes a folder. Nothing on a detail page *needs* the call:
//  whether the title is bookmarked comes from the item payload (`MediaItem.bookmarks`)
//  and `BookmarkMembershipStore`; the folder list is only names for a menu.
//
//  So: detail pages read this store and never fetch. The screens that list folders
//  anyway (Library, Bookmarks, the sidebar) hand their result back with `adopt(_:)`,
//  and anything that creates or deletes a folder calls `reload(using:)`.
//

import Foundation
import KinoPubBackend
import PiraticLogging
import OSLog

@MainActor
final class BookmarkFoldersStore: ObservableObject {

  static let shared = BookmarkFoldersStore()

  /// How long a successful folder-list answer is reused by CW / Top Bookmarks / sidebar
  /// before another `/v1/bookmarks`. Menus still use `ensureLoaded` (cold / invalidate).
  static let freshness: TimeInterval = 5 * 60

  /// Last known folder list, in the order the server returned it. Restored from disk at
  /// launch so a cold detail page can draw a full folder menu without a request.
  @Published private(set) var folders: [Bookmark] = []

  private let defaults: UserDefaults
  private let defaultsKey = "com.soda.kinopub.bookmarkFolders"
  /// Set by `invalidate()` — the list on hand is known to be behind the account.
  private var needsRefresh = false
  /// Last successful network (or `adopt`) stamp. Disk restore leaves this nil so the
  /// first listing surface still asks once this process.
  private var fetchedAt: Date?
  private var inFlight: Task<[Bookmark]?, Never>?
  /// Bumped by every `invalidate()`: a load started before it answers without the change.
  private var generation = 0
  private var inFlightGeneration = 0

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    load()
  }

  /// Folders for a menu, fetching only when there is nothing to show (a cold install)
  /// or the list is known to be stale. Concurrent callers share the one request.
  @discardableResult
  func ensureLoaded(using service: VideoContentService) async -> [Bookmark] {
    guard folders.isEmpty || needsRefresh else { return folders }
    return await load(using: service)
  }

  /// CW / Top Bookmarks / sidebar: reuse until TTL expires or `invalidate`.
  @discardableResult
  func refreshIfStale(using service: VideoContentService) async -> [Bookmark] {
    if !folders.isEmpty,
       !needsRefresh,
       let fetchedAt,
       Date().timeIntervalSince(fetchedAt) < Self.freshness {
      return folders
    }
    return await load(using: service)
  }

  /// Fetch unconditionally — for right after a folder is created or removed. Never joins
  /// a load that started before the change: its answer would not have the new folder.
  @discardableResult
  func reload(using service: VideoContentService) async -> [Bookmark] {
    invalidate()
    return await load(using: service)
  }

  /// Shares a load already under way only when it started after the last change; an older
  /// one may finish, but its list is no longer adopted.
  private func load(using service: VideoContentService) async -> [Bookmark] {
    // No kino.pub session: no folders to ask for (Home without kino.pub asked, and
    // timed out, from the card menus' setup; 2026-12-03).
    guard (AppContext.shared.accessTokenService.token() as AccessToken?) != nil else { return folders }
    if let inFlight, inFlightGeneration == generation {
      _ = await inFlight.value
      return folders
    }
    let started = generation
    let task = Task<[Bookmark]?, Never> {
      do {
        return try await service.fetchBookmarks().items
      } catch {
        Logger.app.debug("Bookmark folders load failed: \(error)")
        return nil
      }
    }
    inFlight = task
    inFlightGeneration = started
    let fetched = await task.value
    if inFlight == task { inFlight = nil }
    // A failure keeps whatever we had — an empty menu is worse than a slightly old one —
    // and leaves `needsRefresh` set so the next caller tries again.
    if let fetched, started == generation { adopt(fetched) }
    return folders
  }

  /// Take the list from a screen that fetched it for its own reasons. Pass the raw
  /// server list, before any display filtering: a folder with no items is still a
  /// folder the viewer can add this title to.
  func adopt(_ fetched: [Bookmark]) {
    needsRefresh = false
    fetchedAt = Date()
    guard fetched != folders else { return }
    folders = fetched
    persist()
  }

  /// Mark the list stale after a mutation, without blanking the menus in the meantime.
  func invalidate() {
    needsRefresh = true
    generation &+= 1
  }

  func clear() {
    // A load already out answers for the account that is leaving: not adopted.
    generation &+= 1
    needsRefresh = false
    fetchedAt = nil
    folders = []
    defaults.removeObject(forKey: defaultsKey)
  }

  // MARK: - Persistence

  private func load() {
    guard let data = defaults.data(forKey: defaultsKey),
          let decoded = try? JSONDecoder().decode([Bookmark].self, from: data) else { return }
    folders = decoded
  }

  private func persist() {
    guard let data = try? JSONEncoder().encode(folders) else { return }
    defaults.set(data, forKey: defaultsKey)
  }
}
