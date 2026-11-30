//
//  MediaItemTVSectionsTests.swift
//  PiraticTests
//
//  What the tvOS detail page says under the hero, and in what order — one pure function,
//  `MediaItemTVSections.make`, over the `film` fixture (a film with every part populated).
//  Sasha's order of 2026-10-06:
//
//      Ratings (+ a count of reviews) · Cast & Crew (one row) · Similar (actors | director | genre) ·
//      Stills | Facts ·
//      Type, Year, Countries, Genres · Collections and other selections ·
//      Video | Audio | Subtitles
//
//  and what Sasha asked for on top of it the same day: professions as subheadings, no
//  profession on a card, several directors in a row of their own, the cast ranked and
//  trimmed, no captions on covers, the type as an SF Symbol.
//

#if os(tvOS)
import KinoPubBackend
import PiraticMetadata
import UIKit
import XCTest
@testable import Piratic
@testable import PiraticUI

@MainActor
final class MediaItemTVSectionsTests: XCTestCase {

  private let fixture = DetailFixture.film

  /// Similar, the lead's and the director's other work, a collection (which has a page of its
  /// own). The shelves overlap — two titles are both alike and the lead's, one is the lead's and
  /// the director's — as real ones do.
  private var cards: [MediaCard] { DetailFixture.similarItems().map(MediaCard.init) }

  private var rows: [MediaRow] {
    let cards = self.cards
    return [
      MediaRow(id: "similar", title: "Похожие", cards: Array(cards[0..<5])),
      MediaRow(id: "director-1", title: "Ещё от режиссёра", cards: Array(cards[5...])),
      MediaRow(id: "actor-7", title: "Ещё с Томом Холландом", cards: Array(cards[3..<7])),
      MediaRow(id: "collection-178", title: "22 фильма о криминальной России", cards: cards,
               destination: Route.detailsById(1))
    ]
  }

  private let authorGroup = MediaItemModel.RelatedPeopleGroup(title: "От этого режиссёра", isPending: false)
  private let castGroup = MediaItemModel.RelatedPeopleGroup(title: "Эти же актёры", isPending: false)

  private func input(_ configure: (inout MediaItemTVSections.Input) -> Void = { _ in })
  -> MediaItemTVSections.Input {
    var input = MediaItemTVSections.Input(mediaItem: fixture.makeItem(),
                                          metadata: fixture.metadata,
                                          likeCount: 145,
                                          dislikeCount: 19,
                                          relatedRows: rows,
                                          authorGroup: authorGroup,
                                          castGroup: castGroup,
                                          preferredLanguages: ["ru"])
    // The tile row's tests; the viewers' and critics' cards have their own below.
    input.ratingsSummaryCards = false
    configure(&input)
    return input
  }

  private func groupIDs(_ section: TVPageSection) -> [String] { section.groups.map(\.id) }

  // MARK: - Order

  func testSectionsComeInTheOrderOfTheDesign() {
    let sections = MediaItemTVSections.make(input())
    XCTAssertEqual(sections.map(\.id),
                   ["ratings", "credits", "similar", "stills-facts",
                    "collection-178", "advisory", "specs"])
  }

  func testRowsOfTwoAreOneStripOfTitledGroups() {
    let sections = MediaItemTVSections.make(input())
    func strip(_ id: String) -> TVPageSection { sections.first { $0.id == id }! }

    XCTAssertEqual(groupIDs(strip("ratings")), ["scores"], "the reviews are a card in the scores' row, not a group")
    XCTAssertEqual(groupIDs(strip("credits")), ["people"], "one row of people, no sections inside it")
    XCTAssertEqual(groupIDs(strip("similar")), ["cast", "director", "genres"])
    XCTAssertEqual(groupIDs(strip("stills-facts")), ["stills", "facts", "awards"])
    XCTAssertEqual(strip("ratings").kind, .strip)
    // Three untitled stacked columns — no title strip over the table.
    XCTAssertEqual(groupIDs(strip("specs")), ["languages", "video", "info"])
    XCTAssertTrue(strip("specs").groups.allSatisfy { $0.title == nil })
  }

  /// One heading over three groups of posters, the way Cast & Crew is one over its professions
  /// (Sasha, 2026-10-11): the same actors, this director, then alike by genre — Home's poster,
  /// six across, with Home's own caption (none) — and the collections stay rows of their own
  /// below the tags.
  func testSimilarIsOneHeadingOverThreeGroupsOfPosters() throws {
    let sections = MediaItemTVSections.make(input())
    let similar = try XCTUnwrap(sections.first { $0.id == "similar" })
    XCTAssertEqual(similar.kind, .strip)
    XCTAssertEqual(similar.title, "Similar".localized)
    XCTAssertEqual(similar.groups.map(\.title), ["Эти же актёры", "От этого режиссёра",
                                                  "Фантастика, боевик, приключения"])
    for group in similar.groups {
      XCTAssertEqual(group.cell, .poster, "\(group.id): Home's poster")
      XCTAssertEqual(group.columns, 6, "\(group.id): six across, like every shelf")
      XCTAssertTrue(group.isSubheading, "\(group.id): under a heading of its own")
      XCTAssertTrue(group.items.allSatisfy { if case .card = $0 { return true } else { return false } },
                    "\(group.id): a group ends in its last cover — no See all tile")
    }
    let ids = sections.map(\.id)
    XCTAssertLessThan(ids.firstIndex(of: "credits")!, ids.firstIndex(of: "similar")!)
    XCTAssertLessThan(ids.firstIndex(of: "similar")!, ids.firstIndex(of: "stills-facts")!)
    XCTAssertLessThan(ids.firstIndex(of: "stills-facts")!, ids.firstIndex(of: "collection-178")!)
    XCTAssertFalse(ids.contains("tags"), "the strip of type, country and genre pills is gone")
    XCTAssertLessThan(ids.firstIndex(of: "collection-178")!, ids.firstIndex(of: "specs")!)
    XCTAssertFalse(ids.contains("director-1") || ids.contains("actor-7"), "the people's shelves are groups now")
  }

  /// A title shows once, under the first group that has it: actors, then the director, then genre.
  func testATitleOnTwoShelvesIsUnderTheFirstGroupThatHasIt() throws {
    let similar = try XCTUnwrap(MediaItemTVSections.make(input()).first { $0.id == "similar" })
    func ids(_ group: String) -> [Int] {
      similar.groups.first { $0.id == group }!.items.compactMap { $0.card?.id }
    }
    let all = cards.map(\.id)
    XCTAssertEqual(ids("cast"), Array(all[3..<7]))
    XCTAssertEqual(ids("director"), [all[7]], "the director's, less what the actors already hold")
    XCTAssertEqual(ids("genres"), Array(all[0..<3]), "alike, less what the actors hold")
    let every = ids("cast") + ids("director") + ids("genres")
    XCTAssertEqual(Set(every).count, every.count, "no title twice in one row")
    // The same title in two groups is still two distinct items, should a page ever ask for it.
    XCTAssertEqual(Set((0..<similar.items.count).map(similar.itemID(at:))).count, similar.items.count)
  }

  /// Ten covers at most in a group (Sasha, 2026-10-11) — and each group takes its ten from what
  /// the groups before it left, so a long shelf never starves the next.
  func testAGroupHoldsTenCoversAtMostAndTakesThemFromWhatIsLeft() throws {
    func shelf(_ id: String, _ range: Range<Int>) -> MediaRow {
      MediaRow(id: id, title: id, cards: range.map {
        MediaCard(DetailFixture.posterItem(id: 7_000 + $0, title: "T\($0)", year: 2020, seed: $0))
      })
    }
    let similar = try XCTUnwrap(MediaItemTVSections.make(input {
      $0.relatedRows = [shelf("actor-1", 0..<14), shelf("director-1", 5..<30), shelf("similar", 0..<40)]
    }).first { $0.id == "similar" })
    func ids(_ group: String) -> [Int] {
      similar.groups.first { $0.id == group }!.items.compactMap { $0.card?.id }.map { $0 - 7_000 }
    }
    XCTAssertEqual(ids("cast"), Array(0..<8))
    XCTAssertEqual(ids("director"), Array(8..<16), "5…7 are the actors', so the director's eight start at 8")
    XCTAssertEqual(ids("genres"), Array(16..<24))
    XCTAssertEqual(MediaItemTVSections.similarLimit, 8)
  }

