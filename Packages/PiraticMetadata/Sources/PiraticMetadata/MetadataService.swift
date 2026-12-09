import Foundation
import OSLog
import PiraticLogging

/// Facade over configured metadata sources. Failures are swallowed — callers
/// treat an empty `TitleMetadata` as "draw the kino.pub page as today".
public actor MetadataService {
  private let sources: [any MetadataSource]
  private let cache: MetadataCache
  /// `GET /v2/title/by/kinopub/{id}`. Nil where the worker URL is not configured.
  private let titleCard: TitleCardSource?
  /// Logo / backdrop / poster by kino.pub id, for screens that only need a picture.
  /// Building a URL is not a lookup, so it is not behind the actor.
  public nonisolated let images: TitleImageRoute
  /// «Где смотреть» (`/v1/watch`). Nil where the worker URL is not configured.
  public nonisolated let whereToWatch: WhereToWatchClient?
  /// Which TMDB ids are on kino.pub, many at once (`/v1/title`). Nil without the worker.
  public nonisolated let catalogTitles: CatalogTitlesClient?
  /// An animated title's characters and their voices (`/v1/characters`). Nil without the worker.
  public nonisolated let characters: CharactersClient?
  /// Does the Dog Die?'s topic list for Settings (`/v1/dtdd/topics`). Nil without the worker.
  public nonisolated let contentTopics: ContentTopicsClient?
  /// TVOE's trailers as HLS, by kino.pub id (`/v1/trailers/tvoe`). Nil without the worker.
  public nonisolated let tvoeTrailers: TVOETrailersClient?
  /// A concert's music: song covers, artist, members, event (`/v1/music/concert`). Nil without the worker.
  public nonisolated let concertMusic: ConcertMusicClient?

  public init(sources: [any MetadataSource],
              cache: MetadataCache = MetadataCache(),
              images: TitleImageRoute = TitleImageRoute(baseURL: nil),
              titleCard: TitleCardSource? = nil,
              whereToWatch: WhereToWatchClient? = nil,
              catalogTitles: CatalogTitlesClient? = nil,
              characters: CharactersClient? = nil,
              contentTopics: ContentTopicsClient? = nil,
              tvoeTrailers: TVOETrailersClient? = nil,
              concertMusic: ConcertMusicClient? = nil) {
    self.sources = sources
    self.cache = cache
    self.images = images
    self.titleCard = titleCard
    self.whereToWatch = whereToWatch
    self.catalogTitles = catalogTitles
    self.characters = characters
    self.contentTopics = contentTopics
    self.tvoeTrailers = tvoeTrailers
    self.concertMusic = concertMusic
  }

  /// The detail page's other path: one title card, plus the Kinopoisk proxy
  /// **without staff**. No TMDB forwarder calls, and no keyed Kinopoisk — that stays
  /// the viewer's own key on the existing path. The card runs first when we still
  /// need its Kinopoisk id; otherwise the two run together.
  public func titleCardMetadata(for identity: MediaIdentity) async -> TitleMetadata {
    guard let titleCard, titleCard.isConfigured else {
      var missing = TitleMetadata()
      missing.debugLog = [SourceDebugEntry(
        source: .titleCard, endpoint: "v2/title", url: "(no proxy)",
        proxied: false, succeeded: false, responseBody: "TMDB proxy base URL is not configured."
      )]
      return missing
    }
    let proxy = sources.compactMap { $0 as? KinopoiskProxySource }.first
    // Trakt / Wikidata / MAL: Trakt and Wikidata can hand MAL an anime id; official MAL
    // then refreshes mean + num_scoring_users (12–24h cache) over Trakt's relayed copy.
    async let traktPart = fetchTrakt(identity: identity)
    async let omdbPart = fetchOMDb(identity: identity)
    async let doubanPart = fetchDouban(identity: identity)
    async let wikidataPart = fetchWikidata(identity: identity)
    async let myShowsPart = fetchMyShows(identity: identity)
    async let plexPart = fetchPlex(identity: identity)
    async let malPart = fetchMyAnimeList(identity: identity)
    async let tvmazePart = fetchTVmaze(identity: identity)
    async let mustPart = fetchMust(identity: identity)
    async let yandexPart = fetchYandex(identity: identity)
    async let soap4mePart = fetchSoap4me(identity: identity)
    async let iviPart = fetchIvi(identity: identity)
    async let okkoPart = fetchOkko(identity: identity)
    async let simklPart = fetchSimkl(identity: identity)
    if let kinopoisk = identity.kinopoisk, kinopoisk > 0 {
      async let advisoryPart = fetchAdvisory(identity: identity)
      async let cardPart = fetchTitleCard(titleCard, identity: identity)
      async let proxyPart = fetchProxy(proxy, identity: identity)
      async let livePart = fetchKinopoiskLive(identity: identity)
      async let criticsPart = fetchCriticsLive(identity: identity)
      let (card, proxyMeta, trakt, omdb, douban, myShows, plex, wikidata, mal, live, critics) =
        await (cardPart, proxyPart, traktPart, omdbPart, doubanPart, myShowsPart, plexPart, wikidataPart, malPart,
               livePart, criticsPart)
      let officialMAL = await resolvedMyAnimeList(identity: identity, direct: mal, trakt: trakt, wikidata: wikidata)
      let mustMeta = await mustPart
      let yandexMeta = await yandexPart
      let soap4meMeta = await soap4mePart
      let iviMeta = await iviPart
      let okkoMeta = await okkoPart
      let simklMeta = await simklPart
      let merged = mergeTitleCard(card, proxy: proxyMeta, trakt: trakt, omdb: omdb, douban: douban,
                                  myShows: myShows, plex: plex, wikidata: wikidata, myAnimeList: officialMAL,
                                  kinopoiskLive: live, criticsLive: critics, must: mustMeta, yandex: yandexMeta,
                                  soap4me: soap4meMeta, ivi: iviMeta, okko: okkoMeta, simkl: simklMeta)
      var advisory = await advisoryPart
      // The card can link the IMDb id kino.pub lacks: Parents Guide and DTDD go by it.
      if identity.imdb == nil, let imdb = card?.linkedIMDb {
        advisory = await fetchAdvisory(identity: identity.withLinked(imdb: imdb, tmdb: nil))
      }
      return withTVmaze(withAdvisory(merged, advisory), await tvmazePart)
    }
    let cardPart = await fetchTitleCard(titleCard, identity: identity)
    let asking: MediaIdentity
    if let id = cardPart?.kinopoiskID, id > 0 {
      asking = identity.withKinopoisk(id)
    } else {
      asking = identity
    }
    async let livePart = fetchKinopoiskLive(identity: asking)
    async let criticsPart = fetchCriticsLive(identity: asking)
    async let advisoryPart = fetchAdvisory(
      identity: asking.imdb == nil ? asking.withLinked(imdb: cardPart?.linkedIMDb, tmdb: nil) : asking)
    let proxyPart = await fetchProxy(proxy, identity: asking)
    let (trakt, omdb, douban, myShows, plex, wikidata, mal, live, critics) =
      await (traktPart, omdbPart, doubanPart, myShowsPart, plexPart, wikidataPart, malPart, livePart, criticsPart)
    let officialMAL = await resolvedMyAnimeList(identity: identity, direct: mal, trakt: trakt, wikidata: wikidata)
    let mustMeta = await mustPart
    let yandexMeta = await yandexPart
    let soap4meMeta = await soap4mePart
    let iviMeta = await iviPart
    let okkoMeta = await okkoPart
    let simklMeta = await simklPart
    let merged = mergeTitleCard(cardPart, proxy: proxyPart, trakt: trakt, omdb: omdb, douban: douban,
                                myShows: myShows, plex: plex, wikidata: wikidata, myAnimeList: officialMAL,
                                kinopoiskLive: live, criticsLive: critics, must: mustMeta, yandex: yandexMeta,
                                soap4me: soap4meMeta, ivi: iviMeta, okko: okkoMeta, simkl: simklMeta)
    return withTVmaze(withAdvisory(merged, await advisoryPart), await tvmazePart)
  }

  /// Awards, Parents Guide and DTDD gap-filled over the merge: the worker's awards list
  /// carries the marks the viewer-key Kinopoisk copy lacks.
  private func withAdvisory(_ merged: TitleMetadata, _ advisory: TitleMetadata?) -> TitleMetadata {
    guard let advisory else { return merged }
    var result = merged
    result.merge(advisory)
    result.parts[.advisory] = advisory
    return result
  }

  private func fetchAdvisory(identity: MediaIdentity) async -> TitleMetadata? {
    guard let advisory = sources.compactMap({ $0 as? AdvisorySource }).first, advisory.isConfigured else { return nil }
    do {
      return try await advisory.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("Advisory failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// TVmaze's times laid over the merged schedule (`TVmazeOverlay`), not gap-filled:
  /// a TMDB date at midnight would otherwise win over TVmaze's minute.
  private func withTVmaze(_ merged: TitleMetadata, _ tvmaze: TitleMetadata?) -> TitleMetadata {
    guard let tvmaze else { return merged }
    var result = merged
    result.parts[.tvmaze] = tvmaze
    result.attribution.formUnion(tvmaze.attribution)
    result.debugLog.append(contentsOf: tvmaze.debugLog)
    if let show = tvmaze.tvmaze {
      result.tvmaze = show
      TVmazeOverlay.apply(show, to: &result)
    }
    return result
  }

  private func fetchTVmaze(identity: MediaIdentity) async -> TitleMetadata? {
    guard identity.isSeries,
          let tvmaze = sources.compactMap({ $0 as? TVmazeSource }).first, tvmaze.isConfigured else { return nil }
    do {
      return try await tvmaze.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("TVmaze failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// `identity` with the ids linked in the worker, or nil when it holds no TMDB or IMDb
  /// id this identity lacks.
  public func linkedIdentity(for identity: MediaIdentity) async -> MediaIdentity? {
    guard let ids = await titleCard?.linkedIDs(kinopubID: identity.kinopubId) else { return nil }
    let linked = identity.withLinked(imdb: ids.imdb, tmdb: ids.tmdb)
    return linked == identity ? nil : linked
  }

  private func fetchTrakt(identity: MediaIdentity) async -> TitleMetadata? {
    guard let trakt = sources.compactMap({ $0 as? TraktSource }).first, trakt.isConfigured else { return nil }
    do {
      return try await trakt.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("Trakt failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// The viewer's own OMDb key. Merged after Trakt, which outranks it on the scores both relay.
  private func fetchOMDb(identity: MediaIdentity) async -> TitleMetadata? {
    guard let omdb = sources.compactMap({ $0 as? OMDbSource }).first, omdb.isConfigured else { return nil }
    do {
      return try await omdb.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("OMDb failed: \(error.localizedDescription)")
      return nil
    }
  }

  private func fetchDouban(identity: MediaIdentity) async -> TitleMetadata? {
    guard let douban = sources.compactMap({ $0 as? DoubanSource }).first, douban.isConfigured else { return nil }
    do {
      return try await douban.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("Douban failed: \(error.localizedDescription)")
      return nil
    }
  }

  private func fetchWikidata(identity: MediaIdentity) async -> TitleMetadata? {
    guard let wikidata = sources.compactMap({ $0 as? WikidataSource }).first, wikidata.isConfigured else { return nil }
    do {
      return try await wikidata.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("Wikidata failed: \(error.localizedDescription)")
      return nil
    }
  }

  private func fetchMyShows(identity: MediaIdentity) async -> TitleMetadata? {
    guard let myShows = sources.compactMap({ $0 as? MyShowsSource }).first, myShows.isConfigured else { return nil }
    var found: TitleMetadata?
    do {
      found = try await myShows.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("MyShows failed: \(error.localizedDescription)")
    }
    // No Kinopoisk or IMDb id MyShows knows: the id the worker holds (Sasha, 2026-11-30:
    // an anime with neither had no MyShows score at all).
    if found?.myShowsID == nil, identity.isSeries,
       let showID = await titleCard?.linkedMyShowsID(kinopubID: identity.kinopubId),
       let byID = await myShows.showMetadata(showID: showID) {
      if var base = found {
        base.merge(byID)
        return base
      }
      return byID
    }
    return found
  }

  private func fetchPlex(identity: MediaIdentity) async -> TitleMetadata? {
    guard let plex = sources.compactMap({ $0 as? PlexSource }).first, plex.isConfigured else { return nil }
    do {
      return try await plex.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("Plex failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// Kinopoisk's and IMDb's scores as Kinopoisk shows them now, through the worker.
  private func fetchKinopoiskLive(identity: MediaIdentity) async -> TitleMetadata? {
    guard let live = sources.compactMap({ $0 as? KinopoiskLiveRatingsSource }).first, live.isConfigured else {
      return nil
    }
    do {
      return try await live.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("Kinopoisk live ratings failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// soap4.me's score, viewers' reviews and series id, through the worker. Series only.
  private func fetchSoap4me(identity: MediaIdentity) async -> TitleMetadata? {
    guard let soap = sources.compactMap({ $0 as? Soap4meSource }).first, soap.isConfigured else { return nil }
    do {
      return try await soap.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("soap4.me failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// Yandex search's star rating and viewers' reviews, through the worker.
  private func fetchYandex(identity: MediaIdentity) async -> TitleMetadata? {
    guard let yandex = sources.compactMap({ $0 as? YandexReviewsSource }).first, yandex.isConfigured else { return nil }
    do {
      return try await yandex.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("Yandex failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// Okko's viewers' average and reviews, through the worker's Russian proxy, by Kinopoisk id.
  private func fetchOkko(identity: MediaIdentity) async -> TitleMetadata? {
    guard let okko = sources.compactMap({ $0 as? OkkoSource }).first, okko.isConfigured else { return nil }
    do {
      return try await okko.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("Okko failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// Simkl's viewers' score, through the worker.
  private func fetchSimkl(identity: MediaIdentity) async -> TitleMetadata? {
    guard let simkl = sources.compactMap({ $0 as? SimklSource }).first, simkl.isConfigured else { return nil }
    do {
      return try await simkl.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("Simkl failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// Иви's viewers' score, through the worker, by Kinopoisk id.
  private func fetchIvi(identity: MediaIdentity) async -> TitleMetadata? {
    guard let ivi = sources.compactMap({ $0 as? IviSource }).first, ivi.isConfigured else { return nil }
    do {
      return try await ivi.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("Иви failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// Must's score and viewers' reviews, through the worker.
  private func fetchMust(identity: MediaIdentity) async -> TitleMetadata? {
    guard let must = sources.compactMap({ $0 as? MustSource }).first, must.isConfigured else { return nil }
    do {
      return try await must.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("Must failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// Rotten Tomatoes, Metacritic and Letterboxd as their sites show them now, through the worker.
  private func fetchCriticsLive(identity: MediaIdentity) async -> TitleMetadata? {
    guard let critics = sources.compactMap({ $0 as? CriticsLiveRatingsSource }).first, critics.isConfigured else {
      return nil
    }
    do {
      return try await critics.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("Critics live ratings failed: \(error.localizedDescription)")
      return nil
    }
  }

  private func fetchMyAnimeList(identity: MediaIdentity) async -> TitleMetadata? {
    guard let mal = sources.compactMap({ $0 as? MyAnimeListSource }).first, mal.isConfigured else { return nil }
    do {
      return try await mal.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("MyAnimeList failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// Prefer the parallel MAL answer; if it missed and Trakt/Wikidata handed an anime id,
  /// ask MAL once more by that id so vote counts stay official.
  private func resolvedMyAnimeList(identity: MediaIdentity,
                                   direct: TitleMetadata?,
                                   trakt: TitleMetadata?,
                                   wikidata: TitleMetadata?) async -> TitleMetadata? {
    let hasFresh = direct?.externalRatings.contains {
      $0.kind == .myAnimeList && ($0.votes ?? 0) > 0
    } == true
    if hasFresh { return direct }
    let hint = identity.mal
      ?? wikidata?.malID
      ?? direct?.malID
      ?? MyAnimeListSource.animeID(from: trakt?.externalRatings.first { $0.kind == .myAnimeList }?.url)
      ?? MyAnimeListSource.animeID(from: wikidata?.externalLinks.first { $0.site == .myAnimeList }?.url)
    guard let hint else { return direct }
    return await fetchMyAnimeList(identity: identity.withMAL(hint)) ?? direct
  }

  private func fetchTitleCard(_ source: TitleCardSource, identity: MediaIdentity) async -> TitleMetadata? {
    do {
      return try await source.titleMetadata(for: identity)
    } catch {
      Logger.metadata.error("Title card failed: \(error.localizedDescription)")
      return nil
    }
  }

  private func fetchProxy(_ proxy: KinopoiskProxySource?, identity: MediaIdentity) async -> TitleMetadata? {
    guard let proxy else { return nil }
    do {
      return try await proxy.titleMetadata(for: identity, includeStaff: false)
    } catch {
      Logger.metadata.error("Kinopoisk proxy (no staff) failed: \(error.localizedDescription)")
      return nil
    }
  }

  private func mergeTitleCard(_ card: TitleMetadata?, proxy: TitleMetadata?,
                              trakt: TitleMetadata? = nil, omdb: TitleMetadata? = nil,
                              douban: TitleMetadata? = nil, myShows: TitleMetadata? = nil,
                              plex: TitleMetadata? = nil, wikidata: TitleMetadata? = nil,
                              myAnimeList: TitleMetadata? = nil,
                              kinopoiskLive: TitleMetadata? = nil,
                              criticsLive: TitleMetadata? = nil,
                              must: TitleMetadata? = nil,
                              yandex: TitleMetadata? = nil,
                              soap4me: TitleMetadata? = nil,
                              ivi: TitleMetadata? = nil,
                              okko: TitleMetadata? = nil,
                              simkl: TitleMetadata? = nil) -> TitleMetadata {
    var result = TitleMetadata()
    if let card {
      result.merge(card)
      result.parts[.titleCard] = card
    }
    if let kinopoiskLive {
      result.merge(kinopoiskLive)
      result.parts[.kinopoiskLive] = kinopoiskLive
    }
    // Before Trakt and OMDb: the first copy of a rating kind stays, and these are the sites' own.
    if let criticsLive {
      result.merge(criticsLive)
      result.parts[.criticsLive] = criticsLive
    }
    if let proxy {
      result.merge(proxy)
      result.parts[.kinopoiskProxy] = proxy
    }
    if let trakt {
      result.merge(trakt)
      result.parts[.trakt] = trakt
    }
    // After Trakt: official MAL mean + num_scoring_users replace Trakt's relayed MAL
    // when the vote count is higher (`mergeExternalRating`).
    if let myAnimeList {
      result.merge(myAnimeList)
      result.parts[.myAnimeList] = myAnimeList
    }
    if let omdb {
      result.merge(omdb)
      result.parts[.omdb] = omdb
    }
    if let douban {
      result.merge(douban)
      result.parts[.douban] = douban
    }
    if let myShows {
      result.merge(myShows)
      result.parts[.myShows] = myShows
    }
    // After MyShows: its viewers' reviews follow Trakt's and MyShows' comments.
    if let must {
      result.merge(must)
      result.parts[.must] = must
    }
    // After Must: Yandex's viewers' reviews.
    if let yandex {
      result.merge(yandex)
      result.parts[.yandex] = yandex
    }
    // After Must: soap4.me's viewers' reviews follow the other comment sources.
    if let soap4me {
      result.merge(soap4me)
      result.parts[.soap4me] = soap4me
    }
    if let ivi {
      result.merge(ivi)
      result.parts[.ivi] = ivi
    }
    // After soap4.me: Okko's reviews follow the other comment sources.
    if let okko {
      result.merge(okko)
      result.parts[.okko] = okko
    }
    if let simkl {
      result.merge(simkl)
      result.parts[.simkl] = simkl
    }
    if let plex {
      result.merge(plex)
      result.parts[.plex] = plex
    }
    // Last: it only fills what the sources above left empty.
    if let wikidata {
      result.merge(wikidata)
      result.parts[.wikidata] = wikidata
    }
    return result
  }

  /// One call per detail page. Sources run in parallel; each contributes what it can.
  public func metadata(for identity: MediaIdentity) async -> TitleMetadata {
    await metadata(for: identity, only: nil, excluding: [], base: nil)
  }

  /// Some of the sources only: `only` (nil is all of them) minus `excluding`, merged over
  /// `base` — a part already shown, such as TMDB's alone, which the rest gap-fill as they
  /// would have after it in one call. A title kino.pub does not have draws TMDB at once and
  /// asks the rest second (Sasha, 2026-11-30: «так долго всё грузит»).
  public func metadata(for identity: MediaIdentity, only: Set<MetadataSourceID>?,
                       excluding: Set<MetadataSourceID>, base: TitleMetadata?) async -> TitleMetadata {
    await metadata(for: identity, only: only, excluding: excluding, base: base,
                   earlyAfter: nil, earlyNeeds: [], onEarly: nil)
  }

  /// The same call, in at most two steps: once `earlyAfter` seconds have passed and every
  /// source in `earlyNeeds` has answered, what is in goes to `onEarly` (merged in the same
  /// order), and the stragglers are still awaited for the result. One slow optional source
  /// (douban 5.4 s on an iPad, 2026-12-02) no longer holds the whole page. Nothing goes to
  /// `onEarly` when everybody answered by then, so a quick page still draws once.
  public func metadata(for identity: MediaIdentity, only: Set<MetadataSourceID>?,
                       excluding: Set<MetadataSourceID>, base: TitleMetadata?,
                       earlyAfter: Double?, earlyNeeds: Set<MetadataSourceID>,
                       onEarly: (@Sendable (TitleMetadata) async -> Void)?) async -> TitleMetadata {
    var result = base ?? TitleMetadata()
    let configured = sources.filter {
      $0.isConfigured && (only?.contains($0.id) ?? true) && !excluding.contains($0.id)
    }
    guard !configured.isEmpty else { return result }

    // Parts are merged in the configured source order, never in arrival order: the
    // overlay gap-fills, so "whoever answered first" would otherwise decide its fields.
    let started = ContinuousClock.now
    var parts: [Int: TitleMetadata] = [:]
    var sourceMilliseconds: [Int: Int] = [:]
    let needed = Set(configured.indices.filter { earlyNeeds.contains(configured[$0].id) })
    // When the page was drawn from what was in: the early step, else the end.
    var drawnAt: Int?
    await withTaskGroup(of: (Int, TitleMetadata?, Int).self) { group in
      // The early step's clock: index -1, never a source.
      if let earlyAfter, onEarly != nil {
        group.addTask {
          try? await Task.sleep(for: .seconds(earlyAfter))
          return (-1, nil, 0)
        }
      }
      for (index, source) in configured.enumerated() {
        group.addTask {
          let began = ContinuousClock.now
          let part = await withDeadline(seconds: Self.sourceDeadline) {
            // MyShows falls back to the worker's id for it (`fetchMyShows`).
            if source is MyShowsSource {
              return await self.fetchMyShows(identity: identity)
            }
            return await Self.contribution(of: source, for: identity)
          } ?? nil
          let ms = MetadataTiming.milliseconds(since: began)
          if part == nil, ms >= Int(Self.sourceDeadline * 1000) {
            Logger.metadata.error("Metadata source \(source.id.rawValue) timed out after \(ms) ms: page drawn without it")
          } else if ms >= 5000 {
            Logger.metadata.info("Metadata source \(source.id.rawValue) slow: \(ms) ms")
          }
          return (index, part, ms)
        }
      }
      var clockRang = false
      var sentEarly = false
      for await (index, part, ms) in group {
        if index < 0 {
          clockRang = true
        } else {
          if let part { parts[index] = part }
          sourceMilliseconds[index] = ms
        }
        if sourceMilliseconds.count == configured.count {
          group.cancelAll()  // only the clock can still be running
          break
        }
        if clockRang, !sentEarly, let onEarly,
           needed.isSubset(of: Set(sourceMilliseconds.keys)) {
          sentEarly = true
          let waiting = configured.indices.filter { sourceMilliseconds[$0] == nil }
            .map { configured[$0].id.rawValue }.joined(separator: " ")
          let at = MetadataTiming.milliseconds(since: started)
          drawnAt = at
          Logger.metadata.info("metadata early at \(at) ms, still waiting: \(waiting)")
          await onEarly(Self.assembled(base: base, parts: parts, configured: configured))
        }
      }
    }
    let mergeStarted = ContinuousClock.now
    result = Self.assembled(base: base, parts: parts, configured: configured)
    // IMDb by season (its episodes' average) lives on the worker's card: asked apart when
    // the page is drawn from TMDB, so the season Info tab has it either way.
    if identity.isSeries, identity.kinopubId > 0, result.seasonIMDb.isEmpty,
       let titleCard, titleCard.isConfigured {
      result.seasonIMDb = await titleCard.seasonIMDb(kinopubID: identity.kinopubId)
    }
    // Where a slow page's time went: each source's own wait, then the merge (CPU).
    let bySource = sourceMilliseconds.keys.sorted()
      .map { "\(configured[$0].id.rawValue)=\(sourceMilliseconds[$0] ?? -1)" }
      .joined(separator: " ")
    let merge = MetadataTiming.milliseconds(since: mergeStarted)
    let total = MetadataTiming.milliseconds(since: started)
    let drawn = drawnAt ?? total
    if drawn >= Self.slowLoadMilliseconds {
      // An error, so a slow page stands out in Xcode's console (Sasha, 2026-11-29).
      Logger.metadata.error("metadata SLOW total=\(total) ms: \(bySource) merge=\(merge)")
    } else if drawn < total, total >= Self.slowLoadMilliseconds {
      // The page was drawn at `drawn`; only the stragglers arrived late (Sasha,
      // 2026-12-05: a SLOW line for a page drawn at 2 s read as a slow page).
      let late = sourceMilliseconds.keys.sorted()
        .filter { (sourceMilliseconds[$0] ?? 0) > drawn }
        .map { "\(configured[$0].id.rawValue)=\(sourceMilliseconds[$0] ?? -1)" }
        .joined(separator: " ")
      Logger.metadata.info("metadata drawn at \(drawn) ms, done at \(total) ms; late: \(late) merge=\(merge)")
    } else {
      Logger.metadata.info("metadata timing total=\(total) \(bySource) merge=\(merge)")
    }
    return result
  }

  /// `base` with the parts merged in the configured source order, never in arrival order:
  /// the overlay gap-fills, so "whoever answered first" would otherwise decide its fields.
  private static func assembled(base: TitleMetadata?, parts: [Int: TitleMetadata],
                                configured: [any MetadataSource]) -> TitleMetadata {
    var result = base ?? TitleMetadata()
    for index in parts.keys.sorted() {
      guard let part = parts[index] else { continue }
      result.merge(part)
      result.parts[configured[index].id] = part
    }
    if let show = result.tvmaze { TVmazeOverlay.apply(show, to: &result) }
    return result
  }

  /// How long one source may take before the page goes on without it. One source with
  /// no answer held the whole page (Elsbeth, 2026-11-29: no dates, no Info text after 90 s).
  static let sourceDeadline: Double = 15

  /// A title page's metadata taking this long is logged as an error, with each source's time.
  public static let slowLoadMilliseconds = 5000

  /// One source's part of `metadata(for:)`; nil when it failed.
  private static func contribution(of source: any MetadataSource,
                                   for identity: MediaIdentity) async -> TitleMetadata? {
    do {
      if let batch = try await source.titleMetadata(for: identity) {
        return batch
      }
      // Fall back to piecemeal contributions.
      var part = TitleMetadata()
      part.attribution.insert(source.id)
      if let art = try await source.artwork(for: identity) {
        part.artwork = art
      }
      let cast = try await source.cast(for: identity)
      if !cast.isEmpty { part.cast = cast }
      if let next = try await source.nextEpisode(for: identity) {
        part.nextEpisode = next
      }
      return part
    } catch {
      Logger.metadata.error("Metadata source \(source.id.rawValue) failed: \(error.localizedDescription)")
      return nil
    }
  }

  /// What to skip in one episode (or a film: season and episode nil), every skip-times
  /// source asked at once. The first source in `skipTimesOrder` that knows a kind wins it,
  /// the next ones fill the kinds it lacks.
  /// Nil when nobody knows any.
  public func skipSegments(for identity: MediaIdentity, season: Int?, episode: Int?,
                           durationMs: Int?) async -> SkipSegments? {
    let answers = await skipSegmentsBySource(for: identity, season: season, episode: episode,
                                             durationMs: durationMs)
    return Self.merged(answers, order: Self.skipTimesOrder)
  }

  /// Who wins a kind: SkipDB fits its times to the runtime and its data is open, TheIntroDB
  /// fits them too, IntroDB does not; the anime sources know only anime.
  public static let skipTimesOrder: [MetadataSourceID] = [.skipDB, .introdb, .introDBApp, .aniSkip, .animeSkip, .aniLibria]

  /// Each skip-times source's own answer, for callers that must know who said what
  /// (handing IntroDB's open data on to SkipDB).
  public func skipSegmentsBySource(for identity: MediaIdentity, season: Int?, episode: Int?,
                                   durationMs: Int?) async -> [MetadataSourceID: SkipSegments] {
    let configured = sources.filter(\.isConfigured)
    return await withTaskGroup(of: (MetadataSourceID, SkipSegments?).self) { group in
      for source in configured {
        group.addTask {
          do {
            return (source.id, try await source.segments(for: identity, season: season,
                                                         episode: episode, durationMs: durationMs))
          } catch {
            return (source.id, nil)
          }
        }
      }
      var found: [MetadataSourceID: SkipSegments] = [:]
      for await (id, segments) in group {
        if let segments, !segments.isEmpty { found[id] = segments }
      }
      return found
    }
  }

  /// The answers folded in `order`: the first that knows a kind keeps it.
  public static func merged(_ answers: [MetadataSourceID: SkipSegments],
                            order: [MetadataSourceID]) -> SkipSegments? {
    var result = SkipSegments()
    for id in order {
      result = result.filling(from: answers[id])
    }
    return result.isEmpty ? nil : result
  }

  /// MyShows' score and comments for one episode of a series MyShows knows
  /// (`TitleMetadata.myShowsID`). Nil when MyShows is off or has nothing.
  public func myShowsEpisode(showID: Int, season: Int, episode: Int) async -> MyShowsEpisodeInfo? {
    guard let myShows = sources.compactMap({ $0 as? MyShowsSource }).first else { return nil }
    return await myShows.episodeInfo(showID: showID, season: season, episode: episode)
  }

  /// Rotten Tomatoes' and Metacritic's scores of one episode (worker `/v1/ratings/episode`).
  public func episodeSiteRatings(seriesIMDb imdb: String, season: Int, episode: Int,
                                 kinopub: Int?) async -> EpisodeSiteRatings? {
    guard let live = sources.compactMap({ $0 as? KinopoiskLiveRatingsSource }).first, live.isConfigured else { return nil }
    return await live.episodeSiteRatings(series: imdb, season: season, episode: episode, kinopub: kinopub)
  }

  /// soap4.me's score for one episode of the series `sid` (`TitleMetadata.soap4meID`).
  /// Nil when soap4.me is off or has no score for it.
  public func soap4meEpisode(sid: Int, season: Int, episode: Int) async -> Soap4meEpisodeInfo? {
    guard let soap = sources.compactMap({ $0 as? Soap4meSource }).first else { return nil }
    return await soap.episodeInfo(sid: sid, season: season, episode: episode)
  }

  /// One soap4.me episode's stream through the worker's account (owner only, `adminToken`).
  public func soap4mePlayback(sid: Int, season: Int, episode: Int, eid: Int? = nil,
                              adminToken: String) async -> Soap4mePlayback? {
    guard let soap = sources.compactMap({ $0 as? Soap4meSource }).first else { return nil }
    return await soap.playback(sid: sid, season: season, episode: episode, eid: eid, adminToken: adminToken)
  }

  /// A soap4.me film's stream by its IMDb / Kinopoisk id (owner only, `adminToken`).
  public func soap4meMoviePlayback(imdb: String?, kp: Int?, adminToken: String) async -> Soap4meMoviePlayback? {
    guard let soap = sources.compactMap({ $0 as? Soap4meSource }).first else { return nil }
    return await soap.moviePlayback(imdb: imdb, kp: kp, adminToken: adminToken)
  }

  /// Every soap4.me episode's files of the series `sid`, keyed `Soap4meSource.episodeKey`.
  public func soap4meFiles(sid: Int) async -> [String: [Soap4mePlayback.File]] {
    guard let soap = sources.compactMap({ $0 as? Soap4meSource }).first else { return [:] }
    return await soap.files(sid: sid)
  }

  /// An external video's progress to the provider that keeps it (`ExternalVideo.progressKey`).
  public func saveExternalProgress(key: String, time: TimeInterval, watched: Bool, adminToken: String) async {
    guard let soap = sources.compactMap({ $0 as? Soap4meSource }).first else { return }
    if let movie = Soap4meSource.parseMovieProgressKey(key) {
      await soap.saveMovieProgress(id: movie, time: time, watched: watched, adminToken: adminToken)
      return
    }
    guard let ref = Soap4meSource.parseProgressKey(key) else { return }
    await soap.saveProgress(sid: ref.sid, season: ref.season, episode: ref.episode, eid: ref.eid,
                            time: time, watched: watched, adminToken: adminToken)
  }

  /// TMDB's posters for one season, to look through (the season card's «Change Image»).
  public func seasonPosters(for identity: MediaIdentity, season: Int) async -> [URL] {
    guard let tmdb = sources.compactMap({ $0 as? TMDBSource }).first else { return [] }
    return await tmdb.seasonPosters(for: identity, season: season)
  }

  /// TMDB's page of one season (TMDB numbering): description, date, networks, people.
  public func seasonDetails(for identity: MediaIdentity, season: Int) async -> SeasonDetails? {
    guard let tmdb = sources.compactMap({ $0 as? TMDBSource }).first else { return nil }
    return await tmdb.seasonDetails(for: identity, season: season)
  }

  /// TMDB's frames of one episode (TMDB numbering), for the episode Info sheet.
  public func episodeStills(for identity: MediaIdentity, season: Int, episode: Int) async -> [URL] {
    guard let tmdb = sources.compactMap({ $0 as? TMDBSource }).first else { return [] }
    return await tmdb.episodeStills(for: identity, season: season, episode: episode)
  }

  public func schedule(for identity: MediaIdentity, season: Int) async -> [EpisodeSchedule] {
    await schedule(for: identity, season: season, language: nil)
  }

  /// `language` nil is each source's own. An explicit tag is asked of TMDB only —
  /// that is the English episode list beside the configured one.
  public func schedule(for identity: MediaIdentity, season: Int, language: String?) async -> [EpisodeSchedule] {
    // IMDb's episode scores (the worker's daily copy of IMDb's datasets), asked beside the
    // schedule, for the viewer's own list only. Cached 6 h per series, so one ask a title.
    let live = language == nil
      ? sources.compactMap({ $0 as? KinopoiskLiveRatingsSource }).first.flatMap { $0.isConfigured ? $0 : nil }
      : nil
    async let imdbScores = Self.imdbEpisodeScores(live, series: identity.imdb)
    var episodes: [EpisodeSchedule] = []
    var answeredBy: MetadataSourceID?
    for source in sources where source.isConfigured {
      if language != nil, !(source is TMDBSource) { continue }
      let part = await withDeadline(seconds: Self.sourceDeadline) { () async -> [EpisodeSchedule]? in
        // Empty on failure, so nil means the deadline passed.
        do {
          if let language, let tmdb = source as? TMDBSource {
            return try await tmdb.schedule(for: identity, season: season, language: language)
          }
          return try await source.schedule(for: identity, season: season)
        } catch {
          Logger.metadata.error("Schedule \(source.id.rawValue) s\(season) failed: \(error.localizedDescription)")
          return []
        }
      }
      guard let part else {
        Logger.metadata.error("Schedule \(source.id.rawValue) s\(season): no answer in \(Int(Self.sourceDeadline)) s, next source")
        continue
      }
      if !part.isEmpty {
        episodes = part
        answeredBy = source.id
        break
      }
    }
    // TVmaze's times over another source's dates, in the viewer's own language only
    // (the English list beside it is for matching names, not for showing).
    if language == nil, answeredBy != .tvmaze, !episodes.isEmpty,
       let tvmaze = sources.compactMap({ $0 as? TVmazeSource }).first, tvmaze.isConfigured,
       let show = await tvmaze.show(for: identity).show,
       TVmazeOverlay.numberingAgrees([season: episodes], with: show) {
      episodes = TVmazeOverlay.overlay(episodes, with: show)
    }
    let scores = await imdbScores
    if !episodes.isEmpty, !scores.isEmpty {
      episodes = IMDbEpisodeScores.overlay(episodes, with: scores)
    }
    return episodes
  }

  private static func imdbEpisodeScores(_ live: KinopoiskLiveRatingsSource?,
                                        series imdb: String?) async -> [IMDbEpisodeScores.Key: IMDbEpisodeScores.Score] {
    guard let live, let imdb else { return [:] }
    // An optional extra: a slow worker must not hold the episode list it rides on.
    return await withDeadline(seconds: 4) { await live.imdbEpisodeScores(series: imdb) } ?? [:]
  }

  /// Every season's episodes in the configured language and in English, a few at a
  /// time. Callers align the result onto kino.pub; they do not trust one season index.
  public func episodeGrid(for identity: MediaIdentity, seasons: [Int]) async -> [EpisodeSchedule] {
    let jobs: [(Int, String?)] = Array(Set(seasons)).filter { $0 >= 0 }.sorted().flatMap { number in
      [(number, nil as String?), (number, "en-US")]
    }
    var results: [EpisodeSchedule] = []
    var index = 0
    while index < jobs.count {
      let end = min(index + 4, jobs.count)
      let slice = Array(jobs[index..<end])
      index = end
      let batch = await withTaskGroup(of: (Int, [EpisodeSchedule]).self) { group in
        for (offset, job) in slice.enumerated() {
          group.addTask {
            (offset, await self.schedule(for: identity, season: job.0, language: job.1))
          }
        }
        var ordered = Array(repeating: [EpisodeSchedule](), count: slice.count)
        for await (offset, part) in group {
          ordered[offset] = part
        }
        return ordered
      }
      results.append(contentsOf: batch.joined())
    }
    return results
  }

  /// Person bio for the credits page. Failures are swallowed — the page keeps the
  /// name and any photo already passed from the cast rail.
  public func person(id: Int) async -> PersonMetadata {
    var result = PersonMetadata()
    for source in sources where source.isConfigured {
      do {
        if let part = try await source.personMetadata(id: id) {
          result.merge(part)
        }
      } catch {
        Logger.metadata.error("Person \(source.id.rawValue) \(id) failed: \(error.localizedDescription)")
      }
    }
    return result
  }
}
