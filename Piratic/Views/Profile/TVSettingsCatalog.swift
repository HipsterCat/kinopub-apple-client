//
//  TVSettingsCatalog.swift
//  Piratic
//
//  tvOS Settings content as TVSettingKit pages (`TVSettingKit.swift`): the categories,
//  their rows, and the bindings from each row to where the value already lives —
//  `@AppStorage` keys, `DeviceSettingsPaneModel`, `IntegrationKeySettingsModel`,
//  `FeatureFlag`. Nothing here is stored twice.
//
//  Every row is a focus stop, read-only ones included: TVSettingKit makes them so, and
//  the left column shows the focused row's description.
//

#if os(tvOS)
import SwiftUI
import UIKit
import KinoPubBackend
import PiraticMedia
import PiraticKit
import PiraticUI
import PiraticMetadata

@MainActor
final class TVSettingsCatalog {
  let host = TSKSplitHost()

  private let model: ProfileModel
  private let device = DeviceSettingsPaneModel()
  private let storageModel = StorageSettingsModel()
  private var storageCharts: [String: StorageChartController] = [:]
  private var storagePreviewControllers: [String: UIViewController] = [:]
  private var storageOpening = false
  private let kinopoisk: IntegrationKeySettingsModel
  private let tmdbKey = IntegrationKeySettingsModel(keyProvider: .tmdb, integration: .tmdb)
  private let omdbKey = IntegrationKeySettingsModel(keyProvider: .omdb, integration: .omdb)
  private let openSubtitlesKey = IntegrationKeySettingsModel(keyProvider: .openSubtitles, integration: .openSubtitles)
  private let subDLKey = IntegrationKeySettingsModel(keyProvider: .subDL, integration: .subDL)
  private let subSourceKey = IntegrationKeySettingsModel(keyProvider: .subSource, integration: .subSource)
  private let deviceService: DeviceService
  private let errorHandler: ErrorHandler
  private let onLogout: () -> Void
  private let onLanguageChange: (String) -> Void
  /// Whether Kinopub is connected: its server and device pages need an account.
  private let isSignedIn: () -> Bool
  /// Settings › Network › Check Servers: each API host's time to answer.
  private let probe = APIHostProbe()
  /// Puts a SwiftUI page in a hosting controller with the environment it needs: hosted
  /// controllers do not inherit SwiftUI's.
  private let host_: (AnyView) -> UIViewController

  // MARK: - Banner Lab State
  private var bannerPreset: BannerLabPreset = .currentDefault
  private var bannerFocusState: BannerLabFocusState = .unfocused
  private var bannerSampleID: Int = TVPageBannerSamples.primaryID
  private var bannerHasLogo: Bool = true
  private var bannerHasBackdrop: Bool = true
  private var bannerHasPoster: Bool = false
  private var bannerLogoPlacement: TVPageBannerLogoPlacement = TVPageBannerChrome.current.logoPlacement
  private var bannerAlignment: TVPageBannerContentAlignment = TVPageBannerChrome.current.alignment
  private var bannerVerticalAlignment: TVPageBannerVerticalAlignment = TVPageBannerChrome.current.verticalAlignment
  private var bannerShowsPoster: Bool = TVPageBannerChrome.current.showsPoster
  private var bannerScrimChoice: BannerLabScrim = .defaultBottom
  private var bannerBlend: TVPageBannerBlend = TVPageBannerChrome.current.blend
  private var bannerVibrance: Double = Double(TVPageBannerChrome.current.textVibrance)
  private var bannerVibranceEnabled: Bool = TVPageBannerChrome.current.vibranceEnabled
  private var bannerShowsVotes: Bool = TVPageBannerChrome.current.showsRatingVotes
  private var bannerRatingLimit: Int = TVPageBannerChrome.current.ratingMaxCount
  private var bannerFilterNoise: Bool = TVPageBannerChrome.current.filterLowTurnout
  private var bannerFilterDominant: Bool = TVPageBannerChrome.current.filterDominantScore
  private var bannerShowsAggregate: Bool = TVPageBannerChrome.current.showsAggregateScore
  private var bannerAggregateOnly: Bool = TVPageBannerChrome.current.aggregateOnly
  private var bannerDedupAggregate: Bool = TVPageBannerChrome.current.deduplicateSingleSourceAggregate
  private var bannerCustomScores: MediaScores? = nil
  private weak var activeBannerHostView: TVPageBannerPreviewHost?
  private var cachedBannerPreviewController: UIViewController?
  /// «Где смотреть» › Services, by country, once asked (`/v1/watch/providers`).
  private var watchProviders: [String: [WatchProvider]] = [:]
  private let whereToWatch = BundleConfiguration().tmdbProxyBaseURL.flatMap(URL.init(string:))
    .map { WhereToWatchClient(configuration: MetadataConfiguration(proxyBaseURL: $0)) }
  /// «Чувствительные сцены» › topics, once asked (`/v1/dtdd/topics`).
  private var contentTopics: [ContentTopic]?
  private let contentTopicsClient = BundleConfiguration().tmdbProxyBaseURL.flatMap(URL.init(string:))
    .map { ContentTopicsClient(configuration: MetadataConfiguration(proxyBaseURL: $0)) }

  init(model: ProfileModel,
       kinopoiskKeyProvider: IntegrationKeyProvider,
       deviceService: DeviceService,
       errorHandler: ErrorHandler,
       onLogout: @escaping () -> Void,
       onLanguageChange: @escaping (String) -> Void,
       isSignedIn: @escaping () -> Bool,
       hosting: @escaping (AnyView) -> UIViewController) {
    self.model = model
    self.kinopoisk = IntegrationKeySettingsModel(keyProvider: kinopoiskKeyProvider)
    self.deviceService = deviceService
    self.errorHandler = errorHandler
    self.onLogout = onLogout
    self.onLanguageChange = onLanguageChange
    self.isSignedIn = isSignedIn
    self.host_ = hosting
    bindValues()
  }

  // MARK: - Root

  var rootPage: TSKPage {
    TSKPage(
      title: nil,
      idlePreview: { [unowned self] in self.appPreview() },
      sections: { [unowned self] in
        [TSKSection(rows: Category.allCases.map { category in
          TSKRow(title: category.title,
                 description: category.tip,
                 kind: .action(pushes: true) { [unowned self] in self.open(category) },
                 previewSymbol: category.symbol)
        })]
      }
    )
  }

  func open(_ category: Category) {
    if category.usesDeviceSettings, isSignedIn() {
      Task { [weak self] in
        guard let self, self.device.settings.streamingTypeOptions.isEmpty, !self.device.isLoading else { return }
        await self.device.load(deviceService: self.deviceService, errorHandler: self.errorHandler)
        self.host.reloadPages()
      }
    }
    host.push(page(for: category))
  }

  private func page(for category: Category) -> TSKPage {
    switch category {
    case .about:
      return TSKPage(
        title: category.title,
        customPreview: { [unowned self] _ in self.appPreview() },
        idlePreview: { [unowned self] in self.appPreview() },
        sections: { [unowned self] in self.aboutSections() }
      )
    case .dataSources:
      // Each source's icon on the left, as Internet Accounts shows them.
      return TSKPage(
        title: category.title,
        focusedPreview: { [unowned self] key, description in
          guard let integration = key.flatMap(Integration.init(rawValue:)) else {
            return TSKPreview.make(contentView: TSKPreview.symbolView(category.symbol),
                                   description: TSKPreview.description(description)) ?? UIViewController()
          }
          return self.integrationPreview(integration, description: description)
        },
        sections: { [unowned self] in self.sections(for: category) }
      )
    default:
      return TSKPage(title: category.title, previewSymbol: category.symbol) { [unowned self] in
        self.sections(for: category)
      }
    }
  }

  private func sections(for category: Category) -> [TSKSection] {
    switch category {
    case .account: accountSections()
    case .server: networkSections()
    case .sync: syncSections()
    case .device: deviceSections()
    case .videoAudio: videoAudioSections()
    case .tabs: tabsSections()
    case .appearance: appearanceSections()
    case .dataSources: dataSourcesSections()
    case .advanced: advancedSections()
    case .experiments: experimentsSections()
    case .developer: developerSections()
    case .about: aboutSections()
    }
  }

  // MARK: - Pages

  private func accountSections() -> [TSKSection] {
    [
      TSKSection(rows: [
        info("User Name", model.userData.username),
        info("User Subscription", model.userData.subscription.settingsValue),
        info("Registration Date", model.userData.registrationDateFormatted),
      ] + watchStatsRows()),
      TSKSection(rows: [
        TSKRow(title: "Logout".localized,
               description: "Settings_Tip_Logout".localized,
               kind: .action(pushes: false) { [unowned self] in self.onLogout() }),
      ]),
    ]
  }

  /// Every device's watch time, and what speed and Skip saved once there is a minute of it.
  private func watchStatsRows() -> [TSKRow] {
    let total = WatchStatsStore.shared.total
    var rows = [info("Watch_Stats_Watched", RuntimeText(seconds: total.watched).total())]
    if total.saved >= 60 {
      rows.append(info("Watch_Stats_SavedRow", RuntimeText(seconds: total.saved).total()))
    }
    return rows
  }

  /// Kinopub's video server and stream type, saved to the account on change, then the
  /// API hosts with the one in use and, after «Проверить серверы», each one's time.
  private func networkSections() -> [TSKSection] {
    var sections: [TSKSection]
    if !isSignedIn() {
      sections = [TSKSection(title: "Settings_Network_VideoHeader".localized, rows: [
        TSKRow(title: "Settings_Network_NeedsKinopub".localized, kind: .info(value: "")),
      ])]
    } else if let waiting = deviceReadySections() {
      sections = waiting
    } else {
      sections = [TSKSection(title: "Settings_Network_VideoHeader".localized, rows: [
        TSKRow(title: "Server location".localized,
               description: serverTip,
               kind: .choice(key: "deviceServerLocation",
                             values: device.settings.serverLocationOptions.map { NSNumber(value: $0.id) },
                             label: { [unowned self] in self.optionLabel($0, self.device.settings.serverLocationOptions) })),
        TSKRow(title: "Stream type".localized,
               description: serverTip,
               kind: .choice(key: "deviceStreamType",
                             values: device.settings.streamingTypeOptions.map { NSNumber(value: $0.id) },
                             label: { [unowned self] in self.optionLabel($0, self.device.settings.streamingTypeOptions) })),
      ])]
    }
    let snapshot = AppContext.apiHosts.snapshot()
    var apiRows = [apiHostRow()]
    if probe.isRunning || !probe.results.isEmpty {
      apiRows += snapshot.hosts.map { host in
        info(host.label, probe.results[host.id]?.text ?? "…")
      }
    }
    apiRows.append(TSKRow(title: "Settings_Network_Check".localized,
                          description: APIHostStatusText.footer(snapshot),
                          kind: .action(pushes: false) { [unowned self] in
                            guard !self.probe.isRunning else { return }
                            Task {
                              let run = Task { await self.probe.run(snapshot.hosts) }
                              self.host.reloadPages()
                              await run.value
                              self.host.reloadPages()
                            }
                          }))
    sections.append(TSKSection(title: "API server".localized, rows: apiRows))
    return sections
  }

  private func syncSections() -> [TSKSection] {
    let sync = SettingsCloudSync.shared
    var sections = [TSKSection(rows: [
      TSKRow(title: "Settings_ICloudSync".localized,
             description: sync.statusText,
             kind: .toggle(key: "iCloudSync")),
    ])]
    if sync.isEnabled {
      let footer = "Settings_Sync_PerDeviceFooter".localized
      sections.append(TSKSection(title: "Settings_Sync_WhatHeader".localized, rows: [
        TSKRow(title: "Settings_Sync_SettingsCount".localized, description: footer,
               kind: .info(value: sync.syncedCount.formatted())),
        TSKRow(title: "Settings_Sync_Tracks".localized, description: footer,
               kind: .info(value: "On".localized)),
        TSKRow(title: "Settings_Sync_WatchTime".localized, description: footer,
               kind: .info(value: "On".localized)),
      ]))
    }
    return sections
  }

  private var serverTip: String {
    "Settings_Tip_Server".localized + "\n\n" + saveHint
  }

  private func deviceSections() -> [TSKSection] {
    guard isSignedIn() else {
      return [TSKSection(rows: [TSKRow(title: "Settings_Devices_NeedsKinopub".localized, kind: .info(value: ""))])]
    }
    if let waiting = deviceReadySections() { return waiting }
    var rows: [TSKRow] = []
    if !device.deviceTitle.isEmpty {
      rows.append(info("This device", device.deviceTitle))
    }
    let tip = "Settings_Tip_DeviceCapabilities".localized + "\n\n" + saveHint
    rows += [
      TSKRow(title: "4K", description: tip, kind: .toggle(key: "device4K")),
      TSKRow(title: "HEVC", description: tip, kind: .toggle(key: "deviceHEVC")),
      TSKRow(title: "HDR", description: tip, kind: .toggle(key: "deviceHDR")),
      TSKRow(title: "Mixed playlists".localized, description: tip, kind: .toggle(key: "deviceMixedPlaylist")),
    ]
    return [TSKSection(rows: rows)]
  }

  /// Nil once kino.pub has answered; until then a loading row, or Retry after a failure.
  private func deviceReadySections() -> [TSKSection]? {
    guard device.settings.streamingTypeOptions.isEmpty else { return nil }
    if device.isLoading {
      return [TSKSection(rows: [info("Loading…", "")])]
    }
    return [TSKSection(rows: [
      TSKRow(title: "Retry".localized, kind: .action(pushes: false) { [weak self] in
        guard let self else { return }
        Task {
          await self.device.load(deviceService: self.deviceService, errorHandler: self.errorHandler)
          self.host.reloadPages()
        }
      }),
    ])]
  }

  private var saveHint: String {
    (device.didSave ? "Saved. Changes take effect within a minute." : "Changes take effect within a minute.").localized
  }

