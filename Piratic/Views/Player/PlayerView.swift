import Foundation
import SwiftUI
import AVKit
#if os(macOS)
import AppKit
#endif
import Combine
import KinoPubBackend
import PiraticUI
import PiraticLogging
import OSLog

struct PlayerView: View {

  @ObservedObject private var playerManager: PlayerManager
#if os(tvOS)
  /// Publishes the manager swap an accepted Up Next proposal performs, so this screen
  /// follows to the next episode instead of holding the finished one.
  @ObservedObject private var playbackSession = PlaybackSession.shared
#endif
  // All platforms: dismiss / next-episode restore onto the library stack. On macOS
  // this is the window that pressed Play (KP-105), injected by `PlayerWindowContent`.
  @Environment(NavigationState.self) private var navigationState
  @Environment(\.dismiss) private var dismiss
  @Environment(ErrorHandler.self) private var errorHandler
  @State private var showsFailureAlert = false
#if os(macOS)
  @Environment(\.dismissWindow) private var dismissWindow
  /// When a channel's own controls show (`MacLiveControls`), shared with the AVKit host.
  @StateObject private var liveChrome = MacLiveChrome()
#endif

  init(manager: PlayerManager) {
    _playerManager = ObservedObject(wrappedValue: manager)
  }

  /// The manager this screen shows. On tvOS an accepted Up Next swaps the session's
  /// manager for the next episode's; everywhere else the entry manager is the only one.
  /// (The load-failure alert stays on the entry manager — a post-swap failure is drawn
  /// by AVKit's own error state.)
  private var liveManager: PlayerManager {
#if os(tvOS)
    // `currentManager` is live even before the `@Published` mirror catches up after `play`.
    playbackSession.currentManager ?? playbackSession.manager ?? playerManager
#else
    playerManager
#endif
  }

  var body: some View {
    ZStack(alignment: .top) {
      videoPlayer
#if os(macOS)
      // A channel: our controls in place of AVKit's (`FeatureFlags.macLiveControls`).
      MacLiveControls(manager: playerManager, chrome: liveChrome)
#endif
      // No chrome of ours anywhere: the system player draws the transport bar, the
      // subtitle menu and the audio menu, and the master playlist carries every
      // kino.pub subtitle as a real HLS rendition for it to list. The sidecar overlay
      // is the dual-subtitle stage, parked behind its flag.
#if os(tvOS)
      if FeatureFlags.tvOSSidecarSubtitles {
        subtitleLayers
      }
#endif
    }
    .ignoresSafeArea(.all)
#if os(macOS)
    // The slide-out list on the right: episodes, versions, Continue Watching. Outside the
    // safe-area escape, so the floating panel starts under the title bar.
    .playerSidebar(manager: playerManager)
#endif
    // The system player draws its own chrome for everything else — a spinner while it
    // buffers, Done/Menu/the window close button to get out. The one thing it can't
    // show on its own is *why* a stream failed, so that alone gets a system alert, and
    // we stay in the player rather than bouncing back to the page underneath it.
    .alert((playerManager.failedDownloadURL == nil ? "Couldn't Load" : "Download Won't Open").localized,
           isPresented: $showsFailureAlert, presenting: failureMessage) { _ in
      if playerManager.failedDownloadURL != nil {
        Button("Watch Online") { playerManager.playOnlineAfterDownloadFailure() }
        Button("Delete Download", role: .destructive) {
          playerManager.deleteFailedDownload()
          closeAfterFailure()
        }
      } else {
        // Other sources of the same film or episode, the viewer's pick (Sasha, 2026-12-11).
        ForEach(playerManager.failureAlternatives) { alternative in
          Button(alternative.title) { playerManager.playAlternative(alternative) }
        }
        Button("Try Again") { playerManager.retryAfterFailure() }
      }
      Button("Close", role: .cancel) { closeAfterFailure() }
    } message: { message in
      Text(message)
    }
    .onChange(of: playerManager.playbackState) { _, state in
      if case .failed(let message) = state {
#if os(tvOS)
        // Live has no quality ladder to fall back on. A dead stream (DNS, 404) left
        // AVKit in a width-0 / focus-broken chrome that ate Menu and sat over the TV
        // grid half-focused (Sasha, 2026-11-20). Leave instead of trapping; toast so
        // it reads as "channel unavailable", not a mis-press. Mid-play silent reload
        // (`recoverAfterMidStreamFailure`) only runs while `.ready`, so prepare
        // failures reach here without a prior reload.
        if playerManager.watchMode == .live {
          errorHandler.setMessage(message)
          closeAfterFailure()
          return
        }
#endif
#if os(iOS) || os(visionOS)
        // The player is AVKit's full-screen presentation over this view: an alert from
        // here waited under it, or took the player down to get on screen, and then went
        // with the session the close ended — up only after the film was gone, and gone
        // before it could be read (Sasha, 2026-12-06). The presented player raises its
        // own (`SystemVideoPlayer.Coordinator.presentFailure`).
        return
#else
        showsFailureAlert = true
#endif
#if os(macOS)
        // Alert alone was easy to miss in the player window — toast the reason too (KP-35).
        errorHandler.setMessage(message)
#endif
      }
    }
#if os(macOS)
    // The player has its own window (see `PlayerLink`), so the title bar stays: it
    // carries the film's name and the close button. It used to be hidden while the
    // player was pushed into the main window's detail column, which left the screen
    // with no way out at all once playback hid the custom chevron.
    .navigationTitle(playerManager.displayTitle ?? "")
    // Transparent title bar over the video — drop the opaque underlay strip (KP-35).
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    // A channel names its programme over the picture (`MacLiveControls`): the title bar
    // shows only the window's buttons then, as the system player's (Sasha, 2026-12-02).
    // The window keeps its title for Window › and the Dock.
    .toolbar(removing: playerManager.watchMode == .live && FeatureFlags.macLiveControls ? .title : nil)
    .background(MacPlayerTitlebarChrome(title: playerManager.displayTitle ?? "",
                                        subtitle: playerManager.liveSubtitle ?? ""))
    // Escape leaves, the way it does out of full-screen video everywhere else. ⌘W still
    // works too, and now closes the film rather than the app's window.
    .onExitCommand {
      // The slide-out list goes first (`PlayerSidebar`).
      let defaults = UserDefaults.standard
      if PlayerSidebarPreferences.isVisible {
        defaults.set(false, forKey: PlayerSidebarPreferences.shownKey)
        return
      }
      // In full screen Escape leaves full screen first, as everywhere on the Mac.
      if let window = NSApp.keyWindow, window.styleMask.contains(.fullScreen) {
        window.toggleFullScreen(nil)
        return
      }
      dismissWindow(id: PlaybackWindowState.windowID)
    }
#endif
#if os(iOS) || os(visionOS)
    .navigationBarHidden(true)
    .toolbar(.hidden, for: .tabBar)
    // No orientation forcing: the video opens as held — portrait included — and the
    // system player follows the device when the viewer rotates it. Forcing landscape
    // here fought AVKit's own fullscreen orientation transaction ("a new orientation
    // transaction token is being requested while a valid one already exists"), and the
    // churn recreated the presentation host mid-dismissal — the player reopening after
    // close. A "landscape by default" preference may come later, deliberately.
    .onAppear(perform: {
      UIApplication.shared.isIdleTimerDisabled = true
    })
    .onDisappear(perform: {
      UIApplication.shared.isIdleTimerDisabled = false
    })
#endif
#if os(tvOS)
    // The player is a full-screen surface, not a browse tab — the tab strip has no place
    // over it. Back/Menu leaves, the same as on the detail page.
    .toolbar(.hidden, for: .tabBar)
#endif
#if os(tvOS) || os(macOS)
    // **Leaving the player ends the film.** Menu on the TV, closing the window on the
    // Mac: the session outlives this screen by design, so without this the stream ran on
    // with nothing showing it — audio playing over the browse grid on tvOS, a paused-but
    // -still-loaded item on macOS.
    //
    // Only safe to hang off `onDisappear` on these two: on iOS this view stays mounted
    // under AVKit's own full-screen presentation and gets `onDisappear` on the way *in*,
    // so there the exit signal is the player controller's dismissal delegate instead.
    .onDisappear { endPlayback() }
#endif
  }

