import Foundation
import SwiftUI
import KinoPubBackend
import PiraticKit
import PiraticMetadata
import PiraticUI

// MARK: - Env key

/// Never set at a window's root (`.environment(\.appContext, AppContext.shared)`): the
/// default is already that. `AppContextProtocol` is not `Equatable`, so SwiftUI cannot
/// tell a write of the same context from a new one. The window's root is evaluated
/// again often (the App's `@AppStorage` re-runs its body on defaults writes); each time
/// it re-set the context, and every view holding `appContext` — the root, the shell,
/// each Home page and the tab stacks they build — ran again, several times in one launch
/// frame: SwiftUI warned `Update NavigationAuthority bound path tried to update multiple
/// times per frame` (Sasha's Mac, 2026-12-07). Measured on a guest launch with his
/// settings: the shell ran eight times, three without the write.
@MainActor private struct AppContextKey: @preconcurrency EnvironmentKey {
  @preconcurrency
  static var defaultValue: AppContextProtocol { AppContext.shared }
}

extension EnvironmentValues {
  @MainActor
  var appContext: AppContextProtocol {
    get { self[AppContextKey.self] }
    set { self[AppContextKey.self] = newValue }
  }
}

// MARK: - AppContextProtocol

protocol MetadataServiceProvider {
  var metadataService: MetadataService { get }
}

protocol TrackPreferencesProvider {
  var trackPreferences: TrackPreferenceStore { get }
}

protocol ContentStoreProvider {
  var contentStore: ContentStore { get }
}

protocol DownloadsCenterProvider {
  var downloadsCenter: DownloadsCenter { get }
}

protocol KinopoiskKeyProviderProvider {
  var kinopoiskKeyProvider: IntegrationKeyProvider { get }
}

protocol AppContextProtocol: AuthorizationServiceProvider
& VideoContentServiceProvider
& ConfigurationProvider
& KeychainStorageProvider
& AccessTokenServiceProvider
& DownloadManagerProvider
& DownloadedFilesDatabaseProvider
& FileSaverProvider
& UserServiceProvider
& UserActionsServiceProvider
& MetadataServiceProvider
& KinopoiskKeyProviderProvider
& ContentStoreProvider
& CollectionsServiceProvider
& DeviceServiceProvider
& LocalWatchProgressProvider
& MediaLibraryProvider
& ViewerStateProvider
& TrackPreferencesProvider
& DownloadsCenterProvider {
  var traktRepliesService: any TraktRepliesService { get }
  /// The next pages of a source's reviews (the reviews list's infinite scroll).
  var reviewPager: ReviewPager? { get }
}

// MARK: - AppContext

struct AppContext: AppContextProtocol {

  var configuration: Configuration
  var authService: AuthorizationService
  var contentService: VideoContentService
  var accessTokenService: AccessTokenService
  var userService: UserService
  var keychainStorage: KeychainStorage
  var fileSaver: FileSaving
  var downloadManager: DownloadManager<DownloadMeta>
  var downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>
  var downloadNotificationManager: DownloadNotificationManager
  var seasonDownloadManager: SeasonDownloadManager
  /// Every download screen's one source: in flight and on disk, both engines.
  var downloadsCenter: DownloadsCenter
  var hlsDownloadsStore: HLSDownloadsStore
  var hlsDownloadManager: HLSAssetDownloadManager
  var actionsService: UserActionsService
  var metadataService: MetadataService
  var traktRepliesService: any TraktRepliesService
  var reviewPager: ReviewPager?
  var kinopoiskKeyProvider: IntegrationKeyProvider
  var contentStore: ContentStore
  var collectionsService: CollectionsService
  var deviceService: DeviceService
  var localProgressStore: LocalWatchProgressStore
  var libraryState: MediaLibraryStore
  /// Which dub and which subtitles each title opens with. Local-only knowledge the
  /// server has no concept of, which is why it does not live on `MediaLibraryStore`.
  var trackPreferences = TrackPreferenceStore.shared

  /// What the viewer has done with a thing — one read over the stores above.
  @MainActor var viewerState: ViewerStateReading {
    ViewerStateReader(library: libraryState, progress: localProgressStore)
  }

#if os(macOS)
  /// mp4 downloads left from before the Mac downloaded HLS could never finish (the CDN
  /// cuts each response at ~60 s): each starts over as HLS, a few seconds after launch,
  /// once the background session has reported what it still runs.
  @MainActor private static func moveFileDownloadsToStreams(center: DownloadsCenter,
                                                            contentService: VideoContentService) {
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(5))
      await center.moveFileDownloadsToStreams { old, meta in
        await MediaLinksResolver.shared.freshFile(for: meta, replacing: old, using: contentService)
      }
    }
  }
