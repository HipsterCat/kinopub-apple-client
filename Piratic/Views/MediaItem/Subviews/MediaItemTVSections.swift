#if os(tvOS)
//
//  MediaItemTVSections.swift
//  Piratic
//
//  The tvOS detail page under the hero, as data: one list of typed `TVPageSection`s, in
//  the order the page reads, drawn by one `TVEmbeddedPage`. The order is **here and only
//  here** (AGENTS.md › The detail page: "Sections are data, empty ones simply absent,
//  order defined in one place").
//
//  What the page says, top to bottom (Sasha, 2026-10-06; `docs/product/detail-sections.md`):
//
//      Ratings (and how many reviews there are)
//      Cast & Crew   (one row of portraits — fiction only)
//      Similar:      the same actors | this director | by genre   (Sasha, 2026-10-11)
//      Stills          | Facts (| Awards)
//      Collections
//      Audio & Subtitles | Video | Information      (three columns at most, filling the width)
//      Creators | Cast                              (as text, no heading — a kind with no faces)
//
//  A `|` is two titled groups in one row that scrolls as one (`TVPageSection.strip`). The
//  playable rails (episodes, versions) are not here: they stay directly under the hero.
//

import Foundation
import UIKit
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

enum MediaItemTVSections {

  /// Everything the sections are drawn from. A value, so what is on the page and in
  /// what order is one pure function a test can call.
  struct Input {
    var mediaItem: MediaItem
    var metadata: TitleMetadata = TitleMetadata()
    var likeCount: Int = 0
    var dislikeCount: Int = 0
    /// The viewer's own thumb, so the kino.pub card can fill the one they cast.
    var myVote: MediaItemUserVote = .none
    /// `MediaItemModel.relatedRows`: Similar first, then the people's, collections' and
    /// genre shelves.
    var relatedRows: [MediaRow] = []
    /// The author and cast shelves as groups of Similar: the words over them, and whether
    /// their query is still in flight (`MediaItemModel.authorGroup` / `castGroup`).
    var authorGroup: MediaItemModel.RelatedPeopleGroup?
    var castGroup: MediaItemModel.RelatedPeopleGroup?
    /// Facts the viewer asked to see in full — a spoiler stays hidden until it is.
    var revealedFacts: Set<String> = []
    var preferredLanguages: [String] = mediaItemPreferredLanguages()
    /// Off on the page, where the languages the viewer reads stay open and the rest fold
    /// into "N more"; on in the popup a column opens, which lists them all.
    var showsEveryLanguage = false
    /// Ratings and Reviews led by the viewers' and critics' cards; off is the row of score tiles
    /// (`FeatureFlags.ratingsSummaryCards`).
    var ratingsSummaryCards = FeatureFlags.ratingsSummaryCards
    /// What the player will offer to skip (`SkipSegmentsPreview`); nil while it is asked.
    var skipPreview: SkipSegmentsPreview?
    /// «Где смотреть» (`MediaItemModel.watchOffers`) and the country it was asked for.
    var watchOffers: [WatchOffer]?
    var watchCountry: String = WhereToWatchPreferences.country
    /// kino.pub's card of a page opened without kino.pub, when kino.pub has the title
    /// (`MediaItemModel.kinoPubCatalogID`): first on «Где смотреть» (Sasha, 2026-12-05).
    var kinoPubCatalogID: Int?
    var kinoPubConnected = false
    /// kino.pub's Oscar and festival collections as awards (`MediaItemModel.collectionAwards`):
    /// used where Kinopoisk lists none.
    var collectionAwards: [Award] = []
    /// An animated title's characters and their voices (`MediaItemModel.characters`).
    var characters: [TitleCharacter] = []
    /// A concert's music (`MediaItemModel.concertMusic`): song covers and the line-up.
    var concertMusic: ConcertMusic?

    var awards: [Award] { metadata.awards.isEmpty ? collectionAwards : metadata.awards }
  }

  /// Ids the page uses to say what a selection was. Strings, because a `TVPageItem` is.
  enum ID {
    static let similar = "similar"
    /// How `MediaItemModel.relatedRows` names the shelves that Similar takes in.
    static let genreShelfPrefix = "genre-"
    static let authorShelfPrefix = "director-"
    static let castShelfPrefix = "actor-"
    static let gallery = "stills"
    static let kinoPubScore = "KinoPub"
    /// A service on «Где смотреть»: this, then its provider id.
    static let watchPrefix = "watch."
    /// kino.pub's card on «Где смотреть» of a page opened without it.
    static let kinoPubWatch = "watch-kinopub"
    /// A song of the setlist: this, then its place in the order (`SetlistTrack.id`).
    static let songPrefix = "song."
    /// A character card: this, then `TitleCharacter.id`. Select opens its voice's page.
    static let characterPrefix = "character."
    /// A performer of a concert's line-up: this, then `ConcertPerformer.id`.
    static let performerPrefix = "performer."
  }

  static func make(_ input: Input) -> [TVPageSection] {
    setlist(input)
      + performers(input)
      + ratings(input)
      + whereToWatch(input)
      + credits(input)
      + characters(input)
      + similar(input)
      + stillsAndFacts(input)
      + selections(input)
      + advisory(input)
      + specifications(input)
      + creditsAsText(input)
  }

  // MARK: - Setlist

  /// A concert's songs, right under its videos: a card each, four across, in order along the
  /// rows — four stacked columns, so Down walks from a song to the one four later. Empty for
  /// everything without a setlist, which is everything but a concert. Select on a song with a
  /// time plays it from there (`MediaItemTVPage`); the cards are also where the album art and
  /// a link to the song go once there is a source.
  static func setlist(_ input: Input) -> [TVPageSection] {
    // The album cover in the number's place once Apple Music has the song (Sasha, 2026-12-06).
    let tracks = SetlistTrack.tracks(of: input.mediaItem, music: input.concertMusic).map {
      TVPageInfoCard.Track(id: ID.songPrefix + "\($0.id)", number: $0.number, title: $0.title, subtitle: $0.detail,
                           artwork: $0.song?.artwork)
    }
    guard !tracks.isEmpty else { return [] }
    let columns = setlistColumns
    let groups = (0..<min(columns, tracks.count)).map { column in
      TVPageGroup(id: "setlist-\(column)", title: nil, columns: columns, stacked: true,
                  gridGap: TVPageGroup.gridGap, items: stride(from: column, to: tracks.count, by: columns).map { .info(.track(tracks[$0])) })
    }
    return [.strip(id: "setlist", title: "MediaItem_Setlist".localized, groups: groups)]
  }

  static let setlistColumns = 4

  /// A concert's line-up as the cast's round portraits (`ConcertPerformer`): «Состав» for a
  /// group, «Исполнитель» for a person. Select opens the person page.
  static func performers(_ input: Input) -> [TVPageSection] {
    let performers = ConcertPerformer.performers(input.concertMusic)
    guard !performers.isEmpty else { return [] }
    let cards = performers.map {
      TVUIKitPerson(id: ID.performerPrefix + $0.id, name: $0.name,
                    nameComponents: TVUIKitPerson.nameComponents(from: $0.name),
                    caption: $0.caption, photoURL: $0.photo)
    }
    let title = (input.concertMusic?.artist?.kind == .group ? "MediaItem_LineUp" : "MediaItem_Performers").localized
    return [.strip(id: "performers", title: title,
                   groups: [TVPageGroup(id: "performers", title: nil, columns: 3, items: cards.map(TVPageItem.person))])]
  }

