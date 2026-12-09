//
//  DetailsEnrichmentPreferences.swift
//  Piratic
//
//  Settings › Details: master metadata fetch, per-item switches, spoilers.
//  Sources rows deep-link to Integrations; they are not a second integrations catalog.
//

import Foundation
import Observation
import PiraticMetadata
import PiraticUI

enum DetailsEnrichmentPreferences {
  static let metadataFetchingKey = "settings.details.metadataFetching"
  static let paneKey = "settings.details.enrichmentPane"

  // Read by `EpisodeSpoilers` (PiraticUI): episode names, synopses and stills.
  static let hideDescriptionsKey = EpisodeSpoilers.hideDescriptionsKey
  static let hideTitlesKey = EpisodeSpoilers.hideTitlesKey
  static let blurPreviewsKey = EpisodeSpoilers.blurPreviewsKey

  /// On by default — enrichment is the normal path.
  static var metadataFetchingEnabled: Bool {
    UserDefaults.standard.object(forKey: metadataFetchingKey) as? Bool ?? true
  }

  /// Settings › Details › Characters: an animated title's characters rail (on by default).
  static var isCharactersEnabled: Bool {
    UserDefaults.standard.object(forKey: DetailsEnrichmentItem.characters.enabledKey) as? Bool ?? true
  }

  static var hideDescriptions: Bool {
    UserDefaults.standard.object(forKey: hideDescriptionsKey) as? Bool ?? false
  }

  static var hideTitles: Bool {
    UserDefaults.standard.object(forKey: hideTitlesKey) as? Bool ?? false
  }

  static var blurPreviews: Bool {
    UserDefaults.standard.object(forKey: blurPreviewsKey) as? Bool ?? false
  }

  static func isItemEnabled(_ item: DetailsEnrichmentItem) -> Bool {
    UserDefaults.standard.object(forKey: item.enabledKey) as? Bool ?? true
  }

  enum Pane: String, CaseIterable, Identifiable {
    case items
    case sources

    var id: String { rawValue }

    var titleKey: String {
      switch self {
      case .items: return "Items"
      case .sources: return "Sources"
      }
    }
  }
}

/// One enrichment surface on the title page (image kind or info block).
enum DetailsEnrichmentItem: String, CaseIterable, Identifiable, Hashable {
  // Images
  case posters
  case thumbnails
  case covers
  case backdrops
  case logos
  // Info
  case skipTimings
  case ratings
  case reviews
  case whereToWatch
  case castAndTeam
  case characters
  case airDate
  case episodes
  case seasons
  case specials
  case photos
  case videos
  case studios
  case lists
  case awards
  case sensitiveContent
  case counters
  case releaseDate
  case trivia
  case boxOffice

  var id: String { rawValue }

  var enabledKey: String { "settings.details.item.\(rawValue).enabled" }

  enum Group {
    case images
    case info
  }

  var group: Group {
    switch self {
    case .posters, .thumbnails, .covers, .backdrops, .logos: return .images
    default: return .info
    }
  }

  var titleKey: String {
    switch self {
    case .posters: return "Posters"
    case .thumbnails: return "Thumbnails"
    case .covers: return "Covers"
    case .backdrops: return "Backdrops"
    case .logos: return "Logos"
    case .skipTimings: return "Skip timings"
    case .ratings: return "Ratings"
    case .reviews: return "Reviews"
    case .whereToWatch: return "MediaItem_WhereToWatch"
    case .castAndTeam: return "Cast & Team"
    case .characters: return "Characters"
    case .airDate: return "Air Date"
    case .episodes: return "Episodes"
    case .seasons: return "Seasons"
    case .specials: return "Specials"
    case .photos: return "Photos"
    case .videos: return "Videos"
    case .studios: return "Studios"
    case .lists: return "Lists"
    case .awards: return "Awards"
    case .sensitiveContent: return "MediaItem_SensitiveContent"
    case .counters: return "Counters"
    case .releaseDate: return "Release date"
    case .trivia: return "Trivia"
    case .boxOffice: return "Box office"
    }
  }

