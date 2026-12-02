//
//  Integration.swift
//  Piratic
//
//  Settings › Integrations, one catalog for every platform: the macOS / iOS form
//  (`IntegrationsSettingsPane`, `IntegrationDetailView`) and the tvOS TVSettingKit pages
//  (`TVSettingsCatalog.integrationSections`) both read their rows, wording and state
//  from here. Laid out like macOS Internet Accounts: a row per source with its icon,
//  each opening a page to connect, switch off or read about it (Sasha, 2026-11-09).
//

import SwiftUI
import PiraticUI
import PiraticMetadata

/// An outside source of metadata or sync. Brand names stay as their owners write them.
enum Integration: String, CaseIterable, Identifiable, Hashable {
  case kinopoisk
  case tmdb
  case imdb
  case omdb
  /// Scores read from the sites' own pages by our worker (Sasha, 2026-11-29).
  case rottenTomatoes
  case metacritic
  case letterboxd
  case trakt
  case plex
  case douban
  case myShows
  /// Must (mustapp.com) through our worker: score, rates, viewers' reviews (Sasha, 2026-11-29).
  case must
  /// Yandex search's film card through our worker: star rating, viewers' reviews (Sasha, 2026-11-29).
  case yandex
  /// soap4.me, the series service, through our worker: its score, reviews, episode scores;
  /// «Где смотреть». Sign-in and playback come later (Sasha, 2026-11-29).
  case soap4me
  /// Иви (ivi.ru) through our worker: its viewers' score; «Где смотреть» (Sasha, 2026-11-29).
  case ivi
  /// Okko through our worker's Russian proxy: its viewers' average and reviews (Sasha, 2026-11-29).
  case okko
  case tvmaze
  case tvdb
  case tvoe
  case fanart
  case posterDB
  case musicBrainz
  case wikidata
  case youTube
  case skipDB
  case theIntroDB
  case introDB
  case aniSkip
  case animeSkip
  case aniLibria
  /// Subtitles for a language the stream lacks, with the viewer's own key; their account
  /// lifts the daily download quota (Sasha, 2026-12-01).
  case openSubtitles
  /// SubDL (subdl.com), the viewer's key (Sasha, 2026-12-01).
  case subDL
  /// SubSource (subsource.net), the viewer's key (Sasha, 2026-12-01).
  case subSource
  case simkl
  case anilist
  case myAnimeList
  case shikimori

  var id: String { rawValue }

  /// How the viewer connects their own access. Kinopoisk and TMDB work without it, by
  /// default; a key of one's own lifts the limits and opens more (Sasha, 2026-11-09).
  enum Connection: Hashable {
    /// The viewer's own API key, entered in an alert and checked before it is kept.
    case apiKey
    /// Signing in to an account (OAuth / device code). None is implemented yet.
    case account
    /// Nothing to connect: the source works through our worker (Douban).
    case builtIn
  }

  /// Wired into the app. The others are listed ahead of time so their place, wording and
  /// links are settled; their pages say they are coming.
  var isSupported: Bool {
    switch self {
    case .kinopoisk, .tmdb, .trakt, .plex, .omdb, .douban, .myShows, .must, .yandex, .soap4me, .ivi, .okko, .tvmaze, .wikidata, .skipDB, .theIntroDB, .introDB, .aniSkip, .animeSkip, .aniLibria, .myAnimeList, .anilist, .simkl, .shikimori,
         .rottenTomatoes, .metacritic, .letterboxd,
         .imdb, .tvdb, .tvoe, .fanart, .posterDB, .musicBrainz, .youTube,
         .openSubtitles, .subDL, .subSource: true
    }
  }

  /// Works without anything from the viewer. Trakt's ratings and reviews are public
  /// data: the app's Client ID is enough, no sign-in (Sasha, 2026-11-09). MyAnimeList
  /// scores come through our worker, nothing to configure (Sasha, 2026-11-29).
  var worksByDefault: Bool {
    switch self {
    case .kinopoisk, .tmdb, .douban, .myShows, .must, .yandex, .soap4me, .ivi, .okko, .tvmaze, .wikidata, .skipDB, .theIntroDB, .introDB, .aniSkip, .animeSkip, .aniLibria,
         .myAnimeList, .anilist, .rottenTomatoes, .metacritic, .letterboxd,
         .imdb, .tvdb, .tvoe, .fanart, .posterDB, .musicBrainz, .youTube: true
    case .trakt: TraktAccount.clientID != nil
    default: false
    }
  }

