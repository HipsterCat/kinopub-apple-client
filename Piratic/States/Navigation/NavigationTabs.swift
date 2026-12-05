import Foundation
import KinoPubBackend

enum NavigationTabs: Hashable {
  case search
  case home
  case catalog
  case movies
  case series
  case collections
  /// A subcategory of «Подборки» as a child row under it in the Mac sidebar (TMDB ›
  /// Франшизы, Trakt › Популярные…), by `GuestCollectionsView.SubcategoryInfo.id`.
  case collectionsGroup(String)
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
  /// A kind of the catalogue as a sidebar place of its own — Anime, Cartoons, 4K… — the
  /// way the TV app's sidebar lists «4K HDR» beside Movies (Mac and iPad, 2026-11-30).
  case shelf(SidebarShelf)
  case bookmarks
  /// A bookmark folder pinned as its own sidebar tab (macOS).
  case bookmark(Int)
  case settings

  /// The page whose stack this place shows: a narrowed row is its page's stack. Without
  /// it «Недосмотрено › Фильмы» drew nothing on the Mac (`navigationStackActive`).
  var stackTab: NavigationTabs {
    if case .continueWatchingKind = self { return .continueWatching }
    if case .collectionsGroup = self { return .collections }
    return self
  }
}

/// A catalogue kind the sidebar can show as a place: kino.pub's own sections
/// (`CatalogKind`) past Series and Movies, and 4K. Each is one `LibraryFilter`.
enum SidebarShelf: String, CaseIterable, Hashable, Identifiable {
  case anime, cartoons, documentaries, tvShows, concerts, standup, shorts, uhd4K

  var id: String { rawValue }

  /// kino.pub's own kind behind the place; nil for 4K.
  var kind: CatalogKind? { CatalogKind(rawValue: rawValue) }

  var title: String {
    kind.map { $0.titleKey.localized } ?? "4K"
  }

  var systemImage: String {
    switch self {
    // The Home page's preset chips' glyphs (`MainView.quickPresetsSection`).
    case .anime: "wand.and.stars"
    case .cartoons: "paintbrush"
    case .documentaries: "globe"
    case .tvShows: "tv.and.mediabox"
    case .concerts: "music.quarternote.3"
    case .standup: "music.mic"
    case .shorts: "timer"
    case .uhd4K: "4k.tv"
    }
  }

  /// What the page lists: the kind by watchers, as kino.pub's own section pages; 4K by
  /// the newest additions.
  var filter: LibraryFilter {
    if let kind {
      var filter = LibraryFilter(sort: .watchers)
      filter.kinds = [kind]
      return filter
    }
    var filter = LibraryFilter(sort: .recentlyAdded)
    filter.minimumQuality = .uhd4K
    return filter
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
