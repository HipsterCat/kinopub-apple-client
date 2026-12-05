//
//  SectionVisibilityStore.swift
//  Piratic
//
//  Persisted show/hide and ordering for top-level browse tabs and Watch Now sections —
//  plain `UserDefaults` so every platform, tvOS included, shares the same configuration.
//

import Foundation
import SwiftUI
#if os(iOS) || os(visionOS)
import UIKit
#endif

extension Notification.Name {
  static let homeSectionsConfigurationDidChange = Notification.Name("homeSectionsConfigurationDidChange")
}

/// One optional section a user can hide from their tab bar / sidebar.
struct AppSection: Identifiable, Hashable {
  let id: String
  let titleKey: LocalizedStringKey

  static func == (lhs: AppSection, rhs: AppSection) -> Bool { lhs.id == rhs.id }
  func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// A top-level browse tab that can be toggled on/off and reordered in Settings.
struct BrowseTabSpec: Identifiable, Hashable {
  let id: String
  let tab: NavigationTabs
  let titleKey: LocalizedStringKey
  let localizedTitle: String
  let systemImage: String
  let defaultVisible: Bool

  var symbol: String { systemImage }
  var canHide: Bool { id != "home" }

  static func == (lhs: BrowseTabSpec, rhs: BrowseTabSpec) -> Bool { lhs.id == rhs.id }
  func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// A place the Mac, iPad and (optional) Apple TV sidebars can show, ticked on or off in the sidebar's own Edit
/// mode — the TV app's «Library › Edit» (Sasha, 2026-11-30). Home is not one: it is
/// always there, above the sections.
enum SidebarPlace: String, CaseIterable, Identifiable, Hashable {
  // «Каталог»: what kino.pub has.
  case series, movies, catalog, collections, tv, genres
  case anime, cartoons, documentaries, tvShows, concerts, standup, shorts, uhd4K
  // «Библиотека»: what is the viewer's.
  case subscriptions, unfinished, history, downloads

  enum Group: Hashable { case browse, library }

  var id: String { rawValue }

  var group: Group {
    switch self {
    case .subscriptions, .unfinished, .history, .downloads: .library
    default: .browse
    }
  }

  var tab: NavigationTabs {
    switch self {
    case .series: .series
    case .movies: .movies
    case .catalog: .catalog
    case .collections: .collections
    case .tv: .tv
    case .genres: .genres
    case .subscriptions: .watchlist
    case .unfinished: .continueWatching
    case .history: .recentlyWatched
    case .downloads: .downloads
    default: .shelf(shelf!)
    }
  }

  var shelf: SidebarShelf? { SidebarShelf(rawValue: rawValue) }

  /// The browse tab whose visibility this is, so the sidebar and Settings › Sections
  /// switch the same thing.
  var browseTabID: String? {
    switch self {
    case .series, .movies, .catalog, .collections: rawValue
    default: nil
    }
  }

  var title: String {
    switch self {
    case .series: "Series".localized
    case .movies: "Movies".localized
    // Under the «Каталог» header the row is the whole catalogue, not the header again.
    case .catalog: "SidebarCatalogAll".localized
    case .collections: "Bundles".localized
    case .tv: "TV".localized
    case .genres: "SidebarGenres".localized
    case .subscriptions: "Library_Subscriptions".localized
    case .unfinished: "Library_Unfinished".localized
    case .history: "History".localized
    case .downloads: "Downloaded".localized
    default: shelf?.title ?? rawValue
    }
  }

  /// Outline glyphs, as the TV app's sidebar draws them.
  var systemImage: String {
    switch self {
    case .series: "tv"
    case .movies: "film"
    case .catalog: "square.grid.2x2"
    case .collections: "rectangle.3.group"
    case .tv: "antenna.radiowaves.left.and.right"
    case .genres: "square.stack.3d.down.right"
    case .subscriptions: "bell"
    case .unfinished: "play.circle"
    case .history: "clock.arrow.circlepath"
    case .downloads: "arrow.down.circle"
    default: shelf?.systemImage ?? "film"
    }
  }

  /// Open with no source connected: TMDB's film and series lists, the kinds TMDB lists by
  /// genre (`HomeCatalog.guestKinds`, 2026-12-04), and what this device downloaded. Every
  /// other place is kino.pub's own, so the sidebars leave it out until kino.pub is
  /// connected (Sasha, 2026-12-03: the menu follows the connected sources).
  var worksWithoutSource: Bool {
    switch self {
    case .series, .movies, .downloads, .anime, .cartoons, .documentaries, .tvShows,
         .concerts, .standup, .shorts: true
    // The viewer's own channels (a playlist, Plex, Jellyfin) are added on the TV page.
    case .tv: true
#if !os(tvOS)
    // TMDB's genres, and franchises / Trakt / kino.pub's collections through the worker.
    case .genres, .collections: true
#endif
    default: false
    }
  }

  /// On until the viewer unticks it; the rest wait in Edit.
  var defaultVisible: Bool {
    switch self {
    case .series, .movies, .catalog, .genres, .subscriptions, .unfinished, .history, .downloads: true
#if os(tvOS)
    // A tab of the TV's top bar from the start, so a row of its sidebar too.
    case .tv: true
#endif
    default: false
    }
  }