  /// A source that feeds the title page without anything from the viewer, and can be
  /// switched off: Trakt's ratings and reviews.
  var hasDataSwitch: Bool { dataSwitchDefaultsKey != nil && worksByDefault }

  /// UserDefaults behind that switch.
  var dataSwitchDefaultsKey: String? {
    switch self {
    case .trakt: TraktMetadataAccess.enabledDefaultsKey
    case .douban: DoubanMetadataAccess.enabledDefaultsKey
    case .wikidata: WikidataMetadataAccess.enabledDefaultsKey
    case .myShows: MyShowsMetadataAccess.enabledDefaultsKey
    case .must: MustMetadataAccess.enabledDefaultsKey
    case .yandex: YandexMetadataAccess.enabledDefaultsKey
    case .soap4me: Soap4meMetadataAccess.enabledDefaultsKey
    case .ivi: IviMetadataAccess.enabledDefaultsKey
    case .okko: OkkoMetadataAccess.enabledDefaultsKey
    case .tvmaze: TVmazeMetadataAccess.enabledDefaultsKey
    case .myAnimeList: MyAnimeListMetadataAccess.enabledDefaultsKey
    case .skipDB: SkipTimesMetadataAccess.skipDBDefaultsKey
    case .theIntroDB: SkipTimesMetadataAccess.theIntroDBDefaultsKey
    case .introDB: SkipTimesMetadataAccess.introDBAppDefaultsKey
    case .aniSkip: SkipTimesMetadataAccess.aniSkipDefaultsKey
    case .animeSkip: SkipTimesMetadataAccess.animeSkipDefaultsKey
    case .aniLibria: SkipTimesMetadataAccess.aniLibriaDefaultsKey
    default: nil
    }
  }

  var dataToggleTitle: String {
    switch self {
    case .douban: "Integration_Douban_DataToggle"
    case .wikidata: "Integration_Wikidata_DataToggle"
    case .myShows: "Integration_MyShows_DataToggle"
    case .must: "Integration_Must_DataToggle"
    case .yandex: "Integration_Must_DataToggle"
    case .soap4me: "Integration_Soap4me_DataToggle"
    case .ivi: "Integration_Ivi_DataToggle"
    case .okko: "Integration_Okko_DataToggle"
    case .tvmaze: "Integration_TVmaze_DataToggle"
    case .myAnimeList: "Integration_MyAnimeList_DataToggle"
    case .skipDB, .theIntroDB, .introDB, .aniSkip, .animeSkip, .aniLibria: "Integration_SkipTimes_DataToggle"
    default: "Integration_Trakt_DataToggle"
    }
  }

  var dataToggleFooter: String {
    switch self {
    case .douban: "Integration_Douban_DataFooter"
    case .wikidata: "Integration_Wikidata_DataFooter"
    case .myShows: "Integration_MyShows_DataFooter"
    case .must: "Integration_Must_DataFooter"
    case .yandex: "Integration_Yandex_DataFooter"
    case .soap4me: "Integration_Soap4me_DataFooter"
    case .ivi: "Integration_Ivi_DataFooter"
    case .okko: "Integration_Okko_DataFooter"
    case .tvmaze: "Integration_TVmaze_DataFooter"
    case .myAnimeList: "Integration_MyAnimeList_DataFooter"
    case .skipDB, .theIntroDB, .introDB: "Integration_SkipTimes_DataFooter"
    case .aniSkip, .animeSkip: "Integration_AnimeSkipTimes_DataFooter"
    case .aniLibria: "Integration_AniLibria_DataFooter"
    default: "Integration_Trakt_DataFooter"
    }
  }

  /// The switch's state, read from storage.
  var isDataSwitchOn: Bool {
    guard let key = dataSwitchDefaultsKey else { return false }
    return UserDefaults.standard.object(forKey: key) as? Bool ?? true
  }

  /// The viewer's own key or account is connected.
  var isConnected: Bool {
    if let keyProvider { return keyProvider.isConnected }
    switch self {
    case .trakt: return TraktAccount.storedUsername != nil
    case .plex: return PlexAccount.storedUsername != nil
    case .simkl: return SimklAccount.storedUsername != nil
    case .shikimori: return ShikimoriAccount.storedUsername != nil
    default: return false
    }
  }

  /// «Доступно»: what works by default, and whatever the viewer has connected — a source
  /// moves here once connected (Sasha, 2026-11-09).
  static var available: [Integration] { allCases.filter { $0.worksByDefault || $0.isConnected } }
  /// «Дополнительно»: the rest. Rows of sources that cannot be connected yet are disabled.
  static var additional: [Integration] { allCases.filter { !available.contains($0) } }

