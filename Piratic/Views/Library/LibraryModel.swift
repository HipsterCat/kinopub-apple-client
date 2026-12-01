//
//  LibraryModel.swift
//  Piratic
//

import Foundation
import Combine
import KinoPubBackend
import PiraticMedia
import PiraticUI
import PiraticLogging
import OSLog

/// Owns the Library sidebar: which section is selected, and the bookmark folders
/// (with their counts) that follow the fixed sections. Section *contents* belong to
/// `LibrarySectionCatalog` — this type never fetches items.
@MainActor
final class LibraryModel: ObservableObject {

  @Published private(set) var folders: [Bookmark] = []
  /// Library always has a selection; `.watchlist` is the product default when there
  /// is nothing remembered or the remembered folder is gone.
  @Published var selection: LibrarySection = .watchlist
  @Published private(set) var foldersFailed = false
  @Published private(set) var foldersError: Error?

  /// New-folder alert state, driven from the sidebar's "Create bookmark" row.
  @Published var isCreatingFolder = false
  @Published var newFolderName = ""
  /// Rename alert: the folder being renamed, and the field.
  @Published var folderToRename: Bookmark?
  @Published var renameFolderName = ""
  /// Delete confirmation: the folder waiting on "Delete".
  @Published var folderToDelete: Bookmark?

  private let contentService: VideoContentService
  private let actionsService: UserActionsService
  private let authState: AuthState
  private let errorHandler: ErrorHandler
  private let store: ContentStore
  private let defaults: UserDefaults
  private var bag = Set<AnyCancellable>()

  private static let selectionKey = "libraryLastSection"
  /// The one section this model shows when a TV sidebar row is the Library section
  /// itself (Подписки, Недосмотрено, История, a folder): no list of sections beside it,
  /// and nothing remembered — the row is the selection.
  let pinned: LibrarySection?

  init(contentService: VideoContentService,
       actionsService: UserActionsService,
       authState: AuthState,
       errorHandler: ErrorHandler,
       store: ContentStore = AppContext.shared.contentStore,
       defaults: UserDefaults = .standard,
       pinned: LibrarySection? = nil) {
    self.pinned = pinned
    self.contentService = contentService
    self.actionsService = actionsService
    self.authState = authState
    self.errorHandler = errorHandler
    self.store = store
    self.defaults = defaults
    if let pinned {
      selection = pinned
    } else if let saved = defaults.string(forKey: Self.selectionKey),
       let section = LibrarySection(persistenceID: saved),
       // A remembered Downloads selection outlives the flag being turned off.
       section != .downloads || FeatureFlags.downloadsEnabled {
      selection = section
    }
  }

  // MARK: - Sidebar contents

  /// Every row the sidebar draws: Подписки, Продолжить, Все закладки, folders,
  /// История at the bottom.
  var sections: [LibrarySection] {
    LibrarySection.leadingFixed + folders.map { .folder($0.id) } + LibrarySection.trailingFixed
  }

  func title(for section: LibrarySection) -> String {
    if let fixed = section.fixedTitle { return fixed }
    guard case .folder(let id) = section else { return "" }
    return folders.first { $0.id == id }?.title ?? "Bookmarks".localized
  }

  /// Item count beside a sidebar row. A folder's number comes with the folder list.
  /// All Bookmarks is the sum of those — the same list, no second request. The other
  /// fixed sections stay blank: Subscriptions, Continue and History would each need
  /// their own fetch, and a first-page length would be a lie.
  func count(for section: LibrarySection) -> String? {
    switch section {
    case .folder(let id):
      guard let value = folders.first(where: { $0.id == id })?.count, !value.isEmpty else { return nil }
      return value
    case .allBookmarks:
      guard !folders.isEmpty else { return nil }
      return "\(folders.compactMap { Int($0.count) }.reduce(0, +))"
    case .watchlist, .unwatched, .history, .downloads:
      return nil
    }
  }

  /// The header's count: unwatched episodes on Following, the folder's own number,
  /// how many titles are unfinished on Continue, otherwise how many cards are on screen.
  func headerCount(for section: LibrarySection, cards: [MediaCard]) -> String? {
    switch section {
    case .watchlist:
      let left = cards.compactMap(\.unwatchedEpisodes).reduce(0, +)
      return UnwatchedEpisodesCountText(left).formatted()
    case .folder:
      let value = count(for: section)
      return (value?.isEmpty == false) ? value : (cards.isEmpty ? nil : "\(cards.count)")
    case .allBookmarks:
      let total = folders.compactMap { Int($0.count) }.reduce(0, +)
      return total > 0 ? "\(total)" : (cards.isEmpty ? nil : "\(cards.count)")
    case .unwatched, .history, .downloads:
      return cards.isEmpty ? nil : "\(cards.count)"
    }
  }