  /// Ends the session this screen was showing — unless the viewer moved it into Picture
  /// in Picture, which is them keeping the film, not closing it.
  private func endPlayback() {
    guard !liveManager.isPictureInPictureActive else { return }
    forgetWindowRequest(ifSessionEnded: PlaybackSession.shared.stop(liveManager))
  }

#if os(tvOS)
  /// Info tab's *Go to Show / Go to Movie*: leave the player for the title's page. The
  /// player is the last route of the selected tab's stack; if the route under it already
  /// is this title's page (Play was pressed there) leaving is enough, otherwise the page
  /// takes the player's place. `onDisappear` ends the playback once the route is gone.
  private func goToTitle(_ itemID: Int) {
    let path = navigationState.path(for: navigationState.selectedTab)
    var routes = path.wrappedValue
    while let last = routes.last, last.isPlayerRoute { routes.removeLast() }
    if routes.last?.detailsItemID != itemID {
      routes.append(.detailsById(itemID))
    }
    path.wrappedValue = routes
  }
#endif

#if os(tvOS) || os(iOS) || os(visionOS)
  /// Picture in Picture back to full screen: the player's route again, on the tab the
  /// viewer is on now (`PictureInPictureKeeper`) — or, when that tab has no stack to push
  /// on (Settings), on the tab the player was opened from, which is selected first.
  /// Pushed onto Settings' inert path the route went nowhere: AVKit closed the window and
  /// waited for a player that never came, and only the sound was left, with no way to
  /// stop it (Sasha, 2026-10-25).
  private func restoreFromPictureInPicture(_ route: Route, origin: NavigationTabs) {
    var tab = navigationState.selectedTab
    if !navigationState.hasStack(tab) {
      tab = navigationState.hasStack(origin) ? origin : .home
      Logger.app.info("PiP: restoring on \(String(describing: tab), privacy: .public), the selected tab has no stack")
      navigationState.selectedTab = tab
    }
    navigationState.path(for: tab).wrappedValue.append(route)
  }
#endif

  /// The failure alert's way out: end the session, then leave the way this platform's
  /// player leaves — a route pop, or the window's own close on the Mac.
  private func closeAfterFailure() {
    endPlayback()
#if os(macOS)
    dismissWindow(id: PlaybackWindowState.windowID)
#else
    dismiss()
#endif
  }

  /// macOS: with nothing playing, the window must not sit on a request that would start a
  /// film again. Only when this screen really was the last one, though — swapping films in
  /// an open window takes the outgoing screen down *after* the incoming film has claimed
  /// the session, and clearing there would blank the window on the film that just started.
  private func forgetWindowRequest(ifSessionEnded ended: Bool) {
#if os(macOS)
    guard ended else { return }
    PlaybackWindowState.shared.request = nil
#endif
  }

  @ViewBuilder
  var videoPlayer: some View {
#if os(tvOS)
    // The system player screen is the whole point: its transport bar is the only chrome,
    // and it's fully Siri-Remote navigable. `PlayerManager` hangs the title, subtitle and
    // the Subtitles/Audio menus off the controller.
    TVVideoPlayer(manager: liveManager, onMenuPress: { dismiss() }, onGoToTitle: goToTitle,
                  onRestoreFromPictureInPicture: { [origin = navigationState.selectedTab] route in
                    restoreFromPictureInPicture(route, origin: origin)
                  })
      .task {
        // Playback starts itself once the stream is ready and the resume point applied.
        await playerManager.preparePlayback()
      }
#elseif os(iOS) || os(visionOS)
    // The system player, presented rather than embedded — that presentation is where the
    // close button comes from. Done ends the film and leaves the route with it.
    SystemVideoPlayer(manager: playerManager, onFinish: {
      endPlayback()
      dismiss()
    }, onRestoreFromPictureInPicture: { [origin = navigationState.selectedTab] route in
      restoreFromPictureInPicture(route, origin: origin)
    })
      .task {
        await playerManager.preparePlayback()
      }
#else
    // SwiftUI's `VideoPlayer` exposes none of `speeds` / `allowsPictureInPicturePlayback` /
    // `controlsStyle` on macOS — `AVPlayerView` is the only surface that does (see the
    // customization-surface table in player-and-media.md).
    MacVideoPlayer(manager: playerManager, liveChrome: liveChrome)
      .task {
        playerManager.onPlaybackEnded = { action in
          switch action {
          case .dismiss:
            closeAfterFailure()
          case .playNext(let episode):
            PlaybackWindowState.shared.show(item: episode, mode: .media,
                                           from: navigationState)
          }
        }
        await playerManager.preparePlayback()
      }
#endif
  }

  /// `nil` outside `.failed`, so the alert's `presenting:` item controls its own
  /// visibility together with `showsFailureAlert`.
  private var failureMessage: String? {
    if case .failed(let message) = playerManager.playbackState {
      return message
    }
    return nil
  }

  /// tvOS only, and only with `FeatureFlags.tvOSSidecarSubtitles` — the dual-subtitle
  /// stage's sidecar SRT overlay. Off, the system player renders subtitles itself.
  @ViewBuilder
  private var subtitleLayers: some View {
    VStack {
      Spacer()
      if playerManager.subtitlesEnabled,
         playerManager.isPlaying,
         let cue = playerManager.activeCue {
        SubtitleOverlayView(text: cue.displayText,
                            secondaryText: playerManager.activeSecondaryCue?.displayText)
          .padding(.bottom, 48)
          .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.2), value: playerManager.isPlaying)
    .animation(.easeOut(duration: 0.2), value: playerManager.activeCue)
    .animation(.easeOut(duration: 0.2), value: playerManager.activeSecondaryCue)
  }

}

#if os(tvOS)

/// Drives `AVPlayerViewController` directly so the system transport bar is the only
/// chrome — title/subtitle in the info panel, Subtitles and Audio in the transport-bar
/// menu, all reachable with the Siri Remote. `PlayerManager` owns the configuration; this
/// is just the bridge into UIKit.
private struct TVVideoPlayer: UIViewControllerRepresentable {
  let manager: PlayerManager
  /// This controller is a plain `NavigationStack` push, not a full-screen presentation —
  /// so AVKit's own "end full-screen presentation" dismiss path never fires. Menu is
  /// wired to exit through `playerViewControllerShouldDismiss` instead, the delegate
  /// call AVKit makes specifically for a Menu press on an embedded (non-presented)
  /// player, so leaving the player never depends on how the hosting navigation happens
  /// to react to the hardware button.
  let onMenuPress: () -> Void
  /// Info tab's *Go to Show / Go to Movie*, with the id of the page to show.
  let onGoToTitle: (Int) -> Void
  /// Picture in Picture back to full screen: push this route (`PictureInPictureKeeper`).
  let onRestoreFromPictureInPicture: (Route) -> Void

  func makeUIViewController(context: Context) -> AVPlayerViewController {
    // Back from Picture in Picture, the controller is the one AVKit animates the picture
    // into — not a new one.
    if let held = PictureInPictureKeeper.shared.takeController(for: manager) {
      held.delegate = context.coordinator
      context.coordinator.systemInfoActions = PictureInPictureKeeper.shared.systemInfoActions
      context.coordinator.install(on: manager, controller: held)
      manager.attach(to: held)
      return held
    }
    let controller = AVPlayerViewController()
    controller.player = manager.player
    controller.delegate = context.coordinator
    controller.speeds = AVPlaybackSpeed.systemDefaultSpeeds
    controller.allowsPictureInPicturePlayback = true
    // Before anything sets the list: afterwards the getter answers empty (tvOS 27.2).
    context.coordinator.systemInfoActions = controller.infoViewActions ?? []
    context.coordinator.install(on: manager, controller: controller)
    manager.attach(to: controller)
    return controller
  }

