//
//  PlaybackPreflightTests.swift
//  PiraticTests
//
//  That a surface outside the player gets the same answer the player will act on.
//

import XCTest
import Synchronization
import KinoPubBackend
// The app target's module is `KinoPub` — `PRODUCT_NAME` is KinoPub and nothing overrides
// `PRODUCT_MODULE_NAME`.
@testable import Piratic

@MainActor
final class PlaybackPreflightTests: XCTestCase {

  /// A stand-in for whatever was tapped. Building a real `Episode` needs a payload's worth
  /// of fields that say nothing about track selection.
  private struct StubItem: PlayableItem {
    let id: Int
    var files: [FileInfo] = []
    var trailer: Trailer?
    var metadata: WatchingMetadata
    var subtitles: [Subtitle] = []
    var audioTracks: [AudioTrackInfo] = []
  }

  private var defaults: UserDefaults!
  private var suiteName: String!
  private var store: TrackPreferenceStore!

  override func setUp() async throws {
    suiteName = "PlaybackPreflightTests.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    store = TrackPreferenceStore(defaults: .suite(suiteName))
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suiteName)
  }

  private let seriesID = 4242

  private func preflight() -> PlaybackPreflight {
    PlaybackPreflight(preferences: store)
  }

  private func audio(_ lang: String, _ typeId: Int, _ studio: String? = nil) -> AudioTrackInfo {
    let titles = [1: "Дубляж", 2: "Многоголосый", 3: "Двухголосый", 6: "Оригинал"]
    return AudioTrackInfo(lang: lang, typeId: typeId, typeTitle: titles[typeId], authorTitle: studio)
  }

  private func episode(season: Int? = 2, number: Int? = 5) -> StubItem {
    StubItem(id: 99,
             metadata: WatchingMetadata(id: seriesID, video: number, season: season),
             audioTracks: [audio("ru", 1, "Мосфильм"), audio("ru", 3, "Сыендук")])
  }

  // MARK: - Scopes

  func testAnEpisodeReadsTheWholeChain() {
    let scopes = preflight().scopes(for: episode(), profile: TitleTrackProfile())
    XCTAssertEqual(scopes, [.season(titleID: seriesID, season: 2),
                            .title(id: seriesID)])
  }

  func testAnAnimeAlsoReadsItsBucket() {
    let scopes = preflight().scopes(for: episode(),
                                    profile: TitleTrackProfile(isAnime: true))
    XCTAssertEqual(scopes.last, TrackMemoryScope.anime)
  }

  func testAFilmIsJustItsTitle() {
    let film = StubItem(id: 7, metadata: WatchingMetadata(id: seriesID))
    XCTAssertEqual(preflight().scopes(for: film, profile: TitleTrackProfile()),
                   [.title(id: seriesID)])
  }

  /// An unresolved item has no id worth writing under — everything would pool into one
  /// bucket keyed 0.
  func testAnUnresolvedItemHasNoScopes() {
    let orphan = StubItem(id: 7, metadata: WatchingMetadata(id: 0, video: 1, season: 1))
    XCTAssertTrue(preflight().scopes(for: orphan, profile: TitleTrackProfile()).isEmpty)
  }

  // MARK: - The answer, before the player exists

  func testTheDecisionFollowsTheLadderWithNoHistory() {
    let decision = preflight().decision(for: episode(), profile: TitleTrackProfile())
    XCTAssertEqual(decision.audio?.signature, audio("ru", 1, "Мосфильм").signature)
    XCTAssertEqual(decision.audioReason, .ladder)
  }

  /// The point of the whole thing: a card asks and gets what the player will act on.
  func testTheDecisionFollowsWhatTheSeriesLearned() {
    let syenduk = audio("ru", 3, "Сыендук")
    store.recordAudio(syenduk.signature, in: [.title(id: seriesID)])
    store.recordAudio(syenduk.signature, in: [.title(id: seriesID)])
    store.recordAudio(syenduk.signature, in: [.title(id: seriesID)])

    let decision = preflight().decision(for: episode(), profile: TitleTrackProfile())
    XCTAssertEqual(decision.audio?.signature, syenduk.signature)
    XCTAssertEqual(decision.audioReason, .remembered)
    XCTAssertEqual(decision.audioScope, TrackMemoryScope.title(id: seriesID))
  }

  /// The player passes the renditions it can see; everyone else gets the API's list. Both
  /// go through the same call so they cannot disagree.
  func testAnOverriddenMenuIsWhatGetsDecidedOver() {
    let onlyOriginal = [audio("en", 6)]
    let decision = preflight().decision(for: episode(),
                                        profile: TitleTrackProfile(),
                                        audioMenu: onlyOriginal)
    XCTAssertEqual(decision.audio?.languageKey, "en")
  }

  // MARK: - Saying it out loud

  func testTheSummaryNamesTheDubThatWillPlay() {
    let summary = preflight().audioSummary(for: episode(), profile: TitleTrackProfile())
    XCTAssertEqual(summary, AudioTracks.baseLabel(audio("ru", 1, "Мосфильм")))
  }

  /// Naming the only track there is tells the viewer nothing they can act on.
  func testASingleTrackIsNotWorthNaming() {
    let single = StubItem(id: 99,
                          metadata: WatchingMetadata(id: seriesID, video: 5, season: 2),
                          audioTracks: [audio("ru", 1, "Мосфильм")])
    XCTAssertNil(preflight().audioSummary(for: single, profile: TitleTrackProfile()))
  }

  func testNoTracksIsNotWorthNaming() {
    let bare = StubItem(id: 99, metadata: WatchingMetadata(id: seriesID))
    XCTAssertNil(preflight().audioSummary(for: bare, profile: TitleTrackProfile()))
  }

  // MARK: - The plan is the thing that travels

  /// The point of caching: two surfaces asking about the same title get the identical
  /// answer, not two derivations of it.
  func testTwoAsksGiveTheSamePlan() {
    let preflight = self.preflight()
    let first = preflight.plan(for: episode(), profile: TitleTrackProfile())
    let second = preflight.plan(for: episode(), profile: TitleTrackProfile())
    XCTAssertEqual(first, second)
  }

  /// And the point of keying it on the store's revision: the moment the viewer's history
  /// changes, the cached answer is wrong.
  func testAPlanIsRebuiltWhenTheHistoryChanges() {
    let preflight = self.preflight()
    let before = preflight.plan(for: episode(), profile: TitleTrackProfile())
    XCTAssertEqual(before.decision.audioReason, .ladder)

    let syenduk = audio("ru", 3, "Сыендук")
    for _ in 0..<3 { store.recordAudio(syenduk.signature, in: [.title(id: seriesID)]) }

    let after = preflight.plan(for: episode(), profile: TitleTrackProfile())
    XCTAssertEqual(after.decision.audio?.signature, syenduk.signature)
    XCTAssertEqual(after.decision.audioReason, .remembered)
  }

  /// A plan decided from API metadata is a snapshot. One decided from the renditions the
  /// player can actually see is not, and must not be served from the same cache slot.
  func testTheProvisionalPlanIsNotServedToThePlayer() {
    let preflight = self.preflight()
    let provisional = preflight.plan(for: episode(), profile: TitleTrackProfile())
    XCTAssertTrue(provisional.isProvisional)

    let real = preflight.plan(for: episode(),
                              profile: TitleTrackProfile(),
                              audioMenu: [audio("en", 6)])
    XCTAssertFalse(real.isProvisional)
    XCTAssertEqual(real.decision.audio?.languageKey, "en")
  }

  func testThePlanCarriesTheScopesItWasDecidedFrom() {
    let plan = preflight().plan(for: episode(), profile: TitleTrackProfile())
    XCTAssertEqual(plan.scopes, [.season(titleID: seriesID, season: 2),
                                 .title(id: seriesID)])
  }

  // MARK: - Warming

  /// Warming is an optimisation for episodes that arrive without links. Anything else must
  /// not cost a request, so it is not even attempted.
  func testWarmingAnythingButAnEpisodeCostsNoRequest() async {
    // `episode()` is a stub, not the `Episode` class, so `warm` must bail before it looks
    // for a content service — no service is injected here, and reaching for one would
    // build the whole app context.
    await preflight().warm(episode())
  }

  // MARK: - Links

  private final class LinkRequests: Sendable {
    private let asked = Mutex<[Int]>([])
    var ids: [Int] { asked.withLock { $0 } }
    func note(_ id: Int) { asked.withLock { $0.append(id) } }
  }

  private nonisolated static func file(_ http: String) -> FileInfo {
    FileInfo(codec: "h264", w: 1920, h: 1080, quality: "1080p", qualityID: 3,
             url: URLInfo(http: http, hls: "", hls4: "", hls2: ""))
  }

  private static func listed(_ id: Int) -> Episode {
    Episode(id: id, title: "", thumbnail: "", duration: 1_500, tracks: 1, number: 1, ac3: 0,
            audios: [], watched: 0, watching: EpisodeWatching(status: 0, time: 0),
            subtitles: [], files: [file("")])
  }

  /// The links come back on a copy, and whoever asks next — with another copy — gets them
  /// without a second request.
  func testLinksAreAskedOnceAndReachEveryCopy() async {
    let requests = LinkRequests()
    var service = VideoContentServiceMock()
    service.mediaLinks = { id in
      requests.note(id)
      return MediaLinks(files: [Self.file("https://cdn/\(id).mp4")])
    }
    let resolver = MediaLinksResolver()
    let listed = Self.listed(11)

    let first = await resolver.filled(listed.stamped(season: 2, mediaId: 7, seriesTitle: "Halo"),
                                      using: service)
    XCTAssertTrue(first.files.hasPlayableURLs)
    XCTAssertEqual(first.metadata, WatchingMetadata(id: 7, video: 1, season: 2))
    XCTAssertFalse(listed.files.hasPlayableURLs, "the page's copy is its own")

    let second = await resolver.filled(listed, using: service)
    XCTAssertEqual(second.files.first?.url.http, "https://cdn/11.mp4")
    XCTAssertEqual(requests.ids, [11])

    _ = await resolver.filled(first, using: service)
    XCTAssertEqual(requests.ids, [11], "an episode with links asks for nothing")

    resolver.clear()
    _ = await resolver.filled(listed, using: service)
    XCTAssertEqual(requests.ids, [11, 11])
  }

  /// An answer with nothing to play is not remembered: the next try asks again.
  func testAnEmptyAnswerIsNotKept() async {
    let requests = LinkRequests()
    var service = VideoContentServiceMock()
    service.mediaLinks = { id in
      requests.note(id)
      return MediaLinks(files: [])
    }
    let resolver = MediaLinksResolver()
    let answer = await resolver.filled(Self.listed(12), using: service)
    XCTAssertFalse(answer.files.hasPlayableURLs)
    _ = await resolver.filled(Self.listed(12), using: service)
    XCTAssertEqual(requests.ids, [12, 12])
  }
}

