//
//  MediaItemHeroView.swift
//  Piratic
//

import SwiftUI
import AVKit
import AVFoundation
import Combine
#if os(iOS) || os(visionOS)
import Network
#endif
import PiraticUI
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticLogging

/// Loads the trailer alongside the artwork and reports when it is actually ready to
/// show, so the hero only swaps once there is something to swap to.
@MainActor
final class TrailerPreviewModel: ObservableObject {

  @Published private(set) var player: AVPlayer?
  /// Loaded and past any opening logo: the video is shown (`TrailerIntroReport`).
  @Published private(set) var isReady: Bool = false
  /// Loaded and playing hidden while the frame reader looks past an opening logo.
  private var isLoaded = false
  /// Off once someone asks for the sound — the bar's speaker (iPad) or full screen.
  @Published private(set) var isMuted: Bool = true
  /// False for a cut without a sound track (ivi's background loop): no speaker, no full
  /// screen for it (Sasha, 2026-12-10).
  @Published private(set) var hasSound: Bool = true
  /// Shown full screen (iOS) or in the player window (Mac) — `setFullScreen`.
  @Published private(set) var isExpanded: Bool = false
  /// The title's name, for the Mac player window the trailer continues in.
  var displayTitle: String = ""

  /// **One trailer player in the app.** The title page and every Home hero each have a
  /// model, but only the one that started last keeps an `AVPlayer`: starting takes it
  /// from whoever had it (`yieldPlayer`), and that one takes it back, from the frame it
  /// was on, once it is on screen again (`reclaimIfYielded`). A stack of cached title
  /// pages and the Home hero under them never decode or buffer side by side.
  private static weak var holder: TrailerPreviewModel?
  /// What this model was playing when another took the player.
  private var yieldedURL: URL?
  private var yieldedTime: CMTime?
  /// `yieldedURL` was playing when another model took the player (not a start that waited).
  private var yieldedIsResume = false
  /// Where a reclaimed trailer goes once its item is ready, before it shows.
  private var pendingSeek: CMTime?

  /// The same player, presented full screen with its sound (tvOS: Up; iPhone / iPad: the
  /// bar's expand button). The page under it stops counting: its own disappearance, the
  /// hero scrolling, Low Power Mode or heat no longer pause or drop what someone asked to
  /// watch.
  private var isFullScreen = false
  /// The trailer ran out while full screen: the presentation keeps its last frame and
  /// its replay, and the artwork comes back once it closes.
  private var endedWhileFullScreen = false

  private var statusObservation: NSKeyValueObservation?
#if os(macOS)
  /// Keeps the muted trailer's output off the AirPods — `start`.
  private var muteObservation: NSKeyValueObservation?
#endif
  private var endObserver: Any?
  private var startedURL: URL?
  /// False while the hero is scrolled off screen. Playback is gated on it rather than
  /// started unconditionally, so a trailer that becomes ready after the page has been
  /// scrolled past never starts decoding in the first place.
  private var isActive = true
  /// True while the page is off screen (another section, a page pushed over it). The
  /// player is kept, paused, so coming back resumes it rather than starting over.
  private var isSuspended = false
  private var canPlay: Bool {
#if os(iOS) || os(visionOS)
    if isFullScreen { return !isBackgrounded }
    return isActive && !isSuspended && !isBackgrounded
#else
    isFullScreen || (isActive && !isSuspended)
#endif
  }

  /// Plays or pauses to match the gates above.
  private func applyPlayback() {
    guard let player else {
      reclaimIfYielded()
      return
    }
    if isReady || isLoaded, canPlay {
      player.play()
    } else {
      player.pause()
    }
  }

#if !os(tvOS)
  /// While anything plays (`PlaybackSession`: the Mac player window, the iPhone's
  /// full-screen player, either one's Picture in Picture), the hero is the still
  /// artwork: the trailer is dropped, and comes back from the top once the film is
  /// closed (Sasha, 2026-11-21). The Mac page stays on screen under its player window and
  /// never suspends; on iOS the player is presented over the page, which does not
  /// disappear for it either.
  private var isPlayerActive = false
  /// iOS: Low Power Mode, Reduce Motion, Auto-Play Video Previews off, Low Data Mode or
  /// cellular — `AmbientVideoPolicy`. Held exactly like a playing film.
  private var isPolicyHeld = false
  private var isHeld: Bool { isPlayerActive || (isPolicyHeld && !isFullScreen) }
  /// The trailer asked for (or dropped) while held.
  private var deferredURL: URL?
  private var observations: Set<AnyCancellable> = []

  init() {
    PlaybackSession.shared.$manager
      .map { $0 != nil }
      .removeDuplicates()
      .sink { [weak self] active in
        MainActor.assumeIsolated {
          self?.isPlayerActive = active
          self?.updateHold()
        }
      }
      .store(in: &observations)
#if os(iOS) || os(visionOS)
    AmbientVideoPolicy.shared.$allowsAutoplay
      .removeDuplicates()
      .sink { [weak self] allows in
        MainActor.assumeIsolated {
          self?.isPolicyHeld = !allows
          self?.updateHold()
        }
      }
      .store(in: &observations)
    // iOS pauses a video layer's player when the app goes to the background and never
    // resumes it; this is what brings the trailer back with the app.
    NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.setBackgrounded(true) } }
      .store(in: &observations)
    NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.setBackgrounded(false) } }
      .store(in: &observations)
#endif
  }

  private func updateHold() {
    if isHeld {
      // `stop()` forgets an abandoned start; a held trailer keeps its URL to come back.
      let resume = startedURL ?? deferredURL
      if player != nil { stop() }
      deferredURL = resume
    } else if let url = deferredURL {
      deferredURL = nil
      start(url: url)
    } else {
      // A trailer that gave its player away while held comes back where it was.
      reclaimIfYielded()
    }
  }
#endif

#if os(iOS) || os(visionOS)
  private var isBackgrounded = false

  private func setBackgrounded(_ backgrounded: Bool) {
    guard isBackgrounded != backgrounded else { return }
    isBackgrounded = backgrounded
    applyPlayback()
  }
#endif

  /// Another model started a trailer: let go of the player, remembering the frame.
  private func yieldPlayer() {
    guard let player, let startedURL else { return }
    yieldedURL = startedURL
    // Still behind its opening logo (hidden): taken back as a fresh start, read again.
    yieldedTime = isReady ? player.currentTime() : nil
    yieldedIsResume = isReady
    teardown()
    self.startedURL = nil
  }

  /// Back on screen after another model took the player: the same trailer again, from
  /// where it was left.
  private func reclaimIfYielded() {
    guard let url = yieldedURL, canPlay else { return }
#if !os(tvOS)
    guard !isHeld else { return }
#endif
    let time = yieldedTime
    yieldedURL = nil
    yieldedTime = nil
    let wasPlaying = yieldedIsResume
    yieldedIsResume = false
    start(url: url, resumeAt: time, isResume: wasPlaying)
  }

  /// Plays the trailer muted behind the artwork. A repeat call for the URL already
  /// running is ignored, so a re-rendered hero doesn't restart it from the top.
  /// `resumeAt`: the frame it shows first (a trailer taken back from another model).
  /// `hasSound`: nil keeps what the trailer had (a held or reclaimed one coming back).
  /// `isResume`: `resumeAt` is where it was left, kept as is and read for no logo.
  func start(url: URL, hasSound: Bool? = nil, resumeAt: CMTime? = nil, isResume: Bool = false) {
    if let hasSound, self.hasSound != hasSound { self.hasSound = hasSound }
    // A position in the first second is not restored (`pendingSeek`): that is a fresh start.
    let isResume = isResume && (resumeAt.map { $0.isValid && $0.seconds > 1 } ?? false)
    // A fresh preview: past TVOE's logo, the source's card, and what an earlier preview of
    // this stream measured as its logo.
    let resumeAt = isResume ? resumeAt
      : HeroTrailerSource.start(for: url, from: resumeAt ?? HeroTrailerSource.introSkip(for: url))
#if !os(tvOS)
    if isHeld {
      deferredURL = url
      return
    }
#endif
    guard startedURL != url else { return }
    // A trailer someone expanded keeps the player: this one waits to take it back.
    if let other = Self.holder, other !== self, other.isExpanded {
      teardown()
      startedURL = nil
      yieldedURL = url
      yieldedTime = resumeAt
      yieldedIsResume = isResume
      return
    }
    teardown()
    yieldedURL = nil
    yieldedTime = nil
    startedURL = url
    pendingSeek = resumeAt.flatMap { $0.isValid && $0.seconds > 1 ? $0 : nil }
    if let other = Self.holder, other !== self { other.yieldPlayer() }
    Self.holder = self

#if os(iOS) || os(visionOS)
    // `.ambient` before the first frame: a muted player under `.playback` (what the app
    // is left in after a film) or the default `.soloAmbient` still stops the music
    // someone has playing.
    PlaybackAudioSession.prepareAmbientPreview()
#endif
    let item = AVPlayerItem(url: url)
    // Behind a title, not a film: at most 1080p and ~8 Mbit/s, whatever the ladder offers
    // (the kinopub-tvos teardown's ceiling, scout #100).
    item.preferredMaximumResolution = CGSize(width: 1920, height: 1080)
    item.preferredPeakBitRate = 8_000_000
    // A ladder whose 1080p rung declares less than its 720p one (TVOE) settles on 720p
    // for good: the cap leaves the sharpest rung on top.
    HLSLadderCap.apply(to: item, url: url)
    // No subtitles in a preview: muted, the system's «Show when muted» captions (27's
    // generated ones among them) assume English speech and run over the artwork (Sasha,
    // 2026-12-10). Criteria off before the item is handed over, as the film player does;
    // the legible group left empty once it loads. Full screen still offers them in AVKit.
    let player = AVPlayer()
    player.appliesMediaSelectionCriteriaAutomatically = false
    player.isMuted = true
    player.replaceCurrentItem(with: item)
    if isResume { TrailerIntroReport.skipIntro(of: player) }
    isMuted = true
    Task { [weak item] in
      guard let asset = item?.asset,
            let legible = try? await asset.loadMediaSelectionGroup(for: .legible) else { return }
      item?.select(nil, in: legible)
    }
#if os(macOS)
    // Muted, it still starts audio output: on the Mac's own speakers, not the AirPods
    // (`MutedPreviewAudioRoute`). Heard (`setMuted`, full screen, AVKit's own volume
    // control in the player window): the system's output. Muted again: off them again.
    player.audioOutputDeviceUniqueID = MutedPreviewAudioRoute.builtInOutputUID()
    let playerID = ObjectIdentifier(player)
    muteObservation = player.observe(\.isMuted, options: [.new]) { [weak self] _, _ in
      Task { @MainActor in
        guard let self, let player = self.player, ObjectIdentifier(player) == playerID else { return }
        player.audioOutputDeviceUniqueID = player.isMuted ? MutedPreviewAudioRoute.builtInOutputUID() : nil
      }
    }
#endif
    // Nothing here is worth keeping the screen awake for — the real player is.
#if !os(visionOS)
    player.preventsDisplaySleepDuringVideoPlayback = false
#endif
    // The artwork comes back at the end rather than the trailer looping.
    player.actionAtItemEnd = .pause
    self.player = player

    // Observed on the item: `\.currentItem?.status` through the player is a key path
    // through an optional and does not reliably deliver.
    // A late event from an item torn down since (yield, restart) must not touch the
    // player that replaced it.
    let itemID = ObjectIdentifier(item)
    statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
      let status = item.status
      Task { @MainActor in
        guard let self, self.isCurrent(itemID) else { return }
        self.handle(status: status)
      }
    }

    endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                        object: item,
                                                        queue: .main) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.isCurrent(itemID) else { return }
        if self.isFullScreen {
          self.endedWhileFullScreen = true
        } else {
#if os(iOS) || os(visionOS)
          // Heard inline (iPad's speaker): hand the sound back so the music resumes.
          if !self.isMuted { PlaybackAudioSession.deactivate() }
#endif
          self.teardown()
        }
      }
    }
  }

  /// Pauses rather than tears down when the hero scrolls away: the player stays
  /// warm so scrolling back up resumes mid-trailer, while the backdrop hides the
  /// layer and shows a blurred still. Stopping the decode is what keeps the seasons
  /// rail from stuttering under a live `AVPlayerLayer`.
  func setActive(_ active: Bool) {
    guard isActive != active else { return }
    isActive = active
    applyPlayback()
  }

  private func handle(status: AVPlayerItem.Status) {
    switch status {
    case .readyToPlay:
      if let time = pendingSeek, let player {
        pendingSeek = nil
        // Shown only once it is on the frame it was left on, not from the top first.
        let seeking = ObjectIdentifier(player)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: CMTime(value: 1, timescale: 2)) { [weak self] _ in
          Task { @MainActor in
            guard let self, let player = self.player, ObjectIdentifier(player) == seeking else { return }
            self.revealPastIntro(player)
          }
        }
        return
      }
      guard !isReady, !isLoaded, let player else { return }
      revealPastIntro(player)
    case .failed:
      // A trailer that won't load just leaves the artwork in place.
      teardown()
    default:
      break
    }
  }

  /// Hands the preview over to the full-screen presentation and back. It is the same
  /// `AVPlayer` either way — that is the whole point of the gesture, the trailer keeps
  /// running rather than starting over — so all that changes is the sound and whether
  /// it is worth keeping the screen awake for.
  func setFullScreen(_ fullScreen: Bool) {
    guard isFullScreen != fullScreen else { return }
    isFullScreen = fullScreen
    isExpanded = fullScreen
#if !os(visionOS)
    player?.preventsDisplaySleepDuringVideoPlayback = fullScreen
#endif
    if !fullScreen, endedWhileFullScreen {
      endedWhileFullScreen = false
      teardown()
#if os(iOS) || os(visionOS)
      PlaybackAudioSession.prepareAmbientPreview()
#endif
    } else {
      setMuted(!fullScreen)
      applyPlayback()
    }
#if !os(tvOS)
    // A hold that came up meanwhile (Low Power Mode, heat) applies now.
    if !fullScreen { updateHold() }
#endif
  }

  /// The sound without leaving the page (iPad's bar). Unmuted, the trailer is media
  /// someone chose to hear: `.playback` (through the Ring/Silent switch, taking over from
  /// music); muted again, back to `.ambient`.
  func setMuted(_ muted: Bool) {
    guard let player else { return }
#if os(macOS)
    // The system's output before the sound comes on, so none of it reaches the built-in
    // speakers; the `isMuted` observation in `start` covers AVKit's own volume control.
    if !muted { player.audioOutputDeviceUniqueID = nil }
#endif
    player.isMuted = muted
    if isMuted != muted { isMuted = muted }
#if os(iOS) || os(visionOS)
    if muted {
      PlaybackAudioSession.prepareAmbientPreview()
    } else {
      PlaybackAudioSession.activate()
    }
#endif
  }

  /// The page left the screen / came back. Unlike `stop`, the trailer resumes where it
  /// was: the page kept in its section (`MediaItemModelCache`) comes back as it was.
  func setSuspended(_ suspended: Bool) {
    guard isSuspended != suspended else { return }
    isSuspended = suspended
    applyPlayback()
  }

  /// Drops back to the artwork and forgets what was playing: the real player took over.
  func stop() {
    teardown()
    startedURL = nil
    yieldedURL = nil
    yieldedTime = nil
#if !os(tvOS)
    // A start waiting on a hold is abandoned too: it must not build its player later.
    deferredURL = nil
#endif
  }

  /// Another model has the player and this one will take it back on screen.
  var hasYielded: Bool { yieldedURL != nil }

  /// Plays or pauses to match the gates again — after AVKit paused the player on its
  /// way out of a presentation.
  func reapplyPlayback() {
    applyPlayback()
  }

  /// The URL running (or waiting on a hold), for a caller that swaps trailers.
  var currentURL: URL? { startedURL }

  /// Plays it hidden while the frame reader looks past an opening logo (Sasha, 2026-12-10),
  /// then shows it: everything that follows `isReady` (the still giving way, the shades,
  /// the banner's dots) waits for the film's own picture.
  private func revealPastIntro(_ player: AVPlayer) {
    isLoaded = true
    applyPlayback()
    let playerID = ObjectIdentifier(player)
    TrailerIntroReport.whenPastIntro(of: player) { [weak self] in
      guard let self, let current = self.player, ObjectIdentifier(current) == playerID, !self.isReady else { return }
      self.isReady = true
      self.applyPlayback()
    }
  }

  private func isCurrent(_ itemID: ObjectIdentifier) -> Bool {
    player?.currentItem.map(ObjectIdentifier.init) == itemID
  }

  private func teardown() {
    if Self.holder === self { Self.holder = nil }
    pendingSeek = nil
    player?.pause()
    isReady = false
    isLoaded = false
    isMuted = true
    endedWhileFullScreen = false
    statusObservation?.invalidate()
    statusObservation = nil
#if os(macOS)
    muteObservation?.invalidate()
    muteObservation = nil
#endif
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
    player = nil
  }

  isolated deinit {
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
    }
    statusObservation?.invalidate()
#if os(macOS)
    muteObservation?.invalidate()
#endif
  }
}

#if os(iOS) || os(visionOS)
/// Whether a video may start by itself behind the hero on this iPhone / iPad now — one
/// instance for every page, so a stack of cached title pages shares one path monitor.
///
/// Off while any of these holds, and back on (the trailer restarts from the top) once
/// none does:
/// - Settings › Accessibility › Motion › **Auto-Play Video Previews** is off
///   (`UIAccessibility.isVideoAutoplayEnabled`, the switch Apple's own apps obey), or
///   Reduce Motion is on;
/// - **Low Power Mode**, or the device is thermally serious or worse;
/// - **Low Data Mode** (`NWPath.isConstrained`) or a cellular / hotspot path
///   (`isExpensive`): a trailer is tens of megabytes nobody asked for.
@MainActor
final class AmbientVideoPolicy: ObservableObject {

  static let shared = AmbientVideoPolicy()

  @Published private(set) var allowsAutoplay = true

  private var isCheapNetwork = true
  private let monitor = NWPathMonitor()
  private var observations: Set<AnyCancellable> = []

  private init() {
    let center = NotificationCenter.default
    let names: [Notification.Name] = [
      UIAccessibility.videoAutoplayStatusDidChangeNotification,
      UIAccessibility.reduceMotionStatusDidChangeNotification,
      .NSProcessInfoPowerStateDidChange,
      ProcessInfo.thermalStateDidChangeNotification
    ]
    for name in names {
      // Power and thermal notifications arrive on an arbitrary thread.
      center.publisher(for: name)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        .store(in: &observations)
    }
    monitor.pathUpdateHandler = { [weak self] path in
      let cheap = path.status == .satisfied && !path.isConstrained && !path.isExpensive
      Task { @MainActor in
        guard let self, self.isCheapNetwork != cheap else { return }
        self.isCheapNetwork = cheap
        self.refresh()
      }
    }
    monitor.start(queue: DispatchQueue(label: "piratic.ambient-video.path", qos: .utility))
    refresh()
  }

  private func refresh() {
    let process = ProcessInfo.processInfo
    let allows = UIAccessibility.isVideoAutoplayEnabled
      && !UIAccessibility.isReduceMotionEnabled
      && !process.isLowPowerModeEnabled
      && process.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
      && isCheapNetwork
    if allowsAutoplay != allows { allowsAutoplay = allows }
  }
}
#endif

// `TrailerVideoLayer` lives in PiraticUI (`HeroVideo.swift`), shared with the Home hero.

#if os(iOS) || os(visionOS)
/// The hero trailer, opened full screen by the bar's expand button: the system player
/// (`AVPlayerViewController` — its own transport, scrubbing, AirPlay, swipe-down and ✕ to
/// close, and HDR / EDR output where the video has it) on the very `AVPlayer` the hero
/// plays, so it carries on with sound from the frame it was on, and back in the hero,
/// muted, from wherever it was left. The Apple TV app's banner does the same.
enum TrailerFullScreenPresenter {

  @MainActor
  static func present(_ trailer: TrailerPreviewModel) {
    guard let player = trailer.player, let presenter = topViewController() else { return }
    let controller = TrailerFullScreenController()
    controller.player = player
    // The ambient player is not worth a floating window or a Now Playing card.
    controller.allowsPictureInPicturePlayback = false
    controller.updatesNowPlayingInfoCenter = false
    controller.modalPresentationStyle = .fullScreen
    controller.onDismiss = { [weak trailer] in trailer?.setFullScreen(false) }
    trailer.setFullScreen(true)
    presenter.present(controller, animated: true)
  }

  /// The foreground window's top-most presented controller.
  @MainActor
  private static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    guard var top = scene?.keyWindow?.rootViewController else { return nil }
    while let presented = top.presentedViewController, !presented.isBeingDismissed {
      top = presented
    }
    return top
  }
}

/// Reports its own dismissal — swipe-down and ✕ both end here, which the player
/// delegate's full-screen callbacks do not cover for a modally presented controller.
final class TrailerFullScreenController: AVPlayerViewController {

  var onDismiss: (() -> Void)?

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isBeingDismissed || presentingViewController == nil else { return }
    guard let onDismiss else { return }
    self.onDismiss = nil
    // AVKit pauses the player on ✕ after this returns, which left the hero frozen on the
    // last frame (sim, 2026-11-30). Let go of the player and hand it back a turn later.
    player = nil
    Task { @MainActor in onDismiss() }
  }
}

#endif

#if !os(tvOS)
/// The playing hero trailer's own buttons in the bar, a group apart from «…»: expand
/// everywhere (iOS: full screen; Mac: the player window, whose green button is real full
/// screen), and the speaker too where the bar has room (iPad, Mac), as the Apple TV app's
/// banner pairs them on a wide window and keeps one on a phone (Sasha, 2026-11-30: on
/// iPhone expanding is worth more than the sound).
///
/// A modifier of its own observing the trailer and the hero phase, so the trailer
/// becoming ready, its sound, and the hero scrolling away re-run this and not the page.
struct HeroTrailerToolbar: ViewModifier {

  @ObservedObject var trailer: TrailerPreviewModel
  var phase: MediaItemHeroPhase
  /// iPad (regular width) and the Mac.
  var showsSound: Bool
#if os(iOS) || os(visionOS)
  /// A phone on its side has the bar's width for the pair too.
  @Environment(\.verticalSizeClass) private var verticalSizeClass
#endif

  func body(content: Content) -> some View {
#if os(iOS) || os(visionOS)
    let showsSound = showsSound || verticalSizeClass == .compact
#endif
    return content.toolbar {
      if trailer.player != nil, trailer.isReady, phase.isHeroOnScreen {
        HeroTrailerButtons(trailer: trailer, showsSound: showsSound)
      }
    }
  }
}

/// The speaker and expand pair, for the title page's bar and the Home page's.
struct HeroTrailerButtons: ToolbarContent {
  @ObservedObject var trailer: TrailerPreviewModel
  var showsSound: Bool
  /// Home on iOS: beside the hero's Settings gear (`.topBarTrailing`), which stays the
  /// last item in every case (Sasha, 2026-12-02); `.primaryAction` went to its right.
  var placement: ToolbarItemPlacement = .primaryAction

  var body: some ToolbarContent {
    // A cut with no sound track has nothing to turn on or to watch full screen.
    if trailer.hasSound {
    ToolbarItemGroup(placement: placement) {
      if showsSound {
        Button {
          trailer.setMuted(!trailer.isMuted)
        } label: {
          Label(trailer.isMuted ? "Turn Sound On" : "Turn Sound Off",
                systemImage: trailer.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        }
        .help(trailer.isMuted ? "Turn Sound On" : "Turn Sound Off")
      }
      Button {
        TrailerFullScreenPresenter.present(trailer)
      } label: {
        Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
      }
      .help("Full Screen")
    }
#if !os(visionOS)
    ToolbarSpacer(.fixed, placement: placement)
#endif
    }
  }
}
#endif

/// The item page's secondary actions, as menu content. Shared so the same list can be
/// a circle in the hero row (tvOS) or a toolbar item (iPhone / Mac) without either
/// copy drifting from the other.
struct MediaItemOverflowMenu: View {

  var isSeries: Bool
  var isWatched: Bool
  var isBookmarked: Bool
  var onWatchedToggle: () -> Void
  var onClearFromContinueWatching: () -> Void
  var onBrowseWatchlist: (() -> Void)?

  var body: some View {
    Button(action: onClearFromContinueWatching) {
      Label("Remove from Recently Watched", systemImage: "trash")
    }

    if isWatched {
      Button(action: onWatchedToggle) {
        Label("Mark as New", systemImage: "eye")
      }
    }

    if isSeries, isBookmarked, let onBrowseWatchlist {
      Button(action: onBrowseWatchlist) {
        Label("Browse My Watchlist", systemImage: "rectangle.grid.3x2")
      }
    }
  }
}

/// Full-bleed artwork that gives way to the trailer, with the title, metadata and
/// actions laid over it — the shape the Apple TV app uses. On iPhone the picture keeps
/// its own 16:9 band and the chrome sits under it instead.
struct MediaItemHeroView: View {