  /// A group is absent once its shelf has come back empty, and the row with it when none is left.
  func testAnEmptyShelfLeavesItsGroupAndAnEmptyRowLeavesTheSection() {
    let withoutPeople = MediaItemTVSections.make(input {
      $0.relatedRows = $0.relatedRows.filter { $0.id == "similar" || $0.id == "collection-178" }
    })
    XCTAssertEqual(withoutPeople.first { $0.id == "similar" }?.groups.map(\.id), ["genres"])

    let none = MediaItemTVSections.make(input { $0.relatedRows = [] })
    XCTAssertNil(none.first { $0.id == "similar" })
  }

  /// With no Similar the genre floor takes its place — and says which genres it asked for.
  func testTheGenreFloorStandsInForSimilar() throws {
    let sections = MediaItemTVSections.make(input {
      $0.relatedRows = [MediaRow(id: "genre-4-8", title: "Ещё: фантастика · приключения", cards: cards)]
    })
    let similar = try XCTUnwrap(sections.first { $0.id == "similar" })
    XCTAssertEqual(similar.groups.map(\.id), ["genres"])
    XCTAssertEqual(similar.groups[0].title, "Фантастика, приключения")
    XCTAssertNil(sections.first { $0.id == "genre-4-8" }, "it is not a row of its own as well")
  }

  /// Every shelf that is not Similar's is covers and nothing else: no "See all" tile
  /// (Sasha, 2026-10-06 — it named itself on focus, and the footer that allowed gave the covers
  /// beside it a height of their own).
  func testACollectionIsCoversOnlyWithNoSeeAllTile() throws {
    let shelf = try XCTUnwrap(MediaItemTVSections.make(input()).first { $0.id == "collection-178" })
    XCTAssertEqual(shelf.caption, .never, "Home's own caption: none")
    XCTAssertTrue(shelf.items.allSatisfy { if case .card = $0 { return true } else { return false } },
                  "a shelf ends in its last cover")
  }

  // MARK: - Absent parts

  func testEmptyPartsAreSimplyAbsent() {
    let sections = MediaItemTVSections.make(input {
      $0.metadata = TitleMetadata()
      $0.relatedRows = []
    })
    let ids = sections.map(\.id)
    XCTAssertEqual(ids, ["ratings", "credits", "specs"],
                   "no similar, no stills or facts, no other shelves")
    XCTAssertEqual(groupIDs(sections[0]), ["scores"])
    XCTAssertFalse(sections[0].items.contains { if case .info(.reviews) = $0 { return true } else { return false } },
                   "no reviews, so nothing to count")
    XCTAssertEqual(groupIDs(sections[1]), ["people"], "kino.pub's own credits need no metadata")
  }

  /// A person's shelf still in flight holds its group as skeleton posters under its own words,
  /// so the row does not jump when it lands — and two of them at once are two distinct runs.
  func testShelvesStillInFlightHoldTheirPlaceAsSkeletonPosters() throws {
    let sections = MediaItemTVSections.make(input {
      $0.relatedRows = []
      $0.authorGroup = .init(title: "От этого режиссёра", isPending: true)
      $0.castGroup = .init(title: "Эти же актёры", isPending: true)
    })
    let similar = try XCTUnwrap(sections.first { $0.id == "similar" })
    XCTAssertEqual(similar.groups.map(\.id), ["cast", "director"])
    XCTAssertEqual(similar.groups.map(\.title), ["Эти же актёры", "От этого режиссёра"])
    XCTAssertTrue(similar.groups.allSatisfy { $0.cell == .poster && $0.items.count == 6 })
    XCTAssertTrue(similar.items.allSatisfy {
      switch $0 {
      case .placeholder, .groupTitle: return true
      default: return false
      }
    })
    XCTAssertEqual(Set((0..<similar.items.count).map(similar.itemID(at:))).count, similar.items.count,
                   "both groups hold placeholder 0…5: the group tells them apart")
  }

  // MARK: - Scores and reviews

  func testScoresAreOrderedByAudienceAndKinoPubCarriesItsThumbs() {
    let ratings = MediaItemTVSections.make(input()).first { $0.id == "ratings" }!
    let scores = ratings.groups[0].items.compactMap { item -> TVPageInfoCard.Rating? in
      if case .info(.rating(let rating)) = item { return rating }
      return nil
    }
    XCTAssertEqual(scores.map(\.id), ["IMDb", "Кинопоиск", "TMDB", "KinoPub"])
    let kinoPub = scores.first { $0.id == "KinoPub" }!
    XCTAssertEqual(kinoPub.thumbs?.up, 145.formatted(.number.grouping(.automatic)))
    XCTAssertEqual(kinoPub.thumbs?.down, 19.formatted(.number.grouping(.automatic)))
    XCTAssertEqual(kinoPub.thumbs?.mark, .some(.none), "outline until the viewer has voted")
    XCTAssertNil(kinoPub.caption, "its thumbs are its caption")

    let voted = MediaItemTVSections.make(input { $0.myVote = .down }).first { $0.id == "ratings" }!
    let votedKinoPub = voted.groups[0].items.compactMap { item -> TVPageInfoCard.Rating? in
      if case .info(.rating(let rating)) = item { return rating }
      return nil
    }.first { $0.id == "KinoPub" }!
    XCTAssertEqual(votedKinoPub.thumbs?.mark, .down)
  }

  /// Nobody has voted, and the card is still there: Select on it is how a vote starts.
  /// The mark stands alone, and the line under it says so.
  func testKinoPubWithNoVotesIsStillACard() {
    let ratings = MediaItemTVSections.make(input {
      $0.likeCount = 0
      $0.dislikeCount = 0
    }).first { $0.id == "ratings" }!
    let scores = ratings.groups[0].items.compactMap { item -> TVPageInfoCard.Rating? in
      if case .info(.rating(let rating)) = item { return rating }
      return nil
    }
    let kinoPub = scores.first { $0.id == "KinoPub" }
    XCTAssertNotNil(kinoPub, "a title on kino.pub can be rated before anyone else has")
    XCTAssertTrue(kinoPub?.hidesNumber == true)
    XCTAssertNil(kinoPub?.value)
    XCTAssertNil(kinoPub?.caption)
    XCTAssertEqual(kinoPub?.thumbs?.up, 0.formatted(.number.grouping(.automatic)))
    XCTAssertEqual(kinoPub?.thumbs?.down, 0.formatted(.number.grouping(.automatic)))
    XCTAssertEqual(kinoPub?.thumbs?.mark, .some(.none))
  }

  /// Kinopoisk counts voters long before it prints a number: the card has no number — it
  /// draws a dash, which is the cell's — and still says how many voted.
  func testASourceWithVotersButNoScoreHasNoNumberAndSaysHowManyVoted() {
    let score = RatingSources.Score(id: "Кинопоиск", logo: .kinopoisk, value: nil, votes: 44,
                                    display: "—", url: nil)
    let rating = MediaItemTVSections.rating(score, input())
    XCTAssertNil(rating.value)
    XCTAssertTrue(rating.caption?.hasPrefix("44") == true, "the voters are written out: \(rating.caption ?? "nil")")
    XCTAssertNil(rating.thumbs)

    let rated = RatingSources.Score(id: "IMDb", logo: .imdb, value: 6.5, votes: 1567, display: "6.5", url: nil)
    XCTAssertEqual(MediaItemTVSections.rating(rated, input()).value, "6.5")
  }

  /// A score has two lines to say; it is not as tall as a review's card beside it.
  func testAScoreCardIsLowerThanTheCardsBesideIt() {
    let rating = TVPageInfoCard.rating(.init(id: "IMDb", source: .imdb, title: "IMDb", value: "6.5", caption: "1 567"))
    let review = TVPageInfoCard.review(MediaItemTVSections.review(fixture.metadata.reviews[0], index: 0))
    XCTAssertLessThan(rating.height(forWidth: 256), review.height(forWidth: 256))
    XCTAssertEqual(review.height(forWidth: 256), TVPageLayout.infoCardHeight)
  }

