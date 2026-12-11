//
//  MediaCardContextMenus.swift
//  Piratic
//

import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

/// Single source of card context-menu items (ids, titles, icons, grouping).
/// Call sites pass handlers / folder state — missing pieces omit those rows.
@MainActor
enum MediaCardContextMenus {

  /// The "Add to Bookmarks" submenu — what the Home hero's Bookmark button opens.
  static let bookmarksMenuID = "bookmarks"
  /// Watched submenu — same shape as the detail page's «…» Mark as Watched menu.
  static let watchedMenuID = "watched"

  struct BookmarkFolderOption: Identifiable {
    let id: Int
    let title: String
    let isContaining: Bool
  }

  /// Series CW / watching card: Mark Episode · Season · Unwatched in Season · All.
  struct WatchedSubmenu {
    let season: Int
    let episode: Int
    let seasonCount: Int?
    let onMarkEpisode: () -> Void
    let onMarkSeason: () -> Void
    let onMarkUnwatchedInSeason: () -> Void
    let onMarkAllEpisodes: () -> Void
  }

  /// Full Home / Library / banner menu driven by optional handlers.
  static func entries(
    for card: MediaCard,
    surface: MediaCardContextSurface = .shelf,
    bookmarkFolders: [BookmarkFolderOption] = [],
    onPlay: (() -> Void)? = nil,
    onDownload: (() -> Void)? = nil,
    onGoToTitle: (() -> Void)? = nil,
    /// macOS only at call sites: an explicit standalone title window, never URL routing.
    onOpenInNewWindow: (() -> Void)? = nil,
    onToggleWatchlist: (() -> Void)? = nil,
    onToggleBookmarkFolder: ((Int) -> Void)? = nil,
    onCreateBookmarkFolder: (() -> Void)? = nil,
    /// Shown only while some folder holds the title: says plainly how to take it out.
    onRemoveFromBookmarks: (() -> Void)? = nil,
    /// Safari's one press: «Add to Bookmarks» into «Закладки», or «Remove from Bookmarks»
    /// out of every folder (`BookmarkQuickAdd`). With it the folder submenu reads «Add
    /// Bookmark to…», and it replaces `onRemoveFromBookmarks`.
    onQuickToggleBookmark: (() -> Void)? = nil,
    /// Whether any folder holds the title, from membership itself: the folder options can
    /// lag a folder just made. Nil reads it from `bookmarkFolders`.
    isBookmarked: Bool? = nil,
    onToggleWatched: (() -> Void)? = nil,
    /// When set (and the card is not already watched), Watched is a submenu like «…».
    watchedSubmenu: WatchedSubmenu? = nil,
    onHide: (() -> Void)? = nil,
    /// Admin only: the Change Images sheet for this title.
    onChangeImages: (() -> Void)? = nil,
    onOpenImageURL: ((URL) -> Void)? = nil,
    /// DEBUG menu rows — when empty, falls back to the card's painted artwork URL.
    debugImageURLs: [URL] = [],
    /// Whether the picture URL rows show (`imageURLRowsEnabled` by default).
    showsImageURLs: Bool = MediaCardContextMenus.imageURLRowsEnabled
  ) -> [MediaCardContextEntry] {
    // TODO(downloads): when `FeatureFlags.downloadsEnabled` ships, add Download here.
    var entries: [MediaCardContextEntry] = []
    var needsDivider = false

    func appendDivider() {
      if needsDivider {
        entries.append(.divider(id: "divider-\(entries.count)"))
      }
      needsDivider = false
    }

    func markGroup() {
      needsDivider = false
    }

    // MARK: Playback
    if let onPlay {
      appendDivider()
      entries.append(.action(MediaCardContextAction(
        id: "play",
        title: "Play".localized,
        systemImage: "play.fill",
        handler: onPlay
      )))
      markGroup()
         
    }
       
       // MARK: Navigation
       if let onDownload {
         appendDivider()
         entries.append(.action(MediaCardContextAction(
           id: "download",
           title: "Download",
           systemImage: "arrow.down",
           handler: onDownload
         )))
         markGroup()
       }
       
       // MARK: Watched
       // Series with a known S/E: dropdown like the detail «…» menu. Films / already
       // watched stay a single row ("Mark as New").
       if let watchedSubmenu, !card.isWatched {
         appendDivider()
         let episodeLabel = EpisodeText(
           season: watchedSubmenu.season,
           number: watchedSubmenu.episode,
           seasonCount: watchedSubmenu.seasonCount
         ).text(for: .contextMenu)
         let seasonLabel = SeasonText(watchedSubmenu.season)
           .formatted(MediaSurface.contextMenu.textLength)
         entries.append(.submenu(
           id: watchedMenuID,
           title: String(localized: "MediaAction_MarkWatchedMenu"),
           systemImage: "checkmark.circle",
           children: [
             MediaCardContextAction(
               id: "mark-episode-watched",
               title: "\("Mark Episode Watched".localized) · \(episodeLabel)",
               systemImage: "checkmark",
               handler: watchedSubmenu.onMarkEpisode
             ),
             MediaCardContextAction(
               id: "mark-season-watched",
               title: "\("Mark Season Watched".localized) · \(seasonLabel)",
               systemImage: "checkmark.circle",
               handler: watchedSubmenu.onMarkSeason
             ),
             MediaCardContextAction(
               id: "mark-unwatched-in-season",
               title: "Mark Unwatched in Season".localized,
               systemImage: "checkmark.circle",
               handler: watchedSubmenu.onMarkUnwatchedInSeason
             ),
             MediaCardContextAction(
               id: "mark-all-episodes-watched",
               title: "Mark All Episodes Watched".localized,
               systemImage: "checkmark.circle.fill",
               handler: watchedSubmenu.onMarkAllEpisodes
             )
           ],
           footer: []
         ))
         markGroup()
       } else if let onToggleWatched {
         appendDivider()
         entries.append(.action(MediaCardContextAction(
           id: "toggle-watched",
           title: (card.isWatched ? "Mark as New" : "Mark as Watched").localized,
           systemImage: card.isWatched ? "eye.slash" : "checkmark",
           handler: onToggleWatched
         )))
         markGroup()
       }

    // MARK: Navigation / Info
    if let onOpenInNewWindow {
      appendDivider()
      entries.append(.action(MediaCardContextAction(
        id: "open-in-new-window",
        title: "Open in New Window".localized,
        systemImage: "macwindow.on.rectangle",
        handler: onOpenInNewWindow
      )))
      markGroup()
    }
    if let onGoToTitle {
      appendDivider()
      let infoTitle: String
      if surface == .episodeRail {
        infoTitle = "Info".localized
      } else {
        infoTitle = (card.isSeries ? "Go to Show" : "Go to Movie").localized
      }
      entries.append(.action(MediaCardContextAction(
        id: surface == .episodeRail ? "info" : "go-to-title",
        title: infoTitle,
        systemImage: "info",
        handler: onGoToTitle
      )))
      markGroup()
    }

    // MARK: Library
    // Episode rail: bookmarks / Follow belong on the series, not one episode tile.
    let showBookmarks = surface != .episodeRail
      && (onToggleBookmarkFolder != nil || onCreateBookmarkFolder != nil || onQuickToggleBookmark != nil)
    // The local «Закладки» (no source, a TMDB page) is one list: no folders to pick.
    let showsFolderMenu = onToggleBookmarkFolder != nil || onCreateBookmarkFolder != nil
    // Follow is a series' alone; a film is kept with bookmarks (user's call, 2026-10-03).
    let onToggleFollow = surface != .episodeRail && card.isSeries ? onToggleWatchlist : nil
    // Read when the menu opens, not from the card: a follow toggled since the row was
    // built already counts.
    let isFollowing = onToggleFollow != nil
      && AppContext.shared.viewerState.state(for: card.ref, reported: card.reportedState).isFollowing == true
    let hasLibrary = onToggleFollow != nil || showBookmarks
    if hasLibrary {
      appendDivider()
      if let onToggleFollow {
        entries.append(.action(MediaCardContextAction(
          id: "toggle-watchlist",
          title: MediaActionCopy.followMenuTitle(isFollowing: isFollowing),
          systemImage: isFollowing ? "bell.slash" : "bell",
          handler: onToggleFollow
        )))
      }
      if showBookmarks {
        let children: [MediaCardContextAction]
        if let onToggleBookmarkFolder {
          children = bookmarkFolders.map { folder in
            MediaCardContextAction(
              id: "bookmark-folder-\(folder.id)",
              title: folder.title,
              systemImage: "folder",
              isSelection: true,
              isOn: folder.isContaining,
              handler: { onToggleBookmarkFolder(folder.id) }
            )
          }
        } else {
          children = []
        }
        let footer: [MediaCardContextAction]
        if let onCreateBookmarkFolder {
          footer = [
            MediaCardContextAction(
              id: "new-bookmark-folder",
              title: "New Folder".localized,
              systemImage: "folder.badge.plus",
              handler: onCreateBookmarkFolder
            )
          ]
        } else {
          footer = []
        }
        let isBookmarked = isBookmarked ?? bookmarkFolders.contains(where: \.isContaining)
        if let onQuickToggleBookmark {
          entries.append(.action(MediaCardContextAction(
            id: MediaCardContextEntry.quickBookmarkID,
            title: (isBookmarked ? "Remove from Bookmarks" : "Add to Bookmarks").localized,
            systemImage: isBookmarked ? "bookmark.slash" : "bookmark",
            role: isBookmarked ? .destructive : nil,
            handler: onQuickToggleBookmark
          )))
        }
        if showsFolderMenu {
          entries.append(.submenu(
            id: bookmarksMenuID,
            title: (onQuickToggleBookmark != nil ? "Add Bookmark to…" : "Add to Bookmarks").localized,
            systemImage: onQuickToggleBookmark != nil ? "folder.badge.plus" : "bookmark",
            children: children,
            footer: footer
          ))
        }
        if onQuickToggleBookmark == nil, let onRemoveFromBookmarks, isBookmarked {
          entries.append(.action(MediaCardContextAction(
            id: "remove-from-bookmarks",
            title: "Remove from Bookmarks".localized,
            systemImage: "bookmark.slash",
            role: .destructive,
            handler: onRemoveFromBookmarks
          )))
        }
      }
      markGroup()
    }


    // MARK: Destructive / CW
    if let onHide, surface != .episodeRail {
      appendDivider()
      entries.append(.action(MediaCardContextAction(
        id: "hide",
        title: String(localized: "Remove from Continue Watching"),
        systemImage: "trash",
        handler: onHide
      )))
      markGroup()
    }

    // MARK: Admin
    if let onChangeImages {
      appendDivider()
      entries.append(.action(MediaCardContextAction(
        id: "change-images",
        title: String(localized: "Change Images"),
        systemImage: "photo.on.rectangle",
        handler: onChangeImages
      )))
      markGroup()
    }

    // MARK: Image URLs
    // Where the card's pictures come from: DEBUG builds and any build with the admin
    // token (Sasha uses the Release/TestFlight app daily; the rows sat behind DEBUG and
    // «пропало опять» there, 2026-12-11). `MediaCardContextMenusTests` guards this.
    if showsImageURLs, let onOpenImageURL {
      let rows = debugImageURLs.isEmpty
        ? artworkURLRows(for: card, surface: surface)
        : debugImageURLs.map { (role: String?.none, url: $0) }
      if !rows.isEmpty {
        appendDivider()
        for (index, row) in rows.enumerated() {
          entries.append(imageURLEntry(index: index, role: row.role, url: row.url, open: onOpenImageURL))
        }
      }
    }

    return entries
  }

