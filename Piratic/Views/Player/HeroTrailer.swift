//
//  HeroTrailer.swift
//  Piratic
//
//  Trailers in the heroes, as the Apple TV app's banners play them (Sasha, 2026-12-02):
//  where the stream comes from, the Home banner's trailer, the bar's sound and expand
//  buttons over it, and — on the Mac — the trailer carrying on in the player window on
//  the very same `AVPlayer`, whose green button is real full screen.
//
//  The player itself is `TrailerPreviewModel` (MediaItemHeroView.swift): one `AVPlayer`
//  in the whole app, handed between the title page and the Home banner.
//

import AVFoundation
import AVKit
import Combine
import KinoPubBackend
import Observation
import PiraticMetadata
import PiraticUI
import SwiftUI

/// Which stream a hero plays for a title: TVOE's trailer (plain HLS on its CDN, Russian
/// audio, from the worker by kino.pub id) first, kino.pub's own trailer when TVOE has
/// none. Sasha, 2026-12-02: «тут как раз подошел бы хлс поток твое».
enum HeroTrailerSource {

  /// The worker's best (`/v1/trailers`: TVOE → ivi → START → Kinopoisk HD → Apple TV), else
  /// kino.pub's own trailer (Sasha, 2026-12-10: Apple ≈ kino.pub, both often not Russian).
  static func stream(kinopubID: Int, kinopubTrailer: URL?, metadata: MetadataService) async -> HeroTrailerStream? {
    if kinopubID > 0, let client = metadata.tvoeTrailers,
       let best = await client.heroTrailers(kinopub: kinopubID).first {
      return HeroTrailerStream(best)
    }
    return kinopubTrailer.map { HeroTrailerStream(url: $0) }
  }

  /// Where a muted preview of `url` starts: TVOE's trailers all open on the TVOE logo, so
  /// past it and a couple of seconds more (Sasha, 2026-12-10). Nil = from the top.
  static func introSkip(for url: URL) -> CMTime? {
    switch url.host() {
    case "hls.cdn.tvoe.live": return CMTime(seconds: tvoeIntro, preferredTimescale: 600)
    default: return nil
    }
  }

  /// The preview's first second for `url`: where an earlier preview found the trailer's
  /// own picture past its logo (`TrailerIntroMemory`), when later than `start` and this
  /// is a start, not a resume mid-way.
  @MainActor static func start(for url: URL, from start: CMTime?) -> CMTime? {
    let from = start?.seconds ?? 0
    guard from <= 12, let measured = TrailerIntroMemory.seconds(for: url), measured > from + 0.25 else { return start }
    return CMTime(seconds: measured, preferredTimescale: 600)
  }

  /// TVOE's logo sting (0–5 s on every trailer measured) plus two seconds.
  static let tvoeIntro: Double = 7
  /// ivi's «ПРЕМЬЕРА» card (~3 s) plus one.
  static let iviIntro: Double = 4

  /// A guest's TMDB title: TVOE's trailer through the worker, no account needed.
  static func stream(tmdbKey: String, metadata: MetadataService) async -> HeroTrailerStream? {
    guard let client = metadata.tvoeTrailers else { return nil }
    return await client.heroTrailers(tmdb: tmdbKey).first.map(HeroTrailerStream.init)
  }
}

/// What a hero plays, and whether it has sound: a source says so with its URL (ivi's
/// background cut has no sound track), and a silent one gets no speaker and no full
/// screen (Sasha, 2026-12-10).
struct HeroTrailerStream: Hashable, Sendable {
  let url: URL
  var hasSound = true
  /// Where the preview starts, when the source knows better than `introSkip`.
  var startSeconds: Double?
  /// Its link stops working within hours (ivi's): not kept for the whole launch.
  var expires = false

  init(url: URL, hasSound: Bool = true, startSeconds: Double? = nil, expires: Bool = false) {
    self.url = url
    self.hasSound = hasSound
    self.startSeconds = startSeconds
    self.expires = expires
  }

  var startAt: CMTime? { startSeconds.map { CMTime(seconds: $0, preferredTimescale: 600) } }

  /// The worker's entry: it says the sound, the start and whether the link expires.
  init(_ ref: HeroTrailerRef) {
    self.init(url: ref.url, hasSound: ref.hasSound,
              startSeconds: ref.startSeconds > 1 ? ref.startSeconds : nil, expires: ref.expires != nil)
  }