  /// The reviews' words are not on the detail page (Sasha, 2026-10-11): the scores' row ends in a
  /// card that counts them and says how they were meant — the source's total, with its three tones.
  func testTheScoresRowEndsInACardThatCountsTheReviews() throws {
    let ratings = try XCTUnwrap(MediaItemTVSections.make(input()).first { $0.id == "ratings" })
    guard case .info(.reviews(let card))? = ratings.items.last else { return XCTFail("no count card at the end") }
    XCTAssertEqual(card.count, "11", "the source's total, from the summary")
    XCTAssertEqual(card.tones, .init(positive: "7", negative: "1", neutral: "3"))
    XCTAssertEqual(card.title, "Reviews".localized)
    XCTAssertTrue(card.accessibilityLabel.contains("11"))
    // No review card — no text of one — anywhere on the page.
    let page = MediaItemTVSections.make(input())
    XCTAssertFalse(page.flatMap(\.items).contains { if case .info(.review) = $0 { return true } else { return false } })
  }

  func testWithNoSummaryTheCountIsWhatWeHold() throws {
    let card = try XCTUnwrap(MediaItemTVSections.reviewsCard(input { $0.metadata.reviewsSummary = nil }))
    XCTAssertEqual(card.count, "3")
    XCTAssertEqual(card.tones, .init(positive: "1", negative: "1", neutral: "1"), "tallied from the reviews' own tones")
    XCTAssertNil(MediaItemTVSections.reviewsCard(input {
      $0.metadata.reviewsSummary = nil
      $0.metadata.reviews = []
    }), "nothing to count, no card")
  }

  func testReviewCardsCarryTheReviewSelectedInTheSheet() {
    let reviews = fixture.metadata.reviews.enumerated().map { MediaItemTVSections.review($1, index: $0) }
    XCTAssertEqual(reviews.map(\.id), ["0", "1", "2"])
    XCTAssertEqual(reviews.map(\.presentation.review), fixture.metadata.reviews)
  }

  // MARK: - People

  private func people(_ section: TVPageSection) -> [TVUIKitPerson] {
    section.groups.flatMap(\.items).compactMap { item in
      if case .person(let person) = item { return person }
      return nil
    }
  }

  /// A film's director opens the row, then the cast: search's person cards, three across, with
  /// what each is to the title under the name (Sasha, 2026-10-11).
  func testADirectorOpensAFilmsRowThenTheCast() {
    let credits = MediaItemTVSections.make(input()).first { $0.id == "credits" }!
    XCTAssertEqual(credits.groups[0].columns, 3, "the wide card search draws, three across")
    let row = people(credits)
    XCTAssertEqual(row.first?.name, "Дестин Дэниел Креттон")
    XCTAssertEqual(row.first?.caption, "Director".localized, "the role is the card's own subtitle")
    XCTAssertEqual(row.dropFirst().first?.name, "Том Холланд")
    XCTAssertEqual(row.dropFirst().first?.caption, "Питер Паркер", "the character, from TMDB")
  }

  /// "Cast & Crew" over one row — no subheadings inside it.
  func testCastAndCrewIsOneHeadingOverOneRowOfPeople() {
    let credits = MediaItemTVSections.make(input()).first { $0.id == "credits" }!
    XCTAssertEqual(credits.title, "MediaItem_CastAndCrew".localized)
    XCTAssertEqual(credits.groups.count, 1)
    XCTAssertNil(credits.groups[0].title, "no section inside the row")
    XCTAssertEqual(credits.kind, .strip)
    // Ratings is one group — the reviews are a card in it, not a second heading.
    let ratings = MediaItemTVSections.make(input()).first { $0.id == "ratings" }!
    XCTAssertEqual(ratings.groups.map(\.isSubheading), [false])
  }

  func testAnActorWithNoCharacterHasNoCaptionAtAll() {
    let credits = MediaItemTVSections.make(input {
      $0.metadata = TitleMetadata()
    }).first { $0.id == "credits" }!
    let actors = people(credits).filter { MediaItemTVSections.person(from: $0)?.role == .actor }
    XCTAssertFalse(actors.isEmpty)
    XCTAssertTrue(actors.allSatisfy { $0.caption == nil }, "no \"Actor\" under an actor: \(actors.map(\.caption))")
  }

  /// Several directors are still one row with the cast — a row of their own would push the cast off.
  func testSeveralDirectorsShareTheOneRowWithTheCast() {
    let crew = DetailFixture.filmCrew
    let sections = MediaItemTVSections.make(.init(mediaItem: crew.makeItem(), metadata: crew.metadata,
                                                  preferredLanguages: ["ru"]))
    XCTAssertEqual(sections.map(\.id).prefix(2), ["ratings", "credits"])
    let row = people(sections.first { $0.id == "credits" }!)
    XCTAssertEqual(row.prefix(2).map(\.caption), ["Director".localized, "Director".localized])
    XCTAssertEqual(row.prefix(2).map(\.name), ["Энтони Руссо", "Джо Руссо"])
  }

  /// A show's creators close the row, behind the actors, however many there are (Sasha,
  /// 2026-10-11) — and what they are to it is their subtitle.
  func testAShowsCreatorsClosTheRowBehindTheActors() throws {
    let json: [String: Any] = [
      "id": 8, "type": "serial", "subtype": "", "title": "Декстер", "year": 2006,
      "cast": "Майкл К. Холл, Дженнифер Карпентер", "director": "Джеймс Манос-мл., Клайд Филлипс",
      "genres": [Any](), "countries": [Any](), "duration": ["average": 3000, "total": 100_000],
      "langs": 1, "quality": 1080, "plot": "", "posters": ["small": "", "medium": "", "big": "", "wide": ""],
      "finished": true
    ]
    let item = try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
    XCTAssertEqual(item.presentation.authorRole, .creator)
    let sections = MediaItemTVSections.make(.init(mediaItem: item))
    XCTAssertEqual(sections.filter { $0.id.hasPrefix("credits") }.map(\.id), ["credits"], "never a row of their own")
    let row = people(try XCTUnwrap(sections.first { $0.id == "credits" }))
    XCTAssertEqual(row.map(\.name), ["Майкл К. Холл", "Дженнифер Карпентер", "Джеймс Манос-мл.", "Клайд Филлипс"])
    XCTAssertEqual(row.suffix(2).map(\.caption), ["MediaItem_CreatorRole".localized, "MediaItem_CreatorRole".localized])
  }

  /// kino.pub listed the same actor twice (126967). The snapshot cannot.
  func testARepeatedNameInTheCreditsIsOneCard() throws {
    let json: [String: Any] = [
      "id": 126967, "type": "movie", "subtype": "", "title": "T", "year": 2020,
      "cast": "Валид Зуэйтер, Валид Зуэйтер, Том Холланд",
      "director": "Режиссёр",
      "genres": [Any](), "countries": [Any](), "duration": ["average": 6000, "total": 6000],
      "langs": 1, "quality": 1080, "plot": "", "posters": ["small": "", "medium": "", "big": "", "wide": ""]
    ]
    let item = try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
    let credits = try XCTUnwrap(MediaItemTVSections.make(.init(mediaItem: item)).first { $0.id == "credits" })
    let names = people(credits).compactMap { MediaItemTVSections.person(from: $0) }.filter { $0.role == .actor }.map(\.name)
    XCTAssertEqual(names.filter { $0 == "Валид Зуэйтер" }.count, 1)
    XCTAssertEqual(Set((0..<credits.items.count).map(credits.itemID(at:))).count, credits.items.count)
  }

  func testAPersonCardIdPrefersTMDBWhenItHasOne() {
    let named = MediaPerson(name: "Валид Зуэйтер", role: .actor)
    let numbered = MediaPerson(name: "Валид Зуэйтер", role: .actor, tmdbPersonId: 77)
    XCTAssertEqual(MediaItemTVSections.cardID(for: named), "actor:Валид Зуэйтер")
    XCTAssertEqual(MediaItemTVSections.cardID(for: numbered), "actor.tmdb.77")
    XCTAssertNotEqual(MediaItemTVSections.cardID(for: named), MediaItemTVSections.cardID(for: numbered))
    let card = TVUIKitPerson(id: MediaItemTVSections.cardID(for: numbered),
                             name: numbered.name,
                             nameComponents: TVUIKitPerson.nameComponents(from: numbered.name),
                             caption: nil, photoURL: nil)
    XCTAssertEqual(MediaItemTVSections.person(from: card)?.role, .actor)
    XCTAssertEqual(MediaItemTVSections.person(from: card)?.name, "Валид Зуэйтер")
    XCTAssertEqual(MediaItemTVSections.person(from: card)?.tmdbPersonId, 77)
  }

