import Combine
import Foundation
import SwiftUI
import KinoPubBackend
import PiraticMedia
import OSLog
import PiraticLogging
import PiraticKit
import PiraticMetadata
import PiraticUI

/// The viewer's own kino.pub thumbs vote for a title. Votes are one-shot server-side.
enum MediaItemUserVote: Equatable {
  case none
  case up
  case down
}

@MainActor
class MediaItemModel: ObservableObject {

  private var itemsService: VideoContentService
  private var downloadManager: DownloadManager<DownloadMeta>
  private var errorHandler: ErrorHandler
  private var metadataService: MetadataService
  public var linkProvider: NavigationLinkProvider
  public var mediaItemId: Int
  
  @Published public var mediaItem: MediaItem = MediaItem.mock() {
    didSet {
      if mediaItem.id != oldValue.id || mediaItem.cast != oldValue.cast
        || mediaItem.isEpisodicType != oldValue.isEpisodicType {
        cachedCast = nil
      }
    }
  }

  struct CastSectionData {
    let members: [CastMember]
    let crew: [CastMember]
    let people: [(person: MediaPerson, member: CastMember)]
  }

  private var cachedCast: CastSectionData?

  var castSection: CastSectionData {
    if let cachedCast { return cachedCast }
    let listed = TitleMetadata.enrich(names: mediaItem.castMembers, roleDepartment: "Acting", from: externalMetadata)
    let others = CastRanking.unlisted(externalMetadata.cast, besides: listed)
    let ranked = CastRanking.ranked(listed: listed, others: others, isEpisodic: mediaItem.isEpisodicType)
    let data = CastSectionData(members: listed + others, crew: externalMetadata.crew, people: ranked.map { member in
      let photo = member.photo ?? ActorImageProvider.photoURL(for: member.name)
      return (MediaPerson.from(member, role: .actor, photoURL: photo, sourceItemID: mediaItem.id), member)
    })
    cachedCast = data
    return data
  }

  @Published public var itemLoaded: Bool = false
  /// True after `fetchDetails` fails. The page says so where the details would have
  /// been: under a hero painted from the card (`hasPaintedItem`), or over the whole
  /// page when there is nothing to paint — never only as a toast, which left an empty
  /// page with a message that was gone in a moment (Sasha, 2026-11-08).
  @Published public var loadFailed: Bool = false
  /// The failure behind `loadFailed`, so the retry state can say what actually went wrong.
  @Published public var loadError: Error?
  /// Try Again is out: the failure stays on screen until the answer (`retry()`).
  @Published public var isRetrying: Bool = false

  /// Card → detail already handed us the item, or a previous fetch succeeded.
  /// Auth blips and revalidation failures must not wipe this paint.
  var hasPaintedItem: Bool { mediaItem.id == mediaItemId }

  /// "More like this", loaded alongside the page. Empty until it arrives, and left
  /// empty when it fails — the section hides itself rather than erroring over the art.
  @Published public var similarItems: [MediaItem] = []

  /// The author shelf — every credited director/creator at once, `/v1/items?director=`.
  /// Empty + loaded hides the section; not-yet-loaded shows a skeleton rail.
  @Published public var moreFromDirector: [MediaItem] = []
  @Published public var moreFromDirectorLoaded: Bool = false
  /// The cast shelf — `/v1/items?cast=`, scoped by `CastShelfPolicy`: one actor for a
  /// film, every performer for a concert or a stand-up set.
  @Published public var moreWithActor: [MediaItem] = []
  @Published public var moreWithActorLoaded: Bool = false

  /// The collections this title sits in, each with its own items — one shelf per
  /// collection, and the page's only editorial recommendation.
  @Published public var collectionShelves: [CollectionShelf] = []
  /// The Oscar and festival collections kino.pub files this title in, as awards: the
  /// fallback where Kinopoisk lists none (Sasha, 2026-11-29).
  @Published public var collectionAwards: [Award] = []

  /// Kinopoisk's list where it has one, else kino.pub's award collections.
  var awards: [Award] {
    externalMetadata.awards.isEmpty ? collectionAwards : externalMetadata.awards
  }

  /// The floor under the related area: more of the same type and genre, asked for only
  /// when everything above came back empty, so a concert or a TV show is never a page
  /// that recommends nothing.
  @Published public var moreInGenre: [MediaItem] = []
  @Published public var moreInGenreTitle: String?
  /// The genres actually asked for — part of the row's id, so a shelf can never be
  /// mistaken for the previous page's.
  private(set) var moreInGenreGenreIDs: [Int] = []

  /// Answered-or-failed flags. The genre floor waits on **all** of them: "still empty"
  /// and "came back empty" are different states, and firing on the first one asked for
  /// comedies while a concert's payload was still in flight.
  private var similarLoaded = false
  private var collectionsLoaded = false

  /// One collection the current title belongs to, with what is in it.
  public struct CollectionShelf: Identifiable {
    public let collection: Collection
    public let items: [MediaItem]
    public var id: Int { collection.id }
  }

  /// All bookmark folders, and the ids of those already holding this item.
  @Published public var folders: [Bookmark] = []
  @Published public var folderIDsContainingItem: Set<Int> = []
  @Published public var isWatched: Bool = false
  /// Where the page was scrolled to, for coming back to it (`MediaItemModelCache`).
  let scrollMemory = ScrollMemory()
  /// What the hero settled on (picture or poster, logo or lettered title) and how the
  /// page sits under the bars — kept here so coming back shows the same hero.
  let heroPhase = MediaItemHeroPhase()
  /// The season the rail is on, for coming back to it.
  let seasonsRail = SeasonsRailMemory()
  /// The hero's ambient trailer (macOS), kept with the page: coming back resumes it.
  let trailer = TrailerPreviewModel()
  @Published public var myVote: MediaItemUserVote = .none
  /// The chooser, before a thumb is cast. kino.pub will not take it back.
  @Published var showsVoteChoice = false
  /// Confirm a specific thumb (iOS / iPadOS / macOS ratings tile) before casting.
  @Published var showsVoteConfirm = false
  /// A download asked for that the device has no room for; the page shows it as an alert.
  @Published var downloadShortage: DownloadSpaceShortage?
  /// The hero's download was pressed and is being got ready (links, skip timings, size):
  /// the circle spins from the press, not from when the network answers.
  @Published private(set) var isPreparingDownload = false
  /// Episodes the download sheet has asked for that are still being got ready
  /// (`"<season>|<episode>"`): their buttons spin from the press.
  @Published private(set) var preparingEpisodeDownloads: Set<String> = []
  /// Seasons whose «Все» is gathering links and sizes: its button spins and a second
  /// press is ignored (Sasha's six presses gathered the season six times, 2026-12-07).
  @Published private(set) var preparingSeasonDownloads: Set<Int> = []
  /// Direction waiting on `showsVoteConfirm` (`true` = like).
  @Published var pendingVoteUp = true
  /// Said again after the vote, once the chooser has gone.
  @Published var showsVoteLockedNotice = false
  @Published public var likeCount: Int = 0
  @Published public var dislikeCount: Int = 0
  /// Glyph + Title confirmation for hero library actions. Cleared by the view
  /// modifier as soon as presentation starts.
  @Published public var hudToast: HudToast?
  /// «Добавлено в Закладки ⌄» after a one-press add (`BookmarkQuickAdd`).
  @Published var bookmarkBanner: BookmarkAddedBanner?

  /// TMDB (and later other sources) overlay. Empty when the proxy is unset or the
  /// title has no IMDb id — the page then draws exactly as before.
  @Published public var externalMetadata: TitleMetadata = TitleMetadata() {
    didSet {
      if externalMetadata.cast != oldValue.cast || externalMetadata.crew != oldValue.crew {
        cachedCast = nil
      }
      if externalMetadata.soap4meID != oldValue.soap4meID { loadSoap4meFiles() }
      // The worker title's ids ride on every copy the page draws (sources never carry them).
      if externalMetadata.catalogIDs.isEmpty, !catalogIDs.isEmpty { externalMetadata.catalogIDs = catalogIDs }
    }
  }

  /// The worker title's ids (`/v1/title`), hand-set ones included, for «Перейти в».
  private var catalogIDs: [String: String] = [:] {
    didSet {
      if catalogIDs != oldValue, externalMetadata.catalogIDs != catalogIDs { externalMetadata.catalogIDs = catalogIDs }
    }
  }

  private func loadCatalogIDs(generation: Int) async {
    guard let lookup = metadataService.catalogTitles else { return }
    let title: CatalogTitle?
    if let external {
      title = await lookup.byTMDB([external.tmdbKey])?[external.tmdbKey]
    } else {
      title = await lookup.byKinopub(mediaItemId)
    }
    // A title the worker answered for sets the ids even when it holds none; no answer keeps them.
    guard generation == metadataLoadGeneration, let title else { return }
    catalogIDs = title.ids
    refreshingFrom?.catalogIDs = title.ids
    if title.ids.isEmpty { externalMetadata.catalogIDs = [:] }
  }

  /// soap4.me's files of each episode (audio × quality), keyed `Soap4meSource.episodeKey`,
  /// for «Смотреть на soap4.me» in the episode's menu. Read once soap4.me is known to carry
  /// the series and this device may play from it.
  @Published public private(set) var soap4meFiles: [String: [Soap4mePlayback.File]] = [:]
  /// What Filmix plays of this title (its voices; links are asked again at play time), nil
  /// while unknown or when Filmix does not carry it surely.
  @Published public private(set) var filmixPost: FilmixPost?

  /// The title page's YouTube videos: `TrailerRef.forTitlePage`'s languages and order,
  /// without the removed ones (`YouTubeThumbnailProbe`). Empty until they are checked, so
  /// a rail never shows a card it is about to drop.
  @Published public private(set) var titlePageVideos: [TrailerRef] = []
  /// On: the page reads `/v2/title` and the Kinopoisk proxy without staff, and does not
  /// call TMDB. Off: the calls the page has always made. Starts from
  /// `FeatureFlags.titleCardMetadata` (Settings › Diagnostics); the Debug sheet can flip
  /// it for this page only, to compare the two on one title.
  @Published public var usesTitleCard: Bool
  /// Last measured load of each path, including the episode grid. Keyed by `usesTitleCard`.
  @Published public var metadataPathMilliseconds: [Bool: Int] = [:]
  private var metadataLoadGeneration = 0
  /// Bumped when this title's local pictures are dropped, so the hero reloads them.
  @Published var localCacheEpoch = 0

  /// True once `loadExternalMetadata` finishes or is skipped. Cast photos wait on
  /// this before falling back to the pushbr CDN so URLs don't swap mid-paint.
  @Published public var externalMetadataLoaded: Bool = false
  /// What the player will offer to skip on this title (`SkipSegmentsPreview`); nil while
  /// it is being asked or when no skip-times source is on.
  @Published var skipPreview: SkipSegmentsPreview?
  /// «Где смотреть» in the country Settings names, without the services the viewer unticked.
  /// Nil while asked, when it is off, or when the worker could not be reached.
  @Published var watchOffers: [WatchOffer]?
  /// The kino.pub card of a page opened without kino.pub (a TMDB list, a guest), when the
  /// worker's catalogue has the title there: «Где смотреть» then offers kino.pub too, to sign
  /// in to or to open (Sasha, 2026-12-05: «че он кинопаб то не предлагает … когда он не
  /// подключен»). Nil on kino.pub's own pages, while asked and when kino.pub lacks it.
  @Published var kinoPubCatalogID: Int?
  /// An animated title's characters with their art and voices (`/v1/characters`, else TMDB's
  /// voice cast). Empty for everything not animated, while asked, and when Settings turns
  /// Characters off.
  @Published var characters: [TitleCharacter] = []
  /// A concert's music (`/v1/music/concert`): each set-list song's Apple Music cover and
  /// link, the artist (a group or a person), a group's members with photos, the event.
  /// Nil for everything not a concert, while asked, and when the worker has nothing.
  @Published var concertMusic: ConcertMusic?
  /// The worker answered (or could not) for `concertMusic`: until then the set list keeps a
  /// cover slot on every row, so the covers land without moving the names.
  @Published var concertMusicSettled = false
  /// Trailers the characters' sources carry (MAL's PV, TheTVDB) beyond the metadata's own;
  /// `checkTitlePageVideos` adds them to «Трейлеры и видео».
  private var sourceTrailers: [TrailerRef] = []
  /// The country `watchOffers` was asked for (`WhereToWatchPreferences.country` then).
  @Published var watchCountry: String = WhereToWatchPreferences.country
  /// The country was switched on this page: the block stays, empty or not, so the switch back
  /// is still there (otherwise a block with nothing in it is absent).
  @Published var watchCountryChanged = false
  /// The country picked in the «Где смотреть» popup's switch, for this page only: Settings
  /// keep theirs (Sasha, 2026-12-07). Nil: Settings' country.
  @Published private(set) var pageWatchCountry: String?
  /// The worker is being asked for `requestedWatchCountry`'s services.
  @Published private(set) var watchOffersLoading = false

  /// The country «Где смотреть» is asked for: the popup's pick, else Settings'.
  var requestedWatchCountry: String { pageWatchCountry ?? WhereToWatchPreferences.country }

  /// Season number → episode schedules from TMDB. Loaded on demand per season.
  @Published public var seasonSchedules: [Int: [EpisodeSchedule]] = [:]
  /// Official episodes (configured language and English) aligned onto the kino.pub
  /// blocks by `EpisodeGridMatch`. Empty until that grid has been fetched.
  @Published public var officialEpisodes: [EpisodeSchedule] = []
  /// TMDB seasons being fetched for the rail's stand-ins, so a season is asked for once.
  private var requestedOfficialSeasons = Set<Int>()
  /// Season chip / play-button number per `Season.id`, once the grid has a confident
  /// season. Absent means the title's own number still stands.
  @Published public var seasonLabels: [Int: Int] = [:]
  /// A series kino.pub does not have: TMDB's seasons, with no episodes of their own, so the
  /// episode rail draws every episode as one there is nothing to play for — still, name,
  /// synopsis, air date — and Play leads to «Где смотреть» (Sasha, 2026-12-06: «а че где
  /// серии то на тмдб??»). Nil for every kino.pub title.
  @Published private(set) var externalSeasons: [Season]?
  private var didLoadEpisodeGrid = false
  /// The first pass at the official episode grid has answered — found, empty or failed.
  /// Until then the episode rail keeps room after its last card for the episodes the
  /// grid adds, so the opening episode stands on the page margin from the first frame.
  @Published public private(set) var episodeGridSettled = false
  /// TMDB season numbers already merged into `officialEpisodes` (lazy grid).
  private var loadedOfficialSeasonNumbers = Set<Int>()

  private var actionsService: UserActionsService
  private var contentStore: ContentStore
  private var collectionsService: CollectionsService
  private var libraryState: MediaLibraryStore
  private var identity: MediaIdentity? {
    didSet {
      if identity?.filmixKey != oldValue?.filmixKey { loadFilmix() }
    }
  }

  public var isBookmarked: Bool { !folderIDsContainingItem.isEmpty }

  /// The hero's logo: the worker's image route by kino.pub id, the very URL the Home
  /// banner loads, so a title opened from the banner paints it from the artwork cache
  /// on the first frame. Built at once and kept (`latchedHeroURL`), so it never swaps
  /// under the slot. The TMDB overlay's logo only when no worker is configured.
  var heroLogoURL: URL? {
    if usesTitleCard { return externalMetadata.titleLogoURL }
    let images = metadataService.images
    // A title kino.pub does not have: the route by its TMDB id, asked at once, as a kino.pub
    // title's route is (Sasha, 2026-11-30: «картинки запрашиваемые по тмдб»).
    if let external {
      guard images.isConfigured else { return externalMetadata.titleLogoURL }
      return latchedHeroURL("logo") {
        CoverArtwork.editedURL(images.url(.logo, tmdb: external.tmdbKey, width: ArtworkPixelWidth.logo),
                               titleID: external.itemID)
      }
    }
    guard images.isConfigured else { return externalMetadata.titleLogoURL }
    return latchedHeroURL("logo") {
      images.logo(kinopubID: mediaItemId, imdb: heroImageIMDb, width: ArtworkPixelWidth.logo,
                  artist: heroImageArtist)
    }
  }

  /// Same route and rule as ``heroLogoURL``, for the textless backdrop.
  var heroBackdropURL: URL? {
    if usesTitleCard { return externalMetadata.backdropURL }
    let images = metadataService.images
    guard images.isConfigured else { return externalMetadata.backdropURL }
    if let external {
      return latchedHeroURL("backdrop") {
        CoverArtwork.editedURL(images.url(.backdrop, tmdb: external.tmdbKey, width: ArtworkPixelWidth.backdrop),
                               titleID: external.itemID)
      }
    }
    return latchedHeroURL("backdrop") {
      images.backdrop(kinopubID: mediaItemId, imdb: heroImageIMDb, width: ArtworkPixelWidth.backdrop,
                      artist: heroImageArtist)
    }
  }

  /// The logo lookup is over: the route answers by itself (its 404 is the miss), or
  /// the TMDB overlay has finished. The title card's logo is the card's own URL.
  var heroLogoResolved: Bool {
    if usesTitleCard { return externalMetadataLoaded }
    return metadataService.images.isConfigured ? true : externalMetadataLoaded
  }

  /// Fallback caption rules from the `?lang=` query when the served stamp is not known yet.
  var heroLogoRequestKind: TitleLogoRequestKind {
    if usesTitleCard {
      return TitleLogoRequestKind(routeLanguage: externalMetadata.titleLogoLanguage)
    }
    if metadataService.images.isConfigured {
      return metadataService.images.logoRequestKind
    }
    return TitleLogoRequestKind(routeLanguage: TitleImageRoute.appLanguage)
  }

  /// What the Debug sheet prints under the path picker: how much of the page the
  /// active path actually filled.
  var metadataCompareSummary: String {
    let episodes = Set(externalMetadata.schedule.flatMap { season, rows in
      rows.map { "\(season):\($0.episodeNumber)" }
    }).count
    return "cast \(externalMetadata.cast.count) · eps \(episodes) · stills \(externalMetadata.stills.count)"
  }

  /// Flips this page between the existing metadata calls and `/v2/title`, for the
  /// Debug sheet's comparison. Not saved: the setting is the flag in Diagnostics.
  func setUsesTitleCard(_ enabled: Bool) {
    // `/v2/title` is asked by kino.pub id: a title kino.pub lacks has none.
    guard usesTitleCard != enabled, external == nil else { return }
    usesTitleCard = enabled
    seasonSchedules = [:]
    officialEpisodes = []
    seasonLabels = [:]
    didLoadEpisodeGrid = false
    loadedOfficialSeasonNumbers = []
    externalMetadataLoaded = false
    guard identity != nil else { return }
    Task {
      await loadExternalMetadata()
      if let lastSeason = mediaItem.seasons?.last?.number {
        await ensureSeasonSchedule(lastSeason)
      }
    }
  }

  /// Second line under lettered hero type — kino.pub's `RU / EN` split, else Kinopoisk
  /// when the catalog title has no slash. Wordmarks pass this as ``partner`` into
  /// ``TitleLogoRequestKind/supplementaryUnderLogo``.
  var heroTitlePartnerLine: String? {
    if let aka = mediaItem.alsoKnownAsTitle { return aka }
    for fragment in externalMetadata.fragments where fragment.source == .kinopoisk {
      let original = fragment.entity.originalTitle?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard !original.isEmpty, original != mediaItem.localizedTitle else { continue }
      return original
    }
    return nil
  }

  /// The hero's worker URLs, built **at once** from the kino.pub id and kept for the
  /// page's life. They used to wait for an item carrying its IMDb id (or for the details
  /// call), and the page held the previous title's backdrop all that time (Sasha,
  /// 2026-11-21: «конченная идея ждать чего-то ещё»). The IMDb id is only a hint for a
  /// title the worker has never seen; every listing carries it, so the URL is the very
  /// one the card's banner built. Kept, never rebuilt: an id that arrived later must not
  /// swap the URL — and the picture — under a hero that already shows it.
  private var heroURLs: [String: URL] = [:]

  private var heroImageIMDb: Int? { hasPaintedItem ? mediaItem.imdb : nil }

  /// A concert's artist, so the worker can find a concert with no IMDb id on fanart.tv.
  private var heroImageArtist: String? {
    guard hasPaintedItem else { return nil }
    return Self.concertArtist(of: mediaItem)
  }

  private static func concertArtist(of item: MediaItem) -> String? {
    guard item.type.trimmingCharacters(in: .whitespaces).lowercased() == "concert" else { return nil }
    return TitleImageRoute.concertArtist(fromTitle: item.title)
  }