  /// The performer a line-up card stands for, for the person page; nil for any other card.
  static func performer(for card: TVUIKitPerson, in music: ConcertMusic?, sourceItemID: Int) -> MediaPerson? {
    guard card.id.hasPrefix(ID.performerPrefix) else { return nil }
    let id = String(card.id.dropFirst(ID.performerPrefix.count))
    return ConcertPerformer.performers(music).first { $0.id == id }?.person(sourceItemID: sourceItemID)
  }

  // MARK: - Where to watch

  /// One card per service, best way in first, its logo where the number of a song would be;
  /// the country beside the title. Absent while asked and where nobody has the title.
  static func whereToWatch(_ input: Input) -> [TVPageSection] {
    let offers = input.watchOffers ?? []
    guard !offers.isEmpty || input.kinoPubCatalogID != nil else { return [] }
    var items: [TVPageItem] = []
    if input.kinoPubCatalogID != nil {
      // Signed out it opens kino.pub's sign-in, signed in kino.pub's page of the title.
      let line = input.kinoPubConnected ? WatchOfferText.kind(.flatrate) : "WatchOffer_SignInNeeded".localized
      items.append(.info(.track(TVPageInfoCard.Track(
        id: ID.kinoPubWatch,
        number: "",
        title: "KinoPub".localized,
        subtitle: "WatchOffer_InApp".localized + " · " + line.lowercased(with: .current),
        artwork: nil,
        artworkInitial: "K"))))
    }
    items += offers.map { offer in
      let lines = [WatchOfferText.line(offer, country: input.watchCountry)]
        .compactMap { $0 }.filter { !$0.isEmpty }
      return .info(.track(TVPageInfoCard.Track(
        id: ID.watchPrefix + offer.provider.id,
        number: "",
        title: offer.provider.name,
        subtitle: lines.isEmpty ? nil : lines.joined(separator: " · "),
        artwork: offer.provider.logo,
        artworkInitial: String(offer.provider.name.prefix(1)).uppercased())))
    }
    return [.strip(id: "where-to-watch",
                   title: WhereToWatchPreferences.headerTitle(input.watchCountry),
                   count: nil,
                   groups: [TVPageGroup(id: "where-to-watch", title: nil, columns: setlistColumns, items: items)])]
  }

  // MARK: - Ratings

  /// The scores, one card per source — and, as the last card of the same row, how many reviews
  /// there are and how they were meant (Sasha, 2026-10-11). The reviews' own words are not on this
  /// page any more: that card opens a page of their own.
  static func ratings(_ input: Input) -> [TVPageSection] {
    input.ratingsSummaryCards ? ratingsAndReviews(input) : scoreTiles(input)
  }

  /// Ratings and Reviews as on the other platforms (Sasha, 2026-11-09): the viewers' card, the
  /// critics' card, kino.pub's own score — the card the viewer votes with, as before — then the
  /// first reviews: one row, one height, the count of every vote and review beside the title.
  /// Select on a summary card opens the ratings page. Select on a review opens its sheet.
  static func ratingsAndReviews(_ input: Input) -> [TVPageSection] {
    let summaries = RatingSources.summaries(for: input.mediaItem,
                                            metadata: input.metadata,
                                            likeCount: input.likeCount,
                                            dislikeCount: input.dislikeCount)
    var items: [TVPageItem] = [summaries.viewers, summaries.critics]
      .compactMap { $0 }
      .map { .info(.scoreSummary($0)) }
    let kinoPub = RatingSources.scores(for: input.mediaItem, metadata: input.metadata,
                                       likeCount: input.likeCount, dislikeCount: input.dislikeCount)
      .first { $0.logo == .kinopub }
    if let kinoPub { items.append(.info(.rating(rating(kinoPub, input)))) }
    items += input.metadata.reviews.prefix(reviewLimit).enumerated().map {
      .info(.review(review($1, index: $0)))
    }
    guard !items.isEmpty else { return [] }
    return [.strip(id: "ratings",
                   title: "MediaItem_RatingsAndReviews".localized,
                   count: summaries.total > 0 ? summaries.total.formatted(.number.grouping(.automatic)) : nil,
                   groups: [TVPageGroup(id: "ratings-and-reviews", title: nil, columns: 3, items: items)])]
  }

  /// As many reviews as the rail on the pointer platforms carries.
  static let reviewLimit = 10

  /// The row of score tiles ending in the reviews' count — the variant behind Diagnostics'
  /// «Viewers and Critics cards» switch.
  static func scoreTiles(_ input: Input) -> [TVPageSection] {
    // Roger Ebert and Kinopoisk's critics stay on the critics' card, not in the row of sites.
    let scores = RatingSources.scores(for: input.mediaItem,
                                      metadata: input.metadata,
                                      likeCount: input.likeCount,
                                      dislikeCount: input.dislikeCount)
      .filter(RatingSources.belongsInStrip)
    var items: [TVPageItem] = scores.map { .info(.rating(rating($0, input))) }
    if let reviews = reviewsCard(input) { items.append(.info(.reviews(reviews))) }
    guard !items.isEmpty else { return [] }
    return [.strip(id: "ratings", groups: [TVPageGroup(id: "scores",
                                                        title: "MediaItem_ScoresTitle".localized,
                                                        columns: 6,
                                                        items: items)])]
  }

  /// The count card: the source's total (the proxy pages its reviews, so it is more than the page
  /// carries), and the three tones from its summary — or, with no summary, from the reviews we hold.
  /// Nil when there is nothing to count.
  static func reviewsCard(_ input: Input) -> TVPageInfoCard.Reviews? {
    let metadata = input.metadata
    func formatted(_ number: Int) -> String { number.formatted(.number.grouping(.automatic)) }

    let total: Int
    let tones: (positive: Int, negative: Int, neutral: Int)?
    if let summary = metadata.reviewsSummary, !summary.isEmpty {
      total = summary.total > 0 ? summary.total : metadata.reviews.count
      tones = (summary.positive, summary.negative, summary.neutral)
    } else if !metadata.reviews.isEmpty {
      let held = metadata.reviews.map { $0.sentiment?.uppercased() }
      total = held.count
      tones = (held.filter { $0 == "POSITIVE" }.count, held.filter { $0 == "NEGATIVE" }.count,
               held.filter { $0 != "POSITIVE" && $0 != "NEGATIVE" }.count)
    } else {
      return nil
    }
    guard total > 0 else { return nil }

    let title = "Reviews".localized
    var label = "\(title), \(formatted(total))"
    var cardTones: TVPageInfoCard.Reviews.Tones?
    if let tones {
      cardTones = .init(positive: formatted(tones.positive), negative: formatted(tones.negative),
                        neutral: formatted(tones.neutral))
      label += ". \("Positive".localized) \(tones.positive), \("Negative".localized) \(tones.negative), "
        + "\("Neutral".localized) \(tones.neutral)"
    }
    return TVPageInfoCard.Reviews(id: "reviews", title: title, count: formatted(total), tones: cardTones,
                                  accessibilityLabel: label)
  }