  var mediaItem: MediaItem
  /// The page's focus target — the primary action claims it, so a page whose content
  /// lands late still opens at the top rather than wherever the focus engine drifted.
  @FocusState.Binding var focus: MediaItemFocusTarget?
  /// Owned by the page so the same player plays behind the artwork and in the hero's
  /// Up-to-fullscreen gesture.
  @ObservedObject var trailer: TrailerPreviewModel
  /// iOS / macOS: pauses the ambient trailer once the hero has scrolled away. The hero
  /// never leaves the hierarchy on scroll, so this is measured rather than
  /// `onDisappear`. Read and written only inside this view. See `MediaItemHeroPhase`.
  var phase: MediaItemHeroPhase
  var linkProvider: NavigationLinkProvider
  var isWatched: Bool
  var isBookmarked: Bool
  var folders: [Bookmark]
  var folderIDsContainingItem: Set<Int>
  var onWatchedToggle: () -> Void
  /// Bulk form of the above: marks every episode of the season the primary button is
  /// pointing at. Nil collapses the checkmark back to a plain single-episode toggle.
  var onSeasonWatchedToggle: ((Season) -> Void)? = nil
  var onFolderToggle: (Bookmark) -> Void
  var onCreateFolder: ((String) -> Void)? = nil
  /// iPhone/iPad: a tap on Bookmarks adds or removes at once (`MediaItemModel.toggleBookmark`);
  /// the folder menu is the long press (Sasha, 2026-11-30). Nil keeps the menu on tap.
  var onBookmarkTap: (() -> Void)? = nil
  var onClearFromContinueWatching: () -> Void = {}
  /// Opens the Saved / watchlist tab — same destination as the CW long-press action.
  var onBrowseWatchlist: (() -> Void)? = nil
  /// Series watchlist toggle for the shared context menu (not the hero checkmark).
  var isInWatchlist: Bool = false
  var onToggleWatchlist: (() -> Void)? = nil
  /// When the next episode of the season kino.pub is on comes out — ahead, or aired and
  /// not uploaded yet (`MediaItemModel.awaitedEpisodeAirDate`). Drives Follow-as-primary.
  var awaitedEpisodeAirDate: Date? = nil
  /// TMDB's name and overview of the episode Play opens (`MediaItemModel.primaryEpisodeSchedule`).
  var primaryEpisodeSchedule: EpisodeSchedule? = nil
  /// `Season.id` → the number the chips show, once the episode grid has aligned.
  /// The play button uses it so it cannot say «11 сезон» while the row has no 11.
  var seasonLabels: [Int: Int] = [:]
  /// Download phase for the current playable; `nil` hides the control (flag off / TV).
  var downloadPhase: MediaActionDownloadPhase? = nil
  /// The page's bar has Download (every iPhone, landscape included): not in the row too.
  var downloadInBar = false
  var onDownload: (() -> Void)? = nil
  var onPauseDownload: (() -> Void)? = nil
  var onDeleteDownload: (() -> Void)? = nil
  var onDownloadSeason: ((Season) -> Void)? = nil
  var onDownloadUnwatchedInSeason: ((Season) -> Void)? = nil
  var onDownloadAllEpisodes: (() -> Void)? = nil
  var onMarkUnwatchedInSeason: ((Season) -> Void)? = nil
  var onMarkAllEpisodesWatched: (() -> Void)? = nil
  /// TMDB / Kinopoisk title logo when enrichment supplied one.
  var titleLogoURL: URL? = nil
  /// Which logo language the image route asked for (worker `lang` or default ru-first).
  var titleLogoRequestKind: TitleLogoRequestKind = .russianPreferred
  /// International / original title for the subtitle line (`heroTitlePartnerLine`).
  var titlePartnerLine: String? = nil
  /// Clean textless TMDB backdrop when enrichment supplied one.
  var preferredBackdropURL: URL? = nil
  var openingBackdropURLs: [URL] = []
  /// The logo blurs in when the page opens; off when the Home banner just showed it.
  var logoBlursIn: Bool = true
  /// Changes when this title's local picture cache is dropped, so the logo and
  /// backdrop load again instead of keeping the image they already decoded.
  var localCacheEpoch: Int = 0
  /// Certification from enrichment ("TV-14", "16+"). Rendered as one more capability
  /// chip in the metadata row — the item payload has no rating of its own.
  var ageRating: String? = nil
  /// TMDB's answer — air dates and status for the synopsis popup's facts line.
  var externalMetadata: TitleMetadata = TitleMetadata()
  @Environment(\.openURL) private var openURL
  /// False until external metadata settles. While false, the title slot stays empty
  /// (a logo is expected). Defaults to `false` so a missed flag cannot paint the
  /// lettered title and then swap it for a logo. Previews that want the name pass
  /// `true`. Text appears only after a confirmed miss.
  var externalMetadataLoaded: Bool = false
  /// «+ ещё N»: the page moves focus into the versions rail.
  var onShowMoreVersions: (() -> Void)? = nil
  /// tvOS: called whenever one of the hero's own controls takes focus, including moves
  /// between them. The page scrolls back to the top with it.
  var onFocusEntered: (() -> Void)? = nil
  /// Warm `BookmarkFoldersStore` once so a cold install is not an empty bookmark menu.
  var ensureBookmarkFoldersLoaded: (() async -> Void)? = nil
  /// TMDB proxy `/admin` panel — circle before ⋯ when a token is configured.
  /// Change Images and the worker's maintenance actions, in More; `nil` for a viewer.
  var imageAdmin: TitleImageAdminActions? = nil
  /// Opens a kino.pub episode's Info in the season rail: the synopsis, when it speaks of
  /// the episode Play opens, leads there instead of to the title's own popup.
  var onEpisodeInfo: ((Int) -> Void)? = nil
  /// A title kino.pub does not have (`ExternalTitle`): Play is «Где смотреть», and it lists
  /// `watchOffers` — nil while they are asked.
  var isExternalTitle: Bool = false
  var watchOffers: [WatchOffer]? = nil
  /// The country `watchOffers` were asked for.
  var watchCountry: String = WhereToWatchPreferences.country
  /// kino.pub's card of the title when kino.pub has it (`MediaItemModel.kinoPubCatalogID`):
  /// first in «Где смотреть», to sign in or to open kino.pub's page.
  var kinoPubCatalogID: Int? = nil
  /// Signed in to kino.pub: its row opens kino.pub's page rather than the sign-in.
  var kinoPubConnected = false
  /// The country picked in the popup's switch (`MediaItemModel.requestedWatchCountry`), and
  /// whether its services are still being asked.
  var requestedWatchCountry: String = WhereToWatchPreferences.country
  var watchOffersLoading = false
  /// The popup's switch, and its opening on the IP address's country.
  var selectWatchCountry: (String) -> Void = { _ in }
  var openWhereToWatch: (String?) -> Void = { _ in }
  /// kino.pub's row picked: its page (signed in) or the sign-in, from the page.
  var openKinoPub: (Int) -> Void = { _ in }
  /// Such a title not out yet: Play is its Bookmarks («Добавить в закладки») instead of «Где смотреть».
  var isUnreleasedTitle: Bool = false
  /// In place of the years for a title not out yet: «18 декабря 2027», «2027» or «Скоро».
  var upcomingReleaseText: String? = nil
  /// Such a title's Trailer: TMDB's first video for the title page (it has no kino.pub one).
  var externalTrailer: TrailerRef? = nil
  /// Every vote and review behind «Оценки и рецензии» (that section's header count): the
  /// badge after the scores, which scrolls down to it (Sasha, 2026-12-01).
  var ratingsTotal: Int = 0
  var onShowRatings: (() -> Void)? = nil
  /// MyShows' and soap4.me's scores of the episode the hero shows, as its Info has them.
  var episodeExtras: [MediaScores.Extra] = []
  /// The page's visible height: a short window gets two synopsis lines.
  var pageHeight: CGFloat = 0

  /// tvOS only: the Up gesture lifts the muted inline preview into a real full-screen
  /// player. Kept here so the same view that owns the preview owns its promotion.
  @State private var isTrailerFullScreen = false
  /// The people column's other scores fit with their counts (`stackedScores`).
  @State private var othersShowCounts = false
  /// Where the caption under the logo sits in the hero's band.
  @State private var captionPlace = HeroArtPlace()
  /// The hero picture's bitmap (Mac), and how light it is under the caption.
  @State private var heroArtBitmap: CGImage?
  @State private var captionArtLuminance: Double?
  /// Multi-version film: one Play opens «Choose a Version» instead of several pills.
  @State private var showsVersionPicker = false
  /// Bumped by a tap on the logo or the lines under it: the synopsis opens its Info, as
  /// «ЕЩЁ» does (Sasha, 2026-12-06: «по клику на лого и … страной и жанрами»).
  @State private var infoOpenRequest = 0
  /// «Где смотреть» on a title kino.pub does not have.
  @State private var showsWhereToWatch = false
  /// Pressed, waiting for the IP address's country before the popup opens.
  @State private var whereToWatchRequest = false
#if !os(tvOS)
  /// The band's size, for the corner poster and the column the title leaves it.
  @State private var heroBandSize: CGSize = Self.initialBandSize
  /// Trailer pressed before the details call brought its stream (iOS).
  @State private var awaitsTrailer = false
#endif
#if os(iOS) || os(visionOS)
  @Environment(NavigationState.self) private var navigationState
#endif
  @State private var showNewFolderAlert = false
  @State private var newFolderName = ""
  /// Actions currently showing a spinner (Mark Watched, Follow, …). Cleared when the
  /// underlying flag flips, or by the control itself once the tap returns.
  @State private var loadingActions: Set<MediaActionID> = []
  /// What became of the backdrop candidates, keyed by them: the hero is a picture hero
  /// once one has loaded, whether or not kino.pub sent a `wide` (the worker often has a
  /// backdrop when it did not), and a poster hero once all have failed. Kept in `phase`
  /// (the page's model), so a page rebuilt on coming back shows the same hero.
  private var backdropOutcome: (key: String, loaded: Bool)? {
    get { phase.backdropOutcome }
    nonmutating set { phase.backdropOutcome = newValue }
  }
  /// What the shared title slot is drawing — subtitle waits until this is not `.empty`.
  private var titleLogoMark: TitleLogoMark {
    get { phase.titleLogoMark }
    nonmutating set { phase.titleLogoMark = newValue }
  }
  private var deliveredLogoLanguage: WorkerArtworkLanguageTag? {
    get { phase.deliveredLogoLanguage }
    nonmutating set { phase.deliveredLogoLanguage = newValue }
  }
  /// The version play control that last held focus — its runtime stays in the metadata
  /// row once focus moves on (`runtimeVersion`).
  @State private var lastFocusedVersionID: Int?
#if os(tvOS)
  /// Once Play (or Follow-primary) has held focus, the synopsis joins the focus
  /// chain. Until then it stays a plain paragraph so it cannot steal entry focus
  /// and blink Play when `.task` corrects it.
  @State private var actionEntryClaimed = false
  /// The page is covered — the player, or another pushed page — so the next `onAppear`
  /// is a return rather than the first appearance. A return leaves focus to UIKit's own
  /// restoration (the control or card that was focused when the page was covered).
  @State private var isCovered = false
  /// Focus is in the sections below, not in the hero: the app's backdrop puts the
  /// material over the picture (`pageBackdropDetails`).
  @State private var inDetails = false
  @Environment(\.pageBackdropStage) private var backdropStage
  @Environment(\.colorScheme) private var systemColorScheme

  /// Dark only while a picture is actually behind the text. In the details the picture
  /// fades out, and a title with no picture at all (portrait poster in the corner, or a
  /// backdrop that never loaded) never had one: both sit on the system background, so
  /// the text follows the appearance — white on light grey was the bug (Sasha,
  /// 2026-10-25). While the picture is still loading, a catalogue `wide` is the guess.
  private var heroChromeColorScheme: ColorScheme {
    guard !inDetails else { return systemColorScheme }
    let key = Route.backdropKey(itemID: mediaItem.id)
    let onPicture = backdropStage?.hasPicture(for: key) ?? mediaItem.posters.hasSpecifiedWide
    return onPicture ? .dark : systemColorScheme
  }
#endif
  /// A series from the first frame: a listing copy names the type but carries no
  /// seasons, and «Nocturne» opened from one painted as a film — no «Series», no bell —
  /// then rebuilt its row and facts when the details came (Sasha, 2026-11-21).
  private var isSeries: Bool {
    mediaItem.isEpisodic
  }

  /// Films and series both get the checkmark, in progress or not started. It only
  /// disappears once there is nothing left to mark — a finished title reverses through
  /// Mark as New in More instead.
  private var showsWatchedButton: Bool {
    !isWatched
  }

  var body: some View {
    let _ = PerfCounters.bump("hero.body")
    platformBody
#if !os(tvOS)
      // The window toolbar goes dark over a picture too — the page reads it from here.
      .onChange(of: hasArtBackdrop, initial: true) { _, picture in
        phase.showsPicture = picture
      }
#endif
      // The hero is the only reader of `phase`, so the write lands here alone and the
      // page's body never re-runs for it.
      .onChange(of: phase.isHeroOnScreen) { _, onScreen in
        trailer.setActive(onScreen)
      }
#if os(tvOS)
      // Over the hero, not in the system sheet: that sheet is a fixed platter with a
      // navigation bar (the green truncated «Выберите версию»).
      .fullScreenCover(isPresented: $showsVersionPicker) {
        VersionPickerSheet(
          variants: mediaItem.playbackVariants,
          fallbackStillURL: mediaItem.posters.wideURL
            ?? (mediaItem.posters.big.isEmpty ? nil : mediaItem.posters.big),
          linkProvider: linkProvider
        )
        .presentationBackground(.clear)
        .pageColorScheme()
      }
#else
      .sheet(isPresented: $showsVersionPicker) {
        VersionPickerSheet(
          variants: mediaItem.playbackVariants,
          fallbackStillURL: mediaItem.posters.wideURL
            ?? (mediaItem.posters.big.isEmpty ? nil : mediaItem.posters.big),
          linkProvider: linkProvider,
          facts: { [mediaItem, externalMetadata] version in
            TitlePlaybackFacts(mediaItem: mediaItem, version: version, metadata: externalMetadata)
          }
        )
      }
#endif
#if os(tvOS)
      // `focus` is non-nil exactly while a hero control holds focus. Read here rather
      // than on the page, so a focus move re-renders the hero and nothing else.
      .onChange(of: focus) { old, target in
        if let target, let id = Self.actionID(forPlay: target), let version = choice(for: id) {
          lastFocusedVersionID = version.id
        }
        guard let target else {
          // The synopsis has only the action row below it, so focus leaving it never
          // means the details: it is the synopsis popup, which is not a presented
          // controller and slips past the overlay probe — the picture faded and the
          // text flipped scheme behind it (Sasha, 2026-10-25).
          if old != .plot { noteFocusLeftHero() }
          return
        }
        // «+ ещё N» sent focus to the versions rail: that is the details, not the hero.
        guard target != .versionsRail else {
          inDetails = true
          return
        }
        // Up from the sections lands on the entry control. To UIKit the whole SwiftUI
        // hero is one focus item (the hosting scroll view's group container); which
        // control inside it gets focus is SwiftUI's own search, and that went to the
        // circle nearest the card («…») or over the row onto the synopsis (Sasha,
        // 2026-11-17). Focus is already in the hero here, so this is a move between
        // two SwiftUI controls, not a write that pulls focus out of a UIKit card.
        if inDetails, old == nil, target != actionEntryTarget,
           target == .plot || target.isActionControl {
          FocusLog.decision("hero: up from the sections landed on \(target), entry is \(actionEntryTarget)")
          inDetails = false
          claim(actionEntryTarget, reason: "up from the sections")
          return
        }
        inDetails = false
        onFocusEntered?()
        if target.isActionControl, !actionEntryClaimed {
          // Defer unlocking the synopsis until after Play has settled — swapping
          // the paragraph for a Button in the same turn can steal entry focus back.
          Task { @MainActor in
            actionEntryClaimed = true
          }
        }
      }
      // First appearance: Play (or Follow when it leads) in the same turn, with the
      // synopsis out of the chain until it lands (`allowsFocus`).
      // Focus on the page is the system's: `.defaultFocus` on the row seeds the first
      // focus, UIKit restores it after the player or a pushed page, and nothing here
      // writes it again a moment later. The timed re-claims that used to follow every
      // appearance, row change and Follow promotion (0.08…0.9 s retry loops) moved focus
      // the viewer could see land, and were removed (Sasha, 2026-12-01).
      .onAppear {
        if isCovered {
          isCovered = false
          return
        }
        claimActionEntryFocus()
      }
      .onDisappear {
        isCovered = true
      }
      .pageBackdropDetails(inDetails, key: Route.backdropKey(itemID: mediaItem.id))
#endif
  }

#if os(tvOS)
  /// Entry control for the action row: Follow when promote-Follow leads, else Play
  /// (whatever it reads — Replay included).
  private var actionEntryTarget: MediaItemFocusTarget {
    .entry(promotesFollow: actionContext.promoteFollow)
  }

  private func claimActionEntryFocus() {
    if focus == nil || focus == .plot {
      FocusLog.decision("hero: entry claim \(actionEntryTarget) on appearing (focus was \(focus.map { "\($0)" } ?? "nil"))")
      focus = actionEntryTarget
    }
  }

  private func claim(_ target: MediaItemFocusTarget, reason: String) {
    FocusLog.decision("hero: claim \(target) — \(reason)")
    focus = target
  }

  /// Focus left the hero. It is the details only once something below has it and the
  /// page is still in front — not when the player or another page took it, not in
  /// the instant nothing is focused while a control is rebuilt, and not while a
  /// menu, alert or cover holds focus. Those take `@FocusState` off the row without
  /// moving into the sections, and treating them as the details faded the picture
  /// out from behind the menu (Sasha, 2026-10-25).
  private func noteFocusLeftHero() {
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(120))
      guard focus == nil, !isCovered, !TVFocusProbe.nothingFocused else { return }
      guard !TVFocusProbe.focusedItemIsOverlay else { return }
      inDetails = true
    }
  }

#endif

  @ViewBuilder
  private var platformBody: some View {
    Group {
#if os(tvOS)
      // The page gives the hero its height (`MediaItemLayout.heroFraction` of the screen)
      // and the chrome sits at its bottom edge. The hero draws no picture: the artwork and
      // its scrim are the navigation stack's backdrop, behind the scroll (`MediaItemView`
      // claims it), so the hero's text scrolls away over a picture that stays.
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottom) {
          // Full width of the hero, the height of the button band. Up from a card
          // to the right of the buttons hits the guide and lands on Play (or Follow
          // when it leads), not on the ellipsis and not through the row.
          HeroButtonRowGuide(
            entryIdentifier: actionContext.promoteFollow ? "piratic.hero.follow" : "piratic.hero.play",
            suspended: focus?.isActionControl == true
          )
          .frame(maxWidth: .infinity)
          .frame(height: 96)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
        .overlay(alignment: .topTrailing) { cornerPosterAccent }
        .clipped()
        // The same muted preview, promoted to sound and full screen without restarting.
        // Menu on the remote dismisses it — no chrome of our own over the picture.
        .fullScreenCover(isPresented: $isTrailerFullScreen, onDismiss: { trailer.setFullScreen(false) }) {
          fullScreenTrailer
        }
#else
      // 16:9 is the floor rather than the height, so a narrow window or a phone grows
      // the band instead of clipping the buttons off the top of it.
      //
      // Backdrop stays in the ambient scheme so the bottom seam still blends into the
      // page colour; only the overlay chrome is forced dark.
      let slop = Self.onScreenSlop
      let topChromeInset = phase.topChromeInset
      heroCanvas
        .frame(maxWidth: .infinity)
        // Geometry observers, not `GeometryReader` + `onChange`: those re-ran their body on
        // every scroll frame and wrote the phase from inside the view update, so the bar
        // changed in the same frame the scroll did — `<OnScrollPhaseContextChange
        // Modifier> tried to update multiple times per frame` while scrolling a title on
        // iPhone, right as its title came into the bar (Sasha, 2026-11-23). These run
        // after layout, once per change. The hero is never removed from the page's
        // `VStack`, so its frame, not `onDisappear`, says whether it is on screen.
        .onGeometryChange(for: Bool.self) { proxy in
          proxy.frame(in: .named(MediaItemLayout.scrollSpace)).minY >= -slop
        } action: { onScreen in
          if phase.isHeroOnScreen != onScreen { phase.isHeroOnScreen = onScreen }
        }
        .onGeometryChange(for: Bool.self) { proxy in
          Self.barTakesOver(
            heroFrame: proxy.frame(in: .named(MediaItemLayout.scrollSpace)),
            topChromeInset: topChromeInset
          )
        } action: { past in
          if phase.isHeroPastToolbar != past { phase.isHeroPastToolbar = past }
        }
#endif
    }
  }

#if !os(tvOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#if os(iOS) || os(visionOS)
  @Environment(\.scenePhase) private var scenePhase
#endif
  /// The page's side margins on a bleeding page (`PageMargins`), iOS only.
  @Environment(\.pageMargins) private var pageMargins

  /// Phone: the band grows with the title, plot and buttons. A fixed 16:9 clipped
  /// all of that into one short strip, and none of it was further up the scroll.
  /// Wider canvases keep the 16:9 floor.
  ///
  /// Also when the **content column** is phone-narrow while size class stays
  /// `.regular` — iPhone Duo folded, Split View, Stage Manager (Sasha, 2026-11-26).
  private var phoneHeroGrows: Bool {
#if os(iOS) || os(visionOS)
    if horizontalSizeClass == .compact { return true }
    if let width = pageMargins?.contentWidth, width > 0, width < 520 { return true }
    return false
#else
    false
#endif
  }

  /// The band at its aspect, whatever the words grew it to — the poster's size and
  /// column are measured against this, so a taller band does not grow the poster.
  private var heroBaseBandSize: CGSize {
    CGSize(width: heroBandSize.width, height: heroBandSize.width / resolvedBandAspect)
  }

  /// Full-bleed / phone-closed: 16:9, as the Apple TV app's title page on an iPad with
  /// its sidebar hidden (1194 × 672 pt, the first row's header and cards peeking under
  /// it). 16:11 filled the whole landscape screen there, and nothing below the hero
  /// showed (Sasha, 2026-12-09). With an overlaying iPad sidebar, the band's
  /// height matches a 4:3 of the content column (Apple TV app shrink) so the subject
  /// stays framed beside the glass (Sasha, 2026-11-26).
  ///
  /// Mac: 16:9, the Home banner's own aspect, so the picture opened from the banner
  /// keeps its framing (and its decode) instead of growing 24 % and losing its sides
  /// (Sasha, 2026-12-01). Taller only when the words need it.
