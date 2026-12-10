//
//  HomeCatalog.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI
import OSLog
import PiraticLogging
import Combine

/// Builds Watch Now / Movies / Series poster shelves from the configured Home
/// sections. Watch Now (`contentType == nil`) also carries Continue Watching.
/// Empty rows are dropped rather than shown blank.
///
/// A rail asks for a short page: eight titles on tvOS, twelve on iOS and macOS.
/// The server's own page is about forty, and the shelf paints one screen; the
/// rest arrives when the row pages.
@MainActor
class HomeCatalog: ObservableObject {

  private let bannerLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Piratic", category: "HomeBanner")

  nonisolated static var shelfPageSize: Int {
#if os(tvOS)
    8
#else
    12
#endif
  }

  /// `nil` is Watch Now. `.movie` / `.serial` are the Movies and Series tabs.
  let contentType: MediaType?
  /// A kind of the catalogue as a page of its own — Anime, Documentaries… — with a hero
  /// and shelves like Series and Movies (Sasha, 2026-12-01). Its sections are fixed
  /// (`kindSections`), its hero the kind's most watched of the month.
  let kind: CatalogKind?

  /// Configurable Home section specification backed by `/v1/items` filters, bookmarks,
  /// live TV channels, or collections.
  struct HomeSectionSpec: Sendable, Identifiable {
    enum Source: Sendable {
      case filter(LibraryFilter)
      /// kino.pub's own lists (`/items/hot`, `/popular`, `/fresh`) narrowed by the
      /// filter's types and genre; its sort is not sent, the list has its own order.
      case shortcut(MediaShortcut, LibraryFilter)
      case topBookmarks
      case liveTV
      case collections
    }

    let id: String
    let title: String
    let source: Source

    var shortcut: MediaShortcut? {
      if case .shortcut(let shortcut, _) = source { return shortcut }
      return nil
    }

    /// «See all» for the shelf: the same filter as a grid, or the shortcut's own page
    /// when it is one type with no genre, else the shortcut list narrowed by the filter
    /// the shelf itself loads with. Every kino.pub shelf keeps its «›» (Sasha,
    /// 2026-12-07: «Горячие», «Новинки», «Популярные» had lost theirs since 2026-12-01).
    func destination(excludeConcerts: Bool) -> Route? {
      guard let filter = resolvedFilter(excludeConcerts: excludeConcerts) else { return nil }
      guard let shortcut else { return Route.filteredShelf(filter, title: title) }
      if filter.contentTypes.count == 1, let type = filter.contentTypes.first,
         filter.genreIDs.isEmpty {
        return Route.shortcutItems(shortcut, type, title: title)
      }
      return Route.shortcutShelf(shortcut, filter, title: title)
    }

    func resolvedFilter(excludeConcerts: Bool) -> LibraryFilter? {
      var filter: LibraryFilter
      switch source {
      case .filter(let f), .shortcut(_, let f): filter = f
      default: return nil
      }
      if excludeConcerts, filter.kinds.isEmpty {
        if filter.contentTypes.isEmpty, let single = filter.contentType {
          if single != .concert {
            filter.contentTypes = [single]
          }
        } else if filter.contentTypes.isEmpty {
          filter.contentTypes = [.movie, .serial, .documovie, .docuserial, .tvshow]
        } else {
          filter.contentTypes.remove(.concert)
        }
      }
      return filter
    }
  }

  static let homeSectionSpecsByID: [String: HomeSectionSpec] = {
    var dict: [String: HomeSectionSpec] = [:]
    let specs: [HomeSectionSpec] = [
      // Shelves as Sasha picked them in tools/home-curator (draft of 2026-10-25), with
      // the `period` ones swapped for lists that are current: kino.pub ignores `period`
      // (2026-12-01, probed), so «week» / «month» were all-time lists.
      // MARK: Watch Now
      HomeSectionSpec(id: "new-arrivals", title: "Последние добавленные на Кинопаб", source: .filter(LibraryFilter(sort: .recentlyAdded))),
      HomeSectionSpec(id: "hot", title: "Горячие сериалы по мнению Кинопаба", source: .shortcut(.hot, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.serial, .docuserial, .tvshow]
          return f
        }())),
      HomeSectionSpec(id: "fresh", title: "Новинки по мнению Кинопаба", source: .shortcut(.fresh, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.documovie, .docuserial, .movie, .serial, .tvshow]
          return f
        }())),
      HomeSectionSpec(id: "popular", title: "Популярные фильмы и сериалы", source: .shortcut(.popular, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie, .serial]
          return f
        }())),
      HomeSectionSpec(id: "recently-updated", title: "Новые серии", source: .filter({
          var f = LibraryFilter(sort: .recentlyUpdated)
          f.contentTypes = [.serial, .docuserial, .tvshow]
          return f
        }())),
      HomeSectionSpec(id: "weekly-top", title: "Топ сериалов по подпискам", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial, .docuserial, .tvshow]
          return f
        }())),
      HomeSectionSpec(id: "must-see-hits", title: "Хиты по просмотрам", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie, .serial, .documovie, .docuserial, .tvshow, .concert]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "binge-worthy", title: "Топ IMDb в 4K", source: .filter({
          var f = LibraryFilter(sort: .imdbRating)
          f.contentTypes = [.serial, .movie]
          f.minimumQuality = .uhd4K
          return f
        }())),
      HomeSectionSpec(id: "top-rated", title: "Топ Кинопоиска в 4K", source: .filter({
          var f = LibraryFilter(sort: .kinopoiskRating)
          f.contentTypes = [.movie, .serial]
          f.minimumQuality = .uhd4K
          return f
        }())),
      HomeSectionSpec(id: "community-top", title: "Топ фильмов по просмотрам с 2020", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.yearFrom = 2020
          return f
        }())),
      HomeSectionSpec(id: "latest-4k", title: "Новинки в 4K", source: .filter({
          var f = LibraryFilter(sort: .recentlyAdded)
          f.minimumQuality = .uhd4K
          return f
        }())),
      HomeSectionSpec(id: "top-bookmarks", title: "Топовые закладки", source: .topBookmarks),
      HomeSectionSpec(id: "live-tv", title: "Спортивные трансляции", source: .liveTV),
      HomeSectionSpec(id: "tv-shows", title: "Реалити-шоу и ТВ передачи", source: .filter({
          var f = LibraryFilter(sort: .recentlyUpdated)
          f.contentTypes = [.tvshow]
          return f
        }())),
      HomeSectionSpec(id: "anime-hits", title: "Аниме-хиты", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.movie, .serial]
          f.genreIDs = [25]
          return f
        }())),
      HomeSectionSpec(id: "docu-picks", title: "Самые просматриваемые документалки с 2020", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.documovie, .docuserial]
          f.yearFrom = 2020
          return f
        }())),
      HomeSectionSpec(id: HomeCatalog.collectionsRowID, title: "Подборки", source: .collections),

      // MARK: Movies tab (`contentType == .movie`)
      HomeSectionSpec(id: "movies-new", title: "Новинки кино", source: .filter({
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie]
          return f
        }())),
      HomeSectionSpec(id: "movies-hot", title: "Горячие", source: .shortcut(.hot, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie]
          return f
        }())),
      HomeSectionSpec(id: "movies-fresh", title: "Новые", source: .shortcut(.fresh, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie]
          return f
        }())),
      HomeSectionSpec(id: "movies-popular", title: "Популярные", source: .shortcut(.popular, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie]
          return f
        }())),
      HomeSectionSpec(id: "movies-weekly-top", title: "Топ фильмов недели", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.createdWithinDays = 30
          return f
        }())),
      HomeSectionSpec(id: "movies-monthly-hits", title: "Главные хиты месяца", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.createdWithinDays = 90
          return f
        }())),
      HomeSectionSpec(id: "movies-4k", title: "Новые релизы в 4K UHD", source: .filter({
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie]
          f.minimumQuality = .uhd4K
          return f
        }())),
      HomeSectionSpec(id: "movies-top-imdb", title: "Высокий рейтинг IMDb", source: .filter({
          var f = LibraryFilter(sort: .imdbRating)
          f.contentTypes = [.movie]
          f.yearFrom = 2020
          return f
        }())),
      HomeSectionSpec(id: "movies-community", title: "Выбор зрителей Кинопаба", source: .filter({
          var f = LibraryFilter(sort: .rating)
          f.contentTypes = [.movie]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-scifi", title: "Фантастика и Фэнтези", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.genreIDs = [4, 5]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-thriller", title: "Остросюжетные триллеры и детективы", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.genreIDs = [7, 13, 17]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-action", title: "Экшен и Приключения", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.genreIDs = [2, 8]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-comedy", title: "Комедии для хорошего вечера", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.genreIDs = [1]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-drama", title: "Сильные драмы и биографии", source: .filter({
          var f = LibraryFilter(sort: .imdbRating)
          f.contentTypes = [.movie]
          f.genreIDs = [9, 3]
          f.yearFrom = 2018
          return f
        }())),
      HomeSectionSpec(id: "movies-horror", title: "Хорроры и Мистика", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.genreIDs = [12, 11]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-family", title: "Мультфильмы и Семейное кино", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.genreIDs = [23, 6]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-docu", title: "Документальные фильмы", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.documovie]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-standup", title: "Стендап-спешлы", source: .filter({
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie]
          f.genreIDs = [101]
          return f
        }())),

      // MARK: Series tab (`contentType == .serial`)
      HomeSectionSpec(id: "series-updated", title: "Новые серии на этой неделе", source: .filter({
          var f = LibraryFilter(sort: .recentlyUpdated)
          f.contentTypes = [.serial]
          return f
        }())),
      HomeSectionSpec(id: "series-new", title: "Новые сериалы и премьеры", source: .filter({
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.serial]
          return f
        }())),
      HomeSectionSpec(id: "series-hot", title: "Горячие", source: .shortcut(.hot, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.serial]
          return f
        }())),
      HomeSectionSpec(id: "series-fresh", title: "Новые", source: .shortcut(.fresh, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.serial]
          return f
        }())),
      HomeSectionSpec(id: "series-popular", title: "Популярные", source: .shortcut(.popular, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.serial]
          return f
        }())),
      HomeSectionSpec(id: "series-watchers", title: "Главные сериалы по подписчикам", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          return f
        }())),
      HomeSectionSpec(id: "series-weekly-top", title: "Топ сериалов недели", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.serial]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "series-finished", title: "Завершённые сериалы целиком", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.finishedOnly = true
          return f
        }())),
      HomeSectionSpec(id: "series-top-imdb", title: "Золотой фонд IMDb", source: .filter({
          var f = LibraryFilter(sort: .imdbRating)
          f.contentTypes = [.serial]
          f.yearFrom = 2015
          return f
        }())),
      HomeSectionSpec(id: "series-4k", title: "Сериалы в 4K UHD", source: .filter({
          var f = LibraryFilter(sort: .recentlyUpdated)
          f.contentTypes = [.serial]
          f.minimumQuality = .uhd4K
          return f
        }())),
      HomeSectionSpec(id: "series-crime", title: "Детективы, Триллеры и Криминал", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.genreIDs = [13, 7, 17]
          return f
        }())),
      HomeSectionSpec(id: "series-scifi", title: "Фантастика и Фэнтези", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.genreIDs = [4, 5]
          return f
        }())),
      HomeSectionSpec(id: "series-drama", title: "Престижные драмы", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.genreIDs = [9]
          return f
        }())),
      HomeSectionSpec(id: "series-comedy", title: "Комедийные сериалы и ситкомы", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.genreIDs = [1]
          return f
        }())),
      HomeSectionSpec(id: "series-anime", title: "Аниме-сериалы", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.genreIDs = [25]
          return f
        }())),
      HomeSectionSpec(id: "series-dorama", title: "Дорамы", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.genreIDs = [107]
          return f
        }())),
      HomeSectionSpec(id: "series-docu", title: "Документальные сериалы", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.docuserial]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "series-tvshows", title: "Телешоу и Передачи", source: .filter({
          var f = LibraryFilter(sort: .recentlyUpdated)
          f.contentTypes = [.tvshow]
          return f
        }())),
    ]
    for spec in specs {
      dict[spec.id] = spec
    }
    for kind in HomeCatalog.pageKinds {
      for spec in HomeCatalog.kindSections(kind) { dict[spec.id] = spec }
    }
    return dict
  }()

  /// Last calendar year: «за два года» shelves are `year>=lastYear`, the working stand-in
  /// for `period=year`, which kino.pub ignores.
  static let lastYear = Calendar.current.component(.year, from: Date()) - 1

  /// The kinds that get a page of shelves; the rest stay a grid.
  static let pageKinds: [CatalogKind] = [.anime, .cartoons, .documentaries, .tvShows, .concerts, .standup]

  /// A kind page's shelves: the same cuts as the Series and Movies pages, narrowed to
  /// the kind. Series-only cuts (new episodes, followers) only where the kind has series.
  static func kindSections(_ kind: CatalogKind) -> [HomeSectionSpec] {
    func spec(_ slot: String, _ title: String, only types: [MediaType] = [],
              shortcut: MediaShortcut? = nil,
              _ build: (inout LibraryFilter) -> Void = { _ in }) -> HomeSectionSpec {
      var filter = LibraryFilter(sort: .recentlyAdded)
      if types.isEmpty {
        filter.kinds = [kind]
      } else {
        // A kind sends its own `type` and drops `contentTypes`: narrowed to some of its
        // types, the kind is spelled out as its genre and those types instead.
        filter.contentTypes = Set(types)
        if let genre = kind.genreID { filter.genreIDs = [genre] }
      }
      build(&filter)
      return HomeSectionSpec(id: "kind.\(kind.rawValue).\(slot)", title: title,
                             source: shortcut.map { HomeSectionSpec.Source.shortcut($0, filter) } ?? .filter(filter))
    }
    let seriesTypes = kind.types.filter { [.serial, .docuserial, .tvshow].contains($0) }
    let movieTypes = kind.types.filter { [.movie, .documovie, .concert].contains($0) }
    let mixed = !seriesTypes.isEmpty && !movieTypes.isEmpty
    var specs: [HomeSectionSpec] = [
      spec("new", "Новинки") { $0.sort = .recentlyAdded },
    ]
    if !seriesTypes.isEmpty {
      specs.append(spec("updated", "Новые серии", only: mixed ? seriesTypes : []) {
        $0.sort = .recentlyUpdated
      })
    }
    // No week / month / year cuts: kino.pub ignores `period` (2026-12-01, probed). What
    // is current comes from kino.pub's own «hot» list and from `year>=` last year.
    specs.append(spec("hot", "Горячее", shortcut: .hot))
    specs.append(spec("popular", "Популярное за два года") {
      $0.sort = .views
      $0.yearFrom = HomeCatalog.lastYear
    })
    if mixed {
      specs.append(spec("series", "Сериалы по подписчикам", only: seriesTypes) { $0.sort = .watchers })
      specs.append(spec("movies", "Популярные фильмы", only: movieTypes) { $0.sort = .views })
    } else if !seriesTypes.isEmpty {
      specs.append(spec("watchers", "По подписчикам") { $0.sort = .watchers })
    }
    specs += [
      spec("imdb", "Высокий рейтинг IMDb") { $0.sort = .imdbRating },
      spec("community", "Выбор Кинопаба") { $0.sort = .rating; $0.yearFrom = HomeCatalog.lastYear },
    ]
    return specs
  }

  /// Ordered, visible section specs for this catalog (`Watch Now`, `Movies`, or `Series`)
  /// according to `SectionVisibilityStore`, windowed by `visibleSectionLimit`.
  private var allVisibleSectionMetas: [HomeSectionMeta] {
    switch contentType {
    case .movie:
      return SectionVisibilityStore.shared.visibleMovieSections
    case .serial:
      return SectionVisibilityStore.shared.visibleSeriesSections
    default:
      return SectionVisibilityStore.shared.visibleHomeSections
    }
  }

  var activeHomeSections: [HomeSectionSpec] {
    if let kind { return Array(Self.kindSections(kind).prefix(visibleSectionLimit)) }
    let all = allVisibleSectionMetas.compactMap { Self.homeSectionSpecsByID[$0.id] }
    return Array(all.prefix(visibleSectionLimit))
  }

  var hasMoreSections: Bool {
    // TMDB's few lists are all there is without kino.pub.
    if isGuest { return false }
    if let kind { return visibleSectionLimit < Self.kindSections(kind).count }
    return visibleSectionLimit < allVisibleSectionMetas.count
  }

  /// Shelves are asked for a few at a time as the page scrolls down to them (Sasha,
  /// 2026-12-01: not all at once, and no «show more» button on iPhone / iPad / Mac).
  /// tvOS keeps its eager stack (focus needs every rail laid out) and its button.