  func testACardNamesThePersonItStandsFor() {
    let credits = MediaItemTVSections.make(input()).first { $0.id == "credits" }!
    let row = people(credits)
    XCTAssertEqual(MediaItemTVSections.person(from: row[0])?.role, .director)
    XCTAssertEqual(MediaItemTVSections.person(from: row[0])?.name, "Дестин Дэниел Креттон")
    XCTAssertEqual(MediaItemTVSections.person(from: row[1])?.role, .actor)
    XCTAssertEqual(MediaItemTVSections.person(from: row[1])?.name, "Том Холланд")
  }

  /// A card of a section, by its id.
  private func specs(in section: TVPageSection) -> [TVPageInfoCard.Spec] {
    section.groups.flatMap(\.items).compactMap { item in
      if case .info(.spec(let spec)) = item { return spec }
      return nil
    }
  }

  /// Faces are for fiction (`showsCastPortraits`): a concert's, an anime's people are text, **under
  /// the table with the audio and the subtitles, with no heading** (Sasha, 2026-10-11) — three
  /// columns: whoever made it first, the cast second, the third not yet used — and not up where the
  /// portraits are, and not in the table's third column.
  func testAConcertHasNoFacesButItsPeopleAreTextUnderTheTable() throws {
    let item = try concert(cast: "Певец Один, Певица Два", director: "Режиссёр Три")
    let sections = MediaItemTVSections.make(.init(mediaItem: item))
    XCTAssertEqual(sections.map(\.id).suffix(2), ["specs", "credits"], "last, under the table")
    XCTAssertNotEqual(sections.map(\.id).first, "credits", "not up with the portraits")
    let credits = try XCTUnwrap(sections.last)
    XCTAssertNil(credits.title, "no Cast & Crew heading")
    XCTAssertEqual(groupIDs(credits), ["authors", "cast"], "creators first, the cast second")
    XCTAssertTrue(credits.groups.allSatisfy { $0.stacked && $0.columns == 3 }, "three columns; the third is left empty")
    XCTAssertFalse(credits.items.contains { if case .person = $0 { return true } else { return false } }, "no portraits")
    let cards = specs(in: credits)
    XCTAssertEqual(cards.map(\.id), ["authors", "cast", "cast.expand"])
    XCTAssertEqual(cards[0].rows.last?.text, "Режиссёр\u{00A0}Три")
    XCTAssertEqual(cards[1].rows.last?.text, "Певец\u{00A0}Один, Певица\u{00A0}Два", "every name, none of them split")

    // And the table has none of it.
    let table = try XCTUnwrap(sections.first { $0.id == "specs" })
    let rowIDs = specs(in: table).flatMap { $0.rows.map(\.id) }
    XCTAssertFalse(rowIDs.contains("author") || rowIDs.contains("cast"), "the people are not in the information column")
  }

  /// A fiction title has portraits and no text credits at the bottom.
  func testAFilmHasNoTextCreditsUnderItsTable() {
    let sections = MediaItemTVSections.make(input())
    XCTAssertEqual(sections.last?.id, "specs")
    XCTAssertEqual(sections.filter { $0.id == "credits" }.count, 1, "the portraits, near the top")
  }

  /// The cast card shows its first names, every one whole — and **always** has the *Развернуть* link
  /// under it, however short the cast (Sasha, 2026-10-11): the one focus stop of the section, which
  /// opens everyone kino.pub lists, a row to a name.
  func testTheCastCardAlwaysHasAnExpandLinkThatOpensEveryone() throws {
    let names = (1...15).map { "Имя Фамилия\($0)" }
    let item = try concert(cast: names.joined(separator: ", "), director: "")
    let credits = try XCTUnwrap(MediaItemTVSections.make(.init(mediaItem: item)).last)
    XCTAssertEqual(groupIDs(credits), ["cast"], "no creators, no column for them")
    let cards = specs(in: credits)
    XCTAssertEqual(cards.map(\.id), ["cast", "cast.expand"])
    XCTAssertEqual(cards[0].rows.last?.text.components(separatedBy: ", ").count, MediaItemTVSections.creditsPreview)
    XCTAssertEqual(cards[1].rows.map(\.style), [.more])
    XCTAssertEqual(cards[1].rows.map(\.text), ["MediaItem_Expand".localized])
    XCTAssertTrue(cards[1].opensInPopup)
    XCTAssertFalse(cards[0].opensInPopup, "names that are only read take no focus")

    var full = MediaItemTVSections.Input(mediaItem: item)
    full.showsEveryLanguage = true
    let everything = specs(in: try XCTUnwrap(MediaItemTVSections.creditsAsText(full).first)).last
    XCTAssertEqual(everything?.rows.map(\.text), names, "every name, a row each")

    // A short cast has the link too.
    let short = try concert(cast: "Один, Два", director: "")
    let shortCredits = try XCTUnwrap(MediaItemTVSections.make(.init(mediaItem: short)).last)
    XCTAssertEqual(specs(in: shortCredits).map(\.id), ["cast", "cast.expand"])
  }

  private func concert(cast: String, director: String) throws -> MediaItem {
    let json: [String: Any] = [
      "id": 5, "type": "concert", "subtype": "", "title": "Концерт", "year": 2020,
      "cast": cast, "director": director,
      "genres": [Any](), "countries": [Any](), "duration": ["average": 5400, "total": 5400],
      "langs": 1, "quality": 1080, "plot": "", "posters": ["small": "", "medium": "", "big": "", "wide": ""],
      "finished": false
    ]
    return try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
  }

  // MARK: - Ranking the cast

  private func member(_ name: String, order: Int? = nil, episodes: Int? = nil) -> CastMember {
    CastMember(name: name, department: "Acting", episodeCount: episodes, order: order)
  }

  private func ranked(_ listed: [CastMember], _ others: [CastMember] = [], episodic: Bool) -> [String] {
    CastRanking.ranked(listed: listed, others: others, isEpisodic: episodic).map(\.name)
  }

  /// The rule (Sasha, 2026-11-24): everyone kino.pub lists, in kino.pub's order, then the
  /// rest of a series' cast by episode count — up to `castLimit`, guests left out.
  func testKinoPubsListComesFirstThenTheTopByEpisodes() {
    let listed = [member("lead", episodes: 100), member("unmatched"), member("guest", episodes: 3)]
    let others = [member("edge", episodes: 20), member("one-off", episodes: 1),
                  member("star", episodes: 90), member("under", episodes: 19)]
    XCTAssertEqual(ranked(listed, others, episodic: true), ["lead", "unmatched", "guest", "star", "edge"],
                   "kino.pub's names stay whatever their episode count; 100 episodes make 20 the floor for the rest")
  }

  /// Sasha's 2026-11-24 series: the worker spells kino.pub's names differently and only the
  /// first one matched — the rail showed two people out of forty.
  func testAKinoPubNameTheWorkerCannotMatchIsStillOnTheRail() {
    var meta = TitleMetadata()
    meta.cast = [
      CastMember(name: "Чи Чхан-ук", localizedName: "Ji Chang-wook", tmdbPersonId: 1, episodeCount: 12, order: 0),
      CastMember(name: "До Кён Су", localizedName: "Doh Kyung-soo", tmdbPersonId: 2, episodeCount: 12, order: 1),
      CastMember(name: "Ли Кван Су", localizedName: "Lee Kwang-soo", tmdbPersonId: 3, episodeCount: 12, order: 2),
      CastMember(name: "Чо Юн-су", tmdbPersonId: 4, episodeCount: 12, order: 3),
      CastMember(name: "Ян Дон-гын", tmdbPersonId: 5, episodeCount: 12, order: 6),
      CastMember(name: "Гость", tmdbPersonId: 6, episodeCount: 1, order: 30)
    ]
    let rail = CastRanking.rail(names: ["Чи Чхан-ук", "То Гён-су", "Ли Гван-су", "Нет В Базе"],
                                metadata: meta, isEpisodic: true)
    XCTAssertEqual(rail.map(\.name), ["Чи Чхан-ук", "То Гён-су", "Ли Гван-су", "Нет В Базе", "Чо Юн-су", "Ян Дон-гын"],
                   "kino.pub's spelling and order, nobody twice, the guest out")
    XCTAssertEqual(rail[1].tmdbPersonId, 2, "«То Гён-су» is TMDB's «До Кён Су»")
    XCTAssertEqual(rail[2].episodeCount, 12)
  }