///
/// visionOS takes the Mac's: its default window is itself 16:9, so the iPad's 16:11 band
/// ran past the window's bottom and hid the actions.
  static let bandAspect: CGFloat = 16 / 9
  static let sidebarBandAspect: CGFloat = 4 / 3
  static let sidebarOverlayThreshold: CGFloat = 40

  private var resolvedBandAspect: CGFloat {
#if os(iOS) || os(visionOS)
    let covered = pageMargins?.coveredLeading ?? 0
    guard covered >= Self.sidebarOverlayThreshold,
          let margins = pageMargins, margins.contentWidth > 0 else {
      return Self.bandAspect
    }
    // Layout width is still full-bleed; pick aspect so min height = contentWidth ÷ 4:3.
    let full = margins.contentWidth + margins.coveredLeading + margins.coveredTrailing
    let targetHeight = margins.contentWidth / Self.sidebarBandAspect
    return full / max(targetHeight, 1)
#else
    Self.bandAspect
#endif
  }

  /// 16:9 band — backdrop or clear fill, portrait poster top-trailing, chrome at the bottom.
  private var heroCanvas: some View {
    Group {
      if phoneHeroGrows {
#if os(iOS) || os(visionOS)
        phoneHero
#endif
      } else {
        // At least the band's aspect, taller when the words need it — the poster hero
        // shows its whole synopsis, and nothing may run off the top (Sasha, 2026-11-08).
        HeroBandLayout(aspect: resolvedBandAspect) {
          // The picture runs under the toolbar; the title starts below it.
          content
            .padding(.top, phase.topChromeInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity)
        .coordinateSpace(.named(HeroArtPlace.space))
        .onGeometryChange(for: CGSize.self, of: \.size) { size in
          heroBandSize = size
#if os(macOS)
          if size.width > 0 { HomeHeroCarousel.lastWidth = size.width }
#endif
        }
        .background(alignment: .topTrailing) {
          // Top-trailing, below the toolbar, in the band's upper half: it was centred
          // and filled the band, over the synopsis (Sasha, 2026-10-30).
          Group {
            if showsCornerPoster, let url = heroPosterURL {
              cornerPosterImage(url: url, bandSize: heroBaseBandSize)
                .padding(.top, phase.topChromeInset + Self.horizontalInset)
                .padding(.trailing, pageMargins?.trailing ?? Self.horizontalInset)
                .transition(.opacity)
            }
          }
          .animation(Self.heroStateChange, value: showsPicture)
        }
        .background {
          ZStack {
#if os(iOS) || os(visionOS)
            GeometryReader { proxy in
              wideScrollingBackdrop(size: proxy.size)
            }
#else
            scrollingBackdrop
#endif
            if !usesAdaptivePosterHero {
              scrollingScrim
            }
          }
          .modifier(HeroPictureDissolve(isOn: blursIntoPage))
          // The picture's crossfade, on the picture only. On the whole hero it also
          // animated the details landing in the same update (`showsPicture` follows the
          // payload's `wide`): old and new facts lines and buttons crossfaded over each
          // other for half a second (2026-11-30).
          .animation(Self.heroStateChange, value: showsPicture)
          .animation(Self.heroStateChange, value: showsWash)
          .modifier(HeroOverscrollStretch())
        }
        // Open at the top: the picture stretched by a pull-down shows above the hero.
        .clipShape(HeroOverscrollClip())
      }
    }
#if os(iOS) || os(visionOS)
    .onChange(of: scenePhase) { _, phase in
      if phase == .active {
        Artwork.rememberDisplayScale()
      }
    }
#endif
  }

#endif

#if os(iOS) || os(visionOS)
  /// iPhone: the Home banner's phone hero (Sasha, 2026-11-10), reworked 2026-11-16 after
  /// a week of use. The picture runs from the top edge, sharp, taller than the banner's
  /// still, and fades into itself as blurred glass under the words — nothing blurred
  /// above it. Play sits at one place on every title, at the foot of the picture: what
  /// is above it (logo, caption, facts) grows upward from it, everything else (scores,
  /// two lines of synopsis, the playback line) follows under it. All of it centred.
  private var phoneHero: some View {
    phoneContent
      .environment(\.colorScheme, heroChromeColorScheme)
      .padding(.top, phase.topChromeInset)
      .frame(maxWidth: .infinity)
      .onGeometryChange(for: CGSize.self, of: \.size) { heroBandSize = $0 }
      .background(alignment: .top) {
        // On the picture only: on the whole hero it crossfaded the details landing too —
        // two facts lines and two sets of buttons at once (2026-11-30).
        phoneBackdrop
          .animation(Self.heroStateChange, value: showsPicture)
          .animation(Self.heroStateChange, value: showsWash)
          .modifier(HeroOverscrollStretch())
      }
      // A clear edge where the hero ends, at the same place on every title: fading
      // into the page went muddy grey in the light appearance (Sasha, 2026-11-16).
      // Open at the top, so the picture stretched by a pull-down shows above the hero.
      .clipShape(HeroOverscrollClip())
  }

  private var phoneContent: some View {
    VStack(spacing: Self.contentSpacing) {
      // Above Play, bottom-aligned in a box of fixed height: a long title or a second
      // facts line grows up over the picture and never moves Play.
      VStack(spacing: Self.contentSpacing) {
        // Over the logo, never between it and the facts (Sasha, 2026-11-16).
        Group {
          if !FeatureFlags.heroStatusInFactsLine, let status = titleStatus {
            TitleStatusBadge(status.text)
              .font(heroMetadataFont)
              // Half the gap to the logo it would have (Sasha, 2026-11-16).
              .padding(.bottom, -Self.phoneBadgeGapCut)
          }
        }
        .heroTextCrossfade(value: titleStatus?.text)
        titleBlock
        factsLine
      }
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity)
      .frame(height: phoneAbovePlayHeight, alignment: .bottom)

      actions
        .padding(.top, Self.actionsGap)
        .padding(.bottom, Self.actionsGap)

      // Under Play every line keeps its room, filled or not — one line of scores, two of
      // synopsis, one playback line — so the hero ends at one place (Sasha, 2026-11-16).
      // The slots alone give the height; what is drawn in them never changes it.
      // A title not out yet has no scores: their line goes to the synopsis (Sasha,
      // 2026-12-05: «у невышедших можно сверху +1 строку для описания»). Known from the
      // first frame (`isUnreleasedTitle`), so the slots never trade places.
      if !hasNoScoresToCome {
        phoneLineSlot(lines: 1, font: Self.phoneMetaFont)
          .frame(maxWidth: .infinity)
          .overlay { scoresLine }
      }
      phoneLineSlot(lines: phoneSynopsisLines, font: MediaItemPlotView.font)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) {
          if hasSynopsis {
            MediaItemPlotView(
              title: mediaItem.displayTitle,
              plot: synopsis.plot,
              lead: synopsis.lead,
              maxLines: phoneSynopsisLines,
              centered: true,
              focus: $focus,
              popupSubtitle: popupOriginalTitle,
              summary: MediaItemSynopsisSummary(mediaItem: mediaItem, metadata: externalMetadata),
              onOpen: episodeInfoAction,
              openRequest: infoOpenRequest
            )
          }
        }
        .heroTextCrossfade(value: synopsisText, alignment: .top)
      phoneLineSlot(lines: 1, font: Self.phoneMetaFont)
        .frame(maxWidth: .infinity)
        .overlay { playbackLine }
    }
    // Clear of the notch in landscape (`PageMargins`).
    .pageMarginPadding(fallback: Self.horizontalInset)
    .padding(.bottom, Self.bottomInset)
  }

  /// The room of `lines` lines of `font`, drawn as nothing.
  private func phoneLineSlot(lines: Int, font: Font) -> some View {
    Text(verbatim: Array(repeating: " ", count: max(lines, 1)).joined(separator: "\n"))
      .font(font)
      .hidden()
      .accessibilityHidden(true)
  }

  /// The picture's height under the bars: taller than the banner's 16:10 (Sasha,
  /// 2026-11-16: «растянуть повыше бекдропы»).
  private var phoneStillHeight: CGFloat {
    (heroBandSize.width * CompactHeroStill.tallness).rounded()
  }

  /// The box above Play, under the bars: Play's top lands at the same share of the
  /// picture on every title.
  private var phoneAbovePlayHeight: CGFloat {
    max(0, (phoneStillHeight * Self.phonePlayAt).rounded() - Self.actionsGap)
  }

  @ViewBuilder
  private var phoneBackdrop: some View {
    let size = heroBandSize
    let still = phoneStillHeight
    let blurs = blursIntoPage
    ZStack(alignment: .top) {
      // With the page's blurred backdrop the hero draws no blurred layer of its own: the
      // picture fades straight into the page's, and a second blur of other colours under
      // the words showed as a box (Sasha, 2026-11-30).
      if !blurs {
        MediaItemPosterWash(url: heroWashURL, onOutcome: noteWash(loaded:))
      }
      Color.black
        .opacity(!blurs && !showsPicture && showsWash ? Self.posterWashDim : 0)
      Color.Piratic.posterHeroPlate
        .opacity(!blurs && usesAdaptivePosterHero ? 1 : 0)
      if !backdropCandidates.isEmpty, size.width > 0 {
        CompactHeroPicture(urls: backdropCandidates, width: size.width, height: size.height,
                           topBleed: phase.topChromeInset, stillHeight: still, fromTop: true,
                           blursBelow: !blurs,
                           // Under a playing trailer the sharp still goes: both fading
                           // out over the same run were a double exposure — the still's
                           // people showing through the video (Sasha, 2026-11-30).
                           showsSharp: !(trailer.isReady && trailer.player != nil && !trailer.isExpanded),
                           onLoaded: { noteBackdrop(loaded: true) },
                           onFailed: { noteBackdrop(loaded: false) })
          .id(localCacheEpoch)
      }
      // Over the sharp part of the picture only, fading into the same blurred still
      // below: nothing blurs live video (the material-over-video cost), and the glass
      // under the words keeps sampling a still.
      if let player = trailer.player, trailer.isReady, !trailer.isExpanded, size.width > 0 {
        TrailerVideoLayer(player: player)
          .frame(width: size.width,
                 height: CompactHeroPicture.fromTopPictureHeight(width: size.width,
                                                                 topBleed: phase.topChromeInset,
                                                                 stillHeight: still))
          .mask { blurs ? CompactHeroPicture.fromTopLongFade : CompactHeroPicture.fromTopFade }
          .transition(.opacity)
      }
      if showsCornerPoster, let url = heroPosterURL, still > 0 {
        let posterHeight = (still * Self.phonePosterShare).rounded()
        CachedRemoteImage(url: url, contentMode: .fit)
          .frame(width: (posterHeight * CardAspect.poster.ratio).rounded(), height: posterHeight)
          .clipShape(RoundedRectangle(cornerRadius: Self.trailingPosterCornerRadius, style: .continuous))
          .padding(.top, phase.topChromeInset)
          .transition(.opacity)
          .accessibilityHidden(true)
      }
      if !usesAdaptivePosterHero {
        // From a little way into the picture, so its top keeps its colour.
        CompactHeroScrim(start: size.height > 0
                         ? min(Self.phoneScrimMaxStart,
                               (phase.topChromeInset + still * Self.phoneScrimStillShare) / size.height)
                         : 0.38)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .top)
    .clipped()
    .modifier(HeroPictureDissolve(isOn: blursIntoPage))
    .allowsHitTesting(false)
    .animation(.easeInOut(duration: 0.6), value: trailer.isReady)
  }

  /// Half of what stands between the status capsule and the logo: the stack's
  /// spacing and the title block's own top inset.
  static let phoneBadgeGapCut: CGFloat = (contentSpacing + bottomInset / 1.5) / 2
  /// Play's top, as a share of the picture under the bars.
  static let phonePlayAt: CGFloat = 0.88
  /// A poster-only title's poster, as a share of the picture's height.
  static let phonePosterShare: CGFloat = 0.5
  /// A title kino.pub does not have that is not out yet: nobody has rated it.
  private var hasNoScoresToCome: Bool { isExternalTitle && isUnreleasedTitle }

  /// The phone hero's synopsis lines: one more where the scores line has nothing to hold.
  private var phoneSynopsisLines: Int {
    (tabletHeroLineLimit ?? Self.phonePlotLines) + (hasNoScoresToCome ? 1 : 0)
  }

  /// Synopsis lines under Play before «ЕЩЁ» (Sasha, 2026-11-16).
  static let phonePlotLines = 2
  /// The shade starts this far down the picture…
  static let phoneScrimStillShare: CGFloat = 0.35
  /// …and never lower than this share of the hero.
  static let phoneScrimMaxStart: CGFloat = 0.5
#endif

  /// The phone's one centred column (Sasha, 2026-11-10) instead of the leading one.
  private var centersColumn: Bool {
#if os(iOS) || os(visionOS)
    phoneHeroGrows
#else
    false
#endif
  }

  /// The wide hero's synopsis and subtitle cap: the Mac, iPad, and an iPhone turned on its
  /// side once it gets the wide layout (regular width, Pro Max / Plus) — there the
  /// synopsis ran five or six lines into a band only a phone's height tall (Sasha,
  /// 2026-11-29). The phone's own centred hero keeps its two-line slot.
  private var tabletHeroLineLimit: Int? {
#if os(iOS) || os(visionOS)
    if UIDevice.current.userInterfaceIdiom == .pad { return shortBandLineLimit ?? 3 }
    return phoneHeroGrows ? nil : 3
#elseif os(macOS)
    // Three on the Mac too, the poster hero included (Sasha, 2026-11-29); two in a short
    // window (2026-12-02).
    shortBandLineLimit ?? 3
#else
    nil
#endif
  }

#if !os(tvOS)
  /// Two lines of synopsis in a short window: three left too much text for the room
  /// (Sasha, 2026-12-02). The window, not the band: on the Mac the band is 16:9 of the
  /// width, taller than a short window.
  private var shortBandLineLimit: Int? {
    let short = (pageHeight > 0 && pageHeight < Self.shortPageHeight)
      || (heroBandSize.height > 0 && heroBandSize.height < Self.shortBandHeight)
    return short ? 2 : nil
  }
  static let shortBandHeight: CGFloat = 560
  static let shortPageHeight: CGFloat = 720
#endif

  private var columnAlignment: HorizontalAlignment { centersColumn ? .center : .leading }
  private var columnTextAlignment: TextAlignment { centersColumn ? .center : .leading }

  private func cornerPosterImage(url: URL, bandSize: CGSize) -> some View {
    let size = Self.posterAccentSize(in: bandSize)
    return CachedRemoteImage(url: url, contentMode: .fit)
      .frame(width: size.width, height: size.height)
      .clipShape(RoundedRectangle(cornerRadius: Self.trailingPosterCornerRadius, style: .continuous))
  }

#if os(tvOS)
  /// 2:3 at `trailingPosterWidth`, scaled down only when the band is too short.
  static func posterAccentSize(in bandSize: CGSize) -> CGSize {
    let width = trailingPosterWidth
    var height = width / CardAspect.poster.ratio
    let maxHeight = max(0, bandSize.height - horizontalInset * 2)
    if height > maxHeight, maxHeight > 0 {
      height = maxHeight
      return CGSize(width: height * CardAspect.poster.ratio, height: height)
    }
    return CGSize(width: width, height: height)
  }
#else
  /// 2:3, as tall as half the band — the upper half, which the title shares with it; the
  /// synopsis and the buttons below stay clear. A narrower window gets a smaller share, so
  /// the synopsis beside the poster keeps a reading width (Sasha, 2026-11-09).
  static func posterAccentSize(in bandSize: CGSize) -> CGSize {
    let share = posterAccentBandShares.first { bandSize.width >= $0.minWidth }?.share
      ?? posterAccentBandShares.last?.share ?? 0.5
    let height = max(0, bandSize.height * share)
    return CGSize(width: height * CardAspect.poster.ratio, height: height)
  }

  /// Band width breakpoints, widest first: a full Mac window or a landscape iPad Pro,
  /// a half-screen window or a portrait iPad, anything narrower.
  static let posterAccentBandShares: [(minWidth: CGFloat, share: CGFloat)] = [
    (1200, 0.5), (900, 0.42), (0, 0.34)
  ]
  /// Black over the blurred poster behind a poster hero, so the light chrome reads.
  static let posterWashDim: Double = 0.35
#endif

#if os(tvOS)
  @ViewBuilder
  private var cornerPosterAccent: some View {
    GeometryReader { band in
      if showsCornerPoster, let url = heroPosterURL {
        cornerPosterImage(url: url, bandSize: band.size)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
          .padding(.top, Self.horizontalInset)
          .padding(.trailing, Self.horizontalInset)
          .accessibilityHidden(true)
      }
    }
  }

  /// The trailer with nothing on it: black surround, aspect-fit so nothing is cropped,
  /// and the preview's own player so it carries on from where the hero left it.
  @ViewBuilder
  private var fullScreenTrailer: some View {
    ZStack {
//      Color.black.ignoresSafeArea()
      if let player = trailer.player {
        TrailerVideoLayer(player: player, gravity: .resizeAspect)
          .ignoresSafeArea()
      }
    }
    .onAppear { trailer.setFullScreen(true) }
  }
#endif

  // MARK: - Background

#if !os(tvOS)
  /// Whether the hero's bottom edge has gone up under the window toolbar (Mac) or the
  /// navigation bar (iPhone, iPad). One write per crossing, read by the title page's bar
  /// alone.
  /// Everywhere once the whole hero is under the bar, nothing of it left in view: on
  /// iPhone it took over once the words above Play reached the bar, and the bar's backing
  /// and title came in over half a screen of picture (Sasha, 2026-11-29: «совсем когда
  /// все вне зоны видимости, все херо»).
  nonisolated private static func barTakesOver(
    heroFrame frame: CGRect,
    topChromeInset: CGFloat
  ) -> Bool {
    frame.maxY <= topChromeInset
  }

#endif

  /// Textless enrichment first, then kino.pub's own `wide` when the payload sent one.
  /// Portrait sizes are never stretched into the hero — they sit in `trailingPosterAccent`.
  static func backdropCandidates(for mediaItem: MediaItem, preferredBackdropURL: URL? = nil) -> [URL] {
    var seen = Set<String>()
    var urls: [URL] = []
    if let preferredBackdropURL, seen.insert(preferredBackdropURL.absoluteString).inserted {
      urls.append(preferredBackdropURL)
    }
    if mediaItem.posters.hasSpecifiedWide, let wide = mediaItem.posters.wide, !wide.isEmpty {
      let resolved = CoverArtwork.resolve(url: wide, kinopoiskID: mediaItem.kinopoisk)
      if seen.insert(resolved).inserted, let url = URL(string: resolved) {
        urls.append(url)
      }
    }
    return urls
  }

#if os(tvOS)
  /// The corner poster only while there is no picture — from the backdrop's own load, as
  /// on the Mac and the iPad: it stayed beside a wide picture that had come in when kino.pub
  /// sent no `wide` (Sasha, 2026-12-04: «постер не пропадал после загрузки широкого»).
  /// Until the backdrop answers, a `wide` or a TMDB-only title (its route by TMDB id) says
  /// to expect one.
  private var needsPosterAccent: Bool {
    let key = Route.backdropKey(itemID: mediaItem.id)
    let expectsPicture = mediaItem.posters.hasSpecifiedWide || isExternalTitle
    return !(backdropStage?.hasPicture(for: key) ?? expectsPicture)
  }
#else
  /// A picture behind the chrome — from the load, not a guess: loaded is a picture,
  /// failed is a poster. Until it answers, a `wide` from kino.pub says to expect one.
  private var showsPicture: Bool {
    if let backdropOutcome, backdropOutcome.key == backdropKey {
      return backdropOutcome.loaded
    }
#if os(iOS) || os(visionOS)
    if !phoneHeroGrows { return !backdropCandidates.isEmpty }
#else
    // The banner's picture is in hand: it is a picture hero from the first frame.
    if localCacheEpoch == 0, !openingBackdropURLs.isEmpty { return true }
#endif
    // A title kino.pub does not have asks the route by its TMDB id, which nearly always has
    // a backdrop: the hero lays out for it from the start, not as a poster that then grows
    // (Sasha, 2026-11-30). The route's 404 turns it into a poster hero.
    return (mediaItem.posters.hasSpecifiedWide || isExternalTitle) && !backdropCandidates.isEmpty
  }

  private var needsPosterAccent: Bool { !showsPicture }

  private var backdropKey: String {
    "\(localCacheEpoch)|" + backdropCandidates.map(\.absoluteString).joined(separator: "|")
  }

  private func noteBackdrop(loaded: Bool) {
    let key = backdropKey
    if let backdropOutcome, backdropOutcome.key == key, backdropOutcome.loaded == loaded { return }
    // No `withAnimation`: its transaction reached the whole hero, and when the picture
    // landed in the same update as the details payload, every structural change in it
    // (the button row, the facts line's ViewThatFits, the vibrant labels) crossfaded
    // the card's version with the title's — two button rows on screen (2026-11-30).
    // The backdrop layers animate `showsPicture` themselves.
    backdropOutcome = (key, loaded)
  }

  /// One crossfade for every change of what the hero is: wash → picture, poster →
  /// picture, the chrome going dark over it.
  static let heroStateChange = Animation.easeInOut(duration: 0.5)
#endif

  /// `animation` once the details have settled (`MediaItemHeroPhase.detailsSettled`);
  /// `nil` before, which also cancels any animation the same update carries (the
  /// picture's `withAnimation` landing with the payload), so the card's hero turns into
  /// the title's in one frame instead of both drawn over each other.
  private func detailChangeAnimation(_ animation: Animation) -> Animation? {
    phase.detailsSettled ? animation : nil
  }

  /// How the hero's words change: a line that arrives with the details or the external
  /// metadata, or changes on a settled page, crossfades in — never pops (Sasha,
  /// 2026-12-01: «плавный переход оставь»). Words only: the button row keeps
  /// `detailChangeAnimation`, so the card's row and the title's are not drawn together.
  static let textArrival = Animation.smooth

  /// Portrait accent whenever the catalogue sent no `wide` still.
  private var showsCornerPoster: Bool {
    needsPosterAccent && heroPosterURL != nil
  }

#if !os(tvOS)
  @Environment(\.colorScheme) private var systemColorScheme

  /// No picture and no poster to wash the band with — system labels on the page plate.
  /// A poster-only title keeps the blurred poster it opened on as its background, dimmed,
  /// with the same dark chrome a picture gets (Sasha, 2026-11-08): the plain plate under
  /// a corner poster read as a grey slab, and the toolbar went white on white over it.
  private var usesAdaptivePosterHero: Bool {
    !hasArtBackdrop
  }

  /// A picture, or the blurred poster standing in for one — once it has drawn, not
  /// merely because there is a URL for it.
  private var hasArtBackdrop: Bool {
    showsPicture || showsWash
  }

  /// The blurred poster drew. Kept in the phase, so a page rebuilt on coming back
  /// starts from what it already knew.
  private var showsWash: Bool {
    guard let heroWashURL, let outcome = phase.washOutcome else { return false }
    return outcome.key == heroWashURL.absoluteString && outcome.loaded
  }

  private func noteWash(loaded: Bool) {
    guard let key = heroWashURL?.absoluteString else { return }
    if let outcome = phase.washOutcome, outcome.key == key, outcome.loaded == loaded { return }
    // Not animated here for the reason in `noteBackdrop`; the backdrop layers animate it.
    phase.washOutcome = (key, loaded)
  }

  /// Settings › Appearance: the hero fades into the page's blurred copy of its picture.
  private var blursIntoPage: Bool { TitlePageBackdropPreference.isBlurred }

  private var heroChromeColorScheme: ColorScheme {
    usesAdaptivePosterHero ? systemColorScheme : .dark
  }
#endif

  /// Trailing column reserved in the title row — matches the poster in `heroCanvas`.
  private var posterColumnWidth: CGFloat {
#if os(tvOS)
    Self.trailingPosterWidth + Self.horizontalInset
#else
    Self.posterAccentSize(in: heroBaseBandSize).width + Self.horizontalInset
#endif
  }

  private var heroPrimaryForeground: Color {
#if os(tvOS)
    Color.Piratic.text
#else
    usesAdaptivePosterHero ? .primary : Color.Piratic.text
#endif
  }

  private var heroSecondaryForeground: Color {
#if os(tvOS)
    Color.Piratic.subtitle
#else
       usesAdaptivePosterHero ? Color.Piratic.text.opacity(0.85) : Color.Piratic.text.opacity(0.85)
#endif
  }

  private var heroMetaForeground: Color {
#if os(tvOS)
    Self.metaStyle
#else
    usesAdaptivePosterHero ? Color.primary.opacity(0.85) : Self.metaStyle
#endif
  }

#if !os(tvOS)
  /// The cover the cards draw (`medium`), so the wash comes out of the image cache.
  private var heroWashURL: URL? {
    _ = coverLanguage
    guard !mediaItem.posters.medium.isEmpty else { return heroPosterURL }
    return URL(string: CoverArtwork.resolve(url: mediaItem.posters.medium, kinopoiskID: mediaItem.kinopoisk))
  }
#endif

  private var heroPosterURL: URL? {
#if !os(tvOS)
    _ = coverLanguage
#endif
    let raw = [mediaItem.posters.big, mediaItem.posters.medium, mediaItem.posters.small]
      .first(where: { !$0.isEmpty }) ?? ""
    guard !raw.isEmpty else { return nil }
    return URL(string: CoverArtwork.resolve(url: raw, kinopoiskID: mediaItem.kinopoisk))
  }

// Settings › Scores: read on every platform (`lineScores`).
  @AppStorage(TitleScoresPreference.showsAllKey) private var scoresShowAll = true
  @AppStorage(TitleScoresPreference.hiddenKey) private var scoresHidden = ""
  @AppStorage(TitleScoresPreference.ordersManuallyKey) private var scoresOrderManually = false
  @AppStorage(TitleScoresPreference.orderKey) private var scoresOrder = ""

#if !os(tvOS)
  @AppStorage(CoverArtworkPreferences.languageKey) private var coverLanguage = ""

  private var backdropCandidates: [URL] {
    _ = coverLanguage
    // Opened from the Home banner: the banner's own picture, so the page opens on the
    // still that was just on screen instead of waiting for the details to name one
    // (the Mac opened on a black band, then faded a different decode in — 2026-12-01).
    if !phoneHeroGrows, localCacheEpoch == 0, !openingBackdropURLs.isEmpty {
      return openingBackdropURLs
    }
    return Self.backdropCandidates(for: mediaItem, preferredBackdropURL: preferredBackdropURL)
  }

#if os(iOS) || os(visionOS)
  private func wideScrollingBackdrop(size: CGSize) -> some View {
    ZStack(alignment: .top) {
      if !showsPicture {
        MediaItemPosterWash(url: heroWashURL, onOutcome: noteWash(loaded:))
        Color.black.opacity(showsWash ? Self.posterWashDim : 0)
        Color.Piratic.posterHeroPlate.opacity(usesAdaptivePosterHero ? 1 : 0)
      }
      if !backdropCandidates.isEmpty {
        WideHeroPicture(urls: backdropCandidates, width: size.width, height: size.height,
                        coveredLeading: pageMargins?.coveredLeading ?? 0,
                        onLoaded: { noteBackdrop(loaded: true) },
                        onFailed: { noteBackdrop(loaded: false) })
          .id(localCacheEpoch)
          .opacity(showsPicture ? 1 : 0)
      }
      if let player = trailer.player, trailer.isReady, !trailer.isExpanded {
        TrailerVideoLayer(player: player)
          .allowsHitTesting(false)
          .transition(.opacity)
      }
    }
    .animation(.easeInOut(duration: 0.6), value: trailer.isReady)
  }
#else
  /// The candidates always load, whatever the hero currently is, so a backdrop the
  /// worker has for a title kino.pub sent no `wide` for still arrives and takes over.
  /// Under it the page's blurred poster, unwashed: the plain page under a picture still on
  /// its way read as a grey slab (Sasha, 2026-10-30). Over both, the poster hero's plate
  /// while there is no picture. Decode at the measured band so Retina pixels match
  /// what is drawn.
  @ViewBuilder
  private var scrollingBackdrop: some View {
    // Exactly the band, top-aligned: at 16:9 the same box (and cache entry) as the Home
    // banner's picture, so the still opened from it paints on the first frame, framed
    // as it was. The old decode was 24 % wider than the band and centred in it: a
    // picture wider than its frame, which slid in from the right whenever its frame
    // was laid out again under an animation (Sasha, 2026-12-01).
    // Always the banner's box, even when the words make the band taller (the picture
    // then fills it, a little cropped at the sides): a decode keyed by the band's height
    // missed the banner's whenever the band grew, and faded in over the poster's wash
    // (Sasha, 2026-12-01: The Odyssey came in from its blue poster).
    let decode = heroBandSize.width > 1
      ? HomeHeroCarousel.macPictureSize(width: heroBandSize.width, topBleed: phase.topChromeInset)
      : CGSize.zero
    ZStack {
      MediaItemPosterWash(url: heroWashURL, onOutcome: noteWash(loaded:))
      if !backdropCandidates.isEmpty {
        FallbackRemoteImage(urls: backdropCandidates, contentMode: .fill, size: decode,
                            resizeMode: .fillTop, paintsFromMemory: true, fadesInFetched: true,
                            onLoaded: { noteBackdrop(loaded: true) },
                            onFailed: { noteBackdrop(loaded: false) },
                            onImage: { bitmap in
                              heroArtBitmap = bitmap
                              measureCaptionArt()
                            })
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          .id(localCacheEpoch)
          .onAppear {
#if DEBUG
            let list = backdropCandidates.map(\.absoluteString).joined(separator: " | ")
            print("[Artwork] hero id=\(mediaItem.id) candidates=\(list)")
#endif
          }
      }
      // Poster hero: the wash, dimmed under the dark chrome; no poster at all: the plate.
      Color.black
        .opacity(!showsPicture && showsWash ? Self.posterWashDim : 0)
      Color.Piratic.posterHeroPlate
        .opacity(usesAdaptivePosterHero ? 1 : 0)

      // Kept while expanded: this view is the one AVKit took full screen, and shows its
      // «playing in full screen» placeholder meanwhile.
      if let player = trailer.player, trailer.isReady {
        TrailerVideoLayer(player: player)
          .allowsHitTesting(false)
          .transition(.opacity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipped()
    .animation(.easeInOut(duration: 0.6), value: trailer.isReady)
  }

#endif

  /// Mac: the tvOS Home hero's legibility texture (`HeroBannerOverlay`: a 6% wash, the
  /// leading edge ramping in from a third of the way down, an eased bottom fade), and
  /// nothing fading the picture into the page — it ends on a clean edge. The flat
  /// top-and-bottom bands of the old backdrop scrim read as two slabs (Sasha, 2026-10-30).
  ///
  /// iPad takes the Mac's: fading into the page background went muddy grey in the light
  /// appearance, right under the white-on-glass buttons (Sasha, 2026-11-16) — the same
  /// fault the phone hero had, fixed there with a clean edge too.
  private var scrollingScrim: some View {
    ZStack {
      HeroLegibilityTexture(tone: .black)
      bottomShade
    }
  }

  /// A little more dark under the words than the shared texture gives (Sasha,
  /// 2026-11-09), and about twice that while the trailer plays behind them — moving
  /// pictures fight the text harder than a still.
  private var bottomShade: some View {
    LinearGradient(stops: [
      .init(color: .clear, location: Self.bottomShadeTop),
      .init(color: .black.opacity(trailer.isReady ? Self.bottomShadeTrailer : Self.bottomShadeStill),
            location: 1)
    ], startPoint: .top, endPoint: .bottom)
    .allowsHitTesting(false)
    .animation(.easeInOut(duration: 0.6), value: trailer.isReady)
  }

  /// Dark enough that the white Play stands off any picture, as the Apple TV app's
  /// does (Sasha, 2026-12-01: was 0.25 / 0.5 from 40%).
  static let bottomShadeTop: CGFloat = 0.3
  static let bottomShadeStill: Double = 0.7
  static let bottomShadeTrailer: Double = 0.8
#endif

  // MARK: - Foreground

  /// Wide screens (tvOS / Mac): two columns — title + actions | everything written.
  /// The third "starring" column is gone; its lines moved under the synopsis.
  /// Phone keeps a single stacked column, with the metadata row above the buttons.
  /// Hero chrome reads as dark over a picture: plot/credits use `Color.primary` via
  /// `Color.Piratic.text`, and tvOS does not pin `preferredColorScheme` — light
  /// appearance made the synopsis black on dark artwork (unreadable). With no picture
  /// behind it, it follows the appearance instead (`heroChromeColorScheme`).
  private var content: some View {
    contentBody
      .environment(\.colorScheme, heroChromeColorScheme)
#if os(tvOS)
      // In step with the picture fading out of / back into the backdrop.
      .animation(.easeInOut(duration: 0.45), value: heroChromeColorScheme)
#endif
  }

  /// Title / logo at the top, synopsis and actions on the bottom — Yellowstone layout.
  @ViewBuilder
  private var contentBody: some View {
    VStack(alignment: columnAlignment, spacing: 0) {
      heroTitleRow
      Spacer(minLength: 0)
      heroBottomBlock
    }
    // On the page margin every section under the hero starts at — clear of the iPad's
    // sidebar and the iPhone's notch (`PageMargins`), the sections' own inset elsewhere.
    // The Mac had the bottom gap on the sides too, 28 pt against the sections' 40, so
    // logo and buttons stood left of «Трейлеры и видео» (Sasha, 2026-12-04). The gap
    // under Play stays the short one (Sasha, 2026-12-01: it was too tall).
    .pageMarginPadding(fallback: Self.horizontalInset)
    .padding(.bottom, Self.bottomInset)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: centersColumn ? .top : .topLeading)
  }

  /// The people end level with the buttons, as the Apple TV app sets them. Their scores'
  /// two lines are kept from the first frame (`stackedScores`), so the cast arriving
  /// above them moves nothing under it.
  private var peopleColumnAlignment: VerticalAlignment { .bottom }

  /// The written column and the buttons under it, with the people in a column of their
  /// own on the right once the hero is wide enough for one (Sasha, 2026-11-08) — bottom
  /// aligned with the buttons, as the Apple TV app sets «В главных ролях».
  @ViewBuilder
  private var heroBottomBlock: some View {
    HStack(alignment: peopleColumnAlignment, spacing: Self.columnGutter) {
      leadingBottomColumn
#if !os(tvOS)
        .frame(width: showsCreditsColumn ? creditsRoom.map { $0 - creditsColumnWidth } : nil,
               alignment: .leading)
#endif
      if showsCreditsColumn {
        creditsBlock
          .frame(width: creditsColumnWidth, alignment: .leading)
      }
#if !os(tvOS)
      // The corner poster's column stays clear all the way down: the whole synopsis ran
      // under it (Sasha, 2026-11-08).
      if showsCornerPoster, !phoneHeroGrows {
        Color.clear
          .frame(width: max(0, posterColumnWidth - Self.columnGutter))
          .accessibilityHidden(true)
      }
#endif
    }
  }

  @ViewBuilder
  private var leadingBottomColumn: some View {
#if os(iOS) || os(visionOS)
    VStack(alignment: columnAlignment, spacing: Self.contentSpacing) {
      detailColumn
      actions
        .padding(.top, Self.actionsGap)
    }
#else
    VStack(alignment: .leading, spacing: Self.columnGutter) {
      detailColumn
      actions
    }
#endif
  }

  /// What it is, how it scores, what it is about, what it plays in (Sasha, 2026-11-08):
  /// «[Новый сезон] 2025–26 сериал  3 сезона, окончен  Триллер, драма, спорт  США  18+»,
  /// then «IMDb 6.8 (1.9K)  КП 6.8 (139)  TMDB 67% (44)», the synopsis, and
  /// «[4K]  Дубляж  Рус, англ». The people follow inline only when there is no room for
  /// their column and the screen is not a phone's.
  private var detailColumn: some View {
    VStack(alignment: columnAlignment, spacing: Self.contentSpacing) {
      // Above the facts, not in them, for now (Sasha, 2026-11-09); the Diagnostics
      // switch puts it back first in the line.
      Group {
        if !FeatureFlags.heroStatusInFactsLine, let status = heroStatus {
          TitleStatusBadge(status.text)
            .font(heroMetadataFont)
#if !os(tvOS)
            // Further from the caption above it (Sasha, 2026-12-02: «ниже на 6»).
            .padding(.top, 6)
#endif
            .padding(.bottom, Self.contentSpacing / 2)
        }
      }
      .heroTextCrossfade(value: heroStatus?.text,
                         alignment: centersColumn ? .center : .leading)
      factsLine
      // No overview at all: no paragraph, so no lone «ЕЩЁ» capsule taking focus
      // (2026-11-08). The popup's facts stay reachable from More.
      if hasSynopsis {
#if os(tvOS)
        MediaItemPlotView(
          title: mediaItem.displayTitle,
          plot: synopsis.plot,
          lead: synopsis.lead,
          focus: $focus,
          allowsFocus: actionEntryClaimed,
          popupSubtitle: popupOriginalTitle,
          summary: MediaItemSynopsisSummary(mediaItem: mediaItem, metadata: externalMetadata),
          onOpen: episodeInfoAction
        )
        .padding(.vertical, Self.contentSpacing / 2)
#else
        MediaItemPlotView(
          title: mediaItem.displayTitle,
          plot: synopsis.plot,
          lead: synopsis.lead,
          // Not on a phone: there the poster is above the words, not beside them.
          expandsFully: tabletHeroLineLimit == nil && showsCornerPoster && !centersColumn,
          maxLines: tabletHeroLineLimit,
          focus: $focus,
          popupSubtitle: popupOriginalTitle,
          summary: MediaItemSynopsisSummary(mediaItem: mediaItem, metadata: externalMetadata),
          onOpen: episodeInfoAction,
          openRequest: infoOpenRequest
        )
        .padding(.vertical, Self.contentSpacing / 2)
        .heroTextCrossfade(value: synopsisText,
                           alignment: centersColumn ? .top : .topLeading)
#endif
      }
      playbackLine
      // After the age, under the playback line — or in the people's column, under the
      // director, when the hero is wide enough for one (Sasha, 2026-12-01).
      // Elsewhere without the column the scores close the playback line (`playbackLine`).
      if !showsCreditsColumn, centersColumn {
        scoresLine
      }
    }
    .frame(maxWidth: .infinity, alignment: centersColumn ? .center : .leading)
#if os(tvOS)
    // Separate from the action row so Down leaves this section at the page's
    // `defaultFocus` (Play), not the geometrically nearest trailing circle.
    .focusSection()
#endif
  }

  @ViewBuilder
  private var heroTitleRow: some View {
    if showsCornerPoster, !centersColumn {
      HStack(alignment: .top, spacing: Self.columnGutter) {
        titleBlock
          .frame(maxWidth: .infinity, alignment: .leading)
        Color.clear
          .frame(width: posterColumnWidth)
          .accessibilityHidden(true)
      }
    } else {
      titleBlock
    }
  }

  @ViewBuilder
  private var titleBlock: some View {
    // Same session as the Home banner: empty while a logo is expected, cached
    // logo on the first frame, lettered title only after a confirmed miss.
    // Under a logo the subtitle is no wider than the logo is drawn — a long romaji title
    // ran across the window (Sasha, 2026-10-30). Under lettered type it keeps its width.
    // The phone's caption carries the country and keeps its own width: capped to the
    // logo it wrapped at « · США» (Sasha, 2026-11-16).
    SecondLineCappedToFirst(capsWidth: resolvedTitleLogoMark == .logo && !captionCarriesCountry,
                            alignment: columnAlignment) {
      TitleLogoSlot(
        resolution: TitleLogoResolution(
          url: titleLogoURL,
          lookupComplete: externalMetadataLoaded
        ),
        maxWidth: logoMaxWidth,
        maxHeight: logoMaxHeight,
        textMaxWidth: .infinity,
        alignment: columnAlignment,
        revealsWithBlur: logoBlursIn,
        onMarkChange: { titleLogoMark = $0 },
        // A slot rebuilt on coming back paints the logo from the cache and knows no
        // served language: keep the one it said before, or the subtitle flips.
        onDeliveredLanguageChange: { if let language = $0 { deliveredLogoLanguage = language } }
      ) {
        titlePrimaryText
      }
      .id(localCacheEpoch)
      titleSupplementaryBlock
        .heroTextArrival(value: [phoneCaption, supplementaryUnderTitle])
        .padding(.top, titleSupplementaryTopInset)
    }
    .id(mediaItem.id)
    .padding(.top, Self.bottomInset / 1.5)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(titleAccessibilityLabel)
    .modifier(TitleBlockHorizontalBounds(reservePosterColumn: showsCornerPoster && !centersColumn,
                                         alignment: centersColumn ? .center : .leading,
                                         bandWidth: titleBandWidth))
    .modifier(HeroOpensInfo(action: openInfoFromHero))
  }

  /// The title, and the country now written under it rather than in the facts line.
  private var titleAccessibilityLabel: String {
    guard captionCarriesCountry, let country = phoneCountry else { return mediaItem.displayTitle }
    return "\(mediaItem.displayTitle), \(country)"
  }

  /// The band's width for the title's cap; tvOS measures by its container instead.
  private var titleBandWidth: CGFloat {
#if os(tvOS)
    0
#else
    heroBandSize.width
#endif
  }

  /// The logo's box. Phone: the Home banner's phone budget, 70% × 26% of the width.
  /// Mac and iPad: a share of the band, never more than the fixed box — in a narrow
  /// window the logo stayed 440 pt wide and took the hero (Sasha, 2026-12-01; the Apple TV
  /// app's shrinks with its window).
  private var logoMaxWidth: CGFloat {
#if os(iOS) || os(visionOS)
    if centersColumn, heroBandSize.width > 0 { return (heroBandSize.width * CompactHeroLogo.widthShare).rounded() }
#endif
#if !os(tvOS)
#if os(macOS)
    // The banner's box, so the logo keeps its size from the banner to the page.
    if heroBandSize.width > 0 { return HomeHeroCarousel.wideLogoBox(width: heroBandSize.width).width }
#endif
    if heroBandSize.width > 0 { return min(Self.logoMaxWidth, (heroBandSize.width * Self.logoWidthShare).rounded()) }
#endif
    return Self.logoMaxWidth
  }

  private var logoMaxHeight: CGFloat {
#if os(iOS) || os(visionOS)
    if centersColumn, heroBandSize.width > 0 { return (heroBandSize.width * CompactHeroLogo.heightShare).rounded() }
#endif
#if !os(tvOS)
#if os(macOS)
    if heroBandSize.width > 0 { return HomeHeroCarousel.wideLogoBox(width: heroBandSize.width).height }
#endif
    if heroBandSize.width > 0 { return min(Self.logoMaxHeight, (heroBandSize.width * Self.logoHeightShare).rounded()) }
#endif
    return Self.logoMaxHeight
  }

#if !os(tvOS)
  /// The band's width before the page measures it. On the Mac, the width a hero was
  /// last laid out at (`HomeHeroCarousel.lastWidth`): the logo box, the title's cap and
  /// the picture's decode are right from the first frame, and a logo opened from the
  /// banner keeps the banner's size instead of coming in at the fixed box and shrinking
  /// (Sasha, 2026-12-10). The height is left unknown, as before.
  @MainActor private static var initialBandSize: CGSize {
#if os(macOS)
    CGSize(width: HomeHeroCarousel.lastWidth, height: 0)
#else
    .zero
#endif
  }

  /// The wide hero's logo box as shares of the band's width.
  static let logoWidthShare: CGFloat = 0.3
  static let logoHeightShare: CGFloat = 0.09
#endif

  private var titlePrimaryText: some View {
    Text(mediaItem.displayTitle)
      .font(Self.titleFont)
      .foregroundStyle(heroPrimaryForeground)
      .multilineTextAlignment(columnTextAlignment)
      .fixedSize(horizontal: false, vertical: true)
      .shadow(color: .black.opacity(titleShadowOpacity), radius: 12, x: 0, y: 2)
  }

  /// A shadow lifts the title off a picture; over the poster hero's wash it only smudged
  /// (Sasha, 2026-11-08).
  private var titleShadowOpacity: Double {
#if os(tvOS)
    0.5
#else
    showsPicture ? 0.5 : 0
#endif
  }

  /// Under the logo: localized vs original from the **served** worker stamp (`ru` /
  /// `en`), not only the `?lang=` query. Under lettered type: original when it differs.
  @ViewBuilder
  private var titleSupplementaryBlock: some View {
    if captionCarriesCountry, let caption = phoneCaption {
      // One text, so the other name arriving morphs into it rather than
      // fading in over the country; a long name gives way in its middle and the
      // country at the end stays.
      // The meta line's look, «1ч 48 мин» (Sasha, 2026-12-06).
      Text(verbatim: caption)
        .lineLimit(tabletHeroLineLimit ?? 1)
        .truncationMode(.middle)
        .contentTransition(.interpolate)
        .font(heroCaptionFont)
        .modifier(captionInk)
    } else if let line = supplementaryUnderTitle {
      Text(line)
        .lineLimit(tabletHeroLineLimit)
        .font(heroCaptionFont)
        .multilineTextAlignment(columnTextAlignment)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(captionInk)
    }
  }

  /// The caption's colour and shadow: the meta line's light ink, or dark ink where the
  /// picture under it is light — «TRON: Ares · США» on a bright fog was unreadable (Sasha,
  /// 2026-12-06: «шрифтец делать черным», «у нас же цвета есть»). How light comes from
  /// the worker's four quadrant colours for the picture (`ArtworkColors`), the quarter the
  /// caption is in; no colours, no change.
  private var captionInk: HeroCaptionInk {
    HeroCaptionInk(onLightArt: captionOnLightArt,
                   lightInk: heroMetaForeground,
                   shadowOpacity: titleShadowOpacity) { place in
      captionPlace = place
      measureCaptionArt()
    }
  }

  /// How light the hero picture is in the caption's box: the band shows the decoded
  /// picture filling it, top-aligned and centred across, so the box maps straight onto it.
  private func measureCaptionArt() {
    guard let bitmap = heroArtBitmap, captionPlace.canvas.width > 1, captionPlace.canvas.height > 1,
          !captionPlace.frame.isEmpty else {
      if captionArtLuminance != nil { captionArtLuminance = nil }
      return
    }
    let imageSize = CGSize(width: bitmap.width, height: bitmap.height)
    let scale = max(captionPlace.canvas.width / imageSize.width, captionPlace.canvas.height / imageSize.height)
    let drawn = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    let originX = (captionPlace.canvas.width - drawn.width) / 2
    let box = captionPlace.frame
    let unit = CGRect(x: (box.minX - originX) / drawn.width, y: box.minY / drawn.height,
                      width: box.width / drawn.width, height: box.height / drawn.height)
    let measured = ArtworkLuminance.mean(of: bitmap, in: unit)
    if captionArtLuminance != measured { captionArtLuminance = measured }
  }

  private var captionOnLightArt: Bool {
#if os(tvOS)
    false
#else
    guard isChromeOverArt, !usesAdaptivePosterHero else { return false }
    // The trailer, not the still, is under it while it plays: a light still left
    // «En nasjon i sjakk · Норвегия» black over the trailer's dark frames (Sasha,
    // 2026-12-09: «при воспроизведении ролика черные эти приколы белыми делать»).
    if trailer.player != nil, trailer.isReady { return false }
    // The picture itself under the caption, when the band has it…
    if showsPicture, let measured = captionArtLuminance {
      return measured > Self.lightArtLuminance
    }
    // …else the worker's colours for the quarter it is in.
    guard let raw = externalMetadata.pictureColors(kinds: showsPicture ? ["backdrop", "cover"] : ["poster"],
                                                   languages: ["und", "ru", "en"]),
          let colors = ArtworkColors(rawValue: raw) else { return false }
    let row = captionPlace.frame.midY > captionPlace.canvas.height / 2
      ? [colors.bottomLeading, colors.bottomTrailing]
      : [colors.topLeading, colors.topTrailing]
    let under = centersColumn ? ArtworkColors.RGB.average(row) : (row.first ?? colors.topLeading)
    return under.luminance > Self.lightArtLuminance
#endif
  }

  /// Above this the picture is light enough for dark ink (WCAG: white and black text
  /// contrast equally on a background of luminance ~0.18 linear ≈ 0.46 sRGB; the
  /// meta line is translucent, so it gives way a little later).
  static let lightArtLuminance: Double = 0.55

  /// Cached logo paints before ``TitleLogoSlot`` calls ``onMarkChange`` — treat as `.logo`.
  private var resolvedTitleLogoMark: TitleLogoMark {
    TitleLogoCaption.resolvedMark(titleLogoMark, logoURL: titleLogoURL)
  }

  /// Gap above the subtitle: looser under a wordmark than under lettered type.
  private var titleSupplementaryTopInset: CGFloat {
    guard (captionCarriesCountry ? phoneCaption : supplementaryUnderTitle) != nil else { return 0 }
    switch resolvedTitleLogoMark {
    // While the logo loads the slot is laid out as for one (`TitleLogoCaption.line`).
    case .logo, .empty: return Self.contentSpacing * 1.5
    case .text: return Self.contentSpacing
    }
  }

  /// The country beside the other name under the logo, as on the phone — the Mac and the
  /// iPad too (Sasha, 2026-12-01), and the Apple TV since the Mac's hero became the
  /// reference (Sasha, 2026-12-04: «мак версия актуальнее»).
  private var captionCarriesCountry: Bool { true }

  /// The age rating closes the playback line, as on the phone — the Mac and the iPad too
  /// (Sasha, 2026-12-01: «16+ и R в нижнюю строчку»), and the Apple TV (2026-12-04).
  private var playbackLineCarriesAge: Bool { true }

  /// The first production country.
  private var phoneCountry: String? {
    mediaItem.countryNames.first.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// The phone's caption: the other name, then where it was made — the name alone does
  /// not always say in what language it is (Sasha, 2026-11-16): «Dexter: Resurrection · США».
  private var phoneCaption: String? {
    let parts = [supplementaryUnderTitle, phoneCountry].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private var supplementaryUnderTitle: String? {
    TitleLogoCaption.line(mark: resolvedTitleLogoMark,
                          deliveredLanguage: deliveredLogoLanguage,
                          logoURL: titleLogoURL,
                          localized: mediaItem.localizedTitle,
                          original: mediaItem.originalTitle,
                          partner: titlePartnerLine,
                          assumesLogoWhileEmpty: true)
  }

  /// The other name, under the synopsis popup's title — whatever the hero's own subtitle
  /// line would say when the title is lettered, whether or not a logo replaced it.
  private var popupOriginalTitle: String? {
    let localized = mediaItem.displayTitle
    if let partner = titlePartnerLine, partner != localized { return partner }
    return mediaItem.originalTitle != localized ? mediaItem.originalTitle : nil
  }

  /// Heads the written column: the scores, when and how long, then the capability
  /// chips. IMDb, Kinopoisk, TMDB — the ratings block's sources except kino.pub,
  /// whose thumbs are not a rating. Kinopoisk with voters and no number is "?".
  private var lineScores: MediaScores {
    let preference = scoresPreference
    return allLineScores.keeping(preference.isShown)
  }

  /// Settings › Details › Info › Scores: which, and in what order.
  private var scoresPreference: TitleScoresPreference {
    TitleScoresPreference(showsAll: scoresShowAll, hidden: scoresHidden,
                          ordersManually: scoresOrderManually, order: scoresOrder)
  }

  private var allLineScores: MediaScores {
    isEpisodeHero ? episodeScores : seriesScores
  }

  /// The title's own scores, an episode's hero or not.
  private var seriesScores: MediaScores {
    MediaScores(mediaItem)
      .preferringIMDb(externalMetadata.relayedIMDbRating, votes: externalMetadata.relayedIMDbVotes)
      .preferringKinopoisk(externalMetadata.relayedKinopoiskRating, votes: externalMetadata.relayedKinopoiskVotes)
      .adding(tmdb: externalMetadata.tmdbRating,
              tmdbVotes: externalMetadata.tmdbVotes)
      .adding(extras: RatingSources.lineExtras(externalMetadata))
  }

  // MARK: - Facts, scores, playback, people

  /// The status capsule, then the facts in blocks that wrap whole — never a genre list
  /// broken across two lines.
  private var factsLine: some View {
    Group {
      if centersColumn {
        phoneFactsLine
      } else {
        regularFactsLine
      }
    }
    .heroTextArrival(value: FactsArrivalKey(blocks: factBlocks, status: titleStatus, ageRating: ageRating))
    .modifier(HeroOpensInfo(action: openInfoFromHero))
  }

  @ViewBuilder
  private var regularFactsLine: some View {
    let status = FeatureFlags.heroStatusInFactsLine ? heroStatus : nil
    // An episode's hero says nothing of the series — not its kind and years, its status,
    // its genres or where it was made: only the age rating stays (Sasha, 2026-12-01).
    let facts: (blocks: [String], genres: String?) = isEpisodeHero
      ? (blocks: [], genres: nil)
      : TitleInfoStripFacts.textBlocksMarkingGenres(
          mediaItem: mediaItem,
          metadata: externalMetadata,
          showsPlace: !captionCarriesCountry,
          dropsSeriesKind: centersColumn,
          years: upcomingReleaseText
        )
    let blocks = facts.blocks
    // On a phone the age rating closes the playback line instead (Sasha, 2026-11-16).
    // Elsewhere the upper strip is this facts line — honor Settings › Details › Age rating.
    // Convert + show-foreign can yield both «16+» and «R» (Sasha, 2026-11-25).
    let ratings = playbackLineCarriesAge
      ? []
      : MediaItemDisplayPreferences.ageRatingsForInfoStrip(ageRating)
    let pictograms = centersColumn ? [] : advisoryPictograms
    if status != nil || !blocks.isEmpty || !ratings.isEmpty || !pictograms.isEmpty {
      AboutFlowLayout(spacing: Self.metaSpacing, lineSpacing: Self.contentSpacing / 2,
                      centersRows: centersColumn) {
        if let status {
          TitleStatusBadge(status.text)
        }
        ForEach(blocks, id: \.self) { block in
          // Many genres stay on the row and end in «…» instead of moving down as a
          // second line (Sasha, 2026-12-09; series often name five or six).
          Text(verbatim: block)
            .lineLimit(1)
            .truncationMode(.tail)
            .layoutValue(key: AboutFlowTruncates.self, value: block == facts.genres)
            .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
        }
        if !ratings.isEmpty {
          TitleInfoStripAgeBadges(ratings: ratings)
            .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
        }
        if !pictograms.isEmpty {
          AdvisoryPictogramsView(pictograms: pictograms)
        }
      }
      .font(heroMetadataFont)
      .foregroundStyle(heroMetaForeground)
    }
  }

  /// Nordic-style content pictograms after the age badge (Diagnostics flag, off by default: they live on the age card below — Sasha, 2026-12-01).
  private var advisoryPictograms: [AdvisoryPictogram] {
    FeatureFlags.advisoryPictograms ? AdvisoryPictogram.from(externalMetadata) : []
  }

  /// The chrome is the forced-dark kind, over a picture or the blurred poster — where
  /// the meta lines go vibrant (`HeroVibrantLabel`).
  private var isChromeOverArt: Bool {
#if os(tvOS)
    heroChromeColorScheme == .dark
#else
    hasArtBackdrop
#endif
  }

  private var titleStatus: TitleStatus? {
    TitleStatus.resolve(mediaItem, externalMetadata, awaitedEpisodeAirDate: awaitedEpisodeAirDate)
  }

  /// The status capsule over the facts — the series', so none over an episode's hero.
  private var heroStatus: TitleStatus? {
    isEpisodeHero ? nil : titleStatus
  }

  /// The hero speaks of one episode — the one Play opens — the way the Apple TV app's
  /// does: its scores, not the series'; no series facts, status or views around it
  /// (Sasha, 2026-12-01). The wide hero only: the phone's lines keep the series'.
  private var isEpisodeHero: Bool {
    !centersColumn && synopsis.lead != nil
  }

  /// That episode's own scores: TMDB's audience for it.
  private var episodeScores: MediaScores {
    let schedule = primaryEpisodeSchedule
    func score(_ value: Double?) -> Double? { value.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil } }
    let tmdb = score(schedule?.voteAverage)
    let imdb = score(schedule?.imdbRating)
    // IMDb's, TMDB's, MyShows' and soap4.me's, as the episode's Info (Sasha, 2026-12-02).
    // soap4.me's live answer wins; the title card's stored score until it comes.
    var extras = episodeExtras
    if !extras.contains(where: { $0.source == .soap4me }), let soap = score(schedule?.soapRating) {
      extras.append(.init(source: .soap4me, score: soap, votes: schedule?.soapVotes))
    }
    return MediaScores(imdb: imdb, imdbVotes: imdb == nil ? nil : schedule?.imdbVotes,
                       tmdb: tmdb, tmdbVotes: tmdb == nil ? nil : schedule?.voteCount,
                       extras: extras)
  }

  /// kino.pub's views count the series' plays: not beside an episode's scores.
  private var heroViews: Int {
    isEpisodeHero ? 0 : mediaItem.views
  }

  /// «Аниме-сериал 2025–26 окончен», «3 сезона», «Триллер, драма, спорт», «США», «18+».
  /// A film: «Мультфильм 2026», «2ч 53м», genres, country. Shared with the synopsis modal.
  private var factBlocks: [String] { factBlocks() }

  /// `genreLimit` nil → every useful genre when they fit (Sasha, 2026-11-25). `place` false
  /// leaves the country out (the phone writes it beside the original title).
  private func factBlocks(genreLimit: Int? = nil, place showsPlace: Bool = true) -> [String] {
    TitleInfoStripFacts.textBlocks(
      mediaItem: mediaItem,
      metadata: externalMetadata,
      genreLimit: genreLimit,
      showsPlace: showsPlace,
      dropsSeriesKind: centersColumn,
      years: upcomingReleaseText
    )
  }

  /// The phone's facts: one line under the original title, never two — a second line
  /// pushed the logo up (Sasha, 2026-11-16). Genres give way one by one; the country
  /// is beside the original title (`phoneCaption`).
  /// Between the facts' blocks: the stack's spacing, as spaces. Outside the iOS-only
  /// block: the facts line is built on every platform.
  static let phoneFactsSeparator = "   "

  @ViewBuilder
  private var phoneFactsLine: some View {
    let status = FeatureFlags.heroStatusInFactsLine ? titleStatus : nil
    // Every genre count at once, fullest first: one card and one merge for all of them.
    let variants = TitleInfoStripFacts.textBlockVariants(
      mediaItem: mediaItem,
      metadata: externalMetadata,
      showsPlace: false,
      dropsSeriesKind: centersColumn,
      years: upcomingReleaseText
    )
    ViewThatFits(in: .horizontal) {
      // Keyed by genre count, as before: the same count keeps its identity when genres arrive.
      ForEach(Array(zip(variants.indices.reversed(), variants)), id: \.0) { _, blocks in
        HStack(spacing: Self.metaSpacing) {
          if let status {
            TitleStatusBadge(status.text)
          }
          // One text, so the details' fuller line morphs out of the listing's.
          Text(verbatim: blocks.joined(separator: Self.phoneFactsSeparator))
            .contentTransition(.interpolate)
        }
        .lineLimit(1)
        .fixedSize()
      }
    }
    .font(heroCaptionFont)
    .foregroundStyle(heroMetaForeground)
    .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
  }

  /// How long what Play offers runs — the episode it opens; for a film the version in focus, else the last one that was,
  /// else the first not yet watched (Sasha, 2026-10-25); the film's own runtime otherwise.
  private var runtimeText: String? {
    TitlePlaybackFacts.runtime(mediaItem: mediaItem, version: runtimeVersion, length: Self.runtimeLength)
  }

  /// The scores and kino.pub's views on one line. When the whole of it does not fit, it
  /// gives way in steps instead of squeezing (Sasha, 2026-11-09): the vote counts go
  /// first, then the views, then the sources with under a tenth of the votes and the
  /// Popcornmeter, then the smallest of what is left. Tomatometer and Metascore stay
  /// at the end throughout.
  ///
  /// Proposed width is the band between page margins so `ViewThatFits` sees the real
  /// column after a fold — not a stale full-window width under a vertical tab bar.
  private var scoresLine: some View {
    scoresLineBody
      // A score or a count that updates rolls to its new number (numericText).
      .heroTextArrival(value: lineScores)
      // Swapped whole only when the set of sources changes; a count or a score that
      // updates changes in place — keyed on the scores, the whole line blinked when
      // Kinopoisk's count moved by a thousand (Sasha, 2026-12-01).
      .heroTextCrossfade(value: scoresLineCrossfadeKey,
                         alignment: centersColumn ? .center : .leading)
  }

  /// What swaps the scores line whole. On the phone only the scores it can draw: a source
  /// with voters and no number, or one that came in with nothing to show, faded the line
  /// out and back with the same marks in it (Sasha, 2026-12-05: «моргают даже если ничего
  /// не меняется»).
  private var scoresLineCrossfadeKey: [MediaScoreLogo.Source] {
    if centersColumn {
      return lineScores.phoneLine().map(\.source)
    }
    return lineScores.allItems.map(\.source) + lineScores.extras.map(\.source)
  }

  /// The phone line's other audiences (TMDB, MyShows, AniList…) in the order they give way
  /// when the line is full: the fewest voters first, one at a time. Dropped all at once, a
  /// late fifth score left IMDb alone on a line that had held four (Sasha, 2026-12-05).
  private var phoneOthersByWeight: [MediaScoreLogo.Source] {
    let core = Set(lineScores.phoneLine(includesOthers: false).map(\.source))
    return lineScores.phoneLine()
      .filter { !core.contains($0.source) }
      .enumerated()
      .sorted { lhs, rhs in
        let l = lhs.element.votes ?? 0, r = rhs.element.votes ?? 0
        return l != r ? l > r : lhs.offset < rhs.offset
      }
      .map(\.element.source)
  }

  @ViewBuilder
  private var scoresLineBody: some View {
    let maxWidth = scoresLineMaxWidth
    // Views alone are no line of their own: they close the playback line (Sasha, 2026-11-16).
    if centersColumn, lineScores.hasDisplayableScore || mediaItem.views > 0 {
      // The phone: IMDb first, scales after numbers that could mislead, no vote counts,
      // the views last; the tail gives way when the line is full (Sasha, 2026-11-16).
      // One flat list with its own ids: a ForEach nested in ForEach under ViewThatFits
      // repeated an id (0 for both passes) and SwiftUI stopped the app (2026-12-06).
      ViewThatFits(in: .horizontal) {
        ForEach(phoneScoresVariants) { variant in
          phoneScoresRow(limit: variant.limit, views: variant.views, others: variant.others,
                         votes: variant.votes, totalVotes: variant.totalVotes)
        }
      }
      .font(Self.phoneMetaFont)
      .foregroundStyle(heroMetaForeground)
      .frame(maxWidth: maxWidth, alignment: .center)
    } else if lineScores.hasDisplayableScore {
      ViewThatFits(in: .horizontal) {
        scoresRow(votes: true, views: true)
        scoresRow(votes: false, views: true)
        scoresRow(votes: false, views: false)
        ForEach([0, 4, 3, 2, 1], id: \.self) { limit in
          scoresRow(votes: false, views: false, compactLimit: limit)
        }
      }
      .font(Self.secondaryFont)
      .foregroundStyle(heroMetaForeground)
      .frame(maxWidth: maxWidth, alignment: centersColumn ? .center : .leading)
    }
  }

  /// Content column width for scores / meta — page margins when known, else the band.
  private var scoresLineMaxWidth: CGFloat {
#if !os(tvOS)
    if let width = pageMargins?.contentWidth, width > 0 { return width }
    let between = bandWidthBetweenMargins
    if between > 0 { return between }
#endif
    return .infinity
  }

  /// One way the phone's scores line can be drawn, in the order `ViewThatFits` tries them.
  struct PhoneScoresVariant: Identifiable {
    let id: Int
    var limit: Int?
    var views: Bool
    var others: Set<MediaScoreLogo.Source>?
    var votes = false
    var totalVotes = false
  }

  /// IMDb's and Kinopoisk's own counts, as on the Home banner; then one total. The niche
  /// audiences (Douban, MyShows, Trakt…) give way before the critics and before the
  /// counts — one at a time, the fewest voters first; then the views; then the tail.
  private var phoneScoresVariants: [PhoneScoresVariant] {
    let others = phoneOthersByWeight
    var variants: [PhoneScoresVariant] = []
    func add(limit: Int? = nil, views: Bool, others: Set<MediaScoreLogo.Source>? = nil,
             votes: Bool = false, totalVotes: Bool = false) {
      variants.append(.init(id: variants.count, limit: limit, views: views, others: others,
                            votes: votes, totalVotes: totalVotes))
    }
    for total in [false, true] {
      add(views: true, votes: true, totalVotes: total)
      add(views: false, votes: true, totalVotes: total)
      for kept in stride(from: others.count - 1, through: 0, by: -1) {
        add(views: true, others: Set(others.prefix(kept)), votes: true, totalVotes: total)
      }
      add(views: false, others: [], votes: true, totalVotes: total)
    }
    add(views: false, others: [])
    for limit in [3, 2, 1] {
      add(limit: limit, views: false, others: [])
    }
    return variants
  }

  /// `others`: which of the other audiences stay (nil: all of them).
  private func phoneScoresRow(limit: Int?, views showsViews: Bool,
                              others: Set<MediaScoreLogo.Source>? = nil,
                              votes: Bool = false, totalVotes: Bool = false) -> some View {
    let views = mediaItem.views
    // No scores at all: the views are the line.
    let viewsShown = showsViews || !lineScores.hasDisplayableScore
    var scores = lineScores
    if let others {
      let dropped = Set(phoneOthersByWeight).subtracting(others)
      if !dropped.isEmpty { scores = scores.keeping { !dropped.contains($0) } }
    }
    return HStack(spacing: Self.metaSpacing) {
      MediaScoresView(scores, limit: limit, showsVotes: votes, phoneLine: true,
                      phoneLineOthers: true, phoneLineTotalVotes: totalVotes,
                      sourceOrder: scoresPreference.sourceOrder)
      if viewsShown, views > 0 {
        HStack(spacing: Self.glyphSpacing) {
          Image(systemName: Self.viewsSymbol)
          Text(verbatim: formattedViewCount(views))
        }
        .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(Text("MediaItem_Views")) \(views.formatted())"))
      }
    }
    .fixedSize()
  }

  private func scoresRow(votes: Bool, views showsViews: Bool, compactLimit: Int? = nil,
                         wraps: Bool = false) -> some View {
    let views = heroViews
    return HStack(alignment: wraps ? .top : .center, spacing: Self.metaSpacing) {
      if lineScores.hasDisplayableScore {
        if FeatureFlags.combinedRatingEnabled, let rating = lineScores.aggregate {
          RatingBadgeView(rating: rating)
          MediaScoresView(lineScores, showsVotes: votes, deduplicateAgainstAggregate: true, detailLine: true,
                          compactLimit: compactLimit, sourceOrder: scoresPreference.sourceOrder,
                          wraps: wraps)
        } else {
          // No aggregate: each score keeps its own logo rather than becoming one number.
          MediaScoresView(lineScores, showsVotes: votes, detailLine: true, compactLimit: compactLimit,
                          sourceOrder: scoresPreference.sourceOrder, wraps: wraps)
        }
      }
      // kino.pub's own count, last (Sasha, 2026-11-09): the eyes of the ratings
      // section's views tile.
      if showsViews, views > 0 {
        HStack(spacing: Self.glyphSpacing) {
          Image(systemName: Self.viewsSymbol)
          Text(verbatim: formattedViewCount(views))
        }
        .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(Text("MediaItem_Views")) \(views.formatted())"))
      }
    }
    .fixedSize(horizontal: !wraps, vertical: true)
  }

  /// What the synopsis says. A series the viewer is into but has not finished speaks of
  /// the episode Play opens, the way the Apple TV app does: «3 серия: Название.» in bold,
  /// then that episode's overview — the series' own plot when TMDB has none (Sasha,
  /// 2026-11-08).
  /// The synopsis' words, as `heroTextArrival` compares them.
  private var synopsisText: [String?] {
    let synopsis = synopsis
    return [synopsis.lead, synopsis.plot]
  }

  private var synopsis: (lead: String?, plot: String) {
    guard isSeries, isSeriesUnderWay, let (_, episode) = mediaItem.primaryEpisode else {
      return (nil, mediaItem.plot)
    }
    // Settings › Spoilers: an episode not started yet is named by its number only, and the
    // series' own plot stands in for its overview.
    let name = EpisodeSpoilers.hidesTitle(of: episode) ? nil
      : EpisodeTitle.preferred(kinopub: episode.title, metadata: primaryEpisodeSchedule?.name)
    // Multi-season: «1 сезон, 8 серия: Title» — Sasha circled the missing season (2026-11-14).
    let seasonCount = mediaItem.seasons?.count ?? 0
    let seasonNumber = mediaItem.primaryEpisode.map {
      $0.season.titleSeasonNumber ?? $0.season.number
    }
    var lead: String = {
      if seasonCount > 1, let seasonNumber {
        if let name {
          return String(format: "MediaItem_EpisodeLeadWithSeason".localized,
                        seasonNumber, episode.number, name)
        }
        return String(format: "MediaItem_EpisodeLeadSeasonNumber".localized,
                      seasonNumber, episode.number)
      }
      if let name {
        return String(format: "MediaItem_EpisodeLead".localized, episode.number, name)
      }
      return String(format: "MediaItem_EpisodeLeadNumber".localized, episode.number)
    }()
    if let last = lead.last, !".!?…".contains(last) { lead += "." }
    let overview = EpisodeSpoilers.hidesDescription(of: episode) ? nil
      : primaryEpisodeSchedule?.overview?.trimmingCharacters(in: .whitespacesAndNewlines)
    return (lead, overview.flatMap { $0.isEmpty ? nil : $0 } ?? mediaItem.plot)
  }

  /// The synopsis is the episode's: pressing it opens that episode's Info with the
  /// «Сериал | Сезон | Серия» tabs, on «Серия» (Sasha, 2026-11-29).
  private var episodeInfoAction: (() -> Void)? {
    guard let onEpisodeInfo, synopsis.lead != nil,
          let episodeID = mediaItem.primaryEpisode?.episode.id else { return nil }
    return { onEpisodeInfo(episodeID) }
  }

  /// The logo's and the facts' tap: the synopsis' Info, when there is a synopsis to
  /// open it (no paragraph, nothing to open — as «ЕЩЁ» is absent then).
  private func openInfoFromHero() {
    guard hasSynopsis else { return }
    infoOpenRequest += 1
  }

  private var hasSynopsis: Bool {
    let synopsis = self.synopsis
    return !synopsis.plot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || synopsis.lead != nil
  }

  /// Started — an episode watched or one in progress — and not finished.
  private var isSeriesUnderWay: Bool {
    guard mediaItem.playbackAction != .playAgain else { return false }
    if case .resume = mediaItem.playbackButtonContent { return true }
    return (mediaItem.seasons ?? []).contains { season in
      season.episodes.contains { $0.watched > 0 || $0.watching.time > 0 }
    }
  }

  /// The playback line, one format on every screen (Sasha, 2026-11-23: the Mac's
  /// «26 мин HD Русский, дубляж» and the iPhone's «26 мин Рус, Қаз DUB HD» were two
  /// formats for one thing): «45 мин  〰 Рус, Eng [DUB] [CC] [4K] [16+]», short the way
  /// Kinopoisk writes it (Sasha, 2026-11-16). The details are in the synopsis sheet.
  /// What does not fit gives way from the front of the tags: the voicing, then the
  /// runtime, then all but the first language. The age rating closes it on a phone
  /// only; elsewhere it is in the facts line. kino.pub's views close it where there is
  /// no score for them to follow (`scoresLine`) — on a phone they take the scores' slot.
  private var playbackLine: some View {
    let facts = playbackFacts
    return playbackLine(facts)
      .heroTextArrival(value: facts)
  }

  private var playbackFacts: TitlePlaybackFacts {
    TitlePlaybackFacts(
      mediaItem: mediaItem, metadata: externalMetadata, runtime: runtimeText,
      ratings: playbackLineCarriesAge ? MediaItemDisplayPreferences.ageRatingsForInfoStrip(ageRating) : [])
  }

  @ViewBuilder
  private func playbackLine(_ facts: TitlePlaybackFacts) -> some View {
    let views = centersColumn || lineScores.hasDisplayableScore ? 0 : heroViews
    let pictograms = centersColumn ? advisoryPictograms : []
    if !facts.isEmpty || views > 0 {
      // What does not fit gives way: the voicing, then all but the first language,
      // then the runtime.
      let noVoicing = facts.trimmed(voicing: true)
      let oneLanguage = facts.trimmed(voicing: true, languagesAfterFirst: true)
      let noRuntime = facts.trimmed(voicing: true, languagesAfterFirst: true, runtime: true)
      HStack(spacing: Self.metaSpacing) {
        ViewThatFits(in: .horizontal) {
          phonePlaybackRow(facts, views: views, pictograms: pictograms)
          phonePlaybackRow(noVoicing, views: views, pictograms: pictograms)
          phonePlaybackRow(facts, views: views)
          phonePlaybackRow(noVoicing, views: views)
          phonePlaybackRow(oneLanguage, views: 0)
          phonePlaybackRow(noRuntime, views: 0)
        }
        .font(heroCaptionFont)
        .foregroundStyle(heroMetaForeground)
        .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
        // The facts first; the scores take what is left.
        .layoutPriority(1)
        // An episode's own scores after the age marks, on the same line (Sasha,
        // 2026-12-01); the people column keeps the series'.
        if isEpisodeHero {
          episodeScoresRun
        } else if showsScoresInPlaybackLine {
          playbackScoresRun
        }
      }
    } else if isEpisodeHero {
      // Nothing to play from yet (no runtime, age or languages): the scores still show.
      episodeScoresRun
    } else if showsScoresInPlaybackLine {
      playbackScoresRun
    }
  }

  private func phonePlaybackRow(_ facts: TitlePlaybackFacts, views: Int,
                                pictograms: [AdvisoryPictogram] = []) -> some View {
    HStack(spacing: Self.metaSpacing) {
      TitlePlaybackItems(facts: facts)
      if !pictograms.isEmpty {
        AdvisoryPictogramsView(pictograms: pictograms)
      }
      if views > 0 {
        HStack(spacing: Self.glyphSpacing) {
          Image(systemName: Self.viewsSymbol)
          Text(verbatim: formattedViewCount(views))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(Text("MediaItem_Views")) \(views.formatted())"))
      }
    }
    .lineLimit(1)
    .fixedSize()
  }

  static let phoneLanguageLimit = 3

  /// kino.pub's voicing word → its drawing in `Media.xcassets/badges`.
  static let voicingBadgeAssets: [String: String] = ["DUB": "dub"]


  /// The column on the right, on every screen but a phone's — never moved under the
  /// synopsis: the synopsis and the column both narrow instead (Sasha, 2026-11-09). Beside
  /// a corner poster it sits left of the poster's column.
  private var showsCreditsColumn: Bool {
    // A title kino.pub does not have keeps the column from the first frame: its people
    // come with TMDB's answer, and a column arriving then moved the synopsis and scores.
    guard !creditLines.isEmpty || reservesCreditsColumn else { return false }
#if os(tvOS)
    return true
#else
    // Keep both columns readable in narrow windows and beside a portrait poster.
    guard !phoneHeroGrows, let available = creditsRoom else { return false }
    return available >= MediaItemPlotView.maxWidth * 0.65
#endif
  }

  /// A TMDB-only film or series whose hero names its people: the column stays whether
  /// TMDB has answered yet or not (its scores live there either way).
  private var reservesCreditsColumn: Bool {
    guard isExternalTitle else { return false }
    let profile = mediaItem.presentation
    return profile.showsHeroCastLine || (profile.showsHeroAuthorLine && !isSeries)
  }

#if !os(tvOS)
  /// The band between the page margins — keyed on this, not on the band: the band is as
  /// wide with the iPad's sidebar open as closed, the room beside it is not.
  private var bandWidthBetweenMargins: CGFloat {
    let margins = pageMargins.map { $0.leading + $0.trailing } ?? 2 * Self.horizontalInset
    return (heroBandSize.width - margins).rounded()
  }

  /// The band's width less the page margins, the gutter and the corner poster: what the
  /// written column and the people's column share.
  private var creditsRoom: CGFloat? {
    guard heroBandSize.width > 0 else { return nil }
    let margins = pageMargins.map { $0.leading + $0.trailing } ?? 2 * Self.horizontalInset
    var available = heroBandSize.width - margins - Self.columnGutter
    if showsCornerPoster { available -= posterColumnWidth }
    return available
  }
#endif

  /// A little under half the synopsis measure at most, as the Apple TV app's column is
  /// beside its text; a share of what is left beside the poster and the margins once
  /// the window is narrower than both at full width.
  private var creditsColumnWidth: CGFloat {
    let widest = MediaItemPlotView.maxWidth * Self.creditsColumnRatio
#if os(tvOS)
    return widest
#else
    guard let available = creditsRoom, available > 0 else { return widest }
    // 360 pt wherever the window has the room — a third of it left them at 280; never
    // wider, or the people crowd the synopsis (Sasha, 2026-12-01).
    return min(Self.creditsColumnMaxWidth, (available * Self.creditsColumnRoomShare).rounded())
#endif
  }

  /// One line per role, each wrapping on its own: «В ролях Мэтт Дэймон, Том Холланд,
  /// Энн Хэтэуэй», then «Режиссёр Кристофер Нолан» on a new line (Sasha, 2026-11-08).
  private var creditsBlock: some View {
    VStack(alignment: .leading, spacing: Self.creditLineSpacing) {
      ForEach(creditLines, id: \.role) { line in
        Text(creditLine(line))
          .lineSpacing(Self.creditLeading)
          .fixedSize(horizontal: false, vertical: true)
      }
      stackedScores(seriesScores.keeping(scoresPreference.isShown), views: mediaItem.views)
        .padding(.top, Self.contentSpacing / 2)
    }
    .font(heroMetadataFont)
    .multilineTextAlignment(.leading)
  }

  /// The scores in the people's column, over the cast (Sasha, 2026-12-01). First what
  /// kino.pub's own card carries — IMDb and Kinopoisk with their counts, then the views —
  /// so the line is there from the first frame; under it a line always kept for the
  /// others, which arrive later, without counts, wrapping as they need.
  /// The scores in two lines (Sasha, 2026-12-01): first what kino.pub's own card carries —
  /// IMDb and Kinopoisk with their counts, then the views — there from the first frame;
  /// under it one line kept for the others, empty or not, without counts, as many as fit
  /// on it and never a second line: nothing jumps as they arrive.
  private var stackedScores: some View { stackedScores(lineScores, views: heroViews, badge: !isEpisodeHero) }

  /// `scores` and `views`: the people column keeps the series' own on an episode's hero,
  /// so switching to the episode moves nothing there (Sasha, 2026-12-01).
  /// Without the people column, the title's scores close the playback line, on that one
  /// line, as an episode's do (Sasha, 2026-12-02).
  private var showsScoresInPlaybackLine: Bool {
    !showsCreditsColumn && !centersColumn && !isEpisodeHero && lineScores.hasDisplayableScore
  }

  private var playbackScoresRun: some View {
    // The probe is offered the width the line has, not the shown run's: as the run's
    // background it got the run's own width, and once the counts went (a narrower
    // window) the counted copy never fitted again — they were gone for good (Sasha,
    // 2026-12-04: «если подергать размер окна то пропадают раз и навсегда»).
    ProbedRun {
      scoresLines(lineScores, views: heroViews, badge: true, othersCounted: othersShowCounts, probes: false,
                  lineCount: 1)
      scoresLines(lineScores, views: heroViews, badge: true, othersCounted: true, probes: true, lineCount: 1)
        .hidden()
        .accessibilityHidden(true)
        .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { othersShowCounts = $0 }
    }
      .font(heroCaptionFont)
      .foregroundStyle(heroMetaForeground)
      .heroTextArrival(value: lineScores)
  }

  private func stackedScores(_ scores: MediaScores, views: Int, badge: Bool = true) -> some View {
    scoresLines(scores, views: views, badge: badge, othersCounted: othersShowCounts, probes: false)
      // Whether the others fit with their counts: a hidden copy with counts, which
      // reports no height when one of them would be left out (Sasha, 2026-12-01: «если
      // влезают и их немного — сразу с каунтерами»).
      .background {
        scoresLines(scores, views: views, badge: badge, othersCounted: true, probes: true)
          .hidden()
          .accessibilityHidden(true)
          .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { othersShowCounts = $0 }
      }
      // What fits on neither line is laid out past the edge; the clip hides it. Padded so
      // a rolling digit is not cut; open around it, where a hovered mark names its service.
      .padding(.vertical, Self.scoresClipSlop)
      .clipShape(ScoresClipShape())
      .padding(.vertical, -Self.scoresClipSlop)
      .font(Self.secondaryFont)
      .foregroundStyle(heroMetaForeground)
      .heroTextArrival(value: scores)
  }

  /// An episode's own scores, closing its playback line: one with its count, several
  /// without (Sasha, 2026-12-01).
  @ViewBuilder
  private var episodeScoresRun: some View {
    let scores = episodeScores.keeping(scoresPreference.isShown)
    let items = scores.detailLine().filter(\.hasKnownScore)
    if !items.isEmpty {
      HStack(spacing: Self.metaSpacing) {
        ForEach(items) { item in
          MediaScoresView(scores.keeping { $0 == item.source }, showsVotes: items.count == 1, detailLine: true)
            .fixedSize()
            .help(Self.scoreTooltip(item, withVotes: items.count > 1))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.scoreAccessibilityLabel(item))
        }
      }
      .font(heroCaptionFont)
      .foregroundStyle(heroMetaForeground)
      .transition(.opacity)
      .heroTextArrival(value: scores)
    }
  }

  /// Each source's page, as its tile in «Рейтинги» opens it.
  private var scoreLinks: [MediaScoreLogo.Source: URL] {
#if os(tvOS)
    [:]
#else
    Dictionary(RatingSources.scores(for: mediaItem, metadata: externalMetadata)
                 .compactMap { score in score.url.map { (score.logo, $0) } },
               uniquingKeysWith: { first, _ in first })
#endif
  }

  /// A score in the lines: named on hover and opening its source, as in «Рейтинги»
  /// (Sasha, 2026-12-06). Plain on tvOS and in the hidden probes.
  @ViewBuilder
  private func scoreMark(_ item: MediaScoreItem, links: [MediaScoreLogo.Source: URL], linked: Bool,
                         @ViewBuilder mark: () -> some View) -> some View {
#if os(tvOS)
    mark()
#else
    if linked {
      ScoreMarkLink(name: RatingSources.serviceName(item.source,
                                                    fallback: item.source == .kinopub ? "KinoPub" : item.source.rawValue),
                    url: links[item.source]) { mark() }
    } else {
      mark()
    }
#endif
  }

  private func scoresLines(_ scores: MediaScores, views: Int, badge: Bool, othersCounted: Bool, probes: Bool,
                           lineCount: Int = 2) -> some View {
    let order = scoresPreference.sourceOrder
    let first = scores.keeping { $0 == .imdb || $0 == .kinopoisk }
    let others = scores.keeping { $0 != .imdb && $0 != .kinopoisk }
    let firstItems = Self.ordered(first.detailLine().filter(\.hasKnownScore), by: order)
    let otherItems = Self.ordered(others.detailLine().filter(\.hasKnownScore), by: order)
    // One critics' score is kept, the first; a second gives way like an audience
    // (Sasha, 2026-12-01: «одну из критиков, а не обе сразу»).
    let keptCritic = otherItems.first { RatingSources.isCritic($0.source) }?.id
    // The hidden probes measure; only the shown copy links.
    let links = probes ? [:] : scoreLinks
    return ScoresTwoLines(spacing: Self.metaSpacing, lineSpacing: Self.scoresLineSpacing,
                          centers: centersColumn, reportsOverflow: probes, lineCount: lineCount) {
      // The line's height, kept while nothing has come (`ScoresTwoLines` reads it first).
      Text(verbatim: " ")
        .hidden()
        .accessibilityHidden(true)
      ForEach(firstItems) { item in
        scoreMark(item, links: links, linked: !probes) {
          MediaScoresView(first.keeping { $0 == item.source }, showsVotes: true, detailLine: true)
            .fixedSize()
        }
          .help(Self.scoreTooltip(item, withVotes: false))
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Self.scoreAccessibilityLabel(item))
      }
      if views > 0 {
        // The marks' own gap to their number (`MediaScoresView`): 6 read wider than the
        // scores beside it (Sasha, 2026-12-01).
        HStack(spacing: Self.scoreMarkSpacing) {
          Image(systemName: Self.viewsSymbol)
          Text(verbatim: formattedViewCount(views))
            .contentTransition(.numericText(value: Double(views)))
        }
        .fixedSize()
        .modifier(HeroVibrantLabel(isOverArt: isChromeOverArt))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(Text("MediaItem_Views")) \(views.formatted())"))
        .help("Scores.viewsTooltip".localized)
      }
      // The others after them on the first line while they fit, then on the second, in
      // their order by count (Sasha, 2026-12-01). When they do not all fit, the smallest
      // go first and one critics' score stays: «критики/зрители».
      ForEach(otherItems) { item in
        scoreMark(item, links: links, linked: !probes) {
          MediaScoresView(others.keeping { $0 == item.source }, showsVotes: othersCounted, detailLine: true)
            .fixedSize()
        }
          .help(Self.scoreTooltip(item, withVotes: !othersCounted))
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Self.scoreAccessibilityLabel(item))
          .layoutValue(key: ScoreDropPriority.self, value: Self.dropPriority(item, kept: item.id == keptCritic))
          .transition(.opacity)
      }
      // Only once the others have come, after them — alone it hung in the air, and its
      // count kept changing as they came (Sasha, 2026-12-01); and only when some are
      // left out (`ScoresTwoLines`).
#if !os(tvOS)
      // Not on the Apple TV: a focus stop in the middle of the people's column.
      if badge, !otherItems.isEmpty, ratingsTotal > 0, let onShowRatings {
        // Always the second line's: on the first it jumped down when the others came.
        ratingsBadge(action: onShowRatings)
          .layoutValue(key: ScoreOnSecondLine.self, value: true)
      }
#endif
    }
  }

#if !os(tvOS)
  /// «323K» after the scores, the section header's count: a click scrolls down to
  /// «Оценки и рецензии» (Sasha, 2026-12-01).
  private func ratingsBadge(action: @escaping () -> Void) -> some View {
    HeroRatingsBadge(total: ratingsTotal, font: Self.secondaryFont, action: action)
      .transition(.opacity)
  }
#endif

  /// Higher goes first when the others do not all fit: everything before the one kept
  /// critics' score, the fewer votes the sooner.
  private static func dropPriority(_ item: MediaScoreItem, kept: Bool) -> Double {
    let votes = Double(item.votes ?? 0)
    return (kept ? 1e12 : 2e12) - votes
  }

  /// VoiceOver keeps the whole count, «323 456 оценок» (Sasha, 2026-12-01).
  private static func scoreAccessibilityLabel(_ item: MediaScoreItem) -> String {
    let name = TitleScoreFamily.family(of: item.source)?.title ?? item.source.rawValue
    guard let votes = item.votes, votes > 0 else { return "\(name) \(item.displayScore)" }
    return "\(name) \(item.displayScore), \(votes.formatted()) \(votesUnit(votes, compact: false))"
  }

  /// «63 оценки», «1 оценка», «262K оценок»: the word agrees with the number written, and
  /// a «K» / «M» reads as «тысяч» / «миллионов» (Sasha, 2026-12-01: «63 оценок»).
  private static func votesUnit(_ votes: Int, compact: Bool) -> String {
    TraktDistributionCard.unit(compact && votes >= 1000 ? 1000 : votes)
  }

  /// On hover: the service, and its count where the line does not show it (Sasha,
  /// 2026-12-01).
  static func scoreTooltip(_ item: MediaScoreItem, withVotes: Bool) -> String {
    let name = TitleScoreFamily.family(of: item.source)?.title ?? item.source.rawValue
    // The brackets' own form, «323K», not «323 тыс.» (Sasha, 2026-12-01).
    guard withVotes, let votes = item.votes, let count = item.votesCompact else { return name }
    return "\(name) · \(count) \(votesUnit(votes, compact: true))"
  }

  /// Between the two scores lines: more than the text's own leading — the marks are
  /// taller than the words; 12, then 10 read as two groups (Sasha, 2026-12-01).
  static let scoresLineSpacing: CGFloat = 6
  static let scoresClipSlop: CGFloat = 6
  /// `MediaScoresView.markSpacing` (package-private): a mark to its number.
  static let scoreMarkSpacing: CGFloat = 3

  /// `items` in the viewer's order when there is one, else as they come (by votes).
  private static func ordered(_ items: [MediaScoreItem], by order: [MediaScoreLogo.Source]?) -> [MediaScoreItem] {
    guard let order else { return items }
    let rank = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
    return items.enumerated()
      .sorted { (rank[$0.element.source] ?? .max, $0.offset) < (rank[$1.element.source] ?? .max, $1.offset) }
      .map(\.element)
  }

  /// One run of attributed text rather than two concatenated `Text`s: the styling
  /// overloads that return `Text` are either iOS 17 or deprecated, and the label has
  /// to flow into the names on the same line anyway.
  private func creditLine(_ line: (role: String, names: String)) -> AttributedString {
    // «В ролях» / «Режиссёр» in the meta line's colour, «1ч 48 мин» (Sasha, 2026-12-06).
    var label = AttributedString(line.role.localized + " ")
    label.foregroundColor = heroMetaForeground

    var names = AttributedString(line.names)
    names.foregroundColor = heroPrimaryForeground

    return label + names
  }

  /// A handful of leads, then whoever directed or created it, each on its own line.
  ///
  /// Nobody stars in a stand-up set, a concert or a documentary, and their director is
  /// not who one picks them by: those name nobody here — their people are a Credits card
  /// in the information table. `MediaPresentationProfile` owns which is which. One person
  /// is «Режиссёр» / «Создатель», never the plural.
  private var creditLines: [(role: String, names: String)] {
    var lines: [(String, String)] = []
    let profile = mediaItem.presentation
    let cast: [String] = profile.showsHeroCastLine
      ? Array(heroCastNames.prefix(Self.creditNameLimit))
      : []
    if !cast.isEmpty {
      lines.append(("Starring.short", cast.joined(separator: ", ")))
    }
    // A series' creators: nobody picks a show by them (Sasha, 2026-12-01).
    if profile.showsHeroAuthorLine, !isSeries {
      let makers = Array(heroDirectorNames.prefix(Self.authorNameLimit))
      if !makers.isEmpty {
        lines.append((profile.authorLabelKey(count: makers.count), makers.joined(separator: ", ")))
      }
    }
    return lines
  }

  /// kino.pub's own «В ролях»; a title kino.pub does not have names TMDB's leads, as its
  /// cast rail does (`CastRanking.rail`), from the credits the page already loaded
  /// (Sasha, 2026-12-05: the column was missing on TMDB-only pages).
  private var heroCastNames: [String] {
    let listed = mediaItem.castMembers
    guard listed.isEmpty, !externalMetadata.cast.isEmpty else { return listed }
    return CastRanking.rail(names: [], metadata: externalMetadata, isEpisodic: isSeries)
      .prefix(Self.creditNameLimit)
      .map(\.name)
  }

  /// kino.pub's director line, else TMDB's directors (Directing without its assistants).
  private var heroDirectorNames: [String] {
    let listed = mediaItem.directorNames
    guard listed.isEmpty else { return listed }
    var seen = Set<String>()
    return externalMetadata.crew
      .filter(TitleMetadata.isDirector)
      .map(\.name)
      .filter { seen.insert($0).inserted }
  }

  /// One catalog-driven row. Order/chrome from `MediaActionCatalog`; this view wires
  /// behaviour. Dark over the hero artwork so glass samples against it the same way in
  /// light and dark. tvOS keeps them dark everywhere; iPhone / Mac follow the appearance
  /// with no picture behind.
  private var actions: some View {
    MediaActionRow(alignment: columnAlignment) {
      ForEach(actionAppearances) { appearance in
        actionControl(for: appearance)
          .accessibilityIdentifier("piratic.hero.\(appearance.id.rawValue)")
#if os(tvOS)
          // Where the button-row guide finds the entry control's focus item.
          .background {
            if appearance.id == (actionContext.promoteFollow ? .follow : .play) {
              HeroEntryMarker()
            }
          }
          // The row does not animate on tvOS at all — not as the page opens or closes,
          // not when the details call adds a button. Scaling glass in from 85 % was the
          // flicker and blur on every visit (Sasha, 2026-11-05).
          .transition(.identity)
#else
          .transition(.asymmetric(
            insertion: .scale(scale: 0.85).combined(with: .opacity),
            removal: .scale(scale: 0.85).combined(with: .opacity)
          ))
#endif
      }
    }
#if os(tvOS)
    // Always dark, the way the Apple TV app keeps them: light circles on the light
    // details were the brightest thing on screen (Sasha, 2026-10-25).
    .environment(\.colorScheme, .dark)
#else
    .environment(\.colorScheme, heroChromeColorScheme)
#endif
#if os(tvOS)
    // Own focus section so Down from the plot section enters here at `defaultFocus`
    // Play — never `.disabled` on siblings to steer the remote (that killed Menus).
    .focusSection()
    // Seeds the first focus only. Up from a card under the row is the full-width
    // guide on the hero (`HeroButtonRowGuide`), which redirects to this same control
    // (Sasha, 2026-10-11) — a `defaultFocus` priority does not run again on re-entry.
    .defaultFocus($focus, actionEntryTarget, priority: .userInitiated)
#endif
    // Animate only membership changes (Mark Watched appearing/disappearing) — not
    // glyph swaps inside a stable id, which used to look like the gaps grew.
#if !os(tvOS)
    .animation(detailChangeAnimation(.easeOut(duration: 0.25)), value: actionAppearances.map(\.id))
#endif
    .onChange(of: isWatched) { _, _ in
      loadingActions.remove(.markWatched)
    }
    .onChange(of: isInWatchlist) { _, _ in
      loadingActions.remove(.follow)
    }
#if os(iOS) || os(visionOS)
    .onChange(of: mediaItem.trailerURL) { _, url in
      guard awaitsTrailer, url != nil else { return }
      awaitsTrailer = false
      navigationState.push(Route.trailerPlayer(mediaItem, token: UUID()))
    }
#endif
    .task {
      // Folder names live in BookmarkFoldersStore; cold installs have nothing until
      // Library/Bookmarks adopt. Ask once so the menu is not an empty "New Folder".
      await ensureBookmarkFoldersLoaded?()
    }
  }

  /// The grid's season, when it has one, else the number already on the button
  /// (the title's, which is the chip's).
  private func relabel(_ playback: PlaybackButtonContent) -> PlaybackButtonContent {
    guard let season = mediaItem.primaryEpisode?.season,
          let label = seasonLabels[season.id] else { return playback }
    return playback.replacingSeason(label)
  }

  private var actionContext: MediaActionContext {
#if os(tvOS)
    let showsMore = true
#else
    let showsMore = false
#endif
    let choices = mediaItem.playChoices
    // One version left of several: it is Play itself, in its own state — not a pill of one.
    let playback = relabel(choices.count == 1 ? choices[0].playbackButtonContent : mediaItem.playbackButtonContent)
    let promote = Self.promotesFollow(mediaItem: mediaItem,
                                      awaitedEpisodeAirDate: awaitedEpisodeAirDate,
                                      canFollow: onToggleWatchlist != nil)
    // Multi-version films use one Play + sheet; concerts / parts keep version pills.
    let versionPills = offersVersionPills
      ? choices.map {
        MediaActionVersion(name: $0.name, playback: $0.playbackButtonContent,
                           isMain: mediaItem.isMainVersion($0))
      }
      : []
    return MediaActionContext(
      playback: playback,
      kind: mediaItem.presentation.kind,
      isSeries: isSeries,
      isBookmarked: isBookmarked,
      isFollowing: isInWatchlist,
      showsMarkWatched: showsWatchedButton && !promote,
      // The listing already says whether there is one: no waiting for the details call
      // to show the button (Sasha, 2026-11-16).
      showsTrailer: showsTrailer,
      showsFollow: isSeries && onToggleWatchlist != nil && !promote,
      download: downloadPhase,
      showsShuffle: showsShuffleButton && !promote,
      showsMore: showsMore,
      promoteFollow: promote,
      versions: versionPills,
      choosesVersion: presentsVersionPicker,
      loading: whereToWatchWaits ? loadingActions.union([.play]) : loadingActions,
      seasonCount: mediaItem.seasons?.count,
      whereToWatchTitle: isExternalTitle ? "MediaItem_WhereToWatch".localized : nil,
      showsBookmark: isExternalTitle && onBookmarkTap != nil,
      // Not out yet: nothing to watch, so Bookmarks is the big button (Sasha, 2026-12-06).
      // TMDB's page is in «…» › «Перейти в» on every page, not in the row.
      bookmarkLeads: isExternalTitle && isUnreleasedTitle && onBookmarkTap != nil
    )
  }

  /// iPhone: as soon as the listing names a trailer (its stream comes with the details;
  /// a press waits for it, `trailerControl`). Elsewhere once it can play.
  private var showsTrailer: Bool {
    if isExternalTitle { return externalTrailer != nil }
#if os(iOS) || os(visionOS)
    return mediaItem.trailerURL != nil || mediaItem.trailer != nil
#else
    return mediaItem.trailerURL != nil
#endif
  }

  /// Concerts and multi-part titles still get a play pill per choice. A film that
  /// ships as `subtype: multi` opens one Play and the version sheet instead.
  private var offersVersionPills: Bool {
    !mediaItem.isMultiVersion && mediaItem.playChoices.count > 1
  }

  private var presentsVersionPicker: Bool {
    mediaItem.isMultiVersion && mediaItem.playbackVariants.count > 1
  }

  /// Whether labelled Follow leads the row. Shared with the page, whose `defaultFocus`
  /// has to name the same control the hero claims.
  static func promotesFollow(mediaItem: MediaItem,
                             awaitedEpisodeAirDate: Date?,
                             canFollow: Bool) -> Bool {
    canFollow && MediaActionCatalog.shouldPromoteFollow(
      isSeries: mediaItem.isSeries,
      playback: mediaItem.playbackButtonContent,
      seriesFinished: mediaItem.finished,
      awaitedEpisodeAirDate: awaitedEpisodeAirDate
    )
  }

  /// Random episode — only long series that are not already on the watchlist.
  /// Interim rule: more than five seasons and not subscribed. Icon sits before More.
  private var showsShuffleButton: Bool {
    guard isSeries, !isInWatchlist, let seasons = mediaItem.seasons else { return false }
    return seasons.count > 5
  }

  private var actionAppearances: [MediaActionAppearance] {
#if os(macOS)
    // The bell is in the window toolbar on a Mac, as in the iPhone's navigation bar, and
    // Bookmarks here in the row on both (Sasha, 2026-11-23); Mark as Watched is in «…»
    // (`MediaItemView`). Labelled Follow, when it leads the row, stays.
    MediaActionCatalog.row(for: actionContext).filter { appearance in
      switch appearance.id {
      case .markWatched: false
      case .follow: appearance.chrome != .circle
      default: true
      }
    }
    .map(Self.trailerSaysItsWord)
#elseif os(iOS) || os(visionOS)
    let row = MediaActionCatalog.row(for: actionContext)
    // iPad: the Mac's row — Mark as Watched is in «…» (Sasha, 2026-11-16).
    // A phone on its side gets this row too, Download aside: it is in the bar.
    guard phoneHeroGrows else {
      return row
        .filter { $0.id != .markWatched && !(downloadInBar && $0.id == .download) }
        .map(Self.trailerSaysItsWord)
    }
    // iPhone: what plays, and Bookmarks, as on the Home banner (Sasha, 2026-11-10,
    // 2026-11-16). The bell is in the navigation bar, top right; Download and Mark as
    // Watched in «…»; Shuffle and starting over in Play's long press. Trailer says its
    // word alone, as Apple's does.
    return row
      .filter { appearance in
        switch appearance.id {
        case .markWatched, .download, .shuffle, .more: false
        // The bell is in the bar, top right; Bookmarks stay here, as on the Home banner.
        case .follow: appearance.chrome != .circle
        default: true
        }
      }
      .map { Self.trailerSaysItsWord(MediaActionCatalog.compactPlay($0)) }
#else
    MediaActionCatalog.row(for: actionContext)
#endif
  }

#if !os(tvOS)
  /// Trailer says its word alone, as Apple's does — on the iPhone since 2026-11-16, on
  /// the iPad and the Mac too since 2026-11-23 (Sasha: the Mac's had a play glyph).
  private static func trailerSaysItsWord(_ appearance: MediaActionAppearance) -> MediaActionAppearance {
    guard appearance.id == .trailer, appearance.title != nil else { return appearance }
    var labelled = appearance
    labelled.systemImage = ""
    return labelled
  }
#endif

#if os(iOS) || os(visionOS)
  /// Play's long press: start over, and a random unwatched episode (Sasha, 2026-11-10).
  /// Starting over is offered where Play shows a resume bar — the same answer as the bar.
  @ViewBuilder
  private func playMenu(for target: any PlayableItem, appearance: MediaActionAppearance) -> some View {
    if appearance.progress != nil {
      Button {
        let token = UUID()
        PlaybackSession.shared.startFromBeginning(token: token)
        navigationState.push(.player(target, token: token))
      } label: {
        Label("MediaAction_PlayFromBeginning", systemImage: "backward.end")
      }
    }
    if isSeries, randomUnwatchedEpisode != nil {
      Button {
        guard let episode = randomUnwatchedEpisode else { return }
        navigationState.push(.player(episode, token: UUID()))
      } label: {
        Label("MediaAction_RandomEpisode", systemImage: "shuffle")
      }
    }
  }
#endif

  @ViewBuilder
  private func actionControl(for appearance: MediaActionAppearance) -> some View {
    switch appearance.id {
    case .play, .playAlternate, .playThird:
      playControl(appearance)
    case .moreVersions:
      moreVersionsControl(appearance)
    case .trailer:
      trailerControl(appearance)
    case .bookmark:
      bookmarkControl(appearance)
    case .follow:
      followControl(appearance)
    case .markWatched:
      markWatchedControl(appearance)
    case .more:
      moreControl(appearance)
    case .download:
      downloadControl(appearance)
    case .shuffle:
      shuffleControl(appearance)
    }
  }

  @ViewBuilder
  private func downloadControl(_ appearance: MediaActionAppearance) -> some View {
    Button {
      switch downloadPhase {
      case .downloading:
        onPauseDownload?()
      case .preparing:
        break  // already on its way: a second press must not start it twice
      default:
        onDownload?()
      }
    } label: {
      HeroDownloadLabel(appearance: appearance, mediaItem: mediaItem)
    }
    .mediaActionStyle(appearance)
    .focused($focus, equals: .download)
    .contextMenu { DeferredMenuContent {
      if isSeries, let (season, _) = mediaItem.primaryEpisode {
        Button {
          onDownloadSeason?(season)
        } label: {
          Label("Season", systemImage: "arrow.down.to.line")
        }
        Button {
          onDownloadUnwatchedInSeason?(season)
        } label: {
          Label("Unwatched in Season", systemImage: "arrow.down.to.line")
        }
        Button {
          onDownloadAllEpisodes?()
        } label: {
          Label("All Episodes", systemImage: "arrow.down.to.line")
        }
#if !os(tvOS)
        Divider()
        Toggle(isOn: AutoDownloads.shared.binding(for: mediaItem.id)) {
          Label("Download New Episodes", systemImage: "arrow.down.circle.dotted")
        }
#endif
      }
    }}
  }

  /// Random unwatched episode — circle before More; same player entry as Play.
  @ViewBuilder
  private func shuffleControl(_ appearance: MediaActionAppearance) -> some View {
    if let target = randomUnwatchedEpisode {
      PlayerLink(route: linkProvider.player(for: target), item: target, mode: .media,
                 launchIndicator: .button) {
        MediaActionLabel(appearance)
          .frame(minWidth: playMinWidth(appearance))
      }
      .mediaActionStyle(appearance)
      .focused($focus, equals: .shuffle)
      .accessibilityLabel(Text(appearance.accessibilityLabel))
    } else {
      MediaActionButton(appearance) {}
    }
  }

  private var randomUnwatchedEpisode: Episode? {
    guard let seasons = mediaItem.seasons else { return nil }
    var pool: [Episode] = []
    for season in seasons {
      for episode in season.episodes where !episode.isWatched {
        pool.append(episode.stamped(season: season.number, mediaId: season.mediaId,
                                    seriesTitle: mediaItem.displayTitle))
      }
    }
    return pool.randomElement()
  }

  /// Play, or one version's pill — same control, different target. A multi-version
  /// film's single Play opens «Choose a Version» instead of jumping straight in.
  @ViewBuilder
  private func playControl(_ appearance: MediaActionAppearance) -> some View {
    if isExternalTitle, appearance.id == .play {
      whereToWatchControl(appearance)
    } else if presentsVersionPicker, appearance.id == .play {
      Button {
        showsVersionPicker = true
      } label: {
        MediaActionLabel(appearance)
          .frame(minWidth: playMinWidth(appearance))
      }
      .mediaActionStyle(appearance)
      .focused($focus, equals: .play)
      .accessibilityLabel(Text(appearance.accessibilityLabel))
      .accessibilityHint(Text("Choose a Version"))
      .task(id: mediaItem.playbackVariants.map(\.id)) {
        for variant in mediaItem.playbackVariants.prefix(3) {
          await PlaybackPreflight.shared.warm(variant)
        }
      }
    } else {
      let target = playTarget(for: appearance.id)
      PlayerLink(route: linkProvider.player(for: target), item: target, mode: .media,
                 launchIndicator: .button) {
        MediaActionLabel(appearance)
          .frame(minWidth: playMinWidth(appearance))
      }
      .mediaActionStyle(appearance)
#if os(iOS) || os(visionOS)
      .contextMenu { DeferredMenuContent { playMenu(for: target, appearance: appearance) }}
#endif
      .focused($focus, equals: Self.focusTarget(forPlay: appearance.id))
      .accessibilityLabel(Text(appearance.accessibilityLabel))
      .accessibilityHint(Text("Starts playback"))
      .task(id: target.id) {
        await PlaybackPreflight.shared.warm(target)
      }
    }
  }

  /// Play on a title kino.pub does not have. Out: «Где смотреть» — the services that have it,
  /// in a sheet of their own like «Choose a Version» (Sasha, 2026-11-30: a scroll to the
  /// section jumped as the sections above it came in); Apple TV keeps the system's list, each
  /// opening its app. Not out yet: «Добавить в закладки», the title's Bookmarks press
  /// (Sasha, 2026-12-06).
  /// One control in both states: when TMDB's answer turns «Где смотреть» into Bookmarks
  /// (a title the list could not date), the button keeps its identity, so focus on
  /// Apple TV stays on it instead of jumping (Sasha, 2026-12-04).
  private func whereToWatchControl(_ appearance: MediaActionAppearance) -> some View {
    Button {
      if isUnreleasedTitle, let onBookmarkTap {
        onBookmarkTap()
      } else {
#if os(tvOS)
        showsWhereToWatch = true
#else
        whereToWatchRequest = true
#endif
      }
    } label: {
      MediaActionLabel(appearance)
        .frame(minWidth: playMinWidth(appearance))
    }
    .mediaActionStyle(appearance)
    .focused($focus, equals: .play)
    .accessibilityLabel(Text(appearance.accessibilityLabel))
#if os(tvOS)
    .modifier(WhereToWatchDialog(isPresented: $showsWhereToWatch, offers: watchOffers,
                                 kinoPubCatalogID: kinoPubCatalogID, kinoPubConnected: kinoPubConnected,
                                 openKinoPub: openKinoPub))
#else
    // The shared info sheet: the window's appearance, the glass xmark (Sasha, 2026-12-04),
    // with the countries' switch in its bar (2026-12-07).
    .modifier(WhereToWatchPopup(request: $whereToWatchRequest, title: mediaItem.displayTitle,
                                offers: watchOffers, offersCountry: watchCountry,
                                country: requestedWatchCountry, loading: watchOffersLoading,
                                kinoPubCatalogID: kinoPubCatalogID, kinoPubConnected: kinoPubConnected,
                                openKinoPub: openKinoPub, willOpen: openWhereToWatch,
                                selectCountry: selectWatchCountry))
#endif
  }

  /// «Где смотреть» pressed before the IP address's country is known: a spinner in the button.
  private var whereToWatchWaits: Bool {
#if os(tvOS)
    false
#else
    WhereToWatchPopup.waits(whereToWatchRequest)
#endif
  }

  /// Apple TV has no browser: a service opens only through its own app there.
  static func link(for offer: WatchOffer) -> URL? {
#if os(tvOS)
    offer.tvos
#else
    offer.url ?? offer.tvos
#endif
  }

  static func whereToWatchMessage(offers: [WatchOffer]?, openable: [WatchOffer], country: String,
                                  hasKinoPub: Bool = false) -> String {
    let place = WhereToWatchPreferences.countryName(country)
    guard let offers else { return "MediaItem_WhereToWatchLooking".localized }
    guard !offers.isEmpty || hasKinoPub else { return String(format: "MediaItem_WhereToWatchNone".localized, place) }
    let ids = Set(openable.map(\.id))
    let appless = offers.filter { !ids.contains($0.id) }.map(\.provider.name)
    guard !appless.isEmpty else { return place }
    return place + "\n" + String(format: "MediaItem_WhereToWatchNoApp".localized,
                                  appless.joined(separator: ", "))
  }

  /// The phone's Play is never the smaller button beside Trailer: «Play» alone read
  /// as a stub (Sasha, 2026-11-16, his 110 pt).
  private func playMinWidth(_ appearance: MediaActionAppearance) -> CGFloat? {
    centersColumn && appearance.id == .play ? Self.phonePlayMinWidth : nil
  }

  static let phonePlayMinWidth: CGFloat = 110

  @ViewBuilder
  private func trailerControl(_ appearance: MediaActionAppearance) -> some View {
    if isExternalTitle, let externalTrailer {
      // TMDB's trailer, where the rail's card opens it: YouTube's app on Apple TV, the web
      // link elsewhere (the YouTube app takes it when installed).
      Button {
        Self.open(externalTrailer, with: openURL)
      } label: {
        MediaActionLabel(appearance)
      }
      .mediaActionStyle(appearance)
      .focused($focus, equals: .trailer)
    } else {
      kinopubTrailerControl(appearance)
    }
  }

  private static func open(_ video: TrailerRef, with openURL: OpenURLAction) {
#if os(tvOS)
    if let url = video.appURL { openURL(url) }
#else
    if let url = video.webURL { openURL(url) }
#endif
  }

  @ViewBuilder
  private func kinopubTrailerControl(_ appearance: MediaActionAppearance) -> some View {
#if os(iOS) || os(visionOS)
    if mediaItem.trailerURL == nil {
      // Shown from the listing, which names the trailer but not its stream (that comes
      // with the details call): a press waits for it, then plays (Sasha, 2026-11-16).
      let waiting = Self.loading(appearance, awaitsTrailer)
      Button {
        awaitsTrailer = true
      } label: {
        MediaActionLabel(waiting)
      }
      .mediaActionStyle(waiting)
      .focused($focus, equals: .trailer)
    } else {
      trailerLink(appearance)
    }
#else
    trailerLink(appearance)
#endif
  }

  private static func loading(_ appearance: MediaActionAppearance, _ isLoading: Bool) -> MediaActionAppearance {
    var copy = appearance
    copy.isLoading = isLoading
    return copy
  }

  private func trailerLink(_ appearance: MediaActionAppearance) -> some View {
    PlayerLink(route: linkProvider.trailerPlayer(for: mediaItem), item: mediaItem, mode: .trailer) {
      MediaActionLabel(appearance)
    }
    .mediaActionStyle(appearance)
    .focused($focus, equals: .trailer)
  }

  /// Bookmarks, as Safari's: a press adds or removes at once (`onBookmarkTap`), the
  /// folders are the long press (and «…»), and a pick closes the menu — left open it hid
  /// what happened (Sasha, 2026-11-30; every platform 2026-12-06). On tvOS the long-press
  /// menu stays open while toggling; do **not** `.id` the menu on membership or focus
  /// jumps back to Play after one checkmark.
  @ViewBuilder
  private func bookmarkControl(_ appearance: MediaActionAppearance) -> some View {
    if isExternalTitle, let onBookmarkTap {
      // The device's own «Закладки» is one list: a press, no folders to pick.
      Button(action: onBookmarkTap) {
        MediaActionLabel(appearance)
      }
#if os(macOS)
      .help("Bookmarks")
#endif
      .mediaActionStyle(appearance)
      .focused($focus, equals: .bookmark)
      .accessibilityLabel(Text(appearance.accessibilityLabel))
    } else if let onBookmarkTap {
      // The same circle as the Home banner's (`MediaBookmarkControl`): a Mac `Button`
      // with the folders on a right-click (and in «…» › «Add Bookmark to…»), a `Menu`
      // with a primary action elsewhere.
      MediaBookmarkControl(appearance, action: onBookmarkTap) {
        bookmarkMenuContent
      }
#if os(macOS)
      .help("Bookmarks")
#endif
      .focused($focus, equals: .bookmark)
      .modifier(newFolderAlert)
    } else {
      bookmarkFolderMenu(appearance)
    }
  }

  private var newFolderAlert: NewFolderAlert {
    NewFolderAlert(isPresented: $showNewFolderAlert, name: $newFolderName,
                   onCreate: { onCreateFolder?($0) })
  }

  @ViewBuilder
  private var bookmarkMenuContent: some View {
    DeferredMenuContent {
      Section {
        if folders.isEmpty {
          Text("No bookmark folders yet")
            .foregroundStyle(.secondary)
        } else {
          ForEach(folders, id: \.id) { folder in
            Toggle(isOn: Binding(
              get: { folderIDsContainingItem.contains(folder.id) },
              set: { _ in onFolderToggle(folder) }
            )) {
              Text(folder.title)
            }
          }
        }
      } header: {
        Text("Bookmarks")
      }

      if onCreateFolder != nil {
        Button {
          newFolderName = ""
          showNewFolderAlert = true
        } label: {
          Label("New Folder", systemImage: "plus.circle")
        }
      }
    }
  }

  private func bookmarkFolderMenu(_ appearance: MediaActionAppearance) -> some View {
    Menu {
      bookmarkMenuContent
    } label: {
      MediaActionLabel(appearance)
    }
#if os(macOS)
    .menuIndicator(.hidden)
    .help("Bookmarks")
#elseif os(tvOS)
    .menuActionDismissBehavior(.disabled)
#endif
    .mediaActionStyle(appearance)
    .focused($focus, equals: .bookmark)
    .accessibilityLabel(Text(appearance.accessibilityLabel))
    .modifier(newFolderAlert)
  }

  @ViewBuilder
  private func followControl(_ appearance: MediaActionAppearance) -> some View {
    Button {
      guard MediaItemHeroActionAvailability.isInteractable(isLoading: appearance.isLoading) else { return }
      loadingActions.insert(.follow)
      onToggleWatchlist?()
    } label: {
      MediaActionLabel(appearance)
    }
    .mediaActionStyle(appearance)
    .focused($focus, equals: .watchlist)
  }

  /// Tap marks watched. Long-press (series): episode · season · unwatched in season · all.
  @ViewBuilder
  private func markWatchedControl(_ appearance: MediaActionAppearance) -> some View {
    Button {
      guard MediaItemHeroActionAvailability.isInteractable(isLoading: appearance.isLoading) else { return }
      beginMarkWatched()
      onWatchedToggle()
    } label: {
      MediaActionLabel(appearance)
    }
    .mediaActionStyle(appearance)
    .focused($focus, equals: .watched)
    .accessibilityLabel(Text(appearance.accessibilityLabel))
    .contextMenu { DeferredMenuContent {
      if let (season, episode) = mediaItem.primaryEpisode {
        Button {
          guard MediaItemHeroActionAvailability.isInteractable(isLoading: appearance.isLoading) else { return }
          beginMarkWatched()
          onWatchedToggle()
        } label: {
          Label("\("Mark Episode Watched".localized) · \(EpisodeText(season: season.number, number: episode.number).text(for: .contextMenu))",
                systemImage: "checkmark")
        }
        if onSeasonWatchedToggle != nil {
          Button {
            guard MediaItemHeroActionAvailability.isInteractable(isLoading: appearance.isLoading) else { return }
            beginMarkWatched()
            onSeasonWatchedToggle?(season)
          } label: {
            Label("\("Mark Season Watched".localized) · \(SeasonText(season.number).formatted(MediaSurface.contextMenu.textLength))",
                  systemImage: "checkmark.circle")
          }
        }
        if onMarkUnwatchedInSeason != nil {
          Button {
            guard MediaItemHeroActionAvailability.isInteractable(isLoading: appearance.isLoading) else { return }
            beginMarkWatched()
            onMarkUnwatchedInSeason?(season)
          } label: {
            Label("Mark Unwatched in Season", systemImage: "checkmark.circle")
          }
        }
        if onMarkAllEpisodesWatched != nil {
          Button {
            guard MediaItemHeroActionAvailability.isInteractable(isLoading: appearance.isLoading) else { return }
            beginMarkWatched()
            onMarkAllEpisodesWatched?()
          } label: {
            Label("Mark All Episodes Watched", systemImage: "checkmark.circle.fill")
          }
        }
      }
    }}
  }

#if !os(tvOS)
  /// «Открыть в» (what Play would play, in another installed player) and «Перейти в»
  /// (the title's pages elsewhere), as in an episode's menu (Sasha, 2026-11-29).
  @ViewBuilder
  private var externalMenus: some View {
    let players = ExternalPlayer.installed
    let links = TitleLinks.links(metadata: externalMetadata, isSeries: isSeries, imdbID: mediaItem.imdb,
                                 kinopubID: mediaItem.id)
    if !players.isEmpty || !links.isEmpty {
      Divider()
    }
    if !players.isEmpty {
      let target = playTarget
      Menu {
        ForEach(players) { player in
          Button(player.name) {
            Task { @MainActor in
              var files = target.files
              if !files.hasPlayableURLs {
                // The page comes without links (`nolinks=1`).
                files = await MediaLinksResolver.shared.links(
                  forMediaId: target.id, using: AppContext.shared.contentService)?.files ?? []
              }
              player.open(files)
            }
          }
        }
      } label: {
        Label("Open In", systemImage: "arrow.up.forward.app")
      }
    }
    if !links.isEmpty {
      Menu {
        ForEach(links) { link in
          Button(link.name) { openURL(link.url) }
        }
      } label: {
        Label("Go To", systemImage: "arrow.up.forward")
      }
    }
  }
#endif

  private func beginMarkWatched() {
    loadingActions.insert(.markWatched)
  }

  @ViewBuilder
  private func moreControl(_ appearance: MediaActionAppearance) -> some View {
    Menu { DeferredMenuContent {
      MediaItemOverflowMenu(isSeries: isSeries,
                            isWatched: isWatched,
                            isBookmarked: isBookmarked,
                            onWatchedToggle: onWatchedToggle,
                            onClearFromContinueWatching: onClearFromContinueWatching,
                            onBrowseWatchlist: onBrowseWatchlist)
      if onBookmarkTap != nil, !isExternalTitle {
        // The folders the Bookmarks circle no longer opens on a press (Safari's «Add
        // Bookmark to…»).
        Menu {
          bookmarkMenuContent
        } label: {
          Label("Add Bookmark to…", systemImage: "folder.badge.plus")
        }
      }
      if downloadPhase == .downloaded, let onDeleteDownload {
        Divider()
        Button(role: .destructive, action: onDeleteDownload) {
          Label("Delete Download", systemImage: "trash")
        }
        .systemDestructiveTint()
      }
#if !os(tvOS)
      externalMenus
#endif
      if let imageAdmin {
        Divider()
        TitleImageAdminMenuItems(actions: imageAdmin)
      }
    }} label: {
      MediaActionLabel(appearance)
    }
    .mediaActionStyle(appearance)
    .focused($focus, equals: .more)
    .accessibilityLabel(Text(appearance.accessibilityLabel))
  }

  private static func focusTarget(forPlay id: MediaActionID) -> MediaItemFocusTarget {
    switch id {
    case .playAlternate: .playAlternate
    case .playThird: .playThird
    default: .play
    }
  }

  /// «+ ещё N» — the versions without a pill are in the rail right under the hero.
  private func moreVersionsControl(_ appearance: MediaActionAppearance) -> some View {
    MediaActionButton(appearance) {
      onShowMoreVersions?()
    }
    .focused($focus, equals: .moreVersions)
  }

  /// What a play pill opens. A title shown as version pills: that version, by position
  /// in `playChoices` (the catalog's `versions` are the same list). One choice left: that
  /// one. Everything else: `playTarget`.
  private func playTarget(for id: MediaActionID) -> any PlayableItem {
    choice(for: id) ?? playTarget
  }

  /// The version a play control stands for, when the title is in several.
  private func choice(for id: MediaActionID) -> PlaybackVariant? {
    let choices = mediaItem.playChoices
    guard !choices.isEmpty else { return nil }
    let index = switch id {
    case .playAlternate: 1
    case .playThird: 2
    default: 0
    }
    return choices[min(index, choices.count - 1)]
  }

  private static func actionID(forPlay target: MediaItemFocusTarget) -> MediaActionID? {
    switch target {
    case .play: .play
    case .playAlternate: .playAlternate
    case .playThird: .playThird
    default: nil
    }
  }

  /// The version whose runtime the metadata row shows: the play control in focus, else the
  /// last one that was, else the first not yet watched (Sasha, 2026-10-25). Nil for a title
  /// in one version — its own runtime stands.
  private var runtimeVersion: PlaybackVariant? {
    let choices = mediaItem.playChoices
    guard !choices.isEmpty else { return nil }
    if let target = focus, let id = Self.actionID(forPlay: target), let focused = choice(for: id) {
      return focused
    }
    if let last = lastFocusedVersionID, let remembered = choices.first(where: { $0.id == last }) {
      return remembered
    }
    return choices.first { !$0.isWatched } ?? choices.first
  }

  /// For a series, play the first episode that still has something left; the rail
  /// below is there for picking any other one.
  private var playTarget: any PlayableItem {
    guard let (season, episode) = mediaItem.primaryEpisode else { return mediaItem }
    return episode.stamped(season: season.number, mediaId: season.mediaId,
                           seriesTitle: mediaItem.displayTitle)
  }

  // MARK: - Metrics

  /// Seconds of artwork before the trailer takes over.????? it must start no sooner than this interval after open - but only if the player is ready and asset can play while in hero focus
  static let trailerLeadIn: Double = 3
  /// Non-tvOS only: fade as soon as the hero has scrolled up at all. The old
  /// half-height threshold left the trailer running under the first section below.
  nonisolated static let onScreenSlop: CGFloat = 150

  /// Leads named in the hero, before the list turns into a paragraph.
  static let creditNameLimit = 3
  /// Directors / creators named in the hero; the Credits card names them all.
  static let authorNameLimit = 2

  /// Phone ViewThatFits ceiling when useful-genre count is unknown; the strip itself
  /// names every useful genre when they fit (Sasha, 2026-11-25).
  static let genreLimit = 12

  /// The people's column, as a share of the synopsis measure beside it.
  static let creditsColumnRatio: CGFloat = 0.42
  /// The column's share of the room beside the margins (and the poster) when the window
  /// is too narrow for both measures at full width.
  static let creditsColumnShare: CGFloat = 0.34
  static let creditsColumnMaxWidth: CGFloat = 360
  /// The most of the room the people's column takes in a narrower window.
  static let creditsColumnRoomShare: CGFloat = 0.4
  /// Extra room between the lines of one role: «В ролях» with five names was tight
  /// (Sasha, 2026-11-09).
#if os(tvOS)
  static let creditLeading: CGFloat = 2
#else
  static let creditLeading: CGFloat = 1
#endif
  static let viewsSymbol = "eyes"
  /// «1ч 15 мин», not «1ч 15м»: the facts line has the room (Sasha, 2026-11-09).
  static let runtimeLength: TextLength = .medium

  /// Glyph before the sound's languages in the playback line.
  static let voicingSymbol = "waveform"
  static let glyphSpacing: CGFloat = 6

  /// Everything under the title is one size — real body text, not a caption — and it
  /// is the same size the ratings captions and the information table use further down
  /// the page. See `TypeScale.detailBody`, which is where that decision lives.
  static let secondaryFont: Font = TypeScale.detailBody

  private var heroMetadataFont: Font {
#if os(iOS) || os(visionOS)
    if UIDevice.current.userInterfaceIdiom == .pad { return TypeScale.tabletHeroSynopsis }
#endif
    return Self.secondaryFont
  }
  private var heroCaptionFont: Font {
    centersColumn && tabletHeroLineLimit == nil ? Self.phoneMetaFont : heroMetadataFont
  }

  /// The phone's lines around the title and Play: the Home banner's size, so the same
  /// facts read the same on both (Sasha, 2026-11-16).
  static let phoneMetaFont: Font = TypeScale.heroSecondary

  /// Not `text`, not `subtitle`: the row Apple puts under the title looks like primary
  /// text with the artwork faintly coming through it.
  static let metaStyle = Color.Piratic.text.opacity(0.85)

#if os(tvOS)
  // Unused for layout — the slideshow slide sizes the hero. Kept so shared metrics
  // below stay in one `#if` block.
  static let heroHeight: CGFloat = 1280
  static let horizontalInset = MediaItemLayout.horizontalInset
  static let bottomInset: CGFloat = 80
  static let contentSpacing: CGFloat = 12
  static let leadingWidth: CGFloat = .infinity
  static let logoMaxWidth: CGFloat = 680
  static let logoMaxHeight: CGFloat = 170
  static let titleFont: Font = TypeScale.heroTitle
  static let metaSpacing: CGFloat = 20
  static let actionsGap: CGFloat = 20
  static let actionsRowGap: CGFloat = 16
  static let creditLineSpacing: CGFloat = 10
  static let columnGutter: CGFloat = 48
  static let trailingPosterWidth: CGFloat = 500
  static let trailingPosterCornerRadius: CGFloat = 14
#elseif os(macOS)
  /// Preview / fallback only — live layout uses `.aspectRatio(16/9)`.
  static let heroHeight: CGFloat = 420
  static let horizontalInset = MediaItemLayout.horizontalInset
  static let bottomInset: CGFloat = 28
  static let contentSpacing: CGFloat = 8
  static let leadingWidth: CGFloat = 400
  static let logoMaxWidth: CGFloat = 440
  static let logoMaxHeight: CGFloat = 120
  static let titleFont: Font = TypeScale.heroTitle
  static let metaSpacing: CGFloat = 12
  static let actionsGap: CGFloat = 12
  static let actionsRowGap: CGFloat = 10
  static let creditLineSpacing: CGFloat = 5
  static let columnGutter: CGFloat = 28
  static let trailingPosterCornerRadius: CGFloat = 14
#else
  /// Preview / fallback only — live layout uses `.aspectRatio(16/9)`.
  static let heroHeight: CGFloat = 380
  static let horizontalInset = MediaItemLayout.horizontalInset
  static let bottomInset: CGFloat = 20
  static let contentSpacing: CGFloat = 8
  static let leadingWidth: CGFloat = 560
  static let logoMaxWidth: CGFloat = 360
  static let logoMaxHeight: CGFloat = 96
  static let titleFont: Font = TypeScale.heroTitle
  static let metaSpacing: CGFloat = 10
  static let actionsGap: CGFloat = 10
  static let actionsRowGap: CGFloat = 10
  static let creditLineSpacing: CGFloat = 5
  static let columnGutter: CGFloat = 16
  static let trailingPosterCornerRadius: CGFloat = 12
#endif
}

/// Title width: ~80% of the hero, or the full column left of the portrait poster.
/// A short word framed like the drawn badges beside it: «DUB», «MVO», «6+».
struct PlaybackTag: View {
  let text: String

  init(_ text: String) {
    self.text = text
  }

  var body: some View {
    Text(verbatim: text)
      .font(.caption2.weight(.bold))
      .padding(.horizontal, 3)
      .overlay {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
          .strokeBorder(lineWidth: 1)
      }
  }
}

private struct TitleBlockHorizontalBounds: ViewModifier {
  let reservePosterColumn: Bool
  var alignment: Alignment = .leading
  /// The hero band's full width, edge to edge.
  var bandWidth: CGFloat = 0

  /// The title takes at most four fifths of the band.
  static let bandShare: CGFloat = 4.0 / 5.0

  func body(content: Content) -> some View {
    if reservePosterColumn {
      content.frame(maxWidth: .infinity, alignment: alignment)
    } else {
#if !os(tvOS)
      // A cap, not a fixed width: the band runs under the iPad's sidebar and the notch,
      // so four fifths of the container ran past the right page margin and a long title
      // was cut off at the screen edge instead of wrapping (Sasha, 2026-11-29).
      // `frame(maxWidth:)` keeps the room between the page margins the hard limit.
      content.frame(maxWidth: bandWidth > 0 ? (bandWidth * Self.bandShare).rounded() : .infinity,
                    alignment: alignment)
#else
      content.containerRelativeFrame(.horizontal, count: 5, span: 4, spacing: 0, alignment: alignment)
#endif
    }
  }
}

private extension View {

  /// Was a per-glyph drop shadow; removed 2026-08-09 (real cost, `.shadow` forces an
  /// offscreen pass on every focus/wash animation tick this text rides). Legibility now
  /// has to come from contrast — `bottomScrim` / `titleScrim` under the text — rather
  /// than a shadow chasing the letters. Placeholder kept so call sites don't need
  /// touching again once that contrast pass lands; see
  /// `docs/archive/plans/detail-page-choreography.md`.
  func heroTextShadow() -> some View {
    self
  }
}

#if DEBUG
private struct MediaItemHeroPreview: View {
  @FocusState private var focus: MediaItemFocusTarget?
  @StateObject private var trailer = TrailerPreviewModel()
  @State private var navigationState = NavigationState()
  @State private var heroPhase = MediaItemHeroPhase()

  var body: some View {
    MediaItemHeroView(
      mediaItem: MediaItem.mock(),
      focus: $focus,
      trailer: trailer,
      phase: heroPhase,
      linkProvider: AppRoutesLinkProvider(),
      isWatched: false,
      isBookmarked: true,
      folders: [],
      folderIDsContainingItem: [],
      onWatchedToggle: {},
      onFolderToggle: { _ in },
      titleLogoURL: nil,
      externalMetadataLoaded: true
    )
    .environment(navigationState)
//    .aspectRatio(16 / 9, contentMode: .fit)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
//    .background(Color.black)
    // .preferredColorScheme(.dark)
  }
}

#Preview("Hero + capability badges") {
  MediaItemHeroPreview()
}
#endif