  /// Picture URL rows in card menus: always in DEBUG, in other builds for the admin (the
  /// one who can Change Images, so the one who needs to see where a picture came from).
  static var imageURLRowsEnabled: Bool {
#if DEBUG
    return true
#elseif os(tvOS)
    // No Copy on tvOS and its openers drop the URL: the rows would do nothing there.
    return false
#else
    return WorkerImageAdminTokenStore.isConfigured
#endif
  }

  /// Every picture the card can draw: the cover at rest first, then the hover / peek
  /// picture, then the cover's fallbacks (Sasha 2026-11-29: the row showed only the
  /// episode thumb when he wanted the cover's URL).
  static func artworkURLRows(for card: MediaCard,
                             surface: MediaCardContextSurface) -> [(role: String?, url: URL)] {
    let ladder = card.artworkLadder
    let preview = card.sneakPeekArtworkURL(surface: surface, images: AppContext.shared.metadataService.images)
    var rows: [(role: String?, url: URL)] = []
    func add(_ role: String, _ url: URL?) {
      guard let url, !rows.contains(where: { $0.url == url }) else { return }
      rows.append((role, url))
    }
    add(String(localized: "Image URL: Cover"), ladder.first)
    add(String(localized: "Image URL: Preview"), preview)
    for url in ladder.dropFirst() { add(String(localized: "Image URL: Fallback"), url) }
    return rows
  }