  var systemImage: String {
    switch self {
    case .posters: return "rectangle.portrait.fill"
    case .thumbnails: return "rectangle.fill"
    case .covers: return "book.closed.fill"
    case .backdrops: return "photo.fill"
    case .logos: return "textformat"
    case .skipTimings: return "forward.fill"
    case .ratings: return "star.fill"
    case .reviews: return "text.bubble.fill"
    case .whereToWatch: return "play.tv.fill"
    case .castAndTeam: return "person.3.fill"
    case .characters: return "theatermasks.fill"
    case .airDate: return "calendar"
    case .episodes: return "play.rectangle.fill"
    case .seasons: return "square.stack.3d.up.fill"
    case .specials: return "sparkles.tv.fill"
    case .photos: return "photo.on.rectangle.angled"
    case .videos: return "film.fill"
    case .studios: return "building.2.fill"
    case .lists: return "list.bullet.rectangle.fill"
    case .awards: return "trophy.fill"
    case .sensitiveContent: return "exclamationmark.bubble.fill"
    case .counters: return "number"
    case .releaseDate: return "calendar.badge.clock"
    case .trivia: return "lightbulb.fill"
    case .boxOffice: return "banknote.fill"
    }
  }

  /// Optional Integration to hint / open for deeper setup.
  var relatedIntegration: Integration? {
    switch self {
    case .posters, .thumbnails, .covers, .backdrops, .logos, .photos, .videos,
         .episodes, .seasons, .specials, .airDate, .releaseDate, .studios, .lists:
      return .tmdb
    case .characters:
      return .tvdb
    case .ratings, .reviews, .castAndTeam, .trivia, .boxOffice, .awards, .counters:
      return .kinopoisk
    case .skipTimings:
      return .skipDB
    case .whereToWatch, .sensitiveContent:
      return nil
    }
  }

  var footerKey: String {
    switch self {
    case .videos:
      return "Trailers, teasers, behind the scenes, featurettes."
    case .lists:
      return "Collections and categories from metadata sources."
    case .skipTimings:
      return "Intro, recap and credits markers used by Skip."
    case .whereToWatch:
      return "Settings_WhereToWatch_Footer"
    case .sensitiveContent:
      return "Settings_SensitiveTopics_Footer"
    default:
      return "Fetched for the title page when metadata is on."
    }
  }

  static var imageItems: [DetailsEnrichmentItem] {
    [.posters, .thumbnails, .covers, .backdrops, .logos]
  }

  /// Title-page order: playable rails, then Ratings → … → Skip (player).
  static var infoItems: [DetailsEnrichmentItem] {
    [
      .episodes, .seasons, .specials,
      .ratings, .reviews, .whereToWatch, .castAndTeam, .characters,
      .photos, .trivia, .lists, .videos,
      .studios, .awards, .sensitiveContent, .boxOffice, .counters,
      .airDate, .releaseDate, .skipTimings,
    ]
  }
}

/// Integrations listed under Details › Sources — detail-oriented hints into Integrations.
enum DetailsEnrichmentSource {
  static var rows: [Integration] {
    Integration.available.filter { integration in
      switch integration {
      case .kinopoisk, .tmdb, .omdb, .trakt, .douban, .myShows, .must, .yandex, .soap4me, .ivi, .okko, .tvmaze, .wikidata,
           .skipDB, .theIntroDB, .introDB, .aniSkip, .animeSkip, .aniLibria, .myAnimeList, .anilist,
           .rottenTomatoes, .metacritic, .letterboxd, .imdb, .tvdb, .tvoe, .fanart, .posterDB, .musicBrainz, .youTube:
        return true
      case .plex, .simkl, .shikimori, .openSubtitles, .subDL, .subSource:
        return false
      }
    }
  }
}

/// «Темы, которые меня волнуют» (Sasha, 2026-11-29: «сделать настройкой выбор какие
/// интересуют конкретно тебя… помечали бы их в начале и остальные скрывали»): Does the Dog
/// Die? topic ids. The sensitive-scenes card puts the ones a title has first, marked, and
/// folds the rest into «ещё N» — never hides that they are there.
enum SensitiveTopicsPreferences {
  static let watchedKey = "settings.details.sensitiveTopics.watched"

  static var isEnabled: Bool { DetailsEnrichmentPreferences.isItemEnabled(.sensitiveContent) }