  func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
    // An accepted Up Next swaps the session's manager; the representable follows, and
    // the player swap the delegate already performed is simply confirmed here.
    context.coordinator.manager = manager
    if controller.player !== manager.player {
      controller.player = manager.player
    }
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(manager: manager, onMenuPress: onMenuPress, onGoToTitle: onGoToTitle,
                onRestoreFromPictureInPicture: onRestoreFromPictureInPicture)
  }

  @MainActor
  final class Coordinator: NSObject, @preconcurrency AVPlayerViewControllerDelegate {
    /// Tracks the session's current manager — an accepted Up Next replaces it.
    var manager: PlayerManager
    let onMenuPress: () -> Void
    let onGoToTitle: (Int) -> Void
    let onRestoreFromPictureInPicture: (Route) -> Void

    init(manager: PlayerManager, onMenuPress: @escaping () -> Void,
         onGoToTitle: @escaping (Int) -> Void,
         onRestoreFromPictureInPicture: @escaping (Route) -> Void) {
      self.manager = manager
      self.onMenuPress = onMenuPress
      self.onGoToTitle = onGoToTitle
      self.onRestoreFromPictureInPicture = onRestoreFromPictureInPicture
    }

    /// Answers the Info tab's buttons for `manager`. Installed again for every manager an
    /// in-place swap brings in — the buttons are built by (and read from) the manager
    /// playing at the time.
    /// The system's own Info buttons for this controller, read once — every manager an
    /// in-place swap brings in gets the same list.
    var systemInfoActions: [UIAction] = []

    func install(on manager: PlayerManager, controller: AVPlayerViewController) {
      manager.systemInfoActions = systemInfoActions
      manager.onPlay = { [weak self, weak controller] item in
        guard let self, let controller else { return }
        self.advance(controller, to: item)
      }
      manager.onGoToTitle = onGoToTitle
      manager.onPlaybackEnded = { [weak self, weak controller] action in
        guard let self else { return }
        switch action {
        case .dismiss:
          self.onMenuPress()
        case .playNext(let episode):
          guard let controller else { return }
          self.advance(controller, to: episode)
        }
      }
    }

    func playerViewControllerShouldDismiss(_ playerViewController: AVPlayerViewController) -> Bool {
      onMenuPress()
      return false
    }

    /// Skip (`contextualActions`) is only presented while the transport bar is
    /// hidden. Drive the auto-Skip countdown from the same signal so it cannot
    /// fire while chrome (or a menu that keeps chrome up) obscures the button.
    func playerViewController(
      _ playerViewController: AVPlayerViewController,
      willTransitionToVisibilityOfTransportBar visible: Bool,
      with coordinator: any AVPlayerViewControllerAnimationCoordinator
    ) {
      manager.noteTransportBar(visible: visible)
    }

    // MARK: Picture in Picture (`PictureInPictureKeeper`)

    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
      manager.setPictureInPictureActive(true)
      PictureInPictureKeeper.shared.willStart(controller: playerViewController,
                                              delegate: self,
                                              manager: manager,
                                              systemInfoActions: systemInfoActions,
                                              push: onRestoreFromPictureInPicture)
    }

    /// The picture is in its window: leave the route, as Menu does, so the viewer is back
    /// in the app. The session stays — `endPlayback` skips a manager in PiP.
    func playerViewControllerDidStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
      onMenuPress()
    }

    func playerViewController(_ playerViewController: AVPlayerViewController,
                              failedToStartPictureInPictureWithError error: any Error) {
      Logger.app.error("PiP: failed to start: \(error.localizedDescription)")
      manager.setPictureInPictureActive(false)
    }

    func playerViewController(
      _ playerViewController: AVPlayerViewController,
      restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
      PictureInPictureKeeper.shared.restore(completion: completionHandler)
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
      manager.setPictureInPictureActive(false)
      PictureInPictureKeeper.shared.didStop(manager: manager)
    }

    // MARK: Up Next (system content proposal)

    /// The panel only exists because `PlayerManager` resolved a next episode, so the
    /// two agree — but a swap could have happened in between, and presenting a panel
    /// whose answer is gone is a hang.
    func playerViewController(_ playerViewController: AVPlayerViewController,
                              shouldPresent proposal: AVContentProposal) -> Bool {
      manager.pendingNextEpisode != nil
    }

    /// Accepted (or the countdown ran out): swap the stream in place, same screen.
    func playerViewController(_ playerViewController: AVPlayerViewController,
                              didAccept proposal: AVContentProposal) {
      guard let episode = manager.pendingNextEpisode else { return }
      advance(playerViewController, to: episode)
    }

    /// The one way to play something else in place — the end-of-episode panel and the Up
    /// Next tab's tiles (the next episode, or a Continue Watching title) all end up here.
    private func advance(_ playerViewController: AVPlayerViewController, to item: any PlayableItem) {
      let context = AppContext.shared
      let next = PlaybackSession.shared.play(
        item: item,
        // A channel from the live player's Channels tab plays live, as the TV grid plays it.
        mode: item is TVChannel ? .live : .media,
        downloadedFilesDatabase: context.downloadedFilesDatabase,
        actionsService: context.actionsService
      )
      install(on: next, controller: playerViewController)
      next.attach(to: playerViewController)
      // Auto-play inside the floating window: the next episode is the one PiP now shows.
      PictureInPictureKeeper.shared.managerDidChange(from: manager, to: next)
      // Swap immediately — waiting on the SwiftUI round-trip would hold the finished
      // episode's last frame behind the countdown panel. `updateUIViewController`
      // then finds the player already current and only adopts the new manager.
      playerViewController.player = next.player
      manager = next
      Task { await next.preparePlayback() }
    }

    /// Rejected: the header's default is to dismiss the player, but this controller is
    /// a navigation push, not a presentation — leaving is routed the way Menu is.
    func playerViewController(_ playerViewController: AVPlayerViewController,
                              didReject proposal: AVContentProposal) {
      onMenuPress()
    }
  }
}

#endif

#if os(iOS) || os(visionOS)

/// The system player, presented the way AVKit wants to be presented: modally, full
/// screen, over everything.
///
/// **That presentation is the whole reason there is a way out.** An `AVPlayerViewController`
/// sitting inline in a view hierarchy draws a transport bar and nothing else — no Done, no
/// close button — and this screen hides the navigation bar and swallows the back swipe, so
/// the iPhone ended up with a film that could not be left. `entersFullScreenWhenPlaybackBegins`
/// was supposed to buy the same presentation for free; it did not, so the presentation is
/// asked for outright instead of hoped for.
///
/// The button belongs to AVKit, not to us — the player still draws no chrome of ours.
private struct SystemVideoPlayer: UIViewControllerRepresentable {
  let manager: PlayerManager
  /// Done, or a swipe down, on the presented player — and Picture in Picture starting,
  /// which takes the presented player down with it.
  let onFinish: () -> Void
  /// Picture in Picture back to full screen: push this route (`PictureInPictureKeeper`).
  let onRestoreFromPictureInPicture: (Route) -> Void

  func makeUIViewController(context: Context) -> PlayerPresentationController {
    // Back from Picture in Picture, the controller is the one AVKit animates the picture
    // into — not a new one. Its stage tells the keeper once it is presented again.
    let held = PictureInPictureKeeper.shared.takeController(for: manager)
    let host = PlayerPresentationController(playerController: held ?? AVPlayerViewController())
    host.onPresented = held == nil ? nil : {
      PictureInPictureKeeper.shared.restoredControllerIsOnScreen()
    }
    context.coordinator.host = host
    context.coordinator.controller = host.playerController
    host.playerController.player = manager.player
    host.playerController.delegate = context.coordinator
    host.playerController.allowsPictureInPicturePlayback = true
    host.playerController.speeds = AVPlaybackSpeed.systemDefaultSpeeds
    context.coordinator.installEndHandler(on: manager)
    context.coordinator.observeSkip(on: manager)
    context.coordinator.observeFailure(on: manager)
    // Live Text over a paused frame: the floating text-recognition button and the
    // VisionKit overlay it summons are not part of watching a film.
#if !os(visionOS)
    host.playerController.allowsVideoFrameAnalysis = false
#endif
    // **This is the exit signal, and it is UIKit's rather than AVKit's.** Apple API
    // limitation: `playerViewControllerDidEndDismissalTransition` is marked unavailable in
    // the iOS 26 SDK ("cannot override … which has been marked unavailable"), so the
    // delegate has nothing to say about Done. This stage getting the screen back means the
    // player is gone, which is the same fact from a layer that still exists. Re-probe the
    // delegate on the next SDK.
    host.onPlayerDismissed = { [weak coordinator = context.coordinator] in
      coordinator?.finish()
    }
    return host
  }

  func updateUIViewController(_ host: PlayerPresentationController, context: Context) {
    if host.playerController.player !== manager.player {
      host.playerController.player = manager.player
    }
  }

  /// The route can be popped from elsewhere while the player is up; the presentation is
  /// AVKit's, so it has to be taken down by hand rather than left orphaned over the app.
  static func dismantleUIViewController(_ host: PlayerPresentationController,
                                        coordinator: Coordinator) {
    coordinator.skip.detach()
    host.dismissPlayerIfNeeded()
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(manager: manager, onFinish: onFinish,
                onRestoreFromPictureInPicture: onRestoreFromPictureInPicture)
  }

  @MainActor
  final class Coordinator: NSObject, @preconcurrency AVPlayerViewControllerDelegate {
    private var manager: PlayerManager
    private let onFinish: () -> Void
    private let onRestoreFromPictureInPicture: (Route) -> Void
    private var didFinish = false
    weak var host: PlayerPresentationController?
    /// The player itself, not through the stage: in Picture in Picture the stage has left
    /// with its route and only `PictureInPictureKeeper` holds the controller.
    weak var controller: AVPlayerViewController?

    init(manager: PlayerManager, onFinish: @escaping () -> Void,
         onRestoreFromPictureInPicture: @escaping (Route) -> Void) {
      self.manager = manager
      self.onFinish = onFinish
      self.onRestoreFromPictureInPicture = onRestoreFromPictureInPicture
    }