  /// A film: kino.pub's list as it is — billing never reshuffles it — then TMDB's billed
  /// cast fills, bit parts (`order >= castLimit`) left out.
  func testAFilmKeepsKinoPubsListAndFillsByBilling() {
    let listed = [member("lead", order: 0), member("bit", order: 40), member("unknown")]
    let others = [member("third", order: 5), member("extra", order: 30), member("second", order: 2)]
    XCTAssertEqual(ranked(listed, others, episodic: false), ["lead", "bit", "unknown", "second", "third"])
    XCTAssertEqual(ranked([member("a"), member("b")], episodic: false), ["a", "b"], "no TMDB: kino.pub's list")
  }

  /// Mutiny listed Jason Statham first. TMDB billed him tenth. Billing must not move him.
  func testStathamLeadsMutinyEvenWhenTmdbBillsHimTenth() {
    let listed = [member("Jason Statham", order: 9), member("billed-0", order: 0)]
    let others = (1..<9).map { member("billed-\($0)", order: $0) }
    XCTAssertEqual(ranked(listed, others, episodic: false).first, "Jason Statham")
  }

  /// Трудно быть богом listed Bondarchuk third. An unknown with better TMDB billing
  /// must not climb over him.
  func testBondarchukStaysTopThreeInHardToBeAGod() {
    let names = ranked([member("Леонид Ярмольник", order: 1), member("Евгений Герчаков", order: 2),
                        member("Фёдор Бондарчук", order: 5)],
                       [member("unknown", order: 0)], episodic: false)
    XCTAssertEqual(Array(names.prefix(3)), ["Леонид Ярмольник", "Евгений Герчаков", "Фёдор Бондарчук"])
  }

  /// Dexter's own Dexter: kino.pub's first name, no TMDB episode count, used to vanish as a guest.
  func testDexterLeadIsPresentWhenTmdbCannotMatchHim() {
    let names = ranked([member("Майкл К. Холл"), member("Дженнифер Карпентер", episodes: 96)],
                       [member("Десмонд Харрингтон", episodes: 84), member("guest", episodes: 3)], episodic: true)
    XCTAssertEqual(names, ["Майкл К. Холл", "Дженнифер Карпентер", "Десмонд Харрингтон"])
  }

  /// The worker's people fill up to a dozen; kino.pub's own list is never cut to it.
  func testTheWorkerFillsUpToADozenButKinoPubsListIsNeverCut() {
    let others = (0..<30).map { member("tmdb\($0)", order: $0) }
    XCTAssertEqual(ranked([member("kp")], others, episodic: false).count, CastRanking.castLimit)
    let longList = (0..<15).map { member("kp\($0)") }
    XCTAssertEqual(ranked(longList, others, episodic: false), longList.map(\.name))
    XCTAssertEqual(MediaItemTVSections.castLimit, 12)
  }

  /// The fixture lists two bit parts first: they stay where kino.pub put them, and so does
  /// everyone else kino.pub names.
  func testTheCrewFixtureKeepsKinoPubsWholeListInItsOrder() {
    let crew = DetailFixture.filmCrew
    let item = crew.makeItem()
    let sections = MediaItemTVSections.make(.init(mediaItem: item, metadata: crew.metadata,
                                                  preferredLanguages: ["ru"]))
    let cast = people(sections.first { $0.id == "credits" }!)
      .filter { MediaItemTVSections.person(from: $0)?.role == .actor }.map(\.name)
    XCTAssertEqual(cast, item.castMembers, "kino.pub's whole list, in its order: \(cast)")
  }

  // MARK: - Facts

  func testASpoilerStaysHiddenUntilItIsAskedFor() {
    func facts(_ revealed: Set<String>) -> [TVPageInfoCard.Fact] {
      let strip = MediaItemTVSections.make(input { $0.revealedFacts = revealed })
        .first { $0.id == "stills-facts" }!
      return strip.groups.first { $0.id == "facts" }!.items.compactMap { item in
        if case .info(.fact(let fact)) = item { return fact }
        return nil
      }
    }
    // The spoiler (third in kino.pub's list) goes to the end: facts without one first.
    XCTAssertEqual(facts([]).map(\.isHidden), [false, false, false, true])
    XCTAssertEqual(facts([]).last?.id, MediaItemTVSections.factID(2), "its id is its place in the list, not the row")
    XCTAssertEqual(facts([MediaItemTVSections.factID(2)]).map(\.isHidden), [false, false, false, false])
  }

  func testAwardsAreOneCardPerFestival() {
    let strip = MediaItemTVSections.make(input()).first { $0.id == "stills-facts" }!
    let awards = strip.groups.first { $0.id == "awards" }!.items.compactMap { item -> TVPageInfoCard.Spec? in
      if case .info(.spec(let spec)) = item { return spec }
      return nil
    }
    XCTAssertFalse(awards.isEmpty)
    XCTAssertEqual(awards.flatMap(\.rows).count, 2, "every award is a line of its festival's card")
    XCTAssertTrue(awards.allSatisfy(\.opensInPopup))
  }

  /// A prize with three entries or more is one card; the rest one card each; wins first,
  /// then the newest (Sasha, 2026-11-30).
  func testAwardsGroupOnlyBusyPrizesAndPutWinsFirst() {
    let awards = [
      Award(name: "Ника", nominationName: "Лучший фильм", year: 2025, won: false),
      Award(name: "Оскар", nominationName: "Лучший фильм", year: 2024, won: true),
      Award(name: "Оскар", nominationName: "Лучшая мужская роль", year: 2024, won: false),
      Award(name: "Оскар", nominationName: "Лучший монтаж", year: 2024, won: true),
      Award(name: "Сезар", nominationName: "Лучший иностранный фильм", year: 2023, won: true),
    ]
    let items = AwardRowItem.items(awards)
    XCTAssertEqual(items.count, 3)
    guard case .group(let oscar) = items[0] else { return XCTFail("the Oscar's three entries are one card, first") }
    XCTAssertEqual(oscar.entries.map(\.won), [true, true, false], "wins first inside the prize")
    guard case .single(let cesar) = items[1], case .single(let nika) = items[2] else { return XCTFail() }
    XCTAssertEqual(cesar.name, "Сезар", "a win before a newer nomination")
    XCTAssertEqual(nika.name, "Ника")
  }

  /// IMDb's long tail (critics' circles) after the prizes people know, even its wins.
  func testAwardsPutMajorPrizesBeforeTheLongTail() {
    let awards = [
      Award(name: "Online Film & Television Association", year: 2024, won: true, major: false),
      Award(name: "Эмми", nominationName: "Титры", year: 2009, won: false),
    ]
    let items = AwardRowItem.items(awards)
    guard case .single(let first) = items.first else { return XCTFail() }
    XCTAssertEqual(first.name, "Эмми")
  }

  func testCollectionAwardsOnlyWhereKinopoiskHasNone() {
    var input = MediaItemTVSections.Input(mediaItem: MediaItem.mock())
    input.collectionAwards = KinopubAwardCollections.awards(collectionIDs: [10, 999, 91])
    XCTAssertEqual(input.awards.map(\.name), ["Оскар", "Берлинский кинофестиваль"])
    input.metadata.awards = [Award(name: "Ника")]
    XCTAssertEqual(input.awards.map(\.name), ["Ника"])
  }

  // MARK: - Specifications

  private func table(_ configure: (inout MediaItemTVSections.Input) -> Void = { _ in }) -> TVPageSection {
    MediaItemTVSections.make(input(configure)).first { $0.id == "specs" }!
  }

  private func spec(_ id: String, _ configure: (inout MediaItemTVSections.Input) -> Void = { _ in })
  -> TVPageInfoCard.Spec? {
    specs(in: table(configure)).first { $0.id == id }
  }