/// The hero band: as tall as `aspect` makes it at its width, taller when the content needs
/// more — and the content is offered the band's full height, so its spacer still pushes
/// the synopsis and buttons to the bottom.
#if !os(tvOS)
/// With `TitlePageBackdropPreference` the hero's picture has no bottom edge: over its
/// lower part it fades out into the page's blurred copy of it (`MediaItemBlurredBackdrop`).
/// A mask, not a blur: nothing is blurred live over the still or the trailer. Off, the
/// picture is not masked at all.
struct HeroPictureDissolve: ViewModifier {
  let isOn: Bool

  func body(content: Content) -> some View {
    if isOn {
      content.mask {
        LinearGradient(stops: [
          .init(color: .black, location: 0),
          .init(color: .black, location: Self.fadeStart),
          .init(color: .black.opacity(0.35), location: Self.fadeStart + (1 - Self.fadeStart) * 0.6),
          .init(color: .clear, location: 1)
        ], startPoint: .top, endPoint: .bottom)
      }
    } else {
      content
    }
  }

  /// Where the fade begins, as a share of the hero's height: high enough that the
  /// picture's lower edge (a still's, or a trailer's frame) never reads as a line
  /// behind the words (Sasha, 2026-11-30).
  static let fadeStart: CGFloat = 0.4
}
#endif