  /// The places this build has, in sidebar order.
  /// No Shorts: not a place anyone goes to, on any platform (Sasha, 2026-12-01). The
  /// kind stays a catalogue filter.
  static var available: [SidebarPlace] {
    allCases.filter {
#if os(tvOS)
      // The TV has no Genres page of its own: genres are the catalogue's filter there.
      if $0 == .genres { return false }
#endif
      return $0 != .shorts && ($0 != .downloads || FeatureFlags.downloadsEnabled)
    }
  }

  /// The Library section a TV sidebar row opens; `nil` for what kino.pub has.
  var librarySection: LibrarySection? {
    switch self {
    case .subscriptions: .watchlist
    case .unfinished: .unwatched
    case .history: .history
    case .downloads: .downloads
    default: nil
    }
  }

  static func places(in group: Group) -> [SidebarPlace] {
    available.filter { $0.group == group }
  }

  static func place(for tab: NavigationTabs) -> SidebarPlace? {
    available.first { $0.tab == tab.stackTab }
  }
}

/// Metadata for a configurable section on Watch Now (`HomeCatalog`).
struct HomeSectionMeta: Identifiable, Hashable {
  let id: String
  let title: String
  let subtitle: String
  let defaultVisible: Bool

  var sortingDescription: String { subtitle }
}

@MainActor
final class SectionVisibilityStore: ObservableObject {
  static let shared = SectionVisibilityStore()

  private let hiddenTabsKey = "hiddenSectionIDs"
  private let orderedTabsKey = "orderedBrowseTabIDs"
  private let hiddenHomeSectionsKey = "hiddenHomeSectionIDs"
  private let orderedHomeSectionsKey = "orderedHomeSectionIDs"
  private let hiddenMovieSectionsKey = "hiddenMovieSectionIDs"
  private let orderedMovieSectionsKey = "orderedMovieSectionIDs"
  private let hiddenSeriesSectionsKey = "hiddenSeriesSectionIDs"
  private let orderedSeriesSectionsKey = "orderedSeriesSectionIDs"
  private let excludeConcertsKey = "homeExcludeConcerts"
  private let sidebarPlacesKey = "sidebarPlaceVisibility"

  @Published private(set) var hiddenIDs: Set<String>
  @Published private(set) var orderedTabIDs: [String]
  @Published private(set) var hiddenHomeSectionIDs: Set<String>
  @Published private(set) var orderedHomeSectionIDs: [String]
  @Published private(set) var hiddenMovieSectionIDs: Set<String>
  @Published private(set) var orderedMovieSectionIDs: [String]
  @Published private(set) var hiddenSeriesSectionIDs: Set<String>
  @Published private(set) var orderedSeriesSectionIDs: [String]
  /// The sidebar places the viewer ticked on or off, by id; the rest keep their default.
  /// Browse tabs are not here: they are `hiddenIDs`, shared with Settings.
  @Published private(set) var sidebarPlaceVisibility: [String: Bool]
  @Published var excludeConcertsOnHome: Bool {
    didSet {
      UserDefaults.standard.set(excludeConcertsOnHome, forKey: excludeConcertsKey)
      NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
    }
  }

  /// Default catalog of browse tabs in bar order.
  static let allBrowseTabs: [BrowseTabSpec] = {
    var tabs: [BrowseTabSpec] = [
      BrowseTabSpec(id: "home", tab: .home, titleKey: "Home",
                    localizedTitle: "Home".localized, systemImage: "house.fill", defaultVisible: true),
      BrowseTabSpec(id: "library", tab: .library, titleKey: "TabLibrary",
                    localizedTitle: "TabLibrary".localized, systemImage: "rectangle.stack", defaultVisible: true),
      BrowseTabSpec(id: "series", tab: .series, titleKey: "Series",
                    localizedTitle: "Series".localized, systemImage: "tv", defaultVisible: true),
      BrowseTabSpec(id: "movies", tab: .movies, titleKey: "Movies",
                    localizedTitle: "Movies".localized, systemImage: "film", defaultVisible: true),
      BrowseTabSpec(id: "collections", tab: .collections, titleKey: "Bundles",
                    localizedTitle: "Bundles".localized, systemImage: "rectangle.3.group", defaultVisible: false),
      BrowseTabSpec(id: "catalog", tab: .catalog, titleKey: "Catalog",
                    localizedTitle: "Catalog".localized, systemImage: "square.grid.2x2", defaultVisible: true),
    ]
#if os(tvOS)
    tabs.append(
      BrowseTabSpec(id: "tv", tab: .tv, titleKey: "TV",
                    localizedTitle: "TV".localized, systemImage: "tv", defaultVisible: true)
    )
#endif
#if os(iOS) || os(visionOS)
    // The followed serials, as a tab of their own: they could not be opened on their own
    // on iPhone (Sasha, 2026-10-30).
    tabs.insert(
      BrowseTabSpec(id: "watching", tab: .watchlist, titleKey: "TabWatching",
                    localizedTitle: "TabWatching".localized, systemImage: "heart.fill",
                    defaultVisible: true),
      at: 1
    )
    // iPhone: Home, Watching, Library — the rest are a Settings switch away.
    if UIDevice.current.userInterfaceIdiom == .phone {
      let phoneTabs: Set<String> = ["home", "watching", "library"]
      tabs = tabs.map {
        BrowseTabSpec(id: $0.id, tab: $0.tab, titleKey: $0.titleKey, localizedTitle: $0.localizedTitle,
                      systemImage: $0.systemImage, defaultVisible: phoneTabs.contains($0.id))
      }
    }
#endif
    return tabs
  }()