  /// DTDD's group names («Animals», «Mental»…) in the viewer's language, for the picker.
  static func groupName(_ group: String) -> String {
    guard !group.isEmpty else { return "—" }
    guard Bundle.main.preferredLocalizations.first?.hasPrefix("ru") == true else { return group }
    let key = group.lowercased()
    let names: [(String, String)] = [
      ("animal", "Животные"), ("mental", "Психика"), ("death", "Смерть"), ("discrimination", "Дискриминация"),
      ("violence", "Насилие"), ("sex", "Секс"), ("medical", "Медицина"), ("health", "Здоровье"),
      ("child", "Дети"), ("bab", "Дети"), ("bodily", "Тело"), ("gore", "Кровь и увечья"), ("phobia", "Фобии"),
      ("sensory", "Ощущения"), ("disturbing", "Тяжёлые сцены"), ("relationship", "Отношения"),
      ("religio", "Религия"), ("substance", "Вещества"), ("drug", "Вещества"), ("spoiler", "Спойлеры"),
      ("other", "Другое"), ("misc", "Другое"),
    ]
    return names.first { key.contains($0.0) }?.1 ?? group
  }

  static var watched: Set<Int> {
    get { Set((UserDefaults.standard.array(forKey: watchedKey) as? [Int]) ?? []) }
    set { UserDefaults.standard.set(newValue.sorted(), forKey: watchedKey) }
  }
}

/// «Где смотреть»: which country's services, and which of them (Sasha, 2026-11-29: «по
/// умолчанию Россия, в настройках можно выбрать»; «сервисы с галочками … по умолчанию все
/// выбраны»). He watches through a VPN, so any country — or all of them — is a real choice.
enum WhereToWatchPreferences {
  static let countryKey = "settings.whereToWatch.country"
  /// The services the viewer unticked. Unticked, not ticked: a service that appears later is on.
  static let hiddenProvidersKey = "settings.whereToWatch.hiddenProviders"
  static let allCountries = "ALL"
  static let defaultCountry = "RU"

  static var isEnabled: Bool { DetailsEnrichmentPreferences.isItemEnabled(.whereToWatch) }

  /// Services our own player plays (soap4.me, through the worker): first on the block, their
  /// card leads to signing in here, not to their site (Sasha, 2026-11-29/30).
  static let inAppProviders: Set<String> = ["soap4me", "filmix"]

  /// The block's order (Sasha, 2026-11-30: «в начало такое надо … как и бесплатные»): what plays
  /// in Piratic, then free and with ads, then the rest as the worker ranked them, searches last.
  static func ordered(_ offers: [WatchOffer]) -> [WatchOffer] {
    func rank(_ offer: WatchOffer) -> Int {
      if inAppProviders.contains(offer.provider.id) { return 0 }
      if offer.kinds.first == .free || offer.kinds.first == .ads { return 1 }
      if offer.kinds == [.search] { return 3 }
      return 2
    }
    return offers.enumerated()
      .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
      .map(\.element)
  }

  static var country: String {
    get { UserDefaults.standard.string(forKey: countryKey) ?? defaultCountry }
    set { UserDefaults.standard.set(newValue, forKey: countryKey) }
  }

  /// With «Все страны»: the country the device is set to, whose services lead.
  static var near: String? { near(for: country) }

  static func near(for country: String) -> String? {
    guard country == allCountries, let code = Locale.current.region?.identifier,
          code.count == 2 else { return nil }
    return code.uppercased()
  }

  static var hiddenProviders: Set<String> {
    get { Set(UserDefaults.standard.stringArray(forKey: hiddenProvidersKey) ?? []) }
    set { UserDefaults.standard.set(newValue.sorted(), forKey: hiddenProvidersKey) }
  }

  /// «Все страны» first, Russia next, then every country by its name in the viewer's language.
  static var countryOptions: [(code: String, name: String)] {
    let locale = Locale.current
    let named = Locale.Region.isoRegions
      .map(\.identifier)
      .filter { $0.count == 2 && $0.allSatisfy(\.isLetter) && $0 != defaultCountry }
      .compactMap { code in locale.localizedString(forRegionCode: code).map { (code: code, name: $0) } }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    return [(allCountries, countryName(allCountries)), (defaultCountry, countryName(defaultCountry))] + named
  }

  static func countryName(_ code: String) -> String {
    if code == allCountries { return "Settings_WhereToWatch_AllCountries".localized }
    let russian = Bundle.main.preferredLocalizations.first?.hasPrefix("ru") == true
    if let short = (russian ? russianShort : englishShort)[code] { return short }
    return Locale.current.localizedString(forRegionCode: code) ?? code
  }

  /// 🇷🇺 from RU (regional indicator letters); 🌍 for the whole world.
  static func flag(_ code: String) -> String {
    guard code != allCountries, code.count == 2 else { return "🌍" }
    return String(String.UnicodeScalarView(code.uppercased().unicodeScalars.compactMap {
      UnicodeScalar(127397 + $0.value)
    }))
  }