#if !os(tvOS)
/// Pulled down past the top, the hero's picture grows from its bottom edge to fill what
/// the pull opens, as the Apple TV app's does (Sasha, 2026-11-30), instead of leaving
/// the page's background in a gap above it. A geometry effect read from the scroll
/// position each frame: nothing re-renders for it.
struct HeroOverscrollStretch: ViewModifier {
  func body(content: Content) -> some View {
    content.visualEffect { effect, proxy in
      let pull = max(0, proxy.frame(in: .scrollView(axis: .vertical)).minY)
      let height = max(proxy.size.height, 1)
      return effect.scaleEffect((height + pull) / height, anchor: .bottom)
    }
  }
}

/// The hero's clip: its own bounds at the sides and bottom, open upward, so the
/// pull-down stretch (`HeroOverscrollStretch`) is not cut at the hero's top.
struct HeroOverscrollClip: Shape {
  func path(in rect: CGRect) -> Path {
    Path(CGRect(x: rect.minX, y: rect.minY - rect.height * 3,
                width: rect.width, height: rect.height * 4))
  }
}
#endif

private struct HeroBandLayout: Layout {
  var aspect: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? subviews.first?.sizeThatFits(.unspecified).width ?? 0
    let natural = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
    return CGSize(width: width, height: max(natural, width / aspect))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for subview in subviews {
      subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
  }

