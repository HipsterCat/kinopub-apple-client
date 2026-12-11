import Foundation
import SwiftUI
import Combine
import KinoPubBackend
import PiraticKit
import PiraticMedia
import PiraticMetadata
import PiraticUI
import AVFoundation
import PiraticLogging
import OSLog
#if os(tvOS)
import AVKit
import UIKit
#endif

enum WatchMode: Hashable {
  case media
  case trailer
  /// A TV channel's live stream. Like a trailer it teaches and reports nothing — no resume
  /// point, no watching history, no remembered tracks — and it has no episodes, no Up Next
  /// and no end to play on from: every `watchMode == .media` gate keeps it out.
  case live
}

/// What the player screen shows besides video: a spinner (with a way out) while the
/// stream is prepared, nothing once it's ready, the reason when it failed. The player
/// must never sit on a silent black screen.
enum PlaybackState: Equatable {
  case preparing
  case ready
  case failed(String)
}

@MainActor
class PlayerManager: ObservableObject {

  @Published var isPlaying: Bool = false
  @Published var watchMark: WatchData?
  @Published var activeCue: SubtitleCue?
  @Published var activeSecondaryCue: SubtitleCue?
  @Published var lastCue: SubtitleCue?
  @Published var subtitlesEnabled: Bool = false
  @Published var currentPlaybackTime: TimeInterval = 0
  @Published private(set) var playbackState: PlaybackState = .preparing
  /// The downloaded copy that would not open, while `playbackState` is the failure it
  /// caused. A download made under another Кинопаб account, or one AVFoundation can no
  /// longer read, fails with «У Вас нет разрешения…» and nothing the viewer can act on
  /// (Sasha, 2026-12-06): the failure alert offers to stream the title instead
  /// (`playOnlineAfterDownloadFailure`) or to delete the copy (`deleteFailedDownload`).
  @Published private(set) var failedDownloadURL: URL?
  /// Live: what the channel has on air now, from the guide (`EPGService`) — the Mac
  /// window's title and the info panel's (Sasha, 2026-12-02: no channel, no programme).
  @Published private(set) var liveProgram: EPGProgram?
  /// Live: what follows `liveProgram` in the guide — the Mac's own live controls show it
  /// at the end of the bar.
  @Published private(set) var liveNextProgram: EPGProgram?
  /// Live: the channel's whole schedule as the guide has it — the Mac's «Телепрограмма».
  @Published private(set) var liveSchedule: [EPGProgram] = []
  private var liveGuideTask: Task<Void, Never>?
  /// True while the system is showing this stream in Picture in Picture. Leaving the
  /// player screen ends playback — except this: a PiP window is the viewer deliberately
  /// keeping the film on screen, and killing it would be the same bug from the other side.
  @Published private(set) var isPictureInPictureActive = false

  /// **What this is going to play**, as the surfaces before the player already described
  /// it. Handed in rather than derived here, then refreshed once the asset publishes its
  /// real renditions — at which point it stops being provisional.
  @Published private(set) var plan: PlaybackPlan

  /// Every subtitle track this item offers, and the two that are showing.
  @Published private(set) var subtitleTracks: [SubtitleTrack] = []
  @Published private(set) var primaryTrack: SubtitleTrack?
  @Published private(set) var secondaryTrack: SubtitleTrack?

  let player = AVPlayer()
  private var playerTimeObserver: PlayerTimeObserver?
  /// Playback position of the time observer's previous fire, to tell a regular tick from a
  /// fire for a seek (see the observer in `init`).
  private var lastTickTime: TimeInterval?
  private var cueObserverToken: Any?
  /// Watch time and time saved for the profile's stats (`WatchStats.swift`). Readable from
  /// `PlaybackSkip.swift`, which tells it about skips.
  var watchMeter = WatchTimeMeter()
  private var watchMeterToken: Any?
  private(set) var playItem: any PlayableItem
  private(set) var watchMode: WatchMode
  // Readable from PlayerManager extensions in other files (e.g. PlaybackSkip).
  private(set) var downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>
  private var rateObservation: NSKeyValueObservation?
  /// The app going to the background (UIKit) / quitting (AppKit): the position is marked then.
  private var leavingObserver: NSObjectProtocol?
  /// A YouTube stream that failed is resolved afresh once (`reResolveYouTubeOnce`).
  private var didReResolveYouTube = false
  /// Set once this item's links were fetched afresh after the CDN refused them.
  private var didRefreshLinks = false
  /// Links from kino.pub's other server were tried for this item (`tryOtherServerOnce`).
  private var didTryOtherServer = false
  private var actionsService: UserActionsService
  /// Only for resolving missing stream links — see `resolveStreamLinksIfNeeded`.
  let contentService: VideoContentService
  /// Skip times of the stream playing (`PlaybackSkip.swift`), the clock that watches
  /// them, and the skip on offer now: AVKit's button on tvOS, ours on iOS and the Mac.
  var skipSegments: SkipSegments?
  var skipDurationSeconds: Double = 0
  var skipSegmentsTask: Task<Void, Never>?
  var skipObserverToken: Any?
  @Published var skipOffer: PlaybackSkip.Offer?
  /// A concert's songs in the video playing, for our Chapters button on iPhone and iPad,
  /// where AVKit shows none (`PlayerChaptersButton`). Empty for anything else.
  @Published private(set) var playerChapters: [HLSChapters.Chapter] = []
  /// The skip just taken, until the clock has passed it.
  var skippedOffer: PlaybackSkip.Offer?
  /// Share of the countdown left before the skip takes itself, 1 → 0 (`PlaybackSkip.countdown`).
  @Published var skipCountdownLeft: Double = 1
  /// The stream time the offer on screen appeared at: the countdown runs on playback, so a
  /// pause holds it. tvOS. iOS and the Mac count `skipCountdownElapsed` instead.
  var skipOfferShownAt: Double?
  /// Playback time already counted toward an automatic skip. Hidden chrome and an open
  /// menu do not add to it — the skip must not fire while the chip is off screen.
  var skipCountdownElapsed: Double = 0
  var skipCountdownAnchor: Double?
  /// Paused while Skip would not be on screen (chrome / transport menus). iOS and
  /// macOS set this from `PlayerChromeMonitor`; tvOS from the transport-bar
  /// delegate plus a menu poll (`refreshTVSkipGate`).
  var skipCountdownSuspended = false
  /// The viewer chose to keep watching this segment (the X, or «Смотреть титры»).
  var dismissedOffer: PlaybackSkip.Offer?
  /// Kinds already skipped in this stream: going back into one shows the button again,
  /// but it does not take itself a second time.
  var skippedKinds: Set<SkipSegments.Kind> = []
#if os(tvOS)
  /// AVKit's button, kept so its ring can be redrawn in place.
  var skipAction: UIAction?
  /// AVKit only presents Skip while the transport bar is down. Starts `true` so
  /// auto-Skip cannot fire before the first visibility callback.
  var transportBarVisible = true
  /// Speed / Subtitles / Audio / similar menus over the player.
  var transportMenuActive = false
#endif
  /// What the info panel is enriched from, beyond kino.pub — see `PlaybackMediaContext`.
  private let metadataService: MetadataService
  private var cues: [SubtitleCue] = []
  private var secondaryCues: [SubtitleCue] = []
  private var cueLoadTasks: [Task<Void, Never>] = []
  private var didPreparePlayback = false
  /// Playback position of the last successful `/v1/watching/marktime` tick.
  private var lastServerMarkPosition: TimeInterval = 0
  /// This stream has been reported finished (`markFinished`). No position after that may
  /// overwrite it: a Skip that finishes the title leaves the playhead at the credits, and
  /// the closing mark from `finalizeCurrentPlayback` would put the episode back to ~80 %
  /// locally and on kino.pub, which derives watched from the last marktime.
  private var reportedFinished = false
  /// An external video's provider (soap4.me) was told the episode is seen; once is enough.
  private var reportedExternalWatched = false
  /// Server marktime cadence — local resume stays on the observer's 10s period.
  private static let serverMarkInterval: TimeInterval = 30
  /// Held strongly: `AVAssetResourceLoader` only keeps a weak reference to its delegate.
  private var masterLoader: HLSMasterResourceLoader?
  /// Set once a stream failed through the master rewrite; this session plays the plain
  /// URL from then on (`fallBackWithoutMasterRewrite`).
  private var bypassesMasterRewrite = false
  /// When a stream that was already playing last died and was reloaded without asking
  /// (`recoverAfterMidStreamFailure`). One reload per window, so a stream that keeps dying
  /// ends in the alert instead of a reload loop.
  private var lastSilentRecovery: Date?
  private static let silentRecoveryWindow: TimeInterval = 120
  /// Where the stream stood when it died, for the reload to open at. More exact than the
  /// local store's ten-second tick, and there for modes the store does not cover.
  private var recoveryResumeTime: TimeInterval?
  private var statusObservation: NSKeyValueObservation?
  private var seekObservation: NSKeyValueObservation?
  private var playbackFailureObserver: NSObjectProtocol?
  private var endOfPlaybackObserver: NSObjectProtocol?
  /// Set once the resume point has been asked for, so a re-entering view cannot ask twice.
  private var didFetchWatchMark = false
  /// Bumped whenever the viewer moves the playhead themselves (a chapter, a setlist song):
  /// a resume point that arrives after that must not drag playback back.
  private var viewerSeekGeneration = 0
  /// «Начать сначала» from Play's long press: no resume point, local or the server's, for
  /// the first run (`PlaybackSession.startFromBeginning`).
  var startsFromBeginning = false
  /// A setlist song's start (`PlaybackSession.start(itemID:at:)`): the stream opens here, and
  /// no resume point, local or the server's, moves it.
  private var startsAt: TimeInterval?
  /// Arms when a stream starts preparing. AVFoundation reports a stalled master or
  /// variant fetch as *nothing* — no failure, no log line — so without a timeout a hung
  /// load is an infinite spinner with no way out and no answer for the viewer.
  private var prepareWatchdog: Task<Void, Never>?
  /// Longer than the master loader's own request timeout, so a real failure lands first.
  /// The last link in `sourceChain` gets this long.
  private static let prepareTimeout: TimeInterval = 25
  /// How long a link with a backup behind it may take to become ready before the next one
  /// is tried — filmax's `START_TIMEOUT_MS`. A blocked host answers nothing, and the system
  /// works through its addresses with a long connect timeout each, so its error comes late;
  /// a working CDN is ready well within this.
  private static let backupStartTimeout: TimeInterval = 8
  /// The progressive MP4 fallback is slower to open than any HLS link: AVFoundation reads
  /// its header in ~1 MB range requests and the CDN answers each with a fresh 302. Measured
  /// on Sasha's Mac, 2026-11-29: 11–13 s to `readyToPlay` for 480p–1080p, every dub inside.
  /// With 8 s it never won and the viewer landed on `hls`, which has one dub.
  private static let progressiveStartTimeout: TimeInterval = 20
  /// Set while the stream is prepared before any player screen shows it — the card's
  /// spinner (`PlaybackLauncher`). Ready then means ready and positioned, not playing:
  /// `releaseHold` starts it once the screen is up.
  private(set) var holdsAtReady = false
  /// When this item's prepare began, for the `play timing` log lines: how long the start
  /// took, link by link, written at notice level so a device's log keeps it.
  private var prepareStartedAt: Date?
  private var firstPlayObservation: NSKeyValueObservation?
  /// The resume point handed to the item before it loaded, so the ready-time seek can see
  /// it is already there.
  private var preSeekedResumeTime: TimeInterval?
  /// The `AVPlayerItem` made for `playItem`, and that item's id: a watch mark is written
  /// only while the two still belong together (`saveWatchMark`).
  private weak var preparedItem: AVPlayerItem?
  private var preparedItemPlayID: Int?
  private var prepareElapsed: String {
    prepareStartedAt.map { String(format: "%.2f", Date().timeIntervalSince($0)) } ?? "-"
  }

  /// Prepared ahead of its screen: ready stops short of playing until `releaseHold`.
  func holdAtReady() { holdsAtReady = true }

  /// The player screen has taken this stream: play if it is ready, or as soon as it is.
  func releaseHold() {
    guard holdsAtReady else { return }
    holdsAtReady = false
    if playbackState == .ready { player.play() }
  }

  /// Every link this item can be played from, in order (`BestVideoQualityFinder.deliveryChain`):
  /// built once per item on prepare and kept across reloads, so a reload replays the link
  /// that was playing. `nil` until the first prepare, and again after `retarget` / Try Again.
  private var sourceChain: [URL]?
  /// Which link of `sourceChain` is playing or being prepared.
  private var sourceIndex = 0
  /// «Смотреть онлайн» after a download failed: this playback takes the stream links and
  /// passes the copy on disk by. Cleared when the manager is retargeted to another item.
  private var skipsDownloads = false
  /// Resume point waiting for the item to become `readyToPlay` (fetch often races prepare).
  private var pendingResumeTime: TimeInterval?
  /// What this title is, for track selection: anime, and its original language. Derived
  /// outside the player — the item payload knows its genres and countries, an `Episode`
  /// does not. See `PlaybackSession.trackProfile(for:)`.
  private var trackProfile: TitleTrackProfile
  /// What every scope has learned about dubs and subtitles. Read on open, written on a
  /// pick and once a play counts.
  private let trackPreferences: TrackPreferenceStore
  /// Who answers "what will this play" — the same object a card or a Play button asks, so
  /// the two cannot disagree. Injectable so the wiring can be tested without the app's
  /// shared context behind it.
  private let preflight: PlaybackPreflight
  /// One play is worth one unit of weight, so a session records at most one audio
  /// signature: the explicit pick if there is one, otherwise what it opened with, once
  /// the episode has been watched far enough to count.
  private var recordedAudioSignature: AudioTrackSignature?
  /// Set once this session's subtitle choice has been written down.
  private var recordedSubtitleSignature: SubtitleChoiceSignature?
  /// What this playback asked the system player for, and the viewer's picks since — the
  /// line a pick of their own is told apart by (`noteViewerPicks`, `PickWatch`).
  private var audioPicks = PickWatch<AudioTrackSignature>()
  private var subtitlePicks = PickWatch<SubtitleChoiceSignature>()
  /// `AVPlayerItemMediaSelectionDidChange` for the item playing: a pick in the system
  /// Audio / Subtitles menu is written down the moment it is made, not on the next tick —
  /// switching episodes seconds after a pick used to lose it.
  private var mediaSelectionObserver: NSObjectProtocol?
  private static let loaderQueue = DispatchQueue(label: "com.soda.kinopub.hls-master-loader")

  /// Fires once the asset has published its audio renditions, which is when a sensible
  /// default track can be chosen.
  private var audioReadyObservation: NSKeyValueObservation?
  /// The `.audible` group and its options, cached once the item is ready so the menu and
  /// the checkmarks don't have to re-read the asset on every rebuild.
  private var audibleGroup: AVMediaSelectionGroup?
  /// Set once we've auto-picked a default, so a later readiness callback can't stomp a
  /// manual choice the user made in the meantime.
  private var didChooseDefaultAudio = false
  /// The `.legible` group, kept for the same reason as the audible one: it is where the
  /// resolver's subtitle decision is applied, and where a pick made in the system player's
  /// own menu is read back from.
  private var legibleGroup: AVMediaSelectionGroup?
  /// Bumped when a playback is torn down. `retarget` keeps the old item attached until the
  /// new one is ready (no black flash), so `player.currentItem === item` alone cannot tell
  /// a track-selection task of the old playback from one of the new; this can.
  private var selectionGeneration = 0
  /// The renditions the subtitles are chosen among: the group's, or only those on disk
  /// when the stream is a download (`playableOptions`).
  private var legibleOptions: [AVMediaSelectionOption] = []
#if os(iOS) || os(visionOS) || os(tvOS)
  /// What the info panel currently shows and the picture already fetched for it, kept
  /// apart so a late enrichment re-stamp doesn't drop the artwork and vice versa.
  private var externalMetadataContext: MediaContext?
  private var externalMetadataArtwork: AVMetadataItem?
  /// The candidate the artwork above was asked for, so a re-stamp only downloads again
  /// when it now has a better one.
  private var externalMetadataArtworkURL: URL?
  private var metadataEnrichmentTask: Task<Void, Never>?
#endif
#if os(tvOS)
  /// The system player screen we drive on tvOS. Held weakly: AVKit owns it, we only
  /// reach in to hang metadata and the transport-bar menus off it.
  private(set) weak var playerViewController: AVPlayerViewController?
  /// The episode the system Up Next panel offers, resolved when the stream was
  /// prepared. The player controller's delegate reads it when the panel is accepted —
  /// the proposal object itself is AVKit's and carries none of our model.
  private(set) var pendingNextEpisode: Episode?
  /// What the Info tab's buttons do. The screen hosting this manager's controller owns
  /// both answers — swapping the stream in place, leaving for a page — so it installs
  /// them; the manager only decides which buttons exist (`rebuildInfoViewActions`).
  var onPlay: ((any PlayableItem) -> Void)?
  var onGoToTitle: ((_ itemID: Int) -> Void)?
  /// The system's own Info buttons (*From Beginning*), read by the screen before anything
  /// set the list — the getter answers empty once it has been set (tvOS 27.2).
  var systemInfoActions: [UIAction] = []
  /// What the Up Next tab was last built from — ids, names, stills — so a rebuild with the
  /// same facts does not replace a tab the viewer may be standing in, and one with better
  /// facts (TMDB's name for «Эпизод 3») does.
  private var upNextSignature: [String] = []
  /// The Season tab's seasons/ids, so an Up Next enrichment does not rebuild it under
  /// the remote.
  private var episodesSignature: [String] = []
  /// Held so a rebuild of one tab can keep the other instance (`customInfoViewControllers`
  /// is replaced as a whole array).
  private var episodesTab: UIViewController?
  private var upNextTab: UIViewController?
  /// One details fetch when the snapshot has no seasons (Continue Watching already
  /// caches them; the detail page does too).
  private var episodesFetchStarted = false
  /// The item's facts have reached `externalMetadata` (or there were none to give): until
  /// then the custom tabs wait, so AVKit builds the strip once, with Info in it.
  private var hasStampedInfo = false
  /// TMDB's episodes of the season playing, once asked (`loadEpisodesSchedule`).
  private var episodesSchedule: [EpisodeSchedule]?
  private var episodesScheduleAsked = false
  /// The model's facts per upcoming episode once the enrichment sources answered.
  private var upNextEnriched: [Int: MediaContext] = [:]
  private var upNextAsked: Set<Int> = []
  /// The live player's tabs (`rebuildLiveTabs`) — Schedule and Channels — and what each
  /// was last built from, so a rebuild with the same facts keeps the tab under the remote.
  private var scheduleTab: UIViewController?
  private var channelsTab: UIViewController?
  private var scheduleSignature: [String] = []
  private var channelsSignature: [String] = []
  /// Every channel's guide, for both live tabs: asked once per player, kept across
  /// channel switches (it is keyed by channel).
  private var liveTabsGuide: [Int: [EPGProgram]] = [:]
  /// Channels whose guide the live tabs already asked for: a switch to another source's
  /// channel asks again for that source's set.
  private var liveTabsGuideAsked = Set<Int>()
#endif
  /// After the stream reaches the end: dismiss, or play the next episode in place.
  var onPlaybackEnded: ((PlaybackEndAction) -> Void)?

  /// Every link this item can play from right now, best first: one for a download, a
  /// trailer or a channel, the delivery fallbacks for a stream (`deliveryChain`). Empty
  /// when there is none — `URL(string: "")` is nil, and an item without a trailer link
  /// used to crash the app on open.
  @MainActor
  private var playbackSources: [URL] {
    switch watchMode {
    case .media:
      if !skipsDownloads, let download = downloadedSource { return [download] }
      let chain = BestVideoQualityFinder.demoting(
        BestVideoQualityFinder.deliveryChain(for: playItem.files),
        hosts: StreamHostHealth.recentlyFailed())
#if DEBUG
      // `-PIRATICBlackholeStreamHost <host>` sends that host's links to an address that
      // never answers — an SNI-blocked host as the player sees it — so the switch to the
      // next link can be watched without a blocking ISP.
      if let blocked = UserDefaults.standard.string(forKey: "PIRATICBlackholeStreamHost") {
        return chain.map { url in
          guard url.host?.hasSuffix(blocked) == true,
                var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
          parts.host = "10.255.255.1"
          return parts.url ?? url
        }
      }
#endif
      return chain
    case .trailer:
      return playItem.trailerURL.map { [$0] } ?? []
    case .live:
      return playItem.files.first.flatMap { URL(string: $0.url.hls) }.map { [$0] } ?? []
    }
  }

