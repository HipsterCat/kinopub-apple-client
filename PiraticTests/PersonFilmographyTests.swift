//
//  PersonFilmographyTests.swift
//  PiraticTests
//
//  Loaded-window matching: no false «Not on Kinopub» for years still behind pagination;
//  future titles keep no Kinopub-absence chip.
//

import XCTest
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
@testable import Piratic

final class PersonFilmographyTests: XCTestCase {

  func testYearWindowWithholdsOlderCreditsUntilLoaded() {
    let kinopub = [
      sampleItem(title: "New Film / New Film", year: 2024),
      sampleItem(title: "Mid Film / Mid Film", year: 2020)
    ]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "New Film",
                   character: "Lead", releaseDate: date(2024)),
      PersonCredit(tmdbId: 2, mediaType: "movie", title: "Missing 2022",
                   character: "Lead", releaseDate: date(2022)),
      PersonCredit(tmdbId: 3, mediaType: "movie", title: "Old Missing",
                   character: "Lead", releaseDate: date(2010))
    ]
    let window = PersonFilmography.MatchWindow.yearSorted(items: kinopub, complete: false)
    let cards = PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                role: .actor, window: window)
    // 2024 matched; 2022 in window unmatched → unavailable; 2010 outside window → withheld.
    XCTAssertEqual(cards.map(\.title), ["Missing 2022"])
    XCTAssertEqual(cards.first?.unavailableNotice, "MediaItem_NotOnKinoPubChip".localized)
  }

  func testCompleteListingEmitsOutsideWindow() {
    let kinopub = [sampleItem(title: "Only / Only", year: 2024)]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "Only",
                   character: "Lead", releaseDate: date(2024)),
      PersonCredit(tmdbId: 2, mediaType: "movie", title: "Ancient",
                   character: "Lead", releaseDate: date(1999))
    ]
    let window = PersonFilmography.MatchWindow.yearSorted(items: kinopub, complete: true)
    let cards = PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                role: .actor, window: window)
    XCTAssertEqual(cards.map(\.title), ["Ancient"])
  }

  func testLocalizedTitleMatchAvoidsFalseUnavailable() {
    let kinopub = [sampleItem(title: "Оппенгеймер / Oppenheimer", year: 2023)]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "Оппенгеймер",
                   originalTitle: "Oppenheimer", character: "Lead", releaseDate: date(2023))
    ]
    let window = PersonFilmography.MatchWindow.yearSorted(items: kinopub, complete: true)
    let cards = PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                role: .actor, window: window)
    XCTAssertTrue(cards.isEmpty)
  }

  func testNonYearSortWaitsUntilComplete() {
    let kinopub = [sampleItem(title: "A / A", year: 2020)]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "Missing",
                   character: "Lead", releaseDate: date(2020))
    ]
    let incomplete = PersonFilmography.MatchWindow.completeOnly(false)
    XCTAssertTrue(PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                   role: .actor, window: incomplete).isEmpty)
    let complete = PersonFilmography.MatchWindow.completeOnly(true)
    XCTAssertEqual(PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                   role: .actor, window: complete).count, 1)
  }

  func testFutureTitleHasNoNotOnKinopubBadge() {
    let kinopub = [sampleItem(title: "Past / Past", year: 2022)]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "Avatar 5",
                   character: "Lead", releaseDate: date(2031)),
      PersonCredit(tmdbId: 2, mediaType: "movie", title: "Missing Now",
                   character: "Lead", releaseDate: date(2022))
    ]
    let window = PersonFilmography.MatchWindow.yearSorted(items: kinopub, complete: true)
    let cards = PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                role: .actor, window: window)
    let avatar = cards.first { $0.title == "Avatar 5" }
    let missing = cards.first { $0.title == "Missing Now" }
    XCTAssertNotNil(avatar)
    XCTAssertNil(avatar?.unavailableNotice)
    XCTAssertEqual(missing?.unavailableNotice, "MediaItem_NotOnKinoPubChip".localized)
  }

  func testMergedTimelineInterleavesByYear() {
    let kinopub = [
      sampleItem(title: "New / New", year: 2024),
      sampleItem(title: "Old / Old", year: 2018)
    ]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "Missing Mid",
                   character: "Lead", releaseDate: date(2021)),
      PersonCredit(tmdbId: 2, mediaType: "movie", title: "Missing New",
                   character: "Lead", releaseDate: date(2023))
    ]
    let window = PersonFilmography.MatchWindow.yearSorted(items: kinopub, complete: true)
    let external = PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                   role: .actor, window: window)
    let timeline = PersonFilmography.mergedTimeline(kinopubItems: kinopub,
                                                    externalCards: external,
                                                    descending: true)
    XCTAssertEqual(timeline.map(\.title), ["New", "Missing New", "Missing Mid", "Old"])
  }

  /// The worker resizes the poster itself (`w=`); no images.weserv.nl hop in London.
  func testMatchedKinopubPosterUsesWorkerResize() throws {
    let worker = URL(string: "https://kinopub-tmdb-proxy.example.workers.dev")!
    let images = TitleImageRoute(baseURL: worker, language: "en")
    let item = sampleItem(title: "Film / Film", year: 2024, id: 7, imdb: 42)
    let card = PersonFilmography.kinopubCard(item, images: images)
    let url = try XCTUnwrap(URL(string: card.posterURL))
    XCTAssertNotEqual(url.host, "images.weserv.nl")
    XCTAssertEqual(url.path, "/img/poster/by/kinopub/7")
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertEqual(items.first(where: { $0.name == "imdb" })?.value, "tt0000042")
    XCTAssertEqual(items.first(where: { $0.name == "lang" })?.value, "en")
    XCTAssertEqual(items.first(where: { $0.name == "w" })?.value, "454")
  }

  /// The worker places a credit on kino.pub by TMDB id: a real card, outside the window,
  /// never «Недоступно»; one already listed (any version) is not drawn twice.
  func testCatalogByTMDBIdLinksCreditsToKinopub() throws {
    let kinopub = [sampleItem(title: "Listed / Listed", year: 2024, id: 50)]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "Listed under another name",
                   character: "Lead", releaseDate: date(2024)),
      PersonCredit(tmdbId: 2, mediaType: "tv", title: "TMDB name",
                   character: "Lead", releaseDate: date(2001), voteAverage: 7.1),
      PersonCredit(tmdbId: 3, mediaType: "movie", title: "Not There",
                   character: "Lead", releaseDate: date(2001))
    ]
    let body = Data("""
    {"results":[
      {"query":"tmdb:movie/1","kind":"movie","watch":[{"provider":"kinopub","id":49},{"provider":"kinopub","id":50}]},
      {"query":"tmdb:tv/2","kind":"show","type":"serial","title":{"ru":"Старый сериал","original":"Old Show"},
       "year":2001,"genres":["drama"],"ratings":{"imdb":{"value":8.1,"votes":1000}},
       "watch":[{"provider":"kinopub","id":77}]}
    ],"missing":["tmdb:movie/3"]}
    """.utf8)
    let decoded = try XCTUnwrap(CatalogTitlesClient.results(body))
    XCTAssertEqual(decoded.map(\.kinopubIDs), [[49, 50], [77]])
    let catalog = Dictionary(uniqueKeysWithValues: decoded.map { (String($0.query.dropFirst(5)), $0) })
    XCTAssertEqual(PersonFilmography.tmdbKeys(credits), ["movie/1", "tv/2", "movie/3"])

    let window = PersonFilmography.MatchWindow.yearSorted(items: kinopub, complete: false)
    let cards = PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub, role: .actor,
                                                window: window, catalog: catalog)
    // movie/1 is listed as 50; tv/2 is on kino.pub (77) though 2001 is outside the window;
    // movie/3 is outside the window and not placed: withheld, as before.
    XCTAssertEqual(cards.map(\.id), [77])
    XCTAssertNil(cards[0].unavailableNotice)
    // The worker's names, picked for the interface language like every listed card.
    XCTAssertEqual(cards[0].title, MediaTitleText.preferred(localized: "Старый сериал", original: "Old Show"))
    XCTAssertEqual(cards[0].year, 2001)
    XCTAssertTrue(cards[0].isSeries)
    XCTAssertEqual(cards[0].scores.imdb, 8.1)
  }

  /// A TMDB-only card's id names its TMDB title, and opens it as a title kino.pub does not
  /// have; two credits on one title are one card.
  @MainActor
  func testUnavailableCardOpensItsTMDBTitle() throws {
    let credits = [
      PersonCredit(tmdbId: 603, mediaType: "movie", title: "Матрица", originalTitle: "The Matrix",
                   character: "Neo", releaseDate: date(1999)),
      PersonCredit(tmdbId: 603, mediaType: "movie", title: "Матрица", originalTitle: "The Matrix",
                   character: "Neo (voice)", releaseDate: date(1999)),
      PersonCredit(tmdbId: 603, mediaType: "tv", title: "Same number, a show",
                   character: "Lead", releaseDate: date(2001))
    ]
    let window = PersonFilmography.MatchWindow.completeOnly(true)
    let cards = PersonFilmography.externalCards(credits: credits, kinopubItems: [], role: .actor, window: window)
    XCTAssertEqual(cards.count, 2)
    let film = try XCTUnwrap(cards.first)
    XCTAssertEqual(ExternalTitle(itemID: film.id), ExternalTitle(tmdbID: 603, isSeries: false))
    XCTAssertEqual(ExternalTitle(itemID: cards[1].id), ExternalTitle(tmdbID: 603, isSeries: true))
    XCTAssertNotNil(film.unavailableNotice)
    let item = try XCTUnwrap(PersonFilmography.externalItem(forCardID: film.id, credits: credits))
    XCTAssertEqual(item.id, film.id)
    XCTAssertEqual(item.title, "Матрица / The Matrix")
    XCTAssertEqual(item.year, 1999)
    XCTAssertEqual(ExternalTitle(itemID: item.id)?.tmdbKey, "movie/603")
  }

  /// A credit with no day opens as not out yet («Скоро»); a dated one carries its day.
  @MainActor
  func testCreditOpensKnowingItsRelease() throws {
    let undated = PersonCredit(tmdbId: 990001, mediaType: "movie", title: "Fortune")
    let dated = PersonCredit(tmdbId: 990002, mediaType: "movie", title: "Later",
                             releaseDate: date(2031))
    let credits = [undated, dated]
    let a = PersonFilmography.external(undated).itemID
    let b = PersonFilmography.external(dated).itemID
    _ = PersonFilmography.externalItem(forCardID: a, credits: credits)
    _ = PersonFilmography.externalItem(forCardID: b, credits: credits)
    XCTAssertTrue(ExternalTitle.undatedHints.contains(a))
    XCTAssertNil(ExternalTitle.releasedHints[a])
    XCTAssertEqual(ExternalTitle.releasedHints[b], false)
    XCTAssertEqual(ExternalTitle.releaseDayHints[b], date(2031))
    XCTAssertEqual(ExternalTitle.upcomingLabel(day: nil, year: 0), "Coming soon".localized)
    XCTAssertEqual(ExternalTitle.upcomingLabel(day: nil, year: 2031), "2031")
  }

  /// A TMDB-built series page gets TMDB's numbered seasons for its episode rail: specials and
  /// seasons with no episodes yet left out, in order, each empty (TMDB's grid fills it).
  func testExternalSeriesSeasonsFromTMDB() throws {
    let seasons = try XCTUnwrap(ExternalTitle.seasons([
      SeasonSummary(seasonNumber: 2, episodeCount: 9),
      SeasonSummary(seasonNumber: 0, episodeCount: 3),
      SeasonSummary(seasonNumber: 1, episodeCount: 9),
      SeasonSummary(seasonNumber: 3, episodeCount: 0),
    ]))
    XCTAssertEqual(seasons.map(\.number), [1, 2])
    XCTAssertEqual(Set(seasons.map(\.id)).count, 2)
    XCTAssertTrue(seasons.allSatisfy { $0.episodes.isEmpty })
    XCTAssertNil(ExternalTitle.seasons([SeasonSummary(seasonNumber: 0, episodeCount: 2)]))
  }

  /// Not out: no day and no year at all; a renewed show whose first day is still ahead.
  func testUnreleasedRules() {
    let now = date(2026)
    var meta = TitleMetadata()
    XCTAssertTrue(ExternalTitle.isUnreleased(meta, year: 0, now: now))
    XCTAssertFalse(ExternalTitle.isUnreleased(meta, year: 2020, now: now))
    meta.status = "Returning Series"
    meta.firstAirDate = date(2027)
    XCTAssertTrue(ExternalTitle.isUnreleased(meta, year: 2027, now: now))
    meta.firstAirDate = date(2020)
    XCTAssertFalse(ExternalTitle.isUnreleased(meta, year: 2020, now: now))
    meta.status = "Released"
    meta.releaseDate = date(2027)
    XCTAssertFalse(ExternalTitle.isUnreleased(meta, year: 2027, now: now))
  }

  /// TMDB's English tags never reach the row: «(voice)» is the app's «голос», a bare
  /// «(voice)» a role of its own, «Self» the person themselves, «Creator» the app's word.
  func testCreditWordingIsTheAppsOwn() {
    let asNeo = String(format: "Person_AsCharacter".localized, "Neo")
    let asJack = String(format: "Person_AsCharacter".localized, "Jack Reacher")
    XCTAssertEqual(PersonFilmography.characterTitle("Neo"), asNeo)
    XCTAssertEqual(PersonFilmography.characterTitle("Neo (voice)"),
                   String(format: "Person_AsCharacterVoice".localized, asNeo))
    XCTAssertEqual(PersonFilmography.characterTitle("(voice)"), "Person_VoiceRole".localized)
    XCTAssertEqual(PersonFilmography.characterTitle("Neo (uncredited)"), asNeo)
    XCTAssertEqual(PersonFilmography.characterTitle("Self"), "Person_AsSelf".localized)
    XCTAssertEqual(PersonFilmography.characterTitle("Himself - Host"),
                   "Person_AsSelf".localized + " · " + "Person_Self_Host".localized)
    XCTAssertNil(CreditWording.castCaption("  "))
    XCTAssertEqual(CreditWording.castCaption("Self - Host", gender: .female),
                   "Person_AsSelf".localized + " · " + "Person_Self_Host_F".localized)
    XCTAssertEqual(CreditWording.castCaption("Herself - Judge Mentor"),
                   "Person_AsSelf".localized + " · Judge Mentor")
    XCTAssertEqual(CreditWording.castCaption("Selfie Guy"), "Selfie Guy")
    let host = "Person_Self_Host_F".localized
    XCTAssertEqual(CreditWording.castCaption("Self - Host", gender: .female, compact: true),
                   host.prefix(1).uppercased() + host.dropFirst())
    XCTAssertEqual(CreditWording.castCaption("Self", compact: true), "Person_AsSelf".localized)
    XCTAssertEqual(CreditWording.castCaption("Woody (voice)"),
                   String(format: "Person_AsCharacterVoice".localized, "Woody"))
    XCTAssertEqual(CreditWording.castCaption("(voice)"), "Person_VoiceRole".localized)
    var creator = PersonCredit(tmdbId: 1, mediaType: "tv", title: "Noorzai", job: "Creator",
                               department: "Writing", releaseDate: date(2027))
    creator.parts = [PersonCreditPart(job: "Creator", department: "Writing"),
                     PersonCreditPart(character: "Jack Reacher", episodeCount: 2)]
    let lines = PersonFilmography.creditLines(creator)
    XCTAssertEqual(lines.first, "MediaItem_CreatorRole".localized)
    XCTAssertEqual(lines.last, "\(asJack) (\(String(localized: "Person.EpisodeCount \(2)", locale: AppLanguage.lookupLocale)))")
  }

  /// kino.pub ids, the filmography's old synthetic ids and zero are never external titles.
  func testExternalTitleIDsStayApart() {
    XCTAssertNil(ExternalTitle(itemID: 113))
    XCTAssertNil(ExternalTitle(itemID: 0))
    XCTAssertNil(ExternalTitle(itemID: -9_100_000))
    let show = ExternalTitle(tmdbID: 1399, isSeries: true)
    XCTAssertEqual(ExternalTitle(itemID: show.itemID), show)
    XCTAssertEqual(show.tmdbKey, "tv/1399")
  }

  private func date(_ year: Int) -> Date {
    var c = DateComponents()
    c.year = year
    c.month = 6
    c.day = 1
    return Calendar(identifier: .gregorian).date(from: c)!
  }

  private func sampleItem(title: String, year: Int, id: Int? = nil, imdb: Int? = nil) -> MediaItem {
    MediaItem(
      id: id ?? abs(title.hashValue) % 1_000_000 + 1,
      type: "movie",
      subtype: "",
      title: title,
      year: year,
      cast: "",
      director: "",
      genres: [],
      countries: [],
      voice: nil,
      duration: Duration(average: 0, total: 0),
      langs: 0,
      quality: 0,
      plot: "",
      imdb: imdb,
      imdbRating: nil,
      imdbVotes: nil,
      kinopoisk: nil,
      kinopoiskRating: nil,
      kinopoiskVotes: nil,
      rating: 0,
      ratingVotes: 0,
      ratingPercentage: 0,
      views: 0,
      comments: 0,
      posters: Posters(small: "", medium: "", big: "", wide: ""),
      trailer: nil,
      finished: false,
      advert: false,
      poorQuality: false,
      createdAt: 0,
      updatedAt: 0,
      inWatchlist: false,
      subscribed: false,
      ac3: nil,
      bookmarks: nil,
      seasons: nil,
      videos: nil
    )
  }
}