  /// Bumped when the default tab set changes enough that a saved one should give way to it
  /// once (2: iPhone's Home / Watching / Library, 2026-10-30).
  private static let tabLayoutVersion = 2
  private let tabLayoutVersionKey = "browseTabLayoutVersion"
  /// Bumped when the default shelf sets change enough that a saved order should give way
  /// once (1: Sasha's curator draft of 2026-10-25, applied 2026-12-01).
  private static let sectionLayoutVersion = 1
  private let sectionLayoutVersionKey = "homeSectionLayoutVersion"

  /// Configurable sections on Watch Now (`HomeCatalog`), as picked in the curator (2026-10-25).
  static let allHomeSections: [HomeSectionMeta] = [
    HomeSectionMeta(id: "new-arrivals",
                    title: "Последние добавленные на Кинопаб",
                    subtitle: "Всё по дате добавления (-created)",
                    defaultVisible: true),
    HomeSectionMeta(id: "hot",
                    title: "Горячие сериалы по мнению Кинопаба",
                    subtitle: "Подборка Кинопаба «горячее» (/items/hot, сериалы и шоу)",
                    defaultVisible: true),
    HomeSectionMeta(id: "fresh",
                    title: "Новинки по мнению Кинопаба",
                    subtitle: "Кинопаб «новое» (/items/fresh)",
                    defaultVisible: true),
    HomeSectionMeta(id: "popular",
                    title: "Популярные фильмы и сериалы",
                    subtitle: "Недавние релизы по просмотрам (/items/popular)",
                    defaultVisible: true),
    HomeSectionMeta(id: "recently-updated",
                    title: "Новые серии",
                    subtitle: "Свежие эпизоды и сезоны (-updated)",
                    defaultVisible: true),
    HomeSectionMeta(id: "weekly-top",
                    title: "Топ сериалов по подпискам",
                    subtitle: "Самые отслеживаемые (-watchers)",
                    defaultVisible: true),
    HomeSectionMeta(id: "must-see-hits",
                    title: "Хиты по просмотрам",
                    subtitle: "Самое смотримое за последние два года (-views, year≥прошлый)",
                    defaultVisible: true),
    HomeSectionMeta(id: "binge-worthy",
                    title: "Топ IMDb в 4K",
                    subtitle: "Лучшие по IMDb в 4K (-imdb_rating, quality=4)",
                    defaultVisible: true),
    HomeSectionMeta(id: "top-rated",
                    title: "Топ Кинопоиска в 4K",
                    subtitle: "Лучшие по Кинопоиску в 4K (-kinopoisk_rating, quality=4)",
                    defaultVisible: true),
    HomeSectionMeta(id: "community-top",
                    title: "Топ фильмов по просмотрам с 2020",
                    subtitle: "Фильмы с 2020 по просмотрам (-views, year≥2020)",
                    defaultVisible: true),
    HomeSectionMeta(id: "latest-4k",
                    title: "Новинки в 4K",
                    subtitle: "Последние 4K-релизы (-created, quality=4)",
                    defaultVisible: true),
    HomeSectionMeta(id: "top-bookmarks",
                    title: "Топовые закладки",
                    subtitle: "Из ваших папок закладок",
                    defaultVisible: false),
    HomeSectionMeta(id: "live-tv",
                    title: "Спортивные трансляции",
                    subtitle: "Каналы /v1/tv",
                    defaultVisible: true),
    HomeSectionMeta(id: "tv-shows",
                    title: "Реалити-шоу и ТВ передачи",
                    subtitle: "type=tvshow, -updated",
                    defaultVisible: true),
    HomeSectionMeta(id: "anime-hits",
                    title: "Аниме-хиты",
                    subtitle: "Аниме по подписчикам (genre=25, -watchers)",
                    defaultVisible: true),
    HomeSectionMeta(id: "docu-picks",
                    title: "Самые просматриваемые документалки с 2020",
                    subtitle: "Документальное с 2020 (-views, year≥2020)",
                    defaultVisible: true),
    HomeSectionMeta(id: "collections",
                    title: "Подборки",
                    subtitle: "Кураторские подборки Кинопаба",
                    defaultVisible: true),
  ]