  /// The copy of this item on disk, HLS package or MP4, when there is one.
  @MainActor
  private var downloadedSource: URL? {
    // DownloadMeta.id is the series/content id; Episode.id is the episode id while
    // metadata.id is the series. Match either so a downloaded item opened from detail
    // plays locally instead of streaming.
    let contentIds: Set<Int> = [playItem.id, playItem.metadata.id]
    for contentId in contentIds {
      if let hls = AppContext.shared.hlsDownloadsStore.asset(
        forId: contentId,
        video: playItem.metadata.video,
        season: playItem.metadata.season
      ) {
        return hls.localFileURL
      }
    }
    // A film opened offline: its page is painted from the listing (the details call
    // failed), which has no videos, so `video` is nil while the download says 1.
    // That lookup found nothing and the player said "no playable link" in airplane
    // mode (Sasha, 2026-11-16). A film has one download per title: take it.
    if playItem.metadata.season == nil {
      for contentId in contentIds {
        if let hls = AppContext.shared.hlsDownloadsStore.filmAsset(forId: contentId,
                                                                   video: playItem.metadata.video) {
          return hls.localFileURL
        }
      }
    }
    let downloadedFiles = downloadedFilesDatabase.readData() ?? []
    let sameItem = downloadedFiles.filter { contentIds.contains($0.metadata.id) }
    let playURLs = Set(playItem.files.map(\.url.http))
    let chosen = sameItem.first(where: { playURLs.contains($0.originalURL.absoluteString) })
      ?? sameItem.first
    if let chosen, FileManager.default.fileExists(atPath: chosen.localFileURL.path) {
      return chosen.localFileURL
    }
    return nil
  }

  /// The link being played or prepared, from the chain built on the first prepare.
  @MainActor
  private var fileURL: URL? {
    guard let sourceChain, sourceChain.indices.contains(sourceIndex) else { return nil }
    return sourceChain[sourceIndex]
  }

  /// The scopes this playback teaches and reads. A trailer teaches nothing; the rest is
  /// `PlaybackPreflight`'s to decide, so a card and the player read the same history.
  private var trackScopes: [TrackMemoryScope] {
    guard watchMode == .media else { return [] }
    return preflight.scopes(for: playItem, profile: trackProfile)
  }

  @MainActor
  init(playItem: any PlayableItem,
       watchMode: WatchMode,
       downloadedFilesDatabase: DownloadedFilesDatabase<DownloadMeta>,
       actionsService: UserActionsService,
       contentService: VideoContentService = AppContext.shared.contentService,
       metadataService: MetadataService = AppContext.shared.metadataService,
       trackProfile: TitleTrackProfile = TitleTrackProfile(),
       trackPreferences: TrackPreferenceStore = .shared,
       preflight: PlaybackPreflight = .shared,
       plan: PlaybackPlan? = nil) {
    self.plan = plan ?? .unknown(itemID: playItem.id)
    self.playItem = playItem
    self.watchMode = watchMode
    self.actionsService = actionsService
    self.downloadedFilesDatabase = downloadedFilesDatabase
    self.contentService = contentService
    self.metadataService = metadataService
    self.trackProfile = trackProfile
    self.trackPreferences = trackPreferences
    self.preflight = preflight
#if DEBUG
    // `-PIRATICMuted YES`: a probe run (screenshots, `-PIRATICPlayEpisode`) makes no sound
    // on a Mac someone is using.
    if UserDefaults.standard.bool(forKey: "PIRATICMuted") { player.isMuted = true }
#endif
    // KVO handlers here are `@Sendable`: a change may be reported from any thread, so they
    // touch nothing of the main actor's and go to the main queue, in order.
    rateObservation = player.observe(\.rate, options: [.new]) { @Sendable [weak self] player, _ in
      DispatchQueue.main.async {
        guard let self else { return }
        let wasPlaying = self.isPlaying
        self.isPlaying = player.rate > 0
        // A pause marks the position now rather than at the next 30 s tick: a viewer who
        // pauses and switches device finds the same spot there.
        if wasPlaying, !self.isPlaying { self.markWatchPositionNow() }
      }
    }
#if canImport(UIKit)
    let leaving = UIApplication.didEnterBackgroundNotification
#elseif canImport(AppKit)
    let leaving = NSApplication.willTerminateNotification
#endif
    leavingObserver = NotificationCenter.default.addObserver(forName: leaving, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.markWatchPositionNow() }
    }

    // Local resume every ~10s; server marktime every ~30s (see `saveWatchMark`).
    playerTimeObserver = PlayerTimeObserver(player: player, period: 10.0, timeUpdateHandler: { [weak self] time in
      guard let self else { return }
      self.saveWatchMark(time: time)
      self.recordWatchStats()
      // AVFoundation also fires this observer on every time jump — the resume seek right
      // after the player opens, a scrub — and reading `currentMediaSelection` then waits
      // (dispatch_sync) on the item's queue while it is still busy: a 0.5 s main-thread
      // hang on iPhone (hang report 2026-12-02). The selection is read only on a regular
      // tick: about one period of playback since the previous fire.
      let previous = self.lastTickTime
      self.lastTickTime = time
      guard let previous, abs(time - previous - 10.0) < 2.0 else { return }
      // The pick first, so a pick the selection-change notification missed is recorded as
      // one and not as a play. Subtitles have no plays to count — they are the mode plus
      // the latest pick (docs/product/playback-tracks.md). Ten seconds into a playing
      // stream the selection has settled whatever the system reported on the way there.
      self.noteViewerPicks(settling: true)
      self.persistAudioSelectionIfNeeded(at: time)
    })

    addCueTimeObserver()
    addWatchMeterObserver()
    configureSubtitles()
    followLiveGuide()
  }

  /// Loads the playable URL into `player`. Safe to call more than once; only the first
  /// run does work. Playback starts itself once the item is ready **and the resume point
  /// has been applied** — the local store knows it synchronously, so the first frame is
  /// the position the viewer left off at, not 0:00 with a visible jump a beat later.
  /// The audio-name rewrite happens inside the resource loader while the master is being
  /// fetched, never as a step before it.
  @MainActor
  func preparePlayback() async {
    guard !didPreparePlayback else { return }
    didPreparePlayback = true
    prepareStartedAt = Date()

    // Armed before the links are asked for: a hung `media-links` call is a spinner too.
    // Re-armed for the link itself once it is known.
    armPrepareWatchdog(hasBackup: false)

#if os(iOS) || os(visionOS) || os(tvOS)
    // Before the first frame: without this the iPhone plays a film through the ringer
    // switch, which means no sound at all and no volume key that can bring it back.
    PlaybackAudioSession.activate()
#endif

    await resolveStreamLinksIfNeeded()
    if sourceChain == nil {
      sourceChain = playbackSources
      sourceIndex = 0
    }

    guard let source = fileURL else {
      Logger.app.error("No playable URL for item \(self.playItem.id) in \(String(describing: self.watchMode)) mode")
      playbackState = .failed("No playable link for this item".localized)
      return
    }

    // The stream we are about to open, by host and kind — a TLS / reset failure from the
    // CDN and "we picked the wrong link" look identical on screen otherwise.
    let chainCount = sourceChain?.count ?? 1
    Logger.app.notice(
      "play mode=\(String(describing: self.watchMode), privacy: .public) item=\(self.playItem.id) files=\(self.playItem.files.count) host=\(source.host ?? "local", privacy: .public) kind=\(source.pathExtension, privacy: .public) link=\(self.sourceIndex + 1)/\(chainCount) after=\(self.prepareElapsed, privacy: .public)s"
    )
    // A copy on disk opens in well under a second. One that is still loading after the
    // short timeout is reaching for the network — a package that is not complete, or
    // whose links belong to another account — and the viewer hears why at once rather
    // than after the full wait.
    armPrepareWatchdog(hasBackup: sourceIndex + 1 < chainCount || source.isFileURL,
                       progressive: !source.isFileURL && source.pathExtension.lowercased() == "mp4")
    if source.isFileURL {
      let offline = AVURLAsset(url: source).assetCache.map { $0.isPlayableOffline ? "yes" : "no" } ?? "-"
      Logger.app.info("play download item=\(self.playItem.id) playableOffline=\(offline, privacy: .public)")
    }
    let asset = playbackAsset(for: source)
#if !os(tvOS)
    // Chapters are read once, by whoever loads the asset first: an item made at once left
    // `availableChapterLocales` empty for good and AVKit's Chapters hidden, though the
    // loader served the JSON (Mac probe, 2026-12-06). Loading them first is the master
    // fetch the item would make anyway, then the item reuses it.
    if let loader = masterLoader, loader.carriesChapters, asset.resourceLoader.delegate === loader {
      let locales = try? await asset.load(.availableChapterLocales)
      // Another play started meanwhile: it owns the player now.
      guard masterLoader === loader else { return }
      Logger.app.info("Setlist chapters: \(locales?.count ?? 0) chapter locales before the item")
    }
#endif
    let item = AVPlayerItem(asset: asset)
    // Cap adaptive HLS to the user's chosen quality. Harmless for local/trailer playback.
    if watchMode == .media, let maxResolution = StreamQuality.current.maxResolution {
      item.preferredMaximumResolution = maxResolution
    }
    // The resume point we already have, before any network: the local store is written
    // every ten seconds of playback and answered synchronously. The server's mark is
    // still fetched on ready and can move the position forward (see `fetchWatchMark`).
    if watchMode == .media, canReportWatching,
       let entry = AppContext.shared.localProgressStore
        .entry(forId: playItem.metadata.id,
               season: playItem.metadata.season,
               episode: playItem.metadata.video) {
      // A watched one starts over: what is left past 85 % is credits, and opening there
      // sent the next episode straight to its own end (Sasha, 2026-11-10).
      pendingResumeTime = entry.finished ? nil : entry.position
    }
    // The provider's own resume point (soap4.me's `start_from`), for a video it keeps.
    if let video = playItem as? ExternalVideo, let resume = video.resumeAt, resume > 5 {
      pendingResumeTime = resume
    }
    if startsFromBeginning {
      pendingResumeTime = nil
    }
    if let startsAt {
      pendingResumeTime = startsAt
    }
    if watchMode != .live, let recovery = recoveryResumeTime {
      pendingResumeTime = recovery
    }
    recoveryResumeTime = nil
    // The resume point goes to the item before it loads: AVFoundation then fetches the
    // segments at that point first, instead of buffering 0:00, getting ready there and
    // only then seeking — which cost another ~2.5 s of segment fetches from Dubai
    // (probe on Sasha's Mac 2026-12-10: 8.5 s → 6.5 s to the first frame at 30:00).
    // Not exact: it lands on the segment's start, a few seconds before the mark.
    if let resume = pendingResumeTime, resume > 0 {
      Self.queueSeekBeforeReady(item, to: resume)
      preSeekedResumeTime = resume
    } else {
      preSeekedResumeTime = nil
    }
    observePlaybackState(of: item)
    observeEndOfPlayback(of: item)
    observeMediaSelection(of: item)
    // Set before the item is handed over: automatic criteria are applied as it loads.
    player.appliesMediaSelectionCriteriaAutomatically = false
    player.replaceCurrentItem(with: item)
    preparedItem = item
    preparedItemPlayID = playItem.id
#if os(tvOS)
    // In sidecar mode the legible group stays unselected — the overlay draws instead.
    if !FeatureFlags.tvOSSidecarSubtitles {
      pinMediaSelection(on: item)
    }
    installNextEpisodeProposal(on: item)
#else
    pinMediaSelection(on: item)
#endif
#if os(iOS) || os(visionOS) || os(tvOS)
    // AVPlayerItem.externalMetadata is absent on macOS (AVPlayerView / the window title
    // bar carry the name there instead) — see the customization-surface table in
    // player-and-media.md.
    configureExternalMetadata()
#endif
    audibleGroup = nil
    didChooseDefaultAudio = false
    configureDefaultAudioWhenReady()
#if os(tvOS)
    rebuildTransportBarMenus()
#endif
  }

  /// An episode that came from a `nolinks=1` details call has no files until now. One
  /// `/v1/items/media-links` call brings them, and the subtitle tracks — configured at
  /// init, when the episode still had none — are rebuilt from what arrived.
  @MainActor
  private func resolveStreamLinksIfNeeded() async {
    // "Nothing to play from" rather than "files are empty": a downloaded episode plays
    // from disk without any links, and must not spend a request to learn that.
    guard watchMode == .media,
          sourceChain == nil,
          playbackSources.isEmpty,
          let episode = playItem as? Episode else { return }
    let filled = await MediaLinksResolver.shared.filled(episode, using: contentService)
    // Retargeted while the links were on their way: these are not what it plays now.
    if (playItem as? Episode)?.id == episode.id { playItem = filled }
    configureSubtitles()
  }

  /// With `FeatureFlags.rewritesStreamTrackMenus` on, media masters route through
  /// `HLSMasterResourceLoader` so the Audio picker gets our dub names. Off — and always
  /// for trailers and downloaded files — the player gets the URL as it is.
  private func playbackAsset(for source: URL) -> AVURLAsset {
    if let video = playItem as? ExternalVideo {
      return externalVideoAsset(video, source: source)
    }
    // External subtitles ride on the same loader: a connected service routes the master
    // through it even with the relabel off.
    let wantsSubtitles = !bypassesMasterRewrite && ExternalSubtitlesAccess.isConfigured
    // A concert's songs as chapters ride on it too (`HLSChapters`; tvOS has its own API).
#if os(tvOS)
    let chapters: HLSChapters? = nil
#else
    let setlist = setlistStreamChapters()
    // iPhone and iPad: AVKit there draws no chapters at all, so our own button lists them
    // (`PlayerChaptersButton`) — from the setlist, whatever stream plays, MP4 too.
    if (setlist?.chapters ?? []) != playerChapters {
      playerChapters = setlist?.chapters ?? []
    }
    let chapters = bypassesMasterRewrite ? nil : setlist
#endif
    guard FeatureFlags.rewritesStreamTrackMenus || wantsSubtitles || chapters != nil,
          !bypassesMasterRewrite,
          watchMode == .media,
          let scheme = source.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          // The progressive `http` fallback is an MP4, not a master to rewrite.
          source.pathExtension.lowercased() != "mp4",
          let masked = HLSMasterResourceLoader.maskedURL(for: source) else {
      return AVURLAsset(url: source)
    }
    let subtitles = wantsSubtitles ? makeExternalSubtitleInjection() : nil
    guard FeatureFlags.rewritesStreamTrackMenus || subtitles != nil || chapters != nil else {
      return AVURLAsset(url: source)
    }
    let loader = HLSMasterResourceLoader(remote: source, tracks: playItem.audioTracks,
                                         relabels: FeatureFlags.rewritesStreamTrackMenus,
                                         subtitles: subtitles,
                                         chapters: chapters)
    masterLoader = loader
    let asset = AVURLAsset(url: masked)
    asset.resourceLoader.setDelegate(loader, queue: Self.loaderQueue)
    return asset
  }

#if !os(tvOS)
  /// A concert's timecoded setlist as the stream's own chapters on iPhone, iPad and the Mac
  /// (`HLSChapters`): the songs of the video playing, each with kino.pub's frame a few
  /// seconds in, past a cut or a fade-in at the song's very start — the same songs and
  /// frames tvOS hands to `navigationMarkerGroups` (`applySetlistChapters`).
  private func setlistStreamChapters() -> HLSChapters? {
    // `titleContext`'s lookup, which is fenced away from the Mac.
    guard watchMode == .media,
          let title = (playItem as? MediaItem)
            ?? AppContext.shared.localProgressStore.snapshot(for: playItem.metadata.id) else { return nil }
    let number = playItem.metadata.video ?? 1
    let songs = SetlistTrack.chapters(of: title, video: number)
    guard !songs.isEmpty else { return nil }
    let thumbnail = title.videos?.first(where: { $0.number == number })?.thumbnail
      ?? title.videos?.first?.thumbnail
    var chapters: [HLSChapters.Chapter] = []
    for index in songs.indices {
      guard let start = songs[index].startTime else { continue }
      var at: TimeInterval = start + 5
      if index + 1 < songs.count, let next = songs[index + 1].startTime {
        at = min(at, (start + next) / 2)
      }
      var image: URL?
      if let thumbnail {
        image = KinoPubFrame.url(thumbnail: thumbnail, at: at, width: HLSChapters.imageWidth)
      }
      chapters.append(HLSChapters.Chapter(title: songs[index].title, start: start, image: image))
    }
    let result = HLSChapters(chapters: chapters)
    if let result {
      Logger.app.info("Setlist chapters: \(result.chapters.count) in the master of item \(self.playItem.id) video \(number)")
    }
    return result
  }