  /// The viewer's own key, for the sources that take one.
  var keyProvider: IntegrationKeyProvider? {
    switch self {
    case .kinopoisk: .kinopoisk
    case .tmdb: .tmdb
    case .omdb: .omdb
    case .openSubtitles: .openSubtitles
    case .subDL: .subDL
    case .subSource: .subSource
    default: nil
    }
  }

  /// One of the subtitle services: its page says what the key is for in the player.
  var subtitleProvider: ExternalSubtitleProviderID? {
    switch self {
    case .openSubtitles: .openSubtitles
    case .subDL: .subDL
    case .subSource: .subSource
    default: nil
    }
  }

  var connection: Connection {
    switch self {
    case .kinopoisk, .tmdb, .omdb, .openSubtitles, .subDL, .subSource: .apiKey
    // AniList's score rides with MyAnimeList's through the worker; its sign-in comes later.
    case .trakt, .plex, .simkl, .shikimori: .account
    // Ratings use the Client ID alone today; account OAuth (`piratic://myanimelist`) is prepared.
    case .myAnimeList, .anilist, .douban, .myShows, .must, .yandex, .soap4me, .ivi, .okko, .tvmaze, .wikidata, .skipDB, .theIntroDB, .introDB, .aniSkip, .animeSkip, .aniLibria,
         .rottenTomatoes, .metacritic, .letterboxd, .imdb, .tvdb, .tvoe, .fanart, .posterDB, .musicBrainz, .youTube: .builtIn
    }
  }

  var name: String {
    switch self {
    case .kinopoisk: "Kinopoisk".localized
    case .tmdb: "The Movie Database"
    case .omdb: "OMDb"
    case .trakt: "Trakt"
    case .plex: "Plex"
    case .douban: "Douban"
    case .myShows: "MyShows"
    case .must: "Must"
    case .yandex: "Integration_Yandex_Name".localized
    case .soap4me: "soap4.me"
    case .ivi: "Иви"
    case .okko: "Okko"
    case .tvmaze: "TVmaze"
    case .wikidata: "Wikidata"
    case .skipDB: "SkipDB"
    case .theIntroDB: "TheIntroDB"
    case .introDB: "IntroDB"
    case .aniSkip: "AniSkip"
    case .animeSkip: "Anime Skip"
    case .aniLibria: "AniLibria"
    case .simkl: "Simkl"
    case .anilist: "AniList"
    case .myAnimeList: "MyAnimeList"
    case .shikimori: "Shikimori"
    case .rottenTomatoes: "Rotten Tomatoes"
    case .metacritic: "Metacritic"
    case .letterboxd: "Letterboxd"
    case .imdb: "IMDb"
    case .tvdb: "TheTVDB"
    case .tvoe: "TVOE"
    case .fanart: "fanart.tv"
    case .posterDB: "ThePosterDB"
    case .musicBrainz: "MusicBrainz"
    case .youTube: "YouTube"
    case .openSubtitles: "OpenSubtitles"
    case .subDL: "SubDL"
    case .subSource: "SubSource"
    }
  }

  /// The page's explanation: where the data comes from and what it is used for.
  var about: String {
    switch self {
    case .kinopoisk: "Integration_Kinopoisk_About".localized
    case .tmdb: "Integration_TMDB_About".localized
    case .omdb: "Integration_OMDb_About".localized
    case .trakt: "Integration_Trakt_About".localized
    case .plex: "Integration_Plex_About".localized
    case .douban: "Integration_Douban_About".localized
    case .myShows: "Integration_MyShows_About".localized
    case .must: "Integration_Must_About".localized
    case .yandex: "Integration_Yandex_About".localized
    case .soap4me: "Integration_Soap4me_About".localized
    case .ivi: "Integration_Ivi_About".localized
    case .okko: "Integration_Okko_About".localized
    case .tvmaze: "Integration_TVmaze_About".localized
    case .wikidata: "Integration_Wikidata_About".localized
    case .skipDB: "Integration_SkipDB_About".localized
    case .theIntroDB: "Integration_TheIntroDB_About".localized
    case .introDB: "Integration_IntroDB_About".localized
    case .aniSkip: "Integration_AniSkip_About".localized
    case .animeSkip: "Integration_AnimeSkip_About".localized
    case .aniLibria: "Integration_AniLibria_About".localized
    case .simkl: "Integration_Simkl_About".localized
    case .anilist: "Integration_AniList_About".localized
    case .myAnimeList: "Integration_MyAnimeList_About".localized
    case .shikimori: "Integration_Shikimori_About".localized
    case .rottenTomatoes: "Integration_RottenTomatoes_About".localized
    case .metacritic: "Integration_Metacritic_About".localized
    case .letterboxd: "Integration_Letterboxd_About".localized
    case .imdb: "Integration_IMDb_About".localized
    case .tvdb: "Integration_TVDB_About".localized
    case .tvoe: "Integration_TVOE_About".localized
    case .fanart: "Integration_Fanart_About".localized
    case .posterDB: "Integration_PosterDB_About".localized
    case .musicBrainz: "Integration_MusicBrainz_About".localized
    case .youTube: "Integration_YouTube_About".localized
    case .openSubtitles: "Integration_OpenSubtitles_About".localized
    case .subDL: "Integration_SubDL_About".localized
    case .subSource: "Integration_SubSource_About".localized
    }
  }