  // The band fills its width and lines up with nothing by its contents. The default
  // merges the subviews' guides, which lays the whole hero out again for every guide the
  // page's stacks ask about.
  func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                         subviews: Subviews, cache: inout ()) -> CGFloat? { nil }

  func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                         subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
}

/// The Apple TV app's weight between its lines: the facts, scores and playback lines a
/// step back from the synopsis, lightening what is behind them rather than covering it —
/// vibrancy over the picture (Sasha, 2026-11-09). Over the plain page, and with Increase
/// Contrast, the solid colour the line already has.
/// What the facts line says, as `heroTextArrival` compares it.
private struct FactsArrivalKey: Equatable {
  var blocks: [String]
  var status: TitleStatus?
  var ageRating: String?
}

extension View {
  /// The hero's words crossfade when `value` changes (`MediaItemHeroView.textArrival`) —
  /// also in the update that brings the details, which the model applies with animations
  /// disabled for everything else (the button row, the page below). The first frame
  /// never animates. tvOS keeps its own timing.
  @ViewBuilder
  func heroTextArrival(value: some Equatable) -> some View {
#if os(tvOS)
    self
#else
    transaction(value: value) { transaction in
      transaction.disablesAnimations = false
      transaction.animation = MediaItemHeroView.textArrival
    }
#endif
  }