#endif

  /// A YouTube master goes through the loader for its codec filter (H.264 up to 1080p,
  /// audio renditions kept — `YouTubeHLSMaster`), with the User-Agent of the client it was
  /// issued to on every request. After a failure through the loader, the plain URL.
  private func externalVideoAsset(_ video: ExternalVideo, source: URL) -> AVURLAsset {
    var options: [String: Any] = [:]
    if let userAgent = video.userAgent { options[AVURLAssetHTTPUserAgentKey] = userAgent }
    // A progressive file (soap4.me's MP4) has no master to filter.
    guard video.isHLS, !bypassesMasterRewrite, let masked = HLSMasterResourceLoader.maskedURL(for: source) else {
      return AVURLAsset(url: source, options: options)
    }
    let loader = HLSMasterResourceLoader(remote: source, tracks: [], userAgent: video.userAgent) { text, base in
      let filtered = YouTubeHLSMaster.filtered(text, baseURL: base)
      return YouTubeHLSMaster.hasVariants(filtered) ? filtered : text
    }
    masterLoader = loader
    let asset = AVURLAsset(url: masked, options: options)
    asset.resourceLoader.setDelegate(loader, queue: Self.loaderQueue)
    return asset
  }

  /// Keeps `playbackState` honest: ready when the item is, failed — with the reason —
  /// when it dies, either before the first frame or mid-stream.
  private func observePlaybackState(of item: AVPlayerItem) {
    playbackState = .preparing
    // The moment the picture moves, once per item: what the viewer waited, all in.
    firstPlayObservation = player.observe(\.timeControlStatus, options: [.new]) { @Sendable [weak self] player, _ in
      guard player.timeControlStatus == .playing else { return }
      DispatchQueue.main.async {
        guard let self, self.firstPlayObservation != nil else { return }
        self.firstPlayObservation = nil
        Logger.app.notice("play timing: item \(self.playItem.id) playing after \(self.prepareElapsed, privacy: .public)s at \(Int(self.player.currentTime().seconds))s")
      }
    }
    statusObservation = item.observe(\.status, options: [.new, .initial]) { @Sendable [weak self] item, _ in
      DispatchQueue.main.async {
        // A change queued by an item that has since been torn down (a reload already
        // replaced it) says nothing about what is playing now.
        guard let self, item === self.player.currentItem else { return }
        switch item.status {
        case .readyToPlay:
          self.prepareWatchdog?.cancel()
          Logger.app.notice("play timing: item \(self.playItem.id) ready after \(self.prepareElapsed, privacy: .public)s link=\(self.sourceIndex + 1) host=\(self.fileURL?.host ?? "-", privacy: .public) kind=\(self.fileURL?.pathExtension ?? "-", privacy: .public) resume=\(Int(self.pendingResumeTime ?? 0)) held=\(self.holdsAtReady)")
          StreamHostHealth.noteSuccess(self.fileURL)
          self.playbackState = .ready
          // The resume seek is issued before the play call so the stream opens at the
          // remembered position — AVFoundation applies a queued seek before the first
          // frame it renders.
          self.applyPendingSeekIfPossible()
          // Prepared behind a card's spinner (`PlaybackLauncher`): it starts when the
          // player screen takes it (`releaseHold`), not while nothing shows it.
          if !self.holdsAtReady { self.player.play() }
          // Runtime known now: the skip-times sources fit their times to it.
          self.loadSkipSegments(on: item)
#if os(tvOS)
          // The second thing the custom tabs wait for (`rebuildContentTabs`).
          // Re-stamp Info's buttons too: a stamp that raced `attach` left the strip
          // without *Go to Show* until the next rebuild (early-Down UITest, CI 2026-11-24).
          self.rebuildInfoViewActions()
          self.rebuildContentTabs()
#endif
          // Nothing is said to the server until there is something to play. The view
          // used to ask on appear — before the player had an item, on a title the
          // viewer had not started.
          Task { await self.fetchWatchMark() }
        case .failed:
          self.prepareWatchdog?.cancel()
          let error = item.error
          let message = Self.failureMessage(for: item)
          self.handleStreamFailure(error: error, message: message)
        default:
          break
        }
      }
    }
    playbackFailureObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
    ) { [weak self] note in
      let failed = note.object as? AVPlayerItem
      let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
      let message = error?.localizedDescription ?? "Couldn't Load".localized
      MainActor.assumeIsolated {
        // Same rule as the status change above: a torn-down item's failure is not news.
        guard let self, failed === self.player.currentItem else { return }
        self.handleStreamFailure(error: error, message: message)
      }
    }
  }

  /// Every way a stream dies ends here: a silent reload of a stream that was already
  /// playing, a retry without the master rewrite, and only then the alert. The cause goes
  /// to the log by domain and code — the alert's text alone never named it.
  @MainActor
  private func handleStreamFailure(error: Error?, message: String) {
    let ns = error as NSError?
    let event = player.currentItem?.errorLog()?.events.last
    let cause = "\(ns?.domain ?? "-")/\(ns?.code ?? 0)"
    let logged = "\(event?.errorDomain ?? "-")/\(event?.errorStatusCode ?? 0)"
    let host = event?.uri.flatMap { URL(string: $0)?.host } ?? "-"
    let comment = event?.errorComment ?? ""
    let state = String(describing: playbackState)
    Logger.app.error(
      "stream failed item=\(self.playItem.id) state=\(state, privacy: .public) error=\(cause, privacy: .public) log=\(logged, privacy: .public) host=\(host, privacy: .public) \(comment, privacy: .public)"
    )
    if reResolveYouTubeOnce(message: message) { return }
    // The CDN refused the link («У Вас нет разрешения…»): kino.pub signs every link for
    // the IP that asked for it (`id=…;<IPv4 as a number>;<device>;…`, valid a day), so a
    // phone that moved between Wi-Fi and cellular, or a VPN switched on, holds links the
    // CDN now answers 403. Fresh links, once, from where it stood (Sasha, 2026-12-10).
    if Self.isAccessDenied(ns, event: event), refreshLinksOnce(reason: "refused \(logged) \(cause)") { return }
    // A stream that played for a while did not die of the rewrite: reload it as it was
    // first, and keep the dub names. The rewrite fallback is for what never got going.
    if recoverAfterMidStreamFailure() { return }
    // A link that could not be reached is the host's doing, not the rewrite's: the next
    // link straight away, rather than the same unreachable master once more without it.
    let unreachable = masterLoader?.lastFailure != nil
      || Self.isNetworkFailure(ns)
      || event?.errorDomain == NSURLErrorDomain
    if unreachable, tryNextSource(reason: cause) { return }
    if fallBackWithoutMasterRewrite(reason: ns?.localizedDescription ?? "item failed") { return }
    if tryNextSource(reason: cause) { return }
    // Every link is spent: ask for the whole set again rather than give up on a bad
    // minute of one CDN host (Sasha, 2026-12-10: «перезапросить ссылку надо полностью
    // тогда а не дропаться»).
    if refreshLinksOnce(reason: "all links failed \(cause)") { return }
    if tryOtherServerOnce(reason: "fresh links failed \(cause)") { return }
    fail(message)
  }

  /// The end of the line for this attempt. A download that would not open says so in our
  /// words — AVFoundation's («У Вас нет разрешения на доступ к запрошенному ресурсу»)
  /// names nothing the viewer can act on — and remembers which copy it was, for the
  /// alert's «Смотреть онлайн» and «Удалить загрузку».
  @MainActor
  private func fail(_ message: String) {
    if let source = fileURL, source.isFileURL {
      Logger.app.error("download failed to play item=\(self.playItem.id): \(message, privacy: .public)")
      failedDownloadURL = source
      playbackState = .failed("This download can't be played. You can watch online or delete the download.".localized)
    } else {
      failedDownloadURL = nil
      playbackState = .failed(message)
    }
  }

  /// The failure alert's other sources for what failed (`PlaybackAlternatives`): «Смотреть
  /// на Filmix», «Смотреть на Кинопабе»… A download, a channel or a trailer offers none.
  var failureAlternatives: [PlaybackAlternatives.Alternative] {
    guard failedDownloadURL == nil, watchMode != .live else { return [] }
    // A kino.pub trailer is not the film; Filmix / soap4.me videos play in trailer mode too.
    if watchMode == .trailer, !(playItem is ExternalVideo) { return [] }
    return PlaybackAlternatives.shared.alternatives(for: playItem)
  }

  /// Bumped by every `retarget` and teardown: an alternative that resolves after the
  /// viewer picked something else (another episode in the Mac sidebar has the same title id)
  /// is dropped.
  private var playbackRequestGeneration = 0

  /// The viewer picked another source in the failure alert: the same film or episode from
  /// there, in this player, from where this one was (or meant to start). Nothing switches
  /// on its own (Sasha, 2026-12-11).
  @MainActor
  func playAlternative(_ alternative: PlaybackAlternatives.Alternative) {
    let current = player.currentTime().seconds
    let position = current.isFinite && current > 5 ? current : (preSeekedResumeTime ?? 0)
    playbackRequestGeneration += 1
    let generation = playbackRequestGeneration
    playbackState = .preparing
    Logger.app.info("failure alert: \(alternative.id, privacy: .public) instead of item \(self.playItem.id)")
    Task { @MainActor [weak self] in
      let outcome = await alternative.resolve()
      // The viewer closed the player or started something else meanwhile.
      guard let self, self.playbackRequestGeneration == generation, self.playbackState == .preparing else { return }
      switch outcome {
      case let .play(item, mode):
        self.retarget(playItem: item, watchMode: mode, trackProfile: self.trackProfile, plan: self.plan)
        // After `retarget`, which clears it; its preparation runs on a later turn.
        if position > 5 { self.startsAt = position }
      case let .failed(message):
        self.playbackState = .failed(message)
      }
    }
  }

  /// The failure alert's «Смотреть онлайн»: the same item from the stream links, past the
  /// copy on disk. An episode that came without links asks for them first
  /// (`resolveStreamLinksIfNeeded`), the way a stream with no download does. Opened from
  /// the Downloads page the item is the download's own record, whose links were signed
  /// when it was downloaded and have long expired: the title is fetched afresh and its
  /// episode or version played instead.
  @MainActor
  func playOnlineAfterDownloadFailure() {
    skipsDownloads = true
    failedDownloadURL = nil
    guard let meta = playItem as? DownloadMeta else {
      retryAfterFailure()
      return
    }
    playbackState = .preparing
    Task { @MainActor [weak self] in
      guard let self else { return }
      let fresh = await Self.onlinePlayable(for: meta, using: self.contentService)
      // Retargeted while the title was on its way: not ours to replace any more.
      guard (self.playItem as? DownloadMeta) == meta else { return }
      if let fresh {
        self.playItem = fresh
        self.configureSubtitles()
      }
      self.retryAfterFailure()
    }
  }

  /// The download's episode, or the film's version, from a fresh details call with links.
  @MainActor
  private static func onlinePlayable(for meta: DownloadMeta,
                                     using service: VideoContentService) async -> (any PlayableItem)? {
    do {
      var item = try await service.fetchDetails(for: "\(meta.id)", excludeLinks: false).item
      item.stampSeasons()
      if let seasonNumber = meta.metadata.season, let number = meta.metadata.video {
        guard let season = item.seasons?.first(where: { $0.number == seasonNumber }),
              let episode = season.episodes.first(where: { $0.number == number }) else { return nil }
        return episode.stamped(season: season.number, mediaId: item.id, seriesTitle: item.localizedTitle)
      }
      if let number = meta.metadata.video,
         let variant = item.playbackVariants.first(where: { $0.number == number }) {
        return variant
      }
      return item
    } catch {
      Logger.app.error("Watch Online: details for \(meta.id) failed: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// The failure alert's «Удалить загрузку»: the copy that would not open goes, the way the
  /// Downloads page deletes it (files, library entry, Automatic Downloads' record).
  @MainActor
  func deleteFailedDownload() {
    guard let url = failedDownloadURL?.standardizedFileURL else { return }
    failedDownloadURL = nil
    let center = AppContext.shared.downloadsCenter
    center.reloadDownloaded()
    guard let title = center.downloaded.first(where: { $0.localURL.standardizedFileURL == url }) else {
      Logger.app.error("download to delete not found: \(url.lastPathComponent, privacy: .public)")
      return
    }
    center.delete(title)
  }

  /// A YouTube master is signed for the address that resolved it and for a few hours: after
  /// a network change (VPN, hotel Wi-Fi) or from a stale cache entry it fails with 403s,
  /// and reloading the same URL fails again. Once per video: forget the cached stream,
  /// resolve afresh and play that (scout finding #82).
  @MainActor
  private func reResolveYouTubeOnce(message: String) -> Bool {
    guard !didReResolveYouTube,
          let video = playItem as? ExternalVideo, video.isHLS, video.progressKey == nil,
          video.streamURL.host?.hasSuffix("googlevideo.com") == true else { return false }
    didReResolveYouTube = true
    let key = video.sourceKey
    Logger.app.info("YouTube \(key, privacy: .public): stream failed in the player, resolving again")
    playbackState = .preparing
    Task { @MainActor [weak self] in
      await YouTubeStreamResolver.shared.invalidate(key)
      let stream = try? await YouTubeStreamResolver.shared.stream(for: key)
      guard let self, (self.playItem as? ExternalVideo)?.sourceKey == key else { return }
      guard let stream, stream.masterURL != video.streamURL else {
        self.playbackState = .failed(message)
        return
      }
      self.playItem = ExternalVideo(titleID: video.titleID, titleName: video.titleName, name: video.name,
                                    streamURL: stream.masterURL, userAgent: stream.userAgent,
                                    sourceKey: key, resumeAt: video.resumeAt, pageURL: video.pageURL)
      self.bypassesMasterRewrite = false
      self.reload()
    }
    return true
  }

  /// Starts the watchdog for the link about to load. With a backup behind it an HLS link
  /// gets `backupStartTimeout` and the MP4 `progressiveStartTimeout`; the last link the
  /// full `prepareTimeout`. AVFoundation reports a
  /// hung master or variant fetch as nothing at all, so without it a blocked host is an
  /// endless spinner.
  @MainActor
  private func armPrepareWatchdog(hasBackup: Bool, progressive: Bool = false) {
    prepareWatchdog?.cancel()
    // On the fresh set of links every link gets the full time: the quick hand-over already
    // ran the whole chain dry once, so a slow link now is better than another round of it.
    let timeout = !hasBackup || didRefreshLinks ? Self.prepareTimeout
      : progressive ? Self.progressiveStartTimeout : Self.backupStartTimeout
    prepareWatchdog = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(timeout))
      // Time spent away from the app is not the link's fault: in the background (or behind
      // a system sheet) the audio session cannot go active and AVFoundation stops loading,
      // so every link "timed out" and the chain ran dry while the viewer was elsewhere
      // (Sasha's log, 2026-12-05: three links in a row, `Session activation failed`). The
      // link gets its full time again once the app is back in front.
      while !Task.isCancelled, !Self.appIsActive {
        await Self.waitUntilAppIsActive()
        try? await Task.sleep(for: .seconds(timeout))
      }
      guard !Task.isCancelled, let self, self.playbackState == .preparing else { return }
      // A link that answered is slow, not blocked: its master and playlists came back
      // (the item knows its duration), so the next link would only start the wait over —
      // and the next one is the MP4, which opens slower still. From Dubai a working hls4
      // is ready in ~6 s with every CDN host a fresh TLS handshake to Amsterdam, and the
      // resume seek adds a segment more; past 8 s it used to be dropped for the MP4, and
      // the host was demoted for 15 min, so every episode after it opened on the MP4 too
      // (Sasha, 2026-12-10: «по 20 сек жду»). It gets the full time instead.
      if timeout < Self.prepareTimeout, self.currentItemAnswered {
        Logger.app.notice("Prepare watchdog: item \(self.playItem.id) slow but answering after \(Int(timeout))s; waiting on")
        try? await Task.sleep(for: .seconds(Self.prepareTimeout - timeout))
        guard !Task.isCancelled, self.playbackState == .preparing else { return }
      }
      Logger.app.error("Prepare watchdog fired: item \(self.playItem.id) not ready in \(Int(timeout))s")
      if self.tryNextSource(reason: "not ready in \(Int(timeout))s") { return }
      if self.fallBackWithoutMasterRewrite(reason: "prepare timed out") { return }
      if self.refreshLinksOnce(reason: "all links timed out") { return }
      if self.tryOtherServerOnce(reason: "fresh links timed out") { return }
      self.fail("The stream took too long to respond".localized)
    }
  }

  /// The link being prepared has answered: its playlists (or the MP4's header) were read
  /// far enough for AVFoundation to know the length. A blocked host never gets here.
  @MainActor
  private var currentItemAnswered: Bool {
    guard let item = player.currentItem else { return false }
    let duration = item.duration
    return duration.isNumeric && duration.seconds > 0
  }

#if canImport(UIKit)
  @MainActor
  private static var appIsActive: Bool { UIApplication.shared.applicationState == .active }

  @MainActor
  private static func waitUntilAppIsActive() async {
    for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
      return
    }
  }
#else
  @MainActor
  private static var appIsActive: Bool { true }

  @MainActor
  private static func waitUntilAppIsActive() async {}