  /// One DEBUG picture row: a short URL that opens Open / Copy / Copy Source.
  static func imageURLEntry(index: Int, role: String?, url: URL,
                            open: @escaping (URL) -> Void) -> MediaCardContextEntry {
    var children = [
      MediaCardContextAction(id: "debug-image-url-\(index)-open",
                             title: String(localized: "Image URL: Open"),
                             systemImage: "safari",
                             handler: { open(url) })
    ]
#if !os(tvOS)
    children.append(MediaCardContextAction(id: "debug-image-url-\(index)-copy",
                                           title: String(localized: "Image URL: Copy"),
                                           systemImage: "document.on.document",
                                           handler: { copyToPasteboard(url.absoluteString) }))
    // Worker routes carry the original picture as `src=` (kino.pub thumb / wide).
    if let source = URLComponents(url: url, resolvingAgainstBaseURL: false)?
      .queryItems?.first(where: { $0.name == "src" })?.value, !source.isEmpty {
      children.append(MediaCardContextAction(id: "debug-image-url-\(index)-copy-source",
                                             title: String(localized: "Image URL: Copy Source"),
                                             systemImage: "link",
                                             handler: { copyToPasteboard(source) }))
    }
#endif
    let short = shortImageURL(url)
    return .submenu(id: "debug-image-url-\(index)",
                    title: role.map { "\($0) · \(short)" } ?? short,
                    systemImage: "photo",
                    children: children,
                    footer: [])
  }