  /// The old words go out, then the new come in, whatever is drawn inside — for lines
  /// whose own views snap a change (the synopsis' paragraph turns animation off; the
  /// scores' marks and the status capsule popped under `heroTextArrival`, recorded on
  /// iPhone 17, 2026-12-01). Out before in, as the Apple TV app's banner swaps its
  /// words: overlapped, two scores rows of different widths ran their digits together.
  @ViewBuilder
  func heroTextCrossfade(value: some Hashable, alignment: Alignment = .center) -> some View {
#if os(tvOS)
    self
#else
    ZStack(alignment: alignment) {
      id(value)
        .transition(.asymmetric(
          insertion: .opacity.animation(.smooth(duration: 0.3).delay(0.12)),
          removal: .opacity.animation(.easeOut(duration: 0.12))
        ))
    }
    .heroTextArrival(value: value)
#endif
  }
}

struct HeroVibrantLabel: ViewModifier {
  var isOverArt: Bool
  @Environment(\.colorSchemeContrast) private var contrast

  /// One modifier chain whatever the state: an `if` here gave the label a new identity
  /// when the picture arrived, and in an animated update the old line faded out over
  /// the new one (2026-11-30).
  func body(content: Content) -> some View {
    let vibrant = isOverArt && contrast != .increased
    content
      .opacity(vibrant ? Self.opacity : 1)
      .blendMode(vibrant ? .plusLighter : .normal)
  }

