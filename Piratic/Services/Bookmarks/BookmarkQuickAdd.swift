//
//  BookmarkQuickAdd.swift
//  Piratic
//
//  Safari's Bookmark button: a press adds or removes at once, no menu (Sasha,
//  2026-12-06). The folder is the viewer's «Закладки», made in the system language on the
//  first add when the account has none. A banner at the bottom says where it went, and
//  its chevron opens Safari's Edit Bookmark sheet to move it (`EditBookmarkSheet`). Picking folders by hand stays in
//  the long press and in «…».
//

import Foundation
import SwiftUI
import KinoPubBackend
import PiraticUI

/// «Добавлено в Закладки ⌄» — the bottom banner after a one-press add.
struct BookmarkAddedBanner: Identifiable, Equatable {
  let id = UUID()
  let itemID: Int
  let folderID: Int
  let folderTitle: String
  /// Shown after a move from the banner itself: «Перенесено в …».
  var moved = false
  /// The device's own «Закладки» (`LocalBookmarkStore`): one list, so no folder menu.
  var isLocal = false
  /// «Удалено из Закладки»: the same banner after a press that took the title out, its words
  /// changing in place rather than a second toast elsewhere (Sasha, 2026-12-06).
  var removed = false
  /// The title, for the card at the top of «Изменить закладку». Stamped by whoever shows
  /// the banner (the page or the card menu); a banner the folder calls make carries over the
  /// one already on screen for the same title.
  var subject: BookmarkSubject?
}

/// What «Изменить закладку» shows of the title: Safari's site card, a poster here.
struct BookmarkSubject: Equatable {
  var title: String
  var year: Int?
  var posterURL: String?
}

extension BookmarkSubject {
  init(card: MediaCard) {
    self.init(title: card.title,
              year: card.releaseDate.map { Calendar.current.component(.year, from: $0) },
              posterURL: card.posterURL.isEmpty ? nil : card.posterURL)
  }

  init(item: MediaItem) {
    self.init(title: item.localizedTitle, year: item.year > 0 ? item.year : nil,
              posterURL: item.posters.medium.isEmpty ? nil : item.posters.medium)
  }

  init(local: LocalBookmark) {
    self.init(title: local.title, year: local.year, posterURL: local.posterURL)
  }
}

extension BookmarkAddedBanner {
  /// «Добавлено в» / «Перенесено в» / «Удалено из».
  var verb: String {
    (removed ? "Bookmark_RemovedFrom" : moved ? "Bookmark_MovedTo" : "Bookmark_AddedTo").localized
  }
}

@MainActor
enum BookmarkQuickAdd {

  /// The services a one-press toggle talks to.
  struct Services {
    var content: VideoContentService
    var actions: UserActionsService
    var contentStore: ContentStore

    @MainActor static var app: Services {
      let context = AppContext.shared
      return Services(content: context.contentService, actions: context.actionsService,
                      contentStore: context.contentStore)
    }
  }

  /// What the viewer's language calls the default folder (`Bookmarks` → «Закладки»).
  static var defaultFolderTitle: String { "Bookmarks".localized }

  /// The folder a one-press add goes to: one already called «Закладки» / «Bookmarks»
  /// (either language, so a folder made before switching language still counts).
  static func defaultFolder(in folders: [Bookmark]) -> Bookmark? {
    let names = Set([defaultFolderTitle, "Закладки", "Bookmarks"].map { normalized($0) })
    return folders.first { names.contains(normalized($0.title)) }
  }

