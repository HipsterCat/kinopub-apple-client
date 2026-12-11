//
//  PlaybackSession.swift
//  Piratic
//
//  App-scoped playback coordinator: one AVPlayer/session for the whole app.
//

import Foundation
import SwiftUI
import Combine
import AVFoundation
import KinoPubBackend
import PiraticKit
import PiraticUI
import PiraticMedia
import PiraticLogging
import OSLog
#if canImport(UIKit)
import UIKit
#endif

/// Owns the single active `PlayerManager`. Navigation destinations and the macOS
/// player window host this session instead of constructing independent managers.
@MainActor
final class PlaybackSession: ObservableObject {
  static let shared = PlaybackSession()

  /// One playback request. The token is the identity of the *route instance* that
  /// started it (minted where the route value is created); callers with no route —
  /// the macOS player window, an accepted Up Next — pass nil and match by item alone.
  struct Request: Hashable {
    let itemID: Int
    let mode: WatchMode
    let token: UUID?

    /// Live-request matching: a tokenless caller addresses whatever is playing by
    /// item; a routed caller matches only its own route instance.
    func matches(_ other: Request) -> Bool {
      itemID == other.itemID && mode == other.mode
        && (token == nil || other.token == nil || token == other.token)
    }
  }

  @Published private(set) var request: Request?
  @Published private(set) var manager: PlayerManager?

  /// Always-current session identity. `@Published` `manager` / `request` catch up on
  /// the next main-actor turn so a SwiftUI view body that calls `play`
  /// (`RouteDestination.systemPlayer`) does not publish during an update.
  private var activeRequest: Request?
  private var activeManager: PlayerManager?

  /// Live manager even before the `@Published` mirror updates. Prefer this for
  /// "is something playing?" checks that must not wait a turn.
  var currentManager: PlayerManager? { activeManager }

  /// Requests whose playback has ended, by strict identity (token included). A
  /// navigation destination is re-evaluated while its route is leaving, and creating
  /// a manager there is what re-armed a dismissed stream — the "player reopens
  /// forever" loop. A tombstoned request instead hands the dying view an inert
  /// manager: `preparePlayback` on it is a no-op and its player has no item. A legit
  /// replay never collides — a fresh push mints a fresh token.
  private var tombstonedRequests: Set<Request> = []
  /// Insertion order for `tombstonedRequests` so repeated Play / dismiss cycles cannot
  /// retain an unbounded set of route identities across a long Mac session.
  private var tombstoneOrder: [Request] = []
  private static let maxTombstones = 24
  /// The most recently torn-down manager, kept so a dying destination has something
  /// inert to hold. Which dead manager it is doesn't matter — the view is leaving.
  private var stoppedManager: PlayerManager?
  /// Routes that asked to start from the beginning (`startFromBeginning`), by token.
  private var fromBeginningTokens: Set<UUID> = []
  /// Where the next play of an item opens instead of its resume point — a setlist song's
  /// start (`start(itemID:at:)`), by item id.
  private var pendingStarts: [Int: TimeInterval] = [:]

  private init() {}

  private func rememberTombstone(_ request: Request) {
    if tombstonedRequests.insert(request).inserted {
      tombstoneOrder.append(request)
    }
    while tombstoneOrder.count > Self.maxTombstones {
      let oldest = tombstoneOrder.removeFirst()
      tombstonedRequests.remove(oldest)
    }
  }

  /// Installs the live identity immediately, then mirrors into `@Published` off the
  /// current view-update turn.
  private func setActive(manager: PlayerManager?, request: Request?) {
    activeManager = manager
    activeRequest = request
    Task { @MainActor [weak self] in
      guard let self else { return }
      // A later `play` / `stop` may have won before this turn ran.
      guard self.activeManager === manager, self.activeRequest == request else { return }
      if self.manager !== manager { self.manager = manager }
      if self.request != request { self.request = request }
    }
  }