#endif

  /// A link that never got going hands over to the next one in `sourceChain` — another
  /// kind from another host (`deliveryChain`, scout finding #57). Only before the first
  /// frame: a stream that played and died is `recoverAfterMidStreamFailure`'s, on the link
  /// it was playing. The resume point is applied again by the new prepare, so the viewer
  /// lands where they would have on the first link. Returns whether a switch was started.
  @MainActor
  private func tryNextSource(reason: String) -> Bool {
    guard playbackState == .preparing,
          let sourceChain, sourceIndex + 1 < sourceChain.count else { return false }
    let failed = sourceChain[sourceIndex]
    StreamHostHealth.noteFailure(failed)
    sourceIndex += 1
    let next = sourceChain[sourceIndex]
    Logger.app.error(
      "stream link \(self.sourceIndex)/\(sourceChain.count) failed (\(reason, privacy: .public)) host=\(failed.host ?? "-", privacy: .public); trying \(next.host ?? "-", privacy: .public) kind=\(next.pathExtension, privacy: .public)"
    )
    reload()
    return true
  }

  /// Error, or the one under it, from the URL loading system: the host could not be
  /// reached or answered with a transport error, so another host may well work.
  private static func isNetworkFailure(_ error: NSError?) -> Bool {
    guard let error else { return false }
    if error.domain == NSURLErrorDomain { return true }
    let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
    return underlying?.domain == NSURLErrorDomain
  }

  /// A stream that already played and then died gets reloaded once at the same position,
  /// without the alert. The case it is for (Sasha, 2026-11-07): a film paused for hours
  /// while the app sat in the background fails on Play, and the alert's "Try Again" — the
  /// same reload — plays it on fine. A stream that fails while still preparing is not
  /// retried here: a fresh load that cannot open is a real failure, and the viewer is told.
  @MainActor
  private func recoverAfterMidStreamFailure() -> Bool {
    guard playbackState == .ready else { return false }
    if let last = lastSilentRecovery,
       Date().timeIntervalSince(last) < Self.silentRecoveryWindow { return false }
    lastSilentRecovery = Date()
    let position = player.currentTime().seconds
    Logger.app.info("stream failed mid-play; reloading at \(position.isFinite ? Int(position) : -1)s")
    if position.isFinite, position > 0 { recoveryResumeTime = position }
    reload()
    return true
  }

  private static func failureMessage(for item: AVPlayerItem) -> String {
    if let error = item.error {
      return error.localizedDescription
    }
    if let comment = item.errorLog()?.events.last?.errorComment {
      return comment
    }
    return "Couldn't Load".localized
  }

  isolated deinit {
    cueLoadTasks.forEach { $0.cancel() }
    liveGuideTask?.cancel()
    if let cueObserverToken {
      player.removeTimeObserver(cueObserverToken)
    }
    if let watchMeterToken {
      player.removeTimeObserver(watchMeterToken)
    }
    if let playbackFailureObserver {
      NotificationCenter.default.removeObserver(playbackFailureObserver)
    }
    if let endOfPlaybackObserver {
      NotificationCenter.default.removeObserver(endOfPlaybackObserver)
    }
    if let mediaSelectionObserver {
      NotificationCenter.default.removeObserver(mediaSelectionObserver)
    }
    if let leavingObserver {
      NotificationCenter.default.removeObserver(leavingObserver)
    }
    audioReadyObservation?.invalidate()
  }

  /// Swap what this manager is playing **without** blanking the player first.
  ///
  /// The macOS player window reuses one surface when the next concert part / episode
  /// starts (KP-35): `tearDownForReplacement`'s `replaceCurrentItem(with: nil)` was the
  /// black flash, and rebuilding `PlayerView` on every request made it worse. The new
  /// item replaces the old one in `preparePlayback` once its URL is ready.
  @MainActor
  func retarget(playItem: any PlayableItem,
                watchMode: WatchMode,
                trackProfile: TitleTrackProfile,
                plan: PlaybackPlan) {
    playbackRequestGeneration += 1
    finalizeCurrentPlayback(clearItem: false)
    // The guide followed the previous channel; the next item starts from nothing.
    liveGuideTask?.cancel()
    liveGuideTask = nil
    liveProgram = nil
    liveNextProgram = nil
    liveSchedule = []
    self.playItem = playItem
    self.watchMode = watchMode
    self.trackProfile = trackProfile
    self.plan = plan
    startsFromBeginning = false
    startsAt = nil
    reportedFinished = false
    bypassesMasterRewrite = false
    skipsDownloads = false
    failedDownloadURL = nil
    didRefreshLinks = false
    didTryOtherServer = false
    sourceChain = nil
    sourceIndex = 0
    lastSilentRecovery = nil
    recoveryResumeTime = nil
    didPreparePlayback = false
    didFetchWatchMark = false
    recordedAudioSignature = nil
    recordedSubtitleSignature = nil
    audioPicks = PickWatch<AudioTrackSignature>()
    subtitlePicks = PickWatch<SubtitleChoiceSignature>()
    configureSubtitles()
    objectWillChange.send()
    Task { await preparePlayback() }
    followLiveGuide()
  }

  /// Saves the watch mark and tears observers down. Pass `clearItem: true` when leaving
  /// the player for good; `false` when the next item will replace the current one in place.
  private func finalizeCurrentPlayback(clearItem: Bool, keepsLiveSession: Bool = false) {
    // A Plex / Jellyfin channel holds a tuner on the viewer's server until it is closed.
    // A reload of the same stream still needs it (Plex's URL carries that transcode).
    if !keepsLiveSession, watchMode == .live, let channel = playItem as? TVChannel, TVSourceStore.isOwn(channel) {
      let id = channel.id
      let stream = channel.stream
      Task { @MainActor in TVSourceStore.shared.endSession(channelID: id, stream: stream) }
    }
    let stoppedAt = player.currentTime().seconds
    if stoppedAt.isFinite, stoppedAt > 0 {
      lastServerMarkPosition = 0
      saveWatchMark(time: stoppedAt)
    }
    noteViewerPicks()
    // Counted for the item that was playing, before `retarget` swaps it; the meter starts
    // the next stream from scratch so the jump between the two is not a seek.
    recordWatchStats()
    watchMeter.reset()
    WatchStatsStore.shared.flush()
    if let mediaSelectionObserver {
      NotificationCenter.default.removeObserver(mediaSelectionObserver)
      self.mediaSelectionObserver = nil
    }
    player.pause()
    if clearItem {
      player.replaceCurrentItem(with: nil)
      // Leaving the player: the guide has nobody to tell.
      liveGuideTask?.cancel()
      liveGuideTask = nil
    }
    isPictureInPictureActive = false
    statusObservation?.invalidate()
    statusObservation = nil
    seekObservation?.invalidate()
    seekObservation = nil
    masterLoader = nil
    cueLoadTasks.forEach { $0.cancel() }
    cueLoadTasks = []
#if os(iOS) || os(visionOS) || os(tvOS)
    metadataEnrichmentTask?.cancel()
    metadataEnrichmentTask = nil
#endif
    clearSkipSegments()
    if let cueObserverToken {
      player.removeTimeObserver(cueObserverToken)
      self.cueObserverToken = nil
    }
    if let playbackFailureObserver {
      NotificationCenter.default.removeObserver(playbackFailureObserver)
      self.playbackFailureObserver = nil
    }
    if let endOfPlaybackObserver {
      NotificationCenter.default.removeObserver(endOfPlaybackObserver)
      self.endOfPlaybackObserver = nil
    }
    audioReadyObservation?.invalidate()
    audioReadyObservation = nil
    legibleGroup = nil
    legibleOptions = []
    selectionGeneration &+= 1
    prepareWatchdog?.cancel()
    prepareWatchdog = nil
#if os(tvOS)
    pendingNextEpisode = nil
#endif
#if os(iOS) || os(visionOS) || os(tvOS)
    if clearItem {
      PlaybackAudioSession.deactivate()
    }
#endif
    isPlaying = false
    playbackState = .preparing
  }

  /// Stops the current stream so a new `PlaybackSession` request can take over the
  /// single shared player without two AVPlayers competing — and so leaving the player
  /// screen actually ends the film instead of playing it on with nothing to look at.
  ///
  /// `replaceCurrentItem(with: nil)` is the part that matters: pausing alone leaves a
  /// loaded item, a live resource loader and an active audio session behind.
  func tearDownForReplacement(keepsLiveSession: Bool = false) {
    playbackRequestGeneration += 1
    // The last tick can be ten seconds behind and the server's mark thirty, and this
    // stream is about to stop existing — so where the viewer actually left off is
    // written down first. Clearing the cadence is what lets that final mark reach the
    // server instead of being dropped as "too soon after the last one".
    finalizeCurrentPlayback(clearItem: true, keepsLiveSession: keepsLiveSession)
  }

  /// A stream that failed *through our master rewrite* gets one more try without it,
  /// before the viewer sees an error: a custom-scheme asset has no loader of last resort,
  /// so whatever broke in the rewrite path would otherwise cost the whole title. Returns
  /// whether a retry was started. The reason goes to the log so the next occurrence names
  /// its own cause.
  @MainActor
  private func fallBackWithoutMasterRewrite(reason: String) -> Bool {
    guard let loader = masterLoader, !bypassesMasterRewrite else { return false }
    let cause = loader.lastFailure ?? reason
    Logger.app.error("tracks · master rewrite failed (\(cause, privacy: .public)); retrying on the plain URL")
    bypassesMasterRewrite = true
    reload()
    return true
  }

  /// The failure alert's "Try Again": every link has failed by now, so the chain is
  /// built afresh and walked from the best link again — the network may be back.
  @MainActor
  func retryAfterFailure() {
    // «Попробовать снова» with the same signed links only repeats a refused answer: an
    // episode asks kino.pub for fresh ones first.
    didRefreshLinks = false
    didTryOtherServer = false
    if refreshLinksOnce(reason: "try again") { return }
    sourceChain = nil
    sourceIndex = 0
    reload()
  }

  /// HTTP 403/410 from the CDN, however AVFoundation wraps it.
  private static func isAccessDenied(_ error: NSError?, event: AVPlayerItemErrorLogEvent?) -> Bool {
    if let status = event?.errorStatusCode, status == 403 || status == 410 || status == -12660 { return true }
    var current = error
    while let ns = current {
      if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorNoPermissionsToReadFile { return true }
      if ns.code == -12660 || ns.code == 403 { return true }
      current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return false
  }

  /// Asks kino.pub for this episode's links again and replays from where it stood.
  /// Once per item; false when it does not apply (not an episode, a download, done already).
  @MainActor
  private func refreshLinksOnce(reason: String) -> Bool {
    guard !didRefreshLinks, watchMode == .media,
          var episode = playItem as? Episode, !(fileURL?.isFileURL ?? false) else { return false }
    didRefreshLinks = true
    let position = player.currentTime().seconds
    if position.isFinite, position > 5 { recoveryResumeTime = position }
    Logger.app.notice("stream links refetch item=\(episode.id) (\(reason, privacy: .public)) host=\(self.fileURL?.host ?? "-", privacy: .public); fetching fresh links")
    playbackState = .preparing
    Task { @MainActor [weak self] in
      let resolver = MediaLinksResolver.shared
      resolver.invalidate(episode.id)
      episode.files = []
      guard let self else { return }
      let fresh = await resolver.filled(episode, using: self.contentService)
      // Retargeted meanwhile: not ours any more.
      guard (self.playItem as? Episode)?.id == fresh.id else { return }
      guard fresh.files.hasPlayableURLs else {
        self.fail("Couldn't Load".localized)
        return
      }
      self.playItem = fresh
      self.configureSubtitles()
      self.sourceChain = nil
      self.sourceIndex = 0
      self.reload()
    }
    return true
  }

  /// Fresh links from the usual server failed too: the same episode from kino.pub's other
  /// server (`MediaLinksResolver.filledFromOtherServer`), once, from where it stood —
  /// another CDN host altogether, rather than the error.
  @MainActor
  private func tryOtherServerOnce(reason: String) -> Bool {
    guard !didTryOtherServer, watchMode == .media,
          let episode = playItem as? Episode, !(fileURL?.isFileURL ?? false) else { return false }
    didTryOtherServer = true
    let position = player.currentTime().seconds
    if position.isFinite, position > 5 { recoveryResumeTime = position }
    Logger.app.notice("stream links from the other server item=\(episode.id) (\(reason, privacy: .public)) host=\(self.fileURL?.host ?? "-", privacy: .public)")
    playbackState = .preparing
    Task { @MainActor [weak self] in
      guard let self else { return }
      let other = await MediaLinksResolver.shared.filledFromOtherServer(
        episode, using: self.contentService, devices: AppContext.shared.deviceService)
      guard (self.playItem as? Episode)?.id == episode.id else { return }
      guard let other else {
        self.fail("Couldn't Load".localized)
        return
      }
      self.playItem = other
      self.configureSubtitles()
      self.sourceChain = nil
      self.sourceIndex = 0
      self.reload()
    }
    return true
  }

  /// Tear the stalled attempt down and prepare once more, on the same link of
  /// `sourceChain`. The two `did…` flags re-arm so the new run does the full dance,
  /// resume point included; playback starts itself when the stream is ready.
  @MainActor
  private func reload() {
    tearDownForReplacement(keepsLiveSession: true)
    didPreparePlayback = false
    didFetchWatchMark = false
    // The new item settles its own selection before anything counts as a pick; a stale
    // settled watch would read its brief "nothing selected" as the viewer turning subtitles
    // off. Picks made earlier are already in the ledger, so the decision still honours them.
    audioPicks = PickWatch<AudioTrackSignature>()
    subtitlePicks = PickWatch<SubtitleChoiceSignature>()
    Task { await preparePlayback() }
  }

  /// Playing to the very end marks the title watched, then dismisses or auto-plays
  /// the next episode (`PlaybackEnd`). A trailer that ends just closes: AVKit leaves the
  /// last frame on screen with the transport bar up otherwise (Sasha, 2026-11-03).
  private func observeEndOfPlayback(of item: AVPlayerItem) {
    guard watchMode != .live else { return }
    if let endOfPlaybackObserver {
      NotificationCenter.default.removeObserver(endOfPlaybackObserver)
    }
    endOfPlaybackObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.handleEndOfPlayback()
      }
    }
  }

  /// Mark this title finished, then tell the screen to dismiss or swap in the next
  /// episode. Movies always dismiss; a series follows Settings.
  private func handleEndOfPlayback() {
    if watchMode == .trailer {
      if let video = playItem as? ExternalVideo, video.progressKey != nil {
        reportExternalProgress(video, time: player.currentItem?.duration.seconds ?? 0, finished: true)
      }
      onPlaybackEnded?(.dismiss)
      return
    }
    guard watchMode == .media else { return }
    if !reportedFinished { watchMeter.addFinished() }
    markFinished()
    let series = AppContext.shared.localProgressStore.snapshot(for: playItem.metadata.id)
    let action = PlaybackEnd.action(playing: playItem, series: series,
                                    policy: PlaybackPreferences.policy)
    onPlaybackEnded?(action)
  }

  /// Last-piece Skip: report watched at the full duration and leave, without seeking
  /// the playhead to the end first (`performSkip` in `PlaybackSkip.swift`).
  func finishTitleFromSkip() {
    // The credits stop here: nothing plays on while the screen leaves.
    player.pause()
    handleEndOfPlayback()
  }

  // MARK: - Subtitles

  /// Nothing to pick from on a trailer, or on an item the API gave no tracks for.
  var canChooseSubtitles: Bool {
    watchMode == .media && !subtitleTracks.isEmpty
  }

  /// **Which dub and which subtitles this opens with.** Asked at both the points that need
  /// it — subtitles at init, audio once the renditions publish — so the two can never
  /// disagree about what is playing.
  ///
  /// Through `PlaybackPreflight`, deliberately: the same question is asked from outside the
  /// player, by a card or a Play button, and two ways of assembling the inputs would be two
  /// answers. The player only contributes the one thing it can see and nobody else can —
  /// the real renditions, when the API gave no track metadata.
  ///
  /// Rules: docs/product/playback-tracks.md
  @discardableResult
  private func refreshPlan(audioMenu: [AudioTrackInfo]? = nil) -> PlaybackPlan {
    let refreshed = preflight.plan(for: playItem,
                                   profile: trackProfile,
                                   audioMenu: audioMenu,
                                   subtitles: subtitleTracks)
    plan = refreshed
    return refreshed
  }

  /// The menu the resolver reasons about. The API's list when we have it — that one
  /// carries kind, studio and channels — otherwise one synthesised from the renditions,
  /// so a downloaded file or an unlabelled master still gets a considered pick instead of
  /// AVFoundation's "first rendition in the system language".
  private func audioMenu(from group: AVMediaSelectionGroup?) -> [AudioTrackInfo] {
    if !playItem.audioTracks.isEmpty { return playItem.audioTracks }
    guard let group else { return [] }
    return AudioRenditions.menu(from: group.options)
  }

  /// The tracks to open with.
  ///
  /// **The decision is asked for on every platform, and the rendering is the system's
  /// on every platform.** The master lists WebVTT renditions of the API's SRT files;
  /// the system player renders the one the resolver selects (`pinMediaSelection`
  /// carries it to the legible group). The sidecar-SRT overlay — the dual-subtitle
  /// stage — stays compiled behind `FeatureFlags.tvOSSidecarSubtitles`, off.
  private func configureSubtitles() {
    guard watchMode == .media else { return }
    subtitleTracks = SubtitleSelector.tracks(in: playItem.subtitles)
#if os(tvOS)
    if FeatureFlags.tvOSSidecarSubtitles {
      let primary = refreshPlan().decision.subtitle
      // Dual subtitles stay a Settings choice rather than something the resolver decides:
      // a second line is a deliberate extra, not part of what a title opens with.
      var secondary = SubtitlePreferences.dualSubtitlesEnabled
        ? SubtitleTracks.preferred(language: SubtitlePreferences.secondSubtitleLanguage,
                                   in: subtitleTracks,
                                   preferNonCC: SubtitlePreferences.preferNonCCSubtitles)
        : nil
      if secondary == primary { secondary = nil }
      apply(SubtitleSelector.Selection(primary: primary, secondary: secondary), remember: false)
      return
    }
#endif
    primaryTrack = refreshPlan().decision.subtitle
  }

  /// Picking a track is also a statement about the next episode, so every change from
  /// the picker is written down.
  ///
  /// Turning the first line off turns the pair off: a second line on its own, with the
  /// first row reading "Off", is a screen that lies about what it is showing.
  func select(primary track: SubtitleTrack?) {
    guard let track else {
      apply(SubtitleSelector.Selection(primary: nil, secondary: nil), remember: true)
      return
    }
    var selection = SubtitleSelector.Selection(primary: track, secondary: secondaryTrack)
    if selection.secondary == track { selection.secondary = nil }
    apply(selection, remember: true)
  }

  func select(secondary track: SubtitleTrack?) {
    var selection = SubtitleSelector.Selection(primary: primaryTrack, secondary: track)
    if selection.primary == track { selection.primary = nil }
    if selection.primary == nil {
      selection.primary = selection.secondary
      selection.secondary = nil
    }
    apply(selection, remember: true)
  }

  private func apply(_ selection: SubtitleSelector.Selection, remember: Bool) {
    cueLoadTasks.forEach { $0.cancel() }
    cueLoadTasks = []

    primaryTrack = selection.primary
    secondaryTrack = selection.secondary
    cues = []
    secondaryCues = []
    activeCue = nil
    activeSecondaryCue = nil
    lastCue = nil
    subtitlesEnabled = false

    if remember {
      let scopes = trackScopes
      // An item that offered nothing to choose teaches nothing. Writing "off" from a menu
      // that only ever said "Off" would turn subtitles off for the whole series.
      if !scopes.isEmpty, !subtitleTracks.isEmpty {
        // Turning them off is a choice too — without storing it, the default turns
        // subtitles back on every episode.
        let signature = selection.primary.map(SubtitleChoiceSignature.init) ?? .off
        recordedSubtitleSignature = signature
        trackPreferences.recordSubtitle(signature, in: scopes, picked: true)
      }
    }

    // The menu's checkmarks have to move the instant the selection does.
#if os(tvOS)
    rebuildTransportBarMenus()
#endif

    guard let primary = selection.primary else {
      disableSystemLegibleSelection()
      return
    }

    if let url = sidecarURL(for: primary) {
      cueLoadTasks.append(Task { [weak self] in
        await self?.loadSidecarSubtitles(from: url, shift: primary.subtitle.shift, isPrimary: true)
      })
    } else {
      // Stream survey: every kino.pub subtitle is a sidecar SRT (embed × 0). No HLS
      // legible fallback — selecting an embedded track would only mis-fire.
      Logger.app.debug("Primary subtitle has no sidecar URL; overlay stays empty")
    }

    if let secondary = selection.secondary, let url = sidecarURL(for: secondary) {
      cueLoadTasks.append(Task { [weak self] in
        await self?.loadSidecarSubtitles(from: url, shift: secondary.subtitle.shift, isPrimary: false)
      })
    }
  }

  private func sidecarURL(for track: SubtitleTrack) -> URL? {
    guard track.hasSidecar else { return nil }
    return URL(string: track.url)
  }

  private func loadSidecarSubtitles(from url: URL, shift: Int, isPrimary: Bool) async {
    do {
      let (data, _) = try await URLSession.shared.data(from: url)
      guard let content = String(data: data, encoding: .utf8)
              ?? String(data: data, encoding: .isoLatin1) else {
        Logger.app.error("Failed to decode subtitle file at \(url.absoluteString)")
        return
      }
      let parsed = SubtitleCueParser.parse(content, shiftMilliseconds: shift)
      guard !Task.isCancelled else { return }
      await MainActor.run {
        if isPrimary {
          self.cues = parsed
          self.subtitlesEnabled = !parsed.isEmpty
          // Avoid double captions if the stream also has embedded tracks.
          self.disableSystemLegibleSelection()
        } else {
          self.secondaryCues = parsed
        }
        Logger.app.debug("Loaded \(parsed.count) subtitle cues (primary: \(isPrimary))")
      }
    } catch {
      Logger.app.error("Failed to load subtitles: \(error)")
    }
  }

  /// **One authority decides the tracks, and it is `TrackResolver` — on every platform.**
  ///
  /// AVFoundation applies media-selection criteria automatically by default, which off tvOS
  /// means the system's caption settings pick the legible track. Two of those settings
  /// disagree with us: *Automatic*, the stock value, exists to put captions up when the
  /// media is **muted** — that is the transcription that appeared over a film on macOS —
  /// and neither value knows anything about what this viewer chose on the last episode.
  ///
  /// So automatic criteria are off and the answer comes from the resolver instead. That is
  /// not the same as "off": the resolver **reads the system setting** — `.alwaysOn` in
  /// Settings › Accessibility › Subtitles & Captioning means on, and the system caption
  /// languages seed the language order — on top of the remembered per-season choice and the
  /// "audio in a language the viewer does not read" rule. Rules and reasons:
  /// docs/product/playback-tracks.md. Picking something else in the system menu still wins;
  /// only the muted-transcription reflex is gone.
  ///
  /// Only the legible half is here: the dub is chosen by `applyAudibleGroup`, which runs on
  /// every platform now and knows the ledger.
  private func pinMediaSelection(on item: AVPlayerItem) {
    let generation = selectionGeneration
    Task { @MainActor in
      guard let legible = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
      await RenditionNames.load(legible)
      // The await outlives a stream that was left in the meantime.
      guard self.player.currentItem === item, self.selectionGeneration == generation else { return }
      // **Not before `readyToPlay`.** A selection made while the item loads does not
      // survive it: AVFoundation drops it to nothing when the item becomes ready (probe on
      // Sasha's Mac, 2026-12-01), so subtitles decided "on" opened off — and the drop then
      // read as the viewer turning them off, which was remembered for the whole title.
      // Until then the group is only kept; the audio step, which runs at `readyToPlay`,
      // applies it (`redecideSubtitlesAfterAudio`).
      guard item.status == .readyToPlay else {
        self.legibleGroup = legible
        self.legibleOptions = self.playableOptions(in: legible, of: item)
        return
      }
      self.applyLegibleGroup(from: item, group: legible)
    }
  }

  /// Told by the player screen's delegate, on every platform that has one.
  func setPictureInPictureActive(_ active: Bool) {
    isPictureInPictureActive = active
  }

#if os(tvOS) || os(iOS) || os(visionOS)
  /// The route that shows this stream full screen again, coming back from Picture in
  /// Picture (`PictureInPictureKeeper`).
  func pictureInPictureRoute(token: UUID) -> Route? {
    switch watchMode {
    case .media: .player(playItem, token: token)
    case .trailer: .trailerPlayer(playItem, token: token)
    case .live: (playItem as? TVChannel).map { .livePlayer($0, token: token) }
    }
  }

  var pictureInPictureLogID: String {
    "\(playItem.metadata.id) s\(playItem.metadata.season ?? 0) e\(playItem.metadata.video ?? 0) \(watchMode)"
  }