  /// `https://…workers.dev/img/cover/by/kinopub/113263?w=…` → `img/cover/by/k…/113263`:
  /// our worker's host and query dropped, the rest cut in the middle to `limit` characters.
  static func shortImageURL(_ url: URL, limit: Int = 30) -> String {
    let workerHosts = [AppContext.shared.metadataService.images.baseURL?.host, ImageHost.base?.host]
    var text: String
    if let host = url.host, workerHosts.contains(host) {
      text = String(url.path.drop(while: { $0 == "/" }))
    } else {
      text = url.absoluteString
      for prefix in ["https://", "http://", "www."] where text.hasPrefix(prefix) {
        text.removeFirst(prefix.count)
      }
    }
    guard text.count > limit, limit > 2 else { return text }
    let head = (limit - 1) / 2
    let tail = limit - 1 - head
    return "\(text.prefix(head))…\(text.suffix(tail))"
  }

  private static func copyToPasteboard(_ string: String) {
#if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
#elseif canImport(UIKit) && !os(tvOS)
    UIPasteboard.general.string = string
#endif
  }

  /// Explicit new-window action shared by every card surface. The request carries the
  /// listing already painted on the card, so the new scene has names and artwork at once.
  private static func newWindowAction(itemID: Int, knownItem: MediaItem?) -> (() -> Void)? {
#if os(macOS)
    let request = TitleWindowRequest(itemID: itemID, knownItem: knownItem)
    return { TitleWindow.open(request) }
#else
    return nil
#endif
  }