  /// Returns the shared manager for `item`, replacing the previous request when the
  /// id/mode changes so only one stream runs at a time.
  @discardableResult
  func play(
    item: any PlayableItem,
    mode: WatchMode,
    token: UUID? = nil,
    downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>,
    actionsService: UserActionsService
  ) -> PlayerManager {
    let next = Request(itemID: item.id, mode: mode, token: token)
    if let activeManager, let activeRequest, activeRequest.matches(next),
       token != nil || !(item is DeferredCardPlayback) {
      applyPendingStart(itemID: item.id, to: activeManager, jump: true)
      return activeManager
    }
    // A tokenless play while a manager is live is the Mac window switching episodes in
    // place (`retarget` below), never a dying route re-rendering: going back to an episode
    // this window already played found its tombstone and handed back the manager that was
    // playing the other one, so nothing started (7 → 2 → 7 stayed on 2).
    let switchesInPlace = token == nil && activeManager != nil
    // Only a route has a token, and only a route can be dying and re-rendering. A tokenless
    // play is the Mac window's `show` — an action, never a body — so a tombstone must not
    // answer it: closing 1x01 and then pressing an episode played and closed before handed
    // the window 1x01's dead manager, black with «1 серия» on top (Sasha, 2026-12-10).
    if token != nil, tombstonedRequests.contains(next), let stoppedManager {
      return stoppedManager
    }
    // The stream a card's spinner already prepared (`PlaybackLauncher`): the screen takes
    // that one, ready and at its position, instead of starting the load over.
    if let warm = prewarmed, warm.request == next {
      prewarmed = nil
      if let activeRequest {
        rememberTombstone(activeRequest)
        stoppedManager = activeManager
      }
      if let outgoing = activeManager {
        Task { @MainActor in outgoing.tearDownForReplacement() }
      }
      if mode == .media, token != nil {
        TitleIntentDonation.donatePlay(of: item)
      }
      setActive(manager: warm.manager, request: next)
      warm.manager.releaseHold()
      return warm.manager
    }
    // A play the viewer started: Siri Suggestions learn to offer «Продолжить …» from it.
    if mode == .media, token != nil {
      TitleIntentDonation.donatePlay(of: item)
    }

    if let activeRequest, !switchesInPlace {
      rememberTombstone(activeRequest)
      stoppedManager = activeManager
    }
    tombstonedRequests.remove(next)
    let profile = Self.trackProfile(for: item)
    let plan = PlaybackPreflight.shared.plan(for: item, profile: profile)
    // macOS window (and other tokenless) swaps: retarget the live manager so the picture
    // stays up until the next item replaces it — tearing down to nil first was the wipe
    // between concert parts (KP-35). Routed plays keep minting a fresh manager.
    if let activeManager, token == nil {
      if let media = item as? MediaItem {
        AppContext.shared.localProgressStore.cacheItem(media)
      }
      activeManager.retarget(playItem: item, watchMode: mode, trackProfile: profile, plan: plan)
      applyPendingStart(itemID: item.id, to: activeManager, jump: false)
      setActive(manager: activeManager, request: next)
      return activeManager
    }
    // The outgoing manager is torn down on the next turn: a route's destination builder
    // calls `play` from a view body, and the teardown publishes on the old manager
    // («Publishing changes from within view updates»). It is a different object from the
    // one returned, so nothing about the new stream waits on it.
    if let outgoing = activeManager {
      Task { @MainActor in outgoing.tearDownForReplacement() }
    }
    if let media = item as? MediaItem {
      AppContext.shared.localProgressStore.cacheItem(media)
    }
    // The plan is made here rather than inside the player so the hand-off is the thing
    // that travels: whatever a card or a Play button already said about this title is what
    // the player starts from, and the player refines it once it sees the real renditions.
    let created = PlayerManager(
      playItem: item,
      watchMode: mode,
      downloadedFilesDatabase: downloadedFilesDatabase,
      actionsService: actionsService,
      trackProfile: profile,
      plan: plan
    )
    if let token, fromBeginningTokens.remove(token) != nil {
      created.startsFromBeginning = true
    }
    applyPendingStart(itemID: item.id, to: created, jump: false)
    setActive(manager: created, request: next)
    return created
  }