  private func latchedHeroURL(_ kind: String, make: () -> URL?) -> URL? {
    if let url = heroURLs[kind] { return url }
    guard let url = make().map(withArtworkEdit) else { return nil }
    heroURLs[kind] = url
    return url
  }

  /// Bumped when the admin changed this title's pictures (Change Images, Title IDs):
  /// the hero asks for `edit=<n>`, a URL no cache has, and the worker redirects it to
  /// the file it serves now (Sasha 2026-11-29: the backdrop stayed the old one).
  private var artworkEdit = 0

  private func withArtworkEdit(_ url: URL) -> URL {
    guard artworkEdit > 0,
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    components.queryItems = (components.queryItems ?? []) + [
      URLQueryItem(name: "edit", value: String(artworkEdit)),
    ]
    return components.url ?? url
  }

  /// The people behind the author shelf — **one request each**, because `/v1/items`
  /// matches `director` against the credits as written and a comma-joined pair matches
  /// nothing (verified live). Two names, so a co-directed film asks about both without
  /// turning a shelf into a crawl.
  ///
  /// Empty where the shelf has no meaning — a concert's director is a TV credit nobody
  /// follows (`MediaPresentationProfile.showsAuthorShelf`).
  public var shelfAuthors: [MediaPerson] {
    guard mediaItem.presentation.showsAuthorShelf else { return [] }
    return MediaPerson.each(of: mediaItem.directorNames,
                            role: .director,
                            limit: Self.creditQueryLimit)
  }

  /// How the author shelf is labelled: director or creator, one or several. With two
  /// names there is no single one to print, so the header names the role instead.
  public var authorShelfTitle: String {
    let authors = shelfAuthors
    if let names = Self.russianNames(of: authors, in: .genitive) {
      return String(format: "More from %@".localized, names)
    }
    return mediaItem.presentation.authorShelfTitleKey(count: authors.count).localized
  }

  /// The shelf's people by name in a Russian case — «Кевина Брайта и Гари Хэлворсона» — or nil
  /// when the interface is not Russian or any one name cannot be declined safely, and the header
  /// keeps a wording that needs no case (docs/product/media-text.md, «Person shelves»).
  static func russianNames(of people: [MediaPerson], in grammaticalCase: RussianCase) -> String? {
    guard !people.isEmpty, MediaLanguage.current == .ru else { return nil }
    var names: [String] = []
    for person in people {
      guard let name = RussianPersonName.inflect(person.name, to: grammaticalCase) else { return nil }
      names.append(name)
    }
    return names.formatted(.list(type: .and).locale(Locale(identifier: "ru_RU")))
  }

  /// Who the cast shelf asks for — again one request per name. A film asks about its
  /// billed lead; a concert or a stand-up set asks about the two people on stage, who
  /// *are* the title. Empty for animation, where `cast` is the voice actors
  /// (`MediaPresentationProfile.showsCastShelf`).
  public var shelfCast: [MediaPerson] {
    let profile = mediaItem.presentation
    guard profile.showsCastShelf else { return [] }
    return MediaPerson.each(of: mediaItem.castMembers,
                            role: .actor,
                            limit: profile.castShelf.nameLimit)
  }

  /// Role-worded for the stage kinds ("More from These Comedians"), and the actor's own
  /// name everywhere else, which reads better when there is exactly one of them.
  ///
  /// In Russian the names are declined: «Ещё с Александром Незлобиным» under a film, «При участии
  /// Майкла Че» under a stand-up set. A name that cannot be declined safely is printed as it is
  /// after a colon («Другие роли: Мишель Уильямс»), and a stand-up set falls back to its role.
  /// A concert keeps its role: its billing is as often a band as a person.
  public var castShelfTitle: String {
    let cast = shelfCast
    guard let first = cast.first else { return "" }
    let profile = mediaItem.presentation
    if let key = profile.castShelfTitleKey(count: cast.count) {
      if profile.kind == .standup, let names = Self.russianNames(of: cast, in: .genitive) {
        return String(format: "Featuring %@".localized, names)
      }
      return key.localized
    }
    if MediaLanguage.current == .ru {
      if let name = Self.russianNames(of: [first], in: .instrumental) {
        return String(format: "More with %@".localized, name)
      }
      return String(format: "MediaItem_OtherRolesOf %@".localized, first.name)
    }
    return String(format: "More with %@".localized, first.name)
  }

  /// Two names per shelf: each one is its own request.
  private static let creditQueryLimit = 2

  /// Similar + person-credit shelves as one data-driven list — the same `MediaRow`
  /// shape `MediaRowsView` renders on Home, so the detail page's related rows go
  /// through the identical rendering + cross-row focus-memory mechanism instead of
  /// being three independently-wired shelves (see `MediaItemRelatedRowsSection`).
  /// A row is only included once its query has actually returned something; the
  /// still-loading state is `pendingRelatedShelfTitles` below, kept separate because
  /// `MediaRow` has no notion of "loading."
  public var relatedRows: [MediaRow] {
    var rows: [MediaRow] = []
    if !similarItems.isEmpty {
      rows.append(MediaRow(id: "similar", title: "Similar".localized, cards: similarItems.map(MediaCard.init)))
    }
    // `destination` on the person rows is what makes their header navigate to that
    // person's page — the shelves' one route to it besides a cast circle. A shelf
    // standing for several directors has no one page to open, so it gets no header
    // link rather than an arbitrary one.
    let authors = shelfAuthors
    if let first = authors.first, !moreFromDirector.isEmpty {
      rows.append(MediaRow(id: "director-\(first.id)",
                           title: authorShelfTitle,
                           cards: moreFromDirector.map(MediaCard.init),
                           destination: authors.count == 1 ? linkProvider.person(for: first) : nil))
    }
    let cast = shelfCast
    if let first = cast.first, !moreWithActor.isEmpty {
      rows.append(MediaRow(id: "actor-\(first.id)",
                           title: castShelfTitle,
                           cards: moreWithActor.map(MediaCard.init),
                           destination: cast.count == 1 ? linkProvider.person(for: first) : nil))
    }
    // Editorial, and the only shelf on the page somebody actually assembled by hand —
    // so it follows the queries rather than opening over them.
    for shelf in collectionShelves where !shelf.items.isEmpty {
      rows.append(MediaRow(id: "collection-\(shelf.collection.id)",
                           title: shelf.collection.title,
                           cards: shelf.items.map(MediaCard.init),
                           destination: linkProvider.collection(shelf.collection)))
    }
    if !moreInGenre.isEmpty, let title = moreInGenreTitle {
      let id = moreInGenreGenreIDs.map(String.init).joined(separator: "-")
      rows.append(MediaRow(id: "genre-\(id)", title: title, cards: moreInGenre.map(MediaCard.init)))
    }
    return rows
  }

  /// Titles for person shelves still in flight — rendered as skeleton rails
  /// alongside `relatedRows` until their query resolves one way or the other.
  public var pendingRelatedShelfTitles: [String] {
    var titles: [String] = []
    if !shelfAuthors.isEmpty, moreFromDirector.isEmpty, !moreFromDirectorLoaded {
      titles.append(authorShelfTitle)
    }
    if !shelfCast.isEmpty, moreWithActor.isEmpty, !moreWithActorLoaded {
      titles.append(castShelfTitle)
    }
    return titles
  }

  /// A person's shelf as a group of the tvOS page's *Similar* section: the words over it, and
  /// whether its query is still in flight — the group holds its place as skeleton posters,
  /// so the row does not jump when it lands.
  public struct RelatedPeopleGroup: Equatable {
    public var title: String
    public var isPending: Bool
  }

  /// "От этого режиссёра" — the role the author shelf asked for, with no name in it. Nil where
  /// the title has no author shelf.
  public var authorGroup: RelatedPeopleGroup? {
    let authors = shelfAuthors
    guard !authors.isEmpty else { return nil }
    return RelatedPeopleGroup(title: mediaItem.presentation.similarAuthorTitleKey(count: authors.count).localized,
                              isPending: moreFromDirector.isEmpty && !moreFromDirectorLoaded)
  }

  /// "Эти же актёры". A concert or a stand-up set keeps its role-worded shelf title
  /// ("Ещё от комика"): its people are not actors in a cast.
  public var castGroup: RelatedPeopleGroup? {
    let cast = shelfCast
    guard !cast.isEmpty else { return nil }
    let title = mediaItem.presentation.castShelfTitleKey(count: cast.count) != nil
      ? castShelfTitle
      : "MediaItem_SimilarCast".localized
    return RelatedPeopleGroup(title: title, isPending: moreWithActor.isEmpty && !moreWithActorLoaded)
  }

  /// A related row's card back to its source item — `MediaCard` alone doesn't carry
  /// the full `MediaItem` payload `NavigationLinkProvider.link(for:)` needs.
  public func relatedItem(forCardID id: Int) -> MediaItem? {
    similarItems.first(where: { $0.id == id })
      ?? moreFromDirector.first(where: { $0.id == id })
      ?? moreWithActor.first(where: { $0.id == id })
      ?? moreInGenre.first(where: { $0.id == id })
      ?? collectionShelves.lazy.compactMap { $0.items.first(where: { $0.id == id }) }.first
  }