  /// A TMDB-only card (stand-in id, no kino.pub item): its page, Change Images for an admin
  /// (the worker keeps its picks by the stand-in id) and its pictures' URLs (Sasha,
  /// 2026-12-04: «а где здесь смена картинки»), and «Добавить в закладки» into the device's
  /// own list (2026-12-06). Nothing to play or mark.
  @MainActor
  static func externalEntries(for card: MediaCard,
                              surface: MediaCardContextSurface = .shelf,
                              menu: MediaCardMenuCoordinator,
                              onGoToTitle: @escaping () -> Void,
                              openURL: @escaping (URL) -> Void,
                              onQuickToggleBookmark: (() -> Void)? = nil,
                              isBookmarked: Bool? = nil) -> [MediaCardContextEntry] {
    // A TMDB title goes in the device's own «Закладки» unless the caller says otherwise.
    let local = onQuickToggleBookmark == nil ? LocalBookmark(card: card) : nil
    let knownItem = ExternalTitle(itemID: card.itemID)?.item(
      title: card.title,
      originalTitle: nil,
      year: card.year,
      posterURL: card.posterURL.isEmpty ? nil : card.posterURL
    )
    return entries(for: card, surface: surface,
            onGoToTitle: onGoToTitle,
            onOpenInNewWindow: newWindowAction(itemID: card.itemID, knownItem: knownItem),
            onQuickToggleBookmark: onQuickToggleBookmark ?? local.map { entry in { menu.toggleLocalBookmark(entry) } },
            isBookmarked: isBookmarked ?? local.map { LocalBookmarkStore.shared.contains($0.itemID) },
            onChangeImages: menu.canChangeImages ? { menu.changeImages(card) } : nil,
            onOpenImageURL: openURL)
  }

  /// Builds entries for a card using the shared coordinator + navigation hooks.
  @MainActor
  static func entries(
    for card: MediaCard,
    surface: MediaCardContextSurface,
    menu: MediaCardMenuCoordinator,
    pushRoute: @escaping (Route) -> Void,
    openURL: @escaping (URL) -> Void,
    isContinueWatchingStyle: Bool = false,
    onPlay: (() -> Void)? = nil,
    includeGoToTitle: Bool = true,
    /// The folder this card was listed from: kino.pub's own word that the title is in it,
    /// for a listing payload that carries no `bookmarks`.
    listedInFolder: Int? = nil
  ) -> [MediaCardContextEntry] {
    let hint = (card.reportedState.bookmarkFolderIDs ?? [])
      .union(listedInFolder.map { [$0] } ?? [])
    let containing = menu.containingFolders(itemID: card.itemID, serverHint: hint)
    let folderOptions = menu.folders.map {
      BookmarkFolderOption(id: $0.id, title: $0.title, isContaining: containing.contains($0.id))
    }

    let canMarkWatched: Bool = {
      if isContinueWatchingStyle { return card.canToggleWatched || !card.isSeries }
      return !card.isSeries
    }()
    let watchedSubmenu: WatchedSubmenu? = {
      guard canMarkWatched, !card.isWatched,
            card.isSeries, let season = card.season, let episode = card.video else { return nil }
      return WatchedSubmenu(
        season: season,
        episode: episode,
        seasonCount: card.seasonCount,
        onMarkEpisode: {
          menu.toggleWatched(card, removeFromContinueWatching: isContinueWatchingStyle)
        },
        onMarkSeason: {
          menu.markSeasonWatched(card, removeFromContinueWatching: isContinueWatchingStyle)
        },
        onMarkUnwatchedInSeason: {
          menu.markUnwatchedInSeason(card)
        },
        onMarkAllEpisodes: {
          menu.markAllEpisodesWatched(card, removeFromContinueWatching: isContinueWatchingStyle)
        }
      )
    }()

    return entries(
      for: card,
      surface: surface,
      bookmarkFolders: folderOptions,
      onPlay: onPlay,
      onDownload: nil,
      onGoToTitle: includeGoToTitle ? { pushRoute(.detailsById(card.itemID)) } : nil,
      onOpenInNewWindow: newWindowAction(
        itemID: card.itemID,
        knownItem: AppContext.shared.localProgressStore.snapshot(for: card.itemID)
          ?? ListedItemCache.shared.item(id: card.itemID)
      ),
      onToggleWatchlist: card.isSeries ? { menu.toggleWatchlist(card) } : nil,
      onToggleBookmarkFolder: { folderID in
        guard let folder = menu.folders.first(where: { $0.id == folderID }) else { return }
        menu.toggleBookmark(itemID: card.itemID, folder: folder, serverHint: hint)
      },
      onCreateBookmarkFolder: { menu.promptNewFolder(for: card.itemID) },
      onQuickToggleBookmark: {
        menu.quickToggleBookmark(itemID: card.itemID, serverHint: hint, subject: BookmarkSubject(card: card))
      },
      isBookmarked: !containing.isEmpty,
      onToggleWatched: canMarkWatched && watchedSubmenu == nil
        ? { menu.toggleWatched(card, removeFromContinueWatching: isContinueWatchingStyle) }
        : nil,
      watchedSubmenu: watchedSubmenu,
      onHide: isContinueWatchingStyle
        ? { menu.hideFromContinueWatching(card) }
        : nil,
      onChangeImages: menu.canChangeImages ? { menu.changeImages(card) } : nil,
      onOpenImageURL: openURL
    )
  }