  /// The names people say, as kino.pub's country line has them: «США», not «Соединенные Штаты
  /// Америки» (Sasha, 2026-11-29).
  private static let russianShort: [String: String] = [
    "US": "США", "GB": "Великобритания", "AE": "ОАЭ", "KR": "Южная Корея", "KP": "Северная Корея",
    "CZ": "Чехия", "MK": "Северная Македония", "BA": "Босния и Герцеговина", "VA": "Ватикан",
    "HK": "Гонконг", "MO": "Макао", "TW": "Тайвань", "MD": "Молдова",
  ]
  private static let englishShort: [String: String] = ["US": "USA", "GB": "UK", "AE": "UAE"]

  // MARK: Header and its menu (Sasha, 2026-11-29: «Где смотреть в России ⌄ … Россия… США…
  // Весь мир… Настроить…»)

  /// «Где смотреть в России», «Где смотреть по всему миру»; a country without a form here,
  /// «Где смотреть: Чили».
  static func headerTitle(_ code: String) -> String {
    if code == allCountries { return "WhereToWatch_HeaderWorld".localized }
    if let place = inCountry(code) { return String(format: "WhereToWatch_HeaderIn".localized, place) }
    return String(format: "WhereToWatch_HeaderNamed".localized, countryName(code))
  }

  /// «в России» / «in Russia». Russian needs the prepositional case, which no system API gives,
  /// so the countries a viewer is likely to pick are listed; nil for the rest.
  static func inCountry(_ code: String) -> String? {
    if Bundle.main.preferredLocalizations.first?.hasPrefix("ru") == true { return russianIn[code] }
    let name = countryName(code)
    return (englishThe.contains(code) ? "in the " : "in ") + name
  }

  private static let englishThe: Set<String> = ["US", "GB", "AE", "NL", "PH", "DO", "BS", "CF", "KM", "MV", "MH", "SC", "SB"]

  private static let russianIn: [String: String] = [
    "RU": "в России", "US": "в США", "GB": "в Великобритании", "DE": "в Германии", "FR": "во Франции",
    "AE": "в ОАЭ", "KZ": "в Казахстане", "BY": "в Беларуси", "UA": "в Украине", "GE": "в Грузии",
    "AM": "в Армении", "AZ": "в Азербайджане", "UZ": "в Узбекистане", "KG": "в Киргизии", "TJ": "в Таджикистане",
    "TR": "в Турции", "IL": "в Израиле", "ES": "в Испании", "IT": "в Италии", "NL": "в Нидерландах",
    "PL": "в Польше", "CA": "в Канаде", "AU": "в Австралии", "JP": "в Японии", "KR": "в Южной Корее",
    "CN": "в Китае", "TH": "в Таиланде", "RS": "в Сербии", "CY": "на Кипре", "PT": "в Португалии",
    "FI": "в Финляндии", "SE": "в Швеции", "NO": "в Норвегии", "CZ": "в Чехии", "EE": "в Эстонии",
    "LV": "в Латвии", "LT": "в Литве", "MD": "в Молдове", "IN": "в Индии", "BR": "в Бразилии",
    "MX": "в Мексике", "AT": "в Австрии", "CH": "в Швейцарии", "BE": "в Бельгии", "IE": "в Ирландии",
    "DK": "в Дании", "GR": "в Греции", "ME": "в Черногории", "ID": "в Индонезии", "VN": "во Вьетнаме",
    "SG": "в Сингапуре", "EG": "в Египте", "SA": "в Саудовской Аравии", "QA": "в Катаре", "AR": "в Аргентине",
    "HU": "в Венгрии", "RO": "в Румынии", "BG": "в Болгарии", "HR": "в Хорватии", "MN": "в Монголии",
  ]

  /// The country the device is set to (Settings › General › Language & Region).
  static var deviceCountry: String? {
    guard let code = Locale.current.region?.identifier, code.count == 2, code.allSatisfy(\.isLetter) else { return nil }
    return code.uppercased()
  }

  /// The country of the device's time zone: where the viewer really is, whatever the VPN and
  /// the region setting say. Offline, from the system's own zone table.
  static var timeZoneCountry: String? {
    let zone = TimeZone.current.identifier
    if let code = zoneTable[zone] { return code }
    return knownZones[zone]
  }