    func installEndHandler(on manager: PlayerManager) {
      manager.onPlaybackEnded = { [weak self] action in
        Task { @MainActor in
          guard let self else { return }
          switch action {
          case .dismiss:
            self.leaveAtEnd()
          case .playNext(let episode):
            self.advance(to: episode)
          }
        }
      }
    }

    private func advance(to item: any PlayableItem) {
      let context = AppContext.shared
      let next = PlaybackSession.shared.play(
        item: item,
        mode: .media,
        downloadedFilesDatabase: context.downloadedFilesDatabase,
        actionsService: context.actionsService
      )
      installEndHandler(on: next)
      observeSkip(on: next)
      observeFailure(on: next)
      // Auto-play inside the floating window: the next episode is the one PiP now shows.
      PictureInPictureKeeper.shared.managerDidChange(from: manager, to: next)
      controller?.player = next.player
      manager = next
      Task { await next.preparePlayback() }
    }

    // MARK: Failure

    private var failureObservation: AnyCancellable?
    private weak var failureAlert: UIAlertController?

    /// A stream or a download that failed for good gets its alert over the presented
    /// player, where the viewer is looking — and it stays until they answer it.
    func observeFailure(on manager: PlayerManager) {
      failureObservation = manager.$playbackState
        .receive(on: DispatchQueue.main)
        .sink { [weak self, weak manager] state in
          guard let self, let manager, case .failed = state else { return }
          self.presentFailure(manager: manager, attempt: 0)
        }
    }

    /// The download case offers what the viewer came for: the same title online, or the
    /// broken copy gone (Sasha, 2026-12-06). Anything else is the stream's own failure:
    /// Try Again walks the links afresh.
    private func presentFailure(manager: PlayerManager, attempt: Int) {
      guard failureAlert == nil, !didFinish, let player = controller,
            case .failed(let message) = manager.playbackState else { return }
      // A failure before the player is up («no playable link» answers at once) waits for
      // the presentation to land, a few beats at most.
      guard player.presentingViewController != nil, !player.isBeingPresented, !player.isBeingDismissed else {
        guard attempt < 8 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak manager] in
          guard let self, let manager else { return }
          self.presentFailure(manager: manager, attempt: attempt + 1)
        }
        return
      }
      let isDownload = manager.failedDownloadURL != nil
      let alert = UIAlertController(
        title: (isDownload ? "Download Won't Open" : "Couldn't Load").localized,
        message: message, preferredStyle: .alert)
      if isDownload {
        alert.addAction(UIAlertAction(title: "Watch Online".localized, style: .default) { [weak manager] _ in
          manager?.playOnlineAfterDownloadFailure()
        })
        alert.addAction(UIAlertAction(title: "Delete Download".localized, style: .destructive) { [weak self, weak manager] _ in
          manager?.deleteFailedDownload()
          self?.closeUnderAlert()
        })
      } else {
        // Other sources of the same film or episode, the viewer's pick (Sasha, 2026-12-11).
        for alternative in manager.failureAlternatives {
          alert.addAction(UIAlertAction(title: alternative.title, style: .default) { [weak manager] _ in
            manager?.playAlternative(alternative)
          })
        }
        alert.addAction(UIAlertAction(title: "Try Again".localized, style: .default) { [weak manager] _ in
          manager?.retryAfterFailure()
        })
      }
      alert.addAction(UIAlertAction(title: "Close".localized, style: .cancel) { [weak self] _ in
        self?.closeUnderAlert()
      })
      alert.preferredAction = alert.actions.first
      failureAlert = alert
      // Over whatever AVKit has up itself (an audio menu, say), still inside the player.
      var top: UIViewController = player
      while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
      top.present(alert, animated: true)
    }

    /// Close from the alert: the stage takes down everything it presented — the player and
    /// anything still over it — the way Done does, then leaves the route. `dismiss` sent to
    /// the player itself would only take the alert off it.
    private func closeUnderAlert() {
      guard let host, host.presentedViewController != nil else {
        finish()
        return
      }
      host.dismiss(animated: true) { [weak self] in
        self?.finish()
      }
    }

    // MARK: Skip

    let skip = SkipChipHost()

    /// The skip chip over the presented player. AVKit on iOS has no `contextualActions`.
    /// Ordinary glass, and it leaves before the transport bar does.
    func observeSkip(on manager: PlayerManager) {
      guard let controller else { return }
      skip.install(on: controller, manager: manager)
      skip.bringToFront()
    }

    /// End of the title (the stream ran out, or Skip finished it): take AVKit's full-screen
    /// presentation down first, the way Done does. The stage getting the screen back then
    /// calls `finish()` (`onPlayerDismissed`). Calling `finish()` straight away stopped the
    /// stream and popped the route under a player that was still presented, which left
    /// an empty AVKit screen — no title, no time — over the app.
    ///
    /// The stage does not always get `viewDidAppear` back from a dismissal started in code
    /// (iOS 27.3, the same trap as `closeOnScreenPlayer`): the black stage with its glass
    /// Back button was left pushed over the title page after Skip at the end of a film
    /// (Sasha, 2026-12-06). So the dismissal's own completion leaves the route too;
    /// `finish()` runs once, whichever signal comes first.
    private func leaveAtEnd() {
      if let host, host.playerController.presentingViewController != nil {
        guard !host.playerController.isBeingDismissed else { return }
        host.playerController.dismiss(animated: true) { [weak self] in
          self?.finish()
        }
      } else {
        // In Picture in Picture, or already off screen: nothing of ours to take down.
        finish()
      }
    }

    /// Leaving happens once, however many times the host reports it.
    func finish() {
      guard !didFinish else { return }
      didFinish = true
      onFinish()
    }

    // MARK: Picture in Picture (`PictureInPictureKeeper`)

    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
      // Before the stage reappears: leaving the route now must not end the film.
      manager.setPictureInPictureActive(true)
      PictureInPictureKeeper.shared.willStart(controller: playerViewController,
                                              delegate: self,
                                              manager: manager,
                                              systemInfoActions: [],
                                              push: onRestoreFromPictureInPicture)
    }

    func playerViewController(_ playerViewController: AVPlayerViewController,
                              failedToStartPictureInPictureWithError error: any Error) {
      Logger.app.error("PiP: failed to start: \(error.localizedDescription)")
      manager.setPictureInPictureActive(false)
      host?.pictureInPictureDidNotStart()
    }

    func playerViewController(
      _ playerViewController: AVPlayerViewController,
      restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
      PictureInPictureKeeper.shared.restore(completion: completionHandler)
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
      manager.setPictureInPictureActive(false)
      PictureInPictureKeeper.shared.didStop(manager: manager)
    }

    /// **Picture in Picture takes the full-screen player away**, as in the TV app: the
    /// viewer is back on the page they came from while the film plays in the window. Kept
    /// up, the presented player stayed behind the window as a black «playing in Picture in
    /// Picture» placeholder that had to be closed by hand (Sasha, 2026-11-23). The stage
    /// appearing again leaves the route (`finish`); the session stays, because
    /// `PlayerView.endPlayback` skips a manager in PiP. Restore pushes the route back.
    func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(
      _ playerViewController: AVPlayerViewController
    ) -> Bool {
      true
    }
  }
}

/// Nothing but a stage for the presentation above: it holds the player controller and
/// puts it on screen once it has a window to present from.
final class PlayerPresentationController: UIViewController {

  let playerController: AVPlayerViewController
  /// Called when the player has been dismissed and this stage is on screen again.
  var onPlayerDismissed: (() -> Void)?
  /// Called once the player's presentation has finished.
  var onPresented: (() -> Void)?
  private var didPresent = false

  /// The stage whose player is up, for `PlayerExit`: the only one there can be.
  private(set) static weak var onScreen: PlayerPresentationController?
  /// `PlayerExit` callers waiting for the player to be gone, in arrival order: two
  /// outside routes in quick succession both wait, and the newer one lands last.
  private var closeWaiters: [CheckedContinuation<Void, Never>] = []