  private static func normalized(_ title: String) -> String {
    title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  /// One press of Bookmarks. In any folder → out of every folder, with the «Убрано» HUD.
  /// In none → into «Закладки» (made first if missing), with the banner.
  /// `update` gets the membership each time it changes, including a put-back on failure.
  static func toggle(itemID: Int,
                     current: Set<Int>,
                     services: Services = .app,
                     update: @escaping @MainActor (Set<Int>) -> Void,
                     banner: @escaping @MainActor (BookmarkAddedBanner) -> Void,
                     onError: @escaping @MainActor (Error) -> Void) {
    if !current.isEmpty {
      remove(itemID: itemID, from: current, services: services, update: update, banner: banner, onError: onError)
      return
    }
    // Folder names are on hand almost always (restored from disk); only a cold install
    // asks before deciding, so it does not make a second «Закладки» next to kino.pub's.
    let known = BookmarkFoldersStore.shared.folders
    if let folder = defaultFolder(in: known) {
      add(itemID: itemID, to: folder, current: current, services: services,
          update: update, banner: banner, onError: onError)
      return
    }
    Task {
      let folders = known.isEmpty
        ? await BookmarkFoldersStore.shared.ensureLoaded(using: services.content)
        : known
      if let folder = defaultFolder(in: folders) {
        add(itemID: itemID, to: folder, current: current, services: services,
            update: update, banner: banner, onError: onError)
      } else {
        await createAndAdd(itemID: itemID, title: defaultFolderTitle, current: current,
                           services: services, update: update, banner: banner, onError: onError)
      }
    }
  }

  private static func add(itemID: Int, to folder: Bookmark, current: Set<Int>, services: Services,
                          update: @escaping @MainActor (Set<Int>) -> Void,
                          banner: @escaping @MainActor (BookmarkAddedBanner) -> Void,
                          onError: @escaping @MainActor (Error) -> Void) {
    let outcome = BookmarkFolderToggle.toggle(
      itemID: itemID, folderID: folder.id, current: current,
      service: services.content, contentStore: services.contentStore
    ) { previous, error in
      update(previous)
      onError(error)
    }
    update(outcome.folderIDs)
    banner(BookmarkAddedBanner(itemID: itemID, folderID: folder.id, folderTitle: folder.title))
  }

  private static func remove(itemID: Int, from current: Set<Int>, services: Services,
                             update: @escaping @MainActor (Set<Int>) -> Void,
                             banner: @escaping @MainActor (BookmarkAddedBanner) -> Void,
                             onError: @escaping @MainActor (Error) -> Void) {
    removeAll(itemID: itemID, from: current, services: services, update: update, onError: onError)
    banner(removedBanner(itemID: itemID, from: current))
  }

  /// «Удалено из Закладки»: the one folder's name, or «Закладки» when it was in several.
  static func removedBanner(itemID: Int, from folderIDs: Set<Int>) -> BookmarkAddedBanner {
    let folders = BookmarkFoldersStore.shared.folders
    let title = folderIDs.count == 1
      ? folders.first { $0.id == folderIDs.first }?.title ?? defaultFolderTitle
      : defaultFolderTitle
    return BookmarkAddedBanner(itemID: itemID, folderID: folderIDs.first ?? 0, folderTitle: title, removed: true)
  }

  /// Out of every folder in `current`: gone at once on screen, then one request per folder
  /// in turn. A folder kino.pub refused comes back alone — the ones it did let go stay
  /// gone, so no checkmark is left on a folder that no longer holds the title.
  static func removeAll(itemID: Int, from current: Set<Int>, services: Services = .app,
                        update: @escaping @MainActor (Set<Int>) -> Void,
                        onError: @escaping @MainActor (Error) -> Void) {
    guard !current.isEmpty else { return }
    let membership = BookmarkMembershipStore.shared
    membership.replace(itemID: itemID, folderIDs: [])
    update([])
    postChange(itemID: itemID, folderIDs: [])
    Task {
      var kept: Set<Int> = []
      var lastError: Error?
      for folderID in current.sorted() {
        do {
          try await services.content.toggleBookmark(itemId: itemID, folderId: folderID)
        } catch {
          kept.insert(folderID)
          lastError = error
        }
      }
      if kept.count < current.count {
        BookmarkFoldersStore.shared.invalidate()
        services.contentStore.invalidateBookmarkMembership()
      }
      // What the viewer did since (an add from another control) stays; refused folders return.
      let now = membership.folderIDs(for: itemID).union(kept)
      membership.replace(itemID: itemID, folderIDs: now)
      if now.isEmpty { membership.confirmToggle(itemID: itemID, folderID: current.first!, addedAt: nil) }
      if let lastError {
        update(now)
        postChange(itemID: itemID, folderIDs: now)
        onError(lastError)
      }
    }
  }

  /// A new folder with this title, and the title in it — the banner's «Новая папка» and
  /// the very first add on an account with no «Закладки».
  static func createAndAdd(itemID: Int, title: String, current: Set<Int>, services: Services = .app,
                           removingFrom oldFolderID: Int? = nil,
                           update: @escaping @MainActor (Set<Int>) -> Void,
                           banner: @escaping @MainActor (BookmarkAddedBanner) -> Void,
                           onError: @escaping @MainActor (Error) -> Void) async {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return }
    // A move into a new folder takes the same one-at-a-time slot as a move to an old one.
    if oldFolderID != nil {
      guard !movingItems.contains(itemID) else { return }
      movingItems.insert(itemID)
    }
    let finish: @MainActor () -> Void = { if oldFolderID != nil { movingItems.remove(itemID) } }
    do {
      let folderID = try await services.actions.createBookmarkFolder(title: title)
      try await services.content.toggleBookmark(itemId: itemID, folderId: folderID)
      NotificationPermission.shared.requestInContext()
      var next = BookmarkMembershipStore.shared.folderIDs(for: itemID, serverHint: current)
      next.insert(folderID)
      BookmarkMembershipStore.shared.replace(itemID: itemID, folderIDs: next)
      BookmarkMembershipStore.shared.confirmToggle(itemID: itemID, folderID: folderID, addedAt: Date())
      update(next)
      postChange(itemID: itemID, folderIDs: next)
      let shown = BookmarkAddedBanner(itemID: itemID, folderID: folderID, folderTitle: title,
                                      moved: oldFolderID != nil)
      if let oldFolderID, next.contains(oldFolderID) {
        // «Перенесено» once the old folder has let it go too.
        let outcome = BookmarkFolderToggle.toggle(
          itemID: itemID, folderID: oldFolderID, current: next,
          service: services.content, contentStore: services.contentStore,
          onSuccess: {
            finish()
            banner(shown)
          }
        ) { previous, error in
          finish()
          update(previous)
          onError(error)
        }
        update(outcome.folderIDs)
      } else {
        finish()
        banner(shown)
      }
      // The folder list itself changed: the one case that fetches it again.
      await BookmarkFoldersStore.shared.reload(using: services.content)
      services.contentStore.invalidateBookmarkMembership()
    } catch {
      finish()
      onError(error)
    }
  }

