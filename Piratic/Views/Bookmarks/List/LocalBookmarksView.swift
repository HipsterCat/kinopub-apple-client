//
//  LocalBookmarksView.swift
//  Piratic
//
//  «Закладки» with no source connected: the titles bookmarked on this device and the
//  viewer's other devices (`LocalBookmarkStore`), the same grid every listing uses. A
//  title's page is its TMDB one, as from the guest rows (Sasha, 2026-12-06).
//

import SwiftUI
import KinoPubBackend
import PiraticUI

struct LocalBookmarksView: View {
  @ObservedObject private var store = LocalBookmarkStore.shared
  @Environment(NavigationState.self) private var navigationState
  @Environment(\.openURL) private var openURL
  @EnvironmentObject private var authState: AuthState
  /// kino.pub's card of each bookmark kino.pub has (signed in only): its card opens that
  /// page, not the TMDB one, while `LocalBookmarkPromotion` moves it into kino.pub's folder.
  @State private var kinoPubIDs: [Int: Int] = [:]
  /// Hosts Change Images for the cards' menus (admin only).
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  /// «Закладки» without kino.pub; «Не на Кинопабе» beside its folders when signed in.
  var title: String = "Bookmarks".localized

  var body: some View {
    content
      .platformNavigationTitle(title)
      .background(Color.Piratic.background)
#if !os(tvOS)
      .catalogGridChrome()
#endif
      .mediaCardNewFolderAlert(cardMenu)
      .task(id: authState.phase) {
        guard authState.phase == .signedIn else {
          kinoPubIDs = [:]
          return
        }
        kinoPubIDs = await LocalBookmarkPromotion.kinoPubIDs(for: store.bookmarks)
        await LocalBookmarkPromotion.run(force: true)
      }
  }

  @ViewBuilder
  private var content: some View {
    let bookmarks = store.bookmarks
    if bookmarks.isEmpty {
      UnavailableView(title: "LocalBookmarks_Empty_Title",
                      systemImage: "bookmark",
                      message: "LocalBookmarks_Empty_Message".localized)
    } else {
      let items = Dictionary(bookmarks.compactMap { b in Self.item(for: b).map { (b.itemID, $0) } },
                             uniquingKeysWith: { first, _ in first })
      MediaCardsListView(
        cards: bookmarks.compactMap { items[$0.itemID].map(MediaCard.init) },
        onLoadMoreContent: { _ in },
        navigationLinkProvider: { card in
          if let id = kinoPubIDs[card.id] { return Route.detailsById(id) }
          return items[card.id].map { Route.details($0) } ?? Route.detailsById(card.id)
        },
        contextMenuProvider: { card in
          MediaCardContextMenus.externalEntries(
            for: card,
            menu: cardMenu,
            onGoToTitle: {
              if let id = kinoPubIDs[card.id] {
                navigationState.push(.detailsById(id))
              } else if let item = items[card.id] {
                navigationState.push(.details(item))
              }
            },
            openURL: { openURL($0) })
        },
        pagination: PaginationState(phase: .complete, loadedCount: bookmarks.count)
      )
    }
  }

  /// The page a bookmark opens: the TMDB title's stand-in item, as the guest rows build it.
  static func item(for bookmark: LocalBookmark) -> MediaItem? {
    ExternalTitle(itemID: bookmark.itemID)?
      .item(title: bookmark.title, originalTitle: nil, year: bookmark.year, posterURL: bookmark.posterURL)
  }
}