#if os(tvOS)
  static let sectionBatch = (first: 8, next: 4)
#else
  static let sectionBatch = (first: 4, next: 3)
#endif
  @Published public private(set) var visibleSectionLimit: Int = HomeCatalog.sectionBatch.first
  @Published public private(set) var liveChannels: [TVChannel] = []
  private var isRevealingSections = false
  /// The lazy foot under the last shelf is in view (iOS / macOS).
  private var sectionsFootVisible = false

  func setSectionsFootVisible(_ visible: Bool) {
    sectionsFootVisible = visible
    if visible { loadMoreSections() }
  }

  /// The next few shelves, and more while the foot stays in view: a batch whose
  /// shelves are empty or off the iPhone (live TV) adds nothing that would push it away.
  func loadMoreSections() {
    guard !isRevealingSections, hasMoreSections else { return }
    isRevealingSections = true
    Task {
      var before: Int
      repeat {
        before = rows.count
        visibleSectionLimit += Self.sectionBatch.next
        Logger.app.info("HomeCatalog: revealing shelves up to \(self.visibleSectionLimit)")
        await fetch()
        // Let the new rows lay out, so the foot has moved off screen if they push it.
        try? await Task.sleep(for: .milliseconds(250))
      } while hasMoreSections && !Task.isCancelled && (sectionsFootVisible || rows.count == before)
      isRevealingSections = false
    }
  }

  /// Typed Movies / Series catalogs have their own section lists and hero banner,
  /// while Continue Watching and Collections live on Watch Now (`contentType == nil`).
  var includesWatchNowExtras: Bool { contentType == nil && kind == nil }
  /// Every catalog shows Continue Watching under its hero; the Movies and Series tabs
  /// only their own kind (Sasha, 2026-11-10: instead of the shortcut buttons there).
  /// Not on a kind's page: Continue Watching's cards don't say which kind they are.
  var includesContinueWatching: Bool { kind == nil }
  /// Without kino.pub the hero fronts the page's TMDB trending row (`guestBannerCards`),
  /// with «Инфо» for Play and the connect offer beside it (Sasha, 2026-12-03: the banner
  /// was missed on guest Home). A kind page has one only where TMDB lists the kind.
  var supportsHeroBanner: Bool {
    if isGuest { return kind.map(Self.guestKinds.contains) ?? true }
    return kind != nil || contentType == nil || contentType == .movie || contentType == .serial
  }

  static let continueWatchingRowID = "continue-watching"

  // MARK: Hero banner pool

  /// Where the hero's titles come from (Sasha, 2026-11-10): the latest 4K releases, not a
  /// draw from the shelves (that drew Harry Potter and Wednesday again and again). Films
  /// by date added, series by their last new episode; Home mixes the two, the Movies and
  /// Series tabs take their own. Kept in the store under their own keys, never shown as
  /// a shelf.
  ///
  /// `trending` (Sasha, 2026-11-30): TMDB's trending of the week that kino.pub has, ahead
  /// of the 4K lists — a film he waited for sat deep in «Новинки» and he only learned it
  /// was there from soap4.me. The 4K lists fill what it leaves. Off with
  /// `FeatureFlag.homeHeroTrending`.
  enum HeroSource: String, CaseIterable, Sendable {
    case trending = "hero-tmdb-trending"
    case movies = "hero-4k-movies"
    case series = "hero-4k-series"
    // A kind page's hero: the kind's most watched this month, any quality.
    case anime = "hero-kind-anime"
    case cartoons = "hero-kind-cartoons"
    case documentaries = "hero-kind-documentaries"
    case tvShows = "hero-kind-tvShows"
    case concerts = "hero-kind-concerts"
    case standup = "hero-kind-standup"

    init?(kind: CatalogKind) {
      self.init(rawValue: "hero-kind-\(kind.rawValue)")
    }

    var kind: CatalogKind? {
      guard rawValue.hasPrefix("hero-kind-") else { return nil }
      return CatalogKind(rawValue: String(rawValue.dropFirst("hero-kind-".count)))
    }

    /// The picture comes from the worker by IMDb id, not kino.pub's wide still: trending
    /// and the kinds (anime and documentaries seldom have kino.pub wide art).
    /// Concerts too: kino.pub's concerts have no IMDb id for the worker to find art by, so
    /// their hero shows kino.pub's own wide still.
    var needsKinopubWide: Bool { self == .movies || self == .series || self == .concerts }

    var filter: LibraryFilter {
      if let kind {
        var filter = LibraryFilter(sort: .views, period: .month)
        filter.kinds = [kind]
        return filter
      }
      var filter: LibraryFilter
      switch self {
      case .trending:
        // Not a kino.pub list: `fetchTrendingHeroItems`.
        filter = LibraryFilter(sort: .recentlyAdded)
      case .movies:
        filter = LibraryFilter(sort: .recentlyAdded)
        filter.contentTypes = [.movie, .documovie]
      case .series:
        filter = LibraryFilter(sort: .recentlyUpdated)
        filter.contentTypes = [.serial, .docuserial]
      default:
        filter = LibraryFilter(sort: .recentlyAdded)
      }
      filter.minimumQuality = .uhd4K
      return filter
    }
  }

  /// Hero sources of this catalog.
  var heroSources: [HeroSource] {
    if let kind { return HeroSource(kind: kind).map { [$0] } ?? [] }
    let latest: [HeroSource]
    switch contentType {
    case .movie: latest = [.movies]
    case .serial: latest = [.series]
    default: latest = [.movies, .series]
    }
    return FeatureFlags.homeHeroTrendingEnabled ? [.trending] + latest : latest
  }

  /// The TMDB list behind `.trending` on this tab.
  private var trendingKind: CatalogTitlesClient.TrendingKind {
    switch contentType {
    case .movie: return .movie
    case .serial: return .tv
    default: return .all
    }
  }

  /// A title the hero may show: it has an IMDb id (the worker finds its art by it), is
  /// no concert (but on the Concerts page), and is recent — a film at most two years old, a series at most six and
  /// still running. Whether the viewer follows, bookmarked or finished it does not
  /// matter: a series watched to the end may be getting new episodes now.
  nonisolated static func isHeroWorthy(_ item: MediaItem, source: HeroSource,
                                       year now: Int = Calendar.current.component(.year, from: Date())) -> Bool {
    // The Concerts page's own hero: its most watched concerts this month, by kino.pub's wide
    // still (`needsKinopubWide`). It drew its skeleton and then nothing, because every
    // concert failed the IMDb test below (Sasha, 2026-12-06).
    if source == .concerts { return item.type == MediaType.concert.rawValue }
    guard let imdb = item.imdb, imdb > 0, item.type != MediaType.concert.rawValue else { return false }
    switch source {
    case .trending:
      // Trending already means "now"; an old series back in the charts with a new
      // season belongs here too.
      return true
    case .movies:
      return item.year >= now - 2
    case .series:
      return item.year >= now - 6 && !item.finished
    default:
      // A kind's most watched this month: watched now is recent enough.
      return true
    }
  }

  /// The hero shows six and draws them once per launch from the head of each list
  /// (`refreshBannerCards`: newest first, a film and a series in turns), so titles past
  /// the first few per source are never shown. It used to ask for 50 per source
  /// (~100 KB each, more than all the shelves together) and kept 78 of them for six
  /// slots (Sasha, 2026-11-29). Now a small page, and another one only when the filter
  /// left fewer than six — an old-titles-only page, or a tab with a single source.
  private static let heroPageSize = 12
  private static let heroWanted = 6
  private static let heroMaxPages = 3

  private func fetchHeroItems(_ source: HeroSource) async throws -> [RowItem] {
    if source == .trending { return try await fetchTrendingHeroItems() }
    var worthy: [MediaItem] = []
    var page = 1
    while true {
      let data = try await itemsService.fetchItems(filter: source.filter, page: page == 1 ? nil : page,
                                                   perPage: Self.heroPageSize)
      worthy += data.items.filter { Self.isHeroWorthy($0, source: source) }
      let total = data.pagination.total
      guard worthy.count < Self.heroWanted, page < min(total, Self.heroMaxPages), !data.items.isEmpty
      else { break }
      page += 1
    }
    return worthy.map(Self.item(for:))
  }
  /// How many trending titles are looked up on kino.pub: the six slots and a few spare
  /// for the ones `isHeroWorthy` drops.
  private static let trendingDetails = 9

  /// TMDB's trending of the week on kino.pub, in TMDB's order (`trendingOnKinopub`: two
  /// worker calls, edge-cached), then each title's kino.pub card without links — kino.pub
  /// has no listing by ids. Kept for `RowKey.heroTrendingTTL`, so that is nine detail
  /// requests every few hours, not per launch.
  private func fetchTrendingHeroItems() async throws -> [RowItem] {
    guard let lookup = metadataService.catalogTitles,
          let titles = await lookup.trendingOnKinopub(trendingKind)
    else { throw URLError(.cannotConnectToHost) }
    var seen = Set<Int>()
    let ids = titles.compactMap(\.kinopubIDs.first).filter { seen.insert($0).inserted }
    let wanted = Array(ids.prefix(Self.trendingDetails))
    logBanner("trending \(trendingKind.rawValue): \(titles.count) on kino.pub, looking up \(wanted.count)")
    let items = await withTaskGroup(of: (Int, MediaItem?).self) { group in
      for (index, id) in wanted.enumerated() {
        group.addTask { [itemsService] in
          (index, try? await itemsService.fetchDetails(for: String(id), excludeLinks: true).item)
        }
      }
      var out: [Int: MediaItem] = [:]
      for await (index, item) in group {
        if let item { out[index] = item }
      }
      return out
    }
    let worthy = wanted.indices.compactMap { items[$0] }
      .filter { Self.isHeroWorthy($0, source: .trending) }
    if worthy.isEmpty, !wanted.isEmpty { throw URLError(.badServerResponse) }
    return worthy.map(Self.item(for:))
  }

  static let collectionsRowID = "collections"
  static let liveTVRowID = "live-tv"
  static let topBookmarksRowID = "top-bookmarks"

  /// How far a horizontal shelf has been paged, per row id.
  ///
  /// Home rows used to be one page each, forever: `fetch(… page: nil)` and the
  /// `pagination` block thrown away. This is the state that was missing — without it
  /// there is nowhere to record "page 3 of 40" or "a request is already in flight",
  /// and a near-end signal has nothing to act on.
  private struct PageCursor {
    var loaded: Int
    var total: Int
    var isLoading = false
    var didFail = false

    var hasMore: Bool { loaded < total }
  }

  /// `@Published` so a shelf redraws its tail tile when paging starts, fails or runs
  /// out — the cursor was private state until it had something to say on screen.
  @Published private var cursors: [String: PageCursor] = [:]

  /// What the shelf for `rowID` should be showing at its trailing edge.
  func paginationState(rowID: String, loadedCount: Int) -> PaginationState {
    guard rowID != Self.continueWatchingRowID, let cursor = cursors[rowID] else {
      // Continue Watching is not paginated, so it is never mid-load and never "all of
      // it" — it is simply a list.
      return .idle
    }
    if cursor.isLoading { return PaginationState(phase: .loading, loadedCount: loadedCount) }
    if cursor.didFail { return PaginationState(phase: .failed, loadedCount: loadedCount) }
    if !cursor.hasMore { return PaginationState(phase: .complete, loadedCount: loadedCount) }
    return .idle
  }

  /// The tail tile's retry. Clears the failure so `loadMore` stops declining.
  func retryPagination(rowID: String) {
    cursors[rowID]?.didFail = false
    loadMore(rowID: rowID)
  }

  /// Empty until the first fetch lands — the screen shows a spinner rather than
  /// stand-in artwork, the way the Apple TV app waits.
  @Published public private(set) var rows: [MediaRow] = []
  /// Up to six banner cards: the latest 4K releases (`HeroSource`).
  @Published public private(set) var bannerCards: [MediaCard] = [] {
    didSet { resolveBannerImages() }
  }
  /// What each banner title's Play button says, when this device has played it: the
  /// detail page's own Play (`MediaActionCatalog.play`) over the payload the player kept
  /// with its positions laid on it. No entry = plain Play. The banner asks the server
  /// for nothing beyond the shelves (Sasha, 2026-10-30).
  @Published public private(set) var bannerPlay: [Int: MediaActionAppearance] = [:]
  /// Title logos for the banner cards, by card id: the worker's logo URL, whose 404 is
  /// the confirmed miss. ``.missing`` only when no worker is configured.
  @Published public private(set) var bannerLogos: [Int: TitleLogoResolution] = [:]
  /// The worker's textless wide frame per banner card, by card id. Kept apart from the
  /// card so its own kino.pub still stays the fallback behind the worker's 404.
  @Published public private(set) var bannerBackdrops: [Int: URL] = [:]
  @Published public private(set) var isLoaded: Bool = false
  /// No kino.pub session: the page shows TMDB's lists (`fetchGuestRows`). Set from the
  /// first frame, so the hero's skeleton never shows on a page that will have no hero.
  @Published private(set) var isGuest = false
  /// The first fetch has come back from the network, not just the cache. Until then an
  /// empty banner is one still on its way: Home draws the hero's skeleton in its place.
  @Published public private(set) var hasFetched: Bool = false
  /// Where the page was scrolled to, for coming back to the section.
  let scrollMemory = ScrollMemory()
  /// True when every shelf failed and there is nothing cached to show — the view
  /// swaps the blank screen for a retry state. Cached rows always win over this flag.
  @Published public private(set) var loadFailed: Bool = false
  /// The failure behind `loadFailed`, so the retry state can say what actually went
  /// wrong (an expired session is not a connection problem).
  @Published public private(set) var loadError: Error?

  private var authState: AuthState
  private var errorHandler: ErrorHandler
  private var itemsService: VideoContentService
  private var actionsService: UserActionsService
  private var collectionsService: CollectionsService
  private var store: ContentStore
  private var localProgressStore: LocalWatchProgressStore
  private let metadataService: MetadataService
  /// Banner cards whose images were already set up.
  private var bannerLookups: Set<Int> = []