  /// Configurable sections on the Movies tab (`contentType == .movie`).
  static let allMovieSections: [HomeSectionMeta] = [
    HomeSectionMeta(id: "movies-new",
                    title: "Новинки кино",
                    subtitle: "Свежие фильмы (-created)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-hot",
                    title: "Горячие",
                    subtitle: "Кинопаб «горячее» (/items/hot)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-fresh",
                    title: "Новые",
                    subtitle: "Кинопаб «новое» (/items/fresh)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-popular",
                    title: "Популярные",
                    subtitle: "Недавние релизы по просмотрам (/items/popular)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-weekly-top",
                    title: "Топ фильмов недели",
                    subtitle: "Добавлены за 30 дней, по просмотрам (created, -views)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-monthly-hits",
                    title: "Главные хиты месяца",
                    subtitle: "Добавлены за 90 дней, по просмотрам (created, -views)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-4k",
                    title: "Новые релизы в 4K UHD",
                    subtitle: "4K по дате добавления (quality=4)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-top-imdb",
                    title: "Высокий рейтинг IMDb",
                    subtitle: "С 2020 (-imdb_rating, year≥2020)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-community",
                    title: "Выбор зрителей Кинопаба",
                    subtitle: "Рейтинг Кинопаба за два года (-rating, year≥прошлый)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-scifi",
                    title: "Фантастика и Фэнтези",
                    subtitle: "За два года по просмотрам (genre=4,5)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-thriller",
                    title: "Остросюжетные триллеры и детективы",
                    subtitle: "За два года по просмотрам (genre=7,13,17)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-action",
                    title: "Экшен и Приключения",
                    subtitle: "За два года по просмотрам (genre=2,8)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-comedy",
                    title: "Комедии для хорошего вечера",
                    subtitle: "За два года по просмотрам (genre=1)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-drama",
                    title: "Сильные драмы и биографии",
                    subtitle: "С 2018 по IMDb (genre=9,3)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-horror",
                    title: "Хорроры и Мистика",
                    subtitle: "За два года по просмотрам (genre=12,11)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-family",
                    title: "Мультфильмы и Семейное кино",
                    subtitle: "За два года по просмотрам (genre=23,6)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-docu",
                    title: "Документальные фильмы",
                    subtitle: "За два года по просмотрам (type=documovie)",
                    defaultVisible: true),
    HomeSectionMeta(id: "movies-standup",
                    title: "Стендап-спешлы",
                    subtitle: "genre=101, -created",
                    defaultVisible: true),
  ]

  /// Configurable sections on the Series & Shows tab (`contentType == .serial`).
  static let allSeriesSections: [HomeSectionMeta] = [
    HomeSectionMeta(id: "series-updated",
                    title: "Новые серии на этой неделе",
                    subtitle: "Свежие эпизоды (-updated)",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-new",
                    title: "Новые сериалы и премьеры",
                    subtitle: "Недавно добавленные (-created)",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-hot",
                    title: "Горячие",
                    subtitle: "Кинопаб «горячее» (/items/hot)",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-fresh",
                    title: "Новые",
                    subtitle: "Кинопаб «новое» (/items/fresh)",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-popular",
                    title: "Популярные",
                    subtitle: "Недавние сериалы по просмотрам (/items/popular)",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-watchers",
                    title: "Главные сериалы по подписчикам",
                    subtitle: "-watchers",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-weekly-top",
                    title: "Топ сериалов недели",
                    subtitle: "За два года по просмотрам (-views, year≥прошлый)",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-finished",
                    title: "Завершённые сериалы целиком",
                    subtitle: "Завершённые по подписчикам (finished)",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-top-imdb",
                    title: "Золотой фонд IMDb",
                    subtitle: "С 2015 (-imdb_rating)",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-4k",
                    title: "Сериалы в 4K UHD",
                    subtitle: "4K по обновлению (quality=4)",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-crime",
                    title: "Детективы, Триллеры и Криминал",
                    subtitle: "genre=13,7,17, -watchers",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-scifi",
                    title: "Фантастика и Фэнтези",
                    subtitle: "genre=4,5, -watchers",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-drama",
                    title: "Престижные драмы",
                    subtitle: "genre=9, -watchers",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-comedy",
                    title: "Комедийные сериалы и ситкомы",
                    subtitle: "genre=1, -watchers",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-anime",
                    title: "Аниме-сериалы",
                    subtitle: "genre=25, -watchers",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-dorama",
                    title: "Дорамы",
                    subtitle: "genre=107, -watchers",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-docu",
                    title: "Документальные сериалы",
                    subtitle: "За два года по просмотрам (type=docuserial)",
                    defaultVisible: true),
    HomeSectionMeta(id: "series-tvshows",
                    title: "Телешоу и Передачи",
                    subtitle: "type=tvshow, -updated",
                    defaultVisible: true),
  ]