  /// What the "?" beside Connect explains: how to get a key, or how signing in will work.
  var connectHelp: String {
    switch self {
    case .kinopoisk: "Integration_Kinopoisk_KeyHelp".localized
    case .omdb: "Integration_OMDb_KeyHelp".localized
    case .tmdb: "Integration_TMDB_KeyHelp".localized
    case .trakt: "Integration_Trakt_SignInHelp".localized
    case .plex: "Integration_Plex_SignInHelp".localized
    case .douban: "Integration_Douban_Help".localized
    case .myShows: "Integration_MyShows_Help".localized
    case .must: "Integration_Must_Help".localized
    case .yandex: "Integration_Yandex_Help".localized
    case .soap4me: "Integration_Soap4me_Help".localized
    case .ivi: "Integration_Ivi_Help".localized
    case .okko: "Integration_Okko_Help".localized
    case .tvmaze: "Integration_TVmaze_Help".localized
    case .wikidata: "Integration_Wikidata_Help".localized
    case .skipDB, .theIntroDB, .introDB: "Integration_SkipTimes_Help".localized
    case .aniSkip, .animeSkip, .aniLibria: "Integration_AnimeSkipTimes_Help".localized
    case .simkl: "Integration_Simkl_SignInHelp".localized
    case .shikimori: "Integration_Shikimori_SignInHelp".localized
    case .myAnimeList, .anilist, .rottenTomatoes, .metacritic, .letterboxd: "Integration_LiveRatings_Help".localized
    case .imdb: "Integration_IMDb_Help".localized
    case .tvdb, .tvoe, .fanart, .posterDB, .musicBrainz: "Integration_Images_Help".localized
    case .youTube: "Integration_YouTube_Help".localized
    case .openSubtitles: "Integration_OpenSubtitles_KeyHelp".localized
    case .subDL: "Integration_SubDL_KeyHelp".localized
    case .subSource: "Integration_SubSource_KeyHelp".localized
    }
  }

  /// The source's own site.
  var website: URL {
    switch self {
    case .kinopoisk: URL(string: "https://kinopoiskapiunofficial.tech")!
    case .tmdb: URL(string: "https://www.themoviedb.org")!
    case .omdb: URL(string: "https://www.omdbapi.com")!
    case .trakt: URL(string: "https://trakt.tv")!
    case .plex: URL(string: "https://www.plex.tv")!
    case .douban: URL(string: "https://movie.douban.com")!
    case .myShows: URL(string: "https://myshows.me")!
    case .must: URL(string: "https://mustapp.com")!
    case .yandex: URL(string: "https://yandex.ru")!
    case .soap4me: URL(string: "https://soap4.me")!
    case .ivi: URL(string: "https://www.ivi.ru")!
    case .okko: URL(string: "https://okko.tv")!
    case .tvmaze: URL(string: "https://www.tvmaze.com")!
    case .wikidata: URL(string: "https://www.wikidata.org")!
    case .skipDB: URL(string: "https://skipdb.tv")!
    case .theIntroDB: URL(string: "https://theintrodb.org")!
    case .introDB: URL(string: "https://introdb.app")!
    case .aniSkip: URL(string: "https://aniskip.com")!
    case .animeSkip: URL(string: "https://anime-skip.com")!
    case .aniLibria: URL(string: "https://anilibria.top")!
    case .simkl: URL(string: "https://simkl.com")!
    case .anilist: URL(string: "https://anilist.co")!
    case .myAnimeList: URL(string: "https://myanimelist.net")!
    case .shikimori: URL(string: "https://shikimori.io")!
    case .rottenTomatoes: URL(string: "https://www.rottentomatoes.com")!
    case .metacritic: URL(string: "https://www.metacritic.com")!
    case .letterboxd: URL(string: "https://letterboxd.com")!
    case .imdb: URL(string: "https://www.imdb.com")!
    case .tvdb: URL(string: "https://thetvdb.com")!
    case .tvoe: URL(string: "https://tvoe.live")!
    case .fanart: URL(string: "https://fanart.tv")!
    case .posterDB: URL(string: "https://theposterdb.com")!
    case .musicBrainz: URL(string: "https://musicbrainz.org")!
    case .youTube: URL(string: "https://www.youtube.com")!
    case .openSubtitles: URL(string: "https://www.opensubtitles.com")!
    case .subDL: URL(string: "https://subdl.com")!
    case .subSource: URL(string: "https://subsource.net")!
    }
  }