  /// A stream prepared ahead of its player screen, for the card's spinner
  /// (`PlaybackLauncher`). Not the session's yet: nothing plays it until `play` is asked
  /// for the same request, which hands it over.
  private var prewarmed: (request: Request, manager: PlayerManager)?

  /// Makes and starts preparing the manager `play` will hand out for this request, held
  /// at ready. One at a time: a newer one throws the older away.
  func prewarm(
    item: any PlayableItem,
    mode: WatchMode,
    token: UUID?,
    downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>,
    actionsService: UserActionsService
  ) -> PlayerManager {
    discardPrewarm()
    let request = Request(itemID: item.id, mode: mode, token: token)
    if let media = item as? MediaItem {
      AppContext.shared.localProgressStore.cacheItem(media)
    }
    let profile = Self.trackProfile(for: item)
    let manager = PlayerManager(
      playItem: item,
      watchMode: mode,
      downloadedFilesDatabase: downloadedFilesDatabase,
      actionsService: actionsService,
      trackProfile: profile,
      plan: PlaybackPreflight.shared.plan(for: item, profile: profile)
    )
    if let token, fromBeginningTokens.remove(token) != nil {
      manager.startsFromBeginning = true
    }
    applyPendingStart(itemID: item.id, to: manager, jump: false)
    manager.holdAtReady()
    prewarmed = (request, manager)
    Task { await manager.preparePlayback() }
    return manager
  }

  /// The prepared stream nobody came for (the viewer went elsewhere): its loading stops.
  func discardPrewarm(_ manager: PlayerManager? = nil) {
    guard let warm = prewarmed, manager == nil || warm.manager === manager else { return }
    prewarmed = nil
    warm.manager.tearDownForReplacement()
  }

  /// Something already said where the next play of `itemID` opens: «Начать сначала» for
  /// this route, or a song's / an answered question's start.
  func hasExplicitStart(itemID: Int, token: UUID?) -> Bool {
    if pendingStarts[itemID] != nil { return true }
    if let token, fromBeginningTokens.contains(token) { return true }
    return false
  }

  /// The player route pushed with this token opens at zero, not at the resume point —
  /// Play's «Начать сначала». Called just before the push that mints the token.
  func startFromBeginning(token: UUID) {
    fromBeginningTokens.insert(token)
  }

  /// The next play of `itemID` opens at `seconds`, not at the resume point — a setlist
  /// song's start, as YouTube's chapters (Sasha, 2026-11-29). Called just before the play;
  /// when that item is already playing, the play that follows moves it there.
  func start(itemID: Int, at seconds: TimeInterval) {
    pendingStarts = [itemID: seconds]
  }

  /// Hands a waiting `start(itemID:at:)` to the manager that plays `itemID`: it opens there,
  /// or, `jump`, moves there when that stream is already running. Any other waiting start
  /// is stale and goes.
  func applyPendingStart(itemID: Int, to manager: PlayerManager, jump: Bool) {
    let start = pendingStarts[itemID]
    pendingStarts.removeAll()
    if let start { manager.start(at: start, jump: jump) }
  }