  private init() {
    let defaultTabOrder = Self.allBrowseTabs.map(\.id)
    if UserDefaults.standard.integer(forKey: tabLayoutVersionKey) < Self.tabLayoutVersion {
      UserDefaults.standard.removeObject(forKey: hiddenTabsKey)
      UserDefaults.standard.removeObject(forKey: orderedTabsKey)
      UserDefaults.standard.set(Self.tabLayoutVersion, forKey: tabLayoutVersionKey)
    }
    if UserDefaults.standard.integer(forKey: sectionLayoutVersionKey) < Self.sectionLayoutVersion {
      for key in [hiddenHomeSectionsKey, orderedHomeSectionsKey,
                  hiddenMovieSectionsKey, orderedMovieSectionsKey,
                  hiddenSeriesSectionsKey, orderedSeriesSectionsKey] {
        UserDefaults.standard.removeObject(forKey: key)
      }
      UserDefaults.standard.set(Self.sectionLayoutVersion, forKey: sectionLayoutVersionKey)
    }
    if let savedHidden = UserDefaults.standard.stringArray(forKey: hiddenTabsKey) {
      hiddenIDs = Set(savedHidden)
    } else {
      hiddenIDs = Set(Self.allBrowseTabs.filter { !$0.defaultVisible }.map(\.id))
    }

    if let savedOrder = UserDefaults.standard.stringArray(forKey: orderedTabsKey), !savedOrder.isEmpty {
      let known = Set(defaultTabOrder)
      var merged = savedOrder.filter { known.contains($0) }
      for id in defaultTabOrder where !merged.contains(id) {
        merged.append(id)
      }
      orderedTabIDs = merged
    } else {
      orderedTabIDs = defaultTabOrder
    }

    let defaultSectionOrder = Self.allHomeSections.map(\.id)
    if let savedHiddenSections = UserDefaults.standard.stringArray(forKey: hiddenHomeSectionsKey) {
      hiddenHomeSectionIDs = Set(savedHiddenSections)
    } else {
      hiddenHomeSectionIDs = Set(Self.allHomeSections.filter { !$0.defaultVisible }.map(\.id))
    }

    if let savedSectionOrder = UserDefaults.standard.stringArray(forKey: orderedHomeSectionsKey), !savedSectionOrder.isEmpty {
      let known = Set(defaultSectionOrder)
      var merged = savedSectionOrder.filter { known.contains($0) }
      for id in defaultSectionOrder where !merged.contains(id) {
        merged.append(id)
      }
      orderedHomeSectionIDs = merged
    } else {
      orderedHomeSectionIDs = defaultSectionOrder
    }

    let defaultMovieOrder = Self.allMovieSections.map(\.id)
    if let savedHiddenMovieSections = UserDefaults.standard.stringArray(forKey: hiddenMovieSectionsKey) {
      hiddenMovieSectionIDs = Set(savedHiddenMovieSections)
    } else {
      hiddenMovieSectionIDs = Set(Self.allMovieSections.filter { !$0.defaultVisible }.map(\.id))
    }

    if let savedMovieOrder = UserDefaults.standard.stringArray(forKey: orderedMovieSectionsKey), !savedMovieOrder.isEmpty {
      let known = Set(defaultMovieOrder)
      var merged = savedMovieOrder.filter { known.contains($0) }
      for id in defaultMovieOrder where !merged.contains(id) {
        merged.append(id)
      }
      orderedMovieSectionIDs = merged
    } else {
      orderedMovieSectionIDs = defaultMovieOrder
    }

    let defaultSeriesOrder = Self.allSeriesSections.map(\.id)
    if let savedHiddenSeriesSections = UserDefaults.standard.stringArray(forKey: hiddenSeriesSectionsKey) {
      hiddenSeriesSectionIDs = Set(savedHiddenSeriesSections)
    } else {
      hiddenSeriesSectionIDs = Set(Self.allSeriesSections.filter { !$0.defaultVisible }.map(\.id))
    }

    if let savedSeriesOrder = UserDefaults.standard.stringArray(forKey: orderedSeriesSectionsKey), !savedSeriesOrder.isEmpty {
      let known = Set(defaultSeriesOrder)
      var merged = savedSeriesOrder.filter { known.contains($0) }
      for id in defaultSeriesOrder where !merged.contains(id) {
        merged.append(id)
      }
      orderedSeriesSectionIDs = merged
    } else {
      orderedSeriesSectionIDs = defaultSeriesOrder
    }

    sidebarPlaceVisibility = UserDefaults.standard.dictionary(forKey: sidebarPlacesKey) as? [String: Bool] ?? [:]

    if UserDefaults.standard.object(forKey: excludeConcertsKey) != nil {
      excludeConcertsOnHome = UserDefaults.standard.bool(forKey: excludeConcertsKey)
    } else {
      excludeConcertsOnHome = true
    }
  }

  // MARK: - Browse Tabs Visibility & Ordering

  var orderedBrowseTabs: [BrowseTabSpec] {
    let byID = Dictionary(uniqueKeysWithValues: Self.allBrowseTabs.map { ($0.id, $0) })
    let ordered = orderedTabIDs.compactMap { byID[$0] }
    let missing = Self.allBrowseTabs.filter { !orderedTabIDs.contains($0.id) }
    return ordered + missing
  }

  var visibleBrowseTabs: [BrowseTabSpec] {
    let visible = orderedBrowseTabs.filter { isTabVisible($0.id) }
    if visible.isEmpty, let first = orderedBrowseTabs.first {
      return [first]
    }
    return visible
  }

  func isTabVisible(_ id: String) -> Bool {
    !hiddenIDs.contains(id)
  }

  func isTabVisible(_ tab: NavigationTabs) -> Bool {
    guard let spec = Self.allBrowseTabs.first(where: { $0.tab == tab }) else { return false }
    return isTabVisible(spec.id)
  }

  func canHideTab(_ id: String) -> Bool {
    if !isTabVisible(id) { return true }
    let visibleCount = orderedBrowseTabs.filter { isTabVisible($0.id) }.count
    return visibleCount > 1
  }

