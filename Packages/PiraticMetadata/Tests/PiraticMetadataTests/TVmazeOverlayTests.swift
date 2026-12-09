//
//  TVmazeOverlayTests.swift
//
//  Shapes from the worker's `/v1/tvmaze/show` (TVmaze show 82, Sasha's probe 2026-11-29).
//

import XCTest
@testable import PiraticMetadata

final class TVmazeOverlayTests: XCTestCase {

  private func show(_ episodes: String, next: String = "null") throws -> TVmazeShow {
    let json = """
    {"id": 82, "url": "https://www.tvmaze.com/shows/82", "name": "X", "status": "Running",
     "timezone": "America/New_York", "next": \(next), "previous": null, "episodes": [\(episodes)]}
    """
    return try JSONDecoder().decode(TVmazeShow.self, from: Data(json.utf8))
  }

  private func episode(_ season: Int, _ number: Int, day: String, stamp: String?, name: String = "Winter",
                       time: String? = "21:00") -> String {
    let stampJSON = stamp.map { "\"\($0)\"" } ?? "null"
    let timeJSON = time.map { "\"\($0)\"" } ?? "null"
    return """
    {"id": \(season * 100 + number), "season": \(season), "number": \(number), "name": "\(name)",
     "airdate": "\(day)", "airtime": \(timeJSON), "airstamp": \(stampJSON), "runtime": 60,
     "image": "https://static.tvmaze.com/o.jpg", "summary": "Plot."}
    """
  }

  private func midnight(_ day: String) -> Date {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.timeZone = TimeZone(identifier: "UTC")
    return formatter.date(from: day)!
  }

  /// South Park 30 (Sasha 2026-12-07): TVmaze lists the season with no episodes and no
  /// date. It is announced; the season that has aired is not.
  func testAnnouncedSeasonsArePastTheLastAiredOne() throws {
    let json = """
    {"id": 112, "url": null, "name": "South Park", "status": "Running", "timezone": null,
     "next": null, "previous": null,
     "episodes": [\(episode(29, 6, day: "2026-11-25", stamp: "2026-11-26T03:00:00+00:00"))],
     "seasons": [{"number": 29, "name": "", "episodeOrder": 6, "premiereDate": "2026-07-23", "image": null},
                 {"number": 30, "name": "", "episodeOrder": null, "premiereDate": null, "premiereYear": 2027, "image": null}]}
    """
    let tvmaze = try JSONDecoder().decode(TVmazeShow.self, from: Data(json.utf8))
    let announced = TVmazeOverlay.announced(tvmaze, now: midnight("2026-12-07"))
    XCTAssertEqual(announced.map(\.seasonNumber), [30])
    XCTAssertNil(announced[0].airDate)
    XCTAssertNil(announced[0].episodeCount)
    XCTAssertEqual(announced[0].premiereYear, 2027)

    var meta = TitleMetadata()
    TVmazeOverlay.apply(tvmaze, to: &meta)
    XCTAssertEqual(meta.announcedSeasons.map(\.seasonNumber), [30])
  }

  /// A worker copy from before it sent seasons still decodes, and announces nothing.
  func testShowWithoutSeasonsAnnouncesNothing() throws {
    let tvmaze = try show(episode(1, 1, day: "2026-12-06", stamp: nil))
    XCTAssertNil(tvmaze.seasons)
    XCTAssertTrue(TVmazeOverlay.announced(tvmaze).isEmpty)
  }

  func testTVmazeTimeReplacesTMDBMidnight() throws {
    let tvmaze = try show(episode(1, 1, day: "2026-12-06", stamp: "2026-12-07T02:00:00+00:00"))
    let tmdb = [EpisodeSchedule(episodeNumber: 1, seasonNumber: 1, name: "Зима близко", airDate: midnight("2026-12-06"))]
    let merged = TVmazeOverlay.overlay(tmdb, with: tvmaze)
    XCTAssertEqual(merged[0].airDate, ISO8601DateFormatter().date(from: "2026-12-07T02:00:00Z"))
    XCTAssertTrue(merged[0].hasAirTime)
    XCTAssertEqual(merged[0].name, "Зима близко", "TMDB's name in the viewer's language stays")
    XCTAssertEqual(merged[0].overview, "Plot.", "a gap is filled")
  }

  /// Cupertino 1x08 (Sasha 2026-12-09): TMDB had no runtime yet, TVmaze says 60 — CBS's
  /// slot for a 43-minute episode. Taken as the runtime, it kept the episode from pairing
  /// with kino.pub's and the rail showed it twice, once as «Недоступно».
  func testTVmazeSlotRuntimeDoesNotFillTMDBGap() throws {
    let tvmaze = try show(episode(1, 8, day: "2026-11-19", stamp: "2026-11-20T03:00:00+00:00"))
    let tmdb = [EpisodeSchedule(episodeNumber: 8, seasonNumber: 1, name: "Judith & Michael",
                                airDate: midnight("2026-11-19"))]
    let merged = TVmazeOverlay.overlay(tmdb, with: tvmaze)
    XCTAssertNil(merged[0].runtime)
    XCTAssertTrue(merged[0].hasAirTime, "the time is still TVmaze's")
  }