#if !os(tvOS)
  /// The banner's trailer (`HomeHeroTrailer`), made the first time the page asks — never
  /// with the flag off. TVOE first; kino.pub's own trailer from the title's details
  /// (links left out) only when TVOE has none, once per title per launch.
  lazy var heroTrailer: HomeHeroTrailer = {
    let trailer = HomeHeroTrailer()
    trailer.resolve = { [weak self] cardID in
      guard let self, let card = self.bannerCards.first(where: { $0.id == cardID }) else { return nil }
      return await self.bannerTrailerURL(itemID: card.itemID)
    }
    trailer.titleFor = { [weak self] cardID in
      self?.bannerCards.first(where: { $0.id == cardID })?.title ?? ""
    }
    return trailer
  }()
  private var bannerTrailers: [Int: HeroTrailerStream?] = [:]

  private func bannerTrailerURL(itemID: Int) async -> HeroTrailerStream? {
    // ivi's links expire within hours: those are asked again (the client keeps them 30 min).
    if let known = bannerTrailers[itemID], known?.url.host() != "ivi-region.cdnvideo.ru" { return known }
    // A TMDB title on the guest hero: TVOE's open stream by its TMDB id (Sasha, 2026-12-10);
    // kino.pub's own trailer needs an account.
    if let external = ExternalTitle(itemID: itemID) {
      let url = await HeroTrailerSource.stream(tmdbKey: external.tmdbKey, metadata: metadataService)
      if url != nil { bannerTrailers[itemID] = url }
      return url
    }
    if let tvoe = await HeroTrailerSource.stream(kinopubID: itemID, kinopubTrailer: nil, metadata: metadataService) {
      bannerTrailers[itemID] = tvoe
      return tvoe
    }
    // Only an answer is remembered: a failed request is asked again next time.
    guard let details = try? await itemsService.fetchDetails(for: String(itemID), excludeLinks: true) else {
      return nil
    }
    let url = details.item.trailerURL.map { HeroTrailerStream(url: $0) }
    bannerTrailers[itemID] = url
    return url
  }