  /// ivi: its background cut starts on the picture; the full trailer may open on a
  /// «ПРЕМЬЕРА» or studio card (~2–3 s). Its CDN host differs by who asks, so this is
  /// decided here, not by host.
  init(_ ivi: IviTrailerStream) {
    self.init(url: ivi.url, hasSound: ivi.hasSound,
              startSeconds: ivi.hasSound ? HeroTrailerSource.iviIntro : nil,
              expires: true)
  }
}

/// The Home banner's trailer: the settled title's, muted over its picture, after a short
/// lead-in, holding the banner on that title until it ends (`HeroVideoSource`).
///
/// One per Home page; all of them and every title page share the app's one trailer
/// player (`TrailerPreviewModel`'s holder), so only one plays at a time.
@MainActor
@Observable
final class HomeHeroTrailer: HeroVideoSource {

  /// The player the banner, the bar's buttons and the expanded presentation share.
  @ObservationIgnored let model = TrailerPreviewModel()

  private(set) var playing: HeroVideoPlayback?
  private(set) var holdingID: Int?

  /// The stream for a banner title, nil when it has none (set by the page).
  @ObservationIgnored var resolve: @MainActor (Int) async -> HeroTrailerStream? = { _ in nil }
  /// The banner title's name, for the Mac player window.
  @ObservationIgnored var titleFor: @MainActor (Int) -> String = { _ in "" }

  /// What the banner last asked for.
  @ObservationIgnored private var wantedID: Int?
  /// Whose trailer the model holds (or is fetching).
  @ObservationIgnored private var loadedID: Int?
  @ObservationIgnored private var leadIn: Task<Void, Never>?
  @ObservationIgnored private var patienceTimer: Task<Void, Never>?
  @ObservationIgnored private var observations: Set<AnyCancellable> = []
  /// The model was expanded at the last refresh: coming back applies what the banner
  /// asked for meanwhile.
  @ObservationIgnored private var wasExpanded = false

  /// A beat on the picture before the video, as the Apple TV app's banner leaves.
  static let leadInDelay: Swift.Duration = .seconds(2)
  /// A video not ready by then lets the banner turn on.
  static let patience: Swift.Duration = .seconds(8)

  init() {
    model.$player.combineLatest(model.$isReady, model.$isExpanded)
      .sink { [weak self] _ in
        // `@Published` sends before it sets: read the model on the next turn.
        Task { @MainActor in self?.refresh() }
      }
      .store(in: &observations)
  }

  private func refresh() {
    let shown: HeroVideoPlayback? = {
      // Expanded, the trailer is on the full screen alone: the banner shows the still
      // under it, never a second picture of the same video (Sasha, 2026-12-02).
      guard let id = loadedID, let player = model.player, model.isReady else { return nil }
#if os(macOS)
      // The hero's own view is what is full screen, and keeps AVKit's placeholder.
      guard id == wantedID || model.isExpanded else { return nil }
#else
      guard !model.isExpanded, id == wantedID else { return nil }
#endif
      return HeroVideoPlayback(cardID: id, player: player)
    }()
    if playing != shown { playing = shown }
    // A trailer that came in after the patience ran out still keeps the banner on it
    // until it ends, rather than being cut off at the next turn.
    if let shown, holdingID == nil { holdingID = shown.cardID }
    // Back from full screen: what the banner asked for meanwhile applies now.
    if wasExpanded, !model.isExpanded {
      wasExpanded = false
      let wanted = wantedID
      wantedID = loadedID
      want(wanted)
    }
    wasExpanded = model.isExpanded
    // The trailer ran out (or failed): the banner moves on.
    if holdingID != nil, holdingID == loadedID, model.player == nil, leadIn == nil {
      holdingID = nil
    }
  }