  static func rating(_ score: RatingSources.Score, _ input: Input) -> TVPageInfoCard.Rating {
    let isKinoPub = score.logo == .kinopub
    if score.isPlaceholder {
      // kino.pub's empty card is the vote. Outline thumbs at 0 say what the card is;
      // the other sources have no thumbs, so the caption says there is nothing yet.
      let thumbs: TVPageInfoCard.Rating.Thumbs? = isKinoPub
        ? .init(up: 0.formatted(.number.grouping(.automatic)),
                down: 0.formatted(.number.grouping(.automatic)))
        : nil
      return TVPageInfoCard.Rating(id: score.id, source: score.logo, title: score.id,
                                   value: nil,
                                   caption: thumbs == nil ? "MediaItem_NoRatings".localized : nil,
                                   thumbs: thumbs,
                                   hidesNumber: true)
    }
    var caption: String?
    var thumbs: TVPageInfoCard.Rating.Thumbs?
    if isKinoPub, input.likeCount + input.dislikeCount > 0 {
      let mark: TVPageInfoCard.Rating.Thumbs.Mark
      switch input.myVote {
      case .up: mark = .up
      case .down: mark = .down
      case .none: mark = .none
      }
      thumbs = .init(up: input.likeCount.formatted(.number.grouping(.automatic)),
                     down: input.dislikeCount.formatted(.number.grouping(.automatic)),
                     mark: mark)
    } else if let votes = score.votes, votes > 0 {
      caption = "\(votes.formatted(.number.grouping(.automatic))) \(ratingsUnit(votes))"
    } else if score.value != nil, let label = score.label {
      // «Критики RT» / «Зрители RT» / «Metacritic».
      caption = label
    }
    // Voters but no score yet ("not enough ratings"): no number, and the card says how many voted.
    return TVPageInfoCard.Rating(id: score.id, source: score.logo, title: score.id,
                                 value: score.value == nil ? nil : score.display,
                                 caption: caption, thumbs: thumbs, faint: score.drawsFaint)
  }

  private static func ratingsUnit(_ count: Int) -> String {
    switch localizedPluralForm(count) {
    case 0: return "MediaItem_UnitRatingOne".localized
    case 1: return "MediaItem_UnitRatingFew".localized
    default: return "MediaItem_UnitRatingMany".localized
    }
  }

  static func review(_ review: Review, index: Int) -> TVPageInfoCard.Review {
    TVPageInfoCard.Review(id: "\(index)", presentation: ReviewPresentation(review, locale: AppLanguage.lookupLocale))
  }

  // MARK: - Cast & Crew

  /// Faces are for fiction (`MediaPresentationProfile.showsCastPortraits`): a concert, a
  /// stand-up set, a documentary, a show or anything animated lists its people as text, under the
  /// table at the bottom (`creditsAsText`).
  ///
  /// One heading, "Cast & Crew", over **one row of people with no sections inside it** (Sasha,
  /// 2026-10-11): what each is to the title is the card's own subtitle — the character for an
  /// actor, "Режиссёр" or "Создатель" for whoever made it. A film's director opens the row; a
  /// show's creators close it, behind the actors, and never get a row of their own however many
  /// there are.
  static func credits(_ input: Input) -> [TVPageSection] {
    let profile = input.mediaItem.presentation
    guard profile.showsCastPortraits else { return [] }

    let authors = authorCards(input)
    let cast = castCards(input)
    let people = profile.authorRole == .creator ? cast + authors : authors + cast
    var seen = Set<String>()
    let unique = people.filter { seen.insert($0.id).inserted }
    guard !unique.isEmpty else { return [] }
    return [.strip(id: "credits", title: "MediaItem_CastAndCrew".localized,
                   groups: [TVPageGroup(id: "people", title: nil, columns: 3, items: unique.map(TVPageItem.person))])]
  }

  // MARK: - Characters

  /// An animated title's characters (`MediaPresentationProfile.showsCharacters`) in the cast's
  /// own row, on the same person card: the character's art, its name, and who voices it as
  /// the caption — the way TheTVDB shows an anime's characters (Sasha, 2026-11-29). A
  /// character with no art of its own wears its voice's photo, else the initials.
  static func characters(_ input: Input) -> [TVPageSection] {
    guard input.mediaItem.presentation.showsCharacters, !input.characters.isEmpty else { return [] }
    var seen = Set<String>()
    let cards = input.characters.prefix(castLimit * 2).compactMap { character -> TVUIKitPerson? in
      let id = ID.characterPrefix + character.id
      guard seen.insert(id).inserted else { return nil }
      let name = character.displayName
      return TVUIKitPerson(id: id,
                           name: name,
                           nameComponents: TVUIKitPerson.nameComponents(from: name),
                           caption: character.voice?.displayName,
                           photoURL: character.image ?? character.voice?.photo)
    }
    guard !cards.isEmpty else { return [] }
    return [.strip(id: "characters", title: "MediaItem_CharactersSection".localized,
                   groups: [TVPageGroup(id: "characters", title: nil, columns: 3, items: cards.map(TVPageItem.person))])]
  }

  /// The voice actor a character card stands for, for the person page; nil for any other card.
  static func voicePerson(for card: TVUIKitPerson, in characters: [TitleCharacter],
                          sourceItemID: Int?) -> MediaPerson? {
    guard card.id.hasPrefix(ID.characterPrefix) else { return nil }
    let id = String(card.id.dropFirst(ID.characterPrefix.count))
    return characters.first(where: { $0.id == id })?.voice?.person(sourceItemID: sourceItemID)
  }

  /// Whoever directed or created it, at most three — a face where there is one, the initials
  /// where there is not — each with what they are to the title under the name.
  private static func authorCards(_ input: Input) -> [TVUIKitPerson] {
    let profile = input.mediaItem.presentation
    let names = MediaPerson.each(of: input.mediaItem.directorNames, role: .director, limit: 3).map(\.name)
    return TitleMetadata.enrich(names: names, roleDepartment: "Directing", from: input.metadata).map { member in
      let person = MediaPerson.from(member, role: .director,
                                    photoURL: member.photo ?? ActorImageProvider.photoURL(for: member.name),
                                    sourceItemID: input.mediaItem.id)
      return card(for: person, caption: profile.authorRoleKey.localized)
    }
  }

  /// The most people the cast row holds — see `CastRanking.castLimit`.
  static let castLimit = CastRanking.castLimit

