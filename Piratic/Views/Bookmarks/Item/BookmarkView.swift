//
//  BookmarkView.swift
//  Piratic
//
//  Created by Kirill Kunst on 6.08.2023.
//

import Foundation
import SwiftUI
import PiraticUI
import KinoPubBackend

struct BookmarkView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.openURL) private var openURL

  @StateObject private var model: BookmarkModel
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  @Environment(\.appContext) var appContext

  init(model: @autoclosure @escaping () -> BookmarkModel) {
    _model = StateObject(wrappedValue: model())
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    VStack {
      listView
    }
    .pullToRefresh { await model.reload() }
    .platformNavigationTitle(model.bookmark.title)
    .background(Color.Piratic.background)
    .task {
      cardMenu.bind(errorHandler: errorHandler)
      await model.fetchItems()
    }
    .task { await cardMenu.refreshFolders() }
    .onReceive(NotificationCenter.default.publisher(for: .bookmarkMembershipDidChange)) { note in
      guard let change = BookmarkFolderToggle.change(from: note) else { return }
      model.membershipChanged(itemID: change.itemID, folderIDs: change.folderIDs)
    }
    .mediaCardNewFolderAlert(cardMenu)
    .handleError(state: $errorHandler.state)
  }

  @ViewBuilder
  var listView: some View {
    if model.items.isEmpty && model.isLoading {
      LoadingIndicatorView()
    } else {
      grid
    }
  }

  private var grid: some View {
    ContentItemsListView(
      items: $model.items,
      onLoadMoreContent: { item in
        model.loadMoreContent(after: item)
      },
      navigationLinkProvider: { item in
        BookmarksRoutesLinkProvider().link(for: item)
      },
      contextMenuProvider: { item in
        MediaCardContextMenus.entries(
          for: item,
          menu: cardMenu,
          pushRoute: { navigationState.push($0) },
          openURL: { openURL($0) },
          listedInFolder: model.bookmark.id
        )
      },
      pagination: model.paginationState,
      onRetryPagination: {
        model.retryPagination()
      }
    )
  }
}