  /// Where a key is issued, for sources that ask for one.
  var keyURL: URL? {
    switch self {
    case .kinopoisk: URL(string: "https://kinopoiskapiunofficial.tech/signup")!
    case .omdb: URL(string: "https://www.omdbapi.com/apikey.aspx")!
    case .tmdb: URL(string: "https://www.themoviedb.org/settings/api")!
    case .openSubtitles: URL(string: "https://www.opensubtitles.com/consumers")!
    case .subDL: URL(string: "https://subdl.com/panel/api")!
    case .subSource: URL(string: "https://subsource.net/api-docs")!
    default: nil
    }
  }

  /// Hosts the source talks to, shown as plain text where a link cannot be opened (tvOS).
  var host: String { website.host()?.replacingOccurrences(of: "www.", with: "") ?? website.absoluteString }

  /// A fact that rides on the source's page without a page of its own.
  struct Note: Hashable {
    var title: String
    var text: String
    /// Shown beside the title where there is room (tvOS's value column).
    var value: String = ""
  }

  var notes: [Note] {
    switch self {
    case .tmdb:
      [Note(title: "Attribution".localized,
            text: "This product uses the TMDB API but is not endorsed or certified by TMDB.".localized)]
    case .trakt:
      // Required by Trakt's API terms wherever its data is shown.
      [Note(title: "Attribution".localized,
            text: "This product uses Trakt but is not endorsed or certified by Trakt.".localized)]
    case .skipDB:
      // ODbL 1.0 asks for attribution wherever the data is used.
      [Note(title: "Attribution".localized, text: "Integration_SkipDB_Attribution".localized)]
    case .introDB:
      // Asked by IntroDB's terms for its open data; shown for the API too.
      [Note(title: "Attribution".localized, text: "Integration_IntroDB_Attribution".localized)]
    default:
      []
    }
  }

  // MARK: Icon

  /// The service's mark in PiraticUI's `ratings/` catalog (Sasha's set, 2026-11-09).
  /// Nil draws the brand colour with the short name on it.
  var markName: String? {
    switch self {
    case .kinopoisk: "kinopoisk_big_colorful"
    case .tmdb: "tmdb_big_color"
    case .trakt: "trakt"
    case .plex: "plex"
    case .douban: "douban"
    case .myShows: "myshows_tv"
    case .must: "must"
    case .yandex: "yandex"
    case .soap4me: "soap4me"
    case .ivi: "ivi"
    case .okko: "okko"
    case .wikidata: "wikidata"
    case .simkl: "simkl"
    case .anilist: "anilist"
    case .myAnimeList: "myanimelist"
    case .rottenTomatoes: "rotten_tomatoes_critics_big_color"
    case .metacritic: "metascore"
    case .letterboxd: "letterboxd"
    case .imdb: "imdb_big_color"
    case .tvdb: "tvdb"
    case .omdb, .tvmaze, .skipDB, .theIntroDB, .introDB, .aniSkip, .animeSkip, .aniLibria, .shikimori,
         .tvoe, .fanart, .posterDB, .musicBrainz, .youTube, .openSubtitles, .subDL, .subSource: nil
    }
  }

  /// The account behind a code sign-in.
  @MainActor
  var account: (any AccountSigningIn)? {
    switch self {
    case .trakt: TraktAccount.shared
    case .plex: PlexAccount.shared
    case .simkl: SimklAccount.shared
    case .shikimori: ShikimoriAccount.shared
    default: nil
    }
  }

  var markImage: Image? { markName.flatMap(ProviderMark.image(named:)) }