#endif

  @preconcurrency @MainActor static let shared: AppContext = {
    let configuration = BundleConfiguration()
    // kino.pub session stays on this device: one shared token = one kino.pub device at many addresses.
    let keychainStorage = KeychainStorageImpl(syncsAcrossDevices: false)
    let accessTokenService = AccessTokenServiceImpl(storage: keychainStorage)

    // Downloads (mp4 + resume control + iOS HLS). Non-TV only in the UI; Kit stays available.
    let fileSaver = FileSaver()
    let downloadedFilesDatabase = DownloadedFilesDatabase<DownloadMeta>(fileSaver: fileSaver)
    let downloadsControlDatabase = DownloadsControlDatabase<DownloadMeta>(fileSaver: fileSaver)
    let downloadManager = DownloadManager<DownloadMeta>(
      fileSaver: fileSaver,
      database: downloadedFilesDatabase,
      controlDatabase: downloadsControlDatabase
    )
    let downloadNotificationManager = DownloadNotificationManager()
#if !os(tvOS)
    // After the download notifications' manager, which makes itself the delegate: one
    // delegate routes every tap (new-episode notifications open their title).
    MainActor.assumeIsolated { AppNotificationDelegate.install() }
#endif
    let seasonDownloadManager = SeasonDownloadManager(notifications: downloadNotificationManager)
    let hlsDownloadsStore = HLSDownloadsStore()
    let hlsDownloadManager = HLSAssetDownloadManager(
      store: hlsDownloadsStore,
      maxResolutionProvider: { StreamQuality.current.maxHeight }
    )
    hlsDownloadManager.onDownloadFinished = { meta in
      if !seasonDownloadManager.handleFinished(meta: meta) {
        downloadNotificationManager.notifyFinished(title: meta.notificationTitle, identifier: "\(meta.id)")
      }
    }
    hlsDownloadManager.onDownloadFailed = { meta in
      downloadNotificationManager.notifyFailed(title: meta.notificationTitle, identifier: "\(meta.id)")
    }
    // Deferred a tick: reattaching to a background AVAssetDownloadURLSession is an XPC round
    // trip to nsurlsessiond (~20-25ms measured, main-thread-only work since AVAssetDownloadURLSession
    // requires a main delegate queue here). Called synchronously this sat directly in front of
    // RootView's first frame, since `AppContext.shared` is resolved on the main thread before
    // any view renders. A paused/interrupted HLS download reattaching a few hundred ms later is
    // imperceptible; blocking every cold launch on it (even with zero downloads to restore) is not.
    let hlsToRestore = hlsDownloadManager
    let filesToReattach = downloadManager
    Task { @MainActor in
      hlsToRestore.restorePendingDownloads()
      // Same for the mp4 session: reconnect, adopt the transfers it kept running, and
      // continue the ones that were running when the app went away.
      filesToReattach.reattachBackgroundTasks()
    }
    downloadManager.onDownloadFinished = { _, meta in
      if !seasonDownloadManager.handleFinished(meta: meta) {
        downloadNotificationManager.notifyFinished(title: meta.notificationTitle, identifier: "\(meta.id)")
      }
    }
    downloadManager.onDownloadFailed = { _, meta, _ in
      downloadNotificationManager.notifyFailed(title: meta.notificationTitle, identifier: "\(meta.id)")
    }

    let apiClient = makeApiClient(with: configuration.baseURL, accessTokenService: accessTokenService)

    let authService = AuthorizationServiceImpl(
      apiClient: apiClient,
      configuration: configuration,
      accessTokenService: accessTokenService
    )

    let metadataConfig = MetadataConfiguration(
      proxyBaseURL: configuration.tmdbProxyBaseURL.flatMap(URL.init(string:))
    )
    // Every vertical cover goes through the worker's poster route, not kino.pub's CDN.
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: metadataConfig.proxyBaseURL),
                                 pixelWidth: ArtworkPixelWidth.poster,
                                 widePixelWidth: ArtworkPixelWidth.wideCard)
    let kinopoiskKeyProvider = IntegrationKeyProvider.kinopoisk
    let traktAccess = TraktMetadataAccess()
    // One season walk (AniList sequels) shared by both anime skip sources.
    let animeSeasons = AnimeSeasonIDs()
    let metadataService = MetadataService(sources: [
      TMDBSource(configuration: metadataConfig, directAccess: IntegrationKeyProvider.tmdb),
      KinopoiskSource(keyProvider: kinopoiskKeyProvider),
      // Staff stays on this path. The v2 comparison calls the same source with it off.
      KinopoiskProxySource(includeStaff: true),
      // Rotten Tomatoes, Metacritic, Letterboxd from their own pages (worker). Before Trakt
      // and OMDb, whose relayed copies only fill what these did not answer.
      CriticsLiveRatingsSource(configuration: metadataConfig),
      // Ratings it relays (Rotten Tomatoes, Metacritic, Letterboxd…) and its reviews.
      // MAL votes here are a fallback — MyAnimeListSource refreshes them from the official API.
      TraktSource(access: traktAccess, language: Bundle.main.preferredLocalizations.first ?? "ru"),
      // MAL mean + num_scoring_users through the worker (MAL API / Jikan / Shikimori, 12 h there).
      MyAnimeListSource(access: MyAnimeListMetadataAccess(), worker: metadataConfig),
      // Kinopoisk's and IMDb's scores as Kinopoisk shows them now (worker, Kinopoisk GraphQL).
      KinopoiskLiveRatingsSource(configuration: metadataConfig),
      // The viewer's own OMDb key: box office, awards, and the scores Trakt did not have.
      // After Trakt, which outranks it where both answer.
      OMDbSource(keys: IntegrationKeyProvider.omdb),
      // Douban's score, star breakdown and genre ranks, signed and cached by our worker.
      DoubanSource(configuration: metadataConfig, access: DoubanMetadataAccess()),
      // Last: ids on other sites, Wikipedia, box office — only what the others left empty.
      MyShowsSource(access: MyShowsMetadataAccess()),
      // Must's score, rates and viewers' reviews (worker: the cron's match, else a name search).
      MustSource(configuration: metadataConfig, access: MustMetadataAccess()),
      YandexReviewsSource(configuration: metadataConfig, access: YandexMetadataAccess()),
      // soap4.me's score, reviews and episode scores (worker, by IMDb / Kinopoisk id). Series only.
      Soap4meSource(configuration: metadataConfig, access: Soap4meMetadataAccess()),
      // Иви's viewers' score (worker, found by Kinopoisk id).
      IviSource(configuration: metadataConfig, access: IviMetadataAccess()),
      // Okko's viewers' average and reviews (worker through its Russian proxy, by Kinopoisk id).
      OkkoSource(configuration: metadataConfig, access: OkkoMetadataAccess()),
      SimklSource(configuration: metadataConfig),
      // Episode air times to the minute (worker, keyless). After TMDB and Kinopoisk: in the
      // schedule it only answers a season nobody else has; otherwise it is laid over them.
      TVmazeSource(configuration: metadataConfig, access: TVmazeMetadataAccess()),
      // Awards (Kinopoisk with the worker's keys), IMDb's Parents Guide, Does the Dog Die?.
      AdvisorySource(configuration: metadataConfig),
      PlexSource(access: PlexMetadataAccess()),
      WikidataSource(access: WikidataMetadataAccess(), language: Bundle.main.preferredLocalizations.first ?? "ru"),
      // Skip times for the player, in the order a kind is won: SkipDB's open data first,
      // TheIntroDB (fitted to the runtime) next, then IntroDB, then the anime-only two.
      SkipDBSource(access: SkipTimesMetadataAccess()),
      TheIntroDBSource(access: SkipTimesMetadataAccess()),
      IntroDBAppSource(access: SkipTimesMetadataAccess()),
      // AniSkip through the worker's KV copy, AniSkip itself when the worker cannot answer.
      AniSkipSource(access: SkipTimesMetadataAccess(), seasons: animeSeasons, worker: metadataConfig),
      AnimeSkipSource(access: SkipTimesMetadataAccess(), seasons: animeSeasons),
      AniLibriaSkipSource(access: SkipTimesMetadataAccess(), seasons: animeSeasons)
    ], images: TitleImageRoute(baseURL: metadataConfig.proxyBaseURL),
      titleCard: TitleCardSource(configuration: metadataConfig),
      whereToWatch: metadataConfig.isConfigured ? WhereToWatchClient(configuration: metadataConfig) : nil,
      catalogTitles: metadataConfig.isConfigured ? CatalogTitlesClient(configuration: metadataConfig) : nil,
      characters: metadataConfig.isConfigured ? CharactersClient(configuration: metadataConfig) : nil,
      contentTopics: metadataConfig.isConfigured ? ContentTopicsClient(configuration: metadataConfig) : nil,
      tvoeTrailers: metadataConfig.isConfigured ? TVOETrailersClient(configuration: metadataConfig) : nil,
      concertMusic: metadataConfig.isConfigured ? ConcertMusicClient(configuration: metadataConfig) : nil)

