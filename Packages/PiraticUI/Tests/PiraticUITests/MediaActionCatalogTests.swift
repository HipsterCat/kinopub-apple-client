//
//  MediaActionCatalogTests.swift
//  PiraticUITests
//

import XCTest
import KinoPubBackend
import PiraticMedia
@testable import PiraticUI

final class MediaActionCatalogTests: XCTestCase {

  func testMovieUnwatchedOrderAndWatchMovieTitle() {
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: .play(season: nil, episode: nil),
      kind: .fiction,
      isSeries: false,
      showsMarkWatched: true,
      showsTrailer: true,
      download: .idle,
      showsMore: true
    ))
    XCTAssertEqual(row.map(\.id), [.play, .trailer, .bookmark, .markWatched, .download, .more])
    XCTAssertEqual(row[0].chrome, .playPill)
    XCTAssertEqual(row[0].systemImage, "play.fill")
    XCTAssertEqual(row[0].title, MediaActionCopy.playTitle(kind: .fiction))
    XCTAssertEqual(row.first(where: { $0.id == .markWatched })?.chrome, .circle)
  }

  /// A concert is played: «Воспроизвести» (EN fallback "Play" in package tests).
  func testConcertUsesPlayTitle() {
    let play = MediaActionCatalog.play(for: MediaActionContext(
      playback: .play(season: nil, episode: nil),
      kind: .concert,
      isSeries: false
    ))
    XCTAssertEqual(play.title, MediaActionCopy.playTitle(kind: .concert))
    XCTAssertEqual(play.title, "Play")
  }

  /// A concert's unnamed first video says the same, not «Смотреть».
  func testConcertUnnamedFirstVideoSaysPlay() {
    let fresh = PlaybackButtonContent.play(season: nil, episode: nil)
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: fresh,
      kind: .concert,
      isSeries: false,
      versions: [MediaActionVersion(name: nil, playback: fresh),
                 MediaActionVersion(name: "Encore", playback: fresh)]
    ))
    XCTAssertEqual(row[0].title, "Play")
    XCTAssertEqual(row[1].title, "Encore")
  }

  /// Replay keeps the main Play's chrome: a state change while the page loads must not
  /// build another control under the focused one (2026-11-21).
  func testMovieWatchedReplayKeepsThePrimaryChrome() {
    let play = MediaActionCatalog.play(for: MediaActionContext(
      playback: .playAgain(season: nil, episode: nil),
      isSeries: false
    ))
    XCTAssertEqual(play.chrome, .playPill)
    XCTAssertEqual(play.systemImage, "arrow.clockwise")
    XCTAssertEqual(play.title, MediaActionCopy.localized("Play Again"))
  }

  func testDownloadedHidesDownloadCircle() {
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: .play(season: nil, episode: nil),
      isSeries: false,
      showsTrailer: true,
      download: .downloaded,
      showsMore: true
    ))
    XCTAssertFalse(row.contains { $0.id == .download })
  }

  func testDownloadingShowsCircularProgressAndPause() {
    let appearance = MediaActionCatalog.download(for: MediaActionContext(
      playback: .play(season: nil, episode: nil),
      isSeries: false,
      download: .downloading(progress: 0.4)
    ))
    XCTAssertEqual(appearance?.systemImage, "pause.fill")
    XCTAssertEqual(appearance?.circularProgress, 0.4)
  }

  func testInProgressSeriesUsesEpisodeLabelWithoutTime() {
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: .resume(progress: 0.4, season: 1, episode: 2, durationSeconds: 2400),
      isSeries: true,
      showsMarkWatched: true,
      showsTrailer: true,
      showsFollow: true,
      showsShuffle: true,
      showsMore: true
    ))
    XCTAssertEqual(row.map(\.id),
                   [.play, .markWatched, .trailer, .bookmark, .follow, .shuffle, .more])
    let play = row[0]
    XCTAssertEqual(play.title, MediaActionCopy.localized("Resume"))
    XCTAssertFalse(play.title?.contains("·") == true)
    XCTAssertEqual(play.progress, 0.4)
    XCTAssertEqual(row.first(where: { $0.id == .shuffle })?.chrome, .circle)
  }

  func testInProgressMovieUsesRemainingTimeOnly() {
    let play = MediaActionCatalog.play(for: MediaActionContext(
      playback: .resume(progress: 0.35, season: nil, episode: nil, durationSeconds: 52 * 60),
      isSeries: false
    ))
    XCTAssertEqual(play.progress, 0.35)
    XCTAssertEqual(
      play.title,
      MediaActionCopy.remainingLabel(progress: 0.35, durationSeconds: 52 * 60)
    )
  }

  /// A listing card knows the type before `seasons` arrives. That gap must not say
  /// "Watch Movie".
  /// One Play opens the version sheet. The first edition's remaining time stays in
  /// that sheet, not on the capsule.
  func testMultiVersionPlayNamesTheKindNotTheFirstEditionsTime() {
    let play = MediaActionCatalog.play(for: MediaActionContext(
      playback: .resume(progress: 0.3, season: nil, episode: nil, durationSeconds: 6000),
      kind: .fiction,
      isSeries: false,
      choosesVersion: true
    ))
    XCTAssertEqual(play.title, MediaActionCopy.playTitle(kind: .fiction))
    XCTAssertNil(play.progress)
    XCTAssertNotEqual(play.title, MediaActionCopy.remainingLabel(progress: 0.3, durationSeconds: 6000))
  }

  func testMultiVersionWatchedStillSaysPlayAgain() {
    let play = MediaActionCatalog.play(for: MediaActionContext(
      playback: .playAgain(season: nil, episode: nil),
      isSeries: false,
      choosesVersion: true
    ))
    XCTAssertEqual(play.title, MediaActionCopy.localized("Play Again"))
  }

  func testKnownSeriesWithoutEpisodeNumbersSaysPlay() {
    let play = MediaActionCatalog.play(for: MediaActionContext(
      playback: .play(season: nil, episode: nil),
      kind: .fiction,
      isSeries: true
    ))
    XCTAssertEqual(play.title, MediaActionCopy.localized("Play"))
    XCTAssertNotEqual(play.title, MediaActionCopy.playTitle(kind: .fiction))
  }

  func testSeriesPlaySaysTheVerbAndSpeaksTheEpisode() {
    let play = MediaActionCatalog.play(for: MediaActionContext(
      playback: .play(season: 1, episode: 1),
      isSeries: true
    ))
    // One word whatever the episode, so the capsule keeps its width (Sasha, 2026-12-02).
    XCTAssertEqual(play.title, MediaActionCopy.localized("Play"))
    XCTAssertEqual(play.accessibilityLabel, MediaActionCopy.playEpisodeTitle(season: 1, episode: 1))
  }

  func testSeriesInProgressSaysResume() {
    let play = MediaActionCatalog.play(for: MediaActionContext(
      playback: .resume(progress: 0.4, season: 1, episode: 2, durationSeconds: 2400),
      isSeries: true
    ))
    XCTAssertEqual(play.title, MediaActionCopy.localized("Resume"))
    XCTAssertEqual(play.progress, 0.4)
  }

  func testSeriesReplayUsesReplayTitle() {
    let play = MediaActionCatalog.play(for: MediaActionContext(
      playback: .playAgain(season: 1, episode: 1),
      isSeries: true
    ))
    XCTAssertEqual(play.chrome, .playPill)
    XCTAssertEqual(play.title, MediaActionCopy.localized("Play Again"))
    XCTAssertEqual(play.accessibilityLabel, MediaActionCopy.replayEpisodeTitle(season: 1, episode: 1))
  }

  func testShuffleIsIconCircleBeforeMore() {
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: .play(season: 1, episode: 1),
      isSeries: true,
      showsTrailer: true,
      showsFollow: true,
      showsShuffle: true,
      showsMore: true
    ))
    XCTAssertEqual(row.map(\.id),
                   [.play, .trailer, .bookmark, .follow, .shuffle, .more])
    let shuffle = row.first { $0.id == .shuffle }
    XCTAssertEqual(shuffle?.chrome, .circle)
    XCTAssertNil(shuffle?.title)
  }

  func testInProgressSeriesKeepsShuffleAsCircleBeforeMore() {
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: .resume(progress: 0.4, season: 1, episode: 2, durationSeconds: 2400),
      isSeries: true,
      showsMarkWatched: true,
      showsTrailer: true,
      showsFollow: true,
      showsShuffle: true,
      showsMore: true
    ))
    XCTAssertEqual(row.map(\.id),
                   [.play, .markWatched, .trailer, .bookmark, .follow, .shuffle, .more])
    XCTAssertEqual(row.first(where: { $0.id == .shuffle })?.chrome, .circle)
  }

  func testPromoteFollowLeadsWithLabelledBell() {
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: .playAgain(season: 1, episode: 1),
      isSeries: true,
      showsTrailer: true,
      showsFollow: false,
      showsMore: true,
      promoteFollow: true
    ))
