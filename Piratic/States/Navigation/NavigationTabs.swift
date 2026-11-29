//
//  NavigationTabs.swift
//  Piratic
//
//  Created by Kirill Kunst on 31.07.2023.
//

import Foundation

enum NavigationTabs: Hashable {
  case search
  case home
  case catalog
  case movies
  case series
  case collections
  /// kino.pub's live TV channels (`GET /v1/tv`). tvOS for now.
  case tv
  /// Combined Watchlist + History + Bookmarks (tvOS / iOS / iPad).
  case library
  case watchlist
  case recentlyWatched
  case downloads
  /// Continue Watching and Genres as sidebar destinations of their own (macOS).
  case continueWatching
  /// «Недосмотрено › Сериалы / Фильмы»: the same page narrowed, as a child row under it in
  /// the Mac sidebar (Mail's All Inboxes › iCloud). `.continueWatching` is «all».
  case continueWatchingKind(MediaKindFilter)
  case genres
  case bookmarks
  /// A bookmark folder pinned as its own sidebar tab (macOS).
  case bookmark(Int)
  case settings

  /// The page whose stack this place shows: a narrowed row is its page's stack. Without
  /// it «Недосмотрено › Фильмы» drew nothing on the Mac (`navigationStackActive`).
  var stackTab: NavigationTabs {
    if case .continueWatchingKind = self { return .continueWatching }
    return self
  }
}

/// All / Series / Movies — one filter for any list that mixes both. The page shows it as
/// a segmented control in its toolbar; the Mac sidebar as child rows under the page's row.
/// Meant for reuse (Catalog and other mixed lists next), so it knows nothing of one page.
enum MediaKindFilter: String, CaseIterable, Hashable, Identifiable {
  case all
  case series
  case movies

  var id: String { rawValue }

  /// The two narrowed kinds, in sidebar order.
  static let kinds: [MediaKindFilter] = [.series, .movies]

  var title: String {
    switch self {
    case .all: "All".localized
    case .series: "Series".localized
    case .movies: "Movies".localized
    }
  }

  /// Same glyphs as the Series / Movies tabs.
  var systemImage: String {
    switch self {
    case .all: "square.stack"
    case .series: "tv"
    case .movies: "film"
    }
  }

  func includes(isSeries: Bool) -> Bool {
    switch self {
    case .all: true
    case .series: isSeries
    case .movies: !isSeries
    }
  }
}