#endif

  private func disableSystemLegibleSelection() {
    guard let item = player.currentItem else { return }
    Task { @MainActor in
      guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
      item.select(nil, in: group)
    }
  }

  private func addCueTimeObserver() {
    let interval = CMTime(seconds: 0.25, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
    cueObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
      MainActor.assumeIsolated {
        guard let self else { return }
        let seconds = time.seconds.isFinite ? time.seconds : 0
        self.currentPlaybackTime = seconds
        guard self.subtitlesEnabled, !self.cues.isEmpty else {
          if self.activeCue != nil { self.activeCue = nil }
          if self.activeSecondaryCue != nil { self.activeSecondaryCue = nil }
          return
        }
        let cue = SubtitleCueParser.cue(at: seconds, in: self.cues)
        if cue != self.activeCue {
          self.activeCue = cue
          if let cue {
            self.lastCue = cue
          }
        }
        guard !self.secondaryCues.isEmpty else {
          if self.activeSecondaryCue != nil { self.activeSecondaryCue = nil }
          return
        }
        // The two tracks have their own timings, so the second line is looked up on its
        // own rather than paired with the first.
        let secondary = SubtitleCueParser.cue(at: seconds, in: self.secondaryCues)
        if secondary != self.activeSecondaryCue {
          self.activeSecondaryCue = secondary
        }
      }
    }
  }

  // MARK: - Watch stats

  /// One tick a second, and one on every seek and rate change (AVFoundation fires periodic
  /// observers on discontinuities too), for the whole life of this manager: `retarget`
  /// keeps the player, and `finalizeCurrentPlayback` resets the meter between streams.
  private func addWatchMeterObserver() {
    let interval = CMTime(seconds: 1, preferredTimescale: 600)
    watchMeterToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.watchMeter.tick(media: time.seconds,
                             rate: self.player.rate,
                             clock: ProcessInfo.processInfo.systemUptime)
      }
    }
  }

  /// Hands what the meter gathered to the stats store (in memory; it writes in batches).
  func recordWatchStats() {
    let gathered = watchMeter.drain()
    guard !gathered.isEmpty else { return }
    switch watchMode {
    case .media: WatchStatsStore.shared.add(gathered, itemID: playItem.metadata.id)
    // Counted apart, so a night of football does not swell the films-and-series total.
    case .live: WatchStatsStore.shared.addAside(gathered, live: true)
    case .trailer: WatchStatsStore.shared.addAside(gathered, live: false)
    }
  }

  // MARK: - Watch marks

  /// Local resume on every observer tick (~10s); server `marktime` every ~30s of progress.
  func saveWatchMark(time: TimeInterval) {
    // Only the item playing now speaks for `playItem`. Between `retarget` and the next
    // item's `replaceCurrentItem` (a links request away) the old episode's stream is still
    // the player's, and the pause in `finalizeCurrentPlayback` reports its time a turn
    // later — which used to land under the NEW episode, locally and on kino.pub, so the
    // next episode opened at the previous one's position (Mac run 2026-12-10: 1x01 at
    // 163 s → 1x06 «resume=163»).
    guard let current = player.currentItem, current === preparedItem,
          preparedItemPlayID == playItem.id else { return }
    if let video = playItem as? ExternalVideo, video.progressKey != nil {
      reportExternalProgress(video, time: time, finished: false)
      return
    }
    guard watchMode == .media, canReportWatching, !reportedFinished else { return }

    let duration = player.currentItem?.duration.seconds ?? 0
    AppContext.shared.localProgressStore.recordProgress(
      mediaId: playItem.metadata.id,
      position: time,
      duration: duration,
      season: playItem.metadata.season,
      episode: playItem.metadata.video
    )

    // Position-based cadence so a scrub still re-marks after ~30s of movement.
    let due = lastServerMarkPosition == 0
      ? time >= Self.serverMarkInterval
      : abs(time - lastServerMarkPosition) >= Self.serverMarkInterval
    guard due else { return }
    lastServerMarkPosition = time

    // Everything the request needs is read out here rather than off `self` inside the
    // task: the last mark of all is sent from `tearDownForReplacement`, moments before
    // this manager is released, and an `unowned self` reaching into a freed player is a
    // crash on the way out of a film.
    let service = actionsService
    let id = playItem.metadata.id
    let video = playItem.metadata.video
    let season = playItem.metadata.season
    // Through the outbox: a mark the server does not take is kept and sent again
    // (WatchMarkOutbox), instead of logged and lost.
    Task.detached(priority: .utility) {
      await WatchMarkOutbox.shared.send(id: id, time: Int(time), video: video, season: season, using: service)
    }
  }

  /// Pause, or the app leaving: the current position to the server now (same rules as
  /// the 30 s tick otherwise — kino.pub media only, the first 30 s never marked).
  private func markWatchPositionNow() {
    let time = player.currentTime().seconds
    guard time.isFinite, time > 0, abs(time - lastServerMarkPosition) >= 2 else { return }
    lastServerMarkPosition = 0
    saveWatchMark(time: time)
  }

  /// An external video's progress to its provider (soap4.me, `ExternalVideo.progressKey`), on
  /// the same ~30 s cadence as kino.pub's marktime, on close and at the end. Past 90 % — or
  /// at the end — the episode is reported seen, once. Values are read out before the task,
  /// as for marktime: the last report is sent while this manager is going away.
  private func reportExternalProgress(_ video: ExternalVideo, time: TimeInterval, finished: Bool) {
    guard let key = video.progressKey, time.isFinite, time > 0 else { return }
    if !finished {
      let due = lastServerMarkPosition == 0
        ? time >= Self.serverMarkInterval
        : abs(time - lastServerMarkPosition) >= Self.serverMarkInterval
      guard due else { return }
      lastServerMarkPosition = time
    }
    let duration = player.currentItem?.duration.seconds ?? 0
    let nearEnd = duration.isFinite && duration > 0 && time / duration >= 0.9
    let watched = (finished || nearEnd) && !reportedExternalWatched
    if watched { reportedExternalWatched = true }
    guard let token = WorkerImageAdminTokenStore.token else { return }
    let service = metadataService
    Task.detached(priority: .utility) {
      await service.saveExternalProgress(key: key, time: time, watched: watched, adminToken: token)
    }
  }

  /// Reaching the end marks the title watched. kino.pub derives watched status from the position
  /// reported via `marktime`, so we send one final marktime at the full duration. Locally we
  /// keep a finished tombstone (not a clear) so Home can hide a film / step a series without
  /// invalidating the rest of the Home cache.
  private func markFinished() {
    guard watchMode == .media, canReportWatching else { return }
    let duration = player.currentItem?.duration.seconds ?? 0
    guard duration.isFinite, duration > 0 else { return }
    reportedFinished = true
    AppContext.shared.localProgressStore.recordFinished(
      mediaId: playItem.metadata.id,
      duration: duration,
      season: playItem.metadata.season,
      episode: playItem.metadata.video
    )
    let service = actionsService
    let id = playItem.metadata.id
    let video = playItem.metadata.video
    let season = playItem.metadata.season
    // Simkl and Shikimori, when the viewer is signed in there (best effort).
    let isSeries = season != nil
    Task { await TrackerSync.markWatched(kinopubID: id, season: season, episode: video, isSeries: isSeries) }
    Task.detached(priority: .utility) {
      do {
        try await service.markWatch(id: id,
                                    time: Int(duration),
                                    video: video,
                                    season: season)
      } catch {
        Logger.app.error("Failed to mark finished: \(error)")
      }
    }
  }

  /// Pick up where the title was left off. There is no prompt any more: the remembered
  /// time is where playback resumes, and the transport bar's own scrubber is right there
  /// for anyone who meant to start over.
  /// True when we know which **item** is playing. An episode that reached the player
  /// without its series id would otherwise be reported under its media id, which the
  /// API answers 404 to — and would silently write onto a different title if that
  /// number happened to be a real item id.
  private var canReportWatching: Bool {
#if DEBUG
    // `-PIRATICNoWatchReports YES`: a probe run on the real account leaves no progress,
    // local or on the server (`-PIRATICPlayEpisode`).
    if UserDefaults.standard.bool(forKey: "PIRATICNoWatchReports") { return false }
#endif
    guard playItem.metadata.isResolved else {
      Logger.app.error(
        "watching skipped: unresolved item id for video=\(self.playItem.metadata.video ?? -1) season=\(self.playItem.metadata.season ?? -1)"
      )
      return false
    }
    return true
  }

  /// The server's resume point, asked for **once playback has actually started**. It used
  /// to be requested from `onAppear`, which asked the server about a title the viewer had
  /// not begun watching and often before the player had an item at all. The local half of
  /// the answer is already applied — `preparePlayback` seeds it before the first frame —
  /// so this fetch only moves the playhead when the server knows a *further* position.
  @MainActor
  func fetchWatchMark() async {
    guard watchMode == .media, canReportWatching, !didFetchWatchMark else { return }
    didFetchWatchMark = true
    // Asked to start over: the server's mark is not applied either — once. A later reload
    // resumes from what this run saved.
    guard !startsFromBeginning else {
      startsFromBeginning = false
      return
    }
    guard startsAt == nil else {
      startsAt = nil
      return
    }

    let seekGeneration = viewerSeekGeneration
    var remoteContinueTime: TimeInterval = 0
    do {
      watchMark = try await actionsService.fetchWatchMark(id: playItem.metadata.id,
                                                          video: playItem.metadata.video,
                                                          season: playItem.metadata.season)
      if let watchMark {
        remoteContinueTime = watchMark.item.videos?.first?.time
          ?? watchMark.item.seasons?.first?.episodes.first?.time
          ?? 0
      }
    } catch {
      Logger.app.error("Failed to fetch watch mark: \(error)")
    }
    // The viewer picked a place while the server was answering: theirs wins.
    guard seekGeneration == viewerSeekGeneration else { return }

    let localContinueTime = AppContext.shared.localProgressStore
      .entry(forId: playItem.metadata.id,
             season: playItem.metadata.season,
             episode: playItem.metadata.video)?
      .position ?? 0

    let best = max(remoteContinueTime, localContinueTime)
    // Watched (kino.pub's 85 %, the same rule its site marks with a tick): start over,
    // not in the credits. The runtime is the stream's now that it is ready.
    let itemDuration = player.currentItem?.duration.seconds ?? 0
    let runtime = itemDuration.isFinite && itemDuration > 0
      ? itemDuration : Double((playItem as? Episode)?.duration ?? 0)
    if WatchProgress(position: best, duration: runtime).isFinished {
      Logger.app.info("Resume at \(best)s of \(runtime)s is watched: starting from the beginning")
      return
    }
    // Re-seeking to the position playback already opened at is a visible stutter, so
    // only a genuinely different answer moves the playhead.
    let current = player.currentTime().seconds
    if best > 0, abs(best - current) > 5 {
      seek(to: best)
    }
  }

  /// Open at `seconds` — a setlist song (`PlaybackSession.start(itemID:at:)`): where
  /// `preparePlayback` opens the stream. `jump` is for this item's stream already running:
  /// it moves there now, and the server's resume point, if still to come, does not move it
  /// back. (Not on a retarget: until the new stream is prepared the old one is current.)
  func start(at seconds: TimeInterval, jump: Bool) {
    if jump {
      viewerSeekGeneration &+= 1
      if !didFetchWatchMark { startsAt = seconds }
      // Still loading (the resume question answered while the stream prepares): the item
      // fetches the new place first instead of getting ready at the old one.
      if let item = player.currentItem, item.status != .readyToPlay {
        Self.queueSeekBeforeReady(item, to: seconds)
        preSeekedResumeTime = seconds
      }
      seek(to: seconds)
    } else {
      startsAt = seconds
    }
  }

  /// A chapter picked from our Chapters list: to its start, playing.
  func playChapter(_ chapter: HLSChapters.Chapter) {
    Logger.app.info("Chapter picked at \(chapter.start)s")
    viewerSeekGeneration &+= 1
    if !didFetchWatchMark { startsAt = chapter.start }
    seek(to: chapter.start)
    player.play()
  }

  /// The chapter the playhead is in now, by its start.
  var currentChapterStart: TimeInterval? {
    let now = player.currentTime().seconds
    guard now.isFinite else { return nil }
    return playerChapters.last(where: { $0.start <= now + 0.5 })?.start
  }

  /// Seek now if the item is ready; otherwise remember the time until `readyToPlay`.
  /// Seeking a not-yet-ready (or not-yet-set) item is silently dropped.
  private func seek(to time: TimeInterval) {
    pendingResumeTime = time
    applyPendingSeekIfPossible()
  }

  /// `AVPlayerItem.seek(to:)` without a completion is the one seek an item takes before it
  /// is ready (the completion variant throws then); it is deprecated, nothing replaces it.
  private static func queueSeekBeforeReady(_ item: AVPlayerItem, to seconds: TimeInterval) {
    item.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
  }

  private func applyPendingSeekIfPossible() {
    guard let time = pendingResumeTime else { return }
    // Already where it opened (`queueSeekBeforeReady`): a second, exact seek would refetch
    // the segment for a few seconds' difference.
    if let queued = preSeekedResumeTime, queued == time,
       let current = player.currentItem?.currentTime().seconds, current.isFinite,
       abs(current - time) < 15 {
      pendingResumeTime = nil
      preSeekedResumeTime = nil
      return
    }
    let seekTime = CMTime(seconds: time, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
    if player.currentItem?.status == .readyToPlay {
      player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero)
      pendingResumeTime = nil
      seekObservation?.invalidate()
      seekObservation = nil
      return
    }
    guard player.currentItem != nil, seekObservation == nil else { return }
    seekObservation = player.currentItem?.observe(\.status, options: [.new]) { @Sendable [weak self] item, _ in
      guard item.status == .readyToPlay else { return }
      DispatchQueue.main.async {
        self?.applyPendingSeekIfPossible()
      }
    }
  }

  // MARK: - Title / subtitle

  /// The film or series name for the transport bar's info panel. The `PlayableItem`
  /// protocol doesn't carry a display name, so we recover it from the concrete type —
  /// the only place the name actually lives.
  var displayTitle: String? {
    if let video = playItem as? ExternalVideo {
      return video.displayTitle.isEmpty ? nil : video.displayTitle
    }
    if let variant = playItem as? PlaybackVariant {
      // Concert / multi-video parts: show line + part title (KP-35). Empty here was the
      // blank macOS window title when Play handed the player a `PlaybackVariant`.
      let show = variant.movieTitle.trimmingCharacters(in: .whitespacesAndNewlines)
      let part = variant.name
      switch (show.isEmpty, part) {
      case (false, let part?):
        return part.caseInsensitiveCompare(show) == .orderedSame ? show : "\(show) — \(part)"
      case (false, nil):
        return show
      case (true, let part?):
        return part
      case (true, nil):
        return nil
      }
    }
    if let media = playItem as? MediaItem {
      let name = media.localizedTitle
      return name.isEmpty ? nil : name
    }
    if let download = playItem as? DownloadMeta {
      return download.localizedTitle.isEmpty ? nil : download.localizedTitle
    }
    if let channel = playItem as? TVChannel {
      return liveProgram?.displayTitle ?? (channel.title.isEmpty ? nil : channel.title)
    }
    if let episode = playItem as? Episode {
      // macOS window title / transport: S/E + name, not the bare series title (KP-35).
      let line = EpisodeText(season: episode.seasonNumber,
                             number: episode.number,
                             name: EpisodeTitle.meaningful(episode.title))
        .formatted(.medium)
      if !line.isEmpty { return line }
      if let seriesTitle = episode.seriesTitle, !seriesTitle.isEmpty { return seriesTitle }
      return episode.fixedTitle
    }
    return nil
  }

}

#if os(iOS) || os(visionOS) || os(tvOS)

// MARK: - Now Playing metadata

/// `AVPlayerItem.externalMetadata` feeds the system player's info panel (tvOS), the
/// iOS 12.2+ system player / Control Center / lock screen, and AirPlay — everywhere but
/// macOS, which has no `externalMetadata` and carries the title on the window title bar
/// instead (see the customization-surface table in player-and-media.md).
///
/// **What goes in is decided elsewhere.** `PlaybackMediaContext` gathers the sources,
/// `MediaAggregator` merges them, `MediaContext` decides what an episode borrows from its
/// show, `PlayerInfo` projects that onto Apple's fields. This only stamps the result:
/// first with what kino.pub already told us, again as each enrichment answers.
@MainActor
extension PlayerManager {

  func configureExternalMetadata() {
    guard let item = player.currentItem else {
      Logger.app.warning("Info panel skipped: no current item when metadata was configured")
      return
    }
    metadataEnrichmentTask?.cancel()
    externalMetadataContext = nil
    externalMetadataArtwork = nil
    externalMetadataArtworkURL = nil
    // A channel is its name and nothing else. Its id is not a title's id, so asking the
    // title sources (or the progress store) about it would describe some other item.
    if watchMode == .live {
      item.externalMetadata = liveChannelMetadata()
#if os(tvOS)
      releaseContentTabs()
#endif
      return
    }
    let title = titleContext
    let isTrailer = watchMode == .trailer
#if DEBUG
    if let delay = DebugLaunch.slowInfo {
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(delay))
        guard let self, self.player.currentItem === item else { return }
        self.stamp(PlaybackMediaContext.draft(playing: self.playItem, title: title, isTrailer: isTrailer),
                   on: item)
      }
      return
    }
#endif
    stamp(PlaybackMediaContext.draft(playing: playItem, title: title, isTrailer: isTrailer),
          on: item)
    enrichExternalMetadata(title: title, isTrailer: isTrailer, on: item)
  }

  /// The info panel of a live channel: its name as the title.
  private func liveChannelMetadata() -> [AVMetadataItem] {
    let name = (playItem as? TVChannel)?.title ?? ""
    guard !name.isEmpty else { return [] }
    func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
      let item = AVMutableMetadataItem()
      item.identifier = identifier
      item.value = value as NSString
      item.extendedLanguageTag = "und"
      return item
    }
    guard let program = liveProgram else { return [item(.commonIdentifierTitle, name)] }
    // The programme is the title, the channel and its hours the line under it.
    var items = [item(.commonIdentifierTitle, program.displayTitle),
                 item(.iTunesMetadataTrackSubTitle, liveSubtitle ?? name)]
    // The guide's synopsis fills Info's description, as a film's plot does.
    if let summary = program.summary {
      items.append(item(.commonIdentifierDescription, summary))
    }
#if os(tvOS)
    // The transport bar's live time span. Without it tvOS guesses the span from the
    // stream's own clock, and the times jump as the window slides. Public AVKit, tvOS only:
    // https://developer.apple.com/documentation/avkit/avkit-metadata-identifiers
    func date(_ identifier: String, _ value: Date) -> AVMetadataItem {
      let item = AVMutableMetadataItem()
      item.identifier = AVMetadataIdentifier(rawValue: identifier)
      item.value = value as NSDate
      item.extendedLanguageTag = "und"
      return item
    }
    items.append(date(AVKitMetadataIdentifierExactStartDate, program.start))
    items.append(date(AVKitMetadataIdentifierExactEndDate, program.stop))
#endif
    return items
  }

  private func stamp(_ draft: MediaContextDraft, on item: AVPlayerItem) {
    guard let context = MediaAggregator.merge(draft) else {
      Logger.app.warning("Info panel skipped: nothing is known about item \(self.playItem.id)")
#if os(tvOS)
      releaseContentTabs()
#endif
      return
    }
    externalMetadataContext = context
    restampExternalMetadata(on: item)
#if os(tvOS)
    releaseContentTabs()
#endif
#if os(tvOS)
    // Go to *Show* or *Movie* is the context's answer, so the buttons follow it.
    rebuildInfoViewActions()
#endif
    attachArtworkIfNeeded(to: item)
  }

  private func restampExternalMetadata(on item: AVPlayerItem) {
    guard let context = externalMetadataContext else { return }
    let info = PlayerInfo(context: context)
    var metadata = info.metadataItems()
    if let externalMetadataArtwork {
      metadata.append(externalMetadataArtwork)
    }
    item.externalMetadata = metadata
    // An unmapped genre still shows under the source's own name; the log is how the
    // genre table learns about it.
    let unmapped = context.genres.filter { !$0.isMapped }.map(\.id).joined(separator: ",")
    Logger.app.info(
      "Info panel stamped: title=\(info.title ?? "nil", privacy: .public) subtitle=\(info.subtitle ?? "nil", privacy: .public) genre=\(info.genre ?? "nil", privacy: .public) rating=\(info.contentRating ?? "nil", privacy: .public) date=\(info.creationDate ?? "nil", privacy: .public) items=\(metadata.count) unmappedGenres=\(unmapped, privacy: .public)"
    )
  }

  /// The lists a playback can start from (Continue Watching, search, bookmarks) carry a
  /// title and posters and nothing else, so a thin title is filled first from one light
  /// `nolinks` details call; then the enrichment sources are asked about the title, the
  /// season and the episode. Each answer re-stamps in place; the title never flickers.
  private func enrichExternalMetadata(title: MediaItem?, isTrailer: Bool, on item: AVPlayerItem) {
    let id = playItem.metadata.id
    let needsDetails = watchMode == .media && title?.plot.isEmpty != false
    metadataEnrichmentTask = Task { [weak self] in
      guard let self else { return }
      var title = title
      if needsDetails {
        do {
          title = try await self.contentService.fetchDetails(for: String(id),
                                                             excludeLinks: true).item
        } catch {
          guard !Task.isCancelled else { return }
          Logger.app.debug("Info panel details skipped: \(error.localizedDescription)")
        }
      }
      guard !Task.isCancelled else { return }
      let known = title
      let (draft, enrichment) = await MainActor.run {
        (PlaybackMediaContext.draft(playing: self.playItem, title: known, isTrailer: isTrailer),
         PlaybackMediaContext.enrichment(playing: self.playItem, title: known, isTrailer: isTrailer))
      }
      if needsDetails, known != nil {
        await MainActor.run {
          guard self.player.currentItem === item else { return }
          self.stamp(draft, on: item)
        }
      }
      guard let enrichment else { return }
      let enriched = await PlaybackMediaContext.enrich(draft, with: enrichment,
                                                       service: self.metadataService)
      guard !Task.isCancelled else { return }
      await MainActor.run {
        guard self.player.currentItem === item else { return }
        self.stamp(enriched, on: item)
      }
    }
  }

  /// **The item this playback belongs to** — the film itself, or the series an episode
  /// came from. An `Episode` carries none of its parent's facts, so reading only
  /// `playItem as? MediaItem` left every series with a title, a "Season 2, Episode 5" line
  /// and an otherwise empty panel: no description, no genres, no artwork.
  ///
  /// The series is already on hand: the page the viewer came through cached it, which is
  /// the same snapshot `PlaybackSession` reads to decide which dub to open with.
  private var titleContext: MediaItem? {
    (playItem as? MediaItem)
      ?? AppContext.shared.localProgressStore.snapshot(for: playItem.metadata.id)
  }

  /// Downloads the best picture the context offers — and again only when a later stamp
  /// offers a better one, such as TMDB's still for an episode kino.pub had no frame for.
  private func attachArtworkIfNeeded(to item: AVPlayerItem) {
    guard let candidates = externalMetadataContext?.artworkCandidates,
          let best = candidates.first,
          best != externalMetadataArtworkURL else { return }
    externalMetadataArtworkURL = best
    Task { [weak self] in
      await self?.attachArtwork(from: candidates, to: item)
    }
  }

  /// Walks the candidates until one loads.
  private func attachArtwork(from candidates: [URL], to item: AVPlayerItem) async {
    let wanted = candidates.first
    for url in candidates {
      do {
        let (data, _) = try await URLSession.shared.data(from: url)
        guard !data.isEmpty else { continue }
        let artwork = PlayerInfo.artworkItem(data)
        await MainActor.run {
          // The stream may have been left, or a better picture asked for, meanwhile.
          guard self.player.currentItem === item,
                self.externalMetadataArtworkURL == wanted else { return }
          self.externalMetadataArtwork = artwork
          self.restampExternalMetadata(on: item)
        }
        return
      } catch {
        Logger.app.debug("Player artwork skipped: \(error.localizedDescription)")
      }
    }
  }
}