  /// - Parameter knownItem: the listing's copy of the item, where the caller has one.
  ///   The page draws its hero from it at once and fills in what only the details call
  ///   knows (seasons, the episode on Play) in place (`MediaItemView.paintsPage`).
  init(mediaItemId: Int,
       knownItem: MediaItem? = nil,
       itemsService: VideoContentService,
       downloadManager: DownloadManager<DownloadMeta>,
       linkProvider: NavigationLinkProvider,
       errorHandler: ErrorHandler,
       actionsService: UserActionsService = AppContext.shared.actionsService,
       metadataService: MetadataService = AppContext.shared.metadataService,
       contentStore: ContentStore = AppContext.shared.contentStore,
       collectionsService: CollectionsService = AppContext.shared.collectionsService,
       libraryState: MediaLibraryStore = AppContext.shared.libraryState) {
    self.itemsService = itemsService
    self.mediaItemId = mediaItemId
    self.linkProvider = linkProvider
    self.errorHandler = errorHandler
    self.downloadManager = downloadManager
    self.actionsService = actionsService
    self.metadataService = metadataService
    self.contentStore = contentStore
    self.collectionsService = collectionsService
    self.libraryState = libraryState
    // Only the card can tell us this is episodic before the details call answers, and
    // only for episodic items is `nolinks=1` worth it (a film's link block is small, and
    // its `Video` is a struct we would have to write back through the item).
    self.excludeLinksOnFetch = FeatureFlags.seriesDetailsWithoutLinks && (knownItem?.isEpisodicType ?? false)
    let external = ExternalTitle(itemID: mediaItemId)
    self.external = external
    self.usesTitleCard = FeatureFlags.titleCardMetadata && external == nil
    switch libraryState.userVote(itemId: mediaItemId) {
    case true: myVote = .up
    case false: myVote = .down
    case nil: break
    }
    if let knownItem {
      self.mediaItem = knownItem
      if external == nil { AppContext.shared.localProgressStore.cacheItem(knownItem) }
      // Follow is a series' alone; a film has bookmarks (user's call, 2026-10-03).
      let reported = ViewerState(reportedBy: knownItem)
      if let serverFollowing = reported.isFollowing {
        libraryState.seedWatchlistIfAbsent(itemId: knownItem.id, value: serverFollowing)
      }
      isInWatchlist = viewerState(of: knownItem).isFollowing ?? false
      isWatched = viewerState(of: knownItem).isWatched
    }
    // Out or not before the first frame: set later in `load()`, the hero drew «Где смотреть»
    // for a beat and its glyph lagged into «Открыть на TMDB» (Sasha, 2026-12-05).
    if let external { seedRelease(external) }
#if DEBUG
    // `-PIRATICDetailFixture`: TMDB stand-in on the first frame, so Follow can
    // be `defaultFocus` when it leads. The async metadata Task used to land
    // after Play already had focus, and the 2026-12-01 reclaim loops are gone.
    _ = applyLaunchedDetailFixtureMetadata()
#endif
    // Download chrome lives on `libraryState`; republish so the hero circle tracks
    // progress / downloaded without a second observer in the view.
    // Only changes that may concern this title: another title's download ticking used
    // to redraw this page several times a second.
    if PerfCounters.isOn {
      objectWillChange.sink { _ in PerfCounters.bump("model.change") }.store(in: &libraryCancellables)
    }
    let pageItemID = mediaItemId
    libraryState.changes
      .filter { $0 == nil || $0 == pageItemID }
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &libraryCancellables)
    // The player closing is a return to this page even when the page never left the
    // screen: the macOS player is its own window, and Picture in Picture ends long after
    // the route popped. Neither runs `onAppear`, so the hero kept «2 сер» and the rail its
    // old «Ещё 37м» (Sasha, 2026-11-22). One repaint when the session goes idle — no
    // progress subscription, so a hidden page is not redrawn on every player tick.
    // `stop` writes the final position before the session's `manager` turns nil.
    PlaybackSession.shared.$manager
      .map { $0 == nil }
      .removeDuplicates()
      .dropFirst()
      .filter { $0 }
      .sink { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.repaintFromLocalProgress()
          // The copy's progress lives on its own card; ask it again after a play.
          if !self.mediaItem.otherCopies.isEmpty {
            Task { await self.loadOtherCopies() }
          }
        }
      }
      .store(in: &libraryCancellables)
  }

  /// True when this page fetched its item with `nolinks=1` — episode links then arrive
  /// per episode, through `MediaLinksResolver`.
  private let excludeLinksOnFetch: Bool

  /// Set when this page is a title kino.pub does not have, opened by its TMDB id: no
  /// kino.pub call, no library, no player; Play is «Где смотреть».
  let external: ExternalTitle?

  var isExternal: Bool { external != nil }

  /// A title kino.pub does not have that is not out yet (TMDB's status and dates; until
  /// TMDB answers, a year ahead of this one): no ratings to look for, no «Где смотреть» —
  /// its Play opens TMDB instead (Sasha, 2026-11-30).
  @Published private(set) var isUnreleased = false

  /// Its release day, as the opener or TMDB named it: the hero's date for one not out yet.
  @Published private(set) var releaseDay: Date?

  /// In place of the year in the hero's facts, for a title not out yet: its day, its year,
  /// or «Скоро».
  var upcomingReleaseText: String? {
    guard isExternal, isUnreleased else { return nil }
    return ExternalTitle.upcomingLabel(day: releaseDay, year: mediaItem.year)
  }

  /// Try Again: the failure stays where it is, with a spinner under the button, until
  /// the details answer — not swapped for a loader and back.
  func retry() {
    guard !isRetrying else { return }
    isRetrying = true
    fetchData(keepingFailure: true)
  }

  func fetchData(keepingFailure: Bool = false) {
    if !keepingFailure {
      loadFailed = false
      loadError = nil
    }
#if DEBUG
    let keepFixtureMetadata = applyLaunchedDetailFixtureMetadata()
#else
    let keepFixtureMetadata = false
#endif
    if !keepFixtureMetadata {
      externalMetadataLoaded = false
    }
    moreFromDirector = []
    moreWithActor = []
    moreFromDirectorLoaded = false
    moreWithActorLoaded = false
    collectionShelves = []
    moreInGenre = []
    moreInGenreTitle = nil
    moreInGenreGenreIDs = []
    similarLoaded = false
    collectionsLoaded = false
    if let external {
      applyBookmarkState()
      followBookmarkFolders()
      loadExternalTitle(external)
      return
    }
    // Draw the library controls from what is already on disk, then correct them from
    // the payload below. The old version raced the details call from its own Task and
    // read `mediaItem.bookmarks` before it had arrived.
    applyBookmarkState()
    followBookmarkFolders()
    Task {
      do {
        let requestedAt = Date()
        var details = try await itemsService.fetchDetails(for: "\(mediaItemId)",
                                                          excludeLinks: excludeLinksOnFetch).item
        details.stampSeasons()
        // The other card's copy stays on screen until its own refresh below answers —
        // dropping it here blinked the version picker away on every return from the player.
        details.otherCopies = mediaItem.id == details.id ? mediaItem.otherCopies : []
        // The details land in one update with no animation: the hero's own morphs (caption,
        // facts line, button-row membership) are for changes on a page already settled. Run
        // as the card's hero turned into the title's, they drew the old and the new facts
        // lines and both button rows over each other for a quarter second (2026-11-30).
        withTransaction(\.disablesAnimations, true) {
          mediaItem = details
          payloadRequestedAt = requestedAt
          AppContext.shared.localProgressStore.cacheItem(mediaItem)
          contentStore.refreshRecord(with: mediaItem)
          isWatched = viewerState(of: mediaItem).isWatched
          applyBookmarkState()
          // Without this the hero's follow control opened as "not following" on every
          // visit, whatever the account actually had, and the first tap unfollowed.
          // Follow is a series' alone; a film has bookmarks (user's call, 2026-10-03).
          // The details are the server's word: they correct a mark seeded from a card or
          // left from another device, and lose only to a toggle made since they were asked.
          let reported = ViewerState(reportedBy: mediaItem)
          if let serverFollowing = reported.isFollowing {
            libraryState.reconcileWatchlist([mediaItem.id: serverFollowing], requestedAt: requestedAt)
          }
          isInWatchlist = viewerState(of: mediaItem).isFollowing ?? false
          seedVoteCounts()
          var reportedWatched: [MediaRef: Bool] = [
            mediaItem.titleRef: mediaItem.playbackAction == .playAgain
          ]
          for season in mediaItem.seasons ?? [] {
            for episode in season.episodes {
              reportedWatched[.episode(mediaItem.id, season: season.number,
                                       number: episode.number)] = episode.watched > 0
            }
          }
          libraryState.reconcileWatched(reportedWatched)
          // What the payload actually carried, so a "nothing plays" report can be told
          // apart from a link-resolution one without guessing.
          Logger.app.info(
            "details id=\(self.mediaItemId) nolinks=\(self.excludeLinksOnFetch) type=\(self.mediaItem.type) seasons=\(self.mediaItem.seasons?.count ?? 0) firstEpisodeFiles=\(self.mediaItem.seasons?.first?.episodes.first?.files.count ?? -1) videoFiles=\(self.mediaItem.videos?.first?.files.count ?? -1) trailer=\(self.mediaItem.trailerURL?.host ?? "none")"
          )
          itemLoaded = true
          loadFailed = false
          loadError = nil
          isRetrying = false
          repaintFromLocalProgress()
          identity = MediaIdentity(mediaItem: mediaItem)
        }
        // People shelves need credit names from the details payload — kick them
        // off as soon as we have them, in parallel with TMDB enrichment. The
        // collections only need the id, but they run here too so the genre floor
        // below them sees whether they found anything.
        Task {
          await loadCollectionShelves()
          await ensureSomethingRelated()
        }
        Task { await loadPeopleShelves() }
        Task { await loadOtherCopies() }
        await loadExternalMetadata()
        // Settled once the external metadata has answered too, and only after the update
        // that drew it: the original title, «в эфире» and the logo come from it, and it
        // landing under the hero's morphs was the doubled caption / facts line / button
        // row (`detailsSettled`).
        if !heroPhase.detailsSettled {
          Task { @MainActor [heroPhase] in heroPhase.detailsSettled = true }
        }
        // The "what's next" data lives on the latest season, not the first one —
        // and a long-running show should not fan out schedule fetches for every
        // published season (the rest load lazily when their tab is selected).
        if let lastSeason = mediaItem.seasons?.last?.number {
          await ensureSeasonSchedule(lastSeason)
        }
        episodeGridSettled = true
      } catch {
        Logger.app.error("Failed to load item \(self.mediaItemId): \(error)")
        loadError = error
        // The card's hero stays; the view puts the failure under it, not over it.
        loadFailed = true
        isRetrying = false
        externalMetadataLoaded = true
        episodeGridSettled = true
        moreFromDirectorLoaded = true
        moreWithActorLoaded = true
        collectionsLoaded = true
      }
    }
    Task {
      await loadSimilar()
      // Whichever query answers last is the one that fires the floor — every one of
      // them has to have answered before "nothing to recommend" is true.
      await ensureSomethingRelated()
    }
  }

  /// The film's other kino.pub card — its 3D copy, or the flat one of a 3D film — attached
  /// as versions (docs/engineering/film-copies.md). Which cards: the worker's title
  /// (`/v1/title?any=kinopub:`) plus any pair a list folded this session; each is fetched
  /// from kino.pub for its own videos and watch state, and kept only if it really is a copy.
  private func loadOtherCopies() async {
    let own = mediaItem
    guard !own.isEpisodicType, !own.isSeries else { return }
    var ids = FilmCopies.shared.copies(of: own.id)
    if let lookup = metadataService.catalogTitles, let title = await lookup.byKinopub(own.id) {
      ids.formUnion(title.kinopubIDs)
    }
    ids.remove(own.id)
    guard !ids.isEmpty else { return }
    let cards = await withTaskGroup(of: MediaItem?.self) { group in
      for id in ids.sorted().prefix(3) {
        group.addTask { [itemsService] in
          try? await itemsService.fetchDetails(for: "\(id)", excludeLinks: false).item
        }
      }
      var found: [MediaItem] = []
      for await card in group { if let card { found.append(card) } }
      return found
    }
    guard mediaItem.id == own.id else { return }
    let copies = mediaItem.attachingCopies(cards).otherCopies
    guard copies != mediaItem.otherCopies else { return }
    Logger.app.info("details id=\(own.id) copies=\(copies.map(\.mediaId))")
    mediaItem.otherCopies = copies
  }

  /// A title kino.pub does not have: the stand-in item is the page until TMDB answers, then
  /// carries TMDB's overview and IMDb id. kino.pub's shelves have nothing to ask by.
  private func loadExternalTitle(_ external: ExternalTitle) {
    itemLoaded = true
    loadFailed = false
    loadError = nil
    isRetrying = false
    moreFromDirectorLoaded = true
    moreWithActorLoaded = true
    collectionsLoaded = true
    similarLoaded = true
    seedRelease(external)
    identity = MediaIdentity(kinopubId: mediaItemId, imdb: nil, kinopoisk: nil,
                             title: mediaItem.localizedTitle, originalTitle: mediaItem.originalTitle,
                             year: mediaItem.year, isSeries: external.isSeries,
                             linkedTMDB: external.tmdbKey)
    Task { await loadExternalMetadata() }
  }

  /// How the opener dated the title (`ExternalTitle.releasedHints`, `undatedHints`), else a
  /// year ahead of this one: what the page draws until TMDB answers.
  private func seedRelease(_ external: ExternalTitle) {
    let unreleased = ExternalTitle.releasedHints[external.itemID].map { !$0 }
      ?? (ExternalTitle.undatedHints.contains(external.itemID)
          || mediaItem.year > Calendar.current.component(.year, from: Date()))
    if isUnreleased != unreleased { isUnreleased = unreleased }
    let day = ExternalTitle.releaseDayHints[external.itemID]
    if releaseDay != day { releaseDay = day }
  }

  /// MyShows' score and comments for one episode, numbered as TMDB / TVmaze number it.
  func myShowsEpisode(season: Int, episode: Int) async -> MyShowsEpisodeInfo? {
    guard let showID = externalMetadata.myShowsID, !externalMetadata.myShowsIsMovie else {
      Logger.app.info("myShowsEpisode s\(season)e\(episode): no MyShows id")
      return nil
    }
    let info = await metadataService.myShowsEpisode(showID: showID, season: season, episode: episode)
    Logger.app.info("myShowsEpisode show=\(showID) s\(season)e\(episode): \(info.map { "rating \($0.rating ?? 0)" } ?? "nil")")
    return info
  }

  /// Rotten Tomatoes' and Metacritic's scores of one episode, numbered as TMDB numbers it.
  func episodeSiteRatings(season: Int, episode: Int) async -> EpisodeSiteRatings? {
    guard let imdb = identity?.imdb ?? externalMetadata.linkedIMDb else { return nil }
    return await metadataService.episodeSiteRatings(seriesIMDb: imdb, season: season, episode: episode,
                                                    kinopub: isExternal ? nil : mediaItemId)
  }

  /// soap4.me's score for one episode, numbered as TMDB / TVmaze number it.
  func soap4meEpisode(season: Int, episode: Int) async -> Soap4meEpisodeInfo? {
    guard let sid = externalMetadata.soap4meID else { return nil }
    return await metadataService.soap4meEpisode(sid: sid, season: season, episode: episode)
  }

  /// Whether this series can play from soap4.me: soap4.me carries it and this device holds
  /// the worker's admin token (the stream is the owner's paid account, Sasha 2026-11-29).
  var canPlayFromSoap4me: Bool {
    externalMetadata.soap4meID != nil && WorkerImageAdminTokenStore.isConfigured
  }

  private func loadSoap4meFiles() {
    guard canPlayFromSoap4me, let sid = externalMetadata.soap4meID else {
      soap4meFiles = [:]
      return
    }
    Task { @MainActor [metadataService] in
      let files = await metadataService.soap4meFiles(sid: sid)
      guard externalMetadata.soap4meID == sid else { return }
      soap4meFiles = files
    }
  }

  /// One episode from soap4.me, as a video our player opens (trailer mode: it reports
  /// nothing to kino.pub; its progress goes to soap4.me, and it opens where soap4.me says
  /// the viewer stopped). `eid` is a file picked in the menu, which is remembered; without
  /// one, the remembered voice and quality (`Soap4meSource.pick`), else the worker's best.
  /// Numbered as TMDB / TVmaze number it.
  func soap4mePlay(season: Int, episode: Int, eid: Int? = nil) async -> ExternalVideo? {
    guard let sid = externalMetadata.soap4meID, let token = WorkerImageAdminTokenStore.token else { return nil }
    let files = soap4meFiles[Soap4meSource.episodeKey(season: season, episode: episode)] ?? []
    let defaults = UserDefaults.standard
    if let eid, let picked = files.first(where: { $0.eid == eid }) {
      defaults.set(picked.translate, forKey: Self.soap4meTranslateKey)
      defaults.set(picked.quality, forKey: Self.soap4meQualityKey)
    }
    let chosen = eid ?? Soap4meSource.pick(files, translate: defaults.object(forKey: Self.soap4meTranslateKey) as? Int,
                                           quality: defaults.object(forKey: Self.soap4meQualityKey) as? Int)?.eid
    guard let playback = await metadataService.soap4mePlayback(sid: sid, season: season, episode: episode,
                                                               eid: chosen, adminToken: token) else { return nil }
    let number = String(format: "S%02dE%02d", season, episode)
    let name = playback.title.map { "\(number) \($0)" } ?? number
    return ExternalVideo(titleID: mediaItem.id, titleName: mediaItem.displayTitle, name: name,
                         streamURL: playback.streamURL, userAgent: nil, sourceKey: "soap4me-\(playback.eid)",
                         isHLS: false,
                         resumeAt: playback.startFrom > 0 ? TimeInterval(playback.startFrom) : nil,
                         progressKey: Soap4meSource.progressKey(sid: sid, season: season, episode: episode,
                                                                eid: playback.eid),
                         pageURL: soap4mePageURL)
  }

  /// Whether «Где смотреть»'s soap4.me card plays this film here: soap4.me carries it (its
  /// offer is listed) and this device holds the worker's admin token.
  /// kino.pub's card on «Где смотреть»: the hero's Play target, where the title has videos here.
  var kinoPubWatchEntry: KinoPubWatchEntry? {
    guard !isExternal, !(mediaItem.videos ?? []).isEmpty || !(mediaItem.seasons ?? []).isEmpty else { return nil }
    let target: any PlayableItem
    if let (season, episode) = mediaItem.primaryEpisode {
      target = episode.stamped(season: season.number, mediaId: season.mediaId, seriesTitle: mediaItem.displayTitle)
    } else {
      target = mediaItem
    }
    return KinoPubWatchEntry(route: linkProvider.player(for: target), item: target)
  }

  func playsSoap4meInApp(_ offer: WatchOffer) -> Bool {
    offer.provider.id == "soap4me" && !mediaItem.isSeries && WorkerImageAdminTokenStore.isConfigured
  }

  /// The film from soap4.me as a video our player opens: from where soap4.me says the viewer
  /// stopped, its progress going back there (Sasha, 2026-11-30: «делаем всё … внутри»).
  func soap4mePlayMovie() async -> ExternalVideo? {
    guard !mediaItem.isSeries, let token = WorkerImageAdminTokenStore.token,
          let playback = await metadataService.soap4meMoviePlayback(imdb: identity?.imdb, kp: identity?.kinopoisk,
                                                                   adminToken: token) else { return nil }
    return ExternalVideo(titleID: mediaItem.id, titleName: mediaItem.displayTitle, name: "soap4.me",
                         streamURL: playback.streamURL, userAgent: nil, sourceKey: "soap4me-movie-\(playback.id)",
                         isHLS: false, resumeAt: playback.startFrom > 0 ? playback.startFrom : nil,
                         progressKey: Soap4meSource.movieProgressKey(id: playback.id),
                         pageURL: soap4mePageURL)
  }

  /// The show's page on soap4.me, as its score links it: what the player's Share hands out
  /// for a soap4.me video. Nil (the title's own page then) when soap4.me gave none.
  private var soap4mePageURL: URL? {
    externalMetadata.externalRatings.first { $0.kind == .soap4me }?.url
  }

  // MARK: Filmix

  /// Finds the title on Filmix (worker, strict match) and reads its voices as a guest.
  /// Only explicit playback uses the saved account token. A miss leaves `filmixPost` nil.
  private func loadFilmix() {
    filmixPost = nil
    Task { @MainActor [weak self] in
      guard let self, let post = await self.fetchFilmixPost() else { return }
      self.filmixPost = post
    }
  }

  /// Asks the worker for this title's Filmix id and Filmix for its voices, as a guest. Nil
  /// when Filmix does not carry the title surely, or the page moved to another meanwhile.
  private func fetchFilmixPost() async -> FilmixPost? {
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled, let identity, identity.year > 0,
          let base = BundleConfiguration().tmdbProxyBaseURL.flatMap(URL.init(string:)) else { return nil }
    let key = identity.filmixKey
    guard let entry = await FilmixClient.lookup(
      base: base, imdb: identity.imdb, kinopoisk: identity.kinopoisk,
      nameRu: identity.title, nameOriginal: identity.originalTitle, year: identity.year,
      isSeries: identity.isSeries, runtime: identity.runtimeMinutes) else { return nil }
    let post = try? await FilmixClient.post(id: entry.id, token: nil, deviceID: FilmixAccount.deviceID)
    guard self.identity?.filmixKey == key, let post, !post.isEmpty else { return nil }
    return post
  }

  /// The voices Filmix offers for a film, or an episode (TMDB / TVmaze numbering), Russian
  /// first (Filmix lists Ukrainian ones beside them).
  func filmixFiles(season: Int? = nil, episode: Int? = nil) -> [FilmixFile] {
    guard let post = filmixPost else { return [] }
    let files = if let season, let episode { post.files(season: season, episode: episode) } else { post.movie }
    return files.filter { !$0.isUkrainian } + files.filter(\.isUkrainian)
  }

  /// What one `filmixPlay` call gave: the video, or why not (nil: the generic «не отдал»).
  struct FilmixPlayOutcome {
    var video: ExternalVideo?
    var failure: String?
    /// As the episode rail's `filmixPlay` closure gives it.
    var pair: (video: ExternalVideo?, failure: String?) { (video, failure) }
  }

  /// A film or an episode from Filmix as a video our player opens (trailer mode: nothing is
  /// reported to kino.pub). `translation` is a voice picked in the menu, which is remembered;
  /// without one, the remembered voice, else Filmix's first Russian one. Links are asked
  /// again here: Filmix issues them per request. Quality: the best this account plays (480p
  /// without an account, 720 with one, all with PRO).
  ///
  /// The file is checked before the player gets it: Filmix's CDN answers 429 for a file it
  /// limits for this address (per file, not per host: on one host some voices answer 206,
  /// others 429 for up to 10 h), which AVPlayer only shows as a timeout. Without a picked
  /// voice the next voice is tried (at most four checks), only on 429: a check that merely
  /// failed (no answer, another status) doesn't veto the file, which goes to the player as
  /// before.
  func filmixPlay(season: Int? = nil, episode: Int? = nil, translation: String? = nil) async -> FilmixPlayOutcome {
    guard let id = filmixPost?.id else { return FilmixPlayOutcome() }
    let defaults = UserDefaults.standard
    if let translation { defaults.set(FilmixFile.voiceKey(translation), forKey: Self.filmixVoiceKey) }
    // The limit that goes with the token the links are asked with (a sign-in may finish meanwhile).
    let limit = FilmixAccount.shared.qualityLimit
    guard let fresh = try? await FilmixClient.post(id: id, token: FilmixAccount.storedToken,
                                                   deviceID: FilmixAccount.deviceID) else { return FilmixPlayOutcome() }
    filmixPost = fresh
    // Only files this account may play: above the limit Filmix serves a placeholder.
    let files = filmixFiles(season: season, episode: episode).filter { $0.best(upTo: limit) != nil }
    let wanted = translation.map(FilmixFile.voiceKey) ?? defaults.string(forKey: Self.filmixVoiceKey)
    guard let first = files.first(where: { FilmixFile.voiceKey($0.translation) == wanted }) ?? files.first else {
      return FilmixPlayOutcome()
    }
    func video(_ file: FilmixFile, _ url: URL) -> ExternalVideo {
      var name = "Filmix · \(file.displayName)"
      if let season, let episode { name = String(format: "S%02dE%02d", season, episode) + " · " + file.displayName }
      return ExternalVideo(titleID: mediaItem.id, titleName: mediaItem.displayTitle, name: name,
                           streamURL: url, userAgent: nil,
                           sourceKey: "filmix-\(id)-\(season ?? 0)-\(episode ?? 0)-\(FilmixFile.voiceKey(file.translation))",
                           isHLS: false, pageURL: fresh.pageURL)
    }
    // A picked voice is played or reported, never swapped for another.
    let candidates = translation != nil ? [first] : [first] + files.filter { $0 != first }
    var limited = false
    var retryAfter: TimeInterval?
    var checks = 0
    for file in candidates where checks < 4 {
      guard let quality = file.best(upTo: limit), let url = file.url(quality: quality) else { continue }
      checks += 1
      switch await FilmixClient.check(url) {
      case .ok:
        return FilmixPlayOutcome(video: video(file, url))
      case let .rateLimited(seconds):
        limited = true
        if let seconds, seconds > 0, seconds <= 7 * 86_400 { retryAfter = min(retryAfter ?? seconds, seconds) }
      case .failed:
        // No verdict: the player gets the file, as before the check.
        return FilmixPlayOutcome(video: video(file, url))
      }
    }
    return FilmixPlayOutcome(failure: limited ? Self.filmixRateLimitedText(retryAfter: retryAfter) : nil)
  }

  private static func filmixRateLimitedText(retryAfter: TimeInterval?) -> String {
    guard let retryAfter, retryAfter > 0 else { return String(localized: "MediaItem_FilmixRateLimited") }
    let wait = Swift.Duration.seconds(max(60, retryAfter))
      .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 1, fractionalPart: .hide(rounded: .up)))
    return String(format: String(localized: "MediaItem_FilmixRateLimitedFor"), wait)
  }

  // MARK: Other sources of one film or episode

  /// The sources besides kino.pub this app plays a film (nil numbers) or an episode (TMDB /
  /// TVmaze numbering) from, in the order they are offered: Filmix, soap4.me. Only where the
  /// source really lists that episode — the episode's magnifying glass and the player's
  /// failure alert offer it (Sasha, 2026-12-11: «по конкретной серии … при нажатии на лупу»).
  func inAppSources(season: Int?, episode: Int?) -> [WatchProvider] {
    var sources: [WatchProvider] = []
    if !filmixFiles(season: season, episode: episode).isEmpty { sources.append(Self.filmixProvider) }
    if let season, let episode {
      if canPlayFromSoap4me,
         !(soap4meFiles[Soap4meSource.episodeKey(season: season, episode: episode)] ?? []).isEmpty {
        sources.append(Self.soap4meProvider)
      }
    } else if !mediaItem.isSeries, WorkerImageAdminTokenStore.isConfigured,
              watchOffers?.contains(where: { $0.provider.id == "soap4me" }) == true {
      sources.append(Self.soap4meProvider)
    }
    return sources
  }

  /// One of `inAppSources` as a video for our player (trailer mode), or why not (nil: the
  /// source's generic «не отдал»).
  func inAppVideo(source: String, season: Int?, episode: Int?) async -> (video: ExternalVideo?, failure: String?) {
    switch source {
    case "filmix":
      let outcome = await filmixPlay(season: season, episode: episode)
      return (outcome.video, outcome.failure ?? (outcome.video == nil ? String(localized: "MediaItem_FilmixPlayFailed") : nil))
    case "soap4me":
      let video: ExternalVideo?
      if let season, let episode {
        video = await soap4mePlay(season: season, episode: episode)
      } else {
        video = await soap4mePlayMovie()
      }
      return (video, video == nil ? String(localized: "MediaItem_Soap4mePlayFailed") : nil)
    default:
      return (nil, nil)
    }
  }

  /// One source's row in an episode's «Где смотреть» (the magnifying glass): asked live as
  /// the sheet opens, its status coming in on its own (Sasha, 2026-12-11: «искал бы
  /// постепенно опрашивая источники … статусы один за другим … не нужно заранее хранить»).
  struct EpisodeSourceRow: Identifiable, Equatable {
    enum Status: Equatable { case checking, available, missing }
    let provider: WatchProvider
    var status: Status
    var id: String { provider.id }
  }

  /// The episode the magnifying glass asked about, and its sources' rows.
  @Published private(set) var episodeSources: [EpisodeSourceRow] = []
  @Published private(set) var episodeSourcesNumbers: (season: Int, episode: Int)?
  private var episodeSourcesTasks: [Task<Void, Never>] = []

  static let kinoPubProvider = WatchProvider(id: "kinopub", name: "Кинопаб")

  /// Asks each source whether it has this episode (TMDB / TVmaze numbering), all at once,
  /// each row turning from a spinner into its answer as that source replies. Kinopub from the
  /// page itself; Filmix and soap4.me afresh, and what they answer also feeds their menus.
  func checkEpisodeSources(season: Int, episode: Int) {
    episodeSourcesTasks.forEach { $0.cancel() }
    episodeSourcesNumbers = (season, episode)
    var rows: [EpisodeSourceRow] = []
    if !isExternal {
      rows.append(EpisodeSourceRow(provider: Self.kinoPubProvider,
                                   status: kinoPubPlayable(season: season, episode: episode) == nil ? .missing : .available))
    }
    let asksFilmix = DetailsEnrichmentPreferences.metadataFetchingEnabled && identity != nil
    if asksFilmix { rows.append(EpisodeSourceRow(provider: Self.filmixProvider, status: .checking)) }
    let soapSID = canPlayFromSoap4me ? externalMetadata.soap4meID : nil
    if soapSID != nil { rows.append(EpisodeSourceRow(provider: Self.soap4meProvider, status: .checking)) }
    episodeSources = rows
    let episodeKey = Soap4meSource.episodeKey(season: season, episode: episode)
    // Separate tasks, not a task group: each row comes in on its own, and region-based
    // isolation rejected main-actor child tasks capturing the model (Xcode 26).
    let filmixTask: Task<Void, Never>? = asksFilmix ? Task { @MainActor [weak self] in
      guard let self else { return }
      let post = await self.fetchFilmixPost()
      guard !Task.isCancelled else { return }
      // The answer just received decides, not a post kept from the page's open.
      guard let post else { return self.setEpisodeSource("filmix", .missing) }
      self.filmixPost = post
      let has = !self.filmixFiles(season: season, episode: episode).isEmpty
      self.setEpisodeSource("filmix", has ? .available : .missing)
    } : nil
    let soapTask: Task<Void, Never>? = soapSID.map { sid in
      Task { @MainActor [weak self, metadataService] in
        let files = await metadataService.soap4meFiles(sid: sid)
        guard let self, !Task.isCancelled else { return }
        if !files.isEmpty, self.externalMetadata.soap4meID == sid { self.soap4meFiles = files }
        self.setEpisodeSource("soap4me", (files[episodeKey] ?? []).isEmpty ? .missing : .available)
      }
    }
    episodeSourcesTasks = [filmixTask, soapTask].compactMap { $0 }
  }

  private func setEpisodeSource(_ id: String, _ status: EpisodeSourceRow.Status) {
    guard let index = episodeSources.firstIndex(where: { $0.id == id }) else { return }
    episodeSources[index].status = status
  }

  /// An available row of the episode's sheet as something to play: kino.pub's episode in
  /// media mode, another source's video in trailer mode.
  func episodeSourcePlayable(_ id: String, season: Int, episode: Int) async
    -> (item: (any PlayableItem)?, mode: WatchMode, failure: String?) {
    if id == Self.kinoPubProvider.id {
      return (kinoPubPlayable(season: season, episode: episode), .media, nil)
    }
    let result = await inAppVideo(source: id, season: season, episode: episode)
    return (result.video, .trailer, result.failure)
  }

  static let filmixProvider = WatchProvider(id: "filmix", name: "Filmix")
  static let soap4meProvider = WatchProvider(id: "soap4me", name: "soap4.me")

  /// The player's failure alert for this title (`PlaybackAlternatives`): the other sources
  /// that have the film or episode that failed. kino.pub's episode is offered when another
  /// source failed and kino.pub has it.
  func playbackAlternatives(for failed: any PlayableItem) -> [PlaybackAlternatives.Alternative] {
    let external = failed as? ExternalVideo
    let failedSource = external.map { video -> String in
      if video.sourceKey.hasPrefix("filmix-") { return "filmix" }
      if video.sourceKey.hasPrefix("soap4me") { return "soap4me" }
      return "other"
    } ?? "kinopub"
    // A trailer or a YouTube clip is not the film: nothing to offer instead.
    guard failedSource != "other" else { return [] }
    // An episode whose official numbers are unknown offers nothing rather than another episode.
    let isEpisode = external.map { Self.episodeNumbers(of: $0) != nil } ?? (failed.metadata.season != nil)
    let numbers = officialNumbers(of: failed)
    guard !isEpisode || numbers != nil else { return [] }
    var list: [PlaybackAlternatives.Alternative] = []
    for provider in inAppSources(season: numbers?.season, episode: numbers?.episode)
    where provider.id != failedSource {
      let title = provider.id == "filmix" ? "MediaItem_FilmixPlay" : "MediaItem_Soap4mePlay"
      list.append(PlaybackAlternatives.Alternative(id: provider.id, title: title.localized) { [weak self] in
        guard let self else { return .failed(String(localized: "MediaItem_FilmixPlayFailed")) }
        let outcome = await self.inAppVideo(source: provider.id, season: numbers?.season, episode: numbers?.episode)
        if let video = outcome.video { return .play(video, .trailer) }
        return .failed(outcome.failure ?? "")
      })
    }
    if failedSource != "kinopub", let kinoPub = kinoPubPlayable(season: numbers?.season, episode: numbers?.episode) {
      list.append(PlaybackAlternatives.Alternative(id: "kinopub", title: String(localized: "MediaItem_KinoPubPlay")) {
        .play(kinoPub, .media)
      })
    }
    return list
  }

  /// kino.pub's own film or episode, when this page has it to play. `season` / `episode` are
  /// official (TMDB / TVmaze) numbers: kino.pub's block that is that episode is found through
  /// the episode grid's alignment (a block numbered 1 can be season 14).
  private func kinoPubPlayable(season: Int?, episode: Int?) -> (any PlayableItem)? {
    guard !isExternal else { return nil }
    if let season, let episode {
      for block in mediaItem.seasons ?? [] {
        for item in block.episodes {
          guard let schedule = self.schedule(for: item, in: block),
                schedule.seasonNumber == season, schedule.episodeNumber == episode else { continue }
          return item.stamped(season: block.number, mediaId: block.mediaId, seriesTitle: mediaItem.displayTitle)
        }
      }
      return nil
    }
    guard !mediaItem.isSeries, !(mediaItem.videos ?? []).isEmpty else { return nil }
    return mediaItem
  }

  /// The official (TMDB / TVmaze) season and episode a played item is: a Filmix or soap4.me
  /// video carries them, a kino.pub episode is mapped through the episode grid's alignment.
  /// Nil for a film, and for a kino.pub episode the grid has not placed.
  private func officialNumbers(of item: any PlayableItem) -> (season: Int, episode: Int)? {
    if item is ExternalVideo { return Self.episodeNumbers(of: item) }
    guard let season = item.metadata.season, let number = item.metadata.video,
          let block = mediaItem.seasons?.first(where: { $0.number == season }),
          let episode = block.episodes.first(where: { $0.number == number }),
          let schedule = schedule(for: episode, in: block) else { return nil }
    return (schedule.seasonNumber, schedule.episodeNumber)
  }

  /// The season and episode a failed item is: kino.pub's own numbers, or the ones a Filmix
  /// (`filmix-{id}-{s}-{e}-…`) or soap4.me (`soap4me/{sid}/{s}/{e}/{eid}`) video carries.
  /// Nil for a film.
  static func episodeNumbers(of item: any PlayableItem) -> (season: Int, episode: Int)? {
    if let video = item as? ExternalVideo {
      if video.sourceKey.hasPrefix("filmix-") {
        let parts = video.sourceKey.split(separator: "-", maxSplits: 4)
        guard parts.count >= 4, let season = Int(parts[2]), let episode = Int(parts[3]),
              season > 0, episode > 0 else { return nil }
        return (season, episode)
      }
      if let key = video.progressKey, key.hasPrefix("soap4me/") {
        let parts = key.split(separator: "/")
        guard parts.count >= 4, let season = Int(parts[2]), let episode = Int(parts[3]) else { return nil }
        return (season, episode)
      }
      return nil
    }
    guard let season = item.metadata.season, let episode = item.metadata.video else { return nil }
    return (season, episode)
  }

  /// The Filmix voice last picked (any title), as `FilmixFile.voiceKey`.
  private static let filmixVoiceKey = "filmixVoice"

  /// The voice-over kind and quality last picked for soap4.me (any series).
  private static let soap4meTranslateKey = "soap4meTranslate"
  private static let soap4meQualityKey = "soap4meQuality"

  /// TMDB's posters for a season, to look through from the season card's menu.
  func seasonPosters(_ seasonNumber: Int) async -> [URL] {
    guard let identity else { return [] }
    return await metadataService.seasonPosters(for: identity, season: seasonNumber)
  }

  /// TMDB's page of one season (its number on TMDB), for the Info popup's «Сезон» tab.
  func seasonDetails(_ seasonNumber: Int) async -> SeasonDetails? {
    guard let identity else { return nil }
    return await metadataService.seasonDetails(for: identity, season: seasonNumber)
  }

  /// TMDB's frames of one episode (TMDB / TVmaze numbering), for its Info sheet.
  func episodeStills(season: Int, episode: Int) async -> [URL] {
    guard let identity else { return [] }
    return await metadataService.episodeStills(for: identity, season: season, episode: episode)
  }

  /// Loads official episodes for the visible kino.pub season first. Year-titled or
  /// unmapped blocks fall back to the remaining TMDB seasons only when that tab opens —
  /// opening a multi-season title used to fetch every season × two languages up front.
  func ensureSeasonSchedule(_ kinoSeasonNumber: Int) async {
    Logger.metadata.debug("TMDB schedule tab s\(kinoSeasonNumber)")
    await ensureEpisodeGrid(preferringKinoSeason: kinoSeasonNumber)
  }

  func ensureEpisodeGrid(preferringKinoSeason kinoSeasonNumber: Int? = nil) async {
    guard let identity, externalMetadataLoaded else { return }
    if !usesTitleCard, identity.imdb == nil, identity.linkedTMDB == nil { return }

    if usesTitleCard {
      guard !didLoadEpisodeGrid else { return }
      didLoadEpisodeGrid = true
      let episodes = externalMetadata.schedule.keys.sorted()
        .flatMap { externalMetadata.schedule[$0] ?? [] }
      loadedOfficialSeasonNumbers = Set(episodes.map(\.seasonNumber))
      officialEpisodes = episodes
      applyEpisodeGridLabels(episodes)
      return
    }

    let preferred = kinoSeasonNumber ?? mediaItem.seasons?.last?.number
    let toFetch = officialSeasonsToFetch(forKinoSeason: preferred)
    // Nothing new and we already painted once — keep what we have.
    if toFetch.isEmpty {
      if !didLoadEpisodeGrid {
        didLoadEpisodeGrid = true
        applyEpisodeGridLabels(officialEpisodes)
      }
      return
    }

    // Flat TMDB + Production groups: schedules already remapped on the title card —
    // do not re-fetch /season/1 absolute numbers (24→54 under S1).
    if externalMetadata.usesEpisodeGroupSeasons,
       !externalMetadata.episodeGroupSchedule.isEmpty {
      let fresh = toFetch.sorted().flatMap { externalMetadata.episodeGroupSchedule[$0] ?? [] }
      Logger.metadata.info(
        "TMDB episode groups kinopub=\(self.mediaItemId) seasons=\(toFetch.sorted()) eps=\(fresh.count)"
      )
      loadedOfficialSeasonNumbers.formUnion(toFetch)
      officialEpisodes = Self.mergingOfficialEpisodes(officialEpisodes, fresh)
      didLoadEpisodeGrid = true
      applyEpisodeGridLabels(officialEpisodes)
      return
    }

    Logger.metadata.info(
      "TMDB episode grid kinopub=\(self.mediaItemId) fetch=\(toFetch.sorted()) prefer=\(preferred.map(String.init) ?? "nil")"
    )
    let fresh = await metadataService.episodeGrid(for: identity, seasons: Array(toFetch))
    // Nothing came (a failed fetch reads the same as an empty season): not recorded as
    // loaded, so the next ask for it (a rail drawn again) fetches it again.
    if !fresh.isEmpty || external == nil { loadedOfficialSeasonNumbers.formUnion(toFetch) }
    officialEpisodes = Self.mergingOfficialEpisodes(officialEpisodes, fresh)
    didLoadEpisodeGrid = true
    applyEpisodeGridLabels(officialEpisodes)
    // A page built from TMDB has no Kinopub load to settle the grid: its first season does.
    if external != nil, !episodeGridSettled { episodeGridSettled = true }
  }

  /// TMDB's episodes of one TMDB season kino.pub does not have (the rail's stand-ins for
  /// «4–7»): asked by its own number, never mapped through a kino.pub block.
  func ensureOfficialSeasonSchedule(_ seasonNumber: Int) async {
    guard let identity, externalMetadataLoaded,
          !loadedOfficialSeasonNumbers.contains(seasonNumber),
          requestedOfficialSeasons.insert(seasonNumber).inserted else { return }
    defer { requestedOfficialSeasons.remove(seasonNumber) }
    if usesTitleCard {
      // The title card brings every season at once.
      await ensureEpisodeGrid()
      return
    }
    if identity.imdb == nil, identity.linkedTMDB == nil { return }
    let fresh: [EpisodeSchedule]
    if externalMetadata.usesEpisodeGroupSeasons, !externalMetadata.episodeGroupSchedule.isEmpty {
      fresh = externalMetadata.episodeGroupSchedule[seasonNumber] ?? []
    } else {
      fresh = await metadataService.episodeGrid(for: identity, seasons: [seasonNumber])
    }
    guard !fresh.isEmpty else { return }
    loadedOfficialSeasonNumbers.insert(seasonNumber)
    officialEpisodes = Self.mergingOfficialEpisodes(officialEpisodes, fresh)
    applyEpisodeGridLabels(officialEpisodes)
  }

  /// TMDB season numbers still needed for this kino block. A mapped block loads one
  /// season. Unmapped / year-titled never loads every remaining summary — that was the
  /// 15-season hang on open (Sasha, 2026-11-14). Guess one season by episode count, or
  /// the same index when TMDB has it; otherwise wait for the next tab.
  private func officialSeasonsToFetch(forKinoSeason kinoNumber: Int?) -> Set<Int> {
    // TMDB's own seasons: the number is TMDB's.
    if external != nil {
      return Set([kinoNumber].compactMap { $0 }).subtracting(loadedOfficialSeasonNumbers)
    }
    var candidates: [Int] = []
    if let kinoNumber, let tmdb = tmdbSeasonNumber(forKinoSeason: kinoNumber) {
      candidates = [tmdb]
    } else if let kinoNumber {
      let summaries = externalMetadata.seasonSummaries.map {
        (number: $0.seasonNumber, episodeCount: $0.episodeCount)
      }
      candidates = TMDBSeasonMatch.unmappedSeasonCandidates(
        kinoNumber: kinoNumber,
        kinoEpisodeCount: kinoSeason(for: kinoNumber)?.episodes.count,
        summaries: summaries)
    }
    return Set(candidates).subtracting(loadedOfficialSeasonNumbers)
  }

  private func applyEpisodeGridLabels(_ episodes: [EpisodeSchedule]) {
    let alignment = KinoEpisodeGrid.alignment(seasons: mediaItem.seasons ?? [], official: episodes)
    var labels: [Int: Int] = [:]
    var byBlock: [Int: [EpisodeSchedule]] = [:]
    var claimed = Set<Int>()
    for season in mediaItem.seasons ?? [] {
      // Never write a year into Play / chip labels.
      if let shown = alignment.displaySeason(blockID: season.id, titledNumber: season.titleSeasonNumber),
         !Season.isCalendarYear(shown),
         claimed.insert(shown).inserted {
        labels[season.id] = shown
      } else {
        let fallback = KinoPubMediaMapping.seasonNumber(season)
        if claimed.insert(fallback).inserted {
          labels[season.id] = fallback
        }
      }
      let matched = Set(alignment.hits.filter { $0.kino.blockID == season.id }.map(\.official.season))
      guard matched.count == 1, let seasonNumber = matched.first else { continue }
      byBlock[season.number] = alignment.official
        .filter { $0.season == seasonNumber }
        .map(KinoEpisodeGrid.schedule)
    }
    seasonLabels = labels
    seasonSchedules = byBlock
    Logger.metadata.info(
      "TMDB episode grid result episodes=\(episodes.count) labels=\(labels.count) loaded=\(self.loadedOfficialSeasonNumbers.sorted())"
    )
  }

  private static func mergingOfficialEpisodes(_ existing: [EpisodeSchedule],
                                              _ fresh: [EpisodeSchedule]) -> [EpisodeSchedule] {
    guard !existing.isEmpty else { return fresh }
    func key(_ episode: EpisodeSchedule) -> String {
      "\(episode.seasonNumber):\(episode.episodeNumber):\(episode.name ?? "")"
    }
    let refreshed = Set(fresh.map(key))
    return existing.filter { !refreshed.contains(key($0)) } + fresh
  }

  private func kinoSeason(for number: Int) -> Season? {
    mediaItem.seasons?.first(where: { $0.number == number })
  }

  /// The rule itself is `TMDBSeasonMatch`, shared with the player.
  private func tmdbSeasonNumber(forKinoSeason kinoNumber: Int) -> Int? {
    guard let kinoSeason = kinoSeason(for: kinoNumber) else { return nil }
    return TMDBSeasonMatch.tmdbSeason(
      kinoNumber: kinoNumber,
      titleNumber: kinoSeason.titleSeasonNumber,
      tmdbSeasons: Set(externalMetadata.seasonSummaries.map(\.seasonNumber)))
  }

  func schedule(for episode: Episode, in season: Season) -> EpisodeSchedule? {
    let alignment = KinoEpisodeGrid.alignment(seasons: mediaItem.seasons ?? [], official: officialEpisodes)
    guard let hit = alignment.hit(blockID: season.id, number: episode.number) else { return nil }
    var schedule = KinoEpisodeGrid.schedule(hit.official)
    // The grid's match carries TMDB's fields only: IMDb's score (laid over the official list)
    // comes from that row, for the hero's episode line.
    if let row = officialEpisodes.first(where: {
      $0.seasonNumber == schedule.seasonNumber && $0.episodeNumber == schedule.episodeNumber && $0.imdbRating != nil
    }) {
      schedule.imdbRating = row.imdbRating
      schedule.imdbVotes = row.imdbVotes
    }
    return schedule
  }

  /// Pictures and metadata cached for this title only. The catalog row stays.
  /// The hero reads ``localCacheEpoch`` and loads the pictures again.
  @MainActor
  func resetLocalCache() async {
    // The hero's own URLs too: they were latched when the page opened and can differ
    // from the ones built from the loaded item (no IMDb id before it painted).
    Artwork.remove(urls: localImageURLs() + Array(heroURLs.values))
    heroURLs = [:]
    artworkEdit += 1
    await MetadataCache.removeTitle(
      imdb: identity?.imdb,
      kinopoisk: mediaItem.kinopoisk,
      tmdbID: externalMetadata.tmdbId
    )
    // The worker title's ids («Перейти в») are kept six hours by the catalogue client.
    await metadataService.catalogTitles?.forget(kinopub: mediaItemId, tmdbKey: external?.tmdbKey)
    // A concert's music is keyed by its query, not a title id: drop it by name.
    if mediaItem.presentation.showsSetlist, let query = concertMusicQuery {
      await metadataService.concertMusic?.forget(query)
    }
    seasonSchedules = [:]
    officialEpisodes = []
    seasonLabels = [:]
    didLoadEpisodeGrid = false
    loadedOfficialSeasonNumbers = []
    localCacheEpoch += 1
    // What the page shows stays while it is asked again: the first, TMDB-only step of the
    // reload used to wipe every score but IMDb and TMDB and draw them anew (Sasha 2026-12-06,
    // after a Title IDs save). The full answer replaces it as usual.
    refreshingFrom = externalMetadata
    await loadExternalMetadata()
    refreshingFrom = nil
  }

  /// The page's metadata before a reload (`resetLocalCache`), while that reload runs.
  private var refreshingFrom: TitleMetadata?

  /// A reload's partial step with what the page already showed under it, so scores and
  /// sections update in place rather than vanish and come back.
  private func interim(_ meta: TitleMetadata) -> TitleMetadata {
    // A relink to another TMDB title keeps nothing of the old one (its episode groups and
    // seasons would stand in for the new match's).
    guard let previous = refreshingFrom,
          meta.tmdbId == nil || previous.tmdbId == nil || meta.tmdbId == previous.tmdbId else { return meta }
    var meta = meta
    meta.merge(previous)
    return meta
  }

  @MainActor
  private func localImageURLs() -> [URL] {
    var urls: [URL] = []
    func add(_ string: String) {
      let resolved = CoverArtwork.resolve(url: string, kinopoiskID: mediaItem.kinopoisk)
      if let url = URL(string: resolved) { urls.append(url) }
      if resolved != string, let original = URL(string: string) { urls.append(original) }
    }
    for raw in [mediaItem.posters.small, mediaItem.posters.medium, mediaItem.posters.big,
                mediaItem.posters.wide, mediaItem.posters.wideURL] {
      if let raw, !raw.isEmpty { add(raw) }
    }
    for season in mediaItem.seasons ?? [] {
      for episode in season.episodes where !episode.thumbnail.isEmpty {
        add(episode.thumbnail)
      }
    }
    for video in mediaItem.videos ?? [] where !video.thumbnail.isEmpty {
      add(video.thumbnail)
    }
    let images = metadataService.images
    let artist = Self.concertArtist(of: mediaItem)
    if let logo = images.logo(kinopubID: mediaItem.id, imdb: mediaItem.imdb, width: ArtworkPixelWidth.logo,
                              artist: artist) {
      urls.append(logo)
    }
    if let backdrop = images.backdrop(kinopubID: mediaItem.id, imdb: mediaItem.imdb,
                                      width: ArtworkPixelWidth.backdrop, artist: artist) {
      urls.append(backdrop)
    }
    if let logo = externalMetadata.titleLogoURL { urls.append(logo) }
    if let poster = externalMetadata.artwork.poster { urls.append(poster) }
    if let backdrop = externalMetadata.backdropURL { urls.append(backdrop) }
    for member in externalMetadata.cast {
      if let photo = member.photo { urls.append(photo) }
    }
    for still in externalMetadata.stills {
      urls.append(still.url)
      if let preview = still.previewURL { urls.append(preview) }
    }
    for episodes in seasonSchedules.values {
      for episode in episodes {
        if let still = episode.still { urls.append(still) }
      }
    }
    return urls
  }