  /// A source with no mark of its own is drawn as Settings draws its panes: a symbol on
  /// the brand colour (Sasha, 2026-11-09). Never an invented logo or acronym.
  var symbol: String {
    switch self {
    case .omdb: "star.fill"
    case .tvmaze: "calendar.badge.clock"
    case .tvoe: "textformat"
    case .fanart: "paintpalette.fill"
    case .posterDB: "rectangle.portrait.fill"
    case .musicBrainz: "music.mic"
    case .youTube: "play.rectangle.fill"
    // Sasha's picks, 2026-11-09.
    case .skipDB: "chevron.forward.dotted.chevron.forward"
    case .theIntroDB: "text.line.first.and.arrowtriangle.forward"
    case .introDB: "forward.end.fill"
    case .aniSkip: "forward.frame.fill"
    case .animeSkip: "rectangle.split.3x1.fill"
    case .aniLibria: "forward.end.alt.fill"
    case .openSubtitles: "captions.bubble.fill"
    case .subDL: "text.bubble.fill"
    case .subSource: "character.bubble.fill"
    default: "puzzlepiece.extension.fill"
    }
  }

  /// What the source brings to the title page, one row each on its page, with the mark
  /// of the score it relays or a symbol for the rest.
  struct Provided: Hashable {
    let titleKey: String
    var mark: String?
    var symbol: String = "circle.fill"
    var color: Color = .gray
  }

  var provides: [Provided] {
    let imdb = Provided(titleKey: "Integration_Provides_IMDb", mark: "imdb_big_color")
    let tomatoes = Provided(titleKey: "Integration_Provides_RottenTomatoes", mark: "rotten_tomatoes_critics_big_color")
    let metacritic = Provided(titleKey: "Integration_Provides_Metacritic", mark: "metascore_green")
    let reviews = Provided(titleKey: "Integration_Provides_Reviews", symbol: "text.bubble.fill", color: .blue)
    let boxOffice = Provided(titleKey: "Integration_Provides_BoxOffice", symbol: "dollarsign", color: .green)
    let awards = Provided(titleKey: "Integration_Provides_Awards", symbol: "trophy.fill", color: .orange)
    let audience = Provided(titleKey: "Integration_Provides_Audience", symbol: "person.2.fill", color: .teal)
    switch self {
    case .kinopoisk:
      return [Provided(titleKey: "Integration_Provides_Kinopoisk", mark: "kinopoisk_big_colorful"), imdb, reviews]
    case .tmdb:
      return [Provided(titleKey: "Integration_Provides_TMDB", mark: "tmdb_big_color"),
              Provided(titleKey: "Integration_Provides_Images", symbol: "photo.fill", color: .indigo),
              Provided(titleKey: "Integration_Provides_Episodes", symbol: "list.bullet", color: .purple)]
    case .omdb:
      return [tomatoes, metacritic, imdb, boxOffice, awards]
    case .trakt:
      return [Provided(titleKey: "Integration_Provides_Trakt", mark: "trakt"), tomatoes, metacritic,
              Provided(titleKey: "Integration_Provides_Letterboxd", mark: "letterboxd"),
              Provided(titleKey: "Integration_Provides_MyAnimeList", mark: "myanimelist"), reviews]
    case .plex:
      return [Provided(titleKey: "Integration_Provides_CommonSense", symbol: "figure.and.child.holdinghands", color: .green),
              Provided(titleKey: "Integration_Provides_ContentRating", symbol: "checkmark.shield.fill", color: .gray),
              imdb, tomatoes]
    case .douban:
      return [Provided(titleKey: "Integration_Provides_Douban", mark: "douban"),
              Provided(titleKey: "Integration_Provides_Distribution", symbol: "chart.bar.fill", color: .green), audience]
    case .must:
      return [Provided(titleKey: "Integration_Provides_Must", mark: "must"), audience, reviews]
    case .yandex:
      return [Provided(titleKey: "Integration_Provides_Yandex", mark: "yandex"), audience, reviews]
    case .ivi:
      return [Provided(titleKey: "Integration_Provides_Ivi", mark: "ivi"), audience]
    case .okko:
      return [Provided(titleKey: "Integration_Provides_Okko", mark: "okko"), audience, reviews]
    case .soap4me:
      return [Provided(titleKey: "Integration_Provides_Soap4me", mark: "soap4me"), audience,
              Provided(titleKey: "Integration_Provides_EpisodeRatings", symbol: "star.bubble.fill", color: .red), reviews]
    case .myShows:
      return [Provided(titleKey: "Integration_Provides_MyShows", mark: "myshows_tv"), audience, imdb,
              Provided(titleKey: "Integration_Provides_EpisodeRatings", symbol: "star.bubble.fill", color: .red), reviews]
    case .tvmaze:
      return [Provided(titleKey: "Integration_Provides_AirTimes", symbol: "clock.fill", color: .teal),
              Provided(titleKey: "Integration_Provides_Episodes", symbol: "list.bullet", color: .purple),
              Provided(titleKey: "Integration_Provides_Images", symbol: "photo.fill", color: .indigo)]
    case .wikidata:
      return [Provided(titleKey: "Integration_Provides_Links", symbol: "link", color: .blue), boxOffice,
              Provided(titleKey: "Integration_Provides_Budget", symbol: "banknote.fill", color: .green), awards]
    case .aniLibria:
      return [Provided(titleKey: "Integration_Provides_SkipIntro", symbol: "forward.end.fill", color: .indigo),
              Provided(titleKey: "Integration_Provides_SkipCredits", symbol: "text.line.last.and.arrowtriangle.forward", color: .purple)]
    case .skipDB, .theIntroDB, .introDB, .aniSkip, .animeSkip:
      return [Provided(titleKey: "Integration_Provides_SkipIntro", symbol: "forward.end.fill", color: .indigo),
              Provided(titleKey: "Integration_Provides_SkipRecap", symbol: "arrow.counterclockwise", color: .gray),
              Provided(titleKey: "Integration_Provides_SkipCredits", symbol: "text.line.last.and.arrowtriangle.forward", color: .purple)]
    case .myAnimeList:
      return [Provided(titleKey: "Integration_Provides_MyAnimeList", mark: "myanimelist"),
              Provided(titleKey: "Integration_Provides_Audience", symbol: "person.2.fill", color: .teal)]
    case .rottenTomatoes:
      return [tomatoes, Provided(titleKey: "Integration_Provides_RottenTomatoesAudience",
                                 mark: "rotten_tomatoes_audience_positive_big_color")]
    case .metacritic:
      return [metacritic]
    case .letterboxd:
      return [Provided(titleKey: "Integration_Provides_Letterboxd", mark: "letterboxd"), audience]
    case .imdb:
      return [imdb]
    case .tvdb:
      return [Provided(titleKey: "Integration_Provides_Images", symbol: "photo.fill", color: .indigo),
              Provided(titleKey: "Integration_Provides_Episodes", symbol: "list.bullet", color: .purple)]
    case .tvoe:
      return [Provided(titleKey: "Integration_Provides_RussianArtwork", symbol: "photo.fill", color: .indigo)]
    case .fanart, .posterDB:
      return [Provided(titleKey: "Integration_Provides_Images", symbol: "photo.fill", color: .indigo)]
    case .musicBrainz:
      return [Provided(titleKey: "Integration_Provides_ConcertArtwork", symbol: "music.mic", color: .pink)]
    case .youTube:
      return [Provided(titleKey: "Integration_Provides_Trailers", symbol: "play.rectangle.fill", color: .red)]
    case .anilist:
      return [Provided(titleKey: "Integration_Provides_AniList", mark: "anilist"),
              Provided(titleKey: "Integration_Provides_Audience", symbol: "person.2.fill", color: .teal)]
    case .openSubtitles, .subDL, .subSource:
      return [Provided(titleKey: "Integration_Provides_Subtitles", symbol: "captions.bubble.fill", color: .blue)]
    case .simkl, .shikimori:
      return []
    }
  }