  /// Anime-ness and the original language, for track selection.
  ///
  /// Both come off the **item** payload, which an `Episode` is not: it carries no genres
  /// and no countries. The series snapshot the user browsed to get here does, so that is
  /// what is read — and when there is none, the resolver simply falls back to the ladder.
  static func trackProfile(for item: any PlayableItem) -> TitleTrackProfile {
    let snapshot = (item as? MediaItem)
      ?? AppContext.shared.localProgressStore.snapshot(for: item.metadata.id)
    guard let snapshot else { return TitleTrackProfile() }
    let languages = item.audioTracks.map(\.lang) + item.subtitles.map(\.lang)
    let presentation = MediaPresentationProfile(type: snapshot.type, genres: snapshot.genres)
    return TitleTrackProfile.infer(presentation: presentation,
                                   countries: snapshot.countries.map(\.title),
                                   trackLanguages: languages)
  }

  /// Picture in Picture back to full screen: the route pushed for it carries a new token, and
  /// must find `manager` — the stream in the floating window — rather than start the film
  /// again. False when the session has moved on to something else.
  @discardableResult
  func adopt(_ manager: PlayerManager, token: UUID) -> Bool {
    guard activeManager === manager, let activeRequest else { return false }
    setActive(manager: manager,
              request: Request(itemID: activeRequest.itemID, mode: activeRequest.mode, token: token))
    return true
  }

  func clear() {
    activeManager?.tearDownForReplacement()
    setActive(manager: nil, request: nil)
  }

  /// **Leaving the player ends the stream.** Called when the player surface goes away —
  /// Menu on tvOS, Done on iOS, closing the window on macOS — because nothing else does
  /// it: the session outlives the screen by design, so without this the `AVPlayer` kept
  /// running with no picture and the film played on in the background.
  ///
  /// Takes the manager the screen was showing rather than clearing blindly: a route can
  /// tear down after the next film has already claimed the session — swapping films in the
  /// open macOS window does exactly that — and that one must keep playing. `false` says so:
  /// this screen's stream is over, but the session belongs to something else now.
  @discardableResult
  func stop(_ manager: PlayerManager) -> Bool {
    manager.tearDownForReplacement()
    guard activeManager === manager else { return false }
    if let activeRequest {
      rememberTombstone(activeRequest)
    }
    stoppedManager = manager
    setActive(manager: nil, request: nil)
    return true
  }
}

/// **Play from a card waits on the card, not in an empty player.** A kino.pub stream takes
/// seconds to open — from Dubai ~6 s for hls4, each CDN host a fresh TLS handshake to
/// Amsterdam — and the player used to come up at once, paused at 0:00 with no length,
/// and sit there. Now the press shows a spinner on what was pressed (`pendingItemID`,
/// YouTube-style), the stream is prepared behind it (`PlaybackSession.prewarm`), and the
/// player screen opens when the stream is ready, on failure, or when the press has
/// used its five-second loading budget.
///
/// **Cancellable, never late.** Leaving the page, switching section, or pressing another
/// card drops the waiting stream; nothing pops up afterwards and no second player stacks
/// on the first. With a player already up (the Mac window, Picture in Picture) the press
/// goes straight to it, as before.
@MainActor
final class PlaybackLauncher: ObservableObject {
  static let shared = PlaybackLauncher()

  /// What the spinner is on: the item being prepared, by id.
  @Published private(set) var pendingItemID: Int?
  /// A catalogue card whose press is loading — the card's own id, which is not the episode
  /// it resolves to (`MediaCardMenuCoordinator.play`). Its spinner sits where the card's
  /// Play is (`MediaCardLaunchMark`).
  @Published private(set) var pendingCardID: Int?
  @Published private(set) var pendingHeroID: Int?
  /// The press still finding out what it plays (a card's details call), by ticket: a newer
  /// press or a cancel makes it stale, and its push never happens.
  private var resolvingTicket: UUID?
  private var resolvingDeadline: ContinuousClock.Instant?
  private var cancelCardLookup: (() -> Void)?

  /// The control a `PlayerLink` press came from: set just before the press reaches
  /// `launch`, so only that control spins — not every other link to the same episode on
  /// the page (the hero's Play and the episode's card both showed it, Sasha 2026-12-10).
  var nextSource: UUID?
  @Published private(set) var pendingSource: UUID?