  /// A streaming drop: no airtime, the airstamp a stand-in noon UTC. The day only — and
  /// the earlier day wins, with both sources kept for the episode Info (Dexter:
  /// Resurrection 2x06, Sasha 2026-12-02: Paramount+ Friday, TMDB's Showtime Sunday).
  func testUntimedDropIsADayAndTheEarlierDayWins() throws {
    let tvmaze = try show(episode(2, 6, day: "2026-12-04", stamp: "2026-12-04T12:00:00+00:00", time: nil))
    let sunday = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 6))!
    let friday = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 4))!
    let tmdb = [EpisodeSchedule(episodeNumber: 6, seasonNumber: 2, airDate: sunday)]
    let merged = TVmazeOverlay.overlay(tmdb, with: tvmaze)
    XCTAssertEqual(merged[0].airDate, friday)
    XCTAssertFalse(merged[0].hasAirTime, "no airtime, no minute")
    XCTAssertEqual(merged[0].airDates.map(\.source), ["TMDB", "TVmaze"])
    let days = merged[0].airDates.disagreeingDays()
    XCTAssertEqual(days.map(\.day), [friday, sunday])
    XCTAssertEqual(days.first?.entries.map(\.source), ["TVmaze"])
  }

  func testSameDayFromBothSourcesIsNoDisagreement() throws {
    let tvmaze = try show(episode(1, 1, day: "2026-12-06", stamp: "2026-12-06T12:00:00+00:00", time: ""))
    let day = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 6))!
    let merged = TVmazeOverlay.overlay([EpisodeSchedule(episodeNumber: 1, seasonNumber: 1, airDate: day)], with: tvmaze)
    XCTAssertEqual(merged[0].airDate, day, "TMDB's day stays when TVmaze's is not earlier")
    XCTAssertTrue(merged[0].airDates.disagreeingDays().isEmpty)
  }

  func testMyShowsAirDayIsTheCalendarDay() {
    let day = MyShowsSource.airDay("2026-12-04T00:00:00+0300")
    XCTAssertEqual(day, Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 4)))
    XCTAssertNil(MyShowsSource.airDay(nil))
  }

  func testEpisodeDaysApartIsNotTouched() throws {
    let tvmaze = try show(episode(1, 1, day: "2026-12-20", stamp: "2026-12-21T02:00:00+00:00"))
    let tmdb = [EpisodeSchedule(episodeNumber: 1, seasonNumber: 1, airDate: midnight("2026-12-06"))]
    let merged = TVmazeOverlay.overlay(tmdb, with: tvmaze)
    XCTAssertEqual(merged[0].airDate, midnight("2026-12-06"))
    XCTAssertFalse(merged[0].hasAirTime)
  }

  func testTVmazeAloneFillsTheScheduleAndNextEpisode() throws {
    let next = episode(2, 3, day: "2026-12-06", stamp: "2026-12-07T02:00:00+00:00", name: "Next")
    let tvmaze = try show([episode(2, 1, day: "2026-11-22", stamp: "2026-11-23T02:00:00+00:00"), next].joined(separator: ","),
                          next: next)
    var meta = TitleMetadata()
    TVmazeOverlay.apply(tvmaze, to: &meta)
    XCTAssertEqual(meta.schedule[2]?.count, 2)
    XCTAssertEqual(meta.schedule[2]?.first?.name, "Winter")
    XCTAssertEqual(meta.schedule[2]?.first?.airDates.map(\.source), ["TVmaze"], "TVmaze's own row is not TMDB's")
    XCTAssertEqual(meta.nextEpisode?.episodeNumber, 3)
    XCTAssertTrue(meta.nextEpisode?.hasAirTime == true)
  }

  func testDifferentNumberingLeavesTheTitleAlone() throws {
    // TMDB S1E1 in 2026, TVmaze S1E1 in 2020: the two do not number the show alike.
    let tvmaze = try show(episode(1, 1, day: "2020-01-01", stamp: "2020-01-02T02:00:00+00:00"),
                          next: episode(1, 2, day: "2026-12-06", stamp: "2026-12-07T02:00:00+00:00"))
    var meta = TitleMetadata()
    meta.schedule = [1: [EpisodeSchedule(episodeNumber: 1, seasonNumber: 1, airDate: midnight("2026-11-29"))]]
    TVmazeOverlay.apply(tvmaze, to: &meta)
    XCTAssertNil(meta.nextEpisode)
    XCTAssertFalse(meta.schedule[1]![0].hasAirTime)
  }

  func testMyShowsCommentsBecomeReviewsMostLikedFirst() throws {
    let json = """
    {"count": 3, "comments": [
      {"id": 1, "user": {"login": "a"}, "comment": "Мне &quot;понравилось&quot;", "parentId": null,
       "createdAt": "2014-11-04T16:15:48+0300", "rating": 5, "language": "ru"},
      {"id": 2, "user": {"login": "b"}, "comment": "Лучшая", "parentId": null,
       "createdAt": "2014-11-05T16:15:48+0300", "rating": 40, "language": "ru"},
      {"id": 3, "user": {"login": "c"}, "comment": "согласна", "parentId": 2,
       "createdAt": "2014-11-06T16:15:48+0300", "rating": 9, "language": "ru"}
    ]}
    """
    let dto = try JSONDecoder().decode(MyShowsCommentsDTO.self, from: Data(json.utf8))
    let reviews = MyShowsSource.reviews(dto.comments)
    XCTAssertEqual(reviews.map(\.author), ["b", "a"])
    XCTAssertEqual(reviews[0].replyCount, 1)
    XCTAssertEqual(reviews[1].body, "Мне \"понравилось\"")
    XCTAssertEqual(reviews[0].source, .myShows)
    XCTAssertNotNil(reviews[0].postedAt)
  }

  func testMyShowsCommentsFollowKinopoiskReviews() {
    var meta = TitleMetadata()
    meta.reviews = [Review(author: "kp", title: "", body: "Рецензия")]
    var other = TitleMetadata()
    other.reviews = [Review(author: "ms", title: "", body: "Коммент", source: .myShows)]
    meta.merge(other)
    XCTAssertEqual(meta.reviews.map(\.author), ["kp", "ms"])
  }
}