  func want(_ cardID: Int?) {
    guard cardID != wantedID else { return }
    wantedID = cardID
    // Expanded, the trailer is what someone chose to watch: the banner under it changes
    // nothing until it comes back.
    guard !model.isExpanded else { return }
    leadIn?.cancel()
    leadIn = nil
    guard let cardID else {
      // Scrolled away, a page pushed over, a turn begun: paused where it is.
      model.setActive(false)
      if holdingID != loadedID { holdingID = nil }
      refresh()
      return
    }
    // The same title again: resumed where it was — paused, or taken back from a title
    // page that had the player meanwhile (`hasYielded`).
    if cardID == loadedID, model.currentURL != nil || model.player != nil || model.hasYielded {
      model.setActive(true)
      refresh()
      return
    }
    model.stop()
    loadedID = nil
    holdingID = nil
    refresh()
#if os(iOS) || os(visionOS)
    // Low Power, Low Data / cellular, Auto-Play Previews off: not even the lookup.
    guard AmbientVideoPolicy.shared.allowsAutoplay else { return }
#endif
    holdingID = cardID
    // One patience budget from here, the lookup and the player's start together.
    letGoIfLate(cardID)
    leadIn = Task { [weak self] in
      guard let self else { return }
      let start = ContinuousClock.now
      let url = await self.resolve(cardID)
      guard !Task.isCancelled, self.wantedID == cardID else { return }
      guard let url else {
        // No trailer (or the lookup failed — asked again next time round): the banner
        // turns on at once rather than wait out the lead-in.
        self.leadIn = nil
        if self.holdingID == cardID { self.holdingID = nil }
        return
      }
      try? await Task.sleep(until: start + Self.leadInDelay)
      guard !Task.isCancelled, self.wantedID == cardID else { return }
      self.leadIn = nil
      self.loadedID = cardID
      self.model.displayTitle = self.titleFor(cardID)
      self.model.setActive(true)
      self.model.start(url: url.url, hasSound: url.hasSound, resumeAt: url.startAt)
      self.refresh()
    }
  }

  /// The switch went off: nothing plays, nothing is held, nothing comes back.
  func stopAll() {
    leadIn?.cancel()
    leadIn = nil
    wantedID = nil
    loadedID = nil
    holdingID = nil
    model.stop()
    refresh()
  }

  /// A stream that takes too long: the banner turns on rather than sit on the still.
  private func letGoIfLate(_ cardID: Int) {
    // One budget per request: an earlier request's timer must not cut a newer one short.
    patienceTimer?.cancel()
    patienceTimer = Task { [weak self] in
      try? await Task.sleep(for: Self.patience)
      guard !Task.isCancelled, let self, self.holdingID == cardID, self.playing == nil, !self.model.isExpanded else { return }
      self.holdingID = nil
    }
  }
}

#if !os(tvOS)
/// The Home page's bar while its banner plays a trailer: the same pair the title page
/// shows (`HeroTrailerButtons`). Its own modifier, reading the banner's trailer, so the
/// page never re-runs for it.
struct HomeHeroTrailerToolbar: ViewModifier {
  /// iOS: the gear's own placement, so the pair sits to its left and the gear keeps the
  /// trailing end.
#if os(iOS) || os(visionOS)
  static var placement: ToolbarItemPlacement { .topBarTrailing }
#else
  static var placement: ToolbarItemPlacement { .primaryAction }
#endif
  let source: HomeHeroTrailer?
  var showsSound: Bool
#if os(iOS) || os(visionOS)
  @Environment(\.verticalSizeClass) private var verticalSizeClass
#endif

  func body(content: Content) -> some View {
#if os(iOS) || os(visionOS)
    let showsSound = showsSound || verticalSizeClass == .compact
#endif
    return content.toolbar {
      if let source, source.playing != nil {
        HeroTrailerButtons(trailer: source.model, showsSound: showsSound, placement: Self.placement)
      }
    }
  }
}
#endif

#if os(macOS)
/// The Mac's expand: the hero's trailer carries on in the player window, on the same
/// `AVPlayer` and from the same frame, under `AVPlayerView`'s own controls — what the
/// player window has by default — with its sound. The window's green button takes it to
/// real full screen. Closing the window hands it back to the hero, muted, where it was.
@MainActor
enum TrailerFullScreenPresenter {
  /// AVKit's own full screen from the hero's `AVPlayerView` (`HeroVideoFullScreen`):
  /// the hero keeps the system's «playing in full screen» placeholder, as the Apple TV
  /// app's banner does (Sasha, 2026-12-02). With sound there, muted again back in the
  /// hero. The player window is only the fallback when no hero view shows the player.
  static func present(_ trailer: TrailerPreviewModel) {
    guard let player = trailer.player else { return }
    let entered = HeroVideoFullScreen.enter(player: player) { [weak trailer] fullScreen in
      trailer?.setFullScreen(fullScreen)
      if !fullScreen {
        // AVKit may pause the player on its way back into the hero.
        Task { @MainActor in trailer?.reapplyPlayback() }
      }
    }
    if !entered { PlaybackWindowState.shared.openTrailer(trailer) }
  }
}

/// The player window's content while it shows a hero's trailer.
struct MacTrailerWindowPlayer: View {
  @ObservedObject var trailer: TrailerPreviewModel
  @Environment(\.dismissWindow) private var dismissWindow