  /// «Продолжить с 44:44 / Смотреть сначала» for a watched video that still has a place
  /// saved (Sasha, 2026-12-10): opening one at a leftover 2:00 looked wrong, and quietly
  /// starting over lost a real place. Asked in the window the press came from.
  struct ResumeQuestion: Identifiable {
    let id = UUID()
    let title: String
    let position: TimeInterval
    /// The place is past the point the video counts as watched (the credits, the last
    /// minutes): «Смотреть сначала» is the default there, «Продолжить» the other choice
    /// (Sasha, 2026-12-10). A place mid-way keeps «Продолжить» first.
    let prefersStart: Bool
    /// The window that asked, so another library window does not show it too.
    let navigation: ObjectIdentifier?
    let answer: @MainActor (_ fromStart: Bool) -> Void
  }
  @Published var resumeQuestion: ResumeQuestion?
  /// The loading press whose player waits for the resume question's answer, by its id.
  private var awaitingAnswer: UUID?

  private struct Pending {
    let id = UUID()
    let itemID: Int
    let manager: PlayerManager
    let watch: Task<Void, Never>
  }
  private var pending: Pending?

  /// Longest the card holds the press: past this the player comes up and shows its own
  /// progress — the link chain's fallbacks can take that long on a bad network.
  static let longestWait: Swift.Duration = .seconds(5)

  private init() {}