  var brandColor: Color {
    switch self {
    case .kinopoisk: Color(red: 1.00, green: 0.40, blue: 0.00)
    case .tmdb: Color(red: 0.05, green: 0.15, blue: 0.25)
    case .omdb: Color(red: 0.80, green: 0.62, blue: 0.10)
    case .trakt: Color(red: 0.93, green: 0.11, blue: 0.14)
    case .plex: Color(red: 0.90, green: 0.63, blue: 0.05)
    case .douban: Color(red: 0.0, green: 0.71, blue: 0.11)
    case .myShows: Color(red: 0.90, green: 0.14, blue: 0.23)
    case .must: Color(red: 0.0, green: 0.45, blue: 1.0)
    case .yandex: Color(red: 0.99, green: 0.25, blue: 0.11)
    case .soap4me: Color(red: 0.90, green: 0.0, blue: 0.0)
    case .ivi: Color(red: 0.92, green: 0.0, blue: 0.24)
    case .okko: Color(red: 0.45, green: 0.18, blue: 0.95)
    case .tvmaze: Color(red: 0.24, green: 0.58, blue: 0.55)
    case .wikidata: Color(red: 0.2, green: 0.4, blue: 0.6)
    case .skipDB: Color(red: 0.36, green: 0.30, blue: 0.85)
    case .theIntroDB: Color(red: 0.12, green: 0.55, blue: 0.75)
    case .introDB: Color(red: 0.93, green: 0.36, blue: 0.20)
    case .aniSkip: Color(red: 0.85, green: 0.20, blue: 0.45)
    case .animeSkip: Color(red: 0.25, green: 0.65, blue: 0.40)
    case .aniLibria: Color(red: 1.00, green: 0.21, blue: 0.21)
    case .simkl: Color(red: 0.10, green: 0.10, blue: 0.12)
    case .anilist: Color(red: 0.01, green: 0.66, blue: 1.00)
    case .myAnimeList: Color(red: 0.18, green: 0.32, blue: 0.64)
    case .shikimori: Color(red: 0.20, green: 0.55, blue: 0.35)
    case .rottenTomatoes: Color(red: 0.98, green: 0.20, blue: 0.04)
    case .metacritic: Color(red: 0.10, green: 0.10, blue: 0.10)
    case .letterboxd: Color(red: 0.08, green: 0.10, blue: 0.12)
    case .imdb: Color(red: 0.96, green: 0.77, blue: 0.09)
    case .tvdb: Color(red: 0.42, green: 0.80, blue: 0.47)
    case .tvoe: Color(red: 0.36, green: 0.22, blue: 0.85)
    case .fanart: Color(red: 0.20, green: 0.20, blue: 0.22)
    case .posterDB: Color(red: 0.13, green: 0.16, blue: 0.22)
    case .musicBrainz: Color(red: 0.73, green: 0.28, blue: 0.53)
    case .youTube: Color(red: 1.00, green: 0.00, blue: 0.00)
    case .openSubtitles: Color(red: 0.11, green: 0.47, blue: 0.80)
    case .subDL: Color(red: 0.16, green: 0.65, blue: 0.47)
    case .subSource: Color(red: 0.55, green: 0.27, blue: 0.85)
    }
  }