#if DEBUG && os(tvOS)
    // A fixture swaps the API for stand-ins but keeps the real stores, and the real player
    // records what it plays: the seasonStrip series a UI test played turned up in Continue
    // Watching on the next ordinary launch (2026-10-25). A fixture run's progress stays in
    // memory.
    let isFixtureRun = DetailFixture.isActive || LibraryFixture.isActive || TVChannelsFixture.isActive
    let localProgressStore = isFixtureRun
      ? LocalWatchProgressStore(container: WatchLibrary.makeInMemoryContainer())
      : LocalWatchProgressStore()
    // What fixture runs wrote before they kept to memory: on a simulator that ran the UI
    // tests, the stand-in series still sits in the store.
    if !isFixtureRun {
      DetailFixture.allCases.forEach { localProgressStore.clear(id: $0.itemID) }
    }
#else
#if DEBUG
    let isFixtureRun = DetailFixture.isActive
#else
    let isFixtureRun = false
#endif
    let localProgressStore = isFixtureRun ? LocalWatchProgressStore(container: WatchLibrary.makeInMemoryContainer()) : LocalWatchProgressStore()
#endif
    let libraryState = MediaLibraryStore(
      downloadManager: downloadManager,
      hlsDownloadManager: hlsDownloadManager,
      hlsStore: hlsDownloadsStore,
      downloadedFilesDatabase: downloadedFilesDatabase
    )
    let downloadsCenter = DownloadsCenter(
      downloadManager: downloadManager,
      hlsManager: hlsDownloadManager,
      hlsStore: hlsDownloadsStore,
      filesDatabase: downloadedFilesDatabase,
      library: libraryState
    )
    seasonDownloadManager.center = downloadsCenter
    // Rows read the viewer's state at paint time, not from the cached cards.
    let viewerState = ViewerStateReader(library: libraryState, progress: localProgressStore)
    let contentStore = MainActor.assumeIsolated { ContentStore(viewer: viewerState) }
    // Every title on the server's followed list is followed: a local mark saying otherwise
    // is stale unless toggled since the request left. Not for fixtures (stand-in ids must
    // not land in the real store) nor unit tests (they own the shared cache).
    let isUnitTestRun = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    if !isFixtureRun, !isUnitTestRun {
      MainActor.assumeIsolated {
        WatchingListCache.shared.onFollowedListFetched = { items in
          NewEpisodesNotifier.shared.observe(items)
          // Every fetch of the list, not only the sidebar's sync: following a series or
          // a background check moves the app icon number too.
          AppIconBadgeController.apply(serials: items)
        }
        WatchingListCache.shared.onFollowedSerialsFetched = { [libraryState] ids, requestedAt in
          libraryState.reconcileWatchlist(Dictionary(ids.map { ($0, true) }, uniquingKeysWith: { a, _ in a }),
                                          requestedAt: requestedAt, onlyKnown: true)
        }
      }
    }

    let context = AppContext(
      configuration: configuration,
      authService: authService,
      contentService: VideoContentServiceImpl(apiClient: apiClient),
      accessTokenService: accessTokenService,
      userService: UserServiceImpl(apiClient: apiClient),
      keychainStorage: keychainStorage,
      fileSaver: fileSaver,
      downloadManager: downloadManager,
      downloadedFilesDatabase: downloadedFilesDatabase,
      downloadNotificationManager: downloadNotificationManager,
      seasonDownloadManager: seasonDownloadManager,
      downloadsCenter: downloadsCenter,
      hlsDownloadsStore: hlsDownloadsStore,
      hlsDownloadManager: hlsDownloadManager,
      actionsService: UserActionsServiceImpl(apiClient: apiClient),
      metadataService: metadataService,
      traktRepliesService: TraktRepliesServiceImpl(clientID: { traktAccess.traktClientID() }),
      reviewPager: ReviewPager(kinopoisk: KinopoiskProxySource(),
                               trakt: TraktSource(access: traktAccess),
                               must: MustSource(configuration: metadataConfig, access: MustMetadataAccess()),
                               myShows: MyShowsSource(access: MyShowsMetadataAccess())),
      kinopoiskKeyProvider: kinopoiskKeyProvider,
      contentStore: contentStore,
      collectionsService: CollectionsServiceImpl(apiClient: apiClient),
      deviceService: DeviceServiceImpl(apiClient: apiClient),
      localProgressStore: localProgressStore,
      libraryState: libraryState
    )
    // A file link refused after a long pause (kino.pub's expire in about a day): the
    // download asks kino.pub for the same file again instead of failing.
    downloadManager.refreshLink = { [contentService = context.contentService] old, meta in
      await MediaLinksResolver.shared.freshFileURL(for: meta, replacing: old, using: contentService)
    }