  /// Actors as `MediaItemCastSection` chooses them — `CastRanking.rail`: kino.pub's names in
  /// kino.pub's order, with TMDB's photo and character where it has them, then the metadata
  /// worker's regulars. The caption is the character, then how many episodes for a series; a
  /// person with neither has none, because "Actor" under an actor says nothing.
  private static func castCards(_ input: Input) -> [TVUIKitPerson] {
    let ordered = CastRanking.rail(names: input.mediaItem.castMembers, metadata: input.metadata,
                                   isEpisodic: input.mediaItem.isEpisodicType)
    return ordered.map { member in
      let person = MediaPerson.from(member, role: .actor,
                                    photoURL: member.photo ?? ActorImageProvider.photoURL(for: member.name),
                                    sourceItemID: input.mediaItem.id)
      var parts: [String] = []
      if let character = CreditWording.castCaption(member.character, gender: member.gender, compact: true) {
        parts.append(character)
      }
      if let episodes = member.episodeCount, episodes > 0 {
        parts.append(localizedEpisodeCount(episodes))
      }
      return card(for: person, caption: parts.isEmpty ? nil : parts.joined(separator: " · "))
    }
  }

  /// TMDB's person id when we have it, else `role:name`. Two billed credits can share a
  /// name (`person.actor:Валид Зуэйтер` twice on 126967); the page's snapshot cannot.
  static func cardID(for person: MediaPerson) -> String {
    if let tmdb = person.tmdbPersonId {
      return "\(person.role.rawValue).tmdb.\(tmdb)"
    }
    return person.id
  }

  private static func card(for person: MediaPerson, caption: String?) -> TVUIKitPerson {
    TVUIKitPerson(id: cardID(for: person),
                  name: person.name,
                  nameComponents: TVUIKitPerson.nameComponents(from: person.name),
                  caption: caption,
                  photoURL: person.photoURL)
  }

  /// The person a card stands for. The id is unique (TMDB when known); the name is
  /// on the card itself. Role is the prefix of `role:name` or `role.tmdb.<id>`.
  ///
  /// When `metadata` is passed, alternate spellings and the TMDB id are restored so
  /// the person page can query Kinopub with more than the display localization.
  static func person(from card: TVUIKitPerson,
                     metadata: TitleMetadata? = nil,
                     sourceItemID: Int? = nil) -> MediaPerson? {
    let separator = card.id.firstIndex(where: { $0 == ":" || $0 == "." })
    guard let separator,
          let role = MediaPerson.Role(rawValue: String(card.id[..<separator])) else { return nil }
    let rest = String(card.id[card.id.index(after: separator)...])
    let tmdbId: Int?
    if rest.hasPrefix("tmdb.") {
      tmdbId = Int(rest.dropFirst(5))
    } else {
      tmdbId = nil
    }
    if let metadata, let tmdbId {
      let pool = metadata.cast + metadata.crew
      if let member = pool.first(where: { $0.tmdbPersonId == tmdbId }) {
        return MediaPerson.from(member, role: role, photoURL: card.photoURL ?? member.photo,
                                sourceItemID: sourceItemID)
      }
    }
    return MediaPerson(name: card.name, role: role, photoURL: card.photoURL,
                       tmdbPersonId: tmdbId, sourceItemID: sourceItemID)
  }

  // MARK: - Similar

  /// One heading over up to three groups of posters, the way Cast & Crew is one heading over
  /// its professions: **the same actors**, **this director's** other work, then what is alike
  /// **by genre** (Sasha, 2026-10-11) — in that order, ten covers at most in each. The three
  /// shelves used to be rows of their own, two of them far below the page. Home's poster, with
  /// Home's own caption — none, not even on focus (Sasha, 2026-10-06) — in one strip that scrolls
  /// as one piece.
  ///
  /// A title shows once, under the first group that has it — the order above. Each group takes
  /// its ten from what the groups before it left, so a thin one never starves the next.
  static func similar(_ input: Input) -> [TVPageSection] {
    func row(prefix: String) -> MediaRow? { input.relatedRows.first { $0.id.hasPrefix(prefix) } }
    var placed = Set<Int>()

    let cast = peopleGroup(id: "cast", input.castGroup, row: row(prefix: ID.castShelfPrefix), placed: &placed)
    let director = peopleGroup(id: "director", input.authorGroup, row: row(prefix: ID.authorShelfPrefix),
                               placed: &placed)

    // The genre floor only exists when nothing else did, so it takes Similar's place.
    var genres: TVPageGroup?
    if let shelf = input.relatedRows.first(where: { $0.id == ID.similar })
        ?? row(prefix: ID.genreShelfPrefix) {
      genres = posterGroup(id: "genres", title: genreTitle(of: input.mediaItem, shelf: shelf),
                           cards: freshCards(shelf, placed: &placed))
    }

    let groups = [cast, director, genres].compactMap { $0 }
    return groups.isEmpty ? [] : [.strip(id: ID.similar, title: "Similar".localized, groups: groups)]
  }

  /// A person's group: the shelf's covers, or skeleton posters while its query is still in
  /// flight. Nothing when the query came back empty.
  private static func peopleGroup(id: String, _ group: MediaItemModel.RelatedPeopleGroup?, row: MediaRow?,
                                  placed: inout Set<Int>) -> TVPageGroup? {
    guard let group else { return nil }
    let cards = row.map { freshCards($0, placed: &placed) } ?? []
    if cards.isEmpty, group.isPending {
      return TVPageGroup(id: id, title: group.title, columns: similarColumns, subheading: true, cell: .poster,
                         items: (0..<similarColumns).map(TVPageItem.placeholder))
    }
    return posterGroup(id: id, title: group.title, cards: cards)
  }

  private static func posterGroup(id: String, title: String, cards: [MediaCard]) -> TVPageGroup? {
    guard !cards.isEmpty else { return nil }
    return TVPageGroup(id: id, title: title, columns: similarColumns, subheading: true, cell: .poster,
                       items: cards.map(TVPageItem.card))
  }

  /// The first `similarLimit` covers of the shelf that no group above has taken, which it now takes.
  private static func freshCards(_ row: MediaRow, placed: inout Set<Int>) -> [MediaCard] {
    var fresh: [MediaCard] = []
    for card in row.cards where fresh.count < similarLimit && placed.insert(card.id).inserted {
      fresh.append(card)
    }
    return fresh
  }

  /// Six across, like every other shelf (HIG 260 at 1920).
  static let similarColumns = 6

  /// How many covers a group holds (Sasha, 2026-10-11): the row is for finding the next watch, not
  /// for walking a filmography — the three groups have to be within a few presses of each other.
  /// One Home rail's worth, 8 (Sasha, 2026-11-29).
  static var similarLimit: Int { HomeCatalog.shelfPageSize }

  /// "Фантастика, боевики, приключения" — the genres the shelf is alike by, in a sentence.
  /// Similar's own are the title's; the genre floor says which of them it asked for.
  private static func genreTitle(of item: MediaItem, shelf: MediaRow) -> String {
    var genres = item.genres
    if shelf.id.hasPrefix(ID.genreShelfPrefix) {
      let asked = Set(shelf.id.dropFirst(ID.genreShelfPrefix.count).split(separator: "-").compactMap { Int($0) })
      let narrowed = genres.filter { asked.contains($0.id) }
      if !narrowed.isEmpty { genres = narrowed }
    }
    let names = genres.compactMap(\.title).filter { !$0.isEmpty }.map { $0.lowercased() }.joined(separator: ", ")
    guard let first = names.first else { return shelf.title }
    return first.uppercased() + names.dropFirst()
  }