// MARK: - Share link (Sasha 2026-12-08: share the page, never the stream)

extension PlaybackPreflightTests {
  func testShareLinkIsTheKinopubPageForAKinopubTitle() {
    let film = StubItem(id: 128776, metadata: WatchingMetadata(id: 128776, video: 1))
    XCTAssertEqual(PlayerManager.sharePageURL(for: film, mode: .media)?.absoluteString,
                   "https://kino.watch/item/view/128776")
    XCTAssertEqual(PlayerManager.sharePageURL(for: film, mode: .trailer)?.absoluteString,
                   "https://kino.watch/item/view/128776")
  }

  func testShareLinkIsTMDBForATMDBOnlyTitle() {
    let standIn = ExternalTitle(tmdbID: 1399, isSeries: true).itemID
    let video = ExternalVideo(titleID: standIn, titleName: "", name: nil,
                              streamURL: URL(string: "https://cdn.example/x.m3u8")!,
                              userAgent: nil, sourceKey: "tvoe")
    XCTAssertEqual(PlayerManager.sharePageURL(for: video, mode: .trailer)?.absoluteString,
                   "https://www.themoviedb.org/tv/1399")
  }

  func testShareLinkIsTheVideosOwnPageWhenItHasOne() {
    let youtube = URL(string: "https://www.youtube.com/watch?v=abc")!
    let video = ExternalVideo(titleID: 128776, titleName: "", name: nil,
                              streamURL: URL(string: "https://rr1.googlevideo.com/x.m3u8")!,
                              userAgent: nil, sourceKey: "abc", pageURL: youtube)
    XCTAssertEqual(PlayerManager.sharePageURL(for: video, mode: .trailer), youtube)
  }

  func testNoShareLinkForAChannelOrAnUnstampedEpisode() {
    let channel = StubItem(id: 5, metadata: WatchingMetadata(id: 5))
    XCTAssertNil(PlayerManager.sharePageURL(for: channel, mode: .live))
    let orphan = StubItem(id: 9, metadata: WatchingMetadata(id: 0, video: 1, season: 1))
    XCTAssertNil(PlayerManager.sharePageURL(for: orphan, mode: .media))
  }
}