#if DEBUG
  /// `-PIRATICDetailFixture`: the stand-in TMDB card and episode dates, synchronously,
  /// so Follow can be the page's `defaultFocus` on the first paint. The usual
  /// `loadExternalMetadata` Task answers after Play already has focus, and the
  /// reclaim loops that used to move it were removed (Sasha, 2026-12-01).
  @discardableResult
  private func applyLaunchedDetailFixtureMetadata() -> Bool {
    guard let fixture = DetailFixture.launched, fixture.itemID == mediaItemId,
          mediaItem.id == fixture.itemID else { return false }
    identity = MediaIdentity(mediaItem: mediaItem)
    var meta = fixture.metadata
    let episodes = fixture.allSchedules
    if !episodes.isEmpty {
      var bySeason: [Int: [EpisodeSchedule]] = [:]
      for episode in episodes {
        bySeason[episode.seasonNumber, default: []].append(episode)
      }
      meta.schedule = bySeason
      officialEpisodes = episodes
      loadedOfficialSeasonNumbers = Set(episodes.map(\.seasonNumber))
      didLoadEpisodeGrid = true
      applyEpisodeGridLabels(episodes)
    }
    externalMetadata = meta
    externalMetadataLoaded = true
    episodeGridSettled = true
    return true
  }
#endif

  private func loadExternalMetadata() async {
    metadataLoadGeneration += 1
    let generation = metadataLoadGeneration
    sourceTrailers = []
    earlyMetadata = nil
    let started = ContinuousClock().now
    defer {
      if generation == metadataLoadGeneration {
        externalMetadataLoaded = true
      }
    }
#if DEBUG
    if applyLaunchedDetailFixtureMetadata() { return }
#endif
    seedWatchSearch()
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled else {
      Logger.metadata.info("metadata skip kinopub=\(self.mediaItemId): Settings › Details off")
      concertMusicSettled = true
      return
    }
    // Needs only kino.pub's own fields, so it does not wait for the other sources. Off with
    // Settings › Details, like every other outside source.
    Task { [weak self] in await self?.loadConcertMusic(generation: generation) }
    Task { [weak self] in await self?.loadCatalogIDs(generation: generation) }
    guard let identity else {
      Logger.metadata.info("metadata skip kinopub=\(self.mediaItemId): no identity")
      return
    }
    if let external {
      await loadExternalTitleMetadata(identity, external: external, generation: generation, started: started)
      return
    }
    let meta: TitleMetadata
    if usesTitleCard {
      Logger.metadata.info("title card fetch kinopub=\(self.mediaItemId)")
      meta = await metadataService.titleCardMetadata(for: identity)
    } else {
      do {
        // From kino.pub's own ids each time, so a relink in Title IDs is read again.
        var asking = MediaIdentity(mediaItem: mediaItem)
        if asking.imdb == nil, let linked = await metadataService.linkedIdentity(for: asking) {
          asking = linked
        }
        guard asking.imdb != nil || asking.linkedTMDB != nil else {
          Logger.metadata.info("TMDB skip kinopub=\(self.mediaItemId): no imdb id, nothing linked")
          return
        }
        Logger.metadata.info(
          "TMDB metadata fetch kinopub=\(self.mediaItemId) imdb=\(asking.imdb ?? "nil") linked=\(asking.linkedTMDB ?? "nil") series=\(asking.isSeries) title=\(asking.title)"
        )
        var found = await stagedMetadata(for: asking, generation: generation)
        // TMDB does not know this IMDb id; the worker may hold the TMDB id itself.
        if found.tmdbId == nil, asking.linkedTMDB == nil,
           let linked = await metadataService.linkedIdentity(for: asking), linked.linkedTMDB != nil {
          asking = linked
          found = await stagedMetadata(for: linked, generation: generation)
        }
        guard generation == metadataLoadGeneration else { return }
        self.identity = asking
        if (mediaItem.imdb ?? 0) <= 0 { found.linkedIMDb = asking.imdb }
        meta = found
      }
    }
    guard generation == metadataLoadGeneration else { return }
    let early = earlyMetadata
    // When the page was drawn from the early step: the stragglers after it held nothing.
    let drawnMilliseconds = early == nil ? nil : earlyDrawnMilliseconds
    earlyMetadata = nil
    externalMetadata = withConcertRatings(meta)
    // Drawn early already: only what the late sources changed is asked again.
    if early == nil || early?.trailers != meta.trailers {
      Task { [weak self] in await self?.checkTitlePageVideos(meta, generation: generation) }
    }
    if early == nil || early?.tmdbId != meta.tmdbId {
      Task { [weak self] in await self?.loadWatchOffers(meta, generation: generation) }
    }
    Task { [weak self] in await self?.loadCharacters(meta, generation: generation) }
    externalMetadataLoaded = true
    var times = metadataPathMilliseconds
    times[usesTitleCard] = MetadataTiming.milliseconds(since: started)
    metadataPathMilliseconds = times
    let resultLine = "metadata result path=\(self.usesTitleCard ? "v2" : "tmdb") kinopub=\(self.mediaItemId) ms=\(times[self.usesTitleCard] ?? -1) tmdbId=\(meta.tmdbId.map(String.init) ?? "nil") cast=\(meta.cast.count) photos=\(meta.cast.filter { $0.photo != nil }.count) drawn=\(drawnMilliseconds.map(String.init) ?? "end") logo=\(self.heroLogoURL?.absoluteString ?? "nil") next=\(meta.nextEpisode.map { "S\($0.seasonNumber)E\($0.episodeNumber)" } ?? "nil") status=\(meta.status ?? "nil")"
    // `logo=` is the hero's own picture (the worker's sized route), not TMDB's w500 copy.
    if (drawnMilliseconds ?? times[usesTitleCard] ?? 0) >= MetadataService.slowLoadMilliseconds {
      // An error, so a slow page stands out in Xcode's console; «metadata SLOW» or
      // «metadata timing» above says which source held it.
      Logger.metadata.error("\(resultLine, privacy: .public) SLOW")
    } else {
      Logger.metadata.info("\(resultLine, privacy: .public)")
    }
    // Visible / continue-target season only — not every TMDB season on first open
    // (eager 168KB did not help lag; Sasha, 2026-11-14). Prefer what Play opens.
    let prefer = mediaItem.primaryEpisode?.season.number
      ?? mediaItem.seasons?.first?.number
    if let prefer {
      await ensureSeasonSchedule(prefer)
    }
    // After the grid: the skip times ask in the official numbering, from the same cached calls.
    // Nothing plays on a title kino.pub does not have.
    guard external == nil else { return }
    let item = mediaItem
    let preview = await SkipSegmentsPreview.load(for: item, service: metadataService)
    guard generation == metadataLoadGeneration else { return }
    skipPreview = preview
  }

  /// What the early step drew, while the late sources are still out; nil otherwise.
  private var earlyMetadata: TitleMetadata?

  /// How long a kino.pub title page waits for all its sources before it draws what is in
  /// and lets the rest join (MetadataService's early step). TMDB must be in either way.
  private static let metadataEarlyAfter: Double = 2

  /// Every source for a kino.pub title, drawn in at most two steps: what answered within
  /// `metadataEarlyAfter`, then everything. One slow source (douban 5.4 s, yandex 1.9 s,
  /// criticsLive 2.7 s on an iPad, 2026-12-02) held the whole page.
  private func stagedMetadata(for asking: MediaIdentity, generation: Int) async -> TitleMetadata {
    let began = ContinuousClock.now
    earlyDrawnMilliseconds = nil
    return await metadataService.metadata(
      for: asking, only: nil, excluding: [], base: nil,
      earlyAfter: Self.metadataEarlyAfter, earlyNeeds: [.tmdb]
    ) { [weak self] early in
      let drawn = MetadataTiming.milliseconds(since: began)
      await self?.showEarlyMetadata(early, asking: asking, generation: generation, drawnMilliseconds: drawn)
    }
  }

  /// When `showEarlyMetadata` drew the page, for the result line.
  private var earlyDrawnMilliseconds: Int?

  private func showEarlyMetadata(_ early: TitleMetadata, asking: MediaIdentity, generation: Int,
                                 drawnMilliseconds: Int) {
    // Without TMDB the caller asks again by the worker's ids; nothing to draw yet.
    guard generation == metadataLoadGeneration, early.tmdbId != nil else { return }
    earlyDrawnMilliseconds = drawnMilliseconds
    var early = early
    identity = asking
    if (mediaItem.imdb ?? 0) <= 0 { early.linkedIMDb = asking.imdb }
    earlyMetadata = early
    externalMetadata = withConcertRatings(interim(early))
    externalMetadataLoaded = true
    Task { [weak self] in await self?.checkTitlePageVideos(early, generation: generation) }
    Task { [weak self] in await self?.loadWatchOffers(early, generation: generation) }
    let prefer = mediaItem.primaryEpisode?.season.number ?? mediaItem.seasons?.first?.number
    if let prefer {
      Task { [weak self] in await self?.ensureSeasonSchedule(prefer) }
    }
  }

  /// «Где смотреть» again after its country changed (the header's menu, Settings).
  func reloadWatchOffers() {
    guard watchCountry != requestedWatchCountry, externalMetadataLoaded else {
      // Back on the country on screen: the request for the other one no longer matters.
      if watchCountry == requestedWatchCountry { watchOffersLoading = false }
      return
    }
    watchCountryChanged = true
    let meta = externalMetadata
    let generation = metadataLoadGeneration
    Task { [weak self] in await self?.loadWatchOffers(meta, generation: generation) }
  }

  /// Settings' country changed (the section header's menu): it wins over the popup's pick.
  func storedWatchCountryChanged() {
    pageWatchCountry = nil
    reloadWatchOffers()
  }

  /// A country picked in the popup's switch.
  func selectWatchCountry(_ code: String) {
    guard code != requestedWatchCountry else { return }
    pageWatchCountry = code
    reloadWatchOffers()
  }

  /// The popup opens on the IP address's country (Sasha, 2026-12-07), unless one was already
  /// picked on this page; no answer, Settings' country.
  func openWhereToWatch(ipCountry: String?) {
    guard pageWatchCountry == nil, let ipCountry else { return }
    selectWatchCountry(ipCountry)
  }

  /// Rutube and VK Видео: a search for the title in Russian, last (Sasha, 2026-11-29). Not on
  /// Apple TV, which has no browser to open a search page in.
  private func watchSearchOffers(country: String) -> [WatchOffer] {
    #if os(tvOS)
    return []
    #else
    // Every country: they open from abroad too (Sasha, 2026-12-01: «доступны и из ОАЭ»).
    guard let client = metadataService.whereToWatch else { return [] }
    let title = mediaItem.localizedTitle.isEmpty ? mediaItem.title : mediaItem.localizedTitle
    return client.searchOffers(title: title, year: mediaItem.year > 0 ? mediaItem.year : nil)
      .excluding(WhereToWatchPreferences.hiddenProviders)
    #endif
  }

  /// The search rows need only the title, so «Где смотреть» is there with the page; the worker's
  /// services join them as they come (Sasha, 2026-11-29: «зачем дожидаемся … все равно останутся
  /// рутуб и вк»).
  private func seedWatchSearch() {
    guard WhereToWatchPreferences.isEnabled, watchOffers == nil, !isUnreleased else { return }
    let seed = watchSearchOffers(country: requestedWatchCountry)
    if !seed.isEmpty {
      watchOffers = seed
      watchCountry = requestedWatchCountry
    }
  }

  /// A concert's music, asked with kino.pub's «Artist / Show», the year and the songs in
  /// order (Sasha, 2026-12-06). The rows keep their place while it comes: the cover slot is
  /// there from the first frame.
  /// What the worker is asked for a concert: kino.pub's title as the artist, the original
  /// title as the show, the set list's song names in order.
  private var concertMusicQuery: ConcertMusicQuery? {
    let artist = mediaItem.localizedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !artist.isEmpty else { return nil }
    let show = mediaItem.originalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    return ConcertMusicQuery(artist: artist,
                             show: show == artist ? nil : show,
                             year: mediaItem.year > 0 ? mediaItem.year : nil,
                             tracks: SetlistTrack.queryTitles(of: mediaItem))
  }

  private func loadConcertMusic(generation: Int) async {
    // After the details: a card's copy has no setlist yet.
    guard itemLoaded, mediaItem.presentation.showsSetlist else { return }
    guard let client = metadataService.concertMusic, let query = concertMusicQuery else {
      concertMusicSettled = true
      return
    }
    let music = await client.music(query)
    guard generation == metadataLoadGeneration else { return }
    if music != concertMusic { concertMusic = music }
    if !concertMusicSettled { concertMusicSettled = true }
    let scored = withConcertRatings(externalMetadata, published: true)
    if scored.externalRatings != externalMetadata.externalRatings { externalMetadata = scored }
  }

  /// The concert's record's critics beside the page's own scores (scout #108, Sasha
  /// 2026-12-06: «Альбомы: Metacritic, когда он есть»): its Metascore where the page has none
  /// of its own (a concert film keeps the film's). Discogs, MusicBrainz and the YouTube views
  /// stand in the music section, never as a star the concert did not get.
  /// `published`: `meta` is the page's own published copy, which may carry the album score
  /// added before; fresh title metadata never does, so its own Metascore is never taken out.
  private func withConcertRatings(_ meta: TitleMetadata, published: Bool = false) -> TitleMetadata {
    var meta = meta
    // The album's score added before (an earlier release) goes first, so it is never taken for
    // the page's own Metacritic.
    if let applied = appliedAlbumRating {
      if published { meta.externalRatings.removeAll { $0 == applied } }
      appliedAlbumRating = nil
    }
    guard let rating = concertMusic?.release?.metacriticRating,
          !meta.externalRatings.contains(where: { $0.kind == .metacritic && $0.value > 0 }) else { return meta }
    meta.externalRatings.removeAll { $0.kind == .metacritic }
    meta.externalRatings.append(rating)
    appliedAlbumRating = rating
    return meta
  }

  /// The album Metascore `withConcertRatings` put among the page's ratings, to take it back out.
  private var appliedAlbumRating: ExternalRating?

  /// Characters for an animated title only (`MediaPresentationProfile.showsCharacters`): the
  /// worker's (MAL + Shikimori for anime, TheTVDB otherwise), each voice matched to the
  /// cast; without them, TMDB's voice cast.
  private func loadCharacters(_ meta: TitleMetadata, generation: Int) async {
    guard mediaItem.presentation.showsCharacters, DetailsEnrichmentPreferences.isCharactersEnabled else { return }
    var found: [TitleCharacter] = []
    var trailers: [TrailerRef] = []
    if let client = metadataService.characters {
      let query = CharactersQuery(kinopub: mediaItemId,
                                  imdb: identity?.imdb ?? meta.linkedIMDb,
                                  mal: meta.malID ?? identity?.mal,
                                  isSeries: mediaItem.isSeries)
      let answer = await client.answer(query)
      found = answer?.characters ?? []
      trailers = answer?.trailers ?? []
    }
    guard generation == metadataLoadGeneration else { return }
    // MAL's PV and TheTVDB's trailers join «Трейлеры и видео» (Sasha, 2026-11-30). MAL names no
    // language: its PV is in the title's original one.
    let known = Set(meta.trailers.map(\.key))
    let extra = trailers.filter { !known.contains($0.key) }.map {
      TrailerRef(site: $0.site, key: $0.key, type: $0.type, official: $0.official,
                 language: $0.language ?? meta.originalLanguage, name: $0.name)
    }
    if !extra.isEmpty {
      sourceTrailers = extra
      await checkTitlePageVideos(meta, generation: generation)
    }
    let list = found.isEmpty ? TitleCharacter.fromVoiceCast(meta.cast) : TitleCharacter.matched(found, cast: meta.cast)
    if list != characters { characters = list }
  }

  /// A title kino.pub does not have, in two steps (Sasha, 2026-11-30: «так долго всё грузит»):
  /// TMDB alone by the id the page was opened with, drawn at once — text, picture ids, cast,
  /// trailers, «Где смотреть»; then the other sources with the IMDb id TMDB lists, over it.
  /// Those that only play kino.pub's files, or know only what kino.pub has, are not asked;
  /// a title not out yet asks none that rate or review (nothing to rate, and a title search
  /// matched «Аватар 5» to «Аватар: Пламя и пепел»).
  private func loadExternalTitleMetadata(_ identity: MediaIdentity, external: ExternalTitle,
                                         generation: Int, started: ContinuousClock.Instant) async {
    Logger.metadata.info("TMDB-only title fetch \(external.tmdbKey)")
    var asking = identity
    var tmdb = await metadataService.metadata(for: asking, only: [.tmdb], excluding: [], base: nil)
    guard generation == metadataLoadGeneration else { return }
    if asking.imdb == nil, let imdb = tmdb.tmdbIMDb {
      asking = asking.withLinked(imdb: imdb, tmdb: nil)
    }
    self.identity = asking
    tmdb.linkedIMDb = tmdb.linkedIMDb ?? asking.imdb
    // The list's dating, when the page was opened from one, stands: no button swap.
    let unreleased = ExternalTitle.releasedHints[external.itemID].map { !$0 }
      ?? ExternalTitle.isUnreleased(tmdb, year: mediaItem.year)
    if isUnreleased != unreleased { isUnreleased = unreleased }
    let day = ExternalTitle.releaseDayHints[external.itemID]
      ?? (external.isSeries ? tmdb.firstAirDate : (tmdb.releaseDate ?? tmdb.firstAirDate))
    if releaseDay != day { releaseDay = day }
    showExternalTitle(interim(tmdb), external: external, imdb: asking.imdb)
    // Only «Где смотреть» shows it, and a title not out yet has none.
    if !unreleased {
      Task { [weak self] in await self?.findOnKinoPub(external, generation: generation) }
    } else if kinoPubCatalogID != nil {
      kinoPubCatalogID = nil
    }
    if !unreleased {
      Task { [weak self] in await self?.loadWatchOffers(tmdb, generation: generation) }
    } else if watchOffers != nil {
      watchOffers = nil
    }
    Task { [weak self] in await self?.checkTitlePageVideos(tmdb, generation: generation) }
    externalMetadataLoaded = true
    let tmdbMilliseconds = MetadataTiming.milliseconds(since: started)

    var skipped = ExternalTitle.unaskedSources
    if unreleased { skipped.formUnion(ExternalTitle.unreleasedUnaskedSources) }
    skipped.insert(.tmdb)
    var all = await metadataService.metadata(for: asking, only: nil, excluding: skipped, base: tmdb)
    guard generation == metadataLoadGeneration else { return }
    all.linkedIMDb = all.linkedIMDb ?? asking.imdb
    showExternalTitle(all, external: external, imdb: asking.imdb)
    if all.trailers != tmdb.trailers {
      Task { [weak self] in await self?.checkTitlePageVideos(all, generation: generation) }
    }
    Task { [weak self] in await self?.loadCharacters(all, generation: generation) }
    var times = metadataPathMilliseconds
    times[false] = MetadataTiming.milliseconds(since: started)
    metadataPathMilliseconds = times
    let line = "metadata result path=tmdb-only \(external.tmdbKey) tmdbMs=\(tmdbMilliseconds) ms=\(times[false] ?? -1) unreleased=\(unreleased) imdb=\(asking.imdb ?? "nil") status=\(all.status ?? "nil")"
    Logger.metadata.info("\(line, privacy: .public)")
  }

  /// Whether kino.pub has the title, by its TMDB id in the worker's catalogue
  /// (`/v1/title?tmdb=`, the person page's lookup).
  private func findOnKinoPub(_ external: ExternalTitle, generation: Int) async {
    guard let lookup = metadataService.catalogTitles else { return }
    let found = await lookup.byTMDB([external.tmdbKey])?[external.tmdbKey]?.kinopubIDs.first
    guard generation == metadataLoadGeneration, found != kinoPubCatalogID else { return }
    kinoPubCatalogID = found
  }

  /// The stand-in item takes what TMDB (and after it Kinopoisk) say: the overview, in English
  /// when nobody wrote one in Russian, the runtime and the countries; the metadata goes out
  /// once per step. Nothing is written when nothing changed, so the page draws once a step.
  private func showExternalTitle(_ meta: TitleMetadata, external: ExternalTitle, imdb: String?) {
    let plot = meta.overview ?? meta.overviewEnglish ?? mediaItem.plot
    // The opener's names stand; TMDB's fill what it did not know — a page opened by a bare
    // name lost the original under the logo (Sasha, 2026-12-04: «Whalefall · США» → «США»).
    let names = ExternalTitle.names(seeded: (mediaItem.localizedTitle, mediaItem.originalTitle),
                                    localized: meta.localizedName, original: meta.originalName)
    let item = external.item(title: names.localized, originalTitle: names.original,
                             year: mediaItem.year > 0 ? mediaItem.year : nil,
                             posterURL: mediaItem.posters.big.isEmpty
                               ? meta.artwork.poster?.absoluteString : mediaItem.posters.big,
                             plot: plot, imdb: imdb, runtimeMinutes: meta.runtime,
                             countryCodes: meta.productionCountries,
                             genres: ExternalTitle.genres(meta))
    if item != mediaItem { mediaItem = item }
    if external.isSeries {
      let seasons = ExternalTitle.seasons(meta.seasonSummaries)
      if seasons != externalSeasons { externalSeasons = seasons }
    }
    externalMetadata = withConcertRatings(meta)
  }

  private func loadWatchOffers(_ meta: TitleMetadata, generation: Int) async {
    // A title kino.pub does not have asks whatever Settings say: its Play is this list.
    guard WhereToWatchPreferences.isEnabled || external != nil, !isUnreleased,
          let client = metadataService.whereToWatch,
          let identity else { return }
    let country = requestedWatchCountry
    let tmdb = meta.tmdbId.map { "\(identity.isSeries ? "tv" : "movie")/\($0)" } ?? identity.linkedTMDB
    let query = WatchQuery(tmdb: tmdb,
                           imdb: identity.imdb ?? meta.linkedIMDb,
                           kinopoisk: identity.kinopoisk,
                           kinopub: external == nil ? mediaItemId : nil,
                           title: identity.originalTitle.isEmpty ? identity.title : identity.originalTitle,
                           ru: mediaItem.localizedTitle.isEmpty ? nil : mediaItem.localizedTitle,
                           year: identity.year,
                           country: country,
                           near: WhereToWatchPreferences.near(for: country))
    // Another country picked: its search rows at once where it has them; otherwise the old
    // services stay until the new ones come, rather than a block that blinks out.
    if watchCountry != country {
      let seed = watchSearchOffers(country: country)
      if !seed.isEmpty { watchOffers = seed; watchCountry = country }
    }
    watchOffersLoading = true
    let found = await client.offers(query)
    guard generation == metadataLoadGeneration, country == requestedWatchCountry else { return }
    watchOffersLoading = false
    var offers = found ?? []
    let known = Set(offers.map(\.provider.id))
    offers += watchSearchOffers(country: country).filter { !known.contains($0.provider.id) }
    watchCountry = country
    guard found != nil || !offers.isEmpty else {
      if watchCountryChanged { watchOffers = [] }
      return
    }
    watchOffers = WhereToWatchPreferences.ordered(offers.excluding(WhereToWatchPreferences.hiddenProviders))
  }

  /// TVOE's trailers for a kino.pub title (`TVOETrailersClient`, cached a day). A title
  /// that is not on kino.pub has no TVOE match to ask by.
  private func tvoeTrailers() async -> [TrailerRef] {
    guard mediaItemId > 0, let client = metadataService.tvoeTrailers else { return [] }
    return await client.trailers(kinopub: mediaItemId)
  }

  private func checkTitlePageVideos(_ meta: TitleMetadata, generation: Int) async {
    let ordered = TrailerRef.forTitlePage(meta.trailers + sourceTrailers,
                                          appLanguage: Bundle.main.preferredLocalizations.first ?? "ru",
                                          originalLanguage: meta.originalLanguage)
    // TVOE's trailers (HLS, Russian audio, play in our player) lead, after kino.pub's own.
    let tvoe = await tvoeTrailers()
    guard generation == metadataLoadGeneration else { return }
    if ordered != videoCandidates {
      videoProbe?.cancel()
      videoProbe = nil
      videoCandidates = ordered
      videoChecked = 0
      videoAvailable = []
    }
    videoTVOE = tvoe
    publishTitlePageVideos()
    probeTitlePageVideosIfNeeded(generation: generation)
  }

  /// A card of «Трейлеры и видео» came on screen (`entryIndex` counts kino.pub's card): the
  /// YouTube videos up to a couple past it get their stills checked. Only what the rail
  /// shows is asked: a title can list 80+ videos, two or three fit on screen (Sasha,
  /// 2026-12-05: «нафига 12 если видно 4 максимум»).
  func titlePageVideoShown(_ entryIndex: Int) {
    let wanted = entryIndex + 1 + Self.titlePageVideosAhead
    guard wanted > videoWanted else { return }
    videoWanted = wanted
    probeTitlePageVideosIfNeeded(generation: metadataLoadGeneration)
  }

  /// Checked past the last card on screen; before the rail shows, the first ones.
  private static let titlePageVideosAhead = 2

  /// TMDB's YouTube videos in rail order, not yet all checked (`YouTubeThumbnailProbe`).
  private var videoCandidates: [TrailerRef] = []
  /// How many of `videoCandidates` are checked; `videoAvailable` the ones that stay.
  private var videoChecked = 0
  private var videoAvailable: [TrailerRef] = []
  private var videoTVOE: [TrailerRef] = []
  /// How many cards the rail wants ready: grows as it scrolls.
  private var videoWanted = 1 + MediaItemModel.titlePageVideosAhead
  private var videoProbe: Task<Void, Never>?

  /// Every video the header counts: the checked ones that stay, plus those not checked yet.
  @Published public private(set) var titlePageVideosTotal = 0
  /// The ones not checked yet, for the videos page, which checks them itself.
  var titlePageVideosPending: [TrailerRef] { Array(videoCandidates.dropFirst(videoChecked)) }

  private func probeTitlePageVideosIfNeeded(generation: Int) {
    let ready = videoTVOE.count + videoAvailable.count
    guard videoProbe == nil, ready < videoWanted, videoChecked < videoCandidates.count else { return }
    let end = min(videoCandidates.count, videoChecked + (videoWanted - ready))
    let batch = Array(videoCandidates[videoChecked..<end])
    let candidates = videoCandidates
    videoProbe = Task { [weak self] in
      let available = await YouTubeThumbnailProbe.available(batch)
      guard let self, generation == self.metadataLoadGeneration, candidates == self.videoCandidates,
            !Task.isCancelled else { return }
      self.videoChecked += batch.count
      self.videoAvailable += available
      self.videoProbe = nil
      self.publishTitlePageVideos()
      self.probeTitlePageVideosIfNeeded(generation: generation)
    }
  }

  private func publishTitlePageVideos() {
    let available = videoTVOE + videoAvailable
    let total = available.count + videoCandidates.count - videoChecked
    if titlePageVideosTotal != total { titlePageVideosTotal = total }
    guard available != titlePageVideos else { return }
    titlePageVideos = available
  }

  // MARK: - Actions

  /// Bookmark state, entirely from what the page already has: membership from the item
  /// payload (`bookmarks`) with the local store as the fallback, folder names from
  /// `BookmarkFoldersStore`. Opening a title costs no bookmarks request — neither
  /// `get-item-folders` nor the folder list, which only changes when the viewer
  /// creates or deletes one.
  /// Folder names for the hero's bookmark menu come from the shared store, restored from
  /// disk at launch — the page never asks the server for them. Following the store rather
  /// than copying it once means a folder created from a card menu on this same page shows
  /// up here too.
  ///
  /// Set up here, not in `init`: this model is built inside a view body
  /// (`RouteDestination.detailsView`), and a subscription that delivers its current value
  /// straight away publishes during that update — "Publishing changes from within view
  /// updates is not allowed". `fetchData()` runs from `.task`, off the update.
  private func followBookmarkFolders() {
    guard folderSubscription == nil else { return }
    folders = BookmarkFoldersStore.shared.folders
    folderSubscription = BookmarkFoldersStore.shared.$folders
      .dropFirst()
      .sink { [weak self] in self?.folders = $0 }
    // A move from the bottom banner, or a card menu on this page, changes the folders
    // without going through this model: the menu's checkmarks follow.
    membershipSubscription = NotificationCenter.default
      .publisher(for: .bookmarkMembershipDidChange)
      .compactMap { BookmarkFolderToggle.change(from: $0) }
      .receive(on: DispatchQueue.main)
      .sink { [weak self] change in
        guard let self, change.itemID == self.mediaItemId,
              change.folderIDs != self.folderIDsContainingItem else { return }
        self.folderIDsContainingItem = change.folderIDs
      }
  }

  /// Detail pages read the store and never poll; call once from the hero so a cold
  /// install still gets folder names for the multi-select menu.
  func ensureBookmarkFoldersLoaded() async {
    let loaded = await BookmarkFoldersStore.shared.ensureLoaded(using: itemsService)
      .recentlyUpdatedFirst()
    folders = loaded
  }

  private var folderSubscription: AnyCancellable?
  private var membershipSubscription: AnyCancellable?
  private var libraryCancellables = Set<AnyCancellable>()

  // MARK: - Local watch progress

  /// When the payload on this page was asked for. The server's positions are as of then.
  private var payloadRequestedAt = Date.distantPast

  /// Lays the player's local positions over the payload. Only what was written after the
  /// payload was requested counts: anything older the server has already seen through
  /// `marktime` and answered with, and the payload is the better source for it.
  ///
  /// Called from the page's `onAppear` (and, on macOS, when its window becomes key again)
  /// and when the player session ends, not from a progress subscription: the page stays
  /// mounted under the player, so `.task` does not run again when the player closes, and
  /// the rail kept the old checkmarks while the hero kept offering the episode just
  /// finished. Repainting on appear catches that without redrawing a hidden page on
  /// every ~10s player tick. Costs no request.
  func repaintFromLocalProgress() {
    guard itemLoaded else { return }
    let store = AppContext.shared.localProgressStore
    let changed = store.layPositions(over: &mediaItem, writtenAfter: payloadRequestedAt)
    guard changed else { return }
    store.updateSnapshot(for: mediaItemId) {
      store.layPositions(over: &$0, writtenAfter: payloadRequestedAt)
    }
    isWatched = viewerState(of: mediaItem).isWatched
  }

  /// What the viewer has done with this title: the payload's word, this device's on top.
  private func viewerState(of item: MediaItem) -> ViewerState {
    AppContext.shared.viewerState.state(for: item.titleRef, reported: ViewerState(reportedBy: item))
  }

  private func applyBookmarkState() {
    if external != nil {
      // A TMDB page is bookmarked on the device (`LocalBookmarkStore`), account or not.
      folderIDsContainingItem = LocalBookmarkStore.shared.contains(mediaItemId)
        ? [LocalBookmarkStore.folderID] : []
    } else if let bookmarks = mediaItem.bookmarks {
      let ids = Set(bookmarks.map(\.id))
      folderIDsContainingItem = ids
      BookmarkMembershipStore.shared.replace(itemID: mediaItemId, folderIDs: ids)
    } else {
      folderIDsContainingItem = BookmarkMembershipStore.shared.folderIDs(for: mediaItemId)
    }
  }

  /// Related items are a tail-end extra, so — like the bookmark state — a failure is
  /// logged and swallowed rather than thrown at the user over the artwork.
  private func loadSimilar() async {
    defer { similarLoaded = true }
    do {
      similarItems = try await itemsService.fetchSimilar(for: "\(mediaItemId)").items
    } catch {
      Logger.app.error("Failed to load similar items for \(self.mediaItemId): \(error)")
    }
  }

  /// The author shelf ("More by This Director" / "…These Creators") and "More with
  /// actor" — best-effort, same swallow-on-failure rule as `loadSimilar`. The author
  /// query covers every credited director at once; the actor one is the first billed
  /// name (community heuristic). Picked by
  /// Kinopoisk rating so the rail is a "best of" strip rather than upload order, then
  /// shown newest first — a filmography reads as a timeline, and "known for" ordering
  /// waits until we have a signal worth ranking on.
  /// Current title is always dropped; titles that land in both rails stay on the
  /// director shelf only so the pair doesn't repeat the same poster twice — by film,
  /// not by id, so the flat copy of a 3D entry counts as the same title.
  private func loadPeopleShelves() async {
    let policy = mediaItem.presentation.castShelf
    async let directorItems = fetchPeopleShelf(people: shelfAuthors)
    async let actorItems = fetchPeopleShelf(people: shelfCast, onlyType: policy.onlyType)
    let director = await directorItems
    let actor = await actorItems.preferringTypes(policy.preferredTypes)
    let directorFilms = Set(director.map(\.filmIdentity))
    moreFromDirector = director
    moreWithActor = actor.filter { !directorFilms.contains($0.filmIdentity) }
    moreFromDirectorLoaded = true
    moreWithActorLoaded = true
    await ensureSomethingRelated()
  }

  /// **One request per name, merged.** `/v1/items` matches `cast` / `director` on the
  /// credits field as written, so `director=A,B` matches nobody — a co-directed film
  /// has to ask twice. The union is collapsed by film, so the titles both of them
  /// worked on appear once.
  ///
  /// One card per film for the other reason too: kino.pub files the 3D encoding as its
  /// own entry under the same credits. Which copy survives follows the page — a 3D
  /// title keeps 3D company — and collapsing happens before the shelf is cut to length,
  /// so a duplicate never costs a slot.
  private func fetchPeopleShelf(people: [MediaPerson], onlyType: MediaType? = nil) async -> [MediaItem] {
    guard !people.isEmpty else { return [] }
    var merged: [MediaItem] = []
    for person in people {
      merged.append(contentsOf: await fetchPersonShelf(person: person, onlyType: onlyType))
    }
    let items = merged
      .collapsingFilmVariants(preferring3D: mediaItem.is3D)
    return Array(items.prefix(Self.peopleShelfLimit)).sortedNewestFirst()
  }

  private func fetchPersonShelf(person: MediaPerson, onlyType: MediaType?) async -> [MediaItem] {
      let filter = LibraryFilter(
        contentType: onlyType,
        sort: .year,
        person: person
      )
    do {
      let items = try await itemsService.fetchItems(filter: filter, page: nil, perPage: Self.shelfFetchSize).items
        .filter { $0.filmIdentity != mediaItem.filmIdentity }
      Logger.app.info(
        "credit shelf id=\(self.mediaItemId) \(person.role.rawValue)=\(person.name) items=\(items.count)"
      )
      return items
    } catch {
      Logger.app.error(
        "Failed to load \(person.role.rawValue) shelf for \(person.name): \(error)"
      )
      return []
    }
  }

  // MARK: - Collections and the genre floor

  /// The collections this title sits in, each as its own shelf. Editorial, so it is
  /// worth a request of its own — but capped, because every collection costs a second
  /// one to read what is in it.
  ///
  /// 🔎 The endpoint was captured from the PWA on its `api2/v1.1` branch and this asks
  /// our own host for the same path; the log line is what will tell us whether it
  /// answers at all. A failure is silence, like every other related shelf.
  private func loadCollectionShelves() async {
    defer { collectionsLoaded = true }
    do {
      let all = try await collectionsService.fetchCollections(forItem: mediaItemId)
      collectionAwards = KinopubAwardCollections.awards(collectionIDs: all.map(\.id))
      let collections = Array(all.prefix(Self.collectionShelfLimit))
      Logger.app.info("item collections id=\(self.mediaItemId) count=\(collections.count)")
      guard !collections.isEmpty else { return }
      var shelves: [CollectionShelf] = []
      for collection in collections {
        guard let items = try? await collectionsService.fetchCollection(id: collection.id).1 else {
          continue
        }
        let cards = items
          .filter { $0.filmIdentity != mediaItem.filmIdentity }
          .collapsingFilmVariants(preferring3D: mediaItem.is3D)
        guard !cards.isEmpty else { continue }
        shelves.append(CollectionShelf(collection: collection,
                                       items: Array(cards.prefix(Self.peopleShelfLimit))))
      }
      collectionShelves = shelves
    } catch {
      Logger.app.error("Failed to load collections for \(self.mediaItemId): \(error)")
    }
  }

  /// The floor, and **the last resort**: only when similar, both credit shelves and the
  /// collections have all come back with nothing does the page ask for more of the same
  /// type and genre. That is the normal state of a TV show, a concert or a stand-up set
  /// and the rare state of a film.
  ///
  /// It waits for every other shelf to have *answered* — not merely to be empty — or it
  /// would fire against `MediaItem.mock()` while the details are still in flight and
  /// recommend comedies on a page that turns out to be a concert.
  ///
  /// **The query is the web client's own genre page**: type, several genres
  /// (`genre=23,26` — mult + short), the country, and a `period` window, ordered by
  /// what was updated last. The point is what there is to watch *now*, not the all-time
  /// top of a genre.
  ///
  /// It asks up to three times, narrowest first, because a narrow query on a thin genre
  /// answers nothing and an empty shelf is the thing this whole mechanism exists to
  /// prevent: country + genres + this month → genres alone → the one genre that
  /// describes the title best.
  private func ensureSomethingRelated() async {
    guard itemLoaded, similarLoaded, collectionsLoaded,
          moreFromDirectorLoaded, moreWithActorLoaded else { return }
    guard moreInGenre.isEmpty,
          similarItems.isEmpty,
          moreFromDirector.isEmpty,
          moreWithActor.isEmpty,
          collectionShelves.isEmpty else { return }

    let profile = mediaItem.presentation
    let named = mediaItem.genres.filter { !($0.title ?? "").isEmpty }
    guard !named.isEmpty else { return }
    let signature = named.first { profile.signatureGenreIDs.contains($0.id) }
    // A film asks about one genre — "more comedy" under a comedy is a truism. Anything
    // else is described by the combination it is filed under, not by the first entry.
    let wide = profile.genreShelfUsesEveryGenre
      ? Array(named.prefix(Self.genreQueryLimit))
      : [signature ?? named[0]]
    let narrow = [signature ?? named[0]]

    for attempt in genreShelfAttempts(wide: wide, narrow: narrow) {
      let items = await fetchGenreShelf(attempt.filter)
      if !items.isEmpty {
        apply(genreShelf: items, genres: attempt.genres)
        return
      }
    }
  }

  private func genreShelfAttempts(wide: [TypeClass],
                                  narrow: [TypeClass]) -> [(filter: LibraryFilter, genres: [TypeClass])] {
    let type = mediaItem.contentTypeFilter
    let country = mediaItem.countries.first?.id
    var attempts: [(LibraryFilter, [TypeClass])] = []
    if let country {
      attempts.append((LibraryFilter(contentType: type,
                                     sort: .recentlyUpdated,
                                     genreIDs: wide.map(\.id),
                                     countryID: country,
                                     period: .month), wide))
    }
    attempts.append((LibraryFilter(contentType: type,
                                   sort: .recentlyUpdated,
                                   genreIDs: wide.map(\.id)), wide))
    // Several genres at once is unverified — the vendor docs say nothing about a comma
    // on `genre`. Ending on one genre means an unlucky guess still leaves a shelf.
    if wide.count > 1 {
      attempts.append((LibraryFilter(contentType: type,
                                     sort: .recentlyUpdated,
                                     genreIDs: narrow.map(\.id)), narrow))
    }
    return attempts
  }

  private func apply(genreShelf items: [MediaItem], genres: [TypeClass]) {
    guard !items.isEmpty else { return }
    moreInGenre = items
    moreInGenreGenreIDs = genres.map(\.id)
    moreInGenreTitle = String(format: "MediaItem_MoreInGenre".localized,
                              genres.compactMap(\.title).joined(separator: " · "))
  }

  private func fetchGenreShelf(_ filter: LibraryFilter) async -> [MediaItem] {
    do {
      let items = try await itemsService.fetchItems(filter: filter, page: nil, perPage: Self.shelfFetchSize).items
        .filter { $0.filmIdentity != mediaItem.filmIdentity }
        .collapsingFilmVariants(preferring3D: mediaItem.is3D)
      Logger.app.info(
        "genre floor id=\(self.mediaItemId) type=\(filter.contentType?.rawValue ?? "any") genres=\(filter.genreIDs.map(String.init).joined(separator: ",")) country=\(filter.countryID.map(String.init) ?? "any") period=\(filter.period?.rawValue ?? "all") items=\(items.count)"
      )
      return Array(items.prefix(Self.peopleShelfLimit))
    } catch {
      Logger.app.error("Failed to load genre shelf for \(self.mediaItemId): \(error)")
      return []
    }
  }

  private static let genreQueryLimit = 4
  /// One screen of posters, as a Home rail asks for (8 on tvOS, 12 on iOS and macOS);
  /// a tvOS «Похожие» group holds the same (`MediaItemTVSections.similarLimit`).
  private static var peopleShelfLimit: Int { HomeCatalog.shelfPageSize }
  /// What a shelf asks `/v1/items` for: the shelf plus room for what the page drops (this
  /// title, its 3D copy, titles the cast group already showed). Without it the server
  /// sends its default 50 (~7 KB a person).
  private static var shelfFetchSize: Int { peopleShelfLimit + 4 }
  private static let collectionShelfLimit = 3

  func toggleWatched() {
    guard external == nil else { return }  // nothing of kino.pub's on that page
    if let (season, episode) = mediaItem.primaryEpisode {
      toggleWatched(episode: episode, season: season)
      return
    }
    let previous = isWatched
    let firstVideo = mediaItem.videos?.first
    let playedToEnd = firstVideo?.isWatchedToEnd == true
    // Same rule as an episode: watched by its play head alone, the flag is already off.
    let togglesFlag = !previous || (firstVideo?.watched ?? 1) > 0
    isWatched.toggle()
    libraryState.setWatched(.title(mediaItemId), isWatched)
    // Optimistic: flip the payload flag so `playbackButtonContent` reorders Play →
    // Play Again (and Mark Watched scales out) without waiting on the network.
    if var videos = mediaItem.videos, !videos.isEmpty {
      videos[videos.startIndex].watched = isWatched ? 1 : 0
      // A play head past the credits is watched whatever the flag says.
      if !isWatched, playedToEnd {
        let watching = videos[videos.startIndex].watching
        videos[videos.startIndex].watching = EpisodeWatching(status: watching.status, time: 0)
      }
      mediaItem.videos = videos
      mediaItem = mediaItem
    }
    presentWatchedHud(nowWatched: isWatched)
    if isWatched {
      recordLocalFinished(season: nil,
                          episode: mediaItem.videos?.first?.number,
                          durationSeconds: mediaItem.videos?.first?.duration
                            ?? Int(mediaItem.duration.average))
    } else {
      AppContext.shared.localProgressStore.clear(id: mediaItemId)
    }
    Task {
      do {
        if togglesFlag {
          try await actionsService.toggleWatching(id: mediaItemId, video: 1, season: nil)
        }
        if previous, playedToEnd {
          try await actionsService.markWatch(id: mediaItemId, time: 0,
                                             video: firstVideo?.number ?? 1, season: nil)
        }
        HomeCatalog.forgetTitleDetails(mediaItemId)
        contentStore.invalidate(family: .watch)
      } catch {
        isWatched = previous
        libraryState.setWatched(.title(mediaItemId), previous)
        if var videos = mediaItem.videos, !videos.isEmpty {
          videos[videos.startIndex].watched = previous ? 1 : 0
          mediaItem.videos = videos
          mediaItem = mediaItem
        }
        errorHandler.setError(error)
      }
    }
  }

  /// Marks one episode watched/unwatched from the season rail's context menu.
  func toggleWatched(episode: Episode, season: Season) {
    let ref = MediaRef.episode(mediaItemId, season: season.number, number: episode.number)
    // The page's own mark: the rail may hand over a copy from before the last change.
    let current = mediaItem.episode(id: episode.id) ?? episode
    let previous = current.watched
    // What the rail shows, flag or play head: an episode watched to the credits with no
    // flag set is «Просмотрено» there, so its menu offers «Отметить как новое».
    let target = current.isWatched ? 0 : 1
    let playedToEnd = current.isWatchedToEnd
    // `toggle` flips the server's flag. Watched only by its play head, the flag is already
    // off and a toggle would turn it on — rewinding the play head is the whole job.
    let togglesFlag = target > 0 || previous > 0
    setWatched([episode.id: target])
    libraryState.setWatched(ref, target > 0)
    presentWatchedHud(nowWatched: target > 0)
    if target > 0 {
      recordLocalFinished(season: season.number,
                          episode: episode.number,
                          durationSeconds: episode.duration)
    } else {
      AppContext.shared.localProgressStore.recordUnwatched(
        mediaId: mediaItemId, duration: Double(max(episode.duration, 1)),
        season: season.number, episode: episode.number)
    }
    Task {
      do {
        let watched = togglesFlag
          ? try await actionsService.toggleWatching(id: mediaItemId,
                                                    video: episode.number,
                                                    season: season.number)
          : nil
        // kino.pub reads watched from the play head too (`WatchProgress.watchedFraction`):
        // back to the start, or the next payload says watched again.
        if target == 0, playedToEnd {
          try await actionsService.markWatch(id: mediaItemId, time: 0,
                                             video: episode.number, season: season.number)
        }
        if let watched {
          setWatched([episode.id: watched])
          libraryState.setWatched(ref, watched > 0)
        }
        HomeCatalog.forgetTitleDetails(mediaItemId)
        contentStore.invalidate(family: .watch)
      } catch {
        setWatched([episode.id: previous])
        libraryState.setWatched(ref, previous > 0)
        errorHandler.setError(error)
      }
    }
  }

  /// Episode id → watched flag, into the page's item (which republishes it, so the rail
  /// redraws its marks) and into the copy the player reads.
  private func setWatched(_ flags: [Int: Int]) {
    func apply(_ item: inout MediaItem) {
      for (id, watched) in flags {
        item.updateEpisode(id: id) {
          $0.watched = watched
          // A play head past the credits reads as watched whatever the flag says
          // (`Episode.isWatched`): «Отметить как новое» left the checkmark, the menu and
          // the hero's next episode as they were (Sasha, 2026-11-30). An unfinished one
          // is a resume point and stays.
          if watched <= 0, $0.isWatchedToEnd {
            $0.watching = EpisodeWatching(status: $0.watching.status, time: 0)
          }
        }
      }
    }
    var item = mediaItem
    apply(&item)
    mediaItem = item
    AppContext.shared.localProgressStore.updateSnapshot(for: mediaItemId, apply)
    isWatched = mediaItem.playbackAction == .playAgain
  }

  /// Marks a whole season watched/unwatched at once. `/v1/watching/toggle` with a
  /// season and no video number is the API's own bulk form, and it flips the season
  /// to the opposite of what it mostly is — so a part-watched season completes rather
  /// than resetting. The response carries no per-episode flags, hence the refetch.
  func toggleWatched(season: Season) {
    guard !isExternal else { return }
    let season = mediaItem.seasons?.first { $0.id == season.id } ?? season
    let target = season.episodes.contains { !$0.isWatched } ? 1 : 0
    let previous = Dictionary(season.episodes.map { ($0.id, $0.watched) }, uniquingKeysWith: { first, _ in first })
    // Unmarking: episodes watched to the credits stay watched by their play heads unless
    // those go back to the start too (`toggleWatched(episode:season:)`).
    let playedToEnd = target == 0 ? season.episodes.filter(\.isWatchedToEnd) : []
    setWatched(previous.mapValues { _ in target })
    for episode in playedToEnd {
      AppContext.shared.localProgressStore.recordUnwatched(
        mediaId: mediaItemId, duration: Double(max(episode.duration, 1)),
        season: season.number, episode: episode.number)
    }
    presentWatchedHud(nowWatched: target > 0)
    if target > 0, let last = season.episodes.max(by: { $0.number < $1.number }) {
      recordLocalFinished(season: season.number,
                          episode: last.number,
                          durationSeconds: last.duration)
    }
    Task {
      do {
        _ = try await actionsService.toggleWatching(id: mediaItemId, video: nil, season: season.number)
        for episode in playedToEnd {
          try await actionsService.markWatch(id: mediaItemId, time: 0,
                                             video: episode.number, season: season.number)
        }
        HomeCatalog.forgetTitleDetails(mediaItemId)
        contentStore.invalidate(family: .watch)
        // The optimistic flip above is a guess at what a bulk toggle did; the item's
        // own episode flags are the answer.
        var refreshed = try await itemsService.fetchDetails(for: "\(mediaItemId)").item
        refreshed.stampSeasons()
        mediaItem = refreshed
        AppContext.shared.localProgressStore.cacheItem(refreshed)
        isWatched = mediaItem.playbackAction == .playAgain
      } catch {
        setWatched(previous)
        errorHandler.setError(error)
      }
    }
  }

  /// Drops the title from history so it stops cluttering Continue Watching.
  func clearFromContinueWatching() {
    guard external == nil else { return }  // nothing of kino.pub's on that page
    presentHud(systemImage: "trash", title: "Removed")
    // Paint Home immediately: drop the cached card, then clear local so overlay
    // cannot re-insert it. The store notify on `clear` is what Home assembles on.
    contentStore.removeCard(id: mediaItemId, from: .continueWatching)
    AppContext.shared.localProgressStore.clear(id: mediaItemId)
    Task {
      do {
        try await actionsService.clearHistoryForItem(id: mediaItemId)
        contentStore.invalidate(family: .watch)
      } catch {
        errorHandler.setError(error)
      }
    }
  }

  /// Continue Watching paints from local tombstones immediately (Home already
  /// listens for `localWatchProgressDidChange`). The watch-family invalidate
  /// after the toggle returns is what matches the server. Without the tombstone,
  /// a film marked watched on this page stayed on Home: overlay re-inserted the
  /// in-progress playhead onto a card `watching/movies` no longer listed.
  private func recordLocalFinished(season: Int?, episode: Int?, durationSeconds: Int) {
    AppContext.shared.localProgressStore.recordFinished(
      mediaId: mediaItemId,
      duration: Double(max(durationSeconds, 1)),
      season: season,
      episode: episode
    )
  }

  /// Drops one episode from history so it stops cluttering Continue Watching.
  func hide(episode: Episode, season: Season) {
    Task {
      do {
        try await actionsService.clearHistoryForMedia(id: episode.id)
        contentStore.invalidate(family: .watch)
      } catch {
        errorHandler.setError(error)
      }
    }
  }

  /// Bookmark folders live in `ContentStore` too (`.folder(id)`), so a toggle here
  /// needs both folders it affects to refetch next time Library is shown, not sit
  /// stale for up to 10 minutes.
  func toggleFolder(_ folder: Bookmark) {
    guard external == nil else { return }  // nothing of kino.pub's on that page
    let outcome = BookmarkFolderToggle.toggle(
      itemID: mediaItemId, folderID: folder.id, current: folderIDsContainingItem,
      service: itemsService, contentStore: contentStore
    ) { [weak self] previous, error in
      self?.folderIDsContainingItem = previous
      self?.errorHandler.setError(error)
    }
    folderIDsContainingItem = outcome.folderIDs
    hudToast = outcome.hud
  }

  /// Series follow state — `/v1/watching/togglewatchlist`, seeded from the item's own
  /// `in_watchlist` / `subscribed` flags. Distinct from bookmark folders (a shelf you
  /// file things on) and from watched (how far you got).
  @Published public var isInWatchlist: Bool = false

  func toggleWatchlist() {
    guard external == nil else { return }  // nothing of kino.pub's on that page
    let previous = isInWatchlist
    isInWatchlist.toggle()
    libraryState.setWatchlist(itemId: mediaItemId, value: isInWatchlist)
    if isInWatchlist {
      // Following is what new-episode notifications are for — ask now, not at launch.
      NotificationPermission.shared.requestInContext()
      presentHud(systemImage: "plus", title: "Added to Watchlist")
    } else {
      presentHud(systemImage: "minus", title: "Removed from Watchlist")
    }
    Task {
      do {
        try await actionsService.toggleWatchlist(id: mediaItemId)
        contentStore.invalidate(family: .watch)
        // The badge and «Новые серии» count from this list: fetch it now, not at the
        // next tab switch or launch (2026-11-24).
        await WatchingListCache.shared.refreshFollowed(using: itemsService)
      } catch {
        isInWatchlist = previous
        libraryState.setWatchlist(itemId: mediaItemId, value: previous)
        errorHandler.setError(error)
      }
    }
  }

  /// A press of the hero's Bookmarks, on every platform: out of every folder that holds
  /// the title, or into «Закладки» (made in the viewer's language the first time), with
  /// Safari's banner to move it elsewhere. Picking folders is the long press and «…»
  /// (Sasha, 2026-12-06).
  func toggleBookmark() {
    if external != nil {
      toggleLocalBookmark()
      return
    }
    BookmarkQuickAdd.toggle(
      itemID: mediaItemId,
      current: folderIDsContainingItem,
      services: .init(content: itemsService, actions: actionsService, contentStore: contentStore),
      update: { [weak self] in self?.folderIDsContainingItem = $0 },
      banner: { [weak self] in self?.showBookmarkBanner($0) },
      onError: { [weak self] in self?.errorHandler.setError($0) }
    )
  }

  /// The banner with this page's title on it, for the card in «Изменить закладку».
  private func showBookmarkBanner(_ banner: BookmarkAddedBanner) {
    var banner = banner
    banner.subject = BookmarkSubject(item: mediaItem)
    bookmarkBanner = banner
  }

  /// A TMDB page's Bookmarks: in or out of the device's «Закладки», synced by iCloud.
  /// The banner has no folder menu — there is only the one list.
  private func toggleLocalBookmark() {
    guard let entry = LocalBookmark(item: mediaItem) else { return }
    let added = LocalBookmarkStore.shared.toggle(entry)
    folderIDsContainingItem = added ? [LocalBookmarkStore.folderID] : []
    if added {
      showBookmarkBanner(BookmarkAddedBanner(itemID: mediaItemId, folderID: LocalBookmarkStore.folderID,
                                             folderTitle: BookmarkQuickAdd.defaultFolderTitle,
                                             isLocal: true))
    } else {
      showBookmarkBanner(BookmarkQuickAdd.removedBanner(itemID: mediaItemId, from: [LocalBookmarkStore.folderID]))
    }
  }

  /// Create a bookmark folder and put this item in it.
  func createFolderAndAdd(named name: String) {
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return }
    Task {
      do {
        let folderId = try await actionsService.createBookmarkFolder(title: title)
        try await itemsService.toggleBookmark(itemId: mediaItemId, folderId: folderId)
        NotificationPermission.shared.requestInContext()
        folderIDsContainingItem = BookmarkMembershipStore.shared.toggle(
          itemID: mediaItemId, folderID: folderId, serverHint: folderIDsContainingItem)
        // The folder list itself changed — the one case where this page fetches it.
        // `folders` follows the store, so the new folder lands in the menu here.
        await BookmarkFoldersStore.shared.reload(using: itemsService)
        contentStore.invalidateBookmarkMembership()
        presentHud(systemImage: "bookmark.fill", title: "Bookmarked")
      } catch {
        errorHandler.setError(error)
      }
    }
  }

  private func presentWatchedHud(nowWatched: Bool) {
    if nowWatched {
      presentHud(systemImage: "checkmark", title: "Watched")
    } else {
      presentHud(systemImage: "eye", title: "Marked as New")
    }
  }

  private func presentHud(systemImage: String, title: String) {
    hudToast = HudToast(systemImage: systemImage, title: title.localized)
  }

  /// kino.pub exposes aggregate as `rating` + `rating_votes` (+ percentage); derive like/dislike
  /// from them and add the viewer's own thumb on top.
  private func seedVoteCounts() {
    switch libraryState.userVote(itemId: mediaItemId) {
    case true: myVote = .up
    case false: myVote = .down
    case nil: myVote = .none
    }
    if let votes = mediaItem.communityVotes {
      likeCount = votes.likes
      dislikeCount = votes.dislikes
    } else {
      likeCount = 0
      dislikeCount = 0
    }
    // The item's `rating`/`rating_votes` never include the viewer's own thumb; kino.pub's
    // site adds it on top, to the count, the total and so the percentage (Sasha,
    // 2026-11-29: site «5.6 / 9» = API 4 up / 4 down + his like). Do the same.
    switch myVote {
    case .up: likeCount += 1
    case .down: dislikeCount += 1
    case .none: break
    }
  }

  /// Opens the chooser, or — once a thumb is already cast — the reminder that
  /// kino.pub will not take it back.
  func askToVote() {
    guard external == nil else { return }  // nothing of kino.pub's on that page
    if myVote == .none {
      showsVoteChoice = true
    } else {
      showsVoteLockedNotice = true
    }
  }

  /// Confirm a specific thumb before casting (pointer platforms' ratings tile).
  func askToConfirmVote(up: Bool) {
    if myVote != .none {
      showsVoteLockedNotice = true
      return
    }
    pendingVoteUp = up
    showsVoteConfirm = true
  }

  /// Commit the thumb waiting on `showsVoteConfirm`.
  func confirmPendingVote() {
    let up = pendingVoteUp
    showsVoteConfirm = false
    vote(up: up)
  }

  /// Cast a like (`up: true` → `like=1`) or dislike. One-shot — can't switch or re-cast.
  func vote(up: Bool) {
    guard external == nil else { return }  // nothing of kino.pub's on that page
    let target: MediaItemUserVote = up ? .up : .down
    if myVote == target { return }
    if myVote != .none { return }

    myVote = target
    libraryState.setUserVote(itemId: mediaItemId, up: up)
    if up { likeCount += 1 } else { dislikeCount += 1 }
    hudToast = HudToast(systemImage: up ? "hand.thumbsup.fill" : "hand.thumbsdown.fill",
                        title: (up ? "Like" : "Dislike").localized)
    Task {
      do {
        _ = try await actionsService.vote(id: mediaItemId, like: up ? 1 : 0)
        // The optimistic +1 is the viewer's own thumb on top of the item tally, the way
        // `seedVoteCounts` counts it on the next open; the reply's counts are not taken,
        // so the number does not jump between now and then. `voted == false` means it was
        // already cast elsewhere: still the viewer's thumb, still counted.
      } catch {
        myVote = .none
        libraryState.clearUserVote(itemId: mediaItemId)
        if up { likeCount = max(0, likeCount - 1) } else { dislikeCount = max(0, dislikeCount - 1) }
        errorHandler.setError(error)
      }
    }
  }
  
  /// Hands one playable to `DownloadsCenter` (HLS where the platform has it, else mp4).
  /// Quality is labelled from pixel height (and Stream Quality cap for HLS), not a
  /// possibly-inflated `FileInfo.quality` string. Skip timings are fetched while online.
  /// Skip timings and the size check run side by side (they were one after the other,
  /// each a network round trip, and the press seemed to do nothing for seconds — Sasha,
  /// 2026-12-02). Returns whether the download was handed to the center.
  private func prepareAndStartDownload(item: DownloadableMediaItem, file: FileInfo) async -> Bool {
    guard FeatureFlags.downloadsEnabled else { return false }
    // «Загрузка завершена» is a notification — ask as the download starts.
    NotificationPermission.shared.requestInContext()
    let quality = file.honestQualityLabel(cappedTo: StreamQuality.current.maxHeight)
    let center = AppContext.shared.downloadsCenter
    let service = AppContext.shared.metadataService
    var meta = DownloadMeta.make(from: item, quality: quality.isEmpty ? file.quality : quality)
    guard !center.isDownloadedOrActive(meta) else { return false }
    let duration = Self.durationSeconds(of: item)
    // The size check runs beside the skip-timings fetch (`DownloadableMediaItem` is not
    // Sendable, so the fetch stays on the main actor and the estimate goes off it).
    async let estimate = DownloadSpace.estimatedBytes(of: file, durationSeconds: duration)
    let (segments, resolved) = await Self.fetchSkipSegmentsForDownload(item: item, service: service)
    let bytes = await estimate
    meta.skipSegments = segments
    meta.skipSegmentsResolved = resolved
    guard !center.isDownloadedOrActive(meta) else { return false }
    let free = center.freeBytesForNewDownloads
    guard bytes <= free else {
      self.downloadShortage = DownloadSpaceShortage(
        neededBytes: bytes, freeBytes: free, total: 1, fitting: 0, startFitting: {})
      return false
    }
    await center.start(meta: meta, file: file, estimatedBytes: bytes).value
    return true
  }

  /// Runtime of what `item` downloads: the episode's, else the film's.
  private static func durationSeconds(of item: DownloadableMediaItem) -> Int {
    let title = item.mediaItem
    if let season = item.watchingMetadata.season, let video = item.watchingMetadata.video,
       let episode = title.seasons?.first(where: { $0.number == season })?
        .episodes.first(where: { $0.number == video }) {
      return episode.duration
    }
    if let video = item.watchingMetadata.video,
       let film = title.videos?.first(where: { $0.number == video }) {
      return film.duration
    }
    return Int(title.mediaEntity.runtime ?? 0)
  }

  /// SkipDB / TheIntroDB while the download is enqueued — stored on the meta for offline play.
  private static func fetchSkipSegmentsForDownload(
    item: DownloadableMediaItem,
    service: MetadataService
  ) async -> (SkipSegments?, Bool) {
    guard SkipSegmentsPreview.isAvailable(for: item.mediaItem) else { return (nil, false) }
    var playing: any PlayableItem = item.mediaItem
    var duration = item.mediaItem.mediaEntity.runtime ?? 0
    if let season = item.watchingMetadata.season,
       let video = item.watchingMetadata.video,
       let ep = item.mediaItem.seasons?
        .first(where: { $0.number == season })?
        .episodes.first(where: { $0.number == video }) {
      playing = ep.stamped(season: season, mediaId: item.mediaItem.id,
                           seriesTitle: item.mediaItem.localizedTitle)
      duration = Double(ep.duration)
    }
    guard let enrichment = PlaybackMediaContext.enrichment(
      playing: playing, title: item.mediaItem, isTrailer: false
    ) else { return (nil, true) }
    let segments = await PlaybackMediaContext.skipSegments(
      for: enrichment, durationSeconds: duration, service: service)
    return (segments, true)
  }

  /// Downloads every episode of a season (links resolved first). Non-TV only.
  func startSeasonDownload(mediaId: Int, seriesTitle: String, season: Season, quality: String?) {
    startSeasonsDownload(mediaId: mediaId, seriesTitle: seriesTitle, seasons: [season], quality: quality)
  }

  /// Several seasons as one request, so they are measured against free space together
  /// and a shortage is asked about once.
  func startSeasonsDownload(mediaId: Int, seriesTitle: String, seasons: [Season], quality: String?) {
#if !os(tvOS)
    guard FeatureFlags.downloadsEnabled else { return }
    let numbers = Set(seasons.map(\.number))
    guard preparingSeasonDownloads.isDisjoint(with: numbers) else { return }
    NotificationPermission.shared.requestInContext()
    // Every episode still to fetch spins at once, until its transfer is handed over.
    let center = AppContext.shared.downloadsCenter
    let keys = Set(seasons.flatMap { season in
      season.episodes.filter {
        center.activity(itemID: mediaId, season: season.number, video: $0.number) == nil
          && center.downloadedTitle(itemID: mediaId, season: season.number, video: $0.number) == nil
      }.map { Self.episodeDownloadKey(season: season.number, episode: $0.number) }
    })
    preparingSeasonDownloads.formUnion(numbers)
    preparingEpisodeDownloads.formUnion(keys)
    let service = itemsService
    let title = mediaItem
    Task { @MainActor in
      defer {
        self.preparingSeasonDownloads.subtract(numbers)
        self.preparingEpisodeDownloads.subtract(keys)
      }
      let outcome = await AppContext.shared.seasonDownloadManager.downloadSeasons(
        mediaId: mediaId,
        seriesTitle: seriesTitle,
        seasons: seasons,
        quality: quality,
        using: service,
        title: title
      )
      if case .notEnoughSpace(let shortage) = outcome {
        self.downloadShortage = shortage
      }
    }
#endif
  }

  // MARK: - Hero download / bulk mark

  /// Video + season the hero download circle speaks for (current playable).
  var currentDownloadTarget: (video: Int?, season: Int?) {
    if let (season, episode) = mediaItem.primaryEpisode {
      return (episode.number, season.number)
    }
    return (mediaItem.primaryVideo?.number, nil)
  }

  /// `nil` when downloads are off for this platform / flag.
  var downloadPhase: MediaActionDownloadPhase? {
#if os(tvOS)
    return nil
#else
    guard FeatureFlags.downloadsEnabled else { return nil }
    let target = currentDownloadTarget
    switch libraryState.downloadStatus(
      itemId: mediaItemId,
      video: target.video,
      season: target.season
    ) {
    case .none: return isPreparingDownload ? .preparing : .idle
    case .downloading(let progress): return .downloading(progress: progress)
    case .downloaded: return .downloaded
    }
#endif
  }

  /// When the episode a viewer who has watched everything is waiting for comes out: the
  /// next one in the season kino.pub is on, by TMDB — ahead, or already aired and not
  /// uploaded yet. Nil when the next episode opens another season (Sasha, 2026-10-03:
  /// "в рамках последнего просмотренного сезона") or has no date. Drives Follow as the
  /// primary action.
  ///
  /// The season's schedule answers it once it has loaded (`fetchData` asks for the last
  /// season's); until then TMDB's next-to-air episode does, when it is in that season.
  var awaitedEpisodeAirDate: Date? {
    guard let lastSeason = mediaItem.seasons?.last else { return nil }
    if !officialEpisodes.isEmpty {
      let alignment = KinoEpisodeGrid.alignment(seasons: mediaItem.seasons ?? [], official: officialEpisodes)
      if let date = alignment.firstHoleAirDate(blockID: lastSeason.id) { return date }
    }
    return Self.awaitedEpisodeAirDate(
      kinoEpisodeNumbers: lastSeason.episodes.map(\.number),
      schedule: seasonSchedules[lastSeason.number],
      nextEpisode: externalMetadata.nextEpisode,
      tmdbSeason: tmdbSeasonNumber(forKinoSeason: lastSeason.number)
    )
  }

  /// TMDB's word on the episode Play would open — its name and overview lead the hero's
  /// synopsis once the viewer is into the series (Sasha, 2026-11-08). Nil until the
  /// grid has aligned with TMDB's episodes, or for a film.
  var primaryEpisodeSchedule: EpisodeSchedule? {
    guard let (season, episode) = mediaItem.primaryEpisode else { return nil }
    return schedule(for: episode, in: season)
  }

  /// `awaitedEpisodeAirDate` without the model around it.
  static func awaitedEpisodeAirDate(kinoEpisodeNumbers: [Int],
                                    schedule: [EpisodeSchedule]?,
                                    nextEpisode: EpisodeRef?,
                                    tmdbSeason: Int?) -> Date? {
    let lastOnKino = kinoEpisodeNumbers.max() ?? 0
    if let next = schedule?
      .filter({ $0.episodeNumber > lastOnKino })
      .min(by: { $0.episodeNumber < $1.episodeNumber }),
       let date = next.airDate {
      return date
    }
    if let next = nextEpisode, let tmdbSeason,
       next.seasonNumber == tmdbSeason, next.episodeNumber > lastOnKino {
      return next.airDate
    }
    return nil
  }

  /// Start the current title / episode at the best available file. The circle spins
  /// from the press until the transfer is running, and a toast says it has started.
  func startCurrentDownload() {
    guard external == nil else { return }  // nothing of kino.pub's on that page
#if os(tvOS)
    return
#else
    guard FeatureFlags.downloadsEnabled, !isPreparingDownload else { return }
    isPreparingDownload = true
    let primaryEpisode = mediaItem.primaryEpisode
    let primaryVideo = mediaItem.primaryVideo
    let service = itemsService
    Task { @MainActor in
      defer { self.isPreparingDownload = false }
      let item: DownloadableMediaItem
      let file: FileInfo
      if let (season, episode) = primaryEpisode {
        guard let prepared = await self.downloadableEpisode(episode, in: season, using: service) else { return }
        item = prepared.0
        file = prepared.1
      } else {
        guard let video = primaryVideo, let best = Self.preferredDownloadFile(in: video.files) else { return }
        item = DownloadableMediaItem(
          name: self.mediaItem.localizedTitle,
          files: video.files,
          mediaItem: self.mediaItem,
          watchingMetadata: WatchingMetadata(id: self.mediaItemId, video: video.number, season: nil)
        )
        file = best
      }
      if await self.prepareAndStartDownload(item: item, file: file) {
        self.presentHud(systemImage: "arrow.down.circle", title: "Downloading")
      }
    }
#endif
  }

  /// One episode with its links filled in, ready for `prepareAndStartDownload`. A series
  /// page comes without links (`nolinks=1`): without the resolver this found no link in
  /// the episode and quietly did nothing.
  private func downloadableEpisode(_ episode: Episode, in season: Season,
                                   using service: VideoContentService) async -> (DownloadableMediaItem, FileInfo)? {
    let episode = await MediaLinksResolver.shared.filled(episode, using: service)
    guard let best = Self.preferredDownloadFile(in: episode.files) else { return nil }
    let item = DownloadableMediaItem(
      name: "S\(season.number)E\(episode.number)",
      files: episode.files,
      mediaItem: mediaItem,
      watchingMetadata: WatchingMetadata(id: mediaItemId, video: episode.number, season: season.number)
    )
    return (item, best)
  }

  static func episodeDownloadKey(season: Int, episode: Int) -> String { "\(season)|\(episode)" }

  /// The download sheet's per-episode button: this one episode, at the best file. Its
  /// button spins until the transfer is running.
  func downloadEpisode(_ episode: Episode, in season: Season) {
#if !os(tvOS)
    guard external == nil, FeatureFlags.downloadsEnabled else { return }
    let key = Self.episodeDownloadKey(season: season.number, episode: episode.number)
    guard !preparingEpisodeDownloads.contains(key) else { return }
    preparingEpisodeDownloads.insert(key)
    let service = itemsService
    Task { @MainActor in
      defer { self.preparingEpisodeDownloads.remove(key) }
      guard let prepared = await self.downloadableEpisode(episode, in: season, using: service) else { return }
      _ = await self.prepareAndStartDownload(item: prepared.0, file: prepared.1)
    }
#endif
  }

  /// Removes one episode's finished download.
  func deleteEpisodeDownload(_ episode: Episode, in season: Season) {
#if !os(tvOS)
    libraryState.deleteDownload(itemId: mediaItemId, video: episode.number, season: season.number)
    AutoContinueDownloads.forget(key: "\(mediaItemId)|\(season.number)|\(episode.number)")
    AppContext.shared.downloadsCenter.reloadDownloaded()
#endif
  }

  func pauseCurrentDownload() {
#if os(tvOS)
    return
#else
    let target = currentDownloadTarget
    let center = AppContext.shared.downloadsCenter
    guard let activity = center.activities.first(where: {
      $0.meta.id == mediaItemId
        && $0.meta.metadata.video == target.video
        && $0.meta.metadata.season == target.season
    }) else { return }
    // A pause keeps what was fetched (HLS suspends its task, mp4 keeps resume data);
    // tapping a paused circle continues it.
    if activity.isActive {
      center.pause(activity)
    } else {
      center.resume(activity)
    }
#endif
  }

  func deleteCurrentDownload() {
#if os(tvOS)
    return
#else
    let target = currentDownloadTarget
    libraryState.deleteDownload(
      itemId: mediaItemId,
      video: target.video,
      season: target.season
    )
#endif
  }

  func downloadSeason(_ season: Season) {
    guard !isExternal else { return }
    startSeasonDownload(
      mediaId: mediaItemId,
      seriesTitle: mediaItem.localizedTitle,
      season: season,
      quality: nil
    )
  }

  func downloadUnwatchedInSeason(_ season: Season) {
    let unwatched = season.episodes.filter { !$0.isWatched }
    guard !unwatched.isEmpty else { return }
    var filtered = Season(
      id: season.id,
      title: season.title,
      number: season.number,
      watching: season.watching,
      episodes: unwatched
    )
    filtered.mediaId = season.mediaId
    downloadSeason(filtered)
  }

  func downloadAllEpisodes() {
    guard let seasons = mediaItem.seasons, !seasons.isEmpty else { return }
    startSeasonsDownload(mediaId: mediaItemId, seriesTitle: mediaItem.localizedTitle,
                         seasons: seasons, quality: nil)
  }

  /// Marks only still-unwatched episodes in the season (no-op when already complete).
  func markUnwatchedInSeason(_ season: Season) {
    guard season.episodes.contains(where: { !$0.isWatched }) else { return }
    toggleWatched(season: season)
  }

  func markAllEpisodesWatched() {
    guard let seasons = mediaItem.seasons else { return }
    for season in seasons where season.episodes.contains(where: { !$0.isWatched }) {
      toggleWatched(season: season)
    }
  }

  private static func preferredDownloadFile(in files: [FileInfo]) -> FileInfo? {
    files.max(by: { $0.downloadRank < $1.downloadRank })
  }

}