  // MARK: - Stills | Facts | Awards

  static func stillsAndFacts(_ input: Input) -> [TVPageSection] {
    var groups: [TVPageGroup] = []

    let stills = input.metadata.stills
    if !stills.isEmpty {
      let title = "MediaItem_StillsTitle".localized
      let gallery = TVPageInfoCard.Gallery(id: ID.gallery,
                                           images: stills.prefix(TVPageInfoCard.Gallery.stillCount)
                                             .map { $0.previewURL ?? $0.url },
                                           accessibilityLabel: title)
      groups.append(TVPageGroup(id: "stills", title: title, columns: 3, items: [.info(.gallery(gallery))]))
    }

    // Facts without a spoiler first, the spoilers after them (Sasha, 2026-10-11) — each keeps its
    // id from its place in the list, so a revealed one stays revealed wherever it stands.
    let facts = input.metadata.facts
    if !facts.isEmpty {
      let ordered = facts.enumerated().sorted { lhs, rhs in
        lhs.element.isSpoiler == rhs.element.isSpoiler ? lhs.offset < rhs.offset : !lhs.element.isSpoiler
      }
      groups.append(TVPageGroup(
        id: "facts", title: "MediaItem_FactsTitle".localized, columns: 4,
        items: ordered.map { index, fact in
          let id = factID(index)
          return .info(.fact(.init(id: id, text: fact.text, isSpoiler: fact.isSpoiler,
                                   isRevealed: input.revealedFacts.contains(id),
                                   warning: "MediaItem_FactSpoilerWarning".localized)))
        }
      ))
    }

    // Awards follow the facts: a card per award, wins first and newest first; a prize with
    // many entries is one card with its latest lines, all of them when Select reads it
    // (Sasha, 2026-11-29 «Награды и фестивали»; 2026-11-30 «объединять только где много»).
    let awards = AwardRowItem.items(input.awards)
    if !awards.isEmpty {
      groups.append(TVPageGroup(
        id: "awards", title: "MediaItem_AwardsAndFestivals".localized, columns: 4,
        items: awards.map { item in
          switch item {
          case .group(let group): .info(.spec(awardSpec(group)))
          case .single(let award): .info(.spec(awardSpec(award)))
          }
        }
      ))
    }
    return groups.isEmpty ? [] : [.strip(id: "stills-facts", groups: groups)]
  }

  static func factID(_ index: Int) -> String { "fact.\(index)" }

  static func awardSpec(_ group: AwardGroup) -> TVPageInfoCard.Spec {
    TVPageInfoCard.Spec(
      id: "award.\(group.name)", symbol: group.wins > 0 ? "trophy.fill" : "trophy", title: group.name,
      opensInPopup: true,
      rows: awardRows(group))
  }

  static func awardSpec(_ award: Award) -> TVPageInfoCard.Spec {
    TVPageInfoCard.Spec(
      id: "award.\(award.name).\(award.year ?? 0).\(award.nominationName ?? "").\(award.won).\(award.persons.joined(separator: ","))",
      symbol: award.won ? "trophy.fill" : "trophy", title: award.name,
      opensInPopup: true,
      rows: [.init(id: "award.\(award.name).\(award.nominationName ?? "").line", text: AwardGroup.line(award),
                   style: award.won ? .value : .detail)])
  }

  /// The latest few lines, one wrapping line each (a person beside the category cut both), and
  /// «ещё N»: cards of one strip stay near one height (César 1 line, Golden Globe 12 was a panel).
  static let awardRowLimit = 4

  private static func awardRows(_ group: AwardGroup) -> [TVPageInfoCard.Spec.Row] {
    var rows: [TVPageInfoCard.Spec.Row] = group.entries.prefix(awardRowLimit).enumerated().map { index, award in
      .init(id: "award.\(group.name).\(index)", text: AwardGroup.line(award), style: award.won ? .value : .detail)
    }
    if group.entries.count > awardRowLimit {
      rows.append(.init(id: "award.\(group.name).more",
                        text: String(format: "MediaItem_AwardMore".localized, group.entries.count - awardRowLimit),
                        style: .more))
    }
    return rows
  }

  // MARK: - Age and sensitive content

  /// The most voted topics on the card, so it is no taller than the age card beside it.
  static let dtddRowLimit = 6

  /// The age card (age, and Common Sense's or IMDb's scales as dots) and Does the Dog Die?'s
  /// topics, side by side above the table. DTDD's licence wants its words on the card.
  static func advisory(_ input: Input) -> [TVPageSection] {
    var specs: [TVPageInfoCard.Spec] = []
    let meta = input.metadata
    let age = AdvisoryText.age(ageRating: meta.ageRating, guide: meta.parentsGuide, commonSense: meta.commonSense)
    let scales = AdvisoryText.scales(commonSense: meta.commonSense, guide: meta.parentsGuide)
    if age != nil || !scales.isEmpty {
      var rows: [TVPageInfoCard.Spec.Row] = []
      if let source = AdvisoryText.source(commonSense: meta.commonSense, guide: meta.parentsGuide) {
        rows.append(.init(id: "age.source", text: source, style: .caption))
      }
      // Common Sense's positive topics come last and wear a smile: more of them is better.
      rows += scales.map {
        .init(id: "age.\($0.id)", text: $0.isPositive ? "☺︎ " + $0.label : $0.label,
              secondary: AdvisoryText.dots($0), style: $0.isPositive ? .detail : .value)
      }
      if scales.isEmpty {
        rows.append(.init(id: "age.legend", text: "MediaItem_LegendAgeRating".localized, style: .detail))
      }
      let title = age.map { "\("MediaItem_AgeRating".localized) \($0)" } ?? "MediaItem_AgeRating".localized
      specs.append(TVPageInfoCard.Spec(id: "age", symbol: "shield", title: title,
                                       opensInPopup: true, rows: rows))
    }
    if let warnings = meta.contentWarnings, SensitiveTopicsPreferences.isEnabled {
      // The viewer's own topics first, marked; then the most voted (as the pointer card).
      let watched = SensitiveTopicsPreferences.watched
      let present = SensitiveContentOrder.sorted(warnings.present, watched: watched)
      var rows: [TVPageInfoCard.Spec.Row] = present.prefix(dtddRowLimit).map {
        let name = $0.displayName(language: Bundle.main.preferredLocalizations.first)
        return .init(id: "dtdd.\($0.id)", text: watched.contains($0.id) ? "⚠︎ " + name : name,
                     secondary: "(\($0.yes))", style: .value)
      }
      if present.count > dtddRowLimit {
        rows.append(.init(id: "dtdd.more",
                          text: String(format: "MediaItem_AwardMore".localized, present.count - dtddRowLimit),
                          style: .more))
      }
      if rows.isEmpty {
        rows.append(.init(id: "dtdd.none", text: "MediaItem_SensitiveContentNone".localized, style: .value))
      }
      rows.append(.init(id: "dtdd.attribution", text: ContentWarnings.attribution, style: .detail))
      specs.append(TVPageInfoCard.Spec(id: "dtdd", symbol: "exclamationmark.bubble",
                                       title: "MediaItem_SensitiveContent".localized,
                                       opensInPopup: true, rows: rows))
    }
    guard !specs.isEmpty else { return [] }
    let groups = specs.map {
      TVPageGroup(id: "advisory.\($0.id)", title: nil, columns: maxSpecColumns, stacked: true, items: [.info(.spec($0))])
    }
    return [.strip(id: "advisory", groups: groups)]
  }