  var body: some View {
    ZStack {
      Color.black
      if let player = trailer.player {
        MacTrailerPlayerView(player: player)
      }
    }
    .frame(minWidth: 480, minHeight: 270)
    .navigationTitle(trailer.displayTitle)
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    .preferredColorScheme(.dark)
    .onExitCommand {
      if let window = NSApp.keyWindow, window.styleMask.contains(.fullScreen) {
        window.toggleFullScreen(nil)
        return
      }
      dismissWindow(id: PlaybackWindowState.windowID)
    }
    .onDisappear { PlaybackWindowState.shared.closeTrailer(trailer) }
  }
}

/// `AVPlayerView` on the hero's player: the system's controls, PiP off (the trailer is
/// not worth a floating window). **Expand is full screen** (Sasha, 2026-12-02): the
/// window goes to real full screen — the green button's — as soon as it is up, and
/// leaving full screen closes it, handing the trailer back to the hero.
private struct MacTrailerPlayerView: NSViewRepresentable {
  let player: AVPlayer

  func makeNSView(context: Context) -> AVPlayerView {
    let view = MacTrailerHostView()
    view.player = player
    view.controlsStyle = .default
    view.allowsPictureInPicturePlayback = false
    view.showsFullScreenToggleButton = false
    view.updatesNowPlayingInfoCenter = false
    return view
  }

  func updateNSView(_ view: AVPlayerView, context: Context) {
    if view.player !== player { view.player = player }
  }

  static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
    // AVKit pauses a player its view lets go of; the hero carries on with it.
    let player = view.player
    let wasPlaying = (player?.rate ?? 0) > 0
    view.player = nil
    if wasPlaying { player?.play() }
  }
}
/// Takes its window to full screen once, as it lands in it, and closes the window when
/// full screen is left.
private final class MacTrailerHostView: AVPlayerView {
  private var enteredFullScreen = false
  // Read once more in `deinit`, which is nonisolated.
  nonisolated(unsafe) private var exitToken: NSObjectProtocol?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window, !enteredFullScreen else { return }
    enteredFullScreen = true
    // SwiftUI's `Window` scene opens auxiliary, which full screen refuses (the film
    // window's chrome does the same, `MacPlayerWindowChrome`).
    window.collectionBehavior.remove(.auxiliary)
    window.collectionBehavior.insert(.fullScreenPrimary)
    exitToken = NotificationCenter.default.addObserver(
      forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main
    ) { [weak window] _ in
      MainActor.assumeIsolated { window?.close() }
    }
    DispatchQueue.main.async { [weak window] in
      guard let window, !window.styleMask.contains(.fullScreen) else { return }
      window.toggleFullScreen(nil)
    }
  }

  deinit {
    if let exitToken { NotificationCenter.default.removeObserver(exitToken) }
  }
}
#endif


/// Where trailers' own pictures begin past their opening logos, as the heroes measured
/// them (`TrailerLetterboxDetector.isIntro`; Sasha, 2026-12-10). Kept on the device by the
/// stream's host and path (signed links change their query, not their file), the newest
/// 300, and sent to the worker so every device starts there.
@MainActor
enum TrailerIntroMemory {
  private static let defaultsKey = "TrailerIntroStarts"
  private static let limit = 300

  static func key(for url: URL) -> String { (url.host() ?? "") + url.path() }

  static func seconds(for url: URL) -> Double? {
    (UserDefaults.standard.dictionary(forKey: defaultsKey)?[key(for: url)] as? [Double])?.first
  }

  /// Hooks the detector up: at launch, once.
  static func start(metadata: @escaping @MainActor () -> TVOETrailersClient?) {
    TrailerIntroReport.onMeasured = { url, seconds in
      guard TVOETrailersClient.sharesIntro(of: url) else { return }
      remember(url: url, seconds: seconds)
      guard let client = metadata() else { return }
      Task.detached(priority: .utility) { await client.reportIntro(url: url, seconds: seconds) }
    }
  }

  private static func remember(url: URL, seconds: Double) {
    var all = UserDefaults.standard.dictionary(forKey: defaultsKey) ?? [:]
    // The earlier of two answers, as the worker keeps: a preview that started at the kept
    // second and met a dark shot must not push the start further into the film.
    let kept = (all[key(for: url)] as? [Double])?.first.map { min($0, seconds) } ?? seconds
    // [seconds, when]: the oldest go first past the limit.
    all[key(for: url)] = [kept, Date().timeIntervalSince1970]
    if all.count > limit {
      let oldest = all.sorted { (($0.value as? [Double])?.last ?? 0) < (($1.value as? [Double])?.last ?? 0) }
      for (key, _) in oldest.prefix(all.count - limit) { all[key] = nil }
    }
    UserDefaults.standard.set(all, forKey: defaultsKey)
  }
}