  /// Shows `present` once `item` is ready to play, or right away when it can't be held
  /// (a player is already up, not a kino.pub film). `navigation`: the page the press came
  /// from — the wait ends quietly when it is left.
  func launch(item: any PlayableItem, mode: WatchMode, token: UUID?,
              cardTicket: UUID? = nil,
              navigation: NavigationState?, present: @escaping @MainActor () -> Void) {
    let source = nextSource
    nextSource = nil
    if item is DeferredCardPlayback {
      cancel()
      present()
      return
    }
    // A second press on what is already loading: the same wait, not a second one.
    if let pending, pending.itemID == item.id { return }
    if mode == .media, PlaybackSession.shared.currentManager == nil,
       !PlaybackSession.shared.hasExplicitStart(itemID: item.id, token: token),
       let watched = Self.watchedPlace(of: item) {
      // At its very end (kino.pub keeps a watched one's time there, 42:38 of 42:43): no
      // place to go back to — over from the start, whatever this device last saw.
      if watched.atEnd {
        PlaybackSession.shared.start(itemID: item.id, at: 0)
        nextSource = source
        launch(item: item, mode: mode, token: token, cardTicket: cardTicket,
               navigation: navigation, present: present)
        return
      }
      // The stream starts loading now, at the saved place, behind the card's spinner;
      // the question only picks the second while it loads, and the player comes up
      // ready once answered — not a second wait after it (Sasha, 2026-12-10).
      let prefersStart = WatchProgress(position: watched.place, duration: watched.runtime).isFinished
      // Loads from where the default answer opens, so the default costs no second wait.
      PlaybackSession.shared.start(itemID: item.id, at: prefersStart ? 0 : watched.place)
      nextSource = source
      launch(item: item, mode: mode, token: token, cardTicket: cardTicket,
             navigation: navigation, present: present)
      guard let pending = self.pending, pending.itemID == item.id else { return }
      awaitingAnswer = pending.id
      let manager = pending.manager
      Task { @MainActor [weak self, weak navigation] in
        // Left in the closing credits (the skip times know them, nothing after them):
        // watched to the end, nothing to ask (Sasha, 2026-12-10).
        let inClosingCredits = await Self.isInClosingCredits(watched.place, of: item,
                                                             runtime: watched.runtime)
        guard let self, self.awaitingAnswer == pending.id else { return }
        if inClosingCredits {
          Logger.app.notice("play launch: item \(item.id) left in the closing credits at \(Int(watched.place))s; starting over")
          if !prefersStart { manager.start(at: 0, jump: true) }
          self.awaitingAnswer = nil
          return
        }
        self.resumeQuestion = ResumeQuestion(
          title: item.resumeQuestionTitle,
          position: watched.place,
          prefersStart: prefersStart,
          navigation: navigation.map(ObjectIdentifier.init),
          answer: { [weak self] fromStart in
            guard let self, self.awaitingAnswer == pending.id else { return }
            self.resumeQuestion = nil
            if fromStart != prefersStart {
              manager.start(at: fromStart ? 0 : watched.place, jump: true)
            }
            self.awaitingAnswer = nil
          })
      }
      return
    }
    let clock = ContinuousClock()
    let followsLookup = cardTicket != nil && resolvingTicket == cardTicket
    let deadline = (followsLookup ? resolvingDeadline : nil) ?? clock.now.advanced(by: Self.longestWait)
    if followsLookup {
      resolvingTicket = nil
      resolvingDeadline = nil
      cancelCardLookup = nil
    } else {
      cancel()
    }
    guard mode == .media, PlaybackSession.shared.currentManager == nil else {
      finish()
      present()
      return
    }
    let context = AppContext.shared
    let manager = PlaybackSession.shared.prewarm(
      item: item, mode: mode, token: token,
      downloadedFilesDatabase: context.downloadedFilesDatabase,
      actionsService: context.actionsService)
    let origin = navigation.map(Self.place(of:))
    let started = clock.now
    let watch = Task { @MainActor [weak self, weak navigation] in
      while !Task.isCancelled {
        if let origin, let navigation, Self.place(of: navigation) != origin {
          Logger.app.info("play launch: page left while item \(item.id) was loading; dropped")
          self?.cancel()
          return
        }
        if !Self.appIsActive {
          Logger.app.info("play launch: app left while item \(item.id) was loading; dropped")
          self?.cancel()
          return
        }
        let now = clock.now
        // The credits lookup is optional. Only a question already visible to the
        // viewer can keep the handoff waiting after the loading budget.
        if now >= deadline, self?.resumeQuestion == nil { self?.awaitingAnswer = nil }
        let answered = self?.awaitingAnswer == nil || self?.awaitingAnswer != self?.pending?.id
        if answered, manager.playbackState != .preparing || now >= deadline {
          Logger.app.info("play launch: item \(item.id) \(String(describing: manager.playbackState), privacy: .public) after \(String(describing: started.duration(to: now)))")
          self?.finish()
          present()
          return
        }
        let nextCheck = now.advanced(by: .milliseconds(150))
        try? await clock.sleep(until: now < deadline ? min(nextCheck, deadline) : nextCheck)
      }
    }
    pending = Pending(itemID: item.id, manager: manager, watch: watch)
    pendingItemID = item.id
    pendingSource = source
    Logger.app.notice("play launch: item \(item.id) preparing source=\(String(source?.uuidString.prefix(8) ?? "none"), privacy: .public) card=\(self.pendingCardID ?? 0)")
  }

  /// Where a watched video was left, when it was left anywhere: the furthest of this
  /// device's play head and kino.pub's. Nil — nothing to ask — when it is not watched, or
  /// watched with no place at all (marked by hand): that one simply starts over.
  static func watchedPlace(of item: any PlayableItem)
    -> (place: TimeInterval, runtime: TimeInterval, atEnd: Bool)? {
    let meta = item.metadata
    let local = AppContext.shared.localProgressStore
      .savedWatch(forId: meta.id, season: meta.season, episode: meta.video)
    let server: (watched: Bool, time: Int)?
    if let episode = item as? Episode {
      server = (episode.isWatched, episode.watching.time)
    } else if let video = (item as? MediaItem)?.primaryVideo {
      server = (video.isWatched, video.watching.time)
    } else {
      return nil
    }
    let watched = (server?.watched ?? false) || (local?.isFinished ?? false)
    guard watched else { return nil }
    let place = max(Double(server?.time ?? 0), local?.position ?? 0)
    guard place >= WatchProgress.startedSeconds else { return nil }
    // kino.pub keeps a watched one's time at its very end (42:38 of 42:43): that is no
    // place to go back to. The credits still are (Sasha, 2026-12-10).
    let duration = Double((item as? Episode)?.duration
      ?? (item as? MediaItem)?.primaryVideo?.duration ?? 0)
    let runtime = duration > 0 ? duration : (local?.duration ?? 0)
    let atEnd = runtime > 0 && place >= runtime - Self.endSlack
    return (place, runtime, atEnd)
  }