  private func videoAudioSections() -> [TSKSection] {
    var subtitles: [TSKRow] = [
      TSKRow(title: "Subtitle mode".localized,
             description: "Settings_Tip_SubtitleMode".localized,
             kind: .choice(key: "subtitleMode",
                           values: SubtitleMode.allCases.map { $0.rawValue as NSString },
                           label: { ($0 as? String).flatMap(SubtitleMode.init(rawValue:))?.title })),
      languageListRow(.subtitles),
      TSKRow(title: "Prefer non-CC / non-SDH".localized,
             description: "Settings_Tip_PreferNonCC".localized,
             kind: .toggle(key: "subtitlesNonCC")),
    ]
    // The dual-subtitle stage's rows — parked with the sidecar machinery they feed.
    if FeatureFlags.tvOSSidecarSubtitles {
      subtitles += [
        TSKRow(title: "Dual subtitles".localized,
               description: "Settings_Tip_DualSubtitles".localized,
               kind: .toggle(key: "subtitlesDual")),
        TSKRow(title: "Second subtitle language".localized,
               description: "Settings_Tip_SecondLanguage".localized,
               kind: .choice(key: "subtitlesSecondLanguage",
                             values: SubtitlePreferences.secondLanguageOptions.map { $0 as NSString },
                             label: { ($0 as? String).map(LanguageNames.name(for:)) }),
               isEnabled: SubtitlePreferences.dualSubtitlesEnabled),
      ]
    }
    let skipFooter = "Settings_SkipFooter".localized
    return [
      TSKSection(title: "Settings_Video".localized, rows: [
        TSKRow(title: "Stream quality".localized,
               description: "Settings_Tip_StreamQuality".localized,
               kind: .choice(key: "streamQuality",
                             values: StreamQuality.allCases.map { $0.rawValue as NSString },
                             label: { ($0 as? String).flatMap(StreamQuality.init(rawValue:))?.title })),
        TSKRow(title: "Remembered tracks".localized,
               description: "Settings_Tip_RememberedTracks".localized,
               kind: .action(pushes: true) { [unowned self] in self.host.push(self.rememberedTracksPage()) }),
      ]),
      TSKSection(title: "Settings_Autoplay".localized, rows: [
        TSKRow(title: "Auto-Play Next Episode".localized,
               description: "Settings_Tip_AutoPlayNextEpisode".localized,
               kind: .toggle(key: "autoPlayNextEpisode")),
        TSKRow(title: "Continue to Next Season".localized,
               description: "Settings_Tip_ContinueToNextSeason".localized,
               kind: .toggle(key: "autoPlayNextSeason"),
               isEnabled: PlaybackPreferences.autoPlayNextEpisode),
      ]),
      // The same three choices as the Mac's and iPhone's Playback › Skip.
      TSKSection(title: "Settings_Skip".localized, rows: [
        TSKRow(title: "Settings_SkipDelay".localized, description: skipFooter,
               kind: .choice(key: "skipDelay",
                             values: SkipChipPreferences.delays.map { NSNumber(value: $0) },
                             label: { value in
                               (value as? NSNumber).map { String(format: "Settings_SkipSeconds".localized, $0.int64Value) }
                             })),
        TSKRow(title: "Settings_SkipStyle".localized, description: skipFooter,
               kind: .choice(key: "skipStyle",
                             values: SkipAutoStyle.allCases.map { $0.rawValue as NSString },
                             label: { ($0 as? String).flatMap(SkipAutoStyle.init(rawValue:))?.title })),
        TSKRow(title: "Settings_SkipCancel".localized, description: skipFooter,
               kind: .choice(key: "skipCancel",
                             values: SkipCancelStyle.allCases.map { $0.rawValue as NSString },
                             label: { ($0 as? String).flatMap(SkipCancelStyle.init(rawValue:))?.title })),
      ]),
      TSKSection(title: "Audio".localized, rows: [
        languageListRow(.audio),
        TSKRow(title: "Lowest acceptable dub".localized,
               description: "Below the lowest acceptable dub, the original is played with subtitles instead. Languages follow the system until you change the list.".localized,
               kind: .choice(key: "minimumDubKind",
                             values: ([PlaybackLanguagePreferences.noDubFloor] + Array(0...4)).map { NSNumber(value: $0) },
                             label: { value in
                               guard let rank = (value as? NSNumber)?.intValue else { return nil }
                               return rank == PlaybackLanguagePreferences.noDubFloor
                                 ? "Any".localized : AudioTracks.localizedKindLabel(rank: rank)
                             })),
        TSKRow(title: "Anime in the original".localized,
               description: "Below the lowest acceptable dub, the original is played with subtitles instead. Languages follow the system until you change the list.".localized,
               kind: .toggle(key: "animeOriginalAudio")),
      ]),
      TSKSection(title: "Subtitles".localized, rows: subtitles),
    ]
  }

  // MARK: Language lists

  private func languageListTitle(_ kind: PlaybackLanguageList.Kind) -> String {
    (kind == .audio ? "Prefer audio in" : "Prefer subtitles in").localized
  }

  private func languageListRow(_ kind: PlaybackLanguageList.Kind) -> TSKRow {
    TSKRow(title: languageListTitle(kind),
           description: "Settings_Tip_LanguageList".localized,
           kind: .action(pushes: true) { [unowned self] in self.host.push(self.languageListPage(kind)) },
           previewSymbol: kind == .audio ? "speaker.wave.2" : "captions.bubble",
           trailingValue: PlaybackLanguageList.languages(kind).prefix(2)
             .map { LanguageNames.name(for: $0) }.joined(separator: ", "))
  }

  /// The list in order, edited the way Settings › Apple TV Languages is: *Edit*, then the
  /// table's own trash and ≡ on each row (`TSKEditing`); *Add Language…* under it.
  private func languageListPage(_ kind: PlaybackLanguageList.Kind) -> TSKPage {
    let symbol = kind == .audio ? "speaker.wave.2" : "captions.bubble"
    let editing = TSKEditing(
      move: { from, to in
        var codes = PlaybackLanguageList.languages(kind)
        codes.insert(codes.remove(at: from), at: to)
        PlaybackLanguageList.set(kind, codes)
      },
      delete: { index in
        var codes = PlaybackLanguageList.languages(kind)
        guard codes.indices.contains(index), codes.count > 1 else { return }
        codes.remove(at: index)
        PlaybackLanguageList.set(kind, codes)
      },
      begin: {
        let stored = PlaybackLanguageList.stored(kind)
        return { PlaybackLanguageList.restore(kind, stored) }
      })
    return TSKPage(title: languageListTitle(kind), previewSymbol: symbol, editing: editing) { [unowned self] in
      let rows = PlaybackLanguageList.languages(kind).map { code in
        TSKRow(title: LanguageNames.name(for: code),
               description: "Settings_Tip_LanguageList".localized,
               kind: .action(pushes: false) {})
      }
      let manage = [
        TSKRow(title: "Add Language…".localized,
               description: "Settings_Tip_LanguageList".localized,
               kind: .action(pushes: true) { [unowned self] in self.host.push(self.addLanguagePage(kind)) }),
      ]
      return [TSKSection(title: languageListTitle(kind), rows: rows), TSKSection(rows: manage)]
    }
  }

  private func addLanguagePage(_ kind: PlaybackLanguageList.Kind) -> TSKPage {
    TSKPage(title: "Add Language…".localized,
            previewSymbol: kind == .audio ? "speaker.wave.2" : "captions.bubble") { [unowned self] in
      let rows = PlaybackLanguageList.addable(to: kind).map { code in
        TSKRow(title: LanguageNames.name(for: code),
               kind: .action(pushes: false) { [unowned self] in
                 PlaybackLanguageList.add(code, to: kind)
                 self.host.reloadPages()
                 self.host.pop()
               })
      }
      return [TSKSection(rows: rows)]
    }
  }

  private func tabsSections() -> [TSKSection] {
    let store = SectionVisibilityStore.shared
    let filterRows: [TSKRow] = [
      TSKRow(
        title: "Без концертов на Главной: \(store.excludeConcertsOnHome ? "Вкл" : "Выкл")",
        description: "Исключает концерты из общих подборок и рейтинговых секций на Главной (Watch Now). Нажмите Select для переключения.",
        kind: .action(pushes: false) { [unowned self] in
          SectionVisibilityStore.shared.excludeConcertsOnHome.toggle()
          self.host.reloadPages()
        },
        previewSymbol: "music.mic.slash"
      ),
      TSKRow(
        title: "Баннер на Главной: \(FeatureFlag.homeBanner.storedValue ? "Вкл" : "Выкл")",
        description: "Широкие карточки вверху Главной, Фильмов и Сериалов. Нажмите Select, чтобы скрыть или вернуть. Сразу, без перезапуска.",
        kind: .action(pushes: false) { [unowned self] in
          let flag = FeatureFlag.homeBanner
          flag.set(!flag.storedValue)
          self.host.reloadPages()
        },
        previewSymbol: "rectangle.stack"
      ),
    ]

    let continueWatchingRows: [TSKRow] = [
      TSKRow(
        title: "Сколько недель учитывать",
        description: "Что не смотрели, не обновлялось и не добавлялось в закладки столько недель, в «Продолжить просмотр» не попадает.",
        kind: .choice(key: "continueWatchingWeeks",
                      values: ContinueWatchingOrder.Rules.weekOptions.map { NSNumber(value: $0) },
                      label: { ($0 as? NSNumber).map { Self.weeksLabel($0.intValue) } }),
        previewSymbol: "calendar"
      ),
      TSKRow(
        title: "Добавлять закладки",
        description: "Подмешивает в «Продолжить просмотр» то, что недавно добавлено в закладки и ещё не начато, по дате добавления — не больше четырёх.",
        kind: .toggle(key: "continueWatchingBookmarks"),
        previewSymbol: "bookmark"
      ),
    ]

    let listRows = orderedLists.map { list in
      TSKRow(title: list.title,
             description: list.description,
             kind: .action(pushes: true) { [unowned self] in self.host.push(self.orderedListPage(list)) },
             previewSymbol: list.symbol,
             trailingValue: list.summary())
    }

    let resetRows: [TSKRow] = [
      TSKRow(
        title: "Сбросить вкладки и секции по умолчанию",
        description: "Восстанавливает стандартный набор и порядок вкладок верхнего меню и секций Главной, Фильмов и Сериалов.",
        kind: .action(pushes: false) { [unowned self] in
          SectionVisibilityStore.shared.resetToDefaults()
          self.host.reloadPages()
        },
        previewSymbol: "arrow.counterclockwise"
      ),
    ]

    let sidebar = sidebarPlacesList
    let navigationRows: [TSKRow] = [
      TSKRow(
        title: "Навигация",
        description: "Вкладки сверху или боковое меню слева, как в приложении Apple TV. В боковом меню — Поиск, Главная, разделы каталога, Библиотека и папки закладок. Сразу, без перезапуска.",
        kind: .choice(key: TVNavigationStyle.storageKey,
                      values: TVNavigationStyle.allCases.map { $0.rawValue as NSString },
                      label: { ($0 as? String).flatMap(TVNavigationStyle.init(rawValue:))?.localizedTitle }),
        previewSymbol: "sidebar.left"
      ),
      TSKRow(title: sidebar.title,
             description: sidebar.description,
             kind: .action(pushes: true) { [unowned self] in self.host.push(self.orderedListPage(sidebar)) },
             previewSymbol: sidebar.symbol,
             trailingValue: sidebar.summary()),
    ]

    return [
      TSKSection(title: "Навигация", rows: navigationRows),
      TSKSection(title: "Порядок и видимость", rows: listRows),
      TSKSection(title: "Фильтры Главной", rows: filterRows),
      TSKSection(title: "Продолжить просмотр", rows: continueWatchingRows),
      TSKSection(title: "Сброс", rows: resetRows),
    ]
  }

  // MARK: Ordered lists — tabs and sections

  /// A list whose order and visibility the viewer sets: the tab bar, and the sections of
  /// Watch Now, Movies and Series. One page shape for all four (`orderedListPage`).
  private struct OrderedList {
    struct Item {
      let id: String
      let title: String
      let description: String
      let symbol: String?
    }
    let title: String
    let description: String
    let symbol: String
    let items: @MainActor () -> [Item]
    let isVisible: @MainActor (String) -> Bool
    /// A tab that is the only one left, or one that cannot be hidden, stays.
    let canToggle: @MainActor (String) -> Bool
    let toggle: @MainActor (String) -> Void
    /// The whole order, by id. `nil`: a list with no order of its own (the sidebar's
    /// places keep the Mac's), so its page has no Edit.
    let setOrder: (@MainActor ([String]) -> Void)?

    @MainActor func summary() -> String {
      let items = items()
      return "\(items.filter { isVisible($0.id) }.count) из \(items.count)"
    }
  }

  private var orderedLists: [OrderedList] {
    let store = SectionVisibilityStore.shared
    let moveHint = "Select включает и выключает. «Изменить» — порядок."
    return [
      OrderedList(
        title: "Вкладки верхнего меню",
        description: "Какие вкладки видны в верхнем меню и в каком порядке.",
        symbol: "menubar.rectangle",
        items: {
          store.orderedBrowseTabs.map {
            .init(id: $0.id, title: $0.localizedTitle,
                  description: $0.canHide ? "Вкладка «\($0.localizedTitle)». \(moveHint)"
                    : "Вкладка «\($0.localizedTitle)» — основная, она всегда в меню. «Изменить» — порядок.",
                  symbol: $0.symbol)
          }
        },
        isVisible: { id in
          store.orderedBrowseTabs.first { $0.id == id }.map { store.isTabVisible($0.tab) } ?? false
        },
        canToggle: { id in
          guard let spec = store.orderedBrowseTabs.first(where: { $0.id == id }) else { return false }
          return spec.canHide && (!store.isTabVisible(spec.tab) || store.visibleBrowseTabs.count > 1)
        },
        toggle: { store.toggleTabVisibility(id: $0) },
        setOrder: { store.setTabOrder($0) }),
      OrderedList(
        title: "Секции Главной",
        description: "Ряды вкладки Watch Now: какие видны и в каком порядке.",
        symbol: "rectangle.grid.1x2",
        items: {
          store.orderedHomeSections.map {
            .init(id: $0.id, title: $0.title,
                  description: "\($0.subtitle)\nСортировка: \($0.sortingDescription)\n\(moveHint)",
                  symbol: nil)
          }
        },
        isVisible: { store.isHomeSectionVisible($0) },
        canToggle: { _ in true },
        toggle: { store.toggleHomeSectionVisibility(id: $0) },
        setOrder: { store.setHomeSectionOrder($0) }),
      OrderedList(
        title: "Секции Фильмов",
        description: "Ряды вкладки Фильмы: какие видны и в каком порядке.",
        symbol: "movieclapper",
        items: {
          store.orderedMovieSections.map {
            .init(id: $0.id, title: $0.title, description: "\($0.subtitle)\n\(moveHint)", symbol: nil)
          }
        },
        isVisible: { store.isMovieSectionVisible($0) },
        canToggle: { _ in true },
        toggle: { store.toggleMovieSectionVisibility(id: $0) },
        setOrder: { store.setMovieSectionOrder($0) }),
      OrderedList(
        title: "Секции Сериалов",
        description: "Ряды вкладки Сериалы: какие видны и в каком порядке.",
        symbol: "rectangle.stack",
        items: {
          store.orderedSeriesSections.map {
            .init(id: $0.id, title: $0.title, description: "\($0.subtitle)\n\(moveHint)", symbol: nil)
          }
        },
        isVisible: { store.isSeriesSectionVisible($0) },
        canToggle: { _ in true },
        toggle: { store.toggleSeriesSectionVisibility(id: $0) },
        setOrder: { store.setSeriesSectionOrder($0) }),
    ]
  }