  func setTabVisible(_ visible: Bool, id: String) {
    if !visible && !canHideTab(id) { return }
    if visible {
      hiddenIDs.remove(id)
    } else {
      hiddenIDs.insert(id)
    }
    UserDefaults.standard.set(Array(hiddenIDs), forKey: hiddenTabsKey)
  }

  func toggleTabVisibility(id: String) {
    setTabVisible(!isTabVisible(id), id: id)
  }

  func tabIndex(of id: String) -> Int? {
    orderedTabIDs.firstIndex(of: id)
  }

  func canMoveTabUp(id: String) -> Bool {
    guard let idx = orderedTabIDs.firstIndex(of: id) else { return false }
    return idx > 0
  }

  func canMoveTabDown(id: String) -> Bool {
    guard let idx = orderedTabIDs.firstIndex(of: id) else { return false }
    return idx < orderedTabIDs.count - 1
  }

  func moveTabUp(id: String) {
    guard let idx = orderedTabIDs.firstIndex(of: id), idx > 0 else { return }
    orderedTabIDs.swapAt(idx, idx - 1)
    UserDefaults.standard.set(orderedTabIDs, forKey: orderedTabsKey)
  }

  func moveTabDown(id: String) {
    guard let idx = orderedTabIDs.firstIndex(of: id), idx < orderedTabIDs.count - 1 else { return }
    orderedTabIDs.swapAt(idx, idx + 1)
    UserDefaults.standard.set(orderedTabIDs, forKey: orderedTabsKey)
  }

  func moveTabs(fromOffsets source: IndexSet, toOffset destination: Int) {
    orderedTabIDs.move(fromOffsets: source, toOffset: destination)
    UserDefaults.standard.set(orderedTabIDs, forKey: orderedTabsKey)
  }

  /// The whole order at once, by id — what an editing list hands back. Ids the stored
  /// order did not have yet (a tab added in a later build) are written in too, so a
  /// position on screen is a position in storage.
  func setTabOrder(_ ids: [String]) {
    orderedTabIDs = ids
    UserDefaults.standard.set(ids, forKey: orderedTabsKey)
  }

  func moveTab(id: String, toPosition oneBasedPosition: Int) {
    guard let currentIndex = orderedTabIDs.firstIndex(of: id) else { return }
    let targetIndex = max(0, min(orderedTabIDs.count - 1, oneBasedPosition - 1))
    guard currentIndex != targetIndex else { return }
    let item = orderedTabIDs.remove(at: currentIndex)
    orderedTabIDs.insert(item, at: targetIndex)
    UserDefaults.standard.set(orderedTabIDs, forKey: orderedTabsKey)
  }

  // MARK: - Sidebar places (Mac, iPad)

  /// `withoutSource`: no source connected, where the places TMDB fills (anime, cartoons…)
  /// are shown until unticked, since the menu would otherwise be two rows.
  func isSidebarPlaceVisible(_ place: SidebarPlace, withoutSource: Bool = false) -> Bool {
    if let id = place.browseTabID { return isTabVisible(id) }
    return sidebarPlaceVisibility[place.rawValue]
      ?? (place.defaultVisible || (withoutSource && place.worksWithoutSource))
  }

  func setSidebarPlaceVisible(_ visible: Bool, _ place: SidebarPlace) {
    if let id = place.browseTabID {
      setTabVisible(visible, id: id)
      return
    }
    sidebarPlaceVisibility[place.rawValue] = visible
    UserDefaults.standard.set(sidebarPlaceVisibility, forKey: sidebarPlacesKey)
  }

  /// Whether a sidebar destination is shown: places by their tick, everything else
  /// (Home, Search, folders) always.
  func isSidebarTabVisible(_ tab: NavigationTabs, withoutSource: Bool = false) -> Bool {
    guard let place = SidebarPlace.place(for: tab) else { return true }
    return isSidebarPlaceVisible(place, withoutSource: withoutSource)
  }

  // MARK: - Home Sections Visibility & Ordering

  var orderedHomeSections: [HomeSectionMeta] {
    let byID = Dictionary(uniqueKeysWithValues: Self.allHomeSections.map { ($0.id, $0) })
    let ordered = orderedHomeSectionIDs.compactMap { byID[$0] }
    let missing = Self.allHomeSections.filter { !orderedHomeSectionIDs.contains($0.id) }
    return ordered + missing
  }

  var visibleHomeSections: [HomeSectionMeta] {
    orderedHomeSections.filter { isHomeSectionVisible($0.id) }
  }

  func isHomeSectionVisible(_ id: String) -> Bool {
    !hiddenHomeSectionIDs.contains(id)
  }