  // MARK: - Collections

  /// Every shelf Similar did not take in — the collections this title is in — each a
  /// Home-style poster row, covers only: no "See all" tile at the end of one (Sasha,
  /// 2026-10-06 — it named itself on focus and its footer made the covers beside it grow).
  static func selections(_ input: Input) -> [TVPageSection] {
    input.relatedRows.filter { !isSimilarShelf($0.id) && !$0.cards.isEmpty }.map { row in
      TVPageSection.posters(id: row.id, title: row.title, count: row.count, caption: .never, cards: row.cards)
    }
  }

  /// The shelves `similar` takes in, by the ids `MediaItemModel.relatedRows` gives them.
  private static func isSimilarShelf(_ id: String) -> Bool {
    id == ID.similar || id.hasPrefix(ID.genreShelfPrefix)
      || id.hasPrefix(ID.authorShelfPrefix) || id.hasPrefix(ID.castShelfPrefix)
  }

  // MARK: - Credits as text

  /// How many names the cast card shows before the link that opens the rest.
  static let creditsPreview = 6

  /// The people of a kind with no faces on the page — anime, cartoons, a concert, a show — as text,
  /// **under the table with the audio and the subtitles and with no heading** (Sasha, 2026-10-11):
  /// three columns, each a stack of cards — whoever made it first, the cast second, the third not
  /// yet used. The cast card shows the first few names, every one whole and none cut, and **always**
  /// has the link under it — *Развернуть* — that opens everyone kino.pub lists, a row to a name. That
  /// link is the one focus stop in the section: the words themselves are only read. Faces take the
  /// place of Cast & Crew near the top of the page for fiction (`credits`).
  static func creditsAsText(_ input: Input) -> [TVPageSection] {
    let item = input.mediaItem
    let profile = item.presentation
    guard !profile.showsCastPortraits else { return [] }
    var columns: [TVPageGroup] = []

    let authors = item.directorNames
    if !authors.isEmpty {
      let spec = TVPageInfoCard.Spec(
        id: "authors", title: profile.authorCaptionKey.localized, showsHeader: false,
        rows: pair("author", profile.authorCaptionKey.localized, unbreakable(authors)))
      columns.append(TVPageGroup(id: "authors", title: nil, columns: maxSpecColumns, stacked: true,
                                 items: [.info(.spec(spec))]))
    }

    let cast = item.castMembers
    if !cast.isEmpty {
      let preview = TVPageInfoCard.Spec(
        id: "cast", title: "MediaItem_CreditsParticipants".localized, showsHeader: false,
        rows: pair("cast", "MediaItem_CreditsParticipants".localized,
                   unbreakable(Array(cast.prefix(creditsPreview)))))
      columns.append(TVPageGroup(id: "cast", title: nil, columns: maxSpecColumns, stacked: true,
                                 items: [preview, expandCastSpec(cast, showsEverything: input.showsEveryLanguage)]
                                  .map { .info(.spec($0)) }))
    }
    guard !columns.isEmpty else { return [] }
    return [.strip(id: "credits", groups: columns)]
  }

  /// The link under the cast that opens it all — read in the popup, a row to a name.
  private static func expandCastSpec(_ cast: [String], showsEverything: Bool) -> TVPageInfoCard.Spec {
    let title = "MediaItem_CreditsParticipants".localized
    let rows: [TVPageInfoCard.Spec.Row] = showsEverything
      ? cast.enumerated().map { .init(id: "cast.\($0.offset)", text: $0.element, style: .value) }
      : [.init(id: "cast.expand", text: "MediaItem_Expand".localized, style: .more)]
    return TVPageInfoCard.Spec(id: "cast.expand", symbol: "person.2", title: title, showsHeader: false,
                               opensInPopup: true, rows: rows)
  }

  /// A caption over the value that follows it: the rows of one item of the table.
  private static func pair(_ id: String, _ caption: String, _ value: String) -> [TVPageInfoCard.Spec.Row] {
    [.init(id: "\(id).caption", text: caption, style: .caption), .init(id: id, text: value, style: .value)]
  }

  // MARK: - Audio & Subtitles | Video | Information

  /// The table under the page: **three columns at most, always, a gutter apart** (twice what two
  /// cards of a row stand apart) **and sharing the width equally** — and each is a stack of cards,
  /// one to an item, so focus goes from item to item and not over a whole column, which would be
  /// taller than the screen (Sasha, 2026-10-11). First the languages, audio and subtitles each its
  /// own card; then the video, the resolution, the runtime; then what the title is — type, year,
  /// genres, countries, and for a series its status, the years it aired and how much of it there is.
  /// **Select reads a card in full only where there is more to read** — every language. The people of
  /// a kind with no faces have a section of their own (`creditsAsText`).
  ///
  /// The strip of type / country / genre pills that was above it is gone: it said what the third
  /// column says now.
  static func specifications(_ input: Input) -> [TVPageSection] {
    func column(_ id: String, _ specs: [TVPageInfoCard.Spec]) -> TVPageGroup? {
      specs.isEmpty ? nil : TVPageGroup(id: id, title: nil, columns: maxSpecColumns, stacked: true,
                                        items: specs.map { .info(.spec($0)) })
    }
    let columns = [column("languages", [audioSpec(input), subtitlesSpec(input)]),
                   column("video", videoSpecs(input)),
                   column("info", informationSpecs(input))].compactMap { $0 }
    return columns.isEmpty ? [] : [.strip(id: "specs", groups: columns)]
  }

  /// No more than this many columns, ever.
  static let maxSpecColumns = 3