extension MediaIdentity {
  init(mediaItem: MediaItem) {
    self.init(
      kinopubId: mediaItem.id,
      // kino.pub sends 0 for "no id" on some titles.
      imdb: mediaItem.imdb.flatMap { $0 > 0 ? TMDBIDFormatter.imdbString(from: $0) : nil },
      kinopoisk: mediaItem.kinopoisk,
      title: mediaItem.localizedTitle,
      originalTitle: mediaItem.originalTitle,
      year: mediaItem.year,
      isSeries: mediaItem.isSeries,
      runtimeMinutes: mediaItem.duration.average > 0
        ? Int((mediaItem.duration.average / 60).rounded())
        : nil,
      isAnime: mediaItem.presentation.isAnime
    )
  }
}

// MARK: - A title kino.pub does not have

/// A title opened from its TMDB id alone: «Недоступно» in an actor's filmography (Sasha,
/// 2026-11-29: «можем открывать полностью тайтлы которые недоступны на кинопабе»). The page
/// is the usual one, drawn from TMDB and the sources after it; Play is «Где смотреть».
///
/// It travels as an ordinary `Route.details` with a stand-in `MediaItem` whose id says
/// which TMDB title it is, so the stacks, the model cache and the backdrop key need nothing
/// of their own. Those ids sit far below kino.pub's (positive) and the filmography's.
struct ExternalTitle: Hashable, Sendable {
  let tmdbID: Int
  let isSeries: Bool