  /// The table is three columns at most, always, a gutter apart and sharing the width equally —
  /// each a stack of cards, one to an item, so focus goes from item to item (Sasha, 2026-10-11).
  func testTheTableIsThreeStackedColumnsOfCardsThatShareTheWidthEqually() throws {
    let section = table()
    XCTAssertEqual(groupIDs(section), ["languages", "video", "info"])
    XCTAssertTrue(section.groups.allSatisfy { $0.stacked && $0.columns == 3 && $0.title == nil })
    XCTAssertEqual(specs(in: section).map(\.id),
                   ["audio", "subtitles", "resolution", "runtime", "skip", "type", "year", "genres", "countries"],
                   "audio and subtitles each a card; the resolution and the runtime each; skip; every item of the third")

    let plan = TVPageStripPlan(section: section, contentWidth: 1760, sideInset: 80)
    let art = TVPageStripPlan.cardWidth(columns: 3, contentWidth: 1760, share: 3)
    XCTAssertEqual(art, 557)
    XCTAssertEqual(art * 3 + TVHIGGrid.gutter * 2, 1760, accuracy: 3, "edge to edge, less two gutters")
    XCTAssertEqual(Set(plan.frames.map(\.width)).count, 1, "one width for every card")

    // One column: every card of a group at one x, one under the next. Columns a gutter apart.
    let languages = Array(plan.frames[0..<2]), video = Array(plan.frames[2..<4])
    XCTAssertEqual(languages[0].minX, languages[1].minX)
    XCTAssertLessThan(languages[0].maxY, languages[1].maxY)
    XCTAssertEqual(video[0].minX - languages[0].minX, art + TVHIGGrid.gutter, accuracy: 1,
                   "twice the air two cards of a row have")
  }

  /// A column that is missing leaves the others their width — never a fourth, never a stretched one.
  func testAMissingColumnLeavesItsWidthEmpty() {
    XCTAssertEqual(TVPageStripPlan.cardWidth(columns: 3, contentWidth: 1760, share: 3), 557)
    XCTAssertEqual(TVPageStripPlan.cardWidth(columns: 3, contentWidth: 1760, share: 2), 858)
  }

  func testVideoSaysHowBigThenHowLong() throws {
    let video = try XCTUnwrap(table().groups.first { $0.id == "video" })
    let cards = video.items.compactMap { item -> TVPageInfoCard.Spec? in
      if case .info(.spec(let spec)) = item { return spec }
      return nil
    }
    XCTAssertEqual(cards.map(\.id).prefix(2), ["resolution", "runtime"], "the picture first, then how long it runs")
    XCTAssertTrue(cards.allSatisfy { !$0.showsHeader }, "no Video header")
    let resolution = try XCTUnwrap(cards[0].rows.first { $0.id == "resolution" })
    XCTAssertEqual(resolution.text, "3840×1600")
    XCTAssertEqual(resolution.badges, ["4K"])
  }

  func testAudioKeepsTheViewersLanguagesOpenAndFoldsTheRest() throws {
    let audio = try XCTUnwrap(spec("audio")).rows
    let languages = audio.filter { $0.style == .language }
    // The viewer reads Russian; English is the base the table always keeps.
    XCTAssertEqual(languages.map(\.text), [LanguageNames.name(for: "rus"), LanguageNames.name(for: "eng")])
    XCTAssertTrue(languages.allSatisfy { $0.leading == nil }, "no flags on languages")
    XCTAssertEqual(audio.last?.style, .more)
    XCTAssertEqual(audio.last?.text, String(format: "MediaItem_SpecMore".localized, "5"), "+ ещё 5, no glyph")

    // The popup a card opens lists every one.
    let everything = try XCTUnwrap(spec("audio") { $0.showsEveryLanguage = true }).rows
    XCTAssertEqual(everything.filter { $0.style == .language }.count, 7)
    XCTAssertFalse(everything.contains { $0.style == .more })
    XCTAssertTrue(try XCTUnwrap(spec("audio")).opensInPopup)
    XCTAssertTrue(try XCTUnwrap(spec("subtitles")).opensInPopup)
    XCTAssertEqual(try XCTUnwrap(spec("audio")).title, "Audio".localized)
    XCTAssertTrue(try XCTUnwrap(spec("audio")).showsHeader)
  }

  /// A dub is said in words, no glyph (Sasha, 2026-10-11): its kind and every studio, all of them.
  func testADubIsNamedByItsKindAndItsStudiosInWords() throws {
    let details = try XCTUnwrap(spec("audio")).rows.filter { $0.style == .detail }
    XCTAssertEqual(details.count, 4)
    XCTAssertTrue(details.allSatisfy { $0.leading == nil }, "no icon on a category of dub")
    XCTAssertEqual(details[0].text, "\(AudioTracks.localizedKindLabel(rank: 0) ?? ""): Мосфильм")
    XCTAssertEqual(details[1].text, "\(AudioTracks.localizedKindLabel(rank: 1) ?? ""): Кубик\u{00A0}в\u{00A0}Кубе, Пифагор",
                   "every studio, each whole")
    XCTAssertTrue(details.allSatisfy { TVPageSpecRowView.wraps($0) }, "a long list of studios wraps and is never cut")
  }

  /// The languages of the subtitles are one line, two spaces apart (Sasha, 2026-10-11); a note on a
  /// track is in brackets; what is folded away is "+ ещё N".
  func testSubtitlesAreOneLineOfLanguagesTwoSpacesApart() throws {
    let subtitles = try XCTUnwrap(spec("subtitles") { $0.preferredLanguages = ["ru", "en"] }).rows
    let line = try XCTUnwrap(subtitles.first { $0.id == "subtitles.languages" })
    XCTAssertEqual(line.style, .value)
    XCTAssertTrue(line.text.contains("  "), "two spaces between languages: \(line.text)")
    XCTAssertTrue(line.text.contains("(CC)"), "a hard-of-hearing track says so: \(line.text)")
    XCTAssertTrue(line.text.contains("Forced".localized))
    XCTAssertEqual(subtitles.filter { $0.style == .language }.count, 0, "not a row to a language")
    if let more = subtitles.first(where: { $0.style == .more }) {
      XCTAssertTrue(more.text.contains { $0.isNumber }, "a count, and no glyph: \(more.text)")
    }
  }

  /// A title that reports no audio or no subtitles still says so, in a card of its own.
  func testAudioAndSubtitlesSayTheyAreNoneWhenTheTitleReportsNone() throws {
    let item = try concert(cast: "", director: "")
    let table = try XCTUnwrap(MediaItemTVSections.make(.init(mediaItem: item)).first { $0.id == "specs" })
    let cards = specs(in: table)
    XCTAssertEqual(try XCTUnwrap(cards.first { $0.id == "audio" }).rows.map(\.text), ["MediaItem_SpecNoAudio".localized])
    XCTAssertEqual(try XCTUnwrap(cards.first { $0.id == "subtitles" }).rows.map(\.text),
                   ["MediaItem_SpecNoSubtitles".localized])
  }

  /// What the title is, a card to each item: type, year, genres, countries — words that wrap, no
  /// header, and no emoji on a genre.
  func testTheThirdColumnSaysWhatTheTitleIsAnItemToACard() throws {
    let cards = specs(in: table()).filter { ["type", "year", "genres", "countries"].contains($0.id) }
    XCTAssertEqual(cards.map(\.id), ["type", "year", "genres", "countries"])
    XCTAssertTrue(cards.allSatisfy { !$0.showsHeader && !$0.opensInPopup }, "focusable, and Select does nothing")
    func value(_ id: String) -> String? { cards.first { $0.id == id }?.rows.last?.text }
    func caption(_ id: String) -> String? { cards.first { $0.id == id }?.rows.first?.text }
    XCTAssertEqual(value("type"), fixture.makeItem().contentTypeTitleKey.localized)
    XCTAssertEqual(value("year"), "2026")
    XCTAssertTrue(value("genres")?.contains("Фантастика") == true)
    XCTAssertTrue(value("genres")?.unicodeScalars.allSatisfy { !$0.properties.isEmojiPresentation } == true,
                  "genres are words: \(value("genres") ?? "")")
    XCTAssertTrue(value("countries")?.contains("США") == true)
    XCTAssertTrue(value("countries")?.unicodeScalars.allSatisfy { !$0.properties.isEmojiPresentation } == true,
                  "no flags: \(value("countries") ?? "")")
    XCTAssertTrue(cards.flatMap(\.rows).filter { $0.style == .value }.allSatisfy { TVPageSpecRowView.wraps($0) },
                  "words that wrap onto as many lines as they need")
    // Several of each: the plural label.
    XCTAssertEqual(caption("genres"), "MediaItem_TagGenres".localized)
    XCTAssertEqual(caption("countries"), "MediaItem_TagCountries".localized)
  }