  /// Takes the presented player down the way Done does, and returns once this stage is on
  /// screen again — after `onPlayerDismissed` has ended the film and left the route.
  static func closeOnScreenPlayer() async {
    guard let stage = onScreen, stage.playerController.presentingViewController != nil else { return }
    let alreadyClosing = !stage.closeWaiters.isEmpty
    await withCheckedContinuation { continuation in
      stage.closeWaiters.append(continuation)
      guard !alreadyClosing else { return }
      // The stage does not always get `viewDidAppear` back from this dismissal (iOS 27.3
      // sim), so the dismissal's own completion is the signal too; `PlayerExit` then
      // stops the film itself. The timer covers a dismissal that never completes — and
      // one already under way (Done just tapped), which is waited out rather than raced.
      if !stage.playerController.isBeingDismissed {
        stage.playerController.dismiss(animated: true) { [weak stage] in
          stage?.resumeCloseWaiter()
        }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak stage] in
        stage?.resumeCloseWaiter()
      }
    }
  }

  /// **Into Picture in Picture instead of closed** (Sasha, 2026-12-02: «необязательно
  /// закрывать плеер — можно его переводить в ин апп»): an outside route shrinks the film
  /// into the floating window, as the Home button does, and the page opens under it. The
  /// ordinary PiP path then runs — AVKit dismisses the player
  /// (`…ShouldAutomaticallyDismissAtPictureInPictureStart`), this stage appears again and
  /// leaves the route, the session is kept, and the window's ↗ brings the player back
  /// (`PictureInPictureKeeper`). Returns once the stage is on screen again, PiP failed, or
  /// 2 s passed; the caller checks `isPictureInPictureActive` and closes the film otherwise.
  ///
  /// Apple API limitation: `AVPlayerViewController` has no public way to start PiP (the
  /// iOS 27.3 SDK declares only `allowsPictureInPicturePlayback`,
  /// `canStartPictureInPictureAutomaticallyFromInline` and delegate callbacks). At runtime
  /// it answers `isPictureInPicturePossible` and `startPictureInPicture` — the PiP button's
  /// own path — so those are called, each behind `responds(to:)`. A runtime without them
  /// falls back to closing the film. Re-probe the SDK for a public start.
  static func moveOnScreenPlayerToPictureInPicture() async {
    // A link or a Spotlight result is applied while the scene is still foreground-inactive,
    // and AVKit refuses then («_sceneActivationState == 1 for start pictureinpicture»,
    // iPad 27.3 sim): wait for the scene to become active first.
    // The stage's own view has no window while the player covers it full screen.
    if let scene = onScreen?.playerController.view.window?.windowScene
        ?? onScreen?.view.window?.windowScene {
      await waitUntilActive(scene)
    }
    guard let stage = onScreen,
          stage.playerController.presentingViewController != nil,
          !stage.playerController.isBeingDismissed,
          stage.closeWaiters.isEmpty,
          stage.playerController.player?.currentItem != nil,
          stage.playerController.allowsPictureInPicturePlayback,
          let start = stage.systemPictureInPictureStart() else { return }
    await withCheckedContinuation { continuation in
      stage.closeWaiters.append(continuation)
      Logger.app.info("PiP: outside route — moving the player into the window")
      start()
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak stage] in
        stage?.resumeCloseWaiter()
      }
    }
  }

  /// Returns at once for an active scene, else on its activation or after 1.5 s.
  private static func waitUntilActive(_ scene: UIWindowScene) async {
    guard scene.activationState != .foregroundActive else { return }
    var observer: NSObjectProtocol?
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      var resumed = false
      let finish: @MainActor () -> Void = {
        guard !resumed else { return }
        resumed = true
        continuation.resume()
      }
      observer = NotificationCenter.default.addObserver(
        forName: UIScene.didActivateNotification, object: scene, queue: .main
      ) { _ in MainActor.assumeIsolated { finish() } }
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated { finish() } }
    }
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  /// AVKit's own PiP start for the presented player, when this runtime has it and PiP is
  /// possible right now (a stream that is still loading is not).
  private func systemPictureInPictureStart() -> (() -> Void)? {
    let possible = NSSelectorFromString("isPictureInPicturePossible")
    let start = NSSelectorFromString("startPictureInPicture")
    guard playerController.responds(to: possible), playerController.responds(to: start),
          (playerController.value(forKey: "pictureInPicturePossible") as? Bool) == true else {
      Logger.app.info("PiP: not possible for the presented player — closing it instead")
      return nil
    }
    return { [weak playerController] in
      _ = playerController?.perform(start)
    }
  }

  /// PiP did not start: whoever waits on `moveOnScreenPlayerToPictureInPicture` closes
  /// the film instead.
  func pictureInPictureDidNotStart() {
    resumeCloseWaiter()
  }

  private func resumeCloseWaiter() {
    let waiters = closeWaiters
    closeWaiters = []
    waiters.forEach { $0.resume() }
  }

  init(playerController: AVPlayerViewController) {
    self.playerController = playerController
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    playerController.modalPresentationStyle = .fullScreen
    playerController.modalPresentationCapturesStatusBarAppearance = true
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard presentedViewController == nil else { return }
    guard !didPresent else {
      onPlayerDismissed?()
      resumeCloseWaiter()
      return
    }
    // A churned SwiftUI rebuild can resurrect this stage while its hierarchy is
    // detached ("Attempt to present … whose view is not in the window hierarchy").
    // No window → don't present, and don't mark `didPresent` either: a later real
    // appearance must still get its player.
    guard view.window != nil else { return }
    didPresent = true
    Self.onScreen = self
    present(playerController, animated: true) { [weak self] in
      self?.onPresented?()
      self?.onPresented = nil
    }
  }

  func dismissPlayerIfNeeded() {
    guard playerController.presentingViewController != nil else { return }
    playerController.dismiss(animated: false)
  }
}

#endif

#if os(macOS)

/// The AppKit surface with real chrome knobs — `speeds`, PiP, the full-screen toggle,
/// sharing — none of which SwiftUI's `VideoPlayer` exposes on macOS (see the
/// customization-surface table in player-and-media.md). Still no chrome of ours: every
/// control here is `AVPlayerView`'s own.
private struct MacVideoPlayer: NSViewRepresentable {
  let manager: PlayerManager
  let liveChrome: MacLiveChrome

  func makeNSView(context: Context) -> AVPlayerView {
    let view = MacPlayerHostView()
    view.player = manager.player
    view.allowsPictureInPicturePlayback = true
    // Full screen is the window's own, from the green button (as IINA and QuickTime):
    // AVKit's ↖↘ in the top bar was a second way to the same place (Sasha, 2026-11-23).
    view.showsFullScreenToggleButton = false
    // Shares the page of what is playing, not the stream (`PlayerSharePicker`).
    PlayerSharePicker.install()
    // Through the coordinator: an accepted Up Next hands the view a new manager.
    view.sharePage = { [weak coordinator = context.coordinator] in coordinator?.manager?.sharePageURL }
    view.showsSharingServiceButton = manager.sharePageURL != nil
    view.speeds = AVPlaybackSpeed.systemDefaultSpeeds
    view.delegate = context.coordinator
    // PiP callbacks are a protocol of their own, on a property of their own.
    view.pictureInPictureDelegate = context.coordinator
    context.coordinator.manager = manager
    context.coordinator.liveChrome = liveChrome
    context.coordinator.skip.install(on: view, manager: manager)
    context.coordinator.idleControls.attach(to: view)
    liveChrome.attach(to: view)
    liveChrome.player = manager.player
    // The title bar comes and goes with whichever controls are the player's: AVKit's for
    // a film, ours for a channel.
    let controlsVisible = context.coordinator.skip.chrome.$controlsVisible
      .combineLatest(liveChrome.$active, liveChrome.$visible)
      .map { avkit, live, ours in live ? ours : avkit }
      .eraseToAnyPublisher()
    context.coordinator.windowChrome.attach(to: view, manager: manager,
                                            controlsVisible: controlsVisible)
    applyControls(to: view, coordinator: context.coordinator)
    context.coordinator.windowChrome.onEnterFullScreen = { [weak coordinator = context.coordinator, weak view] in
      guard let coordinator, let view else { return }
      coordinator.skip.bringToFront()
      coordinator.idleControls.hideOnEnteringFullScreen(view)
    }
    view.onWindowChange = { [weak coordinator = context.coordinator] window in
      coordinator?.windowChrome.adopt(window)
      coordinator?.liveChrome?.windowChanged()
    }
    return view
  }

  func updateNSView(_ nsView: AVPlayerView, context: Context) {
    if nsView.player !== manager.player {
      nsView.player = manager.player
    }
    context.coordinator.manager = manager
    context.coordinator.skip.install(on: nsView, manager: manager)
    context.coordinator.skip.bringToFront()
    context.coordinator.windowChrome.follow(manager)
    applyControls(to: nsView, coordinator: context.coordinator)
  }

  /// A channel plays under `MacLiveControls`, a film under AVKit's — the same window swaps
  /// between them when a channel follows a film (`retarget`).
  private func applyControls(to view: AVPlayerView, coordinator: Coordinator) {
    let ours = manager.watchMode == .live && FeatureFlags.macLiveControls
    if liveChrome.player !== manager.player { liveChrome.player = manager.player }
    if liveChrome.active != ours { liveChrome.active = ours }
    if coordinator.windowChrome.bareTitlebar != ours {
      coordinator.windowChrome.bareTitlebar = ours
    }
    let style: AVPlayerViewControlsStyle = ours ? .none : .default
    if view.controlsStyle != style { view.controlsStyle = style }
    if ours { liveChrome.show() }
    // A channel, or an episode that never learnt its series: no page, so no Share — AVKit's
    // own would hand out the stream.
    let shares = manager.sharePageURL != nil
    if view.showsSharingServiceButton != shares { view.showsSharingServiceButton = shares }
  }