  static let idBase = 1_000_000_000

  init(tmdbID: Int, isSeries: Bool) {
    self.tmdbID = tmdbID
    self.isSeries = isSeries
  }

  /// The title a stand-in item's id names; nil for every kino.pub id.
  init?(itemID: Int) {
    guard itemID <= -Self.idBase else { return nil }
    let packed = -itemID - Self.idBase
    guard packed / 2 > 0 else { return nil }
    tmdbID = packed / 2
    isSeries = packed % 2 == 1
  }

  /// `movie/603`, `tv/1399`: how the worker and `MediaIdentity.linkedTMDB` name it.
  var tmdbKey: String { "\(isSeries ? "tv" : "movie")/\(tmdbID)" }

  var itemID: Int { -(Self.idBase + tmdbID * 2 + (isSeries ? 1 : 0)) }

  /// Out or not, as the list the title was opened from dated it (TMDB's release day), by
  /// stand-in item id. The page decides «Где смотреть» or «Открыть на TMDB» from it at
  /// once, instead of swapping the button when TMDB's details answer (Sasha, 2026-12-04).
  @MainActor static var releasedHints: [Int: Bool] = [:]

  /// The day the opener named for a title still to come, by stand-in item id: the hero
  /// writes it in place of the year from the first frame («18 декабря 2027»).
  @MainActor static var releaseDayHints: [Int: Date] = [:]