  /// The label is singular for one genre or country and plural for several.
  func testGenreAndCountryLabelsFollowTheirNumber() throws {
    let json: [String: Any] = [
      "id": 9, "type": "movie", "subtype": "", "title": "Один", "year": 2020, "cast": "", "director": "",
      "genres": [["id": 4, "title": "Фантастика"]], "countries": [["id": 1, "title": "США"]],
      "duration": ["average": 5400, "total": 5400], "langs": 1, "quality": 1080, "plot": "",
      "posters": ["small": "", "medium": "", "big": "", "wide": ""], "finished": false
    ]
    let item = try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
    let table = try XCTUnwrap(MediaItemTVSections.make(.init(mediaItem: item)).first { $0.id == "specs" })
    let cards = specs(in: table)
    XCTAssertEqual(cards.first { $0.id == "genres" }?.rows.first?.text, "MediaItem_TagGenre".localized)
    XCTAssertEqual(cards.first { $0.id == "countries" }?.rows.first?.text, "MediaItem_TagCountry".localized)
  }

  /// A series has a status, the years it aired in place of a year, and how much of it there is.
  func testASeriesHasAStatusAYearRangeAndHowMuchOfItThereIs() throws {
    func series(finished: Bool) throws -> MediaItem {
      let json: [String: Any] = [
        "id": 6, "type": "serial", "subtype": "", "title": "Сериал", "year": 2019, "cast": "", "director": "",
        "genres": [Any](), "countries": [Any](), "duration": ["average": 2700, "total": 100_000],
        "langs": 1, "quality": 1080, "plot": "", "posters": ["small": "", "medium": "", "big": "", "wide": ""],
        "finished": finished
      ]
      return try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
    }
    func date(_ year: Int) -> Date { Calendar.current.date(from: DateComponents(year: year, month: 6, day: 1))! }
    func cards(_ item: MediaItem, _ configure: (inout TitleMetadata) -> Void) throws -> [TVPageInfoCard.Spec] {
      var metadata = TitleMetadata()
      configure(&metadata)
      let section = try XCTUnwrap(MediaItemTVSections.make(.init(mediaItem: item, metadata: metadata))
        .first { $0.id == "specs" })
      return specs(in: section)
    }

    let running = try cards(series(finished: false)) {
      $0.status = "Returning Series"; $0.firstAirDate = date(2019); $0.numberOfSeasons = 3; $0.numberOfEpisodes = 28
    }
    func value(_ cards: [TVPageInfoCard.Spec], _ id: String) -> String? { cards.first { $0.id == id }?.rows.last?.text }
    XCTAssertEqual(value(running, "year"), String(format: "MediaItem_SinceDate".localized, "2019"), "still airing: since")
    XCTAssertEqual(value(running, "status"), "MediaItem_StatusInProduction".localized)
    XCTAssertEqual(running.first { $0.id == "year" }?.rows.first?.text, "MediaItem_YearsAired".localized,
                   "a series is not given a year")
    XCTAssertEqual(value(running, "volume"), "3 \(SeriesFacts.unit(3, .season)), 28 \(SeriesFacts.unit(28, .episode))")
    // …in the video column, under how long it runs (Sasha, 2026-10-11) — not in the information one.
    var metadata = TitleMetadata()
    metadata.numberOfSeasons = 3; metadata.numberOfEpisodes = 28
    let section = try XCTUnwrap(MediaItemTVSections.make(.init(mediaItem: try series(finished: false), metadata: metadata))
      .first { $0.id == "specs" })
    let video = specs(in: TVPageSection.strip(id: "x", groups: section.groups.filter { $0.id == "video" })).map(\.id)
    XCTAssertEqual(video.suffix(3), ["runtime", "runtime.total", "volume"], "under the duration, in its column")
    let info = specs(in: TVPageSection.strip(id: "x", groups: section.groups.filter { $0.id == "info" })).map(\.id)
    XCTAssertFalse(info.contains("volume"))

    let ended = try cards(series(finished: true)) {
      $0.status = "Ended"; $0.firstAirDate = date(2019); $0.lastAirDate = date(2026)
    }
    XCTAssertEqual(value(ended, "year"), String(format: "MediaItem_YearsRange".localized, "2019", "2026"),
                   "ended: from … to …")
    XCTAssertEqual(value(ended, "status"), "MediaItem_StatusEnded".localized)
  }

  /// A series' runtime is one episode's, with the whole run's in a card beside it.
  func testASeriesSaysHowLongAnEpisodeIsAndHowLongTheWholeRun() throws {
    let json: [String: Any] = [
      "id": 7, "type": "serial", "subtype": "", "title": "Сериал", "year": 2019, "cast": "", "director": "",
      "genres": [Any](), "countries": [Any](), "duration": ["average": 2700, "total": 100_000],
      "langs": 1, "quality": 1080, "plot": "", "posters": ["small": "", "medium": "", "big": "", "wide": ""],
      "finished": false
    ]
    let item = try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
    let table = try XCTUnwrap(MediaItemTVSections.make(.init(mediaItem: item)).first { $0.id == "specs" })
    let cards = specs(in: table)
    XCTAssertEqual(cards.first { $0.id == "runtime" }?.rows.first?.text, "MediaItem_EpisodeRuntime".localized)
    XCTAssertEqual(cards.first { $0.id == "runtime.total" }?.rows.first?.text, "MediaItem_TotalDuration".localized)
  }

  /// A value that is only words is never cut: it takes as many lines as it needs, so a narrow
  /// card is taller than a wide one — and the layout reserves that height before any cell exists.
  func testNamesAreNeverCutACardTakesTheLinesTheyNeed() {
    let names = (1...12).map { "Имя\u{00A0}Фамилия\($0)" }.joined(separator: ", ")
    let row = TVPageInfoCard.Spec.Row(id: "cast", text: names, style: .value)
    let wide = TVPageSpecRowView.height(for: row, width: 900)
    let narrow = TVPageSpecRowView.height(for: row, width: 300)
    XCTAssertGreaterThan(wide, TVPageSpecRowView.height(for: .value), "more than a line of names")
    XCTAssertGreaterThan(narrow, wide, "the narrower the card the more lines")

    let spec = TVPageInfoCard.Spec(id: "info", title: "Информация", showsHeader: false, rows: [row])
    XCTAssertGreaterThan(TVPageSpecContent.height(for: spec, cardWidth: 400),
                         TVPageSpecContent.height(for: spec, cardWidth: 1000))
    // Marks after the words keep the row to one line, which they share.
    let marked = TVPageInfoCard.Spec.Row(id: "r", text: names, badges: ["4K"], style: .value)
    XCTAssertEqual(TVPageSpecRowView.height(for: marked, width: 300), TVPageSpecRowView.height(for: .value))
  }

  /// A card with no header has no room for one: it is its rows and the padding.
  func testACardWithoutAHeaderIsShorterThanOneWith() {
    let rows = [TVPageInfoCard.Spec.Row(id: "a", text: "x", style: .value)]
    let headed = TVPageInfoCard.Spec(id: "a", title: "Audio", rows: rows)
    let bare = TVPageInfoCard.Spec(id: "a", title: "Audio", showsHeader: false, rows: rows)
    XCTAssertLessThan(TVPageSpecContent.height(for: bare, cardWidth: 500), TVPageSpecContent.height(for: headed, cardWidth: 500))
    XCTAssertLessThan(TVPageSpecContent.height(for: bare, cardWidth: 500), TVPageLayout.infoCardHeight,
                      "a card of one line is not as tall as a review's")
  }

  /// Only an item that does something on Select can take focus (Sasha, 2026-10-11): Audio, Subtitles and
  /// the cast's *Expand*; a type, a year, a resolution are text on the page.
  func testOnlyAnItemThatDoesSomethingOnSelectCanTakeFocus() throws {
    let cards = specs(in: table())
    for card in cards {
      let cell = TVPageSpecCell(frame: CGRect(x: 0, y: 0, width: 557, height: 200))
      cell.configure(card)
      XCTAssertEqual(cell.canBecomeFocused, card.opensInPopup, "\(card.id)")
    }
    XCTAssertEqual(cards.filter(\.opensInPopup).map(\.id), ["audio", "subtitles"])
  }

  /// Between two items that are only read the air is half what it is between two blocks — Audio and
  /// Subtitles are blocks and keep theirs (Sasha, 2026-10-11).
  func testTheAirBetweenItemsIsHalfTheAirBetweenBlocks() {
    let block = TVPageSpecContent.blockPadding * 2 + TVPageStripPlan.stackGap
    let item = TVPageSpecContent.itemVerticalPadding * 2 + TVPageStripPlan.stackGap
    XCTAssertEqual(item * 2, block, accuracy: 0.5, "text to text, bottom of one card to the top of the next")
  }