#if os(macOS)
    if !isFixtureRun, !isUnitTestRun {
      moveFileDownloadsToStreams(center: downloadsCenter, contentService: context.contentService)
    }
#endif
#if DEBUG
    // `-PIRATICDetailFixture`: the detail page against local stand-ins (UI tests).
    if DetailFixture.isActive {
      return DetailFixture.context(replacingServicesOf: context)
    }
#endif
#if DEBUG && os(tvOS)
    // `-PIRATICLibraryFixture`: the Library against a stand-in API.
    if LibraryFixture.isActive {
      return LibraryFixture.context(replacingServicesOf: context)
    }
    // `-PIRATICTVChannelsFixture`: the TV tab against a stand-in API.
    if TVChannelsFixture.isActive {
      return TVChannelsFixture.context(replacingServicesOf: context)
    }
#endif
    return context
  }()

  // MARK: - API Client building

  /// kino.pub's API hosts and the one in use (Settings › Network shows them). Sticky
  /// across launches; `BaseURL` from Info.plist is first.
  static let apiHosts = APIHostPool(primary: URL(string: BundleConfiguration().baseURL))

  private static func makeApiClient(with baseURL: String, accessTokenService: AccessTokenService) -> APIClient {
    var session: URLSessionProtocol = URLSessionImpl(session: .shared)
#if DEBUG
    // `-PIRATICFailAPIHost api.service-kp.com` (`:502` for a gateway answer instead of an
    // unreachable host): exercises the fallback without waiting for a real outage.
    if let spec = UserDefaults.standard.string(forKey: "PIRATICFailAPIHost"), !spec.isEmpty {
      session = FailingAPIHostSession(spec: spec, wrapped: session)
    }
#endif
    return APIClient(
      baseUrl: baseURL,
      plugins: [
        // `CURLLoggingPlugin` is deliberately not here: it printed every request's
        // headers — `Authorization: Bearer …` included — into the system log, and the
        // Network log now renders cURL with the token redacted. The type is kept for
        // one-off local debugging, not for the default stack.
        ResponseLoggingPlugin(),
        UnauthorizedResponsePlugin(),
        AccessTokenPlugin(accessTokenService: accessTokenService)
      ],
      session: session,
      // Genres/countries only (see CacheableRequest). Personalized rows stay on ContentStore.
      cache: ResponseCache(),
      hosts: apiHosts
    )
  }
}

#if DEBUG
/// `-PIRATICFailAPIHost <host>[,<host>…][:502]`: those hosts are unreachable, or answer
/// with that status. `kino.watch` matches `kino.watch/api`.
private final class FailingAPIHostSession: URLSessionProtocol {
  private let hosts: Set<String>
  private let status: Int?
  private let wrapped: URLSessionProtocol

  init(spec: String, wrapped: URLSessionProtocol) {
    let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
    hosts = Set(parts[0].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    status = parts.count > 1 ? Int(parts[1]) : nil
    self.wrapped = wrapped
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    guard let url = request.url, let host = url.host, hosts.contains(host) else {
      return try await wrapped.data(for: request)
    }
    try await Task.sleep(for: .milliseconds(150))
    if let status, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) {
      return (Data("<html>\(status)</html>".utf8), response)
    }
    throw APIClientError.networkError(URLError(.cannotFindHost))
  }
}
#endif
