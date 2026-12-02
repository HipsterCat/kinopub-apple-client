//
//  EpisodeTitleTests.swift
//
//  «Season 1, Episode 1: Эпизод 1» — seen on device 2026-09-29. The name slot held the
//  number spelled out.
//

import XCTest
@testable import PiraticMedia

final class EpisodeTitleTests: XCTestCase {

  func testANumberSpelledOutIsNotAName() {
    for title in ["Эпизод 1", "эпизод 12", "Серия 3", "Серия №3", "1 серия", "Episode 12",
                  "Ep. 4", "S01E01", "s1 e2", "#5", "7", "Выпуск 10", "Часть 2", "Part 2"] {
      XCTAssertTrue(EpisodeTitle.isPlaceholder(title), title)
      XCTAssertNil(EpisodeTitle.meaningful(title), title)
    }
  }

  func testARealNameIsKept() {
    for title in ["Pilot", "Goodbye Earl", "Эпизод с Ревеккой", "Серия ошибок",
                  "Part of the Plan", "Зима близко"] {
      XCTAssertFalse(EpisodeTitle.isPlaceholder(title), title)
      XCTAssertEqual(EpisodeTitle.meaningful(title), title)
    }
    XCTAssertNil(EpisodeTitle.meaningful("   "))
    XCTAssertNil(EpisodeTitle.meaningful(nil))
  }

  /// The name follows the app's language from whichever source has it, then the other.
  func testRussianMetadataNameBeatsKinopubEnglishOnlyName() {
    XCTAssertEqual(EpisodeTitle.preferred(kinopub: "Young Blood", metadata: "Свежая кровь", language: .ru), "Свежая кровь")
    XCTAssertEqual(EpisodeTitle.preferred(kinopub: "Young Blood", metadata: "Эпизод 4", language: .ru), "Young Blood")
    XCTAssertEqual(EpisodeTitle.preferred(kinopub: "Молодая кровь", metadata: "Свежая кровь", language: .ru), "Молодая кровь")
    XCTAssertEqual(EpisodeTitle.preferred(kinopub: "Свежая кровь", metadata: "Young Blood", language: .en), "Young Blood")
    XCTAssertEqual(EpisodeTitle.preferred(kinopub: "Young Blood", metadata: "Свежая кровь", language: .en), "Young Blood")
    XCTAssertEqual(EpisodeTitle.preferred(kinopub: "Свежая кровь", metadata: nil, language: .en), "Свежая кровь")
  }

  /// kino.pub's placeholder loses to TMDB's real name.
  func testAPlaceholderLosesToARealName() throws {
    let kinopub = MediaFragment(.kinopub, .episode) { $0.title = "Эпизод 1"; $0.episodeNumber = 1 }
    let tmdb = MediaFragment(.tmdb, .episode) { $0.title = "Winter Is Coming"; $0.episodeNumber = 1 }
    XCTAssertEqual(try XCTUnwrap(MediaAggregator.merge([kinopub, tmdb])).title, "Winter Is Coming")
  }

  /// With no name anywhere, the episode line is just its number.
  func testNoNameMeansJustTheNumber() throws {
    let kinopub = MediaFragment(.kinopub, .episode) { entity in
      entity.title = "Эпизод 1"
      entity.seasonNumber = 1
      entity.episodeNumber = 1
    }
    let episode = try XCTUnwrap(MediaAggregator.merge([kinopub]))
    XCTAssertNil(episode.title)
    let show = MediaEntity(kind: .show, title: "Трудно быть богом")
    XCTAssertEqual(PlayerInfo(context: MediaContext(item: episode, parent: show)).subtitle,
                   "Season 1, Episode 1")
  }

  /// Only episodes: a film may well be called "1917".
  func testOnlyEpisodesAreJudged() throws {
    let film = MediaFragment(.kinopub, .movie) { $0.title = "1917" }
    XCTAssertEqual(try XCTUnwrap(MediaAggregator.merge([film])).title, "1917")
  }
  func testBilingualEpisodeTitlesFollowInterfaceLanguage() {
    XCTAssertEqual(EpisodeTitle.localized("Пилот / Pilot", language: .ru), "Пилот")
    XCTAssertEqual(EpisodeTitle.localized("Пилот / Pilot", language: .en), "Pilot")
    XCTAssertEqual(EpisodeTitle.localized("Эпизод 1 / Pilot", language: .ru), "Pilot")
    XCTAssertEqual(EpisodeTitle.localized("Пилот / Episode 1", language: .en), "Пилот")
    XCTAssertEqual(EpisodeTitle.localized("11/9", language: .en), nil)
    XCTAssertEqual(EpisodeTitle.localized("9/11: A Day", language: .en), "9/11: A Day")
  }

  func testKnownTitlePairUsesSecondValueInEnglish() {
    XCTAssertEqual(MediaTitleText.preferred(localized: "Тед Лассо", original: "Ted Lasso", language: .en), "Ted Lasso")
    XCTAssertEqual(MediaTitleText.preferred(localized: "Тед Лассо", original: "Ted Lasso", language: .ru), "Тед Лассо")
    XCTAssertEqual(MediaTitleText.preferred(localized: "Брат", original: nil, language: .en), "Брат")
  }

}
