import XCTest
@testable import PiraticMetadata

/// Worker routes `/v1/ratings/kinopoisk/{id}` and `/v1/ratings/anime` (2026-11-29).
final class LiveRatingsTests: XCTestCase {

  func testKinopoiskLiveFillsRelayedScores() throws {
    let json = #"{"kinopoisk_id":1,"kinopoisk":{"value":6.4,"votes":685},"imdb":{"value":6.1,"votes":1200},"source":"graphql"}"#
    let dto = try JSONDecoder().decode(KinopoiskLiveRatingsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    KinopoiskLiveRatingsSource.apply(dto, to: &meta)
    XCTAssertEqual(meta.relayedKinopoiskRating, 6.4)
    XCTAssertEqual(meta.relayedKinopoiskVotes, 685)
    XCTAssertEqual(meta.relayedIMDbRating, 6.1)
    XCTAssertEqual(meta.relayedIMDbVotes, 1200)
    XCTAssertEqual(meta.kinopoiskID, 1)
  }

  /// Kinopoisk's critics as 301 answered (2026-11-29): world 7.9 of 10 from 209, Russia 60 % of 5.
  func testKinopoiskLiveCritics() throws {
    let json = #"{"kinopoisk_id":301,"kinopoisk":{"value":8.5,"votes":820370},"imdb":null,"critics":{"world":{"value":7.9,"votes":209},"russia":{"value":60,"votes":5}}}"#
    let dto = try JSONDecoder().decode(KinopoiskLiveRatingsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    KinopoiskLiveRatingsSource.apply(dto, to: &meta)
    let world = try XCTUnwrap(meta.externalRatings.first { $0.kind == .kinopoiskCritics })
    XCTAssertEqual(world.score10, 7.9)
    XCTAssertEqual(world.votes, 209)
    XCTAssertEqual(world.url?.absoluteString, "https://www.kinopoisk.ru/film/301/press/")
    let russia = try XCTUnwrap(meta.externalRatings.first { $0.kind == .kinopoiskCriticsRussia })
    XCTAssertEqual(russia.score10, 6)
    XCTAssertEqual(russia.votes, 5)
  }

  /// `/v1/ratings/imdb/{tt}`: IMDb's own reading for a series without a Kinopoisk id (2026-12-02).
  func testIMDbLiveFillsRelayedIMDbWhenItHasTheVotes() throws {
    let json = #"{"imdb_id":"tt48343927","imdb":{"value":5.9,"votes":47},"source":"graphql"}"#
    let dto = try JSONDecoder().decode(KinopoiskLiveRatingsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    KinopoiskLiveRatingsSource.applyIMDb(dto, to: &meta)
    XCTAssertEqual(meta.relayedIMDbRating, 5.9)
    XCTAssertEqual(meta.relayedIMDbVotes, 47)
    var kinopoiskAhead = TitleMetadata()
    kinopoiskAhead.relayedIMDbRating = 6.0
    kinopoiskAhead.relayedIMDbVotes = 60
    KinopoiskLiveRatingsSource.applyIMDb(dto, to: &kinopoiskAhead)
    XCTAssertEqual(kinopoiskAhead.relayedIMDbVotes, 60)
  }

  func testKinopoiskLiveWithoutIMDb() throws {
    let json = #"{"kinopoisk":{"value":7.2,"votes":null},"imdb":null}"#
    let dto = try JSONDecoder().decode(KinopoiskLiveRatingsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    KinopoiskLiveRatingsSource.apply(dto, to: &meta)
    XCTAssertEqual(meta.relayedKinopoiskRating, 7.2)
    XCTAssertNil(meta.relayedIMDbRating)
  }

  func testMergeKeepsTheKinopoiskCopyWithMoreVotes() {
    var base = TitleMetadata()
    base.relayedKinopoiskRating = 6.4
    base.relayedKinopoiskVotes = 685
    var older = TitleMetadata()
    older.relayedKinopoiskRating = 6.0
    older.relayedKinopoiskVotes = 10
    base.merge(older)
    XCTAssertEqual(base.relayedKinopoiskRating, 6.4)
  }

  func testAnimeWorkerURL() throws {
    let base = URL(string: "https://w.example")!
    let known = MediaIdentity(kinopubId: 1, imdb: nil, kinopoisk: nil, title: "Фрирен", originalTitle: "Sousou no Frieren",
                              year: 2023, isSeries: true, mal: 52991, isAnime: true)
    // The titles go along with the id: AniLibria is searched by name, matched on the MAL id.
    let knownURL = try XCTUnwrap(MyAnimeListSource.workerURL(base: base, identity: known))
    XCTAssertEqual(URLComponents(url: knownURL, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name),
                   ["mal", "title", "title_ru", "year", "kinopub"])
    let search = MediaIdentity(kinopubId: 1, imdb: nil, kinopoisk: nil, title: "Фрирен", originalTitle: "Sousou no Frieren",
                               year: 2023, isSeries: true, isAnime: true)
    let url = try XCTUnwrap(MyAnimeListSource.workerURL(base: base, identity: search))
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertEqual(items.first { $0.name == "title" }?.value, "Sousou no Frieren")
    XCTAssertEqual(items.first { $0.name == "title_ru" }?.value, "Фрирен")
    XCTAssertEqual(items.first { $0.name == "year" }?.value, "2023")
    let film = MediaIdentity(kinopubId: 1, imdb: nil, kinopoisk: nil, title: "Фильм", originalTitle: "Film",
                             year: 2020, isSeries: false)
    XCTAssertNil(MyAnimeListSource.workerURL(base: base, identity: film))
  }

  func testJikanShapeDecodesAsMALDetails() throws {
    let json = #"{"id":52991,"title":"Sousou no Frieren","mean":9.28,"num_scoring_users":712345,"rank":1,"popularity":150,"statistics":{"num_list_users":1300000},"start_date":"2023-09-29","source":"jikan"}"#
    let dto = try JSONDecoder().decode(MALAnimeDetailsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    MyAnimeListSource.apply(dto, to: &meta)
    let rating = try XCTUnwrap(meta.externalRatings.first { $0.kind == .myAnimeList })
    XCTAssertEqual(rating.votes, 712_345)
    XCTAssertEqual(meta.myAnimeListStats?.numListUsers, 1_300_000)
  }

  func testCriticsLiveMapsSitesToExternalRatings() throws {
    let json = #"{"imdb":"tt0111161","rotten_tomatoes":{"url":"https://www.rottentomatoes.com/m/shawshank_redemption","critics":{"score":89,"votes":147,"average":8.4,"certified":true},"audience":{"score":98,"votes":250000,"average":4.7,"verified":false}},"metacritic":{"url":"https://www.metacritic.com/movie/the-shawshank-redemption/","score":82,"votes":22},"letterboxd":{"url":"https://letterboxd.com/film/the-shawshank-redemption/","value":4.6,"votes":3280647,"reviews":370726},"sources":["rottentomatoes","metacritic","letterboxd","mdblist"],"roger_ebert":{"url":null,"stars":3.5}}"#
    let dto = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(json.utf8))
    let ratings = CriticsLiveRatingsSource.ratings(dto)
    let rt = try XCTUnwrap(ratings.first { $0.kind == .rottenTomatoes })
    XCTAssertEqual(rt.value, 89)
    XCTAssertEqual(rt.votes, 147)
    XCTAssertEqual(rt.state, "certified")
    XCTAssertEqual(ratings.first { $0.kind == .rottenTomatoesAudience }?.state, "upright")
    XCTAssertEqual(ratings.first { $0.kind == .metacritic }?.value, 82)
    XCTAssertEqual(ratings.first { $0.kind == .letterboxd }?.votes, 3_280_647)
    let ebert = try XCTUnwrap(ratings.first { $0.kind == .rogerEbert })
    XCTAssertEqual(ebert.value, 3.5)
    XCTAssertEqual(ebert.score10, 8.75)
  }

  func testCriticsLivePendingFlag() throws {
    let quick = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"imdb":"tt1","metacritic":{"score":82},"pending":true,"late":["filmru"]}"#.utf8))
    XCTAssertEqual(quick.pending, true)
    XCTAssertEqual(CriticsLiveRatingsSource.ratings(quick).map(\.kind), [.metacritic])
    let whole = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"imdb":"tt1"}"#.utf8))
    XCTAssertNil(whole.pending)
  }

  func testCriticsLiveMapsCrunchyrollStars() throws {
    let json = #"{"imdb":"tt12343534","rotten_tomatoes":null,"metacritic":null,"letterboxd":null,"crunchyroll":{"url":"https://www.crunchyroll.com/series/GRDV0019R","stars":4.9,"votes":419451,"distribution":null},"sources":["crunchyroll"]}"#
    let dto = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(json.utf8))
    let cr = try XCTUnwrap(CriticsLiveRatingsSource.ratings(dto).first { $0.kind == .crunchyroll })
    XCTAssertEqual(cr.value, 4.9)
    XCTAssertEqual(cr.votes, 419_451)
    XCTAssertEqual(cr.score10, 9.8, accuracy: 0.001)
    XCTAssertEqual(cr.url?.absoluteString, "https://www.crunchyroll.com/series/GRDV0019R")

    // The worker's null (the unofficial path failed): no badge.
    let none = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"imdb":"tt1","crunchyroll":null}"#.utf8))
    XCTAssertTrue(CriticsLiveRatingsSource.ratings(none).isEmpty)

    // An unexpected Crunchyroll shape drops only Crunchyroll.
    let odd = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"metacritic":{"score":82},"crunchyroll":{"stars":"x"}}"#.utf8))
    XCTAssertEqual(CriticsLiveRatingsSource.ratings(odd).map(\.kind), [.metacritic])
  }

  func testLiveCriticsWinOverTraktsRelay() {
    var live = TitleMetadata()
    live.externalRatings = [ExternalRating(kind: .rottenTomatoes, value: 95, votes: 242)]
    var trakt = TitleMetadata()
    trakt.externalRatings = [ExternalRating(kind: .rottenTomatoes, value: 90)]
    live.merge(trakt)
    XCTAssertEqual(live.externalRatings.first { $0.kind == .rottenTomatoes }?.value, 95)
  }
  func testCriticsLiveMapsUsersConsensusFilmRuAndBars() throws {
    let json = #"""
    {"imdb":"tt15239678",
     "rotten_tomatoes":{"url":"https://www.rottentomatoes.com/m/dune_part_two",
       "critics":{"score":92,"votes":466,"certified":true,"positive":429,"negative":37,"consensus":"Visually thrilling."},
       "audience":{"score":95,"votes":5000,"consensus":"Nearly three hours of epic."}},
     "metacritic":{"score":79,"votes":62},
     "metacritic_user":{"url":"https://www.metacritic.com/movie/dune-part-two/user-reviews/","score":8.4,"votes":1805,"positive":1564,"mixed":121,"negative":120},
     "filmru":{"url":"https://www.film.ru/movies/dyuna-chast-2","value":8.09,"votes":1127,"distribution":[67,32,16,18,24,38,96,194,180,462]},
     "letterboxd":{"value":4.4,"votes":3000000,"reviews":370726},
     "crunchyroll":{"stars":4.9,"votes":861453,"distribution":{"1":2,"2":1,"3":1,"4":3,"5":93}}}
    """#
    let dto = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(json.utf8))
    let ratings = CriticsLiveRatingsSource.ratings(dto)
    XCTAssertEqual(ratings.first { $0.kind == .rottenTomatoes }?.consensus, "Visually thrilling.")
    XCTAssertEqual(ratings.first { $0.kind == .rottenTomatoesAudience }?.consensus, "Nearly three hours of epic.")
    let users = try XCTUnwrap(ratings.first { $0.kind == .metacriticUser })
    XCTAssertEqual(users.value, 8.4)
    XCTAssertEqual(users.votes, 1805)
    XCTAssertEqual(users.score10, 8.4)
    let filmRu = try XCTUnwrap(ratings.first { $0.kind == .filmRu })
    XCTAssertEqual(filmRu.value, 8.09)
    XCTAssertEqual(filmRu.distribution?.last, 462)
    XCTAssertEqual(ratings.first { $0.kind == .letterboxd }?.reviews, 370_726)
    XCTAssertEqual(ratings.first { $0.kind == .crunchyroll }?.distribution, [2, 1, 1, 3, 93])

    // A user score Metacritic has not published («tbd») is no badge.
    let tbd = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"metacritic_user":{"score":8,"votes":0}}"#.utf8))
    XCTAssertTrue(CriticsLiveRatingsSource.ratings(tbd).isEmpty)
  }

  func testIMDbDistributionLandsBesideTheScore() throws {
    let json = #"{"imdb_id":"tt15239678","imdb":{"value":8.4,"votes":812215},"distribution":[10763,3902,3462,6460,11659,29476,81746,216061,220956,227730],"source":"graphql"}"#
    let dto = try JSONDecoder().decode(KinopoiskLiveRatingsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    KinopoiskLiveRatingsSource.applyIMDb(dto, to: &meta)
    XCTAssertEqual(meta.imdbDistribution.count, 10)
    XCTAssertEqual(meta.imdbDistribution.last, 227_730)
    // A merged copy without bars keeps them; the later copy fills a kept rating's bars.
    var later = TitleMetadata()
    later.merge(meta)
    XCTAssertEqual(later.imdbDistribution.first, 10_763)
  }

  func testKeptRatingTakesBarsFromTheLaterCopy() {
    var first = TitleMetadata()
    first.externalRatings = [ExternalRating(kind: .aniList, value: 91, votes: 7)]
    var device = TitleMetadata()
    var withBars = ExternalRating(kind: .aniList, value: 90, votes: 7)
    withBars.distribution = [0, 0, 0, 0, 0, 0, 0, 0, 2, 5]
    device.externalRatings = [withBars]
    first.merge(device)
    XCTAssertEqual(first.externalRatings.first?.value, 91)
    XCTAssertEqual(first.externalRatings.first?.distribution, [0, 0, 0, 0, 0, 0, 0, 0, 2, 5])
  }
}