#endif

// MARK: - Track selection

/// **The tracks are chosen the same way on every platform**, and rendered by the system
/// player on every platform too. tvOS keeps its sidecar overlay and transport-bar menu
/// compiled — parked behind `FeatureFlags.tvOSSidecarSubtitles` for the dual-subtitle
/// stage they were built for.
@MainActor
extension PlayerManager {

  // MARK: Audio

  /// AVFoundation's own default is "first rendition in the system language", which on a
  /// kino.pub HLS stream lands on an arbitrary Russian dub. We wait for the renditions to
  /// publish, then pick a good one — or the user's remembered pick — instead.
  ///
  /// **On every platform.** This was tvOS-only, which left the iPhone and the Mac with
  /// whatever the master marked `DEFAULT` and a per-season memory that never applied.
  private func configureDefaultAudioWhenReady() {
    guard watchMode == .media, let item = player.currentItem else { return }
    if item.status == .readyToPlay {
      applyAudibleGroup(from: item)
      return
    }
    audioReadyObservation?.invalidate()
    let generation = selectionGeneration
    audioReadyObservation = item.observe(\.status, options: [.new]) { @Sendable [weak self] item, _ in
      guard item.status == .readyToPlay else { return }
      DispatchQueue.main.async {
        // Invalidating the observation does not cancel a block already queued.
        guard let self, self.selectionGeneration == generation else { return }
        self.applyAudibleGroup(from: item)
      }
    }
  }

  private func applyAudibleGroup(from item: AVPlayerItem) {
    guard audibleGroup == nil else { return }
    let generation = selectionGeneration
    Task { @MainActor in
      guard self.audibleGroup == nil else { return }
      guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) else {
        // No audio renditions to choose among: the subtitles kept while the item loaded
        // still have to be applied now that it is ready.
        guard self.selectionGeneration == generation else { return }
        self.applyPendingLegibleGroup(on: item)
        return
      }
      // Before anything ranks or logs a dub by name.
      await RenditionNames.load(group)
      // The awaits outlive a stream that was replaced meanwhile.
      guard self.player.currentItem === item,
            self.selectionGeneration == generation,
            self.audibleGroup == nil else { return }
      self.audibleGroup = group

      if !self.didChooseDefaultAudio {
        self.didChooseDefaultAudio = true
        let menu = self.audioMenu(from: group)
        // What this episode offered, recorded whether or not anything is chosen: a dub
        // that shows up later is only distinguishable from one being declined if we know
        // which menus have already been seen.
        self.trackPreferences.noteMenu(menu, in: self.trackScopes)

        let refreshed = self.refreshPlan(audioMenu: menu)
        let chosen = refreshed.decision.audio.flatMap { self.option(for: $0, in: group) }
        if let chosen {
          item.select(chosen, in: group)
        }
        self.audioPicks.request(chosen.flatMap { self.audioSignature(for: $0, in: group) })
        self.logAudioMenu(group, chosen: chosen, decision: refreshed.decision)
        // The subtitles may have been decided before the dub was — the legible group often
        // loads first — and "with foreign audio" depends on which dub won. This is the
        // item's first apply (a pick from before a reload is in the ledger, which the plan
        // reads), so it does not wait on `latestPick`.
        self.applyPendingLegibleGroup(on: item)
      }
#if os(tvOS)
      // The transport-bar checkmarks are tvOS chrome; the selection above is not.
      self.rebuildTransportBarMenus()
#endif
    }
  }

  /// How the renditions in front of the player are named: ours when the master went
  /// through the relabelling loader, the CDN's otherwise.
  /// The relabel ran only with the flag on: a master that goes through the loader just for
  /// external subtitles keeps the names it was delivered with.
  private var isMasterRelabeled: Bool {
    masterLoader != nil && FeatureFlags.rewritesStreamTrackMenus
  }

  private var renditionNaming: AudioRenditions.Naming {
    isMasterRelabeled ? .apiLabels : .asDelivered
  }

  /// Matching rules and their reasons live in `AudioRenditions`, where they are covered by
  /// tests that need no asset.
  private func option(for track: AudioTrackInfo,
                      in group: AVMediaSelectionGroup) -> AVMediaSelectionOption? {
    AudioRenditions.rendition(for: track, in: group.options, apiTracks: playItem.audioTracks,
                              naming: renditionNaming)
  }

  private func audioSignature(for option: AVMediaSelectionOption,
                              in group: AVMediaSelectionGroup) -> AudioTrackSignature? {
    guard let index = group.options.firstIndex(where: { $0 == option }) else { return nil }
    return AudioRenditions.signature(forRenditionAt: index, in: group.options,
                                     apiTracks: playItem.audioTracks, naming: renditionNaming)
  }

  /// The audio track showing right now, whether we auto-picked it or the user chose it in
  /// the system picker. Read off the item's live selection rather than tracked by us.
  private var currentAudioOption: AVMediaSelectionOption? {
    guard let item = player.currentItem, let group = audibleGroup else { return nil }
    return item.currentMediaSelection.selectedMediaOption(in: group)
  }

  private var currentAudioSignature: AudioTrackSignature? {
    guard let option = currentAudioOption, let group = audibleGroup else { return nil }
    return audioSignature(for: option, in: group)
  }

  /// What the episode opened with, counted as a play once it has been watched long enough.
  /// A pick of the viewer's own is not counted here — `noteViewerPicks` records it the
  /// moment it is made.
  ///
  /// **Weight is episodes watched, not picker opens**, so nothing is written until the
  /// episode passes the same floor Continue Watching uses to admit a card — a title
  /// sampled for a minute has not taught us anything. Switching dubs mid-episode writes
  /// the new one too; one episode can therefore contribute a unit to two dubs, which
  /// costs a little precision and keeps the switch meaningful for the next episode.
  func persistAudioSelectionIfNeeded(at position: TimeInterval) {
    guard watchMode == .media,
          position >= WatchProgress.enterContinueWatchingSeconds,
          let option = currentAudioOption,
          let group = audibleGroup else { return }
    let scopes = trackScopes
    guard !scopes.isEmpty,
          let signature = audioSignature(for: option, in: group),
          signature != recordedAudioSignature else { return }
    recordedAudioSignature = signature
    trackPreferences.recordAudio(signature, in: scopes)
  }


  // MARK: Subtitles the system player renders

  /// Carry the resolver's subtitle answer to the master's own renditions, and remember the
  /// group so a later pick can be read back.
  ///
  /// `nil` selects nothing, which is what a remembered "off" means and also the honest
  /// answer when this master carries no rendition of the decided language.
  func applyLegibleGroup(from item: AVPlayerItem, group: AVMediaSelectionGroup) {
    legibleGroup = group
    let options = playableOptions(in: group, of: item)
    legibleOptions = options
    guard watchMode == .media else {
      item.select(nil, in: group)
      return
    }
    // The master's renditions are the menu, not the API's list, which can be short or
    // empty (`SubtitleRenditions.catalog`). Decided again from them — with the audio menu
    // the dub was chosen from, when it is known already.
    let fromMaster = SubtitleRenditions.catalog(options)
    if !fromMaster.isEmpty {
      if fromMaster.count != subtitleTracks.count {
        Logger.app.info(
          "tracks · subtitles item=\(self.playItem.id) api=\(self.subtitleTracks.count) master=\(fromMaster.count) — deciding from the master"
        )
      }
      subtitleTracks = fromMaster
      primaryTrack = refreshPlan(audioMenu: audibleGroup.map { audioMenu(from: $0) }).decision.subtitle
    }
    let index = primaryTrack.flatMap {
      SubtitleRenditions.renditionIndex(for: $0, among: subtitleTracks, in: options)
    }
    if primaryTrack != nil, index == nil {
      Logger.app.debug("No rendition for the decided subtitle track; opening without subtitles")
    }
    item.select(index.map { options[$0] }, in: group)
    subtitlePicks.request(index.flatMap {
      SubtitleRenditions.track(forRenditionAt: $0, among: options, in: subtitleTracks)
    }.map(SubtitleChoiceSignature.init) ?? .off)
    logSubtitleMenu(group, chosenIndex: index.flatMap { chosen in
      group.options.firstIndex { $0 === options[chosen] }
    })
  }

  /// **A download plays only what was downloaded.** The master inside a `.movpkg` still
  /// lists every rendition the stream had, and selecting one that is not on disk does
  /// nothing visible: the menu reads Off while AVFoundation falls back to the forced
  /// track of the dub (Russian signage over a film, 2026-11-16). On a download the
  /// choice is made among `AVAssetCache`'s options; a stream from the network keeps all.
  private func playableOptions(in group: AVMediaSelectionGroup,
                               of item: AVPlayerItem) -> [AVMediaSelectionOption] {
    guard let cache = (item.asset as? AVURLAsset)?.assetCache else { return group.options }
    let cached = cache.mediaSelectionOptions(in: group)
    guard !cached.isEmpty else { return group.options }
    // Keep the group's order, which is what the menu and the logs count by.
    return group.options.filter { option in cached.contains { $0 == option } }
  }

  // MARK: What the menus hold

  /// Both menus as AVFoundation hands them over, one line per option — what the system
  /// picker is built from, what each option paired with, and which one we selected. The
  /// check for `FeatureFlags.rewritesStreamTrackMenus`: whether the CDN's master lists a
  /// dub once per quality, and how AVKit names what the CDN wrote. `.public` because a
  /// TestFlight build on a TV is where this gets read, and track names are not private.
  private func logAudioMenu(_ group: AVMediaSelectionGroup,
                            chosen: AVMediaSelectionOption?,
                            decision: TrackDecision) {
    let options = group.options
    let paired = playItem.audioTracks.isEmpty
      ? [AudioTrackInfo?](repeating: nil, count: options.count)
      : AudioRenditions.pairing(options, apiTracks: playItem.audioTracks, naming: renditionNaming)
    let naming = isMasterRelabeled ? "relabelled" : "as delivered"
    let picked = chosen.flatMap { option in options.firstIndex { $0 === option } }.map { "#\($0)" } ?? "none"
    Logger.app.info(
      "tracks · audio item=\(self.playItem.id) master=\(naming, privacy: .public) api=\(self.playItem.audioTracks.count) options=\(options.count) picked=\(picked, privacy: .public) reason=\(decision.audioReason.rawValue, privacy: .public)"
    )
    for (index, option) in options.enumerated() {
      let row = paired[index].map(AudioTracks.baseLabel) ?? "—"
      Logger.app.info(
        "tracks · audio #\(index) name=\"\(option.kinopubTrackName, privacy: .public)\" display=\"\(option.displayName, privacy: .public)\" lang=\(option.renditionLanguageCode, privacy: .public) ↔ \(row, privacy: .public)"
      )
    }
  }

  private func logSubtitleMenu(_ group: AVMediaSelectionGroup, chosenIndex: Int?) {
    let picked = chosenIndex.map { "#\($0)" } ?? "none"
    Logger.app.info(
      "tracks · subtitles item=\(self.playItem.id) options=\(group.options.count) picked=\(picked, privacy: .public) decided=\(self.primaryTrack?.displayName ?? "off", privacy: .public) reason=\(self.plan.decision.subtitleReason.rawValue, privacy: .public) mode=\(PlaybackLanguagePreferences.subtitleMode.rawValue, privacy: .public)"
    )
    for (index, option) in group.options.enumerated() {
      Logger.app.info(
        "tracks · subtitles #\(index) name=\"\(option.kinopubTrackName, privacy: .public)\" display=\"\(option.displayName, privacy: .public)\" lang=\(option.renditionLanguageCode, privacy: .public) forced=\(option.isForcedRendition) sdh=\(option.isCaptioningRendition)"
      )
    }
  }

  /// The subtitle the system player shows now, in our terms. `nil` when there is nothing
  /// to read: an item that offered no subtitles (it teaches nothing), the sidecar mode
  /// (its pick is recorded in our own menu), or a rendition we cannot name.
  private var currentSubtitleSignature: SubtitleChoiceSignature? {
#if os(tvOS)
    if FeatureFlags.tvOSSidecarSubtitles { return nil }
#endif
    guard !subtitleTracks.isEmpty,
          let item = player.currentItem,
          let group = legibleGroup else { return nil }
    let options = legibleOptions.isEmpty ? group.options : legibleOptions
    guard let selected = item.currentMediaSelection.selectedMediaOption(in: group) else {
      return .off
    }
    // `==` (isEqual), not identity: each load of the group hands out new option objects,
    // and a download's options come from its asset cache.
    guard let index = options.firstIndex(where: { $0 == selected }),
          let track = SubtitleRenditions.track(forRenditionAt: index,
                                               among: options,
                                               in: subtitleTracks) else { return nil }
    return SubtitleChoiceSignature(track)
  }

  // MARK: The viewer's own picks

  private func observeMediaSelection(of item: AVPlayerItem) {
    if let mediaSelectionObserver {
      NotificationCenter.default.removeObserver(mediaSelectionObserver)
    }
    mediaSelectionObserver = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.noteViewerPicks()
      }
    }
  }

  /// **A pick in the system menu is what the next episode opens with.** Whatever the
  /// player shows that is not what it opened with — and not the pick already written — is
  /// the viewer's choice, recorded at once as one (`TrackPreferenceLedger.audioLadder`).
  ///
  /// Called from the selection-change notification, from the tick as a fallback, and on
  /// tear-down, so a pick made seconds before *Episodes* or Up Next still counts.
  func noteViewerPicks(settling: Bool = false) {
    // While the item loads, AVFoundation selects and drops renditions by itself, with
    // automatic criteria off or not; none of that is the viewer.
    guard watchMode == .media, player.currentItem?.status == .readyToPlay else { return }
    if let pick = audioPicks.observe(currentAudioSignature, settling: settling) {
      viewerPicked(audio: pick)
    }
    if let pick = subtitlePicks.observe(currentSubtitleSignature, settling: settling) {
      viewerPicked(subtitle: pick)
    }
  }

  /// Written to every scope at once, and it also stands for this playback's one play, so
  /// the tick does not count it again.
  func viewerPicked(audio signature: AudioTrackSignature) {
    let scopes = trackScopes
    guard !scopes.isEmpty else { return }
    audioPicks.picked(signature)
    recordedAudioSignature = signature
    trackPreferences.recordAudio(signature, in: scopes, picked: true)
    Logger.app.info("tracks · picked audio item=\(self.playItem.id) \(signature.displayLabel, privacy: .public)")
    // Switching from the dub to the original is when "with foreign audio" should bring
    // the subtitles up — unless the viewer already chose subtitles in this playback.
    if let item = player.currentItem {
      redecideSubtitlesAfterAudio(on: item)
    }
  }

  /// The legible group kept while the item loaded (`pinMediaSelection`), applied now that
  /// it is ready.
  private func applyPendingLegibleGroup(on item: AVPlayerItem) {
    guard watchMode == .media, player.currentItem === item, let group = legibleGroup else { return }
#if os(tvOS)
    if FeatureFlags.tvOSSidecarSubtitles { return }
#endif
    applyLegibleGroup(from: item, group: group)
  }

  /// Apply the subtitle decision again now that the dub is known, as long as the viewer
  /// has not picked subtitles themselves in this playback (their pick always stands).
  private func redecideSubtitlesAfterAudio(on item: AVPlayerItem) {
    guard watchMode == .media,
          player.currentItem === item,
          subtitlePicks.latestPick == nil,
          let group = legibleGroup else { return }
#if os(tvOS)
    if FeatureFlags.tvOSSidecarSubtitles { return }
#endif
    applyLegibleGroup(from: item, group: group)
  }

  func viewerPicked(subtitle signature: SubtitleChoiceSignature) {
    let scopes = trackScopes
    guard !scopes.isEmpty else { return }
    subtitlePicks.picked(signature)
    recordedSubtitleSignature = signature
    trackPreferences.recordSubtitle(signature, in: scopes, picked: true)
    Logger.app.info("tracks · picked subtitles item=\(self.playItem.id) \(signature.displayLabel, privacy: .public)")
  }
}

#if os(tvOS)

// MARK: - tvOS transport bar

@MainActor
extension PlayerManager {

  /// Hand the system player screen everything it needs: the title/subtitle for the info
  /// panel. Called from the `UIViewControllerRepresentable` once AVKit has made the
  /// controller.
  func attach(to controller: AVPlayerViewController) {
    playerViewController = controller
    // Assume chrome is up until the transport-bar delegate says otherwise — auto-Skip
    // must not fire before Skip itself can be on screen.
    transportBarVisible = true
    transportMenuActive = false
    skipCountdownSuspended = true
    // A trailer's Info shows its running time, which says nothing useful about the title
    // and reads as the film's own length. AVKit has no switch for that one line, so the
    // Info panel goes for trailers (Sasha, 2026-11-03) until there is a way to hide it;
    // Settings > Diagnostics «Info panel on trailers» brings it back.
    controller.playbackControlsIncludeInfoViews =
      watchMode != .trailer || FeatureFlags.trailerInfoPanel
    configureExternalMetadata()
    if FeatureFlags.tvOSSidecarSubtitles {
      hideSystemSubtitlePicker(on: controller)
    }
    if player.currentItem != nil {
      configureDefaultAudioWhenReady()
    }
    rebuildTransportBarMenus()
    rebuildInfoViewActions()
    rebuildContentTabs()
  }

  /// The HLS legible group makes AVKit draw its own Subtitles control, so in sidecar mode
  /// the transport bar would show two — ours (dual tracks + sidecar SRT) and the system's.
  /// Emptying the allowed-languages list removes the system one. Only called with
  /// `FeatureFlags.tvOSSidecarSubtitles` on; off, the system picker is the picker.
  private func hideSystemSubtitlePicker(on controller: AVPlayerViewController) {
    controller.allowedSubtitleOptionLanguages = []
  }

  // MARK: Menus

  /// The dual-subtitle menu — parked with the rest of the sidecar machinery: with
  /// `FeatureFlags.tvOSSidecarSubtitles` off there is no custom menu, and the system's
  /// own Subtitles control is the only one.
  ///
  /// `UIMenu` is immutable, so tracking the current pick means handing AVKit a
  /// freshly-built array every time anything changes.
  func rebuildTransportBarMenus() {
    guard let controller = playerViewController else { return }
    guard FeatureFlags.tvOSSidecarSubtitles else {
      controller.transportBarCustomMenuItems = []
      return
    }
    var items: [UIMenuElement] = []
    if let subtitles = subtitlesMenu() { items.append(subtitles) }
    controller.transportBarCustomMenuItems = items
  }

  private func subtitlesMenu() -> UIMenu? {
    guard canChooseSubtitles else { return nil }
    let first = UIMenu(title: "First subtitles".localized,
                       options: .singleSelection,
                       children: subtitleActions(current: primaryTrack) { [weak self] track in
                         self?.select(primary: track)
                       })
    let second = UIMenu(title: "Second subtitles".localized,
                        options: .singleSelection,
                        children: subtitleActions(current: secondaryTrack) { [weak self] track in
                          self?.select(secondary: track)
                        })
    return UIMenu(title: "Subtitles".localized,
                  image: UIImage(systemName: "captions.bubble"),
                  children: [first, second])
  }

  private func subtitleActions(current: SubtitleTrack?,
                               pick: @escaping @MainActor (SubtitleTrack?) -> Void) -> [UIAction] {
    let off = UIAction(title: "Off".localized,
                       state: current == nil ? .on : .off) { _ in pick(nil) }
    let tracks = subtitleTracks.map { track in
      UIAction(title: track.displayName,
               state: current == track ? .on : .off) { _ in pick(track) }
    }
    return [off] + tracks
  }

}

#endif

#if os(tvOS)

// MARK: - Up Next (system content proposal)

@MainActor
extension PlayerManager {