  /// Catalog / Search / person-credits / bookmark-folder grids (`MediaItem` → card).
  @MainActor
  static func entries(
    for item: MediaItem,
    menu: MediaCardMenuCoordinator,
    pushRoute: @escaping (Route) -> Void,
    openURL: @escaping (URL) -> Void,
    listedInFolder: Int? = nil
  ) -> [MediaCardContextEntry] {
    entries(for: MediaCard(item),
            surface: .shelf,
            menu: menu,
            pushRoute: pushRoute,
            openURL: openURL,
            listedInFolder: listedInFolder)
  }

  /// Image URL rows (cast photos, etc.), on the same terms as the card menu's.
  static func debugImageEntries(urls: [URL],
                                openURL: @escaping (URL) -> Void) -> [MediaCardContextEntry] {
    guard imageURLRowsEnabled else { return [] }
    return urls.enumerated().map { index, url in
      imageURLEntry(index: index, role: nil, url: url, open: openURL)
    }
  }
}

// MARK: - Open In (external players)

/// «Открыть в» under Play: the stream in another player (Sasha, 2026-11-29). Only the
/// players installed here are offered — iOS asks `canOpenURL` (the schemes are listed in
/// `LSApplicationQueriesSchemes`), the Mac asks `NSWorkspace`. Schemes and bundle ids
/// from Sasha's table; VLC / Infuse / Documents first came from his earlier kino.pub
/// client (`Share.PlayerApplication`). Plex cannot play an outside stream; nPlayer is
/// left out until he asks for it.
struct ExternalPlayer: Identifiable {
  let id: String
  let name: String
  /// The scheme launch: the stream goes after this, percent-encoded where it is a query
  /// value (x-callback), raw where the scheme is a prefix. Nil: open the stream with the
  /// app itself (`bundleID`, Mac).
  var prefix: String? = nil
  var encodes = true
  /// «rhttp://host/…»: the prefix replaces the stream's own scheme (Documents).
  var replacesScheme = false
  /// What `canOpenURL` / `urlForApplication(toOpen:)` probes.
  var probeScheme: String? = nil
  var bundleID: String? = nil
  /// The progressive file rather than HLS (Documents downloads it).
  var progressive = false

#if os(macOS)
  static let all: [ExternalPlayer] = [
    .init(id: "iina", name: "IINA", prefix: "iina://weblink?url=", probeScheme: "iina",
          bundleID: "com.colliderli.iina"),
    .init(id: "infuse", name: "Infuse", prefix: "infuse://x-callback-url/play?url=", probeScheme: "infuse",
          bundleID: "com.firecore.infuse"),
    .init(id: "vlc", name: "VLC", bundleID: "org.videolan.vlc"),
    .init(id: "aether", name: "Aether", prefix: "aether://x-callback-url/play?url=", probeScheme: "aether"),
    .init(id: "vidhub", name: "VidHub", prefix: "open-vidhub://x-callback-url/play?url=",
          probeScheme: "open-vidhub"),
    .init(id: "senplayer", name: "SenPlayer", prefix: "senplayer://x-callback-url/play?url=",
          probeScheme: "senplayer"),
    .init(id: "movist", name: "Movist Pro", bundleID: "com.movist.MovistPro"),
    .init(id: "elmedia", name: "Elmedia Player", bundleID: "com.eltima.elmedia6"),
    .init(id: "mpv", name: "mpv", bundleID: "io.mpv"),
    // HLS / MP4 only — which is all kino.pub hands out.
    .init(id: "quicktime", name: "QuickTime Player", bundleID: "com.apple.QuickTimePlayerX"),
  ]
#else
  static let all: [ExternalPlayer] = [
    .init(id: "infuse", name: "Infuse", prefix: "infuse://x-callback-url/play?url=", probeScheme: "infuse"),
    .init(id: "vlc", name: "VLC", prefix: "vlc-x-callback://x-callback-url/stream?url=",
          probeScheme: "vlc-x-callback"),
    .init(id: "aether", name: "Aether", prefix: "aether://x-callback-url/play?url=", probeScheme: "aether"),
    .init(id: "vidhub", name: "VidHub", prefix: "open-vidhub://x-callback-url/play?url=",
          probeScheme: "open-vidhub"),
    .init(id: "senplayer", name: "SenPlayer", prefix: "senplayer://x-callback-url/play?url=",
          probeScheme: "senplayer"),
    .init(id: "outplayer", name: "Outplayer", prefix: "outplayer://", encodes: false, probeScheme: "outplayer"),
    .init(id: "documents", name: "Documents", prefix: "rhttp://", encodes: false, replacesScheme: true,
          probeScheme: "rhttp", progressive: true),
  ]
#endif