  /// The banner's folder pick: into `folder`, then — once kino.pub has taken it there —
  /// out of the one the banner names. A refused add leaves the title where it was.
  static func move(_ shown: BookmarkAddedBanner, to folder: Bookmark, services: Services = .app,
                   banner: @escaping @MainActor (BookmarkAddedBanner) -> Void,
                   onError: @escaping @MainActor (Error) -> Void) {
    guard folder.id != shown.folderID, !movingItems.contains(shown.itemID) else { return }
    // One move at a time per title: a second pick while the first is out would read the
    // first's unconfirmed membership and could take the title out of its only folder.
    movingItems.insert(shown.itemID)
    let finish: @MainActor () -> Void = { movingItems.remove(shown.itemID) }
    let removeSource: @MainActor () -> Void = {
      let now = BookmarkMembershipStore.shared.folderIDs(for: shown.itemID)
      guard now.contains(shown.folderID) else {
        finish()
        banner(BookmarkAddedBanner(itemID: shown.itemID, folderID: folder.id,
                                   folderTitle: folder.title, moved: true))
        return
      }
      _ = BookmarkFolderToggle.toggle(
        itemID: shown.itemID, folderID: shown.folderID, current: now,
        service: services.content, contentStore: services.contentStore,
        onSuccess: {
          finish()
          banner(BookmarkAddedBanner(itemID: shown.itemID, folderID: folder.id,
                                     folderTitle: folder.title, moved: true))
        }
      ) { _, error in
        finish()
        onError(error)
      }
    }
    let current = BookmarkMembershipStore.shared.folderIDs(for: shown.itemID)
    if current.contains(folder.id) {
      removeSource()
      return
    }
    _ = BookmarkFolderToggle.toggle(
      itemID: shown.itemID, folderID: folder.id, current: current,
      service: services.content, contentStore: services.contentStore,
      onSuccess: removeSource
    ) { _, error in
      finish()
      onError(error)
    }
  }