  /// The one label the section header draws. The count *is* the title — «156
  /// непросмотренных серий», not that phrase beside «Подписки». A folder is
  /// «Всего 694», Continue «14 недосмотрено», never the bare number. History day groups
  /// keep their own day name.
  func headerTitle(for section: LibrarySection, cards: [MediaCard]) -> String {
    switch section {
    case .unwatched:
      return cards.isEmpty ? title(for: section) : UnfinishedCountText(cards.count).formatted()
    case .folder, .allBookmarks:
      guard let raw = headerCount(for: section, cards: cards), let count = Int(raw) else {
        return title(for: section)
      }
      return TotalCountText(count).formatted()
    default:
      return headerCount(for: section, cards: cards) ?? title(for: section)
    }
  }

  func folder(with id: Int) -> Bookmark? {
    folders.first { $0.id == id }
  }

  // MARK: - Loading

  func load() async {
    guard authState.userState == .authorized else {
      subscribeForAuth()
      return
    }
    await refreshFolders()
  }

  func refreshFolders() async {
    do {
      // Unlike the item rows this is not cached: it is one cheap call, and we need it
      // live to know which folders even exist before drawing the sidebar.
      let fetched = try await contentService.fetchBookmarks().items
      // This screen needs the live list anyway, so hand it to the shared store — that is
      // what keeps detail pages and card menus off `/v1/bookmarks` entirely.
      BookmarkFoldersStore.shared.adopt(fetched)
      folders = fetched.recentlyUpdatedFirst()
      foldersFailed = false
      foldersError = nil
    } catch {
      Logger.app.debug("Library folders failed: \(error)")
      // Keep whatever we already knew rather than emptying the sidebar.
      foldersFailed = true
      foldersError = error
    }
    validateSelection()
  }

  /// A remembered folder can be deleted from another device between launches; fall
  /// back to the default rather than showing a section that no longer exists.
  private func validateSelection() {
    guard pinned == nil, case .folder(let id) = selection else { return }
    guard !folders.isEmpty || !foldersFailed else { return }
    if folders.contains(where: { $0.id == id }) == false {
      selection = .watchlist
    }
  }

  func select(_ section: LibrarySection) {
    selection = section
    guard pinned == nil else { return }
    defaults.set(section.persistenceID, forKey: Self.selectionKey)
  }

  // MARK: - Folder actions

  func promptNewFolder() {
    newFolderName = ""
    isCreatingFolder = true
  }

  func confirmNewFolder() {
    let title = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
    isCreatingFolder = false
    newFolderName = ""
    guard !title.isEmpty else { return }
    Task {
      do {
        let id = try await actionsService.createBookmarkFolder(title: title)
        store.invalidate(family: .bookmarks)
        await refreshFolders()
        // Land the user in the folder they just made — it is empty, and that is the
        // clearest confirmation that it exists.
        select(.folder(id))
      } catch {
        errorHandler.setError(error)
      }
    }
  }

  func promptRenameFolder(id: Int) {
    guard let folder = folder(with: id) else { return }
    folderToRename = folder
    renameFolderName = folder.title
  }

  func confirmRenameFolder() {
    let title = renameFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
    let folder = folderToRename
    folderToRename = nil
    renameFolderName = ""
    guard let folder, !title.isEmpty, title != folder.title else { return }
    Task {
      do {
        try await actionsService.renameBookmarkFolder(id: folder.id, title: title)
        store.invalidate(family: .bookmarks)
        await refreshFolders()
      } catch {
        errorHandler.setError(error)
      }
    }
  }

  func promptDeleteFolder(id: Int) {
    folderToDelete = folder(with: id)
  }

  func confirmDeleteFolder() {
    guard let folder = folderToDelete else { return }
    folderToDelete = nil
    deleteFolder(id: folder.id)
  }

  func deleteFolder(id: Int) {
    Task {
      do {
        try await actionsService.removeBookmarkFolder(id: id)
        if selection == .folder(id), pinned == nil {
          select(.watchlist)
        }
        store.invalidate(family: .bookmarks)
        await refreshFolders()
      } catch {
        errorHandler.setError(error)
      }
    }
  }

  private func subscribeForAuth() {
    authState.$userState.filter({ $0 == .authorized }).first().sink { [weak self] _ in
      Task { await self?.load() }
    }.store(in: &bag)
  }
}