  // MARK: State

  /// What the list and the page say about the source right now.
  enum Status: Equatable {
    /// Working without anything from the viewer.
    case byDefault
    /// The viewer's own key is connected and switched on.
    case apiKey
    /// Signed in to an account, by its name.
    case account(String)
    case notConnected
    case comingSoon

    var title: String {
      switch self {
      case .byDefault: "By default".localized
      case .apiKey: "Integration_Status_APIKey".localized
      case .account(let name): name
      case .notConnected: "Not connected".localized
      case .comingSoon: "Coming soon".localized
      }
    }

    /// Shown on the list row's trailing edge. A source not connected says nothing there.
    var isShownInList: Bool {
      switch self {
      case .byDefault, .apiKey, .account: true
      case .notConnected, .comingSoon: false
      }
    }
  }

  /// Read from storage each time; nothing caches it.
  var status: Status {
    guard isSupported else { return .comingSoon }
    if self == .trakt {
      if let name = TraktAccount.storedUsername { return .account(name) }
      return worksByDefault && TraktMetadataAccess.isEnabled ? .byDefault : .notConnected
    }
    if self == .plex {
      return PlexAccount.storedUsername.map(Status.account) ?? .notConnected
    }
    if self == .simkl {
      return SimklAccount.storedUsername.map(Status.account) ?? .notConnected
    }
    if self == .shikimori {
      return ShikimoriAccount.storedUsername.map(Status.account) ?? .notConnected
    }
    if connection == .builtIn {
      // No switch of its own (the worker's score pages): always on.
      return dataSwitchDefaultsKey == nil || isDataSwitchOn ? .byDefault : .notConnected
    }
    // OMDb has no default path: without the viewer's key it is not connected.
    guard let keyProvider, keyProvider.isConnected, keyProvider.isEnabled else {
      return worksByDefault ? .byDefault : .notConnected
    }
    return .apiKey
  }
}

/// The source's logo in a rounded square, or its short name on the brand colour.
struct IntegrationIconView: View {
  let integration: Integration
  var size: CGFloat = SettingsIconView.rowSize

  var body: some View {
    if let mark = integration.markImage {
      // The marks carry their own shape (disc, rounded square); drawn as they are.
      mark
        .resizable()
        .scaledToFit()
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    } else {
      SettingsIconView(systemImage: integration.symbol, color: integration.brandColor, size: size)
        .accessibilityHidden(true)
    }
  }
}

/// One row of what a source brings: its mark, or a symbol tile, at the sidebar's size.
struct IntegrationProvidedIcon: View {
  let item: Integration.Provided
  var size: CGFloat = SettingsIconView.rowSize

  var body: some View {
    if let mark = item.mark.flatMap(ProviderMark.image(named:)) {
      mark
        .resizable()
        .scaledToFit()
        .frame(width: size, height: size)
    } else {
      SettingsIconView(systemImage: item.symbol, color: item.color, size: size)
    }
  }
}