  /// «Изменить закладку»'s ✓: the title ends up in `folder` alone, Safari's one location.
  /// Into it first; only once kino.pub holds it there, out of every other folder, one
  /// request at a time. A folder kino.pub refused to let go keeps the title (and its check).
  static func relocate(itemID: Int, to folder: Bookmark, services: Services = .app,
                       banner: @escaping @MainActor (BookmarkAddedBanner) -> Void,
                       onError: @escaping @MainActor (Error) -> Void) {
    let membership = BookmarkMembershipStore.shared
    let current = membership.folderIDs(for: itemID)
    guard !movingItems.contains(itemID),
          !(current.contains(folder.id) && current.count == 1) else { return }
    movingItems.insert(itemID)
    let finish: @MainActor () -> Void = { movingItems.remove(itemID) }
    let moved = BookmarkAddedBanner(itemID: itemID, folderID: folder.id, folderTitle: folder.title, moved: true)
    let dropOthers: @MainActor () -> Void = {
      let now = membership.folderIDs(for: itemID)
      let leave = now.subtracting([folder.id])
      guard !leave.isEmpty else {
        finish()
        banner(moved)
        return
      }
      membership.replace(itemID: itemID, folderIDs: now.subtracting(leave))
      postChange(itemID: itemID, folderIDs: now.subtracting(leave))
      Task {
        var kept: Set<Int> = []
        var lastError: Error?
        for folderID in leave.sorted() {
          do {
            try await services.content.toggleBookmark(itemId: itemID, folderId: folderID)
            membership.confirmToggle(itemID: itemID, folderID: folderID, addedAt: nil)
          } catch {
            kept.insert(folderID)
            lastError = error
          }
        }
        BookmarkFoldersStore.shared.invalidate()
        services.contentStore.invalidateBookmarkMembership()
        let after = membership.folderIDs(for: itemID).union(kept)
        membership.replace(itemID: itemID, folderIDs: after)
        postChange(itemID: itemID, folderIDs: after)
        finish()
        if let lastError { onError(lastError) } else { banner(moved) }
      }
    }
    if current.contains(folder.id) {
      dropOthers()
      return
    }
    _ = BookmarkFolderToggle.toggle(
      itemID: itemID, folderID: folder.id, current: current,
      service: services.content, contentStore: services.contentStore,
      onSuccess: dropOthers
    ) { _, error in
      finish()
      onError(error)
    }
  }

  /// Titles with a banner move still out (`move`).
  private static var movingItems: Set<Int> = []
  /// A move still out: removing now would race its add/remove pair.
  static func isMoving(_ itemID: Int) -> Bool { movingItems.contains(itemID) }

  private static func postChange(itemID: Int, folderIDs: Set<Int>) {
    NotificationCenter.default.post(name: .bookmarkMembershipDidChange, object: nil,
                                    userInfo: [BookmarkFolderToggle.itemIDKey: itemID,
                                               BookmarkFolderToggle.folderIDsKey: folderIDs])
  }
}

// MARK: - Banner

extension View {
  /// The one-press add's banner at the bottom of the page: «Добавлено в Закладки ⌄», the
  /// chevron opening «Изменить закладку» (`EditBookmarkSheet`) to move it, make a folder or
  /// take it out. tvOS shows the same words without the sheet (focus would have to leave
  /// the button the viewer pressed); folders there are the long press.
  func bookmarkAddedBanner(_ banner: Binding<BookmarkAddedBanner?>,
                           onError: @escaping @MainActor (Error) -> Void) -> some View {
    modifier(BookmarkAddedBannerModifier(item: banner, onError: onError))
  }
}

private struct BookmarkAddedBannerModifier: ViewModifier {
  @Binding var item: BookmarkAddedBanner?
  var onError: @MainActor (Error) -> Void
  @State private var visible: BookmarkAddedBanner?
  @State private var dismissTask: Task<Void, Never>?
  /// «Изменить закладку» open from the chevron; the banner waits for it.
  @State private var editing: BookmarkAddedBanner?

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .bottom) {
        ZStack {
          if let visible {
            bannerView(visible)
              .transition(.move(edge: .bottom).combined(with: .opacity))
          }
        }
        .padding(.bottom, Metrics.bottomInset)
        .padding(.horizontal, Metrics.sideInset)
      }
      .animation(.spring(duration: 0.35), value: visible)
      .onChange(of: item?.id) { _, _ in present(item) }
      .onChange(of: editing == nil) { _, closed in
        // Left alone while the sheet is open; the clock starts again once it closes.
        if closed { scheduleDismiss() } else { dismissTask?.cancel() }
      }
#if !os(tvOS)
      .sheet(item: $editing) { banner in
        EditBookmarkSheet(banner: banner, onBanner: { item = $0 }, onError: onError)
      }