  /// System Up Next: near the credits AVKit presents its own panel offering the next
  /// episode — title, the episode's still, a countdown. Accepting it is answered by the
  /// player controller's delegate (`TVVideoPlayer`), which swaps the stream in place;
  /// rejecting pops the player. No `AVContentProposalViewController` of ours — the
  /// stock panel draws everything.
  ///
  /// Only installed when Settings would auto-play (`PlaybackEnd`); a movie, a season
  /// finale (unless "continue to next season" is on), or auto-play off means no
  /// proposal — the stream ending dismisses instead.
  func installNextEpisodeProposal(on item: AVPlayerItem) {
    guard watchMode == .media else { return }
    let series = AppContext.shared.localProgressStore.snapshot(for: playItem.metadata.id)
    guard case .playNext(let next) = PlaybackEnd.action(playing: playItem, series: series,
                                                        policy: PlaybackPreferences.policy)
    else { return }
    pendingNextEpisode = next
    rebuildContentTabs()

    // The panel appears near the credits (`upNextLeadTime`) — later than the point the
    // episode already counts as watched. An unknown runtime leaves the API default: the
    // very end of the item.
    let duration = Double((playItem as? Episode)?.duration ?? 0)
    // Credits that run to the end, when the skip times know them: the next episode is
    // offered as they start, in place of a Skip that jumped to the end (Sasha, 2026-11-10).
    let creditsStart = skipSegments.flatMap {
      PlaybackSkip.closingCreditsStart(in: $0, durationSeconds: skipDurationSeconds)
    }
    let transition: CMTime
    if let creditsStart {
      transition = CMTime(seconds: creditsStart, preferredTimescale: 600)
    } else if duration > 0 {
      transition = CMTime(seconds: duration - WatchProgress.upNextLeadTime(forDuration: duration),
                          preferredTimescale: 600)
    } else {
      transition = .indefinite
    }

    let label = EpisodeText(season: next.seasonNumber, number: next.number)
      .text(for: .continueWatchingCard)
    var parts = [label, next.seriesTitle].compactMap { $0 }
    if !next.title.isEmpty { parts.append(next.title) }
    let title = parts.isEmpty ? next.fixedTitle : parts.joined(separator: " — ")
    let imageURL = next.thumbnail.isEmpty ? nil : URL(string: next.thumbnail)

    Task { [player] in
      // The still rides along when it loads in time; the panel must not wait on it.
      var image: UIImage?
      if let imageURL,
         let (data, _) = try? await URLSession.shared.data(from: imageURL) {
        image = UIImage(data: data)
      }
      let proposal = AVContentProposal(contentTimeForTransition: transition,
                                       title: title,
                                       previewImage: image)
      // A visible countdown then auto-accept, as the stock kino.pub app behaves.
      proposal.automaticAcceptanceInterval = 10
      // The stream may have ended (or been replaced) while the still was loading.
      guard player.currentItem === item else { return }
      item.nextContentProposal = proposal
    }
  }
}

// MARK: - Tab platter

/// The platter under the player's tile tabs, matched to the one AVKit draws under Info.
///
/// **Apple API limitation:** AVKit reads none of this out — the Info platter's frame and
/// corners were measured off simulator shots: 1760 wide on the strip's margins, corners
/// ≈ 46 pt. Re-measure on the next SDK.
enum PlayerTabPlatter {
  static let cornerRadius: CGFloat = 46
  /// The panel is as tall as its tallest tab, and Info lays its own platter out in it: at
  /// this height Info's platter and ours coincide, 14 pt under the tab's top and 250 pt
  /// tall, and the strip stands still between the three tabs (tvOS 27.2 and 26.5, 2026-10-21).
  static let height: CGFloat = 263
  static let top: CGFloat = 14
  static let platterHeight: CGFloat = 250
  /// The same air on every side of the tiles, and half the page's gutter between them
  /// (Sasha, 2026-10-21). With no line under the tiles, the tile is the platter less that
  /// air above and below; past the side inset a scrolled rail shows `inset − spacing` of
  /// the tile before, and the row runs on past the trailing edge.
  static let inset: CGFloat = 40
  static let spacing: CGFloat = TVHIGGrid.gutter / 2
  static var tileRun: TVUIKitMediaItemRail.TileRun {
    .init(height: platterHeight - inset * 2, spacing: spacing, inset: inset)
  }
}

/// The tab `railTab` builds: the platter, and the rail centred on it. UIKit, not a SwiftUI
/// stack: a hosted rail sizes itself to its row (a title's bottom gap included) and SwiftUI
/// centred that taller row in the frame, so the stills sat on the platter's top edge.
///
/// One fixed `preferredContentSize`, never derived from content: AVKit re-measures a tab
/// each time it shows it, and a hosted tab grew on every re-entry (`PlayerUpNextTabUITests`).
final class PlayerRailTab: UIViewController {

  /// How the tiles sit in the tab (`FeatureFlags.playerTabsPlatter`, an experiment).
  enum Style {
    /// On a glass platter matched to Info's, the same air all round (`PlayerTabPlatter.tileRun`).
    case platter
    /// Home's still row as it is, over the video: edge to edge across the screen, its
    /// first tile on the page margin — which is the tab strip's — four columns, the page
    /// gutter, no line under the tiles, no platter. The tile before the one the row opens on
    /// shows in the margin, as do the ones after the last that fits, the way the Apple TV
    /// app's own Chapters and Continue Watching run to the screen's edges (Sasha, 2026-10-21).
    case open

    static var current: Style { FeatureFlags.playerTabsPlatter ? .platter : .open }
  }

  /// Home's still row (`MainView.stillColumns`) — the same tiles, on the same margin.
  static let openColumns = 4
  static var openSideInset: CGFloat { TVHIGGrid.sideInset }

  private let style: Style
  private let platter = UIHostingController(rootView: AnyView(Color.clear.piraticPlayerGlass(
    in: RoundedRectangle(cornerRadius: PlayerTabPlatter.cornerRadius, style: .continuous))))
  private let rail: UIHostingController<TVUIKitMediaItemRail>
  private var railTop: NSLayoutConstraint?
  private var railHeight: NSLayoutConstraint?
  private var railLeading: NSLayoutConstraint?
  private var railTrailing: NSLayoutConstraint?

  init(rail: TVUIKitMediaItemRail, style: Style) {
    self.style = style
    self.rail = UIHostingController(rootView: rail)
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var preferredContentSize: CGSize {
    get { CGSize(width: 0, height: PlayerTabPlatter.height) }
    set {}
  }

  /// The platter: Info's frame inside the tab, and the shape that clips the rail — a tile
  /// scrolled past the side shows a sliver.
  private let box = UIView()

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    box.translatesAutoresizingMaskIntoConstraints = false
    box.layer.cornerRadius = style == .platter ? PlayerTabPlatter.cornerRadius : 0
    box.layer.cornerCurve = .continuous
    // `.open` runs past the tab's sides, to the screen's.
    box.clipsToBounds = style == .platter
    view.clipsToBounds = style == .platter
    view.addSubview(box)
    let children: [UIViewController] = style == .platter ? [platter, rail] : [rail]
    for child in children {
      addChild(child)
      child.view.translatesAutoresizingMaskIntoConstraints = false
      child.view.backgroundColor = .clear
      box.addSubview(child.view)
      child.didMove(toParent: self)
    }
    platter.sizingOptions = []
    rail.sizingOptions = []
    // The panel reaches into the screen's bottom safe area; hosted content left it out and
    // the glass stopped 10 pt short of Info's.
    platter.safeAreaRegions = []
    rail.safeAreaRegions = []
    let top = rail.view.topAnchor.constraint(equalTo: box.topAnchor)
    let height = rail.view.heightAnchor.constraint(equalToConstant: 1)
    let leading = rail.view.leadingAnchor.constraint(equalTo: box.leadingAnchor)
    let trailing = rail.view.trailingAnchor.constraint(equalTo: box.trailingAnchor)
    NSLayoutConstraint.activate([
      box.topAnchor.constraint(equalTo: view.topAnchor, constant: PlayerTabPlatter.top),
      box.heightAnchor.constraint(equalToConstant: PlayerTabPlatter.platterHeight),
      box.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      box.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      leading, trailing, top, height,
    ])
    if style == .platter {
      NSLayoutConstraint.activate([
        platter.view.topAnchor.constraint(equalTo: box.topAnchor),
        platter.view.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        platter.view.leadingAnchor.constraint(equalTo: box.leadingAnchor),
        platter.view.trailingAnchor.constraint(equalTo: box.trailingAnchor),
      ])
    }
    railTop = top
    railHeight = height
    railLeading = leading
    railTrailing = trailing
  }

  /// The tiles in the middle of Info's frame, whichever the style.
  override func viewWillLayoutSubviews() {
    super.viewWillLayoutSubviews()
    let frame = PlayerTabPlatter.platterHeight
    switch style {
    case .platter:
      let run = PlayerTabPlatter.tileRun
      railTop?.constant = (frame - run.height) / 2
      railHeight?.constant = run.height
    case .open:
      // The row is the screen's width, wherever AVKit put the tab in it.
      guard let window = view.window, view.bounds.width > 1 else { return }
      let tab = view.convert(view.bounds, to: window)
      railLeading?.constant = -tab.minX
      railTrailing?.constant = window.bounds.width - tab.maxX
      let width = window.bounds.width
      // The still run's own top inset is the focus room; the still sits under it.
      let card = TVHIGGrid.resolve(columns: Self.openColumns,
                                   contentWidth: width - Self.openSideInset * 2).cardWidth
      let still = (card * 9 / 16).rounded()
      let focusRoom = TVHIGGrid.focusRoom(cardHeight: still)
      let air = ((frame - still) / 2).rounded()
      railTop?.constant = air - focusRoom
      railHeight?.constant = focusRoom + still + air
    }
  }
}

// MARK: - Info tab buttons

extension PlayerManager {

  /// Info-strip tabs AVKit draws beside Info (`customInfoViewControllers`):
  /// **Season N** — the season playing, a series only — then **Up Next** (Sasha, 2026-10-21).
  /// A film keeps Up Next alone.
  ///
  /// **Apple API limitation:** AVKit draws the tab strip but nothing native fills a tab
  /// with cards, so the content is ours — both tabs are one `TVUIKitMediaItemRail` in
  /// `railTab`, so they are the same height and the strip does not move between them.
  func rebuildContentTabs() {
    guard let controller = playerViewController else { return }
    guard watchMode == .media else {
      episodesSignature = []
      upNextSignature = []
      episodesTab = nil
      upNextTab = nil
      if watchMode == .live {
        rebuildLiveTabs(on: controller)
      } else {
        clearLiveTabs()
        controller.customInfoViewControllers = []
      }
      return
    }
    clearLiveTabs()
    // **Apple API limitation:** AVKit decides whether there is an Info tab when the custom
    // tabs are handed over, and does not look again later. It needs two things then: the
    // item's `externalMetadata`, and an item that is ready to play. Tabs handed over earlier
    // gave a strip of Episodes and Up Next alone, for good, until a key press rebuilt it:
    // - metadata late — a thin card (Home's banner) starts the stream before the details
    //   call answers (Sasha, 2026-10-23; `-PIRATICSlowInfo`,
    //   `PlayerTabsUITests.testInfoTabArrivesWithLateMetadata`);
    // - stream late — Down pressed while the stream was still opening, from almost
    //   anywhere (Sasha, 2026-10-25; a playlist held back by a local server,
    //   `PlayerTabsUITests.testInfoLeadsTheStripOnAnEarlyDown`).
    // So the tabs wait for both: the first stamp (`releaseContentTabs`) and `readyToPlay`
    // (`observePlaybackState`). Until then the strip is not there at all.
    guard hasStampedInfo, player.currentItem?.status == .readyToPlay else { return }
    applySetlistChapters()
    ensureSeriesForEpisodesTab()
    let episodes = MainActor.assumeIsolated { makeEpisodesTab() }
    let upNext = makeUpNextTab()
    controller.customInfoViewControllers = [episodes, upNext].compactMap { $0 }
  }

  /// A concert's timecoded setlist as the player's own Chapters
  /// (`AVPlayerItem.navigationMarkerGroups`, tvOS only): one marker per song of the video
  /// playing, from its start to the next song's, the last one to the end. Set once, when
  /// the item is ready and its duration is known — first with names, then again with each
  /// song's own frame from kino.pub's CDN (`KinoPubFrame`) once those arrive.
  private func applySetlistChapters() {
    guard watchMode == .media, let item = player.currentItem,
          item.navigationMarkerGroups.isEmpty,
          let title = titleContext else { return }
    let number = playItem.metadata.video ?? 1
    let chapters = SetlistTrack.chapters(of: title, video: number)
    let end = item.duration.seconds
    guard !chapters.isEmpty, end.isFinite, end > 0 else { return }
    let ranges: [CMTimeRange] = chapters.indices.compactMap { index in
      let start = chapters[index].startTime!
      let next = index + 1 < chapters.count ? chapters[index + 1].startTime! : end
      guard start < end else { return nil }
      return CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                         end: CMTime(seconds: min(next, end), preferredTimescale: 600))
    }
    let songs = Array(chapters.prefix(ranges.count))
    guard !songs.isEmpty else { return }

    func markers(_ artwork: [Int: Data]) -> [AVNavigationMarkersGroup] {
      let groups = zip(songs, ranges).map { song, range in
        let name = AVMutableMetadataItem()
        name.identifier = .commonIdentifierTitle
        name.value = song.title as NSString
        name.extendedLanguageTag = "und"
        let items: [AVMetadataItem] = [name] + (artwork[song.id].map { [PlayerInfo.artworkItem($0)] } ?? [])
        return AVTimedMetadataGroup(items: items, timeRange: range)
      }
      return [AVNavigationMarkersGroup(title: nil, timedNavigationMarkers: groups)]
    }
    item.navigationMarkerGroups = markers([:])
    Logger.app.info("Setlist chapters: \(songs.count) on item \(self.playItem.id) video \(number)")