  static let opacity: Double = 0.78
}

#if os(tvOS)
/// «Где смотреть» on Apple TV: the system's action list, each service opening its app;
/// Cancel stays where it was. Apple TV has no browser for the rest.
private struct WhereToWatchDialog: ViewModifier {
  @Binding var isPresented: Bool
  let offers: [WatchOffer]?
  /// kino.pub first, when it has the title: its sign-in, or its page once signed in.
  var kinoPubCatalogID: Int? = nil
  var kinoPubConnected = false
  var openKinoPub: (Int) -> Void = { _ in }
  @Environment(\.openURL) private var openURL

  func body(content: Content) -> some View {
    let country = WhereToWatchPreferences.country
    let openable = (offers ?? []).compactMap { offer in MediaItemHeroView.link(for: offer).map { (offer, $0) } }
    content
      .confirmationDialog(Text("MediaItem_WhereToWatch"), isPresented: $isPresented,
                          titleVisibility: .visible) {
        if let kinoPubCatalogID {
          Button(kinoPubConnected
                 ? "KinoPub".localized
                 : "KinoPub".localized + " · " + "WatchOffer_SignInNeeded".localized.lowercased(with: .current)) {
            openKinoPub(kinoPubCatalogID)
          }
        }
        ForEach(openable, id: \.0.id) { offer, url in
          Button(offer.provider.name) { openURL(url) }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(verbatim: MediaItemHeroView.whereToWatchMessage(
          offers: offers ?? (kinoPubCatalogID != nil ? [] : nil), openable: openable.map(\.0),
          country: country, hasKinoPub: kinoPubCatalogID != nil))
      }
  }
}
#endif


/// The hero's «Новая папка» prompt.
private struct NewFolderAlert: ViewModifier {
  @Binding var isPresented: Bool
  @Binding var name: String
  var onCreate: (String) -> Void

  func body(content: Content) -> some View {
    content.alert("New Folder", isPresented: $isPresented) {
      TextField("Folder name", text: $name)
      Button("Create") {
        onCreate(name)
        name = ""
      }
      Button("Cancel", role: .cancel) { name = "" }
    }
  }
}

/// The title hero's scores on two lines, the second kept from the first frame: the
/// first subview gives a line's height, then the scores in order — each on the first
/// line while it fits, then on the second; what fits on neither goes past the trailing
/// edge, where the caller's clip hides it. When something would be left out, the
/// subview with the highest `ScoreDropPriority` goes instead, until the rest fit.
/// Where a view sits in the hero's band, and the band's size.
struct HeroArtPlace: Equatable {
  var frame: CGRect = .zero
  var canvas: CGSize = .zero
  /// The hero's band, as a coordinate space, for the caption to place itself in.
  static let space = "heroArtCanvas"
}

/// The caption under the logo: light ink with a dark shadow, or dark ink without one over
/// a light picture. Reports where it sits in the hero (`HeroArtPlace`) — after layout,
/// once per change (the band's own space: scrolling the page does not move it).
struct HeroCaptionInk: ViewModifier {
  let onLightArt: Bool
  let lightInk: Color
  let shadowOpacity: Double
  let onPlace: (HeroArtPlace) -> Void

  func body(content: Content) -> some View {
    content
      .foregroundStyle(onLightArt ? Color.black.opacity(SecondaryLabelMetrics.metaOpacity) : lightInk)
      .shadow(color: .black.opacity(onLightArt ? 0 : shadowOpacity), radius: 8, x: 0, y: 2)
      .animation(.easeOut(duration: 0.25), value: onLightArt)
      .onGeometryChange(for: HeroArtPlace.self) { proxy in
        guard let canvas = proxy.bounds(of: .named(HeroArtPlace.space)) else { return HeroArtPlace() }
        return HeroArtPlace(frame: proxy.frame(in: .named(HeroArtPlace.space)).integral,
                            canvas: canvas.size)
      } action: { place in
        onPlace(place)
      }
  }
}

/// The scores lines' clip, for what fits on neither line (`ScoresTwoLines` lays it out
/// 10 000 pt past the trailing edge). Its own box grown by its size on every side, so a
/// hovered mark's name is never cut: «Rotten Tomatoes: зрители» over the first mark ran
/// past the column's leading edge and lost its start (Sasha, 2026-12-06).
private struct ScoresClipShape: Shape {
  func path(in rect: CGRect) -> Path {
    Path(rect.insetBy(dx: -rect.width, dy: -rect.height))
  }
}

private struct ScoresTwoLines: Layout {
  var spacing: CGFloat
  var lineSpacing: CGFloat
  var centers = false
  /// A probe: no height at all when a score would be left out.
  var reportsOverflow = false
  /// Two lines beside the people, one closing the playback line.
  var lineCount = 2

  private struct Plan {
    var lineHeight: CGFloat = 0
    var lines: [[(index: Int, size: CGSize)]] = [[], []]
    var hidden: [Int] = []
    /// The «ВСЕ» while nothing is left out: not shown, and not an overflow.
    var parked: [Int] = []
  }

  /// Without the «ВСЕ» first; only when something is left out does it come, and then
  /// it keeps its place (Sasha, 2026-12-02: «когда действительно не все»).
  private func plan(_ subviews: Subviews, width: CGFloat) -> Plan {
    let indicators = Set(subviews.indices.dropFirst().filter { subviews[$0][ScoreOnSecondLine.self] })
    var plan = dropping(subviews, width: width, skipping: indicators)
    if plan.hidden.isEmpty || indicators.isEmpty {
      plan.parked = Array(indicators)
      return plan
    }
    plan = dropping(subviews, width: width, skipping: [])
    return plan
  }

  private func dropping(_ subviews: Subviews, width: CGFloat, skipping: Set<Int>) -> Plan {
    var dropped: [Int] = []
    var plan = greedy(subviews, width: width, skipping: skipping)
    while !plan.hidden.isEmpty {
      let candidates = subviews.indices.dropFirst().filter {
        !skipping.contains($0) && !dropped.contains($0) && subviews[$0][ScoreDropPriority.self] != nil
      }
      guard let next = candidates.max(by: {
        (subviews[$0][ScoreDropPriority.self] ?? 0, $0) < (subviews[$1][ScoreDropPriority.self] ?? 0, $1)
      }) else { break }
      dropped.append(next)
      plan = greedy(subviews, width: width, skipping: skipping.union(dropped))
    }
    plan.hidden += dropped
    return plan
  }

  private func greedy(_ subviews: Subviews, width: CGFloat, skipping: Set<Int>) -> Plan {
    var plan = Plan()
    guard let strut = subviews.first else { return plan }
    plan.lineHeight = strut.sizeThatFits(.unspecified).height
    var line = 0
    var x: CGFloat = 0
    for index in subviews.indices.dropFirst() where !skipping.contains(index) {
      let size = subviews[index].sizeThatFits(.unspecified)
      // Only what is there from the first frame (IMDb, Kinopoisk, the views): the «ВСЕ»
      // capsule and the later marks are taller, and the lines grew when they came,
      // moving the people above (Sasha, 2026-12-02: «прыгает из-за все»).
      if !subviews[index][ScoreOnSecondLine.self], subviews[index][ScoreDropPriority.self] == nil {
        plan.lineHeight = max(plan.lineHeight, size.height)
      }
      if lineCount > 1, subviews[index][ScoreOnSecondLine.self], line == 0 {
        line = 1
        x = 0
      }
      while line < lineCount {
        let needed = (plan.lines[line].isEmpty ? 0 : spacing) + size.width
        if x + needed <= width || plan.lines[line].isEmpty && line == 0 {
          plan.lines[line].append((index, size))
          x += needed
          break
        }
        line += 1
        x = 0
      }
      if line >= lineCount { plan.hidden.append(index) }
    }
    return plan
  }

  private func lineWidth(_ line: [(index: Int, size: CGSize)]) -> CGFloat {
    line.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(max(line.count - 1, 0))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    let plan = plan(subviews, width: width)
    let widest = plan.lines.map(lineWidth).max() ?? 0
    if reportsOverflow, !plan.hidden.isEmpty { return CGSize(width: proposal.width ?? widest, height: 0) }
    // One line closing the playback line: only as wide as what it shows.
    if lineCount == 1 { return CGSize(width: widest, height: plan.lineHeight) }
    return CGSize(width: proposal.width ?? widest, height: plan.lineHeight * 2 + lineSpacing)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let plan = plan(subviews, width: bounds.width)
    if let strut = subviews.first {
      strut.place(at: bounds.origin, proposal: .unspecified)
    }
    for (number, line) in plan.lines.enumerated() {
      var x = bounds.minX + (centers ? (bounds.width - lineWidth(line)) / 2 : 0)
      let midY = bounds.minY + plan.lineHeight / 2 + CGFloat(number) * (plan.lineHeight + lineSpacing)
      for (index, size) in line {
        subviews[index].place(at: CGPoint(x: x, y: midY), anchor: .leading, proposal: ProposedViewSize(size))
        x += size.width + spacing
      }
    }
    for index in plan.hidden + plan.parked {
      subviews[index].place(at: CGPoint(x: bounds.maxX + 10_000, y: bounds.minY), anchor: .topLeading,
                            proposal: .unspecified)
    }
  }
}

/// The shown scores run at the leading edge, and a hidden probe behind it offered the whole
/// width the run was offered (`playbackScoresRun`). It takes that width itself — it closes
/// the playback line, so nothing comes after it — so its bounds are what the probe is given.
private struct ProbedRun: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let run = subviews.first?.sizeThatFits(proposal) ?? .zero
    guard let width = proposal.width, width.isFinite else { return run }
    return CGSize(width: max(width, 0), height: run.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let run = subviews.first else { return }
    let offered = ProposedViewSize(width: bounds.width, height: nil)
    run.place(at: bounds.origin, proposal: ProposedViewSize(run.sizeThatFits(offered)))
    for probe in subviews.dropFirst() {
      probe.place(at: bounds.origin, proposal: offered)
    }
  }
}

/// Which of the title hero's scores leaves first when they do not all fit
/// (`ScoresTwoLines`); `nil` never leaves.
private struct ScoreDropPriority: LayoutValueKey {
  static let defaultValue: Double? = nil
}

#if !os(tvOS)
/// The hero's «Все» (it was the count, «323K»): drawn as the synopsis' «ЕЩЁ» — semibold, the text colour, its
/// capsule — and lighter under the pointer (Sasha, 2026-12-01).
private struct HeroRatingsBadge: View {
  let total: Int
  let font: Font
  let action: () -> Void
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      // «Все», not the count: the count kept changing as sources came (Sasha, 2026-12-01).
      Text("Scores.all")
        .textCase(.uppercase)
        .font(font.weight(.semibold))
        .foregroundStyle(Color.Piratic.text)
        .lineLimit(1)
        .padding(.horizontal, MediaItemPlotView.moreInsetH)
        .padding(.vertical, MediaItemPlotView.moreInsetV)
        .background {
          Capsule().fill(Color.Piratic.text.opacity(fillOpacity))
        }
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .fixedSize()
#if !os(tvOS)
    .onHover { isHovered = $0 }
#endif
    .animation(.easeOut(duration: 0.15), value: isHovered)
    .help("\("MediaItem_RatingsAndReviews".localized) · \(CompactCountFormat.string(total))")
    .accessibilityLabel(Text(verbatim: "\("MediaItem_RatingsAndReviews".localized), \(total.formatted())"))
  }

  /// `MediaItemPlotView.moreCapsuleFill`, a step up while hovered.
  private var fillOpacity: Double {
    let rest = contrast == .increased ? 0.35 : 0.2
    return isHovered ? rest + 0.15 : rest
  }
}
#endif

/// `ScoresTwoLines`' «ВСЕ»: shown only when a score is left out, never on the first of
/// two lines.
private struct ScoreOnSecondLine: LayoutValueKey {
  static let defaultValue = false
}

/// The hero's download circle, reading its ring from `DownloadsCenter` itself. The page
/// learns of a download only when one starts or ends (the mp4 manager publishes its list,
/// not the progress inside it), so on a Mac the ring stood still at its first value; and
/// republishing the whole page four times a second for it would redraw the hero. This
/// small view is the only thing the progress redraws. A paused download shows the
/// down arrow that continues it, in the ring where it stopped.
private struct HeroDownloadLabel: View {
  let appearance: MediaActionAppearance
  let mediaItem: MediaItem
  @ObservedObject private var center = AppContext.shared.downloadsCenter

  var body: some View {
    MediaActionLabel(live)
  }

  private var live: MediaActionAppearance {
    guard appearance.circularProgress != nil, let activity else { return appearance }
    var live = appearance
    live.circularProgress = activity.progress
    if !activity.isActive {
      live.systemImage = "arrow.down"
      live.accessibilityLabel = String(localized: "Resume Download")
    }
    return live
  }

  private var activity: DownloadActivity? {
    let video: Int?
    let season: Int?
    if let (s, e) = mediaItem.primaryEpisode {
      video = e.number
      season = s.number
    } else {
      video = mediaItem.primaryVideo?.number
      season = nil
    }
    return center.activities.first {
      $0.meta.id == mediaItem.id && $0.meta.metadata.video == video && $0.meta.metadata.season == season
    }
  }
}

/// The logo and the lines under it (the other name, country, the facts) open the title's
/// Info, as the synopsis' «ЕЩЁ» does (Sasha, 2026-12-06). A plain button over the words:
/// nothing changes at rest, they dim while pressed, VoiceOver reads them as one button.
/// Not on tvOS: there the synopsis is the focus stop that opens it, and a logo that took
/// focus would sit between it and Play.
private struct HeroOpensInfo: ViewModifier {
  let action: () -> Void

  func body(content: Content) -> some View {
#if os(tvOS)
    content
#else
    // Always the button, synopsis or not: switching the wrapper when the details land
    // would rebuild the logo slot and replay its reveal. `.plain`: no tint on the words,
    // the system's own dim while pressed.
    Button(action: action) { content.contentShape(Rectangle()) }
      .buttonStyle(.plain)
      .accessibilityHint(Text("Information"))
#endif
  }
}