  /// The players this device has, in the order above.
  @MainActor static var installed: [ExternalPlayer] { all.filter(\.isInstalled) }

  @MainActor var isInstalled: Bool {
#if os(macOS)
    let workspace = NSWorkspace.shared
    if let bundleID, workspace.urlForApplication(withBundleIdentifier: bundleID) != nil { return true }
    if let probeScheme, let probe = URL(string: "\(probeScheme)://"),
       workspace.urlForApplication(toOpen: probe) != nil { return true }
    return false
#else
    guard let probeScheme, let probe = URL(string: "\(probeScheme)://") else { return false }
    return UIApplication.shared.canOpenURL(probe)
#endif
  }

  /// The best rung's stream: HLS (every player here takes it, and it keeps every sound
  /// track), the progressive file where `progressive`.
  static func streamURL(in files: [FileInfo], progressive: Bool = false) -> URL? {
    let best = files.filter(\.hasPlayableURL).max { $0.downloadRank < $1.downloadRank }
    guard let url = best?.url else { return nil }
    let ladder = progressive ? [url.http, url.hls4, url.hls2, url.hls]
                             : [url.hls4, url.hls2, url.hls, url.http]
    return ladder.first { !$0.isEmpty }.flatMap(URL.init(string:))
  }

  /// The launch link for `stream`, or nil when the app opens the stream itself.
  func link(for stream: URL) -> URL? {
    guard let prefix else { return nil }
    if replacesScheme {
      let rest = stream.absoluteString.replacingOccurrences(of: #"^[a-z]+://"#, with: "",
                                                            options: .regularExpression)
      return URL(string: prefix + rest)
    }
    guard encodes else { return URL(string: prefix + stream.absoluteString) }
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&=?+#")
    let value = stream.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed)
      ?? stream.absoluteString
    return URL(string: prefix + value)
  }

  /// Plays `files`' stream in this player.
  @MainActor
  func open(_ files: [FileInfo]) {
    guard let stream = Self.streamURL(in: files, progressive: progressive) else { return }
#if os(macOS)
    let workspace = NSWorkspace.shared
    if let link = link(for: stream) {
      workspace.open(link)
    } else if let bundleID, let app = workspace.urlForApplication(withBundleIdentifier: bundleID) {
      workspace.open([stream], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
#else
    guard let link = link(for: stream) else { return }
    UIApplication.shared.open(link)
#endif
  }
}