  /// Whether `place` is in closing credits that run to the end — the skip times' credits
  /// (±10 s), with no scene after them. Asked only for a place in the last third; the
  /// sources are the player's own, cached once the episode has played, and a slow answer
  /// (over 1.5 s) asks the question rather than hold the press.
  static func isInClosingCredits(_ place: TimeInterval, of item: any PlayableItem,
                                 runtime: TimeInterval) async -> Bool {
    guard runtime > 0, place >= runtime * 0.66 else { return false }
    // Whichever comes first: the answer, or 1.5 s.
    let start: Double? = await withCheckedContinuation { continuation in
      let once = ResumeOnce(continuation)
      let lookup = Task { @MainActor in
        once.resume(await PlaybackSkip.closingCreditsStart(of: item, durationSeconds: runtime))
      }
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(1500))
        if once.resume(nil) { lookup.cancel() }
      }
    }
    guard let start else { return false }
    return place >= start - Self.endSlack
  }

  /// How close to the end a saved place counts as the end itself.
  private static let endSlack: TimeInterval = 10

  /// A card's press that must first learn what it plays: its spinner shows from now. Pass
  /// the ticket back to `isCurrent` before pushing — a newer press or a cancel ends it.
  func beginResolving(cardID: Int, inHero: Bool,
                      cancelLookup: @escaping () -> Void) -> (UUID, ContinuousClock.Instant)? {
    guard (inHero ? pendingHeroID : pendingCardID) != cardID else { return nil }
    cancel()
    let ticket = UUID()
    let deadline = ContinuousClock.now.advanced(by: Self.longestWait)
    resolvingTicket = ticket
    resolvingDeadline = deadline
    cancelCardLookup = cancelLookup
    if inHero { pendingHeroID = cardID } else { pendingCardID = cardID }
    return (ticket, deadline)
  }

  func isCurrent(_ ticket: UUID) -> Bool { resolvingTicket == ticket }

  /// The card's lookup failed: its spinner goes.
  func endResolving(_ ticket: UUID, keepsLookup: Bool = false) {
    guard isCurrent(ticket) else { return }
    if keepsLookup { cancelCardLookup = nil }
    cancel()
  }

  /// Drops the stream waiting behind a card, if any: its loading stops, nothing appears.
  func cancel() {
    resumeQuestion = nil
    awaitingAnswer = nil
    resolvingTicket = nil
    resolvingDeadline = nil
    cancelCardLookup?()
    cancelCardLookup = nil
    pendingCardID = nil
    pendingHeroID = nil
    guard let pending else { return }
    self.pending = nil
    pendingItemID = nil
    pendingSource = nil
    pending.watch.cancel()
    PlaybackSession.shared.discardPrewarm(pending.manager)
  }

  /// The wait is over and the screen is about to take the stream: only the spinner goes.
  private func finish() {
    pending = nil
    pendingItemID = nil
    pendingSource = nil
    pendingCardID = nil
    pendingHeroID = nil
    resolvingTicket = nil
  }

  /// Where the viewer is: the section and how deep its stack goes. A press is for this
  /// place; any move away from it — Back, another page, another section — ends the wait.
  static func place(of navigation: NavigationState) -> [AnyHashable] {
    let tab = navigation.selectedTab
    return [AnyHashable(tab), AnyHashable(navigation.path(for: tab).wrappedValue.count)]
  }