  /// Opened from a list that knew no day and no year for it (a person's credit of a film
  /// only announced: Fortune, Counting Miracles): not out, «Скоро», from the first frame —
  /// TMDB's details may still say otherwise, unlike a dated hint (Sasha, 2026-12-05).
  @MainActor static var undatedHints: Set<Int> = []

  /// Records how the opener dated the title: by its day when it had one, else as undated.
  @MainActor static func noteRelease(itemID: Int, day: Date?, now: Date = Date()) {
    if let day {
      releasedHints[itemID] = day <= now
      releaseDayHints[itemID] = day
      undatedHints.remove(itemID)
    } else {
      undatedHints.insert(itemID)
    }
  }

  /// The seasons a series' rail is drawn from: TMDB's numbered ones with episodes (specials
  /// left out, as kino.pub leaves them), each empty — every episode comes from TMDB's grid
  /// as one there is nothing to play for. Ids are the season numbers, outside kino.pub's.
  static func seasons(_ summaries: [SeasonSummary]) -> [Season]? {
    let numbered = summaries
      .filter { $0.seasonNumber > 0 && ($0.episodeCount ?? 0) > 0 }
      .sorted { $0.seasonNumber < $1.seasonNumber }
    guard !numbered.isEmpty, let watching = unwatchedSeason else { return nil }
    return numbered.map {
      Season(id: $0.seasonNumber, title: "", number: $0.seasonNumber, watching: watching, episodes: [])
    }
  }