  static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
    coordinator.skip.detach()
    coordinator.idleControls.detach()
    coordinator.windowChrome.detach()
    coordinator.liveChrome?.detach()
    (nsView as? MacPlayerHostView)?.onWindowChange = nil
    nsView.delegate = nil
    nsView.pictureInPictureDelegate = nil
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  /// **The player window steps aside while the picture is elsewhere.** AVKit's full screen
  /// and Picture in Picture both take the video out of this view into a window of their
  /// own and leave a black «playing in full screen / Picture in Picture» placeholder
  /// behind — a second, empty window over the main one (it covered the whole monitor
  /// when zoomed, Sasha 2026-11-21). The `AVPlayerViewDelegate` hooks are Apple's answer
  /// for exactly this: hide the source window once the picture has left, bring it back
  /// in `restoreUserInterfaceFor…` when the picture comes home, and treat a Picture in
  /// Picture closed with its own ✕ as the film being closed.
  ///
  /// Seen on macOS 27.2 (2026-11-22): full screen is `AVDetachedFullscreenWindow`, a window
  /// of AVKit's; the window is ordered out here on did-enter and brought back in
  /// `restoreUserInterfaceForFullScreenExit…`, which AVKit calls before will-exit. With a
  /// `pictureInPictureDelegate` set, AVKit orders the window out at PiP start and back in
  /// on Restore by itself; `stepAside` / `comeBack` are then no-ops. PiP's ✕ calls
  /// did-stop with no restore first — that is the close branch.
  @MainActor
  final class Coordinator: NSObject, @preconcurrency AVPlayerViewDelegate,
    @preconcurrency AVPlayerViewPictureInPictureDelegate {
    let skip = SkipChipHost()
    let idleControls = MacIdleControlsHider()
    let windowChrome = MacPlayerWindowChrome()
    weak var liveChrome: MacLiveChrome?
    weak var manager: PlayerManager?
    /// The player window, held while it is ordered out (a hidden window still owns the
    /// `AVPlayerView`, so the picture can animate back into it).
    private weak var hiddenWindow: NSWindow?
    private var isFullScreen = false
    private var isPictureInPicture = false
    private var restoresFromPictureInPicture = false

    private func stepAside(_ playerView: AVPlayerView) {
      guard let window = playerView.window, window.isVisible else { return }
      hiddenWindow = window
      window.orderOut(nil)
    }

    /// `makeKey`: false while AVKit is still bringing its content view back (the
    /// `restoreUserInterface…` callbacks) — keying the window then makes AppKit pick a
    /// first responder that still sits in AVKit's detached window («…as the first
    /// responder for window …, but it is in a different window», Sasha's log 2026-11-24).
    /// The did-exit / did-stop callbacks key it once the content is home.
    private func comeBack(_ playerView: AVPlayerView, makeKey: Bool = true) {
      guard !isFullScreen, !isPictureInPicture else { return }
      let window = playerView.window ?? hiddenWindow
      hiddenWindow = nil
      if makeKey {
        window?.makeKeyAndOrderFront(nil)
      } else {
        window?.orderFront(nil)
      }
    }

    // MARK: Full screen

    func playerViewWillEnterFullScreen(_ playerView: AVPlayerView) {
      isFullScreen = true
    }

    func playerViewDidEnterFullScreen(_ playerView: AVPlayerView) {
      stepAside(playerView)
      // The chip went along with AVKit's content view; on top of the full-screen controls.
      skip.bringToFront()
      // Asking for full screen means ready to watch: the controls leave at once, as
      // in the TV app and YouTube, not after AVKit's idle delay (Sasha, 2026-11-23).
      // The next pointer move brings them back as usual.
      idleControls.hideOnEnteringFullScreen(playerView)
    }

    func playerView(_ playerView: AVPlayerView,
                    restoreUserInterfaceForFullScreenExitWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
      isFullScreen = false
      comeBack(playerView, makeKey: false)
      completionHandler(true)
    }

    func playerViewDidExitFullScreen(_ playerView: AVPlayerView) {
      isFullScreen = false
      comeBack(playerView)
      skip.bringToFront()
    }

    // MARK: Picture in Picture

    func playerViewWillStartPicture(inPicture playerView: AVPlayerView) {
      isPictureInPicture = true
      restoresFromPictureInPicture = false
      // Before the window goes: closing it now must not end the film (`endPlayback`).
      manager?.setPictureInPictureActive(true)
    }

    func playerViewDidStartPicture(inPicture playerView: AVPlayerView) {
      stepAside(playerView)
    }

    func playerView(_ playerView: AVPlayerView, failedToStartPictureInPictureWithError error: any Error) {
      Logger.app.error("PiP: failed to start: \(error.localizedDescription)")
      isPictureInPicture = false
      manager?.setPictureInPictureActive(false)
      comeBack(playerView)
    }

    func playerView(_ playerView: AVPlayerView,
                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
      restoresFromPictureInPicture = true
      isPictureInPicture = false
      comeBack(playerView, makeKey: false)
      completionHandler(true)
    }

    func playerViewDidStopPicture(inPicture playerView: AVPlayerView) {
      isPictureInPicture = false
      manager?.setPictureInPictureActive(false)
      if restoresFromPictureInPicture {
        restoresFromPictureInPicture = false
        comeBack(playerView)
        return
      }
      // Closed from the Picture in Picture window: the film is over, as closing the
      // player window is. Closing the scene's window runs `PlayerView.onDisappear`.
      let window = playerView.window ?? hiddenWindow
      hiddenWindow = nil
      window?.close()
    }
  }
}

/// Hides AVKit's floating controls once the pointer has been away from them for 15 s
/// (Sasha, 2026-11-21). AVKit hides them by itself only while the pointer idles over the
/// video; with the pointer on another display or window, the panel stayed up for good.
@MainActor
final class MacIdleControlsHider {
  static let timeout: TimeInterval = 15

  private weak var playerView: AVPlayerView?
  private var timer: Timer?
  private var awaySince: Date?
  private var enterHideTimer: Timer?
  private var shownSince: Date?
  private var reportedStuck = false

  func attach(to view: AVPlayerView) {
    playerView = view
    guard timer == nil else { return }
    let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func detach() {
    timer?.invalidate()
    timer = nil
    awaySince = nil
    enterHideTimer?.invalidate()
    enterHideTimer = nil
  }

  private func tick() {
    guard let view = playerView, controlsShown(view) else {
      awaySince = nil
      shownSince = nil
      reportedStuck = false
      return
    }
    let shown = shownSince ?? Date()
    shownSince = shown
    let menus = NSApp.windows.filter {
      $0.isVisible && PlayerTransportMenu.looksLikeMenu(String(describing: type(of: $0)))
    }
    guard let panel = controlsPanel(in: view), let window = panel.window, window.isVisible, menus.isEmpty
    else {
      awaySince = nil
      reportStuck(view, since: shown, onPanel: nil, menus: menus)
      return
    }
    let frame = window.convertToScreen(panel.convert(panel.bounds, to: nil))
    if frame.contains(NSEvent.mouseLocation) {
      awaySince = nil
      reportStuck(view, since: shown, onPanel: true, menus: menus)
      return
    }
    let since = awaySince ?? Date()
    awaySince = since
    if Date().timeIntervalSince(since) >= Self.timeout {
      awaySince = nil
      Logger.app.info("Player controls: hiding after \(Int(Self.timeout))s with the pointer away (\(String(describing: type(of: window)), privacy: .public))")
      hideControls(view)
    }
    reportStuck(view, since: shown, onPanel: false, menus: menus)
  }

  /// Controls up for a long while: one line with what keeps them, for the next report of
  /// a panel that never leaves (full screen, Sasha 2026-11-23 — not reproduced here: AVKit
  /// hid it after 3 s idle and this hider after 15 s, with no menu pinning it).
  private func reportStuck(_ view: AVPlayerView, since: Date, onPanel: Bool?, menus: [NSWindow]) {
    guard !reportedStuck, Date().timeIntervalSince(since) >= Self.timeout * 2 else { return }
    reportedStuck = true
    let canHide = view.value(forKey: "canHideControls") as? Bool
    let fullScreen = view.value(forKey: "isFullScreen") as? Bool
    let menuNames = menus.map { String(describing: type(of: $0)) }.joined(separator: ",")
    Logger.app.info("Player controls: up \(Int(Date().timeIntervalSince(since)))s fullScreen=\(String(describing: fullScreen), privacy: .public) canHide=\(String(describing: canHide), privacy: .public) pointerOnPanel=\(String(describing: onPanel), privacy: .public) menus=[\(menuNames, privacy: .public)] active=\(NSApp.isActive)")
  }

  /// `controlsHidden`: the private, KVO-compliant getter `PlayerChromeMonitor` observes.
  /// The panel's own `isHidden` / `alphaValue` stay put while it is faded out.
  private func controlsShown(_ view: AVPlayerView) -> Bool {
    guard view.responds(to: NSSelectorFromString("controlsHidden")) else { return false }
    return (view.value(forKey: "controlsHidden") as? Bool) == false
  }

  /// The floating panel: AVKit's controls view controller's view, in whichever window it
  /// is in now. In AVKit's full screen that is its own `AVDetachedFullscreenWindow`, with
  /// a different controller (`AVFloatingPlaybackControlsViewController`) — so the window
  /// is the panel's, never the player view's (probed on macOS 27.2, 2026-11-22).
  private func controlsPanel(in view: AVPlayerView) -> NSView? {
    guard let controller = view.value(forKey: "playbackControlsViewController") as? NSViewController,
          controller.isViewLoaded else { return nil }
    return controller.view
  }

  /// Hides the controls as full screen opens, and keeps them hidden through the opening.
  /// AVKit shows the panel again ~50 ms after `playerViewDidEnterFullScreen` (the new
  /// window appearing under the pointer; probed on macOS 27.2), so one hide at did-enter
  /// was undone. For the next second, a panel back up with the pointer not moved is
  /// AVKit's, not the viewer's: hidden again. A pointer move ends it and brings the
  /// controls back as usual.
  func hideOnEnteringFullScreen(_ view: AVPlayerView) {
    awaySince = nil
    hideControls(view)
    enterHideTimer?.invalidate()
    let pointer = NSEvent.mouseLocation
    let until = Date().addingTimeInterval(1)
    let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self, weak view] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        guard let view, Date() < until, NSEvent.mouseLocation == pointer else {
          self.enterHideTimer?.invalidate()
          self.enterHideTimer = nil
          return
        }
        if self.controlsShown(view) { self.hideControls(view) }
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    enterHideTimer = timer
  }