#if canImport(UIKit)
  static var appIsActive: Bool { UIApplication.shared.applicationState != .background }
#else
  static var appIsActive: Bool { true }
#endif
}

/// Watches the launcher for one catalogue card's Play slot (`MediaCardLaunchMark`): only
/// this small view redraws on a press, and the card's Play circle turns into the spinner.
struct MediaCardLaunchSpinner: View {
  @ObservedObject private var launcher = PlaybackLauncher.shared
  let cardID: Int
  let chrome: (Bool) -> AnyView

  var body: some View {
    chrome(launcher.pendingCardID == cardID)
      .animation(.easeInOut(duration: 0.2), value: launcher.pendingCardID == cardID)
  }

  @MainActor static func install() {
    MediaCardLaunchMark.watch = { cardID, chrome in
      AnyView(MediaCardLaunchSpinner(cardID: cardID, chrome: chrome))
    }
  }
}

/// The «Продолжить с … / Смотреть сначала» question of `PlaybackLauncher`, on the window
/// whose press asked it. Dismissing it drops the stream that was loading behind it.
struct ResumeQuestionDialog: ViewModifier {
  @ObservedObject private var launcher = PlaybackLauncher.shared
  @Environment(NavigationState.self) private var navigation

  private var question: PlaybackLauncher.ResumeQuestion? {
    guard let question = launcher.resumeQuestion,
          question.navigation == nil || question.navigation == ObjectIdentifier(navigation) else { return nil }
    return question
  }

  func body(content: Content) -> some View {
    content.confirmationDialog(
      question?.title ?? "",
      isPresented: Binding(
        get: { question != nil },
        set: { shown in if !shown, question != nil { launcher.cancel() } }),
      titleVisibility: .visible,
      presenting: question
    ) { question in
      if question.prefersStart {
        Button("MediaAction_PlayFromBeginning") { question.answer(true) }
          .resumeDefaultAction()
        Button("MediaAction_ResumeAt \(Self.clock(question.position))") { question.answer(false) }
      } else {
        Button("MediaAction_ResumeAt \(Self.clock(question.position))") { question.answer(false) }
          .resumeDefaultAction()
        Button("MediaAction_PlayFromBeginning") { question.answer(true) }
      }
      Button("Cancel", role: .cancel) { launcher.cancel() }
    }
  }

  static func clock(_ seconds: TimeInterval) -> String {
    Swift.Duration.seconds(Int(seconds))
      .formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
  }
}

extension View {
  func resumeQuestionDialog() -> some View { modifier(ResumeQuestionDialog()) }
}

private extension PlayableItem {
  /// The question's heading: the episode as the player names it, or the film.
  var resumeQuestionTitle: String {
    if let episode = self as? Episode {
      return EpisodeText(season: episode.seasonNumber, number: episode.number,
                         name: episode.displayName).titled(.long)
    }
    return (self as? MediaItem)?.localizedTitle ?? ""
  }
}

/// Resumes a continuation once, whoever gets there first (`isInClosingCredits`' race).
@MainActor
private final class ResumeOnce<Value: Sendable> {
  private var continuation: CheckedContinuation<Value, Never>?
  init(_ continuation: CheckedContinuation<Value, Never>) { self.continuation = continuation }
  @discardableResult
  func resume(_ value: Value) -> Bool {
    guard let continuation else { return false }
    self.continuation = nil
    continuation.resume(returning: value)
    return true
  }
}

private extension View {
  /// Return picks it (Mac, iPad keyboard); tvOS has no keyboard shortcuts, the first
  /// button takes focus there.
  @ViewBuilder func resumeDefaultAction() -> some View {
#if os(tvOS)
    self
#else
    keyboardShortcut(.defaultAction)
#endif
  }
}