#if os(tvOS)
    XCTAssertEqual(row.map(\.id), [.follow, .trailer, .play, .bookmark, .more])
#else
    // No Replay beside Follow: the episodes under the hero replay (Sasha, 2026-12-10).
    XCTAssertEqual(row.map(\.id), [.follow, .trailer, .bookmark, .more])
#endif
    XCTAssertEqual(row[0].chrome, .playPill)
    XCTAssertEqual(row[0].title, MediaActionCopy.followTitle(isFollowing: false))
  }

  /// The awaited episode's date is all it takes — a month out, or already aired and not
  /// on kino.pub yet. There used to be a two-week window, which left a series with a
  /// known date further out leading with Replay.
  func testShouldPromoteFollowWheneverTheAwaitedEpisodeHasADate() {
    let dates = [
      Date().addingTimeInterval(7 * 24 * 60 * 60),
      Date().addingTimeInterval(45 * 24 * 60 * 60),
      Date().addingTimeInterval(-2 * 24 * 60 * 60)
    ]
    for date in dates {
      XCTAssertTrue(MediaActionCatalog.shouldPromoteFollow(
        isSeries: true,
        playback: .playAgain(season: 1, episode: 1),
        seriesFinished: false,
        awaitedEpisodeAirDate: date
      ), "\(date)")
    }
  }

  func testShouldNotPromoteFollowWithoutADateOrWithSomethingToPlay() {
    let date = Date().addingTimeInterval(3 * 24 * 60 * 60)
    XCTAssertFalse(MediaActionCatalog.shouldPromoteFollow(
      isSeries: true,
      playback: .playAgain(season: 1, episode: 1),
      seriesFinished: false,
      awaitedEpisodeAirDate: nil
    ), "no date known")
    XCTAssertFalse(MediaActionCatalog.shouldPromoteFollow(
      isSeries: true,
      playback: .play(season: 2, episode: 3),
      seriesFinished: false,
      awaitedEpisodeAirDate: date
    ), "an unwatched episode is still there to play")
    XCTAssertFalse(MediaActionCatalog.shouldPromoteFollow(
      isSeries: true,
      playback: .playAgain(season: 1, episode: 1),
      seriesFinished: true,
      awaitedEpisodeAirDate: date
    ), "finished series")
    XCTAssertFalse(MediaActionCatalog.shouldPromoteFollow(
      isSeries: false,
      playback: .playAgain(season: nil, episode: nil),
      seriesFinished: false,
      awaitedEpisodeAirDate: date
    ), "film")
  }

  // MARK: - Versions of one film

  /// Two named versions: two play pills in place of «Смотреть фильм», each labelled with
  /// its version's name, the first prominent.
  func testTwoVersionsAreTwoNamedPlayPills() {
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: .play(season: nil, episode: nil),
      isSeries: false,
      showsMarkWatched: true,
      showsTrailer: true,
      showsMore: true,
      versions: [MediaActionVersion(name: "24 fps", playback: .play(season: nil, episode: nil)),
                 MediaActionVersion(name: "48 fps", playback: .play(season: nil, episode: nil))]
    ))
    XCTAssertEqual(row.map(\.id), [.play, .playAlternate, .trailer, .bookmark, .markWatched, .more])
    XCTAssertEqual(row[0].title, "24 fps")
    XCTAssertEqual(row[1].title, "48 fps")
    XCTAssertEqual(row[0].chrome, .playPill)
    XCTAssertEqual(row[1].chrome, .pill)
    XCTAssertEqual(row[0].systemImage, "play.fill")
    XCTAssertEqual(row[1].systemImage, "play.fill")
    XCTAssertFalse(row.contains { $0.title == MediaActionCopy.playTitle(kind: .fiction) })
  }

  /// No names: «Смотреть», «Вторая версия», «Третья версия» (EN fallbacks in package
  /// tests). With no Trailer pill a third version is a pill too.
  func testUnnamedVersionsFallBackAndAThirdIsAPillWithoutTrailer() {
    let fresh = PlaybackButtonContent.play(season: nil, episode: nil)
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: fresh,
      isSeries: false,
      versions: [MediaActionVersion(name: nil, playback: fresh),
                 MediaActionVersion(name: nil, playback: fresh),
                 MediaActionVersion(name: nil, playback: fresh)]
    ))
    XCTAssertEqual(row.map(\.id), [.play, .playAlternate, .playThird, .bookmark])
    XCTAssertEqual(row[0].title, "Watch")
    XCTAssertEqual(row[1].title, "Second Version")
    XCTAssertEqual(row[2].title, "Third Version")
    XCTAssertEqual(row[2].chrome, .pill)
  }

  /// Trailer takes the third slot: two version pills (both main), Trailer, then «+ 1 more».
  func testTrailerLeavesTwoVersionPillsAndAMorePill() {
    let fresh = PlaybackButtonContent.play(season: nil, episode: nil)
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: fresh,
      isSeries: false,
      showsTrailer: true,
      versions: Array(repeating: MediaActionVersion(name: nil, playback: fresh), count: 3)
    ))
    XCTAssertEqual(row.map(\.id), [.play, .playAlternate, .trailer, .moreVersions, .bookmark])
    XCTAssertEqual(row[3].title, "+ 1 more")
    XCTAssertEqual(row[3].systemImage, "")
  }

  /// The show, its trailer, then the extras: Trailer follows the main pills, never an extra.
  func testTrailerFollowsTheMainVideoAndPrecedesTheExtras() {
    let fresh = PlaybackButtonContent.play(season: nil, episode: nil)
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: fresh,
      kind: .concert,
      isSeries: false,
      showsTrailer: true,
      showsMore: true,
      versions: [MediaActionVersion(name: "Концерт", playback: fresh),
                 MediaActionVersion(name: "Song", playback: fresh, isMain: false),
                 MediaActionVersion(name: "Another", playback: fresh, isMain: false)]
    ))
    XCTAssertEqual(row.map(\.id), [.play, .trailer, .playAlternate, .moreVersions, .bookmark, .more])
  }

  /// Two halves of one show are both main: both lead, then Trailer.
  func testTwoMainHalvesBothPrecedeTheTrailer() {
    let fresh = PlaybackButtonContent.play(season: nil, episode: nil)
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: fresh,
      isSeries: false,
      showsTrailer: true,
      versions: [MediaActionVersion(name: "Part One", playback: fresh),
                 MediaActionVersion(name: "Part Two", playback: fresh)]
    ))
    XCTAssertEqual(row.map(\.id), [.play, .playAlternate, .trailer, .bookmark])
  }

  /// Four versions, no trailer: three pills and «+ 1 more».
  func testFourVersionsWithoutTrailerAreThreePillsAndAMorePill() {
    let fresh = PlaybackButtonContent.play(season: nil, episode: nil)
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: fresh,
      isSeries: false,
      versions: Array(repeating: MediaActionVersion(name: nil, playback: fresh), count: 4)
    ))
    XCTAssertEqual(row.map(\.id), [.play, .playAlternate, .playThird, .moreVersions, .bookmark])
  }

  /// Each pill shows its own version's state: a bar on the started one, Replay on the
  /// watched one. The checkmark stays a circle so the row does not grow a third pill.
  func testVersionPillsCarryTheirOwnState() {
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: .resume(progress: 0.3, season: nil, episode: nil, durationSeconds: 6000),
      isSeries: false,
      showsMarkWatched: true,
      versions: [MediaActionVersion(name: "Theatrical",
                                    playback: .resume(progress: 0.3, season: nil, episode: nil,
                                                      durationSeconds: 6000)),
                 MediaActionVersion(name: "Director's Cut",
                                    playback: .playAgain(season: nil, episode: nil))]
    ))
    XCTAssertEqual(row.map(\.id), [.play, .playAlternate, .bookmark, .markWatched])
    XCTAssertEqual(row[0].progress, 0.3)
    XCTAssertEqual(row[0].title, "Theatrical")
    XCTAssertNil(row[1].progress)
    XCTAssertEqual(row[1].systemImage, "arrow.clockwise")
    XCTAssertEqual(row[1].chrome, .pill)
    XCTAssertEqual(row.first { $0.id == .markWatched }?.chrome, .circle)
  }

  /// One version is no choice: the single Play stays exactly as it was.
  func testOneVersionKeepsTheSinglePlay() {
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: .play(season: nil, episode: nil),
      isSeries: false,
      versions: [MediaActionVersion(name: "24 fps", playback: .play(season: nil, episode: nil))]
    ))
    XCTAssertEqual(row.map(\.id), [.play, .bookmark])
    XCTAssertEqual(row[0].title, MediaActionCopy.playTitle(kind: .fiction))
  }

  func testFollowIconReflectsSubscription() {
    let idle = MediaActionCatalog.follow(for: MediaActionContext(
      playback: .play(season: 1, episode: 1),
      isSeries: true,
      isFollowing: false,
      showsFollow: true
    ))
    let active = MediaActionCatalog.follow(for: MediaActionContext(
      playback: .play(season: 1, episode: 1),
      isSeries: true,
      isFollowing: true,
      showsFollow: true
    ))
    XCTAssertEqual(idle.systemImage, "bell")
    XCTAssertEqual(active.systemImage, "bell.fill")
  }

  func testLoadingFlagSurfacesOnAppearance() {
    let mark = MediaActionCatalog.markWatched(for: MediaActionContext(
      playback: .resume(progress: 0.2, season: nil, episode: nil, durationSeconds: 600),
      isSeries: false,
      showsMarkWatched: true,
      loading: [.markWatched]
    ))
    XCTAssertTrue(mark.isLoading)
  }

  /// A title kino.pub does not have: «Где смотреть» in Play's place, the trailer beside it,
  /// nothing of the library, and the phone keeps the word.
  func testWhereToWatchReplacesTheRow() {
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: .play(season: nil, episode: nil),
      isSeries: false,
      showsMarkWatched: true,
      showsTrailer: true,
      showsMore: true,
      whereToWatchTitle: "Где смотреть"
    ))
    XCTAssertEqual(row.map(\.id), [.play, .trailer])
    XCTAssertEqual(row[0].chrome, .playPill)
    XCTAssertEqual(row[0].title, "Где смотреть")
    XCTAssertEqual(MediaActionCatalog.compactPlay(row[0]).title, "Где смотреть")
  }

  /// A TMDB title's Bookmarks (the device's own list): right after «Где смотреть», before
  /// the late Trailer. No TMDB pill: that page is in «…» (Sasha, 2026-12-06).
  func testExternalBookmarkStandsBeforeTrailer() {
    let row = MediaActionCatalog.row(for: MediaActionContext(
      playback: .play(season: nil, episode: nil),
      isSeries: false,
      isBookmarked: true,
      showsTrailer: true,
      whereToWatchTitle: "Где смотреть",
      showsBookmark: true
    ))
    XCTAssertEqual(row.map(\.id), [.play, .bookmark, .trailer])
    XCTAssertEqual(row[0].systemImage, MediaActionCatalog.whereToWatchGlyph)
    XCTAssertEqual(row[1].chrome, .circle)
  }

  /// Not out yet: Bookmarks is the lead capsule, in Play's place and with Play's id (focus
  /// stays put when TMDB's answer changes the lead), and there is no second Bookmarks circle.
  func testUnreleasedBookmarkLeads() {
    let context = MediaActionContext(
      playback: .play(season: nil, episode: nil),
      isSeries: false,
      showsTrailer: true,
      whereToWatchTitle: "Где смотреть",
      showsBookmark: true,
      bookmarkLeads: true
    )
    let row = MediaActionCatalog.row(for: context)
    XCTAssertEqual(row.map(\.id), [.play, .trailer])
    XCTAssertEqual(row[0].chrome, .playPill)
    XCTAssertEqual(row[0].systemImage, "bookmark")
    // The phone keeps the words.
    XCTAssertEqual(MediaActionCatalog.compactPlay(row[0]).title, row[0].title)

    var saved = context
    saved.isBookmarked = true
    XCTAssertEqual(MediaActionCatalog.row(for: saved)[0].systemImage, "bookmark.fill")
  }
}