  /// `SeasonWatching`'s memberwise init is internal to `KinoPubBackend`.
  private static let unwatchedSeason: SeasonWatching? =
    try? JSONDecoder().decode(SeasonWatching.self, from: Data(#"{"status":-1}"#.utf8))

  /// TMDB's page of the title, for Play on one not out yet and for «Перейти в».
  var tmdbPageURL: URL? { URL(string: "https://www.themoviedb.org/\(tmdbKey)") }

  /// Sources not asked for such a title: skip times and soap4.me's and Plex's files are for
  /// playing, AniLibria's releases for playing anime (kino.pub's files, never here).
  static let unaskedSources: Set<MetadataSourceID> = [
    .skipDB, .introdb, .introDBApp, .aniSkip, .animeSkip, .aniLibria, .soap4me, .plex,
  ]

  /// …and for one not out yet, every source that rates, reviews or sells it: nobody has seen
  /// it, and those that find a title by its name matched the wrong film.
  static let unreleasedUnaskedSources: Set<MetadataSourceID> = [
    .trakt, .omdb, .douban, .myShows, .must, .yandex, .ivi, .okko, .simkl, .myAnimeList,
    .kinopoiskLive, .criticsLive, .advisory,
  ]

  /// Not out yet: TMDB's status says so («Planned», «In Production», «Post Production»,
  /// «Rumored»), or its first date is still ahead; with neither, a year ahead of this one.
  static func isUnreleased(_ meta: TitleMetadata, year: Int, now: Date = Date()) -> Bool {
    if let status = meta.status?.lowercased() {
      if ["planned", "in production", "post production", "rumored", "announced", "pilot"].contains(status) {
        return true
      }
      // Out somewhere, whatever the date TMDB names in Russia (Sandiwara: «Released» in
      // February, «31 марта 2027» here).
      if ["released", "ended", "canceled"].contains(status) { return false }
      // «Returning Series» is also what TMDB says of a renewed show whose first episode is
      // still ahead (Noorzai, «с 2027 · продлён»): its first air day decides.
      if status == "returning series" {
        guard let first = meta.firstAirDate else { return false }
        return first > now
      }
    }
    if let date = meta.releaseDate ?? meta.firstAirDate { return date > now }
    // No day and no year anywhere: only announced.
    guard year > 0 else { return true }
    return year > Calendar.current.component(.year, from: now)
  }

  /// What the hero writes in place of the year for a title not out yet: its day, else its
  /// year, else «Скоро» (Sasha, 2026-12-05: «неизвестно когда… показать как дату «Скоро»»).
  static func upcomingLabel(day: Date?, year: Int) -> String {
    if let day { return ReleaseDayText(day).formatted() }
    if year > 0 { return String(year) }
    return "Coming soon".localized
  }

  /// TMDB's genres, written as kino.pub would file them, so the stand-in is presented by its
  /// kind like any kino.pub title (`MediaPresentationProfile`): without them every one was a
  /// film, and an anime showed its voice actors as the cast instead of its characters (Sasha,
  /// 2026-12-04). A Japanese animation is anime. A cast that is mostly voices is drawn
  /// whatever TMDB files it under — a documentary's voice is its narrator, so not there:
  /// «если там так много войсов то это не актерский состав а персонажи по умолчанию».
  static func genres(_ meta: TitleMetadata) -> [TypeClass] {
    var ids = meta.genres.filter(\.isMapped).map(\.id)
    let isDocumentary = ids.contains("documentary")
    if !isDocumentary, !ids.contains("animation"), TitleCharacter.isMostlyVoices(meta.cast) {
      ids.append("animation")
    }
    if ids.contains("animation"), !ids.contains("anime"), meta.originalLanguage?.lowercased() == "ja" {
      ids.insert("anime", at: 0)
    }
    var seen = Set<String>()
    return ids.compactMap { id -> TypeClass? in
      guard seen.insert(id).inserted, let genre = GenreVocabulary.genre(id: id) else { return nil }
      let kinopub = GenreVocabulary.kinopubIDs(ofGenre: id).first ?? 0
      return TypeClass(id: kinopub, title: genre.name.ru)
    }
  }

  /// The page's two names: the opener's, with TMDB's original where the opener had only
  /// one name, and TMDB's own name in the app's language where the opener's was that
  /// original — unless TMDB left it in a script neither Latin nor Cyrillic.
  static func names(seeded: (localized: String, original: String),
                    localized: String?, original: String?) -> (localized: String, original: String) {
    let seededPair = !seeded.original.isEmpty && seeded.original != seeded.localized
    let original = seededPair ? seeded.original : (original ?? seeded.original)
    var name = seeded.localized
    if name.isEmpty || name == original, let localized, !localized.isEmpty, !isUntranslatedScript(localized) {
      name = localized
    }
    return (name.isEmpty ? original : name, original)
  }

  static func isUntranslatedScript(_ name: String) -> Bool {
    name.unicodeScalars.contains { scalar in
      scalar.properties.isAlphabetic && !(scalar.value < 0x0250 || (0x0400...0x052F).contains(scalar.value))
    }
  }

  /// The stand-in the page draws until TMDB answers, and with TMDB's text after.
  func item(title: String, originalTitle: String?, year: Int?, posterURL: String?,
            plot: String = "", imdb: String? = nil, runtimeMinutes: Int? = nil,
            countryCodes: [String] = [], genres: [TypeClass] = []) -> MediaItem {
    let original = originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let full = original.isEmpty || original == title ? title : "\(title) / \(original)"
    let poster = posterURL ?? ""
    let seconds = TimeInterval((runtimeMinutes ?? 0) * 60)
    // Short names as kino.pub writes them («США», not «Соединенные Штаты Америки»): the same
    // table «Где смотреть» uses (WhereToWatchPreferences.countryName).
    let countries = countryCodes.enumerated().compactMap { index, code -> Country? in
      let name = WhereToWatchPreferences.countryName(code.uppercased())
      guard name != code.uppercased() else { return nil }
      return Country(id: -(index + 1), title: name)
    }
    return MediaItem(
      id: itemID, type: isSeries ? "serial" : "movie", subtype: "", title: full, year: year ?? 0,
      cast: "", director: "", genres: genres, countries: countries, voice: nil,
      duration: Duration(average: seconds, total: seconds), langs: 0, quality: 0, plot: plot,
      imdb: imdb.flatMap { Int($0.dropFirst(2)) }, imdbRating: nil, imdbVotes: nil,
      kinopoisk: nil, kinopoiskRating: nil, kinopoiskVotes: nil,
      rating: 0, ratingVotes: 0, ratingPercentage: 0, views: 0, comments: 0,
      posters: Posters(small: poster, medium: poster, big: poster),
      trailer: nil, finished: false, advert: false, poorQuality: false,
      createdAt: 0, updatedAt: 0, inWatchlist: nil, subscribed: nil, ac3: nil,
      bookmarks: nil, seasons: nil, videos: nil)
  }
}