#endif
  private var bag = Set<AnyCancellable>()
  /// Local progress changed while the player was up; repainted when it closes.
  private var needsProgressRepaint = false

  init(itemsService: VideoContentService,
       authState: AuthState,
       errorHandler: ErrorHandler,
       actionsService: UserActionsService = AppContext.shared.actionsService,
       collectionsService: CollectionsService = AppContext.shared.collectionsService,
       store: ContentStore = AppContext.shared.contentStore,
       localProgressStore: LocalWatchProgressStore = AppContext.shared.localProgressStore,
       metadataService: MetadataService = AppContext.shared.metadataService,
       contentType: MediaType? = nil,
       kind: CatalogKind? = nil,
       watchesHome: Bool = true) {
    self.itemsService = itemsService
    self.authState = authState
    self.errorHandler = errorHandler
    self.actionsService = actionsService
    self.collectionsService = collectionsService
    self.store = store
    self.localProgressStore = localProgressStore
    self.metadataService = metadataService
    self.contentType = contentType
    self.kind = kind
    self.isGuest = authState.userState != .authorized
    // Signed out under a mounted page (the shell stays now): the guest page replaces
    // kino.pub's rows, so the last account's shelves are not left showing.
    authState.$userState
      .removeDuplicates()
      .dropFirst()
      .filter { $0 != .authorized }
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self, !self.isGuest else { return }
        Task { await self.fetch() }
      }
      .store(in: &bag)
    guard watchesHome else { return }
    NotificationCenter.default.publisher(for: .localWatchProgressDidChange)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self else { return }
        // The player writes progress every few seconds; Home is under it and nobody
        // sees the rows. Rebuilding them then re-rendered the whole page per tick
        // (`[HomeBanner] pool=…` over a full-screen video, Sasha, 2026-11-23). Repaint
        // once when the player goes away.
        guard PlaybackSession.shared.currentManager == nil else {
          self.needsProgressRepaint = true
          return
        }
        self.assembleRows()
        self.repaintBannerPlay()
      }
      .store(in: &bag)
    PlaybackSession.shared.$manager
      .receive(on: RunLoop.main)
      .sink { [weak self] manager in
        guard let self, manager == nil, self.needsProgressRepaint else { return }
        self.needsProgressRepaint = false
        self.assembleRows()
        self.repaintBannerPlay()
      }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: .contentStoreDidInvalidateWatch)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        // Progress ticks used to invalidate Library watch rows and post this; Home
        // must not re-fetch watching/history/bookmarks while a film is playing.
        guard PlaybackSession.shared.currentManager == nil else { return }
        Task { await self?.refreshContinueWatching() }
      }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: .continueWatchingReplaced)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        // The «Продолжить» page loaded the list afresh and wrote its head to the store.
        guard let self else { return }
        guard PlaybackSession.shared.currentManager == nil else {
          self.needsProgressRepaint = true
          return
        }
        self.assembleRows()
      }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: .continueWatchingCardRemoved)
      .receive(on: RunLoop.main)
      .sink { [weak self] note in
        // A card menu anywhere (this row, the «Продолжить» page) took a card off: repaint
        // from the store, no request. Only when this row shows it — one re-render, not one
        // per catalog.
        guard let self,
              let id = note.userInfo?[ContentStore.removedCardIDKey] as? Int,
              self.rows.first(where: { $0.id == Self.continueWatchingRowID })?
                .cards.contains(where: { $0.id == id }) == true else { return }
        self.assembleRows()
      }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: .homeSectionsConfigurationDidChange)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self else { return }
        self.store.invalidate(family: .catalog)
        self.cursors.removeAll()
        self.assembleRows()
        Task { await self.fetch() }
      }
      .store(in: &bag)
  }

  /// Paints whatever's cached immediately (instant on a warm cache, still empty on a
  /// cold one — same first-launch behaviour as before), then refreshes in the
  /// background only the rows whose TTL expired. A return trip within the TTL costs
  /// zero requests.
  func fetch() async {
    guard authState.userState == .authorized else {
      // Leaving a session: the last account's shelves go now, not when TMDB answers.
      if guestRows == nil {
        guestRows = []
        rows = []
        if !bannerCards.isEmpty { bannerCards = [] }
        liveChannels = []
        isLoaded = false
      }
      isGuest = true
      subscribeForAuth()
      await fetchGuestRows()
      return
    }
    isGuest = false
    guestRows = nil

    assembleRows()
    isLoaded = !rows.isEmpty
    seedCursorsFromStore()

    let collectionsNeedMigration = includesWatchNowExtras
      && store.cards(.collections).contains { !$0.opensCollection }
    let homeSections = activeHomeSections
    let excludeConcerts = SectionVisibilityStore.shared.excludeConcertsOnHome

    let heroSources = supportsHeroBanner && FeatureFlags.homeBannerEnabled ? self.heroSources : []

    await withTaskGroup(of: Void.self) { group in
      for source in heroSources {
        group.addTask { [weak self, store] in
          await store.refreshIfStale(.homeSection(source.rawValue)) { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.fetchHeroItems(source)
          }
        }
      }
      if includesContinueWatching {
        group.addTask { [weak self, store] in
          await store.refreshIfStale(.continueWatching) { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.fetchContinueWatchingCards().map(RowItem.card)
          }
        }
      }
      for spec in homeSections {
        switch spec.source {
        case .filter, .shortcut:
          group.addTask { [weak self, store] in
            await store.refreshIfStale(.homeSection(spec.id)) { [weak self] in
              guard let self else { throw CancellationError() }
              return try await self.fetchHomeSectionItems(spec, excludeConcerts: excludeConcerts)
            }
          }
        case .topBookmarks:
          group.addTask { [weak self, store] in
            await store.refreshIfStale(.homeSection(spec.id)) { [weak self] in
              guard let self else { throw CancellationError() }
              return try await self.fetchTopBookmarksCards().map(RowItem.card)
            }
          }
        case .liveTV:
          group.addTask { [weak self] in
            guard let self else { return }
            await self.fetchLiveChannelsIfNeeded()
          }
        case .collections:
          group.addTask { [weak self, store] in
            if collectionsNeedMigration {
              await store.refresh(.collections) { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.fetchCollectionsPreviewCards().map(RowItem.card)
              }
            } else {
              await store.refreshIfStale(.collections) { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.fetchCollectionsPreviewCards().map(RowItem.card)
              }
            }
          }
        }
      }
    }

    seedCursorsFromStore()
    assembleRows()
    isLoaded = true
    if !hasFetched {
      hasFetched = true
      DiagnosticReports.finishLaunchToContent()
    }
    // Catalog shelves always have content when the network cooperates, so an empty
    // screen with at least one failed shelf means an outage, not an empty account.
    let firstError = homeSections.lazy
      .compactMap { self.store.lastError(.homeSection($0.id)) }
      .first
    loadFailed = rows.isEmpty && firstError != nil
    loadError = rows.isEmpty ? firstError : nil
  }

  // MARK: - Paging a horizontal shelf

  /// The user scrolled a shelf to its last loaded card. Fetches the next page and
  /// appends it, or does nothing when there is nothing left.
  ///
  /// **Continue Watching never pages.** It is not one endpoint with pages: it is a
  /// merge of `watching/movies`, `watching/serials` (twice) and `history`, ordered by
  /// what the user touched last. "Page 2" of that has no meaning on the server.
  func loadMore(rowID: String) {
    guard rowID != Self.continueWatchingRowID,
          rowID != Self.topBookmarksRowID,
          rowID != Self.liveTVRowID else { return }
    guard var cursor = cursors[rowID], cursor.hasMore, !cursor.isLoading, !cursor.didFail
    else { return }

    cursor.isLoading = true
    cursors[rowID] = cursor
    let next = cursor.loaded + 1

    if isGuest {
      Task { [weak self] in await self?.loadMoreGuest(rowID: rowID, from: next) }
      return
    }

    Task { [weak self] in
      guard let self else { return }
      defer { self.cursors[rowID]?.isLoading = false }
      do {
        let items = try await self.fetchPage(next, ofRow: rowID)
        guard !items.isEmpty else {
          // Server says there is another page and hands back nothing: stop asking,
          // rather than retrying on every scroll to the end for the rest of the session.
          self.cursors[rowID]?.total = self.cursors[rowID]?.loaded ?? next
          return
        }
        self.store.appendItems(items, for: try self.storeKey(forRow: rowID))
        self.cursors[rowID]?.loaded = next
        self.cursors[rowID]?.didFail = false
        self.assembleRows()
      } catch {
        // The cursor stays where it was, so a retry asks for the same page again. It is
        // flagged rather than silently retried on the next scroll: a failed page that
        // looks like the end of the catalogue is the thing being fixed here.
        self.cursors[rowID]?.didFail = true
        Logger.app.debug("HomeCatalog: page \(next) of \(rowID) failed: \(error)")
      }
    }
  }

  private func fetchPage(_ page: Int, ofRow rowID: String) async throws -> [RowItem] {
    if rowID == Self.collectionsRowID {
      let data = try await collectionsService.fetchCollections(page: page,
                                                               sort: "views-",
                                                               perpage: Self.shelfPageSize)
      if let total = data.pagination?.total {
        cursors[rowID]?.total = max(total, 1)
      }
      return data.collections.map { RowItem.card(CollectionMediaCard.make(from: $0)) }
    }
    guard let spec = Self.homeSectionSpecsByID[rowID],
          let filter = spec.resolvedFilter(excludeConcerts: SectionVisibilityStore.shared.excludeConcertsOnHome)
    else { return [] }
    let data = try await fetchSpecPage(spec, filter: filter, page: page)
    cursors[rowID]?.total = max(data.pagination.total, 1)
    return data.items.map(Self.item(for:))
  }

  /// Warm cache skips the fetch that writes the cursor. Reconstruct it from the
  /// cards already in the store, and a later `fetchPage` overwrites `total` with
  /// the real pagination. Without this, a TTL-fresh relaunch would paint page 1
  /// and never ask for more.
  private func seedCursorsFromStore() {
    let defaultPerPage = Self.shelfPageSize
    for spec in activeHomeSections {
      guard cursors[spec.id] == nil else { continue }
      switch spec.source {
      case .filter, .shortcut:
        let count = store.cards(.homeSection(spec.id)).count
        guard count > 0 else { continue }
        let loaded = max(1, (count + defaultPerPage - 1) / defaultPerPage)
        cursors[spec.id] = PageCursor(loaded: loaded, total: loaded + 1)
      case .collections:
        let count = store.cards(.collections).count
        guard count > 0 else { continue }
        let loaded = max(1, (count + defaultPerPage - 1) / defaultPerPage)
        cursors[Self.collectionsRowID] = PageCursor(loaded: loaded, total: loaded + 1)
      case .topBookmarks, .liveTV:
        break
      }
    }
  }

  private func storeKey(forRow rowID: String) throws -> RowKey {
    if rowID == Self.collectionsRowID { return .collections }
    guard Self.homeSectionSpecsByID[rowID] != nil else { throw CancellationError() }
    return .homeSection(rowID)
  }

  /// Pull-to-refresh: forces every row to refetch regardless of TTL.
  func refresh() async {
    errorHandler.reset()
    loadFailed = false
    loadError = nil
    cancelBannerLookups()
    if includesWatchNowExtras {
      store.invalidate(family: .watch)
    }
    store.invalidate(family: .catalog)
    // A refresh returns every shelf to page 1, so the cursors have to go back with it —
    // otherwise a row that had reached page 5 would ask for page 6 of a one-page row.
    cursors.removeAll()
    await fetch()
  }

  /// Re-apply local resume onto the cached Continue Watching row. Cheap: no
  /// network. Home's `.task` does not re-run when returning from the player
  /// (`NavigationStack` root stays mounted), so this is also the appear path.
  func repaintFromLocalProgress() {
    assembleRows()
  }

  /// A watch-family invalidate forces a refresh. Foreground checks the row's TTL
  /// so activity on another device can show up without restarting the app.
  ///
  /// While the player is active, only re-apply local progress: the watch-mark
  /// path is the only network that should run then.
  func refreshContinueWatching(onlyIfStale: Bool = false) async {
    guard includesContinueWatching, authState.userState == .authorized else {
      assembleRows()
      return
    }
    if PlaybackSession.shared.currentManager != nil {
      assembleRows()
      return
    }
    guard !onlyIfStale || store.isStale(.continueWatching) else { return }
    // Foreground / return: past the row's minute, so the lists too (finished elsewhere).
    let forceLists = onlyIfStale
    await store.refresh(.continueWatching) { [weak self] in
      guard let self else { throw CancellationError() }
      return try await self.fetchContinueWatchingCards(forceLists: forceLists).map(RowItem.card)
    }
    assembleRows()
  }

  private func assembleRows() {
    // Without kino.pub the page is TMDB's lists (`fetchGuestRows`); the store's kino.pub
    // rows come back on sign-in.
    if let guestRows {
      rows = Self.guestRowsUnderHero(guestRows, hero: bannerCards)
      return
    }
    var assembled: [MediaRow] = []
    if includesContinueWatching {
      let continueWatchingCards = paintedContinueWatchingCards().filter { card in
        switch contentType {
        case .movie: return !card.isSeries
        case .serial: return card.isSeries
        default: return true
        }
      }
      if !continueWatchingCards.isEmpty {
        assembled.append(MediaRow(id: Self.continueWatchingRowID,
                                  title: "Continue Watching".localized,
                                  cards: continueWatchingCards,
                                  destination: Route.continueWatching))
      }
    }

    for spec in activeHomeSections {
      switch spec.source {
      case .filter, .shortcut:
        let cards = store.cards(.homeSection(spec.id))
        guard !cards.isEmpty else { continue }
        let destination = spec.destination(
          excludeConcerts: SectionVisibilityStore.shared.excludeConcertsOnHome
        )
        assembled.append(MediaRow(id: spec.id,
                                  title: spec.title,
                                  cards: cards,
                                  destination: destination))
      case .topBookmarks:
        let cards = store.cards(.homeSection(spec.id))
        guard !cards.isEmpty else { continue }
        assembled.append(MediaRow(id: spec.id,
                                  title: spec.title,
                                  cards: cards))
      case .liveTV:
        // Live TV renders as a dedicated 16:9 channel logo rail (`liveChannels`) on tvOS.
        break
      case .collections:
        let collectionsCards = store.cards(.collections)
        if !collectionsCards.isEmpty {
          assembled.append(MediaRow(id: Self.collectionsRowID,
                                    title: spec.title,
                                    cards: collectionsCards,
                                    destination: Route.collections))
        }
      }
    }

    rows = assembled
    refreshBannerCards(from: assembled)
#if os(tvOS)
    // Watch Now is what the Top Shelf mirrors; a typed catalog is not.
    if includesWatchNowExtras, authState.userState == .authorized {
      TopShelfPublisher.publish(rows: assembled, store: store)
    }
#endif
  }

  private func paintedContinueWatchingCards() -> [MediaCard] {
    Self.paintedContinueWatchingCards(store: store, localProgressStore: localProgressStore)
  }

  /// Read-time overlay: `ContentStore` still holds the last server snapshot (and its
  /// TTL). Local progress paints the bar, hides a just-finished film, and steps a
  /// series to the next episode without rewriting `rows-v2.json` on every player tick.
  ///
  /// Static because it is **the** Continue Watching list, not Home's copy of it: the
  /// player's Up Next tab reads the same cards.
  static func paintedContinueWatchingCards(store: ContentStore,
                                           localProgressStore: LocalWatchProgressStore) -> [MediaCard] {
    let stored = store.cards(.continueWatching)
    let entries = localProgressStore.allEntries()
    // Every play this device made, payload or not, under the fetch's own rules — a title
    // already on the row ranks by it no matter how old the snapshot is.
    let rules = ContinueWatchingPreferences.rules
    let now = Date()
    let playedAt = localProgressStore.lastPlayedByItemID().compactMapValues { record in
      ContinueWatchingOrder.qualifyingPlayDate(record.updatedAt, position: record.position, rules: rules, now: now)
    }
    let locals = entries.map { entry in
      ContinueWatchingLocalOverlay.Local(
        itemID: entry.id,
        isSeries: entry.item.isEpisodicType || entry.season != nil,
        season: entry.season,
        episode: entry.episode,
        isFinished: entry.watch.isFinished,
        isResumable: entry.watch.isResumable,
        progress: entry.watch.resumeFraction,
        updatedAt: entry.updatedAt,
        // The read-time half of the same rule the fetch applies: a title the server has
        // not listed may draw its own card only once it is past the entry floor.
        canInsert: entry.watch.earnsContinueWatchingCard
      )
    }
    let plan = ContinueWatchingLocalOverlay.plan(
      cards: stored.map {
        ContinueWatchingLocalOverlay.Card(itemID: $0.itemID,
                                          isSeries: $0.isSeries,
                                          season: $0.season,
                                          video: $0.video,
                                          activityDate: $0.continueWatchingActivityDate,
                                          progress: $0.progress)
      },
      locals: locals,
      snapshotTakenAt: store.fetchedAt(.continueWatching),
      playedAt: playedAt
    )
    Self.logOverlay(plan: plan, stored: stored, playedAt: playedAt,
                    snapshotTakenAt: store.fetchedAt(.continueWatching))
    let storedByID = Dictionary(stored.map { ($0.itemID, $0) }, uniquingKeysWith: { _, last in last })
    let entryByID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
    return Array(plan.order.compactMap { id -> MediaCard? in
      let base: MediaCard?
      if plan.insertIDs.contains(id), let entry = entryByID[id] {
        let localDetail: MediaItem? = (!entry.item.isEpisodicType && entry.item.playbackAction != .playAgain)
          ? entry.item
          : nil
        base = Self.card(for: WatchingItem(mediaItem: entry.item),
                         detail: localDetail,
                         history: nil,
                         finishedEpisodes: [:],
                         local: entry,
                         isInHistory: true,
                         isInWatchlist: false,
                         cached: nil,
                         reason: .watched(Date(timeIntervalSince1970: entry.updatedAt)))
      } else {
        base = storedByID[id]
      }
      guard let base else { return nil }
      guard let mutation = plan.mutations[id] else { return base }
      let updatedOverlay: String?
      let updatedEpisode: Episode?
      let wasBookmarked = base.overlayLabel == String(localized: "Bookmarked")
      if base.isSeries,
         wasBookmarked || base.season != mutation.season || base.video != mutation.video {
        let seasons = entryByID[id]?.item.seasons
        updatedEpisode = seasons?.first { $0.number == mutation.season }?.episodes
          .first { $0.number == mutation.video }
        updatedOverlay = Self.overlayLabel(isSeries: true, season: mutation.season,
                                           episode: mutation.video,
                                           seasonCount: seasons?.count ?? base.seasonCount,
                                           name: updatedEpisode?.displayName)
      } else if wasBookmarked, !base.isSeries, mutation.progress != nil {
        updatedOverlay = Self.continueReasonLabel(for: .unfinished)
        updatedEpisode = nil
      } else {
        updatedOverlay = base.overlayLabel
        updatedEpisode = nil
      }
      return base.withContinueWatching(progress: mutation.progress,
                                       season: mutation.season,
                                       video: mutation.video,
                                       overlayLabel: updatedOverlay,
                                       durationSeconds: updatedEpisode?.duration,
                                       hoverStillURL: updatedEpisode?.thumbnail)
    }.prefix(ContinueWatchingPreferences.rules.maxItems))
  }

  /// A title may be featured only when kino.pub sent `posters.wide` — not a derived
  /// `/wide/` path. Cards from `ContentStore` carry that on the record; ready-made
  /// cards carry it on `hasSpecifiedWideArtwork`.
  private func isBannerEligible(_ card: MediaCard) -> Bool {
    Self.isBannerEligible(card, record: store.records.record(for: card.ref))
  }

  private static func isBannerEligible(_ card: MediaCard, record: MediaRecord?) -> Bool {
    if card.hasSpecifiedWideArtwork { return true }
    if record?.kinopubWideSpecified == true { return true }
    if record?.entity.artwork.backdropFromSpecifiedWide == true { return true }
    if record?.kinopubWideSpecified == false { return false }
    if card.is4K { return true }
    if card.is4K == false { return false }
    // Record not re-ingested since `kinopubWideSpecified` shipped: keep titles that
    // already carry a wide URL on the card until the catalogue refresh lands.
    if let backdrop = card.backdropURL, !backdrop.isEmpty { return true }
    return false
  }

  private func logBanner(_ message: String) {
    // os_log alone: Xcode's console shows it already, a print beside it doubled each line.
    bannerLog.debug("\(message, privacy: .public)")
  }

  /// Up to six of the latest 4K releases (`HeroSource`, `isHeroWorthy`). Only titles
  /// whose payload sent a `wide` still — derived `/wide/` paths often 404 and leave the
  /// hero empty. Picked once per launch; later refreshes only top it up.
  /// Skipped entirely when `FeatureFlags.homeBannerEnabled` is off — no sampling and
  /// therefore no wide-poster fetches from `HomeBannerCardView`.
  /// Re-reads the banner switch and either samples the shelf or clears it.
  func applyHomeBannerVisibility() {
    refreshBannerCards(from: rows)
  }

  private func refreshBannerCards(from rows: [MediaRow]) {
    // No kino.pub: the hero is the TMDB trending row's, not the 4K lists'.
    if isGuest {
      applyGuestBanner(from: guestRows ?? [])
      if let guestRows { self.rows = Self.guestRowsUnderHero(guestRows, hero: bannerCards) }
      return
    }
    guard supportsHeroBanner, FeatureFlags.homeBannerEnabled else {
      if !bannerCards.isEmpty {
        logBanner("disabled — clearing \(bannerCards.count) card(s)")
        bannerCards = []
      }
      return
    }

    // Trending titles need no kino.pub wide still: the picture is the worker's TMDB
    // backdrop, and TMDB has one for anything in its charts.
    let trendingIDs = Set(heroSources.filter { !$0.needsKinopubWide }
      .flatMap { store.cards(.homeSection($0.rawValue)).map(\.id) })
    let eligible: (MediaCard) -> Bool = { [unowned self] card in
      trendingIDs.contains(card.id) || self.isBannerEligible(card)
    }

    let before = bannerCards.count
    bannerCards = bannerCards.filter(eligible)
    if bannerCards.count != before {
      logBanner("pruned \(before - bannerCards.count) on-screen card(s) — \(bannerCards.count) left")
    }

    // Trending first, in TMDB's order. Then newest first from each 4K source, taken in
    // turns: a film, a series, a film… so Home shows both. Wide artwork is still
    // required there (a derived `/wide/` path can 404).
    var seen = Set<Int>()
    let trending = heroSources.contains(.trending)
      ? store.cards(.homeSection(HeroSource.trending.rawValue)).filter { seen.insert($0.id).inserted } : []
    let lists = heroSources.filter { $0 != .trending }.map { source in
      store.cards(.homeSection(source.rawValue))
        .filter { (!source.needsKinopubWide || isBannerEligible($0)) && seen.insert($0.id).inserted }
    }
    var pool: [MediaCard] = trending
    for index in 0..<(lists.map(\.count).max() ?? 0) {
      for list in lists where index < list.count { pool.append(list[index]) }
    }

    if pool.isEmpty {
      logBanner("pool empty — keeping \(bannerCards.count) on-screen card(s)")
      return
    }

    logBanner("pool=\(pool.count) eligible — on-screen=\(bannerCards.count)")

    // Drawn once per launch: a refresh never touches what is already on screen, it only
    // tops a short banner up to six (Sasha, 2026-10-22).
    // The one exception: trending landed after a first launch had drawn only from the
    // 4K lists. Drawn again once; from then on the hero holds trending and stays put.
    if !bannerCards.isEmpty, !trending.isEmpty, !bannerCards.contains(where: { trendingIDs.contains($0.id) }) {
      bannerCards = Array(pool.prefix(6))
      logBanner("trending arrived — redrawn \(bannerCards.count): \(bannerCards.map { "\($0.id)" }.joined(separator: ", "))")
      return
    }

    if !bannerCards.isEmpty {
      guard bannerCards.count < 6 else { return }
      let missing = pool.filter { card in !bannerCards.contains(where: { $0.id == card.id }) }
      guard !missing.isEmpty else { return }
      let added = missing.prefix(6 - bannerCards.count)
      bannerCards += added
      logBanner("topped up +\(added.count) — now \(bannerCards.count)")
      return
    }

    bannerCards = Array(pool.prefix(6))
    logBanner("picked \(bannerCards.count): \(bannerCards.map { "\($0.id)" }.joined(separator: ", "))")
  }

  /// The banner's pictures are URLs, not lookups: the logo and the textless backdrop
  /// come straight from the worker's image route by kino.pub id (`TitleImageRoute`),
  /// and a 404 is the confirmed miss that letters the name. The detail hero builds the
  /// same URLs, so opening a banner title draws its logo from the artwork cache. Nothing
  /// else is asked for: the words are the shelf card's, Play is from this device.
  private func resolveBannerImages() {
    let live = Set(bannerCards.map(\.id))
    bannerLookups = bannerLookups.intersection(live)
    let images = metadataService.images
    for card in bannerCards where bannerLookups.insert(card.id).inserted {
      applyBannerImages(images, to: card)
    }
    repaintBannerPlay()
  }

  /// The banner's Play in its short form (Sasha, 2026-10-30): «Продолжить» when anything
  /// says the title was started and not finished — this device's own positions, or a
  /// shelf's progress (Continue Watching, history) — and «Смотреть» otherwise. No
  /// episode or bar: the shelf cannot name them without the details.
  private func repaintBannerPlay() {
    let entries = localProgressStore.allEntries()
    var play: [Int: MediaActionAppearance] = [:]
    for card in bannerCards {
      // Nothing to play without a source: the guest hero's button opens the title page.
      if ExternalTitle(itemID: card.id) != nil {
        play[card.id] = Self.guestHeroPlay
        continue
      }
      let local = entries.first(where: { $0.item.id == card.itemID })
      let startedHere = local.map { !$0.finished } ?? false
      let startedOnShelf = !card.isWatched && ((card.progress ?? 0) > 0
        || (card.viewerState.progress?.resumeFraction ?? 0) > 0)
      guard startedHere || startedOnShelf else { continue }
      let title = "Continue".localized
      play[card.id] = MediaActionAppearance(id: .play, chrome: .playPill, systemImage: "play.fill",
                                            title: title, accessibilityLabel: title)
    }
    if bannerPlay != play { bannerPlay = play }
  }

  private func applyBannerImages(_ images: TitleImageRoute, to card: MediaCard) {
    guard !card.opensCollection else {
      bannerLogos[card.id] = .missing
      return
    }
    // A TMDB title (guest Home): the same pictures by its TMDB id.
    if let external = ExternalTitle(itemID: card.id) {
      // With the title's edit token: a picture changed on its page shows here too.
      bannerBackdrops[card.id] = CoverArtwork.editedURL(
        images.url(.backdrop, tmdb: external.tmdbKey, width: ArtworkPixelWidth.backdrop), titleID: card.id)
      bannerLogos[card.id] = CoverArtwork.editedURL(
        images.url(.logo, tmdb: external.tmdbKey, width: ArtworkPixelWidth.logo), titleID: card.id)
        .map { .url($0) } ?? .missing
      return
    }
    bannerBackdrops[card.id] = images.backdrop(kinopubID: card.itemID, imdb: card.imdbID,
                                               width: ArtworkPixelWidth.backdrop)
    bannerLogos[card.id] = images.logo(kinopubID: card.itemID, imdb: card.imdbID,
                                         width: ArtworkPixelWidth.logo).map { .url($0) } ?? .missing
  }

  private func cancelBannerLookups() {
    bannerLookups.removeAll()
    bannerLogos.removeAll()
  }

  // MARK: - Continue watching actions

  /// Clears history for the title and drops it from the row immediately — the store
  /// mutation is the source of truth `assembleRows()` reads back, so no local `rows`
  /// bookkeeping is needed here anymore.
  func hide(_ card: MediaCard) {
    store.removeCard(id: card.id, from: .continueWatching)
    localProgressStore.clear(id: card.itemID)
    assembleRows()
    Task {
      do {
        try await actionsService.clearHistoryForItem(id: card.itemID)
      } catch {
        errorHandler.setError(error)
        store.invalidate(family: .watch)
        await fetch()
      }
    }
  }

  /// Marks the resume point's episode (or the film) watched, then removes the card —
  /// Continue Watching has nothing left to offer for a finished title.
  /// Afterwards the row refetches, as after any mark: a series comes back on its next
  /// episode, a finished film or bookmark stays off.
  func toggleWatched(_ card: MediaCard) {
    // A film card without a video number is its one video — the same answer the card
    // menu gives (`MediaCardMenuCoordinator.toggleWatched`). Guarding on `video` alone
    // made «Отметить просмотренным» on a bookmarked title do nothing at all.
    guard let video = card.video ?? (card.isSeries ? nil : 1) else { return }
    store.removeCard(id: card.id, from: .continueWatching)
    localProgressStore.clear(id: card.itemID)
    assembleRows()
    Task {
      do {
        try await actionsService.toggleWatching(id: card.itemID, video: video, season: card.season)
        Self.forgetTitleDetails(card.itemID)
        store.invalidate(family: .watch)
      } catch {
        errorHandler.setError(error)
        store.invalidate(family: .watch)
        await fetch()
      }
    }
  }

  // MARK: - Continue watching

  /// The row (`ContinueWatchingOrder` says what goes on it and why). Sources: the three
  /// watching lists for unfinished titles and new episodes, local plays and bookmarks.
  /// The row stays at `rules.maxItems`. The header's page asks for a longer cut of
  /// the same ranking and writes its first `rules.maxItems` back as the row.
  func expandedContinueWatching() async throws -> [MediaCard] {
    let cards = try await fetchContinueWatchingCards(limit: Self.expandedContinueWatchingCap)
    // The same ranking as Home's row, only longer: the row is its head. Home kept the
    // snapshot it had and showed «Динк» the page had just dropped (finished on the
    // iPhone; Sasha, 2026-12-09) — hand it this fresher list, no extra request.
    store.setItems(cards.prefix(ContinueWatchingPreferences.rules.maxItems).map(RowItem.card),
                   for: .continueWatching)
    NotificationCenter.default.post(name: .continueWatchingReplaced, object: nil)
    return cards
  }

  /// Past the sideways row, still short of a years-long abandoned list.
  private static let expandedContinueWatchingCap = 48

  /// The three watching lists for «Недосмотрено», each `nil` on failure (logged).
  private func unfinishedLists(force: Bool) async -> ([WatchingItem]?, [WatchingItem]?, [WatchingItem]?) {
    let watching = WatchingListCache.shared
    let service = itemsService
    let movies = Task { try await watching.movies(using: service, force: force) }
    let serials = Task { try await watching.serials(subscribedOnly: false, using: service, force: force) }
    let followed = Task { try await watching.serials(subscribedOnly: true, using: service, force: force) }
    func value(_ name: String, _ result: Result<[WatchingItem], Error>) -> [WatchingItem]? {
      switch result {
      case .success(let items): return items
      case .failure(let error):
        Logger.app.error("Unfinished \(name, privacy: .public) failed (force=\(force)): \(String(describing: error), privacy: .public)")
        return nil
      }
    }
    return (value("movies", await movies.result),
            value("serials", await serials.result),
            value("followed", await followed.result))
  }

  /// The Library's «Недосмотрено» (Sasha, 2026-11-29): kino.pub's own unfinished lists,
  /// `/v1/watching/serials?subscribed=0` (minus followed series, those are «Подписки») and
  /// `/v1/watching/movies`, each in the order the server sends — no ranking, no bookmarks, no local plays mixed in. That is the
  /// difference from the Home row's «see all» (`expandedContinueWatching`), which this tab
  /// showed before: there a series with no dated reason ranked `unfinished`, behind every
  /// bookmark and new episode, so one watched last week sat at the very end.
  /// Same card as the row (offered episode, progress), so a payload per title.
  func unfinishedCards() async throws -> (serials: [MediaCard], movies: [MediaCard]) {
    // At launch the tab can ask before sign-in settles, and a watch invalidation (Home,
    // the sidebar sync) cancels requests coalesced in `WatchingListCache` — both lists
    // failed with nothing logged (2026-11-29). Wait for sign-in, log each failure, and
    // ask again once with fresh requests before giving up.
    if authState.userState != .authorized {
      for await state in authState.$userState.values where state == .authorized { break }
    }
    var (moviesResult, serialsResult, followed) = await unfinishedLists(force: false)
    if moviesResult == nil, serialsResult == nil {
      (moviesResult, serialsResult, followed) = await unfinishedLists(force: true)
    }
    if moviesResult == nil, serialsResult == nil {
      throw ContinueWatchingFetchError.allSourcesFailed
    }
    let followedIDs = Set((followed ?? []).map(\.id))
    var seen = Set<Int>()
    // Followed series live in «Подписки»; here only the rest (Sasha, 2026-11-29).
    let serials = (serialsResult ?? []).filter { !followedIDs.contains($0.id) && seen.insert($0.id).inserted }
    let movies = (moviesResult ?? []).filter { seen.insert($0.id).inserted }
    let listed = Set((serials + movies).map(\.id))
    // First entry per id wins, as `uniquingKeysWith: { first, _ in first }` did.
    var localByID: [Int: LocalWatchEntry] = [:]
    for entry in localProgressStore.allEntries() where localByID[entry.id] == nil {
      localByID[entry.id] = entry
    }
    let plays = localProgressStore.lastPlayedByItemID()
    func version(_ item: WatchingItem) -> String {
      [item.watched, item.total, item.new,
       plays[item.id].map { Int($0.updatedAt.timeIntervalSince1970) }]
        .map { $0.map(String.init) ?? "-" }.joined(separator: "/")
    }
    // `titleDetails` asks for at most `detailLimit` at once; the lists run to ~50 each.
    var details: [Int: MediaItem] = [:]
    let all = serials + movies
    for start in stride(from: 0, to: all.count, by: Self.detailLimit) {
      let chunk = Array(all[start..<min(all.count, start + Self.detailLimit)])
      let versions = Dictionary(uniqueKeysWithValues: chunk.map { ($0.id, version($0)) })
      details.merge(await titleDetails(for: chunk, serverListed: listed, versions: versions)) { _, new in new }
    }
    // Plain loops, no local function: Xcode 26.6's Release build (TestFlight) refused a
    // local function capturing `localByID` ("sending 'localByID' risks causing data races").
    var serialCards: [MediaCard] = []
    var movieCards: [MediaCard] = []
    for (index, list) in [serials, movies].enumerated() {
      for item in list {
        guard let card = Self.card(for: item,
                                   detail: details[item.id],
                                   history: nil,
                                   finishedEpisodes: [:],
                                   local: localByID[item.id],
                                   isInHistory: localByID[item.id] != nil,
                                   isInWatchlist: followedIDs.contains(item.id),
                                   cached: nil,
                                   versionInTitle: true) else { continue }
        if index == 0 { serialCards.append(card) } else { movieCards.append(card) }
      }
    }
    return (serialCards, movieCards)
  }

  /// `forceLists`: the three watching lists from the network, not `WatchingListCache`'s
  /// copy of up to three minutes — a foreground check is about another device's plays.
  private func fetchContinueWatchingCards(limit: Int? = nil, forceLists: Bool = false) async throws -> [MediaCard] {
    let rules = ContinueWatchingPreferences.rules
    let cap = limit ?? rules.maxItems
    let watching = WatchingListCache.shared
    let knownAdds = rules.includesBookmarks ? BookmarkMembershipStore.shared.addedDates() : [:]
    async let moviesTask = try? watching.movies(using: itemsService, force: forceLists)
    async let allSerialsTask = try? watching.serials(subscribedOnly: false, using: itemsService, force: forceLists)
    async let watchlistTask = try? watching.serials(subscribedOnly: true, using: itemsService, force: forceLists)
    async let bookmarksTask = recentBookmarks(rules: rules, knownAdds: knownAdds)

    let moviesResult = await moviesTask
    let serialsResult = await allSerialsTask
    let watchlistResult = await watchlistTask
    let bookmarked = await bookmarksTask

    // Each source degrades independently (one endpoint down still shows the other
    // three) — but if every single one failed, this is a network outage, not "the
    // user has nothing to continue watching". Throw so the store keeps the last
    // known-good row instead of caching an empty one.
    if moviesResult == nil, serialsResult == nil, watchlistResult == nil {
      throw ContinueWatchingFetchError.allSourcesFailed
    }

    let movies = moviesResult ?? []
    let serials = serialsResult ?? []
    let watchlist = watchlistResult ?? []
    // No `/v1/history` (Sasha, 2026-11-23): the three watching lists say what is
    // unfinished; dates come from this device and the title payloads only.
    let watchlistIDs = Set(watchlist.map(\.id))
    let unfinishedIDs = Set(movies.map(\.id) + serials.map(\.id))
    let localEntries = localProgressStore.allEntries()
    let localByID = Dictionary(uniqueKeysWithValues: localEntries.map { ($0.id, $0) })
    // Dates and play heads straight from the resume points: a play counts for the order
    // even when the title's payload is missing (it just cannot draw a card from it).
    let plays = localProgressStore.lastPlayedByItemID()
    let lastSeen = plays.mapValues(\.updatedAt)
    let cached = store.cards(.continueWatching)
    let cachedByID = Dictionary(cached.map { ($0.itemID, $0) }, uniquingKeysWith: { _, last in last })

    var pool = ContinueWatchingOrder.mergePool(movies: movies, serials: serials, watchlist: watchlist)

    // This device's plays can lead the server. A finished series episode may have a
    // successor. A local-only film needs to still be in progress and past the entry floor.
    for entry in localEntries {
      let isSeries = entry.item.isEpisodicType || entry.season != nil
      if entry.watch.isFinished, !isSeries { continue }
      if !pool.contains(where: { $0.id == entry.id }),
         entry.watch.isFinished || entry.watch.earnsContinueWatchingCard {
        pool.append(WatchingItem(mediaItem: entry.item))
      }
    }

    var bookmarkedAt: [Int: Date] = [:]
    if !bookmarked.isEmpty {
      bookmarkedAt = ContinueWatchingOrder.bookmarkDates(
        folders: bookmarked.map { (updated: $0.updated, itemIDs: $0.items.map(\.id)) },
        knownAdds: knownAdds
      )
      for item in bookmarked.flatMap(\.items)
      where bookmarkedAt[item.id] != nil && !pool.contains(where: { $0.id == item.id }) {
        pool.append(WatchingItem(mediaItem: item))
      }
    }

    // A finished film stays out even if it was added to a bookmark folder.
    pool.removeAll { item in
      !item.isEpisodicType && localByID[item.id]?.watch.isFinished == true
    }

    // The details payload gives the server's watch state for local plays and bookmarks.
    let serverListed = unfinishedIDs.union(watchlistIDs)
    // Refresh the details payload when the server's counts or local viewing activity change.
    func version(_ item: WatchingItem) -> String {
      [item.watched, item.total, item.new,
       plays[item.id].map { Int($0.updatedAt.timeIntervalSince1970) }]
        .map { $0.map(String.init) ?? "-" }.joined(separator: "/")
    }

    // "When did the new episode come out" is only on the title's payload (`updated_at`);
    // the list carries none. It is sorted by that date, newest first (live 2026-10-25),
    // so the row's worth from its top is all that can make the row.
    let released = Array(watchlist.filter(\.hasNewEpisodes).prefix(cap))
    var details = await titleDetails(for: released,
                                     serverListed: serverListed,
                                     versions: Dictionary(uniqueKeysWithValues: released.map { ($0.id, version($0)) }))

    let candidates = pool.map { item in
      ContinueWatchingOrder.Candidate(
        item: item,
        lastSeen: lastSeen[item.id],
        position: plays[item.id]?.position,
        isSubscribed: watchlistIDs.contains(item.id),
        updatedAt: details[item.id].flatMap { $0.updatedAt > 0 ? Date(timeIntervalSince1970: TimeInterval($0.updatedAt)) : nil },
        bookmarkedAt: bookmarkedAt[item.id],
        isListedUnfinished: unfinishedIDs.contains(item.id)
      )
    }
    // The whole ranking, drawn from the top until the row is full: a series whose every
    // episode is watched ranks by its last play and has no card (`playAgain`), and four
    // such titles at the top left the row at 11 (2026-10-25). Payloads are asked for a
    // batch at a time, so a full row costs no more than it did.
    let ranked = ContinueWatchingOrder.ranked(candidates, rules: rules, limit: pool.count)
    Self.logRanking(ranked, plays: plays)
    var cards: [MediaCard] = []
    var next = 0
    var rounds = 0
    while cards.count < cap, next < ranked.count, rounds < Self.drawRounds {
      rounds += 1
      let batch = Array(ranked[next..<min(ranked.count, next + cap - cards.count + Self.spareCards)])
      next += batch.count
      let items = batch.map(\.item)
      let versions = Dictionary(uniqueKeysWithValues: items.map { ($0.id, version($0)) })
      details.merge(await titleDetails(for: items, serverListed: serverListed, versions: versions)) { _, new in new }
      cards += batch.compactMap { entry in
        let item = entry.item
        var card = Self.card(for: item,
                             detail: details[item.id],
                             history: nil,
                             finishedEpisodes: [:],
                             local: localByID[item.id],
                             isInHistory: localByID[item.id] != nil,
                             isInWatchlist: watchlistIDs.contains(item.id),
                             cached: cachedByID[item.id],
                             reason: entry.reason)
        card?.continueWatchingActivityDate = entry.activityDate
        return card
      }
    }
    return Array(cards.prefix(cap))
  }

  /// One line per fetch: why each title ranks where it does, and whether its play date is
  /// this device's. Public, so a pasted Pulse / Console log answers "why is this first".
  private static func logRanking(_ ranked: [ContinueWatchingOrder.Ranked], plays: [Int: WatchRecordValue]) {
    let entries = ranked.map { entry -> String in
      let reason: String
      switch entry.reason {
      case .watched: reason = "watched"
      case .released: reason = "released"
      case .bookmarked: reason = "bookmarked"
      case .unfinished: reason = "unfinished"
      }
      let activity = entry.activityDate == .distantPast ? "-" : String(Int(entry.activityDate.timeIntervalSince1970))
      let local = plays[entry.item.id].map { String(Int($0.updatedAt.timeIntervalSince1970)) } ?? "-"
      return "\(entry.item.id):\(reason)@\(activity) local=\(local)"
    }.joined(separator: " ")
    Logger.app.info("ContinueWatching fetch: \(entries, privacy: .public)")
  }

  /// One line per read-time overlay: the snapshot's age, this device's play dates for the
  /// titles on the row, and the order that comes out.
  private static func logOverlay(plan: ContinueWatchingLocalOverlay.Plan,
                                 stored: [MediaCard],
                                 playedAt: [Int: Date],
                                 snapshotTakenAt: Date?) {
    let onRow = Set(stored.map(\.itemID))
    let plays = playedAt.filter { onRow.contains($0.key) }
      .sorted { $0.value > $1.value }
      .map { "\($0.key)@\(Int($0.value.timeIntervalSince1970))" }
      .joined(separator: " ")
    let snapshot = snapshotTakenAt.map { String(Int($0.timeIntervalSince1970)) } ?? "-"
    let order = plan.order.map(String.init).joined(separator: ",")
    let inserted = plan.insertIDs.map(String.init).joined(separator: ",")
    let line = "snapshot=\(snapshot) plays=[\(plays)] order=[\(order)] inserted=[\(inserted)]"
    // The overlay runs on every assemble and every player tick: log a change, not a repeat.
    guard line != lastOverlayLog else { return }
    lastOverlayLog = line
    Logger.app.info("ContinueWatching overlay: \(line, privacy: .public)")
  }

  private static var lastOverlayLog = ""

  /// Drawn past what the row still needs, for cards that turn out to have nothing to offer.
  private static let spareCards = 4

  /// Batches drawn at most — a long account's ranking runs to a hundred titles, and three
  /// batches of payloads is where a row that still is not full has to settle.
  private static let drawRounds = 3

  /// Bookmark folders added to within the window, newest first, with their first page
  /// of items (newest first too). A failure is no bookmarks, not a failed row.
  /// Folder list and pages go through `BookmarkFoldersStore` + `ContentStore` — no
  /// parallel raw `/v1/bookmarks` from this path.
  private func recentBookmarks(
    rules: ContinueWatchingOrder.Rules, knownAdds: [Int: Date]
  ) async -> [(updated: Date, items: [MediaItem])] {
    guard rules.includesBookmarks else { return [] }
    let folders = await BookmarkFoldersStore.shared.refreshIfStale(using: itemsService)
    let now = Date()
    var recentByFolder: [Int: Date] = [:]
    for (itemID, addedAt) in knownAdds where now.timeIntervalSince(addedAt) <= rules.window {
      for folderID in BookmarkMembershipStore.shared.folderIDs(for: itemID) {
        recentByFolder[folderID] = max(recentByFolder[folderID] ?? .distantPast, addedAt)
      }
    }
    let fresh = folders.recentlyUpdatedFirst()
      .map { folder in
        let updated = Date(timeIntervalSince1970: TimeInterval(folder.updated))
        let latest = max(updated, recentByFolder[folder.id] ?? .distantPast)
        return (folder: folder, updated: updated, latest: latest)
      }
      .filter {
        ($0.folder.count != "0" || recentByFolder[$0.folder.id] != nil) &&
          now.timeIntervalSince($0.latest) <= rules.window
      }
      .sorted { $0.latest > $1.latest }
      .prefix(Self.bookmarkFolderLimit)
    var result: [(updated: Date, items: [MediaItem])] = []
    for (folder, updated, _) in fresh {
      let items = await folderMediaItems(id: folder.id)
      result.append((updated, items))
    }
    return result
  }

  /// First page of a bookmark folder via `ContentStore` (coalesced + TTL).
  private func folderMediaItems(id: Int) async -> [MediaItem] {
    await store.refreshIfStale(.folder(id)) { [itemsService] in
      try await itemsService.fetchBookmarkItems(id: "\(id)", page: nil).items.map(RowItem.title)
    }
    return store.cards(.folder(id)).compactMap { ListedItemCache.shared.item(id: $0.id) }
  }

  /// Folders looked into per refresh. The row takes at most `maxBookmarks` bookmarks,
  /// and those come from the folders added to last.
  private static let bookmarkFolderLimit = 3

  /// How many titles one refresh may fetch payloads for: the whole row. Anything past it
  /// is a guess from counts (`ContinueWatchingEpisode.forSeries`).
  private static let detailLimit = ContinueWatchingOrder.maxItems + spareCards

  /// Payloads already fetched this session, with the version they answered
  /// (`fetchContinueWatchingCards`). A refresh reuses one until its title moves. Not on
  /// disk: tvOS purges `Caches/`, and a cold launch asking once is the price.
  private static var detailCache: [Int: (version: String, item: MediaItem)] = [:]

  /// Payload requests in flight at once (`titleDetails`).
  private static let detailConcurrency = 4

  /// A watch mark on this title: its kept payload says what was watched before it. A
  /// bookmark's version (the folder's counts, no local play) does not move with the mark,
  /// so the refetch after it painted the old card back — «Отметить просмотренным» on
  /// «Пираты XXI века» in «Продолжить» left it there (Sasha, 2026-11-30).
  static func forgetTitleDetails(_ itemID: Int) {
    detailCache[itemID] = nil
  }

  /// The series behind the cards, because **only the title itself knows where its
  /// seasons end and which episodes the server counts as watched.** Without it the row
  /// offered "S1, E9" on an eight-episode season (nothing to play at all) and re-offered
  /// an episode whose last five minutes were credits.
  ///
  /// **A title the server's watching lists do not carry** — it came in from history or
  /// this device — is always asked for, film or series. Leaving the lists is how the server
  /// says "done", and history only has a play head, which our time window judges
  /// differently from the server's own watched flag: VisionQuest S1E2 at 2434 of 2706 s
  /// was watched on the detail page and "in progress" here (2026-10-16). The payload's
  /// flags are the same answer the detail page gives.
  ///
  /// Every series is asked for too: only its payload knows where seasons end and which
  /// episodes the server counts as watched. A guess from counts offered Invasion
  /// Every series, multi-version film (`subtype: multi`) and concert is asked for, plus
  /// non-listed titles: only the title itself knows where seasons end, what the server
  /// counts as watched, and which version/cut or concert set is in progress. A payload is
  /// reused while its title has not moved (`versions`), so a refresh after nothing
  /// happened costs no request. Remaining slots inside `detailLimit` also fetch listed
  /// single-video films (for sneak-peek metadata or genre-filed concerts).
  private func titleDetails(for items: [WatchingItem],
                            serverListed: Set<Int>,
                            versions: [Int: String]) async -> [Int: MediaItem] {
    var byID: [Int: MediaItem] = [:]
    var priorityIDs: [Int] = []
    var secondaryIDs: [Int] = []
    for item in items {
      if let hit = Self.detailCache[item.id], hit.version == versions[item.id] {
        byID[item.id] = hit.item
        continue
      }
      if !serverListed.contains(item.id) || item.isEpisodicType || item.isMultiVersion || item.isConcert {
        priorityIDs.append(item.id)
      } else {
        secondaryIDs.append(item.id)
      }
    }
    let ids = Array((priorityIDs + secondaryIDs).prefix(Self.detailLimit))
    guard !ids.isEmpty else { return byID }

    // At most `detailConcurrency` payloads in flight: sixteen at once on every return to
    // the app is a burst kino.pub reads as a bot (account banned 2026-12-03).
    return await withTaskGroup(of: (Int, MediaItem?).self) { group in
      var pending = ids.makeIterator()
      let service = itemsService
      for _ in 0..<Self.detailConcurrency {
        guard let id = pending.next() else { break }
        group.addTask { await Self.fetchTitleDetail(id: id, using: service) }
      }
      for await (id, item) in group {
        if let next = pending.next() {
          group.addTask { await Self.fetchTitleDetail(id: next, using: service) }
        }
        guard let item else { continue }
        byID[id] = item
        if let version = versions[id] { Self.detailCache[id] = (version, item) }
      }
      return byID
    }
  }

  nonisolated private static func fetchTitleDetail(id: Int, using itemsService: VideoContentService) async -> (Int, MediaItem?) {
    var item = try? await itemsService.fetchDetails(
      for: "\(id)",
      excludeLinks: FeatureFlags.seriesDetailsWithoutLinks
    ).item
    // Every `/v1/watching*` call keys on the item id, and an episode only carries
    // it once its season has been stamped — see `Episode.metadata`.
    item?.stampSeasons()
    return (id, item)
  }

  /// Continue-watching cards are landscape wide covers — episode stills are too
  /// anonymous to recognise a title from across the room. History still supplies the
  /// S/E label and resume bar; local progress fills gaps before the server catches up.
  static func card(for item: WatchingItem,
                           detail: MediaItem?,
                           history: HistoryEntry?,
                           finishedEpisodes: [Int: Set<Int>],
                           local: LocalWatchEntry?,
                           isInHistory: Bool,
                           isInWatchlist: Bool,
                           cached: MediaCard?,
                           reason: ContinueWatchingOrder.Reason? = nil,
                           versionInTitle: Bool = false) -> MediaCard? {
    let isSeries = item.isEpisodicType
    let video: Int?
    let season: Int?
    // True while the viewer is mid-video: only then do a progress bar and a "N left"
    // label belong on the card. A film is always "resuming" — there is one video.
    var isResuming = true
    // A title in several videos: the one the card offers, with its own progress and runtime.
    var offeredVersion: PlaybackVariant?

    if isSeries {
      // The newest history row is where the viewer *was*, not what to play next: on a
      // finished episode this offered it again, with its full runtime under it.
      if let detail, detail.isSeries {
        // The title's own answer, and the same one the detail page's Play button gives —
        // first episode the server does not count as watched, across season boundaries.
        // `playAgain` means there is no such episode: every *on-service* one is watched
        // (unreleased placeholders do not count), and a caught-up series has no business
        // in Continue Watching while the rail says «через N дней».
        guard detail.playbackAction != .playAgain,
              let (nextSeason, episode) = detail.primaryEpisode,
              episode.isOnService else { return nil }
        video = episode.number
        season = nextSeason.number
        isResuming = episode.watchProgress.isResumable
      } else {
        // No payload for this one (request failed, or past the fetch cap): fall back to
        // what history and the counters can say. Which season the viewer is in, and
        // everything history says they finished in it — history is ordered by when a
        // row was played, so the newest row is not the furthest episode.
        let currentSeason = history?.media?.snumber ?? local?.season ?? cached?.season
        let next = ContinueWatchingEpisode.forSeries(
          local: local.map { ($0.season, $0.episode, $0.watch.isFinished) },
          history: history.map { ($0.media?.snumber, $0.media?.number, $0.watchProgress?.isFinished ?? false) },
          finishedInSeason: currentSeason.flatMap { finishedEpisodes[$0] } ?? [],
          watchedCount: item.watched,
          total: item.total
        )
        // Live sources beat the last snapshot's S/E — trusting cache here is why
        // a refetch left the same episode on screen after another device moved on.
        if next.hasEpisode {
          video = next.episode
          season = next.season ?? cached?.season
          isResuming = next.isResuming
        } else if (item.new ?? 0) > 0 {
          video = cached?.video
          season = cached?.season ?? next.season
          isResuming = cached?.progress != nil
        } else if case .bookmarked = reason {
          // Play will resolve the first available episode when it fetches the title.
          video = nil
          season = nil
          isResuming = false
        } else {
          return nil
        }
      }
    } else if let detail, detail.playbackVariants.count > 1 {
      // A title in several videos — a concert in sets, a film's cuts (`subtype: multi`):
      // prefer the variant currently being watched, else the first unwatched one.
      let choices = detail.playChoices
      let localResumableVideo = (local?.watch.isResumable == true) ? local?.episode : nil
      let next = localResumableVideo.flatMap { videoNumber in
        choices.first(where: { $0.number == videoNumber && !$0.isWatched })
      } ?? (detail.isMultiVersion
            ? choices.first(where: { !$0.isWatched && $0.watchProgress.hasStarted })
            : nil)
        ?? choices.first(where: { !$0.isWatched })
      guard let next else { return nil }
      video = next.number
      season = nil
      offeredVersion = next
    } else {
      // The film's own flag, when we asked for it: watched is watched, whatever the play
      // head says about the credits.
      if let detail, detail.playbackAction == .playAgain { return nil }
      video = history?.media?.number ?? local?.episode ?? 1
      season = nil
    }

    // The episode the card actually offers, when the payload gave us one — its own
    // progress and runtime, not the previous episode's.
    let offered = detail?.seasons?
      .first { $0.number == season }?.episodes
      .first { $0.number == video }
    let localSeasons = local?.item.seasons
    let seasonCount = (detail?.seasons ?? localSeasons)?.count
    let localEpisode = localSeasons?.first { $0.number == season }?.episodes
      .first { $0.number == video }
    let filmVideo = detail?.videos?.first { $0.number == video }
    let resumableLocal = isSeries && (local?.season != season || local?.episode != video) ? nil : local
    let resumableHistory = isSeries && (history?.media?.snumber != season || history?.media?.number != video)
      ? nil : history
    let sameCachedVideo = cached?.season == season && cached?.video == video
    // Episode resume only — never serial watched/total (that is not a scrubber) — and
    // never the *previous* episode's progress under a fresh one.
    let episodeProgress = (offeredVersion?.watchProgress.resumeFraction)
      ?? (isResuming ? (offered?.watchProgress.resumeFraction ?? resumableLocal?.watch.resumeFraction
        ?? filmVideo?.watchProgress.resumeFraction ?? resumableHistory?.progress) : nil)
    let durationSeconds = [offered?.duration, offeredVersion?.duration, filmVideo?.duration,
                           localEpisode?.duration, sameCachedVideo ? cached?.durationSeconds : nil,
                           Self.durationSeconds(history: resumableHistory, local: resumableLocal)]
      .compactMap { $0 }.first { $0 >= 60 }
    // The offered episode, named when the payload names it.
    let episodeOverlay = Self.overlayLabel(isSeries: isSeries, season: season, episode: video,
                                           seasonCount: seasonCount,
                                           name: offered?.displayName ?? localEpisode?.displayName)
    // The episodes after the one offered: `new` counts the offered one too, so «+ ещё 1»
    // showed with nothing past it (Sasha, 2026-10-30). The label itself is off for now
    // (`MediaCardView.showsMoreEpisodesCount`).
    let newCount = item.new.flatMap { $0 > 1 ? $0 - 1 : nil }

    let posters = detail?.posters ?? history?.item.posters ?? local?.item.posters ?? item.posters
    let wide = MediaCard.titleWideArtwork(posters: posters)
      ?? Self.landscapeImageURL(for: item, history: history, local: local)
    let presentation = MediaPresentationProfile(type: item.type, genres: detail?.genres ?? [])
    let localized = detail?.localizedTitle ?? item.localizedTitle
    let original = detail.flatMap { $0.originalTitle != $0.localizedTitle ? $0.originalTitle : nil }
      ?? item.originalTitle
    var title = presentation.cardTitle(localized: localized, original: original)
    var concertShow: String?
    if offeredVersion != nil {
      // Several videos: the title on one line, the one in progress under it.
      title = Self.joinedConcertTitle(title)
    } else if presentation.kind == .concert, let split = Self.splitConcertTitle(title) {
      // One video: the artist, then the show — «Peter Gabriel» / «New Blood - Live…».
      title = split.artist
      concertShow = split.show
    }
    // The details can reveal a play from another device that was missing in the lists.
    let cardReason: ContinueWatchingOrder.Reason?
    if case .bookmarked = reason, detail?.playbackAction == .resume {
      cardReason = .unfinished
    } else {
      cardReason = reason
    }
    var overlay = Self.continueWatchingSubtitle(
      isSeries: isSeries,
      episodeLabel: episodeOverlay,
      offeredVersionName: offeredVersion?.name,
      concertShow: concertShow,
      reason: cardReason
    )
    // «Недосмотрено»: a film's version on the title line, «Амадей · Театральная версия»,
    // so every film card there is one line (Sasha, 2026-11-29).
    if versionInTitle, !isSeries, let version = overlay {
      title = [title, version].joined(separator: " · ")
      overlay = nil
    }
    // kino.pub's frame of what the card offers. Under the pointer `MediaCardView` asks the
    // worker for the title page's own picture of it and keeps this as the fallback.
    let hoverStill = [offered?.thumbnail, offeredVersion?.thumbnail, localEpisode?.thumbnail,
                      resumableHistory?.media?.thumbnail, sameCachedVideo ? cached?.hoverStillURL : nil]
      .compactMap { $0 }.first { !$0.isEmpty }
    let unwatched = (isSeries && isInWatchlist)
      ? item.unwatchedCount.flatMap { $0 > 0 ? $0 : nil }
      : nil
    let typeKey = detail?.type ?? item.type
    let genres = detail.map { KinoPubMediaMapping.genres($0.genres, type: typeKey) } ?? []
    let year = detail.flatMap { $0.year > 0 ? $0.year : nil }
    var card = MediaCard(id: item.id,
                     posterURL: posters.medium.isEmpty ? item.posters.medium : posters.medium,
                     title: title,
                     subtitle: original,
                     progress: episodeProgress,
                     badge: newCount.map { "+\($0)" },
                     backdropURL: wide,
                     hasSpecifiedWideArtwork: posters.hasSpecifiedWide,
                     landscapeImageURL: wide,
                     overlayLabel: overlay,
                     offeredName: offeredVersion?.name,
                     hoverStillURL: hoverStill.flatMap { $0.isEmpty ? nil : $0 },
                     itemID: item.id,
                     video: video,
                     season: season,
                     seasonCount: seasonCount,
                     mediaID: isResuming ? history?.media?.id : nil,
                     isWatched: false,
                     isSeries: isSeries,
                     isInHistory: isInHistory,
                     viewerState: ViewerState(isFollowing: isSeries ? isInWatchlist : nil),
                     year: year,
                     unwatchedEpisodes: unwatched,
                     durationSeconds: durationSeconds,
                     genres: genres,
                     primaryAction: .play,
                     imdbID: detail?.imdb ?? local?.item.imdb,
                     kinopoiskID: detail?.kinopoisk ?? item.kinopoisk,
                     originalTitle: presentation.hasBilingualTitle ? original : nil)
    card.continuePeekHint = Self.continuePeekHint(for: cardReason)
    // The line names the episode or a film's version, not a reason or a concert's show:
    // on a lettered cover the tvOS rail drops « ∙ Title» after it (Sasha, 2026-12-01).
    let trimmedOverlay = overlay?.trimmingCharacters(in: .whitespacesAndNewlines)
    let namedVideo = isSeries ? episodeOverlay
      : (presentation.kind == .concert ? nil : offeredVersion?.name)
    card.overlayNamesVideo = trimmedOverlay?.isEmpty == false
      && trimmedOverlay == namedVideo?.trimmingCharacters(in: .whitespacesAndNewlines)
    return card
  }

  /// Line 2 of a Continue Watching card — never more than two lines on the card total.
  /// - Series: the reason for a bookmark-only title, otherwise the offered episode.
  /// - Non-series: offered version (`subtype: multi` or multi-set concert), else the
  ///   concert's show half (after `/`), else the reason («В закладках» / «Недосмотрено»).
  static func continueWatchingSubtitle(isSeries: Bool,
                                       episodeLabel: String?,
                                       offeredVersionName: String?,
                                       concertShow: String?,
                                       reason: ContinueWatchingOrder.Reason?) -> String? {
    func nonEmpty(_ value: String?) -> String? {
      let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed?.isEmpty == false ? trimmed : nil
    }
    if isSeries {
      if case .bookmarked = reason { return continueReasonLabel(for: reason) }
      return nonEmpty(episodeLabel)
    }
    if let version = nonEmpty(offeredVersionName) {
      return version
    }
    if let concertShow = nonEmpty(concertShow) {
      return concertShow
    }
    return continueReasonLabel(for: reason)
  }

  /// Card line 2 when the card uses its reason as the subtitle.
  static func continueReasonLabel(for reason: ContinueWatchingOrder.Reason?) -> String? {
    switch reason {
    case .bookmarked:
      return String(localized: "Bookmarked")
    case .unfinished, .watched:
      return String(localized: "Left Unfinished")
    case .released, .none:
      return nil
    }
  }

  /// Sneak-peek secondary for Continue Watching when genre is not the right answer.
  static func continuePeekHint(for reason: ContinueWatchingOrder.Reason?) -> String? {
    switch reason {
    case .bookmarked:
      return String(localized: "Bookmarked")
    case .unfinished:
      return String(localized: "Left Unfinished")
    case .watched, .released, .none:
      return nil
    }
  }

  private static func durationSeconds(history: HistoryEntry?, local: LocalWatchEntry?) -> Int? {
    if let duration = history?.media?.duration, duration >= 60 { return duration }
    if let duration = local?.duration, duration >= 60 { return Int(duration) }
    return nil
  }

  /// The title's wide cover, as Library Continue and History show it — not the episode's
  /// thumbnail. kino.pub's thumbnail is a random frame of the episode, often black, and
  /// says nothing about which show it is (Sasha, 2026-10-16). The still is left only for a
  /// title with no wide art at all; a 2:3 poster is never cropped into the 16:9 box. Live,
  /// every title on the row had one (24 of 24 answered 200, 2026-10-16).
  private static func landscapeImageURL(for item: WatchingItem,
                                        history: HistoryEntry?,
                                        local: LocalWatchEntry?) -> String? {
    let posters = history?.item.posters ?? local?.item.posters ?? item.posters
    let still = history?.media?.thumbnail.flatMap { $0.isEmpty ? nil : $0 }
    return MediaCard.titleWideArtwork(posters: posters) ?? still
  }

  /// Says whichever episode the card is actually offering — it used to derive its own
  /// S/E from history and could disagree with the one Play would open.
  private static func overlayLabel(isSeries: Bool, season: Int?, episode: Int?,
                                   seasonCount: Int?, name: String? = nil) -> String? {
    guard isSeries else { return nil }
    guard let episode else { return nil }
    return EpisodeText(season: season.flatMap { $0 > 0 ? $0 : nil }, number: episode,
                       name: name, seasonCount: seasonCount).text(for: .continueWatchingCard)
  }

  /// A concert's card title «Artist – Show» (`MediaPresentationProfile.cardTitle`, or
  /// kino.pub's own «Artist: Show»), split at its first separator.
  static func splitConcertTitle(_ title: String) -> (artist: String, show: String)? {
    for separator in [" – ", " — ", ": "] {
      if let range = title.range(of: separator) {
        let artist = title[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        let show = title[range.upperBound...].trimmingCharacters(in: .whitespaces)
        if !artist.isEmpty, !show.isEmpty { return (artist, show) }
      }
    }
    return nil
  }

  /// «Peter Gabriel: New Blood - Live…» — one line, the artist and the show.
  static func joinedConcertTitle(_ title: String) -> String {
    guard let split = splitConcertTitle(title) else { return title }
    return "\(split.artist): \(split.show)"
  }

  // MARK: - Home sections

  private func fetchHomeSectionItems(_ spec: HomeSectionSpec, excludeConcerts: Bool) async throws -> [RowItem] {
    guard let filter = spec.resolvedFilter(excludeConcerts: excludeConcerts) else { return [] }
    let data = try await fetchSpecPage(spec, filter: filter, page: nil)
    cursors[spec.id] = PageCursor(loaded: 1, total: max(data.pagination.total, 1))
    return data.items.map(Self.item(for:))
  }

  private func fetchSpecPage(_ spec: HomeSectionSpec, filter: LibraryFilter,
                             page: Int?) async throws -> PaginatedData<MediaItem> {
    if let shortcut = spec.shortcut {
      return try await itemsService.fetch(shortcut: shortcut, filter: filter, page: page,
                                          perPage: Self.shelfPageSize)
    }
    return try await itemsService.fetchItems(filter: filter, page: page, perPage: Self.shelfPageSize)
  }

  private func fetchTopBookmarksCards() async throws -> [MediaCard] {
    let folders = await BookmarkFoldersStore.shared.refreshIfStale(using: itemsService)
    guard !folders.isEmpty else { return [] }
    var seen = Set<Int>()
    var cards: [MediaCard] = []
    for folder in folders.prefix(2) {
      await store.refreshIfStale(.folder(folder.id)) { [itemsService] in
        try await itemsService.fetchBookmarkItems(id: "\(folder.id)",
                                                  page: 1,
                                                  perPage: Self.shelfPageSize).items.map(RowItem.title)
      }
      for card in store.cards(.folder(folder.id)) where seen.insert(card.id).inserted {
        let action = ListedItemCache.shared.item(id: card.id)?.playbackAction
        if action != .playAgain {
          cards.append(card)
        }
      }
    }
    return Array(cards.prefix(Self.shelfPageSize))
  }

  private func fetchLiveChannelsIfNeeded() async {
    guard liveChannels.isEmpty else { return }
    if let channels = try? await itemsService.fetchTVChannels(), !channels.isEmpty,
       authState.userState == .authorized {  // signed out while it was out: drop it
      liveChannels = Array(channels.prefix(Self.shelfPageSize))
    }
  }

  private static func item(for item: MediaItem) -> RowItem {
    BookmarkMembershipStore.shared.seed(from: item)
    return .title(item)
  }

  // MARK: - Collections

  /// First page of curated collections, as poster tiles — `/v1/collections` ships
  /// each collection's own artwork + counters (no per-collection item fetch).
  private func fetchCollectionsPreviewCards() async throws -> [MediaCard] {
    let data = try await collectionsService.fetchCollections(page: nil,
                                                            sort: "views-",
                                                            perpage: Self.shelfPageSize)
    cursors[Self.collectionsRowID] = PageCursor(loaded: 1,
                                                total: max(data.pagination?.total ?? 1, 1))
    // No longer capped at twelve: the row pages like the catalogue shelves now, and a
    // hard cap would have been the thing stopping it. `Route.collections` stays as the
    // full grid for anyone who would rather not scroll sideways.
    return data.collections.map(CollectionMediaCard.make(from:))
  }

  // MARK: - Without kino.pub

  /// The rows shown while no kino.pub account is connected; nil once one is.
  private var guestRows: [MediaRow]?
  /// Each TMDB card's page as `PersonFilmography` opens one (`Route.details`): the item
  /// with its name, year and poster. By id alone (`Route.detailsById`) the page did not
  /// open from Home on iPhone (2026-12-03).
  private var guestItems: [Int: MediaItem] = [:]

  /// The title page for a card on the TMDB rows, nil for any other card.
  func guestItem(for cardID: Int) -> MediaItem? { guestItems[cardID] }

  /// A TMDB list as a row without kino.pub: its relay path and the row's name.
  struct GuestList: Equatable {
    let id: String
    let path: String
    let titleKey: String
    /// «Скоро»: only what is still to come, soonest first. Every other list leaves those
    /// out (Sasha, 2026-12-04: an Avengers months away topped «Популярное»).
    var coming = false
  }

  /// Which TMDB lists a page shows without kino.pub (Sasha, 2026-12-03: browse first,
  /// connect a source on «Смотреть»). Kind pages list TMDB's `discover` by genre
  /// (2026-12-04); concerts, stand-up and shorts by keyword and runtime.
  static func guestLists(contentType: MediaType?, kind: CatalogKind?) -> [GuestList] {
    if let kind { return guestKindLists(kind) }
    // «Скоро»: TMDB's films still to come, the awaited first. `movie/upcoming` is a short
    // window that is mostly out already (9 left of three pages, 2026-12-04).
    let upcomingPath = "discover/movie?sort_by=popularity.desc&primary_release_date.gte=\(guestTomorrow())"
    switch contentType {
    case .movie:
      return [GuestList(id: "guest-trending-movie", path: "trending/movie/week", titleKey: "Home_Guest_Trending"),
              GuestList(id: "guest-now-playing", path: "movie/now_playing", titleKey: "Home_Guest_NowPlaying"),
              GuestList(id: "guest-upcoming", path: upcomingPath, titleKey: "Home_Guest_Upcoming", coming: true),
              GuestList(id: "guest-popular-movie", path: "movie/popular", titleKey: "Home_Guest_Popular"),
              GuestList(id: "guest-top-movie", path: "movie/top_rated", titleKey: "Home_Guest_TopRated")]
    case .serial:
      return [GuestList(id: "guest-trending-tv", path: "trending/tv/week", titleKey: "Home_Guest_Trending"),
              GuestList(id: "guest-on-air", path: "tv/on_the_air", titleKey: "Home_Guest_OnTheAir"),
              GuestList(id: "guest-popular-tv", path: "tv/popular", titleKey: "Home_Guest_Popular"),
              GuestList(id: "guest-top-tv", path: "tv/top_rated", titleKey: "Home_Guest_TopRated")]
    default:
      return [GuestList(id: "guest-trending", path: "trending/all/week", titleKey: "Home_Guest_Trending"),
              GuestList(id: "guest-upcoming", path: upcomingPath, titleKey: "Home_Guest_Upcoming", coming: true),
              GuestList(id: "guest-popular-movie", path: "movie/popular", titleKey: "Home_Guest_PopularMovies"),
              GuestList(id: "guest-popular-tv", path: "tv/popular", titleKey: "Home_Guest_PopularSeries"),
              GuestList(id: "guest-top-movie", path: "movie/top_rated", titleKey: "Home_Guest_TopRatedMovies")]
    }
  }

  /// Tomorrow as TMDB's `yyyy-MM-dd`: what comes out today is already out.
  private static func guestTomorrow(now: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: now.addingTimeInterval(24 * 3600))
  }

  /// The kinds a guest page exists for: what TMDB can list by genre.
  static let guestKinds: Set<CatalogKind> = [.anime, .cartoons, .documentaries, .tvShows,
                                             .concerts, .standup, .shorts]

  /// TMDB genres: 16 animation, 99 documentary, 10764 reality, 10767 talk; keyword 210024
  /// is «anime» (Japanese animation is anime, the rest of animation is cartoons).
  private static func guestKindLists(_ kind: CatalogKind) -> [GuestList] {
    let popular = "sort_by=popularity.desc"
    let best = "sort_by=vote_average.desc"
    func list(_ id: String, _ path: String, _ key: String) -> GuestList {
      GuestList(id: "guest-\(kind.rawValue)-\(id)", path: path, titleKey: key)
    }
    switch kind {
    case .anime:
      let anime = "with_genres=16&with_original_language=ja"
      return [list("tv", "discover/tv?\(anime)&\(popular)", "Home_Guest_PopularSeries"),
              list("movie", "discover/movie?\(anime)&\(popular)", "Home_Guest_PopularMovies"),
              list("top", "discover/tv?\(anime)&\(best)&vote_count.gte=500", "Home_Guest_TopRated")]
    case .cartoons:
      let cartoons = "with_genres=16&without_keywords=210024"
      return [list("movie", "discover/movie?\(cartoons)&\(popular)", "Home_Guest_PopularMovies"),
              list("tv", "discover/tv?\(cartoons)&\(popular)", "Home_Guest_PopularSeries"),
              list("top", "discover/movie?\(cartoons)&\(best)&vote_count.gte=1000", "Home_Guest_TopRatedMovies")]
    case .documentaries:
      return [list("movie", "discover/movie?with_genres=99&\(popular)", "Home_Guest_PopularMovies"),
              list("tv", "discover/tv?with_genres=99&\(popular)", "Home_Guest_PopularSeries"),
              list("top", "discover/movie?with_genres=99&\(best)&vote_count.gte=300", "Home_Guest_TopRatedMovies")]
    case .tvShows:
      let shows = "with_genres=10764%7C10767"
      return [list("tv", "discover/tv?\(shows)&\(popular)", "Home_Guest_Popular"),
              list("top", "discover/tv?\(shows)&\(best)&vote_count.gte=100", "Home_Guest_TopRated")]
    // No TMDB genre for these (Sasha, 2026-12-04: «никогда не поверю что не можем повторить
    // разделы кинопаба без него»): keyword 156205 «concert film», 9716 «stand-up comedy»;
    // a short is what kino.pub files as one, under 40 minutes.
    case .concerts:
      return [list("movie", "discover/movie?with_keywords=156205&\(popular)", "Home_Guest_Popular"),
              list("top", "discover/movie?with_keywords=156205&\(best)&vote_count.gte=50", "Home_Guest_TopRated")]
    case .standup:
      return [list("movie", "discover/movie?with_keywords=9716&\(popular)", "Home_Guest_Popular"),
              list("top", "discover/movie?with_keywords=9716&\(best)&vote_count.gte=50", "Home_Guest_TopRated")]
    case .shorts:
      let short = "with_runtime.lte=40&with_runtime.gte=1&without_genres=10770"
      return [list("movie", "discover/movie?\(short)&\(popular)", "Home_Guest_Popular"),
              list("top", "discover/movie?\(short)&\(best)&vote_count.gte=200", "Home_Guest_TopRated")]
    default:
      return []
    }
  }

  /// A list's titles as the page shows them: out already, or for «Скоро» only what is
  /// still to come, soonest first.
  static func guestShown(_ titles: [CatalogTitlesClient.ListTitle], coming: Bool,
                         today: Date = Date()) -> [CatalogTitlesClient.ListTitle] {
    guard coming else { return titles.filter { $0.isReleased(today: today) } }
    // No poster at TMDB yet is a film nobody announced properly: the list's noise.
    return titles.filter { $0.releaseDay != nil && !$0.isReleased(today: today) && $0.posterPath != nil }
      .sorted { ($0.releaseDay ?? "") < ($1.releaseDay ?? "") }
  }

  /// The guest hero: the first six of the page's first TMDB row (trending), picked once,
  /// as the signed-in hero is drawn once per launch. The banner switch still rules.
  private func applyGuestBanner(from built: [MediaRow]) {
    guard supportsHeroBanner, FeatureFlags.homeBannerEnabled else {
      if !bannerCards.isEmpty { bannerCards = [] }
      return
    }
    // Already showing TMDB titles: a refresh leaves the hero alone.
    if !bannerCards.isEmpty, bannerCards.allSatisfy({ ExternalTitle(itemID: $0.id) != nil }) {
      // A refresh may have cleared the logos (`cancelBannerLookups`): set them up again.
      resolveBannerImages()
      return
    }
    let picked = Array((built.first?.cards ?? []).prefix(6))
    if bannerCards != picked { bannerCards = picked }
  }

  /// The guest hero's first button: «Инфо», the title's page — nothing plays without a
  /// source. Known before any title is, so the skeleton draws it too.
  static var guestHeroPlay: MediaActionAppearance {
    let title = "Info".localized
    return MediaActionAppearance(id: .play, chrome: .playPill,
                                 systemImage: MediaActionCatalog.infoGlyph,
                                 title: title, accessibilityLabel: title)
  }

  /// The shelves' headers before the first answer, each over skeleton tiles
  /// (`MediaRow.isPlaceholder`): their names are known before any title is — the guest
  /// page's TMDB lists, a signed-in page's own sections — so the page under the hero's
  /// skeleton is laid out at once (Sasha, 2026-12-04). Empty once the page has fetched.
  var placeholderRows: [MediaRow] {
    guard !hasFetched, rows.isEmpty else { return [] }
    if isGuest {
      return Self.guestLists(contentType: contentType, kind: kind).map { list in
        let title = list.titleKey.localized
        return MediaRow(id: list.id, title: title, cards: [],
                        destination: Route.tmdbList(path: list.path, title: title, coming: list.coming),
                        isPlaceholder: true)
      }
    }
    // Sections that always come back with titles; Bookmarks may be empty and is left out
    // rather than drawn and taken away.
    return activeHomeSections.compactMap { spec in
      switch spec.source {
      case .filter, .shortcut:
        return MediaRow(id: spec.id, title: spec.title, cards: [], isPlaceholder: true)
      case .collections:
        return MediaRow(id: Self.collectionsRowID, title: spec.title, cards: [], isPlaceholder: true)
      case .topBookmarks, .liveTV:
        return nil
      }
    }
  }

  /// The rows as drawn under the guest hero: the hero's titles are the top of the first
  /// row (trending), so that row starts after them instead of repeating the banner card
  /// for card (Sasha, 2026-12-04). Its «see all» still opens the whole list.
  static func guestRowsUnderHero(_ rows: [MediaRow], hero: [MediaCard]) -> [MediaRow] {
    guard let first = rows.first, !hero.isEmpty else { return rows }
    let shown = Set(hero.map(\.id))
    let rest = first.cards.filter { !shown.contains($0.id) }
    guard !rest.isEmpty else { return Array(rows.dropFirst()) }
    let trimmed = MediaRow(id: first.id, title: first.title, count: first.count, cards: rest,
                           destination: first.destination, onOpen: first.onOpen)
    return [trimmed] + rows.dropFirst()
  }

  /// TMDB's lists through the worker, as cards that open the title's page by its TMDB id
  /// (`ExternalTitle`): the page, its scores, trailer and «Где смотреть» need no account.
  private func fetchGuestRows() async {
    let lists = Self.guestLists(contentType: contentType, kind: kind)
    guard let lookup = metadataService.catalogTitles, !lists.isEmpty else {
      guestRows = []
      rows = []
      isLoaded = true
      hasFetched = true
      // No lookup at all is the worker missing, worth a Retry; concerts and stand-up
      // simply have no TMDB lists.
      loadFailed = metadataService.catalogTitles == nil && !lists.isEmpty
      return
    }
    let images = metadataService.images
    var guestCursorSeeds: [String: PageCursor] = [:]
    let answers = await withTaskGroup(of: (Int, [CatalogTitlesClient.ListTitle]?).self) { group in
      for (index, list) in lists.enumerated() {
        group.addTask { (index, await lookup.tmdbList(list.path)) }
      }
      var out: [Int: [CatalogTitlesClient.ListTitle]] = [:]
      for await (index, titles) in group { out[index] = titles }
      return out
    }
    var built: [MediaRow] = []
    var items: [Int: MediaItem] = [:]
    for (index, list) in lists.enumerated() {
      guard let answered = answers[index] else { continue }
      let titles = Self.guestShown(answered, coming: list.coming)
      guard !titles.isEmpty else { continue }
      let entries = titles.map { Self.guestEntry($0, images: images) }
      for entry in entries { items[entry.card.id] = entry.item }
      let title = list.titleKey.localized
      // The rail pages on like the opened list (`GuestListView`): one TMDB page is 20,
      // and after the hero's six and the unreleased ones the trending rail was ~11
      // titles and ended (Sasha, 2026-12-06). «Скоро» is sorted by day across its first
      // pages, so its rail stays one page; its header opens the rest.
      if !list.coming {
        guestCursorSeeds[list.id] = answered.count >= Self.guestPageSize
          ? PageCursor(loaded: 1, total: Self.guestLastPage)
          : PageCursor(loaded: 1, total: 1)
      }
      // The header opens the whole list, page after page (`GuestListView`).
      built.append(MediaRow(id: list.id, title: title, cards: entries.map(\.card),
                            destination: Route.tmdbList(path: list.path, title: title, coming: list.coming)))
    }
    // Signed in while the lists were out: kino.pub's rows win.
    guard authState.userState != .authorized else { return }
    // No list answered at all: the worker is unreachable, not an empty chart. Rows
    // already on screen stay; only an empty page shows Retry.
    let anyAnswered = !answers.isEmpty  // a failed list leaves no entry
    if anyAnswered || guestRows?.isEmpty != false {
      guestRows = built
      // The rows start again at their first page, and so do their cursors.
      for (id, seed) in guestCursorSeeds { cursors[id] = seed }
      // The hero keeps the titles it shows, even when a refreshed list dropped one:
      // its «Инфо» still needs the title's page.
      for card in bannerCards where items[card.id] == nil {
        items[card.id] = guestItems[card.id]
      }
      guestItems = items
    }
    applyGuestBanner(from: built)
    if let guestRows { rows = Self.guestRowsUnderHero(guestRows, hero: bannerCards) }
    // Finished either way: an empty answer is an empty page, a failure shows Retry.
    isLoaded = true
    hasFetched = true
    loadFailed = !anyAnswered && rows.isEmpty
  }

  /// TMDB answers 20 titles a page; a shorter page is the list's last.
  private static let guestPageSize = 20
  /// As far as a guest rail pages on, as the opened list does (`GuestListView.lastPage`).
  private static let guestLastPage = 20

  /// The next TMDB page of a guest rail, appended after what it shows. A page whose
  /// titles are all unreleased or already on the rail asks for the one after it, so the
  /// scroll that reached the end gets something (the shelf asks again only on a new last card).
  private func loadMoreGuest(rowID: String, from first: Int) async {
    defer { cursors[rowID]?.isLoading = false }
    guard let list = Self.guestLists(contentType: contentType, kind: kind).first(where: { $0.id == rowID }),
          let lookup = metadataService.catalogTitles
    else {
      cursors[rowID]?.total = cursors[rowID]?.loaded ?? 1
      return
    }
    let images = metadataService.images
    var page = first
    while page <= Self.guestLastPage {
      guard let titles = await lookup.tmdbList(list.path, page: page) else {
        cursors[rowID]?.didFail = true
        return
      }
      // Signed in meanwhile, or the rows were refreshed: this page belongs to nothing.
      guard isGuest, cursors[rowID]?.isLoading == true,
            let index = guestRows?.firstIndex(where: { $0.id == rowID }),
            let row = guestRows?[index]
      else { return }
      cursors[rowID]?.loaded = page
      cursors[rowID]?.didFail = false
      if titles.count < Self.guestPageSize { cursors[rowID]?.total = page }
      let seen = Set(row.cards.map(\.id))
      let fresh = Self.guestShown(titles, coming: false)
        .map { Self.guestEntry($0, images: images) }
        .filter { !seen.contains($0.card.id) }
      if !fresh.isEmpty {
        for entry in fresh { guestItems[entry.card.id] = entry.item }
        guestRows?[index] = MediaRow(id: row.id, title: row.title, count: row.count,
                                     cards: row.cards + fresh.map(\.card),
                                     destination: row.destination, onOpen: row.onOpen)
        if let guestRows { rows = Self.guestRowsUnderHero(guestRows, hero: bannerCards) }
        return
      }
      guard cursors[rowID]?.hasMore == true else { return }
      page += 1
    }
  }

  /// A TMDB list title as a card and the item its page opens with. The card's own poster
  /// URL: the page opens on the picture already in the image cache, not on a second
  /// download of the same poster from another address.
  static func guestEntry(_ title: CatalogTitlesClient.ListTitle,
                         images: TitleImageRoute) -> (card: MediaCard, item: MediaItem) {
    let card = guestCard(title, images: images)
    let external = ExternalTitle(tmdbID: title.tmdbID, isSeries: title.isSeries)
    // The page opens knowing whether it is out (`ExternalTitle.releasedHints`).
    if title.releaseDay != nil {
      ExternalTitle.releasedHints[external.itemID] = title.isReleased()
      ExternalTitle.releaseDayHints[external.itemID] = title.releaseDate
    }
    let item = external.item(
      title: title.title, originalTitle: title.originalTitle, year: title.year,
      posterURL: card.posterURL.isEmpty ? nil : card.posterURL,
      plot: title.overview ?? "")
    return (card, item)
  }

  /// A TMDB list title as a card: its page is `ExternalTitle`'s, its poster the worker's
  /// route by TMDB id (Russian first, as every poster), TMDB's own as a fallback.
  static func guestCard(_ title: CatalogTitlesClient.ListTitle, images: TitleImageRoute) -> MediaCard {
    let external = ExternalTitle(tmdbID: title.tmdbID, isSeries: title.isSeries)
    let poster = images.url(.poster, tmdb: title.key, width: PersonFilmography.posterPixelWidth)?
      .absoluteString
      ?? title.posterPath.map { "https://image.tmdb.org/t/p/w500\($0)" }
      ?? ""
    var card = MediaCard(
      id: external.itemID,
      posterURL: poster,
      title: title.title,
      // Our rows bring every score the worker holds (piratic-watch src/rows.js).
      scores: MediaScores(imdb: title.row?.ratings["imdb"]?.value, imdbVotes: title.row?.ratings["imdb"]?.votes,
                          kinopoisk: title.row?.ratings["kinopoisk"]?.value,
                          kinopoiskVotes: title.row?.ratings["kinopoisk"]?.votes,
                          tmdb: title.voteAverage, tmdbVotes: title.voteCount),
      isSeries: title.isSeries,
      year: title.year,
      primaryAction: .openDetail,
      originalTitle: title.originalTitle
    )
    // A recent or coming one shows its day in place of the year (`releaseDayLabel`).
    card.releaseDate = title.releaseDate
    // The list sent the pictures' colours: the plate waits in the poster's (`MediaCardView`).
    Artwork.noteListColors(title.pictureColors["poster"], for: card.artworkLadder.first)
    return card
  }

  private func subscribeForAuth() {
    authState.$userState.filter({ $0 == .authorized })
      .first()
      .removeDuplicates()
      .sink { [weak self] _ in
        Task { await self?.fetch() }
      }.store(in: &bag)
  }
}

private enum ContinueWatchingFetchError: Error {
  /// All four underlying calls (movies/serials/watchlist/history) failed — a real
  /// outage, not "nothing to continue watching". Signals `ContentStore` to keep the
  /// cached row instead of overwriting it with an empty one.
  case allSourcesFailed
}