    guard let thumbnail = title.videos?.first(where: { $0.number == number })?.thumbnail
            ?? title.videos?.first?.thumbnail else { return }
    // As wide in pixels as a tile of the player's own four-across rails on this screen.
    guard let screen = playerViewController?.view.window?.screen else { return }
    let width = Int(screen.bounds.width * screen.scale / CGFloat(PlayerRailTab.openColumns))
    // A few seconds in, past a cut or a fade-in at the song's very start.
    let frames = zip(songs, ranges).compactMap { song, range -> (Int, URL)? in
      let at = min(range.start.seconds + 5, (range.start.seconds + range.end.seconds) / 2)
      return KinoPubFrame.url(thumbnail: thumbnail, at: at, width: width).map { (song.id, $0) }
    }
    Task { [weak self] in
      var artwork: [Int: Data] = [:]
      await withTaskGroup(of: (Int, Data?).self) { group in
        for (id, url) in frames {
          group.addTask { (id, try? await URLSession.shared.data(from: url).0) }
        }
        for await (id, data) in group where data?.isEmpty == false { artwork[id] = data }
      }
      guard !artwork.isEmpty else { return }
      await MainActor.run {
        guard let self, self.player.currentItem === item else { return }
        item.navigationMarkerGroups = markers(artwork)
      }
    }
  }

  /// The first stamp of the item's facts — or the news that there are none — lets the
  /// custom tabs in, after Info.
  private func releaseContentTabs() {
    guard !hasStampedInfo else { return }
    hasStampedInfo = true
    rebuildContentTabs()
  }

  /// TMDB's schedule for the season playing, asked once: the Episodes tab shows the episodes
  /// kino.pub has not uploaded yet, as the title page does (`MediaItemModel.ensureSeasonSchedule`
  /// — same season match, same cached `MetadataService`).
  @MainActor
  private func loadEpisodesSchedule(for list: PlaybackEpisodes) {
    guard !episodesScheduleAsked, let series = titleContext, (series.imdb ?? 0) > 0,
          let kinoNumber = list.selectedSeasonNumber,
          let kinoSeason = series.seasons?.first(where: { $0.number == kinoNumber }) else { return }
    episodesScheduleAsked = true
    let service = metadataService
    Task { [weak self] in
      let identity = MediaIdentity(mediaItem: series)
      let meta = await service.metadata(for: identity)
      var numbers = meta.seasonSummaries.map(\.seasonNumber)
      if numbers.isEmpty,
         let one = TMDBSeasonMatch.tmdbSeason(
           kinoNumber: kinoNumber,
           titleNumber: kinoSeason.titleSeasonNumber,
           tmdbSeasons: []) {
        numbers = [one]
      }
      let grid = await service.episodeGrid(for: identity, seasons: numbers)
      guard !grid.isEmpty else { return }
      let alignment = KinoEpisodeGrid.alignment(seasons: series.seasons ?? [], official: grid)
      let holes = alignment.rows(for: kinoSeason.id).compactMap { row -> EpisodeSchedule? in
        if case .hole(let episode) = row { return KinoEpisodeGrid.schedule(episode) }
        return nil
      }
      await MainActor.run {
        guard let self else { return }
        self.episodesSchedule = holes
        self.rebuildContentTabs()
      }
    }
  }

  /// Fetch the title with seasons when the snapshot has none — playing from the
  /// detail page or Continue Watching already cached them.
  private func ensureSeriesForEpisodesTab() {
    guard playItem is Episode else { return }
    if titleContext?.seasons?.isEmpty == false { return }
    guard !episodesFetchStarted else { return }
    episodesFetchStarted = true
    let id = playItem.metadata.id
    let excludeLinks = FeatureFlags.seriesDetailsWithoutLinks
    Task { [weak self, contentService] in
      guard var item = try? await contentService.fetchDetails(for: String(id),
                                                              excludeLinks: excludeLinks).item
      else { return }
      item.stampSeasons()
      AppContext.shared.localProgressStore.cacheItem(item)
      self?.rebuildContentTabs()
    }
  }

  /// Series only: the season playing, the same episode cells as the title page, the rail
  /// parked on the episode on screen.
  @MainActor
  private func makeEpisodesTab() -> UIViewController? {
    guard let list = PlaybackEpisodes(playing: playItem, series: titleContext) else {
      episodesSignature = []
      episodesTab = nil
      return nil
    }
    let signature = list.signature + (episodesSchedule ?? []).map { "t\($0.episodeNumber)" }
    if signature == episodesSignature, let episodesTab { return episodesTab }
    episodesSignature = signature

    let episodes = list.episodeByID
    loadEpisodesSchedule(for: list)
    let tab = Self.railTab(items: list.seasonItems(viewer: AppContext.shared.viewerState,
                                                   schedule: episodesSchedule ?? []),
                           entryItemID: list.openingEpisodeID) { [weak self] id in
      guard let episode = episodes[id] else { return }
      self?.onPlay?(episode)
    }
    tab.title = list.seasonTitle
    episodesTab = tab
    return tab
  }

  /// The Apple-TV-style **Up Next** tab (user's call, 2026-10-01):
  ///
  /// 1. **this show's next unwatched episode**, when there is one, flagged «Next episode» —
  ///    its name and frame from the media model (`MediaContext`), like the Info tab, so
  ///    «Эпизод 3» never shows as a name;
  /// 2. then **Continue Watching** — Home's own list (`HomeCatalog.paintedContinueWatchingCards`),
  ///    the same cards Home draws, minus the title playing now.
  ///
  /// Nothing watched, ever. Selecting a tile plays it in place: an episode directly, a
  /// Continue Watching card through the same resolution Home's Play uses
  /// (`MediaCardMenuCoordinator.resolve`).
  private func makeUpNextTab() -> UIViewController? {
    let playingID = playItem.metadata.id
    let series = titleContext
    let next = (playItem as? Episode).flatMap {
      PlaybackMediaContext.nextUnwatched(after: $0, in: series,
                                         viewer: AppContext.shared.viewerState)
    }
    let nextContext = next.flatMap {
      upNextEnriched[$0.id] ?? PlaybackMediaContext.context(for: $0, in: series)
    }
    if let next { enrichUpNext(next, series: series) }
    let continueWatching = MainActor.assumeIsolated {
      HomeCatalog.paintedContinueWatchingCards(
        store: AppContext.shared.contentStore,
        localProgressStore: AppContext.shared.localProgressStore)
    }.filter { $0.itemID != playingID && !$0.isWatched }

    guard next != nil || !continueWatching.isEmpty else {
      upNextSignature = []
      upNextTab = nil
      return nil
    }

    var items: [TVUIKitMediaItem] = []
    var episodeByTile: [Int: Episode] = [:]
    var cardByTile: [Int: MediaCard] = [:]
    if let next {
      let name = nextContext?.item.title
      let base = TVUIKitMediaItem(card: MediaCard(
        episode: next,
        title: name ?? "",
        stillURL: nextContext?.item.artwork.still?.absoluteString))
      items.append(TVUIKitMediaItem(id: next.id,
                                    imageURL: base.imageURL,
                                    // The next episode may open the next season, so it
                                    // says which (`MediaSurface.upNextTile`).
                                    caption: EpisodeText(season: next.seasonNumber,
                                                         number: next.number, name: name,
                                                         seasonCount: series?.seasons?.count)
                                      .text(for: .upNextTile),
                                    status: base.status,
                                    timeLabel: base.timeLabel,
                                    badgeText: "MediaItem_NextEpisode".localized))
      episodeByTile[next.id] = next
    }
    for card in continueWatching where episodeByTile[card.id] == nil && cardByTile[card.id] == nil {
      items.append(TVUIKitMediaItem(card: card))
      cardByTile[card.id] = card
    }

    let signature = items.map { "\($0.id)|\($0.caption ?? "")|\($0.imageURL?.absoluteString ?? "")" }
    if signature == upNextSignature, let upNextTab { return upNextTab }
    upNextSignature = signature

    let contentService = self.contentService
    let onSelect: (Int) -> Void = { [weak self] id in
      if let episode = episodeByTile[id] {
        self?.onPlay?(episode)
      } else if let card = cardByTile[id] {
        Task { @MainActor [weak self] in
          do {
            let resolved = try await MediaCardMenuCoordinator.resolve(card, using: contentService)
            self?.onPlay?(resolved.playable)
          } catch {
            Logger.app.error("Up Next: could not open item \(card.itemID): \(error.localizedDescription)")
          }
        }
      }
    }
    // Down from the tab lands on the first tile — the next episode when there is one.
    let tab = MainActor.assumeIsolated {
      Self.railTab(items: items, entryItemID: items.first?.id, onSelect: onSelect)
    }
    tab.title = "Up Next".localized
    upNextTab = tab
    return tab
  }

  // MARK: Live tabs

  /// A channel's Info strip: **Schedule** — what this channel has on now and next — then
  /// **Channels** — every channel, as the TV grid draws it, to switch to without leaving
  /// the player (Asana › TV player: «программа для канала из плеера», «другие каналы таб
  /// как up next»). Same rail and platter as Season and Up Next (`railTab`), same wait
  /// for the Info tab (`hasStampedInfo`, `readyToPlay`).
  private func rebuildLiveTabs(on controller: AVPlayerViewController) {
    guard hasStampedInfo, player.currentItem?.status == .readyToPlay,
          let channel = playItem as? TVChannel else { return }
    askLiveTabsGuide(playing: channel)
    let now = Date()
    let tabs = MainActor.assumeIsolated {
      [makeScheduleTab(for: channel, now: now), makeChannelsTab(playing: channel, now: now)]
    }
    controller.customInfoViewControllers = tabs.compactMap { $0 }
  }

  private func clearLiveTabs() {
    scheduleTab = nil
    channelsTab = nil
    scheduleSignature = []
    channelsSignature = []
  }

  /// One guide call for every channel the Channels tab offers (`EPGServiceImpl` caches
  /// it; the TV grid has usually asked already), then the tabs again.
  private func askLiveTabsGuide(playing: TVChannel) {
    var channels = MainActor.assumeIsolated { TVChannelsModel.playableChannels(playing: playing) }
    if !channels.contains(where: { $0.id == playing.id }) { channels.append(playing) }
    guard channels.contains(where: { !liveTabsGuideAsked.contains($0.id) }) else { return }
    liveTabsGuideAsked.formUnion(channels.map(\.id))
    Task { @MainActor [weak self] in
      let guide = await EPGServiceImpl.shared.schedules(for: channels)
      guard let self else { return }
      self.liveTabsGuide.merge(guide) { _, new in new }
      self.rebuildContentTabs()
    }
  }

  /// What the channel has on now and after it, a tile each: the programme's picture
  /// when the guide has one (Yandex), otherwise the channel's own tile; the start time
  /// hours on its chip; the programme on air marked as the one on screen. Nothing to
  /// select — a channel plays what is on air, there is no archive to open.
  @MainActor
  private func makeScheduleTab(for channel: TVChannel, now: Date) -> UIViewController? {
    let programmes = (liveTabsGuide[channel.id] ?? [])
      .filter { $0.stop > now }
      .sorted { $0.start < $1.start }
      .prefix(Self.scheduleTabLength)
    guard !programmes.isEmpty else {
      scheduleSignature = []
      scheduleTab = nil
      return nil
    }
    let channelTile = TVUIKitMediaItem(tile: TVChannelsView.tile(for: channel))
    let items = programmes.map { programme -> TVUIKitMediaItem in
      let picture = programme.image(alias: "960x540")
      let start = programme.start.formatted(date: .omitted, time: .shortened)
      let hours = start + "–" + programme.stop.formatted(date: .omitted, time: .shortened)
      return TVUIKitMediaItem(
        id: Int(programme.start.timeIntervalSince1970),
        imageURL: picture ?? channelTile.imageURL,
        tint: channelTile.tint,
        tileStyle: channelTile.tileStyle,
        caption: "\(start) · \(programme.displayTitle)",
        status: .unavailable,
        // The player's rails draw no caption (`railTab`): the hours ride on the tile's
        // own chip, where Up Next puts a runtime.
        timeLabel: hours,
        badgeText: programme.isLiveBroadcast ? String(localized: "LIVE") : nil,
        badgeIsLive: programme.isLiveBroadcast,
        artworkFit: picture == nil ? .letterbox : .fill,
        isNowPlaying: programme.isLive(at: now),
        bundledImageName: picture == nil ? channelTile.bundledImageName : nil,
        focusBackgroundName: picture == nil ? channelTile.focusBackgroundName : nil)
    }
    let signature = [String(channel.id)] + items.map {
      "\($0.id)|\($0.caption ?? "")|\($0.timeLabel ?? "")|\($0.imageURL?.absoluteString ?? "")|\($0.isNowPlaying)"
    }
    if signature == scheduleSignature, let scheduleTab { return scheduleTab }
    scheduleSignature = signature
    // Down lands on what is on air.
    let tab = Self.railTab(items: items,
                           entryItemID: items.first(where: \.isNowPlaying)?.id ?? items.first?.id,
                           onSelect: { _ in })
    tab.title = "Schedule".localized
    scheduleTab = tab
    return tab
  }

  /// How far ahead the Schedule tab reaches: about a day of a sports channel.
  private static let scheduleTabLength = 24

  /// Every channel the TV grid offers, its tile as the grid draws it — logo, what is on
  /// air, LIVE — the one playing marked. Selecting another switches the stream in place
  /// (`onPlay`, live), as an Up Next tile does.
  @MainActor
  private func makeChannelsTab(playing: TVChannel, now: Date) -> UIViewController? {
    var channels = TVChannelsModel.playableChannels(playing: playing)
    if !channels.contains(where: { $0.id == playing.id }) { channels.insert(playing, at: 0) }
    guard channels.count > 1 else {
      channelsSignature = []
      channelsTab = nil
      return nil
    }
    let items = channels.map { channel in
      TVUIKitMediaItem(tile: TVChannelsView.tile(for: channel,
                                                 onAir: liveTabsGuide[channel.id]?.live(at: now)),
                       isNowPlaying: channel.id == playing.id)
    }
    let signature = items.map { "\($0.id)|\($0.caption ?? "")|\($0.badgeText ?? "")|\($0.isNowPlaying)" }
    if signature == channelsSignature, let channelsTab { return channelsTab }
    channelsSignature = signature
    let byID = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let playingID = playing.id
    let tab = Self.railTab(items: items, entryItemID: playingID) { [weak self] id in
      guard id != playingID, let channel = byID[id] else { return }
      self?.onPlay?(channel)
    }
    tab.title = "Channels".localized
    channelsTab = tab
    return tab
  }

  /// One Info-strip tab of tiles: Episodes and Up Next are both this.
  ///
  /// **The platter** is the one AVKit draws under its own Info tab, and as tall: player
  /// glass (`piraticPlayerGlass` — an opaque fill on low-power Apple TVs and with Reduce
  /// Transparency), rounded, clipping the rail at its edges. A tab of a different height
  /// moved the strip between Info and these two (Sasha, 2026-10-20).
  ///
  /// **The rail** is the title page's episode rail — same cell, same `TVUIKitMediaItemRail` —
  /// laid out as a `TileRun` (`PlayerTabPlatter`): the same air on every side, half the
  /// page's gutter between tiles, no line under them, the runtime and bar on the focused
  /// tile only. A scrolled rail shows a piece of the tile before and after: it reads as a
  /// list.
  ///
  /// **Where Down lands:** `entryItemID` — the episode playing, Up Next's first tile — until
  /// the remote has been in the rail; then the tile it left from.
  @MainActor
  private static func railTab(items: [TVUIKitMediaItem],
                              entryItemID: Int?,
                              onSelect: @escaping (Int) -> Void) -> UIViewController {
    let style = PlayerRailTab.Style.current
    let rail: TVUIKitMediaItemRail
    switch style {
    case .platter:
      rail = TVUIKitMediaItemRail(items: items,
                                  contentInset: PlayerTabPlatter.inset,
                                  entryItemID: entryItemID,
                                  animatesEntryScroll: false,
                                  onSelect: onSelect,
                                  fillsHeight: true,
                                  overlayOnFocus: true,
                                  tileRun: PlayerTabPlatter.tileRun)
    case .open:
      rail = TVUIKitMediaItemRail(items: items,
                                  contentInset: PlayerRailTab.openSideInset,
                                  columns: PlayerRailTab.openColumns,
                                  caption: .never,
                                  entryItemID: entryItemID,
                                  animatesEntryScroll: false,
                                  onSelect: onSelect,
                                  fillsHeight: true,
                                  overlayOnFocus: true)
    }
    return PlayerRailTab(rail: rail, style: style)
  }

  /// Asks the enrichment sources about the next episode once, then rebuilds the tab —
  /// which replaces it only if its name or frame actually changed.
  private func enrichUpNext(_ episode: Episode, series: MediaItem?) {
    guard !upNextAsked.contains(episode.id),
          let enrichment = PlaybackMediaContext.enrichment(playing: episode, title: series,
                                                           isTrailer: false) else { return }
    upNextAsked.insert(episode.id)
    let jobs = [(id: episode.id,
                 draft: PlaybackMediaContext.draft(playing: episode, title: series, isTrailer: false),
                 enrichment: enrichment)]
    let service = metadataService
    Task { [weak self] in
      let found = await PlaybackMediaContext.enrichedContexts(jobs, service: service)
      guard !found.isEmpty else { return }
      await MainActor.run {
        guard let self else { return }
        self.upNextEnriched.merge(found) { _, new in new }
        self.rebuildContentTabs()
      }
    }
  }

  /// How long the picture and transport bar take to fade once *Go to Show* has closed the
  /// Info panel.
  static let playerFadeDuration: TimeInterval = 0.2

  /// The buttons under the Info tab's description: the system's own *From Beginning* on
  /// top, then *Go to Show* / *Go to Movie* — the Apple TV app has both. *Next Episode* is
  /// not here on purpose: the **Up Next** tab carries it (user's call, 2026-09-30).
  ///
  /// **Apple API limitation:** `AVPlayerViewController.infoViewActions` shows at most two
  /// buttons — the SDK header says "up to 2", and a third set on tvOS 27.2 was dropped
  /// from the tab whatever its order. Two is exactly what this needs.
  func rebuildInfoViewActions() {
    guard let controller = playerViewController else { return }
    // Which page it goes to is the model's answer, not the Swift type of what plays: a
    // series' trailer goes to the *show*, a film's trailer to the *movie*.
    let title = externalMetadataContext?.parent ?? externalMetadataContext?.item
    let label = title?.kind == .show ? "Go to Show" : "Go to Movie"
    let goTo = UIAction(title: label.localized) { [weak self, weak controller] _ in
      guard let self else { return }
      let id = self.playItem.metadata.id
      // The Apple TV app's order: the panel goes, then the page comes. Leaving at once
      // crossfaded the page in under a panel that stayed up until the player was torn down
      // (Sasha, 2026-10-25). The Info panel is a controller AVKit presents over the player
      // (tvOS 27.2), so it is dismissed — it slides down as Menu would take it — then the
      // transport bar left behind fades with the picture, and only then is the page asked for.
      // `showsPlaybackControls = false` is no way out: it froze the panel on screen.
      guard let controller else {
        self.onGoToTitle?(id)
        return
      }
      let leave = { [weak self, weak controller] in
        UIView.animate(withDuration: Self.playerFadeDuration) {
          controller?.view.alpha = 0
        } completion: { _ in
          self?.onGoToTitle?(id)
        }
      }
      if let panel = controller.presentedViewController {
        panel.dismiss(animated: true, completion: leave)
      } else {
        leave()
      }
    }
    // A trailer is not something to start again: *From Beginning* plays the trailer's first
    // second, which nobody wants — its one button is the title (user's call, 2026-10-01).
    switch watchMode {
    case .media: controller.infoViewActions = Array((systemInfoActions + [goTo]).prefix(2))
    case .trailer: controller.infoViewActions = [goTo]
    // Live has no beginning to go back to, and a channel has no page to go to.
    case .live: controller.infoViewActions = []
    }
  }
}

#endif

/// Witnesses to a public protocol from another module must be public, even though the
/// conformance itself is only used here.
extension AVMediaSelectionOption: @retroactive AudioRendition {

  public var renditionName: String { kinopubTrackName }

  public var describesVideoForAccessibility: Bool {
    hasMediaCharacteristic(.describesVideoForAccessibility)
  }

  /// The rendition's `NAME=` from the master playlist — the label carrying dub kind and
  /// studio, which is the whole point of `HLSAudioLabeler`.
  ///
  /// Not `displayName`: for an HLS audio rendition AVFoundation derives that from the
  /// language and throws `NAME=` away, so every Russian dub of an item comes back as
  /// plain "Russian". Verified against a kino.pub master — a rendition renamed to
  /// "ZZPROBE-ONE" still reported `displayName == "Russian"` while the common metadata
  /// title carried the new name. Ranking or remembering a track by `displayName` picks
  /// between identical strings and lands on an arbitrary dub.
  ///
  /// Read from `RenditionNames`, which the player fills when it loads the group; an
  /// option that was never loaded reads its `displayName`.
  var kinopubTrackName: String {
    RenditionNames.name(of: self) ?? displayName
  }

}

/// **Adapter:** each rendition's `NAME=`, loaded ahead. `AVMetadataItem.stringValue` is
/// deprecated (tvOS / iOS / macOS 16) for the async `load(.stringValue)`, while the track
/// rules (`AudioRenditions`) read a rendition's name synchronously and are tested with no
/// asset. The player awaits `load(_:)` right after `loadMediaSelectionGroup` — before any
/// rule or log reads a name — and the rules keep their synchronous shape.
enum RenditionNames {
  private static let lock = NSLock()
  /// Weak keys: an option goes with its asset, and so does its name.
  nonisolated(unsafe) private static let names = NSMapTable<AVMediaSelectionOption, NSString>
    .weakToStrongObjects()

  static func load(_ group: AVMediaSelectionGroup) async {
    for option in group.options {
      let item = option.commonMetadata.first { $0.commonKey == .commonKeyTitle }
      let title = try? await item?.load(.stringValue)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard let title, !title.isEmpty else { continue }
      lock.withLock { names.setObject(title as NSString, forKey: option) }
    }
  }

  static func name(of option: AVMediaSelectionOption) -> String? {
    lock.withLock { names.object(forKey: option) as String? }
  }
}

/// The subtitle half of the same bridge — what the system player is told to render off
/// tvOS, and what a pick in its own menu is read back through. Rules and their tests:
/// `SubtitleRenditions` in `KinoPubBackend`.
extension AVMediaSelectionOption: @retroactive SubtitleRendition {

  /// The rendition's language, from the option's locale, then its `LANGUAGE=` tag. Falls
  /// back to the display name so a match by language at least has something to compare.
  ///
  /// Shared with `AudioRendition` above: one language reading for both halves.
  public var renditionLanguageCode: String {
    if let code = locale?.language.languageCode?.identifier, !code.isEmpty { return code }
    let tag = extendedLanguageTag ?? ""
    if !tag.isEmpty { return tag }
    return displayName
  }

  /// Signage and alien dialogue only — never what "Russian subtitles" means.
  public var isForcedRendition: Bool {
    hasMediaCharacteristic(.containsOnlyForcedSubtitles)
  }

  /// SDH: transcribed dialogue and described sound, rather than a plain translation.
  public var isCaptioningRendition: Bool {
    hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility)
      || hasMediaCharacteristic(.describesMusicAndSoundForAccessibility)
  }
}

/// **Which selection changes are the viewer's** — one per kind (dub, subtitles).
///
/// The player records what it *asked for* (`request`), not what the item reports right
/// after: on the Mac (2026-11-07, Купертино S1E2) the item reported "no subtitles" for a
/// moment while the English it had been told to select was being applied, and that blip
/// was written down as the viewer turning subtitles off — a pick that, landing last, would
/// have kept the title bare for good. So nothing counts as a pick until the selection has
/// settled: the item shows what was asked for, or the stream has played a tick
/// (`settling`), whatever it shows then becoming the baseline.
struct PickWatch<Signature: Equatable> {
  private(set) var requested: Signature?
  private(set) var isSettled = false
  private(set) var latestPick: Signature?

  /// A new stream, or a new decision for this one.
  mutating func request(_ signature: Signature?) {
    requested = signature
    isSettled = false
  }

  mutating func picked(_ signature: Signature) {
    latestPick = signature
  }

  /// What the item shows now. Returns a pick to write down, once, or nil.
  mutating func observe(_ current: Signature?, settling: Bool = false) -> Signature? {
    guard let current else { return nil }
    guard isSettled else {
      if current == requested || settling {
        isSettled = true
        requested = current
      }
      return nil
    }
    guard current != (latestPick ?? requested) else { return nil }
    latestPick = current
    return current
  }
}

// MARK: - Live guide (every platform)

@MainActor
extension PlayerManager {
  /// Live, with the guide's programme: «Setanta 1 · 16:00–18:00» under its title.
  var liveSubtitle: String? {
    guard let channel = playItem as? TVChannel else { return nil }
    guard let program = liveProgram else { return nil }
    let hours = program.start.formatted(date: .omitted, time: .shortened)
      + "–" + program.stop.formatted(date: .omitted, time: .shortened)
    return channel.title.isEmpty ? hours : "\(channel.title) · \(hours)"
  }

  /// Keeps `liveProgram` on what is on air: asks the guide (cached by `EPGServiceImpl`),
  /// then wakes as the programme ends, or every 5 min with nothing known.
  private func followLiveGuide() {
    guard watchMode == .live, let channel = playItem as? TVChannel else { return }
    TVChannelHistory.record(channel.id)
    liveGuideTask = Task { @MainActor [weak self] in
      var schedule: [EPGProgram] = []
      while !Task.isCancelled {
        if schedule.live(at: Date()) == nil {
          schedule = await EPGServiceImpl.shared.schedules(for: [channel])[channel.id] ?? []
          if !Task.isCancelled, let self, self.liveSchedule != schedule { self.liveSchedule = schedule }
#if os(tvOS)
          // The Schedule tab need not wait for every channel's guide (`askLiveTabsGuide`).
          if !schedule.isEmpty { self?.liveTabsGuide[channel.id] = schedule }
#endif
        }
        // Retargeted while the guide answered: this channel's programme is no longer wanted.
        guard !Task.isCancelled else { return }
        let now = Date()
        let program = schedule.live(at: now)
        let next = program.flatMap { onAir in
          schedule.filter { $0.start >= onAir.stop }.min { $0.start < $1.start }
        }
        if let self, self.liveNextProgram != next { self.liveNextProgram = next }
        guard self?.setLiveProgram(program) == true else { return }
        let wait = program.map { $0.stop.timeIntervalSince(now) } ?? 300
        try? await Task.sleep(for: .seconds(min(max(wait, 5), 300)))
      }
    }
  }

  /// False once the manager is gone, so the guide loop ends.
  private func setLiveProgram(_ program: EPGProgram?) -> Bool {
    guard liveProgram != program else { return true }
    liveProgram = program
#if os(iOS) || os(visionOS) || os(tvOS)
    player.currentItem?.externalMetadata = liveChannelMetadata()
#endif
#if os(tvOS)
    // The programme that ended leaves the Schedule tab; the Channels tab's lines move on.
    rebuildContentTabs()
#endif
    return true
  }
}

// MARK: - Share

extension PlayerManager {
  /// **What the player's Share hands out**: a page about what is playing, never the stream.
  /// AVKit's own button shares the asset's URL, which for us is the CDN's
  /// (`api.service-kp.com`, Sasha 2026-12-08: «это не та ссылка которую тут надо шерить»).
  var sharePageURL: URL? { Self.sharePageURL(for: playItem, mode: watchMode) }

  /// A video from elsewhere goes by its own page (YouTube, the show on soap4.me); everything
  /// else by its title's page, the same one «Перейти в» opens first: Кинопаб's, or TMDB's
  /// for a title only TMDB has (stand-in id). Nil for a TV channel and an episode that
  /// never learnt its series — nothing worth sharing then.
  nonisolated static func sharePageURL(for item: any PlayableItem, mode: WatchMode) -> URL? {
    guard mode != .live else { return nil }
    if let video = item as? ExternalVideo, let page = video.pageURL { return page }
    let titleID = item.metadata.id
    if let external = ExternalTitle(itemID: titleID) { return external.tmdbPageURL }
    return kinopubWebURL(itemID: titleID)
  }
}