  /// `/usr/share/zoneinfo/zone.tab`: «AE\t+2518+05518\tAsia/Dubai». Read once.
  private static let zoneTable: [String: String] = {
    guard let text = try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8) else { return [:] }
    var table: [String: String] = [:]
    for line in text.split(separator: "\n") where !line.hasPrefix("#") {
      let fields = line.split(separator: "\t")
      if fields.count >= 3, fields[0].count == 2 { table[String(fields[2])] = String(fields[0]) }
    }
    return table
  }()

  /// Where the zone table cannot be read.
  private static let knownZones: [String: String] = [
    "Europe/Moscow": "RU", "Europe/Kaliningrad": "RU", "Europe/Samara": "RU", "Asia/Yekaterinburg": "RU",
    "Asia/Novosibirsk": "RU", "Asia/Vladivostok": "RU", "Asia/Dubai": "AE", "Asia/Almaty": "KZ",
    "Europe/Minsk": "BY", "Asia/Tbilisi": "GE", "Asia/Yerevan": "AM", "Europe/Istanbul": "TR",
    "Asia/Tashkent": "UZ", "Europe/Belgrade": "RS", "Asia/Nicosia": "CY", "Europe/London": "GB",
    "Europe/Berlin": "DE", "America/New_York": "US", "America/Los_Angeles": "US", "America/Chicago": "US",
    "Asia/Bangkok": "TH", "Asia/Jerusalem": "IL",
  ]

  /// The countries the header's menu offers: Russia, the device's, the time zone's, the one
  /// chosen in Settings, the whole world. Each once.
  static func menuCountries(current: String, ip: String? = nil) -> [String] {
    var seen = Set<String>()
    return [defaultCountry, ip, deviceCountry, timeZoneCountry, current, allCountries]
      .compactMap { $0 }
      .filter { seen.insert($0).inserted }
  }

  /// The popup's switch (Sasha, 2026-12-07: «Россия/ОАЭ/США/Весь мир»): those four in his
  /// order; the IP address's country first when it is none of them, and the country on screen
  /// (one picked in Settings) when it is none of them either.
  static func popupCountries(ip: String?, current: String) -> [String] {
    var tabs = [defaultCountry, "AE", "US", allCountries]
    for extra in [current, ip].compactMap({ $0 }) where !tabs.contains(extra) {
      tabs.insert(extra, at: 0)
    }
    return tabs
  }

  /// The country of the viewer's IP address, which is what a service sees (through a VPN, the
  /// VPN's). Only as the header's menu opens: one request to a free lookup that needs no key.
  static func ipCountry() async -> String? {
    guard let url = URL(string: "https://api.country.is/") else { return nil }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    struct Answer: Decodable { let country: String? }
    guard let (data, _) = try? await URLSession.shared.data(for: request),
          let code = (try? JSONDecoder().decode(Answer.self, from: data))?.country?.uppercased(),
          code.count == 2, code.allSatisfy(\.isLetter) else { return nil }
    return code
  }
}

/// Where the header menu's IP lookup is.
struct IPLookup: Equatable {
  enum Phase { case idle, loading, failed, done }
  var phase: Phase = .idle
  var country: String?
}

/// The country of the viewer's IP address, shared by the section's menu and the «Где смотреть»
/// popup, which opens on it. The last answer is kept between runs, so only the very first
/// popup ever waits for the lookup (Sasha, 2026-12-07: a spinner in place of the magnifying
/// glass while it is not in the cache); each run asks once more in the background, since a
/// VPN moves it.
@MainActor @Observable
final class IPCountryStore {
  static let shared = IPCountryStore()
  private static let cacheKey = "settings.whereToWatch.ipCountry"

  private(set) var lookup: IPLookup
  private var asked = false

  /// Known (this run's answer or the last run's), or the lookup failed: the popup can open.
  var isResolved: Bool { lookup.phase == .done || lookup.phase == .failed }

  private init() {
    if let code = UserDefaults.standard.string(forKey: Self.cacheKey) {
      lookup = IPLookup(phase: .done, country: code)
    } else {
      lookup = IPLookup()
    }
  }

  /// Once an app run.
  func ensure() {
    guard !asked else { return }
    asked = true
    if !isResolved { lookup.phase = .loading }
    Task {
      let code = await WhereToWatchPreferences.ipCountry()
      if let code {
        UserDefaults.standard.set(code, forKey: Self.cacheKey)
        lookup = IPLookup(phase: .done, country: code)
      } else if lookup.country == nil {
        lookup = IPLookup(phase: .failed, country: nil)
      }
    }
  }
}