  /// Select shows or hides a row; *Edit* reorders, the way Settings › Apple TV Languages
  /// does (`TSKEditing`, move only — a tab is hidden, never removed).
  /// The places the optional sidebar shows (`TVNavigationStyle.sidebar`): what kino.pub
  /// has, then the Library's sections. The same ticks as the Mac and iPad sidebars.
  private var sidebarPlacesList: OrderedList {
    let store = SectionVisibilityStore.shared
    let places = SidebarPlace.places(in: .browse) + SidebarPlace.places(in: .library)
    return OrderedList(
      title: "Боковое меню",
      description: "Какие разделы видны в боковом меню. Поиск, Главная, папки закладок и Настройки там всегда.",
      symbol: "sidebar.left",
      items: {
        places.map {
          .init(id: $0.rawValue, title: $0.title,
                description: "Раздел «\($0.title)» в боковом меню. Select включает и выключает.",
                symbol: $0.systemImage)
        }
      },
      isVisible: { id in SidebarPlace(rawValue: id).map { store.isSidebarPlaceVisible($0) } ?? false },
      canToggle: { id in
        guard let place = SidebarPlace(rawValue: id) else { return false }
        // A browse tab shared with the top bar keeps the bar's rule: never the last one.
        guard let tabID = place.browseTabID else { return true }
        return store.canHideTab(tabID)
      },
      toggle: { id in
        guard let place = SidebarPlace(rawValue: id) else { return }
        store.setSidebarPlaceVisible(!store.isSidebarPlaceVisible(place), place)
      },
      setOrder: nil)
  }

  private func orderedListPage(_ list: OrderedList) -> TSKPage {
    let editing = list.setOrder.map { setOrder in TSKEditing(
      move: { from, to in
        var ids = list.items().map(\.id)
        ids.insert(ids.remove(at: from), at: to)
        setOrder(ids)
      },
      begin: {
        let saved = list.items().map(\.id)
        return { setOrder(saved) }
      }) }
    return TSKPage(title: list.title, previewSymbol: list.symbol, editing: editing) { [unowned self] in
      let rows = list.items().map { item in
        TSKRow(title: item.title,
               description: item.description,
               kind: .action(pushes: false) { [unowned self] in
                 guard list.canToggle(item.id) else { return }
                 list.toggle(item.id)
                 self.host.reloadPages()
               },
               previewSymbol: item.symbol,
               trailingValue: list.isVisible(item.id) ? "Вкл" : "Выкл")
      }
      return [TSKSection(title: list.title, rows: rows)]
    }
  }

  /// «1 неделя», «2 недели», «8 недель».
  static func weeksLabel(_ weeks: Int) -> String {
    let lastTwo = weeks % 100
    let last = weeks % 10
    let word: String
    if (11...14).contains(lastTwo) {
      word = "недель"
    } else if last == 1 {
      word = "неделя"
    } else if (2...4).contains(last) {
      word = "недели"
    } else {
      word = "недель"
    }
    return "\(weeks) \(word)"
  }

  private func appearanceSections() -> [TSKSection] {
    var sections: [TSKSection] = [
      TSKSection(rows: [
        TSKRow(title: "Language".localized,
               description: "Settings_Tip_Language".localized,
               kind: .choice(key: "language",
                             values: model.availableLanguages.keys.sorted().map { $0 as NSString },
                             label: { [unowned self] in ($0 as? String).map { self.model.availableLanguages[$0] ?? $0 } })),
        TSKRow(title: "Covers and images".localized,
               description: "Settings_Tip_Covers".localized,
               kind: .choice(key: "coverLanguage",
                             values: CoverArtworkLanguage.allCases.map { $0.rawValue as NSString },
                             label: { value in
                               (value as? String).flatMap(CoverArtworkLanguage.init(rawValue:))?.titleKey.localized
                             })),
        TSKRow(title: "Theme".localized,
               description: "Settings_Tip_Theme".localized,
               kind: .choice(key: "appearancePreference",
                             values: AppearancePreference.allCases.map { $0.rawValue as NSString },
                             label: { value in
                               (value as? String).flatMap(AppearancePreference.init(rawValue:))?.localizedTitle
                             })),
        TSKRow(title: "Вкладки и Главная",
               description: "Включение, отключение и сортировка вкладок верхнего меню и секций Главной страницы.",
               kind: .action(pushes: true) { [unowned self] in self.open(.tabs) },
               previewSymbol: "square.grid.2x2"),
      ])
    ]
    var posterRows: [TSKRow] = []
    if FeatureFlags.combinedRatingEnabled {
      posterRows += [
        TSKRow(title: "Rating".localized,
               description: "On poster uses the coloured plaque. Under title shows IMDb / Kinopoisk logos separately.".localized,
               kind: .choice(key: "cardRatingPlacement",
                             values: MediaCardChromePlacement.allCases.map { $0.rawValue as NSString },
                             label: { ($0 as? String).flatMap(MediaCardChromePlacement.init(rawValue:))?.titleKey.localized })),
        TSKRow(title: "Rating source".localized,
               description: "Combined plaque, or one source.".localized,
               kind: .choice(key: "cardRatingSource",
                             values: MediaCardRatingSource.allCases.map { $0.rawValue as NSString },
                             label: { ($0 as? String).flatMap(MediaCardRatingSource.init(rawValue:))?.titleKey.localized })),
      ]
    }
    posterRows += [
      TSKRow(title: "When to show".localized,
             description: "Always, on focus, or only when the score is green or gold.".localized,
             kind: .choice(key: "cardRatingVisibility",
                           values: MediaCardRatingVisibility.allCases.map { $0.rawValue as NSString },
                           label: { ($0 as? String).flatMap(MediaCardRatingVisibility.init(rawValue:))?.titleKey.localized })),
      TSKRow(title: "Show vote count".localized,
             description: "Under-title row shows one combined turnout number.".localized,
             kind: .toggle(key: "cardShowVoteCount")),
      TSKRow(title: "Show IMDb".localized,
             description: nil,
             kind: .toggle(key: "cardShowIMDbRating")),
      TSKRow(title: "Show Kinopoisk".localized,
             description: nil,
             kind: .toggle(key: "cardShowKinopoiskRating")),
      TSKRow(title: "Sort by vote count".localized,
             description: "Larger audience first under the poster.".localized,
             kind: .toggle(key: "cardSortRatingsByVotes")),
      TSKRow(title: "Faded rating icons".localized,
             description: "Template marks instead of colour logos under the title.".localized,
             kind: .toggle(key: "cardFadedRatingIcons")),
    ]
    sections.append(TSKSection(title: "Poster score".localized, rows: posterRows))
    return sections
  }

  /// Settings › Integrations — the same catalog as the Mac and iOS pane (`Integration`).
  private func dataSourcesSections() -> [TSKSection] {
    func row(_ integration: Integration) -> TSKRow {
      TSKRow(title: integration.name,
             description: integration.about,
             kind: .action(pushes: true) { [unowned self] in self.open(integration) },
             // «Дополнительно» rows are there, disabled: nothing to open yet.
             isEnabled: integration.isSupported,
             previewKey: integration.rawValue,
             trailingValue: integration.status.isShownInList ? integration.status.title : nil)
    }
    let watch = TSKRow(title: "MediaItem_WhereToWatch".localized,
                       description: "Settings_WhereToWatch_Footer".localized,
                       kind: .action(pushes: true) { [unowned self] in self.host.push(self.whereToWatchPage()) },
                       previewSymbol: "play.tv",
                       trailingValue: WhereToWatchPreferences.countryName(WhereToWatchPreferences.country))
    let watched = SensitiveTopicsPreferences.watched.count
    let topics = TSKRow(title: "MediaItem_SensitiveContent".localized,
                        description: "Settings_SensitiveTopics_Explain".localized,
                        kind: .action(pushes: true) { [unowned self] in self.host.push(self.sensitiveTopicsPage()) },
                        previewSymbol: "exclamationmark.bubble",
                        trailingValue: watched > 0 ? "\(watched)" : nil)
    return [
      TSKSection(rows: [watch, topics]),
      TSKSection(title: "Available".localized, rows: Integration.available.map(row)),
      TSKSection(title: "Integrations_Section_Additional".localized, rows: Integration.additional.map(row)),
    ]
  }

  /// «Где смотреть»: on or off, the country (Russia by default, any, «Все страны»), and the
  /// services — every one on until the viewer turns it off (Sasha, 2026-11-29).
  private func whereToWatchPage() -> TSKPage {
    TSKPage(title: "MediaItem_WhereToWatch".localized, previewSymbol: "play.tv") { [unowned self] in
      let country = WhereToWatchPreferences.country
      var sections = [
        TSKSection(rows: [
          TSKRow(title: "Enabled".localized, description: "Settings_WhereToWatch_Footer".localized,
                 kind: .toggle(key: "whereToWatchEnabled")),
          TSKRow(title: "Settings_WhereToWatch_Country".localized,
                 description: "Settings_WhereToWatch_CountryFooter".localized,
                 kind: .choice(key: "whereToWatchCountry",
                               values: WhereToWatchPreferences.countryOptions.map { $0.code as NSString },
                               label: { ($0 as? String).map(WhereToWatchPreferences.countryName) })),
        ]),
      ]
      guard let providers = self.watchProviders[country] else {
        self.loadWatchProviders(country)
        sections.append(TSKSection(title: "Settings_WhereToWatch_Services".localized, rows: [
          TSKRow(title: "Settings_WhereToWatch_Loading".localized, kind: .info(value: "")),
        ]))
        return sections
      }
      let hidden = WhereToWatchPreferences.hiddenProviders
      let allOn = !providers.contains { hidden.contains($0.id) }
      var rows = [TSKRow(title: (allOn ? "Settings_WhereToWatch_DeselectAll" : "Settings_WhereToWatch_SelectAll").localized,
                         description: "Settings_WhereToWatch_ServicesFooter".localized,
                         kind: .action(pushes: false) { [unowned self] in
                           WhereToWatchPreferences.hiddenProviders = allOn ? Set(providers.map(\.id)) : []
                           self.host.store.refreshAll()
                           self.host.reloadPages()
                         })]
      for (index, provider) in providers.enumerated() {
        let key = "watchProvider\(index)"
        self.host.store.bindBool(key,
                                 get: { !WhereToWatchPreferences.hiddenProviders.contains(provider.id) },
                                 set: { on in
                                   var next = WhereToWatchPreferences.hiddenProviders
                                   if on { next.remove(provider.id) } else { next.insert(provider.id) }
                                   WhereToWatchPreferences.hiddenProviders = next
                                 })
        rows.append(TSKRow(title: provider.name, description: "Settings_WhereToWatch_ServicesFooter".localized,
                           kind: .toggle(key: key)))
      }
      sections.append(TSKSection(title: "Settings_WhereToWatch_Services".localized, rows: rows))
      return sections
    }
  }

  /// «Темы, которые меня волнуют»: on or off, then every Does the Dog Die? topic, the ticked
  /// ones first, the rest by DTDD's group (Sasha, 2026-11-29).
  private func sensitiveTopicsPage() -> TSKPage {
    TSKPage(title: "Settings_SensitiveTopics_Title".localized, previewSymbol: "exclamationmark.bubble") { [unowned self] in
      var sections = [
        TSKSection(rows: [
          TSKRow(title: "Enabled".localized, description: "Settings_SensitiveTopics_Footer".localized,
                 kind: .toggle(key: "sensitiveContentEnabled")),
        ]),
      ]
      guard let topics = self.contentTopics else {
        self.loadContentTopics()
        sections.append(TSKSection(rows: [TSKRow(title: "Settings_WhereToWatch_Loading".localized, kind: .info(value: ""))]))
        return sections
      }
      if topics.isEmpty {
        sections.append(TSKSection(rows: [TSKRow(title: "Settings_SensitiveTopics_Unavailable".localized, kind: .info(value: ""))]))
        return sections
      }
      let language = Bundle.main.preferredLocalizations.first
      let watched = SensitiveTopicsPreferences.watched
      @MainActor func row(_ topic: ContentTopic) -> TSKRow {
        let key = "dtddTopic\(topic.id)"
        self.host.store.bindBool(key,
                                 get: { SensitiveTopicsPreferences.watched.contains(topic.id) },
                                 set: { on in
                                   var next = SensitiveTopicsPreferences.watched
                                   if on { next.insert(topic.id) } else { next.remove(topic.id) }
                                   SensitiveTopicsPreferences.watched = next
                                 })
        return TSKRow(title: topic.displayName(language: language),
                      description: "Settings_SensitiveTopics_Explain".localized,
                      kind: .toggle(key: key))
      }
      let byName: (ContentTopic, ContentTopic) -> Bool = {
        $0.displayName(language: language).localizedStandardCompare($1.displayName(language: language)) == .orderedAscending
      }
      let picked = topics.filter { watched.contains($0.id) }.sorted(by: byName)
      if !picked.isEmpty {
        sections.append(TSKSection(title: "Settings_SensitiveTopics_Picked".localized, rows: picked.map(row) + [
          TSKRow(title: "Settings_SensitiveTopics_Clear".localized, kind: .action(pushes: false) { [unowned self] in
            SensitiveTopicsPreferences.watched = []
            self.host.store.refreshAll()
            self.host.reloadPages()
          }),
        ]))
      }
      let groups = Dictionary(grouping: topics.filter { !watched.contains($0.id) }, by: { $0.group ?? "" })
      let groupName = SensitiveTopicsPreferences.groupName
      for name in groups.keys.sorted(by: { groupName($0).localizedStandardCompare(groupName($1)) == .orderedAscending }) {
        sections.append(TSKSection(title: groupName(name), rows: (groups[name] ?? []).sorted(by: byName).map(row)))
      }
      return sections
    }
  }

  private func loadContentTopics() {
    guard let client = contentTopicsClient else { contentTopics = []; return }
    Task { [weak self] in
      let list = await client.topics() ?? []
      guard let self else { return }
      self.contentTopics = list
      self.host.reloadPages()
    }
  }

  private func loadWatchProviders(_ country: String) {
    guard let client = whereToWatch else { watchProviders[country] = []; return }
    Task { [weak self] in
      let list = await client.providers(country: country, near: WhereToWatchPreferences.near)
      guard let self else { return }
      self.watchProviders[country] = list
      self.host.reloadPages()
    }
  }

  private func open(_ integration: Integration) {
    host.push(TSKPage(
      title: integration.name,
      focusedPreview: { [unowned self] _, description in
        self.integrationPreview(integration, description: description)
      },
      idlePreview: { [unowned self] in
        self.integrationPreview(integration, description: integration.about)
      },
      sections: { [unowned self] in self.integrationSections(integration) }
    ))
  }

  /// The key model of a source that takes one.
  private func keyModel(for integration: Integration) -> IntegrationKeySettingsModel? {
    switch integration {
    case .kinopoisk: kinopoisk
    case .tmdb: tmdbKey
    case .omdb: omdbKey
    case .openSubtitles: openSubtitlesKey
    case .subDL: subDLKey
    case .subSource: subSourceKey
    default: nil
    }
  }