  /// No public call hides `AVPlayerView`'s controls, and there is no `setControlsHidden:`.
  /// AVKit's own idle hide is `-[AVDesktopPlayerViewContentView _hideControlsWithTrigger:]`
  /// (`NSUInteger`); trigger 0 fades the panel out in the window and in full screen, and the
  /// next pointer move brings it back as usual. Missing on a future SDK → AVKit's behaviour.
  private func hideControls(_ view: AVPlayerView) {
    guard let ivar = class_getInstanceVariable(AVPlayerView.self, "_contentView"),
          let content = object_getIvar(view, ivar) as? NSView else { return }
    let selector = NSSelectorFromString("_hideControlsWithTrigger:")
    guard content.responds(to: selector),
          let imp = class_getMethodImplementation(type(of: content), selector) else { return }
    typealias Hide = @convention(c) (AnyObject, Selector, UInt) -> Void
    unsafeBitCast(imp, to: Hide.self)(content, selector, 0)
  }
}


/// The window's title. The rest of the window's dress is `MacPlayerWindowChrome`'s.
private struct MacPlayerTitlebarChrome: NSViewRepresentable {
  var title: String
  /// Live: the channel and the programme's hours, under the programme.
  var subtitle: String = ""

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    view.isHidden = true
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    DispatchQueue.main.async {
      nsView.window?.title = title
      nsView.window?.subtitle = subtitle
    }
  }
}

#endif

/// Opens the player wherever the platform puts it, so no call site has to know.
///
/// tvOS and iOS push it onto the navigation stack — on TV the system player screen owns
/// the display and Menu leaves, on iOS AVKit lifts itself full-screen and draws Done.
/// macOS gets its own window, the way the stock TV app takes a film out of the page it
/// was on: the title bar carries the name and the close button, and ⌘W works.
struct PlayerLink<Label: View>: View {

  private let route: any Hashable
  private let item: any PlayableItem
  private let mode: WatchMode
  private let label: Label
  /// A rail card (Mac): the link is that card's keyboard stop (`keyboardFocusCard`), by this
  /// id, and Return plays.
  private let keyboardID: AnyHashable?
  /// How the press shows the stream loading behind it (`PlaybackLauncher`).
  private let launchIndicator: PlaybackLaunchIndicator
  /// Which control spins for a press: this link's own, or its card's (`PlayerSplitCard`,
  /// whose keyboard Return plays without going through the link).
  private let launchSource: UUID?
  @State private var ownSource = UUID()
  private var source: UUID { launchSource ?? ownSource }

  @Environment(NavigationState.self) private var navigationState
#if os(macOS)
  @Environment(\.openWindow) private var openWindow
#endif

  init(route: any Hashable,
       item: any PlayableItem,
       mode: WatchMode,
       keyboardID: AnyHashable? = nil,
       launchIndicator: PlaybackLaunchIndicator = .card,
       launchSource: UUID? = nil,
       @ViewBuilder label: () -> Label) {
    self.route = route
    self.item = item
    self.mode = mode
    self.keyboardID = keyboardID
    self.launchIndicator = launchIndicator
    self.launchSource = launchSource
    self.label = label()
  }

  var body: some View {
#if os(macOS)
    if let keyboardID {
      Button(action: play) { marked }
        .railCardInnerControl()
        .keyboardFocusCard(keyboardID, action: play)
    } else {
      Button(action: play) { marked }
    }
#else
    if let playerRoute = route as? Route, case .player = playerRoute {
      // Not a `NavigationLink`: the push waits until the stream is ready
      // (`NavigationState.push` → `PlaybackLauncher`), with the spinner on this card.
      Button {
        PlaybackLauncher.shared.nextSource = source
        navigationState.push(playerRoute)
      } label: { marked }
    } else {
      NavigationLink(value: route) {
        label
      }
    }
#endif
  }

  private var marked: some View {
    PlaybackLaunchMark(itemID: item.id, source: source, style: launchIndicator) { label }
  }
}

#if os(macOS)
extension PlayerLink {
  private func play() {
    PlaybackLauncher.shared.nextSource = source
    PlaybackLauncher.shared.launch(item: item, mode: mode, token: nil, navigation: navigationState) {
      [item, mode, navigationState, openWindow] in
      PlaybackWindowState.shared.show(item: item, mode: mode, from: navigationState)
      openWindow(id: PlaybackWindowState.windowID)
    }
  }
}
#endif

/// How a press shows its stream loading: on a card, its own Play circle spins (as a
/// YouTube card's does, `\.playLaunching`); on a button, the spinner takes the place of
/// the button's words, the button keeping its size.
enum PlaybackLaunchIndicator {
  case card
  case button
}

/// The spinner on what was pressed while its stream loads (`PlaybackLauncher`). Only this
/// small view watches the launcher, so a press does not redraw the cards around it.
struct PlaybackLaunchMark<Content: View>: View {
  @ObservedObject private var launcher = PlaybackLauncher.shared
  private let itemID: Int
  private let source: UUID
  private let style: PlaybackLaunchIndicator
  private let content: Content

  init(itemID: Int, source: UUID, style: PlaybackLaunchIndicator, @ViewBuilder content: () -> Content) {
    self.itemID = itemID
    self.source = source
    self.style = style
    self.content = content()
  }

  var body: some View {
    let loading = launcher.pendingItemID == itemID && launcher.pendingSource == source
    Group {
      switch style {
      case .card:
        content.environment(\.playLaunching, loading)
      case .button:
        content
          .opacity(loading ? 0 : 1)
          .overlay {
            if loading {
              ProgressView()
                .transition(.opacity)
            }
          }
      }
    }
    .animation(.easeInOut(duration: 0.2), value: loading)
    .accessibilityValue(loading ? Text("Loading") : Text(""))
  }
}

/// A landscape card split the way Continue Watching's are (`MediaCardPlaySplitLink`): the
/// still is the `PlayerLink`, the caption under it runs `onCaption` and fades under the
/// pointer. The title page's episodes: the still plays, the caption opens the episode's
/// Info (Sasha, 2026-12-02: a click on the caption played though no Play showed there).
/// On a Mac rail the whole card is one keyboard stop (`keyboardFocusCard`), Return plays.
struct PlayerSplitCard: View {

  private let route: any Hashable
  private let item: any PlayableItem
  private let mode: WatchMode
  private let card: MediaCard
  private let keyboardID: AnyHashable
  private let onCaption: () -> Void

#if os(macOS)
  @Environment(\.openWindow) private var openWindow
  @Environment(NavigationState.self) private var navigationState
#endif