  // MARK: - Viewers and critics

  /// Ratings and Reviews leads with the viewers' card, which counts the viewers' reviews
  /// («отзывы», no tones: Sasha 2026-11-29), then the critics' card when Rotten Tomatoes or
  /// Metacritic answered, kino.pub's own score (the vote), then the reviews themselves.
  func testRatingsAndReviewsLeadWithViewersAndCritics() throws {
    let sections = MediaItemTVSections.make(input { $0.ratingsSummaryCards = true })
    let ratings = try XCTUnwrap(sections.first { $0.id == "ratings" })
    XCTAssertEqual(ratings.title, "MediaItem_RatingsAndReviews".localized)
    XCTAssertEqual(groupIDs(ratings), ["ratings-and-reviews"])
    let items = ratings.groups[0].items
    guard case .info(.scoreSummary(let viewers)) = items[0] else { return XCTFail("viewers first") }
    XCTAssertEqual(viewers.kind, .viewers)
    XCTAssertLessThanOrEqual(viewers.rows.count, ScoreSummary.rowLimit)
    XCTAssertNotNil(viewers.score)
    XCTAssertTrue(viewers.tones.isEmpty, "positive, neutral, negative are the critics' (Sasha, 2026-11-29)")
    XCTAssertTrue(viewers.subtitle?.hasSuffix(localizedViewerReviewsUnit(11)) == true, "viewers write «отзывы»")
    // No Rotten Tomatoes or Metacritic on this title: no critics' card.
    guard case .info(.rating(let vote)) = items[1] else { return XCTFail("kino.pub's score second") }
    XCTAssertEqual(vote.id, MediaItemTVSections.ID.kinoPubScore)
    XCTAssertTrue(items.dropFirst(2).allSatisfy { if case .info(.review) = $0 { return true } else { return false } })
    XCTAssertNotNil(ratings.count, "every vote and review beside the title")
  }

  /// The critics' card is Rotten Tomatoes' and Metacritic's critics alone, counted by theirs.
  func testCriticsCardIsTheCriticsAlone() throws {
    var metadata = TitleMetadata()
    metadata.externalRatings = [
      ExternalRating(kind: .rottenTomatoes, value: 89, votes: 147),
      ExternalRating(kind: .metacritic, value: 82, votes: 22),
    ]
    let summaries = RatingSources.summaries(for: input().mediaItem, metadata: metadata)
    let critics = try XCTUnwrap(summaries.critics)
    XCTAssertEqual(critics.score, 86)
    XCTAssertTrue(critics.tones.isEmpty)
    XCTAssertEqual(critics.subtitle, "169 \(localizedReviewsUnit(169))")
    XCTAssertEqual(Set(critics.rows.compactMap(\.share)), [1, 22.0 / 147], "bars by reviews, like the viewers'")
  }

  /// Kinopoisk's world critics copy Rotten Tomatoes' (Sasha, 2026-11-29): beside the Tomatometer
  /// they are left out, counted neither in the score nor in the reviews; alone they stay.
  func testKinopoiskWorldCriticsGiveWayToRottenTomatoes() throws {
    var metadata = TitleMetadata()
    metadata.externalRatings = [
      ExternalRating(kind: .rottenTomatoes, value: 94, votes: 165),
      ExternalRating(kind: .kinopoiskCritics, value: 7.8, votes: 165),
    ]
    let critics = try XCTUnwrap(RatingSources.summaries(for: input().mediaItem, metadata: metadata).critics)
    XCTAssertEqual(critics.rows.count, 1)
    XCTAssertEqual(critics.subtitle, "165 \(localizedReviewsUnit(165))")
    metadata.externalRatings.removeFirst()
    let alone = try XCTUnwrap(RatingSources.summaries(for: input().mediaItem, metadata: metadata).critics)
    XCTAssertEqual(alone.rows.count, 1)
  }

  /// The critics' card says how their reviews were meant: Rotten Tomatoes' fresh and rotten and
  /// Metacritic's positive, mixed and negative, added up (Sasha, 2026-11-29).
  func testCriticsCardCountsTheCriticsTones() throws {
    var metadata = TitleMetadata()
    metadata.externalRatings = [
      ExternalRating(kind: .rottenTomatoes, value: 98, votes: 135,
                     tones: .init(positive: 132, negative: 3)),
      ExternalRating(kind: .metacritic, value: 95, votes: 30,
                     tones: .init(positive: 29, mixed: 1, negative: 0)),
    ]
    let critics = try XCTUnwrap(RatingSources.summaries(for: input().mediaItem, metadata: metadata).critics)
    XCTAssertEqual(critics.tones.map(\.mood), [.positive, .negative, .neutral])
    XCTAssertEqual(critics.tones.map(\.count), ["161", "3", "1"])
  }

  /// The summary does not depend on the combined rating's switch: the arc always has a score.
  func testSummaryScoreIsOutOfAHundredAndColouredByIt() throws {
    let summaries = RatingSources.summaries(for: fixture.makeItem(), metadata: fixture.metadata,
                                            likeCount: 145, dislikeCount: 19)
    let score = try XCTUnwrap(summaries.viewers?.score)
    XCTAssertTrue((0...100).contains(score))
    XCTAssertGreaterThan(summaries.total, 0)
  }

  /// More sources than rows: the sixth row folds the rest into one row of their marks.
  func testLongSourceListsFoldIntoOneRow() {
    var metadata = fixture.metadata
    metadata.externalRatings = [
      ExternalRating(kind: .trakt, value: 7.1, votes: 300),
      ExternalRating(kind: .rottenTomatoesAudience, value: 80),
      ExternalRating(kind: .letterboxd, value: 3.6, votes: 120),
      ExternalRating(kind: .douban, value: 7.9, votes: 4000),
      ExternalRating(kind: .myShows, value: 4.1, votes: 90)
    ]
    let summaries = RatingSources.summaries(for: fixture.makeItem(), metadata: metadata,
                                            likeCount: 145, dislikeCount: 19)
    let rows = summaries.viewers?.rows ?? []
    XCTAssertEqual(rows.count, ScoreSummary.rowLimit)
    XCTAssertEqual(rows.last?.id, "folded")
    XCTAssertGreaterThan(rows.last?.marks.count ?? 0, 1)
    // Folded sources read as a percentage, never «/ 10» (Sasha, 2026-11-28).
    XCTAssertEqual(rows.last?.value.hasSuffix("%"), true)
    XCTAssertNil(rows.last?.scale)
    let all = RatingSources.summaries(for: fixture.makeItem(), metadata: metadata,
                                      likeCount: 145, dislikeCount: 19, rowLimit: nil)
    XCTAssertGreaterThan(all.viewers?.rows.count ?? 0, ScoreSummary.rowLimit, "the page lists every source")
  }

  /// KinoPub alone is never a viewers' card — 0% or 100%, same rule.
  func testKinopubOnlyHidesViewersCard() throws {
    let item = try kinopubOnlyItem()
    let empty = TitleMetadata()
    let zero = RatingSources.summaries(for: item, metadata: empty, likeCount: 0, dislikeCount: 1)
    XCTAssertNil(zero.viewers)
    XCTAssertEqual(zero.total, 0)

    let liked = RatingSources.summaries(for: item, metadata: empty, likeCount: 4, dislikeCount: 0)
    XCTAssertNil(liked.viewers, "KinoPub-only 100% is still not a viewers' card")
    XCTAssertEqual(liked.total, 0)

    var withAudience = empty
    withAudience.externalRatings = [ExternalRating(kind: .trakt, value: 7.1, votes: 300)]
    let mixed = RatingSources.summaries(for: item, metadata: withAudience,
                                        likeCount: 4, dislikeCount: 0)
    XCTAssertNotNil(mixed.viewers, "an external audience score keeps the card")
  }

  private func kinopubOnlyItem() throws -> MediaItem {
    let json: [String: Any] = [
      "id": 42, "type": "movie", "subtype": "", "title": "Без оценок", "year": 2024,
      "cast": "", "director": "",
      "genres": [Any](), "countries": [Any](), "duration": ["average": 5400, "total": 5400],
      "langs": 1, "quality": 1080, "plot": "",
      "posters": ["small": "", "medium": "", "big": "", "wide": ""],
      "finished": false
    ]
    return try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
  }
}
#endif