  private func integrationSections(_ integration: Integration) -> [TSKSection] {
    let model = keyModel(for: integration)
    let hasKey = integration.keyProvider?.isConnected == true
    var statusValue = integration.status.title
    switch model?.validationState {
    case .checking: statusValue = "Checking…".localized
    case .validButQuotaExceeded where integration.status == .apiKey:
      statusValue = "Integration_Status_APIKey_Quota".localized
    default: break
    }

    var about = [TSKRow(title: "Status".localized, description: integration.about,
                        kind: .info(value: statusValue))]
    about += integration.notes.map { note in
      TSKRow(title: note.title, description: note.text, kind: .info(value: note.value))
    }
    var sections = [TSKSection(rows: about)]
    let provided = integration.provides.map { item in
      TSKRow(title: item.titleKey.localized, description: integration.about, kind: .info(value: ""),
             isFocusable: false)
    }
    if !provided.isEmpty {
      sections.append(TSKSection(title: "Integration_Provides".localized, rows: provided))
    }

    if integration == .tmdb {
      sections.append(TSKSection(rows: [
        TSKRow(title: "KinoPub proxy".localized,
               description: (hasKey ? "Integration_TMDB_ProxyFooter" : "Integration_TMDB_ProxyFooter_NoKey").localized,
               kind: .toggle(key: "tmdbProxy"),
               isEnabled: hasKey),
      ]))
    } else if integration.hasDataSwitch {
      sections.append(TSKSection(rows: [
        TSKRow(title: integration.dataToggleTitle.localized,
               description: integration.dataToggleFooter.localized,
               kind: .toggle(key: "\(integration.rawValue)Data")),
      ]))
    } else if hasKey {
      sections.append(TSKSection(rows: [
        TSKRow(title: "Integration_Status_APIKey".localized,
               description: "Integration_KeyToggle_Footer".localized,
               kind: .toggle(key: "\(integration.rawValue)KeyEnabled")),
      ]))
    }

    var actions: [TSKRow] = []
    if integration.connection == .builtIn {
      // Nothing to connect: the switch above is the whole page.
    } else if integration.connection == .account {
      if integration.isConnected {
        actions.append(TSKRow(title: "Sign Out…".localized,
                              description: "Integration_SignOut_Message".localized,
                              kind: .action(pushes: false) { [unowned self] in
                                self.confirmSignOut(integration)
                              }))
      } else {
        actions.append(TSKRow(title: "Sign In…".localized,
                              description: integration.connectHelp,
                              kind: .action(pushes: false) { [unowned self] in
                                self.presentSignIn(integration)
                              },
                              isEnabled: integration.isSupported))
      }
    } else if hasKey {
      actions.append(TSKRow(title: "Change Key…".localized,
                            description: integration.connectHelp,
                            kind: .action(pushes: false) { [unowned self] in
                              self.presentKeyAlert(for: integration)
                            }))
      actions.append(TSKRow(title: "Disconnect…".localized,
                            description: "Integration_Disconnect_Message".localized,
                            kind: .action(pushes: false) { [unowned self] in
                              self.confirmDisconnect(integration)
                            }))
    } else {
      actions.append(TSKRow(title: (integration.connection == .account ? "Sign In…" : "Add Key…").localized,
                            description: integration.connectHelp,
                            kind: .action(pushes: false) { [unowned self] in
                              self.presentKeyAlert(for: integration)
                            },
                            isEnabled: model != nil && model?.validationState != .checking))
    }
    // The "?" of the other platforms: a link cannot be opened here, so the address is
    // written out for the phone.
    var help = integration.connectHelp
    if let keyURL = integration.keyURL {
      help += "\n\n" + keyURL.absoluteString
    }
    actions.append(TSKRow(title: "Website".localized, description: help,
                          kind: .info(value: integration.host)))
    sections.append(TSKSection(rows: actions))
    return sections
  }

  /// The key alert: a field, what the key is for, and Verify as the confirming action.
  /// A key that fails brings the alert back with the reason and the key still in it.
  private func presentKeyAlert(for integration: Integration, draft: String = "", failure: String? = nil) {
    guard let model = keyModel(for: integration) else { return }
    let prompt = switch integration {
    case .tmdb: "Integration_TMDB_KeyPrompt"
    case .omdb: "Integration_OMDb_KeyPrompt"
    case .openSubtitles: "Integration_OpenSubtitles_KeyPrompt"
    case .subDL, .subSource: "Integration_SubtitleService_KeyPrompt"
    default: "Integration_Kinopoisk_KeyPrompt"
    }
    let alert = UIAlertController(
      title: String(format: "Connect %@".localized, integration.name),
      message: failure ?? prompt.localized,
      preferredStyle: .alert
    )
    alert.addTextField { field in
      field.placeholder = "API key".localized
      field.text = draft
      field.isSecureTextEntry = true
      field.autocorrectionType = .no
      field.autocapitalizationType = .none
    }
    if integration == .openSubtitles {
      // The account is optional: it lifts the daily download quota.
      alert.addTextField { field in
        field.placeholder = "Integration_OpenSubtitles_Username".localized
        field.text = model.storedUsername
        field.textContentType = .username
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
      }
      alert.addTextField { field in
        field.placeholder = "Integration_OpenSubtitles_Password".localized
        field.isSecureTextEntry = true
        field.textContentType = .password
      }
    }
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    let verify = UIAlertAction(title: "Verify".localized, style: .default) { [weak self, weak alert] _ in
      let fields = alert?.textFields ?? []
      let key = fields.first?.text ?? ""
      let username = fields.count > 1 ? fields[1].text ?? "" : ""
      let password = fields.count > 2 ? fields[2].text ?? "" : ""
      Task { @MainActor in
        guard let self, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        self.host.reloadPages()
        await model.check(key: key, username: username, password: password)
        self.host.reloadPages()
        if let failure = model.failureText {
          self.presentKeyAlert(for: integration, draft: key, failure: failure)
        }
      }
    }
    alert.addAction(verify)
    alert.preferredAction = verify
    host.presentPopup(alert)
  }

  /// The code sign-in page over Settings; it closes itself once the service confirms.
  private func presentSignIn(_ integration: Integration) {
    present(AccountSignInView(integration: integration)
      .onDisappear { [weak self] in self?.host.reloadPages() }, inStack: false)
  }

