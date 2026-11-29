//
//  MediaCardContextMenus.swift
//  Piratic
//

import Foundation
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import KinoPubBackend
import PiraticMedia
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
    onToggleWatchlist: (() -> Void)? = nil,
    onToggleBookmarkFolder: ((Int) -> Void)? = nil,
    onCreateBookmarkFolder: (() -> Void)? = nil,
    onToggleWatched: (() -> Void)? = nil,
    /// When set (and the card is not already watched), Watched is a submenu like «…».
    watchedSubmenu: WatchedSubmenu? = nil,
    onHide: (() -> Void)? = nil,
    /// Admin only: the Change Images sheet for this title.
    onChangeImages: (() -> Void)? = nil,
    onOpenImageURL: ((URL) -> Void)? = nil,
    /// DEBUG menu rows — when empty, falls back to the card's painted artwork URL.
    debugImageURLs: [URL] = []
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
      && (onToggleBookmarkFolder != nil || onCreateBookmarkFolder != nil)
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
        entries.append(.submenu(
          id: bookmarksMenuID,
          title: "Add to Bookmarks".localized,
          systemImage: "bookmark",
          children: children,
          footer: footer
        ))
      }
      markGroup()
    }


    // MARK: Destructive / CW
    if let onHide, surface != .episodeRail {
      appendDivider()
      entries.append(.action(MediaCardContextAction(
        id: "hide",
        title: "Hide",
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

    // MARK: Debug
#if DEBUG
    if let onOpenImageURL {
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
#else
    _ = debugImageURLs
    _ = onOpenImageURL
    _ = surface
#endif

    return entries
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
    let workerHost = AppContext.shared.metadataService.images.baseURL?.host
    var text: String
    if let host = url.host, host == workerHost {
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

  /// Builds entries for a card using the shared coordinator + navigation hooks.
  @MainActor
  static func entries(
    for card: MediaCard,
    surface: MediaCardContextSurface,
    menu: MediaCardMenuCoordinator,
    pushRoute: @escaping (Route) -> Void,
    openURL: @escaping (URL) -> Void,
    isContinueWatchingStyle: Bool = false,
    includePlay: Bool = false,
    includeGoToTitle: Bool = true
  ) -> [MediaCardContextEntry] {
    let containing = menu.containingFolders(for: card)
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
      onPlay: includePlay ? { menu.play(card, push: pushRoute) } : nil,
      onDownload: nil,
      onGoToTitle: includeGoToTitle ? { pushRoute(.detailsById(card.itemID)) } : nil,
      onToggleWatchlist: card.isSeries ? { menu.toggleWatchlist(card) } : nil,
      onToggleBookmarkFolder: { folderID in
        guard let folder = menu.folders.first(where: { $0.id == folderID }) else { return }
        menu.toggleBookmark(itemID: card.itemID,
                            folder: folder,
                            serverHint: card.viewerState.bookmarkFolderIDs ?? [])
      },
      onCreateBookmarkFolder: { menu.promptNewFolder(for: card.itemID) },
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
    openURL: @escaping (URL) -> Void
  ) -> [MediaCardContextEntry] {
    entries(for: MediaCard(item),
            surface: .shelf,
            menu: menu,
            pushRoute: pushRoute,
            openURL: openURL)
  }

  /// DEBUG-only image URL rows (cast photos, etc.).
  static func debugImageEntries(urls: [URL],
                                openURL: @escaping (URL) -> Void) -> [MediaCardContextEntry] {
#if DEBUG
    return urls.enumerated().map { index, url in
      imageURLEntry(index: index, role: nil, url: url, open: openURL)
    }
#else
    _ = (urls, openURL)
    return []
#endif
  }
}

// MARK: - Open In (external players)

/// «Открыть в» under Play: the stream in another player (Sasha, 2026-11-29). URL schemes
/// from Sasha's own earlier kino.pub client (`Share.PlayerApplication`); nPlayer left out
/// at his ask. iOS / macOS only: tvOS has no app-to-app opening for these.
enum ExternalPlayer: String, CaseIterable, Identifiable {
#if os(macOS)
  case iina, vlc, quickTime, infuse
#else
  case vlc, infuse, documents
#endif

  var id: String { rawValue }

  var name: String {
    switch self {
#if os(macOS)
    case .iina: "IINA"
    case .quickTime: "QuickTime Player"
#else
    case .documents: "Documents"
#endif
    case .vlc: "VLC"
    case .infuse: "Infuse"
    }
  }

  /// The best rung's stream: HLS (every listed player takes it, and it keeps every sound
  /// track), the progressive file for Documents, which downloads it.
  static func streamURL(in files: [FileInfo], progressive: Bool = false) -> URL? {
    let best = files.filter(\.hasPlayableURL).max { $0.downloadRank < $1.downloadRank }
    guard let url = best?.url else { return nil }
    let ladder = progressive ? [url.http, url.hls4, url.hls2, url.hls]
                             : [url.hls4, url.hls2, url.hls, url.http]
    return ladder.first { !$0.isEmpty }.flatMap(URL.init(string:))
  }

  private static func encoded(_ url: URL) -> String {
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&=?+")
    return url.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) ?? url.absoluteString
  }

  /// Where to get the player when it is not installed.
  private var getURL: URL? {
    switch self {
#if os(macOS)
    case .iina: URL(string: "https://iina.io")
    case .vlc: URL(string: "https://www.videolan.org/vlc/")
    case .quickTime: nil
    case .infuse: URL(string: "macappstore://apps.apple.com/app/id1136220934")
#else
    case .vlc: URL(string: "itms-apps://itunes.apple.com/app/id650377962")
    case .infuse: URL(string: "itms-apps://itunes.apple.com/app/id1136220934")
    case .documents: URL(string: "itms-apps://itunes.apple.com/app/id364901807")
#endif
    }
  }

  /// Plays `files`' stream here; the store (or the site) when the player is missing.
  @MainActor
  func open(_ files: [FileInfo]) {
#if os(macOS)
    guard let stream = Self.streamURL(in: files) else { return }
    let workspace = NSWorkspace.shared
    switch self {
    case .iina, .infuse:
      let link = self == .iina
        ? URL(string: "iina://weblink?url=\(Self.encoded(stream))")
        : URL(string: "infuse://x-callback-url/play?url=\(Self.encoded(stream))")
      if let link, workspace.urlForApplication(toOpen: link) != nil {
        workspace.open(link)
      } else if let getURL {
        workspace.open(getURL)
      }
    case .vlc, .quickTime:
      let bundle = self == .vlc ? "org.videolan.vlc" : "com.apple.QuickTimePlayerX"
      if let app = workspace.urlForApplication(withBundleIdentifier: bundle) {
        workspace.open([stream], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
      } else if let getURL {
        workspace.open(getURL)
      }
    }
#else
    guard let stream = Self.streamURL(in: files, progressive: self == .documents) else { return }
    let link: URL? = switch self {
    case .vlc: URL(string: "vlc-x-callback://x-callback-url/stream?url=\(Self.encoded(stream))")
    case .infuse: URL(string: "infuse://x-callback-url/play?url=\(Self.encoded(stream))")
    case .documents: URL(string: stream.absoluteString.replacingOccurrences(of: "https://", with: "rhttp://"))
    }
    guard let link else { return }
    let fallback = getURL
    UIApplication.shared.open(link) { opened in
      if !opened, let fallback { UIApplication.shared.open(fallback) }
    }
#endif
  }
}