  func setHomeSectionVisible(_ visible: Bool, id: String) {
    if visible {
      hiddenHomeSectionIDs.remove(id)
    } else {
      hiddenHomeSectionIDs.insert(id)
    }
    UserDefaults.standard.set(Array(hiddenHomeSectionIDs), forKey: hiddenHomeSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func toggleHomeSectionVisibility(id: String) {
    setHomeSectionVisible(!isHomeSectionVisible(id), id: id)
  }

  func moveHomeSectionUp(id: String) {
    guard let idx = orderedHomeSectionIDs.firstIndex(of: id), idx > 0 else { return }
    orderedHomeSectionIDs.swapAt(idx, idx - 1)
    UserDefaults.standard.set(orderedHomeSectionIDs, forKey: orderedHomeSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func moveHomeSectionDown(id: String) {
    guard let idx = orderedHomeSectionIDs.firstIndex(of: id), idx < orderedHomeSectionIDs.count - 1 else { return }
    orderedHomeSectionIDs.swapAt(idx, idx + 1)
    UserDefaults.standard.set(orderedHomeSectionIDs, forKey: orderedHomeSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func moveHomeSections(fromOffsets source: IndexSet, toOffset destination: Int) {
    orderedHomeSectionIDs.move(fromOffsets: source, toOffset: destination)
    UserDefaults.standard.set(orderedHomeSectionIDs, forKey: orderedHomeSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func setHomeSectionOrder(_ ids: [String]) {
    orderedHomeSectionIDs = ids
    UserDefaults.standard.set(ids, forKey: orderedHomeSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func moveHomeSection(id: String, toPosition oneBasedPosition: Int) {
    guard let currentIndex = orderedHomeSectionIDs.firstIndex(of: id) else { return }
    let targetIndex = max(0, min(orderedHomeSectionIDs.count - 1, oneBasedPosition - 1))
    guard currentIndex != targetIndex else { return }
    let item = orderedHomeSectionIDs.remove(at: currentIndex)
    orderedHomeSectionIDs.insert(item, at: targetIndex)
    UserDefaults.standard.set(orderedHomeSectionIDs, forKey: orderedHomeSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  // MARK: - Movies Sections Visibility & Ordering

  var orderedMovieSections: [HomeSectionMeta] {
    let byID = Dictionary(uniqueKeysWithValues: Self.allMovieSections.map { ($0.id, $0) })
    let ordered = orderedMovieSectionIDs.compactMap { byID[$0] }
    let missing = Self.allMovieSections.filter { !orderedMovieSectionIDs.contains($0.id) }
    return ordered + missing
  }

  var visibleMovieSections: [HomeSectionMeta] {
    orderedMovieSections.filter { isMovieSectionVisible($0.id) }
  }

  func isMovieSectionVisible(_ id: String) -> Bool {
    !hiddenMovieSectionIDs.contains(id)
  }

  func setMovieSectionVisible(_ visible: Bool, id: String) {
    if visible {
      hiddenMovieSectionIDs.remove(id)
    } else {
      hiddenMovieSectionIDs.insert(id)
    }
    UserDefaults.standard.set(Array(hiddenMovieSectionIDs), forKey: hiddenMovieSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func toggleMovieSectionVisibility(id: String) {
    setMovieSectionVisible(!isMovieSectionVisible(id), id: id)
  }

  func moveMovieSectionUp(id: String) {
    guard let idx = orderedMovieSectionIDs.firstIndex(of: id), idx > 0 else { return }
    orderedMovieSectionIDs.swapAt(idx, idx - 1)
    UserDefaults.standard.set(orderedMovieSectionIDs, forKey: orderedMovieSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func moveMovieSectionDown(id: String) {
    guard let idx = orderedMovieSectionIDs.firstIndex(of: id), idx < orderedMovieSectionIDs.count - 1 else { return }
    orderedMovieSectionIDs.swapAt(idx, idx + 1)
    UserDefaults.standard.set(orderedMovieSectionIDs, forKey: orderedMovieSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func moveMovieSections(fromOffsets source: IndexSet, toOffset destination: Int) {
    orderedMovieSectionIDs.move(fromOffsets: source, toOffset: destination)
    UserDefaults.standard.set(orderedMovieSectionIDs, forKey: orderedMovieSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func setMovieSectionOrder(_ ids: [String]) {
    orderedMovieSectionIDs = ids
    UserDefaults.standard.set(ids, forKey: orderedMovieSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func moveMovieSection(id: String, toPosition oneBasedPosition: Int) {
    guard let currentIndex = orderedMovieSectionIDs.firstIndex(of: id) else { return }
    let targetIndex = max(0, min(orderedMovieSectionIDs.count - 1, oneBasedPosition - 1))
    guard currentIndex != targetIndex else { return }
    let item = orderedMovieSectionIDs.remove(at: currentIndex)
    orderedMovieSectionIDs.insert(item, at: targetIndex)
    UserDefaults.standard.set(orderedMovieSectionIDs, forKey: orderedMovieSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  // MARK: - Series Sections Visibility & Ordering

  var orderedSeriesSections: [HomeSectionMeta] {
    let byID = Dictionary(uniqueKeysWithValues: Self.allSeriesSections.map { ($0.id, $0) })
    let ordered = orderedSeriesSectionIDs.compactMap { byID[$0] }
    let missing = Self.allSeriesSections.filter { !orderedSeriesSectionIDs.contains($0.id) }
    return ordered + missing
  }

  var visibleSeriesSections: [HomeSectionMeta] {
    orderedSeriesSections.filter { isSeriesSectionVisible($0.id) }
  }

  func isSeriesSectionVisible(_ id: String) -> Bool {
    !hiddenSeriesSectionIDs.contains(id)
  }

  func setSeriesSectionVisible(_ visible: Bool, id: String) {
    if visible {
      hiddenSeriesSectionIDs.remove(id)
    } else {
      hiddenSeriesSectionIDs.insert(id)
    }
    UserDefaults.standard.set(Array(hiddenSeriesSectionIDs), forKey: hiddenSeriesSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func toggleSeriesSectionVisibility(id: String) {
    setSeriesSectionVisible(!isSeriesSectionVisible(id), id: id)
  }

  func moveSeriesSectionUp(id: String) {
    guard let idx = orderedSeriesSectionIDs.firstIndex(of: id), idx > 0 else { return }
    orderedSeriesSectionIDs.swapAt(idx, idx - 1)
    UserDefaults.standard.set(orderedSeriesSectionIDs, forKey: orderedSeriesSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func moveSeriesSectionDown(id: String) {
    guard let idx = orderedSeriesSectionIDs.firstIndex(of: id), idx < orderedSeriesSectionIDs.count - 1 else { return }
    orderedSeriesSectionIDs.swapAt(idx, idx + 1)
    UserDefaults.standard.set(orderedSeriesSectionIDs, forKey: orderedSeriesSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func moveSeriesSections(fromOffsets source: IndexSet, toOffset destination: Int) {
    orderedSeriesSectionIDs.move(fromOffsets: source, toOffset: destination)
    UserDefaults.standard.set(orderedSeriesSectionIDs, forKey: orderedSeriesSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func setSeriesSectionOrder(_ ids: [String]) {
    orderedSeriesSectionIDs = ids
    UserDefaults.standard.set(ids, forKey: orderedSeriesSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func moveSeriesSection(id: String, toPosition oneBasedPosition: Int) {
    guard let currentIndex = orderedSeriesSectionIDs.firstIndex(of: id) else { return }
    let targetIndex = max(0, min(orderedSeriesSectionIDs.count - 1, oneBasedPosition - 1))
    guard currentIndex != targetIndex else { return }
    let item = orderedSeriesSectionIDs.remove(at: currentIndex)
    orderedSeriesSectionIDs.insert(item, at: targetIndex)
    UserDefaults.standard.set(orderedSeriesSectionIDs, forKey: orderedSeriesSectionsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  func resetToDefaults() {
    hiddenIDs = Set(Self.allBrowseTabs.filter { !$0.defaultVisible }.map(\.id))
    orderedTabIDs = Self.allBrowseTabs.map(\.id)
    hiddenHomeSectionIDs = Set(Self.allHomeSections.filter { !$0.defaultVisible }.map(\.id))
    orderedHomeSectionIDs = Self.allHomeSections.map(\.id)
    hiddenMovieSectionIDs = Set(Self.allMovieSections.filter { !$0.defaultVisible }.map(\.id))
    orderedMovieSectionIDs = Self.allMovieSections.map(\.id)
    hiddenSeriesSectionIDs = Set(Self.allSeriesSections.filter { !$0.defaultVisible }.map(\.id))
    orderedSeriesSectionIDs = Self.allSeriesSections.map(\.id)
    excludeConcertsOnHome = true
    sidebarPlaceVisibility = [:]

    UserDefaults.standard.removeObject(forKey: sidebarPlacesKey)
    UserDefaults.standard.removeObject(forKey: hiddenTabsKey)
    UserDefaults.standard.removeObject(forKey: orderedTabsKey)
    UserDefaults.standard.removeObject(forKey: hiddenHomeSectionsKey)
    UserDefaults.standard.removeObject(forKey: orderedHomeSectionsKey)
    UserDefaults.standard.removeObject(forKey: hiddenMovieSectionsKey)
    UserDefaults.standard.removeObject(forKey: orderedMovieSectionsKey)
    UserDefaults.standard.removeObject(forKey: hiddenSeriesSectionsKey)
    UserDefaults.standard.removeObject(forKey: orderedSeriesSectionsKey)
    UserDefaults.standard.removeObject(forKey: excludeConcertsKey)
    NotificationCenter.default.post(name: .homeSectionsConfigurationDidChange, object: nil)
  }

  // MARK: - Legacy AppSection compatibility

  static let forcedVisibleIDs: Set<String> = []

  static let librarySections: [AppSection] = {
    var items = SectionVisibilityStore.allBrowseTabs.map { AppSection(id: $0.id, titleKey: $0.titleKey) }
    items.append(AppSection(id: "watchlist", titleKey: "Watchlist"))
    items.append(AppSection(id: "history", titleKey: "History"))
    if FeatureFlags.allBookmarksEnabled {
      items.append(AppSection(id: "bookmarks", titleKey: "All Bookmarks"))
    }
    return items
  }()

  static let otherSections: [AppSection] = {
    guard FeatureFlags.downloadsEnabled else { return [] }
    return [AppSection(id: "downloads", titleKey: "Downloads")]
  }()

  func canHide(_ section: AppSection) -> Bool {
    if Self.allBrowseTabs.contains(where: { $0.id == section.id }) {
      return canHideTab(section.id)
    }
    return true
  }

  func isVisible(_ section: AppSection) -> Bool { !hiddenIDs.contains(section.id) }

  func setVisible(_ visible: Bool, for section: AppSection) {
    setTabVisible(visible, id: section.id)
  }
}