  private func confirmSignOut(_ integration: Integration) {
    let alert = UIAlertController(
      title: String(format: "Sign out of %@?".localized, integration.name),
      message: "Integration_SignOut_Message".localized,
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "Sign Out".localized, style: .destructive) { [weak self] _ in
      integration.account?.signOut()
      self?.host.reloadPages()
    })
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    host.presentPopup(alert)
  }

  private func confirmDisconnect(_ integration: Integration) {
    let alert = UIAlertController(
      title: String(format: "Disconnect %@?".localized, integration.name),
      message: "Integration_Disconnect_Message".localized,
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "Disconnect".localized, style: .destructive) { [weak self] _ in
      self?.keyModel(for: integration)?.disconnect()
      self?.host.reloadPages()
    })
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    host.presentPopup(alert)
  }

  /// The source's logo over the description; a source with no mark of its own shows the
  /// description alone (Sasha, 2026-11-09).
  private func integrationPreview(_ integration: Integration, description: String?) -> UIViewController {
    let side: CGFloat = 240
    var plate: UIView?
    if let logo = integration.markName.flatMap(ProviderMark.uiImage(named:)) {
      let image = UIImageView(image: logo)
      image.contentMode = .scaleAspectFit
      image.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        image.widthAnchor.constraint(equalToConstant: side),
        image.heightAnchor.constraint(equalToConstant: side),
      ])
      plate = image
    }
    return TSKPreview.make(contentView: plate, description: TSKPreview.description(description))
      ?? UIViewController()
  }

  private func advancedSections() -> [TSKSection] {
    [TSKSection(title: "Diagnostics".localized, rows: [
      TSKRow(title: "Storage & Data".localized,
             description: "Settings_Tip_Storage".localized,
             kind: .action(pushes: true) { [unowned self] in self.presentStorage() }),
      TSKRow(title: "Network log".localized,
             description: "Settings_Tip_NetworkLog".localized,
             kind: .action(pushes: true) { [unowned self] in self.presentPulseConsole() }),
      TSKRow(title: "Stream to Pulse on Mac".localized,
             description: "Settings_Tip_StreamToPulse".localized,
             kind: .toggle(key: "streamToPulse")),
      TSKRow(title: "Show in-flight requests".localized,
             description: "Settings_Tip_ActivityOverlay".localized,
             kind: .toggle(key: "activityOverlay")),
      TSKRow(title: "Show where focus goes".localized,
             description: "Settings_Tip_FocusOverlay".localized,
             kind: .toggle(key: "focusOverlay")),
      TSKRow(title: "Worker admin token".localized,
             description: "Settings_Tip_WorkerAdminToken".localized,
             kind: .action(pushes: false) { [unowned self] in self.presentWorkerAdminTokenEntry() }),
    ])]
  }

  private func experimentsSections() -> [TSKSection] {
    let flags = FeatureFlag.allCases.filter(\.isRelevantHere)
    func rows(appliesAtLaunch: Bool) -> [TSKRow] {
      flags.filter { $0.appliesAtLaunch == appliesAtLaunch }.map { flag in
        let shipped = flag.defaultValue ? "on" : "off"
        return TSKRow(title: flag.title,
                      description: flag.summary + (flag.isOverridden ? " Ships \(shipped)." : ""),
                      kind: .toggle(key: Self.flagKey(flag)))
      }
    }
    var defaults: [TSKRow] = []
    if flags.contains(where: \.isPendingApply) {
      defaults.append(TSKRow(title: "Apply".localized,
                             description: "Shell switches rebuild the tabs and pages. Apply remounts the interface without quitting.".localized,
                             kind: .action(pushes: false) { FeatureFlag.applyPending() }))
    }
    defaults.append(TSKRow(title: "Reset to defaults".localized,
                           description: "Stored on this device only. A build ships with the defaults.",
                           kind: .action(pushes: false) { [unowned self] in
                             FeatureFlag.resetAll()
                             self.host.store.refreshAll()
                             self.host.reloadPages()
                           }))
    return [
      TSKSection(title: "Needs apply".localized, rows: rows(appliesAtLaunch: true)),
      TSKSection(title: "Applies when next opened".localized, rows: rows(appliesAtLaunch: false)),
      TSKSection(title: "Defaults".localized, rows: defaults),
    ]
  }

  private func developerSections() -> [TSKSection] {
    [TSKSection(rows: Lab.allCases.map { lab in
      TSKRow(title: lab.title,
             description: lab.description,
             kind: .action(pushes: true) { [unowned self] in
               if lab == .bannerLab {
                 self.cachedBannerPreviewController = nil
                 self.host.push(self.bannerLabPage())
               } else {
                 self.present(lab.page)
               }
             })
    })]
  }

  // MARK: - Banner Lab

  private var currentBannerChrome: TVPageBannerChrome {
    var draft = TVPageBannerChrome.current
    draft.logoPlacement = bannerLogoPlacement
    draft.alignment = bannerAlignment
    draft.verticalAlignment = bannerVerticalAlignment
    draft.showsPoster = bannerShowsPoster
    draft.blend = bannerBlend
    draft.textVibrance = CGFloat(bannerVibrance)
    draft.vibranceEnabled = bannerVibranceEnabled
    draft.isFocusedState = (bannerFocusState == .focused)
    draft.showsRatingVotes = bannerShowsVotes
    draft.ratingMaxCount = bannerRatingLimit
    draft.filterLowTurnout = bannerFilterNoise
    draft.filterDominantScore = bannerFilterDominant
    draft.showsAggregateScore = bannerShowsAggregate
    draft.aggregateOnly = bannerAggregateOnly
    draft.deduplicateSingleSourceAggregate = bannerDedupAggregate
    if let scrim = bannerScrimChoice.value {
      draft.scrim = scrim
    }
    return draft
  }

  private var currentBannerFeature: TVPageFeature {
    TVPageBannerSamples.makeFeature(
      id: bannerSampleID,
      title: bannerSampleID == TVPageBannerSamples.primaryID ? "Паук-Нуар" : "Тайтл #\(bannerSampleID)",
      overview: bannerSampleID == TVPageBannerSamples.primaryID
        ? TVPageBannerSamples.primaryOverview
        : "Арт и постер загружаются напрямую из каталога staticpop по ID \(bannerSampleID).",
      hasLogo: bannerHasLogo && bannerSampleID == TVPageBannerSamples.primaryID,
      hasBackdrop: bannerHasBackdrop,
      hasPoster: bannerHasPoster,
      scores: bannerCustomScores
    )
  }

  private func updateBannerState() {
    activeBannerHostView?.isSimulatedFocused = (bannerFocusState == .focused)
    activeBannerHostView?.configure(feature: currentBannerFeature, chrome: currentBannerChrome)
  }

  private func applyBannerPreset(_ preset: BannerLabPreset) {
    bannerPreset = preset
    switch preset {
    case .currentDefault:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerHasLogo = true
      bannerHasBackdrop = true
      bannerHasPoster = false
      bannerShowsPoster = false
      bannerLogoPlacement = .top
      bannerAlignment = .leading
      bannerVerticalAlignment = .bottom
      bannerFocusState = .unfocused
      bannerVibranceEnabled = false
      bannerCustomScores = nil
      bannerShowsVotes = false
      bannerRatingLimit = 2
      bannerFilterNoise = true
      bannerFilterDominant = true
      bannerShowsAggregate = false
      bannerAggregateOnly = false
      bannerDedupAggregate = true
      bannerScrimChoice = .defaultBottom
      bannerBlend = .normal
    case .previousFull:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerHasLogo = true
      bannerHasBackdrop = true
      bannerHasPoster = true
      bannerShowsPoster = true
      bannerLogoPlacement = .top
      bannerAlignment = .leading
      bannerVerticalAlignment = .bottom
      bannerFocusState = .unfocused
      bannerVibranceEnabled = true
      bannerVibrance = 0.65
      bannerCustomScores = nil
      bannerShowsVotes = true
      bannerScrimChoice = .edgesBlack
      bannerBlend = .normal
    case .focusedState:
      bannerFocusState = .focused
    case .noisyScores:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerCustomScores = MediaScores(imdb: 8.5, imdbVotes: 6, kinopoisk: 8.1, kinopoiskVotes: 4200)
    case .unknownScore:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerCustomScores = MediaScores(imdb: 7.9, imdbVotes: 45, kinopoisk: nil, kinopoiskVotes: 2500)
    case .dominantScore:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerCustomScores = MediaScores(imdb: 8.0, imdbVotes: 1000, kinopoisk: 8.4, kinopoiskVotes: 50_000)
    case .fallbackSources:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerCustomScores = MediaScores(imdb: nil, kinopoisk: nil, tmdb: 7.5, tmdbVotes: 800, kinopubLikes: 135, kinopubDislikes: 15)
    case .kinopub100:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerCustomScores = MediaScores(imdb: 8.2, imdbVotes: 5000, kinopubLikes: 100, kinopubDislikes: 0)
    case .aggregateDedup:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerShowsAggregate = true
      bannerAggregateOnly = false
      bannerDedupAggregate = true
      bannerCustomScores = MediaScores(imdb: 8.5, imdbVotes: 38)
    case .typographyOnly:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerHasLogo = false
      bannerHasBackdrop = true
      bannerHasPoster = false
      bannerShowsPoster = false
    case .noPoster:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerHasLogo = true
      bannerHasBackdrop = true
      bannerHasPoster = false
      bannerShowsPoster = false
    case .noBackdrop:
      bannerSampleID = TVPageBannerSamples.primaryID
      bannerHasLogo = true
      bannerHasBackdrop = false
      bannerHasPoster = false
      bannerShowsPoster = false
    case .catalog125268:
      bannerSampleID = 125268
      bannerHasLogo = false
      bannerHasBackdrop = true
      bannerHasPoster = false
      bannerShowsPoster = false
      bannerCustomScores = nil
    case .catalog125260:
      bannerSampleID = 125260
      bannerHasLogo = false
      bannerHasBackdrop = true
      bannerHasPoster = false
      bannerShowsPoster = false
      bannerCustomScores = nil
    }
  }

  private func resetBannerDefaults() {
    let defaults = TVPageBannerChrome.current
    bannerLogoPlacement = defaults.logoPlacement
    bannerAlignment = defaults.alignment
    bannerVerticalAlignment = defaults.verticalAlignment
    bannerShowsPoster = defaults.showsPoster
    bannerBlend = defaults.blend
    bannerVibrance = Double(defaults.textVibrance)
    bannerVibranceEnabled = defaults.vibranceEnabled
    bannerScrimChoice = .edgesBlack
    bannerPreset = .currentDefault
    bannerFocusState = .unfocused
    bannerSampleID = TVPageBannerSamples.primaryID
    bannerHasLogo = true
    bannerHasBackdrop = true
    bannerHasPoster = false
  }

  private func bannerPreviewController() -> UIViewController {
    if let cached = cachedBannerPreviewController {
      return cached
    }
    let container = makeBannerContainerView()
    let controller = TSKPreview.make(contentView: container, description: nil) ?? UIViewController()
    self.cachedBannerPreviewController = controller
    return controller
  }

  private func makeBannerContainerView() -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    let host = TVPageBannerPreviewHost(frame: CGRect(x: 0, y: 0, width: 720, height: 450))
    host.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(host)
    NSLayoutConstraint.activate([
      container.widthAnchor.constraint(equalToConstant: 720),
      container.heightAnchor.constraint(equalToConstant: 450),
      host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      host.topAnchor.constraint(equalTo: container.topAnchor),
      host.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    host.isSimulatedFocused = (bannerFocusState == .focused)
    host.configure(feature: currentBannerFeature, chrome: currentBannerChrome)
    self.activeBannerHostView = host
    return container
  }

  private func bannerLabPage() -> TSKPage {
    TSKPage(
      title: "Home Banner Lab",
      customPreview: { [unowned self] _ in
        self.bannerPreviewController()
      },
      idlePreview: { [unowned self] in
        self.bannerPreviewController()
      },
      sections: { [unowned self] in
        self.bannerLabSections()
      }
    )
  }

  private func bannerLabSections() -> [TSKSection] {
    [
      TSKSection(
        title: "Состояние фокуса".localized,
        rows: [
          TSKRow(
            title: "Фокус карточки: \(bannerFocusState.label)".localized,
            description: "Симуляция фокуса на баннере: в фокусе описание приобретает primary белый оттенок, вне фокуса — вторичный (70%). Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerFocusState = (self.bannerFocusState == .unfocused ? .focused : .unfocused)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
      TSKSection(
        title: "Пресеты фильма".localized,
        rows: [
          TSKRow(
            title: "Сценарий: \(bannerPreset.label)".localized,
            description: "Выбор готового сценария (нажмите Select для переключения): Новый дефолт, Пример 2, без логотипа, шум, доминанта и др.",
            kind: .action(pushes: false) { [unowned self] in
              let all = BannerLabPreset.allCases
              let nextIndex = (all.firstIndex(of: self.bannerPreset).map { $0 + 1 } ?? 0) % all.count
              self.applyBannerPreset(all[nextIndex])
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
      TSKSection(
        title: "Каталог staticpop".localized,
        rows: [
          TSKRow(
            title: "ID фильма: #\(bannerSampleID)".localized,
            description: "Загрузка арта из каталога staticpop по ID. Нажмите Select для циклического выбора популярных фильмов.",
            kind: .action(pushes: false) { [unowned self] in
              let samples = [125269, 125268, 125267, 125266, 125265, 125260]
              let nextIndex = (samples.firstIndex(of: self.bannerSampleID).map { $0 + 1 } ?? 0) % samples.count
              self.bannerSampleID = samples[nextIndex]
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Следующий ID (+1)".localized,
            description: "Переключить на следующий фильм каталога staticpop (#\(bannerSampleID + 1)).",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerSampleID += 1
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Предыдущий ID (−1)".localized,
            description: "Переключить на предыдущий фильм каталога staticpop (#\(max(1, bannerSampleID - 1))).",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerSampleID = max(1, self.bannerSampleID - 1)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Сброс к 125269 (Паук-Нуар)".localized,
            description: "Возврат к основному тестовому фильму 125269 с логотипом и высоким разрешением бэкдропа.",
            kind: .action(pushes: false) { [unowned self] in
              self.applyBannerPreset(.currentDefault)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
      TSKSection(
        title: "Раскладка".localized,
        rows: [
          TSKRow(
            title: "Размещение логотипа: \(bannerLogoPlacement == .top ? "Top" : "Above copy")".localized,
            description: "Top — логотип закреплен в верхнем инсете карточки. Above copy — логотип находится в колонке контента над синопсисом. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerLogoPlacement = (self.bannerLogoPlacement == .top ? .aboveCopy : .top)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Выравнивание контента: \(bannerAlignment == .leading ? "Leading" : "Center")".localized,
            description: "Leading — текст слева, постер справа. Center — сгруппированный блок контента по центру карточки. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerAlignment = (self.bannerAlignment == .leading ? .center : .leading)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Вертикальное выравнивание: \(bannerVerticalAlignment.title)".localized,
            description: "Позиционирование блока контента по вертикали: Снизу (дефолт), По центру, Сверху. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              let all = TVPageBannerVerticalAlignment.allCases
              let nextIndex = (all.firstIndex(of: self.bannerVerticalAlignment).map { $0 + 1 } ?? 0) % all.count
              self.bannerVerticalAlignment = all[nextIndex]
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Показывать постер: \(bannerShowsPoster ? "Вкл" : "Выкл")".localized,
            description: "Включение или отключение вертикальной плашки постера справа от текста. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerShowsPoster.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
      TSKSection(
        title: "Стилизация и наложение".localized,
        rows: [
          TSKRow(
            title: "Затемнение (Scrim): \(bannerScrimChoice.label)".localized,
            description: "Градиентные полосы по краям, сплошная заливка (wash) или радиальное затемнение черным цветом либо доминантным оттенком #C80202. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              let all = BannerLabScrim.allCases
              let nextIndex = (all.firstIndex(of: self.bannerScrimChoice).map { $0 + 1 } ?? 0) % all.count
              self.bannerScrimChoice = all[nextIndex]
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Режим наложения (Blend): \(bannerBlend.title)".localized,
            description: "Compositing-фильтр режима наложения (Normal, Multiply, Screen, Overlay, Soft light, Darken) поверх бэкдропа. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              let all = TVPageBannerBlend.allSupportedCases
              let nextIndex = (all.firstIndex(of: self.bannerBlend).map { $0 + 1 } ?? 0) % all.count
              self.bannerBlend = all[nextIndex]
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Высветление (Vibrance): \(bannerVibranceEnabled ? "Вкл" : "Выкл")".localized,
            description: "Включение программного высветления вторичного текста к белому. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerVibranceEnabled.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Яркость текста (Vibrance): \(String(format: "%.2f", bannerVibrance))".localized,
            description: "Смешивание цвета вторичного текста к чистому белому для читаемости на темном фоне. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              let options: [Double] = [0.0, 0.25, 0.50, 0.65, 0.85, 1.0]
              let nextIndex = (options.firstIndex(where: { abs($0 - self.bannerVibrance) < 0.01 }).map { $0 + 1 } ?? 0) % options.count
              self.bannerVibrance = options[nextIndex]
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
      TSKSection(
        title: "Рейтинги и оценки".localized,
        rows: [
          TSKRow(
            title: "Голоса в скобках (12K): \(bannerShowsVotes ? "Вкл" : "Выкл")".localized,
            description: "Показывать количество проголосовавших в скобках после оценки. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerShowsVotes.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Лимит оценок: \(bannerRatingLimit)".localized,
            description: "Максимальное количество плашек оценок в строке метаданных баннера (1 или 2). Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerRatingLimit = (self.bannerRatingLimit == 1 ? 2 : 1)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Фильтр шума (< 10 голосов): \(bannerFilterNoise ? "Вкл" : "Выкл")".localized,
            description: "Отбрасывать оценки с менее чем 10 голосами, если присутствуют более крупные источники. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerFilterNoise.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Фильтр доминанты (> 90%): \(bannerFilterDominant ? "Вкл" : "Выкл")".localized,
            description: "Оставлять только одну оценку, если один из источников дает более 90% всех голосов. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerFilterDominant.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Агрегированная оценка: \(bannerShowsAggregate ? "Вкл" : "Выкл")".localized,
            description: "Показывать объединенную взвешенную оценку (плашка с оценкой 0...10). Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerShowsAggregate.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Только агрегат (без источников): \(bannerAggregateOnly ? "Вкл" : "Выкл")".localized,
            description: "Отображать только агрегированную оценку без разбивки по источникам. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerAggregateOnly.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Не дублировать цифру при 1 источнике: \(bannerDedupAggregate ? "Вкл" : "Выкл")".localized,
            description: "Если агрегат состоит из одного источника (например только IMDb 8.5), скрывать повторяющуюся цифру у источника. Нажмите Select для переключения.",
            kind: .action(pushes: false) { [unowned self] in
              self.bannerDedupAggregate.toggle()
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
      TSKSection(
        title: "Дефолты".localized,
        rows: [
          TSKRow(
            title: "Сбросить к новому дефолту".localized,
            description: "Сбросить все параметры баннера к новому базовому варианту (без постера, компактный нижний отступ 22pt, чистое описание).",
            kind: .action(pushes: false) { [unowned self] in
              self.applyBannerPreset(.currentDefault)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
          TSKRow(
            title: "Восстановить пример 2 (Как было)".localized,
            description: "Восстановить параметры предыдущей версии (с постером 42%, нижний отступ 32pt, vibrance 0.65).",
            kind: .action(pushes: false) { [unowned self] in
              self.applyBannerPreset(.previousFull)
              self.updateBannerState()
              self.host.reloadPages()
            }
          ),
        ]
      ),
    ]
  }


  private func aboutSections() -> [TSKSection] {
    [TSKSection(rows: [
      TSKRow(title: "Version".localized,
             kind: .info(value: "\(Bundle.main.appVersionLong) (\(Bundle.main.appBuild))"),
             isFocusable: false),
      TSKRow(title: "What's new".localized,
             kind: .action(pushes: false) { [unowned self] in self.presentPopup(.history) }),
      TSKRow(title: "Licenses".localized,
             kind: .action(pushes: false) { [unowned self] in self.presentPopup(.licenses) }),
    ])]
  }

  enum AboutPopup: String {
    case history, licenses
  }

  func presentPopup(_ popup: AboutPopup) {
    let controller: UIViewController
    switch popup {
    case .history:
      let language = changelogLanguage
      controller = InfoPopupPresenter.controller(title: Text("What's new")) {
        ChangelogHistory(languageCode: language)
      }
    case .licenses:
      controller = InfoPopupPresenter.controller(title: Text("Licenses")) {
        OpenSourceLicensesView()
      }
    }
    host.presentPopup(controller)
  }

  private var changelogLanguage: String {
    UserDefaults.standard.string(forKey: "selectedLanguage")
      ?? Locale.current.language.languageCode?.identifier
      ?? "ru"
  }

  private func rememberedTracksPage() -> TSKPage {
    TSKPage(title: "Remembered tracks".localized, previewSymbol: "captions.bubble") { [unowned self] in
      let digest = TrackPreferenceDigest.sections(from: AppContext.shared.trackPreferences.storedScopes)
      let sections = digest.compactMap { section -> TSKSection? in
        let rows = section.groups.compactMap { group -> TSKRow? in
          guard let leader = group.audio.first ?? group.subtitles.first else { return nil }
          return TSKRow(title: self.scopeLabel(group.scope),
                        description: "Settings_Tip_RememberedTracks".localized,
                        kind: .info(value: "\(leader.label) · \(leader.weight)"))
        }
        return rows.isEmpty ? nil : TSKSection(title: self.trackTitle(section), rows: rows)
      }
      guard !sections.isEmpty else {
        return [TSKSection(rows: [
          TSKRow(title: "Nothing remembered yet. Pick a dub or a subtitle track in the player and it will show up here.".localized,
                 kind: .info(value: "")),
        ])]
      }
      return sections
    }
  }

  // MARK: - Previews

  /// The app plate, name, version and build. Nothing longer: TVSettingKit shrinks a long
  /// description to fit, and this build's notes under the plate came out unreadable —
  /// they are What's New's.
  private func appPreview() -> UIViewController {
    let text = NSMutableAttributedString(
      string: Bundle.main.appDisplayName + "\n",
      attributes: [.font: UIFont.preferredFont(forTextStyle: .title3).withWeight(.bold)]
    )
    let versionLine = String(format: "Version %@ • Build %@".localized,
                             Bundle.main.appVersionLong, Bundle.main.appBuild)
    text.append(NSAttributedString(
      string: versionLine,
      attributes: [.font: UIFont.preferredFont(forTextStyle: .caption1),
                   .foregroundColor: UIColor.secondaryLabel]
    ))
    return TSKPreview.make(contentView: Self.appPlate(), description: text) ?? UIViewController()
  }

  /// Brand, not chrome: the mark is drawn on a black disc, so the plate is black too.
  private static func appPlate() -> UIView {
    let plate = UIView()
    plate.backgroundColor = .black
    plate.layer.cornerRadius = 44
    plate.layer.cornerCurve = .continuous
    let mark = UIImageView(image: UIImage(named: "piratic_icon"))
    mark.contentMode = .scaleAspectFit
    mark.translatesAutoresizingMaskIntoConstraints = false
    plate.addSubview(mark)
    plate.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      plate.widthAnchor.constraint(equalToConstant: 400),
      plate.heightAnchor.constraint(equalToConstant: 240),
      mark.centerXAnchor.constraint(equalTo: plate.centerXAnchor),
      mark.centerYAnchor.constraint(equalTo: plate.centerYAnchor),
      mark.widthAnchor.constraint(equalToConstant: 132),
      mark.heightAnchor.constraint(equalToConstant: 132),
    ])
    return plate
  }

  // MARK: - Helpers

  private func info(_ titleKey: String, _ value: String) -> TSKRow {
    TSKRow(title: titleKey.localized, kind: .info(value: value))
  }

  private func optionLabel(_ value: Any?, _ options: [DeviceSettingOption]) -> String? {
    guard let id = (value as? NSNumber)?.intValue else { return nil }
    return options.first { $0.id == id }?.label
  }

#if DEBUG
  func presentForDebugging(_ lab: Lab) {
    present(lab.page)
  }

  /// `-PIRATICSettingsLanguages audio|subtitles` pushes that list; with
  /// `-PIRATICSettingsEditing YES` it opens in editing.
  func openLanguageListForDebugging(_ raw: String, editing: Bool) {
    let kind: PlaybackLanguageList.Kind = raw == "audio" ? .audio : .subtitles
    pushForDebugging(languageListPage(kind), editing: editing)
  }

  /// `-PIRATICSettingsOrderedList 0…3` — tabs, then Watch Now, Movies and Series sections.
  func openOrderedListForDebugging(_ index: Int, editing: Bool) {
    guard orderedLists.indices.contains(index) else { return }
    pushForDebugging(orderedListPage(orderedLists[index]), editing: editing)
  }

  private func pushForDebugging(_ page: TSKPage, editing: Bool) {
    host.push(page)
    guard editing else { return }
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(1.5))
      self?.host.topController?.setEditing(true, animated: true)
    }
  }
#endif

  /// Full-screen tools get their own stack: some push routes (Player cases opens the real
  /// player routes), and a presented page is outside every other one.
  ///
  /// `inStack: false` is for pages that bring their own navigation container. Pulse's tvOS
  /// `ConsoleView` nests a `NavigationView` and injects its view models inside it; under an
  /// outer stack its links push onto ours, outside that injection, and `ConsoleFiltersView`
  /// traps on the missing `ConsoleFiltersViewModel`.
  private func present(_ view: some View, inStack: Bool = true) {
    host.present(host_(inStack ? AnyView(NavigationStack { view }) : AnyView(view)))
  }
  
  /// Pushed into the settings split. The left column is the chart and the
  /// budget bar. The right column starts with iCloud, then one row per colour.
  private func presentStorage() {
    guard !storageOpening else { return }
    storageOpening = true
    Task { @MainActor in
      await self.storageModel.refresh(appContext: AppContext.shared)
      self.storageOpening = false
      self.storageCharts = [:]
      self.storagePreviewControllers = [:]
      self.host.push(self.storagePage())
    }
  }

  private func storagePage() -> TSKPage {
    TSKPage(
      title: "Storage & Data".localized,
      focusedPreview: { [unowned self] key, _ in
        self.storagePreview(page: "root", key: key)
      },
      idlePreview: { [unowned self] in
        self.storagePreview(page: "root", key: nil)
      },
      sections: { [unowned self] in
        self.storageSections()
      }
    )
  }

  /// `key` nil is the whole chart. A slice id isolates that piece. Nothing is
  /// written under the chart; the bar under it is part of the chart view.
  private func storagePreview(page: String, key: String?) -> UIViewController {
    let highlight = (key == nil || key == "all") ? nil : key
    let chart = storageCharts[page] ?? StorageChartController()
    storageCharts[page] = chart
    let slices = storageChartSlices()
    chart.model.apply(
      slices: slices,
      highlightedID: highlight,
      capacity: storageCapacity(highlight: highlight, slices: slices)
    )
    if let controller = storagePreviewControllers[page] {
      controller.perform(NSSelectorFromString("setAttributedDescriptionText:"), with: nil)
      return controller
    }
    let controller = TSKPreview.make(contentView: chart.view, description: nil) ?? UIViewController()
    storagePreviewControllers[page] = controller
    return controller
  }

  private func storageChartSlices() -> [StorageChartSlice] {
    let model = storageModel
    var rows: [(String, Int64)] = [
      ("artwork", Int64(model.artworkDiskBytes)),
      ("catalog", model.catalogBytes),
      ("metadata", model.metadataBytes),
      ("log", model.log.totalBytes),
      ("other", Int64(model.urlCacheDiskBytes) + model.apiResponseBytes + model.hlsTempBytes),
    ]
    if FeatureFlags.downloadsEnabled {
      rows.append(("downloads", model.downloadsBytes))
    }
    return rows.map { id, bytes in
      StorageChartSlice(
        id: id,
        title: Self.storageSliceTitle(id),
        color: Self.storageSliceColor(id),
        bytes: bytes
      )
    }
  }

  /// Pictures and the network log have a real cap. Everything else is bounded
  /// by the disk, which is what the bar shows so a full cache is obvious
  /// against the free space.
  private func storageCapacity(highlight: String?, slices: [StorageChartSlice]) -> StorageCapacity {
    let free = storageModel.freeBytes
    switch highlight {
    case "artwork":
      return StorageCapacity(
        used: Int64(storageModel.artworkDiskBytes),
        limit: Int64(Artwork.diskByteLimit),
        free: free,
        capped: true
      )
    case "log":
      return StorageCapacity(
        used: storageModel.log.totalBytes,
        limit: Int64(NetworkDiagnostics.storeByteLimit),
        free: free,
        capped: true
      )
    default:
      let used = slices.reduce(Int64(0)) { $0 + max(0, $1.bytes) }
      let volume = storageModel.volumeBytes
      let ceiling = volume > 0 ? volume : used + max(free, 0)
      return StorageCapacity(used: used, limit: max(ceiling, 1), free: free, capped: false)
    }
  }

  private static func storageSliceTitle(_ id: String) -> String {
    switch id {
    case "artwork": "Pictures".localized
    case "catalog": "Catalog".localized
    case "metadata": "Metadata".localized
    case "log": "Network log".localized
    case "downloads": "Downloads".localized
    default: "Other".localized
    }
  }

  /// The row's colour, so the list and the chart use the same piece.
  private static func storageSliceMark(_ id: String) -> String {
    switch id {
    case "artwork": "🔵"
    case "catalog": "🟢"
    case "metadata": "🟠"
    case "log": "🟣"
    case "downloads": "🔷"
    default: "⚪️"
    }
  }

  private static func storageSliceColor(_ id: String) -> Color {
    switch id {
    case "artwork": .blue
    case "catalog": .green
    case "metadata": .orange
    case "log": .purple
    case "downloads": .teal
    default: .gray
    }
  }

  private func storageSections() -> [TSKSection] {
    let slices = storageChartSlices()
    let caches = slices.map { slice in
      TSKRow(
        title: "\(Self.storageSliceMark(slice.id))  \(slice.title)",
        kind: .action(pushes: true) { [unowned self] in
          self.host.push(self.storageDetailPage(id: slice.id))
        },
        previewKey: slice.id,
        trailingValue: StorageByteFormat.string(slice.bytes)
      )
    }
    return [
      TSKSection(rows: [
        TSKRow(
          title: "iCloud".localized,
          kind: .choice(
            key: "libraryPlace",
            values: [LibraryPlace.device as NSString, LibraryPlace.iCloud as NSString],
            label: { value in
              let raw = value as? String
              return raw == LibraryPlace.iCloud ? "iCloud" : "On this device".localized
            }
          )
        ),
      ]),
      TSKSection(rows: caches),
    ]
  }

  private func storageDetailPage(id: String) -> TSKPage {
    TSKPage(
      title: Self.storageSliceTitle(id),
      focusedPreview: { [unowned self] _, _ in self.storagePreview(page: id, key: id) },
      idlePreview: { [unowned self] in self.storagePreview(page: id, key: id) },
      sections: { [unowned self] in self.storageDetailSections(id) }
    )
  }

  private func storageDetailSections(_ id: String) -> [TSKSection] {
    let model = storageModel
    let localOnly = "This only affects local caches — nothing on your account changes.".localized
    switch id {
    case "artwork":
      var rows = model.artworkGroups.map { group in
        storageInfo(Self.artworkGroupTitle(group.id), Self.countAndSize(group.count, group.bytes))
      }
      let classified = model.artworkGroups.reduce(Int64(0)) { $0 + $1.bytes }
      let rest = Int64(model.artworkDiskBytes) - classified
      if rest > 64 * 1024 {
        rows.append(storageInfo("Also on disk", StorageByteFormat.string(rest)))
      }
      rows.append(storageInfo(
        "Memory",
        "\(StorageByteFormat.string(Int64(model.artworkMemoryBytes))) · \("Limit".localized) \(StorageByteFormat.string(Int64(Artwork.memoryByteLimit)))"
      ))
      rows.append(storageClear(
        "Clear pictures",
        enabled: model.artworkDiskBytes > 0 || model.artworkMemoryBytes > 0,
        confirm: "Clear pictures?",
        message: localOnly
      ) { [weak self] in
        self?.storageModel.clearArtworkCache()
      })
      return [TSKSection(rows: rows)]
    case "catalog":
      return [TSKSection(rows: [
        storageInfo("Catalog rows", Self.countAndSize(model.rowCount, model.rowSnapshotBytes)),
        storageInfo("Title records", Self.countAndSize(model.recordCount, model.recordBytes)),
        storageClear("Clear catalog cache", enabled: model.catalogBytes > 0,
                     confirm: "Clear catalog cache?", message: localOnly) { [weak self] in
          self?.storageModel.clearRowSnapshots()
        },
      ])]
    case "metadata":
      var rows = model.metadataGroups.map { group in
        storageInfo(Self.metadataGroupTitle(group.id), Self.countAndSize(group.count, group.bytes))
      }
      if rows.isEmpty, model.metadataBytes > 0 {
        rows.append(storageInfo("Also on disk", StorageByteFormat.string(model.metadataBytes)))
      }
      rows.append(storageClear("Clear metadata cache", enabled: model.metadataBytes > 0,
                               confirm: "Clear metadata cache?", message: localOnly) { [weak self] in
        await self?.storageModel.clearMetadata()
      })
      return [TSKSection(rows: rows)]
    case "log":
      return [TSKSection(rows: [
        storageInfo("Logs", "\(model.log.messageCount) · \(StorageByteFormat.string(model.log.logsBytes))"),
        storageInfo("Blobs", StorageByteFormat.string(model.log.blobsBytes)),
        storageInfo("Requests", "\(model.log.requestCount)"),
        TSKRow(title: "Open network log".localized,
               kind: .action(pushes: true) { [unowned self] in self.presentPulseConsole() }),
        storageClear("Clear network log", enabled: model.log.totalBytes > 0,
                     confirm: "Clear network log?", message: localOnly) { [weak self] in
          self?.storageModel.clearNetworkLog()
        },
      ])]
    case "downloads":
      return [TSKSection(rows: [
        storageInfo("Downloaded files", "\(model.downloadsCount)"),
        storageInfo("Downloads size", StorageByteFormat.string(model.downloadsBytes)),
      ])]
    default:
      var rows = [
        storageInfo(
          "URL cache, disk",
          "\(StorageByteFormat.string(Int64(model.urlCacheDiskBytes))) · \("Limit".localized) \(StorageByteFormat.string(Int64(URLCache.shared.diskCapacity)))"
        ),
        storageInfo(
          "URL cache, memory",
          "\(StorageByteFormat.string(Int64(model.urlCacheMemoryBytes))) · \("Limit".localized) \(StorageByteFormat.string(Int64(URLCache.shared.memoryCapacity)))"
        ),
        storageInfo("API responses", StorageByteFormat.string(model.apiResponseBytes)),
        storageClear("Clear URL cache", enabled: model.urlCacheDiskBytes > 0 || model.urlCacheMemoryBytes > 0,
                     confirm: "Clear URL cache?", message: localOnly) { [weak self] in
          self?.storageModel.clearURLCache()
        },
        storageClear("Clear API responses", enabled: model.apiResponseBytes > 0,
                     confirm: "Clear API responses?", message: localOnly) { [weak self] in
          self?.storageModel.clearAPIResponses()
        },
        storageInfo("Recent searches", "\(model.searchRecents)"),
        storageClear("Clear search recents", enabled: model.searchRecents > 0,
                     confirm: "Clear search recents?", message: "Recent searches on this device are removed.".localized) { [weak self] in
          self?.storageModel.clearSearchRecents()
        },
      ]
      if model.hlsTempBytes > 0 {
        rows.append(storageInfo("HLS temp files", StorageByteFormat.string(model.hlsTempBytes)))
        rows.append(storageClear("Clear HLS temp files", enabled: true,
                                 confirm: "Clear HLS temp files?", message: localOnly) { [weak self] in
          self?.storageModel.clearHLSTemp()
        })
      }
      return [TSKSection(rows: rows)]
    }
  }

  private static func countAndSize(_ count: Int, _ bytes: Int64) -> String {
    let size = StorageByteFormat.string(bytes)
    if count > 0, bytes > 0 { return "\(count) · \(size)" }
    if count > 0 { return "\(count)" }
    return size
  }

  private static func artworkGroupTitle(_ id: String) -> String {
    switch id {
    case "logos": "Logos"
    case "posters": "Posters"
    case "backdrops": "Backdrops"
    case "stills": "Stills"
    case "people": "Cast photos"
    default: "Other pictures"
    }
  }

  private static func metadataGroupTitle(_ id: String) -> String {
    switch id {
    case "tmdb_find": "TMDB matches"
    case "tmdb_details": "TMDB titles"
    case "tmdb_season": "TMDB seasons"
    case "tmdb_person": "TMDB people"
    case "kinopoisk_details": "Kinopoisk titles"
    case "kinopoisk_staff": "Kinopoisk cast"
    case "kinopoisk_awards": "Kinopoisk awards"
    case "kinopoisk_images": "Kinopoisk images"
    case "kinopoisk_facts": "Kinopoisk facts"
    case "kinopoiskProxy_reviews": "Kinopoisk reviews"
    case "kinopoiskProxy_staff": "Proxy cast"
    case "kinopoiskProxy": "Kinopoisk proxy"
    default: "Other metadata"
    }
  }

  private func storageInfo(_ title: String, _ value: String) -> TSKRow {
    TSKRow(title: title.localized, kind: .info(value: value), previewKey: "all")
  }

  private func storageClear(
    _ title: String,
    enabled: Bool,
    confirm: String,
    message: String,
    work: @escaping () async -> Void
  ) -> TSKRow {
    TSKRow(
      title: title.localized,
      kind: .action(pushes: false) { [weak self] in
        self?.confirmStorageClear(title: confirm.localized, message: message, work: work)
      },
      isEnabled: enabled
    )
  }

  private func confirmStorageClear(title: String, message: String, work: @escaping () async -> Void) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "Clear".localized, style: .destructive) { [weak self] _ in
      guard let self else { return }
      Task { @MainActor in
        await work()
        await self.storageModel.refresh(appContext: AppContext.shared)
        let slices = self.storageChartSlices()
        for chart in self.storageCharts.values {
          chart.model.apply(
            slices: slices,
            highlightedID: chart.model.highlightedID,
            capacity: self.storageCapacity(highlight: chart.model.highlightedID, slices: slices)
          )
        }
        self.host.reloadPages()
      }
    })
    alert.addAction(UIAlertAction(title: "Cancel".localized, style: .cancel))
    host.presentPopup(alert)
  }

  /// kino.pub's API hosts as the system's choice list: the checked one is in use, each
  /// row says what that host did last, the description carries the fallback rule.
  private func apiHostRow() -> TSKRow {
    let snapshot = AppContext.apiHosts.snapshot()
    let outcomes = snapshot.outcomes
    let labels = Dictionary(uniqueKeysWithValues: snapshot.hosts.map { ($0.id, $0.label) })
    // Кинопаб's status page (kinopub.online) first: when every host says 502, it says why.
    let status = KinopubStatusMonitor.shared.current
    Task.detached(priority: .utility) { await KinopubStatusMonitor.shared.refresh() }
    let statusLine = String(localized: "Kinopub status") + ": " + KinopubOutageText.summary(status)
      + (KinopubOutageText.lastOutage(status).map { "\n" + $0 } ?? "")
    return TSKRow(title: "API server".localized,
                  description: statusLine + "\n\n" + APIHostStatusText.footer(snapshot),
                  kind: .choice(key: "apiHost",
                                values: snapshot.hosts.map { $0.id as NSString },
                                label: { value in
                                  guard let id = value as? String, let label = labels[id] else { return nil }
                                  return "\(label) · \(APIHostStatusText.outcome(outcomes[id]))"
                                }))
  }

  /// Pulse's ConsoleView sets up its own environment internally, and wrapping it
  /// in our custom hosting closure prevents that initialization.
  private func presentPulseConsole() {
    let consoleView = NetworkConsoleView()
    // Create a plain UIHostingController without custom environment injection
    let controller = UIHostingController(rootView: consoleView)
    host.present(controller)
  }

  private func presentWorkerAdminTokenEntry() {
    let entry = WorkerAdminTextEntryViewController(
      initialText: WorkerImageAdminTokenStore.token ?? "",
      onCommit: { [unowned self] text in
        let filtered = WorkerAdminTokenSanitizer.filter(text)
        WorkerImageAdminTokenStore.token = filtered.isEmpty ? nil : filtered
        self.host.reloadPages()
      }
    )
    host.presentPopup(entry)
  }

  private func scopeLabel(_ scope: TrackMemoryScope) -> String {
    scope.displayLabel
  }

  private func trackTitle(_ section: TrackPreferenceDigest.Section) -> String {
    guard let titleID = section.titleID else { return "Anime".localized }
    return AppContext.shared.localProgressStore.snapshot(for: titleID)?.localizedTitle ?? "#\(titleID)"
  }

  private static func flagKey(_ flag: FeatureFlag) -> String { "flag_\(flag.rawValue)" }

  // MARK: - Bindings

  private func bindValues() {
    let store = host.store
    let defaults = UserDefaults.standard

    store.bind("language",
               get: { (defaults.string(forKey: "selectedLanguage")
                       ?? Locale.current.language.languageCode?.identifier ?? "en") as NSString },
               set: { [unowned self] value in
                 guard let code = value as? String else { return }
                 defaults.set(code, forKey: "selectedLanguage")
                 self.onLanguageChange(code)
               })
    store.bind("apiHost",
               get: { AppContext.apiHosts.current.id as NSString },
               set: { value in
                 guard let id = value as? String,
                       let host = AppContext.apiHosts.hosts.first(where: { $0.id == id }) else { return }
                 AppContext.apiHosts.select(host)
               })
    store.bindBool("sensitiveContentEnabled",
                   get: { SensitiveTopicsPreferences.isEnabled },
                   set: { defaults.set($0, forKey: DetailsEnrichmentItem.sensitiveContent.enabledKey) })
    store.bindBool("whereToWatchEnabled",
                   get: { WhereToWatchPreferences.isEnabled },
                   set: { defaults.set($0, forKey: DetailsEnrichmentItem.whereToWatch.enabledKey) })
    store.bind("whereToWatchCountry",
               get: { WhereToWatchPreferences.country as NSString },
               set: { [unowned self] value in
                 guard let code = value as? String else { return }
                 WhereToWatchPreferences.country = code
                 self.host.reloadPages()
               })
    store.bind("coverLanguage",
               get: { CoverArtworkPreferences.language.rawValue as NSString },
               set: { value in
                 guard let raw = value as? String,
                       let language = CoverArtworkLanguage(rawValue: raw) else { return }
                 CoverArtworkPreferences.set(language)
               })
    store.bind(TVNavigationStyle.storageKey,
               get: { TVNavigationStyle.current.rawValue as NSString },
               set: { value in
                 guard let raw = value as? String, TVNavigationStyle(rawValue: raw) != nil else { return }
                 defaults.set(raw, forKey: TVNavigationStyle.storageKey)
               })
    store.bind("appearancePreference",
               get: { AppearancePreference.current.rawValue as NSString },
               set: { value in
                 guard let raw = value as? String,
                       AppearancePreference(rawValue: raw) != nil else { return }
                 defaults.set(raw, forKey: AppearancePreference.storageKey)
               })
    store.bind("cardRatingPlacement",
               get: { MediaCardDisplayPreferences.ratingPlacement.rawValue as NSString },
               set: { defaults.set($0 as? String, forKey: MediaCardDisplayPreferences.ratingPlacementKey) })
    store.bind("cardRatingVisibility",
               get: { MediaCardDisplayPreferences.ratingVisibility.rawValue as NSString },
               set: { defaults.set($0 as? String, forKey: MediaCardDisplayPreferences.ratingVisibilityKey) })
    store.bind("cardRatingSource",
               get: { MediaCardDisplayPreferences.ratingSource.rawValue as NSString },
               set: { defaults.set($0 as? String, forKey: MediaCardDisplayPreferences.ratingSourceKey) })
    store.bindBool("cardShowVoteCount",
                   get: { MediaCardDisplayPreferences.showVoteCount },
                   set: { defaults.set($0, forKey: MediaCardDisplayPreferences.showVoteCountKey) })
    store.bindBool("cardShowIMDbRating",
                   get: { MediaCardDisplayPreferences.showIMDbRating },
                   set: { defaults.set($0, forKey: MediaCardDisplayPreferences.showIMDbRatingKey) })
    store.bindBool("cardShowKinopoiskRating",
                   get: { MediaCardDisplayPreferences.showKinopoiskRating },
                   set: { defaults.set($0, forKey: MediaCardDisplayPreferences.showKinopoiskRatingKey) })
    store.bindBool("cardSortRatingsByVotes",
                   get: { MediaCardDisplayPreferences.sortRatingsByVotes },
                   set: { defaults.set($0, forKey: MediaCardDisplayPreferences.sortRatingsByVotesKey) })
    store.bindBool("cardFadedRatingIcons",
                   get: { MediaCardDisplayPreferences.fadedRatingIcons },
                   set: { defaults.set($0, forKey: MediaCardDisplayPreferences.fadedRatingIconsKey) })
    store.bind("streamQuality",
               get: { (defaults.string(forKey: StreamQuality.userDefaultsKey) ?? StreamQuality.auto.rawValue) as NSString },
               set: { defaults.set($0 as? String, forKey: StreamQuality.userDefaultsKey) })
    store.bind("skipDelay",
               get: { NSNumber(value: Int(SkipChipPreferences.delaySeconds)) },
               set: { defaults.set(($0 as? NSNumber)?.intValue, forKey: SkipChipPreferences.delayKey) })
    store.bind("skipStyle",
               get: { SkipChipPreferences.style.rawValue as NSString },
               set: { defaults.set($0 as? String, forKey: SkipChipPreferences.styleKey) })
    store.bind("skipCancel",
               get: { SkipChipPreferences.cancel.rawValue as NSString },
               set: { defaults.set($0 as? String, forKey: SkipChipPreferences.cancelKey) })
    store.bind("minimumDubKind",
               get: { NSNumber(value: defaults.object(forKey: PlaybackLanguagePreferences.minimumDubKindKey) as? Int
                                 ?? PlaybackLanguagePreferences.noDubFloor) },
               set: { defaults.set(($0 as? NSNumber)?.intValue, forKey: PlaybackLanguagePreferences.minimumDubKindKey) })
    store.bindBool("animeOriginalAudio",
                   get: { defaults.bool(forKey: PlaybackLanguagePreferences.animeOriginalAudioKey) },
                   set: { defaults.set($0, forKey: PlaybackLanguagePreferences.animeOriginalAudioKey) })
    store.bindBool("autoPlayNextEpisode",
                   get: { PlaybackPreferences.autoPlayNextEpisode },
                   set: { defaults.set($0, forKey: PlaybackPreferences.autoPlayNextEpisodeKey) })
    store.bindBool("autoPlayNextSeason",
                   get: { PlaybackPreferences.autoPlayNextSeason },
                   set: { defaults.set($0, forKey: PlaybackPreferences.autoPlayNextSeasonKey) })
    store.bind("continueWatchingWeeks",
               get: { NSNumber(value: ContinueWatchingPreferences.weeks) },
               set: { value in
                 guard let weeks = (value as? NSNumber)?.intValue else { return }
                 ContinueWatchingPreferences.setWeeks(weeks)
               })
    store.bindBool("continueWatchingBookmarks",
                   get: { ContinueWatchingPreferences.includesBookmarks },
                   set: { ContinueWatchingPreferences.setIncludesBookmarks($0) })
    store.bindBool("iCloudSync",
                   get: { SettingsCloudSync.shared.isEnabled },
                   set: { [unowned self] in
                     SettingsCloudSync.shared.setEnabled($0)
                     self.host.reloadPages()
                   })
    store.bind("subtitleMode",
               get: { PlaybackLanguagePreferences.subtitleMode.rawValue as NSString },
               set: { value in
                 guard let raw = value as? String, let mode = SubtitleMode(rawValue: raw) else { return }
                 PlaybackLanguagePreferences.setSubtitleMode(mode)
               })
    store.bindBool("subtitlesNonCC", get: { SubtitlePreferences.preferNonCCSubtitles },
                   set: { defaults.set($0, forKey: SubtitlePreferences.preferNonCCKey) })
    store.bindBool("subtitlesDual", get: { SubtitlePreferences.dualSubtitlesEnabled },
                   set: { defaults.set($0, forKey: SubtitlePreferences.dualSubtitlesKey) })
    store.bind("subtitlesSecondLanguage",
               get: { SubtitlePreferences.secondSubtitleLanguage as NSString },
               set: { defaults.set($0 as? String, forKey: SubtitlePreferences.secondSubtitleLanguageKey) })
    store.bindBool("streamToPulse", get: { defaults.bool(forKey: DiagnosticsSettings.remoteLoggingKey) },
                   set: { isOn in
                     defaults.set(isOn, forKey: DiagnosticsSettings.remoteLoggingKey)
                     NetworkDiagnostics.setRemoteLoggingEnabled(isOn)
                   })
    store.bindBool("activityOverlay", get: { defaults.bool(forKey: DiagnosticsSettings.activityOverlayKey) },
                   set: { defaults.set($0, forKey: DiagnosticsSettings.activityOverlayKey) })
    store.bindBool("focusOverlay", get: { defaults.bool(forKey: DiagnosticsSettings.focusOverlayKey) },
                   set: { defaults.set($0, forKey: DiagnosticsSettings.focusOverlayKey) })

    bindDevice("device4K", \.support4k)
    bindDevice("deviceHEVC", \.supportHevc)
    bindDevice("deviceHDR", \.supportHdr)
    bindDevice("deviceMixedPlaylist", \.mixedPlaylist)
    bindDeviceChoice("deviceStreamType", \.streamingType)
    bindDeviceChoice("deviceServerLocation", \.serverLocation)

    store.bindBool("kinopoiskKeyEnabled",
                   get: { IntegrationKeyProvider.kinopoisk.isEnabled },
                   set: { [unowned self] isOn in
                     IntegrationKeyProvider.kinopoisk.isEnabled = isOn
                     self.host.reloadPages()
                   })
    for integration in [Integration.openSubtitles, .subDL, .subSource] {
      guard let provider = integration.keyProvider else { continue }
      store.bindBool("\(integration.rawValue)KeyEnabled",
                     get: { provider.isEnabled },
                     set: { [unowned self] isOn in
                       provider.isEnabled = isOn
                       self.host.reloadPages()
                     })
    }
    store.bindBool("omdbKeyEnabled",
                   get: { IntegrationKeyProvider.omdb.isEnabled },
                   set: { [unowned self] isOn in
                     IntegrationKeyProvider.omdb.isEnabled = isOn
                     self.host.reloadPages()
                   })
    store.bindBool("wikidataData",
                   get: { WikidataMetadataAccess.isEnabled },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: WikidataMetadataAccess.enabledDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("skipDBData",
                   get: { SkipTimesMetadataAccess.isEnabled(SkipTimesMetadataAccess.skipDBDefaultsKey) },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: SkipTimesMetadataAccess.skipDBDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("theIntroDBData",
                   get: { SkipTimesMetadataAccess.isEnabled(SkipTimesMetadataAccess.theIntroDBDefaultsKey) },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: SkipTimesMetadataAccess.theIntroDBDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("introDBData",
                   get: { SkipTimesMetadataAccess.isEnabled(SkipTimesMetadataAccess.introDBAppDefaultsKey) },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: SkipTimesMetadataAccess.introDBAppDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("aniSkipData",
                   get: { SkipTimesMetadataAccess.isEnabled(SkipTimesMetadataAccess.aniSkipDefaultsKey) },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: SkipTimesMetadataAccess.aniSkipDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("animeSkipData",
                   get: { SkipTimesMetadataAccess.isEnabled(SkipTimesMetadataAccess.animeSkipDefaultsKey) },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: SkipTimesMetadataAccess.animeSkipDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("aniLibriaData",
                   get: { SkipTimesMetadataAccess.isEnabled(SkipTimesMetadataAccess.aniLibriaDefaultsKey) },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: SkipTimesMetadataAccess.aniLibriaDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("myShowsData",
                   get: { MyShowsMetadataAccess.isEnabled },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: MyShowsMetadataAccess.enabledDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("mustData",
                   get: { MustMetadataAccess.isEnabled },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: MustMetadataAccess.enabledDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("soap4meData",
                   get: { Soap4meMetadataAccess.isEnabled },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: Soap4meMetadataAccess.enabledDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("okkoData",
                   get: { OkkoMetadataAccess.isEnabled },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: OkkoMetadataAccess.enabledDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("iviData",
                   get: { IviMetadataAccess.isEnabled },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: IviMetadataAccess.enabledDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("tvmazeData",
                   get: { TVmazeMetadataAccess.isEnabled },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: TVmazeMetadataAccess.enabledDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("myAnimeListData",
                   get: { MyAnimeListMetadataAccess.isEnabled },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: MyAnimeListMetadataAccess.enabledDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("doubanData",
                   get: { DoubanMetadataAccess.isEnabled },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: DoubanMetadataAccess.enabledDefaultsKey)
                     self.host.reloadPages()
                   })
    store.bindBool("traktData",
                   get: { TraktMetadataAccess.isEnabled },
                   set: { [unowned self] isOn in
                     UserDefaults.standard.set(isOn, forKey: TraktMetadataAccess.enabledDefaultsKey)
                     self.host.reloadPages()
                   })
    // On is the default path; off asks TMDB directly with the viewer's own key.
    store.bindBool("tmdbProxy",
                   get: { !(IntegrationKeyProvider.tmdb.isConnected && IntegrationKeyProvider.tmdb.isEnabled) },
                   set: { [unowned self] isOn in
                     IntegrationKeyProvider.tmdb.isEnabled = !isOn
                     self.host.reloadPages()
                   })
    for flag in FeatureFlag.allCases {
      store.bindBool(Self.flagKey(flag), get: { flag.storedValue }, set: { flag.set($0) })
    }

    // Banner Lab bindings
    store.bind("bannerFocusState",
               get: { [unowned self] in self.bannerFocusState.rawValue as NSString },
               set: { [unowned self] value in
                 guard let raw = value as? String, let state = BannerLabFocusState(rawValue: raw) else { return }
                 self.bannerFocusState = state
               })
    store.bind("bannerPreset",
               get: { [unowned self] in self.bannerPreset.rawValue as NSString },
               set: { [unowned self] value in
                 guard let raw = value as? String, let preset = BannerLabPreset(rawValue: raw) else { return }
                 self.applyBannerPreset(preset)
               })
    store.bind("bannerSampleID",
               get: { [unowned self] in NSNumber(value: self.bannerSampleID) },
               set: { [unowned self] value in
                 guard let id = (value as? NSNumber)?.intValue else { return }
                 self.bannerSampleID = id
               })
    store.bind("bannerLogoPlacement",
               get: { [unowned self] in self.bannerLogoPlacement.rawValue as NSString },
               set: { [unowned self] value in
                 guard let raw = value as? String, let placement = TVPageBannerLogoPlacement(rawValue: raw) else { return }
                 self.bannerLogoPlacement = placement
               })
    store.bind("bannerAlignment",
               get: { [unowned self] in self.bannerAlignment.rawValue as NSString },
               set: { [unowned self] value in
                 guard let raw = value as? String, let alignment = TVPageBannerContentAlignment(rawValue: raw) else { return }
                 self.bannerAlignment = alignment
               })
    store.bindBool("bannerShowsPoster",
                   get: { [unowned self] in self.bannerShowsPoster },
                   set: { [unowned self] in self.bannerShowsPoster = $0 })
    store.bind("bannerScrim",
               get: { [unowned self] in self.bannerScrimChoice.rawValue as NSString },
               set: { [unowned self] value in
                 guard let raw = value as? String, let scrim = BannerLabScrim(rawValue: raw) else { return }
                 self.bannerScrimChoice = scrim
               })
    store.bind("bannerBlend",
               get: { [unowned self] in self.bannerBlend.rawValue as NSString },
               set: { [unowned self] value in
                 guard let raw = value as? String, let blend = TVPageBannerBlend(rawValue: raw) else { return }
                 self.bannerBlend = blend
               })
    store.bindBool("bannerVibranceEnabled",
                   get: { [unowned self] in self.bannerVibranceEnabled },
                   set: { [unowned self] in self.bannerVibranceEnabled = $0 })
    store.bind("bannerVibrance",
               get: { [unowned self] in NSNumber(value: self.bannerVibrance) },
               set: { [unowned self] value in
                 guard let v = (value as? NSNumber)?.doubleValue else { return }
                 self.bannerVibrance = v
               })
    store.bindBool("bannerShowsVotes",
                   get: { [unowned self] in self.bannerShowsVotes },
                   set: { [unowned self] in self.bannerShowsVotes = $0 })
    store.bind("bannerRatingLimit",
               get: { [unowned self] in NSNumber(value: self.bannerRatingLimit) },
               set: { [unowned self] value in
                 guard let limit = (value as? NSNumber)?.intValue else { return }
                 self.bannerRatingLimit = limit
               })
    store.bindBool("bannerFilterNoise",
                   get: { [unowned self] in self.bannerFilterNoise },
                   set: { [unowned self] in self.bannerFilterNoise = $0 })
    store.bindBool("bannerFilterDominant",
                   get: { [unowned self] in self.bannerFilterDominant },
                   set: { [unowned self] in self.bannerFilterDominant = $0 })
    store.bindBool("bannerShowsAggregate",
                   get: { [unowned self] in self.bannerShowsAggregate },
                   set: { [unowned self] in self.bannerShowsAggregate = $0 })
    store.bindBool("bannerAggregateOnly",
                   get: { [unowned self] in self.bannerAggregateOnly },
                   set: { [unowned self] in self.bannerAggregateOnly = $0 })
    store.bindBool("bannerDedupAggregate",
                   get: { [unowned self] in self.bannerDedupAggregate },
                   set: { [unowned self] in self.bannerDedupAggregate = $0 })

    // Rows that depend on another row's value, and the experiments page's pending-quit row.
    store.bind("libraryPlace",
               get: { LibraryPlace.raw as NSString },
               set: { value in
                 let raw = (value as? String) == LibraryPlace.iCloud ? LibraryPlace.iCloud : LibraryPlace.device
                 UserDefaults.standard.set(raw, forKey: LibraryPlace.defaultsKey)
               })

    store.didWrite = { [unowned self] key in
      if ["subtitlesEnglish", "subtitlesDual", "autoPlayNextEpisode", "libraryPlace", "iCloudSync"].contains(key)
          || key.hasPrefix("flag_") {
        self.host.reloadPages()
      } else if key.hasPrefix("banner") {
        self.updateBannerState()
      }
    }
    watchCloudSyncStatus()
  }

  /// The iCloud row's description is read when the page is built; a sync that finishes
  /// (or a full store reported) later must rebuild it.
  private func watchCloudSyncStatus() {
    withObservationTracking {
      _ = SettingsCloudSync.shared.statusText
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self else { return }
        self.host.reloadPages()
        self.watchCloudSyncStatus()
      }
    }
  }

  /// There is no Save button on a remote: a change is sent as it is made.
  private func bindDevice(_ key: String, _ keyPath: WritableKeyPath<DeviceSettings, Bool>) {
    host.store.bindBool(key, get: { [unowned self] in self.device.settings[keyPath: keyPath] },
                        set: { [unowned self] in
                          self.device.settings[keyPath: keyPath] = $0
                          self.saveDevice()
                        })
  }

  private func bindDeviceChoice(_ key: String, _ keyPath: WritableKeyPath<DeviceSettings, Int>) {
    host.store.bind(key, get: { [unowned self] in NSNumber(value: self.device.settings[keyPath: keyPath]) },
                    set: { [unowned self] value in
                      guard let id = (value as? NSNumber)?.intValue else { return }
                      // A server picked by hand is the viewer's, not `ServerLocationAuto`'s.
                      if keyPath == \DeviceSettings.serverLocation { ServerLocationAuto.isOn = false }
                      self.device.settings[keyPath: keyPath] = id
                      self.saveDevice()
                    })
  }

  private func saveDevice() {
    Task {
      await device.save(deviceService: deviceService, errorHandler: errorHandler)
      host.reloadPages()
    }
  }
}

// MARK: - Catalogue

extension TVSettingsCatalog {
  /// The same categories, in the same order, as the Mac's and iPhone's Settings
  /// (`SettingsCategory`), less what tvOS has no use for (downloads, notifications).
  enum Category: String, CaseIterable {
    case account, videoAudio, dataSources, device, appearance, tabs, sync, server, advanced, experiments, developer, about

    var title: String {
      switch self {
      case .account: "Kinopub account".localized
      case .videoAudio: "Playback".localized
      case .dataSources: "Integrations".localized
      case .device: "Devices".localized
      case .appearance: "Appearance".localized
      case .tabs: "Settings_Tabs".localized
      case .sync: "Settings_Sync".localized
      case .server: "Network".localized
      case .advanced: "Advanced".localized
      case .experiments: "Feature flags".localized
      case .developer: "For developers".localized
      case .about: "About".localized
      }
    }

    var symbol: String {
      switch self {
      case .account: "person.crop.circle"
      case .videoAudio: "play.rectangle"
      case .dataSources: "puzzlepiece.extension"
      case .device: "appletv"
      case .appearance: "paintbrush"
      case .tabs: "square.grid.2x2"
      case .sync: "icloud"
      case .server: "network"
      case .advanced: "gearshape.2"
      case .experiments: "flask"
      case .developer: "hammer"
      case .about: "info.circle"
      }
    }

    var tip: String {
      switch self {
      case .account: "Settings_Tip_Account".localized
      case .videoAudio: "Settings_Tip_VideoAudio".localized
      case .dataSources: "Settings_Tip_Integrations".localized
      case .device: "Settings_Tip_Device".localized
      case .appearance: "Settings_Tip_Appearance".localized
      case .tabs: "Settings_Tip_Tabs".localized
      case .sync: "Settings_Tip_Sync".localized
      case .server: "Settings_Tip_Network".localized
      case .advanced: "Settings_Tip_Advanced".localized
      case .experiments: "Settings_Tip_Experiments".localized
      case .developer: "Settings_Tip_Developer".localized
      case .about: "Settings_Tip_About".localized
      }
    }

    var usesDeviceSettings: Bool { self == .server || self == .device }
  }

  /// Developer tools — full-screen, so presented over Settings rather than pushed into
  /// its list column. Listed in every build.
  enum Lab: String, CaseIterable {
    case playerCases, tvUIKitGallery, bannerLab, navFocusLab, libraryLab, typeStyles, streamSurvey

    var title: String {
      switch self {
      case .playerCases: "Player cases"
      case .tvUIKitGallery: "TVUIKit Gallery"
      case .bannerLab: "Home Banner Lab"
      case .navFocusLab: "Navigation / Focus Lab"
      case .libraryLab: "Library Sidebar Lab"
      case .typeStyles: "Type Styles"
      case .streamSurvey: "Stream survey".localized
      }
    }

    var description: String? {
      switch self {
      case .streamSurvey: return "Settings_Tip_Diagnostics".localized
      case .bannerLab: return "Интерактивная настройка баннера главной: логотип, выравнивание, постер, scrim, blend и каталожные ID."
      default: return "Settings_Tip_Developer".localized
      }
    }

    @MainActor @ViewBuilder
    var page: some View {
      switch self {
      case .playerCases: PlayerCasesView()
      case .tvUIKitGallery: TVUIKitComponentGalleryView()
      case .bannerLab: TVPageBannerLabView()
      case .navFocusLab: NavigationFocusLabView()
      case .libraryLab: LibrarySidebarLabView()
      case .typeStyles: SystemTypeStylesCatalogView()
      case .streamSurvey: StreamSurveyView()
      }
    }
  }
}

private extension UIFont {
  func withWeight(_ weight: UIFont.Weight) -> UIFont {
    UIFont.systemFont(ofSize: pointSize, weight: weight)
  }
}

// MARK: - SwiftUI entry

/// tvOS Settings when TVSettingKit is present. `TVProfileSettingsView` is the fallback.
struct TVSettingKitSettingsView: View {
  let model: ProfileModel
  let kinopoiskKeyProvider: IntegrationKeyProvider
  var onLogout: () -> Void
  var onLanguageChange: (String) -> Void

  @Environment(\.appContext) private var appContext
  @Environment(ErrorHandler.self) private var errorHandler
  // Forwarded to presented SwiftUI pages: UIKit-hosted pages do not inherit the environment.
  @Environment(NavigationState.self) private var navigationState
  @EnvironmentObject private var authState: AuthState
  @EnvironmentObject private var networkMonitor: NetworkMonitor

  @State private var catalog: TVSettingsCatalog?
  @State private var depth = 0
#if DEBUG
  @State private var didOpenDebugPage = false
#endif

  var body: some View {
    Group {
      if let catalog {
        TSKSplitView(host: catalog.host, root: catalog.rootPage)
      } else {
        Color.clear
      }
    }
    // The split lays out its own title and columns from the full screen, like the
    // Settings app; it reads UIKit's safe area itself.
    .ignoresSafeArea()
    .toolbar(depth > 0 ? .hidden : .automatic, for: .tabBar)
    // In the sidebar (`TVNavigationStyle.sidebar`) the system's `.sidebarAdaptable` takes
    // Menu before the settings stack pops, so a subpage opened the sidebar instead of
    // going back (simulator, tvOS 26.5 and 27.3, 2026-12-01). Pop it here while deeper
    // than the first level; at the first level `nil` leaves Menu to the sidebar.
    .onExitCommand(perform: depth > 0 && TVNavigationStyle.current == .sidebar
                   ? { catalog?.host.pop() } : nil)
    // Deep in Settings the tab bar is hidden, so leaving is Menu back to the top — unless
    // something else selects another tab. Coming back then reopened the page it was left
    // on with the tab bar already gone (Sasha, 2026-10-25: Experiments, after a Top Shelf
    // title). Leaving resets Settings to its first level, as Menu would have.
    .onChange(of: navigationState.selectedTab) { _, tab in
      if tab != .settings {
        catalog?.host.resetToRoot()
      }
    }
    .onAppear {
      if catalog == nil {
        let catalog = TVSettingsCatalog(
          model: model,
          kinopoiskKeyProvider: kinopoiskKeyProvider,
          deviceService: appContext.deviceService,
          errorHandler: errorHandler,
          onLogout: onLogout,
          onLanguageChange: onLanguageChange,
          isSignedIn: { [authState] in authState.phase == .signedIn },
          hosting: { [appContext, navigationState, errorHandler, authState, networkMonitor] view in
            UIHostingController(rootView: view
              .environment(\.appContext, appContext)
              .environment(navigationState)
              .environment(errorHandler)
              .environmentObject(authState)
              .environmentObject(networkMonitor))
          }
        )
        catalog.host.onDepthChange = { depth = $0 }
        self.catalog = catalog
      }
      if let raw = UserDefaults.standard.string(forKey: "PIRATICOpenSettingsCategoryOnce"),
         let category = TVSettingsCatalog.Category(rawValue: raw) {
        UserDefaults.standard.removeObject(forKey: "PIRATICOpenSettingsCategoryOnce")
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(150))
          self.catalog?.open(category)
        }
      }
    }
#if DEBUG
    // `-PIRATICSettingsPage <category>` opens a page and `-PIRATICSettingsLab <lab>` a
    // developer tool directly — the simulator's remote is too unreliable to walk there.
    .task {
      // Once per launch: `.task` runs again each time the tab comes back.
      guard !didOpenDebugPage else { return }
      didOpenDebugPage = true
      let defaults = UserDefaults.standard
      try? await Task.sleep(for: .seconds(1))
      if let raw = defaults.string(forKey: "PIRATICSettingsPage"),
         let category = TVSettingsCatalog.Category(rawValue: raw) {
        catalog?.open(category)
      }
      // `-PIRATICSettingsPopup history|licenses` opens About's popup.
      if let raw = defaults.string(forKey: "PIRATICSettingsPopup"),
         let popup = TVSettingsCatalog.AboutPopup(rawValue: raw) {
        catalog?.open(.about)
        try? await Task.sleep(for: .seconds(1))
        catalog?.presentPopup(popup)
      }
      if let raw = defaults.string(forKey: "PIRATICSettingsLanguages") {
        // `-PIRATICSettingsLanguagesSeed en,ru,uk` starts the list from a known state.
        if let seed = defaults.string(forKey: "PIRATICSettingsLanguagesSeed") {
          PlaybackLanguageList.set(raw == "audio" ? .audio : .subtitles,
                                   seed.split(separator: ",").map(String.init))
        }
        try? await Task.sleep(for: .seconds(1))
        catalog?.openLanguageListForDebugging(raw, editing: defaults.bool(forKey: "PIRATICSettingsEditing"))
      }
      if defaults.object(forKey: "PIRATICSettingsOrderedList") != nil {
        try? await Task.sleep(for: .seconds(1))
        catalog?.openOrderedListForDebugging(defaults.integer(forKey: "PIRATICSettingsOrderedList"),
                                             editing: defaults.bool(forKey: "PIRATICSettingsEditing"))
      }
      if let raw = defaults.string(forKey: "PIRATICSettingsLab"),
         let lab = TVSettingsCatalog.Lab(rawValue: raw) {
        try? await Task.sleep(for: .seconds(1))
        catalog?.presentForDebugging(lab)
      }
    }
#endif
  }
}
#endif