  /// Words in a list break between its items and never inside one — "Том Холланд" stays on a
  /// line — so a name is never split, and (with the row's own wrapping) never cut.
  private static func unbreakable(_ items: [String], separator: String = ", ") -> String {
    items.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }.joined(separator: separator)
  }

  // MARK: Audio & Subtitles

  /// Audio and subtitles, each a card of its own with a quiet header, in the languages of the
  /// viewer's order. A title that reports none says so, instead of a header over nothing; Select
  /// reads every language, the folded ones too.
  private static func audioSpec(_ input: Input) -> TVPageInfoCard.Spec {
    TVPageInfoCard.Spec(id: "audio", symbol: "waveform", title: "Audio".localized,
                        opensInPopup: true, rows: audioRows(input))
  }

  private static func subtitlesSpec(_ input: Input) -> TVPageInfoCard.Spec {
    TVPageInfoCard.Spec(id: "subtitles", symbol: "captions.bubble", title: "Subtitles".localized,
                        opensInPopup: true, rows: subtitleRows(input))
  }

  /// Languages in the viewer's order. The ones they read stay open with what dubs them;
  /// the rest fold into "N more languages" (`LanguageListVisibility`, the one rule).
  private static func audioRows(_ input: Input) -> [TVPageInfoCard.Spec.Row] {
    let item = input.mediaItem
    let languages = input.metadata.titleLanguages
    let groups = item.audioLanguageGroups(preferredLanguages: input.preferredLanguages,
                                          languages: languages)
    guard !groups.isEmpty else {
      return [.init(id: "audio.none", text: "MediaItem_SpecNoAudio".localized, style: .value)]
    }
    let resolved = item.detailAudioTracks(languages: languages)
    let tracks = AudioTracks.sort(resolved, preferredLanguages: input.preferredLanguages)
    let tracksByLanguage = Dictionary(grouping: tracks) { SubtitleTracks.languageKey($0.lang) }
    // kino.pub's original sound with no language, which TMDB could not name either: the row
    // reads «На языке оригинала», and the note beside it says the language is not given.
    let unnamedIsOriginal = AudioTracks.unnamedIsOriginal(resolved)

    let partition = visibleLanguages(groups, input)
    var rows: [TVPageInfoCard.Spec.Row] = []
    for group in partition.visible {
      let dubs = dubRows(for: tracksByLanguage[group.key] ?? [], language: group.key)
      // A language with nothing but the original track says so beside its name.
      let isOriginalOnly = dubs.isEmpty
      let note = unnamedIsOriginal && AudioTracks.isUnnamedLanguage(group.key)
        ? AudioTracks.languageNotSpecified
        : (isOriginalOnly ? AudioTracks.localizedKindLabel(rank: 5) : nil)
      rows.append(.init(id: "audio.\(group.key)", text: group.name, secondary: note, style: .language))
      rows.append(contentsOf: dubs)
      if group.key == languages.originalKey,
         let spoken = AudioTracks.alsoSpokenLine(languages, besides: group.key) {
        rows.append(.init(id: "audio.\(group.key).spoken", text: spoken, style: .detail))
      }
    }
    if partition.hiddenCount > 0 {
      rows.append(moreLanguagesRow(partition.hiddenCount, id: "audio.more"))
    }
    return rows
  }

  /// One line per kind of dub within a language, under it, in words and no glyph (Sasha,
  /// 2026-10-11): the kind and every studio that voiced it — all of them, the line wraps and is
  /// never cut.
  private static func dubRows(for tracks: [AudioTrackInfo], language: String) -> [TVPageInfoCard.Spec.Row] {
    var order: [Int] = []
    var byRank: [Int: [AudioTrackInfo]] = [:]
    for track in tracks {
      let rank = AudioTracks.kindRank(typeId: track.typeId, typeTitle: track.typeTitle,
                                      typeShortTitle: track.typeShortTitle)
      guard rank != 5 else { continue } // the original is the language row's own note
      if byRank[rank] == nil { order.append(rank) }
      byRank[rank, default: []].append(track)
    }
    return order.compactMap { rank -> TVPageInfoCard.Spec.Row? in
      guard let group = byRank[rank] else { return nil }
      var seen = Set<String>()
      let studios = group.compactMap { track -> String? in
        let studio = track.authorTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return studio.isEmpty || !seen.insert(studio.lowercased()).inserted ? nil : studio
      }
      let kind = AudioTracks.localizedKindLabel(rank: rank) ?? ""
      let text = studios.isEmpty ? kind : "\(kind): \(unbreakable(studios))"
      return .init(id: "audio.\(language).\(rank)", text: text, style: .detail)
    }
  }

  /// The languages on one line, two spaces apart (Sasha, 2026-10-11) — the line wraps when it
  /// has to and is never cut. A track marked hard-of-hearing or forced says so in brackets.
  private static func subtitleRows(_ input: Input) -> [TVPageInfoCard.Spec.Row] {
    let item = input.mediaItem
    let groups = item.subtitleLanguageGroups(preferredLanguages: input.preferredLanguages)
    guard !groups.isEmpty else {
      return [.init(id: "subtitles.none", text: "MediaItem_SpecNoSubtitles".localized, style: .value)]
    }
    let tracks = SubtitleTracks.sort(item.detailSubtitleTracks, preferredLanguages: input.preferredLanguages)
    let tracksByLanguage = Dictionary(grouping: tracks) { SubtitleTracks.languageKey($0.lang) }

    let partition = visibleLanguages(groups, input)
    let languages = partition.visible.map { group -> String in
      let own = tracksByLanguage[group.key] ?? []
      // kino.pub does not tell a hard-of-hearing track from a translated one, so a track
      // is "CC" when its own name says so and nothing more is claimed (see `LanguagesCard`).
      var notes: [String] = []
      if own.contains(where: \.isCC) { notes.append("CC") }
      if own.contains(where: \.isForced) { notes.append("Forced".localized) }
      return notes.isEmpty ? group.name : "\(group.name) (\(notes.joined(separator: ", ")))"
    }
    var rows: [TVPageInfoCard.Spec.Row] = [
      .init(id: "subtitles.languages", text: unbreakable(languages, separator: "  "), style: .value)
    ]
    if partition.hiddenCount > 0 {
      rows.append(moreLanguagesRow(partition.hiddenCount, id: "subtitles.more"))
    }
    return rows
  }

  private static func visibleLanguages(_ groups: [MediaLanguageGroup], _ input: Input)
  -> (visible: [MediaLanguageGroup], hiddenCount: Int) {
    input.showsEveryLanguage
      ? (groups, 0)
      : LanguageListVisibility.partition(groups, preferredLanguages: input.preferredLanguages)
  }

  /// What the card has more of, in two words and no glyph: "+ ещё 7", "+ 7 more".
  private static func moreLanguagesRow(_ count: Int, id: String) -> TVPageInfoCard.Spec.Row {
    .init(id: id, text: String(format: "MediaItem_SpecMore".localized, "\(count)"), style: .more)
  }

  // MARK: Video

  /// What the picture is, then how long it runs, then — for a series — how many seasons and episodes:
  /// each its own card, without a header. A film's runtime is the film's; a series' is one episode's,
  /// with the whole run's under it.
  private static func videoSpecs(_ input: Input) -> [TVPageInfoCard.Spec] {
    let item = input.mediaItem
    var specs: [TVPageInfoCard.Spec] = []
    func card(_ id: String, _ rows: [TVPageInfoCard.Spec.Row]) {
      specs.append(TVPageInfoCard.Spec(id: id, title: "MediaItem_SpecVideo".localized, showsHeader: false, rows: rows))
    }

    // The best file the title has: its size and what class that is. A payload without
    // files (a listing, `nolinks`) still says what quality it advertises.
    if let best = item.detailFiles.max(by: { ($0.h, $0.w) < ($1.h, $1.w) }), best.w > 0, best.h > 0 {
      card("resolution", [
        .init(id: "resolution.caption", text: "MediaItem_SpecResolution".localized, style: .caption),
        .init(id: "resolution", text: "\(best.w)×\(best.h)",
              badges: qualityBadge(for: item).map { [$0] } ?? [], style: .value)])
    } else if let quality = item.qualityDisplay {
      card("resolution", [
        .init(id: "resolution.caption", text: "MediaItem_SpecQuality".localized, style: .caption),
        .init(id: "resolution", text: quality, badges: qualityBadge(for: item).map { [$0] } ?? [], style: .value)])
    }

    // A multi-version film sums every version in `total`, which is the payload's runtime and
    // not the film's.
    let seconds: Int
    if item.isEpisodicType {
      seconds = Int(item.duration.average)
    } else {
      seconds = Int(item.duration.average > 0 ? item.duration.average : item.duration.total)
    }
    if let runtime = RuntimeText(seconds: seconds).formatted(.long) {
      card("runtime", pair("runtime", (item.isEpisodicType ? "MediaItem_EpisodeRuntime" : "MediaItem_Runtime").localized,
                           runtime))
    }
    if item.isEpisodicType, item.duration.total > item.duration.average,
       let total = RuntimeText(seconds: Int(item.duration.total)).formatted(.long) {
      card("runtime.total", pair("runtime.total", "MediaItem_TotalDuration".localized, total))
    }
    // How much of a series there is stands under how long it runs, in the same column (Sasha,
    // 2026-10-11).
    if item.isEpisodicType, let volume = SeriesFacts.volume(item, input.metadata) {
      card("volume", pair("volume", "MediaItem_SeasonsAndEpisodes".localized, volume))
    }

    // The two flags kino.pub raises about a release, said where the video is.
    let advisories = mediaItemAdvisories(item)
    if !advisories.isEmpty {
      card("advisories", advisories.enumerated().map { index, advisory in
        .init(id: "advisory.\(index)", text: advisory, leading: .symbol("exclamationmark.triangle"), style: .detail)
      })
    }

    // What the player will offer to skip, while skip times are tried out (Sasha, 2026-11-09).
    if SkipSegmentsPreview.isAvailable(for: item) {
      let preview = input.skipPreview
      var rows: [TVPageInfoCard.Spec.Row] = [
        .init(id: "skip.caption", text: "MediaItem_SkipSegments".localized, style: .caption),
        .init(id: "skip.sources", text: preview?.subtitle ?? SkipSegmentsPreview.sources(nil), style: .detail),
      ]
      if let preview {
        if preview.rows.isEmpty {
          rows.append(.init(id: "skip.none", text: "MediaItem_SkipSegmentsNone".localized, style: .value))
        } else {
          rows += preview.rows.map { row -> TVPageInfoCard.Spec.Row in
            TVPageInfoCard.Spec.Row(id: "skip.\(row.kind.rawValue)", text: SkipSegmentsPreview.title(for: row.kind),
                  secondary: row.length, style: .value)
          }
        }
      } else {
        rows.append(.init(id: "skip.loading", text: "Loading…".localized, style: .value))
      }
      specs.append(TVPageInfoCard.Spec(id: "skip", title: "MediaItem_SkipSegments".localized, showsHeader: false,
                                       rows: rows))
    }
    return specs
  }

  private static func qualityBadge(for item: MediaItem) -> String? {
    let caps = MediaCapabilityBadges.from(item: item)
    if caps.is4K { return "4K" }
    if caps.isHD { return "HD" }
    return item.qualityDisplay == nil ? nil : "SD"
  }

  // MARK: Information

  /// What the title is, a card to each item: type, year, genres, countries, and for a series the
  /// status and the years it aired. No header. Every value is words that
  /// wrap onto as many lines as they need and are never cut; a label is singular for one genre or
  /// country and plural for several. Genres and countries are words — no emoji, no flags.
  private static func informationSpecs(_ input: Input) -> [TVPageInfoCard.Spec] {
    let item = input.mediaItem
    var specs: [TVPageInfoCard.Spec] = []
    func card(_ id: String, _ caption: String, _ value: String) {
      specs.append(TVPageInfoCard.Spec(id: id, title: caption, showsHeader: false, rows: pair(id, caption, value)))
    }

    // Type — and its subtype, when there is one. `multi` says the film ships in several
    // versions, which the versions rail above already lists. An unknown subtype still surfaces:
    // better an unexplained word than a dropped one.
    var type = [item.contentTypeTitleKey.localized]
    if !item.isMultiVersion {
      if let key = item.contentSubtypeTitleKey {
        type.append(key.localized)
      } else if let raw = item.contentSubtypeRaw {
        type.append(raw)
      }
    }
    card("type", "Type".localized, type.joined(separator: " · "))

    // A series has a status and aired over some years; a film has a year.
    if item.isEpisodicType {
      if let status = SeriesFacts.statusKey(item, input.metadata) {
        card("status", "MediaItem_Status".localized, status.localized)
      }
      if let years = SeriesFacts.years(item, input.metadata) {
        card("year", "MediaItem_YearsAired".localized, years)
      }
    } else if item.year > 0 {
      card("year", "Year".localized, String(item.year))
    }

    let genres = item.genres.compactMap { $0.title }.filter { !$0.isEmpty }
    if !genres.isEmpty {
      card("genres", (genres.count == 1 ? "MediaItem_TagGenre" : "MediaItem_TagGenres").localized, unbreakable(genres))
    }

    let countries = item.countries.map(\.title).filter { !$0.isEmpty }
    if !countries.isEmpty {
      card("countries", (countries.count == 1 ? "MediaItem_TagCountry" : "MediaItem_TagCountries").localized,
           unbreakable(countries))
    }

    // Money: the worker's IMDb / Box Office Mojo / Kinopoisk figures, TMDB, OMDb and
    // Wikidata filling the gaps (`resolvedBoxOffice`). The pointer platforms draw them as the
    // «Кассовые сборы» card; here they stay spec cards.
    if let money = input.metadata.resolvedBoxOffice {
      if let worldwide = money.worldwide {
        card("box-office-world", "MediaItem_BoxOfficeWorldwide".localized, MediaItemBoxOffice.text(worldwide))
      }
      if let domestic = money.domestic {
        card("box-office", "MediaItem_BoxOffice".localized, MediaItemBoxOffice.text(domestic))
      }
      if let opening = money.opening {
        card("box-office-opening", "MediaItem_BoxOfficeOpeningUS".localized, MediaItemBoxOffice.text(opening))
      }
      if let russia = money.russia {
        card("box-office-russia", "MediaItem_BoxOfficeRussiaSpec".localized, MediaItemBoxOffice.text(russia))
      }
      if let budget = money.budget {
        card("budget", "MediaItem_Budget".localized, MediaItemBoxOffice.text(budget))
      }
    } else if let budget = input.metadata.budget {
      card("budget", "MediaItem_Budget".localized, MediaItemBoxOffice.text(budget))
    }
    // No awards-count card: the awards strip lists them (Sasha, 2026-11-30).

    return specs
  }
}
#endif