  init(route: any Hashable,
       item: any PlayableItem,
       mode: WatchMode,
       card: MediaCard,
       keyboardID: AnyHashable,
       onCaption: @escaping () -> Void) {
    self.route = route
    self.item = item
    self.mode = mode
    self.card = card
    self.keyboardID = keyboardID
    self.onCaption = onCaption
  }

  /// The still's link spins for a Return press too.
  @State private var launchSource = UUID()

  var body: some View {
    VStack(alignment: .center, spacing: Metrics.cardCaptionSpacing) {
      PlayerLink(route: route, item: item, mode: mode, launchSource: launchSource) {
        MediaCardView(card: card, caption: .none)
      }
      .railCardInnerControl()
      MediaCardCaptionLink(card: card, caption: .always, isRailCell: true, action: onCaption)
    }
#if os(macOS)
    .keyboardFocusCard(keyboardID) {
      PlaybackLauncher.shared.nextSource = launchSource
      PlaybackLauncher.shared.launch(item: item, mode: mode, token: nil, navigation: navigationState) {
        [item, mode, navigationState, openWindow] in
        PlaybackWindowState.shared.show(item: item, mode: mode, from: navigationState)
        openWindow(id: PlaybackWindowState.windowID)
      }
    }
#endif
  }
}

#if os(macOS)

/// What the player window is currently showing. One window: a second film replaces the
/// first rather than piling up, which is what the stock TV app does too.
///
/// Shared rather than injected, following `AppContext.shared`: a `Button` deep in the
/// item page needs to write to it, and threading an `@EnvironmentObject` down for that
/// would crash every preview that doesn't know to inject one.
@MainActor
final class PlaybackWindowState: ObservableObject {

  static let shared = PlaybackWindowState()
  static let windowID = "player"

  struct Request: Identifiable {
    let id = UUID()
    let item: any PlayableItem
    let mode: WatchMode
  }

  @Published var request: Request? {
    didSet { if request == nil { manager = nil } }
  }

  /// The stream the window shows, claimed from `PlaybackSession` in `show` — an action,
  /// never a view body. Claiming it from `PlayerWindowContent.body` made the session
  /// retarget / tear managers down mid-update: «Publishing changes from within view
  /// updates» on every swap in the window (2026-11-24).
  @Published private(set) var manager: PlayerManager?

  /// A hero's trailer carried on in the window (`TrailerFullScreenPresenter`): the same
  /// `AVPlayer` the hero draws, shown under `AVPlayerView`'s controls with its sound.
  /// Only while no film is in the window.
  @Published private(set) var trailer: TrailerPreviewModel?

  /// The hero's expand: the window comes up on the trailer, which keeps playing from the
  /// frame it was on.
  func openTrailer(_ trailer: TrailerPreviewModel) {
    guard manager == nil, trailer.player != nil else { return }
    guard let opener else {
      Logger.app.error("Player window: no window opener yet")
      return
    }
    if let shown = self.trailer, shown !== trailer { closeTrailer(shown) }
    trailer.setFullScreen(true)
    self.trailer = trailer
    opener(id: Self.windowID)
  }

  /// The window closed, or a film took it: the trailer goes back to its hero, muted.
  func closeTrailer(_ trailer: TrailerPreviewModel) {
    guard self.trailer === trailer else { return }
    self.trailer = nil
    trailer.setFullScreen(false)
    // AVKit pauses the player as its view lets go of it, after this.
    Task { @MainActor in trailer.reapplyPlayback() }
  }

  /// Library navigation that pressed Play — so dismiss / next-episode restore land in
  /// that window's stack when several Finder-style library tabs are open (KP-105).
  /// Not `@Published`: `PlayerWindowContent` re-reads it when `manager` / `request` change.
  weak var sourceNavigation: NavigationState?

  /// SwiftUI's window opener, for callers that are not views — the Dock menu, Open Recent
  /// after its fetch. Kept by the main window and the player window as they appear.
  var opener: OpenWindowAction?

  /// Put a film in the window and bring the window up.
  func open(item: any PlayableItem, mode: WatchMode, from navigation: NavigationState? = nil) {
    show(item: item, mode: mode, from: navigation)
    guard let opener else {
      Logger.app.error("Player window: no window opener yet")
      return
    }
    opener(id: Self.windowID)
  }

  /// Put a film in the window. **A play for what is already in there is that window coming
  /// forward, not a new screen:** the request identifies the player's view (see
  /// `PlayerWindowContent`), so replacing it would tear the screen down and rebuild it on
  /// top of a stream that is already running.
  func show(item: any PlayableItem, mode: WatchMode, from navigation: NavigationState? = nil) {
    if let navigation {
      sourceNavigation = navigation
    } else if sourceNavigation == nil {
      sourceNavigation = ShellRemount.shared.navigation
    }
    RecentPlaybacks.shared.record(item, mode: mode)
    if let trailer { closeTrailer(trailer) }
    if let manager, let request, request.item.id == item.id, request.mode == mode {
      // A setlist song of what the window already plays: the same stream, at the song.
      PlaybackSession.shared.applyPendingStart(itemID: item.id, to: manager, jump: true)
      return
    }
    let context = AppContext.shared
    let claimed = PlaybackSession.shared.play(
      item: item,
      mode: mode,
      downloadedFilesDatabase: context.downloadedFilesDatabase,
      actionsService: context.actionsService
    )
    request = Request(item: item, mode: mode)
    if manager !== claimed { manager = claimed }
  }
}

/// Contents of the player window. Identity follows the live `PlayerManager`: a next-item
/// swap retargets that manager in place (KP-35), so keying by request UUID — which forced
/// a teardown and a black flash — is gone. A fresh manager after close still gets a new id.
struct PlayerWindowContent: View {

  @ObservedObject private var playback = PlaybackWindowState.shared
  @Environment(ErrorHandler.self) private var errorHandler
  @Environment(\.openWindow) private var openWindow
  /// App-level fallback when Open Recent / Dock opened the film with no library origin.
  var fallbackNavigation: NavigationState

  var body: some View {
    content
      .environment(playback.sourceNavigation ?? fallbackNavigation)
      .onAppear { playback.opener = openWindow }
  }

  @ViewBuilder
  private var content: some View {
    if let manager = playback.manager {
      PlayerView(manager: manager)
        .id(ObjectIdentifier(manager))
        .handleError(state: Bindable(errorHandler).state)
    } else if let trailer = playback.trailer {
      MacTrailerWindowPlayer(trailer: trailer)
        .id(ObjectIdentifier(trailer))
    } else {
      // Reachable by reopening the window from the Window menu after it was closed.
      Text("Nothing is playing")
        .foregroundStyle(.secondary)
        .frame(minWidth: 480, minHeight: 270)
    }
  }
}

#endif

/// **A page asked for from outside the app takes the film off the screen first.** A
/// notification, a Spotlight result, a Siri Suggestion or a link can arrive while the
/// player is up; the page used to be pushed *under* the presented player, and closing the
/// player afterwards left the tab bar hidden (Sasha, 2026-12-01: «Уэнсдэй» opened behind
/// the episode). On iPhone and iPad the film moves into Picture in Picture and plays on
/// over the page (Sasha, 2026-12-02); it is closed only where PiP cannot start, and on tvOS.
@MainActor
enum PlayerExit {
  /// Bumped per outside route, so only the newest one is applied when two arrive while
  /// the player is still closing (task resumption order is not guaranteed).
  private static var generation = 0

  /// Taken in the route's callback, before its `Task` starts, so the order is the order
  /// the routes arrived in rather than the order their tasks happen to run.
  static func ticket() -> Int {
    generation += 1
    return generation
  }

  /// Closes the film; `false` when a newer outside route arrived meanwhile and this one
  /// should be dropped.
  @discardableResult
  static func leave(_ navigation: NavigationState, ticket mine: Int) async -> Bool {
    guard mine == generation else { return false }
#if os(iOS) || os(visionOS)
    // Playing on in Picture in Picture, as the Home button would; closed only when PiP
    // cannot start (`moveOnScreenPlayerToPictureInPicture`).
    await PlayerPresentationController.moveOnScreenPlayerToPictureInPicture()
    guard mine == generation else { return false }
    await PlayerPresentationController.closeOnScreenPlayer()
#endif
    guard mine == generation else { return false }
    // Picture in Picture keeps playing: its route is already gone, so nothing to take.
    navigation.removePlayerRoutes()
#if os(iOS) || os(visionOS) || os(tvOS)
    // And the film ends with its screen. Dismissed from here, the stage's own exit
    // (`onPlayerDismissed` → `endPlayback`) did not stop the stream on the iOS 27.3 sim:
    // the closed film played on under the new page. Stopping is idempotent — a session
    // Done already ended has no current manager.
    let session = PlaybackSession.shared
    if let manager = session.currentManager, !manager.isPictureInPictureActive {
      _ = session.stop(manager)
    }
#endif
    return true
  }
}