#endif
#if os(iOS) || os(visionOS)
      .sensoryFeedback(.success, trigger: visible?.id) { _, id in id != nil && visible?.removed == false }
#endif
  }

  @ViewBuilder
  private func bannerView(_ banner: BookmarkAddedBanner) -> some View {
#if os(tvOS)
    plainBanner(banner)
#else
    // One view for added, moved and removed, so its words change in place.
    sheetBanner(banner)
#endif
  }

  /// Words only: tvOS, where the banner takes no focus.
  private func plainBanner(_ banner: BookmarkAddedBanner) -> some View {
    label(banner, chevron: false)
      .padding(.horizontal, Metrics.horizontalPadding)
      .padding(.vertical, Metrics.verticalPadding)
      .piraticGlass(in: Capsule())
      .allowsHitTesting(false)
  }

#if !os(tvOS)
  /// The chevron opens «Изменить закладку», Safari's Edit Bookmark sheet (Sasha,
  /// 2026-12-07), not a menu. The capsule takes its words' own width (`ViewThatFits`):
  /// a macOS menu button had sized its label once and cut «Удалено из Закладки».
  private func sheetBanner(_ banner: BookmarkAddedBanner) -> some View {
    Button {
      editing = banner
    } label: {
      // Full words when they fit the window; a very long folder name truncates instead
      // of pushing the capsule past the edges.
      ViewThatFits(in: .horizontal) {
        label(banner, chevron: !banner.removed).fixedSize()
        label(banner, chevron: !banner.removed)
      }
      .padding(.horizontal, Metrics.horizontalPadding)
      .padding(.vertical, Metrics.verticalPadding)
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .allowsHitTesting(!banner.removed) // not `.disabled`: that greys the words
    .accessibilityHint(banner.removed ? Text(verbatim: "") : Text("Edit Bookmark"))
    .piraticGlass(in: Capsule(), interactive: true)
    .shadow(color: .black.opacity(0.12), radius: 20, y: 4)
    .accessibilityIdentifier("piratic.bookmark.addedBanner")
  }
#endif

  private func label(_ banner: BookmarkAddedBanner, chevron: Bool) -> some View {
    HStack(spacing: Metrics.spacing) {
      Text(banner.verb)
        .foregroundStyle(.secondary)
        .contentTransition(.interpolate)
      Label(banner.folderTitle, systemImage: banner.removed ? "bookmark" : "bookmark.fill")
        .labelStyle(BannerFolderLabelStyle())
        .contentTransition(.interpolate)
      if chevron {
        Image(systemName: "chevron.down")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
          .transition(.opacity.combined(with: .scale(scale: 0.6)))
      }
    }
    .font(.body.weight(.semibold))
    .lineLimit(1)
    .foregroundStyle(Color.Piratic.text)
    .accessibilityElement(children: .combine)
  }

  private func present(_ banner: BookmarkAddedBanner?) {
    guard var banner else { return }
    // A banner from a folder call (moved, removed) keeps the title the page stamped.
    if banner.subject == nil, let shown = visible, shown.itemID == banner.itemID {
      banner.subject = shown.subject
    }
    visible = banner
    item = nil
    AccessibilityNotification.Announcement(
      "\(banner.verb) \(banner.folderTitle)"
    ).post()
    scheduleDismiss()
  }

  private func scheduleDismiss() {
    dismissTask?.cancel()
    dismissTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(Metrics.visibleSeconds))
      guard !Task.isCancelled, editing == nil else { return }
      visible = nil
    }
  }

  private enum Metrics {
    static let spacing: CGFloat = 6
    static let horizontalPadding: CGFloat = 18
    static let verticalPadding: CGFloat = 12
#if os(tvOS)
    static let bottomInset: CGFloat = 60
    static let sideInset: CGFloat = 80
#else
    static let bottomInset: CGFloat = 16
    static let sideInset: CGFloat = 16
#endif
    static let visibleSeconds: Double = 4
  }
}

/// The folder in the banner as Safari draws it: the glyph in the tint, the name beside it.
private struct BannerFolderLabelStyle: LabelStyle {
  // Spelled out: the app has a `Configuration` type of its own that shadows the alias.
  func makeBody(configuration: LabelStyleConfiguration) -> some View {
    HStack(spacing: 4) {
      configuration.icon
        .foregroundStyle(.tint)
        .imageScale(.small)
      configuration.title
    }
  }
}
